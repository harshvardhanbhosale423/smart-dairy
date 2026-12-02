import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/user_model.dart';
import '../../customers/models/customer_model.dart';
import '../../../core/utils/security_helper.dart';
import '../../../core/services/local_database_service.dart';
import '../../../core/services/network_service.dart';

class AuthService {
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final LocalDatabaseService _localDb = LocalDatabaseService();

  static const String _prefUserKey = 'logged_in_uid';

  User? get currentFirebaseUser => _auth.currentUser;

  /// Ensure device is online and an anonymous Firebase Auth session exists
  Future<void> _ensureFirebaseAuth() async {
    await NetworkService.ensureCloudAuth();
  }

  /// Login using Username or Mobile Number and Password (100% Cloud Firestore)
  Future<UserModel> loginWithUsernameAndPassword({
    required String identifier,
    required String password,
  }) async {
    await _ensureFirebaseAuth();

    final rawClean = identifier.trim().toLowerCase().replaceAll(' ', '');
    final cleanUsername = rawClean.startsWith('@') ? rawClean.substring(1) : rawClean;
    final rawDigits = identifier.trim().replaceAll(RegExp(r'\D'), '');
    final phone10 = NetworkService.normalizePhone(identifier);
    final lockoutKey = cleanUsername.isNotEmpty ? cleanUsername : phone10;

    // 1. Check if identifier/device is locked out
    final lockout = await SecurityHelper.checkLockout(lockoutKey);
    if (lockout.isLocked) {
      throw 'सुरक्षिततेसाठी हे खाते १५ मिनिटांसाठी लॉक करण्यात आले आहे. कृपया ${lockout.formattedRemainingTime} नंतर पुन्हा प्रयत्न करा.';
    }

    // 2. Query Cloud Firestore (Server-first so credentials from any device work immediately)
    final Map<String, Map<String, dynamic>> candidateUsers = {};

    try {
      if (cleanUsername.isNotEmpty) {
        final snap = await _firestore
            .collection('users')
            .where('username', isEqualTo: cleanUsername)
            .get(const GetOptions(source: Source.server));
        for (final doc in snap.docs) {
          candidateUsers[doc.id] = doc.data();
        }
      }

      if (phone10.isNotEmpty) {
        final snap10 = await _firestore
            .collection('users')
            .where('phone', isEqualTo: phone10)
            .get(const GetOptions(source: Source.server));
        for (final doc in snap10.docs) {
          candidateUsers[doc.id] = doc.data();
        }

        if (rawDigits.isNotEmpty && rawDigits != phone10) {
          final snapRaw = await _firestore
              .collection('users')
              .where('phone', isEqualTo: rawDigits)
              .get(const GetOptions(source: Source.server));
          for (final doc in snapRaw.docs) {
            candidateUsers[doc.id] = doc.data();
          }
        }
      }
    } catch (e) {
      debugPrint('Cloud login query error: $e');
      throw 'सर्व्हरशी संपर्क होऊ शकला नाही. कृपया इंटरनेट तपासून पुन्हा प्रयत्न करा.';
    }

    // 3. Fallback: Check 'customers' collection if owner created customer without a synced 'users' doc
    if (candidateUsers.isEmpty) {
      try {
        final List<QueryDocumentSnapshot<Map<String, dynamic>>> custDocs = [];
        if (cleanUsername.isNotEmpty) {
          final cSnap = await _firestore
              .collection('customers')
              .where('username', isEqualTo: cleanUsername)
              .get(const GetOptions(source: Source.server));
          custDocs.addAll(cSnap.docs);
        }
        if (phone10.isNotEmpty) {
          final cPhoneSnap = await _firestore
              .collection('customers')
              .where('phone', isEqualTo: phone10)
              .get(const GetOptions(source: Source.server));
          custDocs.addAll(cPhoneSnap.docs);
        }

        for (final cDoc in custDocs) {
          final cData = cDoc.data();
          final storedPass = (cData['password'] ?? '').toString();
          if (storedPass.isNotEmpty && SecurityHelper.verifyPassword(password, storedPass)) {
            final healedUid = (cData['userId'] != null && cData['userId'].toString().isNotEmpty)
                ? cData['userId'].toString()
                : 'cust_user_${cDoc.id}';
            final cUsername = NetworkService.normalizeUsername(
                (cData['username'] ?? cData['phone'] ?? cleanUsername).toString());
            final cPhone = NetworkService.normalizePhone((cData['phone'] ?? phone10).toString());

            final healedUserMap = <String, dynamic>{
              'uid': healedUid,
              'phone': cPhone,
              'username': cUsername,
              'password': SecurityHelper.hashPassword(password.trim()),
              'role': 'customer',
              'status': 'approved',
              'name': (cData['name'] ?? '').toString(),
              'dairyId': (cData['ownerId'] ?? '').toString(),
              'customerId': cDoc.id,
              'morningQuota': (cData['morningQuota'] ?? 1.0).toDouble(),
              'eveningQuota': (cData['eveningQuota'] ?? 1.0).toDouble(),
              'address': (cData['address'] ?? '').toString(),
              'createdAt': Timestamp.now(),
            };

            await _firestore.collection('users').doc(healedUid).set(healedUserMap);
            if (cData['userId'] == null || cData['userId'].toString().isEmpty) {
              await _firestore.collection('customers').doc(cDoc.id).update({'userId': healedUid});
            }
            candidateUsers[healedUid] = healedUserMap;
            break;
          }
        }
      } catch (e) {
        debugPrint('Customer fallback lookup note: $e');
      }
    }

    if (candidateUsers.isEmpty) {
      final remaining = await SecurityHelper.recordFailedAttempt(lockoutKey);
      if (remaining == 0) {
        throw 'तुम्ही ५ वेळा चुकीची माहिती टाकली आहे! सुरक्षिततेसाठी हे खाते १५ मिनिटांसाठी लॉक करण्यात आले आहे.';
      }
      throw 'युझरनेम किंवा मोबाईल नंबर सापडला नाही! (शिल्लक प्रयत्न: $remaining/5)';
    }

    // 4. Find matching candidate (prioritize approved accounts matching the password)
    final parsedCandidates = candidateUsers.entries
        .map((e) => UserModel.fromMap(e.value, e.key))
        .toList();

    final passwordMatches = parsedCandidates
        .where((u) => SecurityHelper.verifyPassword(password, u.password))
        .toList();

    if (passwordMatches.isEmpty) {
      final remaining = await SecurityHelper.recordFailedAttempt(lockoutKey);
      if (remaining == 0) {
        throw 'तुम्ही सलग ५ वेळा चुकीचा पासवर्ड टाकला आहे! सुरक्षिततेसाठी हे खाते १५ मिनिटांसाठी लॉक करण्यात आले आहे.';
      }
      throw 'चुकीचा पासवर्ड! कृपया पुन्हा प्रयत्न करा. (शिल्लक प्रयत्न: $remaining/5)';
    }

    // Prefer approved account if multiple matches share the same phone
    passwordMatches.sort((a, b) {
      if (a.isApproved && !b.isApproved) return -1;
      if (!a.isApproved && b.isApproved) return 1;
      return b.createdAt.compareTo(a.createdAt);
    });

    final user = passwordMatches.first;

    // 5. Check Approval Status for Customers
    if (user.isCustomer) {
      if (user.isPending) {
        throw 'तुमचे खाते अद्याप डेअरी मालकाकडून मंजूर केलेले नाही. कृपया मालकांशी संपर्क साधा किंवा मंजुरीची वाट पहा.';
      }
      if (user.status == 'rejected') {
        throw 'डेअरी मालकांनी तुमचा अर्ज नाकारला आहे.';
      }
    }

    // 6. Successful login: Reset attempt counter immediately
    await SecurityHelper.resetAttempts(lockoutKey);

    // Upgrade plain text password to SHA-256 hash on cloud & local
    final hashed = SecurityHelper.hashPassword(password.trim());
    if (user.password.trim() == password.trim() && user.password != hashed) {
      await _firestore.collection('users').doc(user.uid).update({
        'password': hashed,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    }

    // 7. Sync logged-in user and related profile to local mirror
    final syncedUserMap = Map<String, dynamic>.from(candidateUsers[user.uid]!);
    syncedUserMap['password'] = hashed;
    await _localDb.set('users', user.uid, syncedUserMap);

    if (user.isOwner) {
      try {
        final dSnap = await _firestore
            .collection('dairy_profiles')
            .doc(user.uid)
            .get(const GetOptions(source: Source.server));
        if (dSnap.exists && dSnap.data() != null) {
          await _localDb.set('dairy_profiles', user.uid, dSnap.data()!);
        }
      } catch (_) {}
    } else if (user.isCustomer && user.customerId != null && user.customerId!.isNotEmpty) {
      try {
        final cSnap = await _firestore
            .collection('customers')
            .doc(user.customerId!)
            .get(const GetOptions(source: Source.server));
        if (cSnap.exists && cSnap.data() != null) {
          await _localDb.set('customers', user.customerId!, cSnap.data()!);
        }
        if (user.dairyId != null && user.dairyId!.isNotEmpty) {
          final dSnap = await _firestore
              .collection('dairy_profiles')
              .doc(user.dairyId!)
              .get(const GetOptions(source: Source.server));
          if (dSnap.exists && dSnap.data() != null) {
            await _localDb.set('dairy_profiles', user.dairyId!, dSnap.data()!);
          }
        }
      } catch (_) {}
    }

    // Save session in SharedPreferences
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefUserKey, user.uid);

    return user.copyWith(password: hashed);
  }

  /// Register Owner Account (100% Cloud Firestore)
  Future<UserModel> registerOwner({
    required String username,
    required String password,
    required String phone,
    required String ownerName,
    required String dairyName,
    required String upiId,
    required String address,
    int cowCount = 5,
    double defaultMilkRate = 60.0,
  }) async {
    await _ensureFirebaseAuth();

    final cleanUsername = NetworkService.normalizeUsername(username);
    final cleanPhone = NetworkService.normalizePhone(phone);

    // Check username uniqueness on Cloud Firestore
    final existingUserSnap = await _firestore
        .collection('users')
        .where('username', isEqualTo: cleanUsername)
        .limit(1)
        .get(const GetOptions(source: Source.server));
    if (existingUserSnap.docs.isNotEmpty) {
      throw 'हे युझरनेम आधीच वापरले आहे! कृपया दुसरे युझरनेम निवडा.';
    }

    // Check if an owner already registered with this phone
    if (cleanPhone.isNotEmpty) {
      final existingOwnerPhone = await _firestore
          .collection('users')
          .where('phone', isEqualTo: cleanPhone)
          .where('role', isEqualTo: 'owner')
          .limit(1)
          .get(const GetOptions(source: Source.server));
      if (existingOwnerPhone.docs.isNotEmpty) {
        throw 'या मोबाईल नंबरवर आधीच डेअरी मालक खाते नोंदणीकृत आहे!';
      }
    }

    final uid = 'owner_${DateTime.now().millisecondsSinceEpoch}_${cleanUsername.replaceAll(RegExp(r'[^a-z0-9]'), '')}';
    final hashedPassword = SecurityHelper.hashPassword(password.trim());
    final user = UserModel(
      uid: uid,
      phone: cleanPhone,
      username: cleanUsername,
      password: hashedPassword,
      role: 'owner',
      status: 'approved',
      name: ownerName.trim(),
      dairyId: uid,
      createdAt: DateTime.now(),
    );

    final dairyProfile = {
      'id': uid,
      'ownerId': uid,
      'dairyName': dairyName.trim(),
      'ownerName': ownerName.trim(),
      'ownerPhone': cleanPhone,
      'ownerUpiId': upiId.trim(),
      'cowCount': cowCount,
      'defaultMilkRate': defaultMilkRate,
      'address': address.trim(),
      'createdAt': Timestamp.now(),
      'updatedAt': Timestamp.now(),
    };

    // 1. Save to Cloud Firestore FIRST (Mandatory)
    final batch = _firestore.batch();
    batch.set(_firestore.collection('users').doc(uid), user.toMap());
    batch.set(_firestore.collection('dairy_profiles').doc(uid), dairyProfile);
    await batch.commit();

    // 2. Mirror locally
    await _localDb.set('users', uid, user.toMap());
    await _localDb.set('dairy_profiles', uid, dairyProfile);

    // 3. Save session
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefUserKey, uid);

    return user;
  }

