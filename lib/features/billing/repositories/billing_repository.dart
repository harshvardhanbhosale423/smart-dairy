import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../models/monthly_bill_model.dart';
import '../models/month_bill_summary.dart';
import '../services/billing_engine.dart';
import '../../customers/models/customer_model.dart';
import '../../milk_entry/models/milk_entry_model.dart';
import '../../milk_entry/repositories/milk_entry_repository.dart';
import '../../payments/models/payment_model.dart';
import '../../../core/services/local_database_service.dart';
import '../../../core/services/network_service.dart';

class BillingRepository {
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final LocalDatabaseService _localDb = LocalDatabaseService();
  final MilkEntryRepository _milkRepo = MilkEntryRepository();

  DateTime? _parseDate(dynamic dateVal) {
    if (dateVal is Timestamp) return dateVal.toDate();
    if (dateVal is DateTime) return dateVal;
    if (dateVal is String) return DateTime.tryParse(dateVal);
    return null;
  }

  /// Check if bill already generated for customer & month directly on Cloud Firestore
  Future<MonthlyBillModel?> getExistingBill({
    required String customerId,
    required String yearMonth,
  }) async {
    await NetworkService.ensureCloudAuth();

    final snapshot = await _firestore
        .collection('monthly_bills')
        .where('customerId', isEqualTo: customerId)
        .get(const GetOptions(source: Source.server));

    for (final doc in snapshot.docs) {
      final data = doc.data();
      if ((data['yearMonth'] ?? '').toString() == yearMonth) {
        final bill = MonthlyBillModel.fromMap(data, doc.id);
        await _localDb.set('monthly_bills', bill.id, data);
        return bill;
      }
    }
    return null;
  }

  /// Get month-by-month historical breakdown for a customer (100% Cloud Firestore)
  Future<List<MonthBillSummary>> getCustomerMonthlyBreakdown(String customerId) async {
    await NetworkService.ensureCloudAuth();

    // 1. Fetch all milk entries for this customer from Cloud Firestore
    final entrySnap = await _firestore
        .collection('milk_entries')
        .where('customerId', isEqualTo: customerId)
        .get(const GetOptions(source: Source.server));

    final allEntries = entrySnap.docs
        .map((doc) => MilkEntryModel.fromMap(doc.data(), doc.id))
        .toList();

    // 2. Group milk entries by 'YYYY-MM'
    final Map<String, List<MilkEntryModel>> monthMap = {};
    for (final e in allEntries) {
      final ym = '${e.date.year}-${e.date.month.toString().padLeft(2, '0')}';
      monthMap.putIfAbsent(ym, () => []).add(e);
    }

    // 3. Fetch all PAID payments for this customer from Cloud Firestore
    final paymentSnap = await _firestore
        .collection('payments')
        .where('customerId', isEqualTo: customerId)
        .get(const GetOptions(source: Source.server));

    final Map<String, double> monthPayments = {};
    for (final doc in paymentSnap.docs) {
      final p = doc.data();
      if ((p['status'] ?? '').toString() != 'PAID') continue;
      final d = _parseDate(p['paymentDate']);
      if (d != null) {
        final ym = '${d.year}-${d.month.toString().padLeft(2, '0')}';
        final amt = (p['amount'] ?? 0.0).toDouble();
        monthPayments[ym] = (monthPayments[ym] ?? 0.0) + amt;
      }
    }

    // 4. Fetch existing bills for this customer from Cloud Firestore
    final billSnap = await _firestore
        .collection('monthly_bills')
        .where('customerId', isEqualTo: customerId)
        .get(const GetOptions(source: Source.server));

    final Map<String, MonthlyBillModel> existingBills = {};
    for (final doc in billSnap.docs) {
      final bill = MonthlyBillModel.fromMap(doc.data(), doc.id);
      existingBills[bill.yearMonth] = bill;
    }

    // 5. Build summary list
    final List<MonthBillSummary> summaries = [];
    final sortedKeys = monthMap.keys.toList()..sort((a, b) => b.compareTo(a));

    for (final ym in sortedKeys) {
      final entries = monthMap[ym]!;
      final parts = ym.split('-');
      final year = int.tryParse(parts[0]) ?? DateTime.now().year;
      final month = int.tryParse(parts[1]) ?? DateTime.now().month;
      final paid = monthPayments[ym] ?? 0.0;
      final existing = existingBills[ym];

      final rate = entries.isNotEmpty ? entries.first.ratePerLitre : 60.0;

      summaries.add(
        MonthBillSummary.fromEntries(
          year: year,
          month: month,
          appliedRate: rate,
          monthEntries: entries,
          paymentsReceived: paid,
          isAlreadyBilled: existing != null,
          existingBillId: existing?.id,
        ),
      );
    }

    return summaries;
  }

