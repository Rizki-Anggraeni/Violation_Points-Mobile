import 'dart:async';
import 'dart:developer';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_ortu/services/api_service.dart';
import 'package:mobile_ortu/theme/app_theme.dart';
import 'package:provider/provider.dart';

class _AchievementItem {
  final String name;
  final String searchableText;
  final int pointsReduction;
  final String category;
  final String description;

  const _AchievementItem({
    required this.name,
    required this.searchableText,
    required this.pointsReduction,
    required this.category,
    required this.description,
  });
}

class AchievementsPage extends StatefulWidget {
  const AchievementsPage({super.key});

  @override
  State<AchievementsPage> createState() => _AchievementsPageState();
}

class _AchievementsPageState extends State<AchievementsPage> {
  static const int _itemsPerPage = 10;
  static const List<String> _defaultCategories = [
    'Semua',
    'Akademik',
    'Organisasi',
    'Lomba',
    'Lainnya',
  ];

  bool _isLoading = true;
  String? _errorMessage;
  List<_AchievementItem> _achievements = const [];
  List<_AchievementItem> _filteredAchievements = const [];
  List<String> _categories = _defaultCategories;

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
      _fetchAchievements();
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

    final filtered = _achievements.where((item) {
      if (_selectedCategory != 'Semua' && item.category != _selectedCategory) {
        return false;
      }
      if (query.isNotEmpty && !item.searchableText.contains(query)) {
        return false;
      }
      return true;
    }).toList(growable: false);

    if (mounted) {
      setState(() {
        _filteredAchievements = filtered;
        _currentPage = 1;
      });
    }
  }

  Future<void> _fetchAchievements({bool forceRefresh = false}) async {
    if (!forceRefresh && mounted) {
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });
    }

    try {
      final apiService = context.read<ApiService>();
      final data =
          await apiService.getAchievements(forceRefresh: forceRefresh);

      final Set<String> dynamicCategories = {};
      final parsed = data.whereType<Map>().map((raw) {
        final name =
            raw['achievement_name']?.toString().trim() ?? 'Prestasi Siswa';
        final rawPoints = raw['points_reduction'];
        final int points = rawPoints is num
            ? rawPoints.abs().toInt()
            : (int.tryParse(rawPoints?.toString() ?? '')?.abs() ?? 0);
        final rawCat = raw['category']?.toString().trim() ?? '';
        final category = rawCat.isEmpty ? 'Lainnya' : rawCat;
        final description = raw['description']?.toString().trim() ?? '';
        dynamicCategories.add(category);

        return _AchievementItem(
          name: name,
          searchableText: '$name $category $description'.toLowerCase(),
          pointsReduction: points,
          category: category,
          description: description,
        );
      }).toList(growable: false);

      if (!mounted) return;

      final mergedCategories = <String>['Semua'];
      for (final cat in _defaultCategories.skip(1)) {
        if (dynamicCategories.contains(cat)) {
          mergedCategories.add(cat);
        }
      }
      for (final cat in dynamicCategories) {
        if (!mergedCategories.contains(cat)) {
          mergedCategories.add(cat);
        }
      }
      if (!mergedCategories.contains(_selectedCategory)) {
        _selectedCategory = 'Semua';
      }

      _achievements = parsed;
      _categories = mergedCategories;
      _applyFilter();
      setState(() {
        _errorMessage = null;
        _isLoading = false;
      });
    } catch (e) {
      if (kDebugMode) {
        log('Failed to fetch achievements: $e');
      }
      if (mounted) {
        setState(() {
          _errorMessage = 'Gagal memuat daftar prestasi. Silakan coba lagi.';
          _isLoading = false;
          _achievements = const [];
          _filteredAchievements = const [];
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final int totalItems = _filteredAchievements.length;
    final int totalPages = (totalItems / _itemsPerPage).ceil();
    final int startIndex = (_currentPage - 1) * _itemsPerPage;
    final int endIndex = (startIndex + _itemsPerPage > totalItems)
        ? totalItems
        : startIndex + _itemsPerPage;
    final List<_AchievementItem> paginatedItems = (startIndex < totalItems)
        ? _filteredAchievements.sublist(startIndex, endIndex)
        : const [];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Daftar Prestasi'),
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
                            onPressed: () =>
                                _fetchAchievements(forceRefresh: true),
                            icon: const Icon(Icons.refresh, size: 18),
                            label: const Text('Coba Lagi'),
                          ),
                        ],
                      ),
                    ),
                  )
                : Column(
                    children: [
                      // Ringkasan informasi daftar prestasi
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
                              Icons.emoji_events_outlined,
                              color: AppColors.primary,
                              size: 22,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'Pengurangan Poin Pelanggaran',
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                      color: AppColors.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${_achievements.length} jenis prestasi aktif yang dapat mengurangi akumulasi poin pelanggaran siswa.',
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
                      // Pencarian
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                        child: TextField(
                          controller: _searchController,
                          decoration: InputDecoration(
                            hintText: 'Cari nama prestasi atau kategori...',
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
                      // Filter kategori
                      if (_categories.length > 2)
                        SizedBox(
                          height: 40,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            itemCount: _categories.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(width: 8),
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
                                    horizontal: 12,
                                    vertical: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: selected
                                        ? AppColors.primary
                                        : AppColors.surface,
                                    borderRadius: BorderRadius.circular(
                                      AppTheme.radiusMd,
                                    ),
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
                      // Daftar item
                      Expanded(
                        child: RefreshIndicator(
                          color: AppColors.primary,
                          onRefresh: () =>
                              _fetchAchievements(forceRefresh: true),
                          child: paginatedItems.isEmpty
                              ? ListView(
                                  physics:
                                      const AlwaysScrollableScrollPhysics(),
                                  children: const [
                                    SizedBox(height: 100),
                                    Icon(
                                      Icons.emoji_events_outlined,
                                      size: 42,
                                      color: AppColors.textSubtle,
                                    ),
                                    SizedBox(height: 10),
                                    Center(
                                      child: Text(
                                        'Daftar prestasi tidak ditemukan.',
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
                                  itemCount: paginatedItems.length,
                                  itemBuilder: (context, index) =>
                                      _AchievementCard(
                                    item: paginatedItems[index],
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

class _AchievementCard extends StatelessWidget {
  final _AchievementItem item;

  const _AchievementCard({required this.item});

  Color _categoryDotColor(String category) {
    switch (category.toLowerCase()) {
      case 'akademik':
        return AppColors.info;
      case 'lomba':
        return AppColors.success;
      case 'organisasi':
        return AppColors.warning;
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
                  item.name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                StatusDot(
                  color: _categoryDotColor(item.category),
                  label: item.category,
                ),
                if (item.description.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    item.description,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textMuted,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          PointBadge(
            points: item.pointsReduction,
            forceAchievement: true,
          ),
        ],
      ),
    );
  }
}
