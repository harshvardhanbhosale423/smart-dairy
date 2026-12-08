import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'local_database_service.dart';
import 'network_service.dart';

class BackupStats {
  final int customersCount;
  final int milkEntriesCount;
  final int paymentsCount;
  final int billsCount;
  final String lastBackupTime;

  BackupStats({
    required this.customersCount,
    required this.milkEntriesCount,
    required this.paymentsCount,
    required this.billsCount,
    required this.lastBackupTime,
  });
}

class BackupService {
  static final LocalDatabaseService _localDb = LocalDatabaseService();
  static FirebaseFirestore get _firestore => NetworkService.db;
  static const String _prefLastBackupKey = 'smart_dairy_last_backup_timestamp';

  /// Get record counts and last backup time
  static Future<BackupStats> getStats([String? ownerId]) async {
    final prefs = await SharedPreferences.getInstance();
    final lastBackup = prefs.getString(_prefLastBackupKey) ?? 'अद्याप बॅकअप घेतलेला नाही';

    final customers = _localDb.getAll('customers');
    final milkEntries = _localDb.getAll('milk_entries');
    final payments = _localDb.getAll('payments');
    final bills = _localDb.getAll('monthly_bills');

    return BackupStats(
      customersCount: customers.length,
      milkEntriesCount: milkEntries.length,
      paymentsCount: payments.length,
      billsCount: bills.length,
      lastBackupTime: lastBackup,
    );
  }

  /// 1. Export complete database to JSON file and share/download
  static Future<File> exportBackupFile() async {
    final Map<String, dynamic> backupData = {
      'app': 'Smart Dairy',
      'version': '1.0.7',
      'exportedAt': DateTime.now().toIso8601String(),
      'collections': {
        'dairy_profiles': _localDb.getAll('dairy_profiles'),
        'users': _localDb.getAll('users'),
        'customers': _localDb.getAll('customers'),
        'milk_entries': _localDb.getAll('milk_entries'),
        'payments': _localDb.getAll('payments'),
        'monthly_bills': _localDb.getAll('monthly_bills'),
        'customer_ledgers': _localDb.getAll('customer_ledgers'),
      },
    };

    final jsonString = const JsonEncoder.withIndent('  ').convert(backupData);
    final tempDir = await getTemporaryDirectory();
    final now = DateTime.now();
    final filename = 'smart_dairy_backup_${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}.json';
    final file = File('${tempDir.path}/$filename');
    await file.writeAsString(jsonString);

    // Save timestamp
    final prefs = await SharedPreferences.getInstance();
    final dateStr = '${now.day}/${now.month}/${now.year} ${now.hour}:${now.minute.toString().padLeft(2, '0')}';
    await prefs.setString(_prefLastBackupKey, dateStr);

    return file;
  }

  /// Share exported backup file via WhatsApp, Drive, Email, etc.
  static Future<void> shareBackupFile() async {
    final file = await exportBackupFile();
    await Share.shareXFiles(
      [XFile(file.path)],
      subject: 'Smart Dairy Full Data Backup',
      text: 'स्मार्ट डेअरी संपूर्ण डेटा बॅकअप फाइल. सुरक्षिततेसाठी ही फाईल Google Drive किंवा WhatsApp वर सेव्ह ठेवा.',
    );
  }

  /// 2. Restore database from JSON string
  static Future<Map<String, int>> restoreFromBackupJson(String jsonString) async {
    final decoded = jsonDecode(jsonString);
    if (decoded is! Map<String, dynamic> || decoded['app'] != 'Smart Dairy') {
      throw 'अवैध बॅकअप फाइल! कृपया स्मार्ट डेअरीची योग्य JSON बॅकअप फाईल निवडा.';
    }

    final collections = decoded['collections'] as Map<String, dynamic>?;
    if (collections == null) {
      throw 'बॅकअप फाइलमध्ये डेटा सापडला नाही.';
    }

    int restoredCustomers = 0;
    int restoredEntries = 0;
    int restoredPayments = 0;
    int restoredBills = 0;

    // Restore Dairy Profiles
    if (collections['dairy_profiles'] is List) {
      for (final item in (collections['dairy_profiles'] as List)) {
        if (item is Map<String, dynamic> && item['id'] != null) {
          await _localDb.set('dairy_profiles', item['id'].toString(), item);
        }
      }
    }

    // Restore Users
    if (collections['users'] is List) {
      for (final item in (collections['users'] as List)) {
        if (item is Map<String, dynamic> && (item['uid'] ?? item['id']) != null) {
          final id = (item['uid'] ?? item['id']).toString();
          await _localDb.set('users', id, item);
        }
      }
    }

    // Restore Customers
    if (collections['customers'] is List) {
      for (final item in (collections['customers'] as List)) {
        if (item is Map<String, dynamic> && item['id'] != null) {
          await _localDb.set('customers', item['id'].toString(), item);
          restoredCustomers++;
        }
      }
    }

    // Restore Milk Entries
    if (collections['milk_entries'] is List) {
      for (final item in (collections['milk_entries'] as List)) {
        if (item is Map<String, dynamic> && item['id'] != null) {
          await _localDb.set('milk_entries', item['id'].toString(), item);
          restoredEntries++;
        }
      }
    }

    // Restore Payments
    if (collections['payments'] is List) {
      for (final item in (collections['payments'] as List)) {
        if (item is Map<String, dynamic> && item['id'] != null) {
          await _localDb.set('payments', item['id'].toString(), item);
          restoredPayments++;
        }
      }
    }

    // Restore Bills
    if (collections['monthly_bills'] is List) {
      for (final item in (collections['monthly_bills'] as List)) {
        if (item is Map<String, dynamic> && item['id'] != null) {
          await _localDb.set('monthly_bills', item['id'].toString(), item);
          restoredBills++;
        }
      }
    }

    // Restore Ledgers
    if (collections['customer_ledgers'] is List) {
      for (final item in (collections['customer_ledgers'] as List)) {
        if (item is Map<String, dynamic> && item['id'] != null) {
          await _localDb.set('customer_ledgers', item['id'].toString(), item);
        }
      }
    }

    return {
      'customers': restoredCustomers,
      'entries': restoredEntries,
      'payments': restoredPayments,
      'bills': restoredBills,
    };
  }

