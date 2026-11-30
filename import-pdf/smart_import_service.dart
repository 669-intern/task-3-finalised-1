import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:supabase_flutter/supabase_flutter.dart';

typedef ImportJson = Map<String, dynamic>;

class SmartImportException implements Exception {
  const SmartImportException(this.message, {this.status, this.code});
  final String message;
  final int? status;
  final String? code;
  @override
  String toString() => message;
}

/// Fixed-action client for smart-import v3. The server derives the actor from
/// the current user's JWT. No service role, direct database writes or Drive keys.
class SmartImportService {
  SmartImportService({SupabaseClient? client})
    : _client = client ?? Supabase.instance.client;
  final SupabaseClient _client;
  String? get actorId => _client.auth.currentSession?.user.id;

  static ImportJson object(dynamic value) {
    if (value is! Map) {
      throw const SmartImportException('Invalid Smart Import response.');
    }
    return Map<String, dynamic>.from(value);
  }

  static List<ImportJson> rows(dynamic value) {
    if (value is! List) {
      throw const SmartImportException('Invalid Smart Import record list.');
    }
    return value.map(object).toList(growable: false);
  }

  static String newId() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final h = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-'
        '${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }

  static String month(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-'
      '${value.month.toString().padLeft(2, '0')}-01';

  Future<dynamic> _call(String action, [ImportJson payload = const {}]) =>
      _invoke('smart-import', {'action': action, 'payload': payload});

  Future<dynamic> _invoke(String function, ImportJson body) async {
    final session = _client.auth.currentSession;
    if (session == null) {
      throw const SmartImportException('Please sign in again.', status: 401);
    }
    try {
      // Bound the client wait, not the server write. A timed-out write may
      // still finish on the server; existing revision/operation reconciliation
      // must run before the user can retry. Never retry writes automatically.
      final action = body['action'];
      final timeout = function == 'smart-import-storage'
          ? const Duration(seconds: 150)
          : (action == 'get' || action == 'review')
          ? const Duration(seconds: 45)
          : const Duration(seconds: 120);
      final response = await _client.functions
          .invoke(
            function,
            body: body,
            headers: {'Authorization': 'Bearer ${session.accessToken}'},
          )
          .timeout(timeout);
      dynamic decoded = response.data;
      if (decoded is String) decoded = jsonDecode(decoded);
      final envelope = object(decoded);
      if (response.status != 200 || !envelope.containsKey('data')) {
        throw SmartImportException(
          envelope['error']?.toString() ?? 'Smart Import request failed.',
          status: response.status,
          code: envelope['code']?.toString(),
        );
      }
      return envelope['data'];
    } on TimeoutException {
      throw SmartImportException(
        function == 'smart-import-storage'
            ? 'Drive response timed out. Check the saved draft before retrying the original.'
            : body['action'] == 'get'
            ? 'Could not load the saved review. Reopen it from Import History.'
            : 'The server did not respond in time. Check the saved review before retrying.',
        status: 504,
        code: 'CLIENT_TIMEOUT',
      );
    } on FunctionException catch (e) {
      final details = e.details;
      throw SmartImportException(
        details is Map
            ? details['error']?.toString() ?? 'Smart Import request failed.'
            : 'Smart Import request failed. Refresh before retrying.',
        status: e.status,
        code: details is Map ? details['code']?.toString() : null,
      );
    } on SmartImportException {
      rethrow;
    } catch (_) {
      throw const SmartImportException(
        'Connection or response error. Refresh before retrying. '
        'For an uncertain transaction, keep the original operation ID and payload.',
      );
    }
  }

  /// Consent-gated evidence-only Gemini text or water-bill crop fallback. Server rechecks scope,
  /// JWT, registry, revisions, and rate limits. No API key is in Flutter.
  Future<ImportJson> aiEvidence(ImportJson payload) async {
    final task = object(payload['task']);
    final kind = task['kind'];
    if (payload['scope_confirmed'] != true ||
        payload['redaction_confirmed'] != true ||
        payload['allow_external_ai'] != true ||
        !['text', 'image'].contains(kind) ||
        utf8.encode(jsonEncode(payload)).length > 800000) {
      throw const SmartImportException(
        'Gemini requires explicit consent and bounded evidence.',
      );
    }
    if (kind == 'image') {
      bool box(dynamic b) =>
          b is List &&
          b.length == 4 &&
          b.every((v) => v is num && v.isFinite && v >= 0 && v <= 1) &&
          (b[0] as num) < (b[2] as num) &&
          (b[1] as num) < (b[3] as num);
      bool overlaps(List a, List b) =>
          a[0] < b[2] && a[2] > b[0] && a[1] < b[3] && a[3] > b[1];
      final fields = task['allowedFields'],
          anchors = task['anchorBoxes'],
          masks = task['maskBoxes'],
          data = task['data'];
      const imageKeys = {
        'kind',
        'section',
        'page',
        'mimeType',
        'data',
        'maskBoxes',
        'anchorBoxes',
        'allowedFields',
      };
      if (task.keys.toSet().length != imageKeys.length ||
          !imageKeys.containsAll(task.keys) ||
          task['section'] != 'water_bill' ||
          task['page'] is! int ||
          (task['page'] as int) < 1 ||
          task['mimeType'] != 'image/png' ||
          data is! String ||
          data.length > 600000 ||
          fields is! List ||
          fields.isEmpty ||
          fields.toSet().length != fields.length ||
          !const {
            'water_m3',
            'water_bill_rm',
            'water_period_start',
            'water_period_end',
          }.containsAll(fields) ||
          anchors is! List ||
          anchors.isEmpty ||
          anchors.length > 3 ||
          !anchors.every(box) ||
          masks is! List ||
          masks.length > 50 ||
          !masks.every(box) ||
          anchors.any(
            (a) => masks.any((m) => overlaps(a as List, m as List)),
          )) {
        throw const SmartImportException(
          'Only bounded, redacted water-bill PNG crops are eligible.',
        );
      }
      try {
        final bytes = base64Decode(data);
        const magic = [137, 80, 78, 71, 13, 10, 26, 10];
        if (bytes.length < 20 ||
            bytes.length > 450000 ||
            List.generate(8, (i) => bytes[i] == magic[i]).contains(false)) {
          throw const FormatException('Invalid PNG');
        }
      } on FormatException {
        throw const SmartImportException('Invalid or oversized redacted PNG.');
      }
    }
    return object(await _invoke('ai-import', payload));
  }

  Future<ImportJson> registry() async => object(await _call('registry'));
  Future<List<ImportJson>> jobs({int offset = 0}) async =>
      rows(await _call('list', {'offset': offset}));
  Future<List<ImportJson>> history({int offset = 0}) async =>
      rows(await _call('history', {'offset': offset}));
  Future<ImportJson> get(String jobId) async =>
      object(await _call('get', {'job_id': jobId}));
  Future<List<ImportJson>> details(String jobId, String batchId) async =>
      rows(await _call('details', {'job_id': jobId, 'batch_id': batchId}));

  /// Use after deterministic extraction produces real source-backed sections.
  /// Retry an uncertain start with the exact original job UUID and payload.
  Future<ImportJson> start({
    required String jobId,
    required String fileName,
    required String sha256,
    required int sizeBytes,
    required String mimeType,
    required List<ImportJson> sections,
    String? detectedProperty,
    DateTime? detectedMonth,
  }) async {
    if (sizeBytes < 1 ||
        sizeBytes > 10 * 1024 * 1024 ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256) ||
        fileName.trim().isEmpty ||
        fileName.length > 255 ||
        !const [
          'application/pdf',
          'image/jpeg',
          'image/png',
          'image/webp',
          'text/csv',
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        ].contains(mimeType) ||
        sections.isEmpty ||
        sections.length > 100) {
      throw const SmartImportException('Invalid source document or sections.');
    }
    final count = sections.fold<int>(
      0,
      (n, section) => n + rows(section['records']).length,
    );
    if (count < 1 || count > 1000) {
      throw const SmartImportException(
        'Select between 1 and 1000 real source candidates.',
      );
    }
    return object(
      await _call('start', {
        'job_id': jobId,
        'file_name': fileName,
        'file_sha256': sha256,
        'file_size_bytes': sizeBytes,
        'mime_type': mimeType,
        if (detectedProperty != null) 'detected_property': detectedProperty,
        if (detectedMonth != null) 'detected_month': month(detectedMonth),
        'sections': sections,
      }),
    );
  }

