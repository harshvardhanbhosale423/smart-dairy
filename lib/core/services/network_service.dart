import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';

class NetworkService {
  /// Connected Firestore database instance ('default' Enterprise Native database)
  static FirebaseFirestore get db => FirebaseFirestore.instanceFor(
        app: Firebase.app(),
        databaseId: 'default',
      );

  /// Check active internet connection by resolving DNS
  static Future<bool> hasInternet() async {
    try {
      final result = await InternetAddress.lookup('firestore.googleapis.com')
          .timeout(const Duration(seconds: 5));
      if (result.isNotEmpty && result.first.rawAddress.isNotEmpty) {
        return true;
      }
    } catch (_) {}

    try {
      final result = await InternetAddress.lookup('google.com')
          .timeout(const Duration(seconds: 5));
      return result.isNotEmpty && result.first.rawAddress.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Throw a clear Marathi error if device is offline
  static Future<void> requireInternet() async {
    final online = await hasInternet();
    if (!online) {
      throw 'इंटरनेट कनेक्शन नाही! हे ॲप फक्त ऑनलाईन चालते. कृपया इंटरनेट चालू करून पुन्हा प्रयत्न करा.\n(Internet connection required)';
    }
  }

  /// Require active internet and ensure FirebaseAuth session exists for Firestore rules
  static Future<void> ensureCloudAuth() async {
    await requireInternet();
    final auth = FirebaseAuth.instance;
    if (auth.currentUser == null) {
      try {
        await auth.signInAnonymously().timeout(const Duration(seconds: 10));
      } on FirebaseAuthException catch (e) {
        if (e.code == 'operation-not-allowed' || e.code == 'admin-restricted-operation') {
          throw 'Firebase Console मध्ये Authentication -> Sign-in method -> Anonymous चालू (Enable) करा!';
        }
        rethrow;
      }
    }
  }

  /// Normalize Indian mobile numbers to last 10 digits
  static String normalizePhone(String phone) {
    final digits = phone.trim().replaceAll(RegExp(r'\D'), '');
    if (digits.length > 10) {
      return digits.substring(digits.length - 10);
    }
    return digits;
  }

  /// Normalize username cleanly
  static String normalizeUsername(String username) {
    return username.trim().toLowerCase().replaceAll(' ', '');
  }
}
