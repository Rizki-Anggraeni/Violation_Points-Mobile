import 'dart:async';
import 'dart:developer';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:mobile_ortu/main.dart';
import 'package:mobile_ortu/pages/achievements_page.dart';
import 'package:mobile_ortu/pages/violation_history_page.dart';
import 'package:mobile_ortu/pages/violation_rules_page.dart';
import 'package:mobile_ortu/services/api_service.dart';
import 'package:mobile_ortu/theme/app_theme.dart';
import 'package:provider/provider.dart';

class _ScheduleDisplayItem {
  final int period;
  final String subject;
  final String timeRange;
  final String status;
  final int startMinutes;
  final int endMinutes;

  const _ScheduleDisplayItem({
    required this.period,
    required this.subject,
    required this.timeRange,
    required this.status,
    required this.startMinutes,
    required this.endMinutes,
  });
}

class _ViolationDisplayItem {
  final String name;
  final int points;
  final bool isAchievement;
  final String formattedTime;

  const _ViolationDisplayItem({
    required this.name,
    required this.points,
    required this.isAchievement,
    required this.formattedTime,
  });
}

class _ParsedViolation {
  final Map<String, dynamic> raw;
  final DateTime date;

  const _ParsedViolation(this.raw, this.date);
}

class ParentDashboardPage extends StatefulWidget {
  const ParentDashboardPage({super.key});

  @override
  State<ParentDashboardPage> createState() => _ParentDashboardPageState();
}