  /// 3. One-click Cloud Backup: Sync all local records to Google Firestore in background
  static Future<Map<String, int>> backupToCloud(String ownerId) async {
    int syncedCustomers = 0;
    int syncedEntries = 0;
    int syncedPayments = 0;
    int syncedBills = 0;

    try {
      // Sync Dairy Profile
      final profile = _localDb.get('dairy_profiles', ownerId);
      if (profile != null) {
        await _firestore.collection('dairy_profiles').doc(ownerId).set(profile, SetOptions(merge: true));
      }

      // Sync Customers
      final customers = _localDb.query('customers', where: (c) => c['ownerId'] == ownerId || ownerId.isEmpty);
      for (final c in customers) {
        final id = (c['id'] ?? '').toString();
        if (id.isNotEmpty) {
          await _firestore.collection('customers').doc(id).set(c, SetOptions(merge: true));
          syncedCustomers++;
        }
      }

      // Sync Milk Entries
      final entries = _localDb.query('milk_entries', where: (e) => e['ownerId'] == ownerId || ownerId.isEmpty);
      for (final e in entries) {
        final id = (e['id'] ?? '').toString();
        if (id.isNotEmpty) {
          await _firestore.collection('milk_entries').doc(id).set(e, SetOptions(merge: true));
          syncedEntries++;
        }
      }

      // Sync Payments
      final payments = _localDb.query('payments', where: (p) => p['ownerId'] == ownerId || ownerId.isEmpty);
      for (final p in payments) {
        final id = (p['id'] ?? '').toString();
        if (id.isNotEmpty) {
          await _firestore.collection('payments').doc(id).set(p, SetOptions(merge: true));
          syncedPayments++;
        }
      }

      // Sync Monthly Bills
      final bills = _localDb.query('monthly_bills', where: (b) => b['ownerId'] == ownerId || ownerId.isEmpty);
      for (final b in bills) {
        final id = (b['id'] ?? '').toString();
        if (id.isNotEmpty) {
          await _firestore.collection('monthly_bills').doc(id).set(b, SetOptions(merge: true));
          syncedBills++;
        }
      }

      // Update last backup timestamp
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime.now();
      final dateStr = 'Cloud: ${now.day}/${now.month}/${now.year} ${now.hour}:${now.minute.toString().padLeft(2, '0')}';
      await prefs.setString(_prefLastBackupKey, dateStr);
    } catch (e) {
      debugPrint('Cloud backup error: $e');
    }

    return {
      'customers': syncedCustomers,
      'entries': syncedEntries,
      'payments': syncedPayments,
      'bills': syncedBills,
    };
  }

  /// 4. One-click Cloud Restore: Pull all data from Firestore down into Local Database
  static Future<Map<String, int>> restoreFromCloud(String ownerId) async {
    int pulledCustomers = 0;
    int pulledEntries = 0;
    int pulledPayments = 0;
    int pulledBills = 0;

    try {
      // Pull Dairy Profile
      final profileSnap = await _firestore.collection('dairy_profiles').doc(ownerId).get();
      if (profileSnap.exists && profileSnap.data() != null) {
        await _localDb.set('dairy_profiles', ownerId, profileSnap.data()!);
      }

      // Pull Customers
      final custSnap = await _firestore.collection('customers').where('ownerId', isEqualTo: ownerId).get();
      for (final doc in custSnap.docs) {
        await _localDb.set('customers', doc.id, doc.data());
        pulledCustomers++;
      }

      // Pull Milk Entries
      final entrySnap = await _firestore.collection('milk_entries').where('ownerId', isEqualTo: ownerId).get();
      for (final doc in entrySnap.docs) {
        await _localDb.set('milk_entries', doc.id, doc.data());
        pulledEntries++;
      }

      // Pull Payments
      final paySnap = await _firestore.collection('payments').where('ownerId', isEqualTo: ownerId).get();
      for (final doc in paySnap.docs) {
        await _localDb.set('payments', doc.id, doc.data());
        pulledPayments++;
      }

      // Pull Bills
      final billSnap = await _firestore.collection('monthly_bills').where('ownerId', isEqualTo: ownerId).get();
      for (final doc in billSnap.docs) {
        await _localDb.set('monthly_bills', doc.id, doc.data());
        pulledBills++;
      }
    } catch (e) {
      debugPrint('Cloud restore error: $e');
    }

    return {
      'customers': pulledCustomers,
      'entries': pulledEntries,
      'payments': pulledPayments,
      'bills': pulledBills,
    };
  }
}
