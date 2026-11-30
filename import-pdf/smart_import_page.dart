import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderBox;
import 'package:url_launcher/url_launcher.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../property_sites_service.dart';
import 'smart_import_service.dart';
import 'smart_import_extractor.dart';
import 'smart_import_workflow.dart';
import 'smart_import_manual_recovery.dart';
import 'smart_import_transaction.dart';
import 'smart_import_journal.dart';
import '../widgets/app_common_app_bar.dart';
import '../widgets/styles.dart';

/// Local-only extraction, editable review, verified original archiving,
/// durable server drafts, atomic transactions, and import history.
class SmartImportPage extends StatefulWidget {
  const SmartImportPage({super.key, this.initialSiteId, this.initialReportMonth});

  /// Optional destination defaults when opened from a monthly report.
  /// The authenticated property list and normal server scope checks still apply.
  final String? initialSiteId;
  final DateTime? initialReportMonth;
  @override
  State<SmartImportPage> createState() => _SmartImportPageState();
}

const _categories = <String, String>{
  'monthly_reports': 'Monthly Reports', 'site_profile': 'Site Profile',
  'committee': 'Committee', 'finance': 'Finance', 'utilities': 'Utilities',
  'occupancy': 'Occupancy', 'unit_movements': 'Unit Movements', 'sub_sales': 'Sub Sales',
  'renovations': 'Renovations', 'agm_egm': 'AGM / EGM', 'maintenance': 'Maintenance',
  'complaints': 'Complaints', 'lift_incidents': 'Lift Incidents',
  'service_providers': 'Service Providers', 'licences': 'Licences', 'compliance': 'Compliance',
  'insurance': 'Insurance', 'assets': 'Assets',
};

String _display(dynamic value) => value == null || value.toString().isEmpty ? '—' : value.toString();
ImportJson _map(dynamic v) => v is Map ? SmartImportService.object(v) : {};

InputDecoration _reviewInput(String? label, {IconData? icon, String? hint}) => InputDecoration(
  labelText: label, hintText: hint, isDense: true, filled: true, fillColor: Colors.white,
  contentPadding: const EdgeInsets.symmetric(horizontal: 11, vertical: 13),
  prefixIcon: icon == null ? null : Icon(icon, size: 17),
  prefixIconConstraints: const BoxConstraints(minWidth: 34, minHeight: 34),
  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
  enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: const BorderSide(color: AppColors.border)),
  focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: const BorderSide(color: AppColors.red, width: 1.5)),
);

// Shared dimensions for every field in the review table.
// Multiline fields may grow vertically when their content wraps.
// Column width includes the outer cell padding on both sides.
const double _reviewCellHeight = 36;
const double _reviewColumnWidth = 175;
const double _reviewCellRadius = 6;
const double _reviewCellIconSize = 16;
const _reviewCellPadding = EdgeInsets.all(6);
const _reviewSingleLinePadding = EdgeInsets.symmetric(horizontal: 8);
const _reviewMultilinePadding = EdgeInsets.symmetric(horizontal: 8, vertical: 8);

TextStyle _reviewCellTextStyle(BuildContext context, bool edited) =>
    TextStyle(
      fontSize: 14,
      color: edited ? Colors.black87 : const Color(0xff737780),
    );

// Calendar dates are presented in day-month-year order; the existing typed
// validator remains the authority for valid dates and canonical ISO storage.
String? _canonicalReviewDate(String text) {
  final value = SmartImportWorkflow.normalize(const <String,dynamic>{'type':'date'}, text);
  return value is String ? value : null;
}
String _calendarDateLabel(DateTime date) =>
    '${date.day.toString().padLeft(2,'0')}-${date.month.toString().padLeft(2,'0')}-${date.year.toString().padLeft(4,'0')}';
String _reviewDateDisplay(String raw) {
  final iso = _canonicalReviewDate(raw);
  return iso == null ? raw : '${iso.substring(8,10)}-${iso.substring(5,7)}-${iso.substring(0,4)}';
}
String _fieldLabel(ImportJson f) {
  final label = (f['label'] ?? f['name'] ?? '').toString().replaceAll('_', ' ');
  return label.isEmpty ? '' : '${label[0].toUpperCase()}${label.substring(1)}';
}

// Existing values can be keyed by a registry field, its target column, or
// a nested site_information path. Never substitute a proposed value for an existing one.
dynamic _existingValue(ImportJson existing, ImportJson field) {
  final name = field['name']?.toString();
  if (existing.containsKey(name)) return existing[name];
  final column = field['targetColumn']?.toString();
  final path = field['targetPath'];
  if (path is String && path.isNotEmpty) {
    final target = _map(existing[column ?? 'site_information']);
    if (target.containsKey(path)) return target[path];
    dynamic node = target;
    for (final part in path.split('.')) { if (node is! Map) return null; node = node[part]; }
    return node;
  }
  return column == null ? null : existing[column];
}



class _SmartImportPageState extends State<SmartImportPage> {
  final _api = SmartImportService();
  // 0 = upload, 1 = full-page review/save, 2 = history.
  int _tab = 0;
  bool _saveStep = false;
  String? _reviewCategory;
  // Pending records are the working draft; processed records are history.
  // This filter never modifies staging, selected IDs or saved corrections.
  bool _viewProcessedRecords = false;
  // Optional-column expansion is independent of filters and pagination.
  final Set<String> _expandedReviewCategories = <String>{};
  String _reviewSearch = '';
  int _reviewPage = 0;
  static const _rowsPerPage = 20;
  final _tableScroll = ScrollController();
  final _reviewSearchController = TextEditingController();
  final _workspaceScroll = ScrollController();
  final _draftTexts = <String, Map<String, String>>{};
  Map<String, String> _reviewDeferralReasons = {};
  final _draftRevisions = <String, dynamic>{};
  final _workspaceSelected = <String>{};
  String? _uploadSite;
  int? _uploadMonth, _uploadYear;
  bool get _openedFromReport => widget.initialSiteId != null || widget.initialReportMonth != null;
  bool get _reportUploadDestinationReady => !_openedFromReport ||
      (!_loadingDestinationSites && _destinationSitesError == null &&
       _uploadSite != null && _destinationSites.any((site) => site['id'].toString() == _uploadSite) &&
       _uploadMonth != null && _uploadMonth! >= 1 && _uploadMonth! <= 12 &&
       _uploadYear != null && _uploadYear! >= 1900 && _uploadYear! <= 9999);
  static const _monthField = '__workspace_target_month';
  bool _localReview = false;
  List<ImportJson> _destinationSites = [];
  String? _destinationKey, _destinationSite, _destinationCategory, _destinationSitesError;
  int? _destinationMonth, _destinationYear;
  final Set<String> _extraMonths = {};
  bool _loadingDestinationSites = false;
  bool _changingDestination = false;
  // A job with transaction history keeps its original destination forever.
  // Changing its selectors creates a new, uncommitted review instead.
  ImportJson? _destinationDraftOrigin;
  final _destinationDraftRevisions = <String, dynamic>{};
  int _destinationControlEpoch = 0;
  int _destinationLoadGeneration = 0;
  int _reportMonthsGeneration = 0;
  String? _reportMonthsSite, _reportMonthsActor, _reportMonthsError;
  bool _loadingReportMonths = false;
  List<String> _availableReportMonths = const [];
  static const _fullMonths = ['January','February','March','April','May','June',
    'July','August','September','October','November','December'];

  bool get _reportMonthsReady => !_loadingReportMonths && _reportMonthsError == null &&
      _destinationSite != null && _reportMonthsSite == _destinationSite &&
      _reportMonthsActor == _api.actorId;

  String _fullMonthLabel(String value) {
    final date = DateTime.tryParse(value);
    return date == null ? value : '${_fullMonths[date.month - 1]} ${date.year}';
  }

  // Same authenticated table and property filter as Monthly Reports. Never
  // manufacture report months or create reports during import.
  Future<void> _loadAvailableReportMonths() async {
    final generation = ++_reportMonthsGeneration;
    final actor = _api.actorId;
    final site = _destinationSite;
    _update(() {
      _reportMonthsSite = site;
      _reportMonthsActor = actor;
      _availableReportMonths = const [];
      _reportMonthsError = null;
      _loadingReportMonths = site != null;
    });
    if (site == null || actor == null) {
      _update(() => _loadingReportMonths = false);
      return;
    }
    bool current() => mounted && generation == _reportMonthsGeneration &&
        _sameSession(actor) && _destinationSite == site;
    try {
      final found = <String>{};
      const pageSize = 500;
      for (var offset = 0; ; offset += pageSize) {
        final rows = await Supabase.instance.client.from('monthly_reports')
            .select('report_month').eq('site_id', site)
            .order('report_month', ascending: false)
            .range(offset, offset + pageSize - 1)
            .timeout(const Duration(seconds: 30));
        if (!current()) return;
        for (final row in rows) {
          final month = _strictMonth(row['report_month']?.toString() ?? '');
          if (month != null) found.add(month);
        }
        if (rows.length < pageSize) break;
      }
      if (!current()) return;
      final months = found.toList()..sort((a,b) => b.compareTo(a));
      _update(() => _availableReportMonths = months);
    } catch (_) {
      if (current()) _update(() => _reportMonthsError = 'Could not load reporting months.');
    } finally {
      if (current()) _update(() => _loadingReportMonths = false);
    }
  }

  String? get _primaryMonthKey => _destinationYear == null || _destinationMonth == null || _destinationYear! < 1900 || _destinationYear! > 9999
      ? null : SmartImportService.month(DateTime(_destinationYear!, _destinationMonth!, 1));
  // Keep the original job's scope immutable when the backend requires it.
  // This is distinct from whether the review's dropdowns may be used.
  bool get _hasImportHistory => !_localReview && (
      _workspaceRecords.any((r) => r['apply_status'] != 'not_applied') ||
      SmartImportService.rows(_snapshot?['history'] ?? [])
          .any((h) => h['event_kind'] == 'import_batch'));
  bool get _scopeLocked => !_localReview && (
      ['cancelled','importing'].contains(_job['processing_status']) ||
      _job['storage_status'] == 'storing' || _hasImportHistory);
  bool get _scopeEditing => !_scopeLocked;

  bool _canCopyDestinationRecord(ImportJson row, List<ImportJson> sections) {
    final section = _find(sections, row['section_id'].toString());
    return section != null && !['processing','excluded'].contains(section['status']) &&
        (row['apply_status'] == 'rolled_back' ||
          (row['apply_status'] == 'not_applied' &&
            !['approved','skipped'].contains(row['review_decision'])));
  }

  bool get _canForkDestination => !_localReview &&
      (_hasImportHistory || SmartImportTransaction.storageReady(_job)) &&
      !['cancelled','importing'].contains(_job['processing_status']) &&
      _job['storage_status'] != 'storing' &&
      SmartImportTransaction.scopeReady(_job) &&
      _job['registry_version'] == _registry?['version'] &&
      _job['registry_hash'] == _registry?['sha256'] &&
      _workspaceRecords.any((row) => _canCopyDestinationRecord(
          row, SmartImportService.rows(_snapshot?['sections'] ?? [])));

  bool get _destinationControlsEnabled => (_scopeEditing || _canForkDestination) &&
      !_busy && !_transactionLocked && _pendingStart == null;
  bool get _filingDestinationChanged => !_localReview && SmartImportTransaction.scopeReady(_job) &&
      (_destinationSite != _job['site_id'] || _primaryMonthKey != _job['primary_report_month'] ||
       _destinationCategory != _job['document_category']);
  void _markDestinationChanged() {
    _changingDestination = !_localReview && _filingDestinationChanged;
    _saveStep = false;
    _resetSelection();
  }
  void _changeDestinationSite(String? site) {
    if (site == null || site == _destinationSite) return;
    unawaited(_changeReviewDestination(site: site));
  }

  // Validate the source against a fresh authenticated snapshot. We copy only
  // source evidence and editable/reversed rows, not target IDs, approvals,
  // transaction history, or the old Google Drive storage proof.
  Future<void> _forkDestinationWork(String actor) async {
    if (!_canForkDestination) {
      throw const SmartImportException('No pending or reversed records can be copied.');
    }
    final origin = Map<String,dynamic>.from(_job);
    final snapshot = await _api.get(origin['id'].toString());
    if (!mounted || !_sameSession(actor)) return;
    final latest = _map(snapshot['job']);
    if (!SmartImportWorkflow.sameSourceScope(origin, latest) ||
        origin['revision'] != latest['revision'] ||
        latest['storage_status'] == 'storing' ||
        ['cancelled','importing'].contains(latest['processing_status'])) {
      throw const SmartImportException('Import history changed. Reopen the review before changing destination.');
    }
    _checkDraftRevisions(snapshot);
    final sections = SmartImportService.rows(snapshot['sections']);
    final rows = SmartImportService.rows(snapshot['records']);
    final oldRows = {for (final row in _workspaceRecords) row['id']:row};
    final allowedTypes = _map(_registry?['document'])['commitRecordTypes'];
    if (allowedTypes is! List) {
      throw const SmartImportException('Mapping registry unavailable. Refresh the review.');
    }
    final eligible = rows.where((row) => _canCopyDestinationRecord(row, sections)).toList();
    if (eligible.isEmpty || eligible.length > 1000 || sections.length > 100) {
      throw const SmartImportException('No eligible records or review limit exceeded.');
    }
    final copies = <ImportJson>[];
    final edits = <String, Map<String,String>>{};
    final keys = <String>{};
    final revisions = <String,dynamic>{};
    for (final section in sections) {
      final records = <ImportJson>[];
      for (final row in eligible.where((r) => r['section_id'] == section['id'])) {
        final key = row['source_record_key'];
        final id = row['id'];
        if (key is! String || key.isEmpty || !keys.add(key) ||
            !SmartImportTransaction.uuid(id) || oldRows[id]?['revision'] != row['revision'] ||
            oldRows[id]?['apply_status'] != row['apply_status'] ||
            !allowedTypes.contains(row['record_type']) || _fields(row).isEmpty) {
          throw const SmartImportException('Source records changed. Reopen the saved import.');
        }
        revisions[id.toString()] = row['revision'];
        final proposed = _map(row['proposed_values']);
        final reviewed = _map(row['reviewed_values']);
        final evidence = Map<String,dynamic>.from(_map(row['source_evidence']));
        final extractionIssues = _map(evidence.remove('extraction_issues'));
        // Preserve original proposed values separately from user corrections.
        // A previously cleared optional value is copied as an explicit edit.
        final correction = <String,String>{};
        for (final field in _fields(row)) {
          final name = field['name'].toString();
          if (row['reviewed_values'] is Map &&
              !_sameReviewedValue(field, proposed[name], reviewed[name])) {
            correction[name] = reviewed[name]?.toString() ?? '';
          }
        }
        correction.addAll(_draftTexts[id.toString()] ?? const <String,String>{});
        if (correction.isNotEmpty) edits[key] = correction;
        // A standalone undated water bill follows the new primary month.
        // Explicit historical dates and per-row month edits stay intact.
        final month = _inheritsWaterBillMonth(row) ? null : row['target_report_month'];
        records.add(<String,dynamic>{
          'record_type': row['record_type'],
          'source_record_key': key,
          'target_scope': row['target_scope'],
          if (month != null) 'target_report_month': month,
          'source_values': _map(row['source_values']),
          'proposed_values': proposed,
          'field_provenance': _map(row['field_provenance']),
          'source_evidence': evidence,
          'field_issues': extractionIssues,
        });
      }
      if (records.isNotEmpty) copies.add(<String,dynamic>{
        'section_key': section['section_key'], 'section_name': section['section_name'],
        'page_numbers': section['page_numbers'] ?? const [],
        'layout_signature': section['layout_signature'],
        'processing_method': section['processing_method'] ?? 'programmed',
        'diagnostics': <String,dynamic>{..._map(section['diagnostics']),
          'copied_from_import_job': origin['id']},
        'records': records,
      });
    }
    if (keys.length != eligible.length || copies.isEmpty) {
      throw const SmartImportException('Could not verify the records for the new draft.');
    }
    final bytes = _cachedOriginal(origin, actor);
    _update(() {
      _destinationDraftOrigin = latest;
      _destinationDraftRevisions..clear()..addAll(revisions);
      _fileName = origin['file_name'] as String;
      _fileSize = origin['file_size_bytes'] as int;
      _mimeType = origin['mime_type'] as String;
      _fileBytes = bytes;
      _recordType = null;
      _scanResult = <String,dynamic>{
        'sha256': origin['file_sha256'], 'size_bytes': _fileSize, 'mime_type': _mimeType,
        'registry_version': origin['registry_version'], 'registry_sha256': origin['registry_hash'],
        'detected_property': origin['detected_property'], 'detected_month': origin['detected_month'],
        'sections': copies, 'record_count': keys.length,
      };
      _localReview = true;
      _snapshot = null;
      _clearWorkspace();
      _draftTexts.addAll(edits);
      _selectedCandidates..clear()..addAll(keys);
      _stagedOriginalBytes = null;
      _stagedOriginalJobId = null;
      _stagedOriginalActor = null;
      _destinationKey = 'scan:${origin['file_sha256']}';
      _extraMonths.clear();
      _changingDestination = false;
      _resetSelection();
    });
  }

  Future<void> _verifyDestinationDraftOrigin(String actor) async {
    final origin = _destinationDraftOrigin;
    if (origin == null) return;
    final latest = await _api.get(origin['id'].toString());
    if (!mounted || !_sameSession(actor)) return;
    final job = _map(latest['job']);
    final rows = SmartImportService.rows(latest['records']);
    final sections = SmartImportService.rows(latest['sections']);
    if (!SmartImportWorkflow.sameSourceScope(origin, job) ||
        origin['revision'] != job['revision'] ||
        job['storage_status'] == 'storing' ||
        ['cancelled','importing'].contains(job['processing_status']) ||
        _destinationDraftRevisions.entries.any((entry) {
          final row = _find(rows, entry.key);
          return row == null || row['revision'] != entry.value ||
              !_canCopyDestinationRecord(row, sections);
        })) {
      throw const SmartImportException('Original import changed. Reopen it to start a new review.');
    }
  }

  Future<void> _changeReviewDestination({String? site, int? month, int? year, String? category}) async {
    if (!_destinationControlsEnabled ||
        (site == null && month == null && year == null && category == null) ||
        ((site == null || site == _destinationSite) &&
         (month == null || month == _destinationMonth) &&
         (year == null || year == _destinationYear) &&
         (category == null || category == _destinationCategory))) return;
    void apply() {
      _update(() {
        if (site != null) { _destinationSite = site; _extraMonths.clear(); }
        if (month != null) {
          _destinationMonth = month;
          if (_destinationYear != null && !_availableReportMonths.contains(_primaryMonthKey)) _destinationYear = null;
        }
        if (year != null) {
          _destinationYear = year;
          if (!_availableReportMonths.contains(_primaryMonthKey)) _destinationMonth = null;
        }
        if (category != null) _destinationCategory = category;
        _extraMonths.remove(_primaryMonthKey);
        _markDestinationChanged();
      });
    }
    // Preserve the trusted original archive reference across a filing change.
    // Even an archived, uncommitted draft branches instead of discarding it.
    if (_scopeLocked || (!_localReview && SmartImportTransaction.storageReady(_job))) {
      await _run(() async {
        final actor = _api.actorId;
        if (actor == null) throw const SmartImportException('Please sign in again.');
        await _forkDestinationWork(actor);
        if (!mounted || !_sameSession(actor) || !_localReview) return;
        apply();
        if (site != null) await _loadAvailableReportMonths();
      }, label: 'Preparing new draft…');
      // A failed asynchronous selection must restore the FormField value.
      _update(() => _destinationControlEpoch++);
    } else {
      apply();
      if (site != null) await _loadAvailableReportMonths();
    }
  }
  void _initializeDestination({bool force = false}) {
    final source = _localReview ? (_scanResult ?? <String, dynamic>{}) : _job;
    final key = _localReview ? 'scan:${source['sha256']}' : 'job:${source['id']}';
    if (!force && key == _destinationKey) return;
    _destinationKey = key;
    _destinationSite = source['site_id']?.toString();
    final date = DateTime.tryParse((source['primary_report_month'] ?? source['detected_month'])?.toString() ?? '');
    _destinationMonth = date?.month;
    _destinationYear = date?.year;
    final category = source['document_category']?.toString();
    // Default a standalone utility bill to Utilities. Do not change a saved
    // job's destination or the default for monthly-report CSV imports.
    _destinationCategory = _categories.containsKey(category) ? category :
        (_localReview && _standaloneUtilityPrefix(_localRecords) != null
            ? 'utilities' : 'monthly_reports');
    _extraMonths.clear();
    final approved = source['approved_months'];
    if (approved is List) {
      _extraMonths.addAll(approved.map((m) => m.toString()).where((m) =>
          RegExp(r'^\d{4}-(0[1-9]|1[0-2])-01$').hasMatch(m) && m != _primaryMonthKey));
    }
    _changingDestination = false;
    _matchDetectedProperty();
  }