  /// Customer Self-Registration (Pending Owner Approval, 100% Cloud Firestore)
  Future<UserModel> registerCustomerSelf({
    required String name,
    required String phone,
    required String username,
    required String password,
    required String address,
    required String dairyId,
    double morningQuota = 1.0,
    double eveningQuota = 1.0,
  }) async {
    await _ensureFirebaseAuth();

    final cleanUsername = NetworkService.normalizeUsername(username);
    final cleanPhone = NetworkService.normalizePhone(phone);

    // Check username uniqueness on Cloud Firestore
    final existingSnap = await _firestore
        .collection('users')
        .where('username', isEqualTo: cleanUsername)
        .limit(1)
        .get(const GetOptions(source: Source.server));
    if (existingSnap.docs.isNotEmpty) {
      throw 'हे युझरनेम आधीच वापरले आहे! कृपया दुसरे युझरनेम निवडा.';
    }

    // Check if an approved/pending customer already exists in this dairy with same phone
    if (cleanPhone.isNotEmpty) {
      final existingCustSnap = await _firestore
          .collection('users')
          .where('dairyId', isEqualTo: dairyId)
          .where('phone', isEqualTo: cleanPhone)
          .get(const GetOptions(source: Source.server));
      final activeOrPending = existingCustSnap.docs.any((d) {
        final st = (d.data()['status'] ?? '').toString();
        return st == 'approved' || st == 'pending';
      });
      if (activeOrPending) {
        throw 'या मोबाईल नंबरवर या डेअरीमध्ये खाते आधीच नोंदवलेले आहे!';
      }
    }

    final uid = 'cust_reg_${DateTime.now().millisecondsSinceEpoch}';
    final user = UserModel(
      uid: uid,
      phone: cleanPhone,
      username: cleanUsername,
      password: SecurityHelper.hashPassword(password.trim()),
      role: 'customer',
      status: 'pending',
      name: name.trim(),
      dairyId: dairyId,
      address: address.trim(),
      morningQuota: morningQuota,
      eveningQuota: eveningQuota,
      createdAt: DateTime.now(),
    );

    // 1. Save to Cloud Firestore FIRST (Mandatory)
    await _firestore.collection('users').doc(uid).set(user.toMap());

    // 2. Mirror locally
    await _localDb.set('users', uid, user.toMap());

    return user;
  }

