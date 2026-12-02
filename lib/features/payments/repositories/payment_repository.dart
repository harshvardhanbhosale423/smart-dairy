import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../models/payment_model.dart';
import '../../../core/services/local_database_service.dart';
import '../../../core/services/network_service.dart';

class PaymentRepository {
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final LocalDatabaseService _localDb = LocalDatabaseService();

  /// Customer submits payment intent / txn reference for verification (Cloud Firestore Mandatory)
  Future<String> submitPaymentIntent({
    required String ownerId,
    required String customerId,
    required String customerName,
    required String customerPhone,
    String? customerUserId,
    String? billId,
    required double amount,
    required String paymentMethod,
    required String transactionRef,
    String notes = '',
  }) async {
    await NetworkService.ensureCloudAuth();

    final paymentId = 'pay_${DateTime.now().millisecondsSinceEpoch}';
    final payment = PaymentModel(
      id: paymentId,
      ownerId: ownerId,
      customerId: customerId,
      customerName: customerName,
      customerPhone: customerPhone,
      customerUserId: customerUserId,
      billId: billId,
      amount: amount,
      paymentMethod: paymentMethod,
      transactionRef: transactionRef,
      status: 'PENDING',
      verifiedBy: 'PENDING_VERIFICATION',
      notes: notes,
      paymentDate: DateTime.now(),
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );

    // 1. Save to Cloud Firestore FIRST (Mandatory)
    await _firestore.collection('payments').doc(paymentId).set(payment.toMap());

    // 2. Mirror locally
    await _localDb.set('payments', paymentId, payment.toMap());

    return paymentId;
  }