  void _matchDetectedProperty() {
    if (_destinationSite != null || _destinationSites.isEmpty) return;
    if (_localReview && _openedFromReport) return;
    final source = _localReview ? (_scanResult ?? <String, dynamic>{}) : _job;
    final detected = source['detected_property']?.toString().trim().toLowerCase();
    if (detected == null || detected.isEmpty) return;
    final matches = _destinationSites.where((site) =>
        site['site_name']?.toString().trim().toLowerCase() == detected).toList();
    if (matches.length == 1) _destinationSite = matches.single['id'].toString();
  }

  Future<void> _loadDestinationSites() async {
    final generation = ++_destinationLoadGeneration;
    final actor = _api.actorId;
    _update(() { _loadingDestinationSites = true; _destinationSitesError = null; _destinationSites = []; });
    try {
      final sites = (await PropertySitesService.listSitesAuthenticated().timeout(const Duration(seconds: 30))).sites;
      if (!mounted || generation != _destinationLoadGeneration || _api.actorId != actor) return;
      final unique = <String, ImportJson>{};
      for (final site in sites) {
        final id = site['id']?.toString();
        if (id != null && id.isNotEmpty) unique[id] = Map<String, dynamic>.from(site);
      }
      final sorted = unique.values.toList()..sort((a, b) =>
          (a['site_name']?.toString() ?? '').toLowerCase().compareTo((b['site_name']?.toString() ?? '').toLowerCase()));
      _update(() {
        _destinationSites = sorted;
        for (final site in sorted) _siteNames[site['id'].toString()] = site['site_name'].toString();
        if (_scopeEditing && !_scopeLocked && !sorted.any((s) => s['id'].toString() == _destinationSite)) _destinationSite = null;
        _matchDetectedProperty();
        if (sorted.isEmpty) _destinationSitesError = 'No assigned properties available. Check your property access.';
      });
    } catch (_) {
      if (mounted && generation == _destinationLoadGeneration) _update(() =>
          _destinationSitesError = 'Could not load properties. Retry the property list.');
    } finally {
      if (mounted && generation == _destinationLoadGeneration) _update(() => _loadingDestinationSites = false);
    }
  }

  void _changePrimaryMonth({int? month, int? year}) =>
      unawaited(_changeReviewDestination(month: month, year: year));

  List<String> get _selectedOutsideScope {
    if (_primaryMonthKey == null) return const [];
    final approved = <String>{_primaryMonthKey!, ..._extraMonths};
    final missing = <String>{};
    for (final r in _workspaceRecords.where((r) => _workspaceSelection.contains(_recordKey(r)) || _draftTexts.containsKey(_recordKey(r)))) {
      final month = _strictMonth(r['target_report_month']?.toString() ?? '');
      final target = _targetMonth(r);
      if (month != null && !approved.contains(month)) missing.add(month);
      if (target != null && !approved.contains(target)) missing.add(target);
    }
    return missing.toList()..sort();
  }

  Set<String> get _availableDraftMonths {
    if (_scopeLocked || !_reportMonthsReady) return <String>{};
    final months = <String>{};
    for (final row in _workspaceRecords.where(_editableRecord)) {
      final original = _strictMonth(row['target_report_month']?.toString() ?? '');
      final target = _targetMonth(row);
      for (final value in [original, target]) {
        if (value != null && _availableReportMonths.contains(value)) months.add(value);
      }
    }
    return months;
  }

  ImportJson _destinationSelection() {
    final primary = _primaryMonthKey;
    if (_destinationSite == null || !_destinationSites.any((s) => s['id'].toString() == _destinationSite) ||
        primary == null || !_categories.containsKey(_destinationCategory)) {
      throw const SmartImportException('Choose a property, month, year and category.');
    }
    _checkAvailablePrimaryMonth();
    // Keep selected/corrected months and available months for the remaining
    // draft rows in the explicitly confirmed scope. Never create reports.
    final monthsSet = <String>{primary, ..._extraMonths, ..._selectedOutsideScope, ..._availableDraftMonths};
    final months = monthsSet.toList()..sort();
    if (months.length > 36) throw const SmartImportException('Select records for no more than 36 reporting months.');
    return {'site': _destinationSite!, 'category': _destinationCategory!,
      'primary': DateTime.parse(primary), 'months': months.map(DateTime.parse).toList()};
  }

  void _checkAvailablePrimaryMonth() {
    if (!_reportMonthsReady) {
      throw const SmartImportException('Select a property and load its reporting months first.');
    }
    if (!_availableReportMonths.contains(_primaryMonthKey)) {
      throw const SmartImportException('Select an available monthly report.');
    }
  }

  final _dropKey = GlobalKey();
  JSFunction? _dragOverListener, _dropListener;
  bool _dropAvailable = false;
  bool _dragHover = false;
  final _siteNames = <String, String>{};
  final _historyController = TextEditingController();
  Uint8List? _stagedOriginalBytes;
  String? _stagedOriginalJobId, _stagedOriginalActor;
  String? _archiveFallbackKey;
  String _archiveScopeKey(ImportJson job) => '${_api.actorId}:${job['id']}:${job['scope_revision']}';


  void _update(VoidCallback action) {
    if (!mounted) return;
    setState(action);
  }

  bool get _canChoose => !_busy && _pendingStart == null &&
      SmartImportExtractor.supported;

  bool _inDropZone(_ImportDragEvent event) {
    if (!mounted || _tab != 0 ||
        ModalRoute.of(context)?.isCurrent != true) return false;
    final render = _dropKey.currentContext?.findRenderObject();
    if (render is! RenderBox || !render.attached || !render.hasSize) return false;
    final rect = render.localToGlobal(Offset.zero) & render.size;
    return rect.contains(Offset(event.clientX, event.clientY));
  }

  void _attachDrop() {
    if (!SmartImportExtractor.supported) return;
    try {
      _dragOverListener = ((_ImportDragEvent event) {
        final over = _inDropZone(event);
        if (over) event.preventDefault();
        final highlight = over && _canChoose;
        if (_dragHover != highlight && mounted) _update(() => _dragHover = highlight);
      }).toJS;
      _dropListener = ((_ImportDragEvent event) {
        if (!_inDropZone(event)) return;
        event.preventDefault();
        if (_dragHover && mounted) _update(() => _dragHover = false);
        if (!_canChoose) return;
        final files = event.dataTransfer?.files;
        if (files == null || files.length != 1) {
          _update(() => _error = 'Select one PDF, CSV, Excel (.xlsx) or image at a time.');
          return;
        }
        final file = files.item(0);
        if (file != null) _acceptDrop(file);
      }).toJS;
      _importDocument.addEventListener('dragover'.toJS, _dragOverListener!);
      _importDocument.addEventListener('drop'.toJS, _dropListener!);
      _dropAvailable = true;
    } catch (_) {
      // Browser file picker remains available if drag/drop cannot initialize.
      _detachDrop();
    }
  }

  void _detachDrop() {
    try {
      if (_dragOverListener != null) _importDocument.removeEventListener('dragover'.toJS, _dragOverListener!);
      if (_dropListener != null) _importDocument.removeEventListener('drop'.toJS, _dropListener!);
    } catch (_) { /* No browser document available. */ }
    _dragOverListener = null;
    _dropListener = null;
    _dropAvailable = false;
  }

  Future<void> _acceptDrop(_ImportBrowserFile file) => _run(() async {
    if (file.size < 1 || file.size > 10 * 1024 * 1024) {
      throw const SmartImportException('File must be between 1 byte and 10 MB.');
    }
    final bytes = (await file.arrayBuffer().toDart).toDart.asUint8List();
    if (!mounted || bytes.length != file.size) {
      if (!mounted) return;
      throw const SmartImportException('File changed. Select it again.');
    }
    await _acceptFile(XFile.fromData(bytes, name: file.name, length: bytes.length));
  });

  @override
  void dispose() {
    _detachDrop();
    _historyController.dispose();
    _tableScroll.dispose();
    _reviewSearchController.dispose();
    _workspaceScroll.dispose();
    super.dispose();
  }
  bool _busy = false;
  final Set<String> _selectedImport = {};
  ImportJson? _pendingTransaction;
  bool _journalUnavailable = false;
  String? _journalActor;
  String? _success;
  String _historySearch = '';
  bool get _transactionLocked => _pendingTransaction != null || _journalUnavailable;
  List<ImportJson> get _readyRecords => _snapshot == null || _registry == null ? [] : SmartImportTransaction.eligible(_snapshot!, _registry!);
  Set<String> get _readyIds => _readyRecords.map((r) => r['id'].toString()).toSet();
  Set<String> get _activeSelection => _selectedImport.intersection(_readyIds);

  void _readJournal() {
    final actor = _api.actorId;
    _journalActor = actor;
    _pendingTransaction = null;
    _journalUnavailable = !SmartImportJournal.supported || actor == null;
    if (_journalUnavailable) return;
    try {
      final raw = SmartImportJournal.read(actor!);
      if (raw != null) _pendingTransaction = SmartImportTransaction.parse(jsonDecode(raw));
    } catch (_) { _journalUnavailable = true; }
  }
  void _resetSelection() => _selectedImport.clear();
  bool _sameSession(String actor) => _api.actorId == actor;
  void _message(String message) { if(mounted) _update(() => _success=message); }

  String? _error;
  String? _fileName;
  int? _fileSize;
  Uint8List? _fileBytes;
  static const _excelMime = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
  bool _isSpreadsheet(dynamic mime) => mime == 'text/csv' || mime == _excelMime;
  String? _mimeType;
  String? _recordType;
  ImportJson? _scanResult;
  final Set<String> _selectedCandidates = {};
  // A start may succeed on the server even if the response is lost. Retain
  // the same immutable request and UUID until the outcome is resolved.
  ImportJson? _pendingStart;
  String? _workLabel;
  List<ImportJson> get _localSections => _scanResult == null ? [] :
      SmartImportService.rows(_scanResult!['sections']);
  List<ImportJson> get _localRecords => _localSections.expand((s) =>
      SmartImportService.rows(s['records'])).toList();
  ImportJson get _modules => _map(_map(_registry?['document'])['modules']);
  ImportJson? _registry;
  ImportJson? _snapshot;
  List<ImportJson> _jobs = [];
  bool _moreJobs = false;
  int _jobOffset = 0;
  ImportJson get _job => _map(_snapshot?['job']);

  @override
  void initState() {
    super.initState();
    final site = widget.initialSiteId?.trim();
    _uploadSite = site == null || site.isEmpty ? null : site;
    final month = widget.initialReportMonth;
    _uploadMonth = month?.month;
    _uploadYear = month?.year;
    _attachDrop();
    _readJournal();
    _reload();
    _loadDestinationSites();
  }

  Future<void> _run(Future<void> Function() work, {String? label}) async {
    if (!mounted || _busy) return;
    _update(() { _busy = true; _error = null; _success = null; _workLabel = label; });
    try { await work(); }
    on SmartImportException catch (e) { if (mounted) _update(() => _error = e.message); }
    on TimeoutException { if (mounted) _update(() => _error = 'Request timed out. Retry from the saved review.'); }
    catch (e) { if (mounted) _update(() => _error = 'Request failed. Please refresh. (${e.runtimeType})'); }
    finally {
      if (mounted) {
        _update(() { _busy = false; _workLabel = null; });
        if (_error != null && _workspaceScroll.hasClients) {
          _workspaceScroll.jumpTo(0);
        }
      }
    }
  }

  Future<void> _reload() => _run(() async {
    if (_draftTexts.isNotEmpty || _pendingStart != null || _destinationDraftOrigin != null) {
      throw const SmartImportException('Save or discard your unsaved review changes before refreshing.');
    }
    final actor = _api.actorId;
    if (actor == null) throw const SmartImportException('Please sign in again.');
    final registry = await _api.registry();
    final jobs = await _api.jobs();
    final snapshot = _snapshot == null ? null : await _api.get(_job['id'].toString());
    if (mounted && _sameSession(actor)) _update(() {
      if (_registry != null && _registry?['sha256'] != registry['sha256'] && _pendingStart == null) {
        _invalidateScan(); _recordType = null;
      }
      _registry = registry; _jobs = jobs; _snapshot = snapshot;
      if (!_localReview && snapshot != null && SmartImportTransaction.scopeReady(_job)) _initializeDestination(force:true);
      _readJournal(); _resetSelection();
      _saveStep = false;
      if (!_localReview && snapshot != null) _workspaceSelected.retainAll(
        SmartImportService.rows(snapshot['records']).where(_editableRecord).map(_recordKey));
      _jobOffset = jobs.length;
      _moreJobs = jobs.length == 100;
    });
    if (mounted && _sameSession(actor) && _tab == 1) await _loadAvailableReportMonths();
  });

  Future<void> _loadMore() => _run(() async {
    final actor = _api.actorId;
    if (actor == null) throw const SmartImportException('Please sign in again.');
    final offset = _jobOffset;
    final next = await _api.jobs(offset: offset);
    if (!mounted || !_sameSession(actor)) return;
    final seen = _jobs.map((r) => r['id']).toSet();
    _update(() {
      _jobs = [..._jobs, ...next.where((r) => seen.add(r['id']))];
      _jobOffset = offset + next.length;
      _moreJobs = next.length == 100 && _jobOffset <= 10000;
    });
  });

  Future<void> _choose() => _run(() async {
    final file = await openFile(acceptedTypeGroups: [const XTypeGroup(
      label: 'PDF, CSV, Excel and images', extensions: ['pdf', 'csv', 'xlsx', 'png', 'jpg', 'jpeg', 'webp'])]);
    if (file == null || !mounted) return;
    await _acceptFile(file);
  });

  Future<void> _acceptFile(XFile file) async {
    if (file.name.trim().isEmpty || file.name.length > 255) {
      throw const SmartImportException('Use a file name between 1 and 255 characters.');
    }
    final length = await file.length();
    if (length < 1 || length > 10 * 1024 * 1024) {
      throw const SmartImportException('File must be between 1 byte and 10 MB.');
    }
    final bytes = await file.readAsBytes();
    if (bytes.length != length) throw const SmartImportException('File changed. Select again.');
    bool match(int offset, List<int> signature) {
      if (bytes.length < offset + signature.length) return false;
      for (var i = 0; i < signature.length; i++) { if (bytes[offset + i] != signature[i]) return false; }
      return true;
    }
    final ext = file.name.split('.').last.toLowerCase();
    if (ext == 'xls' || ext == 'xlsm') throw const SmartImportException('Save as Excel Workbook (.xlsx) and retry.');
    bool csvText = false;
    if (ext == 'csv') {
      try {
        final text = utf8.decode(bytes, allowMalformed: false);
        csvText = text.trim().isNotEmpty && !text.codeUnits.any((c) => c < 32 && c != 9 && c != 10 && c != 13 || c == 127);
      } on FormatException { throw const SmartImportException('CSV must be UTF-8. Save as CSV UTF-8 and retry.'); }
    }
    final valid = (ext == 'csv' && csvText) || (ext == 'xlsx' && match(0, [80, 75, 3, 4])) || (ext == 'pdf' && match(0, [37, 80, 68, 70, 45])) ||
        (ext == 'png' && match(0, [137, 80, 78, 71, 13, 10, 26, 10])) ||
        (['jpg', 'jpeg'].contains(ext) && match(0, [255, 216, 255])) ||
        (ext == 'webp' && match(0, [82, 73, 70, 70]) && match(8, [87, 69, 66, 80]));
    if (!valid) throw const SmartImportException('File contents do not match the selected extension.');
    final mime = ext == 'csv' ? 'text/csv' : ext == 'xlsx' ? 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' : ext == 'pdf' ? 'application/pdf' : ext == 'png' ? 'image/png' :
        ext == 'webp' ? 'image/webp' : 'image/jpeg';
    if (mounted) _update(() {
      _dragHover = false; _fileName = file.name; _fileSize = length; _fileBytes = bytes;
      _mimeType = mime; _invalidateScan(); _clearWorkspace();
      _destinationKey = null;
      _recordType = null;
      _stagedOriginalBytes = null; _stagedOriginalJobId = null; _stagedOriginalActor = null;
    });
  }

  void _invalidateScan() {
    _scanResult = null;
    _selectedCandidates.clear();
    _destinationDraftOrigin = null;
    _destinationDraftRevisions.clear();
  }

  Future<void> _scanDocument() async {
    bool scanned = false;
    await _run(() async {
    final bytes = _fileBytes;
    final registry = _registry;
    if (bytes == null || registry == null || _pendingStart != null) return;
    if (!_reportUploadDestinationReady) {
      throw const SmartImportException('Choose an authorised property and reporting month before scanning.');
    }
    if (_draftTexts.isNotEmpty) throw const SmartImportException('Reset unsaved edits before scanning again.');
    _update(() { _invalidateScan(); _clearWorkspace(); });
    final result = await SmartImportExtractor.scan(bytes: bytes,
      fileName: _fileName!, mimeType: _mimeType!, registry: registry,
      mode: 'auto', recordType: _recordType);
    if (!mounted) return;
    if (result['size_bytes'] != bytes.length || result['mime_type'] != _mimeType ||
        result['registry_version'] != registry['version'] ||
        result['registry_sha256'] != registry['sha256'] ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(result['sha256']?.toString() ?? '')) {
      throw const SmartImportException('Scan result failed source or registry verification.');
    }
    // Reject inconsistent parser results before allowing a staging request.
    final sections = SmartImportService.rows(result['sections']);
    final ids = <String>{};
    final allowed = (_map(registry['document'])['commitRecordTypes'] as List?) ?? [];
    for (final section in sections) {
      for (final record in SmartImportService.rows(section['records'])) {
        if (!allowed.contains(record['record_type']) ||
            !ids.add(record['source_record_key'].toString()) ||
            _map(record['source_values']).isEmpty) {
          throw const SmartImportException('Invalid or duplicate source candidate.');
        }
      }
    }
    if (ids.length != result['record_count'] || ids.length > 1000 || sections.length > 100) {
      throw const SmartImportException('Scan result exceeds staging limits or has inconsistent counts.');
    }
    _update(() {
      _scanResult = result;
      _localReview = true;
      _initializeDestination(force: true);
      final authorisedUploadSite = _uploadSite != null &&
          _destinationSites.any((site) => site['id'].toString() == _uploadSite);
      if (authorisedUploadSite || _openedFromReport) {
        _destinationSite = authorisedUploadSite ? _uploadSite : null;
      }
      if (_uploadMonth != null) _destinationMonth = _uploadMonth;
      if (_uploadYear != null) _destinationYear = _uploadYear;
      // A fresh scan selects every detected candidate, regardless of category,
      // confidence or historical month. This is selection only, not approval.
      _selectedCandidates..clear()..addAll(ids);
    });
    scanned = true;
    }, label: _mimeType == _excelMime ? 'Reading Excel…' : _mimeType == 'text/csv' ? 'Reading CSV…' : 'Scanning document…');
    if (scanned && mounted) await _showReview(local: true);
  }

  Future<void> _recoverUnrecognized() => _run(() async {
    final scan = _scanResult, registry = _registry;
    if (scan == null || registry == null || _pendingStart != null || _localRecords.isNotEmpty) return;
    if (scan['registry_sha256'] != registry['sha256'] || scan['registry_version'] != registry['version']) {
      throw const SmartImportException('Registry changed. Scan the original again.');
    }
    final section = await showDialog<ImportJson>(context: context, builder: (_) => SmartImportManualRecoveryDialog(
      registry: registry, preview: SmartImportService.rows(scan['preview']), initialType: _recordType));
    if (!mounted || section == null) return;
    final record = SmartImportService.rows(section['records']).single;
    if (_map(record['source_values']).isEmpty || _map(record['proposed_values']).isEmpty) {
      throw const SmartImportException('An actual printed source value is required.');
    }
    _update(() {
      _scanResult = {...scan, 'sections': [section], 'record_count': 1};
      _selectedCandidates.add(record['source_record_key'].toString());
    });
  });

