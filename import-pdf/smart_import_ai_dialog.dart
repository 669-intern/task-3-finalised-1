// Consolidated Gemini text and visual consent/result dialogs.
// Public class names, evidence handling and consent behavior are unchanged.

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'smart_import_ai.dart';
import 'smart_import_extractor.dart';
import 'smart_import_service.dart';

/// Shows the exact bounded text task. No source cell is selected by default.
class SmartImportAiConsentDialog extends StatefulWidget {
  const SmartImportAiConsentDialog({super.key, required this.plan});
  final SmartImportAiPlan plan;
  @override
  State<SmartImportAiConsentDialog> createState() => _SmartImportAiConsentDialogState();
}
class _SmartImportAiConsentDialogState extends State<SmartImportAiConsentDialog> {
  late final Set<String> _fields;
  final Set<String> _cells = {};
  bool _redactionConfirmed = false, _externalConfirmed = false;
  @override
  void initState() { super.initState(); _fields = {...widget.plan.priorityFields}; }
  void _change(VoidCallback change) => setState(() {
    change(); _redactionConfirmed = false; _externalConfirmed = false;
  });
  ImportJson? get _task {
    try { return widget.plan.task(selectedFields: _fields, selectedCells: _cells); }
    on SmartImportException { return null; }
  }
  @override
  Widget build(BuildContext context) {
    final plan = widget.plan, task = _task;
    return AlertDialog(title: const Text('Retry with Gemini'),
      content: SizedBox(width: 680, child: SingleChildScrollView(child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Page ${plan.page} · ${plan.sourceSection.replaceAll('_',' ')}'),
          const SizedBox(height: 8),
          const Text('Gemini is optional. Only the checked source fragments and requested field names will be sent via Supabase to Google. No complete PDF or image will be sent. Sensitive patterns are blocked, but detection is not exhaustive. Do not select names, addresses, unit identifiers, financial account identifiers, contact details, or other confidential information.'),
          const SizedBox(height: 12),
          const Text('Missing fields to investigate', style: TextStyle(fontWeight: FontWeight.bold)),
          for (final field in plan.fields) CheckboxListTile(
            dense: true, contentPadding: EdgeInsets.zero,
            title: Text(field['label']?.toString() ?? field['name'].toString()),
            subtitle: plan.priorityFields.contains(field['name']) ? const Text('Required or extraction issue') : null,
            value: _fields.contains(field['name']),
            onChanged: (v) => _change(() { final name = field['name'].toString();
              if (v == true) { _fields.add(name); } else { _fields.remove(name); } })),
          const Divider(),
          const Text('Select safe source cells', style: TextStyle(fontWeight: FontWeight.bold)),
          const Text('Unchecked cells become [REDACTED]. A context row cannot create a record. At least one target row is required.'),
          for (final row in plan.rows) ...[
            const SizedBox(height: 8),
            Text('Row ${row['id']} · ${row['role']}', style: const TextStyle(fontWeight: FontWeight.w600)),
            if (plan.blockedRow(row)) const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Text('Withheld locally: potential sensitive information. This row will not be sent.'))
            else for (var i=0; i<(row['cells'] as List).length; i++) CheckboxListTile(
              dense: true, contentPadding: EdgeInsets.zero,
              title: Text((row['cells'] as List)[i].toString()),
              value: _cells.contains('${row['id']}:$i'),
              onChanged: (row['cells'] as List)[i].toString().trim().isEmpty ? null : (v) => _change(() {
                final key = '${row['id']}:$i'; if (v == true) { _cells.add(key); } else { _cells.remove(key); }
              })),
          ],
          const Divider(),
          const Text('Exact redacted request preview', style: TextStyle(fontWeight: FontWeight.bold)),
          SelectableText(task == null ? 'Select at least one eligible field and one safe target cell.' :
            const JsonEncoder.withIndent('  ').convert(task)),
          CheckboxListTile(contentPadding: EdgeInsets.zero, value: _redactionConfirmed,
            title: const Text('I inspected the exact request and confirm it contains no information that should be withheld.'),
            onChanged: task == null ? null : (v) => setState(() => _redactionConfirmed = v == true)),
          CheckboxListTile(contentPadding: EdgeInsets.zero, value: _externalConfirmed,
            title: const Text('I consent to this external Gemini request and its possible API cost.'),
            onChanged: task == null ? null : (v) => setState(() => _externalConfirmed = v == true)),
        ]))), actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: task != null && _redactionConfirmed && _externalConfirmed ?
            () => Navigator.pop(context, task) : null, child: const Text('Send redacted evidence'))]);
  }
}