  /// Generate or re-generate monthly bill for single customer
  Future<MonthlyBillModel> generateBillForCustomer({
    required CustomerModel customer,
    required int year,
    required int month,
  }) async {
    await NetworkService.ensureCloudAuth();

    final ym = '$year-${month.toString().padLeft(2, '0')}';
    final existing = await getExistingBill(customerId: customer.id, yearMonth: ym);
    final billDocId = existing?.id ?? 'bill_${customer.id}_$ym';

    // 1. Fetch milk entries for this month from Cloud
    final entries = await _milkRepo.getCustomerEntriesForMonth(
      customerId: customer.id,
      year: year,
      month: month,
    );

    // 2. Fetch payments received in this month from Cloud
    final paySnap = await _firestore
        .collection('payments')
        .where('customerId', isEqualTo: customer.id)
        .get(const GetOptions(source: Source.server));

    final payments = <PaymentModel>[];
    for (final doc in paySnap.docs) {
      final d = _parseDate(doc.data()['paymentDate']);
      if (d != null && d.year == year && d.month == month) {
        payments.add(PaymentModel.fromMap(doc.data(), doc.id));
      }
    }

    // 3. Opening balance calculation
    double previousBalance = 0.0;
    final prevMonthDate = DateTime(year, month - 1, 1);
    final prevYm = '${prevMonthDate.year}-${prevMonthDate.month.toString().padLeft(2, '0')}';
    final prevBill = await getExistingBill(customerId: customer.id, yearMonth: prevYm);

    if (prevBill != null) {
      previousBalance = prevBill.finalPayable;
    } else {
      final thisMonthTotal = entries.fold<double>(0.0, (s, e) => s + e.totalAmount);
      final thisMonthPaid = payments.fold<double>(0.0, (s, p) => s + (p.isPaid ? p.amount : 0.0));
      final opening = customer.currentBalance - thisMonthTotal + thisMonthPaid;
      previousBalance = opening > 0 ? opening : 0.0;
    }

    final bill = BillingEngine.calculateCustomerMonthlyBill(
      billId: billDocId,
      customer: customer,
      year: year,
      month: month,
      monthMilkEntries: entries,
      monthPayments: payments,
      previousOutstandingBalance: previousBalance,
    );

    // 4. Save to Cloud Firestore FIRST (Mandatory)
    await _firestore.collection('monthly_bills').doc(billDocId).set(bill.toMap());

    // 5. Mirror locally
    await _localDb.set('monthly_bills', billDocId, bill.toMap());

    return bill;
  }

