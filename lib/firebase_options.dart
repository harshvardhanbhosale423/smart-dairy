// File generated for Smart Dairy live Firebase project.
import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;

class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform {
    if (kIsWeb) {
      return web;
    }
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return android;
      case TargetPlatform.iOS:
        return ios;
      default:
        return android;
    }
  }

  static const FirebaseOptions web = FirebaseOptions(
    apiKey: 'AIzaSyA_CPsS1xzaGPmYMRDvFmlDy1nVLwIxeWY',
    appId: '1:120280436812:android:abd25630a957a9d731e4e9',
    messagingSenderId: '120280436812',
    projectId: 'smart-dairy-app-ef7b0',
    authDomain: 'smart-dairy-app-ef7b0.firebaseapp.com',
    storageBucket: 'smart-dairy-app-ef7b0.firebasestorage.app',
  );

  static const FirebaseOptions android = FirebaseOptions(
    apiKey: 'AIzaSyA_CPsS1xzaGPmYMRDvFmlDy1nVLwIxeWY',
    appId: '1:120280436812:android:abd25630a957a9d731e4e9',
    messagingSenderId: '120280436812',
    projectId: 'smart-dairy-app-ef7b0',
    storageBucket: 'smart-dairy-app-ef7b0.firebasestorage.app',
  );

  static const FirebaseOptions ios = FirebaseOptions(
    apiKey: 'AIzaSyA_CPsS1xzaGPmYMRDvFmlDy1nVLwIxeWY',
    appId: '1:120280436812:android:abd25630a957a9d731e4e9',
    messagingSenderId: '120280436812',
    projectId: 'smart-dairy-app-ef7b0',
    storageBucket: 'smart-dairy-app-ef7b0.firebasestorage.app',
    iosBundleId: 'com.smartdairy.app',
  );
}