  List<ImportJson> _draftSections() {
    // Checkboxes control commit selection only, never draft retention.
    final selected = <ImportJson>[for (final section in _localSections)
      if (SmartImportService.rows(section['records']).isNotEmpty)
        {...section, 'records': SmartImportService.rows(section['records'])}];
    // Preserve compact diagnostics without persisting extracted preview text.
    final scan = _scanResult;
    if (selected.isNotEmpty && scan != null && scan['pdf_image_coverage'] is List) {
      selected[0] = {...selected[0], 'diagnostics': <String,dynamic>{
        ..._map(selected[0]['diagnostics']),
        'pdf_image_coverage': scan['pdf_image_coverage'],
        'pdf_image_page_count': scan['pdf_image_page_count'],
      }};
    }
    if (selected.isNotEmpty && scan != null && scan['excel_sheets'] is List) {
      selected[0] = {...selected[0], 'diagnostics': <String,dynamic>{
        ..._map(selected[0]['diagnostics']), 'excel_sheets': scan['excel_sheets'],
      }};
    }
    if (selected.isNotEmpty && scan != null && scan['csv_report_layout'] == true) {
      selected[0] = {...selected[0], 'diagnostics': <String,dynamic>{
        ..._map(selected[0]['diagnostics']),
        'coverage_note': scan['csv_layout_note'],
        'coverage_issues': scan['coverage_issues'],
        'coverage_unresolved': scan['csv_coverage'],
      }};
    }
    return selected;
  }

  Future<void> _stageWork() async {
    final actor = _api.actorId;
    if (actor == null) throw const SmartImportException('Please sign in again.');
    if (_pendingStart == null) {
      final scan = _scanResult;
      if (scan == null || _localRecords.isEmpty) throw const SmartImportException('Scan a document containing records first.');
      if (_destinationDraftOrigin != null) {
        // This is copied review evidence, not a new scan. Confirm that the
        // source is still available and no eligible row has since been applied.
        await _verifyDestinationDraftOrigin(actor);
        if (!mounted || !_sameSession(actor)) return;
      } else if (scan['engine_version'] != SmartImportExtractor.engineVersion) {
        throw const SmartImportException('This scan used an outdated engine. Scan the original document again.');
      }
      // The Continue to review button explicitly requests review-only staging.
      // Final report imports retain their separate confirmation dialog.
      final fresh = await _api.registry();
      if (!mounted || !_sameSession(actor)) return;
      if (fresh['version'] != scan['registry_version'] || fresh['sha256'] != scan['registry_sha256']) {
        if (_destinationDraftOrigin == null) {
          _update(() { _registry = fresh; _invalidateScan(); });
        }
        throw const SmartImportException('Mapping registry changed. Scan the file again.');
      }
      final sections = _draftSections();
      final request = <String,dynamic>{'job_id': SmartImportService.newId(),
        'file_name': _fileName, 'file_sha256': scan['sha256'],
        'file_size_bytes': _fileSize, 'mime_type': _mimeType, 'sections': sections,
        if (scan['detected_property'] is String) 'detected_property': scan['detected_property'],
        if (scan['detected_month'] is String) 'detected_month': scan['detected_month']};
      // Keep below the Edge Function's 2 MB request limit (including envelope).
      if (utf8.encode(jsonEncode({'action':'start','payload':request})).length > 1900000) {
        throw const SmartImportException('Document review is too large to retain in one draft. Split the original document and scan each part.');
      }
      _update(() => _pendingStart = request);
    }
    if (!mounted || !_sameSession(actor)) return;
    final request = _pendingStart!;
    ImportJson snapshot;
    try {
      snapshot = await _api.start(jobId: request['job_id'] as String,
        fileName: request['file_name'] as String, sha256: request['file_sha256'] as String,
        sizeBytes: request['file_size_bytes'] as int, mimeType: request['mime_type'] as String,
        sections: SmartImportService.rows(request['sections']),
        detectedProperty: request['detected_property'] as String?,
        detectedMonth: DateTime.tryParse(request['detected_month']?.toString() ?? ''));
    } on SmartImportException catch (e) {
      // Definite input rejection permits correction. Network/409/5xx are
      // uncertain; keep the original immutable request for an exact retry.
      if (e.status == 400 || e.status == 413 || e.status == 422) {
        if (mounted) _update(() => _pendingStart = null);
      }
      rethrow;
    }
    if (!mounted || !_sameSession(actor)) return;
    // Transfer only the user's typed draft, never change original extraction evidence.
    final migrated = <String, Map<String, String>>{};
    final revisions = <String, dynamic>{};
    final staged = SmartImportService.rows(snapshot['records']);
    final stagedJob = _map(snapshot['job']);
    final requested = SmartImportService.rows(request['sections']).expand((section)=>SmartImportService.rows(section['records'])).toList();
    final expectedKeys = requested.map((r)=>r['source_record_key'].toString()).toSet();
    if (stagedJob['id'] != request['job_id'] || stagedJob['file_sha256'] != request['file_sha256'] || staged.length != requested.length ||
        staged.map((r)=>r['id']).toSet().length != staged.length ||
        staged.any((r)=>!SmartImportTransaction.uuid(r['id'])) ||
        staged.any((r)=>r['source_record_key'] is! String) ||
        expectedKeys.length != requested.length ||
        staged.map((r)=>r['source_record_key']).toSet().length != staged.length ||
        !expectedKeys.containsAll(staged.map((r)=>r['source_record_key'].toString()))) {
      throw const SmartImportException('Could not verify the staged records. Retry the same draft request.');
    }
    for (final entry in _draftTexts.entries) {
      final matches = staged.where((r) => r['source_record_key']?.toString() == entry.key).toList();
      if (matches.length != 1 || !SmartImportTransaction.uuid(matches.single['id'])) {
        throw const SmartImportException('Saved draft could not be matched to its extracted source. Retry the same draft; no corrections were applied.');
      }
      final row = matches.single;
      migrated[row['id'].toString()] = Map<String, String>.from(entry.value);
      revisions[row['id'].toString()] = row['revision'];
    }
    final selectedKeys = Set<String>.from(_selectedCandidates);
    _update(() {
      _snapshot = snapshot; _localReview = false; _pendingStart = null; _resetSelection();
      _draftTexts..clear()..addAll(migrated);
      _draftRevisions..clear()..addAll(revisions);
      _workspaceSelected..clear()..addAll(staged.where((r) =>
          _editableRecord(r) && selectedKeys.contains(r['source_record_key'])).map(_recordKey));
      _destinationKey = 'job:${_map(snapshot['job'])['id']}';
      _stagedOriginalBytes = _fileBytes;
      _stagedOriginalJobId = _map(snapshot['job'])['id']?.toString();
      _stagedOriginalActor = _api.actorId;
      _fileBytes = null; _fileName = null; _fileSize = null; _mimeType = null;
      _invalidateScan();
      final job = _map(snapshot['job']);
      if (job.isNotEmpty) _jobs = [job, ..._jobs.where((r) => r['id'] != job['id'])];
    });
  }

  Future<void> _open(String id) async {
    bool opened = false;
    await _run(() async {
      final actor = _api.actorId;
      if (actor == null) throw const SmartImportException('Please sign in again.');
      final snapshot = await _api.get(id);
      if (!mounted || !_sameSession(actor)) return;
      if (_map(snapshot['job'])['id'] != id) throw const SmartImportException('Import job could not be verified.');
      _update(() {
        _snapshot = snapshot; _localReview = false; _resetSelection();
        _clearWorkspace();
        // A resumed job requires a fresh explicit import selection.
      });
      // Resolve human-readable property names when possible; never hide a job
      // merely because the property-label lookup failed.
      try {
        final sites = (await PropertySitesService.listSitesAuthenticated().timeout(const Duration(seconds: 30))).sites;
        if (mounted && _sameSession(actor)) _update(() {
          for (final site in sites) _siteNames[site['id'].toString()] = site['site_name'].toString();
        });
      } catch (_) { /* Review remains accessible without display labels. */ }
      opened = mounted && _sameSession(actor);
    }, label: 'Loading review…');
    if (opened && mounted) await _showReview(local: false);
  }

  Future<void> _confirmDestinationWork(String actor, ImportJson selection) async {
    if (_transactionLocked || _scopeLocked) throw const SmartImportException('The destination is locked.');
    if (_loadingDestinationSites) throw const SmartImportException('Wait until the assigned properties are loaded.');
    if (_localReview) {
      if (_pendingStart == null && _localRecords.isEmpty) {
        throw const SmartImportException('Finish scanning a document with records first.');
      }
      await _stageWork();
      if (!mounted || !_sameSession(actor) || _localReview) return;
    }
    final job = _job;
    final fresh = await _api.get(job['id'].toString());
    if (!mounted || !_sameSession(actor)) return;
    final freshJob = _map(fresh['job']);
    if (freshJob['revision'] != job['revision'] || freshJob['scope_revision'] != job['scope_revision'] ||
        freshJob['storage_status'] == 'storing' ||
        ['cancelled','importing'].contains(freshJob['processing_status']) ||
        SmartImportService.rows(fresh['records']).any((r) => r['apply_status'] != 'not_applied') ||
        SmartImportService.rows(fresh['history'] ?? []).any((h) => h['event_kind'] == 'import_batch')) {
      throw const SmartImportException('Destination changed on the server. Refresh before continuing.');
    }
    _checkDraftRevisions(fresh);
    final inheritedMonthEdits = <String,String>{};
    if (_filingDestinationChanged && _primaryMonthKey != null) {
      for (final r in _workspaceRecords) {
        if (_editableRecord(r) && _workspaceSelection.contains(_recordKey(r)) &&
            !_changed(r,_monthField) && _inheritsWaterBillMonth(r)) {
          final target = _targetMonth(r);
          if (target != null && target != r['target_report_month']) inheritedMonthEdits[_recordKey(r)] = target;
        }
      }
    }
    _update(() => _workLabel = 'Confirming destination…');
    final snapshot = await _api.confirmScope(jobId: job['id'].toString(),
      revision: (job['revision'] as num).toInt(), siteId: selection['site'] as String,
      primaryMonth: selection['primary'] as DateTime, category: selection['category'] as String,
      approvedMonths: selection['months'] as List<DateTime>);
    if (!mounted || !_sameSession(actor)) return;
    // This is our explicitly requested scope change, not an unsolicited refresh.
    // Rebase only drafts whose source identity survived the confirmed change.
    for (final id in _draftTexts.keys) {
      final before = _find(SmartImportService.rows(fresh['records']), id);
      final after = _find(SmartImportService.rows(snapshot['records']), id);
      if (before == null || after == null || before['source_record_key'] != after['source_record_key'] ||
          !_editableRecord(after)) throw const SmartImportException('A reviewed record changed during destination confirmation. Recheck before saving.');
    }
    _update(() {
      _snapshot = snapshot; _resetSelection(); _changingDestination = false;
      for (final e in inheritedMonthEdits.entries) {
        _draftTexts.putIfAbsent(e.key, () => <String,String>{})[_monthField] = e.value;
      }
      for (final r in SmartImportService.rows(snapshot['records'])) {
        if (_draftTexts.containsKey(_recordKey(r))) _draftRevisions[_recordKey(r)] = r['revision'];
      }
      _initializeDestination(force: true);
    });
  }



  ImportJson _module(ImportJson record) => _map(_map(_map(_registry?['document'])['modules'])[record['record_type']]);

  ImportJson? _find(List<ImportJson> rows, String id) {
    for (final row in rows) { if (row['id'] == id) return row; }
    return null;
  }

  void _refreshStorageSnapshot(ImportJson next) {
    final prior = _snapshot;
    final selected = Set<String>.from(_activeSelection);
    final oldJob = _map(prior?['job']);
    final nextJob = _map(next['job']);
    final oldRevisions = <String, dynamic>{
      if (prior != null) for (final r in SmartImportService.rows(prior['records']))
        if (selected.contains(r['id'])) r['id'].toString(): r['revision'],
    };
    _snapshot = next;
    _resetSelection();
    if (oldJob['id'] != nextJob['id'] || oldJob['scope_revision'] != nextJob['scope_revision']) return;
    for (final r in _readyRecords) {
      final id = r['id'].toString();
      if (oldRevisions.containsKey(id) && oldRevisions[id] == r['revision']) _selectedImport.add(id);
    }
  }

  // A resumed draft may not have its original bytes in memory. The browser
  // file picker must be invoked from a direct user action, not after a chain
  // of review RPCs (when browser user activation may have expired).
  Uint8List? _cachedOriginal(ImportJson job, String? actor) {
    final bytes = _stagedOriginalBytes;
    return actor != null && _stagedOriginalActor == actor &&
        _stagedOriginalJobId == job['id'] && bytes != null &&
        bytes.length == job['file_size_bytes'] ? bytes : null;
  }

  Future<void> _selectSavedOriginal() => _run(() async {
    final actor = _api.actorId;
    final job = Map<String,dynamic>.from(_job);
    if (actor == null || _localReview || _transactionLocked ||
        !SmartImportTransaction.scopeReady(job) ||
        (SmartImportTransaction.storageReady(job) && !_filingDestinationChanged)) return;
    // Call openFile immediately on the button tap, before any network await.
    final original = await openFile(acceptedTypeGroups: [const XTypeGroup(
      label: 'Original PDF, CSV, Excel or image', extensions: ['pdf','csv','xlsx','png','jpg','jpeg','webp'],
    )]).timeout(const Duration(minutes: 2));
    if (!mounted || !_sameSession(actor) || original == null) return;
    final length = await original.length().timeout(const Duration(seconds: 30));
    if (length != job['file_size_bytes'] || length < 1 || length > 10*1024*1024) {
      throw const SmartImportException('Select the exact original file used for this draft.');
    }
    final bytes = await original.readAsBytes().timeout(const Duration(seconds: 30));
    if (bytes.length != length) throw const SmartImportException('File changed. Select it again.');
    final digest = await _importCrypto.subtle.digest('SHA-256'.toJS,bytes.toJS).toDart
        .timeout(const Duration(seconds:30));
    final hash = Uint8List.view(digest.toDart).map((b)=>b.toRadixString(16).padLeft(2,'0')).join();
    if (hash != job['file_sha256']) throw const SmartImportException('Select the exact original file used for this draft.');
    if (!mounted || !_sameSession(actor)) return;
    if (!SmartImportWorkflow.sameSourceScope(job,_job)) {
      throw const SmartImportException('Destination changed. Reopen the draft.');
    }
    // Only keep the bytes in memory. The storage function checks the exact
    // SHA-256, size, MIME type and scope before writing anything to Drive.
    _update(() {
      _stagedOriginalBytes=bytes; _stagedOriginalJobId=job['id'].toString();
      _stagedOriginalActor=actor; _archiveFallbackKey=null; _success='Original selected. Retry saving.';
    });
  }, label:'Select original file…');

  Future<void> _storeOriginalWork(String actor) async {
    if (_transactionLocked || _changingDestination || !SmartImportTransaction.scopeReady(_job)) {
      throw const SmartImportException('Confirm the destination and resolve any pending transaction first.');
    }
    final initial = Map<String,dynamic>.from(_job);
    final jobId = initial['id'].toString();
    Future<ImportJson> readSameScope() async {
      final next = await _api.get(jobId);
      if (!mounted || !_sameSession(actor)) throw const SmartImportException('Session changed. Reopen the saved job.');
      if (!SmartImportWorkflow.sameSourceScope(initial, _map(next['job']))) {
        throw const SmartImportException('Original or destination changed. Reopen the saved job before archiving.');
      }
      return next;
    }
    void acceptSnapshot(ImportJson next) {
      _checkDraftRevisions(next);
      _update(() { _refreshStorageSnapshot(next); _syncJobHistory(); });
    }
    void clearCachedOriginal() {
      if (_stagedOriginalJobId == jobId && _stagedOriginalActor == actor) {
        _stagedOriginalBytes = null;
        _stagedOriginalJobId = null; _stagedOriginalActor = null;
      }
    }
    if (!mounted || !_sameSession(actor)) return;
    _update(() => _workLabel = 'Checking archive…');
    acceptSnapshot(await readSameScope());
    if (SmartImportTransaction.storageReady(_job)) { _update(clearCachedOriginal); return; }
    final job = Map<String,dynamic>.from(_job);
    final bytes = _cachedOriginal(job, actor);
    if (!mounted || !_sameSession(actor)) return;
    // Recheck the same destination immediately before the upload.
    acceptSnapshot(await readSameScope());
    if (SmartImportTransaction.storageReady(_job)) { _update(clearCachedOriginal); return; }
    _update(() => _workLabel = bytes == null ? 'Retrieving original…' : 'Archiving original…');
    try {
      final receipt = bytes == null
          ? await _api.reuseOriginal(jobId:jobId,scopeRevision:job['scope_revision'] as int)
          : await _api.storeOriginal(jobId:jobId,scopeRevision:job['scope_revision'] as int,bytes:bytes);
      if (receipt['stored'] != true || receipt['job_id'] != jobId) {
        throw const SmartImportException('Original storage not confirmed. Check the saved job before retrying.');
      }
    } on SmartImportException catch (failure) {
      // A lost response can still mean Drive storage succeeded. Read back the
      // authoritative proof; do not resend automatically or create a new job.
      if (!mounted || !_sameSession(actor)) return;
      try { acceptSnapshot(await readSameScope()); } catch (_) { throw failure; }
      if (!SmartImportTransaction.storageReady(_job)) {
        // Only expose a manual file picker after automatic recovery cannot
        // find or verify the original. Network errors retain normal retry.
        if (bytes == null && const {
          'ORIGINAL_REQUIRED', 'SOURCE_ARCHIVE_UNAVAILABLE', 'SOURCE_ARCHIVE_MISMATCH',
          'MISSING_FILE', 'INVALID_ORIGINAL_REQUEST',
        }.contains(failure.code)) {
          _update(() => _archiveFallbackKey = _archiveScopeKey(_job));
          throw const SmartImportException('Original archive unavailable. Select the exact original file, then retry saving.');
        }
        throw failure;
      }
      _update(clearCachedOriginal);
      return;
    }
    if (!mounted || !_sameSession(actor)) return;
    acceptSnapshot(await readSameScope());
    if (!SmartImportTransaction.storageReady(_job)) throw const SmartImportException('Original is not yet verified. Retry this same saved job.');
    _update(clearCachedOriginal);
  }

  Future<void> _confirmImportWork(String actor) async {
    if(_transactionLocked||_changingDestination||_registry==null||_snapshot==null||!_sameSession(actor))return;
    final snapshot=_snapshot!, selected=Set<String>.from(_activeSelection);
    if (_draftTexts.isNotEmpty || selected.length != _workspaceSelected.length || !selected.containsAll(_workspaceSelected)) {
      throw const SmartImportException('Selected records changed. Return to review and validate them again.');
    }
    final job=SmartImportTransaction.map(snapshot['job']);
    final id=SmartImportService.newId();
    final request=SmartImportTransaction.commit(snapshot:snapshot,registry:_registry!,selected:selected,operationId:id);
    final sites=(await PropertySitesService.listSitesAuthenticated().timeout(const Duration(seconds: 30))).sites;
    if(!mounted||!_sameSession(actor))return;
    final site=_find(sites,job['site_id'].toString());
    if(site==null)throw const SmartImportException('Assigned property not available.');
    final latest=await _api.get(job['id'].toString());
    if(!mounted||!_sameSession(actor))return;
    try {
      if (!SmartImportWorkflow.sameSourceScope(job,_map(latest['job'])) ||
          job['google_drive_file_id'] != _map(latest['job'])['google_drive_file_id']) {
        throw const SmartImportException('Import source or destination changed.');
      }
      final verified=SmartImportTransaction.commit(snapshot:latest,registry:_registry!,selected:selected,operationId:id);
      if(jsonEncode(verified)!=jsonEncode(request))throw const SmartImportException('Record or destination changed.');
    } on SmartImportException {
      // Do not allow a second click to commit newly refreshed revisions that
      // the user has never reviewed. Force a new explicit selection.
      _update((){_snapshot=latest;_resetSelection();_workspaceSelected.clear();_saveStep=false;_syncJobHistory();_initializeDestination(force:true);});
      throw const SmartImportException('Record or destination changed. Review and select the latest records before importing.');
    }
    _update(()=>_snapshot=latest);
    await _submitTransaction(request,actor);
  }

