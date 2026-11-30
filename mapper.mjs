// Deterministic Smart Import mapper. No external network, database writes or AI.
// Match only explicit labels/headings; preserve ambiguous values as issues.
const MODULE_HEADINGS = {
  water_bill: ['water bill', 'bil air', 'bil bekalan air', 'water supply bill'],
  finance_utilities: ['utilities','utility expenses','electricity','electricity consumption','water consumption'],
  site_profile_candidate: ['site information','site profile','property information'],
  fixed_deposit_candidate: ['fixed deposits','fixed deposit'],
  sinking_fund_transfer_candidate: ['sinking fund transfers','sinking fund transfer'],
  expenditure_candidate: ['approved expenditures','approved expenditure','expenditures'],
  occupancy_records: ['occupancy','occupancy records','occupancy status'],
  unit_movement_candidate: ['unit movements','unit movement','move in move out'],
  sub_sale_candidate: ['sub sales','sub-sales','sub sale','sub-sale'],
  asset_candidate: ['asset register','asset inventory','assets'],
  licence_candidate: ['licences','licenses','licences and permits','license and permits'],
  compliance_candidate: ['compliance','compliance checklist'],
  insurance_policy_candidate: ['insurance policies','insurance policy','insurance coverage'],
  insurance_claim_candidate: ['insurance claims','insurance claim'],
  service_provider_candidate: ['service providers','service provider','service contracts'],
  renovation_candidate: ['renovations','renovation','renovation records'],
  agm_resolution_candidate: ['agm egm resolutions','agm resolutions','egm resolutions','agm egm','agm','egm'],
  maintenance_candidate: ['maintenance','maintenance works','maintenance activities'],
  complaint_candidate: ['complaints','complaint records','complaints register'],
  lift_incident_candidate: ['lift incidents','lift incident','lift breakdowns'],
  finance_billing_collection: ['billing and collection','billing collection','billing and collections'],
  committee_member_candidate: ['management committee','committee members','committee']
};
const EXTRA = {
  water_bill: {
    water_m3: ['water consumption','penggunaan air','penggunaan air m3','penggunaan m3','jumlah penggunaan','jumlah penggunaan m3','consumption m3'],
    water_bill_rm: ['total bill','total bill rm','jumlah bil','jumlah bil rm','jumlah bil semasa','current bill amount'],
    water_period_start: ['period start','billing period start','tarikh mula','tarikh mula bil'],
    water_period_end: ['period end','billing period end','tarikh akhir','tarikh akhir bil']
  },
  finance_utilities: {
    electricity_kwh: ['electricity consumption kwh','electricity consumption','electricity usage kwh'],
    electricity_bill_rm: ['electricity bill','electricity bill amount'],
    electricity_total_bill_rm: ['electricity total bill','total electricity bill'],
    water_m3: ['water consumption','water usage m3'],
    water_bill_rm: ['water bill rm','water bill amount'],
  },
  asset_candidate: { qty: ['qty','quantity','units qty'] },
  occupancy_records: { tower_component: ['tower','block','tower component'], owner_occupied: ['owner occupied'], tenant_occupied: ['tenant occupied'], commercial_units: ['commercial units'] },
  committee_member_candidate: { member_name: ['member name','name'], designation: ['designation','position'] },
  service_provider_candidate: { company: ['company','company person in charge pic'], contact: ['contact','contact details'], renewal_date: ['expiry date','renewal date','expiry renewal date'] },
  licence_candidate: { name: ['licence','license','licence requirement','license requirement'], issuing_authority: ['authority','vendor','authority vendor'], issue_date: ['valid from'], expiry_date: ['valid to'] },
  expenditure_candidate: { approved_amount: ['approved amount','approved amount rm'], expenditure_name: ['company name'], ar_number: ['ar no','ar number'] },
  lift_incident_candidate: { lift_number: ['lift no','lift number'] },
  sinking_fund_transfer_candidate: { transfer_date: ['date of transfer'], amount: ['amount rm'] },
  sub_sale_candidate: { unit: ['unit no','unit number'], sale_month: ['sale period'] },
  unit_movement_candidate: { unit: ['unit no','unit number'], movement: ['moving in out'] }
};
const normal = s => String(s ?? '').normalize('NFKC').toLowerCase().replace(/m\s*[³3]/g,'m3').replace(/[^a-z0-9]+/g,' ').trim();
const cleanHeading = s => normal(String(s).replace(/^\s*(?:\d+(?:\.\d+)*[.)]?|[A-Z][.)])\s+/,''));
const own = (o,k) => Object.prototype.hasOwnProperty.call(o,k);
export function registryModules(envelope) {
  const m = envelope?.document?.modules;
  if (!m || Array.isArray(m) || typeof m !== 'object') throw new Error('Invalid mapping registry.');
  const allowed = new Set(envelope.document.commitRecordTypes || []);
  return Object.fromEntries(Object.entries(m).filter(([k,v]) => allowed.has(k) && Array.isArray(v.fields)));
}
export function fieldIndex(type,module) {
  const fields = module.fields.filter(f=>f.classification==='import_candidate');
  const index = new Map();
  for (const f of fields) {
    for (const raw of [f.name,f.label,...(EXTRA[type]?.[f.name]||[])]) {
      const key=normal(raw); if (!key) continue;
      if (index.has(key) && index.get(key)?.name!==f.name) index.set(key,null);
      else if (!index.has(key)) index.set(key,f);
    }
  }
  return {fields,index};
}
function parseDate(raw) {
  let a=String(raw).trim().match(/^(\d{4})[-/](\d{1,2})[-/](\d{1,2})$/), y,m,d;
  if(a) [,y,m,d]=a.map(Number);
  else { a=String(raw).trim().match(/^(\d{1,2})[/-](\d{1,2})[/-](\d{4})$/); if(!a)return null; [,d,m,y]=a.map(Number); }
  if(y<1900||y>2200||m<1||m>12||d<1||d>31)return null;
  const v=new Date(Date.UTC(y,m-1,d));
  if(v.getUTCFullYear()!==y||v.getUTCMonth()!==m-1||v.getUTCDate()!==d)return null;
  return `${y}-${String(m).padStart(2,'0')}-${String(d).padStart(2,'0')}`;
}
export function parseValue(field,raw) {
  const s=String(raw??'').trim();
  if (!s || /^(?:[-\u2013\u2014]+|n\/?a|null)$/i.test(s) && !(field.enum||[]).some(v=>normal(v)===normal(s))) return {issue:'Blank or unavailable source value.'};
  if (Array.isArray(field.enum)) {
    const matches=field.enum.filter(v=>normal(v)===normal(s));
    return matches.length===1?{value:matches[0]}:{issue:'Value does not match a permitted option.'};
  }
  let value;
  if(field.type==='number'||field.type==='integer') {
    // No permissive parseFloat: refuse malformed OCR, ranges, footnotes and multiple amounts.
    let n=s.replace(/^\((?:RM|kWh|m[³3]|hours?|%|units?)\)\s*/i,'').replace(/^RM\s*/i,'').replace(/\s*(?:RM|kWh|m[³3]|hours?|%|units?)$/i,'').trim();
    if(/^\(.*\)$/.test(n)) n='-'+n.slice(1,-1).trim();
    if(!/^[+-]?(?:\d+|\d{1,3}(?:,\d{3})+)(?:\.\d+)?$/.test(n))return {issue:'Not one unambiguous number.'};
    value=Number(n.replace(/,/g,''));
    if(!Number.isFinite(value)||field.type==='integer'&&!Number.isSafeInteger(value))return {issue:'Invalid number or integer.'};
    if(typeof field.min==='number'&&value<field.min||typeof field.max==='number'&&value>field.max)return {issue:'Outside registry range.'};
  } else if(field.type==='date') {
    value=parseDate(s); if(!value)return {issue:'Unrecognized or invalid date. Use YYYY-MM-DD or DD/MM/YYYY.'};
  } else if(field.type==='boolean') {
    if(/^(yes|true|ya)$/i.test(s))value=true;else if(/^(no|false|tidak)$/i.test(s))value=false;else return {issue:'Not an explicit yes/no value.'};
  } else if(field.type==='text') { if(s.length>2000)return {issue:'Source text is too long for automatic mapping.'};value=s; }
  else return {issue:'Unsupported field type.'};
  return {value};
}
// Convert PDF / OCR items into rows and cells. Coordinates normalized to 0..1000.
export function groupRows(items) {
  const list=items.filter(x=>String(x.text||'').trim() && Number.isFinite(x.x) && Number.isFinite(x.y)).sort((a,b)=>a.y-b.y||a.x-b.x);
  const rows=[];
  for(const item of list){
    const last=rows.at(-1);const tol=Math.max(2,Math.min(7,(item.h||10)*0.38));
    if(last&&Math.abs(item.y-last.y)<=tol)last.items.push(item);else rows.push({y:item.y,items:[item]});
  }
  return rows.map((r,i)=>{
    const words=r.items.sort((a,b)=>a.x-b.x), cells=[];
    for(const item of words){
      const last=cells.at(-1);const gap=last?item.x-last.end:Infinity;
      if(last&&gap<=Math.max(4,Math.min(13,(item.h||10)*0.65))){last.text+=' '+item.text.trim();last.end=Math.max(last.end,item.x+item.w);if(Number.isFinite(item.confidence))last.confidence=Math.min(last.confidence??100,item.confidence);}
      else cells.push({x:item.x,end:item.x+item.w,text:item.text.trim(),confidence:item.confidence});
    }
    return {line:i+1,y:r.y,cells,text:cells.map(c=>c.text).join(' | ')};
  });
}
function heading(row,modules){
  // A row of multiple aligned cells may be a table header, not a section title.
  if(row.cells.length!==1||row.cells.some(c=>Number.isFinite(c.confidence)&&c.confidence<70))return null;
  const txt=cleanHeading(row.cells.map(c=>c.text).join(' '));
  const types=Object.keys(modules).filter(k=>[modules[k].label,...(MODULE_HEADINGS[k]||[])].some(x=>cleanHeading(x)===txt));
  return types.length===1?types[0]:null;
}
function headers(row,index) {
  const anchors=row.cells.map(c=>({field:index.get(normal(c.text)),x:c.x,end:c.end}));
  const found=anchors.filter(c=>c.field);
  // Preserve unknown columns as boundaries. Never map their data to a nearby known field.
  return found.length>=2&&new Set(found.map(c=>c.field.name)).size===found.length?anchors.sort((a,b)=>a.x-b.x):null;
}
function keyValues(row,index,type) {
  const out=[];
  // explicit label: value, or adjacent aligned label and value cells
  for(let i=0;i<row.cells.length;i++){
    const c=row.cells[i];let m=c.text.match(/^([^:]{1,120}):\s*(.+)$/);
    if(m){const f=index.get(normal(m[1]));if(f)out.push({f,raw:m[2],x:c.x});}
    else {
      const f=index.get(normal(c.text.replace(/:\s*$/,'')));
      if(f&&row.cells[i+1]&&!index.get(normal(row.cells[i+1].text))){out.push({f,raw:row.cells[++i].text,x:c.x});continue;}
      // Exact known label followed by an explicit numeric/date value in a single OCR cell.
      // Text fields must have a colon or separate cells, never arbitrary suffixes.
      for(const [label,field] of [...index].sort((a,b)=>b[0].length-a[0].length)){
        if(!field||field.type==='text')continue;
        const escaped=label.replace(/[.*+?^${}()|[\]\\]/g,'\\$&').replace(/ /g,'[\\s_/-]+');
        const match=c.text.match(new RegExp('^'+escaped+'\\s+(.*)$','i'));
        if(match&&match[1]){out.push({f:field,raw:match[1],x:c.x});break;}
      }
    }
  }
  // A water billing period explicitly labelled as a pair. Never infer from due date.
  if(type==='water_bill'){
    const all=row.cells.map(c=>c.text).join(' ');
    const m=all.match(/^\s*(?:billing period|tempoh bil|tempoh bil air)\s*[:\-]?\s*(\d{1,2}[/-]\d{1,2}[/-]\d{4}|\d{4}-\d{2}-\d{2})\s*(?:to|hingga|sampai|\u2013|\u2014|-)\s*(\d{1,2}[/-]\d{1,2}[/-]\d{4}|\d{4}-\d{2}-\d{2})\s*$/i);
    if(m){for(const [k,raw] of [['water_period_start',m[1]],['water_period_end',m[2]]]){const f=index.get(normal(k));if(f)out.push({f,raw,x:row.cells[0]?.x||0});}}
  }
  return out;
}
// Preserve bounded original cells for an explicitly consented, record-scoped AI retry.
// Colon-separated source text is split into exact printed fragments so a numeric
// value can be validated as a complete evidence cell by ai-import.
function aiRow(row,role){
  const cells=row.cells.flatMap(c=>{
    const t=String(c.text).trim(),m=t.match(/^([^:]{1,120}):\s*(.+)$/);
    return m?[m[1].trim(),m[2].trim()]:[t];
  });
  if(!Number.isInteger(row.line)||row.line<1||!cells.length||cells.length>40||cells.some(c=>c.length>2000))return null;
  return {id:row.line,role,cells};
}
function evidenceRows(record,rows,headerRow,wholeSection){
  const targets=new Set(record.source_evidence.lines.map(l=>l.line));
  const selected=wholeSection?rows:rows.filter(r=>targets.has(r.line));
  const result=[];
  if(headerRow){const h=aiRow(headerRow,'context');if(h)result.push(h);}
  // Prioritize mapped target rows over other rows, never truncate a cell.
  const ordered=[...selected.filter(r=>targets.has(r.line)),...selected.filter(r=>!targets.has(r.line))];
  for(const row of ordered){
    if(result.length>=20||result.some(r=>r.id===row.line))continue;
    const a=aiRow(row,'target');if(!a)continue;
    const next=[...result,a];if(new TextEncoder().encode(JSON.stringify(next)).length<=10000)result.push(a);
  }
  return result.sort((a,b)=>a.id-b.id);
}
export function sourceSection(module,type,record){
  const allowed=(module.sections||[]).filter(s=>typeof s==='string'&&/^[a-z_]{1,40}$/.test(s));
  if(type==='finance_utilities'&&allowed.includes('water')&&allowed.includes('electricity')){
    const keys=Object.keys(record.source_values||{});
    return keys.some(k=>k.startsWith('electricity_'))?'electricity':'water';
  }
  return allowed[0]||null;
}
function calendarValue(raw,monthOnly=false){
  const text=String(raw??'').trim(),months=['jan','feb','mar','apr','may','jun','jul','aug','sep','oct','nov','dec'];
  const validMonth=s=>/^(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:tember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)$/i.test(s);
  let d=parseDate(text);
  if(!d){let m=text.match(/^(\d{1,2})(?:st|nd|rd|th)?[ \-/]+([A-Za-z]+)[ \-/]+(\d{4})$/i);if(m&&validMonth(m[2]))d=parseDate(`${m[3]}-${months.indexOf(m[2].slice(0,3).toLowerCase())+1}-${m[1]}`);}
  if(!d&&monthOnly){let m=text.match(/^([A-Za-z]+)[ \-/]+(\d{4})$/i);if(m&&validMonth(m[1]))d=parseDate(`${m[2]}-${months.indexOf(m[1].slice(0,3).toLowerCase())+1}-1`);else if(/^\d{4}-\d{2}$/.test(text))d=parseDate(text+'-01');}
  return d?(monthOnly?d.slice(0,7)+'-01':d):null;
}
const EVENT_FIELDS={sub_sale_candidate:'sale_month',unit_movement_candidate:'movement_date',sinking_fund_transfer_candidate:'transfer_date',expenditure_candidate:'approval_date',complaint_candidate:'incident_date',lift_incident_candidate:'incident_date'};
function setEventMonth(rec){const event=EVENT_FIELDS[rec.record_type],d=rec.proposed_values[event];if(typeof d==='string'&&/^\d{4}-\d{2}-\d{2}$/.test(d))rec.target_report_month=d.slice(0,7)+'-01';}
function newCandidate(type,page,line,method) {
  return {record_type:type,source_record_key:`${type}:p${page}:r${line}`,target_scope:'report',source_values:{},proposed_values:{},field_provenance:{},source_evidence:{page,lines:[],parser:'registry-layout-v2',method},field_issues:{}};
}
function assign(record,f,raw,page,row,method,x,confidence){
  const k=f.name;const value=String(raw??'').trim();if(!value)return;
  if(own(record.source_values,k)){
    if(record.source_values[k]!==value){delete record.proposed_values[k];record.field_issues[k]={message:'Conflicting source values; review manually.'};record.source_evidence.lines.push({page,line:row.line,text:row.text.slice(0,1200),conflict:k});}
    return;
  }
  record.source_values[k]=value.slice(0,2000);
  record.field_provenance[k]={page,line:row.line,method:Number.isFinite(confidence)?'ocr':method==='mixed'?'programmed':method,x:Math.round(x),raw:value.slice(0,2000)};
  const normalized=f.type==='date'?calendarValue(value,k==='sale_month'):null;
  const parsed=parseValue(f,normalized??value);
  if(Number.isFinite(confidence))record.field_provenance[k].ocr_confidence=confidence;
  if(Number.isFinite(confidence)&&confidence<70)record.field_issues[k]={message:'Low OCR confidence; enter or confirm the value manually.'};
  else if(own(parsed,'value'))record.proposed_values[k]=parsed.value;else record.field_issues[k]={message:parsed.issue};
  if(!record.source_evidence.lines.some(v=>v.page===page&&v.line===row.line))record.source_evidence.lines.push({page,line:row.line,text:row.text.slice(0,1200)});
}
function finish(rec,fields){
  if(!Object.keys(rec.source_values).length)return null;
  for(const f of fields)if(f.requiredOnCreate===true&&!own(rec.proposed_values,f.name)&&!own(rec.field_issues,f.name))rec.field_issues[f.name]={message:'Required on create; not extracted.'};
  if(rec.proposed_values.water_period_start&&rec.proposed_values.water_period_end&&rec.proposed_values.water_period_start>rec.proposed_values.water_period_end){delete rec.proposed_values.water_period_start;delete rec.proposed_values.water_period_end;rec.field_issues.water_period_start={message:'Start is after end; confirm both dates.'};rec.field_issues.water_period_end={message:'Start is after end; confirm both dates.'};}
  setEventMonth(rec);
  return rec;
}
// Standalone water bills: provider-neutral extraction of PRINTED numeric values.
// Do not require addresses, issuer names, exact headings or complete tier maths.
// Never infer consumption or current charges from arbitrary large numbers,
// previous payments, deposits, meter identifiers, or an outstanding balance.
function flexibleWaterBill(page,rows,module,forcedType){
  if(!module||(forcedType&&forcedType!=='water_bill'))return null;
  const tokens=(page.items?.length?page.items:rows.flatMap(r=>r.cells.map(c=>({...c,y:r.y,w:c.end-c.x,h:8}))))
    .filter(t=>String(t.text??'').trim()&&[t.x,t.y,t.w].every(Number.isFinite)&&t.w>=0)
    .map(t=>({...t,text:String(t.text).trim(),cx:t.x+t.w/2}));
  const waterLabel=s=>normal(String(s).replace(/m\s*\^\s*3/gi,'m3'));
  const lineText=r=>waterLabel(r.cells.map(c=>c.text).join(' '));
  const texts=rows.map(lineText), documentText=texts.join(' ');
  // Water context is semantic, not a specific supplier or account address.
  const billCue=/\b(?:b[i1l]l (?:bekalan )?a[i1l]r|water (?:supply )?bill|water invoice|water statement|water charges|penggunaan air|water consumption|water usage|bekalan air)\b/.test(documentText) || (/\b(?:jabatan air|syarikat air|water supply|water services)\b/.test(documentText) && /\b(?:caj semasa|current charges|kadar|tariff|bacaan meter|meter reading)\b/.test(documentText));
  if(forcedType!=='water_bill'&&!billCue)return null;
  // A property report's monthly utility table is not a standalone bill.
  if(forcedType!=='water_bill'&&/\b(?:monthly report|laporan bulanan)\b/.test(documentText)&&!texts.some(t=>/^(?:bil (?:bekalan )?air|water (?:supply )?bill|water invoice)$/.test(t)))return null;
  const {fields,index}=fieldIndex('water_bill',module);
  const qf=fields.find(f=>f.name==='water_m3'),af=fields.find(f=>f.name==='water_bill_rm');
  if(!qf||!af)return null;
  const quantity=/^(?:RM\s*)?(?:\d+|\d{1,3}(?:,\d{3})+)(?:\.\d{1,3})?\s*(?:m[³3]|m\^3|m\s+3)?$/i;
  const money=/^(?:RM\s*)?(?:\d+|\d{1,3}(?:,\d{3})+)(?:\.\d{1,2})?\s*(?:RM)?$/i;
  const valueOf=(f,raw)=>{const s=String(raw).trim().replace(/m\^3|m\s+3/gi,'m3');if(!(f===af?money:quantity).test(s))return null;if(f===qf&&/RM/i.test(s))return null;const p=parseValue(f,s);return own(p,'value')&&p.value>=0&&p.value<1e9?p.value:null;};
  const tableMoney=t=>valueOf(af,t.text)!==null&&(/\.\d{1,2}(?:\s*RM)?$/i.test(t.text)||/RM/i.test(t.text));
  const band=(y,tol=13)=>tokens.filter(t=>Math.abs(t.y-y)<=tol).sort((a,b)=>a.x-b.x);
  const sourceRow=(r,ts)=>({...r,text:ts.map(t=>t.text).join(' | '),cells:ts.map(t=>({x:t.x,end:t.x+t.w,text:t.text,confidence:t.confidence}))});
  const found=new Map();
  function add(f,t,r,issue){const value=valueOf(f,t.text);if(value===null)return;const list=found.get(f.name)||[];list.push({f,t,r,value,issue});found.set(f.name,list);}
  const qLabels=/^(?:(?:total |actual |current )?(?:water consumption|water usage|consumption|usage)(?: (?:m3|cubic metres|cubic meters))?|(?:jumlah )?(?:penggunaan air|penggunaan semasa|penggunaan air semasa|penggunaan|isipadu air|kuantiti air)(?: m3)?|(?:total|jumlah) m3)$/;
  const aLabels=/^(?:total (?:water )?(?:bill|charges)(?: rm)?|(?:current|this month)(?: water)? (?:charges|bill|bill amount)(?: rm)?|water (?:bill amount|charges|bill total)(?: rm)?|jumlah (?:bil semasa|caj semasa|caj air|bil air|bil)(?: rm)?|(?:caj semasa|amaun caj semasa|amaun bil semasa|bil semasa|caj air semasa|caj penggunaan)(?: rm)?)$/;
  const bad=/\b(?:previous|last payment|payment received|bayaran terkini|bayaran terakhir|bayaran lepas|deposit|tunggakan|arrears|outstanding|amount due|amount payable|total payable|baki|perlu dibayar|meter reading|bacaan meter|no akaun|account number|account no|invoice number)\b/;
  // Label followed by a single numeric value, including labels split across
  // OCR words. Currency/unit glyphs may be attached to either label or value.
  for(const r of rows){
    const s=r.cells.map(c=>c.text).join(' ').trim();
    if(bad.test(normal(s)))continue;
    const m=s.match(/^(.*?)(?:\s*[:=]\s*|\s+)((?:RM\s*)?(?:\d+|\d{1,3}(?:,\d{3})+)(?:\.\d{1,3})?\s*(?:RM|m[³3]|m\^3|m\s+3)?)$/i);
    if(!m)continue;
    const label=waterLabel(m[1]),f=qLabels.test(label)?qf:aLabels.test(label)?af:null;
    if(!f)continue;
    const near=band(r.y,7),last=[...near].reverse().find(t=>valueOf(f,t.text)!==null&&valueOf(f,t.text)===valueOf(f,m[2]));
    const confidences=r.cells.map(c=>c.confidence).filter(Number.isFinite);
    const confidence=last?.confidence??(confidences.length?Math.min(...confidences):undefined);
    add(f,{text:m[2].trim(),x:last?.x??r.cells.at(-1)?.x??0,confidence},r,null);
  }
  for(let i=0;i+1<rows.length;i++){
    const r=rows[i],next=rows[i+1],label=lineText(r),f=qLabels.test(label)?qf:aLabels.test(label)?af:null;
    if(!f||next.y-r.y>35||next.cells.length!==1||bad.test(label))continue;
    const c=next.cells[0];if(valueOf(f,c.text)===null)continue;
    if(i+2<rows.length&&rows[i+2].y-next.y<35&&rows[i+2].cells.some(v=>valueOf(f,v.text)!==null))continue;
    add(f,{text:c.text,x:c.x,confidence:c.confidence},sourceRow(r,[{text:r.text,x:r.cells[0]?.x??0,w:0},{text:c.text,x:c.x,w:c.end-c.x,confidence:c.confidence}]),null);
  }
  // Locate current-charge tables with flexible headings. A missing m3 header
  // or misread rate must not discard a readable printed total. Require a
  // total label plus matching numeric columns in nearby data rows; no fixed
  // number of tiers, no specific supplier, and no absolute page coordinates.
  const currentHeader=t=>/\b(?:caj semasa|caj penggunaan|current charges|current water charges|water charges|consumption charges|usage charges|tariff charges|water tariff|kadar air)\b/.test(t);
  const totalLabel=t=>/^(?:jumlah|total|subtotal|sub total|jumlah caj semasa|total current charges|total water charges)(?:\s|$)/.test(normal(t));
  const tierLabel=t=>/^(?:\d+\s*[-\u2013\u2014]\s*\d+|>\s*\d+|(?:first|next|above|over|up to)\s+\d+)(?:\s*m[³3])?$/i.test(t.trim());
  const boundary=t=>/^(?:keterangan caj pelbagai|caj pelbagai|other charges|miscellaneous charges|bayaran terkini|previous payment|amount due|total payable|jumlah perlu dibayar|baki|tunggakan|billing period|tempoh bil)\b/.test(t);
  // Build candidate windows from a readable charge header OR from the
  // tariff rows themselves if OCR missed the printed header. The latter
  // still requires water context and a labelled printed total. It never
  // searches the document for the largest number or a particular address.
  const windows=[];
  for(let hi=0;hi<rows.length;hi++){
    const headerBand=normal(band(rows[hi].y,10).map(t=>t.text).join(' '));
    const columnHeader=/\b(?:kadar|rate|tariff)\b/.test(headerBand)&&/\b(?:amaun|amount|charges|caj)\b/.test(headerBand);
    if((!currentHeader(texts[hi])&&!columnHeader)||bad.test(texts[hi]))continue;
    const h=rows[hi],stop=rows.slice(hi+1).findIndex(r=>boundary(lineText(r)));
    const end=stop<0?rows.length:hi+1+stop;
    const totalRows=rows.slice(hi+1,end).filter(r=>r.y-h.y<=350&&totalLabel(r.cells[0]?.text||''));
    if(totalRows.length===1)windows.push({h,total:totalRows[0],header:true});
  }
  for(let i=0;i<rows.length;i++){
    const total=rows[i];if(!totalLabel(total.cells[0]?.text||'')||bad.test(texts[i]))continue;
    // Do not reuse a total that has already been associated with a charge
    // header, nor cross a payment/balance/miscellaneous-charge boundary.
    if(windows.some(w=>w.total===total))continue;
    const preceding=[];
    for(let j=i-1;j>=0&&total.y-rows[j].y<=220;j--){
      if(boundary(texts[j])||totalLabel(rows[j].cells[0]?.text||''))break;
      if(tierLabel(rows[j].cells[0]?.text||''))preceding.unshift(rows[j]);
    }
    if(preceding.length<2)continue;
    const first=preceding[0];
    windows.push({h:{y:first.y-15},total,header:false});
  }
  for(const {h,total,header} of windows){
    const left=total.cells[0];
    const totalTokens=band(total.y,14).filter(t=>t.cx>left.end+10&&t.y>h.y+9);
    const nums=totalTokens.filter(t=>valueOf(qf,t.text)!==null||valueOf(af,t.text)!==null);
    if(!nums.length)continue;
    // Tier labels give stable row anchors even when the photograph is skewed.
    // If labels aren't numeric ranges, accept ordinary rows with numeric data.
    const tiers=rows.filter(r=>r.y>h.y+12&&r.y<total.y-14&&tierLabel(r.cells[0]?.text||''));
    const anchors=tiers.length?tiers:header?rows.filter(r=>r.y>h.y+12&&r.y<total.y-14&&r.cells.length>=3&&!bad.test(lineText(r))):[];
    if(anchors.length<2||anchors.length>60)continue;
    const sample=anchors.map(r=>band(r.y,13).filter(t=>t.cx>left.end+10&&anchors.every(o=>o===r||Math.abs(t.y-r.y)<Math.abs(t.y-o.y))));
    const aligned=(t,f)=>sample.map(a=>a.filter(v=>Math.abs(v.cx-t.cx)<=Math.max(22,t.w/2,v.w/2)&&(f===af?tableMoney(v):valueOf(f,v.text)!==null))).map(a=>a.length===1?a[0]:null);
    // Printed total quantity is the left numeric total, printed charges the
    // right monetary total. Each must align with at least two data cells.
    let qt=nums.length>=2?nums[0]:null,at=nums.length>=2?nums.at(-1):null;
    if(nums.length===1){const t=nums[0],q=aligned(t,qf).filter(Boolean).length,a=aligned(t,af).filter(Boolean).length;
      // A lone decimal amount in the rightmost data column may be recovered;
      // a lone non-currency quantity requires evidence of a separate column.
      const otherRight=sample.filter(s=>s.some(v=>v.cx>t.cx+30&&tableMoney(v))).length;
      const otherLeft=sample.filter(s=>s.some(v=>v.cx<t.cx-30&&valueOf(qf,v.text)!==null)).length;
      if(a>=2&&otherLeft>=2&&otherRight===0)at=t;
      else if(q>=2&&otherRight>=2&&otherLeft===0)qt=t;
    }
    if(nums.length>2)continue; // ambiguous extra totals; use explicit labels instead
    if(qt&&at&&qt.cx>=at.cx)continue;
    const rateAnchors=(header?band(h.y,12):[]).filter(t=>/^(?:kadar|rate|tariff)(?: rm)?$/.test(normal(t.text)));
    const isRate=t=>rateAnchors.some(r=>Math.abs(r.cx-t.cx)<Math.max(30,r.w/2,t.w/2));
    if(qt&&isRate(qt))qt=null;
    if(at&&isRate(at))at=null;
    if(qt){const v=aligned(qt,qf),usable=v.filter(Boolean);if(usable.length>=2){const sum=usable.reduce((n,t)=>n+valueOf(qf,t.text),0),ok=usable.length===anchors.length&&Math.abs(sum-valueOf(qf,qt.text))<1e-7;add(qf,qt,sourceRow(total,[...band(total.y,14)]),ok?null:'Printed consumption total needs verification.');}}
    if(at&&tableMoney(at)){
      const v=aligned(at,af),usable=v.filter(Boolean);
      // OCR may lose decimal points in all but one tariff row. The labelled
      // printed total is still usable as a review candidate when the same
      // current-charge window has a quantity total and an aligned charge.
      // Never derive a charge from corrupt tier arithmetic or a payment.
      const partialSupport=header&&qt&&anchors.length>=2&&usable.length>=1&&aligned(qt,qf).filter(Boolean).length>=2;
      if(usable.length>=2||partialSupport){const sum=usable.reduce((n,t)=>n+Math.round(valueOf(af,t.text)*100),0),ok=usable.length===anchors.length&&sum===Math.round(valueOf(af,at.text)*100);add(af,at,sourceRow(total,[...band(total.y,14)]),ok?null:'Printed current-charge total needs verification.');}
    }
  }
  if(!found.size)return null;
  const first=[...found.values()].flat().sort((a,b)=>a.r.line-b.r.line)[0];
  const record=newCandidate('water_bill',page.page,first.r.line,page.method);
  record.source_evidence.parser='water-numeric-v3';
  for(const [name,options] of found){
    // Conflicting printed totals are not resolved by guessing the larger one.
    const unique=new Set(options.map(o=>o.value));
    const best=options.slice().sort((a,b)=>(b.t.confidence??100)-(a.t.confidence??100))[0];
    assign(record,best.f,best.t.text,page.page,best.r,page.method,best.t.x,best.t.confidence);
    // The numeric parser also accepts alternative m^3 notation. Preserve the
    // printed source, but store its typed value when the OCR confidence permits.
    if(!Number.isFinite(best.t.confidence)||best.t.confidence>=70){record.proposed_values[name]=best.value;delete record.field_issues[name];}
    if(unique.size>1){delete record.proposed_values[name];record.field_issues[name]={message:'Multiple conflicting printed values. Verify the correct figure.'};}
    else if(options.every(o=>o.issue)&&!record.field_issues[name])record.field_issues[name]={message:best.issue};
  }
  // Preserve explicitly labelled period dates if present, never infer from a
  // previous payment, due date, or invoice date. Both may be left blank.
  for(const r of rows){if(!/^(?:billing period|tempoh bil(?: air)?|period start|billing period start|period end|billing period end|tarikh mula(?: bil)?|tarikh akhir(?: bil)?)\b/.test(lineText(r)))continue;
    for(const {f,raw,x} of keyValues(r,index,'water_bill'))if(['water_period_start','water_period_end'].includes(f.name))assign(record,f,raw,page.page,r,page.method,x,r.cells.map(c=>c.confidence).filter(Number.isFinite).reduce((a,b)=>Math.min(a,b),100));}
  record.source_evidence.ai_rows=[];
  const finished=finish(record,fields);if(!finished)return null;
  const section={section_key:`p${page.page}-water_bill-water_bill-1`,section_name:module.label,page_numbers:[page.page],layout_signature:'water-numeric-v3',processing_method:['ocr','mixed'].includes(page.method)?page.method:'programmed',diagnostics:{},records:[finished]};
  return {section,warning:Object.keys(finished.field_issues).length?'Water bill figures recovered; verify the highlighted fields.':null};
}