  /// Generate a custom combined bill for selected months (Cloud Firestore Mandatory)
  Future<MonthlyBillModel> generateMultiMonthBill({
    required CustomerModel customer,
    required List<MonthBillSummary> selectedMonths,
  }) async {
    if (selectedMonths.isEmpty) {
      throw 'किमान एक महिना निवडणे आवश्यक आहे!';
    }
    await NetworkService.ensureCloudAuth();

    selectedMonths.sort((a, b) => a.yearMonth.compareTo(b.yearMonth));

    double totalLitres = 0.0;
    double totalCharges = 0.0;
    double totalPaid = 0.0;

    for (final s in selectedMonths) {
      totalLitres += s.totalLitres;
      totalCharges += s.milkCharges;
      totalPaid += s.paymentsReceived;
    }

    final netPayable = totalCharges - totalPaid;
    final now = DateTime.now();

    String ymTitle;
    int targetMonth = 0;
    int targetYear = selectedMonths.last.year;

    if (selectedMonths.length == 1) {
      ymTitle = selectedMonths.first.yearMonth;
      targetMonth = selectedMonths.first.month;
      targetYear = selectedMonths.first.year;
    } else {
      final first = selectedMonths.first.monthNameMr;
      final last = selectedMonths.last.monthNameMr;
      final firstYm = selectedMonths.first.yearMonth;
      final lastYm = selectedMonths.last.yearMonth;
      ymTitle = '$first ते $last ($firstYm - $lastYm)';
    }

    final billDocId = selectedMonths.length == 1
        ? 'bill_${customer.id}_${selectedMonths.first.yearMonth}'
        : 'bill_${customer.id}_${selectedMonths.first.yearMonth}_${selectedMonths.last.yearMonth}';

    final bill = MonthlyBillModel(
      id: billDocId,
      ownerId: customer.ownerId,
      customerId: customer.id,
      customerName: customer.name,
      customerPhone: customer.phone,
      customerUserId: customer.userId,
      yearMonth: ymTitle,
      month: targetMonth,
      year: targetYear,
      totalMilkLitres: totalLitres,
      appliedRate: customer.milkRate,
      currentMonthMilkCharges: totalCharges,
      previousBalance: 0.0,
      paidAmount: totalPaid,
      finalPayable: netPayable > 0 ? netPayable : 0.0,
      status: netPayable <= 0 ? 'PAID' : (totalPaid > 0 ? 'PARTIALLY PAID' : 'UNPAID'),
      createdAt: now,
      updatedAt: now,
    );

    // 1. Save to Cloud Firestore FIRST (Mandatory)
    await _firestore.collection('monthly_bills').doc(billDocId).set(bill.toMap());

    // 2. Mirror locally
    await _localDb.set('monthly_bills', billDocId, bill.toMap());

    return bill;
  }

  /// Generate bills for all customers in given month
  Future<List<MonthlyBillModel>> generateBillsForAllCustomers({
    required String ownerId,
    required List<CustomerModel> customers,
    required int year,
    required int month,
  }) async {
    final List<MonthlyBillModel> generated = [];
    for (final customer in customers) {
      final bill = await generateBillForCustomer(customer: customer, year: year, month: month);
      generated.add(bill);
    }
    return generated;
  }

  /// Delete a bill (Cloud Firestore FIRST)
  Future<void> deleteBill(String billId) async {
    await NetworkService.ensureCloudAuth();
    await _firestore.collection('monthly_bills').doc(billId).delete();
    await _localDb.delete('monthly_bills', billId);
  }

  /// Live Cloud Stream of monthly bills for an owner for specific month
  Stream<List<MonthlyBillModel>> getOwnerBillsForMonthStream({
    required String ownerId,
    required String yearMonth,
  }) {
    if (FirebaseAuth.instance.currentUser == null) {
      FirebaseAuth.instance.signInAnonymously().ignore();
    }

    final parts = yearMonth.split('-');
    final qYear = int.tryParse(parts[0]) ?? 0;
    final qMonth = parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;

    return _firestore
        .collection('monthly_bills')
        .where('ownerId', isEqualTo: ownerId)
        .snapshots()
        .map((snap) {
      final serverIds = <String>{};
      final bills = <MonthlyBillModel>[];

      for (final doc in snap.docs) {
        serverIds.add(doc.id);
        final data = Map<String, dynamic>.from(doc.data());
        data['id'] = doc.id;
        _localDb.set('monthly_bills', doc.id, data);

        final ym = (data['yearMonth'] ?? '').toString();
        final bMonth = (data['month'] ?? 0) as int;
        final bYear = (data['year'] ?? 0) as int;
        final matchesYm = ym == yearMonth || ym.contains(yearMonth);
        final matchesNumeric = (bYear == qYear && bMonth == qMonth);
        if (matchesYm || matchesNumeric) {
          bills.add(MonthlyBillModel.fromMap(data, doc.id));
        }
      }

      for (final l in _localDb.query('monthly_bills', where: (b) => b['ownerId'] == ownerId)) {
        final lId = (l['id'] ?? '').toString();
        if (lId.isNotEmpty && !serverIds.contains(lId)) {
          _localDb.delete('monthly_bills', lId);
        }
      }

      bills.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return bills;
    });
  }