  /// Create Customer Account with Credentials directly by Dairy Owner
  Future<String> createCustomerWithCredentials({
    required String ownerId,
    required CustomerModel customer,
    required String username,
    required String password,
  }) async {
    await _ensureFirebaseAuth();

    final cleanUsername = NetworkService.normalizeUsername(username);
    final cleanPhone = NetworkService.normalizePhone(customer.phone);
    final cleanPass = password.trim().isNotEmpty ? password.trim() : '123456';

    // Check duplicates
    final dupCust = await _firestore
        .collection('customers')
        .where('ownerId', isEqualTo: ownerId)
        .where('phone', isEqualTo: cleanPhone)
        .limit(1)
        .get(const GetOptions(source: Source.server));
    if (dupCust.docs.isNotEmpty) {
      throw 'हा मोबाईल नंबर ($cleanPhone) असलेला ग्राहक आधीच जोडलेला आहे!';
    }

    final dupUser = await _firestore
        .collection('users')
        .where('username', isEqualTo: cleanUsername)
        .limit(1)
        .get(const GetOptions(source: Source.server));
    if (dupUser.docs.isNotEmpty) {
      throw 'हे युझरनेम ($cleanUsername) आधीच वापरले आहे!';
    }

    final custId = 'cust_${DateTime.now().millisecondsSinceEpoch}';
    final userId = 'user_${DateTime.now().millisecondsSinceEpoch}';

    final customerWithCredentials = customer.copyWith(
      id: custId,
      userId: userId,
      phone: cleanPhone,
      username: cleanUsername,
      password: cleanPass,
    );

    final user = UserModel(
      uid: userId,
      phone: cleanPhone,
      username: cleanUsername,
      password: SecurityHelper.hashPassword(cleanPass),
      role: 'customer',
      status: 'approved',
      name: customer.name.trim(),
      dairyId: ownerId,
      customerId: custId,
      morningQuota: customer.morningQuota,
      eveningQuota: customer.eveningQuota,
      address: customer.address,
      createdAt: DateTime.now(),
    );

    // 1. Save to Cloud Firestore FIRST (Mandatory)
    final batch = _firestore.batch();
    batch.set(_firestore.collection('customers').doc(custId), customerWithCredentials.toMap());
    batch.set(_firestore.collection('users').doc(userId), user.toMap());
    await batch.commit();

    // 2. Mirror locally
    await _localDb.set('customers', custId, customerWithCredentials.toMap());
    await _localDb.set('users', userId, user.toMap());

    return custId;
  }

