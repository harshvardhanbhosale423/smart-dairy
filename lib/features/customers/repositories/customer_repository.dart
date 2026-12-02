import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../models/customer_model.dart';
import '../../../core/services/local_database_service.dart';
import '../../../core/services/network_service.dart';
import '../../../core/utils/security_helper.dart';

class CustomerRepository {
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final LocalDatabaseService _localDb = LocalDatabaseService();

  /// Live Cloud Firestore stream of all customers for an owner
  Stream<List<CustomerModel>> getCustomersStream(String ownerId) {
    if (FirebaseAuth.instance.currentUser == null) {
      FirebaseAuth.instance.signInAnonymously().ignore();
    }

    return _firestore
        .collection('customers')
        .where('ownerId', isEqualTo: ownerId)
        .snapshots()
        .map((snap) {
      final Map<String, CustomerModel> uniqueMap = {};
      final serverIds = <String>{};

      for (final doc in snap.docs) {
        serverIds.add(doc.id);
        final data = Map<String, dynamic>.from(doc.data());
        data['id'] = doc.id;
        _localDb.set('customers', doc.id, data);
        uniqueMap[doc.id] = CustomerModel.fromMap(data, doc.id);
      }

      // Remove any local cached customer belonging to this owner that no longer exists on cloud
      final localDocs = _localDb.query('customers', where: (c) => c['ownerId'] == ownerId);
      for (final l in localDocs) {
        final lId = (l['id'] ?? '').toString();
        if (lId.isNotEmpty && !serverIds.contains(lId)) {
          _localDb.delete('customers', lId);
        }
      }

      final customers = uniqueMap.values.toList();
      customers.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      return customers;
    });
  }

  /// Get single customer directly from Cloud Firestore
  Future<CustomerModel?> getCustomer(String customerId) async {
    await NetworkService.ensureCloudAuth();
    final snap = await _firestore
        .collection('customers')
        .doc(customerId)
        .get(const GetOptions(source: Source.server));
    if (!snap.exists || snap.data() == null) return null;
    final c = CustomerModel.fromMap(snap.data()!, snap.id);
    await _localDb.set('customers', c.id, snap.data()!);
    return c;
  }

