// Local, bounded, header-based CSV import. No network, OCR or external AI.
import {registryModules,parseValue,sourceSection,fieldIndex} from './mapper.mjs';
import {isPaginatedReport,mapPaginatedReport} from './csv_report.mjs';
const MAX_ROWS=1000, MAX_SOURCE_ROWS=2000, MAX_COLUMNS=80, MAX_CELL=2000;
const clean=s=>String(s??'').normalize('NFKC').toLowerCase().replace(/[^a-z0-9]+/g,' ').trim();
const RESERVED_TYPES=new Set(['record type','import category']);
const RESERVED_MONTHS=new Set(['report month','reporting month','target report month']);
const MONTHS=['jan','feb','mar','apr','may','jun','jul','aug','sep','oct','nov','dec'];
const MONTH_NAMES=['january','february','march','april','may','june','july','august','september','october','november','december'];
const EVENT_DATE={sub_sale_candidate:'sale_month',sinking_fund_transfer_candidate:'transfer_date',expenditure_candidate:'approval_date',unit_movement_candidate:'movement_date',complaint_candidate:'incident_date',lift_incident_candidate:'incident_date'};
const ALIASES={
 sub_sale_candidate:{unit:['unit no','unit number'],sale_month:['sale period','transfer month','month of sale','month'],status:['transfer status'],remarks:['notes','comments']},
 sinking_fund_transfer_candidate:{transfer_date:['date of transfer'],amount:['transfer amount','amount rm','amount transferred'],notes:['remarks','comments']},
 expenditure_candidate:{approval_date:['date approved','date of approval'],approved_amount:['approved amount rm','total approved'],expenditure_name:['vendor','contractor','company'],description:['expenditure description','expenditure details'],ar_number:['ar no','ar ref','ar reference']},
 unit_movement_candidate:{unit:['unit no','unit number'],movement:['movement type'],movement_date:['date of movement'],remarks:['notes','comments']},
 finance_utilities:{electricity_kwh:['total kwh'],water_m3:['total m3','water consumption m3']},
 occupancy_records:{tower_component:['block','tower']},
 renovation_candidate:{unit:['unit no','unit number']},
 insurance_policy_candidate:{insurer:['insurance company'],policy_number:['policy no']},
 insurance_claim_candidate:{claim_number:['claim no']},
};
// Physical start line is retained even when a quoted cell contains newlines.
function parseDelimited(text,delimiter){
 const rows=[];let row=[],cell='',state='start',line=1,start=1;
 const pushCell=()=>{if(cell.length>MAX_CELL)throw Error(`CSV row ${start}: a cell exceeds ${MAX_CELL} characters.`);row.push(cell);if(row.length>MAX_COLUMNS)throw Error('CSV has too many columns (maximum 80).');cell='';state='start';};
 const pushRow=()=>{pushCell();if(row.some(x=>x.trim()!=='')){rows.push({line:start,endLine:line,cells:row});if(rows.length>MAX_SOURCE_ROWS)throw Error('CSV has too many source rows (including headings). Split the file.');}row=[];};
 for(let i=0;i<text.length;i++){
  const c=text[i];const newline=c==='\r'||c==='\n';
  if(state==='quoted'){
   if(c==='"'){if(text[i+1]==='"'){cell+='"';i++;}else state='closed';}
   else if(newline){if(c==='\r'&&text[i+1]==='\n')i++;cell+='\n';line++;}else cell+=c;
  }else if(c===delimiter){pushCell();}
  else if(newline){pushRow();if(c==='\r'&&text[i+1]==='\n')i++;line++;start=line;}
  else if(state==='closed'){throw Error(`CSV row ${start}: unexpected character after closing quote.`);}
  else if(c==='"'){if(state!=='start')throw Error(`CSV row ${start}: quote inside an unquoted field.`);state='quoted';}
  else{cell+=c;state='plain';}
  if(cell.length>MAX_CELL)throw Error(`CSV row ${start}: a cell exceeds ${MAX_CELL} characters.`);
 }
 if(state==='quoted')throw Error(`CSV row ${start}: unclosed quoted field.`);
 if(row.length||cell.length||state==='closed')pushRow();
 if(rows.length<2)throw Error('CSV must contain a header and at least one non-empty data row.');
 return rows;
}
function decodeCsv(bytes){
 let text;try{text=new TextDecoder('utf-8',{fatal:true}).decode(bytes);}catch{throw Error('CSV must be UTF-8. In Excel, save as CSV UTF-8.');}
 if(!text.trim()||/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/.test(text))throw Error('CSV must contain readable UTF-8 text, not a binary file.');
 return text;
}
function rectangularRows(text,d){
 const rows=parseDelimited(text,d),width=rows[0].cells.length;
 if(rows.length>MAX_ROWS+1)throw Error('CSV supports up to 1000 data rows. Split the file.');
 for(const r of rows.slice(1))if(r.cells.length!==width)throw Error(`CSV row ${r.line}: expected ${width} columns, found ${r.cells.length}.`);
 return rows;
}
export function parseCsv(bytes){
 const text=decodeCsv(bytes);
 const attempts=[],errors=[];for(const d of [',',';','\t'])try{attempts.push({d,rows:rectangularRows(text,d)});}catch(e){errors.push(e.message);}
 const structured=attempts.filter(x=>x.rows[0].cells.length>1);
 if(structured.length>1)throw Error('CSV delimiter is ambiguous. Export again using a consistent delimiter.');
 if(!structured.length){if(/[;,\t]/.test(text))throw Error(errors[0]||'CSV columns are inconsistent. Check the delimiter and quoted fields.');if(!attempts.length)throw Error(errors[0]||'Invalid CSV.');}
 const {d,rows}=structured[0]||attempts[0];const header=rows[0].cells.map(h=>h.trim());
 if(header.some(h=>!clean(h)))throw Error('CSV column headers cannot be blank.');
 if(new Set(header.map(clean)).size!==header.length)throw Error('CSV contains duplicate column headers. Give each column a unique name.');
 return {header,headerLine:rows[0].line,rows:rows.slice(1),delimiter:d};
}
function asMonth(raw){
 const s=String(raw??'').trim();let m=s.match(/^(\d{4})[-/](\d{1,2})(?:-01)?$/);let y,mo;
 if(m){y=Number(m[1]);mo=Number(m[2]);}else{m=s.match(/^([A-Za-z]+)[ -/](\d{4})$/);if(!m)return null;const n=m[1].toLowerCase();mo=MONTHS.indexOf(n)+1;if(!mo)mo=MONTH_NAMES.indexOf(n)+1;y=Number(m[2]);}
 if(y<1900||y>2200||mo<1||mo>12)return null;return `${y}-${String(mo).padStart(2,'0')}-01`;
}
function indexFor(type,module){
 const {fields,index}=fieldIndex(type,module);const result=new Map(index);
 const add=(label,f)=>{const k=clean(label);if(result.has(k)&&result.get(k)?.name!==f.name)result.set(k,null);else if(!result.has(k))result.set(k,f);};
 // CSV-specific aliases are scoped to a registry type. Ambiguity is never guessed.
 for(const f of fields){for(const a of [f.name,f.label,...(ALIASES[type]?.[f.name]||[])])add(a,f);}
 return {fields,index:result};
}
function columnsFor(header,type,modules){
 const {fields,index}=indexFor(type,modules[type]);const mapped=header.map(h=>RESERVED_TYPES.has(clean(h))||RESERVED_MONTHS.has(clean(h))?null:index.get(clean(h))||null);
 const matched=mapped.filter(Boolean);if(new Set(matched.map(f=>f.name)).size!==matched.length)return null;
 return {fields,mapped,matched};
}
// Report exports can contain a title/metadata block, followed by one or more
// tables of different widths. Detect headers against the live registry, not
// the width of the first row. Never discard a non-empty cell in a data row.
function trimTail(cells){let n=cells.length;while(n&& !cells[n-1].trim())n--;return cells.slice(0,n);}
function sameHeader(a,b){return a.length===b.length&&a.every((x,i)=>clean(x)===clean(b[i]));}
function typeHeading(row,modules){
 const values=row.cells.filter(v=>v.trim());if(values.length!==1)return null;
 const key=clean(values[0].replace(/^\s*(?:\d+(?:\.\d+)*[.)]?|[A-Z][.)])\s+/,''));
 const matches=Object.keys(modules).filter(t=>clean(t)===key||clean(modules[t].label)===key);
 return matches.length===1?matches[0]:null;
}
function headerProbe(row,indexes,forcedType,hint=null,first=false){
 const header=trimTail(row.cells).map(v=>v.trim());const keys=header.map(clean);
 if(!keys.length)return null;
 const typeColumn=keys.some(k=>RESERVED_TYPES.has(k));
 const monthColumn=keys.some(k=>RESERVED_MONTHS.has(k)||k==='month');
 const ranked=Object.entries(indexes).map(([type,index])=>({type,n:keys.filter(k=>!RESERVED_TYPES.has(k)&&!RESERVED_MONTHS.has(k)&&index.get(k)).length}));
 const most=Math.max(0,...ranked.map(x=>x.n));
 const chosen=ranked.find(x=>x.type===(hint||forcedType));
 // A bare metadata pair such as Month, October 2026 is not a header.
 // One mapped field is enough only with an explicit type column, an actual
 // section title, or a deliberate single-field/report-month import.
 const strong=most>=2 || typeColumn&&most>=1 || monthColumn&&most>=1&&keys.every(k=>RESERVED_MONTHS.has(k)||k==='month'||Object.values(indexes).some(i=>i.get(k))) ||
   !!(chosen?.n&&(hint||first&&header.length===1));
 if(!strong)return null;
 return {header,headerLine:row.line,hint,invalid:keys.some(k=>!k)?'blank':new Set(keys).size!==keys.length?'duplicate':null};
}
function checkHeader(probe){
 if(probe.invalid==='blank')throw Error(`CSV header row ${probe.headerLine}: column headers cannot be blank between named columns.`);
 if(probe.invalid==='duplicate')throw Error(`CSV header row ${probe.headerLine}: duplicate column headers. Give each column a unique name.`);
}
function parseReportCsv(bytes,modules,forcedType,sheetRows=null){
 const text=sheetRows?null:decodeCsv(bytes),indexes=Object.fromEntries(Object.entries(modules).map(([t,m])=>[t,indexFor(t,m).index]));
 const possibilities=[];
 for(const d of sheetRows?[',']:[',',';','\t']){
  let rows;try{rows=sheetRows??parseDelimited(text,d);}catch{continue;}
  // A wrong delimiter must not win simply because one text cell happens to
  // equal a field name. Prefer recognized multi-column headers.
  let found=null;
  for(let i=0;i<rows.length;i++){
   const hint=i?typeHeading(rows[i-1],modules):null;
   const probe=headerProbe(rows[i],indexes,forcedType,hint,i===0);
   if(probe){found={i,probe};break;}
  }
  if(found)possibilities.push({d,rows,...found});
 }
 const multi=possibilities.filter(p=>p.probe.header.length>1);
 if(multi.length>1)throw Error('CSV delimiter is ambiguous. Export again using a consistent delimiter.');
 if(!multi.length&&possibilities.length>1){
  // A genuine one-column file has identical rows under every delimiter.
  const first=possibilities[0];
  const identical=possibilities.every(p=>p.rows.length===first.rows.length&&p.rows.every((r,i)=>r.line===first.rows[i].line&&JSON.stringify(r.cells)===JSON.stringify(first.rows[i].cells)));
  if(!identical)throw Error('CSV delimiter is ambiguous. Export again using a consistent delimiter.');
 }
 const chosen=multi[0]||possibilities[0];
 if(!chosen){
  if(sheetRows){
   const header=trimTail(sheetRows[0]?.cells||[]).map(h=>h.trim());
   if(sheetRows.length<2||!header.length||header.some(h=>!clean(h))||new Set(header.map(clean)).size!==header.length)throw Error('Excel has no reliable table header.');
   const data=sheetRows.slice(1).map(r=>{if(r.cells.slice(header.length).some(v=>v.trim()))throw Error(`Excel row ${r.line}: unexpected values beyond the header.`);return {...r,cells:r.cells.slice(0,header.length)};});
   return {tables:[{header,headerLine:sheetRows[0].line,rows:data,hint:null}],delimiter:',',ignored:[],repeated:[],rawRows:sheetRows,normalized:[]};
  }
  // Preserve the original diagnostics and single-table support for CSVs whose
  // headers need a manually selected category or contain unfamiliar columns.
  try{const p=parseCsv(bytes);return {tables:[{...p,hint:null}],delimiter:p.delimiter,ignored:[],repeated:[],rawRows:[{line:p.headerLine,cells:p.header},...p.rows],normalized:[]};}
  catch(e){const m=String(e.message).match(/CSV row (\d+): expected (\d+) columns, found (\d+)/);if(m)throw Error(`CSV row ${m[1]}: expected ${m[2]} columns, found ${m[3]}. No reliable table header was detected. Select the CSV category, or check for unquoted commas and inconsistent headers.`);throw e;}
 }
 const {d,rows,i:first,probe}=chosen;
 checkHeader(probe);
 const tables=[],ignored=rows.slice(0,first).map(r=>r.line),repeated=[],normalized=[];
 let current={...probe,rows:[]};tables.push(current);
 let count=0;
 for(let i=first+1;i<rows.length;i++){
  const row=rows[i],cells=trimTail(row.cells);
  // Recognize an explicit category title only if the following row is a
  // plausible header. A one-cell business value alone is never discarded.
  const hint=typeHeading(row,modules);
  if(hint&&rows[i+1]){
   const next=headerProbe(rows[i+1],indexes,forcedType,hint);
   if(next){checkHeader(next);ignored.push(row.line);current={...next,rows:[]};tables.push(current);i++;continue;}
  }
  if(sameHeader(cells,current.header)){repeated.push(row.line);continue;}
  const next=headerProbe(row,indexes,forcedType);
  const separated=row.line>rows[i-1].endLine+1;
  // A different-width registered header (or a header after a blank separator)
  // starts a new table. The old header's width does not apply to this table.
  if(next&&(cells.length!==current.header.length||separated)){
   checkHeader(next);current={...next,rows:[]};tables.push(current);continue;
  }
  const width=current.header.length;
  if(row.cells.length>width&&row.cells.slice(width).every(v=>!v.trim())){
   normalized.push(row.line);current.rows.push({...row,cells:row.cells.slice(0,width)});
  }else if(row.cells.length!==width){
   throw Error(`CSV row ${row.line}: expected ${width} columns for header row ${current.headerLine}, found ${row.cells.length}. Check for missing separators or commas inside unquoted values (e.g. "23,189.78"). No values were shifted or discarded.`);
  }else current.rows.push(row);
  if(++count>MAX_ROWS)throw Error('CSV supports up to 1000 data rows. Split the file.');
 }
 if(!count)throw Error('CSV contains table headings but no data rows.');
 if(tables.some(t=>!t.rows.length))throw Error(`CSV header row ${tables.find(t=>!t.rows.length).headerLine}: table has no data rows.`);
 return {tables,delimiter:d,ignored,repeated,normalized,rawRows:rows};
}
function convert(f,raw){if(f.name==='sale_month'){const v=asMonth(raw);if(v)return {value:v};const p=parseValue(f,raw);return p.value?{value:p.value.slice(0,7)+'-01'}:p;}return parseValue(f,raw);}
export function mapCsvRows(rows,registry,forcedType=null){return mapCsv(null,registry,forcedType,rows);}
export function mapCsv(bytes,registry,forcedType=null,sheetRows=null){
 const modules=registryModules(registry),types=Object.keys(modules);
 if(forcedType&&!types.includes(forcedType))throw Error('Choose an available website category.');
 // Determine paginated reports before the flat/table CSV parser applies any
 // rectangular assumptions. Validate quoting and limits on the same original bytes.
 const decoded=sheetRows?null:decodeCsv(bytes), reportLayouts=[];
 for(const delimiter of sheetRows?[',']:[',',';','\t']){
   let rows;try{rows=sheetRows??parseDelimited(decoded,delimiter);}catch{continue;}
   if(isPaginatedReport(rows)&&rows.some(r=>r.cells.length>1))reportLayouts.push({rows,delimiter});
 }
 if(reportLayouts.length>1)throw Error('Report CSV delimiter is ambiguous. Export using a consistent delimiter.');
 if(reportLayouts.length===1){const p=reportLayouts[0];return mapPaginatedReport(p.rows,registry,forcedType,p.delimiter);}
 const {tables,delimiter,ignored,repeated,normalized,rawRows}=parseReportCsv(bytes,modules,forcedType,sheetRows);
 const sections=new Map(),unmapped=new Set(),months=new Set();
 let count=0;
 for(const {header,headerLine,rows,hint} of tables){
 if(forcedType&&hint&&forcedType!==hint)throw Error(`CSV header row ${headerLine}: section title conflicts with selected category. Choose Auto-detect for mixed-category CSV.`);
 const typeCols=header.map((h,i)=>RESERVED_TYPES.has(clean(h))?i:-1).filter(i=>i>=0),monthCols=header.map((h,i)=>RESERVED_MONTHS.has(clean(h))?i:-1).filter(i=>i>=0);
 if(typeCols.length>1||monthCols.length>1)throw Error('CSV has more than one record type or reporting month column.');
 const tc=typeCols[0],mc=monthCols[0];
 const plans=new Map(types.map(t=>[t,columnsFor(header,t,modules)]));
 let detected=forcedType||hint;
 if(tc===undefined){
  const ranked=types.map(type=>({type,n:plans.get(type)?.matched.length??0})).sort((a,b)=>b.n-a.n);
  const inferred=ranked.length&&ranked[0].n>=2&&ranked[1]?.n!==ranked[0].n&&plans.get(ranked[0].type)?.mapped.some((field,i)=>field&&types.every(t=>t===ranked[0].type||!plans.get(t)?.mapped[i]))?ranked[0].type:null;
  if(detected&&inferred&&detected!==inferred&&(hint||tables.length>1))throw Error(`CSV header row ${headerLine}: the table category conflicts with the selected category or section title. Choose Auto-detect for mixed-category CSV.`);
  if(!detected&&!inferred)throw Error('Could not identify one website category from the CSV headers. Select a CSV category and scan again, or add a record_type column.');
  detected=detected||inferred;
 }
 for(const row of rows){
  count++;
  let type=detected;
  if(tc!==undefined){const raw=row.cells[tc].trim(),matches=types.filter(t=>t===raw||clean(t)===clean(raw)||clean(modules[t].label)===clean(raw));if(matches.length!==1)throw Error(`CSV row ${row.line}: unknown or ambiguous record_type. Use an exact website category label or registry key.`);type=matches[0];if((forcedType&&forcedType!==type)||(hint&&hint!==type))throw Error(`CSV row ${row.line}: category conflicts with the selected category or section title. Choose Auto-detect for mixed-category CSV.`);}
  const plan=plans.get(type);if(!plan||!plan.matched.length)throw Error(`CSV row ${row.line}: no unique field mapping for ${modules[type]?.label||type}. Check duplicate destination columns or rename headers.`);
  const genericMonth=header.findIndex((h,i)=>clean(h)==='month'&&!plan.mapped[i]);
  const rec={record_type:type,source_record_key:`${type}:csv:r${row.line}`,target_scope:'report',source_values:{},proposed_values:{},field_provenance:{},field_issues:{},source_evidence:{page:1,csv_row:row.line,csv_header_row:headerLine,parser:'csv-v1',method:'programmed',lines:[],ai_rows:[],unmapped_columns:[]}};
  for(let i=0;i<header.length;i++){
   const raw=row.cells[i],f=plan.mapped[i];if(!raw.trim()||i===tc||i===mc||i===genericMonth)continue;
   if(!f){unmapped.add(header[i]);rec.source_evidence.unmapped_columns.push({column:i+1,header:header[i],value:raw});continue;}
   rec.source_values[f.name]=raw;rec.field_provenance[f.name]={page:1,line:row.line,csv_row:row.line,column:i+1,header:header[i],method:'programmed',raw};
   const parsed=convert(f,raw);if(Object.hasOwn(parsed,'value'))rec.proposed_values[f.name]=parsed.value;else rec.field_issues[f.name]={message:parsed.issue};
  }
  if(!Object.keys(rec.source_values).length)throw Error(`CSV row ${row.line}: no non-empty mapped values. Fix its headers or remove the unrelated row.`);
  for(const f of plan.fields)if(f.requiredOnCreate===true&&!Object.hasOwn(rec.proposed_values,f.name)&&!rec.field_issues[f.name])rec.field_issues[f.name]={message:'Required field missing. Enter the value in review.'};
  const date=rec.proposed_values[EVENT_DATE[type]],eventMonth=typeof date==='string'?date.slice(0,7)+'-01':null;
  const monthInputs=[mc,genericMonth>=0?genericMonth:undefined].filter(i=>i!==undefined&&row.cells[i].trim());
  const monthValues=monthInputs.map(i=>asMonth(row.cells[i]));
  if(monthValues.some(v=>!v))throw Error(`CSV row ${row.line}: invalid report_month. Use YYYY-MM or Month YYYY.`);
  if(new Set(monthValues).size>1)throw Error(`CSV row ${row.line}: Month and report_month disagree.`);
  const explicit=monthValues[0]||null;
  if(monthInputs.length)rec.source_evidence.csv_reporting_month=monthInputs.map(i=>({column:i+1,header:header[i],raw:row.cells[i]}));
  if(explicit&&eventMonth&&explicit!==eventMonth)throw Error(`CSV row ${row.line}: report_month differs from the transaction month. Correct the source before importing.`);
  if(explicit||eventMonth){rec.target_report_month=explicit||eventMonth;months.add(rec.target_report_month);}
  rec.source_evidence.lines=[{page:1,line:row.line,text:row.cells.join(' | ').slice(0,1200)}];
  if(rec.source_evidence.unmapped_columns.length)rec.field_issues._unmapped={message:'Some non-empty CSV columns were not mapped. Check the source before saving.',blocking:false};
  const sec=sourceSection(modules[type],type,rec);if(!sec)throw Error(`CSV row ${row.line}: category has no supported registry section.`);
  const key=`p1-${sec}-${type}-csv`;
  if(!sections.has(key))sections.set(key,{section_key:key,section_name:modules[type].label||type,page_numbers:[1],layout_signature:'csv-v1',processing_method:'programmed',diagnostics:{source_format:'csv'},records:[]});
  sections.get(key).records.push(rec);
 }
 }
 const layoutNotes=[];
 const lineList=a=>a.slice(0,25).join(', ')+(a.length>25?', ...':'');
 if(ignored.length)layoutNotes.push(`${ignored.length} source row(s) before table headers or used as section titles are not imported (rows ${lineList(ignored)}). Check the original for any other data.`);
 if(repeated.length)layoutNotes.push(`${repeated.length} repeated header row(s) omitted (rows ${lineList(repeated)}).`);
 if(normalized.length)layoutNotes.push(`Empty trailing columns ignored on ${normalized.length} row(s).`);
 if(tables.length>1)layoutNotes.push(`${tables.length} tables detected at header rows ${lineList(tables.map(t=>t.headerLine))}.`);
 const warning=[...layoutNotes,unmapped.size?'Unmapped CSV columns: '+[...unmapped].join(', ')+'. Check the original before saving.':null].filter(Boolean).join(' ')||null;
 return {sections:[...sections.values()],record_count:count,diagnostics:[{page:1,method:'programmed',source_format:'csv',candidate_count:count,warning}],coverage_issues:[],csv_layout_note:layoutNotes.join(' '),csv_header_rows:tables.map(t=>t.headerLine),csv_unmapped_headers:[...unmapped],csv_delimiter:delimiter,detected_month:months.size===1?[...months][0]:null,preview:[{page:1,method:'programmed',text:rawRows.map(r=>`Row ${r.line}: ${r.cells.join(' | ')}`).join('\n').slice(0,12000)}]};
}
