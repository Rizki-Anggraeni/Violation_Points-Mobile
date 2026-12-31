import 'dart:async';
import 'dart:developer';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:mobile_ortu/services/api_service.dart';
import 'package:mobile_ortu/theme/app_theme.dart';
import 'package:provider/provider.dart';

class _HistoryItem {
  final String name;
  final int points;
  final bool isAchievement;
  final String category;
  final String description;
  final String reportedBy;
  final DateTime date;
  final String formattedDate;
  final String searchableText;

  const _HistoryItem({
    required this.name,
    required this.points,
    required this.isAchievement,
    required this.category,
    required this.description,
    required this.reportedBy,
    required this.date,
    required this.formattedDate,
    required this.searchableText,
  });
}

class ViolationHistoryPage extends StatefulWidget {
  final String studentId;
  final String studentName;
  final List<dynamic> initialViolations;

  const ViolationHistoryPage({
    super.key,
    required this.studentId,
    required this.studentName,
    this.initialViolations = const [],
  });

  @override
  State<ViolationHistoryPage> createState() => _ViolationHistoryPageState();
}

class _ViolationHistoryPageState extends State<ViolationHistoryPage> {
  static final DateFormat _dateFormat =
      DateFormat('EEEE, d MMM yyyy · HH:mm', 'id_ID');

  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;

  bool _isLoading = false;
  String? _errorMessage;
  String _selectedType = 'Semua'; // Semua | Pelanggaran | Prestasi
  String _lastQuery = '';

  List<_HistoryItem> _allItems = const [];
  List<_HistoryItem> _filteredItems = const [];
  int _violationCount = 0;
  int _achievementCount = 0;
  int _netPoints = 0;

