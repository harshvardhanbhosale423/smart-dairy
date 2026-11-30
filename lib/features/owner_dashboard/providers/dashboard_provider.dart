import 'dart:async';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../customers/models/customer_model.dart';
import '../../milk_entry/models/milk_entry_model.dart';
import '../../payments/models/payment_model.dart';
import '../../expenses/models/expense_model.dart';
import '../../../core/services/local_database_service.dart';

class DashboardProvider extends ChangeNotifier {
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final LocalDatabaseService _localDb = LocalDatabaseService();

  bool _isLoading = false;
  String? _errorMessage;
  String? _activeOwnerId;

  // Stream subscriptions for real-time reactivity
  StreamSubscription? _custSub;
  StreamSubscription? _entrySub;
  StreamSubscription? _paySub;
  StreamSubscription? _expSub;

  // Metrics
  int _totalCustomers = 0;
  int _activeCustomers = 0;
  double _todayMorningMilk = 0.0;
  double _todayEveningMilk = 0.0;
  double _todayTotalMilk = 0.0;
  double _thisMonthSalesLitres = 0.0;
  double _thisMonthSalesAmount = 0.0;
  double _thisMonthCollection = 0.0;
  double _totalPendingDues = 0.0;
  double _thisMonthExpenses = 0.0;
  double _monthlyNetProfit = 0.0;

  List<MilkEntryModel> _todayEntries = [];
  List<PaymentModel> _recentPayments = [];

  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;

  int get totalCustomers => _totalCustomers;
  int get activeCustomers => _activeCustomers;
  double get todayMorningMilk => _todayMorningMilk;
  double get todayEveningMilk => _todayEveningMilk;
  double get todayTotalMilk => _todayTotalMilk;
  double get thisMonthSalesLitres => _thisMonthSalesLitres;
  double get thisMonthSalesAmount => _thisMonthSalesAmount;
  double get thisMonthCollection => _thisMonthCollection;
  double get totalPendingDues => _totalPendingDues;
  double get thisMonthExpenses => _thisMonthExpenses;
  double get monthlyNetProfit => _monthlyNetProfit;

  List<MilkEntryModel> get todayEntries => _todayEntries;
  List<PaymentModel> get recentPayments => _recentPayments;

  DateTime? _parseDate(dynamic val) {
    if (val is Timestamp) return val.toDate();
    if (val is DateTime) return val;
    if (val is String) return DateTime.tryParse(val);
    return null;
  }

  /// Listen to all database streams for automatic real-time dashboard updates
  void listenToMetrics(String ownerId) {
    _activeOwnerId = ownerId;
    _cancelSubscriptions();

    _custSub = _localDb.stream('customers').listen((_) {
      if (_activeOwnerId != null) _recomputeMetrics(_activeOwnerId!);
    });

    _entrySub = _localDb.stream('milk_entries').listen((_) {
      if (_activeOwnerId != null) _recomputeMetrics(_activeOwnerId!);
    });

    _paySub = _localDb.stream('payments').listen((_) {
      if (_activeOwnerId != null) _recomputeMetrics(_activeOwnerId!);
    });

    _expSub = _localDb.stream('expenses').listen((_) {
      if (_activeOwnerId != null) _recomputeMetrics(_activeOwnerId!);
    });

    loadDashboardMetrics(ownerId);
  }

  void _cancelSubscriptions() {
    _custSub?.cancel();
    _entrySub?.cancel();
    _paySub?.cancel();
    _expSub?.cancel();
  }

  /// Load and compute metrics synchronously from local database
  Future<void> loadDashboardMetrics(String ownerId) async {
    _activeOwnerId = ownerId;
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    _recomputeMetrics(ownerId);

    _isLoading = false;
    notifyListeners();
  }

