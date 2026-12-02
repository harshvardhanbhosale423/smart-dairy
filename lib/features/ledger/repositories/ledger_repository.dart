import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../models/ledger_entry_model.dart';
import '../../../core/services/local_database_service.dart';
import '../../../core/services/network_service.dart';

class LedgerRepository {
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final LocalDatabaseService _localDb = LocalDatabaseService();

  /// Live Cloud Stream of ledger transactions for a customer
  Stream<List<LedgerEntryModel>> getCustomerLedgerStream(String customerId) {
    if (FirebaseAuth.instance.currentUser == null) {
      FirebaseAuth.instance.signInAnonymously().ignore();
    }

    return _firestore
        .collection('customer_ledgers')
        .where('customerId', isEqualTo: customerId)
        .snapshots()
        .map((snap) {
      final entries = <LedgerEntryModel>[];
      for (final doc in snap.docs) {
        final data = Map<String, dynamic>.from(doc.data());
        data['id'] = doc.id;
        _localDb.set('customer_ledgers', doc.id, data);
        entries.add(LedgerEntryModel.fromMap(data, doc.id));
      }
      entries.sort((a, b) => b.transactionDate.compareTo(a.transactionDate));
      return entries;
    });
  }

  /// Record manual adjustment in ledger (Cloud Firestore Transaction)
  Future<void> addAdjustment({
    required String ownerId,
    required String customerId,
    required String customerName,
    required double adjustmentAmount, // positive = discount/credit; negative = additional charge
    required String reason,
  }) async {
    await NetworkService.ensureCloudAuth();

    final db = _firestore;
    final custRef = db.collection('customers').doc(customerId);
    final ledgerId = 'ledger_adj_${DateTime.now().millisecondsSinceEpoch}';
    final ledgerRef = db.collection('customer_ledgers').doc(ledgerId);

    final isCredit = adjustmentAmount > 0;
    double currentBal = 0.0;
    double newBalance = 0.0;

    final ledgerData = <String, dynamic>{
      'id': ledgerId,
      'ownerId': ownerId,
      'customerId': customerId,
      'customerName': customerName,
      'type': isCredit ? 'CREDIT' : 'DEBIT',
      'category': 'ADJUSTMENT',
      'amount': adjustmentAmount.abs(),
      'balanceBefore': 0.0,
      'balanceAfter': 0.0,
      'notes': 'Adjustment: $reason',
      'transactionDate': Timestamp.now(),
    };

    await db.runTransaction((transaction) async {
      final custSnap = await transaction.get(custRef);
      if (custSnap.exists && custSnap.data() != null) {
        currentBal = (custSnap.data()!['currentBalance'] ?? 0.0).toDouble();
      }
      newBalance = currentBal - adjustmentAmount;
      ledgerData['balanceBefore'] = currentBal;
      ledgerData['balanceAfter'] = newBalance;

      transaction.update(custRef, {
        'currentBalance': newBalance,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      transaction.set(ledgerRef, ledgerData);
    });

    // Mirror locally
    await _localDb.update('customers', customerId, {
      'currentBalance': newBalance,
      'updatedAt': Timestamp.now(),
    });
    await _localDb.set('customer_ledgers', ledgerId, ledgerData);
  }
}
