import 'dart:async';
import 'dart:developer';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_ortu/services/api_service.dart';
import 'package:mobile_ortu/theme/app_theme.dart';
import 'package:provider/provider.dart';

class _RuleItem {
  final String name;
  final String searchableName;
  final int points;
  final String category;

  const _RuleItem({
    required this.name,
    required this.searchableName,
    required this.points,
    required this.category,
  });
}

class ViolationRulesPage extends StatefulWidget {
  const ViolationRulesPage({super.key});

  @override
  State<ViolationRulesPage> createState() => _ViolationRulesPageState();
}

class _ViolationRulesPageState extends State<ViolationRulesPage> {
  static const int _itemsPerPage = 10;
  static const List<String> _categories = ['Semua', 'Ringan', 'Sedang', 'Berat'];

  bool _isLoading = true;
  String? _errorMessage;
  List<_RuleItem> _rules = const [];
  List<_RuleItem> _filteredRules = const [];

  int _currentPage = 1;
  String _selectedCategory = 'Semua';
  String _lastQuery = '';
  Timer? _searchDebounce;
  final TextEditingController _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _searchController.addListener(_onSearchChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _fetchRules();
    });
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.removeListener(_onSearchChanged);
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 200), _applyFilter);
  }

  void _applyFilter() {
    final query = _searchController.text.trim().toLowerCase();
    _lastQuery = query;

    final filtered = _rules.where((rule) {
      if (_selectedCategory != 'Semua' &&
          rule.category.toLowerCase() != _selectedCategory.toLowerCase()) {
        return false;
      }
      if (query.isNotEmpty && !rule.searchableName.contains(query)) {
        return false;
      }
      return true;
    }).toList(growable: false);

    if (mounted) {
      setState(() {
        _filteredRules = filtered;
        _currentPage = 1;
      });
    }
  }

  Future<void> _fetchRules({bool forceRefresh = false}) async {
    if (!forceRefresh && mounted) {
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });
    }

    try {
      final apiService = context.read<ApiService>();
      final rulesData =
          await apiService.getViolationRules(forceRefresh: forceRefresh);

      final parsed = rulesData.whereType<Map>().map((rule) {
        final name =
            rule['violation_name']?.toString() ?? 'Aturan Tidak Diketahui';
        final rawPts = rule['points'];
        final int points = rawPts is num
            ? rawPts.toInt()
            : (int.tryParse(rawPts?.toString() ?? '0') ?? 0);
        final category = rule['category']?.toString().trim() ?? 'Umum';
        return _RuleItem(
          name: name,
          searchableName: '$name $category'.toLowerCase(),
          points: points,
          category: category.isEmpty ? 'Umum' : category,
        );
      }).toList(growable: false);

      if (!mounted) return;

      _rules = parsed;
      _applyFilter();
      setState(() {
        _errorMessage = null;
        _isLoading = false;
      });
    } catch (e) {
      if (kDebugMode) {
        log('Failed to fetch rules: $e');
      }
      if (mounted) {
        setState(() {
          _errorMessage = 'Gagal memuat data aturan. Silakan coba lagi.';
          _isLoading = false;
          _rules = const [];
          _filteredRules = const [];
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final int totalItems = _filteredRules.length;
    final int totalPages = (totalItems / _itemsPerPage).ceil();
    final int startIndex = (_currentPage - 1) * _itemsPerPage;
    final int endIndex = (startIndex + _itemsPerPage > totalItems)
        ? totalItems
        : startIndex + _itemsPerPage;
    final List<_RuleItem> paginatedRules = (startIndex < totalItems)
        ? _filteredRules.sublist(startIndex, endIndex)
        : const [];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Daftar Aturan Pelanggaran'),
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
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: AppColors.textSecondary,
                              fontSize: 14,
                            ),
                          ),
                          const SizedBox(height: 16),
                          ElevatedButton.icon(
                            onPressed: () => _fetchRules(forceRefresh: true),
                            icon: const Icon(Icons.refresh, size: 18),
                            label: const Text('Coba Lagi'),
                          ),
                        ],
                      ),
                    ),
                  )
                : Column(
                    children: [
                      // Ringkasan informasi tata tertib
                      Container(
                        width: double.infinity,
                        margin: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: AppColors.surface,
                          borderRadius:
                              BorderRadius.circular(AppTheme.radiusLg),
                          border: Border.all(color: AppColors.border),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.gavel_outlined,
                              color: AppColors.textSecondary,
                              size: 20,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'Pedoman Poin Pelanggaran',
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                      color: AppColors.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${_rules.length} jenis aturan pelanggaran yang berlaku di SMK Negeri Pringsurat.',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: AppColors.textMuted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                        child: TextField(
                          controller: _searchController,
                          decoration: InputDecoration(
                            hintText: 'Cari nama aturan pelanggaran...',
                            prefixIcon: const Icon(
                              Icons.search,
                              color: AppColors.textSubtle,
                              size: 20,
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
                                      _applyFilter();
                                    },
                                  )
                                : null,
                          ),
                        ),
                      ),
                      SizedBox(
                        height: 40,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          itemCount: _categories.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 8),
                          itemBuilder: (context, index) {
                            final cat = _categories[index];
                            final selected = cat == _selectedCategory;
                            return InkWell(
                              onTap: () {
                                if (_selectedCategory == cat) return;
                                _selectedCategory = cat;
                                _applyFilter();
                              },
                              borderRadius:
                                  BorderRadius.circular(AppTheme.radiusMd),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: selected
                                      ? AppColors.primary
                                      : AppColors.surface,
                                  borderRadius:
                                      BorderRadius.circular(AppTheme.radiusMd),
                                  border: Border.all(
                                    color: selected
                                        ? AppColors.primary
                                        : AppColors.border,
                                  ),
                                ),
                                alignment: Alignment.center,
                                child: Text(
                                  cat,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: selected
                                        ? Colors.white
                                        : AppColors.textSecondary,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: 8),
                      Expanded(
                        child: RefreshIndicator(
                          color: AppColors.primary,
                          onRefresh: () => _fetchRules(forceRefresh: true),
                          child: paginatedRules.isEmpty
                              ? ListView(
                                  physics:
                                      const AlwaysScrollableScrollPhysics(),
                                  children: const [
                                    SizedBox(height: 100),
                                    Icon(
                                      Icons.gavel_outlined,
                                      size: 42,
                                      color: AppColors.textSubtle,
                                    ),
                                    SizedBox(height: 10),
                                    Center(
                                      child: Text(
                                        'Aturan pelanggaran tidak ditemukan.',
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
                                  padding:
                                      const EdgeInsets.fromLTRB(16, 4, 16, 16),
                                  itemCount: paginatedRules.length,
                                  itemBuilder: (context, index) => _RuleCard(
                                    rule: paginatedRules[index],
                                  ),
                                ),
                        ),
                      ),
                      if (totalPages > 1)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 10,
                          ),
                          decoration: const BoxDecoration(
                            color: AppColors.surface,
                            border: Border(
                              top: BorderSide(color: AppColors.border),
                            ),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              OutlinedButton(
                                onPressed: _currentPage > 1
                                    ? () => setState(() => _currentPage--)
                                    : null,
                                child: const Text('‹ Sebelumnya'),
                              ),
                              Text(
                                'Hal $_currentPage / $totalPages',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                              OutlinedButton(
                                onPressed: _currentPage < totalPages
                                    ? () => setState(() => _currentPage++)
                                    : null,
                                child: const Text('Berikutnya ›'),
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

class _RuleCard extends StatelessWidget {
  final _RuleItem rule;

  const _RuleCard({required this.rule});

  Color _categoryDotColor(String category) {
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
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  rule.name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                StatusDot(
                  color: _categoryDotColor(rule.category),
                  label: rule.category,
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          PointBadge(points: rule.points),
        ],
      ),
    );
  }
}