class _ParentDashboardPageState extends State<ParentDashboardPage>
    with WidgetsBindingObserver {
  // Reuse DateFormat instances agar tidak menginisialisasi simbol locale berulang kali di build().
  static final DateFormat _dayNameFormat = DateFormat('EEEE', 'id_ID');
  static final DateFormat _fullDateFormat =
      DateFormat('EEEE, d MMMM yyyy', 'id_ID');
  static final DateFormat _timeFormat = DateFormat('HH:mm', 'id_ID');
  static final DateFormat _recentDateFormat =
      DateFormat('d MMM yyyy, HH:mm', 'id_ID');
  static const Duration _autoRefreshInterval = Duration(seconds: 10);

  late final AuthNotifier _authNotifier;
  late final ApiService _apiService;
  StreamSubscription<void>? _pushRefreshSub;
  Timer? _autoRefreshTimer;

  bool _isLoading = true;
  bool _isFetching = false;
  bool _isForeground = true;
  String? _errorMessage;
  String? _lastDataSignature;

  // Data mentah dari server
  DateTime _selectedDate = DateTime.now();
  List<dynamic> _allViolations = const [];
  List<dynamic> _allAttendances = const [];
  List<dynamic> _schedules = const [];
  List<Map<String, dynamic>> _allStudents = const [];
  Map<String, dynamic>? _selectedStudent;

  // Data siap tampil (pre-computed di luar build() agar scroll ringan 60/120fps)
  String _formattedSelectedDate = '';
  List<_ScheduleDisplayItem> _scheduleItems = const [];
  List<_ViolationDisplayItem> _todayViolationItems = const [];
  List<_ViolationDisplayItem> _recentViolationItems = const [];
  int _selectedStudentRecordCount = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _authNotifier = context.read<AuthNotifier>();
    _apiService = context.read<ApiService>();
    _formattedSelectedDate = _fullDateFormat.format(_selectedDate);

    // Refresh otomatis secara real-time jika ada notifikasi FCM masuk / dibuka
    _pushRefreshSub = _authNotifier.onPushRefresh.listen((_) {
      _fetchData(showLoadingIndicator: false);
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _fetchData();
      _startAutoRefresh();
    });
  }

  void _startAutoRefresh() {
    _autoRefreshTimer?.cancel();
    if (!_isForeground) return;
    _autoRefreshTimer = Timer.periodic(_autoRefreshInterval, (_) {
      if (mounted && _isForeground) {
        _fetchData(showLoadingIndicator: false);
      }
    });
  }

  void _stopAutoRefresh() {
    _autoRefreshTimer?.cancel();
    _autoRefreshTimer = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _isForeground = true;
      _fetchData(showLoadingIndicator: false);
      _startAutoRefresh();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      // Hentikan timer saat aplikasi di background/layar mati agar hemat baterai & RAM.
      _isForeground = false;
      _stopAutoRefresh();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopAutoRefresh();
    _pushRefreshSub?.cancel();
    super.dispose();
  }

  String? _extractId(dynamic field) {
    if (field is Map) return field['_id']?.toString();
    return field?.toString();
  }

  bool _isSameLocalDay(DateTime a, DateTime b) {
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }

  /// Mengonversi jam pelajaran (mis. "07:00" atau "7:30") menjadi total menit sejak 00:00
  /// agar pengurutan jam paling pagi selalu akurat.
  int _parseTimeToMinutes(dynamic rawTime) {
    if (rawTime == null) return 24 * 60;
    final parts = rawTime.toString().trim().replaceAll('.', ':').split(':');
    if (parts.isEmpty) return 24 * 60;
    final hour = int.tryParse(parts[0]);
    final minute = parts.length > 1 ? int.tryParse(parts[1]) : 0;
    if (hour == null || minute == null) return 24 * 60;
    return hour * 60 + minute;
  }

  /// Membuat tanda tangan ringan dari data server untuk mendeteksi perubahan
  /// sehingga auto-refresh tidak memicu setState/rebuild sia-sia.
  String _computeDataSignature({
    required List<dynamic> violations,
    required List<dynamic> attendances,
    required List<dynamic> schedules,
    required List<Map<String, dynamic>> students,
  }) {
    final buf = StringBuffer()
      ..write('v:${violations.length}|')
      ..write('a:${attendances.length}|')
      ..write('sc:${schedules.length}|')
      ..write('st:${students.length}|');

    for (final s in students) {
      buf
        ..write(s['_id'])
        ..write(':')
        ..write(s['total_points'])
        ..write(';');
    }
    for (final v in violations) {
      if (v is Map) {
        buf
          ..write(v['_id'])
          ..write(':')
          ..write(v['updatedAt'] ?? v['createdAt'])
          ..write(';');
      }
    }
    for (final a in attendances) {
      if (a is Map) {
        buf
          ..write(a['_id'])
          ..write(':')
          ..write(a['status'])
          ..write(':')
          ..write(a['updatedAt'] ?? a['date'])
          ..write(';');
      }
    }
    return buf.toString();
  }

  /// Mengambil data dari backend dengan proteksi anti-request ganda.
  Future<void> _fetchData({
    bool showLoadingIndicator = true,
    bool forceRefreshStatic = false,
  }) async {
    if (_isFetching) return;
    _isFetching = true;

    if (showLoadingIndicator && mounted) {
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });
    }

    try {
      final responses = await Future.wait<List<dynamic>>([
        _apiService.getViolations(),
        _apiService.getAttendances(),
        _apiService.getSchedules(forceRefresh: forceRefreshStatic),
        _apiService.getStudents(),
      ]);

      if (!mounted) return;

      final students = responses[3]
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(growable: false);

      // Pertahankan siswa yang sedang dipilih user agar tidak kembali ke siswa pertama saat refresh.
      final previousSelectedId = _selectedStudent?['_id']?.toString();
      Map<String, dynamic>? nextSelected;
      if (students.isNotEmpty) {
        nextSelected = students.firstWhere(
          (s) => s['_id']?.toString() == previousSelectedId,
          orElse: () => students.first,
        );
      }

      final nextSignature = _computeDataSignature(
        violations: responses[0],
        attendances: responses[1],
        schedules: responses[2],
        students: students,
      );

      // Lewati rebuild UI bila data tidak berubah saat auto-refresh agar tetap ringan.
      if (!showLoadingIndicator &&
          !_isLoading &&
          _errorMessage == null &&
          nextSignature == _lastDataSignature) {
        return;
      }

      _allViolations = responses[0];
      _allAttendances = responses[1];
      _schedules = responses[2];
      _allStudents = students;
      _selectedStudent = nextSelected;
      _lastDataSignature = nextSignature;

      _recomputeDisplayData();

      setState(() {
        _errorMessage = null;
        _isLoading = false;
      });
    } catch (e) {
      if (mounted) {
        if (e is! DioException || e.response?.statusCode != 401) {
          if (kDebugMode) {
            log('Error fetching dashboard data', error: e);
          }
          setState(() {
            // Hanya tampilkan layar error penuh jika belum punya data siswa sama sekali.
            if (_allStudents.isEmpty) {
              _errorMessage =
                  'Gagal memuat data. Periksa koneksi internet Anda.';
            }
            _isLoading = false;
          });
        }
      }
    } finally {
      _isFetching = false;
    }
  }

  _ViolationDisplayItem _mapViolationItem(
    Map<String, dynamic> vMap,
    String formattedTime,
  ) {
    final rule = vMap['rule_id'];
    final achievement = vMap['achievement_id'];
    final recordType = vMap['record_type']?.toString();

    final int points = (rule is Map && rule['points'] is num)
        ? (rule['points'] as num).toInt()
        : (achievement is Map && achievement['points_reduction'] is num)
            ? -(achievement['points_reduction'] as num).abs().toInt()
            : 0;

    final bool isAchievement = recordType == 'achievement' || points < 0;

    final String name = (rule is Map ? rule['violation_name']?.toString() : null) ??
        (achievement is Map
            ? achievement['achievement_name']?.toString()
            : null) ??
        (isAchievement ? 'Catatan Prestasi' : 'Catatan Pelanggaran');

    return _ViolationDisplayItem(
      name: name,
      points: points,
      isAchievement: isAchievement,
      formattedTime: formattedTime,
    );
  }

  /// Memproses & memfilter semua data sekali di luar build() untuk performa optimal.
  void _recomputeDisplayData() {
    _formattedSelectedDate = _fullDateFormat.format(_selectedDate);

    final selectedStudent = _selectedStudent;
    if (selectedStudent == null) {
      _scheduleItems = const [];
      _todayViolationItems = const [];
      _recentViolationItems = const [];
      _selectedStudentRecordCount = 0;
      return;
    }

    final studentId = selectedStudent['_id']?.toString();
    final studentClassId = _extractId(selectedStudent['class_id']);

    // 1. Bangun peta status presensi hari ini berdasar scheduleId untuk lookup O(1).
    final Map<String, String> attendanceStatusByScheduleId = {};
    for (final rawAtt in _allAttendances) {
      if (rawAtt is! Map) continue;
      if (_extractId(rawAtt['student_id']) != studentId) continue;

      final dateStr = rawAtt['date']?.toString();
      if (dateStr == null) continue;
      final parsedDate = DateTime.tryParse(dateStr)?.toLocal();
      if (parsedDate == null || !_isSameLocalDay(parsedDate, _selectedDate)) {
        continue;
      }

      final scheduleId = _extractId(rawAtt['schedule_id']);
      if (scheduleId != null) {
        attendanceStatusByScheduleId[scheduleId] =
            rawAtt['status']?.toString() ?? 'Belum Ada Info';
      }
    }

    // 2. Filter jadwal untuk hari terpilih & pasangkan status presensi dalam O(1).
    final dayNameLower = _dayNameFormat.format(_selectedDate).toLowerCase();
    final List<_ScheduleDisplayItem> rawSchedules = [];
    for (final rawSchedule in _schedules) {
      if (rawSchedule is! Map) continue;
      final scheduleDay = rawSchedule['day']?.toString().toLowerCase();
      if (scheduleDay != dayNameLower) continue;

      // Jika jadwal punya class_id dan siswa punya class_id, pastikan kelas cocok.
      final scheduleClassId = _extractId(rawSchedule['class_id']);
      if (studentClassId != null &&
          scheduleClassId != null &&
          scheduleClassId != studentClassId) {
        continue;
      }

      final scheduleId = rawSchedule['_id']?.toString();
      final subject = rawSchedule['subject']?.toString() ?? 'Mata Pelajaran';
      final isBreak = subject.toLowerCase().contains('istirahat');
      final status = isBreak
          ? 'Istirahat'
          : ((scheduleId != null
                  ? attendanceStatusByScheduleId[scheduleId]
                  : null) ??
              'Belum Ada Info');

      final startTime = rawSchedule['start_time'];
      final endTime = rawSchedule['end_time'];

      rawSchedules.add(
        _ScheduleDisplayItem(
          period: 0,
          subject: subject,
          timeRange: '${startTime ?? '-'} - ${endTime ?? '-'}',
          status: status,
          startMinutes: _parseTimeToMinutes(startTime),
          endMinutes: _parseTimeToMinutes(endTime),
        ),
      );
    }

    // Urutkan jadwal berdasarkan jam pelajaran paling pagi di atas.
    rawSchedules.sort((a, b) {
      final startDiff = a.startMinutes.compareTo(b.startMinutes);
      if (startDiff != 0) return startDiff;
      return a.endMinutes.compareTo(b.endMinutes);
    });

    final List<_ScheduleDisplayItem> nextSchedules = [
      for (int i = 0; i < rawSchedules.length; i++)
        _ScheduleDisplayItem(
          period: i + 1,
          subject: rawSchedules[i].subject,
          timeRange: rawSchedules[i].timeRange,
          status: rawSchedules[i].status,
          startMinutes: rawSchedules[i].startMinutes,
          endMinutes: rawSchedules[i].endMinutes,
        ),
    ];

    // 3. Parse tanggal catatan pelanggaran & prestasi siswa sekali saja.
    final List<_ParsedViolation> studentViolations = [];
    final List<_ViolationDisplayItem> todayItems = [];

    for (final rawV in _allViolations) {
      if (rawV is! Map) continue;
      if (_extractId(rawV['student_id']) != studentId) continue;

      final vMap = Map<String, dynamic>.from(rawV);
      final parsedDate =
          DateTime.tryParse((vMap['createdAt'] ?? vMap['date'])?.toString() ?? '')
                  ?.toLocal() ??
              DateTime.fromMillisecondsSinceEpoch(0);

      studentViolations.add(_ParsedViolation(vMap, parsedDate));

      if (_isSameLocalDay(parsedDate, _selectedDate)) {
        todayItems.add(
          _mapViolationItem(
            vMap,
            'Dicatat pukul ${_timeFormat.format(parsedDate)} WIB',
          ),
        );
      }
    }

    studentViolations.sort((a, b) => b.date.compareTo(a.date));

    final List<_ViolationDisplayItem> recentItems = studentViolations
        .take(5)
        .map(
          (item) => _mapViolationItem(
            item.raw,
            '${_recentDateFormat.format(item.date)} WIB',
          ),
        )
        .toList(growable: false);

    _scheduleItems = nextSchedules;
    _todayViolationItems = todayItems;
    _recentViolationItems = recentItems;
    _selectedStudentRecordCount = studentViolations.length;
  }

  Future<void> _selectDate(BuildContext context) async {
    final DateTime? picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2023),
      lastDate: DateTime(2030),
    );
    if (picked != null && !_isSameLocalDay(picked, _selectedDate)) {
      _selectedDate = picked;
      _recomputeDisplayData();
      setState(() {});
    }
  }

  void _onStudentChanged(Map<String, dynamic>? newValue) {
    if (newValue == null || newValue['_id'] == _selectedStudent?['_id']) {
      return;
    }
    _selectedStudent = newValue;
    _selectedDate = DateTime.now();
    _recomputeDisplayData();
    setState(() {});
  }

  Future<void> _openViolationRules() async {
    _stopAutoRefresh();
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => const ViolationRulesPage(),
      ),
    );
    if (mounted) {
      _fetchData(showLoadingIndicator: false);
      _startAutoRefresh();
    }
  }

  Future<void> _openAchievements() async {
    _stopAutoRefresh();
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => const AchievementsPage(),
      ),
    );
    if (mounted) {
      _fetchData(showLoadingIndicator: false);
      _startAutoRefresh();
    }
  }

  Future<void> _openAllViolationHistory() async {
    final student = _selectedStudent;
    if (student == null) return;

    final studentId = student['_id']?.toString() ?? '';
    final studentName = student['name']?.toString() ?? 'Siswa';

    _stopAutoRefresh();
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ViolationHistoryPage(
          studentId: studentId,
          studentName: studentName,
          initialViolations: _allViolations,
        ),
      ),
    );
    if (mounted) {
      _fetchData(showLoadingIndicator: false);
      _startAutoRefresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final selectedStudent = _selectedStudent;

    return Scaffold(
      appBar: AppBar(
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Portal Wali Murid',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
            Text(
              'SMK Negeri Pringsurat',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w400,
                color: Color(0xFFCBD5E1),
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.emoji_events_outlined, size: 22),
            tooltip: 'Daftar Prestasi',
            onPressed: _openAchievements,
          ),
          IconButton(
            icon: const Icon(Icons.gavel_outlined, size: 22),
            tooltip: 'Aturan Pelanggaran',
            onPressed: _openViolationRules,
          ),
          IconButton(
            icon: const Icon(Icons.logout, size: 22),
            tooltip: 'Keluar',
            onPressed: () {
              _apiService.clearCache();
              _authNotifier.logout();
            },
          ),
        ],
      ),
      body: SafeArea(
        child: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : _errorMessage != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.cloud_off_outlined,
                            size: 40,
                            color: AppColors.danger,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            _errorMessage!,
                            style: const TextStyle(
                              color: AppColors.textSecondary,
                              fontSize: 14,
                            ),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 16),
                          ElevatedButton.icon(
                            onPressed: () =>
                                _fetchData(forceRefreshStatic: true),
                            icon: const Icon(Icons.refresh, size: 18),
                            label: const Text('Coba Lagi'),
                          ),
                        ],
                      ),
                    ),
                  )
                : RefreshIndicator(
                    color: AppColors.primary,
                    onRefresh: () => _fetchData(
                      showLoadingIndicator: false,
                      forceRefreshStatic: true,
                    ),
                    // CustomScrollView + SliverList menjaga scrolling tetap ringan & lazy.
                    child: CustomScrollView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      slivers: [
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                          sliver: SliverToBoxAdapter(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (selectedStudent != null) ...[
                                  _StudentIdentityCard(
                                    student: selectedStudent,
                                    allStudents: _allStudents,
                                    onStudentChanged: _onStudentChanged,
                                  ),
                                  const SizedBox(height: 12),
                                  _SummaryMetricsRow(
                                    student: selectedStudent,
                                    recordCount: _selectedStudentRecordCount,
                                  ),
                                  const SizedBox(height: 12),
                                ],
                                // Tombol akses cepat Daftar Prestasi & Aturan Pelanggaran
                                _QuickReferenceRow(
                                  onOpenAchievements: _openAchievements,
                                  onOpenRules: _openViolationRules,
                                ),
                                const SizedBox(height: 12),
                                _DatePickerCard(
                                  formattedDate: _formattedSelectedDate,
                                  onTap: () => _selectDate(context),
                                ),
                                const SizedBox(height: 20),
                                if (selectedStudent != null)
                                  const _SectionHeader(
                                    title: 'Jadwal & Status Presensi',
                                  ),
                              ],
                            ),
                          ),
                        ),
                        if (selectedStudent != null) ...[
                          if (_scheduleItems.isEmpty)
                            const SliverPadding(
                              padding: EdgeInsets.symmetric(horizontal: 16),
                              sliver: SliverToBoxAdapter(
                                child: _EmptyStateCard(
                                  icon: Icons.calendar_today_outlined,
                                  text:
                                      'Tidak ada jadwal pelajaran pada tanggal ini.',
                                ),
                              ),
                            )
                          else
                            SliverPadding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 16),
                              sliver: SliverList.builder(
                                itemCount: _scheduleItems.length,
                                itemBuilder: (context, index) => _ScheduleTile(
                                  item: _scheduleItems[index],
                                ),
                              ),
                            ),
                          const SliverPadding(
                            padding: EdgeInsets.fromLTRB(16, 20, 16, 0),
                            sliver: SliverToBoxAdapter(
                              child: _SectionHeader(
                                title: 'Catatan Poin Hari Ini',
                              ),
                            ),
                          ),
                          if (_todayViolationItems.isEmpty)
                            const SliverPadding(
                              padding: EdgeInsets.symmetric(horizontal: 16),
                              sliver: SliverToBoxAdapter(
                                child: _EmptyStateCard(
                                  icon: Icons.check_circle_outline,
                                  text:
                                      'Tidak ada catatan pelanggaran atau prestasi pada tanggal ini.',
                                ),
                              ),
                            )
                          else
                            SliverPadding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 16),
                              sliver: SliverList.builder(
                                itemCount: _todayViolationItems.length,
                                itemBuilder: (context, index) => _ViolationTile(
                                  item: _todayViolationItems[index],
                                ),
                              ),
                            ),
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
                            sliver: SliverToBoxAdapter(
                              child: _SectionHeader(
                                title: 'Riwayat Pelanggaran & Prestasi',
                                trailing: TextButton(
                                  onPressed: _openAllViolationHistory,
                                  style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                    minimumSize: Size.zero,
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  child: const Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text('Lihat Semua'),
                                      SizedBox(width: 4),
                                      Icon(Icons.arrow_forward, size: 15),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                          if (_recentViolationItems.isEmpty)
                            const SliverPadding(
                              padding: EdgeInsets.fromLTRB(16, 0, 16, 24),
                              sliver: SliverToBoxAdapter(
                                child: _EmptyStateCard(
                                  icon: Icons.history_outlined,
                                  text:
                                      'Belum ada riwayat pelanggaran atau prestasi yang tercatat.',
                                ),
                              ),
                            )
                          else
                            SliverPadding(
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                              sliver: SliverList.builder(
                                itemCount: _recentViolationItems.length,
                                itemBuilder: (context, index) => _ViolationTile(
                                  item: _recentViolationItems[index],
                                ),
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  final Widget? trailing;

  const _SectionHeader({required this.title, this.trailing});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Text(
              title,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

class _StudentIdentityCard extends StatelessWidget {
  final Map<String, dynamic> student;
  final List<Map<String, dynamic>> allStudents;
  final ValueChanged<Map<String, dynamic>?> onStudentChanged;

  const _StudentIdentityCard({
    required this.student,
    required this.allStudents,
    required this.onStudentChanged,
  });

  @override
  Widget build(BuildContext context) {
    final studentName = student['name']?.toString() ?? 'Nama Siswa';
    final studentNis = student['nis']?.toString() ?? '-';
    final classObj = student['class_id'];
    final studentClass =
        (classObj is Map ? classObj['name']?.toString() : null) ?? '-';
    final teacherObj = student['homeroom_teacher'];
    final teacherName =
        teacherObj is Map ? teacherObj['name']?.toString() : null;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: AppColors.surfaceMuted,
                  borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                  border: Border.all(color: AppColors.border),
                ),
                child: const Icon(
                  Icons.person_outline,
                  color: AppColors.textMuted,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      studentName,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'NIS: $studentNis · Kelas $studentClass',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textMuted,
                      ),
                    ),
                    if (teacherName != null && teacherName.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        'Wali Kelas: $teacherName',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (allStudents.length > 1) ...[
            const SizedBox(height: 12),
            const Divider(height: 1),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: AppColors.surfaceMuted,
                borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                border: Border.all(color: AppColors.border),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<Map<String, dynamic>>(
                  value: student,
                  isExpanded: true,
                  isDense: true,
                  icon: const Icon(
                    Icons.keyboard_arrow_down,
                    color: AppColors.textMuted,
                  ),
                  items: allStudents
                      .map(
                        (s) => DropdownMenuItem<Map<String, dynamic>>(
                          value: s,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Text(
                              '${s['name'] ?? 'Siswa'} (NIS: ${s['nis'] ?? '-'})',
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                                color: AppColors.textPrimary,
                              ),
                            ),
                          ),
                        ),
                      )
                      .toList(growable: false),
                  onChanged: onStudentChanged,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _SummaryMetricsRow extends StatelessWidget {
  final Map<String, dynamic> student;
  final int recordCount;

  const _SummaryMetricsRow({
    required this.student,
    required this.recordCount,
  });

  @override
  Widget build(BuildContext context) {
    const int maxPoints = 100;
    final rawTotal = student['total_points'];
    final int violationPoints = rawTotal is num
        ? rawTotal.toInt()
        : (int.tryParse(rawTotal?.toString() ?? '0') ?? 0);
    final int remainingPoints = (maxPoints - violationPoints).clamp(0, maxPoints);

    final String statusText;
    final Color statusDot;
    final Color barColor;
    final bool isDanger;

    if (remainingPoints >= 80) {
      statusText = 'Sangat Baik';
      statusDot = AppColors.success;
      barColor = AppColors.primary;
      isDanger = false;
    } else if (remainingPoints >= 50) {
      statusText = 'Perlu Perhatian';
      statusDot = AppColors.warning;
      barColor = AppColors.warning;
      isDanger = false;
    } else {
      statusText = 'Panggilan Ortu';
      statusDot = AppColors.danger;
      barColor = AppColors.danger;
      isDanger = true;
    }

    return Row(
      children: [
        Expanded(
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(AppTheme.radiusLg),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Sisa Poin Kedisiplinan',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textMuted,
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(
                      '$remainingPoints',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                        color:
                            isDanger ? AppColors.danger : AppColors.textPrimary,
                      ),
                    ),
                    const Text(
                      ' / 100',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textSubtle,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                StatusDot(
                  color: statusDot,
                  label: statusText,
                  textStyle: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    value: remainingPoints / maxPoints,
                    minHeight: 5,
                    backgroundColor: AppColors.divider,
                    valueColor: AlwaysStoppedAnimation<Color>(barColor),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(AppTheme.radiusLg),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        'Total Poin Pelanggaran',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ),
                    Icon(
                      Icons.shield_outlined,
                      size: 16,
                      color: AppColors.textSubtle,
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(
                      '$violationPoints',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                        color: violationPoints > 0
                            ? AppColors.danger
                            : AppColors.textPrimary,
                      ),
                    ),
                    const Text(
                      ' Poin',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textSubtle,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 19),
                Text(
                  '$recordCount catatan tersimpan',
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textSubtle,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _QuickReferenceRow extends StatelessWidget {
  final VoidCallback onOpenAchievements;
  final VoidCallback onOpenRules;

  const _QuickReferenceRow({
    required this.onOpenAchievements,
    required this.onOpenRules,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: _QuickActionButton(
            icon: Icons.emoji_events_outlined,
            title: 'Daftar Prestasi',
            subtitle: 'Poin pengurangan',
            iconColor: AppColors.primary,
            onTap: onOpenAchievements,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _QuickActionButton(
            icon: Icons.gavel_outlined,
            title: 'Aturan Poin',
            subtitle: 'Tata tertib sekolah',
            iconColor: AppColors.textSecondary,
            onTap: onOpenRules,
          ),
        ),
      ],
    );
  }
}

class _QuickActionButton extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final Color iconColor;
  final VoidCallback onTap;

  const _QuickActionButton({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.iconColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(AppTheme.radiusLg),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTheme.radiusLg),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(
            children: [
              Icon(icon, color: iconColor, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(
                Icons.chevron_right,
                size: 18,
                color: AppColors.textSubtle,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DatePickerCard extends StatelessWidget {
  final String formattedDate;
  final VoidCallback onTap;

  const _DatePickerCard({
    required this.formattedDate,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(AppTheme.radiusLg),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTheme.radiusLg),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.calendar_today_outlined,
                color: AppColors.textMuted,
                size: 18,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Tanggal Presensi',
                      style: TextStyle(
                        color: AppColors.textMuted,
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      formattedDate,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                        color: AppColors.textPrimary,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const Text(
                'Ubah',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppColors.primary,
                ),
              ),
              const SizedBox(width: 2),
              const Icon(
                Icons.keyboard_arrow_down,
                color: AppColors.primary,
                size: 18,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ScheduleTile extends StatelessWidget {
  final _ScheduleDisplayItem item;

  const _ScheduleTile({required this.item});

  Color _statusDotColor(String status) {
    switch (status.toUpperCase()) {
      case 'HADIR':
        return AppColors.success;
      case 'ALPA':
      case 'ALFA':
        return AppColors.danger;
      case 'SAKIT':
        return AppColors.warning;
      case 'IZIN':
        return AppColors.info;
      default:
        return AppColors.textSubtle;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: AppColors.surfaceMuted,
              borderRadius: BorderRadius.circular(AppTheme.radiusMd),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Text(
                  'JAM',
                  style: TextStyle(
                    fontSize: 8,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textMuted,
                  ),
                ),
                Text(
                  '${item.period}',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                    height: 1.1,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.subject,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  item.timeRange,
                  style: const TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          StatusDot(
            color: _statusDotColor(item.status),
            label: item.status,
          ),
        ],
      ),
    );
  }
}

class _ViolationTile extends StatelessWidget {
  final _ViolationDisplayItem item;

  const _ViolationTile({required this.item});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  item.formattedTime,
                  style: const TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          PointBadge(
            points: item.points,
            forceAchievement: item.isAchievement,
          ),
        ],
      ),
    );
  }
}

class _EmptyStateCard extends StatelessWidget {
  final IconData icon;
  final String text;

  const _EmptyStateCard({
    required this.icon,
    required this.text,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Icon(icon, color: AppColors.textSubtle, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                color: AppColors.textMuted,
                fontSize: 13,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