function mapLegacyPages(pages,registry,forcedType=null){
  const modules=registryModules(registry);if(forcedType&&!own(modules,forcedType))throw new Error('Unknown document type.');
  const sections=[],diagnostics=[];let total=0;
  for(const page of pages){
    const rows=page.rows||groupRows(page.items||[]);
    const water=page.skipTariff?null:flexibleWaterBill(page,rows,modules.water_bill,forcedType);
    if(water){
      if(water.section){sections.push(water.section);total++;if(total>1000||sections.length>100)throw new Error('Import candidate or section limit exceeded. Split the document.');}
      diagnostics.push({page:page.page,method:page.method,line_count:rows.length,candidate_count:water.section?1:0,warning:water.warning,...(page.warning?{scan_warning:page.warning}:{})});
      continue;
    }
    let type=forcedType,header=null,headerRow=null,kv=null,section=null,seenTypes=new Map(),sectionRows=[],tableSeen=false;
    const ensure=()=>{
      if(section)return section;
      const serial=(seenTypes.get(type)||0)+1;seenTypes.set(type,serial);
      section={section_key:`${type}:p${page.page}:s${serial}`,section_name:modules[type].label,page_numbers:[page.page],layout_signature:'registry-layout-v2',processing_method:['ocr','mixed'].includes(page.method)?page.method:'programmed',diagnostics:{},records:[],serial};return section;
    };
    const add=record=>{const f=finish(record,fieldIndex(type,modules[type]).fields);if(!f)return;ensure().records.push(f);if(++total>1000)throw new Error('More than 1000 candidate records. Split the document.');};
    const flush=()=>{
      if(kv&&type){add(kv);kv=null;}
      if(section?.records.length){
        const groups=new Map();
        for(const r of section.records){
          if(!r.source_evidence.ai_rows)r.source_evidence.ai_rows=evidenceRows(r,sectionRows,null,!tableSeen&&section.records.length===1);
          const key=sourceSection(modules[type],type,r);
          if(!groups.has(key))groups.set(key,[]);groups.get(key).push(r);
        }
        for(const [key,records] of groups){
          const {serial,...rest}=section;
          sections.push({...rest,section_key:key?`p${page.page}-${key}-${type}-${serial}`:rest.section_key,records});
          if(sections.length>100)throw new Error('More than 100 sections. Split the document.');
        }
      }
      section=null;header=null;headerRow=null;sectionRows=[];tableSeen=false;
    };
    for(const row of rows){
      if(!forcedType){const h=heading(row,modules);if(h){flush();type=h;continue;}}
      if(!type&&!forcedType&&row.cells.every(c=>!Number.isFinite(c.confidence)||c.confidence>=70)){
        const matches=Object.entries(modules).map(([k,m])=>({k,h:headers(row,fieldIndex(k,m).index)})).filter(x=>x.h&&x.h.filter(c=>c.field).some(c=>c.field.type!=='text')).map(x=>({...x,score:x.h.filter(c=>c.field).length})).sort((a,b)=>b.score-a.score);
        if(matches.length&&matches[0].score>(matches[1]?.score??0))type=matches[0].k;
      }
      if(!type)continue;
      const {index}=fieldIndex(type,modules[type]);
      // Ignore footer/total rows rather than interpreting them as new transactions.
      if(/^(?:grand total|subtotal|sub total|total|page \d+)(?:\s*\||\s*$)/i.test(row.text)){if(kv){add(kv);kv=null;}header=null;headerRow=null;continue;}
      sectionRows.push(row);
      const h=headers(row,index);if(h){if(kv){add(kv);kv=null;}if(row.cells.some(c=>Number.isFinite(c.confidence)&&c.confidence<70)){header=null;headerRow=null;continue;}header=h;headerRow=row;tableSeen=true;continue;}
      const pairs=keyValues(row,index,type);
      if(pairs.length){
        // One single-record key/value group per explicit section. A repeated label
        // must be reviewed instead of arbitrarily splitting or overwriting.
        if(!kv)kv=newCandidate(type,page.page,row.line,page.method);
        for(const {f,raw,x} of pairs){const confidences=row.cells.map(c=>c.confidence).filter(Number.isFinite);assign(kv,f,raw,page.page,row,page.method,x,confidences.length?Math.min(...confidences):undefined);}
        continue;
      }
      if(!header||row.cells.length<2)continue;
      const record=newCandidate(type,page.page,row.line,page.method);
      // Assign columns using left-edge header anchors; if a cell spans another
      // header's start or two cells compete for a field, leave it for review.
      for(const c of row.cells){
        const col=header.findIndex((h,i)=>c.x>=h.x-12&&(i===header.length-1||c.x<header[i+1].x-12));
        if(col<0)continue;const h=header[col];if(!h.field)continue;
        if(col<header.length-1&&c.end>header[col+1].x+12){record.field_issues[h.field.name]={message:'Cell spans multiple columns; review source.'};continue;}
        assign(record,h.field,c.text,page.page,row,page.method,c.x,c.confidence);
      }
      if(Object.keys(record.source_values).length>=2){record.source_evidence.ai_rows=evidenceRows(record,[row],headerRow,false);add(record);}
    }
    flush();
    const count=sections.filter(s=>s.page_numbers[0]===page.page).reduce((n,s)=>n+s.records.length,0);
    diagnostics.push({page:page.page,method:page.method,line_count:rows.length,candidate_count:count,warning:count===0?'No unambiguous records mapped. Select a document type or use a clearer source.':null,...(page.warning?{scan_warning:page.warning}:{})});
  }
  return {sections,diagnostics,record_count:total};
}


