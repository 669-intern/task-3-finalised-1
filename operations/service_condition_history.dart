import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/widgets.dart' as flutter_widgets;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../widgets/styles.dart';
import 'historical_records.dart';

class ServiceConditionHistoryPage extends StatefulWidget {
  final Map<String, dynamic> report;

  const ServiceConditionHistoryPage({super.key, required this.report});

  @override
  State<ServiceConditionHistoryPage> createState() =>
      _ServiceConditionHistoryPageState();
}

class _ServiceConditionHistoryPageState
    extends State<ServiceConditionHistoryPage> {
  static const _uiText = Color(0xFF28313C);
  static const _uiMuted = Color(0xFF687482);
  static const _uiSurface = Color(0xFFF5F7F9);
  static const _uiHeader = Color(0xFFEDF0F4);
  static const _uiSelected = Color(0xFFFFF1F2);
  static const _uiDuration = Duration(milliseconds: 250);
  static const _uiCurve = Curves.easeInOutCubic;

  final SupabaseClient _supabase = Supabase.instance.client;
  final TextEditingController _searchController = TextEditingController();

  bool _loading = true;
  bool _saving = false;
  String? _error;
  final Set<String> _selectedStatuses = <String>{}; // Empty means all statuses
  final Set<String> _expandedRows = <String>{};
  final Set<String> _expandedMonths = <String>{};
  String? _selectedCategory;
  String? _selectedSubcategory;
  String? _expandedCategory;
  bool _categoryMenuOpen = false;
  String _sortColumn = 'service_date';
  bool _sortAscending = false;
  static final RegExp _naturalSortParts = RegExp(r'\d+|\D+');
  final Map<String, String> _reportStatusByMonth = {};
  final Map<String, List<Map<String, dynamic>>> _mediaByRecord = {};
  String? _mediaError;
  String _view = 'Records';
  String _recordFilter = 'All';
  int _loadGeneration = 0;
  final Map<String, List<_PendingServiceMedia>> _pendingUploads = {};
  List<Map<String, dynamic>> _assets = [];
  List<Map<String, dynamic>> _serviceRecords = [];
  final Map<String, String> _reportIdsByMonth = {};

  static const Map<String, String> _legacyMainCategories = {
    'air-conditioning equipment': 'Air-Conditioning Equipment',
    'pump equipment': 'Pump Equipment',
    'mechanical ventilation systems': 'Mechanical Ventilation Systems',
    'fire protection system': 'Fire Protection Systems',
    'fire protection systems': 'Fire Protection Systems',
    'aircond': 'Air-Conditioning Equipment',
    'air conditioning': 'Air-Conditioning Equipment',
    'air-conditioning': 'Air-Conditioning Equipment',
    'sprinkler pump': 'Pump Equipment',
    'suction pump': 'Pump Equipment',
    'mechanical ventilation system': 'Mechanical Ventilation Systems',
    'fire alarm system': 'Fire Protection Systems',
    'fire damper': 'Fire Protection Systems',
    'fire extinguisher': 'Fire Protection Systems',
    'fireman intercom': 'Fire Protection Systems',
    'co2': 'Fire Protection Systems',
    'hose reel system': 'Fire Protection Systems',
    'hydrant system': 'Fire Protection Systems',
    'sprinkler system': 'Fire Protection Systems',
    'lr level': 'Pump Equipment',
    'wet riser': 'Pump Equipment',
    'wet riser system': 'Fire Protection Systems',
  };

  String get _reportId => widget.report['id'].toString();
  String get _siteId => widget.report['site_id'].toString();

  bool get _readOnly {
    final month = _monthStart;
    final status = month == null
        ? widget.report['status']
        : (_reportStatusByMonth[_monthKey(month)] ?? widget.report['status']);
    return status != 'draft';
  }

  bool _canEditRecord(Map<String, dynamic> record) {
    final date = _parseDate(record['service_date']);
    if (date == null) return false;
    final reportId = _reportIdForServiceDate(date);
    return reportId != null &&
        (record['report_id'] == null || record['report_id'].toString() == reportId) &&
        _reportStatusByMonth[_monthKey(date)] == 'draft';
  }

  String _recordType(Map<String, dynamic> record) =>
      record['record_type'] == 'Breakdown' ? 'Breakdown' : 'Service';

  String _assetLocation(Map<String, dynamic>? asset) {
    final parts = [asset?['building'], asset?['floor_room_zone']]
        .map(_display).whereType<String>().toList();
    return parts.isEmpty ? (_display(asset?['location']) ?? '—') : parts.join(' / ');
  }

  bool _sameReport(String reportId, String siteId) =>
      mounted && _reportId == reportId && _siteId == siteId;

  String _assetStatus(Map<String, dynamic>? asset) =>
      asset == null ? '—' : (asset['status']?.toString() ?? 'Active');

  bool _matchesStatus(Map<String, dynamic>? asset) =>
      _selectedStatuses.isEmpty || _selectedStatuses.contains(_assetStatus(asset));

  DateTime? get _currentMonth => HistoricalRecords.monthOf(widget.report);

  // Service and breakdown records share the same historical list and search.
  List<Map<String, dynamic>> _filteredServices(
    List<Map<String, dynamic>> records,
  ) {
    final query = _searchController.text.trim().toLowerCase();
    return records.where((record) {
      final asset = _assetFor(record['asset_uuid']?.toString() ?? '');
      if (!_matchesCategory(asset) || !_matchesStatus(asset)) return false;
      if (_recordFilter != 'All' && _recordType(record) != _recordFilter) {
        return false;
      }
      if (query.isEmpty) return true;
      final searchable = <dynamic>[
        asset?['asset_id'],
        asset?['asset_item'],
        asset?['category'],
        _mainCategoryFor(asset),
        _subcategoryFor(asset),
        _assetLocation(asset),
        asset?['location'],
        asset?['brand_model'],
        asset?['manufacturer_brand'],
        asset?['model_number'],
        record['asset_id_snapshot'],
        record['asset_name_snapshot'],
        record['location_snapshot'],
        record['record_type'],
        record['fault_description'],
        record['error_code'],
        record['temporary_action'],
        record['reported_by_name'],
        record['remarks'],
        record['service_date'],
        _assetStatus(asset),
      ].where((part) => part != null).join(' ').toLowerCase();
      return searchable.contains(query);
    }).toList()..sort((a, b) => _compareRows(a, b, false));
  }

  String _monthKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}';

  String? _reportIdForServiceDate(DateTime date) =>
      _reportIdsByMonth[_monthKey(date)];


  DateTime? _parseDate(dynamic value) =>
      value == null ? null : DateTime.tryParse(value.toString());

  DateTime? get _monthStart {
    final month = _currentMonth;
    return month == null ? null : DateTime(month.year, month.month);
  }

  DateTime? get _nextMonth {
    final month = _currentMonth;
    return month == null ? null : DateTime(month.year, month.month + 1);
  }

  bool _isThisMonthService(Map<String, dynamic> record) {
    final date = _parseDate(record['service_date']);
    final start = _monthStart;
    final end = _nextMonth;
    return date != null &&
        start != null &&
        end != null &&
        !date.isBefore(start) &&
        date.isBefore(end);
  }

  bool _isHistoricalService(Map<String, dynamic> record) {
    final date = _parseDate(record['service_date']);
    final start = _monthStart;
    return date != null && start != null && date.isBefore(start);
  }

  List<Map<String, dynamic>> get _thisMonthServices =>
      _serviceRecords.where(_isThisMonthService).toList();

  List<Map<String, dynamic>> get _historicalServices =>
      _serviceRecords.where(_isHistoricalService).toList();

  void _showView(String view, {String type = 'All'}) {
    setState(() {
      if (_view != view) {
        _sortColumn = view == 'Assets' ? 'asset_id' : 'service_date';
        _sortAscending = view == 'Assets';
      }
      _view = view;
      _recordFilter = type;
    });
  }

  String _mainCategoryFor(Map<String, dynamic>? asset) {
    final category = _display(asset?['category']);
    if (category == null) return 'Uncategorised';
    return _legacyMainCategories[category.toLowerCase()] ?? category;
  }

  String? _subcategoryFor(Map<String, dynamic>? asset) {
    final subcategory = _display(asset?['subcategory']);
    if (subcategory != null) return subcategory;
    final category = _display(asset?['category']);
    if (category != null &&
        category.toLowerCase() != _mainCategoryFor(asset).toLowerCase()) {
      return category;
    }
    return null;
  }

  List<String> get _mainCategories =>
      _assets.map(_mainCategoryFor).toSet().toList()..sort(_compareNatural);

  List<String> _subcategoriesFor(String main) => _assets
      .where((asset) => _mainCategoryFor(asset) == main)
      .map(_subcategoryFor)
      .whereType<String>()
      .toSet()
      .toList()..sort(_compareNatural);

  bool _matchesCategory(Map<String, dynamic>? asset) {
    return (_selectedCategory == null ||
            _mainCategoryFor(asset) == _selectedCategory) &&
        (_selectedSubcategory == null ||
            _subcategoryFor(asset) == _selectedSubcategory);
  }

  void _chooseCategory(String? main, [String? subcategory]) {
    setState(() {
      _selectedCategory = main;
      _selectedSubcategory = subcategory;
      _expandedCategory = main;
      _categoryMenuOpen = false;
    });
  }

  void _sortBy(String column) {
    setState(() {
      if (_sortColumn == column) {
        _sortAscending = !_sortAscending;
      } else {
        _sortColumn = column;
        _sortAscending = true;
      }
    });
  }

  String _rowKey(Map<String, dynamic> row, bool assetRow) =>
      '${assetRow ? 'assetRow' : 'record'}-${row['id']}';

  Map<String, dynamic>? _rowAsset(Map<String, dynamic> row, bool assetRow) =>
      assetRow ? row : _assetFor(row['asset_uuid']?.toString() ?? '');

  String _rowAssetId(Map<String, dynamic> row, bool assetRow) =>
      (assetRow ? null : _display(row['asset_id_snapshot'])) ??
      _display(_rowAsset(row, assetRow)?['asset_id']) ?? '—';

  String _rowName(Map<String, dynamic> row, bool assetRow) =>
      (assetRow ? null : _display(row['asset_name_snapshot'])) ??
      _display(_rowAsset(row, assetRow)?['asset_item']) ?? 'Unknown asset';

  String _rowLocation(Map<String, dynamic> row, bool assetRow) {
    if (!assetRow && row['asset_id_snapshot'] != null) {
      return _display(row['location_snapshot']) ?? '—';
    }
    return _assetLocation(_rowAsset(row, assetRow));
  }

  String _rowStatus(Map<String, dynamic> row, bool assetRow) =>
      _assetStatus(_rowAsset(row, assetRow));

  int _compareRows(
    Map<String, dynamic> a,
    Map<String, dynamic> b,
    bool assetRow,
  ) {
    final aId = _rowAssetId(a, assetRow);
    final bId = _rowAssetId(b, assetRow);
    final int comparison;
    switch (_sortColumn) {
      case 'asset_name':
        comparison = _rowName(a, assetRow).toLowerCase()
            .compareTo(_rowName(b, assetRow).toLowerCase());
        break;
      case 'qty':
        comparison = (int.tryParse(a['qty'].toString()) ?? 0)
            .compareTo(int.tryParse(b['qty'].toString()) ?? 0);
        break;
      case 'service_date':
        comparison = '${a['service_date'] ?? ''} ${a['event_time'] ?? ''}'
            .compareTo('${b['service_date'] ?? ''} ${b['event_time'] ?? ''}');
        break;
      default:
        comparison = _compareNatural(aId, bId);
    }
    if (comparison != 0) return _sortAscending ? comparison : -comparison;
    final byId = _compareNatural(aId, bId);
    if (byId != 0) return byId;
    return a['id'].toString().compareTo(b['id'].toString());
  }

  int _compareNatural(String left, String right) {
    final a = _naturalSortParts.allMatches(left.toLowerCase()).toList();
    final b = _naturalSortParts.allMatches(right.toLowerCase()).toList();

    for (var i = 0; i < min(a.length, b.length); i++) {
      final aPart = a[i].group(0)!;
      final bPart = b[i].group(0)!;
      final aNumber = BigInt.tryParse(aPart);
      final bNumber = BigInt.tryParse(bPart);
      final comparison = aNumber != null && bNumber != null
          ? aNumber.compareTo(bNumber)
          : aPart.compareTo(bPart);
      if (comparison != 0) return comparison;
    }

    final lengthComparison = a.length.compareTo(b.length);
    return lengthComparison != 0
        ? lengthComparison
        : left.toLowerCase().compareTo(right.toLowerCase());
  }

  List<Map<String, dynamic>> get _filteredAssets {
    final query = _searchController.text.trim().toLowerCase();
    return _assets.where((asset) {
      if (!_matchesStatus(asset) || !_matchesCategory(asset)) return false;
      return [
        ...asset.values,
        _mainCategoryFor(asset),
        _subcategoryFor(asset),
        _assetStatus(asset),
      ].where((value) => value != null).join(' ').toLowerCase().contains(query);
    }).toList()..sort((a, b) => _compareRows(a, b, true));
  }

  @override
  void initState() {
    super.initState();

    if (widget.report['site_id'] == null || widget.report['id'] == null) {
      _loading = false;
      _error = 'The property or monthly report ID is missing.';
    } else {
      _loadData();
    }
  }

  @override
  void didUpdateWidget(covariant ServiceConditionHistoryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.report['id'] != widget.report['id'] ||
        oldWidget.report['site_id'] != widget.report['site_id'] ||
        oldWidget.report['status'] != widget.report['status']) {
      _loadGeneration++;
      _assets = [];
      _serviceRecords = [];
      _reportIdsByMonth.clear();
      _reportStatusByMonth.clear();
      _mediaByRecord.clear();
      _selectedStatuses.clear();
      _searchController.clear();
      _view = 'Records';
      _recordFilter = 'All';
      _expandedRows.clear();
      _expandedMonths.clear();
      _selectedCategory = null;
      _selectedSubcategory = null;
      _expandedCategory = null;
      _categoryMenuOpen = false;
      _sortColumn = 'service_date';
      _sortAscending = false;
      _loadData();
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  // Query in pages to avoid the default PostgREST row limit.
  Future<List<Map<String, dynamic>>> _readPages(
    Future<dynamic> Function(int from, int to) fetch,
  ) async {
    final rows = <Map<String, dynamic>>[];
    const size = 200;
    for (var offset = 0; ; offset += size) {
      final page = List<Map<String, dynamic>>.from(await fetch(offset, offset + size - 1) as List);
      rows.addAll(page);
      if (page.length < size) return rows;
    }
  }

  Future<List<Map<String, dynamic>>> _readForIds(
    String table,
    String column,
    List<String> ids,
  ) async {
    final rows = <Map<String, dynamic>>[];
    for (var start = 0; start < ids.length; start += 60) {
      final batch = ids.sublist(start, min(start + 60, ids.length));
      rows.addAll(await _readPages((from, to) => _supabase.from(table)
          .select().inFilter(column, batch).order('id').range(from, to)));
    }
    return rows;
  }

  Future<void> _loadData() async {
    if (!mounted) return;
    final generation = ++_loadGeneration;
    final site = _siteId;
    final reportId = _reportId;
    final selectedMonth = _monthStart;
    setState(() {
      _loading = true;
      _error = null;
      _mediaError = null;
    });
    try {
      if (selectedMonth == null || widget.report['id'] == null ||
          widget.report['site_id'] == null) {
        throw StateError('The property, report ID or report month is missing.');
      }
      final assets = await _readPages((from, to) => _supabase
          .from('asset_register').select().eq('site_id', site)
          .order('asset_id').order('id').range(from, to));
      final siteReports = await _readPages((from, to) => _supabase
          .from('monthly_reports').select('id, report_month, status')
          .eq('site_id', site).order('report_month').order('id').range(from, to));
      final reportsByMonth = <String, String>{};
      final statuses = <String, String>{};
      for (final report in siteReports) {
        final date = _parseDate(report['report_month']);
        final id = report['id']?.toString();
        if (date == null || id == null) continue;
        final month = DateTime(date.year, date.month);
        if (month.isAfter(selectedMonth)) continue;
        final key = _monthKey(month);
        reportsByMonth[key] = id;
        statuses[key] = report['status'].toString();
      }
      if (reportsByMonth[_monthKey(selectedMonth)] != reportId) {
        throw StateError('The selected report is no longer accessible.');
      }
      final serviceRows = await _readForIds('asset_service_history', 'asset_uuid',
          assets.map((a) => a['id'].toString()).toList());
      final end = DateTime(selectedMonth.year, selectedMonth.month + 1);
      serviceRows.removeWhere((row) {
        final date = _parseDate(row['service_date']);
        return date == null || !date.isBefore(end);
      });
      serviceRows.sort((a, b) {
        final date = b['service_date'].toString().compareTo(a['service_date'].toString());
        if (date != 0) return date;
        final time = (b['event_time'] ?? '').toString().compareTo((a['event_time'] ?? '').toString());
        return time != 0 ? time : b['id'].toString().compareTo(a['id'].toString());
      });
      final media = <String, List<Map<String, dynamic>>>{};
      String? mediaError;
      try {
        final attachments = await _readForIds('asset_service_attachments',
            'service_record_id', serviceRows.map((row) => row['id'].toString()).toList());
        for (final row in attachments) {
          media.putIfAbsent(row['service_record_id'].toString(), () => []).add(row);
        }
      } catch (error) {
        mediaError = error.toString();
      }
      if (!_sameReport(reportId, site) || generation != _loadGeneration) return;
      setState(() {
        _assets = assets;
        _serviceRecords = serviceRows;
        _reportIdsByMonth..clear()..addAll(reportsByMonth);
        _reportStatusByMonth..clear()..addAll(statuses);
        _mediaByRecord..clear()..addAll(media);
        for (final entry in media.entries) {
          final confirmed = entry.value.map((item) => item['id'].toString()).toSet();
          final pending = _pendingUploads[entry.key];
          pending?.removeWhere((item) => confirmed.contains(item.id));
          if (pending?.isEmpty == true) _pendingUploads.remove(entry.key);
        }
        _mediaError = mediaError;
        _loading = false;
      });
    } catch (error) {
      if (!_sameReport(reportId, site) || generation != _loadGeneration) return;
      setState(() {
        _loading = false;
        _error = error.toString();
      });
    }
  }

  Map<String, dynamic>? _assetFor(String assetId) {
    for (final asset in _assets) {
      if (asset['id']?.toString() == assetId) {
        return asset;
      }
    }

    return null;
  }

  Future<void> _addServiceRecord({
    Map<String, dynamic>? existing,
    String initialType = 'Service',
    String? assetId,
  }) async {
    if (_saving || _loading) return;
    if (existing == null ? _readOnly : !_canEditRecord(existing)) return;
    if (_assets.isEmpty) {
      _showMessage('Add an asset in Asset Register first.', error: true);
      return;
    }
    final site = _siteId;
    final report = _reportId;
    final eventDate = _parseDate(existing?['service_date']);
    final month = eventDate == null ? _monthStart : DateTime(eventDate.year, eventDate.month);
    if (month == null) return;
    final targetReport = _reportIdForServiceDate(month);
    if (targetReport == null || _reportStatusByMonth[_monthKey(month)] != 'draft') {
      _showMessage('The reporting month is not editable.', error: true);
      return;
    }
    final result = await showDialog<_RecordSaveResult>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _RecordEditor(
        assets: _assets,
        month: month,
        initialType: existing == null ? initialType : _recordType(existing),
        existing: existing,
        initialAssetId: assetId,
        lockAsset: existing != null && (_mediaError != null ||
            (_mediaByRecord[existing['id'].toString()]?.isNotEmpty ?? false) ||
            (_pendingUploads[existing['id'].toString()]?.isNotEmpty ?? false)),
        canAddMedia: _mediaError == null,
        locationFor: _assetLocation,
        statusBadge: _statusBadge,
        onSave: (input) async {
          if (!_sameReport(report, site) ||
              (existing == null ? _readOnly : !_canEditRecord(existing)) ||
              _reportIdForServiceDate(month) != targetReport ||
              _reportStatusByMonth[_monthKey(month)] != 'draft') {
            throw StateError('This reporting month is no longer editable.');
          }
          if (_saving) throw StateError('Another record is being saved.');
          setState(() => _saving = true);
          try {
            final response = await _supabase.rpc(
              'save_asset_service_condition',
              params: {
                'p_report_id': targetReport,
                'p_asset_uuid': input.assetId,
                'p_service': input.service,
                'p_condition': null,
                'p_service_id': existing?['id'],
              },
            );
            final recordId = response is Map ? _display(response['service_id']) : null;
            if (recordId == null) throw StateError('The saved record ID was not confirmed. Refresh the page.');
            if (input.media.isNotEmpty) {
              _pendingUploads.putIfAbsent(recordId, () => []).addAll(input.media);
            }
            final failures = await _uploadPendingMedia(report, site, targetReport, recordId);
            return _RecordSaveResult(
              recordId: recordId,
              type: input.service['record_type'].toString(),
              mediaFailures: failures,
            );
          } finally {
            if (mounted) setState(() => _saving = false);
          }
        },
      ),
    );
    if (result == null || !_sameReport(report, site)) return;
    try {
      setState(() {
        _view = 'Records';
        _recordFilter = result.type;
        _selectedStatuses.clear();
        _selectedCategory = null;
        _selectedSubcategory = null;
        _expandedCategory = null;
        _categoryMenuOpen = false;
        _searchController.clear();
        _sortColumn = 'service_date';
        _sortAscending = false;
        _expandedRows.add('record-${result.recordId}');
        if (month.isBefore(_monthStart!)) {
          _expandedMonths.add('${_monthKey(month)}-01');
        }
      });
      await _loadData();
      if (!_sameReport(report, site)) return;
      if (result.mediaFailures.isNotEmpty) {
        _showMessage(
          'Record saved. ${result.mediaFailures.length} attachment(s) failed. '
          'Retry from the expanded record.',
          error: true,
        );
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Attachment upload failed'),
            content: SingleChildScrollView(
              child: Text(result.mediaFailures.join('\n\n')),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Close'),
              ),
            ],
          ),
        );
      } else if (_error == null) {
        _showMessage('Record saved.');
      } else {
        _showMessage('Record saved. Refresh the page.', error: true);
      }
    } catch (error) {
      if (_sameReport(report, site)) {
        _showMessage('Record saved, but refresh failed: $error', error: true);
      }
    }
  }

  Future<bool> _confirm(String title, String message, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          backgroundColor: AppColors.white,
          surfaceTintColor: Colors.transparent,
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.red, foregroundColor: AppColors.white),
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ],
        ),
      ) == true;

  Future<void> _deleteServiceRecord(Map<String, dynamic> record) async {
    if (!_canEditRecord(record) || _saving) return;
    final id = record['id'].toString();
    if (_mediaError != null || (_mediaByRecord[id]?.isNotEmpty ?? false) ||
        (_pendingUploads[id]?.isNotEmpty ?? false)) {
      _showMessage('Resolve pending uploads and remove all attachments before deleting this record.', error: true);
      return;
    }
    final report = _reportId;
    final site = _siteId;
    final confirmed = await _confirm('Delete record?',
        'This ${_recordType(record).toLowerCase()} record will be permanently deleted.', 'Delete');
    if (!confirmed || !_sameReport(report, site) || !_canEditRecord(record) || _saving ||
        _mediaError != null || (_mediaByRecord[id]?.isNotEmpty ?? false) ||
        (_pendingUploads[id]?.isNotEmpty ?? false)) return;
    setState(() => _saving = true);
    try {
      final deleted = await _supabase.from('asset_service_history').delete()
          .eq('id', id).eq('asset_uuid', record['asset_uuid'].toString()).select('id');
      if (deleted.isEmpty) throw StateError('No record deleted. Check the reporting month and permissions.');
      if (_sameReport(report, site)) await _loadData();
      if (_sameReport(report, site)) _showMessage('Record deleted.');
    } catch (error) {
      if (_sameReport(report, site)) _showMessage('Unable to delete record: $error', error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _formatDate(String? value) {
    if (value == null || value.isEmpty) return '—';

    final parsed = DateTime.tryParse(value);
    if (parsed == null) return value;

    return '${parsed.day.toString().padLeft(2, '0')}/'
        '${parsed.month.toString().padLeft(2, '0')}/'
        '${parsed.year}';
  }

  void _showMessage(String message, {bool error = false}) {
    if (!mounted) return;

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: error ? AppColors.redDark : AppColors.charcoal,
        ),
      );
  }

  String _monthLabel() {
    final month = _currentMonth;
    if (month == null) return 'Monthly report';

    return HistoricalRecords.monthLabel(month);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: AppColors.black,
        foregroundColor: AppColors.white,
        title: const Text('Service & Condition History'),
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1, color: AppColors.red),
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loading || _saving ? null : _loadData,
            icon: const Icon(Icons.refresh),
          ),
          const flutter_widgets.SizedBox(width: 8),
        ],
      ),
      floatingActionButton: _readOnly
          ? null
          : FloatingActionButton.extended(
              onPressed: _saving || _loading ? null : () => _addServiceRecord(
                initialType: _recordFilter == 'Breakdown' ? 'Breakdown' : 'Service',
              ),
              backgroundColor: AppColors.red,
              foregroundColor: AppColors.white,
              icon: const Icon(Icons.add),
              label: const Text('Add Record'),
            ),
      body: SafeArea(
        top: false,
        child: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: AppColors.red),
      );
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, color: AppColors.red, size: 44),
              const flutter_widgets.SizedBox(height: 12),
              const Text('Unable to load records.'),
              const flutter_widgets.SizedBox(height: 8),
              SelectableText(
                _error!,
                style: const TextStyle(color: AppColors.grey),
              ),
              const flutter_widgets.SizedBox(height: 16),
              FilledButton(
                onPressed: _loadData,
                child: const Text('Try Again'),
              ),
            ],
          ),
        ),
      );
    }
    final current = _filteredServices(_thisMonthServices);
    final historical = _filteredServices(_historicalServices);
    final assets = _filteredAssets;
    return LayoutBuilder(
      builder: (context, constraints) {
        final inset = constraints.maxWidth < 600 ? 12.0 : 20.0;
        return RefreshIndicator(
          color: AppColors.red,
          onRefresh: _loadData,
          child: ListView(
            padding: EdgeInsets.fromLTRB(inset, inset, inset, 100),
            children: [
              _buildHeader(),
              const flutter_widgets.SizedBox(height: 18),
              _buildSummary(),
              const flutter_widgets.SizedBox(height: 22),
              _buildSearchAndFilters(),
              const flutter_widgets.SizedBox(height: 18),
              if (_view == 'Assets') ...[
                _tableHeading(
                  'Assets',
                  assets,
                  _assets.length,
                  assetRow: true,
                ),
                const flutter_widgets.SizedBox(height: 8),
                if (assets.isEmpty)
                  _emptyPanel(
                    icon: Icons.inventory_2_outlined,
                    title: 'No matching assets',
                  )
                else
                  _buildRecordTable(assets, assetRow: true),
              ] else ...[
                _tableHeading('This Month', current, _thisMonthServices.length),
                const flutter_widgets.SizedBox(height: 8),
                if (current.isEmpty)
                  _emptyPanel(
                    icon: Icons.build_outlined,
                    title: 'No matching records',
                  )
                else
                  _buildRecordTable(current),
                const flutter_widgets.SizedBox(height: 24),
                _buildServiceHistory(historical),
              ],
              if (_saving) ...[
                const flutter_widgets.SizedBox(height: 12),
                const LinearProgressIndicator(color: AppColors.red),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _tableHeading(
    String title,
    List<Map<String, dynamic>> rows,
    int total, {
    bool assetRow = false,
  }) {
    final keys = rows.map((row) => _rowKey(row, assetRow)).toSet();
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 12,
      runSpacing: 4,
      children: [
        Text.rich(
          TextSpan(
            text: '$title ',
            style: const TextStyle(
              color: _uiText,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
            children: [
              TextSpan(
                text: '${rows.length} of $total',
                style: const TextStyle(
                  color: _uiMuted,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
        Wrap(
          spacing: 4,
          children: [
            TextButton(
              style: TextButton.styleFrom(foregroundColor: AppColors.red),
              onPressed: keys.isEmpty
                  ? null
                  : () => setState(() => _expandedRows.addAll(keys)),
              child: const Text('Expand all'),
            ),
            TextButton(
              style: TextButton.styleFrom(foregroundColor: AppColors.red),
              onPressed: !_expandedRows.any(keys.contains)
                  ? null
                  : () => setState(() => _expandedRows.removeAll(keys)),
              child: const Text('Collapse all'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildHeader() {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.charcoal,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'OPERATIONS',
            style: TextStyle(
              color: Color(0xFFF5A0A7),
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.3,
            ),
          ),
          const flutter_widgets.SizedBox(height: 6),
          const Text(
            'Service & Condition History',
            style: TextStyle(
              color: AppColors.white,
              fontSize: 24,
              fontWeight: FontWeight.w700,
            ),
          ),
          const flutter_widgets.SizedBox(height: 6),
          Text(
            '${_monthLabel()} • $_reportId',
            style: const TextStyle(
              color: Color(0xFFD1D5DB),
              fontSize: 12,
              height: 1.4,
            ),
          ),
          if (_readOnly) ...[
            const flutter_widgets.SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 9,
              ),
              decoration: BoxDecoration(
                color: AppColors.white.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.lock_outline,
                    color: AppColors.white,
                    size: 16,
                  ),
                  flutter_widgets.SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      'Completed report — this month is read-only',
                      style: TextStyle(
                        color: AppColors.white,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSummary() {
    final services = _thisMonthServices
        .where((row) => _recordType(row) == 'Service').length;
    final breakdowns = _thisMonthServices
        .where((row) => _recordType(row) == 'Breakdown').length;
    return Column(
      children: [
        flutter_widgets.SizedBox(
          width: double.infinity,
          child: _summaryCard(
            'Total Assets',
            _assets.length,
            Icons.inventory_2_outlined,
            AppColors.red,
            onTap: () => _showView('Assets'),
          ),
        ),
        const flutter_widgets.SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _summaryCard(
                'Services',
                services,
                Icons.build_outlined,
                const Color(0xFF22683D),
                onTap: () => _showView('Records', type: 'Service'),
              ),
            ),
            const flutter_widgets.SizedBox(width: 10),
            Expanded(
              child: _summaryCard(
                'Breakdowns',
                breakdowns,
                Icons.warning_amber_outlined,
                AppColors.red,
                onTap: () => _showView('Records', type: 'Breakdown'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _summaryCard(
    String label,
    int count,
    IconData icon,
    Color accent, {
    VoidCallback? onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 104),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.border),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: accent, size: 22),
            ),
            const flutter_widgets.SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    style: const TextStyle(
                      color: AppColors.grey,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const flutter_widgets.SizedBox(height: 5),
                  Text(
                    '$count',
                    style: const TextStyle(
                      color: AppColors.black,
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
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

  Widget _buildSearchAndFilters() {
    final hasFilters = _view == 'Assets' || _selectedCategory != null ||
        _selectedStatuses.isNotEmpty ||
        _recordFilter != 'All' ||
        _searchController.text.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _searchController,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            hintText: 'Search asset, category, date or remarks...',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: _searchController.text.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Clear search',
                    onPressed: () {
                      _searchController.clear();
                      setState(() {});
                    },
                    icon: const Icon(Icons.close),
                  ),
          ),
        ),
        const flutter_widgets.SizedBox(height: 10),
        _buildHierarchicalCategoryFilter(),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final status in ['Active', 'Down', 'Spare'])
              FilterChip(
                label: Text(status),
                selected: _selectedStatuses.contains(status),
                selectedColor: _uiSelected,
                checkmarkColor: AppColors.red,
                onSelected: (selected) => setState(() {
                  if (selected) {
                    _selectedStatuses.add(status);
                  } else {
                    _selectedStatuses.remove(status);
                  }
                }),
              ),
            if (hasFilters)
              TextButton(
                style: TextButton.styleFrom(foregroundColor: AppColors.red),
                onPressed: () => setState(() {
                  _searchController.clear();
                  _selectedStatuses.clear();
                  _selectedCategory = null;
                  _selectedSubcategory = null;
                  _expandedCategory = null;
                  _categoryMenuOpen = false;
                  if (_view == 'Assets') {
                    _sortColumn = 'service_date';
                    _sortAscending = false;
                  }
                  _view = 'Records';
                  _recordFilter = 'All';
                }),
                child: const Text('Clear Filter'),
              ),
          ],
        ),
      ],
    );
  }

  Widget _expandArrow(
    bool expanded, {
    double size = 20,
    Color color = _uiMuted,
  }) {
    return AnimatedRotation(
      turns: expanded ? 0.5 : 0,
      duration: _uiDuration,
      curve: _uiCurve,
      child: Icon(Icons.keyboard_arrow_down, size: size, color: color),
    );
  }

  Widget _animatedReveal({required bool expanded, required Widget child}) {
    return ExcludeFocus(
      excluding: !expanded,
      child: ExcludeSemantics(
        excluding: !expanded,
        child: IgnorePointer(
          ignoring: !expanded,
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(
              begin: expanded ? 1.0 : 0.0,
              end: expanded ? 1.0 : 0.0,
            ),
            duration: _uiDuration,
            curve: _uiCurve,
            child: child,
            builder: (context, factor, child) {
              return ClipRect(
                child: Align(
                  alignment: Alignment.topCenter,
                  heightFactor: factor,
                  child: child,
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _sectionLabel(String text) {
    return Text(
      text,
      style: const TextStyle(
        color: AppColors.redDark,
        fontSize: 11,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.7,
      ),
    );
  }

  Widget _buildHierarchicalCategoryFilter() {
    final label = _selectedCategory == null
        ? 'All Categories'
        : _selectedSubcategory == null
            ? _selectedCategory!
            : '$_selectedCategory / $_selectedSubcategory';
    final enabled = _assets.isNotEmpty;
    final open = _categoryMenuOpen && enabled;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: enabled
                ? () => setState(() => _categoryMenuOpen = !_categoryMenuOpen)
                : null,
            child: InputDecorator(
              decoration: InputDecoration(
                labelText: 'Filter by Main Category',
                enabled: enabled,
                border: const OutlineInputBorder(),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: enabled ? AppColors.black : AppColors.grey,
                      ),
                    ),
                  ),
                  const flutter_widgets.SizedBox(width: 8),
                  _expandArrow(open, size: 24, color: AppColors.grey),
                ],
              ),
            ),
          ),
        ),
        _animatedReveal(
          expanded: open,
          child: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Container(
              constraints: const BoxConstraints(maxHeight: 320),
              decoration: BoxDecoration(
                color: AppColors.white,
                border: Border.all(color: AppColors.border),
                borderRadius: BorderRadius.circular(12),
              ),
              clipBehavior: Clip.antiAlias,
              child: ListView(
                primary: false,
                shrinkWrap: true,
                padding: const EdgeInsets.all(5),
                children: [
                  _categoryOption(
                    'All Categories',
                    selected: _selectedCategory == null,
                    onTap: () => _chooseCategory(null),
                  ),
                  const Divider(height: 9, color: AppColors.border),
                  if (_mainCategories.isEmpty)
                    ListTile(
                      dense: true,
                      title: const Text(
                        'No main categories.',
                        style: TextStyle(color: AppColors.grey),
                      ),
                    ),
                  for (final main in _mainCategories)
                    _buildCategoryBranch(main),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildCategoryBranch(String main) {
    final subcategories = _subcategoriesFor(main);
    final expanded = _expandedCategory == main;
    final selected = _selectedCategory == main;

    return Padding(
      key: ValueKey('category-branch-$main'),
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _categoryOption(
            main,
            selected: selected,
            expanded: expanded,
            hasChildren: subcategories.isNotEmpty,
            onTap: () {
              if (subcategories.isEmpty) {
                _chooseCategory(main);
              } else {
                setState(() => _expandedCategory = expanded ? null : main);
              }
            },
          ),
          if (subcategories.isNotEmpty)
            _animatedReveal(
              expanded: expanded,
              child: Container(
                margin: const EdgeInsets.fromLTRB(15, 3, 3, 4),
                padding: const EdgeInsets.only(left: 8),
                decoration: const BoxDecoration(
                  border: Border(left: BorderSide(color: AppColors.border, width: 2)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _categoryOption(
                      'All $main',
                      selected: selected && _selectedSubcategory == null,
                      onTap: () => _chooseCategory(main),
                      subcategory: true,
                    ),
                    for (final subcategory in subcategories)
                      _categoryOption(
                        subcategory,
                        selected: selected && _selectedSubcategory == subcategory,
                        onTap: () => _chooseCategory(main, subcategory),
                        subcategory: true,
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _categoryOption(
    String title, {
    required bool selected,
    required VoidCallback onTap,
    bool expanded = false,
    bool hasChildren = false,
    bool subcategory = false,
  }) {
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(7),
        onTap: onTap,
        child: AnimatedContainer(
          duration: _uiDuration,
          curve: _uiCurve,
          padding: EdgeInsets.symmetric(
            horizontal: subcategory ? 10 : 12,
            vertical: subcategory ? 9 : 11,
          ),
          decoration: BoxDecoration(
            color: selected
                ? AppColors.red.withValues(alpha: 0.10)
                : expanded
                    ? AppColors.grey.withValues(alpha: 0.06)
                    : AppColors.white,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    color: selected ? AppColors.red : AppColors.black,
                    fontWeight: selected || !subcategory
                        ? FontWeight.w600
                        : FontWeight.w400,
                  ),
                ),
              ),
              if (hasChildren)
                _expandArrow(expanded, color: AppColors.grey)
              else if (selected)
                const Icon(Icons.check, color: AppColors.red, size: 18),
            ],
          ),
        ),
      ),
    );
  }

  Widget _statusBadge(String status) {
    final Color color;
    switch (status) {
      case 'Active':
        color = const Color(0xFF247445);
        break;
      case 'Down':
        color = AppColors.redDark;
        break;
      case 'Spare':
        color = const Color(0xFF946200);
        break;
      default:
        color = _uiMuted;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        status,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _detail(String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            color: _uiMuted,
            fontSize: 11,
            fontWeight: FontWeight.w500,
            height: 1.3,
          ),
        ),
        const flutter_widgets.SizedBox(height: 5),
        Text(
          value,
          style: const TextStyle(
            color: _uiText,
            fontSize: 13,
            fontWeight: FontWeight.w600,
            height: 1.4,
          ),
        ),
      ],
    );
  }

  Widget _buildServiceHistory(List<Map<String, dynamic>> history) {
    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final record in history) {
      final date = _parseDate(record['service_date']);
      if (date == null) continue;
      final key = '${_monthKey(date)}-01';
      grouped.putIfAbsent(key, () => []).add(record);
    }
    final months = grouped.keys.toList()..sort((a, b) => b.compareTo(a));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text.rich(
          TextSpan(
            text: 'History ',
            style: const TextStyle(
              color: _uiText,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
            children: [
              TextSpan(
                text: '${history.length} of ${_historicalServices.length}',
                style: const TextStyle(
                  color: _uiMuted,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
        const flutter_widgets.SizedBox(height: 8),
        if (months.isEmpty)
          _emptyPanel(
            icon: Icons.history,
            title: 'No historical records',
          )
        else
          for (final month in months)
            Container(
              key: ValueKey('history-$_reportId-$month'),
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(
                color: AppColors.white,
                border: Border.all(color: AppColors.border),
                borderRadius: BorderRadius.circular(10),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      onTap: () => setState(() {
                        if (!_expandedMonths.add(month)) {
                          _expandedMonths.remove(month);
                        }
                      }),
                      child: AnimatedContainer(
                        duration: _uiDuration,
                        curve: _uiCurve,
                        color: _expandedMonths.contains(month)
                            ? _uiSelected : AppColors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 13,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                HistoricalRecords.monthLabel(DateTime.parse(month)),
                                style: const TextStyle(
                                  color: _uiText,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            Text(
                              '${grouped[month]!.length} records',
                              style: const TextStyle(color: _uiMuted, fontSize: 12),
                            ),
                            const flutter_widgets.SizedBox(width: 8),
                            _expandArrow(_expandedMonths.contains(month)),
                          ],
                        ),
                      ),
                    ),
                  ),
                  _ServiceDetailsReveal(
                    expanded: _expandedMonths.contains(month),
                    builder: () => Padding(
                      padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
                      child: _buildRecordTable(grouped[month]!),
                    ),
                  ),
                ],
              ),
            ),
      ],
    );
  }

  Widget _sortableHeading(
    String label,
    String column,
    int flex,
    bool compact, {
    bool center = false,
  }) {
    final active = _sortColumn == column;
    final color = active ? AppColors.redDark : _uiMuted;
    final icon = !active
        ? Icons.unfold_more
        : _sortAscending
            ? Icons.arrow_upward
            : Icons.arrow_downward;
    final nextAscending = !active || !_sortAscending;
    final direction = column == 'qty'
        ? (nextAscending ? 'lowest to highest' : 'highest to lowest')
        : column == 'service_date'
            ? (nextAscending ? 'oldest first' : 'newest first')
            : (nextAscending ? 'A to Z' : 'Z to A');

    return Expanded(
      flex: flex,
      child: Tooltip(
        message: 'Sort $label: $direction',
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(5),
            onTap: () => _sortBy(column),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 2 : 6,
                vertical: 5,
              ),
              child: Row(
                mainAxisAlignment:
                    center ? MainAxisAlignment.center : MainAxisAlignment.start,
                children: [
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: color,
                        fontSize: compact ? 10.5 : 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const flutter_widgets.SizedBox(width: 2),
                  Icon(icon, color: color, size: compact ? 12 : 15),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRecordTable(
    List<Map<String, dynamic>> rows, {
    bool assetRow = false,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 650;
        final nameFlex = compact ? 5 : 6;
        final chevronWidth = compact ? 20.0 : 30.0;
        final horizontalPadding = compact ? 5.0 : 14.0;

        Widget cell(
          String text,
          int flex, {
          bool header = false,
          bool strong = false,
          bool center = false,
          List<String> secondary = const [],
          Color? color,
        }) {
          return Expanded(
            flex: flex,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: compact ? 2 : 6),
              child: Column(
                crossAxisAlignment: center
                    ? CrossAxisAlignment.center
                    : CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    text,
                    maxLines: header ? 2 : 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: header
                          ? (compact ? 10.5 : 12)
                          : (compact ? 12 : 13),
                      fontWeight: header || strong
                          ? FontWeight.w600
                          : FontWeight.w400,
                      height: 1.3,
                      color: color ?? (header ? _uiMuted : _uiText),
                    ),
                  ),
                  for (final line in secondary)
                    if (line.isNotEmpty) ...[
                      const flutter_widgets.SizedBox(height: 3),
                      Text(
                        line,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          color: _uiMuted,
                          height: 1.3,
                        ),
                      ),
                    ],
                ],
              ),
            ),
          );
        }

        Widget header() {
          return ColoredBox(
            color: _uiHeader,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: horizontalPadding, vertical: 8,
              ),
              child: Row(
                children: [
                  _sortableHeading('Asset ID', 'asset_id', 3, compact),
                  _sortableHeading('Asset Name', 'asset_name', nameFlex, compact),
                  if (assetRow)
                    _sortableHeading('Qty', 'qty', 2, compact, center: true)
                  else
                    _sortableHeading('Date', 'service_date', 3, compact),
                  if (!compact) cell('Location', 4, header: true),
                  cell('Status', 3, header: true),
                  flutter_widgets.SizedBox(width: chevronWidth),
                ],
              ),
            ),
          );
        }

        Widget row(Map<String, dynamic> item) {
          final key = _rowKey(item, assetRow);
          final expanded = _expandedRows.contains(key);
          final location = _rowLocation(item, assetRow);
          final subcategory = _subcategoryFor(_rowAsset(item, assetRow));
          final time = _display(item['event_time']);
          return Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: () => setState(() {
                if (!_expandedRows.add(key)) _expandedRows.remove(key);
              }),
              child: AnimatedContainer(
                duration: _uiDuration,
                curve: _uiCurve,
                color: expanded ? _uiSelected : AppColors.white,
                padding: EdgeInsets.symmetric(
                  horizontal: horizontalPadding, vertical: 13,
                ),
                child: Row(
                  children: [
                    cell(_rowAssetId(item, assetRow), 3,
                        strong: true, color: AppColors.redDark),
                    cell(
                      _rowName(item, assetRow),
                      nameFlex,
                      strong: true,
                      secondary: [
                        if (!assetRow) _recordType(item),
                        if (subcategory != null) subcategory,
                        if (compact && location != '—') location,
                      ],
                    ),
                    if (assetRow)
                      cell('${item['qty'] ?? 0}', 2, center: true)
                    else
                      cell(
                        _formatDate(item['service_date']?.toString()),
                        3,
                        secondary: [if (time != null) time],
                      ),
                    if (!compact) cell(location, 4),
                    Expanded(
                      flex: 3,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: _statusBadge(_rowStatus(item, assetRow)),
                        ),
                      ),
                    ),
                    flutter_widgets.SizedBox(
                      width: chevronWidth,
                      child: _expandArrow(expanded, size: compact ? 18 : 20),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        return Container(
          decoration: BoxDecoration(
            color: AppColors.white,
            border: Border.all(color: AppColors.border),
            borderRadius: BorderRadius.circular(10),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              header(),
              for (final item in rows)
                Column(
                  key: ValueKey(_rowKey(item, assetRow)),
                  children: [
                    const Divider(height: 1, color: AppColors.border),
                    row(item),
                    _ServiceDetailsReveal(
                      expanded: _expandedRows.contains(_rowKey(item, assetRow)),
                      builder: () => assetRow
                          ? _buildExpandedAsset(item)
                          : _buildExpandedRecord(item),
                    ),
                  ],
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _detailsSection(String title, Map<String, String?> fields) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionLabel(title),
        const flutter_widgets.SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            final cols = constraints.maxWidth >= 900
                ? 4
                : constraints.maxWidth >= 560
                    ? 3
                    : constraints.maxWidth >= 280 ? 2 : 1;
            const gap = 14.0;
            final width = (constraints.maxWidth - (cols - 1) * gap) / cols;
            return Wrap(
              spacing: gap,
              runSpacing: 14,
              children: [
                for (final entry in fields.entries)
                  flutter_widgets.SizedBox(
                    width: width,
                    child: _detail(entry.key, entry.value ?? '—'),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _expandedPanel(String title, String subtitle, List<Widget> children) {
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 4, 10, 10),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _uiSurface,
        border: Border.all(color: AppColors.border),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: _uiText,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          const flutter_widgets.SizedBox(height: 5),
          Text(subtitle,
            style: const TextStyle(color: _uiMuted, fontSize: 12, height: 1.4)),
          const flutter_widgets.SizedBox(height: 16),
          ...children,
        ],
      ),
    );
  }

  Widget _buildExpandedAsset(Map<String, dynamic> asset) {
    final assetId = asset['id'].toString();
    return _expandedPanel(
      _rowName(asset, true),
      '${_rowAssetId(asset, true)} • ${_mainCategoryFor(asset)}',
      [
        _detailsSection('Asset Details', {
          'LOCATION': _assetLocation(asset),
          'STATUS': _assetStatus(asset),
          'QUANTITY': _display(asset['qty']),
          'MANUFACTURER / BRAND': _display(asset['manufacturer_brand']) ??
              _display(asset['brand_model']),
          'MODEL NUMBER': _display(asset['model_number']),
        }),
        if (!_readOnly) ...[
          const Divider(height: 28, color: AppColors.border),
          Align(
            alignment: Alignment.centerRight,
            child: Wrap(
              spacing: 6,
              runSpacing: 5,
              children: [
                TextButton.icon(
                  onPressed: _saving ? null : () => _addServiceRecord(
                    initialType: 'Service', assetId: assetId,
                  ),
                  icon: const Icon(Icons.build_outlined, size: 18),
                  label: const Text('Add Service'),
                  style: TextButton.styleFrom(foregroundColor: AppColors.redDark),
                ),
                TextButton.icon(
                  onPressed: _saving ? null : () => _addServiceRecord(
                    initialType: 'Breakdown', assetId: assetId,
                  ),
                  icon: const Icon(Icons.warning_amber_outlined, size: 18),
                  label: const Text('Add Breakdown'),
                  style: TextButton.styleFrom(foregroundColor: AppColors.redDark),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildExpandedRecord(Map<String, dynamic> record) {
    final type = _recordType(record);
    final time = _display(record['event_time']);
    final editable = _canEditRecord(record);
    return _expandedPanel(
      _rowName(record, false),
      '${_rowAssetId(record, false)} • $type • '
      '${_formatDate(record['service_date']?.toString())}'
      '${time == null ? '' : ' • $time'}',
      [
        _detailsSection(type == 'Breakdown' ? 'Issue Details' : 'Service Details', {
          'LOCATION': _rowLocation(record, false),
          'STATUS': _rowStatus(record, false),
          'RUN HOURS': _display(record['run_hours']),
          'REPORTED BY': _display(record['reported_by_name']) ?? 'Not recorded',
          if (type == 'Breakdown') ...{
            'URGENCY': _display(record['urgency']),
            'EQUIPMENT STATUS': _display(record['equipment_status']),
            'ERROR CODE': _display(record['error_code']),
          },
        }),
        if (type == 'Breakdown') ...[
          const Divider(height: 28, color: AppColors.border),
          _textDetail('Fault / Problem Description', record['fault_description']),
          const flutter_widgets.SizedBox(height: 12),
          _textDetail('Temporary Action Taken', record['temporary_action']),
        ],
        if (_display(record['remarks']) != null) ...[
          const Divider(height: 28, color: AppColors.border),
          _textDetail('Remarks', record['remarks']),
        ],
        const Divider(height: 28, color: AppColors.border),
        _buildMedia(record),
        if (editable) ...[
          const Divider(height: 28, color: AppColors.border),
          Align(
            alignment: Alignment.centerRight,
            child: Wrap(
              spacing: 6,
              runSpacing: 5,
              children: [
                TextButton.icon(
                  onPressed: _saving ? null : () => _addServiceRecord(existing: record),
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: const Text('Edit'),
                  style: TextButton.styleFrom(foregroundColor: AppColors.redDark),
                ),
                TextButton.icon(
                  onPressed: _saving ? null : () => _deleteServiceRecord(record),
                  icon: const Icon(Icons.delete_outline, size: 18),
                  label: const Text('Delete'),
                  style: TextButton.styleFrom(foregroundColor: AppColors.redDark),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _textDetail(String title, dynamic value) {
    return flutter_widgets.SizedBox(
      width: double.infinity,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionLabel(title),
          const flutter_widgets.SizedBox(height: 9),
          Text(
            _display(value) ?? '—',
            style: const TextStyle(color: _uiText, fontSize: 13, height: 1.5),
          ),
        ],
      ),
    );
  }

  Future<Map<String, dynamic>> _driveRequest(Map<String, dynamic> body) async {
    final session = _supabase.auth.currentSession;
    if (session == null) throw StateError('Please sign in again.');
    try {
      final response = await _supabase.functions.invoke(
        'upload-to-google-drive',
        headers: {'Authorization': 'Bearer ${session.accessToken}'},
        body: body,
      );
      final data = response.data;
      if (data is! Map || data['success'] != true) {
        throw StateError(data is Map ? (_display(data['error']) ?? 'Drive operation was not confirmed.') : 'Invalid Drive response.');
      }
      return Map<String, dynamic>.from(data);
    } on FunctionException catch (error) {
      final details = error.details;
      if (details is Map && _display(details['error']) != null) {
        throw StateError(details['error'].toString());
      }
      throw StateError('Drive request failed (${error.status}). Refresh and retry the same attachment.');
    }
  }

  Future<Uint8List> _readMedia(Map<String, dynamic> item) async {
    final result = await _driveRequest({
      'action': 'asset-drive-read',
      'serviceRecordId': item['service_record_id'].toString(),
      'attachmentId': item['id'].toString(),
    });
    final encoded = result['fileBase64'];
    if (encoded is! String || result['mimeType'] != item['content_type'] ||
        result['fileSizeBytes'] != item['file_size_bytes']) {
      throw StateError('Attachment contents could not be confirmed.');
    }
    final bytes = base64Decode(encoded);
    if (bytes.isEmpty || bytes.length != result['fileSizeBytes']) {
      throw StateError('Attachment size does not match the saved file.');
    }
    return bytes;
  }

  Widget _buildMedia(Map<String, dynamic> record) {
    final items = _mediaByRecord[record['id'].toString()] ?? [];
    final pending = _pendingUploads[record['id'].toString()] ?? [];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        _sectionLabel('Photo / Video'),
        if (pending.isNotEmpty && _canEditRecord(record))
          TextButton(
            onPressed: _saving || _loading ? null : () => _retryMedia(record),
            child: Text('Retry ${pending.length} attachment(s)'),
          ),
      ]),
      if (_mediaError != null)
        TextButton(onPressed: _saving ? null : _loadData, child: const Text('Attachments unavailable. Retry'))
      else if (items.isEmpty)
        const Text('No attachments', style: TextStyle(color: AppColors.grey, fontSize: 12))
      else
        Wrap(spacing: 10, runSpacing: 10, children: [
          for (final item in items) _mediaTile(record, item),
        ]),
    ]);
  }

  Widget _mediaTile(Map<String, dynamic> record, Map<String, dynamic> item) {
    final image = item['content_type'].toString().startsWith('image/');
    return flutter_widgets.SizedBox(width: 124, child: Column(children: [
      InkWell(
        onTap: () => _openMedia(item),
        child: flutter_widgets.SizedBox(width: 124, height: 82, child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: image
              ? _ServiceMediaThumbnail(
                  key: ValueKey(item['id']),
                  attachment: item,
                  loadBytes: _readMedia,
                )
              : const Center(
                  child: Icon(Icons.play_circle_outline, color: AppColors.red, size: 38),
                ),
        )),
      ),
      Text(item['file_name'].toString(), maxLines: 2, overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 11)),
      if (_canEditRecord(record))
        TextButton(onPressed: _saving ? null : () => _removeMedia(record, item), child: const Text('Remove')),
    ]));
  }

  Future<void> _openMedia(Map<String, dynamic> item) async {
    final report = _reportId;
    final site = _siteId;
    try {
      final bytes = await _readMedia(item);
      if (!_sameReport(report, site)) return;
      if (item['content_type'].toString().startsWith('image/')) {
        await showDialog<void>(context: context, builder: (context) => Dialog(
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 900, maxHeight: 700),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              ListTile(title: Text(item['file_name'].toString()), trailing: IconButton(
                icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context))),
              Flexible(child: InteractiveViewer(child: Image.memory(bytes, fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => const Padding(padding: EdgeInsets.all(24), child: Text('Image unavailable.'))))),
            ])),
        ));
      } else {
        await FilePicker.saveFile(
          fileName: item['file_name'].toString(),
          bytes: bytes,
        );
      }
    } catch (error) {
      if (_sameReport(report, site)) _showMessage('Unable to open media: $error', error: true);
    }
  }

  Future<void> _storeMedia(
    String reportId,
    String recordId,
    _PendingServiceMedia media,
  ) async {
    final response = await _driveRequest({
      'action': 'asset-drive-upload',
      'serviceRecordId': recordId,
      'reportId': reportId,
      'attachmentId': media.id,
      'fileName': media.name,
      'mimeType': media.contentType,
      'fileBase64': base64Encode(media.bytes),
    });
    final attachment = response['attachment'];
    if (attachment is! Map || attachment['id'] != media.id ||
        attachment['service_record_id'] != recordId ||
        _display(attachment['google_drive_file_id']) == null) {
      throw StateError('Attachment upload was not confirmed. Retry the same attachment.');
    }
  }

  Future<List<String>> _uploadPendingMedia(
    String report,
    String site,
    String targetReport,
    String recordId,
  ) async {
    final pending = _pendingUploads[recordId];
    final failures = <String>[];
    if (pending == null) return failures;
    for (final media in List<_PendingServiceMedia>.of(pending)) {
      if (!_sameReport(report, site)) {
        failures.add('${media.name}: report changed');
        continue;
      }
      try {
        await _storeMedia(targetReport, recordId, media);
        pending.remove(media);
      } catch (error) {
        failures.add('${media.name}: $error');
      }
    }
    if (pending.isEmpty) _pendingUploads.remove(recordId);
    return failures;
  }

  Future<void> _retryMedia(Map<String, dynamic> record) async {
    if (!_canEditRecord(record) || _saving || _loading) return;
    final date = _parseDate(record['service_date']);
    final targetReport = date == null ? null : _reportIdForServiceDate(date);
    if (targetReport == null) return;
    final report = _reportId;
    final site = _siteId;
    final recordId = record['id'].toString();
    setState(() => _saving = true);
    try {
      final failures = await _uploadPendingMedia(report, site, targetReport, recordId);
      if (!_sameReport(report, site)) return;
      await _loadData();
      if (!_sameReport(report, site)) return;
      if (failures.isEmpty) {
        _showMessage('Attachments uploaded.');
      } else {
        _showMessage('${failures.length} attachment(s) still pending. Retry the same attachments.', error: true);
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Attachment upload failed'),
            content: SingleChildScrollView(child: Text(failures.join('\n\n'))),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
            ],
          ),
        );
      }
    } catch (error) {
      if (_sameReport(report, site)) _showMessage('Unable to retry attachments: $error', error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _removeMedia(Map<String, dynamic> record, Map<String, dynamic> item) async {
    if (!_canEditRecord(record) || _saving) return;
    final report = _reportId;
    final site = _siteId;
    final confirmed = await _confirm('Remove attachment?', 'Permanently remove ${item['file_name']}?', 'Remove');
    if (!confirmed || !_sameReport(report, site) || !_canEditRecord(record) || _saving) return;
    setState(() => _saving = true);
    try {
      final date = _parseDate(record['service_date']);
      final targetReport = date == null ? null : _reportIdForServiceDate(date);
      if (targetReport == null) throw StateError('The reporting month is not editable.');
      final response = await _driveRequest({
        'action': 'asset-drive-delete',
        'serviceRecordId': record['id'].toString(),
        'reportId': targetReport,
        'attachmentId': item['id'].toString(),
      });
      if (response['attachmentId'] != item['id'].toString()) {
        throw StateError('Attachment removal was not confirmed. Retry removal.');
      }
      final pending = _pendingUploads[record['id'].toString()];
      pending?.removeWhere((media) => media.id == item['id'].toString());
      if (pending?.isEmpty == true) _pendingUploads.remove(record['id'].toString());
      if (_sameReport(report, site)) await _loadData();
      if (_sameReport(report, site)) _showMessage('Attachment removed.');
    } catch (error) {
      if (_sameReport(report, site)) _showMessage('Unable to remove attachment: $error', error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _emptyPanel({
    required IconData icon,
    required String title,
    Widget? action,
  }) {
    return Container(
      padding: const EdgeInsets.all(28),
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        children: [
          Icon(icon, size: 44, color: AppColors.red),
          const flutter_widgets.SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: AppColors.black,
              fontSize: 17,
              fontWeight: FontWeight.bold,
            ),
          ),
          if (action != null) ...[
            const flutter_widgets.SizedBox(height: 8),
            action,
          ],
        ],
      ),
    );
  }

  String? _display(dynamic value, {String? fallback}) {
    if (value == null || value.toString().trim().isEmpty) {
      return fallback;
    }

    return value.toString().trim();
  }
}

const _serviceMediaTypes = <String, String>{
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'png': 'image/png',
  'webp': 'image/webp',
  'mp4': 'video/mp4',
  'mov': 'video/quicktime',
  'webm': 'video/webm',
};

bool _matchesServiceMediaSignature(Uint8List bytes, String contentType) {
  bool at(int offset, List<int> signature) {
    if (bytes.length < offset + signature.length) return false;
    for (var i = 0; i < signature.length; i++) {
      if (bytes[offset + i] != signature[i]) return false;
    }
    return true;
  }

  switch (contentType) {
    case 'image/jpeg':
      return at(0, const [255, 216, 255]);
    case 'image/png':
      return at(0, const [137, 80, 78, 71, 13, 10, 26, 10]);
    case 'image/webp':
      return at(0, 'RIFF'.codeUnits) && at(8, 'WEBP'.codeUnits);
    case 'video/webm':
      return at(0, const [26, 69, 223, 163]);
    case 'video/mp4':
      return at(4, 'ftyp'.codeUnits);
    case 'video/quicktime':
      return ['ftyp', 'moov', 'mdat', 'wide', 'free'].any((type) => at(4, type.codeUnits));
    default:
      return false;
  }
}

String _newServiceAttachmentId() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
      '${hex.substring(16, 20)}-${hex.substring(20)}';
}

class _PendingServiceMedia {
  final String id;
  final String name;
  final String contentType;
  final Uint8List bytes;

  const _PendingServiceMedia({
    required this.id,
    required this.name,
    required this.contentType,
    required this.bytes,
  });

  bool get isImage => contentType.startsWith('image/');
}

Future<_PendingServiceMedia?> _pickServiceMedia() async {
  final file = await FilePicker.pickFile(
    type: FileType.custom,
    allowedExtensions: _serviceMediaTypes.keys.toList(),
  );
  if (file == null) return null;

  final ext = file.name.contains('.') ? file.name.split('.').last.toLowerCase() : '';
  final contentType = _serviceMediaTypes[ext];
  final limit = contentType?.startsWith('image/') == true
      ? 5 * 1024 * 1024
      : 20 * 1024 * 1024;
  if (contentType == null) {
    throw StateError('Select a supported photo or video.');
  }
  if (file.name.trim().isEmpty || file.name.length > 255 ||
      RegExp(r'[/\\\x00-\x1f\x7f]').hasMatch(file.name)) {
    throw StateError('Invalid file name.');
  }
  final buffer = BytesBuilder(copy: false);
  await for (final chunk in file.readAsByteStream()) {
    if (buffer.length + chunk.length > limit) {
      throw StateError('Select a photo up to 5 MB or a video up to 20 MB.');
    }
    buffer.add(chunk);
  }
  final bytes = buffer.takeBytes();
  if (bytes.isEmpty) {
    throw StateError('The selected file is empty.');
  }
  if (!_matchesServiceMediaSignature(bytes, contentType)) {
    throw StateError('File contents do not match the selected photo or video format.');
  }
  return _PendingServiceMedia(
    id: _newServiceAttachmentId(),
    name: file.name,
    contentType: contentType,
    bytes: bytes,
  );
}

class _RecordInput {
  final String assetId;
  final Map<String, dynamic> service;
  final List<_PendingServiceMedia> media;

  const _RecordInput({
    required this.assetId,
    required this.service,
    required this.media,
  });
}

class _RecordSaveResult {
  final String recordId;
  final String type;
  final List<String> mediaFailures;

  const _RecordSaveResult({
    required this.recordId,
    required this.type,
    required this.mediaFailures,
  });
}

class _RecordEditor extends StatefulWidget {
  final List<Map<String, dynamic>> assets;
  final DateTime month;
  final String initialType;
  final Map<String, dynamic>? existing;
  final String? initialAssetId;
  final bool lockAsset;
  final bool canAddMedia;
  final String Function(Map<String, dynamic>?) locationFor;
  final Widget Function(String) statusBadge;
  final Future<_RecordSaveResult> Function(_RecordInput input) onSave;

  const _RecordEditor({
    required this.assets,
    required this.month,
    required this.initialType,
    required this.existing,
    required this.initialAssetId,
    required this.lockAsset,
    required this.canAddMedia,
    required this.locationFor,
    required this.statusBadge,
    required this.onSave,
  });

  @override
  State<_RecordEditor> createState() => _RecordEditorState();
}

class _RecordEditorState extends State<_RecordEditor> {
  final _formKey = GlobalKey<FormState>();
  final _remarks = TextEditingController();
  final _runHours = TextEditingController();
  final List<_PendingServiceMedia> _pendingMedia = [];
  final _fault = TextEditingController();
  final _errorCode = TextEditingController();
  final _temporaryAction = TextEditingController();

  late String _type;
  late String _assetId;
  late DateTime _date;
  TimeOfDay? _time;
  String? _urgency;
  String? _equipmentStatus;
  bool _pickingMedia = false;
  String? _mediaSelectionError;
  bool _submitting = false;
  String? _saveError;

  Map<String, dynamic> get _asset => widget.assets.firstWhere((asset) =>
      asset['id'].toString() == _assetId);

  bool get _editing => widget.existing != null;
  bool get _breakdown => _type == 'Breakdown';

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _type = widget.initialType;
    _assetId = existing?['asset_uuid']?.toString() ??
        widget.initialAssetId ?? widget.assets.first['id'].toString();
    final now = DateTime.now();
    _date = DateTime.tryParse(existing?['service_date']?.toString() ?? '') ??
        (now.year == widget.month.year && now.month == widget.month.month
            ? DateTime(now.year, now.month, now.day)
            : DateTime(widget.month.year, widget.month.month));
    final savedTime = existing?['event_time']?.toString().split(':');
    if (savedTime != null && savedTime.length >= 2) {
      final hour = int.tryParse(savedTime[0]);
      final minute = int.tryParse(savedTime[1]);
      if (hour != null && minute != null && hour >= 0 && hour < 24 && minute >= 0 && minute < 60) {
        _time = TimeOfDay(hour: hour, minute: minute);
      }
    }
    _urgency = existing?['urgency']?.toString();
    _equipmentStatus = existing?['equipment_status']?.toString();
    _remarks.text = existing?['remarks']?.toString() ?? '';
    _runHours.text = existing?['run_hours']?.toString() ?? '';
    _fault.text = existing?['fault_description']?.toString() ?? '';
    _errorCode.text = existing?['error_code']?.toString() ?? '';
    _temporaryAction.text = existing?['temporary_action']?.toString() ?? '';
  }

  @override
  void dispose() {
    for (final controller in [_remarks, _runHours, _fault, _errorCode, _temporaryAction]) {
      controller.dispose();
    }
    super.dispose();
  }

  String? _blankToNull(String value) => value.trim().isEmpty ? null : value.trim();

  String _dateString(DateTime date) => '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  String? _timeString(TimeOfDay? time) => time == null ? null :
      '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}:00';

  String? _validateHours(String? text) {
    final value = text?.trim() ?? '';
    if (value.isEmpty) return null;
    final parsed = double.tryParse(value);
    return parsed == null || !parsed.isFinite || parsed < 0
        ? 'Enter zero or a positive number.' : null;
  }

  double? _hours(TextEditingController controller) => double.tryParse(controller.text.trim());

  Widget _heading(String title) => Padding(
    padding: const EdgeInsets.only(top: 4, bottom: 14),
    child: Text(title, style: const TextStyle(color: AppColors.red, fontSize: 11,
      fontWeight: FontWeight.bold, letterSpacing: 1.2)),
  );

  Widget _field({required String label, required TextEditingController controller,
    int lines = 1, bool number = false, String? Function(String?)? validator}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: TextFormField(
          controller: controller,
          maxLines: lines,
          keyboardType: number ? const TextInputType.numberWithOptions(decimal: true) : TextInputType.text,
          validator: validator,
          decoration: InputDecoration(labelText: label, alignLabelWithHint: lines > 1),
        ),
      );

  Widget _choice({required String label, required String? value,
    required List<String> options, required ValueChanged<String?> onChanged,
    bool requiredField = true, Key? key}) => Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: DropdownButtonFormField<String>(
        key: key,
        initialValue: value,
        isExpanded: true,
        decoration: InputDecoration(labelText: label),
        items: options.map((option) => DropdownMenuItem(value: option, child: Text(option))).toList(),
        onChanged: onChanged,
        validator: requiredField ? (value) => value == null ? 'Select an option.' : null : null,
      ),
    );

  Future<void> _pickDate() async {
    final first = DateTime(widget.month.year, widget.month.month);
    final last = DateTime(widget.month.year, widget.month.month + 1, 0);
    final picked = await showDatePicker(context: context, initialDate: _date,
      firstDate: first, lastDate: last);
    if (mounted && picked != null) setState(() => _date = picked);
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(context: context, initialTime: _time ?? TimeOfDay.now());
    if (mounted && picked != null) setState(() => _time = picked);
  }

  Future<void> _selectMedia() async {
    if (_pickingMedia || _submitting || !widget.canAddMedia) return;
    setState(() {
      _pickingMedia = true;
      _mediaSelectionError = null;
    });
    try {
      final media = await _pickServiceMedia();
      if (mounted && media != null) {
        setState(() => _pendingMedia.add(media));
      }
    } catch (error) {
      if (mounted) setState(() => _mediaSelectionError = error.toString());
    } finally {
      if (mounted) setState(() => _pickingMedia = false);
    }
  }

  Widget _buildPendingMedia() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _heading('PHOTO / VIDEO'),
        OutlinedButton.icon(
          onPressed: _pickingMedia || _submitting || !widget.canAddMedia
              ? null
              : _selectMedia,
          icon: _pickingMedia
              ? const flutter_widgets.SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.add_a_photo_outlined, size: 18),
          label: const Text('Add Photo / Video'),
        ),
        if (!widget.canAddMedia)
          const Text('Attachments unavailable. Refresh the page.',
              style: TextStyle(color: AppColors.grey, fontSize: 12)),
        if (_mediaSelectionError != null)
          Text(_mediaSelectionError!,
              style: const TextStyle(color: AppColors.red, fontSize: 12)),
        for (final media in _pendingMedia)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: media.isImage
                ? ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: Image.memory(
                      media.bytes,
                      width: 44,
                      height: 44,
                      fit: BoxFit.cover,
                      cacheWidth: 120,
                      errorBuilder: (_, __, ___) =>
                          const Icon(Icons.image_not_supported_outlined),
                    ),
                  )
                : const Icon(Icons.play_circle_outline, color: AppColors.red),
            title: Text(
              media.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: IconButton(
              tooltip: 'Remove attachment',
              onPressed: _submitting || _pickingMedia
                  ? null
                  : () => setState(() => _pendingMedia.remove(media)),
              icon: const Icon(Icons.close, size: 18),
            ),
          ),
      ],
    );
  }

  Future<void> _submit() async {
    if (_pickingMedia || _submitting || !(_formKey.currentState?.validate() ?? false)) {
      return;
    }
    if (_breakdown && _time == null) {
      setState(() => _saveError = 'Select the incident time.');
      return;
    }
    final service = <String, dynamic>{
      'record_type': _type,
      'service_date': _dateString(_date),
      'event_time': _timeString(_time),
      'run_hours': _hours(_runHours),
      'remarks': _blankToNull(_remarks.text),
      if (_breakdown) ...{
        'urgency': _urgency,
        'equipment_status': _equipmentStatus,
        'fault_description': _blankToNull(_fault.text),
        'error_code': _blankToNull(_errorCode.text),
        'temporary_action': _blankToNull(_temporaryAction.text),
      },
    };
    final input = _RecordInput(
      assetId: _assetId,
      service: service,
      media: List.unmodifiable(_pendingMedia),
    );
    setState(() {
      _submitting = true;
      _saveError = null;
    });
    try {
      final result = await widget.onSave(input);
      if (!mounted) return;
      setState(() => _submitting = false);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ModalRoute.of(context)?.isCurrent == true) {
          Navigator.pop(context, result);
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _saveError = 'Unable to save record: $error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_submitting && !_pickingMedia,
      child: AlertDialog(
        backgroundColor: AppColors.white,
        surfaceTintColor: Colors.transparent,
        title: Text(_editing ? 'Edit $_type Record' : 'Add Record',
          style: const TextStyle(fontWeight: FontWeight.bold, color: AppColors.black)),
        content: flutter_widgets.SizedBox(
          width: 520,
          child: IgnorePointer(
            ignoring: _submitting || _pickingMedia,
            child: SingleChildScrollView(
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!_editing && widget.initialAssetId == null) ...[
                      Wrap(spacing: 8, runSpacing: 6, children: [
                        for (final type in ['Service', 'Breakdown'])
                          ChoiceChip(label: Text(type), selected: _type == type,
                            onSelected: (_) => setState(() {
                              _type = type;
                            })),
                      ]),
                      const flutter_widgets.SizedBox(height: 16),
                    ],
                    _heading('ASSET INFORMATION'),
                    DropdownButtonFormField<String>(
                      initialValue: _assetId,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Asset *'),
                      items: widget.assets.map((asset) => DropdownMenuItem<String>(
                        value: asset['id'].toString(),
                        child: Text('${asset['asset_id']} - ${asset['asset_item']}', overflow: TextOverflow.ellipsis),
                      )).toList(),
                      onChanged: widget.lockAsset || widget.initialAssetId != null ? null : (value) {
                        if (value == null || value == _assetId) return;
                        setState(() => _assetId = value);
                      },
                    ),
                    const flutter_widgets.SizedBox(height: 10),
                    Text('Location: ${widget.locationFor(_asset)}',
                      style: const TextStyle(color: AppColors.grey, fontSize: 12)),
                    const flutter_widgets.SizedBox(height: 6),
                    Row(
                      children: [
                        const Text(
                          'Status',
                          style: TextStyle(color: AppColors.grey, fontSize: 12),
                        ),
                        const flutter_widgets.SizedBox(width: 8),
                        widget.statusBadge(_asset['status']?.toString() ?? 'Active'),
                      ],
                    ),
                    const flutter_widgets.SizedBox(height: 18),
                    _heading(_breakdown ? 'ISSUE DETAILS' : 'SERVICE DETAILS'),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(minimumSize: const Size(double.infinity, 48),
                        foregroundColor: AppColors.charcoal, side: const BorderSide(color: AppColors.border)),
                      icon: const Icon(Icons.calendar_month_outlined),
                      label: Text('${_breakdown ? 'Incident' : 'Service'} Date: ${_dateString(_date)}'),
                      onPressed: _pickDate,
                    ),
                    const flutter_widgets.SizedBox(height: 10),
                    Row(children: [
                      Expanded(child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48),
                          foregroundColor: AppColors.charcoal, side: const BorderSide(color: AppColors.border)),
                        icon: const Icon(Icons.schedule),
                        label: Text(_time == null ? (_breakdown ? 'Incident Time *' : 'Time (optional)') : _time!.format(context)),
                        onPressed: _pickTime,
                      )),
                      if (_time != null && !_breakdown)
                        IconButton(tooltip: 'Clear time', onPressed: () => setState(() => _time = null), icon: const Icon(Icons.close)),
                    ]),
                    const flutter_widgets.SizedBox(height: 14),
                    if (_breakdown) ...[
                      _choice(label: 'Urgency *', value: _urgency, options: const ['Emergency', 'High', 'Normal'],
                        onChanged: (value) => setState(() => _urgency = value)),
                      _choice(label: 'Equipment Status *', value: _equipmentStatus, options: const ['Stopped', 'Running'],
                        onChanged: (value) => setState(() => _equipmentStatus = value)),
                      _field(label: 'Fault / Problem Description *', controller: _fault, lines: 3,
                        validator: (value) => (value ?? '').trim().isEmpty ? 'Describe the equipment fault.' : null),
                      _field(label: 'Error Code (optional)', controller: _errorCode),
                      _heading('ACTION & REPORTING'),
                      _field(label: 'Temporary Action Taken (optional)', controller: _temporaryAction, lines: 3),
                    ],
                    _field(label: 'Run Hours (optional)', controller: _runHours, number: true, validator: _validateHours),
                    _field(label: 'Remarks (optional)', controller: _remarks, lines: 3),
                    if (_editing && widget.existing?['reported_by_name'] != null)
                      Text('Reported by: ${widget.existing!['reported_by_name']}',
                        style: const TextStyle(color: AppColors.grey, fontSize: 12)),
                    const Divider(height: 28, color: AppColors.border),
                    _buildPendingMedia(),
                    if (_saveError != null) ...[
                      const flutter_widgets.SizedBox(height: 14),
                      Text(
                        _saveError!,
                        style: const TextStyle(color: AppColors.red, fontSize: 12),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
        actionsPadding: const EdgeInsets.fromLTRB(24, 8, 24, 20),
        actions: [
          TextButton(onPressed: _pickingMedia || _submitting ? null : () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: AppColors.red, foregroundColor: AppColors.white),
            onPressed: _pickingMedia || _submitting ? null : _submit,
            icon: _submitting
                ? const flutter_widgets.SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.save_outlined, size: 18),
            label: Text(_submitting ? 'Saving...' : (_editing ? 'Save Changes' : 'Save Record')),
          ),
        ],
      ),
    );
  }
}

// Drive bytes are requested only when a thumbnail is mounted in an expanded card.
// The authenticated Edge Function verifies access before returning the file.
class _ServiceMediaThumbnail extends StatefulWidget {
  final Map<String, dynamic> attachment;
  final Future<Uint8List> Function(Map<String, dynamic> attachment) loadBytes;

  const _ServiceMediaThumbnail({super.key, required this.attachment, required this.loadBytes});

  @override
  State<_ServiceMediaThumbnail> createState() => _ServiceMediaThumbnailState();
}

class _ServiceMediaThumbnailState extends State<_ServiceMediaThumbnail> {
  late Future<Uint8List> _bytes;

  @override
  void initState() {
    super.initState();
    _bytes = widget.loadBytes(widget.attachment);
  }

  @override
  void didUpdateWidget(covariant _ServiceMediaThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.attachment['id'] != widget.attachment['id'] ||
        oldWidget.attachment['file_sha256'] != widget.attachment['file_sha256']) {
      _bytes = widget.loadBytes(widget.attachment);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List>(
      future: _bytes,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const Icon(Icons.image_not_supported_outlined);
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        return Image.memory(
          snapshot.data!,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => const Icon(Icons.image_not_supported_outlined),
        );
      },
    );
  }
}

class _ServiceDetailsReveal extends StatefulWidget {
  final bool expanded;
  final Widget Function() builder;

  const _ServiceDetailsReveal({required this.expanded, required this.builder});

  @override
  State<_ServiceDetailsReveal> createState() => _ServiceDetailsRevealState();
}

class _ServiceDetailsRevealState extends State<_ServiceDetailsReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _size;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 250),
      value: widget.expanded ? 1.0 : 0.0,
    );
    _size = _controller.drive(CurveTween(curve: Curves.easeInOutCubic));
    _controller.addStatusListener(_onStatusChanged);
  }

  void _onStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && mounted) {
      setState(() {});
    }
  }

  @override
  void didUpdateWidget(covariant _ServiceDetailsReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.expanded == oldWidget.expanded) return;
    if (widget.expanded) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.expanded && _controller.isDismissed) {
      return const flutter_widgets.SizedBox.shrink();
    }

    return ExcludeFocus(
      excluding: !widget.expanded,
      child: IgnorePointer(
        ignoring: !widget.expanded,
        child: AnimatedBuilder(
          animation: _size,
          child: widget.builder(),
          builder: (context, child) {
            return ClipRect(
              child: Align(
                alignment: Alignment.topCenter,
                heightFactor: _size.value,
                child: child,
              ),
            );
          },
        ),
      ),
    );
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_onStatusChanged);
    _controller.dispose();
    super.dispose();
  }
}
