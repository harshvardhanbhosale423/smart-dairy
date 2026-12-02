import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../models/milk_entry_model.dart';
import '../../../core/services/local_database_service.dart';
import '../../../core/services/network_service.dart';

class MilkEntryRepository {
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final LocalDatabaseService _localDb = LocalDatabaseService();

  bool _isSameDay(dynamic dateVal, DateTime target) {
    final d = _parseDate(dateVal);
    if (d == null) return false;
    return d.year == target.year && d.month == target.month && d.day == target.day;
  }

  DateTime? _parseDate(dynamic dateVal) {
    if (dateVal is Timestamp) return dateVal.toDate();
    if (dateVal is DateTime) return dateVal;
    if (dateVal is String) return DateTime.tryParse(dateVal);
    return null;
  }

  /// Check if an entry already exists for customer on given date (Cloud Firestore)
  Future<MilkEntryModel?> getExistingEntry({
    required String ownerId,
    required String customerId,
    required DateTime date,
  }) async {
    await NetworkService.ensureCloudAuth();

    final snapshot = await _firestore
        .collection('milk_entries')
        .where('customerId', isEqualTo: customerId)
        .get(const GetOptions(source: Source.server));

    for (final doc in snapshot.docs) {
      final data = doc.data();
      if (data['ownerId'] == ownerId && _isSameDay(data['date'], date)) {
        final entry = MilkEntryModel.fromMap(data, doc.id);
        await _localDb.set('milk_entries', entry.id, data);
        return entry;
      }
    }
    return null;
  }