  Future<void> _submitTransaction(ImportJson request,String actor) async {
    if(!SmartImportJournal.supported||!_sameSession(actor))throw const SmartImportException('Sign in on Flutter Web before confirming a transaction.');
    final safe=SmartImportTransaction.parse(request);
    final raw=jsonEncode(safe);
    try { SmartImportJournal.save(actor,raw); } catch (_) {
      if(mounted)_update(_readJournal);
      throw const SmartImportException('Could not safely retain the transaction ID. No new request was sent. Check pending recovery.');
    }
    if(!mounted||!_sameSession(actor))return;
    _update((){_pendingTransaction=safe;_journalActor=actor;_workLabel=safe['action']=='commit'?'Importing records…':'Reversing import…';});
    final result=await _api.executeTransaction(safe);
    if(!mounted||!_sameSession(actor))return;
    final snapshot=SmartImportTransaction.map(result['snapshot']);
    if(SmartImportTransaction.map(snapshot['job'])['id']!=SmartImportTransaction.map(safe['payload'])['job_id']||!SmartImportTransaction.uuid(result['batch_id'])||SmartImportTransaction.completedBatch(safe,snapshot)?['id']!=result['batch_id'])throw const SmartImportException('Transaction response could not be verified. Check the pending operation before retrying.');
    _finishTransaction(safe,actor,snapshot);
    try { final jobs=await _api.jobs();if(mounted&&_sameSession(actor))_update((){_jobs=jobs;_jobOffset=jobs.length;_moreJobs=jobs.length==100;}); }catch(_){/* The successful import has already been verified. */}
  }
  void _finishTransaction(ImportJson tx,String actor,ImportJson snapshot) {
    try {SmartImportJournal.clear(actor,jsonEncode(tx));}catch(_){}
    if(!mounted||!_sameSession(actor))return;
    _update((){
      _snapshot=snapshot;_resetSelection();_clearWorkspace();_readJournal();_syncJobHistory();
      _tab=2;_historySearch='';_historyController.clear();
      if (tx['action'] == 'rollback') _localReview = false;
      _success=tx['action']=='commit'?'Import completed.':'Import reversed.';
    });
  }
  Future<void> _retryTransaction() => _run(() async {
    final actor=_api.actorId,tx=_pendingTransaction;
    if(actor==null||tx==null||actor!=_journalActor)return;
    final yes=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('Retry the exact pending request?'),content:Text('Operation ${SmartImportTransaction.operationKey(tx)}. The server returns the original result if it already succeeded, otherwise it rechecks all current safety conditions.'),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Retry exact request'))]));
    if(yes==true&&mounted&&_sameSession(actor))await _submitTransaction(tx,actor);
  });
  Future<void> _checkTransaction({bool release=false}) => _run(() async {
    final actor=_api.actorId,tx=_pendingTransaction;
    if(actor==null||tx==null||actor!=_journalActor)return;
    final snapshot=await _api.get(SmartImportTransaction.map(tx['payload'])['job_id'].toString());
    if(!mounted||!_sameSession(actor))return;
    final batch=SmartImportTransaction.completedBatch(tx,snapshot);
    if(batch!=null){_finishTransaction(tx,actor,snapshot);return;}
    if(!release){_message('No matching successful batch in history yet. Keep the pending request and retry exactly; absence alone does not prove failure.');return;}
    final yes=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('Release local recovery lock?'),content:const Text('No matching successful batch was found in the latest job history. The original request could still be in flight. Only release after checking the server result and confirming no request is processing. This does not cancel a server request or undo any changes. A later import must use a freshly reviewed selection.'),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Keep recovery')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Release local lock'))]));
    if(yes!=true||!mounted||!_sameSession(actor))return;
    SmartImportJournal.clear(actor,jsonEncode(tx));
    _update((){_readJournal();_snapshot=snapshot;_resetSelection();_success='Local recovery lock released. Refresh and check job history before any new import.';});
  });

  Widget _pendingBanner() {
    final tx=_pendingTransaction;
    if(tx==null){return _journalUnavailable?_notice('Enable browser storage to save and import safely.'):const SizedBox.shrink();}
    return Card(child:Padding(padding:const EdgeInsets.all(14),child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      Text(tx['action'] == 'rollback' ? 'Reversal pending' : 'Import pending',
        style: const TextStyle(fontWeight: FontWeight.bold)),
      const Text('Check the result before starting another import or reversal.'),
      Wrap(spacing:8,runSpacing:4,children:[OutlinedButton(onPressed:_busy?null:()=>_checkTransaction(),child:const Text('Check outcome')),FilledButton(onPressed:_busy?null:_retryTransaction,child:const Text('Retry exact request')),TextButton(onPressed:_busy?null:()=>_checkTransaction(release:true),child:const Text('Resolve local lock'))]),
    ])));
  }

  Color get _line => AppColors.border;
  Color get _muted => AppColors.grey;

  String _human(dynamic value) {
    if (value == null || value.toString().trim().isEmpty) return 'Not provided';
    final words = value.toString().replaceAll('_', ' ').split(' ');
    return words.where((w) => w.isNotEmpty)
        .map((w) => '${w[0].toUpperCase()}${w.substring(1)}').join(' ');
  }

  String _propertyName(ImportJson row) {
    final id = row['site_id']?.toString();
    return row['site_name']?.toString() ?? _siteNames[id] ??
        (id == null ? 'Not confirmed' : 'Confirmed property');
  }

  String _monthLabel(dynamic value) {
    final d = DateTime.tryParse(value?.toString() ?? '');
    if (d == null) return 'Not confirmed';
    const names = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
    return '${names[d.month - 1]} ${d.year}';
  }

  String _dateLabel(dynamic value) {
    final d = DateTime.tryParse(value?.toString() ?? '')?.toLocal();
    if (d == null) return _display(value);
    final time = '${d.hour.toString().padLeft(2,'0')}:${d.minute.toString().padLeft(2,'0')}';
    return '${_calendarDateLabel(d)}, $time';
  }

  Widget _surface(Widget child, {EdgeInsetsGeometry padding = const EdgeInsets.all(16)}) =>
      Container(padding: padding, decoration: BoxDecoration(color: Colors.white,
        borderRadius: BorderRadius.circular(12), border: Border.all(color: _line)), child: child);

  Widget _notice(String text, {bool error = false}) => Container(
    margin: const EdgeInsets.only(bottom: 10), padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(color: error ? AppColors.error.withValues(alpha: .05) : Colors.white,
      borderRadius: BorderRadius.circular(9), border: Border.all(color: error ? AppColors.error.withValues(alpha: .35) : _line)),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(error ? Icons.error_outline : Icons.info_outline, size: 18, color: error ? AppColors.error : _muted),
      const SizedBox(width: 9), Expanded(child: Text(text, style: TextStyle(fontSize: 13, color: error ? AppColors.error : _muted))),
    ]));

  Widget _sectionTitle(String title, [String? caption]) => Column(
    crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
      if (caption != null) ...[const SizedBox(height: 3), Text(caption, style: TextStyle(color: _muted, fontSize: 13))],
    ]);



  Widget _progress() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    const LinearProgressIndicator(minHeight: 3),
    if (_workLabel != null) Padding(padding: const EdgeInsets.symmetric(vertical: 9),
      child: Text(_workLabel!, textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: _muted))),
  ]);

  Widget _upload() => Align(alignment: Alignment.topCenter, child: ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 720), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _surface(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _sectionTitle('Upload file'),
        const SizedBox(height: 14),
        _uploadDestination(),
        const SizedBox(height: 16),
        AnimatedContainer(key: _dropKey, duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 22),
          decoration: BoxDecoration(color: _dragHover ? AppColors.red.withValues(alpha: .06) : const Color(0xfffafafb),
            borderRadius: BorderRadius.circular(10), border: Border.all(color: _dragHover ? AppColors.red : _line, width: 1.5)),
          child: _fileName == null ? Column(children: [
            const Icon(Icons.upload_file_outlined, color: AppColors.red, size: 36),
            const SizedBox(height: 10),
            Text(_dropAvailable ? 'Drag and drop a file' : 'Select a file', textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 5),
            Text('PDF, CSV, Excel (.xlsx), JPG, PNG, WebP · Max 10 MB', textAlign: TextAlign.center,
              style: TextStyle(color: _muted,fontSize:12)),
            const SizedBox(height: 12),
            OutlinedButton.icon(onPressed: _canChoose ? _choose : null, icon: const Icon(Icons.folder_open_outlined),label:const Text('Browse files')),
          ]) : Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
            Row(children:[
              Icon(_isSpreadsheet(_mimeType) ? Icons.table_chart_outlined : _mimeType == 'application/pdf' ? Icons.picture_as_pdf_outlined : Icons.image_outlined, color: AppColors.red, size: 28),
              const SizedBox(width:12), Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
                Text(_fileName!, maxLines:2,overflow:TextOverflow.ellipsis,style:const TextStyle(fontWeight:FontWeight.w600)),
                Text('${(_fileSize! / 1024).toStringAsFixed(1)} KB',style:TextStyle(color:_muted,fontSize:12)),
              ])),
              IconButton(tooltip:'Remove file',icon:const Icon(Icons.close),onPressed:_canChoose?()=>_update((){
                _fileName=null;_fileSize=null;_fileBytes=null;_mimeType=null;
                _recordType=null;_invalidateScan();
              }):null),
            ]),
            Align(alignment:Alignment.centerRight,child:TextButton(onPressed:_canChoose?_choose:null,child:const Text('Change file'))),
          ])),
        if (_isSpreadsheet(_mimeType)) ...[const SizedBox(height: 12), _csvCategorySelector()],
        const SizedBox(height:16),
        Align(alignment:Alignment.centerRight,child:FilledButton.icon(
          onPressed: _busy || _registry == null || _fileBytes == null || !SmartImportExtractor.supported ? null :
            (_pendingStart != null || _scanResult != null) ? () => _showReview(local: true) :
            !_reportUploadDestinationReady ? null : _scanDocument,
          icon: Icon(_pendingStart != null || _scanResult != null ? Icons.fact_check_outlined : Icons.document_scanner_outlined),
          label: Text(_pendingStart != null || _scanResult != null ? 'Resume review' : 'Scan & review'))),
        if(!SmartImportExtractor.supported) const Padding(padding:EdgeInsets.only(top:8),child:Text('Scanning is available in the web version.',style:TextStyle(color:AppColors.warning,fontSize:12))),
      ]), padding: const EdgeInsets.all(20)),
    ])));

  Future<void> _showReview({required bool local}) async {
    if (!mounted || _busy || (local ? _scanResult == null : _snapshot == null)) return;
    _update(() {
      _localReview = local; _tab = 1; _saveStep = false; _dragHover = false;
      _initializeDestination(); _reviewSearch = ''; _reviewSearchController.clear();
      _reviewCategory = null; _reviewPage = 0;
      _viewProcessedRecords = false;
      _expandedReviewCategories.clear();
    });
    if(_workspaceScroll.hasClients) _workspaceScroll.jumpTo(0);
    await _loadDestinationSites();
    await _loadAvailableReportMonths();
  }

  Widget _csvCategorySelector() => DropdownButtonFormField<String>(
    key: ValueKey('csv-type:$_recordType'), value: _recordType ?? '', isExpanded: true,
    decoration: InputDecoration(labelText: _mimeType == _excelMime ? 'Excel category' : 'CSV category'), items: [
      const DropdownMenuItem(value: '', child: Text('Auto-detect')),
      for (final entry in _modules.entries)
        if ((_map(_registry?['document'])['commitRecordTypes'] as List?)?.contains(entry.key) == true)
          DropdownMenuItem(value: entry.key, child: Text(_map(entry.value)['label']?.toString() ?? entry.key, overflow: TextOverflow.ellipsis)),
    ], onChanged: _busy || _pendingStart != null || _draftTexts.isNotEmpty ? null : (value) => _update(() {
      final type = value == null || value.isEmpty ? null : value;
      if (type != _recordType) {
        _recordType = type; _invalidateScan(); _clearWorkspace(); _destinationKey = null;
      }
    }));

  bool get _canRecoverManually => !_busy && _pendingStart == null &&
      _registry != null && _scanResult != null &&
      _localRecords.isEmpty && SmartImportService.rows(_scanResult!['preview']).isNotEmpty;

  Widget _destinationFields() {
    final editing = _scopeEditing || _canForkDestination;
    final enabled = _destinationControlsEnabled;
    final siteValue = _destinationSites.any((s) => s['id'].toString() == _destinationSite) ? _destinationSite : null;
    final available = _reportMonthsReady ? _availableReportMonths : const <String>[];
    final dates = available.map(DateTime.parse).toList();
    final years = dates.map((d) => d.year).toSet().toList()..sort((a,b) => b.compareTo(a));
    final yearValue = years.contains(_destinationYear) ? _destinationYear : null;
    final months = dates.where((d) => yearValue == null || d.year == yearValue).map((d) => d.month).toSet().toList()..sort();
    final monthValue = months.contains(_destinationMonth) ? _destinationMonth : null;
    Widget property = DropdownButtonFormField<String>(
      key: ValueKey('property:$siteValue:${_destinationSites.length}:$_destinationControlEpoch'), value: siteValue, isExpanded: true,
      decoration: _reviewInput('Property', icon: Icons.apartment_outlined),
      hint: Text(_loadingDestinationSites ? 'Loading properties…' : 'Select property', overflow: TextOverflow.ellipsis),
      items: [for (final site in _destinationSites) DropdownMenuItem<String>(value: site['id'].toString(), child: Text(site['site_name']?.toString() ?? 'Property', overflow: TextOverflow.ellipsis))],
      onChanged: enabled && !_loadingDestinationSites && _destinationSites.isNotEmpty ? _changeDestinationSite : null);
    Widget monthYear = Row(children: [
      Expanded(flex: 3, child: DropdownButtonFormField<int>(key: ValueKey('month:$monthValue:$_destinationYear:$_reportMonthsGeneration:$_destinationControlEpoch'), value: monthValue,
        isExpanded: true, decoration: _reviewInput('Month'),
        hint: Text(_destinationMonth == null ? 'Month' : _fullMonths[_destinationMonth! - 1], overflow:TextOverflow.ellipsis),
        items: [for (final m in months) DropdownMenuItem<int>(value:m, child: Text(_fullMonths[m-1], overflow:TextOverflow.ellipsis))],
        onChanged: enabled && months.isNotEmpty ? (v) => _changePrimaryMonth(month: v) : null)),
      const SizedBox(width: 8), Expanded(flex: 2, child: DropdownButtonFormField<int>(key: ValueKey('year:$yearValue:$_reportMonthsGeneration:$_destinationControlEpoch'), value: yearValue,
        isExpanded: true, decoration: _reviewInput('Year'), hint: Text(_destinationYear?.toString() ?? 'Year'),
        items: [for (final y in years) DropdownMenuItem<int>(value:y, child: Text('$y'))],
        onChanged: enabled && years.isNotEmpty ? (v) => _changePrimaryMonth(year: v) : null)),
    ]);
    Widget category = DropdownButtonFormField<String>(key: ValueKey('category:$_destinationCategory:$_destinationControlEpoch'), value: _categories.containsKey(_destinationCategory) ? _destinationCategory : null,
      isExpanded: true, decoration: _reviewInput('Category', icon: Icons.folder_outlined), hint: const Text('Select category'),
      items: [for (final e in _categories.entries) DropdownMenuItem<String>(value:e.key,child:Text(e.value,overflow:TextOverflow.ellipsis))],
      onChanged: enabled ? (v) => unawaited(_changeReviewDestination(category: v)) : null);
    // Always render the same four dropdowns. Only an active request or a
    // history view with no remaining/reversed records disables editing.
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      LayoutBuilder(builder: (context, constraints) => constraints.maxWidth < 500 ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        property, const SizedBox(height: 10), monthYear, const SizedBox(height: 10), category,
      ]) : constraints.maxWidth < 840 ? Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[property,const SizedBox(height:10),Row(crossAxisAlignment:CrossAxisAlignment.start,children:[Expanded(child:monthYear),const SizedBox(width:10),Expanded(child:category)])]) : Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(flex:3,child:property), const SizedBox(width:10), Expanded(flex:3,child:monthYear), const SizedBox(width:10), Expanded(flex:3,child:category),
      ])),
      if (_localReview && _openedFromReport && _scanResult?['detected_month'] != null &&
          _primaryMonthKey != null && _scanResult!['detected_month'].toString() != _primaryMonthKey)
        Padding(padding: const EdgeInsets.only(top: 8), child: Text(
          'Document: ${_monthLabel(_scanResult!['detected_month'])}. Selected report: ${_monthLabel(_primaryMonthKey)}. Check the month.',
          style: const TextStyle(color: AppColors.warning, fontSize: 12))),
      if (editing && _destinationSitesError != null) Padding(padding:const EdgeInsets.only(top:6), child: Wrap(crossAxisAlignment: WrapCrossAlignment.center,spacing:8,children:[
        Text(_destinationSitesError!, style: const TextStyle(color: AppColors.error,fontSize:12)),
        TextButton.icon(onPressed:_loadingDestinationSites || _busy ? null : () async { await _loadDestinationSites(); await _loadAvailableReportMonths(); },icon:const Icon(Icons.refresh,size:16),label:const Text('Retry properties')),
      ])),
      if (editing && _destinationSite != null) ...[
        if (_loadingReportMonths) const Padding(padding:EdgeInsets.only(top:8), child:LinearProgressIndicator(minHeight:2)),
        if (_reportMonthsError != null) Row(children:[Expanded(child:Text(_reportMonthsError!,style:const TextStyle(color:AppColors.error,fontSize:12))),
          TextButton(onPressed:_busy ? null : _loadAvailableReportMonths,child:const Text('Retry'))]),
        if (_reportMonthsReady && available.isEmpty) const Padding(padding:EdgeInsets.only(top:8),child:Text('No monthly reports available.',style:TextStyle(color:AppColors.warning,fontSize:12))),
        if (_reportMonthsReady && available.isNotEmpty && _primaryMonthKey != null && !available.contains(_primaryMonthKey))
          const Padding(padding:EdgeInsets.only(top:8),child:Text('Select an available month and year.',style:TextStyle(color:AppColors.warning,fontSize:12))),
      ],
    ]);
  }


  String? _verifiedDriveUrl(ImportJson row) {
    if (row.containsKey('storage_status') && !SmartImportTransaction.storageReady(row)) return null;
    final id = row['google_drive_file_id'], url = row['google_drive_web_url'];
    if (id is! String || !RegExp(r'^[A-Za-z0-9_-]{10,200}$').hasMatch(id) || url != 'https://drive.google.com/open?id=$id') return null;
    return url as String;
  }

  Future<void> _openOriginal(ImportJson row) => _run(() async {
    final url = _verifiedDriveUrl(row);
    if (url == null) throw const SmartImportException('Verified original document is not available.');
    if (!await launchUrl(Uri.parse(url), webOnlyWindowName: '_blank')) {
      throw const SmartImportException('Could not open the verified Google Drive document.');
    }
  });

  Widget _storageCard(ImportJson job, bool stored) {
    if (stored) return const SizedBox.shrink();
    final fallback = _archiveFallbackKey == _archiveScopeKey(job);
    if (!fallback || !SmartImportTransaction.scopeReady(job)) {
      // Storage is attempted automatically on Save draft / Save & import.
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      child: Row(children: [
        const Icon(Icons.cloud_upload_outlined, size: 18, color: AppColors.warning),
        const SizedBox(width: 7),
        const Expanded(child: Text('Original unavailable.', style: TextStyle(fontSize: 12))),
        TextButton.icon(
          onPressed: _busy || _transactionLocked ? null : _selectSavedOriginal,
          icon: const Icon(Icons.attach_file, size: 15),
          label: const Text('Select original'),
        ),
      ]),
    );
  }


  // The editable workspace holds user text separately from source/proposed evidence.
  // The server remains the only authority for matching, validation and applying records.
  List<ImportJson> get _workspaceRecords => _localReview ? _localRecords :
      SmartImportService.rows(_snapshot?['records'] ?? []);
  Set<String> get _workspaceSelection => _localReview ? _selectedCandidates : _workspaceSelected;
  String _recordKey(ImportJson r) => (_localReview ? r['source_record_key'] : r['id']).toString();
  bool _editableRecord(ImportJson r) => _localReview ||
      r['apply_status'] == 'not_applied' && r['review_decision'] != 'approved';
  List<ImportJson> get _pendingReviewRecords =>
      _workspaceRecords.where(_editableRecord).toList();
  List<ImportJson> get _processedReviewRecords =>
      _workspaceRecords.where((r) => !_editableRecord(r)).toList();

  void _switchReviewRecords(bool processed) {
    if (_busy || _transactionLocked) return;
    if (_tableScroll.hasClients) _tableScroll.jumpTo(0);
    _update(() {
      _viewProcessedRecords = processed;
      _reviewCategory = null;
      _reviewPage = 0;
      _reviewSearch = '';
      _reviewSearchController.clear();
    });
  }

  String _processedReviewLabel(ImportJson row) {
    switch (row['apply_status']) {
      case 'applied': return 'Imported';
      case 'unchanged': return 'Unchanged';
      case 'rolled_back': return 'Reversed';
      default: return 'Read only';
    }
  }
  bool _canEditRecord(ImportJson r) => !_busy && !_transactionLocked &&
      _pendingStart == null && _editableRecord(r) && (_localReview ||
      _job['registry_version'] == _registry?['version'] && _job['registry_hash'] == _registry?['sha256'] &&
      _job['processing_status'] != 'cancelled' &&
      !['processing','excluded'].contains(_find(SmartImportService.rows(_snapshot?['sections'] ?? []), r['section_id'].toString())?['status']));
  List<ImportJson> _fields(ImportJson r) => SmartImportService.rows(_module(r)['fields'] ?? [])
      .where((f) => f['classification'] == 'import_candidate').toList();
  // Presentation only: both registry record types belong to one Utilities
  // category. Keep their original type, evidence and field definitions intact.
  String _reviewGroupKey(ImportJson r) => r['record_type'] == 'water_bill'
      ? 'finance_utilities' : r['record_type'].toString();
  String _reviewGroupLabel(ImportJson r) => _reviewGroupKey(r) == 'finance_utilities'
      ? 'Utilities' : (_module(r)['label']?.toString() ?? _human(r['record_type']));

  // Use a single utility's columns only when the source supports that choice.
  // CSV monthly reports keep the complete existing utilities schema.
  String? _standaloneUtilityPrefix(List<ImportJson> records) {
    if (records.isEmpty || records.any((r) => _reviewGroupKey(r) != 'finance_utilities')) return null;
    final source = _localReview ? (_scanResult ?? <String, dynamic>{}) : _job;
    final mime = source['mime_type'] ?? _mimeType;
    if (_isSpreadsheet(mime)) return null;
    if (records.every((r) => r['record_type'] == 'water_bill')) return 'water_';
    if (mime != 'application/pdf' && !(mime?.toString().startsWith('image/') ?? false)) return null;
    var water = false, electricity = false;
    for (final r in records) {
      if (r['record_type'] == 'water_bill') water = true;
      for (final f in _fields(r)) {
        final name = f['name'].toString();
        final hasValue = ['source_values','proposed_values','reviewed_values'].any((key) {
          final value = _map(r[key])[name];
          return value != null && value.toString().trim().isNotEmpty;
        }) || (_draftTexts[_recordKey(r)]?[name]?.trim().isNotEmpty ?? false);
        final blocking = _map(_map(r['field_issues'])[name])['blocking'] == true;
        if (!hasValue && !blocking && f['requiredOnCreate'] != true) continue;
        if (name.startsWith('water_')) water = true;
        if (name.startsWith('electricity_')) electricity = true;
      }
    }
    if (water == electricity) return null;
    return water ? 'water_' : 'electricity_';
  }

  List<ImportJson> _reviewTableFields(List<ImportJson> records, List<ImportJson> allRecords) {
    if (_reviewGroupKey(records.first) != 'finance_utilities') return _fields(records.first);
    // Prefer the regular Utilities field order if both record types occur.
    final first = records.firstWhere((r) => r['record_type'] == 'finance_utilities',
        orElse: () => records.first);
    final definitions = <String,ImportJson>{};
    for (final r in [first, ...records]) {
      for (final field in _fields(r)) {
        definitions.putIfAbsent(field['name'].toString(), () => field);
      }
    }
    final prefix = _standaloneUtilityPrefix(allRecords);
    return definitions.values.where((f) {
      final name = f['name'].toString();
      // Do not hide any future non-utility-prefix fields in the registry.
      return prefix == null || name.startsWith(prefix) ||
          (!name.startsWith('water_') && !name.startsWith('electricity_'));
    }).toList();
  }

  // Visibility only: evaluate the entire category, not the current search
  // result or page. Never remove a field from the registry or review payload.
  // Required and conditionally required fields, actionable issues, and all
  // actual values (including raw evidence, false and zero) remain visible.
  List<ImportJson> _defaultReviewTableFields(
    List<ImportJson> records,
    List<ImportJson> availableFields,
  ) {
    final visibleNames = <String>{};
    final availableNames = availableFields
        .map((field) => field['name'].toString())
        .toSet();
    for (final record in records) {
      for (final field in _fields(record)) {
        final name = field['name'].toString();
        if (!availableNames.contains(name) || visibleNames.contains(name)) {
          continue;
        }
        // Resolution is a primary display field even though the registry
        // allows it to be omitted in some existing-resolution updates.
        final coreResolution =
            record['record_type'] == 'agm_resolution_candidate' &&
            name == 'resolution_text';
        if (coreResolution ||
            field['requiredOnCreate'] == true ||
            _fieldRequired(record, field) ||
            _fieldNeedsReview(record, field) ||
            _draftText(record, name).trim().isNotEmpty ||
            // Keep an edited field stable while the user replaces or clears
            // its text. Once saved, an empty optional column can hide again.
            _changed(record, name)) {
          visibleNames.add(name);
        }
      }
    }
    return availableFields
        .where((field) => visibleNames.contains(field['name'].toString()))
        .toList();
  }

  void _toggleOptionalReviewFields(String category) {
    if (_busy || _transactionLocked) return;
    // Return to the first column before the table width changes.
    if (_tableScroll.hasClients) _tableScroll.jumpTo(0);
    _update(() {
      if (!_expandedReviewCategories.remove(category)) {
        _expandedReviewCategories.add(category);
      }
    });
  }

  bool _isTrancheLabel(String value) =>
      RegExp(r'\btranches?\b', caseSensitive: false).hasMatch(value);

  // Repair only the known legacy programmed-mapper suppression. Do not
  // promote arbitrary OCR evidence or an explicitly edited field.
  String? _legacyDepositBank(ImportJson r) {
    if (r['record_type'] != 'fixed_deposit_candidate' ||
        !_editableRecord(r) || _map(r['proposed_values']).containsKey('bank_name')) {
      return null;
    }
    final evidence = _map(r['source_evidence']);
    final issues = _localReview ? _map(r['field_issues']) :
        _map(evidence['extraction_issues']);
    final message = _map(issues['bank_name'])['message']?.toString() ?? '';
    final parser = evidence['parser'];
    if (!['csv-report-v1', 'ruled-table-v1'].contains(parser) ||
        !message.startsWith('More than one deposit shares') ||
        _map(_map(r['field_provenance'])['bank_name'])['method'] != 'programmed') {
      return null;
    }
    final values = _map(r['proposed_values']);
    if (values['placement_date'] == null || values['maturity_date'] == null ||
        values['deposit_amount'] is! num || (values['deposit_amount'] as num) <= 0) {
      return null;
    }
    final source = _map(r['source_values'])['bank_name']?.toString().trim() ?? '';
    return source.isEmpty ? null : source;
  }

  bool _legacyTrancheEvidence(ImportJson r, String name) =>
      r['record_type'] == 'fixed_deposit_candidate' &&
      name == 'certificate_number' &&
      _isTrancheLabel(_map(r['source_values'])[name]?.toString() ?? '');

  ImportJson _initialValues(ImportJson r) {
    final values = <String, dynamic>{..._map(
        _localReview || r['reviewed_values'] is! Map
            ? r['proposed_values'] : r['reviewed_values'])};
    final bank = _legacyDepositBank(r);
    if (bank != null && !values.containsKey('bank_name')) {
      values['bank_name'] = bank;
    }
    return values;
  }

  bool _rawOnly(ImportJson r, String name) =>
      !_legacyTrancheEvidence(r, name) &&
      !_initialValues(r).containsKey(name) &&
      (_localReview || r['validation_status'] == 'pending' ||
          r['review_decision'] == 'deferred') &&
      _map(r['source_values'])[name]?.toString().trim().isNotEmpty == true;
  // A bill with no extracted period inherits the primary report by default.
  // Never remap a detected historical month or a manually edited row month.
  bool _inheritsWaterBillMonth(ImportJson r) => !_localReview &&
      r['record_type'] == 'water_bill' && _job['detected_month'] == null &&
      r['target_report_month'] == _job['primary_report_month'] &&
      _map(r['proposed_values'])['water_period_start'] == null &&
      _map(r['proposed_values'])['water_period_end'] == null &&
      _map(r['reviewed_values'])['water_period_start'] == null &&
      _map(r['reviewed_values'])['water_period_end'] == null;
  String _baseText(ImportJson r, String name) {
    if (name == _monthField) {
      if (_filingDestinationChanged && _primaryMonthKey != null &&
          _inheritsWaterBillMonth(r) && _editableRecord(r)) {
        return _primaryMonthKey!;
      }
      return (r['target_report_month'] ?? (_scopeEditing ? _primaryMonthKey : _job['primary_report_month']) ?? '').toString();
    }
    return (_initialValues(r)[name] ?? (_rawOnly(r,name) ? _map(r['source_values'])[name] : null) ?? '').toString();
  }
  String _draftText(ImportJson r, String name) => _draftTexts[_recordKey(r)]?[name] ?? _baseText(r,name);
  bool _changed(ImportJson r, String name) => _draftTexts[_recordKey(r)]?.containsKey(name) == true;
  void _clearWorkspace() {
    _draftTexts.clear(); _draftRevisions.clear(); _workspaceSelected.clear();
    _reviewDeferralReasons = {};
    _viewProcessedRecords = false;
    _expandedReviewCategories.clear();
    _saveStep = false; _reviewCategory = null; _reviewPage = 0; _reviewSearch = ''; _reviewSearchController.clear();
  }
  void _editField(ImportJson r, String name, String value) {
    if (!_canEditRecord(r)) return;
    _update(() {
      final key = _recordKey(r);
      if (!_localReview) _draftRevisions.putIfAbsent(key, () => r['revision']);
      _draftTexts.putIfAbsent(key, () => <String,String>{})[name] = value;
      _reviewDeferralReasons = {};
      _saveStep = false;
    });
  }
  String? _strictMonth(String raw) {
    final value = raw.trim();
    if (!RegExp(r'^\d{4}-(0[1-9]|1[0-2])(?:-01)?$').hasMatch(value)) return null;
    final year = int.tryParse(value.substring(0,4));
    if (year == null || year < 1900 || year > 9999) return null;
    return '${value.substring(0,7)}-01';
  }
  String? _targetMonth(ImportJson r) => _strictMonth(_draftText(r,_monthField));
  dynamic _parseWorkspaceField(ImportJson field, String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    // Use the same conservative typed normalization as the local field validator.
    final normalized = SmartImportWorkflow.normalize(field, text);
    if (normalized == null) {
      throw FormatException('${_fieldLabel(field)}: check the value or permitted format.');
    }
    return normalized;
  }
  ImportJson _reviewValues(ImportJson r) {
    final values = <String,dynamic>{};
    final initial = _initialValues(r);
    for (final f in _fields(r)) {
      final name = f['name'].toString();
      final v = _changed(r,name) ? _parseWorkspaceField(f,_draftText(r,name)) : initial[name];
      // Never silently promote OCR-only/raw evidence to a verified value.
      if (v != null && v.toString().trim().isNotEmpty) values[name] = v;
    }
    return values;
  }
  // Respect business-level requiredOnCreate, not whether the physical SQL
  // column happens to allow NULL. Existing matched values are not required
  // again when the server supports a partial update. Conditional rules mirror
  // the existing import preview; the server still makes the final decision.
  bool _newOrUnmatched(ImportJson r) => _localReview ||
      !['matched','unchanged'].contains(r['match_status']);
  String _effectiveFieldText(ImportJson r, String name) {
    final value = _draftText(r,name).trim();
    if (value.isNotEmpty) return value;
    if (!_localReview && ['matched','unchanged'].contains(r['match_status'])) {
      for (final f in _fields(r)) {
        if (f['name'] == name) return (_existingValue(_map(r['existing_values']),f) ?? '').toString().trim();
      }
    }
    return '';
  }
  bool _fieldRequired(ImportJson r, ImportJson field) {
    final name = field['name'].toString(), type = r['record_type'];
    final creating = _newOrUnmatched(r);
    if (field['requiredOnCreate'] == true && creating) return true;
    if (type == 'committee_member_candidate' && creating &&
        ['member_name','designation','effective_from'].contains(name)) return true;
    if (type == 'occupancy_records' && creating &&
        ['vacant','owner_occupied','tenant_occupied','commercial_units'].contains(name)) return true;
    if (['water_bill','finance_utilities'].contains(type)) {
      // Water billing dates are a pair; both may be omitted.
      if (name == 'water_period_start' && _draftText(r,'water_period_end').trim().isNotEmpty) return true;
      if (name == 'water_period_end' && _draftText(r,'water_period_start').trim().isNotEmpty) return true;
    }
    if (name == 'progress_date' &&
        ((['maintenance_candidate','complaint_candidate'].contains(type) && creating &&
          _effectiveFieldText(r,'status') == 'Completed') ||
         (type == 'renovation_candidate' && _effectiveFieldText(r,'renovation_status') == 'Completed')) &&
        _draftText(r,name).trim().isEmpty) return true;
    if (['licence_candidate','service_provider_candidate'].contains(type) &&
        _effectiveFieldText(r,'status') == 'Terminated' &&
        ['lifecycle_date','lifecycle_reason'].contains(name) &&
        _effectiveFieldText(r,name).isEmpty) return true;
    if (type == 'insurance_policy_candidate' &&
        _effectiveFieldText(r,'policy_status') == 'Terminated' &&
        ['termination_date','termination_reason'].contains(name) &&
        _effectiveFieldText(r,name).isEmpty) return true;
    if (type == 'insurance_claim_candidate' &&
        ((_effectiveFieldText(r,'status') == 'Closed' && name == 'closure_date') ||
         (_effectiveFieldText(r,'status') == 'Paid' && name == 'amount_paid')) &&
        _effectiveFieldText(r,name).isEmpty) return true;
    return false;
  }
  bool _fieldNeedsReview(ImportJson r, ImportJson f) {
    if (!_editableRecord(r)) return false;
    final name = f['name'].toString();
    final text = _draftText(r,name).trim();
    final issue = _map(_map(r['field_issues'])[name]);
    if (r['record_type'] == 'fixed_deposit_candidate' &&
        name == 'certificate_number' &&
        (_reviewDeferralReasons[_recordKey(r)]?.startsWith('Fixed deposits share') ?? false)) {
      return true;
    }
    // The backend emits missing_information for OPTIONAL absent values too.
    // A blank optional field with no blocking requirement stays neutral.
    if (text.isEmpty) {
      if (_fieldRequired(r,f)) return true;
      // A server blocker can also be conditional (needs_confirmation),
      // for example a missing progress date on a completed record.
      return !_changed(r,name) && issue['blocking'] == true;
    }
    if (SmartImportWorkflow.normalize(f,text) == null) return true;
    if (r['record_type'] == 'fixed_deposit_candidate' && name == 'certificate_number' &&
        _isTrancheLabel(text)) return true;
    if (_changed(r,name)) return false;
    if (name == 'bank_name' && _legacyDepositBank(r) != null &&
        !_map(r['reviewed_values']).containsKey(name)) return false;
    if (_rawOnly(r,name)) return true;
    final extraction = _map(_map(r['source_evidence'])['extraction_issues']);
    if (_localReview || r['validation_status'] == 'pending') {
      return _map(r['field_issues']).containsKey(name) || extraction.containsKey(name);
    }
    return issue['blocking'] == true || issue['status'] == 'invalid' ||
        issue['status'] == 'needs_confirmation';
  }
  void _focusReviewRecord(ImportJson r) {
    final category = _reviewGroupKey(r);
    final index = _pendingReviewRecords.where((x)=>_reviewGroupKey(x)==category)
        .toList().indexWhere((x)=>_recordKey(x)==_recordKey(r));
    _update(() {
      _viewProcessedRecords = false;
      _reviewSearch=''; _reviewSearchController.clear();
      _reviewCategory=category; _reviewPage=index<0?0:index~/_rowsPerPage;
    });
  }
  void _checkDraftRevisions(ImportJson snapshot) {
    final rows = SmartImportService.rows(snapshot['records']);
    for (final e in _draftRevisions.entries) {
      final row = _find(rows,e.key);
      if (row == null || row['revision'] != e.value || !_editableRecord(row)) {
        throw const SmartImportException('A record changed on the server. Unsaved edits are retained; copy or reset them before refreshing.');
      }
    }
  }
  void _checkWorkspaceInput({required bool committing}) {
    if (_transactionLocked) throw const SmartImportException('Resolve the pending transaction first.');
    if (!_localReview && _job['processing_status']=='cancelled') throw const SmartImportException('This import has been cancelled.');
    final selection = _workspaceSelection;
    if (committing && (selection.isEmpty || selection.length > 500)) {
      throw const SmartImportException('Select 1–500 records for one import.');
    }
    for (final r in _workspaceRecords) {
      if (!selection.contains(_recordKey(r)) && !_draftTexts.containsKey(_recordKey(r))) continue;
      try { _reviewValues(r); } on FormatException catch (e) {
        _focusReviewRecord(r);
        throw SmartImportException('${_reviewGroupLabel(r)}: ${e.message}');
      }
      if (_changed(r,_monthField) && _targetMonth(r) == null) {
        _focusReviewRecord(r);
        throw const SmartImportException('Select an available reporting month.');
      }
    }
  }

  // A source-only value is not a reviewed value. Preserve it in the draft,
  // but defer this row instead of blocking the other selected records.
  String? _reviewBlocker(ImportJson r, ImportJson values) {
    for (final field in _fields(r)) {
      final name = field['name'].toString();
      if (_rawOnly(r, name) && !_changed(r, name)) {
        return '${_fieldLabel(field)} needs a correction or must be cleared if optional.';
      }
    }
    if (r['record_type'] == 'fixed_deposit_candidate' &&
        _isTrancheLabel(values['certificate_number']?.toString() ?? '')) {
      return 'A tranche count is not a deposit certificate number.';
    }
    final evidence = _map(r['source_evidence']);
    final reportCsv = evidence['parser'] == 'csv-report-v1';
    if (reportCsv && r['record_type'] == 'lift_incident_candidate' &&
        values['lift_number'] == null) {
      return 'Enter the actual lift number from the original report.';
    }
    if (evidence['parser'] == 'csv-v1' || reportCsv) {
      const eventFields = <String, String>{
        'sub_sale_candidate': 'sale_month',
        'sinking_fund_transfer_candidate': 'transfer_date',
        'expenditure_candidate': 'approval_date',
        'unit_movement_candidate': 'movement_date',
        'complaint_candidate': 'incident_date',
        'lift_incident_candidate': 'incident_date',
      };
      final eventField = eventFields[r['record_type']];
      final date = eventField == null ? null : values[eventField]?.toString();
      if (date != null && date.length >= 10 &&
          _targetMonth(r) != '${date.substring(0, 7)}-01') {
        return 'Reporting month must match the transaction date.';
      }
    }
    return null;
  }

  String _depositText(dynamic value) => value?.toString().trim().toLowerCase() ?? '';
  num? _depositNumber(dynamic value) => value is num ? value : num.tryParse(value?.toString() ?? '');

  // Distinct principal amounts (or rates) distinguish certificate-less
  // deposits. Repeated full identities must not be applied as one record.
  bool _sameDepositFallback(ImportJson a, ImportJson b) {
    final amount = _depositNumber(a['deposit_amount']);
    final rate = _depositNumber(a['interest_rate']);
    return _depositText(a['bank_name']).isNotEmpty &&
        a['placement_date'] != null && a['maturity_date'] != null &&
        amount != null && amount > 0 && rate != null &&
        _depositText(a['bank_name']) == _depositText(b['bank_name']) &&
        a['placement_date'] == b['placement_date'] &&
        a['maturity_date'] == b['maturity_date'] &&
        amount == _depositNumber(b['deposit_amount']) &&
        rate == _depositNumber(b['interest_rate']);
  }

  Map<String, String> _reviewDeferrals(List<ImportJson> rows) {
    final blocked = <String, String>{};
    final deposits = <String, ImportJson>{};
    for (final r in rows) {
      final id = _recordKey(r);
      final selected = _workspaceSelected.contains(id);
      final priorDeposit = r['record_type'] == 'fixed_deposit_candidate' &&
          ['applied', 'unchanged'].contains(r['apply_status']);
      if (!selected && !priorDeposit) continue;
      final values = _reviewValues(r);
      if (selected) {
        final issue = _reviewBlocker(r, values);
        if (issue != null) blocked[id] = issue;
      }
      if (r['record_type'] == 'fixed_deposit_candidate') deposits[id] = values;
    }
    final entries = deposits.entries.toList();
    for (var i = 0; i < entries.length; i++) {
      final a = entries[i];
      final certA = _depositText(a.value['certificate_number']);
      for (var j = i + 1; j < entries.length; j++) {
        final b = entries[j];
        final certB = _depositText(b.value['certificate_number']);
        final sameBank = _depositText(a.value['bank_name']).isNotEmpty &&
            _depositText(a.value['bank_name']) == _depositText(b.value['bank_name']);
        final sameCert = sameBank && certA.isNotEmpty && certA == certB;
        final sameFallback = _sameDepositFallback(a.value, b.value);
        if (!sameCert && !sameFallback) continue;
        const reason = 'Fixed deposits share the same identity. Enter distinct actual certificates or select only the correct record.';
        if (_workspaceSelected.contains(a.key) && (sameCert || certA.isEmpty)) blocked[a.key] = reason;
        if (_workspaceSelected.contains(b.key) && (sameCert || certB.isEmpty)) blocked[b.key] = reason;
      }
    }
    return blocked;
  }

  Future<void> _persistWorkspace(String actor) async {
    if (!SmartImportTransaction.scopeReady(_job)) throw const SmartImportException('Confirm the import destination first.');
    final priorJob = Map<String,dynamic>.from(_job);
    final jobId = priorJob['id'].toString(), scopeRevision = priorJob['scope_revision'];
    final registry = _registry;
    if (registry == null || _job['registry_version'] != registry['version'] || _job['registry_hash'] != registry['sha256']) {
      throw const SmartImportException('Mapping registry changed. Refresh before saving.');
    }
    final old = {for (final r in _workspaceRecords) _recordKey(r):r};
    final wanted = <String>{..._workspaceSelected,..._draftTexts.keys};
    final fresh = await _api.get(jobId);
    if (!mounted || !_sameSession(actor)) return;
    final freshJob = _map(fresh['job']);
    if (!SmartImportWorkflow.sameSourceScope(priorJob,freshJob) || freshJob['registry_hash'] != registry['sha256']) {
      throw const SmartImportException('Destination or registry changed. Reopen the review.');
    }
    _checkDraftRevisions(fresh);
    final freshRows = SmartImportService.rows(fresh['records']);
    for (final id in wanted) {
      final current = _find(freshRows,id);
      final section = current==null?null:_find(SmartImportService.rows(fresh['sections']),current['section_id'].toString());
      if (current == null || old[id]?['revision'] != current['revision'] || !_editableRecord(current) || section==null || ['processing','excluded'].contains(section['status'])) {
        throw const SmartImportException('Selected records changed. Review the latest records before saving.');
      }
    }
    final expectedRevisions = <String,dynamic>{for(final id in wanted) id:_find(freshRows,id)!['revision']};
    _update(() => _refreshStorageSnapshot(fresh));
    final ready = _readyIds;
    final deferred = _reviewDeferrals(freshRows);
    _reviewDeferralReasons = deferred;
    final toReview = wanted.where((id) => _draftTexts.containsKey(id) ||
        !ready.contains(id) || deferred.containsKey(id) ||
        _find(freshRows,id)?['record_type'] == 'fixed_deposit_candidate').toList();
    final approved = (_job['approved_months'] as List).map((m) => m.toString()).toSet();
    final requests = <ImportJson>[];
    for (final id in toReview) {
      final r = _find(freshRows,id)!;
      final month = _targetMonth(r), original = _strictMonth(r['target_report_month']?.toString() ?? '');
      if (month == null || !approved.contains(month) || original != null && !approved.contains(original)) {
        throw const SmartImportException('Approve all selected original and corrected reporting months before saving.');
      }
      final decision = !_workspaceSelected.contains(id) || deferred.containsKey(id)
          ? 'deferred' : 'pending';
      requests.add({'id':id,'revision':r['revision'],'reviewed_values':_reviewValues(r),
        'target_report_month':month,'decision':['pending','deferred','skipped'].contains(decision) ? decision : 'pending'});
    }
    _update(() => _workLabel = requests.isEmpty
        ? 'Finishing checks…' : 'Checking records (0 / ${requests.length})…');
    for (var offset = 0; offset < requests.length; offset += 50) {
      if (!mounted || !_sameSession(actor)) return;
      if (_job['scope_revision'] != scopeRevision) {
        throw const SmartImportException('Destination changed. Reopen the saved review.');
      }
      final batch = requests.skip(offset).take(50).toList();
      _update(() => _workLabel = 'Checking records (${offset + 1}–${offset + batch.length} / ${requests.length})…');
      final liveRows = _workspaceRecords;
      for (final item in batch) {
        final row = _find(liveRows,item['id'].toString());
        if (row == null || row['revision'] != item['revision']) throw const SmartImportException('Record revision changed during review. Recheck remaining records.');
      }
      if (utf8.encode(jsonEncode({'action':'review','payload':{'job_id':jobId,'records':batch}})).length > 1900000) {
        throw const SmartImportException('Review is too large. Save fewer records at once.');
      }
      ImportJson next;
      try {
        next = await _api.review(jobId:jobId,records:batch);
      } on SmartImportException catch (failure) {
        if (!mounted || !_sameSession(actor)) return;
        if (failure.status != null && failure.status! < 500 && failure.status != 409) rethrow;
        // Read-only reconciliation of uncertain writes; never blindly retry
        // an edit with a newer revision or replace another reviewer's values.
        _update(() => _workLabel = 'Checking saved response…');
        try { next = await _api.get(jobId); } catch (_) { throw failure; }
        if (!mounted || !_sameSession(actor)) return;
        final observed = SmartImportService.rows(next['records']);
        if (!SmartImportWorkflow.sameSourceScope(freshJob,_map(next['job'])) ||
            batch.any((item) => !_reviewRequestRetained(item,_find(observed,item['id'].toString())))) {
          throw const SmartImportException('Review save could not be confirmed. Unsaved corrections are retained. Check the saved job before retrying.');
        }
      }
      if (!mounted || !_sameSession(actor)) return;
      if (!SmartImportWorkflow.sameSourceScope(freshJob,_map(next['job'])) ||
          batch.any((item) {
            final row = _find(SmartImportService.rows(next['records']),item['id'].toString());
            return row == null || item['revision'] is! int || row['revision'] != (item['revision'] as int)+1 || !_editableRecord(row);
          })) {
        throw const SmartImportException('Review response could not be verified. Unsaved corrections were retained.');
      }
      final returned = SmartImportService.rows(next['records']);
      for(final item in batch) { expectedRevisions[item['id'].toString()] = (item['revision'] as int)+1; }
      final concurrentChange = expectedRevisions.entries.any((e) {
        final r = _find(returned,e.key);
        return r == null || r['revision'] != e.value || !_editableRecord(r);
      });
      final notRetained = <String>{};
      for(final item in batch) {
        final key=item['id'].toString(), draft=_draftTexts[item['id'].toString()];
        if(draft==null) continue;
        final row=_find(returned,key)!;
        final actual=_map(row['reviewed_values']), expected=_map(item['reviewed_values']);
        final definitions={for(final f in _fields(row)) f['name']:f};
        for(final field in draft.keys) {
          if(field==_monthField) {if(row['target_report_month']!=item['target_report_month'])notRetained.add(key);}
          else if(definitions[field]==null||!_sameReviewedValue(definitions[field]!,expected[field],actual[field])) {notRetained.add(key);}
        }
      }
      _update(() {
        _refreshStorageSnapshot(next);
        for (final item in batch) {
          final id=item['id'].toString();
          if(notRetained.contains(id)) {_draftRevisions[id]=_find(returned,id)?['revision'];}
          else {_draftTexts.remove(id); _draftRevisions.remove(id);}
        }
      });
      if(concurrentChange) {
        _update((){_workspaceSelected.clear();_resetSelection();_saveStep=false;_syncJobHistory();});
        throw const SmartImportException('Another review changed selected records while saving. Review and select the latest records before continuing.');
      }
      if(notRetained.isNotEmpty) throw const SmartImportException('The server did not retain every correction. Unsaved text remains in the review; check the affected fields before retrying.');
    }
    if (!mounted || !_sameSession(actor)) return;
    _update(() {
      _selectedImport..clear()..addAll(_workspaceSelected.intersection(_readyIds));
      _syncJobHistory();
    });
  }

  // This is a one-time choice after validation, not an automatic import or
  // silent deselection. Unready records remain staged in the saved job.
  Future<bool> _confirmReadySubset(String actor) async {
    final eligible = _workspaceSelected.intersection(_readyIds);
    final blocked = _workspaceSelected.difference(eligible);
    if (blocked.isEmpty) return eligible.isNotEmpty;
    final first = _workspaceRecords.firstWhere((r) => blocked.contains(_recordKey(r)));
    final moduleLabel = _reviewGroupLabel(first);
    final blockers = _map(first['field_issues']).entries.where((e) =>
        _map(e.value)['blocking'] == true);
    final message = _reviewDeferralReasons[_recordKey(first)] ??
        (blockers.isEmpty ? null : _map(blockers.first.value)['message']?.toString());
    final reason = message == null || message.trim().isEmpty
        ? 'Check the amber fields or enter missing records in the relevant report section.'
        : '$moduleLabel: $message';
    _focusReviewRecord(first);
    if (eligible.isEmpty) {
      throw SmartImportException('No selected records are ready to import. $reason');
    }
    _update(() => _workLabel = 'Checks complete');
    final accept = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: const Text('Some records need attention'),
        content: Text('${eligible.length} records are ready. ${blocked.length} need correction.\n\n$reason\n\nContinue with the ready records only? The others will remain in the draft.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Review records')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text('Continue with ${eligible.length}')),
        ],
      ),
    );
    if (!mounted || !_sameSession(actor) || accept != true) return false;
    // Do not expand the approved subset even if other records became ready.
    if (!_readyIds.containsAll(eligible) || !_workspaceSelected.containsAll(eligible)) {
      throw const SmartImportException('Records changed. Review the latest selection.');
    }
    _update(() {
      _workspaceSelected.retainAll(eligible);
      _selectedImport..clear()..addAll(eligible);
      _syncJobHistory();
    });
    return true;
  }
  bool _reviewRequestRetained(ImportJson request, ImportJson? row) {
    if (row == null || row['apply_status'] != 'not_applied' ||
        request['revision'] is! int || row['revision'] != (request['revision'] as int)+1 ||
        row['target_report_month'] != request['target_report_month'] ||
        row['review_decision'] != request['decision']) return false;
    final expected = _map(request['reviewed_values']), actual = _map(row['reviewed_values']);
    if (expected.length != actual.length || !actual.keys.toSet().containsAll(expected.keys)) return false;
    final definitions = {for (final f in _fields(row)) f['name']:f};
    return expected.entries.every((e)=>definitions[e.key]!=null &&
        _sameReviewedValue(definitions[e.key]!,e.value,actual[e.key]));
  }
  void _syncJobHistory() {
    if (_snapshot == null || _job.isEmpty) return;
    final job = _job;
    final prior = _jobs.firstWhere((r) => r['id'] == job['id'],orElse:() => <String,dynamic>{});
    _jobs = [{...prior,...job,'counts':_snapshot!['counts'],'status':_snapshot!['status']},
      ..._jobs.where((r) => r['id'] != job['id'])];
  }
  Future<bool?> _confirmReportingMonths(List<DateTime> months) => showDialog<bool>(
    context: context, builder: (c) => AlertDialog(
      title: const Text('Confirm reporting months'),
      content: SingleChildScrollView(child: Text(months.map((m) => _monthLabel(SmartImportService.month(m))).join(', '))),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Confirm')),
      ],
    ));

  Future<void> _prepareWorkspace({required bool draft}) => _run(() async {
    final actor = _api.actorId;
    if (actor == null) throw const SmartImportException('Please sign in again.');
    _checkWorkspaceInput(committing:!draft);
    if (!_scopeLocked) _checkAvailablePrimaryMonth();
    if (_localReview && _workspaceRecords.isEmpty) {
      throw const SmartImportException('Scan a document containing records first.');
    }
    if (!mounted || !_sameSession(actor)) return;
    // Confirm any pending destination changes before saving. The updated
    // server guard resets storage proof only for an uncommitted new filing path.
    final outside = _selectedOutsideScope;
    if (_scopeLocked && outside.isNotEmpty) {
      throw const SmartImportException('This import has committed records or storage is in progress. Select reporting months within its saved scope.');
    }
    final confirmedMonths = (_job['approved_months'] is List
        ? (_job['approved_months'] as List).map((m) => m.toString()).toSet()
        : <String>{});
    final needsDraftMonths = !_scopeLocked && !confirmedMonths.containsAll(_availableDraftMonths);
    if (_localReview || !SmartImportTransaction.scopeReady(_job) || _changingDestination || outside.isNotEmpty || needsDraftMonths) {
      final selection = _destinationSelection();
      final months = selection['months'] as List<DateTime>;
      // No month chips. Ask once, only for a multi-month scope being confirmed.
      if (months.length > 1) {
        final accepted = await _confirmReportingMonths(months);
        if (accepted != true || !mounted || !_sameSession(actor)) return;
      }
      await _confirmDestinationWork(actor, selection);
      if (!mounted || !_sameSession(actor) || _localReview) return;
    }
    if (!SmartImportTransaction.scopeReady(_job)) throw const SmartImportException('Confirm the destination before saving.');
    await _persistWorkspace(actor);
    if (!mounted || !_sameSession(actor)) return;
    if (!draft) {
      if (!await _confirmReadySubset(actor)) return;
      if (!mounted || !_sameSession(actor)) return;
    }
    if (draft) {
      try {
        await _storeOriginalWork(actor);
        if (!mounted || !_sameSession(actor)) return;
        if (!SmartImportTransaction.storageReady(_job)) throw const SmartImportException('Original file archive is incomplete.');
      } on SmartImportException {
        if (mounted && _sameSession(actor)) _update(() {
          _syncJobHistory(); _saveStep=false;
          _success='Draft saved. Retry the original-file archive.';
        });
        rethrow;
      }
      _update(() { _syncJobHistory(); _tab=2; _historySearch=''; _historyController.clear(); _saveStep=false;
        _success='Draft saved. Original archived in Google Drive.'; });
    } else {
      _update(() { _saveStep=true; _success=null; });
      if(_workspaceScroll.hasClients) _workspaceScroll.jumpTo(0);
    }
  },label:draft?'Saving draft…':'Checking records…');
  Future<void> _saveAndImport() => _run(() async {
    if (!_saveStep || _transactionLocked || _draftTexts.isNotEmpty || !_readyIds.containsAll(_workspaceSelected) || _workspaceSelected.isEmpty) return;
    final actor = _api.actorId;
    if (actor == null) throw const SmartImportException('Please sign in again.');
    if (!SmartImportTransaction.storageReady(_job)) await _storeOriginalWork(actor);
    if (!mounted || !_sameSession(actor)) return;
    if (!SmartImportTransaction.storageReady(_job)) throw const SmartImportException('Original must be verified before import.');
    // Keep the busy lock across storage, final confirmation and commit.
    if (!_activeSelection.containsAll(_workspaceSelected) || _activeSelection.length != _workspaceSelected.length) {
      _update(() => _saveStep=false);
      throw const SmartImportException('Records changed during storage. Review and validate the selection again.');
    }
    await _confirmImportWork(actor);
  },label:'Preparing import…');

  Future<void> _navigate(int tab) async {
    if (_busy || tab == _tab) return;
    if (_pendingStart != null && _tab == 1) {
      _update(() => _error='Resolve the pending draft request before leaving this review.'); return;
    }
    if (_draftTexts.isNotEmpty || _changingDestination || _destinationDraftOrigin != null) {
      final discard = await showDialog<bool>(context:context,builder:(c)=>AlertDialog(
        title:const Text('Unsaved corrections'),content:const Text('Save the draft to keep your corrections, or discard unsaved changes before leaving.'),
        actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Keep reviewing')),
          TextButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Discard changes'))]));
      if (discard != true || !mounted) return;
      _update(() {
        if (_destinationDraftOrigin != null) {
          _invalidateScan(); _clearWorkspace();
          _fileName = null; _fileSize = null; _fileBytes = null; _mimeType = null;
          _localReview = false; _destinationKey = null;
        } else {
          _draftTexts.clear(); _draftRevisions.clear();
          if (_changingDestination) _initializeDestination(force:true);
        }
      });
    }
    _update(() { _syncJobHistory(); _tab=tab; _saveStep=false; _dragHover=false; _error=null; _success=null; });
  }
  bool _isMultilineReviewField(ImportJson field) {
    if (field['type'] != 'text') return false;
    final name = field['name'].toString();
    return name == 'challenge' ||
        name == 'action_taken' ||
        RegExp(r'description|remarks|details|resolution|address|name|company|comment|action|notes')
            .hasMatch(name);
  }

  Widget _cell(ImportJson r, ImportJson field) {
    final name = field['name'].toString();
    final savedCorrection = !_localReview &&
        _initialValues(r).containsKey(name) &&
        !_sameReviewedValue(
          field,
          _map(r['proposed_values'])[name],
          _initialValues(r)[name],
        );
    final choices = field['enum'] is List
        ? (field['enum'] as List).map((v) => v.toString()).join(' / ')
        : null;
    final isDate = field['type'] == 'date';

    return Padding(
      key: ValueKey('review-cell:${_recordKey(r)}:$name'),
      padding: _reviewCellPadding,
      child: _WorkspaceTextField(
        key: ValueKey('${_localReview ? "local" : "staged"}:${_recordKey(r)}:$name'),
        value: _draftText(r, name),
        edited: _changed(r, name) || savedCorrection,
        enabled: _canEditRecord(r),
        label: _fieldLabel(field),
        needsReview: _fieldNeedsReview(r, field),
        hint: isDate ? 'DD-MM-YYYY' : field['type'] == 'boolean' ? 'Yes / No' : null,
        calendar: isDate,
        choices: choices,
        multiline: _isMultilineReviewField(field),
        wrapFully: ['challenge', 'action_taken'].contains(name),
        onChanged: (value) => _editField(r, name, value),
      ),
    );
  }
  Widget _reviewTableCell(ImportJson r, ImportJson field) {
    if (_reviewGroupKey(r) != 'finance_utilities') return _cell(r,field);
    for (final definition in _fields(r)) {
      if (definition['name'] == field['name']) return _cell(r,definition);
    }
    // A standalone water bill cannot edit electricity fields, even if both
    // types share the visible category. Preserve column alignment without
    // writing unsupported values.
    return const SizedBox.shrink();
  }
  Widget _reportMonthCell(ImportJson r) {
    final current = _targetMonth(r);
    final raw = _draftText(r, _monthField);
    final approved = (_job['approved_months'] as List? ?? [])
        .map((m) => m.toString())
        .toSet();
    final options = _reportMonthsReady
        ? _availableReportMonths
            .where((m) => !_scopeLocked || approved.contains(m))
            .toList()
        : <String>[];
    final value = options.contains(current) ? current : null;
    final editable = _canEditRecord(r);
    final needsReview = editable &&
        (current == null || (_reportMonthsReady && !options.contains(current)));
    final style = _reviewCellTextStyle(context, _changed(r, _monthField));
    final label = current == null
        ? (raw.isEmpty ? 'Select month' : raw)
        : _fullMonthLabel(current);

    Widget monthText(String text) => Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: style,
        );

    return Padding(
      padding: _reviewCellPadding,
      child: _ReviewCellFrame(
        needsReview: needsReview,
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            isDense: true,
            isExpanded: true,
            value: value,
            iconSize: _reviewCellIconSize,
            style: style,
            hint: monthText(label),
            disabledHint: monthText(label),
            items: [
              for (final month in options)
                DropdownMenuItem<String>(
                  value: month,
                  child: monthText(_fullMonthLabel(month)),
                ),
            ],
            onChanged: editable && options.isNotEmpty
                ? (value) {
                    if (value != null) _editField(r, _monthField, value);
                  }
                : null,
          ),
        ),
      ),
    );
  }
  Widget _workspaceTable(List<ImportJson> records, {required bool processed}) {
    final groups = <String,List<ImportJson>>{};
    for (final r in records) { groups.putIfAbsent(_reviewGroupKey(r),()=>[]).add(r); }
    if (groups.isEmpty) return _notice('No records detected. Try another scan or enter values manually.');
    final filtered = records.where((r) {
      final matches = _reviewSearch.trim().isEmpty || [_reviewGroupLabel(r),..._map(r['source_values']).values,..._initialValues(r).values,...?_draftTexts[_recordKey(r)]?.values,r['target_report_month'], _map(r['source_evidence'])['excel_sheet'],
          _fullMonthLabel(_targetMonth(r) ?? '')]
          .join(' ').toLowerCase().contains(_reviewSearch.trim().toLowerCase());
      return matches;
    }).toList();
    final type = groups.containsKey(_reviewCategory) ? _reviewCategory! : groups.keys.first;
    final rows = filtered.where((r)=>_reviewGroupKey(r)==type).toList();
    final categoryRecords = groups[type]!;
    final availableFields = _reviewTableFields(categoryRecords, _workspaceRecords);
    final defaultFields = _defaultReviewTableFields(categoryRecords, availableFields);
    final optionalExpanded = _expandedReviewCategories.contains(type);
    final hasHiddenFields = defaultFields.length < availableFields.length;
    final fields = optionalExpanded ? availableFields : defaultFields;
    final waterOnly = type == 'finance_utilities' && _standaloneUtilityPrefix(_workspaceRecords) == 'water_';
    const waterLabels = <String,String>{
      'water_m3': 'Water Consumption (m³)', 'water_bill_rm': 'Total Bill (RM)',
      'water_period_start': 'Start Date', 'water_period_end': 'End Date',
    };
    String headerLabel(ImportJson f) => waterOnly
        ? (waterLabels[f['name']] ?? _fieldLabel(f)) : _fieldLabel(f);
    final pages = rows.isEmpty?1:(rows.length+_rowsPerPage-1)~/_rowsPerPage;
    final page = _reviewPage.clamp(0,pages-1).toInt();
    final shown = rows.skip(page*_rowsPerPage).take(_rowsPerPage).toList();
    final selectable = processed ? <String>{} : rows.where(_canEditRecord).map(_recordKey).toSet();
    final count = selectable.intersection(_workspaceSelection).length;
    Widget header(String label) => Padding(padding:const EdgeInsets.symmetric(horizontal:8,vertical:11),child:Text(label,style:const TextStyle(fontSize:12,fontWeight:FontWeight.w600,color:Colors.black54)));
    final widths = <int, TableColumnWidth>{
      0: FixedColumnWidth(processed ? 100 : 48),
      for (var i = 0; i <= fields.length; i++)
        i + 1: const FixedColumnWidth(_reviewColumnWidth),
    };
    final total = (processed ? 100.0 : 48.0) + _reviewColumnWidth * (fields.length + 1);
    return _surface(Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      _sectionTitle('Records'),
      const SizedBox(height:10),
      Wrap(spacing:10,runSpacing:8,crossAxisAlignment:WrapCrossAlignment.center,children:[
        ConstrainedBox(constraints:const BoxConstraints(maxWidth:340),child:DropdownButtonFormField<String>(
          key:ValueKey('record-category:$type'),value:type,isExpanded:true,
          decoration:_reviewInput('Filter category'),
          items:[for(final entry in groups.entries) DropdownMenuItem<String>(value:entry.key,
            child:Text('${_reviewGroupLabel(entry.value.first)} (${entry.value.length})',overflow:TextOverflow.ellipsis))],
          onChanged:_busy?null:(value){if(value==null)return;_update((){_reviewCategory=value;_reviewPage=0;});
            if(_tableScroll.hasClients)_tableScroll.jumpTo(0); })),
        ConstrainedBox(constraints:const BoxConstraints(maxWidth:250),child:TextField(controller:_reviewSearchController,decoration:_reviewInput(null,icon:Icons.search,hint:'Search records'),onChanged:_busy?null:(v)=>_update((){_reviewSearch=v;_reviewPage=0;}))),
        if (!processed) ...[
          TextButton(onPressed:selectable.isEmpty?null:()=>_update((){if(count==selectable.length){_workspaceSelection.removeAll(selectable);}else{_workspaceSelection.addAll(selectable);}}),child:Text(count==selectable.length&&count>0?'Clear results':'Select results')),
          Text('$count selected here',style:TextStyle(fontSize:12,color:_muted)),
        ],
        if (hasHiddenFields || optionalExpanded)
          OutlinedButton.icon(
            onPressed: _busy || _transactionLocked
                ? null : () => _toggleOptionalReviewFields(type),
            icon: Icon(optionalExpanded ? Icons.visibility_off_outlined
                : Icons.view_column_outlined, size: 17),
            label: Text(optionalExpanded
                ? 'Hide empty optional fields' : 'Show optional fields'),
          ),
      ]),const SizedBox(height:9),
      if(rows.isEmpty) const Padding(padding:EdgeInsets.all(20),child:Center(child:Text('No matching records.')))
      else LayoutBuilder(builder:(context,c)=>Scrollbar(controller:_tableScroll,thumbVisibility:true,child:SingleChildScrollView(controller:_tableScroll,scrollDirection:Axis.horizontal,
        child:SizedBox(width:total>c.maxWidth?total:c.maxWidth,child:Padding(padding:const EdgeInsets.only(bottom:12),child:Table(
          columnWidths:widths,defaultVerticalAlignment:TableCellVerticalAlignment.top,
          border:TableBorder(horizontalInside:BorderSide(color:_line)),children:[
            TableRow(decoration:const BoxDecoration(color:Color(0xfff5f6f8)),children:[
              if (processed) header('Import status')
              else Checkbox(tristate:true,value:count==0?false:count==selectable.length?true:null,onChanged:selectable.isEmpty?null:(_)=>_update((){if(count==selectable.length){_workspaceSelection.removeAll(selectable);}else{_workspaceSelection.addAll(selectable);}})),
              for(final f in fields) header(headerLabel(f)),header('Reporting month')]),
            for(final r in shown) TableRow(key:ValueKey('row:${_recordKey(r)}'),children:[
              if (processed)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
                  child: Text(_processedReviewLabel(r), style: TextStyle(
                    fontSize: 12, fontWeight: FontWeight.w600,
                    color: ['applied','unchanged'].contains(r['apply_status'])
                        ? AppColors.success : _muted,
                  )),
                )
              else Tooltip(message: _map(r['source_evidence'])['excel_sheet'] == null ? 'Select record' : '${_map(r['source_evidence'])['excel_sheet']} · row ${_map(r['source_evidence'])['excel_row']}', child: Checkbox(value:_workspaceSelection.contains(_recordKey(r)),onChanged:_canEditRecord(r)?(v)=>_update((){if(v==true){_workspaceSelection.add(_recordKey(r));}else{_workspaceSelection.remove(_recordKey(r));}}):null)),
              for(final f in fields) _reviewTableCell(r,f),
              _reportMonthCell(r),
            ]),
          ])))))),
      if(rows.isNotEmpty) Wrap(alignment:WrapAlignment.end,crossAxisAlignment:WrapCrossAlignment.center,spacing:8,children:[
        Text('${page*_rowsPerPage+1}–${page*_rowsPerPage+shown.length} of ${rows.length}',style:TextStyle(fontSize:12,color:_muted)),
        IconButton(tooltip:'Previous page',onPressed:_busy||page==0?null:()=>_update(()=>_reviewPage=page-1),icon:const Icon(Icons.chevron_left)),
        Text('${page+1} / $pages'),IconButton(tooltip:'Next page',onPressed:_busy||page+1>=pages?null:()=>_update(()=>_reviewPage=page+1),icon:const Icon(Icons.chevron_right)),
      ]),
    ]),padding:const EdgeInsets.all(12));
  }
  List<ImportJson> get _excelSheetNotes {
    if (_localReview) {
      final notes = _scanResult?['excel_sheets'];
      if (notes is List) return SmartImportService.rows(notes);
      return [];
    }
    final sections = _snapshot?['sections'];
    if (sections is List) {
      for (final section in SmartImportService.rows(sections)) {
        final notes = _map(section['diagnostics'])['excel_sheets'];
        if (notes is List) return SmartImportService.rows(notes);
      }
    }
    return [];
  }

  Widget _reviewBody() {
    final pending = _pendingReviewRecords;
    final processed = _processedReviewRecords;
    final showProcessed = processed.isNotEmpty &&
        (_viewProcessedRecords || pending.isEmpty);
    final records = showProcessed ? processed : pending;
    final confirmed = !_localReview && SmartImportTransaction.scopeReady(_job);
    return Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      if(_pendingStart!=null) _notice('A previous draft request is unresolved. Retry the same request; fields are temporarily locked.'),
      if(_destinationDraftOrigin != null) _notice('New draft. Previous import history is retained.'),
      if(confirmed) _storageCard(_job,SmartImportTransaction.storageReady(_job)),
      if (_excelSheetNotes.isNotEmpty) _notice(_excelSheetNotes.map((s) =>
        '${s['sheet']}: ${s['status'] == 'mapped' ? '${s['records']} records' : s['status']}. ${s['message'] ?? ''}').join('\n')),
      if (processed.isNotEmpty)
        Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          ChoiceChip(
            label: Text('Pending (${pending.length})'),
            selected: !showProcessed,
            onSelected: _busy || _transactionLocked || pending.isEmpty
                ? null : (_) => _switchReviewRecords(false),
          ),
          ChoiceChip(
            label: Text('Import history (${processed.length})'),
            selected: showProcessed,
            onSelected: _busy || _transactionLocked
                ? null : (_) => _switchReviewRecords(true),
          ),
        ]),
      if (showProcessed)
        _notice('Previously imported or reversed records are read only. Edit imported records in their report sections.'),
      if(records.isNotEmpty) ...[
        if (!showProcessed)
          Wrap(alignment:WrapAlignment.end,spacing:6,children:[
            TextButton(onPressed:_busy||_transactionLocked||_pendingStart!=null?null:()=>_update(()=>_workspaceSelection.addAll(records.where(_canEditRecord).map(_recordKey))),child:const Text('Select all')),
            TextButton(onPressed:_busy||_transactionLocked||_pendingStart!=null||_workspaceSelection.isEmpty?null:()=>_update(()=>_workspaceSelection.clear()),child:const Text('Clear all')),
          ]),
        _workspaceTable(records, processed: showProcessed),
      ] else _notice('No records detected. Try another scan or enter values manually.'),
    ]);
  }
  bool _sameReviewedValue(ImportJson f,dynamic a,dynamic b) {
    if(a==b) return true;
    if(a==null||b==null) return false;
    final x=SmartImportWorkflow.normalize(f,a.toString()), y=SmartImportWorkflow.normalize(f,b.toString());
    return x!=null && y!=null ? x==y : a.toString()==b.toString();
  }
  Widget _saveBody() {
    final selected = _workspaceRecords.where((r)=>_workspaceSelected.contains(_recordKey(r))).toList();
    final counts=<String,int>{};
    for(final r in selected){final name=_reviewGroupLabel(r);counts[name]=(counts[name]??0)+1;}
    return _surface(Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      _sectionTitle('Import summary'),const SizedBox(height:14),
      Text(_propertyName(_job),style:const TextStyle(fontSize:17,fontWeight:FontWeight.w700)),
      Text('Reporting month: ${_monthLabel(_job['primary_report_month'])}'),
      if ((_job['approved_months'] as List? ?? []).length>1) Text('Approved months: ${(_job['approved_months'] as List? ?? []).map(_monthLabel).join(', ')}'),
      const Divider(height:28),for(final e in counts.entries) Padding(padding:const EdgeInsets.symmetric(vertical:6),child:Row(children:[Expanded(child:Text(e.key)),Text('${e.value} record(s)',style:const TextStyle(fontWeight:FontWeight.w600))])),
      const Divider(height:24),Row(children:[const Expanded(child:Text('Selected records',style:TextStyle(fontWeight:FontWeight.bold))),Text('${selected.length}',style:const TextStyle(fontSize:18,fontWeight:FontWeight.bold))]),
      const SizedBox(height:14),_storageCard(_job,SmartImportTransaction.storageReady(_job)),
    ]));
  }
  Widget _reviewFooter() {
    final selection = _workspaceSelection.length;
    final canPrepare = !_busy && !_transactionLocked && selection>0;
    final viewingHistory = !_saveStep && _processedReviewRecords.isNotEmpty &&
        (_viewProcessedRecords || _pendingReviewRecords.isEmpty);
    final readOnly = viewingHistory || (!_localReview &&
        (_job['processing_status']=='cancelled' || !_workspaceRecords.any(_editableRecord)));
    return Container(color:Colors.white,padding:const EdgeInsets.symmetric(horizontal:18,vertical:12),child:Wrap(alignment:WrapAlignment.spaceBetween,crossAxisAlignment:WrapCrossAlignment.center,spacing:12,runSpacing:8,children:[
      TextButton.icon(onPressed:_busy?null:(){if(_saveStep){_update(()=>_saveStep=false);}else{_navigate(_localReview && _destinationDraftOrigin == null ? 0 : 2);}},icon:const Icon(Icons.arrow_back,size:17),label:Text(_saveStep?'Back to review':'Back')),
      Text(readOnly?'Read only':'$selection selected${_draftTexts.isEmpty?"":" · ${_draftTexts.length} edited"}',style:const TextStyle(fontWeight:FontWeight.w600)),
      if(!readOnly) Wrap(spacing:8,runSpacing:8,children:[
        if(_pendingStart!=null) FilledButton.icon(onPressed:_busy?null:()=>_prepareWorkspace(draft:true),icon:const Icon(Icons.refresh),label:const Text('Retry draft request'))
        else if(_localReview && _workspaceRecords.isEmpty) ...[
          OutlinedButton(onPressed:_busy||_fileBytes==null?null:_scanDocument,child:const Text('Scan again')),
          FilledButton(onPressed:_canRecoverManually?_recoverUnrecognized:null,child:const Text('Enter values manually')),
        ] else if(_saveStep) ...[
          OutlinedButton(onPressed:_busy||_transactionLocked?null:()=>_prepareWorkspace(draft:true),child:const Text('Save draft')),
          FilledButton.icon(onPressed:_busy||_transactionLocked?null:_saveAndImport,icon:const Icon(Icons.check),label:Text('Save & import ($selection)')),
        ] else ...[
          OutlinedButton(onPressed:!_busy&&!_transactionLocked&&_workspaceRecords.any(_editableRecord)?()=>_prepareWorkspace(draft:true):null,child:const Text('Save draft')),
          FilledButton.icon(onPressed:canPrepare?()=>_prepareWorkspace(draft:false):null,icon:const Icon(Icons.arrow_forward),label:const Text('Continue')),
        ],
      ]),
    ]));
  }

  /// Reverse one committed batch, never a whole property or report.
  /// Every decision uses fresh server history and the server's rollback preview.
  Future<void> _reverseImport(ImportJson job) => _run(() async {
    if (_transactionLocked) {
      throw const SmartImportException('Resolve the pending transaction first.');
    }
    if (_pendingStart != null || _scanResult != null ||
        _draftTexts.isNotEmpty || _changingDestination) {
      throw const SmartImportException('Save or close the current import review before reversing another import.');
    }
    final actor = _api.actorId;
    if (actor == null) {
      throw const SmartImportException('Please sign in again.');
    }
    final rawJobId = job['id'];
    if (!SmartImportTransaction.uuid(rawJobId)) {
      throw const SmartImportException('Invalid import job. Refresh Import History.');
    }
    final jobId = rawJobId as String;
    final snapshot = await _api.get(jobId);
    if (!mounted || !_sameSession(actor)) return;
    final currentJob = _map(snapshot['job']);
    if (currentJob['id'] != jobId || currentJob['site_id'] != job['site_id']) {
      throw const SmartImportException('Import destination changed. Refresh Import History.');
    }
    final history = SmartImportService.rows(snapshot['history']);
    final reversed = {
      for (final entry in history)
        if (entry['event_kind'] == 'rollback_batch' && entry['job_id'] == jobId)
          entry['reverses_log_id'],
    };
    final batches = history.where((entry) =>
        entry['event_kind'] == 'import_batch' && entry['job_id'] == jobId &&
        SmartImportTransaction.uuid(entry['id']) &&
        entry['site_id'] == currentJob['site_id'] &&
        !reversed.contains(entry['id'])).toList()
      ..sort((a, b) => (b['performed_at']?.toString() ?? '')
          .compareTo(a['performed_at']?.toString() ?? ''));
    if (batches.isEmpty) {
      _update(() {
        _jobs = [for (final row in _jobs)
          if (row['id'] == jobId)
            {...row, ...currentJob, 'counts': snapshot['counts'], 'status': snapshot['status']}
          else row];
        _success = 'No unreversed imports remain for this file.';
      });
      return;
    }
    final batch = batches.length == 1
        ? batches.single
        : await _chooseReverseBatch(batches);
    if (batch == null || !mounted || !_sameSession(actor)) return;
    final batchId = batch['id'] as String;
    _update(() => _workLabel = 'Checking reversal safety…');
    final preview = await _api.rollbackPreview(jobId, batchId);
    if (!mounted || !_sameSession(actor)) return;
    if (preview['batch_id'] != batchId) {
      throw const SmartImportException('Reversal preview could not be verified. Refresh Import History.');
    }
    final changes = SmartImportService.rows(preview['changes']);
    final eligible = preview['eligible'] == true && changes.isNotEmpty &&
        preview['blocked_count'] == 0 && preview['change_count'] == changes.length &&
        changes.every((change) => change['eligible'] == true &&
            ['remove', 'restore', 'unchanged'].contains(change['action']));
    if (!eligible) {
      await _showReverseBlocked(preview, changes);
      return;
    }
    // This only constructs the request. No write occurs until the user confirms.
    final request = SmartImportTransaction.rollback(
      jobId: jobId, batchId: batchId, preview: preview,
      operationId: SmartImportService.newId(),
    );
    final confirmed = await _confirmReverseBatch(batch, changes);
    if (confirmed != true || !mounted || !_sameSession(actor)) return;
    if (_transactionLocked) {
      throw const SmartImportException('Resolve the pending transaction first.');
    }
    // Retain the exact operation ID and payload; the server rechecks the
    // preview hash and executes or rejects the whole batch atomically.
    await _submitTransaction(request, actor);
  }, label: 'Loading import history…');

  Future<ImportJson?> _chooseReverseBatch(List<ImportJson> batches) =>
      showDialog<ImportJson>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.transparent,
          title: const Text('Choose an import to reverse'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('Reverse one batch at a time, starting with the newest.'),
                  const SizedBox(height: 12),
                  for (final batch in batches)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(_dateLabel(batch['performed_at'])),
                      subtitle: Text('${_map(batch['summary_snapshot'])['selected_records'] ?? '—'} records · ${_monthLabel(batch['primary_report_month'])}'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.pop(dialogContext, batch),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          ],
        ),
      );

  Future<void> _showReverseBlocked(ImportJson preview, List<ImportJson> changes) async {
    final reasons = <String>{
      if (preview['reason'] != null) _display(preview['reason']),
      for (final change in changes)
        if (change['eligible'] != true && change['reason'] != null)
          _display(change['reason']),
    };
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        title: const Text('Import cannot be reversed'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (reasons.isEmpty) const Text('This batch is no longer eligible for reversal.'),
                for (final reason in reasons)
                  Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(reason)),
                const Text('No records were changed.'),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Close')),
        ],
      ),
    );
  }

  Future<bool?> _confirmReverseBatch(ImportJson batch, List<ImportJson> changes) {
    final removed = changes.where((c) => c['action'] == 'remove').length;
    final restored = changes.where((c) => c['action'] == 'restore').length;
    final unchanged = changes.where((c) => c['action'] == 'unchanged').length;
    final months = changes.map((c) => c['target_month']?.toString())
        .whereType<String>().toSet().toList()..sort();
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        title: const Text('Reverse this import?'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_display(batch['site_name']), style: const TextStyle(fontWeight: FontWeight.w600)),
                Text(_display(batch['source_file_name'])),
                Text(months.isEmpty ? _monthLabel(batch['primary_report_month']) : months.map(_monthLabel).join(', ')),
                Text('Imported ${_dateLabel(batch['performed_at'])}', style: TextStyle(color: _muted, fontSize: 12)),
                const Divider(height: 24),
                Text('New records to remove: $removed'),
                Text('Updated records to restore: $restored'),
                if (unchanged > 0) Text('Unchanged records: $unchanged'),
                const SizedBox(height: 12),
                const Text('Only this batch will be reversed. The original file and import history will be kept.'),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.red, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Reverse import'),
          ),
        ],
      ),
    );
  }

  Widget _historyView() {
    final query = _historySearch.trim().toLowerCase();
    final visibleJobs = _jobs.where((r)=>query.isEmpty || [r['file_name'],_propertyName(r),
      _monthLabel(r['primary_report_month']),r['primary_report_month'],r['created_by_name'],
      SmartImportWorkflow.jobStatus(r)].join(' ').toLowerCase().contains(query)).toList();
    return Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      TextField(controller:_historyController,decoration:_reviewInput(null,icon:Icons.search,hint:'Search imports'),
        onChanged:(v)=>_update(()=>_historySearch=v)),
      const SizedBox(height:12),
      if(visibleJobs.isEmpty && !_busy) _surface(Padding(padding:const EdgeInsets.all(16),child:Center(
        child:Text(query.isEmpty?'No imports yet.':'No matching imports.',style:TextStyle(color:_muted))))),
      for(final job in visibleJobs) Padding(padding:const EdgeInsets.only(bottom:8),child:_historyRow(job)),
      if(_moreJobs) Align(alignment:Alignment.center,child:TextButton(onPressed:_busy?null:_loadMore,child:const Text('Load more'))),
    ]);
  }

  Widget _historyRow(ImportJson job) {
    final status = SmartImportWorkflow.jobStatus(job);
    final canResume = SmartImportWorkflow.canResume(job);
    final stored = SmartImportTransaction.storageReady(job);
    final counts = _map(job['counts']);
    final imported = counts['imported'] ?? 0;
    final pending = counts['pending'] ?? 0;
    final rolledBack = counts['rolled_back'] ?? counts['reversed'] ?? 0;
    final file = Row(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Icon(_isSpreadsheet(job['mime_type'])?Icons.table_chart_outlined:
        job['mime_type']?.toString().startsWith('image/')==true?Icons.image_outlined:Icons.picture_as_pdf_outlined,
        color:AppColors.red,size:25),
      const SizedBox(width:10),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text(_display(job['file_name']),style:const TextStyle(fontWeight:FontWeight.w700),maxLines:2,overflow:TextOverflow.ellipsis),
        const SizedBox(height:4),
        Text('${_propertyName(job)} · ${_monthLabel(job['primary_report_month'])}',style:TextStyle(color:_muted,fontSize:12)),
        Text('${_dateLabel(job['created_at'])} · ${_display(job['created_by_name'])}',style:TextStyle(color:_muted,fontSize:12)),
      ])),
    ]);
    final summary = Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Text(status,style:TextStyle(fontWeight:FontWeight.w600,color:status=='Imported'?AppColors.success:status=='Failed'?AppColors.error:_muted,fontSize:13)),
      if(counts.isNotEmpty) Text([
        if(imported!=0 || (pending==0 && rolledBack==0)) '$imported imported',
        if(pending!=0) '$pending pending',
        if(rolledBack!=0) '$rolledBack reversed',
      ].join(' · '),style:TextStyle(color:_muted,fontSize:12)),
      if(!stored && canResume) Text(job['storage_status']=='failed'?'Archive failed':'Archive pending',style:const TextStyle(color:AppColors.warning,fontSize:12)),
    ]);
    final actions = Wrap(spacing:4,runSpacing:4,crossAxisAlignment:WrapCrossAlignment.center,children:[
      TextButton(onPressed:_busy?null:()=>_open(job['id'].toString()),child:Text(canResume?'Resume draft':'View records')),
      if(_verifiedDriveUrl(job)!=null) TextButton.icon(onPressed:_busy?null:()=>_openOriginal(job),icon:const Icon(Icons.open_in_new,size:16),label:const Text('Original')),
      if (imported is num && imported > 0)
        OutlinedButton.icon(
          onPressed: _busy || _transactionLocked ? null : () => _reverseImport(job),
          icon: const Icon(Icons.undo, size: 16),
          label: const Text('Reverse import'),
          style: OutlinedButton.styleFrom(foregroundColor: AppColors.red),
        ),
    ]);
    return _surface(LayoutBuilder(builder:(context,c)=>c.maxWidth>=820
      ? Row(crossAxisAlignment:CrossAxisAlignment.center,children:[Expanded(flex:4,child:file),const SizedBox(width:14),Expanded(flex:2,child:summary),const SizedBox(width:8),actions])
      : Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[file,const SizedBox(height:8),summary,Align(alignment:Alignment.centerRight,child:actions)])),padding:const EdgeInsets.all(12));
  }

  Widget _uploadDestination() {
    const names = ['January','February','March','April','May','June','July','August','September','October','November','December'];
    final year = DateTime.now().year;
    final years = <int>{for (var y = year - 10; y <= year + 5; y++) y, if (_uploadYear != null) _uploadYear!}.toList()..sort((a,b) => b.compareTo(a));
    final hasSelectedSite = _destinationSites.any((r) => r['id'].toString() == _uploadSite);
    final String? selected = hasSelectedSite ? _uploadSite : (_openedFromReport ? null : '');
    final canEdit = !_busy && _pendingStart == null && _scanResult == null;
    final property = DropdownButtonFormField<String>(
      key: ValueKey('upload-property:$selected:${_destinationSites.length}'),
      value: selected, isExpanded: true,
      decoration: _reviewInput('Property', icon: Icons.apartment_outlined),
      hint: Text(_loadingDestinationSites ? 'Loading properties…' : 'Select property', overflow: TextOverflow.ellipsis),
      items: [
        if (!_openedFromReport) const DropdownMenuItem(value: '', child: Text('Auto-detect')),
        for (final site in _destinationSites) DropdownMenuItem(value: site['id'].toString(), child: Text(site['site_name']?.toString() ?? 'Property', overflow: TextOverflow.ellipsis)),
      ],
      onChanged: !canEdit || _loadingDestinationSites || (_openedFromReport && _destinationSites.isEmpty) ? null : (v) => _update(() => _uploadSite = v == '' ? null : v),
    );
    final period = Row(children: [
      Expanded(child: DropdownButtonFormField<int>(
        key: ValueKey('upload-month:$_uploadMonth'),
        value: _uploadMonth ?? (_openedFromReport ? null : 0), isExpanded: true,
        decoration: _reviewInput('Report month'), hint: const Text('Select month'),
        items: [
          if (!_openedFromReport) const DropdownMenuItem(value: 0, child: Text('Auto')),
          for (var i = 0; i < 12; i++) DropdownMenuItem(value: i + 1, child: Text(names[i], overflow: TextOverflow.ellipsis)),
        ],
        onChanged: !canEdit ? null : (v) => _update(() => _uploadMonth = v == 0 ? null : v),
      )),
      const SizedBox(width: 8),
      Expanded(child: DropdownButtonFormField<int>(
        key: ValueKey('upload-year:$_uploadYear'),
        value: _uploadYear ?? (_openedFromReport ? null : 0), isExpanded: true,
        decoration: _reviewInput('Year'), hint: const Text('Select year'),
        items: [
          if (!_openedFromReport) const DropdownMenuItem(value: 0, child: Text('Auto')),
          for (final y in years) DropdownMenuItem(value: y, child: Text('$y')),
        ],
        onChanged: !canEdit ? null : (v) => _update(() => _uploadYear = v == 0 ? null : v),
      )),
    ]);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      property, const SizedBox(height: 10), period,
      if (_destinationSitesError != null) ...[
        const SizedBox(height: 6), Text(_destinationSitesError!, style: const TextStyle(color: AppColors.error, fontSize: 12)),
        TextButton(onPressed: _busy || _loadingDestinationSites ? null : _loadDestinationSites, child: const Text('Retry loading properties')),
      ] else if (_openedFromReport && !_loadingDestinationSites && !hasSelectedSite) ...[
        const SizedBox(height: 6),
        const Text('Report property unavailable. Select an assigned property.', style: TextStyle(color: AppColors.error, fontSize: 12)),
      ],
    ]);
  }
  Widget _steps(int current) => Padding(padding:const EdgeInsets.only(bottom:14),child:Row(children:[
    for(var i=1;i<=3;i++) ...[
      Expanded(child:Row(children:[CircleAvatar(radius:13,backgroundColor:i<current?AppColors.success:i==current?AppColors.red:const Color(0xffe7e8eb),
        child:i<current?const Icon(Icons.check,size:15,color:Colors.white):Text('$i',style:TextStyle(fontSize:12,color:i==current?Colors.white:Colors.black54))),const SizedBox(width:6),
        Expanded(child:Text(['Upload','Review','Save'][i-1],style:TextStyle(fontSize:12,fontWeight:FontWeight.w600,color:i==current?AppColors.red:_muted)))])),
      if(i<3) const SizedBox(width:8),
    ],
  ]));
  Widget _reviewHeader() {
    final filename=_localReview?_fileName:_job['file_name']?.toString();
    final originalJob = _localReview ? _destinationDraftOrigin : _job;
    return _surface(Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      Row(children:[Container(width:42,height:42,decoration:BoxDecoration(color:AppColors.red.withValues(alpha:.08),borderRadius:BorderRadius.circular(10)),child:const Icon(Icons.fact_check_outlined,color:AppColors.red)),
      const SizedBox(width:12),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text(_saveStep?'Save':'Import Review',style:const TextStyle(fontSize:20,fontWeight:FontWeight.w700)),
        Text(filename??'Review your document',maxLines:2,overflow:TextOverflow.ellipsis,style:TextStyle(fontSize:12,color:_muted))])),
      if(originalJob != null && _verifiedDriveUrl(originalJob)!=null) TextButton.icon(onPressed:_busy?null:()=>_openOriginal(originalJob),icon:const Icon(Icons.open_in_new,size:16),label:const Text('Original file')),
      ]),
      if(!_saveStep) ...[const Divider(height:24),_destinationFields()],
    ]),padding:const EdgeInsets.all(12));
  }
  Widget _tabButton(String title,int tab,IconData icon) {
    final active=tab==0?_tab!=2:_tab==tab;
    return InkWell(borderRadius:BorderRadius.circular(6),onTap:_busy||active?null:()=>_navigate(tab),child:Container(padding:const EdgeInsets.symmetric(horizontal:12,vertical:12),
      decoration:BoxDecoration(border:Border(bottom:BorderSide(width:2,color:active?AppColors.red:Colors.transparent))),child:Row(mainAxisSize:MainAxisSize.min,children:[
        Icon(icon,size:17,color:active?AppColors.red:_muted),const SizedBox(width:7),Text(title,style:TextStyle(fontWeight:active?FontWeight.w700:FontWeight.w500,color:active?AppColors.red:_muted))])));
  }
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar:AppCommonAppBar(title:'Import Data',onRefresh:(){_reload();}),
    body:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      Container(color:Colors.white,padding:EdgeInsets.fromLTRB(MediaQuery.sizeOf(context).width<900?68:14,0,12,0),child:Wrap(spacing:10,children:[
        _tabButton('Import File',0,Icons.upload_file_outlined),_tabButton('Import History',2,Icons.history),
      ])),const Divider(height:1),
      if(_busy)_progress(),
      Expanded(child:ListView(controller:_workspaceScroll,padding:EdgeInsets.all(MediaQuery.sizeOf(context).width<650?10:18),children:[
        if(_error!=null)_notice(_error!,error:true),if(_success!=null)_notice(_success!),_pendingBanner(),
        if(_tab==0)...[_steps(1),_upload()]
        else if(_tab==1)...[_steps(_saveStep?3:2),_reviewHeader(),const SizedBox(height:12),if(_saveStep)_saveBody() else _reviewBody()]
        else _historyView(),
      ])),
      if(_tab==1)...[const Divider(height:1),_reviewFooter()],
    ]),
  );
}

