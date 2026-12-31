import 'dart:async';
import 'dart:developer';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:mobile_ortu/pages/login_page.dart';
import 'package:mobile_ortu/pages/parent_dashboard_page.dart';
import 'package:mobile_ortu/services/api_service.dart';
import 'package:provider/provider.dart';

/// Definisikan channel notifikasi untuk Android.
/// Ini penting agar notifikasi bisa muncul sebagai pop-up (heads-up notification).
const AndroidNotificationChannel channel = AndroidNotificationChannel(
  'high_importance_channel', // id
  'High Importance Notifications', // title
  description: 'This channel is used for important notifications.',
  importance: Importance.max,
  playSound: true,
  enableVibration: true,
);

/// Inisialisasi plugin untuk notifikasi lokal.
final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin =
    FlutterLocalNotificationsPlugin();

/// Kelas Notifier untuk mengelola status autentikasi dan sinyal refresh push notification.
class AuthNotifier with ChangeNotifier {
  String? _token;
  bool _isLoggingOut = false;
  final FlutterSecureStorage _storage = const FlutterSecureStorage();
  final StreamController<void> _pushRefreshController =
      StreamController<void>.broadcast();

  String? get token => _token;

  /// Stream broadcast untuk memberi tahu halaman aktif agar menyegarkan data saat ada FCM masuk.
  Stream<void> get onPushRefresh => _pushRefreshController.stream;

  /// Memeriksa apakah ada token yang tersimpan di storage saat aplikasi dimulai.
  Future<void> checkAutoLogin() async {
    final storedToken = await _storage.read(key: 'jwt_token');
    if (_token != storedToken) {
      _token = storedToken;
      notifyListeners();
    }
  }

  /// Menyimpan token hasil login ke secure storage dan memori sekaligus
  /// tanpa perlu melakukan pembacaan ulang dari Android Keystore.
  Future<void> setToken(String token) async {
    await _storage.write(key: 'jwt_token', value: token);
    _token = token;
    notifyListeners();
  }

  /// Memicu pembaruan data saat notifikasi baru masuk di foreground/dibuka dari background.
  void notifyPushReceived() {
    if (!_pushRefreshController.isClosed) {
      _pushRefreshController.add(null);
    }
  }

  /// Menghapus token dari storage dan state, lalu memberitahu listener.
  Future<void> logout() async {
    if (_isLoggingOut || _token == null) return;
    _isLoggingOut = true;
    try {
      await _storage.delete(key: 'jwt_token');
      _token = null;
      notifyListeners();
    } finally {
      _isLoggingOut = false;
    }
  }

  @override
  void dispose() {
    _pushRefreshController.close();
    super.dispose();
  }
}

// Kunci global untuk Navigator, agar bisa diakses dari mana saja.
final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