  /// Live Cloud Stream of all monthly bills for an owner
  Stream<List<MonthlyBillModel>> getOwnerBillsStream({
    required String ownerId,
    String? yearMonthFilter,
  }) {
    if (FirebaseAuth.instance.currentUser == null) {
      FirebaseAuth.instance.signInAnonymously().ignore();
    }

    return _firestore
        .collection('monthly_bills')
        .where('ownerId', isEqualTo: ownerId)
        .snapshots()
        .map((snap) {
      final bills = <MonthlyBillModel>[];
      for (final doc in snap.docs) {
        final data = Map<String, dynamic>.from(doc.data());
        data['id'] = doc.id;
        _localDb.set('monthly_bills', doc.id, data);
        if (yearMonthFilter != null && yearMonthFilter.isNotEmpty) {
          final ym = (data['yearMonth'] ?? '').toString();
          if (ym == yearMonthFilter || ym.contains(yearMonthFilter)) {
            bills.add(MonthlyBillModel.fromMap(data, doc.id));
          }
        } else {
          bills.add(MonthlyBillModel.fromMap(data, doc.id));
        }
      }
      bills.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return bills;
    });
  }

  /// Live Cloud Stream of bills for a customer
  Stream<List<MonthlyBillModel>> getCustomerBillsStream(String customerId) {
    if (FirebaseAuth.instance.currentUser == null) {
      FirebaseAuth.instance.signInAnonymously().ignore();
    }

    return _firestore
        .collection('monthly_bills')
        .where('customerId', isEqualTo: customerId)
        .snapshots()
        .map((snap) {
      final bills = <MonthlyBillModel>[];
      for (final doc in snap.docs) {
        final data = Map<String, dynamic>.from(doc.data());
        data['id'] = doc.id;
        _localDb.set('monthly_bills', doc.id, data);
        bills.add(MonthlyBillModel.fromMap(data, doc.id));
      }
      bills.sort((a, b) => b.yearMonth.compareTo(a.yearMonth));
      return bills;
    });
  }

  /// Sync latest customer bills from Cloud Firestore
  Future<void> refreshCustomerBills(String customerId) async {
    await NetworkService.ensureCloudAuth();
    final snap = await _firestore
        .collection('monthly_bills')
        .where('customerId', isEqualTo: customerId)
        .get(const GetOptions(source: Source.server));
    final serverIds = snap.docs.map((d) => d.id).toSet();
    for (final doc in snap.docs) {
      await _localDb.set('monthly_bills', doc.id, doc.data());
    }
    for (final l in _localDb.query('monthly_bills', where: (b) => b['customerId'] == customerId)) {
      final lId = (l['id'] ?? '').toString();
      if (lId.isNotEmpty && !serverIds.contains(lId)) {
        await _localDb.delete('monthly_bills', lId);
      }
    }
  }

  /// Sync owner bills from Cloud Firestore
  Future<void> syncOwnerBillsFromCloud(String ownerId) async {
    await NetworkService.ensureCloudAuth();
    final snap = await _firestore
        .collection('monthly_bills')
        .where('ownerId', isEqualTo: ownerId)
        .get(const GetOptions(source: Source.server));
    final serverIds = snap.docs.map((d) => d.id).toSet();
    for (final doc in snap.docs) {
      await _localDb.set('monthly_bills', doc.id, doc.data());
    }
    for (final l in _localDb.query('monthly_bills', where: (b) => b['ownerId'] == ownerId)) {
      final lId = (l['id'] ?? '').toString();
      if (lId.isNotEmpty && !serverIds.contains(lId)) {
        await _localDb.delete('monthly_bills', lId);
      }
    }
  }
}
