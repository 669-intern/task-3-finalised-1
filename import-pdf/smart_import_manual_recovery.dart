import 'dart:convert';
import 'package:flutter/material.dart';
import 'smart_import_ai.dart';
import 'smart_import_service.dart';

/// Recovery for unsupported layouts: a human selects the actual source page,
/// registry module, source field and exact printed value. No invented records.
class SmartImportManualRecoveryDialog extends StatefulWidget {
  const SmartImportManualRecoveryDialog({super.key,required this.registry,required this.preview,required this.initialType});
  final ImportJson registry;
  final List<ImportJson> preview;
  final String? initialType;
  @override
  State<SmartImportManualRecoveryDialog> createState()=>_SmartImportManualRecoveryDialogState();
}
class _SmartImportManualRecoveryDialogState extends State<SmartImportManualRecoveryDialog>{
  String? _type,_section,_field,_error;
  int? _page;
  bool _verified=false;
  final _label=TextEditingController(),_value=TextEditingController(),_extra=TextEditingController();
  ImportJson get _doc=>SmartImportAiPlan.map(widget.registry['document']);
  ImportJson get _modules=>SmartImportAiPlan.map(_doc['modules']);
  List<String> get _types=>(_doc['commitRecordTypes'] as List).whereType<String>().where((v)=>_modules.containsKey(v)).toList();
  ImportJson get _module=>SmartImportAiPlan.map(_modules[_type]);
  List<String> get _sections=>(_module['sections'] is List?(_module['sections'] as List).whereType<String>():<String>[]).where((v)=>RegExp(r'^[a-z_]{1,40}$').hasMatch(v)).toList();
  List<ImportJson> get _fields=>SmartImportAiPlan.list(_module['fields']).where((f)=>f['classification']=='import_candidate'&&(_section!='water'||f['name'].toString().startsWith('water_'))&&(_section!='electricity'||!f['name'].toString().startsWith('water_'))).toList();
  List<int> get _pages=>widget.preview.map((v)=>v['page']).whereType<int>().where((p)=>p>0&&p<=50).toSet().toList()..sort();
  String get _text=>widget.preview.where((v)=>v['page']==_page).map((v)=>v['text']?.toString()??'').join('\n');
  @override
  void initState(){super.initState();_page=_pages.isEmpty?null:_pages.first;if(_types.contains(widget.initialType)){_type=widget.initialType;_section=_sections.length==1?_sections.single:null;}}
  @override
  void dispose(){_label.dispose();_value.dispose();_extra.dispose();super.dispose();}
  void _change(VoidCallback f)=>setState((){f();_verified=false;_error=null;});
  void _save(){
    try{
      if(!_verified||_type==null||_page==null||_section==null||_field==null||!_sections.contains(_section)||!_pages.contains(_page))throw const SmartImportException('Choose the page, module, section and printed field, then confirm the source.');
      final definition=_fields.firstWhere((f)=>f['name']==_field);
      final label=_label.text.trim(),raw=_value.text.trim();
      if(label.isEmpty||label.length>250||raw.isEmpty||raw.length>2000)throw const SmartImportException('Enter the exact printed label and value.');
      final value=SmartImportAiPlan.normalize(definition,raw);
      if(value==null)throw const SmartImportException('The printed value is not valid for the selected field. Check its type and format.');
      final rows=<ImportJson>[{'id':1,'role':'target','cells':[label,raw]}];
      final extra=_extra.text.trim();
      if(extra.isNotEmpty){
        final lines=extra.split('\n').where((s)=>s.trim().isNotEmpty).toList();
        if(lines.length>10)throw const SmartImportException('At most ten additional source rows.');
        for(final line in lines){final cells=line.split('|').map((s)=>s.trim()).toList();if(cells.length<2||cells.length>12||cells.any((s)=>s.isEmpty||s.length>1000))throw const SmartImportException('Use exact printed label | value (or table cells), separated by |.');rows.add({'id':rows.length+1,'role':'target','cells':cells});}
      }
      if(utf8.encode(jsonEncode(rows)).length>12000)throw const SmartImportException('Source evidence is too large.');
      final key='manual-${SmartImportService.newId()}';
      final rec=<String,dynamic>{'record_type':_type,'source_record_key':key,'target_scope':'report','source_values':{_field!:raw},'proposed_values':{_field!:value},
        'field_provenance':{_field!:{'page':_page,'method':'manual','raw':raw,'label':label,'user_transcribed':true}},
        'source_evidence':{'page':_page,'method':'manual','user_transcribed':true,'ai_rows':rows,'lines':[for(final r in rows){'page':_page,'line':r['id'],'text':(r['cells'] as List).join(' | ')}]},'field_issues':{}};
      Navigator.pop(context,<String,dynamic>{'section_key':'p$_page-$_section-$_type-$key','section_name':_module['label']??_type,'page_numbers':[_page],'layout_signature':'manual-source-v1','processing_method':'manual','diagnostics':{'source_transcription':true},'records':[rec]});
    }on SmartImportException catch(e){setState(()=>_error=e.message);}catch(_){setState(()=>_error='Check the source field and value.');}
  }
  @override
  Widget build(BuildContext context)=>AlertDialog(title:const Text('Recover an unrecognized document'),content:SizedBox(width:650,child:SingleChildScrollView(child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
    const Text('No automatic candidate was found. Inspect the original file and enter at least one real printed value to create a review-only candidate. Do not invent a value, date, or record. Optional transcribed rows can be used by the existing consent-gated Gemini text fallback.'),
    const SizedBox(height:12),DropdownButtonFormField<int>(initialValue:_page,decoration:const InputDecoration(labelText:'Original page'),items:[for(final p in _pages)DropdownMenuItem(value:p,child:Text('Page $p'))],onChanged:(v)=>_change(()=>_page=v)),
    ExpansionTile(title:const Text('Local extracted text (may be incomplete)'),children:[SelectableText(_text.isEmpty?'No reliable text. Inspect the original file directly.':_text)]),
    DropdownButtonFormField<String>(initialValue:_type,isExpanded:true,decoration:const InputDecoration(labelText:'Record type'),items:[for(final t in _types)DropdownMenuItem(value:t,child:Text(SmartImportAiPlan.map(_modules[t])['label']?.toString()??t,overflow:TextOverflow.ellipsis))],onChanged:(v)=>_change((){_type=v;_section=_sections.length==1?_sections.single:null;_field=null;})),
    DropdownButtonFormField<String>(key:ValueKey(_type),initialValue:_section,isExpanded:true,decoration:const InputDecoration(labelText:'Source section'),items:[for(final s in _sections)DropdownMenuItem(value:s,child:Text(s.replaceAll('_',' ')))],onChanged:(v)=>_change((){_section=v;_field=null;})),
    DropdownButtonFormField<String>(key:ValueKey('$_type/$_section'),initialValue:_field,isExpanded:true,decoration:const InputDecoration(labelText:'One actual printed field'),items:[for(final f in _fields)DropdownMenuItem(value:f['name'].toString(),child:Text(f['label']?.toString()??f['name'].toString(),overflow:TextOverflow.ellipsis))],onChanged:(v)=>_change(()=>_field=v)),
    TextField(controller:_label,maxLength:250,decoration:const InputDecoration(labelText:'Exact printed label'),onChanged:(_)=>_change((){})),
    TextField(controller:_value,maxLength:2000,decoration:const InputDecoration(labelText:'Exact printed value',helperText:'Dates: YYYY-MM-DD or DD/MM/YYYY; enter only the visible value.'),onChanged:(_)=>_change((){})),
    TextField(controller:_extra,maxLines:5,maxLength:10000,decoration:const InputDecoration(labelText:'Optional additional printed rows',hintText:'Label | Value\nLabel | Value',helperText:'Transcribe only this same record; no unrelated rows.'),onChanged:(_)=>_change((){})),
    CheckboxListTile(contentPadding:EdgeInsets.zero,value:_verified,title:const Text('I checked the original page and confirm these values and labels are actual source evidence.'),onChanged:(v)=>setState(()=>_verified=v==true)),
    if(_error!=null)Text(_error!,style:TextStyle(color:Theme.of(context).colorScheme.error)),
  ]))),actions:[TextButton(onPressed:()=>Navigator.pop(context),child:const Text('Cancel')),FilledButton(onPressed:_verified?_save:null,child:const Text('Add review candidate'))]);
}