/// Explicit opt-in copy to an unsaved record editor. No automatic merge/save.
class SmartImportAiResultDialog extends StatefulWidget {
  const SmartImportAiResultDialog({super.key, required this.reply, required this.suggestions,
    required this.fields});
  final ImportJson reply, suggestions;
  final List<ImportJson> fields;
  @override
  State<SmartImportAiResultDialog> createState() => _SmartImportAiResultDialogState();
}
class _SmartImportAiResultDialogState extends State<SmartImportAiResultDialog> {
  final Set<String> _selected = {};
  @override
  Widget build(BuildContext context) {
    final result = SmartImportAiPlan.map(widget.reply['result']);
    final fields = {for (final f in widget.fields) f['name']: f};
    return AlertDialog(title: const Text('Gemini evidence — review required'),
      content: SizedBox(width: 660, child: SingleChildScrollView(child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Model: ${result['model'] ?? 'Unknown'}${widget.reply['cached'] == true ? ' · cached result (no new provider call)' : ''}'),
          Text('Attempt usage: ${result['input_tokens'] ?? 0} input / ${result['output_tokens'] ?? 0} output tokens'),
          const SizedBox(height: 8),
          const Text('Evidence validation checks source fragments; it does not guarantee correct interpretation. Compare each value with the original document. Existing mapped or reviewed values will not be overwritten. No business data has changed.'),
          const SizedBox(height: 8),
          if (widget.suggestions.isEmpty) const Text('No unambiguous, locally validated single-record values are available for copying. Review the evidence and enter any verified values manually.')
          else ...[
            const Text('Select missing values to copy into the unsaved review editor:', style: TextStyle(fontWeight: FontWeight.bold)),
            for (final entry in widget.suggestions.entries) CheckboxListTile(contentPadding: EdgeInsets.zero,
              value: _selected.contains(entry.key), title: Text('${fields[entry.key]?['label'] ?? entry.key}: ${SmartImportAiPlan.map(entry.value)['value']}'),
              subtitle: Text('Exact fragment: ${SmartImportAiPlan.map(entry.value)['raw']} · row ${SmartImportAiPlan.map(entry.value)['row']}'),
              onChanged: (v) => setState(() { if (v == true) { _selected.add(entry.key); } else { _selected.remove(entry.key); } })),
          ],
          ExpansionTile(title: const Text('Returned source evidence and unresolved rows'), children: [
            SelectableText(const JsonEncoder.withIndent('  ').convert(result))]),
        ]))), actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
          FilledButton(onPressed: _selected.isEmpty ? null : () => Navigator.pop(context,
            {for (final key in _selected) key: widget.suggestions[key]}), child: const Text('Open review draft'))]);
  }
}