  /// Add customer with duplicate protection, atomic ledger opening balance, and login credentials
  Future<void> addCustomer(CustomerModel customer, {double openingBalance = 0.0}) async {
    await NetworkService.ensureCloudAuth();

    final cleanPhone = NetworkService.normalizePhone(customer.phone);
    final cleanUsername = (customer.username != null && customer.username!.trim().isNotEmpty)
        ? NetworkService.normalizeUsername(customer.username!)
        : cleanPhone;
    final cleanPassword = (customer.password != null && customer.password!.trim().isNotEmpty)
        ? customer.password!.trim()
        : '123456';

    // 1. Check duplicate customer by phone under the same dairy owner
    if (cleanPhone.isNotEmpty) {
      final existingCustSnap = await _firestore
          .collection('customers')
          .where('ownerId', isEqualTo: customer.ownerId)
          .where('phone', isEqualTo: cleanPhone)
          .limit(1)
          .get(const GetOptions(source: Source.server));
      if (existingCustSnap.docs.isNotEmpty) {
        throw 'हा मोबाईल नंबर ($cleanPhone) असलेला ग्राहक आधीच जोडलेला आहे! कृपया ग्राहक यादी तपासा.';
      }
    }

    // 2. Check username uniqueness globally in users collection
    if (cleanUsername.isNotEmpty) {
      final existingUserSnap = await _firestore
          .collection('users')
          .where('username', isEqualTo: cleanUsername)
          .limit(1)
          .get(const GetOptions(source: Source.server));
      if (existingUserSnap.docs.isNotEmpty) {
        throw 'हा लॉगिन युझरनेम "$cleanUsername" आधीच वापरलेला आहे! कृपया दुसरा युझरनेम द्या.';
      }
    }

    final userId = customer.userId ?? 'cust_user_${customer.id}';
    final hashedPassword = SecurityHelper.hashPassword(cleanPassword);

    final customerToSave = customer.copyWith(
      userId: userId,
      phone: cleanPhone,
      username: cleanUsername,
      password: cleanPassword,
    );

    final customerData = customerToSave.toMap();
    customerData['id'] = customer.id;
    customerData['currentBalance'] = openingBalance;
    customerData['openingBalance'] = openingBalance;

    final userData = {
      'uid': userId,
      'phone': cleanPhone,
      'username': cleanUsername,
      'password': hashedPassword,
      'role': 'customer',
      'status': 'approved',
      'name': customer.name.trim(),
      'dairyId': customer.ownerId,
      'customerId': customer.id,
      'morningQuota': customer.morningQuota,
      'eveningQuota': customer.eveningQuota,
      'address': customer.address.trim(),
      'createdAt': Timestamp.now(),
    };

    final batch = _firestore.batch();
    batch.set(_firestore.collection('customers').doc(customer.id), customerData);
    batch.set(_firestore.collection('users').doc(userId), userData);

    Map<String, dynamic>? ledgerData;
    String? ledgerId;
    if (openingBalance != 0.0) {
      ledgerId = 'ledger_open_${customer.id}';
      ledgerData = {
        'id': ledgerId,
        'ownerId': customer.ownerId,
        'customerId': customer.id,
        'customerName': customer.name.trim(),
        'customerPhone': cleanPhone,
        'customerUserId': userId,
        'type': openingBalance > 0 ? 'DEBIT' : 'CREDIT',
        'category': 'OPENING_BALANCE',
        'amount': openingBalance.abs(),
        'balanceBefore': 0.0,
        'balanceAfter': openingBalance,
        'notes': 'Initial account opening balance',
        'transactionDate': Timestamp.now(),
      };
      batch.set(_firestore.collection('customer_ledgers').doc(ledgerId), ledgerData);
    }

    // 3. Commit to Cloud Firestore FIRST (Mandatory)
    await batch.commit();

    // 4. Mirror locally
    await _localDb.set('customers', customer.id, customerData);
    await _localDb.set('users', userId, userData);
    if (ledgerId != null && ledgerData != null) {
      await _localDb.set('customer_ledgers', ledgerId, ledgerData);
    }
  }

  /// Update customer details and user credentials (syncs username, phone, and password to cloud)
  Future<void> updateCustomer(CustomerModel customer) async {
    await NetworkService.ensureCloudAuth();

    final cleanPhone = NetworkService.normalizePhone(customer.phone);
    final cleanUsername = (customer.username != null && customer.username!.trim().isNotEmpty)
        ? NetworkService.normalizeUsername(customer.username!)
        : cleanPhone;
    final cleanPassword = customer.password?.trim() ?? '';
    final userId = (customer.userId != null && customer.userId!.isNotEmpty)
        ? customer.userId!
        : 'cust_user_${customer.id}';

    // Check username conflict with another user
    if (cleanUsername.isNotEmpty) {
      final existingUserSnap = await _firestore
          .collection('users')
          .where('username', isEqualTo: cleanUsername)
          .get(const GetOptions(source: Source.server));
      final conflict = existingUserSnap.docs.any((d) => d.id != userId);
      if (conflict) {
        throw 'हा लॉगिन युझरनेम "$cleanUsername" दुसऱ्या खात्यासाठी आधीच वापरलेला आहे!';
      }
    }

    final updatedCustomer = customer.copyWith(
      userId: userId,
      phone: cleanPhone,
      username: cleanUsername,
      password: cleanPassword.isNotEmpty ? cleanPassword : customer.password,
      updatedAt: DateTime.now(),
    );

    final custUpdateMap = updatedCustomer.toMap();
    custUpdateMap['id'] = customer.id;

    final userUpdate = <String, dynamic>{
      'uid': userId,
      'name': customer.name.trim(),
      'phone': cleanPhone,
      'username': cleanUsername,
      'role': 'customer',
      'status': 'approved',
      'dairyId': customer.ownerId,
      'customerId': customer.id,
      'morningQuota': customer.morningQuota,
      'eveningQuota': customer.eveningQuota,
      'address': customer.address.trim(),
      'updatedAt': FieldValue.serverTimestamp(),
    };
    if (cleanPassword.isNotEmpty) {
      userUpdate['password'] = SecurityHelper.hashPassword(cleanPassword);
    }

    // 1. Commit to Cloud Firestore FIRST
    final batch = _firestore.batch();
    batch.set(_firestore.collection('customers').doc(customer.id), custUpdateMap, SetOptions(merge: true));
    batch.set(_firestore.collection('users').doc(userId), userUpdate, SetOptions(merge: true));
    await batch.commit();

    // 2. Mirror locally
    await _localDb.set('customers', customer.id, custUpdateMap);
    final localUserUpdate = Map<String, dynamic>.from(userUpdate);
    localUserUpdate['updatedAt'] = Timestamp.now();
    await _localDb.update('users', userId, localUserUpdate);
  }

