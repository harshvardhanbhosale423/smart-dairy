import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/localization/app_localizations.dart';
import '../../../core/localization/locale_provider.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../../core/utils/date_formatter.dart';
import '../../../core/widgets/metric_card.dart';
import '../../../core/services/local_database_service.dart';
import '../../../core/services/network_service.dart';
import '../../auth/providers/auth_provider.dart';
import '../../customers/models/customer_model.dart';
import '../../billing/models/monthly_bill_model.dart';
import '../../milk_entry/models/milk_entry_model.dart';
import '../../payments/screens/upi_payment_screen.dart';
import '../../../core/services/app_launcher.dart';
import 'package:printing/printing.dart';
import '../../../core/services/pdf_service.dart';
import '../../milk_entry/repositories/milk_entry_repository.dart';
import '../../settings/models/dairy_settings_model.dart';
import '../../payments/models/payment_model.dart';
import '../../notifications/screens/notifications_screen.dart';

class CustomerHomeScreen extends StatefulWidget {
  final Function(int)? onNavigateTab;

  const CustomerHomeScreen({super.key, this.onNavigateTab});

  @override
  State<CustomerHomeScreen> createState() => _CustomerHomeScreenState();
}

class _CustomerHomeScreenState extends State<CustomerHomeScreen> {
  CustomerModel? _customer;
  MonthlyBillModel? _latestBill;
  MilkEntryModel? _lastMilkEntry;
  String _ownerUpiId = '';
  String _dairyName = 'Smart Dairy';
  String _ownerName = '';
  String _ownerPhone = '';
  bool _isLoading = true;
  StreamSubscription? _custSub;
  StreamSubscription? _billsSub;

  @override
  void initState() {
    super.initState();
    _loadCustomerData();
  }

  @override
  void dispose() {
    _custSub?.cancel();
    _billsSub?.cancel();
    super.dispose();
  }

