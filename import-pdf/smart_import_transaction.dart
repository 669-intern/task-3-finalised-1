// Consolidated transaction logic, confirmation, comparison and rollback dialogs.
// Public class names and transaction behavior are unchanged.

import 'dart:convert';
import 'package:flutter/material.dart';
import 'smart_import_service.dart';

/// Transaction requests contain identifiers and revisions only, never report
/// values, access tokens, or original file bytes. Server remains authoritative.
class SmartImportTransaction {
  static final _uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', caseSensitive: false);
  static final _hash = RegExp(r'^[0-9a-f]{64}$');
  static bool uuid(dynamic v) => v is String && _uuid.hasMatch(v);
  static bool revision(dynamic v) => v is int && v > 0;
  static ImportJson map(dynamic v) => v is Map ? Map<String,dynamic>.from(v) : {};
  static List<ImportJson> rows(dynamic v) => v is List ? v.whereType<Map>().map((x) => Map<String,dynamic>.from(x)).toList() : [];
  static bool scopeReady(ImportJson job) => uuid(job['id']) && uuid(job['site_id']) && job['scope_confirmed_at'] != null && revision(job['scope_revision']) && job['processing_status'] != 'cancelled';
  static bool storageReady(ImportJson job) {
    final file = job['google_drive_file_id'], folder = job['google_drive_folder_id'];
    final id = RegExp(r'^[A-Za-z0-9_-]{10,200}$');
    return scopeReady(job) && job['storage_status'] == 'stored' && file is String && folder is String && file != folder && id.hasMatch(file) && id.hasMatch(folder) && job['google_drive_web_url'] == 'https://drive.google.com/open?id=$file';
  }
  static List<ImportJson> eligible(ImportJson snapshot, ImportJson registry) {
    final job = map(snapshot['job']);
    final doc = map(registry['document']);
    final allowed = doc['commitRecordTypes'];
    if (!scopeReady(job) || job['registry_version'] != registry['version'] || job['registry_hash'] != registry['sha256'] || allowed is! List) return [];
    final sections = {for (final s in rows(snapshot['sections'])) s['id']: s};
    final months = job['approved_months'];
    if (months is! List) return [];
    return rows(snapshot['records']).where((r) {
      final section = sections[r['section_id']];
      return uuid(r['id']) && revision(r['revision']) && section != null &&
        section['status'] != 'processing' && section['status'] != 'excluded' &&
        r['apply_status'] == 'not_applied' && r['review_decision'] == 'pending' &&
        r['validation_status'] == 'ready' && months.contains(r['target_report_month']) &&
        allowed.contains(r['record_type']) && map(r['reviewed_values']).isNotEmpty &&
        ((r['proposed_operation'] == 'insert' && r['match_status'] == 'new') ||
         (['update','progress_update'].contains(r['proposed_operation']) && r['match_status'] == 'matched') ||
         (r['proposed_operation'] == 'unchanged' && r['match_status'] == 'unchanged'));
    }).toList();
  }
  static ImportJson commit({required ImportJson snapshot,required ImportJson registry,required Set<String> selected,required String operationId}) {
    final job = map(snapshot['job']);
    if (!storageReady(job) || !uuid(operationId) || selected.isEmpty || selected.length > 500) throw const SmartImportException('Choose 1–500 validated records after verified original storage.');
    final candidates = eligible(snapshot,registry).where((r) => selected.contains(r['id'])).toList();
    if (candidates.length != selected.length) throw const SmartImportException('Selection is no longer eligible. Refresh the review.');
    candidates.sort((a,b) => (a['id'] as String).compareTo(b['id'] as String));
    return {'action':'commit','payload':{'job_id':job['id'],'scope_revision':job['scope_revision'],'operation_id':operationId,'records':[for(final r in candidates){'id':r['id'],'revision':r['revision']}]}};
  }
  static ImportJson rollback({required String jobId,required String batchId,required ImportJson preview,required String operationId}) {
    final hash = preview['preview_sha256'];
    final changes = rows(preview['changes']);
    if (!uuid(jobId) || !uuid(batchId) || !uuid(operationId) || preview['batch_id'] != batchId || preview['eligible'] != true || hash is! String || !_hash.hasMatch(hash) || changes.isEmpty || preview['change_count'] != changes.length || preview['blocked_count'] != 0 || changes.any((c) => c['eligible'] != true)) throw const SmartImportException('Rollback preview is not eligible.');
    return {'action':'rollback','payload':{'job_id':jobId,'batch_id':batchId,'operation_id':operationId,'preview_sha256':hash,'confirm':true}};
  }
  /// Validate stored journal data, then reproduce the exact immutable request.
  static ImportJson parse(dynamic raw) {
    final envelope = map(raw), p = map(envelope['payload']), action = envelope['action'];
    if (envelope.length != 2 || !uuid(p['job_id']) || !uuid(p['operation_id'])) throw const FormatException('Invalid pending transaction');
    if (action == 'commit') {
      final records = rows(p['records']);
      if (p.length != 4 || !revision(p['scope_revision']) || p['records'] is! List || records.length != (p['records'] as List).length || records.isEmpty || records.length > 500 || records.any((r) => r.length != 2 || !uuid(r['id']) || !revision(r['revision'])) || records.map((r)=>r['id']).toSet().length != records.length) throw const FormatException('Invalid pending import');
    } else if (action == 'rollback') {
      if(p.length != 5 || !uuid(p['batch_id']) || p['preview_sha256'] is! String || !_hash.hasMatch(p['preview_sha256']) || p['confirm'] != true) throw const FormatException('Invalid pending rollback');
    } else { throw const FormatException('Unknown transaction'); }
    return {'action':action,'payload':jsonDecode(jsonEncode(p))};
  }
  static String operationKey(ImportJson tx) => '${tx['action']=='commit'?'import':'rollback'}:${map(tx['payload'])['operation_id']}';
  static ImportJson? completedBatch(ImportJson tx,ImportJson snapshot) {
    for(final h in rows(snapshot['history'])) { if(h['job_id']==map(tx['payload'])['job_id'] && h['operation_key']==operationKey(tx) && h['event_kind']==(tx['action']=='commit'?'import_batch':'rollback_batch')) return h; }
    return null;
  }
}