  /// Save daily milk entry (100% Cloud Firestore transaction, updates customer ledger balance atomically)
  Future<void> saveMilkEntry(MilkEntryModel entry) async {
    await NetworkService.ensureCloudAuth();

    final db = _firestore;
    final entryRef = db.collection('milk_entries').doc(entry.id);
    final custRef = db.collection('customers').doc(entry.customerId);
    final ledgerId = 'ledger_${entry.id}';
    final ledgerRef = db.collection('customer_ledgers').doc(ledgerId);

    double prevEntryAmount = 0.0;
    double custBalance = 0.0;
    double newBalance = 0.0;

    await db.runTransaction((transaction) async {
      final existingSnap = await transaction.get(entryRef);
      final custSnap = await transaction.get(custRef);

      if (existingSnap.exists && existingSnap.data() != null) {
        prevEntryAmount = (existingSnap.data()!['totalAmount'] ?? 0.0).toDouble();
      }
      if (custSnap.exists && custSnap.data() != null) {
        custBalance = (custSnap.data()!['currentBalance'] ?? 0.0).toDouble();
      } else {
        final localCust = _localDb.get('customers', entry.customerId);
        if (localCust != null) {
          custBalance = (localCust['currentBalance'] ?? 0.0).toDouble();
        }
      }

      newBalance = custBalance - prevEntryAmount + entry.totalAmount;

      transaction.set(entryRef, entry.toMap());
      transaction.set(
        custRef,
        {
          'currentBalance': newBalance,
          'updatedAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );
      transaction.set(ledgerRef, {
        'id': ledgerId,
        'ownerId': entry.ownerId,
        'customerId': entry.customerId,
        'customerName': entry.customerName,
        'customerPhone': entry.customerPhone,
        'customerUserId': entry.customerUserId,
        'type': 'DEBIT',
        'category': 'DAILY_MILK',
        'amount': entry.totalAmount,
        'balanceBefore': custBalance,
        'balanceAfter': newBalance,
        'referenceId': entry.id,
        'notes': 'Milk: ${entry.totalQty.toStringAsFixed(1)}L @ ₹${entry.ratePerLitre.toStringAsFixed(0)}/L (${entry.notes})',
        'transactionDate': entry.date,
      });
    });

    // Mirror locally after cloud success
    await _localDb.set('milk_entries', entry.id, entry.toMap());
    await _localDb.update('customers', entry.customerId, {
      'currentBalance': newBalance,
      'updatedAt': Timestamp.now(),
    });
    await _localDb.set('customer_ledgers', ledgerId, {
      'id': ledgerId,
      'ownerId': entry.ownerId,
      'customerId': entry.customerId,
      'customerName': entry.customerName,
      'customerPhone': entry.customerPhone,
      'customerUserId': entry.customerUserId,
      'type': 'DEBIT',
      'category': 'DAILY_MILK',
      'amount': entry.totalAmount,
      'balanceBefore': custBalance,
      'balanceAfter': newBalance,
      'referenceId': entry.id,
      'notes': 'Milk: ${entry.totalQty.toStringAsFixed(1)}L @ ₹${entry.ratePerLitre.toStringAsFixed(0)}/L (${entry.notes})',
      'transactionDate': entry.date,
    });
  }

  /// Delete milk entry with full cloud balance & bill reconciliation
  Future<void> deleteMilkEntry(MilkEntryModel entry) async {
    await NetworkService.ensureCloudAuth();

    final db = _firestore;
    final entryRef = db.collection('milk_entries').doc(entry.id);
    final custRef = db.collection('customers').doc(entry.customerId);
    final ledgerRef = db.collection('customer_ledgers').doc('ledger_${entry.id}');

    double newBalance = 0.0;

    await db.runTransaction((transaction) async {
      final custSnap = await transaction.get(custRef);
      double custBalance = 0.0;
      if (custSnap.exists && custSnap.data() != null) {
        custBalance = (custSnap.data()!['currentBalance'] ?? 0.0).toDouble();
      }
      newBalance = custBalance - entry.totalAmount;

      transaction.delete(entryRef);
      transaction.delete(ledgerRef);
      if (custSnap.exists) {
        transaction.update(custRef, {
          'currentBalance': newBalance,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
    });

    // Reconcile any existing bill that includes this month on cloud & local
    final ym = '${entry.date.year}-${entry.date.month.toString().padLeft(2, '0')}';
    final billsSnap = await db
        .collection('monthly_bills')
        .where('customerId', isEqualTo: entry.customerId)
        .get();
    for (final bDoc in billsSnap.docs) {
      final billData = bDoc.data();
      final bYm = (billData['yearMonth'] ?? '').toString();
      if (bYm == ym || bYm.contains(ym)) {
        final currentCharges = (billData['currentMonthMilkCharges'] ?? 0.0).toDouble() - entry.totalAmount;
        final prevBal = (billData['previousBalance'] ?? 0.0).toDouble();
        final paid = (billData['paidAmount'] ?? 0.0).toDouble();
        final finalPayable = prevBal + (currentCharges > 0 ? currentCharges : 0.0) - paid;
        final newPayable = finalPayable > 0 ? finalPayable : 0.0;
        final newStatus = newPayable <= 0 ? 'PAID' : (paid > 0 ? 'PARTIALLY PAID' : 'UNPAID');

        await bDoc.reference.update({
          'currentMonthMilkCharges': currentCharges > 0 ? currentCharges : 0.0,
          'finalPayable': newPayable,
          'status': newStatus,
          'updatedAt': FieldValue.serverTimestamp(),
        });

        await _localDb.update('monthly_bills', bDoc.id, {
          'currentMonthMilkCharges': currentCharges > 0 ? currentCharges : 0.0,
          'finalPayable': newPayable,
          'status': newStatus,
          'updatedAt': Timestamp.now(),
        });
      }
    }

    // Mirror delete locally
    await _localDb.delete('milk_entries', entry.id);
    await _localDb.delete('customer_ledgers', 'ledger_${entry.id}');
    await _localDb.update('customers', entry.customerId, {
      'currentBalance': newBalance,
      'updatedAt': Timestamp.now(),
    });
  }

  /// Live Cloud Stream of entries for a specific date (for Owner Daily entry screen)
  Stream<List<MilkEntryModel>> getEntriesForDate(String ownerId, DateTime date) {
    if (FirebaseAuth.instance.currentUser == null) {
      FirebaseAuth.instance.signInAnonymously().ignore();
    }

    return _firestore
        .collection('milk_entries')
        .where('ownerId', isEqualTo: ownerId)
        .snapshots()
        .map((snap) {
      final result = <MilkEntryModel>[];
      for (final doc in snap.docs) {
        final data = Map<String, dynamic>.from(doc.data());
        data['id'] = doc.id;
        _localDb.set('milk_entries', doc.id, data);
        if (_isSameDay(data['date'], date)) {
          result.add(MilkEntryModel.fromMap(data, doc.id));
        }
      }
      result.sort((a, b) => a.customerName.toLowerCase().compareTo(b.customerName.toLowerCase()));
      return result;
    });
  }

  /// Live Cloud Stream of entries for a specific customer (for Customer screen or Ledger)
  Stream<List<MilkEntryModel>> getEntriesForCustomer(String customerId, {int limit = 60}) {
    if (FirebaseAuth.instance.currentUser == null) {
      FirebaseAuth.instance.signInAnonymously().ignore();
    }

    return _firestore
        .collection('milk_entries')
        .where('customerId', isEqualTo: customerId)
        .snapshots()
        .map((snap) {
      final entries = <MilkEntryModel>[];
      for (final doc in snap.docs) {
        final data = Map<String, dynamic>.from(doc.data());
        data['id'] = doc.id;
        _localDb.set('milk_entries', doc.id, data);
        entries.add(MilkEntryModel.fromMap(data, doc.id));
      }
      entries.sort((a, b) => b.date.compareTo(a.date));
      if (entries.length > limit) {
        return entries.sublist(0, limit);
      }
      return entries;
    });
  }

  /// Fetch entries for a customer in a given month/year from Cloud Firestore
  Future<List<MilkEntryModel>> getCustomerEntriesForMonth({
    required String customerId,
    required int year,
    required int month,
  }) async {
    await NetworkService.ensureCloudAuth();

    final snap = await _firestore
        .collection('milk_entries')
        .where('customerId', isEqualTo: customerId)
        .get(const GetOptions(source: Source.server));

    final entries = <MilkEntryModel>[];
    for (final doc in snap.docs) {
      final data = doc.data();
      await _localDb.set('milk_entries', doc.id, data);
      final d = _parseDate(data['date']);
      if (d != null && d.year == year && d.month == month) {
        entries.add(MilkEntryModel.fromMap(data, doc.id));
      }
    }

    entries.sort((a, b) => a.date.compareTo(b.date));
    return entries;
  }
}