  void _openStatementMonthDialog() {
    if (_customer == null) return;
    int selectedMonth = DateTime.now().month;
    int selectedYear = DateTime.now().year;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Row(
            children: const [
              Icon(Icons.picture_as_pdf_rounded, color: AppColors.darkGreen),
              SizedBox(width: 8),
              Text('मासिक खाते स्टेटमेंट PDF', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('ग्राहक: ${_customer!.name}', style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 14),
              const Text('महिना निवडा (Select Month):', style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
              const SizedBox(height: 6),
              DropdownButtonFormField<int>(
                value: selectedMonth,
                decoration: InputDecoration(
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                ),
                items: List.generate(12, (i) {
                  final m = i + 1;
                  final name = DateFormatter.marathiMonths[i];
                  return DropdownMenuItem(value: m, child: Text('$name ($m)'));
                }),
                onChanged: (val) {
                  if (val != null) setDialogState(() => selectedMonth = val);
                },
              ),
              const SizedBox(height: 12),
              const Text('वर्ष (Year):', style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
              const SizedBox(height: 6),
              DropdownButtonFormField<int>(
                value: selectedYear,
                decoration: InputDecoration(
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                ),
                items: [selectedYear - 1, selectedYear, selectedYear + 1].map((y) {
                  return DropdownMenuItem(value: y, child: Text(y.toString()));
                }).toList(),
                onChanged: (val) {
                  if (val != null) setDialogState(() => selectedYear = val);
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('रद्द करा'),
            ),
            ElevatedButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                _downloadCustomerStatementPdf(selectedYear, selectedMonth);
              },
              icon: const Icon(Icons.download_rounded, size: 16),
              label: const Text('PDF पहा / डाऊनलोड करा'),
              style: ElevatedButton.styleFrom(backgroundColor: AppColors.darkGreen),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _downloadCustomerStatementPdf(int year, int month) async {
    if (_customer == null) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('मासिक खाते स्टेटमेंट PDF तयार होत आहे... 📄'), duration: Duration(seconds: 1)),
    );

    try {
      final entries = await MilkEntryRepository().getCustomerEntriesForMonth(
        customerId: _customer!.id,
        year: year,
        month: month,
      );

      final localDb = LocalDatabaseService();
      final paymentList = localDb.query('payments', where: (p) {
        if (p['customerId'] != _customer!.id) return false;
        final dateVal = p['paymentDate'];
        DateTime? d;
        if (dateVal is Timestamp) {
          d = dateVal.toDate();
        } else if (dateVal is DateTime) {
          d = dateVal;
        } else if (dateVal is String) {
          d = DateTime.tryParse(dateVal);
        }
        if (d == null) return false;
        return d.year == year && d.month == month;
      });

      final payments = paymentList.map((d) => PaymentModel.fromMap(d, (d['id'] ?? '').toString())).toList();

      final thisMonthCharges = entries.fold<double>(0.0, (s, e) => s + e.totalAmount);
      final thisMonthPayments = payments.fold<double>(0.0, (s, p) => s + p.amount);
      final opening = _customer!.currentBalance - thisMonthCharges + thisMonthPayments;

      final dairyMap = localDb.get('dairy_profiles', _customer!.ownerId) ?? {};
      final dairy = DairySettingsModel.fromMap(dairyMap, _customer!.ownerId);

      final file = await PdfService.generateCustomerMonthlyStatementPdf(
        customer: _customer!,
        dairy: dairy,
        year: year,
        month: month,
        monthEntries: entries,
        monthPayments: payments,
        previousBalance: opening > 0 ? opening : 0.0,
      );

      await Printing.sharePdf(bytes: await file.readAsBytes(), filename: 'My_Statement_${_customer!.name}_$year-$month.pdf');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('स्टेटमेंट तयार करताना त्रुटी: $e'), backgroundColor: AppColors.error),
        );
      }
    }
  }

  Future<void> _loadCustomerData() async {
    final user = context.read<AuthProvider>().currentUser;
    if (user == null || user.customerId == null) {
      if (mounted) setState(() => _isLoading = false);
      return;
    }

    final localDb = LocalDatabaseService();
    final db = FirebaseFirestore.instance;

    try {
      await NetworkService.ensureCloudAuth();

      // 1. Fetch Customer Record directly from Cloud Firestore
      final custDoc = await db
          .collection('customers')
          .doc(user.customerId!)
          .get(const GetOptions(source: Source.server));

      if (custDoc.exists && custDoc.data() != null) {
        final custData = custDoc.data()!;
        await localDb.set('customers', custDoc.id, custData);
        _customer = CustomerModel.fromMap(custData, custDoc.id);

        // 2. Fetch Dairy Profile info
        final dairyOwnerId = _customer!.ownerId.isNotEmpty
            ? _customer!.ownerId
            : (user.dairyId ?? '');
        if (dairyOwnerId.isNotEmpty) {
          final dairyDoc = await db
              .collection('dairy_profiles')
              .doc(dairyOwnerId)
              .get(const GetOptions(source: Source.server));
          if (dairyDoc.exists && dairyDoc.data() != null) {
            final d = dairyDoc.data()!;
            await localDb.set('dairy_profiles', dairyOwnerId, d);
            _ownerUpiId = (d['ownerUpiId'] ?? '').toString();
            _dairyName = (d['dairyName'] ?? 'Smart Dairy').toString();
            _ownerName = (d['ownerName'] ?? d['name'] ?? '').toString();
            _ownerPhone = (d['ownerPhone'] ?? '').toString();
          }
        }

        // 3. Fetch Bills from Cloud (sync & purge deleted)
        final billSnap = await db
            .collection('monthly_bills')
            .where('customerId', isEqualTo: _customer!.id)
            .get(const GetOptions(source: Source.server));

        final serverBillIds = billSnap.docs.map((d) => d.id).toSet();
        for (final l in localDb.query('monthly_bills', where: (b) => b['customerId'] == _customer!.id)) {
          final lId = (l['id'] ?? '').toString();
          if (lId.isNotEmpty && !serverBillIds.contains(lId)) {
            await localDb.delete('monthly_bills', lId);
          }
        }

        if (billSnap.docs.isNotEmpty) {
          final cloudBills = billSnap.docs
              .map((d) => MonthlyBillModel.fromMap(d.data(), d.id))
              .toList();
          cloudBills.sort((a, b) => b.yearMonth.compareTo(a.yearMonth));
          _latestBill = cloudBills.firstWhere(
            (b) => b.isPartial || b.isUnpaid,
            orElse: () => cloudBills.first,
          );
          for (final b in billSnap.docs) {
            await localDb.set('monthly_bills', b.id, b.data());
          }
        } else {
          _latestBill = null;
        }

        // 4. Fetch Milk Entries from Cloud (without composite index requirement)
        final entrySnap = await db
            .collection('milk_entries')
            .where('customerId', isEqualTo: _customer!.id)
            .get(const GetOptions(source: Source.server));

        final cloudEntries = entrySnap.docs.map((d) {
          localDb.set('milk_entries', d.id, d.data());
          return MilkEntryModel.fromMap(d.data(), d.id);
        }).toList();
        cloudEntries.sort((a, b) => b.date.compareTo(a.date));
        _lastMilkEntry = cloudEntries.isNotEmpty ? cloudEntries.first : null;

        // 5. Fetch Payments from Cloud for accurate statement & notifications
        final paySnap = await db
            .collection('payments')
            .where('customerId', isEqualTo: _customer!.id)
            .get(const GetOptions(source: Source.server));
        for (final p in paySnap.docs) {
          await localDb.set('payments', p.id, p.data());
        }

        // 6. Setup live real-time Firestore listeners
        _custSub?.cancel();
        _custSub = db.collection('customers').doc(user.customerId!).snapshots().listen((snap) {
          if (snap.exists && snap.data() != null && mounted) {
            localDb.set('customers', snap.id, snap.data()!);
            setState(() {
              _customer = CustomerModel.fromMap(snap.data()!, snap.id);
            });
          }
        });

        _billsSub?.cancel();
        _billsSub = db
            .collection('monthly_bills')
            .where('customerId', isEqualTo: user.customerId!)
            .snapshots()
            .listen((snap) {
          if (mounted) {
            if (snap.docs.isEmpty) {
              setState(() => _latestBill = null);
              return;
            }
            final cloudBills = snap.docs.map((d) => MonthlyBillModel.fromMap(d.data(), d.id)).toList();
            cloudBills.sort((a, b) => b.yearMonth.compareTo(a.yearMonth));
            setState(() {
              _latestBill = cloudBills.firstWhere(
                (b) => b.isPartial || b.isUnpaid,
                orElse: () => cloudBills.first,
              );
            });
          }
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString()), backgroundColor: AppColors.error),
        );
      }
    }

    if (mounted) setState(() => _isLoading = false);
  }