/// Only selected rectangles of the verified original page are copied into a
/// newly encoded PNG. All remaining pixels inside the crop are solid black.
class SmartImportVisualConsentDialog extends StatefulWidget {
  const SmartImportVisualConsentDialog({super.key,required this.plan,required this.page});
  final SmartImportAiPlan plan;
  final ImportJson page;
  @override
  State<SmartImportVisualConsentDialog> createState()=>_SmartImportVisualConsentDialogState();
}
class _SmartImportVisualConsentDialogState extends State<SmartImportVisualConsentDialog> {
  late final Uint8List _pageBytes;
  final _regions=<List<double>>[];
  final _fields=<String>{};
  Offset? _start,_end;
  ImportJson? _crop;
  Uint8List? _cropBytes;
  bool _preparing=false,_redaction=false,_consent=false;
  String? _error;
  @override
  void initState(){super.initState();_pageBytes=base64Decode(widget.page['data'] as String);}
  void _invalidate(){_crop=null;_cropBytes=null;_redaction=false;_consent=false;_error=null;}
  Offset _point(Offset p,double w,double h)=>Offset((p.dx/w).clamp(0.0,1.0).toDouble(),(p.dy/h).clamp(0.0,1.0).toDouble());
  List<double> _box(Offset a,Offset b)=>[math.min(a.dx,b.dx),math.min(a.dy,b.dy),math.max(a.dx,b.dx),math.max(a.dy,b.dy)];
  Future<void> _prepare() async {
    if(_preparing||_regions.isEmpty)return;
    setState((){_invalidate();_preparing=true;});
    try{
      final crop=await SmartImportExtractor.cropVisualPage(widget.page,_regions.map((r)=>List<double>.from(r)).toList());
      final bytes=base64Decode(crop['data'] as String);
      if(!mounted)return;
      setState((){_crop=crop;_cropBytes=bytes;});
    }on SmartImportException catch(e){if(mounted)setState(()=>_error=e.message);}
    catch(_){if(mounted)setState(()=>_error='Could not prepare the local crop. Select smaller regions.');}
    finally{if(mounted)setState(()=>_preparing=false);}
  }
  Widget _rect(List<double> b,double w,double h,Color c)=>Positioned(left:b[0]*w,top:b[1]*h,width:(b[2]-b[0])*w,height:(b[3]-b[1])*h,child:IgnorePointer(child:DecoratedBox(decoration:BoxDecoration(color:c.withOpacity(.14),border:Border.all(color:c,width:2)))));
  Widget _selector()=>LayoutBuilder(builder:(context,constraints){
    final ratio=(widget.page['width'] as num)/(widget.page['height'] as num);
    final w=math.min(constraints.maxWidth,560.0*ratio),h=w/ratio;
    return Center(child:SizedBox(width:w,height:h,child:GestureDetector(
      behavior:HitTestBehavior.opaque,
      onPanStart:_preparing||_regions.length>=3?null:(d)=>setState((){_invalidate();_start=_point(d.localPosition,w,h);_end=_start;}),
      onPanUpdate:_preparing||_regions.length>=3?null:(d)=>setState(()=>_end=_point(d.localPosition,w,h)),
      onPanEnd:_preparing||_regions.length>=3?null:(_)=>setState((){
        if(_start!=null&&_end!=null){final b=_box(_start!,_end!);if(b[2]-b[0]>=.01&&b[3]-b[1]>=.01)_regions.add(b);}
        _start=null;_end=null;
      }),onPanCancel:()=>setState((){_start=null;_end=null;}),
      child:Stack(fit:StackFit.expand,children:[Image.memory(_pageBytes,fit:BoxFit.fill,gaplessPlayback:true),
        for(final b in _regions)_rect(b,w,h,Colors.green),if(_start!=null&&_end!=null)_rect(_box(_start!,_end!),w,h,Colors.orange)]))));
  });
  @override
  Widget build(BuildContext context){
    final task=_crop==null||_fields.isEmpty?null:<String,dynamic>{..._crop!,'allowedFields':_fields.toList()..sort()};
    return AlertDialog(title:const Text('Gemini — visual water-bill evidence'),content:SizedBox(width:700,child:SingleChildScrollView(child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      Text('Verified original · page ${widget.plan.page}'),
      const Text('Drag up to three small, non-overlapping rectangles around the printed label and its value. The full original page remains local. Do not include account numbers, names, addresses, barcodes, or other private information. Everything outside the selected rectangles is omitted or blacked out.'),
      const SizedBox(height:8),_selector(),
      Wrap(spacing:8,children:[Text('${_regions.length}/3 regions'),TextButton(onPressed:_preparing||_regions.isEmpty?null:()=>setState((){_regions.removeLast();_invalidate();}),child:const Text('Undo region')),TextButton(onPressed:_preparing||_regions.isEmpty?null:()=>setState((){_regions.clear();_invalidate();}),child:const Text('Clear')),FilledButton.tonal(onPressed:_preparing||_regions.isEmpty?null:_prepare,child:const Text('Prepare redacted crop'))]),
      if(_preparing)const LinearProgressIndicator(),
      if(_error!=null)Text(_error!,style:TextStyle(color:Theme.of(context).colorScheme.error)),
      const Divider(),const Text('Missing water-bill fields',style:TextStyle(fontWeight:FontWeight.bold)),
      for(final f in widget.plan.fields)CheckboxListTile(contentPadding:EdgeInsets.zero,dense:true,title:Text(f['label']?.toString()??f['name'].toString()),value:_fields.contains(f['name']),onChanged:_preparing?null:(v)=>setState((){final n=f['name'].toString();if(v==true){_fields.add(n);}else{_fields.remove(n);}_redaction=false;_consent=false;})),
      if(_cropBytes!=null)...[const Divider(),const Text('Exact image to be sent to Google (inspect every visible pixel)',style:TextStyle(fontWeight:FontWeight.bold)),
        Container(color:Colors.black,child:Image.memory(_cropBytes!,fit:BoxFit.contain)),
        Text('${_cropBytes!.length} bytes · ${(_crop!['anchorBoxes'] as List).length} evidence region(s) · ${(_crop!['maskBoxes'] as List).length} black mask(s)'),
        const Text('The selected crop is not automatically privacy-safe. Confirm it contains no confidential material and that each requested field has a visible printed label and value.'),
        CheckboxListTile(contentPadding:EdgeInsets.zero,value:_redaction,title:const Text('I inspected the exact crop; the visible content is safe to share.'),onChanged:task==null?null:(v)=>setState(()=>_redaction=v==true)),
        CheckboxListTile(contentPadding:EdgeInsets.zero,value:_consent,title:const Text('I consent to sending this crop to Gemini and the possible API cost.'),onChanged:task==null?null:(v)=>setState(()=>_consent=v==true)),
      ],
    ]))),actions:[TextButton(onPressed:()=>Navigator.pop(context),child:const Text('Cancel')),FilledButton(onPressed:task!=null&&_redaction&&_consent&&!_preparing?()=>Navigator.pop(context,task):null,child:const Text('Send redacted crop'))]);
  }
}