  @override
  void initState() {
    super.initState();
    _searchController.addListener(_onSearchChanged);

    if (widget.initialViolations.isNotEmpty) {
      _processRawViolations(widget.initialViolations);
    } else {
      _isLoading = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _refreshViolations(showLoading: true);
      });
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.removeListener(_onSearchChanged);
    _searchController.dispose();
    super.dispose();
  }

  String? _extractId(dynamic field) {
    if (field is Map) return field['_id']?.toString();
    return field?.toString();
  }

  void _processRawViolations(List<dynamic> rawList) {
    final List<_HistoryItem> parsed = [];
    int sumPoints = 0;
    int violations = 0;
    int achievements = 0;

    for (final raw in rawList) {
      if (raw is! Map) continue;
      if (_extractId(raw['student_id']) != widget.studentId) continue;

      final rule = raw['rule_id'];
      final achievement = raw['achievement_id'];
      final recordType = raw['record_type']?.toString();

      final int points = (rule is Map && rule['points'] is num)
          ? (rule['points'] as num).toInt()
          : (achievement is Map && achievement['points_reduction'] is num)
              ? -(achievement['points_reduction'] as num).abs().toInt()
              : 0;

      final bool isAchievement = recordType == 'achievement' || points < 0;

      final String name =
          (rule is Map ? rule['violation_name']?.toString() : null) ??
              (achievement is Map
                  ? achievement['achievement_name']?.toString()
                  : null) ??
              (isAchievement ? 'Catatan Prestasi' : 'Catatan Pelanggaran');

      final rawCat = (rule is Map ? rule['category']?.toString().trim() : null) ??
          (achievement is Map
              ? achievement['category']?.toString().trim()
              : null) ??
          '';
      final normalizedCategory =
          rawCat.isEmpty ? (isAchievement ? 'Prestasi' : 'Umum') : rawCat;

      final description = raw['description']?.toString().trim() ?? '';
      final reporter = raw['reported_by'];
      final reportedBy =
          (reporter is Map ? reporter['username']?.toString() : null) ?? '';

      final rawDateStr = (raw['createdAt'] ?? raw['date'])?.toString() ?? '';
      final parsedDate = DateTime.tryParse(rawDateStr)?.toLocal() ??
          DateTime.fromMillisecondsSinceEpoch(0);
      final formattedDate = _dateFormat.format(parsedDate);

      sumPoints += points;
      if (isAchievement) {
        achievements++;
      } else {
        violations++;
      }

      parsed.add(
        _HistoryItem(
          name: name,
          points: points,
          isAchievement: isAchievement,
          category: normalizedCategory,
          description: description,
          reportedBy: reportedBy,
          date: parsedDate,
          formattedDate: formattedDate,
          searchableText:
              '$name $normalizedCategory $description $formattedDate'
                  .toLowerCase(),
        ),
      );
    }

    parsed.sort((a, b) => b.date.compareTo(a.date));

    _allItems = parsed;
    _violationCount = violations;
    _achievementCount = achievements;
    _netPoints = sumPoints < 0 ? 0 : sumPoints;
    _applyFilters(shouldSetState: false);
  }

  void _onSearchChanged() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 200), () {
      _applyFilters(shouldSetState: true);
    });
  }

  void _applyFilters({required bool shouldSetState}) {
    final query = _searchController.text.trim().toLowerCase();
    _lastQuery = query;

    final filtered = _allItems.where((item) {
      if (_selectedType == 'Pelanggaran' && item.isAchievement) {
        return false;
      }
      if (_selectedType == 'Prestasi' && !item.isAchievement) {
        return false;
      }
      if (query.isNotEmpty && !item.searchableText.contains(query)) {
        return false;
      }
      return true;
    }).toList(growable: false);

    if (shouldSetState && mounted) {
      setState(() => _filteredItems = filtered);
    } else {
      _filteredItems = filtered;
    }
  }

  Future<void> _refreshViolations({bool showLoading = false}) async {
    if (showLoading && mounted) {
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });
    }

    try {
      final apiService = context.read<ApiService>();
      final data = await apiService.getViolations();
      if (!mounted) return;
      _processRawViolations(data);
      setState(() {
        _errorMessage = null;
        _isLoading = false;
      });
    } catch (e) {
      if (kDebugMode) {
        log('Gagal memuat riwayat pelanggaran: $e');
      }
      if (mounted) {
        setState(() {
          if (_allItems.isEmpty) {
            _errorMessage = 'Gagal memuat riwayat catatan. Coba lagi.';
          }
          _isLoading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final filterOptions = [
      ('Semua', _allItems.length),
      ('Pelanggaran', _violationCount),
      ('Prestasi', _achievementCount),
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Riwayat Pelanggaran & Prestasi'),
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
                            Icons.error_outline,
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
                                _refreshViolations(showLoading: true),
                            icon: const Icon(Icons.refresh, size: 18),
                            label: const Text('Coba Lagi'),
                          ),
                        ],
                      ),
                    ),
                  )
                : Column(
                    children: [
                      _SummaryBanner(
                        studentName: widget.studentName,
                        violationCount: _violationCount,
                        achievementCount: _achievementCount,
                        netPoints: _netPoints,
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                        child: TextField(
                          controller: _searchController,
                          decoration: InputDecoration(
                            hintText: 'Cari nama catatan, keterangan, tanggal...',
                            prefixIcon: const Icon(
                              Icons.search,
                              size: 20,
                              color: AppColors.textSubtle,
                            ),
                            suffixIcon: _lastQuery.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(
                                      Icons.close,
                                      size: 18,
                                      color: AppColors.textMuted,
                                    ),
                                    onPressed: () {
                                      _searchController.clear();
                                      _applyFilters(shouldSetState: true);
                                    },
                                  )
                                : null,
                          ),
                        ),
                      ),
                      // Filter tab Semua / Pelanggaran / Prestasi (selaras portal web)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Row(
                          children: [
                            for (int i = 0; i < filterOptions.length; i++) ...[
                              if (i > 0) const SizedBox(width: 8),
                              Expanded(
                                child: _FilterTabButton(
                                  label:
                                      '${filterOptions[i].$1} (${filterOptions[i].$2})',
                                  selected:
                                      _selectedType == filterOptions[i].$1,
                                  onTap: () {
                                    if (_selectedType == filterOptions[i].$1) {
                                      return;
                                    }
                                    _selectedType = filterOptions[i].$1;
                                    _applyFilters(shouldSetState: true);
                                  },
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                      Expanded(
                        child: RefreshIndicator(
                          color: AppColors.primary,
                          onRefresh: () => _refreshViolations(),
                          child: _filteredItems.isEmpty
                              ? ListView(
                                  physics:
                                      const AlwaysScrollableScrollPhysics(),
                                  children: const [
                                    SizedBox(height: 100),
                                    Icon(
                                      Icons.check_circle_outline,
                                      size: 42,
                                      color: AppColors.textSubtle,
                                    ),
                                    SizedBox(height: 10),
                                    Center(
                                      child: Text(
                                        'Tidak ada catatan pada filter ini.',
                                        style: TextStyle(
                                          color: AppColors.textMuted,
                                          fontSize: 14,
                                        ),
                                      ),
                                    ),
                                  ],
                                )
                              : ListView.builder(
                                  physics:
                                      const AlwaysScrollableScrollPhysics(),
                                  padding: const EdgeInsets.fromLTRB(
                                    16,
                                    4,
                                    16,
                                    24,
                                  ),
                                  itemCount: _filteredItems.length,
                                  itemBuilder: (context, index) =>
                                      _ViolationHistoryCard(
                                    item: _filteredItems[index],
                                  ),
                                ),
                        ),
                      ),
                    ],
                  ),
      ),
    );
  }
}