String _value(dynamic v) => v == null ? 'Not provided' : v is Map || v is List ? jsonEncode(v) : v.toString();
String _label(String key) => key.replaceAll('_',' ');

/// Responsive before/after comparison: only present source-backed patch fields
/// for import; show the server's exact current/restore values for rollback.
class SmartImportValueDiff extends StatelessWidget {
  const SmartImportValueDiff({super.key,required this.before,required this.after,this.allFields=false,this.beforeLabel='Existing',this.afterLabel='Reviewed'});
  final ImportJson before,after;
  final bool allFields;
  final String beforeLabel,afterLabel;
  @override
  Widget build(BuildContext context) {
    final keys=(allFields?{...before.keys,...after.keys}:after.keys.toSet()).toList()..sort();
    if(keys.isEmpty)return const Text('No field values recorded.');
    return Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[for(final k in keys)
      Padding(padding:const EdgeInsets.symmetric(vertical:5),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text(_label(k),style:const TextStyle(fontWeight:FontWeight.w600)),
        const SizedBox(height:3),Builder(builder:(context){
          final a=SelectableText('$beforeLabel: ${_value(before[k])}');
          final b=SelectableText('$afterLabel: ${_value(after[k])}',style:TextStyle(color:before[k]==after[k]?null:Theme.of(context).colorScheme.primary));
          return MediaQuery.sizeOf(context).width<620?Column(crossAxisAlignment:CrossAxisAlignment.start,children:[a,b]):Row(crossAxisAlignment:CrossAxisAlignment.start,children:[Expanded(child:a),const SizedBox(width:12),Expanded(child:b)]);
        }),
      ]))]);
  }
}
class SmartImportConfirmDialog extends StatefulWidget {
  const SmartImportConfirmDialog({super.key,required this.job,required this.records,required this.siteName});
  final ImportJson job; final List<ImportJson> records; final String siteName;
  @override State<SmartImportConfirmDialog> createState()=>_SmartImportConfirmDialogState();
}
class _SmartImportConfirmDialogState extends State<SmartImportConfirmDialog>{
  bool _confirm=false;
  @override Widget build(BuildContext context)=>AlertDialog(
    title:const Text('Confirm selected import'),
    content:SizedBox(width:720,child:SingleChildScrollView(child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      Text(widget.siteName,style:Theme.of(context).textTheme.titleMedium),
      Text('Original: ${_value(widget.job['file_name'])}\nCategory: ${_label(_value(widget.job['document_category']))}\nApproved months: ${_value(widget.job['approved_months'])}'),
      const SizedBox(height:12),Text('${widget.records.length} selected records. Only these records will be imported in a single atomic transaction.'),
      const Text('Existing target fingerprints are checked again on the server. Unselected, deferred and skipped records are not applied.'),
      const Divider(),
      for(final operation in ['insert','update','progress_update','unchanged'])
        if(widget.records.any((r)=>r['proposed_operation']==operation))
          Padding(padding:const EdgeInsets.symmetric(vertical:4),child:Row(children:[
            Expanded(child:Text(operation=='insert'?'New records':operation=='unchanged'?'Unchanged records':operation=='progress_update'?'Progress updates':'Updates')),
            Text('${widget.records.where((r)=>r['proposed_operation']==operation).length}',style:const TextStyle(fontWeight:FontWeight.w600)),
          ])),
      const SizedBox(height:8),const Text('Use Back to review if you need to change any value. The main workspace shows the selected values and existing-record differences.'),
      CheckboxListTile(contentPadding:EdgeInsets.zero,value:_confirm,title:const Text('I verified the destination, selected records and reviewed values. Apply these changes to the existing reports.'),onChanged:(v)=>setState(()=>_confirm=v==true)),
    ]))),actions:[TextButton(onPressed:()=>Navigator.pop(context,false),child:const Text('Cancel')),FilledButton(onPressed:_confirm?()=>Navigator.pop(context,true):null,child:Text('Import ${widget.records.length} records'))]);
}
class SmartImportRollbackDialog extends StatefulWidget {
  const SmartImportRollbackDialog({super.key,required this.preview,required this.batch});
  final ImportJson preview,batch;
  @override State<SmartImportRollbackDialog> createState()=>_SmartImportRollbackDialogState();
}
class _SmartImportRollbackDialogState extends State<SmartImportRollbackDialog>{
  bool _confirm=false;
  @override Widget build(BuildContext context){
    final changes=SmartImportTransaction.rows(widget.preview['changes']);
    final eligible=widget.preview['eligible']==true&&changes.isNotEmpty&&widget.preview['blocked_count']==0&&changes.every((c)=>c['eligible']==true);
    return AlertDialog(title:Text(eligible?'Confirm batch rollback':'Rollback blocked'),content:SizedBox(width:740,child:SingleChildScrollView(child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      Text('${_value(widget.batch['site_name'])} · ${_value(widget.batch['source_file_name'])}'),
      Text('Batch ${_value(widget.batch['id'])}'),
      const SizedBox(height:10),Text('${changes.length} change(s) · ${widget.preview['blocked_count']??0} blocked'),
      if(widget.preview['reason']!=null)Text(_value(widget.preview['reason']),style:TextStyle(color:Theme.of(context).colorScheme.error)),
      const Text('Rollback reverses the entire batch, not individual rows. The original file and audit logs remain. Any later edits or dependencies can block the whole reversal.'),
      for(final c in changes)Card(child:ExpansionTile(initiallyExpanded:changes.length<=3,title:Text('${_label(_value(c['action']))} · ${_value(c['target_month'])}'),subtitle:Text('Target ${_value(c['target_record_id'])} · ${c['eligible']==true?'Eligible':'Blocked'}'),children:[Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
        if(c['reason']!=null)Text(_value(c['reason']),style:TextStyle(color:Theme.of(context).colorScheme.error)),
        if(c['action']=='remove')const Text('This newly imported record will be removed.'),
        SmartImportValueDiff(before:SmartImportTransaction.map(c['current_values']),after:SmartImportTransaction.map(c['restore_values']),allFields:true,beforeLabel:'Current',afterLabel:'Restore'),
      ]))])),
      if(eligible)CheckboxListTile(contentPadding:EdgeInsets.zero,value:_confirm,title:const Text('I reviewed the rollback preview and confirm the entire batch may be reversed.'),onChanged:(v)=>setState(()=>_confirm=v==true)),
    ]))),actions:[TextButton(onPressed:()=>Navigator.pop(context,false),child:const Text('Close')),if(eligible)FilledButton(onPressed:_confirm?()=>Navigator.pop(context,true):null,style:FilledButton.styleFrom(backgroundColor:Theme.of(context).colorScheme.error),child:const Text('Rollback entire batch'))]);
  }
}
class SmartImportBatchDetailsDialog extends StatelessWidget{
  const SmartImportBatchDetailsDialog({super.key,required this.batch,required this.details});
  final ImportJson batch;final List<ImportJson> details;
  @override Widget build(BuildContext context)=>AlertDialog(title:const Text('Batch audit history'),content:SizedBox(width:740,child:SingleChildScrollView(child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
    Text('${_value(batch['site_name'])} · ${_value(batch['primary_report_month'])}',style:Theme.of(context).textTheme.titleMedium),
    Text('${_value(batch['source_file_name'])}\n${_value(batch['actor_name'])} · ${_value(batch['performed_at'])}'),
    const SizedBox(height:8),Text('Batch ID: ${_value(batch['id'])}'),
    for(final h in details)if(h['event_kind']=='import_change'||h['event_kind']=='rollback_change')Card(child:ExpansionTile(title:Text('${_label(_value(h['action']))} · ${_label(_value(h['target_table']))}'),subtitle:Text('${_value(h['target_month'])} · ${_value(h['target_record_id'])}'),children:[Padding(padding:const EdgeInsets.all(12),child:SmartImportValueDiff(before:SmartImportTransaction.map(h['before_values']),after:SmartImportTransaction.map(h['after_values']),allFields:true,beforeLabel:'Before',afterLabel:'After'))])),
    ExpansionTile(title:const Text('Full audit evidence'),children:[SelectableText(const JsonEncoder.withIndent('  ').convert(details))]),
  ]))),actions:[TextButton(onPressed:()=>Navigator.pop(context),child:const Text('Close'))]);
}
