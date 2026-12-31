import 'dart:developer';
import 'dart:io' show Platform;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:mobile_ortu/main.dart';

class ApiService {
  static const Duration _cacheTtl = Duration(minutes: 10);
  static const String _envBaseUrl = String.fromEnvironment('API_BASE_URL');

  final FlutterSecureStorage _storage = const FlutterSecureStorage();
  final AuthNotifier _authNotifier;
  late final Dio _dio;

  // Daftar kandidat server backend:
  // 1. --dart-define=API_BASE_URL=... jika disetel manual
  // 2. http://127.0.0.1:3000 (USB debugging HP fisik & emulator via `adb reverse tcp:3000 tcp:3000`)
  // 3. http://192.168.1.29:3000 (IP LAN Wi-Fi lokal PC saat tanpa kabel USB)
  // 4. http://10.0.2.2:3000 (fallback khusus Android Emulator)
  late final List<String> _candidateBaseUrls;
  late String _baseUrl;
  String? _lastLoginError;

  String get baseUrl => _baseUrl;
  String? get lastLoginError => _lastLoginError;

  // Cache memori untuk data statis/jarang berubah agar tidak mengulang request & parsing JSON.
  List<dynamic>? _cachedSchedules;
  DateTime? _schedulesCachedAt;
  List<dynamic>? _cachedViolationRules;
  DateTime? _rulesCachedAt;
  List<dynamic>? _cachedAchievements;
  DateTime? _achievementsCachedAt;