// Table-aware report extraction with legacy fallback for standalone bills,
// OCR pages and unrecognized non-report layouts.
const reportTables = (() => {
// Local raster-grid reconstruction for born-digital PDFs. No network or OCR.
// Detect visible ruled table boundaries; preserve merged cells and source coordinates.
function detectTables(pixels,w,h,channels=4){
  if(!Number.isInteger(w)||!Number.isInteger(h)||w<100||h<100||w*h>12000000||![1,3,4].includes(channels)||pixels.length!==w*h*channels)return [];
  const tol=4, dark=(x,y)=>{const i=(y*w+x)*channels;return channels===1?pixels[i]<195:Math.max(pixels[i],pixels[i+1],pixels[i+2])<195;};
  function segments(horizontal){
    const cross=horizontal?h:w, along=horizontal?w:h, min=horizontal?Math.max(42,Math.round(w*.05)):Math.max(26,Math.round(h*.013));
    const bands=[];
    for(let c=0;c<cross;c++){
      let start=-1,end=-1;
      const add=()=>{if(end-start+1<min)return;let merged=null;for(let j=bands.length-1;j>=0;j--){const b=bands[j];if(c-b.last>2)break;if(Math.min(end,b.b)-Math.max(start,b.a)>=.8*Math.min(end-start,b.b-b.a)){merged=b;break;}}if(merged){merged.last=c;merged.a=Math.min(merged.a,start);merged.b=Math.max(merged.b,end);}else bands.push({first:c,last:c,a:start,b:end});};
      for(let p=0;p<along;p++){
        if(horizontal?dark(p,c):dark(c,p)){if(start<0)start=p;else if(p-end>3){add();start=p;}end=p;}
        else if(start>=0&&p-end>3){add();start=-1;end=-1;}
      }if(start>=0)add();
    }
    return bands.filter(b=>b.last-b.first<Math.max(8,cross*.012)).map(b=>({p:(b.first+b.last)/2,a:b.a,b:b.b}));
  }
  let H=segments(true),V=segments(false);
  if(H.length+V.length>2400)throw Error('Too many overlapping line segments for safe grid reconstruction.');
  const intersects=(a,b)=>b.p>=a.a-tol&&b.p<=a.b+tol&&a.p>=b.a-tol&&a.p<=b.b+tol;
  // Remove isolated artwork, text strokes, and grid lines without two crossing edges.
  for(let pass=0;pass<2;pass++){H=H.filter(a=>V.filter(b=>intersects(a,b)).length>=2);V=V.filter(b=>H.filter(a=>intersects(a,b)).length>=2);}
  if(H.length+V.length>1800)return [];
  const parent=Array.from({length:H.length+V.length},(_,i)=>i);function root(i){while(parent[i]!==i){parent[i]=parent[parent[i]];i=parent[i];}return i;}
  for(let i=0;i<H.length;i++)for(let j=0;j<V.length;j++)if(intersects(H[i],V[j]))parent[root(i)]=root(H.length+j);
  const groups=new Map();for(let i=0;i<parent.length;i++){const k=root(i),g=groups.get(k)||{H:[],V:[]};(i<H.length?g.H:g.V).push(i<H.length?H[i]:V[i-H.length]);groups.set(k,g);}
  const positions=ls=>{const a=[];for(const v of ls.map(l=>l.p).sort((a,b)=>a-b)){if(a.length&&v-a.at(-1)<=tol)a[a.length-1]=(a.at(-1)+v)/2;else a.push(v);}return a;};
  const out=[];
  for(const g of groups.values()){
    const xs=positions(g.V),ys=positions(g.H);if(xs.length<2||ys.length<3||xs.length>50||ys.length>150)continue;
    const [left,right,top,bottom]=[xs[0],xs.at(-1),ys[0],ys.at(-1)];if(right-left<w*.17||bottom-top<h*.025||top>h*.91)continue;
    const hasH=(y,a,b)=>g.H.some(l=>Math.abs(l.p-y)<=tol&&l.a<=a+tol&&l.b>=b-tol);
    const hasV=(x,a,b)=>g.V.some(l=>Math.abs(l.p-x)<=tol&&l.a<=a+tol&&l.b>=b-tol);
    const rows=[];
    for(let r=0;r<ys.length-1;r++){
      const y0=ys[r],y1=ys[r+1];if(y1-y0<5)continue;
      const cols=xs.filter(x=>hasV(x,y0,y1));if(cols.length<2)continue;
      const cells=[];for(let c=0;c<cols.length-1;c++){
        const x0=cols[c],x1=cols[c+1];if(x1-x0<6)continue;
        let start=r,end=r+1;
        while(start>0&&!hasH(ys[start],x0,x1)&&hasV(x0,ys[start-1],ys[start])&&hasV(x1,ys[start-1],ys[start]))start--;
        while(end<ys.length-1&&!hasH(ys[end],x0,x1)&&hasV(x0,ys[end],ys[end+1])&&hasV(x1,ys[end],ys[end+1]))end++;
        cells.push({x0:x0/w*1000,x1:x1/w*1000,y0:ys[start]/h*1000,y1:ys[end]/h*1000,continued:start<r});
      }rows.push({y:y0/h*1000,bottom:y1/h*1000,cells});
    }
    if(rows.length>=2)out.push({x0:left/w*1000,x1:right/w*1000,y0:top/h*1000,y1:bottom/h*1000,rows});
  }
  return out.sort((a,b)=>a.y0-b.y0||a.x0-b.x0);
}
function attachTableText(tables,items,groupRows){
  // Index text by vertical band so long dense tables do not rescan all words
  // for every cell. Each word belongs to exactly one band.
  const bands=new Map();for(const item of items){if(!Number.isFinite(item.y))continue;const key=Math.floor(item.y/20);const b=bands.get(key)||[];b.push(item);bands.set(key,b);}
  return tables.map(t=>({...t,rows:t.rows.map(r=>({...r,cells:r.cells.map(c=>{
    // Refuse cross-column text rather than guessing where it belongs.
    const candidates=[];for(let k=Math.floor(c.y0/20);k<=Math.floor(c.y1/20);k++)for(const i of bands.get(k)||[])candidates.push(i);
    const tokens=candidates.filter(i=>{const x=i.x+i.w/2,y=i.y;return x>=c.x0&&x<c.x1&&y>=c.y0&&y<c.y1&&i.x>=c.x0-3&&i.x+i.w<=c.x1+3;});
    const text=groupRows(tokens).map(line=>line.cells.map(v=>v.text).join(' ')).join(' ').replace(/\s+/g,' ').trim();
    const confidences=tokens.map(v=>v.confidence).filter(Number.isFinite);
    return {...c,text,has_ocr:confidences.length>0,...(confidences.length?{confidence:Math.min(...confidences)}:{})};
  })}))}));
}

// Semantic adapters use heading/column signatures, not property names, page
// numbers or hard-coded report values. Missing information remains unresolved.
const norm=s=>String(s??'').normalize('NFKC').toLowerCase().replace(/m\s*[3³]/g,'m3').replace(/[^a-z0-9]+/g,' ').trim();
const own=(o,k)=>Object.prototype.hasOwnProperty.call(o,k);
const mons=['jan','feb','mar','apr','may','jun','jul','aug','sep','oct','nov','dec'];
const num=s=>{s=String(s??'').trim().replace(/^RM\s*/i,'').replace(/\s*%$/,'');return /^(?:\d+|\d{1,3}(?:,\d{3})+)(?:\.\d+)?$/.test(s)?Number(s.replaceAll(',','')):null;};
function validDate(y,m,d){y=Number(y);m=Number(m);d=Number(d);if(y<100)y+=2000;const dt=new Date(Date.UTC(y,m-1,d));return y>=1900&&y<=2200&&dt.getUTCFullYear()===y&&dt.getUTCMonth()===m-1&&dt.getUTCDate()===d?dt.toISOString().slice(0,10):null;}
function date(s){s=String(s??'').trim();let m=s.match(/^(\d{1,2})[/-](\d{1,2})[/-](\d{2}|\d{4})$/);if(m)return validDate(m[3],m[2],m[1]);m=s.match(/^(\d{1,2})(?:\s*(?:st|nd|rd|th))?\s+([A-Za-z]+)\s+(\d{2}|\d{4})$/i);if(m&&mons.includes(m[2].slice(0,3).toLowerCase()))return validDate(m[3],mons.indexOf(m[2].slice(0,3).toLowerCase())+1,m[1]);return null;}
function month(s){const m=String(s??'').trim().match(/^(Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:tember)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)[- /](\d{2}|\d{4})$/i);if(!m||!mons.includes(m[1].slice(0,3).toLowerCase()))return null;return validDate(m[2],mons.indexOf(m[1].slice(0,3).toLowerCase())+1,1);}
const monthOf=d=>d?d.slice(0,7)+'-01':null;
const nr=s=>/^\d+\.?\s*(?:\([a-z]\))?$/i.test(String(s??'').trim());
const blank=s=>!String(s??'').trim()||/^(?:n\/?a|tba|[-–—]+)$/i.test(String(s).trim());
const textOf=r=>r.cells.map(c=>c.text);
const signature=r=>textOf(r).map(norm);
const match=(h,re)=>h.some(x=>re.test(x));
const sum=a=>a.reduce((n,v)=>n+v,0);
const close=(a,b)=>Math.abs(a-b)<.005;
const status=(raw,aliases={})=>aliases[norm(raw)]??String(raw??'').trim();
const quantity=s=>{const m=String(s??'').match(/^(\d+)\s*(?:units?|nos?|sets?)(?:\s|$)/i);return m?Number(m[1]):null;};
const trim=s=>String(s??'').trim();
function identify(rows){
 // Exact ordered signatures are intentional: a re-ordered column must be
 // recognized by a dedicated adapter, not silently mapped by position.
 for(let i=0;i<Math.min(4,rows.length);i++){
  const h=signature(rows[i]),order=(...patterns)=>h.length===patterns.length&&patterns.every((r,j)=>r.test(h[j]));
  const no=/^no$/,month=/^month$/,amount=/^amount(?: rm)?$/,dt=/^date$/;
  if(order(month,/^service charge/,/^sinking fund/,/^other/,/^total billing/))return {kind:'billing',i};
  if(order(month,/^service charge/,/^sinking fund/,/^other/,/^open credit/,/^total collection/,/^of total collection$/))return {kind:'collection',i};
  if(order(no,month,/^total kwh$/,/^total kwh per day$/,/^billing period days$/,/^total usage/,/^total bill/))return {kind:'electricity',i};
  if(order(no,month,/^total m3$/,/^total m3 per day$/,/^billing period days$/,/^total bill/,/^duration$/))return {kind:'water',i};
  if(order(no,/^date of transfer$/,amount))return {kind:'transfers',i};
  if(order(no,/^fd cert/,/^placement date$/,/^rate/,/^maturity date$/,amount))return {kind:'fixed_deposits',i};
  if(order(dt,/^ar (?:no|number)$/,/^company name$/,/^details$/,amount,/^(?:work )?status$/))return {kind:'expenditure',i};
  if(order(no,/^name$/,/^designation$/))return {kind:'committee',i};
  if(order(no,/^agm egm$/,/^resolution$/,/^status$/))return {kind:'agm',i};
  if(order(/^from weekly report$/,/^completion by$/,/^challenges?$/,/^action$/))return {kind:'maintenance',i};
  if(order(no,dt,/^unit no name contact$/,/^description location$/,/^action taken$/,/^deadline$/,/^ageing$/))return {kind:'complaints',i};
  if(order(no,dt,/^lift$/,/^turnaround time$/))return {kind:'mantrap',i};
  if(h.length>=4&&h[0]==='date'&&/^mantrap/.test(h.at(-1))&&h.slice(1,-1).every((v,j)=>v==='lift '+(j+1)))return {kind:'lift',i};
  if(order(/^$/,/^vacant$/,/^owners?$/,/^tenants?$/,/^commercial$/,/^occupancy rate$/))return {kind:'occupancy',i};
  if(order(no,/^unit$/,/^moving in out$/,dt,/^remarks?$/))return {kind:'movements',i};
  if(order(no,/^unit$/,/^sub sales$/,dt,/^remarks?$/))return {kind:'subsales',i};
  if(order(no,/^unit no$/,/^type of renovation$/,/^duration of renovation$/,/^type of deposit amount$/,/^renovation status$/,/^refund status$/))return {kind:'renovation',i};
  if(order(no,/^services$/,/^schedule$/,/^appointment$/))return {kind:'providers',i};
  if(order(no,/^service rendered$/,/^from$/,/^to$/,/^renewal frequency$/,/^renewal status$/))return {kind:'licences',i};
  if(order(no,/^services$/,/^maintenance period months$/,/^status$/,/^next service date$/,/^justification$/))return {kind:'compliance',i};
  if(order(no,/^policy$/,/^total sum insured/,/^renewal status$/))return {kind:'policies',i};
  if(order(no,/^incident date$/,/^descriptions?$/,/^total cost/,/^remarks$/))return {kind:'claims',i};
  if(order(/^location$/,/^item$/,/^description$/)&&rows.slice(0,i).some(r=>/air condition/.test(norm(textOf(r).join(' ')))))return {kind:'aircon',i};
  if(order(/^location$/,/^item$/,/^brand$/)&&rows.slice(0,i).some(r=>/basement|roof top|level \d|pump room/.test(norm(textOf(r).join(' ')))))return {kind:'pumps',i};
  if(order(no,/^block$/,/^ventilation system$/,/^model/))return {kind:'ventilation',i};
  if(order(/^description$/,/^remarks$/)&&rows.slice(i+1).some(r=>/^fire alarm system$/.test(norm(textOf(r).join(' ')))))return {kind:'fire',i};
 }
 if(rows.some(r=>/^site name$/.test(norm(textOf(r)[0])))&&rows.some(r=>/^total units$/.test(norm(textOf(r)[0]))))return {kind:'site',i:-1};
 if(rows.some(r=>/^underwriter\b/.test(norm(textOf(r).join(' '))))&&rows.some(r=>/^validity period\b/.test(norm(textOf(r).join(' ')))))return {kind:'policy_info',i:-1};
 return null;
}
const TYPES={billing:'finance_billing_collection',collection:'finance_billing_collection',electricity:'finance_utilities',water:'finance_utilities',transfers:'sinking_fund_transfer_candidate',fixed_deposits:'fixed_deposit_candidate',expenditure:'expenditure_candidate',committee:'committee_member_candidate',agm:'agm_resolution_candidate',maintenance:'maintenance_candidate',complaints:'complaint_candidate',mantrap:'lift_incident_candidate',lift:'lift_incident_candidate',occupancy:'occupancy_records',movements:'unit_movement_candidate',subsales:'sub_sale_candidate',renovation:'renovation_candidate',providers:'service_provider_candidate',licences:'licence_candidate',compliance:'compliance_candidate',policies:'insurance_policy_candidate',claims:'insurance_claim_candidate',aircon:'asset_candidate',pumps:'asset_candidate',ventilation:'asset_candidate',fire:'asset_candidate',site:'site_profile_candidate'};
const LABELS={billing:'Billing and collection',collection:'Billing and collection',electricity:'Electricity consumption',water:'Water consumption',transfers:'Sinking fund transfers',fixed_deposits:'Fixed deposits',expenditure:'Approved expenditure',committee:'Committee members',agm:'AGM / EGM resolutions',maintenance:'Maintenance',complaints:'Complaints',mantrap:'Mantrap summary',lift:'Lift incidents',occupancy:'Occupancy',movements:'Unit movements',subsales:'Sub-sales',renovation:'Renovations',providers:'Service providers',licences:'Licences',compliance:'Compliance',policies:'Insurance policies',claims:'Insurance claims',aircon:'Air-conditioning assets',pumps:'Pump equipment',ventilation:'Mechanical ventilation',fire:'Fire protection',site:'Site information',policy_info:'Insurance metadata'};
function sameColumns(a,b){if(!a||a.length!==b.length)return false;return a.every((c,i)=>Math.abs(c.x0-b[i].x0)<7&&Math.abs(c.x1-b[i].x1)<7);}
function continuation(kind,rows){const s=textOf(rows[0]??{cells:[]});return kind==='expenditure'&&s.length===6&&!!date(s[0])&&/\bar\//i.test(s[1])||kind==='maintenance'&&s.length===4&&!!s[0]&&/\b(?:202\d|work completed)\b/i.test(s[1])||kind==='providers'&&s.length===4&&nr(s[0])&&/company\s*:/i.test(s[1])&&/commencement date\s*:/i.test(s[3])||kind==='lift'&&s.length>=3&&!!date(s[0])&&/^(yes|no)$/i.test(s.at(-1))&&s.slice(1,-1).some(v=>/^[√✓✔]$/.test(v));}
function lineId(page,row){const rs=page.lines;let best=rs[0];for(const r of rs)if(Math.abs(r.y-(row.y+row.bottom)/2)<Math.abs((best?.y??0)-(row.y+row.bottom)/2))best=r;return best?.line??1;}
// Use exact raw source strings for provenance and keep unknown field values
// out of proposed_values. Registry remains the authority for fields/enums.
function mapReportTables(pages,registry,{groupRows,registryModules,parseValue,sourceSection},forcedType=null){
 const modules=registryModules(registry),sections=[],coverage=[],issues=[],handledPages=new Set(),bySection=new Map(),fin=new Map(),lift=new Map(),trap=new Map();let last=null,detectedProperty=null,detectedMonth=null,policyInfo=null;
 const sorted=[...pages].sort((a,b)=>a.page-b.page).map(p=>({...p,lines:p.rows||groupRows(p.items||[])}));
 // Detect a unique explicit cover month, not a payment/incident date.
 const first=sorted[0];if(first){const s=first.lines.filter(r=>r.y<780).map(r=>r.cells.map(c=>c.text).join(' ')).join(' '),m=s.match(/\bmonthly report\s+([A-Za-z]+\s+\d{4})\b/i);if(m)detectedMonth=month(m[1]);}
 function cov(kind,p,t){const c={section:LABELS[kind],page:p.page,table:t.index,source_rows:0,candidates:0,issues:0,status:'detected'};coverage.push(c);return c;}
 function issue(c,message){c.issues++;issues.push({page:c.page,section:c.section,message});}
 function sectionFor(kind,p,t){const type=TYPES[kind],m=modules[type];if(!m||forcedType&&forcedType!==type)return null;const key=kind==='electricity'?'electricity':kind==='water'?'water':sourceSection(m,type,{source_values:{}});if(!key)return null;const id=`p${p.page}-${key}-${type}-${t.index+1}`;if(!bySection.has(id)){const s={section_key:id,section_name:LABELS[kind]??m.label,page_numbers:[p.page],layout_signature:'ruled-table-v1',processing_method:'programmed',diagnostics:{},records:[]};sections.push(s);bySection.set(id,s);}return bySection.get(id);}
 function make(kind,p,t,row,index,values,opts={}){const type=TYPES[kind],m=modules[type];if(!m||forcedType&&forcedType!==type)return null;const raw=textOf(row),line=lineId(p,row),r={record_type:type,source_record_key:`${type}:p${p.page}:t${t.index+1}:r${index+1}${opts.suffix||''}`,target_scope:'report',source_values:{},proposed_values:{},field_provenance:{},field_issues:{},source_evidence:{page:p.page,parser:'ruled-table-v1',method:'programmed',lines:[{page:p.page,line,text:raw.join(' | ').slice(0,1200)}],table_box:[t.x0,t.y0,t.x1,t.y1].map(Math.round),row_box:[t.x0,row.y,t.x1,row.bottom].map(Math.round),ai_rows:[]}};
 if(opts.month)r.target_report_month=opts.month;
 const fields=m.fields.filter(f=>f.classification==='import_candidate');
 for(const [name,v] of Object.entries(values)){const f=fields.find(f=>f.name===name);if(!f||v==null)continue;const a=Array.isArray(v)?v:[v,v],source=trim(a[0]);if(!source)continue;r.source_values[name]=source.slice(0,2000);r.field_provenance[name]={page:p.page,line,method:'programmed',raw:source.slice(0,2000),parser:'ruled-table-v1'};if(a[1]==null||a[1]===''){r.field_issues[name]={message:'Source value requires confirmation.'};continue;}const parsed=parseValue(f,String(a[1]));if(own(parsed,'value'))r.proposed_values[name]=parsed.value;else r.field_issues[name]={message:parsed.issue||'Value requires confirmation.'};}
 for(const f of fields)if(f.requiredOnCreate&&!own(r.proposed_values,f.name)&&!own(r.field_issues,f.name))r.field_issues[f.name]={message:'Required on create; not explicitly present in source.'};
 for(const [k,v] of Object.entries(opts.issues||{}))r.field_issues[k]={message:v};
 if(opts.extraEvidence)r.source_evidence.lines.push(...opts.extraEvidence);
 // Evidence remains local until staging. Exact bounded cells only for later consent-gated AI.
 if(opts.header){const h=textOf(opts.header).filter(Boolean);const hl=lineId(p,opts.header);if(h.length&&h.length<=40&&h.every(x=>x.length<=2000)&&hl!==line)r.source_evidence.ai_rows.push({id:hl,role:'context',cells:h});}
 const cells=raw.filter(Boolean);if(cells.length&&cells.length<=40&&cells.every(x=>x.length<=2000))r.source_evidence.ai_rows.push({id:line,role:'target',cells});
 if(!Object.keys(r.source_values).length)return null;
 const s=sectionFor(kind,p,t);if(!s)return null;for(const e of opts.extraEvidence||[])if(Number.isInteger(e.page)&&!s.page_numbers.includes(e.page))s.page_numbers.push(e.page);s.records.push(r);return r;
 }
 function datespan(raw){const m=String(raw??'').match(/^(\d{1,2}\/\d{1,2}\/\d{2,4})\s*[-–—]\s*(\d{1,2}\/\d{1,2}\/\d{2,4})$/);if(!m)return [null,null];const a=date(m[1]),b=date(m[2]);return a&&b&&a<=b?[a,b]:[null,null];}
 for(const p of sorted){if(!['programmed','mixed'].includes(p.method)||!Array.isArray(p.tables))continue;
  for(let ti=0;ti<p.tables.length;ti++){
   const t={...p.tables[ti],index:ti},rows=t.rows||[];if(!rows.length||rows.some(r=>r.cells.some(c=>c.has_ocr))){last=null;continue;}
   let ident=identify(rows);if(!ident&&last&&p.page===last.page+1&&ti===0&&sameColumns(last.cols,rows[0].cells)&&continuation(last.kind,rows))ident={kind:last.kind,i:-1};
   if(!ident){last=null;continue;}
   const {kind,i}=ident;const type=TYPES[kind];if(forcedType&&type&&forcedType!==type)continue;
   handledPages.add(p.page);const c=cov(kind,p,t);const head=i>=0?rows[i]:null,body=rows.slice(i+1),before=p.lines.filter(r=>r.y<t.y0&&r.y>Math.max(0,t.y0-150)).map(r=>r.cells.map(c=>c.text).join(' '));
   if(kind==='policy_info'){const u=rows.map(textOf).flat().find(v=>/^underwriter\s*:/i.test(v));const from=rows.find(r=>norm(textOf(r)[1])==='from'),to=rows.find(r=>norm(textOf(r)[1])==='to');policyInfo={page:p.page,insurer:u?.replace(/^underwriter\s*:\s*/i,''),start:from?textOf(from)[2]:null,end:to?textOf(to)[2]?.match(/^\d{1,2}\/\d{1,2}\/\d{2,4}/)?.[0]:null};c.status='context only';continue;}
   if(kind==='site'){
    const values={},refs={};const map={'total units':'total_units','reg address':'registered_address','registered address':'registered_address','email address':'email_address','contact number':'contact_number','total aggregate share unit':'total_aggregate_share_units','service monthly billing':'service_billing_frequency','fund monthly billing':'fund_billing_frequency','total monthly billing':'total_monthly_billing','annual billing':'annual_billing'};
    for(const row of rows){const [label,v]=textOf(row);if(!v)continue;const k=norm(label);if(k==='site name'){detectedProperty=trim(v);continue;}if(k==='service charge rate'||k==='sinking fund rate'){const m=v.match(/^(?:RM\s*)?(\d+(?:\.\d+)?)\s*per share unit\s*\/\s*(?:RM\s*)?(\d+(?:\.\d+)?)\s*per square foot$/i);if(m){const prefix=k==='service charge rate'?'service_charge':'sinking_fund';values[prefix+'_per_share_unit']=[v,m[1]];values[prefix+'_per_sqft']=[v,m[2]];}else issue(c,'Unrecognized rate format. Review the printed rate.');continue;}if(map[k]){const f=map[k];let val=v;if(f==='total_units'){const m=v.match(/=\s*(\d+)$/);val=m?m[1]:v;}values[f]=[v,val];refs[f]=row;}}
    const row=rows.find(r=>norm(textOf(r)[0])==='site name')||rows[0];const r=make(kind,p,t,row,0,values,{extraEvidence:rows.filter(v=>v!==row).map(v=>({page:p.page,line:lineId(p,v),text:textOf(v).join(' | ').slice(0,1200)}))});if(r){for(const [k,v] of Object.entries(refs))if(r.field_provenance[k])r.field_provenance[k].line=lineId(p,v);r.source_evidence.ai_rows=[];c.candidates=1;c.source_rows=1;}continue;
   }
   // Context for a fixed-deposit bank: only an explicitly labelled bank heading.
   const bank=kind==='fixed_deposits'?before.filter(s=>/\bbank\b/i.test(s)&&!/^\d+(?:\.\d+)*\s/.test(s)).at(-1):null;
   let fireGroup=null,groupRowsData=[];const data=body;
   if(kind==='billing'||kind==='collection'){
    const total=body.find(r=>/^total/.test(norm(textOf(r)[0]))),monthly=body.filter(r=>month(textOf(r)[0])&&textOf(r).slice(1).some(v=>!blank(v)));
    if(total&&monthly.length){const printed=textOf(total);for(let col=1;col<(kind==='billing'?4:5);col++){const vals=monthly.map(r=>num(textOf(r)[col])),tval=num(printed[col]);if(tval!==null&&vals.every(v=>v!==null)&&!close(sum(vals),tval))issue(c,'Printed '+(head?.cells[col]?.text||'column')+' total does not match the sum of visible monthly values. Retain monthly source values for review.');}}
   }
   if(kind==='electricity'&&p.lines.some(r=>/faulty|malfunction|fuse|inaccurate/i.test(r.text||'')))issue(c,'Source includes an electricity meter or equipment warning. Review readings against the original report.');
   for(let ri=0;ri<data.length;ri++){
    const row=data[ri],s=textOf(row),rindex=ri+i+1,opts={header:head};if(!s.some(x=>!blank(x)))continue;
    let values=null;let sourceRow=true;
    if(['billing','collection','transfers','lift'].includes(kind)&&/^total\b/.test(norm(s[0])))continue;
    if(head&&s.length!==head.cells.length&&!['policies','aircon','fire','site'].includes(kind)){issue(c,'Row '+(rindex+1)+' has an unexpected cell count. Review the original table.');continue;}
    if(!head&&last?.cols&&!sameColumns(last.cols,row.cells)){issue(c,'Continuation row has different column boundaries. Review the original table.');continue;}
    const d=n=>[s[n],date(s[n])],n=n=>[s[n],num(s[n])],m=n=>[s[n],month(s[n])];
    switch(kind){
     case 'billing':case 'collection':{
      const mo=month(s[0]);if(!mo||s.slice(1).every(blank)){sourceRow=false;break;}
      const len=kind==='billing'?4:6,nums=s.slice(1).map(num);if(nums.length!==len||nums.some(v=>v===null)||!close(sum(nums.slice(0,kind==='billing'?3:4)),nums[kind==='billing'?3:4])){issue(c,'Monthly row is incomplete or does not reconcile: '+mo);break;}
      const fields=kind==='billing'?['billing_service_charge','billing_sinking_fund','billing_other']:['collection_service_charge','collection_sinking_fund','collection_other','collection_open_credit'];const vals=Object.fromEntries(fields.map((f,j)=>[f,[s[j+1],nums[j]]]));const pair=fin.get(mo)||{};if(pair[kind])pair.duplicate=true;else pair[kind]={p,t,row,rindex,c,values:vals,head};fin.set(mo,pair);break;}
     case 'electricity':case 'water':{
      const mo=month(s[1]);if(!nr(s[0])||!mo||s.slice(2).every(blank)){sourceRow=false;break;}opts.month=mo;
      if(kind==='electricity'&&s.length===7){values={electricity_kwh:n(2),electricity_bill_rm:n(5),electricity_total_bill_rm:n(6)};}
      if(kind==='water'&&s.length===7){const [a,b]=datespan(s[6]);values={water_m3:n(2),water_bill_rm:n(5),water_period_start:[s[6],a],water_period_end:[s[6],b]};}
      if(!values)issue(c,'Unexpected utility column shape: '+mo);break;}
     case 'transfers':if(!nr(s[0])||blank(s[1])&&blank(s[2])){sourceRow=false;break;}values={transfer_date:d(1),amount:n(2)};opts.month=monthOf(date(s[1]));break;
     case 'fixed_deposits':{
      if(!nr(s[0])||blank(s[2])){sourceRow=false;break;}
      const cert=trim(s[1]??'');
      const certificate=blank(cert)||/^(?:n\/?a|null)$/i.test(cert)||/\btranches?\b/i.test(cert)||/^\(?\s*(?:sinking|maintenance)\s+fund\s*\)?$/i.test(cert)?null:cert;
      values={bank_name:bank,certificate_number:certificate,placement_date:d(2),interest_rate:n(3),maturity_date:d(4),deposit_amount:n(5)};break;
     }
     case 'expenditure':if(!date(s[0])||s.length!==6||!s[1]){sourceRow=false;break;}values={approval_date:d(0),ar_number:[s[1],s[1].replace(/\s+/g,'')],expenditure_name:s[2],description:s[3],approved_amount:n(4),status:[s[5],status(s[5]) ]};opts.month=monthOf(date(s[0]));break;
     case 'committee':if(!nr(s[0])||!s[1]||!s[2]){sourceRow=false;break;}values={member_name:s[1],designation:s[2]};break;
     case 'agm':if(s.length!==4||!s[2]||!s[1]){sourceRow=false;break;}{const mt=s[1].match(/^(\d+)\s*(?:st|nd|rd|th)\s+(AGM|EGM)\b/i),dt=s[1].match(/\b\d{1,2}\/\d{1,2}\/\d{4}\b/),a=norm(s[3]);values={meeting:[s[1],mt?mt[1]+' '+mt[2].toUpperCase():null],meeting_date:[s[1],dt?date(dt[0]):null],resolution_text:s[2],status:[s[3],/^approved(?: approved)*$/.test(a)?'Approved':a==='approved and completed'?'Approved':null]};if(a==='approved and completed')values.secondary_status=[s[3],'Completed'];break;}
     case 'maintenance':if(s.length!==4||!s[0]){sourceRow=false;break;}values={work_description:s[0],challenge:s[2],action_taken:s[3],deadline:d(1)};if(norm(s[1])==='work completed')values.status=[s[1],'Completed'];break;
     case 'complaints':if(!nr(s[0])||!date(s[1])||s.length<6){sourceRow=false;break;}values={incident_date:d(1),unit_complainant:s[2],description:s[3],action_taken:s[4]};if(norm(s[5])==='asap')values.deadline_is_asap=[s[5],true];else values.deadline=d(5);opts.month=monthOf(date(s[1]));break;
     case 'mantrap':if(!nr(s[0])||!date(s[1])||!num(s[2])){sourceRow=false;break;}{const k=date(s[1])+'|'+num(s[2]);if(trap.has(k))trap.set(k,null);else trap.set(k,{p,t,row,rindex,c,head,raw:s[3],date:s[1],lift:s[2]});break;}
     case 'lift':if(!date(s[0])||!['yes','no'].includes(norm(s.at(-1)))){sourceRow=false;break;}{let found=0;for(let col=1;col<s.length-1;col++){if(!/^[√✓✔]$/.test(s[col]))continue;const h=head?.cells[col]?.text??last?.headers?.[col]??'',match=h.match(/^lift\s+(\d+)$/i);if(!match){issue(c,'Lift column could not be verified.');continue;}found++;const k=date(s[0])+'|'+Number(match[1]);const vals={incident_date:d(0),lift_number:[h,Number(match[1])],mantrap:[s.at(-1),norm(s.at(-1))==='yes']};const pair={p,t,row,rindex,c,head,values:vals,month:monthOf(date(s[0])),suffix:':l'+match[1]};if(lift.has(k)){lift.set(k,null);issue(c,'Duplicate lift/date combination needs review: '+k);}else lift.set(k,pair);}
      if(!found)issue(c,'Lift matrix row has no verifiable checkmark.');c.source_rows+=found;sourceRow=false;break;}
     case 'occupancy':if(s.length!==6||norm(s[0])==='percentage'||!s[0]||s.slice(1,5).some(v=>num(v)===null)){sourceRow=false;break;}values={tower_component:s[0],vacant:n(1),owner_occupied:n(2),tenant_occupied:n(3),commercial_units:n(4)};opts.month=detectedMonth;break;
     case 'movements':if(!nr(s[0])||!s[1]){sourceRow=false;break;}values={unit:s[1],movement:[s[2],status(s[2],{'in':'Move In','out':'Move Out'})],movement_date:d(3),remarks:s[4]};opts.month=monthOf(date(s[3]));break;
     case 'subsales':if(!nr(s[0])||!s[1]){sourceRow=false;break;}values={unit:s[1],status:s[2],sale_month:m(3),remarks:s[4]};opts.month=month(s[3]);break;
     case 'renovation':if(!nr(s[0])||!s[1]){sourceRow=false;break;}{const a=s[4]?.match(/^RM\s*([\d,.]+)(?:\s*\/.*)?$/i);values={unit:s[1],renovation_type:s[2],duration:s[3],deposit_amount:[s[4],a?num(a[1]):null],renovation_status:[s[5],status(s[5],{'on going':'In Progress'})],refund_status:[s[6],status(s[6],{na:'N/A','n a':'N/A'})]};break;}
     case 'providers':if(!nr(s[0])||s.length!==4){sourceRow=false;break;}{const a=s[1].match(/^(.*?)\s+Company\s*:\s*(.*?)(?=\s+PIC\s*:|\s+Contact\s*:|$)/i),ct=s[1].match(/\bContact\s*:\s*(.+)$/i),pic=s[1].match(/\bPIC\s*:\s*(.*?)(?=\s+Contact\s*:|$)/i),dt=s[3].match(/Commencement Date\s*:\s*(.*?)\s+Next Renewal\s*:\s*(.*)$/i);if(!a){issue(c,'Unrecognized service/company layout.');break;}values={service:[s[1],a[1]],company:[s[1],a[2]],contact:ct?.[1],schedule_staffing:s[2],commencement_date:dt?[dt[1],date(dt[1])]:null,renewal_date:dt?[dt[2],date(dt[2])]:null,notes:pic?`PIC: ${pic[1]}`:null};break;}
     case 'licences':if(!nr(s[0])||s.length!==6){sourceRow=false;break;}values={name:s[1],issue_date:d(2),expiry_date:d(3),renewal_frequency:s[4],remarks:s[5]};break;
     case 'compliance':if(!nr(s[0])||s.length!==6){sourceRow=false;break;}values={item_practice:s[1],review_frequency:s[2],status:blank(s[3])?null:s[3],next_review_date:d(4),action_remarks:s[5]};break;
     case 'policies':if(!s[0]||!s[1]){sourceRow=false;break;}{if(row.cells[0].continued){groupRowsData.push({row,s});sourceRow=false;break;}if(!nr(s[0])){sourceRow=false;break;}const a={policy_name:s[1],sum_insured:blank(s[2])?null:n(2)};if(policyInfo&&policyInfo.page===p.page){a.insurer=policyInfo.insurer;a.start_date=[policyInfo.start,date(policyInfo.start)];a.end_date=[policyInfo.end,date(policyInfo.end)];}if(norm(s[1])==='group policy'){a.sum_insured=null;opts.issues={sum_insured:'Group coverage has different limits; no single sum insured or allocated premium is stated.'};}values=a;break;}
     case 'claims':if(!nr(s[0])||!s[2]){sourceRow=false;break;}{values={description:s[2],incident_date:d(1),remarks:s[4],amount_claimed:[s[3],null]};opts.issues={amount_claimed:'Source says Total Cost, not verified claim amount. Confirm amount claimed.'};const dt=s[4]?.match(/claim (?:submitted on|submission o[n]?)\s+(\d{1,2}\/\d{1,2}\/\d{2,4})/i);if(dt){values.submitted_date=[s[4],date(dt[1])];values.status=[s[4],'Submitted'];}else if(/pending decision from (?:insurance|adjuster)/i.test(s[4]))values.status=[s[4],'Under Review'];break;}
     case 'aircon':if(s.length!==4||!s[1]||!s[2]){sourceRow=false;break;}{const q=quantity(s[2]);values={category:'Air Conditioning',location:[s.slice(0,2).join(' | '),s.slice(0,2).filter(Boolean).join(' / ')],asset_item:[s[2],q!==null?'Air-conditioning unit':s[2]],qty:[s[2],q],capacity_rating:s[3]};break;}
     case 'pumps':if(s.length!==3||!s[1]||!s[0]){sourceRow=false;break;}{const q=s[1].match(/^(\d+)\s+(.+)$/),brand=s[2].match(/^(\d+(?:\.\d+)?\s*kW)\s+(.+)$/i),loc=rows.slice(0,i).map(r=>textOf(r).join(' ')).join(' ');values={category:'Pump Equipment',location:[loc+' | '+s[0],loc.replace(/^\d+\.\s*/,'')+' / '+s[0]],asset_item:[s[1],q?q[2].replace(/^nos of\s*/i,''):s[1]],qty:[s[1],q?Number(q[1]):null],brand_model:[s[2],brand?brand[2]:s[2]],capacity_rating:brand?.[1]};break;}
     case 'ventilation':if(!nr(s[0])||s.length!==4||!s[2]){sourceRow=false;break;}values={category:'Mechanical Ventilation',location:s[1],asset_item:s[2],brand_model:s[3]};break;
     case 'fire':if(s.length===1&&s[0]){fireGroup=s[0];sourceRow=false;break;}if(s.length!==2||!s[0]||blank(s[1])){sourceRow=false;break;}values={category:'Fire Protection',subcategory:fireGroup,asset_item:s[0],qty:[s[1],quantity(s[1])],remarks:quantity(s[1])===null?s[1]:null};break;
    }
    if(sourceRow)c.source_rows++;
    if(values){const r=make(kind,p,t,row,rindex,values,opts);if(r)c.candidates++;else issue(c,'No valid source-backed fields in a detected row.');}
   }
   if(kind==='policies'&&groupRowsData.length){const s=sectionFor(kind,p,t);const r=s?.records.find(r=>norm(r.proposed_values.policy_name)==='group policy');if(r){const details=groupRowsData.map(x=>x.s.slice(1).filter(Boolean).join(' | ')).join('\n');const f=modules[TYPES[kind]]?.fields.find(f=>f.name==='coverage_details');if(f&&details.length<=2000){r.source_values.coverage_details=details;r.proposed_values.coverage_details=details;r.field_provenance.coverage_details={page:p.page,line:lineId(p,groupRowsData[0].row),method:'programmed',raw:details};r.source_evidence.lines.push(...groupRowsData.map(x=>({page:p.page,line:lineId(p,x.row),text:x.s.join(' | ').slice(0,1200)})));}}}
   last={kind,page:p.page,cols:(body.find(r=>r.cells.length>1)||head||rows[0]).cells,headers:head?textOf(head):last?.headers};
  }
 }
 // Merge billing and collection by the printed month only. Duplicate/missing
 // counterparts are reported, not silently combined or replaced with zeros.
 for(const [mo,pair] of fin){if(pair.duplicate||!pair.billing||!pair.collection){const x=pair.billing||pair.collection;if(x)issue(x.c,'Duplicate or missing counterpart for '+mo);continue;}const a=pair.billing,b=pair.collection;const r=make('billing',a.p,a.t,a.row,a.rindex,{...a.values,...b.values},{month:mo,header:a.head,extraEvidence:[{page:b.p.page,line:lineId(b.p,b.row),text:textOf(b.row).join(' | ')}]});if(r){for(const k of Object.keys(b.values))if(r.field_provenance[k]){r.field_provenance[k].page=b.p.page;r.field_provenance[k].line=lineId(b.p,b.row);}r.source_evidence.ai_rows=[];a.c.candidates++;b.c.candidates++;}}
 // Merge mantrap narrative into matching date/lift matrix entry; do not create
 // a second incident from the summary. Matrix-only rows remain incomplete.
 for(const [key,x] of lift){if(!x)continue;const tr=trap.get(key);if(tr&&x.values.mantrap[1]===true){const raw=tr.raw,hrs=raw.match(/^(\d+(?:\.\d+)?)\s*hours?\b/i);x.values.description=raw;if(hrs)x.values.turnaround_hours=[raw,num(hrs[1])];x.extraEvidence=[{page:tr.p.page,line:lineId(tr.p,tr.row),text:textOf(tr.row).join(' | ')}];tr.c.candidates++;}const r=make('lift',x.p,x.t,x.row,x.rindex,x.values,{month:x.month,suffix:x.suffix,header:x.head,extraEvidence:x.extraEvidence});if(r){x.c.candidates++;if(tr&&x.extraEvidence){for(const k of ['description','turnaround_hours'])if(r.field_provenance[k]){r.field_provenance[k].page=tr.p.page;r.field_provenance[k].line=lineId(tr.p,tr.row);}r.source_evidence.ai_rows=[];}}}
 for(const [key,tr] of trap)if(tr&&!lift.has(key))issue(tr.c,'Mantrap summary entry not matched to matrix: '+key);
 // Flag duplicate monthly utility records rather than selecting one arbitrarily.
 const seen=new Map();for(const s of sections)for(const r of s.records){if(!['finance_utilities','finance_billing_collection'].includes(r.record_type)||!r.target_report_month)continue;const k=(r.source_values.electricity_kwh?'electricity':r.source_values.water_m3?'water':'billing')+'|'+r.target_report_month;const list=seen.get(k)||[];list.push(r);seen.set(k,list);}for(const a of seen.values())if(a.length>1)for(const r of a){r.proposed_values={};r.field_issues._duplicate={message:'Duplicate monthly row. Verify source and keep only one correct record.'};}
 // Deposit rows retain their complete source-backed values. The review
 // and backend use certificate or the full fallback identity.
 const out=sections.filter(s=>s.records.length);for(const c of coverage){if(c.status==='context only')continue;const candidates=out.filter(s=>s.page_numbers[0]===c.page&&s.section_name===c.section&&s.section_key.endsWith('-'+(c.table+1))).flatMap(s=>s.records);c.needs_review=candidates.filter(r=>Object.keys(r.field_issues).length>0).length;c.status=c.candidates===0?'unresolved':c.issues||c.needs_review||c.candidates<c.source_rows?'partial':'mapped';}
 // Detect source discrepancy in printed expenditure summary, not missing fake rows.
 for(const p of sorted)for(const t of p.tables||[]){const a=t.rows||[];if(!a.length)continue;const h=signature(a[0]);if(h.length!==2||h[0]!=='status'||h[1]!=='no')continue;const completed=a.slice(1).find(r=>/^completed work delivery$/.test(norm(textOf(r)[0])));if(!completed)continue;const expected=a.slice(1).map(r=>num(textOf(r)[1]));const actual=out.filter(s=>s.section_name===LABELS.expenditure).reduce((n,s)=>n+s.records.length,0);if(expected.every(n=>n!==null)&&sum(expected)!==actual)issues.push({page:p.page,section:LABELS.expenditure,message:'Printed status summary totals '+sum(expected)+' items; '+actual+' detailed rows mapped. Review source for omitted entries.'});}
 
 return {sections:out,coverage,issues,handledPages,detectedProperty,detectedMonth};
}

return {detectTables,attachTableText,mapReportTables};
})();
export const detectTables = reportTables.detectTables;
export const attachTableText = (tables, items) => reportTables.attachTableText(tables,items,groupRows);
// Fallback is scoped to an unclaimed visible table. Never map values by a
// fixed column count when a header or cell span is ambiguous.
function registryGrid(page,table,index,modules,forcedType){
  const rows=table.rows||[],pageRows=page.rows||groupRows(page.items||[]);
  if(rows.length<2)return null;
  const before=pageRows.filter(r=>r.y<table.y0&&r.y>=table.y0-110&&r.cells[0]?.x>=table.x0-50&&r.cells[0]?.x<=table.x1).reverse();
  const hinted=forcedType||before.map(r=>heading(r,modules)).find(Boolean)||null;
  let chosen=null;
  for(let i=0;i<Math.min(4,rows.length-1);i++){
    const r=rows[i];if(r.cells.some(c=>Number.isFinite(c.confidence)&&c.confidence<70))continue;
    const choices=[];
    for(const [type,module] of Object.entries(modules)){
      if(hinted&&hinted!==type)continue;
      const {index:fields}=fieldIndex(type,module);
      const cols=r.cells.map(c=>({field:fields.get(normal(c.text)),x0:c.x0,x1:c.x1}));
      const known=cols.filter(c=>c.field);
      if(known.length<2||new Set(known.map(c=>c.field.name)).size!==known.length)continue;
      // Without an explicit heading require distinctive typed evidence; common
      // Unit/Status/Remarks alone cannot choose an import destination.
      if(!hinted&&!known.some(c=>c.field.type!=='text'))continue;
      choices.push({type,module,cols,score:known.length,i});
    }
    choices.sort((a,b)=>b.score-a.score);
    if(!choices.length||choices[1]?.score===choices[0].score)continue;
    chosen=choices[0];break;
  }
  if(!chosen)return null;
  const {type,module,cols,i}=chosen,records=[],notes=[];
  const header=rows[i],head=header.cells.map(c=>normal(c.text)).join('|');
  const sourceRows=rows.slice(i+1);let skipped=0;
  const toEvidence=(row,line)=>({line,y:(row.y+row.bottom)/2,cells:row.cells.filter(c=>c.text).map(c=>({text:c.text,x:c.x0,end:c.x1,confidence:c.confidence})),text:row.cells.map(c=>c.text).join(' | ')});
  const closest=y=>pageRows.reduce((best,r)=>best==null||Math.abs(r.y-y)<Math.abs(best.y-y)?r:best,null)?.line??1;
  for(let n=0;n<sourceRows.length;n++){
    const row=sourceRows[n],texts=row.cells.map(c=>c.text||'');
    if(!texts.some(Boolean)||row.cells.map(c=>normal(c.text)).join('|')===head)continue;
    if(/^(?:grand total|subtotal|sub total|total|page \d+)$/.test(normal(texts.find(Boolean))))continue;
    const line=closest((row.y+row.bottom)/2),e=toEvidence(row,line),rec=newCandidate(type,page.page,line,page.method);
    rec.source_record_key=`${type}:p${page.page}:g${index+1}:r${i+n+2}`;
    rec.source_evidence.parser='registry-grid-v3';rec.source_evidence.table_box=[table.x0,table.y0,table.x1,table.y1].map(Math.round);
    rec.source_evidence.row_box=[table.x0,row.y,table.x1,row.bottom].map(Math.round);
    for(const c of row.cells){
      if(!c.text)continue;
      const matches=cols.filter(h=>Math.abs(h.x0-c.x0)<=6&&Math.abs(h.x1-c.x1)<=6);
      if(matches.length!==1){rec.field_issues._layout={message:'One or more cells span or shift columns. Check original row.'};continue;}
      const f=matches[0].field;if(!f){const hi=cols.indexOf(matches[0]);const label=header.cells[hi]?.text||'Unlabelled';if(!/^(?:no|number|serial|s n|index)$/.test(normal(label)))rec.field_issues._unmapped={message:'Additional columns are not mapped. Check original source row.'};continue;}
      // A vertically merged identity is not a new independent row. Preserve
      // its value as unresolved; do not duplicate it into multiple records.
      if(c.continued){rec.field_issues[f.name]={message:'Merged source cell continues from a previous row. Confirm this value.'};continue;}
      assign(rec,f,c.text,page.page,e,page.method,c.x0,c.confidence);
    }
    if(Object.keys(rec.source_values).length<2){skipped++;continue;}
    const finished=finish(rec,fieldIndex(type,module).fields);if(!finished)continue;
    // OCR table evidence can include merged text; do not supply reconstructed
    // snippets to text-AI as though they were exact source cells.
    finished.source_evidence.ai_rows=[];
    records.push(finished);
  }
  if(skipped)notes.push(`${skipped} table row(s) could not be safely mapped. Check the original.`);
  if(!records.length)notes.push('Table headers recognized, but no safe data rows mapped.');
  const section={section_key:`p${page.page}-${sourceSection(module,type,records[0]||{})||'table'}-${type}-g${index+1}`,section_name:module.label,page_numbers:[page.page],layout_signature:'registry-grid-v3',processing_method:page.method==='mixed'?'mixed':page.method==='ocr'?'ocr':'programmed',diagnostics:{},records};
  return {section,notes,source_rows:sourceRows.length};
}
function insideTable(item,t){const x=item.x+item.w/2;return x>=t.x0-3&&x<=t.x1+3&&item.y>=t.y0-3&&item.y<=t.y1+3;}
export function mapPages(pages, registry, forcedType=null){
  const modules=registryModules(registry);if(forcedType&&!own(modules,forcedType))throw Error('Unknown document type.');
  const nativePages=pages.map(p=>p.method==='mixed'?{...p,items:p.items.filter(x=>!Number.isFinite(x.confidence)),rows:undefined}:p);
  const advanced=reportTables.mapReportTables(nativePages,registry,{groupRows,registryModules,parseValue,sourceSection},forcedType);
  const sections=[...advanced.sections],coverage=[...advanced.coverage],issues=[...advanced.issues],diagnostics=[];
  for(const p of pages){
    const pageRows=p.rows||groupRows(p.items||[]),tables=p.tables||[],claimed=new Set(advanced.coverage.filter(c=>c.page===p.page).map(c=>c.table));
    const notes=issues.filter(i=>i.page===p.page).map(i=>i.message);let recovered=0,genericCount=0;
    // Recover standalone water-bill numbers before generic grids.
    const hasAdvancedRecord=advanced.sections.some(s=>s.records.some(r=>r.source_evidence.page===p.page||r.source_evidence.lines?.some(l=>l.page===p.page)));
    const water=!hasAdvancedRecord?flexibleWaterBill(p,pageRows,modules.water_bill,forcedType):null;
    if(water){if(water.section)sections.push(water.section);if(water.warning)notes.push(water.warning);}
    else{
      for(let ti=0;ti<tables.length;ti++){
        if(claimed.has(ti))continue;
        const mapped=registryGrid(p,tables[ti],ti,modules,forcedType);if(!mapped)continue;
        claimed.add(ti);genericCount++;const n=mapped.section.records.length;recovered+=n;
        if(n)sections.push(mapped.section);
        coverage.push({page:p.page,table:ti,section:mapped.section.section_name,source_rows:mapped.source_rows,candidates:n,needs_review:mapped.section.records.filter(r=>Object.keys(r.field_issues).length).length,status:!n?'unresolved':mapped.notes.length||mapped.section.records.some(r=>Object.keys(r.field_issues).length)?'partial':'mapped'});
        for(const message of mapped.notes){issues.push({page:p.page,section:mapped.section.section_name,message});notes.push(message);}
      }
      // For claimed tables, run legacy mapping ONLY on separated text regions
      // outside their bounding boxes. A heading above a consumed table must
      // not leak into the following table or chart. Row identifiers stay tied
      // to the full page, not to a newly numbered region.
      const blocked=[...claimed].map(i=>tables[i]).filter(Boolean).sort((a,b)=>a.y0-b.y0),segments=[];
      let start=-Infinity;
      for(const t of blocked){if(t.y0-3>start)segments.push([start,t.y0-3]);start=Math.max(start,t.y1+3);}
      segments.push([start,Infinity]);
      if(blocked.length&&(p.items||[]).some(x=>blocked.some(t=>x.y>=t.y0-3&&x.y<=t.y1+3)&&!blocked.some(t=>insideTable(x,t))))notes.push('Text beside a mapped table was not automatically interpreted; check nearby content in the original.');
      for(let j=0;j<segments.length;j++){
        const [lo,hi]=segments[j];const items=(p.items||[]).filter(x=>x.y>lo&&x.y<hi&&!blocked.some(t=>insideTable(x,t)));
        const rows=pageRows.filter(r=>r.y>lo&&r.y<hi);if(!rows.length)continue;
        // Explicit user-selected record type is retained. Otherwise existing
        // registry headings are required by the borderless text mapper.
        const result=mapLegacyPages([{...p,items,rows,skipTariff:true}],registry,forcedType);
        for(const s of result.sections){if(blocked.length)s.section_key+='-outside-'+(j+1);sections.push(s);}
        recovered+=result.record_count;
      }
      const unknown=tables.length-claimed.size;
      if(unknown>0)notes.push(`${unknown} visible table(s) lack a verified grid mapping. Check source; text fallback may have recovered some records.`);
    }
    if(p.table_warning)notes.push(p.table_warning);
    const matches=coverage.filter(c=>c.page===p.page);
    if(matches.some(c=>c.status==='partial'||c.status==='unresolved'))notes.push('One or more detected tables contain incomplete or unresolved values.');
    const n=sections.flatMap(s=>s.records).filter(r=>r.source_evidence.page===p.page||r.source_evidence.lines?.some(l=>l.page===p.page)).length;
    if(!n)notes.push('No unambiguous records mapped on this page. It may contain context, unsupported content or unreadable data.');
    diagnostics.push({page:p.page,method:p.method,line_count:pageRows.length,candidate_count:n,grid_count:tables.length,recognized_tables:claimed.size,text_table_count:genericCount,text_recovered_rows:recovered,warning:notes.length?notes.join(' ').slice(0,1200):null,...(p.warning?{scan_warning:p.warning}:{}),...(p.scan_metrics||{})});
  }
  // One monthly utilities record is shared by electricity and water. Combine
  // complementary non-overlapping fields only, retaining source pages.
  const utility=new Map();for(const s of sections)for(const r of s.records){if(r.record_type!=='finance_utilities'||!r.target_report_month)continue;const a=utility.get(r.target_report_month)||[];a.push({s,r});utility.set(r.target_report_month,a);}
  for(const [month,a] of utility){if(a.length!==2)continue;const [x,y]=a,keys=Object.keys(x.r.source_values),other=Object.keys(y.r.source_values);
    if(!keys.length||!other.length||keys.some(k=>other.includes(k))||!((keys.every(k=>k.startsWith('electricity_'))&&other.every(k=>k.startsWith('water_')))||(other.every(k=>k.startsWith('electricity_'))&&keys.every(k=>k.startsWith('water_')))))continue;
    for(const field of ['source_values','proposed_values','field_provenance','field_issues'])Object.assign(x.r[field],y.r[field]);
    x.r.source_evidence.lines.push(...y.r.source_evidence.lines);x.r.source_evidence.ai_rows=[];x.r.source_evidence.merged_source_keys=[x.r.source_record_key,y.r.source_record_key];
    x.s.page_numbers=[...new Set([...x.s.page_numbers,...y.s.page_numbers])];if(x.s.processing_method!==y.s.processing_method){x.s.processing_method='mixed';x.r.source_evidence.method='mixed';}
    y.s.records=y.s.records.filter(r=>r!==y.r);
  }
  const out=sections.filter(s=>s.records.length);const count=out.reduce((n,s)=>n+s.records.length,0);
  if(count>1000||out.length>100)throw new Error('Import candidate or section limit exceeded. Split the document.');
  const keys=out.flatMap(s=>s.records.map(r=>r.source_record_key));if(new Set(keys).size!==keys.length)throw Error('Conflicting source record identities; split the document and retry.');
  // Store compact scan coverage in each section so the draft can show warnings
  // after the local browser state is lost. Never send extracted preview text.
  for(const d of diagnostics)d.candidate_count=out.flatMap(s=>s.records).filter(r=>r.source_evidence.page===d.page||r.source_evidence.lines?.some(l=>l.page===d.page)).length;
  const coverageSummary=diagnostics.map(d=>({page:d.page,method:d.method,candidate_count:d.candidate_count,warning:d.warning,scan_warning:d.scan_warning??null,ocr_reason:d.ocr_reason??null,ocr_failed:d.ocr_failed===true,page_failed:d.page_failed===true}));
  const flagged=coverageSummary.filter(d=>d.warning||d.scan_warning||d.ocr_failed||d.page_failed);
  if(out.length){out[0].diagnostics={...out[0].diagnostics,pdf_image_coverage:flagged,pdf_image_page_count:pages.length};}
  return {sections:out,diagnostics,record_count:count,coverage,coverage_issues:issues,detected_property:advanced.detectedProperty,detected_month:advanced.detectedMonth,pdf_image_coverage:flagged,pdf_image_page_count:pages.length};
}
