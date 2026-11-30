import 'dart:convert';
import 'smart_import_service.dart';

/// Local, pure request planning for the deployed ai-import v3 text contract.
/// Nothing here sends data or changes a staging/business record.
class SmartImportAiPlan {
  SmartImportAiPlan({
    required this.jobId,
    required this.sectionId,
    required this.recordId,
    required this.recordRevision,
    required this.sectionRevision,
    required this.sourceSha256,
    required this.scopeRevision,
    required this.registryHash,
    required this.sourceSection,
    required this.page,
    required this.fields,
    required this.rows,
    required this.priorityFields,
  });
  final String jobId,
      sectionId,
      recordId,
      sourceSha256,
      registryHash,
      sourceSection;
  final int recordRevision, sectionRevision, scopeRevision, page;
  final List<ImportJson> fields, rows;
  final Set<String> priorityFields;

  static ImportJson map(dynamic x) =>
      x is Map ? SmartImportService.object(x) : {};
  static List<ImportJson> list(dynamic x) =>
      x is List ? SmartImportService.rows(x) : [];
  static bool _filled(dynamic x) => x != null && x.toString().trim().isNotEmpty;
  static final _uuid = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
    caseSensitive: false,
  );
  static final _hash = RegExp(r'^[0-9a-f]{64}$');
  static final _section = RegExp(r'^[a-z_]{1,40}$');
  static final _privateField = RegExp(
    r'(?:^|_)(?:contact|phone|email|address|name|person|complainant|unit|account|certificate|policy_number|claim_number|ar_number|passport|nric|ic|bank)(?:_|$)',
    caseSensitive: false,
  );
  static final _privateLabel = RegExp(
    r'\b(?:nric|mykad|passport|identity card|kad pengenalan|account\s*(?:no\.?|number)|no\.?\s*akaun|bank account|contact details|telephone|phone|mobile|e-?mail|alamat|address|member name|owner name|tenant name|complainant|person in charge|unit\s*(?:no\.?|number)|policy number|claim number|certificate number)\b',
    caseSensitive: false,
  );
  static final _privateValue = RegExp(
    r'(?:[\w.+-]+@[\w.-]+\.[A-Za-z]{2,}|\b\d{6}-\d{2}-\d{4}\b|\b\d{10,}\b|\+60[\s-]*\d|\b01\d[\s-]*\d{7,8}\b)',
    caseSensitive: false,
  );
  static bool blockedCell(String value) =>
      _privateLabel.hasMatch(value) || _privateValue.hasMatch(value);
  // Conservative: if a row explicitly identifies private data, withhold it all.
  // Other sensitive information may not be detected; user must inspect every cell.
  bool blockedRow(ImportJson row) =>
      (row['cells'] as List).any((v) => blockedCell(v.toString()));

  /// Null means unavailable: unconfirmed destination, stale registry, locked
  /// section, legacy key, no real source row, or no eligible missing field.
  static SmartImportAiPlan? fromSnapshot({
    required ImportJson snapshot,
    required ImportJson registry,
    required ImportJson section,
    required ImportJson record,
    bool visual = false,
  }) {
    final job = map(snapshot['job']);
    if (job['scope_confirmed_at'] == null ||
        job['site_id'] == null ||
        job['processing_status'] == 'cancelled' ||
        job['registry_version'] != registry['version'] ||
        job['registry_hash'] != registry['sha256'] ||
        !_uuid.hasMatch(job['id']?.toString() ?? '') ||
        !_uuid.hasMatch(section['id']?.toString() ?? '') ||
        !_uuid.hasMatch(record['id']?.toString() ?? '') ||
        !_hash.hasMatch(job['file_sha256']?.toString() ?? '') ||
        !_hash.hasMatch(job['registry_hash']?.toString() ?? '') ||
        section['job_id'] != job['id'] ||
        record['section_id'] != section['id'] ||
        record['job_id'] != job['id'] ||
        !['ready', 'failed', 'processing'].contains(section['status']) ||
        (section['ai_attempts'] is List &&
            (section['ai_attempts'] as List).length >= 3) ||
        (section['status'] == 'processing' &&
            (DateTime.tryParse(
                  section['processing_expires_at']?.toString() ?? '',
                )?.isBefore(DateTime.now()) !=
                true)) ||
        record['apply_status'] != 'not_applied' ||
        record['review_decision'] == 'skipped' ||
        record['review_decision'] == 'approved') {
      return null;
    }
    // The backend locks a whole section if ANY of its records were approved/imported.
    if (list(snapshot['records']).any(
      (r) =>
          r['section_id'] == section['id'] &&
          (r['review_decision'] == 'approved' ||
              r['apply_status'] != 'not_applied'),
    )) {
      return null;
    }
    if (visual && record['record_type'] != 'water_bill') return null;
    final module = map(
      map(map(registry['document'])['modules'])[record['record_type']],
    );
    final page = map(record['source_evidence'])['page'];
    if (page is! int ||
        page < 1 ||
        section['page_numbers'] is! List ||
        !(section['page_numbers'] as List).contains(page)) {
      return null;
    }
    final sectionKey = section['section_key']?.toString() ?? '';
    final allowedSections = module['sections'];
    if (allowedSections is! List) return null;
    final matchingSections = allowedSections
        .whereType<String>()
        .where(
          (key) =>
              _section.hasMatch(key) &&
              (sectionKey == key || sectionKey.startsWith('p$page-$key-')),
        )
        .toList();
    if (matchingSections.length != 1) return null;
    final sourceSection = matchingSections.single;
    if (visual && sourceSection != 'water_bill') return null;
    final proposed = map(record['proposed_values']);
    final reviewed = map(record['reviewed_values']);
    final issues = {
      ...map(map(record['source_evidence'])['extraction_issues']),
      ...map(record['field_issues']),
    };
    final fields = list(module['fields']).where((f) {
      final k = f['name']?.toString() ?? '';
      return f['classification'] == 'import_candidate' &&
          f['aiExtractable']?.toString() != 'false' &&
          RegExp(r'^[a-z_][a-z0-9_]{0,80}$').hasMatch(k) &&
          !_privateField.hasMatch(k) &&
          !_filled(proposed[k]) &&
          !_filled(reviewed[k]) &&
          (!visual ||
              const {
                'water_m3',
                'water_bill_rm',
                'water_period_start',
                'water_period_end',
              }.contains(k)) &&
          (sourceSection != 'water' || k.startsWith('water_')) &&
          (sourceSection != 'electricity' || !k.startsWith('water_'));
    }).toList();
    if (fields.isEmpty || fields.length > 60) return null;
    final rows = list(map(record['source_evidence'])['ai_rows']);
    final ids = <int>{};
    if (!visual &&
        (rows.isEmpty ||
            rows.length > 60 ||
            !rows.any((r) => r['role'] == 'target') ||
            rows.any(
              (r) =>
                  r.length != 3 ||
                  r['id'] is! int ||
                  (r['id'] as int) < 0 ||
                  !ids.add(r['id'] as int) ||
                  !['target', 'context'].contains(r['role']) ||
                  r['cells'] is! List ||
                  (r['cells'] as List).isEmpty ||
                  (r['cells'] as List).length > 40 ||
                  (r['cells'] as List).any(
                    (c) => c is! String || c.length > 2000,
                  ),
            ) ||
            utf8.encode(jsonEncode(rows)).length > 12000)) {
      return null;
    }
    final rr = record['revision'],
        sr = section['revision'],
        scope = job['scope_revision'];
    if (rr is! int ||
        sr is! int ||
        scope is! int ||
        rr < 1 ||
        sr < 1 ||
        scope < 1) {
      return null;
    }
    final plan = SmartImportAiPlan(
      jobId: job['id'].toString(),
      sectionId: section['id'].toString(),
      recordId: record['id'].toString(),
      recordRevision: rr,
      sectionRevision: sr,
      sourceSha256: job['file_sha256'].toString(),
      scopeRevision: scope,
      registryHash: job['registry_hash'].toString(),
      sourceSection: sourceSection,
      page: page,
      fields: fields,
      rows: rows,
      priorityFields: fields
          .where(
            (f) =>
                f['requiredOnCreate'] == true ||
                issues.containsKey(f['name']) ||
                record['record_type'] == 'water_bill',
          )
          .map((f) => f['name'].toString())
          .toSet(),
    );
    if (visual) return plan;
    return rows.any(
          (r) =>
              r['role'] == 'target' &&
              !plan.blockedRow(r) &&
              (r['cells'] as List).any((c) => c.toString().trim().isNotEmpty),
        )
        ? plan
        : null;
  }

  /// Preserve original row/cell indexes. Unselected values never leave Flutter.
  /// Omit all-masked rows; never permit a context-only provider request.
  ImportJson task({
    required Set<String> selectedFields,
    required Set<String> selectedCells,
  }) {
    final eligible = fields.map((f) => f['name'].toString()).toSet();
    if (selectedFields.isEmpty || !eligible.containsAll(selectedFields)) {
      throw const SmartImportException('Choose only eligible missing fields.');
    }
    final redacted = <ImportJson>[];
    for (final row in rows) {
      if (blockedRow(row)) continue;
      final cells = (row['cells'] as List).cast<String>();
      final safe = [
        for (var i = 0; i < cells.length; i++)
          if (selectedCells.contains('${row['id']}:$i') &&
              !blockedCell(cells[i]) &&
              cells[i].trim().isNotEmpty)
            cells[i]
          else
            '[REDACTED]',
      ];
      if (safe.every((c) => c == '[REDACTED]')) continue;
      redacted.add({'id': row['id'], 'role': row['role'], 'cells': safe});
    }
    if (!redacted.any((r) => r['role'] == 'target') ||
        utf8.encode(jsonEncode(redacted)).length > 12000) {
      throw const SmartImportException(
        'Select bounded, non-sensitive target evidence.',
      );
    }
    return {
      'kind': 'text',
      'section': sourceSection,
      'page': page,
      'allowedFields': selectedFields.toList()..sort(),
      'rows': redacted,
    };
  }

  ImportJson payload(ImportJson task) => {
    'job_id': jobId,
    'section_id': sectionId,
    'source_sha256': sourceSha256,
    'section_revision': sectionRevision,
    'scope_confirmed': true,
    'redaction_confirmed': true,
    'allow_external_ai': true,
    'task': task,
  };

  static String _norm(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

  /// Conservative copy-assist: exactly one AI candidate, one exact unmasked
  /// fragment per field, anchored to this record. Nothing is auto-saved.
  /// Multi-row/multi-fragment results remain visible for manual inspection.
  ImportJson suggestions(
    ImportJson reply,
    ImportJson sentTask,
    ImportJson currentRecord,
  ) {
    final result = map(reply['result']);
    if (result['valid'] != true ||
        result['requiresHumanReview'] != true ||
        result['readyForCommit'] != false ||
        result['scope_revision'] != scopeRevision ||
        result['registry_hash'] != registryHash ||
        !_hash.hasMatch(result['request_sha256']?.toString() ?? '') ||
        result['taskId'] != result['request_sha256'] ||
        currentRecord['id'] != recordId ||
        currentRecord['revision'] != recordRevision ||
        currentRecord['apply_status'] != 'not_applied' ||
        currentRecord['review_decision'] == 'approved' ||
        currentRecord['review_decision'] == 'skipped') {
      return {};
    }
    final candidates = list(result['candidates']);
    if (candidates.length != 1) return {};
    final candidate = candidates.single;
    if (candidate['requiresHumanReview'] != true ||
        candidate['readyForCommit'] != false) {
      return {};
    }
    final sentRows = {for (final row in list(sentTask['rows'])) row['id']: row};
    final anchor = candidate['anchorRow'];
    if (sentRows[anchor]?['role'] != 'target') return {};
    final values = map(currentRecord['reviewed_values']);
    final proposed = map(currentRecord['proposed_values']);
    final selected = (sentTask['allowedFields'] as List?) ?? [];
    final byName = {for (final f in fields) f['name']: f};
    final output = <String, dynamic>{};
    for (final f in list(candidate['fields'])) {
      final name = f['name'];
      final definition = byName[name];
      if (name is! String ||
          definition == null ||
          !selected.contains(name) ||
          _filled(values[name]) ||
          _filled(proposed[name])) {
        continue;
      }
      final fragments = list(f['fragments']);
      if (fragments.length != 1) continue;
      final q = fragments.single;
      final row = sentRows[q['row']];
      final cell = q['cell'];
      if (row == null ||
          row['role'] != 'target' ||
          cell is! int ||
          cell < 0 ||
          cell >= (row['cells'] as List).length ||
          q['text'] is! String)
        continue;
      final raw = _norm(q['text'] as String),
          original = _norm((row['cells'] as List)[cell] as String);
      if (raw.isEmpty ||
          original == '[REDACTED]' ||
          original.contains('[REDACTED]') ||
          !original.contains(raw) ||
          blockedCell(raw))
        continue;
      final numeric = ['number', 'integer'].contains(definition['type']);
      if (numeric && original != raw) continue;
      final value = normalize(definition, raw);
      if (value != null)
        output[name] = {
          'value': value,
          'raw': raw,
          'row': q['row'],
          'cell': cell,
        };
    }
    return output;
  }

  static bool validBox(dynamic b) =>
      b is List &&
      b.length == 4 &&
      b.every((v) => v is num && v.isFinite && v >= 0 && v <= 1) &&
      (b[0] as num) < (b[2] as num) &&
      (b[1] as num) < (b[3] as num);
  static bool overlap(List a, List b) =>
      a[0] < b[2] && a[2] > b[0] && a[1] < b[3] && a[3] > b[1];
  static bool containsBox(List a, List b) =>
      a[0] <= b[0] && a[1] <= b[1] && a[2] >= b[2] && a[3] >= b[3];

  /// Visual evidence is never treated as verified automatically. Only copy a
  /// bounded, server-normalized missing water value to an explicit review draft.
  ImportJson visualSuggestions(
    ImportJson reply,
    ImportJson sentTask,
    ImportJson currentRecord,
  ) {
    final result = map(reply['result']);
    if (sourceSection != 'water_bill' ||
        sentTask['kind'] != 'image' ||
        result['valid'] != true ||
        result['requiresHumanReview'] != true ||
        result['readyForCommit'] != false ||
        result['scope_revision'] != scopeRevision ||
        result['registry_hash'] != registryHash ||
        !_hash.hasMatch(result['request_sha256']?.toString() ?? '') ||
        result['taskId'] != result['request_sha256'] ||
        currentRecord['id'] != recordId ||
        currentRecord['revision'] != recordRevision ||
        currentRecord['apply_status'] != 'not_applied' ||
        ['approved', 'skipped'].contains(currentRecord['review_decision']))
      return {};
    final anchors = sentTask['anchorBoxes'], masks = sentTask['maskBoxes'];
    if (anchors is! List ||
        anchors.isEmpty ||
        !anchors.every(validBox) ||
        masks is! List ||
        !masks.every(validBox))
      return {};
    final selected = sentTask['allowedFields'];
    if (selected is! List ||
        selected.isEmpty ||
        selected.toSet().length != selected.length)
      return {};
    final candidates = list(result['candidates']);
    final unresolved = result['unresolvedFields'];
    if (unresolved is! List) return {};
    final seen = <dynamic>{};
    if (unresolved.any((v) => !selected.contains(v) || !seen.add(v))) return {};
    final values = map(currentRecord['reviewed_values']),
        proposed = map(currentRecord['proposed_values']);
    final byName = {for (final f in fields) f['name']: f};
    final output = <String, dynamic>{};
    for (final f in candidates) {
      final name = f['name'],
          b = f['box'],
          raw = f['rawValue'],
          label = f['visibleLabel'];
      if (name is! String || !selected.contains(name) || !seen.add(name))
        return {};
      final definition = byName[name];
      if (definition == null ||
          _filled(values[name]) ||
          _filled(proposed[name]) ||
          f['requiresHumanReview'] != true ||
          f['readyForCommit'] != false ||
          f['visualEvidenceVerified'] != false ||
          !validBox(b) ||
          !anchors.any((a) => containsBox(a as List, b as List)) ||
          masks.any((m) => overlap(m as List, b as List)) ||
          raw is! String ||
          label is! String ||
          raw.isEmpty ||
          raw.length > 100 ||
          label.isEmpty ||
          label.length > 250 ||
          blockedCell(raw) ||
          blockedCell(label))
        continue;
      final stripped = name == 'water_m3'
          ? raw.replaceFirst(RegExp(r'\s*m[³3]$', caseSensitive: false), '')
          : raw;
      // Dates with dot separators are supported by the backend.
      final text = name.startsWith('water_period_')
          ? raw.replaceAll('.', '/')
          : stripped;
      final value = normalize(definition, text);
      if (value != null && value == f['normalizedCandidate']) {
        output[name] = {
          'value': value,
          'raw': raw,
          'label': label,
          'box': b,
          'method': 'gemini_visual',
        };
      }
    }
    return seen.length == selected.length ? output : {};
  }

  static dynamic normalize(ImportJson field, String raw) {
    final s = raw.trim();
    if (s.isEmpty || s == '[REDACTED]') return null;
    if (field['enum'] is List) {
      final matches = (field['enum'] as List)
          .where((x) => x.toString().toLowerCase() == s.toLowerCase())
          .toList();
      return matches.length == 1 ? matches.single : null;
    }
    switch (field['type']) {
      case 'number':
      case 'integer':
        final stripped = s
            .replaceFirst(RegExp(r'^RM\s*', caseSensitive: false), '')
            .replaceFirst(RegExp(r'%$'), '')
            .trim();
        if (!RegExp(
          r'^[+-]?(?:\d+|\d{1,3}(?:,\d{3})+)(?:\.\d+)?$',
        ).hasMatch(stripped))
          return null;
        final n = num.tryParse(stripped.replaceAll(',', ''));
        if (n == null ||
            !n.isFinite ||
            (field['type'] == 'integer' &&
                (n != n.truncateToDouble() || n.abs() > 9007199254740991)) ||
            (field['min'] is num && n < field['min']) ||
            (field['max'] is num && n > field['max']))
          return null;
        return field['type'] == 'integer' ? n.toInt() : n;
      case 'date':
        var iso = s;
        final m = RegExp(r'^(\d{1,2})[/-](\d{1,2})[/-](\d{4})$').firstMatch(s);
        if (m != null)
          iso =
              '${m.group(3)}-${m.group(2)!.padLeft(2, '0')}-${m.group(1)!.padLeft(2, '0')}';
        final d = DateTime.tryParse(iso);
        return RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(iso) &&
                d != null &&
                d.year >= 1900 &&
                d.year <= 2200 &&
                d.toIso8601String().substring(0, 10) == iso
            ? iso
            : null;
      case 'boolean':
        if (['true', 'yes', 'ya'].contains(s.toLowerCase())) return true;
        if (['false', 'no', 'tidak'].contains(s.toLowerCase())) return false;
        return null;
      case 'text':
        return s.length <= 2000 ? s : null;
      default:
        return null;
    }
  }
}