  void _callOwner() async {
    if (_ownerPhone.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('डेअरी मालकाचा फोन नंबर उपलब्ध नाही'), backgroundColor: AppColors.warning),
      );
      return;
    }
    await AppLauncher.makePhoneCall(context, _ownerPhone);
  }

  void _whatsappOwner() async {
    if (_ownerPhone.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('डेअरी मालकाचा व्हॉट्सअ‍ॅप नंबर उपलब्ध नाही'), backgroundColor: AppColors.warning),
      );
      return;
    }
    await AppLauncher.openWhatsApp(
      context: context,
      phone: _ownerPhone,
      message: 'नमस्कार, मी ${_customer?.name ?? 'ग्राहक'} बोलत आहे (Smart Dairy).',
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final localeProvider = context.watch<LocaleProvider>();

    if (_isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final balanceDue = _customer?.currentBalance ?? 0.0;
    final hasDue = balanceDue > 0;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_dairyName, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            if (_ownerName.isNotEmpty)
              Text(
                'मालक: $_ownerName',
                style: const TextStyle(fontSize: 11, color: Colors.white70),
              ),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.notifications_rounded, color: AppColors.pureWhite),
            tooltip: 'सूचना (Notifications)',
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const NotificationsScreen(isOwner: false)),
              );
            },
          ),
          TextButton.icon(
            onPressed: () => localeProvider.toggleLocale(),
            icon: const Icon(Icons.language, size: 16, color: AppColors.pureWhite),
            label: Text(
              localeProvider.isMarathi ? 'English' : 'मराठी',
              style: const TextStyle(color: AppColors.pureWhite, fontWeight: FontWeight.bold, fontSize: 13),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loadCustomerData,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadCustomerData,
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Welcome card
            Text(
              'Namaskar, ${_customer?.name ?? "Customer"}! 🙏',
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 4),
            Text(
              'Welcome to your personal dairy account / आपले दूध खाते',
              style: TextStyle(fontSize: 12, color: isDark ? AppColors.textLight : AppColors.textMuted),
            ),

            const SizedBox(height: 16),

            // Current Outstanding Balance & Pay Now Card
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: hasDue
                      ? [AppColors.darkGreen, AppColors.primaryGreen]
                      : [AppColors.primaryGreen, AppColors.lightGreen],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: AppColors.darkGreen.withOpacity(0.25),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Column(
                children: [
                  Text(
                    hasDue ? 'Total Outstanding Balance / येणे बाकी' : 'Account Balance / सर्व बिले पूर्ण',
                    style: TextStyle(color: AppColors.pureWhite.withOpacity(0.9), fontSize: 13),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    CurrencyFormatter.format(balanceDue.abs()),
                    style: const TextStyle(
                      fontSize: 34,
                      fontWeight: FontWeight.bold,
                      color: AppColors.pureWhite,
                      letterSpacing: -0.5,
                    ),
                  ),
                  const SizedBox(height: 16),
                  if (hasDue)
                    ElevatedButton.icon(
                      onPressed: () {
                        if (_customer != null) {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => UpiPaymentScreen(
                                customer: _customer!,
                                bill: _latestBill,
                                payableAmount: balanceDue,
                                ownerUpiId: _ownerUpiId,
                                dairyName: _dairyName,
                              ),
                            ),
                          );
                        }
                      },
                      icon: const Icon(Icons.qr_code_rounded, size: 18),
                      label: Text(context.tr('pay_now')),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.goldenYellow,
                        foregroundColor: AppColors.cowBlack,
                        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                        textStyle: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                      ),
                    )
                  else
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: const [
                        Icon(Icons.check_circle_rounded, color: AppColors.pureWhite, size: 18),
                        SizedBox(width: 6),
                        Text(
                          'No pending dues / कोणतीही बाकी शिल्लक नाही',
                          style: TextStyle(color: AppColors.pureWhite, fontWeight: FontWeight.bold, fontSize: 12),
                        ),
                      ],
                    ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _openStatementMonthDialog,
                      icon: const Icon(Icons.picture_as_pdf_rounded, size: 16, color: AppColors.pureWhite),
                      label: const Text(
                        'माझे मासिक खाते स्टेटमेंट PDF',
                        style: TextStyle(color: AppColors.pureWhite, fontWeight: FontWeight.bold, fontSize: 13),
                      ),
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: AppColors.pureWhite, width: 1.5),
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 20),

            // 4 Quick Metrics
            GridView.count(
              crossAxisCount: 2,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12,
              childAspectRatio: 1.25,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              children: [
                MetricCard(
                  title: 'Daily Milk Quota',
                  value: '${_customer?.dailyTotalQuota.toStringAsFixed(1) ?? "0"} Litres',
                  subtitle: 'M: ${_customer?.morningQuota ?? 0}L | E: ${_customer?.eveningQuota ?? 0}L',
                  icon: Icons.water_drop_rounded,
                  iconColor: AppColors.darkGreen,
                ),
                MetricCard(
                  title: 'Applicable Rate',
                  value: '₹${_customer?.milkRate.toStringAsFixed(0) ?? "60"} / L',
                  subtitle: 'Pure Cow Milk',
                  icon: Icons.currency_rupee_rounded,
                  iconColor: AppColors.goldenYellow,
                ),
                MetricCard(
                  title: 'This Month Milk',
                  value: '${_latestBill?.totalMilkLitres.toStringAsFixed(1) ?? "0"} L',
                  subtitle: DateFormatter.formatMonthYear(DateTime.now()),
                  icon: Icons.calendar_month_rounded,
                  iconColor: AppColors.lightGreen,
                  onTap: () {
                    if (widget.onNavigateTab != null) widget.onNavigateTab!(1);
                  },
                ),
                MetricCard(
                  title: 'Current Bill Status',
                  value: _latestBill != null
                      ? (_latestBill!.isPaid
                          ? 'PAID'
                          : (_latestBill!.isPartial ? 'PARTIAL' : 'UNPAID'))
                      : 'No Bill',
                  subtitle: _latestBill != null
                      ? (_latestBill!.isPaid
                          ? 'पूर्ण भरले'
                          : (_latestBill!.isPartial
                              ? 'बाकी: ${CurrencyFormatter.format(_latestBill!.finalPayable)}'
                              : CurrencyFormatter.format(_latestBill!.finalPayable)))
                      : '0.00',
                  icon: Icons.receipt_long_rounded,
                  iconColor: _latestBill?.isPaid == true
                      ? AppColors.success
                      : (_latestBill?.isPartial == true ? AppColors.goldenYellow : AppColors.error),
                  onTap: () {
                    if (widget.onNavigateTab != null) widget.onNavigateTab!(2);
                  },
                ),
              ],
            ),

            const SizedBox(height: 20),

            // Last Milk Delivery Box
            if (_lastMilkEntry != null) ...[
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: isDark ? AppColors.darkCard : AppColors.pureWhite,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: AppColors.dividerColor.withOpacity(0.6)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Last Milk Delivery / शेवटचे दूध वाटप',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                        ),
                        Text(
                          DateFormatter.formatDate(_lastMilkEntry!.date),
                          style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
                        ),
                      ],
                    ),
                    const Divider(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          _lastMilkEntry!.isZeroMilk
                              ? 'Delivery Holiday / दूध दिले नाही'
                              : 'Morning: ${_lastMilkEntry!.morningQty}L | Evening: ${_lastMilkEntry!.eveningQty}L',
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                        Text(
                          _lastMilkEntry!.isZeroMilk ? '0L' : '${_lastMilkEntry!.totalQty} Litres',
                          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: AppColors.darkGreen),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
            ],

            // Contact Dairy Owner Box
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: isDark ? AppColors.darkCard : AppColors.softLightGreen.withOpacity(0.3),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.primaryGreen.withOpacity(0.3)),
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    backgroundColor: AppColors.darkGreen,
                    child: const Icon(Icons.person_rounded, color: AppColors.pureWhite, size: 20),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_dairyName, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                        Text('Phone: $_ownerPhone', style: const TextStyle(fontSize: 12, color: AppColors.textMuted)),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.call_rounded, color: AppColors.darkGreen),
                    onPressed: _callOwner,
                    tooltip: 'Call Dairy Owner',
                  ),
                  IconButton(
                    icon: const Icon(Icons.chat_rounded, color: AppColors.lightGreen),
                    onPressed: _whatsappOwner,
                    tooltip: 'WhatsApp Dairy Owner',
                  ),
                ],
              ),
            ),

            const SizedBox(height: 32),
          ],
        ),
      ),
    ),
  );
}
}