  Future<ImportJson> confirmScope({
    required String jobId,
    required int revision,
    required String siteId,
    required DateTime primaryMonth,
    required String category,
    required List<DateTime> approvedMonths,
  }) async {
    final months = approvedMonths.map(month).toSet().toList()..sort();
    return object(
      await _call('confirm_scope', {
        'job_id': jobId,
        'revision': revision,
        'site_id': siteId,
        'primary_report_month': month(primaryMonth),
        'document_category': category,
        'approved_months': months,
      }),
    );
  }

  Future<ImportJson> review({
    required String jobId,
    required List<ImportJson> records,
  }) async =>
      object(await _call('review', {'job_id': jobId, 'records': records}));

  /// Store only the exact original bytes. The Edge Function gets the trusted
  /// filename, scope, MIME type and expected SHA-256 from the database.
  Future<ImportJson> storeOriginal({
    required String jobId,
    required int scopeRevision,
    required Uint8List bytes,
  }) async {
    if (bytes.isEmpty || bytes.length > 10 * 1024 * 1024 || scopeRevision < 1) {
      throw const SmartImportException('Invalid source file or destination.');
    }
    return object(
      await _invoke('smart-import-storage', {
        'job_id': jobId,
        'scope_revision': scopeRevision,
        'file_base64': base64Encode(bytes),
      }),
    );
  }