// Browser-only drop target; the existing Smart Import extractor and journal
// are already Web-only. No additional package or global JS bootstrap needed.
@JS('crypto')
external _ImportCrypto get _importCrypto;
extension type _ImportCrypto(JSObject _) implements JSObject {
  external _ImportSubtleCrypto get subtle;
}
extension type _ImportSubtleCrypto(JSObject _) implements JSObject {
  external JSPromise<JSArrayBuffer> digest(JSString algorithm, JSUint8Array data);
}
@JS('document')
external _ImportBrowserDocument get _importDocument;
extension type _ImportBrowserDocument(JSObject _) implements JSObject {
  external void addEventListener(JSString type, JSFunction listener);
  external void removeEventListener(JSString type, JSFunction listener);
}
extension type _ImportDragEvent(JSObject _) implements JSObject {
  external double get clientX;
  external double get clientY;
  external _ImportDataTransfer? get dataTransfer;
  external void preventDefault();
}
extension type _ImportDataTransfer(JSObject _) implements JSObject {
  external _ImportFileList get files;
}
extension type _ImportFileList(JSObject _) implements JSObject {
  external int get length;
  external _ImportBrowserFile? item(int index);
}
extension type _ImportBrowserFile(JSObject _) implements JSObject {
  external String get name;
  external int get size;
  external JSPromise<JSArrayBuffer> arrayBuffer();
}