  ApiService({required this._authNotifier}) {
    if (_envBaseUrl.isNotEmpty) {
      _candidateBaseUrls = [_envBaseUrl];
    } else if (!kIsWeb && Platform.isAndroid) {
      _candidateBaseUrls = const [
        'http://127.0.0.1:3000',
        'http://192.168.1.29:3000',
        'http://10.0.2.2:3000',
      ];
    } else {
      _candidateBaseUrls = const ['http://127.0.0.1:3000'];
    }
    _baseUrl = _candidateBaseUrls.first;

    _dio = Dio(
      BaseOptions(
        baseUrl: _baseUrl,
        connectTimeout: const Duration(seconds: 6),
        receiveTimeout: const Duration(seconds: 15),
        sendTimeout: const Duration(seconds: 10),
        headers: const {'Accept': 'application/json'},
      ),
    );

    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          // Baca token dari memori terlebih dahulu agar menghindari dekripsi Android Keystore berulang.
          final token =
              _authNotifier.token ?? await _storage.read(key: 'jwt_token');

          if (token != null && token.isNotEmpty) {
            options.headers['Authorization'] = 'Bearer $token';
          }

          return handler.next(options);
        },
        onError: (DioException e, handler) async {
          // Coba fallback baseUrl secara otomatis bila gagal koneksi (misal pindah antara USB, Wi-Fi, atau emulator)
          final bool alreadyRetried =
              e.requestOptions.extra['_retriedFallback'] == true;
          if (!alreadyRetried && _isConnectivityError(e)) {
            final switched = await _switchToReachableBaseUrl();
            if (switched) {
              try {
                final retryOptions = e.requestOptions;
                retryOptions.baseUrl = _baseUrl;
                retryOptions.extra['_retriedFallback'] = true;
                final response = await _dio.fetch<dynamic>(retryOptions);
                return handler.resolve(response);
              } on DioException catch (retryErr) {
                return handler.next(retryErr);
              }
            }
          }

          final isLoginRequest = e.requestOptions.path.contains('/api/auth/login');
          if (e.response?.statusCode == 401 && !isLoginRequest) {
            if (kDebugMode) {
              log('Token tidak valid atau kedaluwarsa. Melakukan logout...');
            }
            clearCache();
            await _authNotifier.logout();
            // WAJIB reject agar Future yang menunggu tidak menggantung (memory leak) di Dio 5.
            return handler.reject(e);
          }
          return handler.next(e);
        },
      ),
    );
  }

  bool _isConnectivityError(DioException e) {
    return e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout ||
        (e.type == DioExceptionType.unknown && e.response == null);
  }

  /// Mencari kandidat baseUrl lain yang dapat dijangkau ketika baseUrl aktif gagal terkoneksi.
  Future<bool> _switchToReachableBaseUrl() async {
    if (_candidateBaseUrls.length <= 1) return false;

    final probeDio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 2),
        receiveTimeout: const Duration(seconds: 2),
      ),
    );

    try {
      for (final candidate in _candidateBaseUrls) {
        if (candidate == _baseUrl) continue;
        try {
          final res = await probeDio.get<dynamic>('$candidate/');
          if (res.statusCode != null && res.statusCode! < 500) {
            _baseUrl = candidate;
            _dio.options.baseUrl = candidate;
            if (kDebugMode) {
              log('Berhasil beralih baseUrl backend ke: $candidate');
            }
            return true;
          }
        } catch (_) {
          // Lanjut cek kandidat berikutnya
        }
      }
      return false;
    } finally {
      probeDio.close();
    }
  }

  List<dynamic> _extractList(dynamic raw) {
    if (raw is List<dynamic>) return raw;
    if (raw is Map && raw['data'] is List<dynamic>) {
      return raw['data'] as List<dynamic>;
    }
    return const [];
  }

  bool _isCacheValid(DateTime? cachedAt) {
    if (cachedAt == null) return false;
    return DateTime.now().difference(cachedAt) < _cacheTtl;
  }

  /// Menghapus seluruh cache data di memori (misal saat logout atau ganti akun).
  void clearCache() {
    _cachedSchedules = null;
    _schedulesCachedAt = null;
    _cachedViolationRules = null;
    _rulesCachedAt = null;
    _cachedAchievements = null;
    _achievementsCachedAt = null;
  }

  /// Menutup HTTP client saat provider dihapus untuk membebaskan koneksi/socket.
  void dispose() {
    clearCache();
    _dio.close();
  }

  /// Fungsi untuk login.
  /// Mengembalikan true jika berhasil, false jika gagal (detail error tersedia di [lastLoginError]).
  Future<bool> login(String username, String password) async {
    _lastLoginError = null;
    try {
      final response = await _dio.post<dynamic>(
        '/api/auth/login',
        data: {'username': username, 'password': password},
      );

      final data = response.data;
      if (response.statusCode == 200 &&
          data is Map &&
          data['token'] is String) {
        clearCache();
        await _authNotifier.setToken(data['token'] as String);
        return true;
      }
      _lastLoginError = 'Respons server tidak valid saat login.';
      return false;
    } on DioException catch (e) {
      if (kDebugMode) {
        log('Login error (baseUrl=$_baseUrl)', error: e);
      }
      final respData = e.response?.data;
      if (respData is Map && respData['message'] is String) {
        _lastLoginError = respData['message'] as String;
      } else if (_isConnectivityError(e)) {
        _lastLoginError =
            'Tidak dapat terhubung ke server ($_baseUrl). Pastikan backend menyala & jalankan adb reverse tcp:3000 tcp:3000 atau gunakan Wi-Fi yang sama.';
      } else {
        _lastLoginError = 'Login gagal. Periksa kembali username dan password Anda.';
      }
      return false;
    }
  }

  /// Mengambil daftar semua pelanggaran siswa yang terhubung.
  Future<List<dynamic>> getViolations() async {
    try {
      final response = await _dio.get<dynamic>('/api/violations');
      return _extractList(response.data);
    } on DioException catch (e) {
      if (kDebugMode) {
        log('Error fetching violations', error: e);
      }
      rethrow;
    }
  }

  /// Mengambil daftar semua data presensi siswa yang terhubung.
  Future<List<dynamic>> getAttendances() async {
    try {
      final response = await _dio.get<dynamic>('/api/attendances');
      return _extractList(response.data);
    } on DioException catch (e) {
      if (kDebugMode) {
        log('Error fetching attendances', error: e);
      }
      rethrow;
    }
  }

  /// Mengambil daftar jadwal pelajaran (memanfaatkan cache memori selama 10 menit).
  Future<List<dynamic>> getSchedules({bool forceRefresh = false}) async {
    if (!forceRefresh &&
        _cachedSchedules != null &&
        _isCacheValid(_schedulesCachedAt)) {
      return _cachedSchedules!;
    }

    try {
      final response = await _dio.get<dynamic>('/api/schedules');
      final list = _extractList(response.data);
      _cachedSchedules = list;
      _schedulesCachedAt = DateTime.now();
      return list;
    } on DioException catch (e) {
      if (kDebugMode) {
        log('Error fetching schedules', error: e);
      }
      rethrow;
    }
  }

  /// Mengambil daftar siswa yang terhubung dengan orang tua.
  Future<List<dynamic>> getStudents() async {
    try {
      final response = await _dio.get<dynamic>('/api/students');
      return _extractList(response.data);
    } on DioException catch (e) {
      if (kDebugMode) {
        log('Error fetching students', error: e);
      }
      rethrow;
    }
  }

  /// Mengambil daftar semua aturan pelanggaran (memanfaatkan cache memori selama 10 menit).
  Future<List<dynamic>> getViolationRules({bool forceRefresh = false}) async {
    if (!forceRefresh &&
        _cachedViolationRules != null &&
        _isCacheValid(_rulesCachedAt)) {
      return _cachedViolationRules!;
    }

    try {
      final response = await _dio.get<dynamic>('/api/violation-rules');
      final list = _extractList(response.data);
      _cachedViolationRules = list;
      _rulesCachedAt = DateTime.now();
      return list;
    } on DioException catch (e) {
      if (kDebugMode) {
        log('Error fetching violation rules', error: e);
      }
      rethrow;
    }
  }

  /// Mengambil daftar semua master prestasi pengurang poin (memanfaatkan cache memori selama 10 menit).
  Future<List<dynamic>> getAchievements({bool forceRefresh = false}) async {
    if (!forceRefresh &&
        _cachedAchievements != null &&
        _isCacheValid(_achievementsCachedAt)) {
      return _cachedAchievements!;
    }

    try {
      final response = await _dio.get<dynamic>('/api/achievements');
      final list = _extractList(response.data);
      _cachedAchievements = list;
      _achievementsCachedAt = DateTime.now();
      return list;
    } on DioException catch (e) {
      if (kDebugMode) {
        log('Error fetching achievements', error: e);
      }
      rethrow;
    }
  }

  /// Mengirimkan FCM token ke backend untuk disimpan.
  /// Mengembalikan true jika berhasil tersimpan di server.
  Future<bool> updateFCMToken(String fcmToken) async {
    try {
      final response = await _dio.put<dynamic>(
        '/api/users/fcm-token',
        data: {'fcmToken': fcmToken},
      );
      final ok = response.statusCode == 200;
      if (kDebugMode && ok) {
        log('FCM token berhasil dikirim ke backend.');
      }
      return ok;
    } on DioException catch (e) {
      if (kDebugMode) {
        log('Gagal mengirim FCM token: ${e.message}');
      }
      return false;
    }
  }
}
