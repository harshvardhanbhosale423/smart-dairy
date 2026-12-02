import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:printing/printing.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/localization/app_localizations.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../../core/utils/date_formatter.dart';
import '../../../core/widgets/confirmation_dialog.dart';
import '../models/customer_model.dart';
import '../providers/customer_provider.dart';
import 'add_edit_customer_screen.dart';
import '../../ledger/screens/customer_ledger_screen.dart';
import '../../milk_entry/repositories/milk_entry_repository.dart';
import '../../milk_entry/models/milk_entry_model.dart';
import '../../milk_entry/screens/daily_milk_entry_screen.dart';
import '../../payments/models/payment_model.dart';
import '../../payments/screens/record_payment_screen.dart';
import '../../settings/models/dairy_settings_model.dart';
import '../../../core/services/app_launcher.dart';
import '../../../core/services/local_database_service.dart';
import '../../../core/services/pdf_service.dart';
import '../../../core/services/whatsapp_service.dart';
import '../../auth/providers/auth_provider.dart';

class CustomerDetailScreen extends StatelessWidget {
  final CustomerModel customer;

  const CustomerDetailScreen({super.key, required this.customer});

  void _call(BuildContext context, String phone) async {
    await AppLauncher.makePhoneCall(context, phone);
  }

  void _whatsapp(BuildContext context, CustomerModel customer) async {
    final user = context.read<AuthProvider>().currentUser;
    final localDb = LocalDatabaseService();
    final profile = user != null ? localDb.get('dairy_profiles', user.uid) : null;
    final dairyName = (profile?['dairyName'] ?? user?.name ?? 'Smart Dairy').toString();
    final ownerUpi = (profile?['ownerUpiId'] ?? '').toString();
    final ownerPhone = (profile?['dairyPhone'] ?? user?.phone ?? '').toString();

    final message = WhatsAppService.formatCustomerStatementMessage(
      customer: customer,
      dairyName: dairyName,
      ownerPhone: ownerPhone,
      ownerUpiId: ownerUpi,
    );

    await AppLauncher.openWhatsApp(
      context: context,
      phone: customer.phone,
      message: message,
    );
  }