  /// Owner records verified payment (Cash or UPI confirmed by Owner, Cloud Transaction)
  Future<void> recordAndVerifyPayment({
    required String ownerId,
    required String customerId,
    required String customerName,
    required String customerPhone,
    String? customerUserId,
    String? billId,
    required double amount,
    required String paymentMethod,
    required String transactionRef,
    String notes = '',
  }) async {
    await NetworkService.ensureCloudAuth();

    final paymentId = 'pay_${DateTime.now().millisecondsSinceEpoch}';
    final ledgerId = 'ledger_pay_$paymentId';
    final now = DateTime.now();

    final db = _firestore;
    final paymentDoc = db.collection('payments').doc(paymentId);
    final custRef = db.collection('customers').doc(customerId);
    final ledgerRef = db.collection('customer_ledgers').doc(ledgerId);

    double currentBalance = 0.0;
    double newBalance = 0.0;

    final paymentData = <String, dynamic>{
      'id': paymentId,
      'ownerId': ownerId,
      'customerId': customerId,
      'customerName': customerName,
      'customerPhone': customerPhone,
      'customerUserId': customerUserId,
      'billId': billId,
      'amount': amount,
      'paymentMethod': paymentMethod,
      'transactionRef': transactionRef,
      'status': 'PAID',
      'verifiedBy': 'OWNER_MANUAL',
      'notes': notes,
      'paymentDate': now,
      'createdAt': now,
      'updatedAt': now,
    };

    final ledgerData = <String, dynamic>{
      'id': ledgerId,
      'ownerId': ownerId,
      'customerId': customerId,
      'customerName': customerName,
      'customerPhone': customerPhone,
      'customerUserId': customerUserId,
      'type': 'CREDIT',
      'category': 'PAYMENT_RECEIVED',
      'amount': amount,
      'balanceBefore': 0.0,
      'balanceAfter': 0.0,
      'paymentMethod': paymentMethod,
      'transactionRef': transactionRef,
      'referenceId': paymentId,
      'notes': 'Payment Received via $paymentMethod (Ref: $transactionRef). $notes',
      'transactionDate': now,
    };

    // 1. Atomic Cloud Firestore Transaction FIRST
    await db.runTransaction((transaction) async {
      final custSnap = await transaction.get(custRef);
      if (custSnap.exists && custSnap.data() != null) {
        currentBalance = (custSnap.data()!['currentBalance'] ?? 0.0).toDouble();
      } else {
        final localCust = _localDb.get('customers', customerId);
        if (localCust != null) {
          currentBalance = (localCust['currentBalance'] ?? 0.0).toDouble();
        }
      }
      newBalance = currentBalance - amount;
      ledgerData['balanceBefore'] = currentBalance;
      ledgerData['balanceAfter'] = newBalance;

      transaction.set(paymentDoc, paymentData);
      transaction.set(
        custRef,
        {
          'currentBalance': newBalance,
          'lastPaymentDate': now,
          'lastPaymentAmount': amount,
          'updatedAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );
      transaction.set(ledgerRef, ledgerData);
    });

    // 2. Update monthly bill on cloud & local
    await _applyPaymentToBill(
      billId: billId,
      customerId: customerId,
      amount: amount,
    );

    // 3. Mirror locally
    await _localDb.set('payments', paymentId, paymentData);
    await _localDb.update('customers', customerId, {
      'currentBalance': newBalance,
      'lastPaymentDate': now,
      'lastPaymentAmount': amount,
      'updatedAt': Timestamp.now(),
    });
    await _localDb.set('customer_ledgers', ledgerId, ledgerData);
  }

  /// Helper: Atomically apply payment to target bill (or oldest pending bill) in cloud and locally
  Future<void> _applyPaymentToBill({
    required String? billId,
    required String customerId,
    required double amount,
  }) async {
    String? targetBillId = billId;
    if (targetBillId == null || targetBillId.isEmpty) {
      final snap = await _firestore
          .collection('monthly_bills')
          .where('customerId', isEqualTo: customerId)
          .get(const GetOptions(source: Source.server));

      final pendingBills = <Map<String, dynamic>>[];
      for (final doc in snap.docs) {
        final data = Map<String, dynamic>.from(doc.data());
        data['id'] = doc.id;
        await _localDb.set('monthly_bills', doc.id, data);
        final st = (data['status'] ?? '').toString().toUpperCase();
        if (st == 'UNPAID' || st.contains('PARTIAL')) {
          pendingBills.add(data);
        }
      }

      if (pendingBills.isNotEmpty) {
        pendingBills.sort((a, b) =>
            (a['yearMonth'] ?? '').toString().compareTo((b['yearMonth'] ?? '').toString()));
        targetBillId = (pendingBills.first['id'] ?? '').toString();
      }
    }

    if (targetBillId != null && targetBillId.isNotEmpty) {
      final snap = await _firestore
          .collection('monthly_bills')
          .doc(targetBillId)
          .get(const GetOptions(source: Source.server));

      Map<String, dynamic>? billDoc = snap.exists ? snap.data() : _localDb.get('monthly_bills', targetBillId);

      if (billDoc != null) {
        final currentCharges = (billDoc['currentMonthMilkCharges'] ?? 0.0).toDouble();
        final prevBal = (billDoc['previousBalance'] ?? 0.0).toDouble();
        double totalBillCharges = currentCharges + prevBal;
        if (totalBillCharges <= 0) {
          totalBillCharges = (billDoc['finalPayable'] ?? 0.0).toDouble() +
              (billDoc['paidAmount'] ?? 0.0).toDouble();
        }

        final currentPaid = (billDoc['paidAmount'] ?? 0.0).toDouble();
        final newPaid = currentPaid + amount;
        final remaining = totalBillCharges - newPaid;
        final newStatus = remaining <= 0 ? 'PAID' : 'PARTIALLY PAID';
        final newFinalPayable = remaining > 0 ? remaining : 0.0;

        // 1. Cloud Firestore update FIRST
        await _firestore.collection('monthly_bills').doc(targetBillId).set(
          {
            'paidAmount': newPaid,
            'finalPayable': newFinalPayable,
            'status': newStatus,
            'updatedAt': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );

        // 2. Local mirror update
        await _localDb.update('monthly_bills', targetBillId, {
          'paidAmount': newPaid,
          'finalPayable': newFinalPayable,
          'status': newStatus,
          'updatedAt': Timestamp.now(),
        });
      }
    }
  }

  /// Owner approves a pending payment intent after bank check (Cloud Transaction)
  Future<void> approvePendingPayment(PaymentModel payment) async {
    await NetworkService.ensureCloudAuth();

    final db = _firestore;
    final paymentRef = db.collection('payments').doc(payment.id);
    final custRef = db.collection('customers').doc(payment.customerId);
    final ledgerId = 'ledger_pay_${payment.id}';
    final ledgerRef = db.collection('customer_ledgers').doc(ledgerId);

    double currentBal = 0.0;
    double newBal = 0.0;

    final ledgerData = <String, dynamic>{
      'id': ledgerId,
      'ownerId': payment.ownerId,
      'customerId': payment.customerId,
      'customerName': payment.customerName,
      'customerPhone': payment.customerPhone,
      'customerUserId': payment.customerUserId,
      'type': 'CREDIT',
      'category': 'PAYMENT_RECEIVED',
      'amount': payment.amount,
      'balanceBefore': 0.0,
      'balanceAfter': 0.0,
      'paymentMethod': payment.paymentMethod,
      'transactionRef': payment.transactionRef,
      'referenceId': payment.id,
      'notes': 'Online UPI Payment verified by owner (Ref: ${payment.transactionRef})',
      'transactionDate': DateTime.now(),
    };

    await db.runTransaction((transaction) async {
      final custSnap = await transaction.get(custRef);
      if (custSnap.exists && custSnap.data() != null) {
        currentBal = (custSnap.data()!['currentBalance'] ?? 0.0).toDouble();
      }
      newBal = currentBal - payment.amount;
      ledgerData['balanceBefore'] = currentBal;
      ledgerData['balanceAfter'] = newBal;

      transaction.update(paymentRef, {
        'status': 'PAID',
        'verifiedBy': 'OWNER_VERIFIED',
        'updatedAt': FieldValue.serverTimestamp(),
      });
      if (custSnap.exists) {
        transaction.update(custRef, {
          'currentBalance': newBal,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
      transaction.set(ledgerRef, ledgerData);
    });

    await _applyPaymentToBill(
      billId: payment.billId,
      customerId: payment.customerId,
      amount: payment.amount,
    );

    // Mirror locally
    await _localDb.update('payments', payment.id, {
      'status': 'PAID',
      'verifiedBy': 'OWNER_VERIFIED',
      'updatedAt': Timestamp.now(),
    });
    await _localDb.update('customers', payment.customerId, {
      'currentBalance': newBal,
      'updatedAt': Timestamp.now(),
    });
    await _localDb.set('customer_ledgers', ledgerId, ledgerData);
  }

  /// Live Cloud Stream of all payments for owner
  Stream<List<PaymentModel>> getOwnerPaymentsStream(String ownerId) {
    if (FirebaseAuth.instance.currentUser == null) {
      FirebaseAuth.instance.signInAnonymously().ignore();
    }

    return _firestore
        .collection('payments')
        .where('ownerId', isEqualTo: ownerId)
        .snapshots()
        .map((snap) {
      final payments = <PaymentModel>[];
      for (final doc in snap.docs) {
        final data = Map<String, dynamic>.from(doc.data());
        data['id'] = doc.id;
        _localDb.set('payments', doc.id, data);
        payments.add(PaymentModel.fromMap(data, doc.id));
      }
      payments.sort((a, b) => b.paymentDate.compareTo(a.paymentDate));
      return payments;
    });
  }

  /// Live Cloud Stream of payments for a customer
  Stream<List<PaymentModel>> getCustomerPaymentsStream(String customerId) {
    if (FirebaseAuth.instance.currentUser == null) {
      FirebaseAuth.instance.signInAnonymously().ignore();
    }

    return _firestore
        .collection('payments')
        .where('customerId', isEqualTo: customerId)
        .snapshots()
        .map((snap) {
      final payments = <PaymentModel>[];
      for (final doc in snap.docs) {
        final data = Map<String, dynamic>.from(doc.data());
        data['id'] = doc.id;
        _localDb.set('payments', doc.id, data);
        payments.add(PaymentModel.fromMap(data, doc.id));
      }
      payments.sort((a, b) => b.paymentDate.compareTo(a.paymentDate));
      return payments;
    });
  }
}