class SmartImportVisualResultDialog extends StatefulWidget {
  const SmartImportVisualResultDialog({super.key,required this.reply,required this.task,required this.suggestions});
  final ImportJson reply,task,suggestions;
  @override
  State<SmartImportVisualResultDialog> createState()=>_SmartImportVisualResultDialogState();
}
class _SmartImportVisualResultDialogState extends State<SmartImportVisualResultDialog>{
  final _selected=<String>{};
  late final Uint8List _bytes;
  @override
  void initState(){super.initState();_bytes=base64Decode(widget.task['data'] as String);}
  @override
  Widget build(BuildContext context){
    final result=SmartImportAiPlan.map(widget.reply['result']);
    return AlertDialog(title:const Text('Gemini visual suggestions — verify against source'),content:SizedBox(width:680,child:SingleChildScrollView(child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      Text('Model: ${result['model']??'Unknown'} · ${result['input_tokens']??0} input / ${result['output_tokens']??0} output tokens${widget.reply['cached']==true?' · cached':''}'),
      const Text('AI visual evidence is not automatically verified. Compare each label and value with the exact crop below and the original document. Existing values cannot be overwritten.'),
      Image.memory(_bytes,fit:BoxFit.contain),
      if(widget.suggestions.isEmpty)const Text('No locally eligible visual suggestions. Review manually.'),
      for(final e in widget.suggestions.entries)CheckboxListTile(contentPadding:EdgeInsets.zero,value:_selected.contains(e.key),title:Text('${e.key}: ${SmartImportAiPlan.map(e.value)['value']}'),subtitle:Text('Printed label: ${SmartImportAiPlan.map(e.value)['label']}\nPrinted value: ${SmartImportAiPlan.map(e.value)['raw']}\nEvidence box: ${SmartImportAiPlan.map(e.value)['box']}'),onChanged:(v)=>setState((){if(v==true){_selected.add(e.key);}else{_selected.remove(e.key);}})),
      ExpansionTile(title:const Text('Returned evidence and unresolved fields'),children:[SelectableText(const JsonEncoder.withIndent('  ').convert(result))]),
    ]))),actions:[TextButton(onPressed:()=>Navigator.pop(context),child:const Text('Close')),FilledButton(onPressed:_selected.isEmpty?null:()=>Navigator.pop(context,{for(final k in _selected)k:widget.suggestions[k]}),child:const Text('Open verified review draft'))]);
  }
}
