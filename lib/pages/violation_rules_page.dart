import 'dart:async';
import 'dart:developer';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_ortu/services/api_service.dart';
import 'package:provider/provider.dart';

class _RuleItem {
  final String name;
  final String searchableName;
  final String points;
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

  bool _isLoading = true;
  String? _errorMessage;
  List<_RuleItem> _rules = const [];
  List<_RuleItem> _filteredRules = const [];

  int _currentPage = 1;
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
    if (query == _lastQuery && _filteredRules.isNotEmpty) return;
    _lastQuery = query;

    final filtered = query.isEmpty
        ? _rules
        : _rules
            .where((rule) => rule.searchableName.contains(query))
            .toList(growable: false);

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
        return _RuleItem(
          name: name,
          searchableName: name.toLowerCase(),
          points: rule['points']?.toString() ?? '0',
          category: rule['category']?.toString() ?? 'Umum',
        );
      }).toList(growable: false);

      if (!mounted) return;

      final query = _searchController.text.trim().toLowerCase();
      _lastQuery = query;
      final filtered = query.isEmpty
          ? parsed
          : parsed
              .where((rule) => rule.searchableName.contains(query))
              .toList(growable: false);

      setState(() {
        _rules = parsed;
        _filteredRules = filtered;
        _currentPage = 1;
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
      backgroundColor: Colors.grey[100],
      appBar: AppBar(
        title: const Text('Daftar Aturan & Poin'),
        backgroundColor: Colors.white,
        foregroundColor: Colors.black87,
        elevation: 1,
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _errorMessage != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24.0),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_errorMessage!, textAlign: TextAlign.center),
                        const SizedBox(height: 16),
                        ElevatedButton.icon(
                          onPressed: () => _fetchRules(forceRefresh: true),
                          icon: const Icon(Icons.refresh),
                          label: const Text('Coba Lagi'),
                        ),
                      ],
                    ),
                  ),
                )
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                      child: TextField(
                        controller: _searchController,
                        decoration: InputDecoration(
                          labelText: 'Cari Aturan Pelanggaran',
                          hintText: 'Ketik nama pelanggaran...',
                          prefixIcon: const Icon(Icons.search),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: RefreshIndicator(
                        onRefresh: () => _fetchRules(forceRefresh: true),
                        child: paginatedRules.isEmpty
                            ? ListView(
                                physics: const AlwaysScrollableScrollPhysics(),
                                children: const [
                                  SizedBox(height: 120),
                                  Center(
                                    child: Text('Aturan tidak ditemukan.'),
                                  ),
                                ],
                              )
                            : ListView.builder(
                                padding:
                                    const EdgeInsets.fromLTRB(16, 8, 16, 16),
                                itemCount: paginatedRules.length,
                                itemBuilder: (context, index) => _RuleCard(
                                  rule: paginatedRules[index],
                                ),
                              ),
                      ),
                    ),
                    if (totalPages > 1)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            TextButton(
                              onPressed: _currentPage > 1
                                  ? () => setState(() => _currentPage--)
                                  : null,
                              child: const Text('‹ Sebelumnya'),
                            ),
                            Text(
                              'Hal $_currentPage dari $totalPages',
                              style:
                                  const TextStyle(fontWeight: FontWeight.w500),
                            ),
                            TextButton(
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
    );
  }
}

class _RuleCard extends StatelessWidget {
  final _RuleItem rule;

  const _RuleCard({required this.rule});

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
        leading: CircleAvatar(
          backgroundColor: Colors.red.withAlpha(26),
          child: Text(
            '+${rule.points}',
            style: const TextStyle(
              color: Colors.red,
              fontWeight: FontWeight.bold,
              fontSize: 14,
            ),
          ),
        ),
        title: Text(
          rule.name,
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        subtitle: Text(
          'Kategori: ${rule.category}',
          style: TextStyle(color: Colors.grey[600]),
        ),
      ),
    );
  }
}