  /// Approve Self-Registered Customer by Dairy Owner (Idempotent, prevents duplicates)
  Future<void> approveCustomer({
    required UserModel pendingUser,
    required double milkRate,
    double? morningQuota,
    double? eveningQuota,
  }) async {
    await _ensureFirebaseAuth();

    final ownerId = pendingUser.dairyId ?? '';
    final cleanPhone = NetworkService.normalizePhone(pendingUser.phone);
    final cleanUsername = NetworkService.normalizeUsername(pendingUser.username);
    final morning = morningQuota ?? pendingUser.morningQuota ?? 1.0;
    final evening = eveningQuota ?? pendingUser.eveningQuota ?? 1.0;

    // Deterministic ID per pending user prevents duplicates on double-tap
    String custId = (pendingUser.customerId != null && pendingUser.customerId!.isNotEmpty)
        ? pendingUser.customerId!
        : 'cust_${pendingUser.uid}';

    // Check if customer already exists by phone for this dairy owner
    if (ownerId.isNotEmpty && cleanPhone.isNotEmpty) {
      final existingByPhone = await _firestore
          .collection('customers')
          .where('ownerId', isEqualTo: ownerId)
          .where('phone', isEqualTo: cleanPhone)
          .limit(1)
          .get(const GetOptions(source: Source.server));
      if (existingByPhone.docs.isNotEmpty) {
        custId = existingByPhone.docs.first.id;
      }
    }

    final customer = CustomerModel(
      id: custId,
      ownerId: ownerId,
      userId: pendingUser.uid,
      name: (pendingUser.name ?? '').trim(),
      phone: cleanPhone,
      username: cleanUsername,
      password: pendingUser.password,
      address: (pendingUser.address ?? '').trim(),
      morningQuota: morning,
      eveningQuota: evening,
      milkRate: milkRate,
      joiningDate: DateTime.now(),
      status: 'active',
      currentBalance: 0.0,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );

    final custData = customer.toMap();
    custData['openingBalance'] = 0.0;

    // 1. Save to Cloud Firestore FIRST (Mandatory)
    final batch = _firestore.batch();
    batch.set(_firestore.collection('customers').doc(custId), custData, SetOptions(merge: true));
    batch.set(_firestore.collection('users').doc(pendingUser.uid), {
      'status': 'approved',
      'customerId': custId,
      'phone': cleanPhone,
      'username': cleanUsername,
      'morningQuota': morning,
      'eveningQuota': evening,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
    await batch.commit();

    // 2. Mirror locally
    await _localDb.set('customers', custId, custData);
    await _localDb.update('users', pendingUser.uid, {
      'status': 'approved',
      'customerId': custId,
      'phone': cleanPhone,
      'username': cleanUsername,
      'morningQuota': morning,
      'eveningQuota': evening,
      'updatedAt': Timestamp.now(),
    });
  }

  /// Reject Self-Registered Customer
  Future<void> rejectCustomer(String uid) async {
    await _ensureFirebaseAuth();

    await _firestore.collection('users').doc(uid).update({
      'status': 'rejected',
      'updatedAt': FieldValue.serverTimestamp(),
    });

    await _localDb.update('users', uid, {
      'status': 'rejected',
      'updatedAt': Timestamp.now(),
    });
  }

  /// Live Firestore Stream of pending approvals for dairy owner
  Stream<List<UserModel>> streamPendingApprovals(String ownerId) {
    if (_auth.currentUser == null) {
      _auth.signInAnonymously().ignore();
    }

    return _firestore
        .collection('users')
        .where('dairyId', isEqualTo: ownerId)
        .where('status', isEqualTo: 'pending')
        .snapshots()
        .map((snap) {
      final list = snap.docs.map((doc) {
        final data = doc.data();
        _localDb.set('users', doc.id, data);
        return UserModel.fromMap(data, doc.id);
      }).toList();
      list.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return list;
    });
  }

  /// Restore saved session on app launch (always verifies against Cloud Firestore)
  Future<UserModel?> restoreSession() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final uid = prefs.getString(_prefUserKey);
      if (uid == null) return null;

      await _ensureFirebaseAuth();
      final doc = await _firestore
          .collection('users')
          .doc(uid)
          .get(const GetOptions(source: Source.server));
      if (!doc.exists || doc.data() == null) {
        await prefs.remove(_prefUserKey);
        return null;
      }

      final user = UserModel.fromMap(doc.data()!, doc.id);
      if (user.isCustomer && !user.isApproved) {
        await prefs.remove(_prefUserKey);
        return null;
      }

      await _localDb.set('users', user.uid, doc.data()!);

      if (user.isOwner) {
        try {
          final dSnap = await _firestore
              .collection('dairy_profiles')
              .doc(user.uid)
              .get(const GetOptions(source: Source.server));
          if (dSnap.exists && dSnap.data() != null) {
            await _localDb.set('dairy_profiles', user.uid, dSnap.data()!);
          }
        } catch (_) {}
      } else if (user.isCustomer && user.customerId != null && user.customerId!.isNotEmpty) {
        try {
          final cSnap = await _firestore
              .collection('customers')
              .doc(user.customerId!)
              .get(const GetOptions(source: Source.server));
          if (cSnap.exists && cSnap.data() != null) {
            await _localDb.set('customers', user.customerId!, cSnap.data()!);
          }
          if (user.dairyId != null && user.dairyId!.isNotEmpty) {
            final dSnap = await _firestore
                .collection('dairy_profiles')
                .doc(user.dairyId!)
                .get(const GetOptions(source: Source.server));
            if (dSnap.exists && dSnap.data() != null) {
              await _localDb.set('dairy_profiles', user.dairyId!, dSnap.data()!);
            }
          }
        } catch (_) {}
      }

      return user;
    } catch (_) {
      return null;
    }
  }