Future<void> _initFirebaseSafely() async {
  try {
    await Firebase.initializeApp();
  } catch (e) {
    if (kDebugMode) log('Gagal inisialisasi Firebase: $e');
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final authNotifier = AuthNotifier();

  // Jalankan inisialisasi penting secara paralel agar startup tetap cepat.
  await Future.wait([
    _initFirebaseSafely(),
    initializeDateFormatting('id_ID', null),
    authNotifier.checkAutoLogin(),
  ]);

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: authNotifier),
        Provider<ApiService>(
          create: (_) => ApiService(authNotifier: authNotifier),
          dispose: (_, apiService) => apiService.dispose(),
        ),
      ],
      child: const MyApp(),
    ),
  );
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  late final AuthNotifier _authNotifier;
  late final ApiService _apiService;
  StreamSubscription<RemoteMessage>? _onMessageSubscription;
  StreamSubscription<RemoteMessage>? _onMessageOpenedSubscription;
  StreamSubscription<String>? _onTokenRefreshSubscription;
  String? _lastSyncedFcmToken;

  @override
  void initState() {
    super.initState();
    _authNotifier = context.read<AuthNotifier>();
    _apiService = context.read<ApiService>();
    _authNotifier.addListener(_onAuthStateChanged);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initFCM();
    });
  }

  @override
  void dispose() {
    _authNotifier.removeListener(_onAuthStateChanged);
    _onMessageSubscription?.cancel();
    _onMessageOpenedSubscription?.cancel();
    _onTokenRefreshSubscription?.cancel();
    super.dispose();
  }

  /// Inisialisasi Firebase Cloud Messaging (FCM) & notifikasi lokal secara asinkron.
  /// Setiap langkah diisolasi agar kegagalan satu langkah tidak mematikan listener FCM.
  Future<void> _initFCM() async {
    if (Firebase.apps.isEmpty) return;

    // 1. Inisialisasi plugin notifikasi lokal & channel Android
    try {
      const initSettings = InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      );
      await flutterLocalNotificationsPlugin.initialize(settings: initSettings);

      final androidPlugin = flutterLocalNotificationsPlugin
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      await androidPlugin?.createNotificationChannel(channel);
      await androidPlugin?.requestNotificationsPermission();
    } catch (e) {
      if (kDebugMode) log('Gagal setup flutter_local_notifications: $e');
    }

    // 2. Konfigurasi tampilan notifikasi foreground & minta izin FCM
    try {
      await FirebaseMessaging.instance
          .setForegroundNotificationPresentationOptions(
        alert: true,
        badge: true,
        sound: true,
      );
      await FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );
    } catch (e) {
      if (kDebugMode) log('Gagal request permission FCM: $e');
    }

    // 3. Daftarkan listener foreground & saat notifikasi ditekan dari background
    _onMessageSubscription?.cancel();
    _onMessageSubscription =
        FirebaseMessaging.onMessage.listen((RemoteMessage message) {
      if (kDebugMode) {
        log('Ada pesan masuk di foreground: ${message.notification?.title}');
      }

      // Beri tahu dashboard agar langsung memperbarui data secara real-time
      _authNotifier.notifyPushReceived();

      final RemoteNotification? notification = message.notification;
      final String? title =
          notification?.title ?? message.data['title']?.toString();
      final String? body =
          notification?.body ?? message.data['body']?.toString();

      if (title != null || body != null) {
        flutterLocalNotificationsPlugin.show(
          id: message.messageId?.hashCode ??
              DateTime.now().millisecondsSinceEpoch.remainder(100000),
          title: title ?? 'Pemberitahuan',
          body: body ?? '',
          notificationDetails: NotificationDetails(
            android: AndroidNotificationDetails(
              channel.id,
              channel.name,
              channelDescription: channel.description,
              importance: Importance.max,
              priority: Priority.high,
              playSound: true,
              enableVibration: true,
              icon: '@mipmap/ic_launcher',
            ),
          ),
        );
      }
    });

    _onMessageOpenedSubscription?.cancel();
    _onMessageOpenedSubscription =
        FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage message) {
      _authNotifier.notifyPushReceived();
    });

    // 4. Dengarkan pembaruan token FCM otomatis
    _onTokenRefreshSubscription?.cancel();
    _onTokenRefreshSubscription =
        FirebaseMessaging.instance.onTokenRefresh.listen((newToken) {
      _syncFcmTokenIfLoggedIn(newToken);
    });

    // 5. Ambil token unik perangkat ini dan sinkronkan jika sudah login
    try {
      final String? token = await FirebaseMessaging.instance.getToken();
      if (token != null) {
        if (kDebugMode) {
          log('FCM Token perangkat: $token');
        }
        await _syncFcmTokenIfLoggedIn(token);
      }
    } catch (e) {
      if (kDebugMode) log('Gagal mengambil FCM token: $e');
    }
  }

  /// Mengirim FCM token hanya jika user login dan belum berhasil tersinkronisasi.
  Future<void> _syncFcmTokenIfLoggedIn(String fcmToken) async {
    if (_authNotifier.token == null || _lastSyncedFcmToken == fcmToken) return;
    final success = await _apiService.updateFCMToken(fcmToken);
    if (success) {
      _lastSyncedFcmToken = fcmToken;
    }
  }

  /// Fungsi yang dipanggil saat status autentikasi berubah.
  Future<void> _onAuthStateChanged() async {
    if (_authNotifier.token == null) {
      _lastSyncedFcmToken = null;
      _apiService.clearCache();
      return;
    }

    if (Firebase.apps.isEmpty) return;
    try {
      final String? fcmToken = await FirebaseMessaging.instance.getToken();
      if (fcmToken != null) {
        await _syncFcmTokenIfLoggedIn(fcmToken);
      }
    } catch (e) {
      if (kDebugMode) {
        log('Gagal mengambil FCM token saat login: $e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Sistem Poin Pelanggaran',
      navigatorKey: navigatorKey,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        primaryColor: const Color(0xFF0F172A), // Slate 900
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF10B981), // Emerald 500
        ),
        useMaterial3: true,
      ),
      home: Selector<AuthNotifier, bool>(
        selector: (_, auth) => auth.token != null,
        builder: (context, isLoggedIn, _) {
          return isLoggedIn ? const ParentDashboardPage() : const LoginPage();
        },
      ),
    );
  }
}