  /// Recover an already archived, authorized original server-side. The
  /// browser never supplies a Drive file ID, URL, or alternate checksum.
  Future<ImportJson> reuseOriginal({
    required String jobId,
    required int scopeRevision,
  }) async {
    if (scopeRevision < 1) {
      throw const SmartImportException('Invalid original-file destination.');
    }
    return object(
      await _invoke('smart-import-storage', {
        'job_id': jobId,
        'scope_revision': scopeRevision,
        'reuse_original': true,
      }),
    );
  }

  // A caller must retain the exact operation ID and request until resolved.
  Future<ImportJson> executeTransaction(ImportJson request) async {
    final action = request['action'];
    if (action != 'commit' && action != 'rollback') {
      throw const SmartImportException('Invalid transaction action.');
    }
    return object(await _call(action as String, object(request['payload'])));
  }

  Future<ImportJson> commit({
    required String jobId,
    required int scopeRevision,
    required String operationId,
    required List<ImportJson> records,
  }) async => object(
    await _call('commit', {
      'job_id': jobId,
      'scope_revision': scopeRevision,
      'operation_id': operationId,
      'records': records
          .map((r) => {'id': r['id'], 'revision': r['revision']})
          .toList(),
    }),
  );

  Future<ImportJson> rollbackPreview(String jobId, String batchId) async =>
      object(
        await _call('rollback_preview', {'job_id': jobId, 'batch_id': batchId}),
      );

  Future<ImportJson> rollback({
    required String jobId,
    required String batchId,
    required String operationId,
    required String previewSha256,
  }) async => object(
    await _call('rollback', {
      'job_id': jobId,
      'batch_id': batchId,
      'operation_id': operationId,
      'preview_sha256': previewSha256,
      'confirm': true,
    }),
  );
}
