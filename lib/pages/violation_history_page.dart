import 'dart:async';
import 'dart:developer';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:mobile_ortu/services/api_service.dart';
import 'package:provider/provider.dart';

class _HistoryItem {
  final String name;
  final int points;
  final String category;
  final String description;
  final String reportedBy;
  final DateTime date;
  final String formattedDate;
  final String searchableText;

  const _HistoryItem({
    required this.name,
    required this.points,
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
      DateFormat('EEEE, d MMM yyyy • HH:mm', 'id_ID');

  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;

  bool _isLoading = false;
  String? _errorMessage;
  String _selectedCategory = 'Semua';
  String _lastQuery = '';

  List<_HistoryItem> _allItems = const [];
  List<_HistoryItem> _filteredItems = const [];
  List<String> _categories = const ['Semua'];
  int _totalPoints = 0;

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
    final Set<String> categorySet = {};
    int totalPts = 0;

    for (final raw in rawList) {
      if (raw is! Map) continue;
      if (_extractId(raw['student_id']) != widget.studentId) continue;

      final rule = raw['rule_id'];
      final name = (rule is Map ? rule['violation_name']?.toString() : null) ??
          'Nama Pelanggaran Tidak Diketahui';
      final points =
          (rule is Map && rule['points'] is num) ? (rule['points'] as num).toInt() : 0;
      final category =
          (rule is Map ? rule['category']?.toString().trim() : null) ?? '';
      final normalizedCategory = category.isEmpty ? 'Umum' : category;
      final description = raw['description']?.toString().trim() ?? '';
      final reporter = raw['reported_by'];
      final reportedBy =
          (reporter is Map ? reporter['username']?.toString() : null) ?? '';

      final rawDateStr =
          (raw['createdAt'] ?? raw['date'])?.toString() ?? '';
      final parsedDate = DateTime.tryParse(rawDateStr)?.toLocal() ??
          DateTime.fromMillisecondsSinceEpoch(0);
      final formattedDate = _dateFormat.format(parsedDate);

      totalPts += points;
      categorySet.add(normalizedCategory);

      parsed.add(
        _HistoryItem(
          name: name,
          points: points,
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

    final sortedCategories = ['Semua', ...categorySet.toList()..sort()];
    if (!sortedCategories.contains(_selectedCategory)) {
      _selectedCategory = 'Semua';
    }

    _allItems = parsed;
    _categories = sortedCategories;
    _totalPoints = totalPts;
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
      if (_selectedCategory != 'Semua' && item.category != _selectedCategory) {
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
            _errorMessage = 'Gagal memuat riwayat pelanggaran. Coba lagi.';
          }
          _isLoading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.grey[100],
      appBar: AppBar(
        title: const Text(
          'Semua Riwayat Pelanggaran',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.white,
        foregroundColor: Colors.black87,
        elevation: 1,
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
                                _refreshViolations(showLoading: true),
                            icon: const Icon(Icons.refresh),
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
                        totalCount: _allItems.length,
                        totalPoints: _totalPoints,
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                        child: TextField(
                          controller: _searchController,
                          decoration: InputDecoration(
                            hintText: 'Cari nama pelanggaran, keterangan, tanggal...',
                            prefixIcon: const Icon(Icons.search),
                            suffixIcon: _lastQuery.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(Icons.close),
                                    onPressed: () {
                                      _searchController.clear();
                                      _applyFilters(shouldSetState: true);
                                    },
                                  )
                                : null,
                            filled: true,
                            fillColor: Colors.white,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 10,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide(color: Colors.grey[300]!),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide(color: Colors.grey[300]!),
                            ),
                          ),
                        ),
                      ),
                      if (_categories.length > 2)
                        SizedBox(
                          height: 44,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            itemCount: _categories.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(width: 8),
                            itemBuilder: (context, index) {
                              final cat = _categories[index];
                              final selected = cat == _selectedCategory;
                              return ChoiceChip(
                                label: Text(cat),
                                selected: selected,
                                onSelected: (_) {
                                  if (_selectedCategory == cat) return;
                                  _selectedCategory = cat;
                                  _applyFilters(shouldSetState: true);
                                },
                              );
                            },
                          ),
                        ),
                      Expanded(
                        child: RefreshIndicator(
                          onRefresh: () => _refreshViolations(),
                          child: _filteredItems.isEmpty
                              ? ListView(
                                  physics:
                                      const AlwaysScrollableScrollPhysics(),
                                  children: const [
                                    SizedBox(height: 120),
                                    Icon(
                                      Icons.verified_outlined,
                                      size: 48,
                                      color: Colors.grey,
                                    ),
                                    SizedBox(height: 12),
                                    Center(
                                      child: Text(
                                        'Tidak ada riwayat pelanggaran.',
                                        style: TextStyle(color: Colors.black54),
                                      ),
                                    ),
                                  ],
                                )
                              : ListView.builder(
                                  physics:
                                      const AlwaysScrollableScrollPhysics(),
                                  padding: const EdgeInsets.fromLTRB(
                                    16,
                                    8,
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

class _SummaryBanner extends StatelessWidget {
  final String studentName;
  final int totalCount;
  final int totalPoints;

  const _SummaryBanner({
    required this.studentName,
    required this.totalCount,
    required this.totalPoints,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.grey[200]!),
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
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 4),
                Text(
                  'Total $totalCount catatan pelanggaran',
                  style: TextStyle(color: Colors.grey[600], fontSize: 13),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.red.shade800.withAlpha(24),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              children: [
                Text(
                  '$totalPoints',
                  style: TextStyle(
                    color: Colors.red[800],
                    fontWeight: FontWeight.bold,
                    fontSize: 18,
                  ),
                ),
                Text(
                  'Total Poin',
                  style: TextStyle(color: Colors.red[800], fontSize: 11),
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

  Color _categoryColor(String category) {
    switch (category.toLowerCase()) {
      case 'berat':
        return Colors.red[700]!;
      case 'sedang':
        return Colors.orange[800]!;
      case 'ringan':
        return Colors.blue[700]!;
      default:
        return Colors.grey[700]!;
    }
  }

  @override
  Widget build(BuildContext context) {
    final badgeColor = _categoryColor(item.category);

    return Card(
      elevation: 0,
      color: Colors.white,
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Colors.grey[200]!),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CircleAvatar(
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
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          item.name,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: badgeColor.withAlpha(24),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          item.category,
                          style: TextStyle(
                            color: badgeColor,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    item.formattedDate,
                    style: TextStyle(color: Colors.grey[600], fontSize: 12),
                  ),
                  if (item.description.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      item.description,
                      style: TextStyle(color: Colors.grey[800], fontSize: 13),
                    ),
                  ],
                  if (item.reportedBy.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Dicatat oleh: ${item.reportedBy}',
                      style: TextStyle(color: Colors.grey[500], fontSize: 11),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