class _FilterTabButton extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _FilterTabButton({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? AppColors.primary : AppColors.surface,
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          border: Border.all(
            color: selected ? AppColors.primary : AppColors.border,
          ),
        ),
        alignment: Alignment.center,
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: selected ? Colors.white : AppColors.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _SummaryBanner extends StatelessWidget {
  final String studentName;
  final int violationCount;
  final int achievementCount;
  final int netPoints;

  const _SummaryBanner({
    required this.studentName,
    required this.violationCount,
    required this.achievementCount,
    required this.netPoints,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      padding: const EdgeInsets.all(14),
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
                  studentName,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                    color: AppColors.textPrimary,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 4),
                Text(
                  '$violationCount pelanggaran · $achievementCount prestasi',
                  style: const TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: AppColors.surfaceMuted,
              borderRadius: BorderRadius.circular(AppTheme.radiusMd),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              children: [
                Text(
                  '$netPoints',
                  style: TextStyle(
                    color: netPoints > 0
                        ? AppColors.danger
                        : AppColors.textPrimary,
                    fontWeight: FontWeight.w700,
                    fontSize: 18,
                  ),
                ),
                const Text(
                  'Poin Aktif',
                  style: TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 10,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ViolationHistoryCard extends StatelessWidget {
  final _HistoryItem item;

  const _ViolationHistoryCard({required this.item});

  Color _categoryDotColor(String category, bool isAchievement) {
    if (isAchievement) return AppColors.success;
    switch (category.toLowerCase()) {
      case 'berat':
        return AppColors.danger;
      case 'sedang':
        return AppColors.warning;
      case 'ringan':
        return AppColors.info;
      default:
        return AppColors.textSubtle;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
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
            crossAxisAlignment: CrossAxisAlignment.start,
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
                    const SizedBox(height: 5),
                    StatusDot(
                      color: _categoryDotColor(
                        item.category,
                        item.isAchievement,
                      ),
                      label: item.isAchievement
                          ? 'Prestasi · ${item.category}'
                          : 'Pelanggaran · ${item.category}',
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              PointBadge(
                points: item.points,
                forceAchievement: item.isAchievement,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            item.formattedDate,
            style: const TextStyle(
              color: AppColors.textMuted,
              fontSize: 12,
            ),
          ),
          if (item.description.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              item.description,
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 13,
              ),
            ),
          ],
          if (item.reportedBy.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'Dicatat oleh: ${item.reportedBy}',
              style: const TextStyle(
                color: AppColors.textSubtle,
                fontSize: 11,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
