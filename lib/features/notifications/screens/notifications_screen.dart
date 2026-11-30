import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/localization/app_localizations.dart';
import '../../../core/services/local_database_service.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../../core/utils/date_formatter.dart';
import '../../../core/widgets/empty_state_widget.dart';
import '../../auth/models/user_model.dart';
import '../../auth/providers/auth_provider.dart';
import '../../billing/models/monthly_bill_model.dart';
import '../../payments/screens/upi_payment_screen.dart';
import '../../customers/repositories/customer_repository.dart';

class NotificationsScreen extends StatelessWidget {
  final bool isOwner;

  const NotificationsScreen({super.key, this.isOwner = true});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final auth = context.watch<AuthProvider>();
    final user = auth.currentUser;

    return Scaffold(
      appBar: AppBar(
        title: const Text('सूचना (Notifications)'),
      ),
      body: isOwner
          ? _buildOwnerNotifications(context, auth, user, isDark)
          : _buildCustomerNotifications(context, auth, user, isDark),
    );
  }

  Widget _buildOwnerNotifications(
    BuildContext context,
    AuthProvider auth,
    UserModel? user,
    bool isDark,
  ) {
    final pending = auth.pendingApprovals;
    final localDb = LocalDatabaseService();
    final ownerId = user?.uid ?? '';

    // Recent payments
    final recentPayments = localDb.query('payments', where: (p) => p['ownerId'] == ownerId);
    recentPayments.sort((a, b) => (b['paymentDate'] ?? '').toString().compareTo((a['paymentDate'] ?? '').toString()));
    final topPayments = recentPayments.take(5).toList();

    final hasAny = pending.isNotEmpty || topPayments.isNotEmpty;

    if (!hasAny) {
      return const EmptyStateWidget(
        title: 'सध्या कोणतीही नवीन सूचना नाही',
        message: 'सर्व ग्राहक मंजुऱ्या आणि पेमेंट सूचना अद्ययावत आहेत.\nNo pending notifications.',
        icon: Icons.notifications_none_rounded,
      );
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // 1. Pending Approvals Section
        if (pending.isNotEmpty) ...[
          _sectionHeader(
            title: 'नवीन ग्राहक मंजुरी विनंत्या (${pending.length})',
            color: AppColors.error,
            icon: Icons.person_add_alt_1_rounded,
          ),
          const SizedBox(height: 8),
          ...pending.map((req) => _buildApprovalCard(context, auth, req, isDark)),
          const SizedBox(height: 16),
        ],

        // 2. Recent Payments Received
        if (topPayments.isNotEmpty) ...[
          _sectionHeader(
            title: 'अलिकडील जमा पेमेंट्स (Recent Payments)',
            color: AppColors.success,
            icon: Icons.payments_rounded,
          ),
          const SizedBox(height: 8),
          ...topPayments.map((p) => _buildPaymentCard(p, isDark)),
        ],
      ],
    );
  }

  Widget _buildCustomerNotifications(
    BuildContext context,
    AuthProvider auth,
    UserModel? user,
    bool isDark,
  ) {
    final customerId = user?.customerId;
    if (customerId == null) {
      return const EmptyStateWidget(
        title: 'सूचना उपलब्ध नाहीत',
        message: 'ग्राहक खाते जोडलेले नाही.',
        icon: Icons.notifications_none_rounded,
      );
    }

    final localDb = LocalDatabaseService();
    final bills = localDb.query('monthly_bills', where: (b) => b['customerId'] == customerId);
    final pendingBills = bills.where((b) {
      final st = (b['status'] ?? '').toString().toUpperCase();
      return st == 'UNPAID' || st.contains('PARTIAL');
    }).toList();

    final recentEntries = localDb.query('milk_entries', where: (e) => e['customerId'] == customerId);
    recentEntries.sort((a, b) => (b['date'] ?? '').toString().compareTo((a['date'] ?? '').toString()));
    final latestEntry = recentEntries.isNotEmpty ? recentEntries.first : null;

    final hasAny = pendingBills.isNotEmpty || latestEntry != null;

    if (!hasAny) {
      return const EmptyStateWidget(
        title: 'सध्या कोणतीही नवीन सूचना नाही',
        message: 'आपली सर्व बिले व दुधाच्या नोंदी अद्ययावत आहेत.\nNo pending notices.',
        icon: Icons.notifications_none_rounded,
      );
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // 1. Pending Bill Alert
        if (pendingBills.isNotEmpty) ...[
          _sectionHeader(
            title: 'मासिक बिल सूचना (Pending Dues)',
            color: AppColors.warning,
            icon: Icons.receipt_long_rounded,
          ),
          const SizedBox(height: 8),
          ...pendingBills.map((b) => _buildCustomerBillNotice(context, b, isDark)),
          const SizedBox(height: 16),
        ],

        // 2. Latest Milk Delivery Notice
        if (latestEntry != null) ...[
          _sectionHeader(
            title: 'शेवटचे दूध वाटप नोंद (Milk Delivery)',
            color: AppColors.darkGreen,
            icon: Icons.water_drop_rounded,
          ),
          const SizedBox(height: 8),
          _buildMilkEntryNotice(latestEntry, isDark),
        ],
      ],
    );
  }

  Widget _sectionHeader({
    required String title,
    required Color color,
    required IconData icon,
  }) {
    return Row(
      children: [
        Icon(icon, color: color, size: 18),
        const SizedBox(width: 8),
        Text(
          title,
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: color),
        ),
      ],
    );
  }

  Widget _buildApprovalCard(
    BuildContext context,
    AuthProvider auth,
    UserModel req,
    bool isDark,
  ) {
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  req.name,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.amber.shade100,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    'मंजुरी प्रलंबित',
                    style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.amber.shade900),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'मोबाईल: ${req.phone} | पत्ता: ${req.address ?? "-"}',
              style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
            ),
            Text(
              'दूध कोटा: सकाळ ${req.morningQuota ?? 1.0}L | सायं ${req.eveningQuota ?? 1.0}L',
              style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                OutlinedButton(
                  onPressed: () async {
                    await auth.rejectCustomer(req.uid);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('नोंदणी विनंती नाकारली'), backgroundColor: AppColors.error),
                      );
                    }
                  },
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.error,
                    side: const BorderSide(color: AppColors.error),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  ),
                  child: const Text('नाकारा (Reject)'),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: () async {
                    await auth.approveCustomer(req.uid);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('ग्राहक खाते मंजूर झाले!'), backgroundColor: AppColors.success),
                      );
                    }
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.darkGreen,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  ),
                  child: const Text('मंजूर करा (Approve)'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPaymentCard(Map<String, dynamic> p, bool isDark) {
    final amt = (p['amount'] ?? 0.0).toDouble();
    final method = (p['paymentMethod'] ?? 'UPI').toString();
    final name = (p['customerName'] ?? 'ग्राहक').toString();
    final ref = (p['transactionRef'] ?? '').toString();

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: AppColors.softLightGreen,
          child: const Icon(Icons.arrow_downward_rounded, color: AppColors.success, size: 20),
        ),
        title: Text(name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
        subtitle: Text(
          '$method जमा • Ref: ${ref.isNotEmpty ? ref : "-"}',
          style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
        ),
        trailing: Text(
          '+ ${CurrencyFormatter.format(amt)}',
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: AppColors.success),
        ),
      ),
    );
  }

  Widget _buildCustomerBillNotice(
    BuildContext context,
    Map<String, dynamic> b,
    bool isDark,
  ) {
    final payable = (b['finalPayable'] ?? 0.0).toDouble();
    final paid = (b['paidAmount'] ?? 0.0).toDouble();
    final ym = (b['yearMonth'] ?? '').toString();
    final st = (b['status'] ?? 'UNPAID').toString();
    final isPartial = st.contains('PARTIAL');

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'मासिक बिल: $ym',
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: isPartial ? AppColors.goldLight : AppColors.error.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    isPartial ? 'अंशतः भरले (PARTIAL)' : 'थकित (UNPAID)',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: isPartial ? AppColors.warning : AppColors.error,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              isPartial
                  ? 'भरलेली रक्कम: ${CurrencyFormatter.format(paid)} | बाकी: ${CurrencyFormatter.format(payable)}'
                  : 'एकूण देय बाकी: ${CurrencyFormatter.format(payable)}',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMilkEntryNotice(Map<String, dynamic> e, bool isDark) {
    final totalQty = (e['totalQty'] ?? 0.0).toDouble();
    final morning = (e['morningQty'] ?? 0.0).toDouble();
    final evening = (e['eveningQty'] ?? 0.0).toDouble();
    final totalAmount = (e['totalAmount'] ?? 0.0).toDouble();

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: AppColors.softLightGreen,
          child: const Icon(Icons.water_drop_rounded, color: AppColors.darkGreen, size: 20),
        ),
        title: Text(
          'एकूण दूध वाटप: ${totalQty.toStringAsFixed(1)} Litres',
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
        ),
        subtitle: Text(
          'सकाळ: ${morning.toStringAsFixed(1)}L | संध्याकाळ: ${evening.toStringAsFixed(1)}L',
          style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
        ),
        trailing: Text(
          CurrencyFormatter.format(totalAmount),
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: AppColors.darkGreen),
        ),
      ),
    );
  }
}