  /// Change customer status (active, paused, inactive)
  Future<void> updateCustomerStatus(String customerId, String newStatus) async {
    await NetworkService.ensureCloudAuth();

    await _firestore.collection('customers').doc(customerId).update({
      'status': newStatus,
      'updatedAt': FieldValue.serverTimestamp(),
    });

    await _localDb.update('customers', customerId, {
      'status': newStatus,
      'updatedAt': Timestamp.now(),
    });
  }

  /// Delete customer with full cascade deletion of entries, bills, payments & ledgers
  Future<void> deleteCustomer(String customerId, [String? ownerId]) async {
    await NetworkService.ensureCloudAuth();

    final custSnap = await _firestore.collection('customers').doc(customerId).get();
    final custDoc = custSnap.data() ?? _localDb.get('customers', customerId);
    final userId = custDoc?['userId'];

    // 1. Cloud cascade delete FIRST
    final batch = _firestore.batch();
    batch.delete(_firestore.collection('customers').doc(customerId));
    if (userId != null && userId.toString().isNotEmpty) {
      batch.delete(_firestore.collection('users').doc(userId.toString()));
    }
    await batch.commit();

    final entriesSnap = await _firestore.collection('milk_entries').where('customerId', isEqualTo: customerId).get();
    for (final doc in entriesSnap.docs) {
      await doc.reference.delete();
    }
    final billsSnap = await _firestore.collection('monthly_bills').where('customerId', isEqualTo: customerId).get();
    for (final doc in billsSnap.docs) {
      await doc.reference.delete();
    }
    final paymentsSnap = await _firestore.collection('payments').where('customerId', isEqualTo: customerId).get();
    for (final doc in paymentsSnap.docs) {
      await doc.reference.delete();
    }
    final ledgersSnap = await _firestore.collection('customer_ledgers').where('customerId', isEqualTo: customerId).get();
    for (final doc in ledgersSnap.docs) {
      await doc.reference.delete();
    }

    // 2. Cascade delete from LocalDatabase mirror
    await _localDb.delete('customers', customerId);
    if (userId != null && userId.toString().isNotEmpty) {
      await _localDb.delete('users', userId.toString());
    }

    for (final e in _localDb.query('milk_entries', where: (e) => e['customerId'] == customerId)) {
      final id = (e['id'] ?? '').toString();
      if (id.isNotEmpty) await _localDb.delete('milk_entries', id);
    }
    for (final b in _localDb.query('monthly_bills', where: (b) => b['customerId'] == customerId)) {
      final id = (b['id'] ?? '').toString();
      if (id.isNotEmpty) await _localDb.delete('monthly_bills', id);
    }
    for (final p in _localDb.query('payments', where: (p) => p['customerId'] == customerId)) {
      final id = (p['id'] ?? '').toString();
      if (id.isNotEmpty) await _localDb.delete('payments', id);
    }
    for (final l in _localDb.query('customer_ledgers', where: (l) => l['customerId'] == customerId)) {
      final id = (l['id'] ?? '').toString();
      if (id.isNotEmpty) await _localDb.delete('customer_ledgers', id);
    }
  }
}