  void _deleteCustomer(BuildContext context, CustomerModel customer) async {
    final confirm = await ConfirmationDialog.show(
      context,
      title: 'ग्राहक हटवायचा आहे का? (Delete Customer?)',
      message: 'तुम्हाला खात्री आहे का? तुम्ही \'${customer.name}\' या ग्राहकाचे खाते व नोंदी कायमच्या हटवू इच्छिता का?\n\nही क्रिया पूर्ववत करता येणार नाही.',
      confirmText: 'होय, ग्राहक हटवा',
    );

    if (confirm == true && context.mounted) {
      try {
        await context.read<CustomerProvider>().deleteCustomer(customer);
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('${customer.name} ग्राहक यशस्वीरित्या हटवला! 🗑️'),
              backgroundColor: AppColors.success,
            ),
          );
          Navigator.pop(context);
        }
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('ग्राहक हटवताना त्रुटी: $e'),
              backgroundColor: AppColors.error,
            ),
          );
        }
      }
    }
  }

  void _openStatementMonthDialog(BuildContext context, CustomerModel customer) {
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
              Text('मासिक स्टेटमेंट PDF', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('ग्राहक: ${customer.name}', style: const TextStyle(fontWeight: FontWeight.bold)),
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
                _downloadStatementPdf(context, customer, selectedYear, selectedMonth);
              },
              icon: const Icon(Icons.download_rounded, size: 16),
              label: const Text('PDF तयार करा'),
              style: ElevatedButton.styleFrom(backgroundColor: AppColors.darkGreen),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _downloadStatementPdf(BuildContext context, CustomerModel customer, int year, int month) async {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('मासिक खाते स्टेटमेंट PDF तयार होत आहे... 📄'), duration: Duration(seconds: 1)),
    );

    try {
      final entries = await MilkEntryRepository().getCustomerEntriesForMonth(
        customerId: customer.id,
        year: year,
        month: month,
      );

      final localDb = LocalDatabaseService();
      final paymentList = localDb.query('payments', where: (p) {
        if (p['customerId'] != customer.id) return false;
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
      final opening = customer.currentBalance - thisMonthCharges + thisMonthPayments;

      final user = context.read<AuthProvider>().currentUser;
      final dairyMap = localDb.get('dairy_profiles', customer.ownerId) ??
          (user != null ? localDb.get('dairy_profiles', user.uid) : null);
      final dairy = DairySettingsModel.fromMap(dairyMap ?? {}, customer.ownerId);

      final file = await PdfService.generateCustomerMonthlyStatementPdf(
        customer: customer,
        dairy: dairy,
        year: year,
        month: month,
        monthEntries: entries,
        monthPayments: payments,
        previousBalance: opening > 0 ? opening : 0.0,
      );

      await Printing.sharePdf(bytes: await file.readAsBytes(), filename: 'Statement_${customer.name}_$year-$month.pdf');
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('स्टेटमेंट PDF तयार करताना त्रुटी: $e'), backgroundColor: AppColors.error),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final customerProvider = context.watch<CustomerProvider>();
    final currentCustomer = customerProvider.allCustomers.firstWhere(
      (c) => c.id == customer.id,
      orElse: () => customer,
    );

    final hasDue = currentCustomer.currentBalance > 0;
    final isAdvance = currentCustomer.currentBalance < 0;

    return Scaffold(
      appBar: AppBar(
        title: Text(currentCustomer.name),
        actions: [
          IconButton(
            icon: const Icon(Icons.picture_as_pdf_rounded),
            tooltip: 'मासिक स्टेटमेंट PDF',
            onPressed: () => _openStatementMonthDialog(context, currentCustomer),
          ),
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: 'रिफ्रेश करा',
            onPressed: () {
              final user = context.read<AuthProvider>().currentUser;
              if (user != null) {
                context.read<CustomerProvider>().listenToCustomers(user.uid);
              }
            },
          ),
          IconButton(
            icon: const Icon(Icons.edit_rounded),
            tooltip: context.tr('edit'),
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => AddEditCustomerScreen(customer: currentCustomer)),
              );
            },
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline_rounded, color: Colors.redAccent),
            tooltip: 'ग्राहक हटवा (Delete)',
            onPressed: () => _deleteCustomer(context, currentCustomer),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          final user = context.read<AuthProvider>().currentUser;
          if (user != null) {
            context.read<CustomerProvider>().listenToCustomers(user.uid);
          }
        },
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16.0),
          child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Outstanding Balance Banner
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: hasDue
                      ? [AppColors.error.withOpacity(0.85), AppColors.error]
                      : [AppColors.darkGreen, AppColors.primaryGreen],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(18),
                boxShadow: [
                  BoxShadow(
                    color: (hasDue ? AppColors.error : AppColors.darkGreen).withOpacity(0.2),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Column(
                children: [
                  Text(
                    isAdvance ? 'Advance Balance / जमा रक्कम' : context.tr('current_balance'),
                    style: TextStyle(
                      color: AppColors.pureWhite.withOpacity(0.9),
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    CurrencyFormatter.format(currentCustomer.currentBalance.abs()),
                    style: const TextStyle(
                      color: AppColors.pureWhite,
                      fontSize: 32,
                      fontWeight: FontWeight.bold,
                      letterSpacing: -0.5,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      ElevatedButton.icon(
                        onPressed: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => RecordPaymentScreen(preSelectedCustomer: currentCustomer),
                            ),
                          );
                        },
                        icon: const Icon(Icons.payment_rounded, size: 16),
                        label: Text(context.tr('record_payment')),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.pureWhite,
                          foregroundColor: hasDue ? AppColors.error : AppColors.darkGreen,
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                          textStyle: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                        ),
                      ),
                      const SizedBox(width: 12),
                      OutlinedButton.icon(
                        onPressed: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => CustomerLedgerScreen(customer: currentCustomer),
                            ),
                          );
                        },
                        icon: const Icon(Icons.menu_book_rounded, size: 16, color: AppColors.pureWhite),
                        label: Text(context.tr('ledger'), style: const TextStyle(color: AppColors.pureWhite)),
                        style: OutlinedButton.styleFrom(
                          side: const BorderSide(color: AppColors.pureWhite, width: 1.5),
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: () => _openStatementMonthDialog(context, currentCustomer),
                      icon: const Icon(Icons.picture_as_pdf_rounded, size: 16, color: AppColors.pureWhite),
                      label: const Text(
                        'मासिक खाते स्टेटमेंट PDF (Download Statement)',
                        style: TextStyle(color: AppColors.pureWhite, fontWeight: FontWeight.bold, fontSize: 13),
                      ),
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: AppColors.pureWhite, width: 1.5),
                        padding: const EdgeInsets.symmetric(vertical: 9),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // Profile info card
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: isDark ? AppColors.darkCard : AppColors.pureWhite,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.dividerColor.withOpacity(0.5)),
              ),
              child: Column(
                children: [
                  _infoRow(
                    icon: Icons.phone_android_rounded,
                    label: context.tr('phone_number'),
                    value: currentCustomer.phone,
                    action: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.call, color: AppColors.darkGreen, size: 18),
                          onPressed: () => _call(context, currentCustomer.phone),
                        ),
                        IconButton(
                          icon: const Icon(Icons.chat, color: AppColors.lightGreen, size: 18),
                          onPressed: () => _whatsapp(context, currentCustomer),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 16),
                  _infoRow(
                    icon: Icons.location_on_rounded,
                    label: context.tr('address'),
                    value: currentCustomer.address.isNotEmpty ? currentCustomer.address : 'Not specified',
                  ),
                  const Divider(height: 16),
                  _infoRow(
                    icon: Icons.local_drink_rounded,
                    label: 'Daily Quota',
                    value: 'Morning: ${currentCustomer.morningQuota}L | Evening: ${currentCustomer.eveningQuota}L (Total: ${currentCustomer.dailyTotalQuota}L)',
                  ),
                  const Divider(height: 16),
                  _infoRow(
                    icon: Icons.currency_rupee_rounded,
                    label: context.tr('milk_rate'),
                    value: '₹${currentCustomer.milkRate.toStringAsFixed(0)} / Litre',
                  ),
                  const Divider(height: 16),
                  _infoRow(
                    icon: Icons.calendar_today_rounded,
                    label: context.tr('joining_date'),
                    value: DateFormatter.formatShortDate(currentCustomer.joiningDate),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // App Credentials Card & WhatsApp Share
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: isDark ? AppColors.darkCard : AppColors.softCream,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.primaryGreen.withOpacity(0.4)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: const [
                      Icon(Icons.vpn_key_rounded, color: AppColors.darkGreen, size: 20),
                      SizedBox(width: 8),
                      Text(
                        'ग्राहक ॲप लॉगिन माहिती (Login Details)',
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: AppColors.darkGreen),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('युझरनेम (Username):', style: TextStyle(fontWeight: FontWeight.w500)),
                      SelectableText(
                        currentCustomer.username ?? currentCustomer.phone,
                        style: const TextStyle(fontWeight: FontWeight.bold, color: AppColors.darkGreen),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('पासवर्ड (Password):', style: TextStyle(fontWeight: FontWeight.w500)),
                      SelectableText(
                        currentCustomer.password ?? '123456',
                        style: const TextStyle(fontWeight: FontWeight.bold, color: AppColors.darkGreen),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: () {
                        final u = currentCustomer.username ?? currentCustomer.phone;
                        final p = currentCustomer.password ?? '123456';
                        final msg = 'नमस्कार ${currentCustomer.name},\nस्मार्ट डेअरी ॲपमध्ये आपले स्वागत आहे! 🥛\n\nआपले लॉगिन तपशील:\nयुझरनेम: $u\nपासवर्ड: $p\n\nॲप डाऊनलोड करा:\nhttps://github.com/harshvardhanbhosale423/smart-dairy/releases/download/v1.0.7/app-release.apk';
                        AppLauncher.openWhatsApp(
                          context: context,
                          phone: currentCustomer.phone,
                          message: msg,
                        );
                      },
                      icon: const Icon(Icons.share_rounded, color: AppColors.darkGreen, size: 18),
                      label: const Text(
                        'WhatsApp वर लॉगिन माहिती पाठवा',
                        style: TextStyle(fontWeight: FontWeight.bold, color: AppColors.darkGreen),
                      ),
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: AppColors.darkGreen),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // Customer Status Toggle & Actions
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: () async {
                      final confirm = await ConfirmationDialog.show(
                        context,
                        title: currentCustomer.isActive ? 'Pause Delivery?' : 'Resume Delivery?',
                        message: currentCustomer.isActive
                            ? 'दूध वाटप तात्पुरते थांबवायचे आहे का?'
                            : 'दूध वाटप पुन्हा सुरू करायचे आहे का?',
                        confirmText: context.tr('confirm'),
                      );
                      if (confirm == true) {
                        await customerProvider.toggleCustomerPause(currentCustomer);
                      }
                    },
                    icon: Icon(currentCustomer.isActive ? Icons.pause_circle_rounded : Icons.play_circle_rounded, size: 18),
                    label: Text(currentCustomer.isActive ? context.tr('pause_delivery') : context.tr('resume_delivery')),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: currentCustomer.isActive ? AppColors.warning : AppColors.darkGreen,
                      foregroundColor: AppColors.pureWhite,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () => _deleteCustomer(context, currentCustomer),
                icon: const Icon(Icons.delete_forever_rounded, color: AppColors.error, size: 18),
                label: const Text(
                  'ग्राहक कायमचा हटवा (Delete Customer)',
                  style: TextStyle(fontWeight: FontWeight.bold, color: AppColors.error),
                ),
                style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: AppColors.error),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ),

            const SizedBox(height: 24),

            // Recent Milk Delivery History
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Recent Milk Entries / अलीकडील दूध नोंद',
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                ),
                TextButton(
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => DailyMilkEntryScreen(preSelectedCustomer: currentCustomer),
                      ),
                    );
                  },
                  child: const Text('Add Entry'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () => _deleteCustomer(context, currentCustomer),
                icon: const Icon(Icons.delete_forever_rounded, color: AppColors.error, size: 18),
                label: const Text(
                  'ग्राहक कायमचा हटवा (Delete Customer)',
                  style: TextStyle(fontWeight: FontWeight.bold, color: AppColors.error),
                ),
                style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: AppColors.error),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ),
            const SizedBox(height: 8),

            StreamBuilder<List<MilkEntryModel>>(
              stream: MilkEntryRepository().getEntriesForCustomer(currentCustomer.id, limit: 10),
              builder: (ctx, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: Padding(padding: EdgeInsets.all(16), child: CircularProgressIndicator()));
                }
                final entries = snapshot.data ?? [];
                if (entries.isEmpty) {
                  return Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: isDark ? AppColors.darkCard : AppColors.pureWhite,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Center(
                      child: Text(
                        'No milk entries recorded yet.\nदैनिक दूध नोंद करण्यासाठी वरील बटनावर टॅप करा.',
                        style: const TextStyle(color: AppColors.textMuted, fontSize: 13),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  );
                }

                return Column(
                  children: entries.map((e) => Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      leading: CircleAvatar(
                        backgroundColor: e.isZeroMilk ? AppColors.dividerColor : AppColors.softLightGreen,
                        child: Text(
                          e.isZeroMilk ? '0L' : '${e.totalQty.toStringAsFixed(1)}L',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: e.isZeroMilk ? AppColors.textMuted : AppColors.darkGreen,
                          ),
                        ),
                      ),
                      title: Text(
                        DateFormatter.formatDate(e.date),
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                      ),
                      subtitle: Text(
                        e.isZeroMilk ? 'Holiday / No delivery' : 'M: ${e.morningQty}L | E: ${e.eveningQty}L @ ₹${e.ratePerLitre.toStringAsFixed(0)}',
                        style: const TextStyle(fontSize: 12),
                      ),
                      trailing: Text(
                        CurrencyFormatter.format(e.totalAmount),
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                      ),
                    ),
                  )).toList(),
                );
              },
            ),

            const SizedBox(height: 32),
          ],
        ),
      ),
    ),
  );
}

  Widget _infoRow({
    required IconData icon,
    required String label,
    required String value,
    Widget? action,
  }) {
    return Row(
      children: [
        Icon(icon, size: 18, color: AppColors.darkGreen),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: const TextStyle(fontSize: 11, color: AppColors.textMuted)),
              Text(value, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            ],
          ),
        ),
        if (action != null) action,
      ],
    );
  }
}