// One visible outline for text, numeric, date and month inputs. The border
// belongs to this frame, not InputDecorator: icon and text intrinsic heights
// can no longer change the size of a single-line input's visible outline.
class _ReviewCellFrame extends StatefulWidget {
  const _ReviewCellFrame({
    required this.child,
    this.needsReview = false,
    this.multiline = false,
  });

  final Widget child;
  final bool needsReview;
  final bool multiline;

  @override
  State<_ReviewCellFrame> createState() => _ReviewCellFrameState();
}

class _ReviewCellFrameState extends State<_ReviewCellFrame> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final borderColor = widget.needsReview
        ? AppColors.warning
        : _focused
            ? AppColors.red
            : AppColors.border;

    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (mounted && _focused != focused) {
          setState(() => _focused = focused);
        }
      },
      child: Container(
        width: double.infinity,
        height: widget.multiline ? null : _reviewCellHeight,
        constraints: const BoxConstraints(minHeight: _reviewCellHeight),
        alignment: widget.multiline ? Alignment.topLeft : Alignment.centerLeft,
        padding: widget.multiline
            ? _reviewMultilinePadding
            : _reviewSingleLinePadding,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(_reviewCellRadius),
          border: Border.all(color: borderColor),
        ),
        child: widget.child,
      ),
    );
  }
}