  /// Get current user profile by UID directly from Cloud Firestore
  Future<UserModel?> getUserProfile(String uid) async {
    await _ensureFirebaseAuth();
    final doc = await _firestore
        .collection('users')
        .doc(uid)
        .get(const GetOptions(source: Source.server));
    if (!doc.exists || doc.data() == null) return null;
    await _localDb.set('users', doc.id, doc.data()!);
    return UserModel.fromMap(doc.data()!, doc.id);
  }

  /// Get live list of ALL registered dairy profiles from Cloud Firestore
  Future<List<Map<String, dynamic>>> getAvailableDairies() async {
    await _ensureFirebaseAuth();

    final snap = await _firestore
        .collection('dairy_profiles')
        .get(const GetOptions(source: Source.server));

    // Clear stale local dairy cache before writing fresh server list
    final oldLocal = _localDb.getAll('dairy_profiles');
    for (final old in oldLocal) {
      final oldId = (old['id'] ?? old['ownerId'] ?? '').toString();
      if (oldId.isNotEmpty) {
        await _localDb.delete('dairy_profiles', oldId);
      }
    }

    final Map<String, Map<String, dynamic>> uniqueByOwner = {};
    for (final doc in snap.docs) {
      final data = Map<String, dynamic>.from(doc.data());
      final ownerId = (data['ownerId'] ?? doc.id).toString().trim();
      final dairyName = (data['dairyName'] ?? '').toString().trim();
      if (ownerId.isEmpty || dairyName.isEmpty) continue;

      data['id'] = ownerId;
      data['ownerId'] = ownerId;
      uniqueByOwner[ownerId] = data;
      await _localDb.set('dairy_profiles', ownerId, data);
    }

    final cloudList = uniqueByOwner.values.toList();
    cloudList.sort((a, b) => (a['dairyName'] ?? '')
        .toString()
        .toLowerCase()
        .compareTo((b['dairyName'] ?? '').toString().toLowerCase()));
    return cloudList;
  }

  /// Sign Out
  Future<void> signOut() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_prefUserKey);
      await _localDb.clearAllData();
      await _auth.signOut();
    } catch (_) {}
  }

  /// Delete Account permanently (Cloud Firestore first, then local cleanup)
  Future<void> deleteAccount(UserModel user) async {
    await _ensureFirebaseAuth();

    // 1. Delete from Firestore
    await _firestore.collection('users').doc(user.uid).delete();
    if (user.isOwner) {
      await _firestore.collection('dairy_profiles').doc(user.uid).delete();
    }
    if (user.isCustomer && user.customerId != null && user.customerId!.isNotEmpty) {
      await _firestore.collection('customers').doc(user.customerId!).delete();
    }

    // 2. Delete from Local Database
    await _localDb.clearAllData();

    // 3. Clear auth session
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefUserKey);
    await _auth.signOut();
  }
}
