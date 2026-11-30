/// Pure, local field validation and import-history helpers.
/// No networking, AI, credentials, or persistent browser storage.
class SmartImportWorkflow {
  static bool sameSourceScope(Map<String, dynamic> a, Map<String, dynamic> b) {
    const keys = [
      'id',
      'site_id',
      'primary_report_month',
      'document_category',
      'scope_revision',
      'file_sha256',
      'file_size_bytes',
      'mime_type',
      'file_name',
      'registry_version',
      'registry_hash',
    ];
    if (a['id'] == null ||
        a['scope_revision'] == null ||
        a['file_sha256'] == null ||
        a['scope_confirmed_at'] == null ||
        b['scope_confirmed_at'] == null ||
        b['processing_status'] == 'cancelled' ||
        keys.any((k) => a[k] != b[k])) {
      return false;
    }
    final am = a['approved_months'], bm = b['approved_months'];
    return am is List &&
        bm is List &&
        am.length == bm.length &&
        am.toSet().containsAll(bm) &&
        bm.toSet().containsAll(am);
  }

  static int _count(Map<String, dynamic> job, String name) {
    final counts = job['counts'];
    final v = counts is Map ? counts[name] : null;
    return v is num && v >= 0 ? v.toInt() : 0;
  }

  static String jobStatus(Map<String, dynamic> job) {
    if (job['processing_status'] == 'cancelled') return 'Cancelled';
    final imported = _count(job, 'imported'), pending = _count(job, 'pending');
    final reversed = _count(job, 'rolled_back') + _count(job, 'reversed');
    if (imported > 0) {
      return pending > 0 || reversed > 0 ? 'Partially imported' : 'Imported';
    }
    if (reversed > 0) return 'Rolled back';
    if (job['processing_status'] == 'failed') return 'Failed';
    return 'Draft';
  }

  static bool canResume(Map<String, dynamic> job) =>
      job['processing_status'] != 'cancelled' &&
      (_count(job, 'pending') > 0 ||
          (job['counts'] is! Map && jobStatus(job) == 'Draft'));

  static dynamic normalize(Map<String, dynamic> field, String raw) {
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
        ).hasMatch(stripped)) {
          return null;
        }
        final n = num.tryParse(stripped.replaceAll(',', ''));
        if (n == null ||
            !n.isFinite ||
            (field['type'] == 'integer' &&
                (n != n.truncateToDouble() || n.abs() > 9007199254740991)) ||
            (field['min'] is num && n < field['min']) ||
            (field['max'] is num && n > field['max'])) {
          return null;
        }
        return field['type'] == 'integer' ? n.toInt() : n;
      case 'date':
        var iso = s;
        final m = RegExp(r'^(\d{1,2})[/-](\d{1,2})[/-](\d{4})$').firstMatch(s);
        if (m != null) {
          iso =
              '${m.group(3)}-${m.group(2)!.padLeft(2, '0')}-${m.group(1)!.padLeft(2, '0')}';
        }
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