// Real editable, prefilled input. The controller is keyed to the record and
// field, not to its text, so typing never resets the cursor or loses focus.
class _WorkspaceTextField extends StatefulWidget {
  const _WorkspaceTextField({super.key,required this.value,required this.edited,required this.enabled,
    required this.label,required this.onChanged,this.hint,this.needsReview=false,this.choices,this.multiline=false,this.wrapFully=false,this.calendar=false});
  final String value,label;
  final bool edited,enabled,multiline,needsReview,wrapFully,calendar;
  final String? hint,choices;
  final ValueChanged<String> onChanged;
  @override
  State<_WorkspaceTextField> createState()=>_WorkspaceTextFieldState();
}
class _WorkspaceTextFieldState extends State<_WorkspaceTextField> {
  late final TextEditingController _controller;
  final FocusNode _focusNode = FocusNode();
  String get _visibleValue => widget.calendar ? _reviewDateDisplay(widget.value) : widget.value;
  @override
  void initState(){
    super.initState();
    _controller=TextEditingController(text:_visibleValue);
    _focusNode.addListener(_formatDateOnBlur);
  }
  void _formatDateOnBlur(){
    if(!widget.calendar || _focusNode.hasFocus) return;
    final text=_reviewDateDisplay(_controller.text);
    if(text!=_controller.text){
      _controller.value=TextEditingValue(text:text,selection:TextSelection.collapsed(offset:text.length));
    }
  }
  @override
  void didUpdateWidget(covariant _WorkspaceTextField oldWidget){
    super.didUpdateWidget(oldWidget);
    // Do not reformat a partially edited date while the user is typing.
    if(widget.calendar && _focusNode.hasFocus && _controller.text==widget.value) return;
    final text = _visibleValue;
    if(_controller.text!=text){_controller.value=TextEditingValue(text:text,selection:TextSelection.collapsed(offset:text.length));}
  }
  @override
  void dispose(){
    _focusNode.removeListener(_formatDateOnBlur);
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }
  Future<void> _pickDate() async {
    if (!widget.enabled) return;
    // Match the existing workflow validator's supported date range.
    final first=DateTime(1900), last=DateTime(2200,12,31);
    final iso=_canonicalReviewDate(_controller.text);
    final parsed=iso==null ? null : DateTime.tryParse(iso);
    final today=DateUtils.dateOnly(DateTime.now());
    final fallback=today.isBefore(first)?first:today.isAfter(last)?last:today;
    final initial=parsed!=null && !parsed.isBefore(first) && !parsed.isAfter(last) ? parsed : fallback;
    final picked=await showDatePicker(context:context,initialDate:initial,firstDate:first,lastDate:last,
      initialEntryMode:DatePickerEntryMode.calendarOnly);
    if (!mounted || !widget.enabled || picked==null) return;
    final value='${picked.year.toString().padLeft(4,'0')}-${picked.month.toString().padLeft(2,'0')}-${picked.day.toString().padLeft(2,'0')}';
    _controller.text=_calendarDateLabel(picked);
    widget.onChanged(value);
  }
  @override
  Widget build(BuildContext context) {
    final multiline = widget.multiline || widget.wrapFully;
    final style = _reviewCellTextStyle(context, widget.edited);
    final field = TextField(
      controller: _controller,
      focusNode: _focusNode,
      enabled: widget.enabled,
      onChanged: widget.onChanged,
      keyboardType: multiline ? TextInputType.multiline : TextInputType.text,
      minLines: 1,
      maxLines: widget.wrapFully ? null : multiline ? 3 : 1,
      textAlignVertical: multiline ? TextAlignVertical.top : TextAlignVertical.center,
      style: style,
      decoration: InputDecoration(
        isCollapsed: true,
        isDense: true,
        hintText: widget.hint,
        hintStyle: style,
        filled: false,
        contentPadding: EdgeInsets.zero,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        disabledBorder: InputBorder.none,
        errorBorder: InputBorder.none,
        focusedErrorBorder: InputBorder.none,
      ),
    );

    final content = widget.calendar
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: field),
              const SizedBox(width: 4),
              SizedBox(
                width: 26,
                height: 26,
                child: IconButton(
                  tooltip: 'Choose date',
                  icon: const Icon(
                    Icons.calendar_today_outlined,
                    size: _reviewCellIconSize,
                  ),
                  onPressed: widget.enabled ? _pickDate : null,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ],
          )
        : field;

    return Tooltip(
      message: widget.choices == null
          ? widget.label
          : '${widget.label}: ${widget.choices}',
      child: _ReviewCellFrame(
        needsReview: widget.needsReview,
        multiline: multiline,
        child: content,
      ),
    );
  }
}
