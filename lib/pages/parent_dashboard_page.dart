import 'dart:async';
import 'dart:developer';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:mobile_ortu/main.dart';
import 'package:mobile_ortu/pages/violation_history_page.dart';
import 'package:mobile_ortu/pages/violation_rules_page.dart';
import 'package:mobile_ortu/services/api_service.dart';
import 'package:provider/provider.dart';

class _ScheduleDisplayItem {
  final String subject;
  final String timeRange;
  final String status;
  final int startMinutes;
  final int endMinutes;

  const _ScheduleDisplayItem({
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
  final String formattedTime;

  const _ViolationDisplayItem({
    required this.name,
    required this.points,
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

  /// Memproses & memfilter semua data sekali di luar build() untuk performa optimal.
  void _recomputeDisplayData() {
    _formattedSelectedDate = _fullDateFormat.format(_selectedDate);

    final selectedStudent = _selectedStudent;
    if (selectedStudent == null) {
      _scheduleItems = const [];
      _todayViolationItems = const [];
      _recentViolationItems = const [];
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
            rawAtt['status']?.toString() ?? 'Belum ada data';
      }
    }

    // 2. Filter jadwal untuk hari terpilih & pasangkan status presensi dalam O(1).
    final dayNameLower = _dayNameFormat.format(_selectedDate).toLowerCase();
    final List<_ScheduleDisplayItem> nextSchedules = [];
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
              'Belum ada data');

      final startTime = rawSchedule['start_time'];
      final endTime = rawSchedule['end_time'];

      nextSchedules.add(
        _ScheduleDisplayItem(
          subject: subject,
          timeRange: '${startTime ?? '-'} - ${endTime ?? '-'}',
          status: status,
          startMinutes: _parseTimeToMinutes(startTime),
          endMinutes: _parseTimeToMinutes(endTime),
        ),
      );
    }

    // Urutkan jadwal berdasarkan jam pelajaran paling pagi di atas.
    nextSchedules.sort((a, b) {
      final startDiff = a.startMinutes.compareTo(b.startMinutes);
      if (startDiff != 0) return startDiff;
      return a.endMinutes.compareTo(b.endMinutes);
    });

    // 3. Parse tanggal pelanggaran siswa sekali saja untuk filter hari ini & 5 terbaru.
    final List<_ParsedViolation> studentViolations = [];
    final List<_ViolationDisplayItem> todayItems = [];

    for (final rawV in _allViolations) {
      if (rawV is! Map) continue;
      if (_extractId(rawV['student_id']) != studentId) continue;

      final vMap = Map<String, dynamic>.from(rawV);
      final parsedDate =
          DateTime.tryParse(vMap['createdAt']?.toString() ?? '')?.toLocal() ??
              DateTime.fromMillisecondsSinceEpoch(0);

      studentViolations.add(_ParsedViolation(vMap, parsedDate));

      if (_isSameLocalDay(parsedDate, _selectedDate)) {
        final rule = vMap['rule_id'];
        todayItems.add(
          _ViolationDisplayItem(
            name: (rule is Map ? rule['violation_name']?.toString() : null) ??
                'Nama Pelanggaran Tidak Diketahui',
            points: (rule is Map && rule['points'] is num)
                ? (rule['points'] as num).toInt()
                : 0,
            formattedTime: 'Dicatat pukul ${_timeFormat.format(parsedDate)}',
          ),
        );
      }
    }

    studentViolations.sort((a, b) => b.date.compareTo(a.date));

    final List<_ViolationDisplayItem> recentItems =
        studentViolations.take(5).map((item) {
      final rule = item.raw['rule_id'];
      return _ViolationDisplayItem(
        name: (rule is Map ? rule['violation_name']?.toString() : null) ??
            'Nama Pelanggaran Tidak Diketahui',
        points: (rule is Map && rule['points'] is num)
            ? (rule['points'] as num).toInt()
            : 0,
        formattedTime: 'Dicatat pada ${_recentDateFormat.format(item.date)}',
      );
    }).toList(growable: false);

    _scheduleItems = nextSchedules;
    _todayViolationItems = todayItems;
    _recentViolationItems = recentItems;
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
    if (newValue == null ||
        newValue['_id'] == _selectedStudent?['_id']) {
      return;
    }
    _selectedStudent = newValue;
    _selectedDate = DateTime.now();
    _recomputeDisplayData();
    setState(() {});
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
      backgroundColor: Colors.grey[100],
      appBar: AppBar(
        title: const Text(
          'Dashboard Siswa',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.grey[100],
        foregroundColor: Colors.black87,
        actions: [
          IconButton(
            icon: const Icon(Icons.gavel),
            tooltip: 'Lihat Aturan',
            onPressed: () async {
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
            },
          ),
          IconButton(
            icon: const Icon(Icons.logout),
            tooltip: 'Logout',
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
                      padding: const EdgeInsets.all(24.0),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _errorMessage!,
                            style: const TextStyle(color: Colors.red),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 16),
                          ElevatedButton.icon(
                            onPressed: () =>
                                _fetchData(forceRefreshStatic: true),
                            icon: const Icon(Icons.refresh),
                            label: const Text('Coba Lagi'),
                          ),
                        ],
                      ),
                    ),
                  )
                : RefreshIndicator(
                    onRefresh: () => _fetchData(
                      showLoadingIndicator: false,
                      forceRefreshStatic: true,
                    ),
                    // CustomScrollView + SliverList menggantikan nested ListView(shrinkWrap: true)
                    // agar rendering item tetap lazy dan bebas lag saat scroll di perangkat mobile.
                    child: CustomScrollView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      slivers: [
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                          sliver: SliverToBoxAdapter(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (selectedStudent != null)
                                  _ProfileCard(student: selectedStudent),
                                if (_allStudents.length > 1)
                                  _StudentSelector(
                                    students: _allStudents,
                                    selectedStudent: selectedStudent,
                                    onChanged: _onStudentChanged,
                                  ),
                                const SizedBox(height: 20),
                                _DatePickerCard(
                                  formattedDate: _formattedSelectedDate,
                                  onTap: () => _selectDate(context),
                                ),
                                const SizedBox(height: 20),
                                if (selectedStudent != null)
                                  const _SectionHeader(
                                    title: 'Jadwal & Presensi Hari Ini',
                                  ),
                              ],
                            ),
                          ),
                        ),
                        if (selectedStudent != null) ...[
                          if (_scheduleItems.isEmpty)
                            SliverPadding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 16),
                              sliver: SliverToBoxAdapter(
                                child: _InfoCard(
                                  icon: Icons.calendar_month_outlined,
                                  text:
                                      'Tidak ada jadwal pelajaran pada hari ini.',
                                  bgColor: Colors.grey[200]!,
                                  textColor: Colors.black54,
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
                                title: 'Pelanggaran Hari Ini',
                              ),
                            ),
                          ),
                          if (_todayViolationItems.isEmpty)
                            SliverPadding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 16),
                              sliver: SliverToBoxAdapter(
                                child: _InfoCard(
                                  icon: Icons.verified_outlined,
                                  text:
                                      'Tidak ada catatan pelanggaran pada tanggal ini.',
                                  bgColor: Colors.green.shade800.withAlpha(26),
                                  textColor: Colors.green[800]!,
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
                                title: '5 Pelanggaran Terakhir',
                                trailing: TextButton.icon(
                                  onPressed: _openAllViolationHistory,
                                  icon: const Icon(Icons.history, size: 18),
                                  label: const Text('Lihat Semua'),
                                  style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6,
                                    ),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          if (_recentViolationItems.isEmpty)
                            SliverPadding(
                              padding:
                                  const EdgeInsets.fromLTRB(16, 0, 16, 24),
                              sliver: SliverToBoxAdapter(
                                child: _InfoCard(
                                  icon: Icons.history_edu_outlined,
                                  text:
                                      'Tidak ada riwayat pelanggaran yang tercatat.',
                                  bgColor: Colors.grey[200]!,
                                  textColor: Colors.black54,
                                ),
                              ),
                            )
                          else
                            SliverPadding(
                              padding:
                                  const EdgeInsets.fromLTRB(16, 0, 16, 24),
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
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Text(
              title,
              style: Theme.of(context)
                  .textTheme
                  .titleLarge
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

class _ProfileCard extends StatelessWidget {
  final Map<String, dynamic> student;

  const _ProfileCard({required this.student});

  @override
  Widget build(BuildContext context) {
    final studentName = student['name']?.toString() ?? 'Nama Siswa';
    final studentNis = student['nis']?.toString() ?? '-';
    final classObj = student['class_id'];
    final studentClass =
        (classObj is Map ? classObj['name']?.toString() : null) ??
            'Belum ada kelas';
    final totalPoin = student['total_points']?.toString() ?? '0';

    return RepaintBoundary(
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          gradient: const LinearGradient(
            colors: [Color(0xFF1E3A8A), Color(0xFF3B82F6)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF3B82F6).withAlpha(77),
              blurRadius: 10,
              offset: const Offset(0, 5),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const CircleAvatar(
                  radius: 28,
                  backgroundColor: Colors.white,
                  child: Icon(
                    Icons.person_outline,
                    size: 32,
                    color: Color(0xFF1E3A8A),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        studentName,
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'NIS: $studentNis | $studentClass',
                        style:
                            TextStyle(color: Colors.blue[100], fontSize: 14),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: Colors.black.withAlpha(26),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Total Poin Pelanggaran',
                    style: TextStyle(color: Colors.white, fontSize: 16),
                  ),
                  Text(
                    totalPoin,
                    style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StudentSelector extends StatelessWidget {
  final List<Map<String, dynamic>> students;
  final Map<String, dynamic>? selectedStudent;
  final ValueChanged<Map<String, dynamic>?> onChanged;

  const _StudentSelector({
    required this.students,
    required this.selectedStudent,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey[300]!),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<Map<String, dynamic>>(
          value: selectedStudent,
          isExpanded: true,
          icon: const Icon(Icons.switch_account_outlined, color: Colors.blue),
          items: students
              .map(
                (student) => DropdownMenuItem<Map<String, dynamic>>(
                  value: student,
                  child: Text(
                    student['name']?.toString() ?? 'Siswa',
                    style: const TextStyle(
                      fontWeight: FontWeight.w500,
                      fontSize: 16,
                    ),
                  ),
                ),
              )
              .toList(growable: false),
          onChanged: onChanged,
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
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.grey[300]!),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Row(
                children: [
                  const Icon(
                    Icons.calendar_today_outlined,
                    color: Colors.blue,
                    size: 20,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Tanggal Laporan',
                          style: TextStyle(color: Colors.grey, fontSize: 12),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          formattedDate,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const Icon(
              Icons.arrow_drop_down_circle_outlined,
              color: Colors.grey,
            ),
          ],
        ),
      ),
    );
  }
}

class _AttendanceBadge extends StatelessWidget {
  final String status;

  const _AttendanceBadge({required this.status});

  @override
  Widget build(BuildContext context) {
    final normalized = status.toUpperCase();
    final Color bgColor;
    final Color textColor;
    final IconData icon;

    switch (normalized) {
      case 'HADIR':
        bgColor = Colors.green.shade800.withAlpha(26);
        textColor = Colors.green[800]!;
        icon = Icons.check_circle_outline;
      case 'SAKIT':
        bgColor = Colors.orange.shade800.withAlpha(26);
        textColor = Colors.orange[800]!;
        icon = Icons.sick_outlined;
      case 'IZIN':
        bgColor = Colors.blue.shade800.withAlpha(26);
        textColor = Colors.blue[800]!;
        icon = Icons.info_outline;
      case 'ISTIRAHAT':
        bgColor = Colors.grey.shade600.withAlpha(26);
        textColor = Colors.grey[700]!;
        icon = Icons.free_breakfast_outlined;
      case 'ALFA':
      case 'BELUM ADA DATA':
      default:
        bgColor = Colors.red.shade800.withAlpha(26);
        textColor = Colors.red[800]!;
        icon = Icons.cancel_outlined;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: textColor, size: 18),
          const SizedBox(width: 6),
          Text(
            normalized,
            style: TextStyle(
              color: textColor,
              fontWeight: FontWeight.bold,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }
}

class _ScheduleTile extends StatelessWidget {
  final _ScheduleDisplayItem item;

  const _ScheduleTile({required this.item});

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 0,
      color: Colors.white,
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Colors.grey[200]!),
      ),
      child: ListTile(
        leading: _AttendanceBadge(status: item.status),
        title: Text(
          item.subject,
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        subtitle: Text(
          item.timeRange,
          style: TextStyle(
            color: Colors.grey[600],
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

class _ViolationTile extends StatelessWidget {
  final _ViolationDisplayItem item;

  const _ViolationTile({required this.item});

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 0,
      color: Colors.white,
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Colors.grey[200]!),
      ),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: Colors.red.shade800.withAlpha(26),
          child: Text(
            '+${item.points}',
            style: const TextStyle(
              color: Colors.red,
              fontWeight: FontWeight.bold,
              fontSize: 14,
            ),
          ),
        ),
        title: Text(item.name),
        subtitle: Text(item.formattedTime),
      ),
    );
  }
}

class _InfoCard extends StatelessWidget {
  final IconData icon;
  final String text;
  final Color bgColor;
  final Color textColor;

  const _InfoCard({
    required this.icon,
    required this.text,
    required this.bgColor,
    required this.textColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: textColor, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: textColor, fontWeight: FontWeight.w500),
            ),
          ),
        ],
      ),
    );
  }
}
