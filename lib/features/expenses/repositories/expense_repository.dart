import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../models/expense_model.dart';
import '../../../core/services/local_database_service.dart';
import '../../../core/services/network_service.dart';

class ExpenseRepository {
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final LocalDatabaseService _localDb = LocalDatabaseService();

  /// Live Cloud Stream of expenses for an owner
  Stream<List<ExpenseModel>> getExpensesStream(String ownerId) {
    if (FirebaseAuth.instance.currentUser == null) {
      FirebaseAuth.instance.signInAnonymously().ignore();
    }

    return _firestore
        .collection('expenses')
        .where('ownerId', isEqualTo: ownerId)
        .snapshots()
        .map((snap) {
      final serverIds = <String>{};
      final expenses = <ExpenseModel>[];

      for (final doc in snap.docs) {
        serverIds.add(doc.id);
        final data = Map<String, dynamic>.from(doc.data());
        data['id'] = doc.id;
        _localDb.set('expenses', doc.id, data);
        expenses.add(ExpenseModel.fromMap(data, doc.id));
      }

      for (final l in _localDb.query('expenses', where: (e) => e['ownerId'] == ownerId)) {
        final lId = (l['id'] ?? '').toString();
        if (lId.isNotEmpty && !serverIds.contains(lId)) {
          _localDb.delete('expenses', lId);
        }
      }

      expenses.sort((a, b) => b.expenseDate.compareTo(a.expenseDate));
      return expenses;
    });
  }

  /// Add new expense (Cloud Firestore Mandatory)
  Future<void> addExpense(ExpenseModel expense) async {
    await NetworkService.ensureCloudAuth();

    final batch = _firestore.batch();
    final expenseRef = _firestore.collection('expenses').doc(expense.id);
    batch.set(expenseRef, expense.toMap());

    final auditRef = _firestore.collection('audit_logs').doc();
    batch.set(auditRef, {
      'id': auditRef.id,
      'action': 'EXPENSE_ADDED',
      'ownerId': expense.ownerId,
      'amount': expense.amount,
      'details': '${expense.category} expense of ₹${expense.amount}: ${expense.description}',
      'timestamp': FieldValue.serverTimestamp(),
    });

    await batch.commit();
    await _localDb.set('expenses', expense.id, expense.toMap());
  }

  /// Update expense (Cloud Firestore Mandatory)
  Future<void> updateExpense(ExpenseModel expense) async {
    await NetworkService.ensureCloudAuth();

    await _firestore
        .collection('expenses')
        .doc(expense.id)
        .set(expense.toMap(), SetOptions(merge: true));

    await _localDb.update('expenses', expense.id, expense.toMap());
  }

  /// Delete expense (Cloud Firestore Mandatory)
  Future<void> deleteExpense(ExpenseModel expense) async {
    await NetworkService.ensureCloudAuth();

    final batch = _firestore.batch();
    batch.delete(_firestore.collection('expenses').doc(expense.id));

    final auditRef = _firestore.collection('audit_logs').doc();
    batch.set(auditRef, {
      'id': auditRef.id,
      'action': 'EXPENSE_DELETED',
      'ownerId': expense.ownerId,
      'amount': expense.amount,
      'details': 'Deleted ${expense.category} expense of ₹${expense.amount}',
      'timestamp': FieldValue.serverTimestamp(),
    });

    await batch.commit();
    await _localDb.delete('expenses', expense.id);
  }

  /// Fetch expenses for a specific month from Cloud Firestore
  Future<List<ExpenseModel>> getExpensesForMonth({
    required String ownerId,
    required int year,
    required int month,
  }) async {
    await NetworkService.ensureCloudAuth();

    final snap = await _firestore
        .collection('expenses')
        .where('ownerId', isEqualTo: ownerId)
        .get(const GetOptions(source: Source.server));

    final expenses = <ExpenseModel>[];
    for (final doc in snap.docs) {
      final data = doc.data();
      await _localDb.set('expenses', doc.id, data);
      final dateVal = data['expenseDate'];
      DateTime? d;
      if (dateVal is Timestamp) {
        d = dateVal.toDate();
      } else if (dateVal is DateTime) {
        d = dateVal;
      } else if (dateVal is String) {
        d = DateTime.tryParse(dateVal);
      }
      if (d != null && d.year == year && d.month == month) {
        expenses.add(ExpenseModel.fromMap(data, doc.id));
      }
    }

    expenses.sort((a, b) => b.expenseDate.compareTo(a.expenseDate));
    return expenses;
  }
}