  /// Internal metric computation engine
  void _recomputeMetrics(String ownerId) {
    try {
      final now = DateTime.now();

      // 1. Customers metrics from local DB
      final custDocs = _localDb.query('customers', where: (c) => c['ownerId'] == ownerId);
      final validCustIds = custDocs.map((c) => (c['id'] ?? '').toString()).toSet();

      _totalCustomers = custDocs.length;
      _activeCustomers = custDocs.where((d) => d['status'] == 'active').length;
      _totalPendingDues = custDocs.fold(0.0, (s, d) {
        final bal = (d['currentBalance'] ?? 0.0).toDouble();
        return bal > 0 ? s + bal : s;
      });

      // 2. Today's Milk Distribution from local DB (only for existing customers)
      final todayEntriesList = _localDb.query('milk_entries', where: (e) {
        if (e['ownerId'] != ownerId) return false;
        final cId = (e['customerId'] ?? '').toString();
        if (cId.isNotEmpty && !validCustIds.contains(cId)) return false;

        final d = _parseDate(e['date']);
        if (d == null) return false;
        return d.year == now.year && d.month == now.month && d.day == now.day;
      });

      _todayEntries = todayEntriesList.map((d) => MilkEntryModel.fromMap(d, (d['id'] ?? '').toString())).toList();
      _todayMorningMilk = _todayEntries.fold(0.0, (s, e) => s + e.morningQty);
      _todayEveningMilk = _todayEntries.fold(0.0, (s, e) => s + e.eveningQty);
      _todayTotalMilk = _todayMorningMilk + _todayEveningMilk;

      // 3. This Month's Milk Sales (only for existing customers)
      final monthMilkEntries = _localDb.query('milk_entries', where: (e) {
        if (e['ownerId'] != ownerId) return false;
        final cId = (e['customerId'] ?? '').toString();
        if (cId.isNotEmpty && !validCustIds.contains(cId)) return false;

        final d = _parseDate(e['date']);
        if (d == null) return false;
        return d.year == now.year && d.month == now.month;
      });

      _thisMonthSalesLitres = monthMilkEntries.fold(0.0, (s, d) => s + (d['totalQty'] ?? 0.0).toDouble());
      _thisMonthSalesAmount = monthMilkEntries.fold(0.0, (s, d) => s + (d['totalAmount'] ?? 0.0).toDouble());

      // 4. This Month's Collection (Payments)
      final monthPayments = _localDb.query('payments', where: (p) {
        if (p['ownerId'] != ownerId) return false;
        final cId = (p['customerId'] ?? '').toString();
        if (cId.isNotEmpty && !validCustIds.contains(cId)) return false;

        final d = _parseDate(p['paymentDate']);
        if (d == null) return false;
        return d.year == now.year && d.month == now.month;
      });

      _thisMonthCollection = monthPayments.fold(0.0, (s, d) {
        if (d['status'] == 'PAID') {
          return s + (d['amount'] ?? 0.0).toDouble();
        }
        return s;
      });

      final allPayments = _localDb.query('payments', where: (p) => p['ownerId'] == ownerId);
      final sortedPayments = allPayments.map((d) => PaymentModel.fromMap(d, (d['id'] ?? '').toString())).toList();
      sortedPayments.sort((a, b) => b.paymentDate.compareTo(a.paymentDate));
      _recentPayments = sortedPayments.take(5).toList();

      // 5. This Month's Expenses
      final monthExpenses = _localDb.query('expenses', where: (e) {
        if (e['ownerId'] != ownerId) return false;
        final d = _parseDate(e['expenseDate']);
        if (d == null) return false;
        return d.year == now.year && d.month == now.month;
      });

      _thisMonthExpenses = monthExpenses.fold(0.0, (s, d) => s + (d['amount'] ?? 0.0).toDouble());

      // 6. Monthly Net Profit
      _monthlyNetProfit = _thisMonthCollection - _thisMonthExpenses;

      notifyListeners();
    } catch (e) {
      debugPrint('Dashboard calculation note: $e');
    }
  }

  /// Full Cloud Sync, Orphan Record Purge, and Mathematical Customer Balance Recalibration
  Future<void> refreshFullData(String ownerId) async {
    _activeOwnerId = ownerId;
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      // 1. Pull latest data from Cloud Firestore
      // Customers
      try {
        final custSnap = await _firestore.collection('customers').where('ownerId', isEqualTo: ownerId).get();
        for (final doc in custSnap.docs) {
          await _localDb.set('customers', doc.id, doc.data());
        }
      } catch (_) {}

      // Milk Entries
      try {
        final entrySnap = await _firestore.collection('milk_entries').where('ownerId', isEqualTo: ownerId).get();
        for (final doc in entrySnap.docs) {
          await _localDb.set('milk_entries', doc.id, doc.data());
        }
      } catch (_) {}

      // Payments
      try {
        final paySnap = await _firestore.collection('payments').where('ownerId', isEqualTo: ownerId).get();
        for (final doc in paySnap.docs) {
          await _localDb.set('payments', doc.id, doc.data());
        }
      } catch (_) {}

      // Monthly Bills
      try {
        final billSnap = await _firestore.collection('monthly_bills').where('ownerId', isEqualTo: ownerId).get();
        for (final doc in billSnap.docs) {
          await _localDb.set('monthly_bills', doc.id, doc.data());
        }
      } catch (_) {}

      // Expenses
      try {
        final expSnap = await _firestore.collection('expenses').where('ownerId', isEqualTo: ownerId).get();
        for (final doc in expSnap.docs) {
          await _localDb.set('expenses', doc.id, doc.data());
        }
      } catch (_) {}

      // Dairy Profile
      try {
        final profileSnap = await _firestore.collection('dairy_profiles').doc(ownerId).get();
        if (profileSnap.exists && profileSnap.data() != null) {
          await _localDb.set('dairy_profiles', ownerId, profileSnap.data()!);
        }
      } catch (_) {}

      // 2. Clean up any orphan entries where customer no longer exists
      final allCustDocs = _localDb.query('customers', where: (c) => c['ownerId'] == ownerId);
      final validCustIds = allCustDocs.map((c) => (c['id'] ?? '').toString()).toSet();

      final allLocalEntries = _localDb.query('milk_entries', where: (e) => e['ownerId'] == ownerId);
      for (final e in allLocalEntries) {
        final cId = (e['customerId'] ?? '').toString();
        if (cId.isNotEmpty && !validCustIds.contains(cId)) {
          await _localDb.delete('milk_entries', (e['id'] ?? '').toString());
        }
      }

      final allLocalBills = _localDb.query('monthly_bills', where: (b) => b['ownerId'] == ownerId);
      for (final b in allLocalBills) {
        final cId = (b['customerId'] ?? '').toString();
        if (cId.isNotEmpty && !validCustIds.contains(cId)) {
          await _localDb.delete('monthly_bills', (b['id'] ?? '').toString());
        }
      }

      // 3. Mathematical Recalibration of every Customer's Balance
      // (Balance = Opening Balance + Total Milk Delivered - Total Payments Received)
      for (final custDoc in allCustDocs) {
        final cId = (custDoc['id'] ?? '').toString();
        if (cId.isEmpty) continue;

        final entries = _localDb.query('milk_entries', where: (e) => e['customerId'] == cId);
        final totalMilkCharges = entries.fold<double>(0.0, (s, e) => s + (e['totalAmount'] ?? 0.0).toDouble());

        final payments = _localDb.query('payments', where: (p) => p['customerId'] == cId && p['status'] == 'PAID');
        final totalPaidAmount = payments.fold<double>(0.0, (s, p) => s + (p['amount'] ?? 0.0).toDouble());

        final opening = (custDoc['openingBalance'] ?? 0.0).toDouble();
        final accurateBalance = opening + totalMilkCharges - totalPaidAmount;

        final currentStored = (custDoc['currentBalance'] ?? 0.0).toDouble();
        if ((currentStored - accurateBalance).abs() > 0.01) {
          await _localDb.update('customers', cId, {
            'currentBalance': accurateBalance,
            'updatedAt': Timestamp.now(),
          });
          try {
            await _firestore.collection('customers').doc(cId).update({
              'currentBalance': accurateBalance,
              'updatedAt': FieldValue.serverTimestamp(),
            });
          } catch (_) {}
        }
      }

      // 4. Recompute all metrics
      _recomputeMetrics(ownerId);
    } catch (e) {
      debugPrint('Error in refreshFullData: $e');
      _recomputeMetrics(ownerId);
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _cancelSubscriptions();
    super.dispose();
  }
}
