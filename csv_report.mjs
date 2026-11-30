// Semantic recovery for flattened, paginated monthly-report CSV exports.
// CSV has no original merged-cell geometry. Use explicit headings, header
// signatures and typed record anchors; uncertain fragments remain unresolved.
// This module must not depend on property names, absolute row/page numbers,
// or sample values. All actual row coordinates are retained for audit/review.
import {registryModules,parseValue,sourceSection} from './mapper.mjs';
const norm=s=>String(s??'').normalize('NFKC').toLowerCase().replace(/[^a-z0-9]+/g,' ').trim();
const tx=s=>String(s??'').trim();
const nonempty=r=>r.cells.map(tx).filter(Boolean);
const text=r=>nonempty(r).join(' ');
const cell=(r,i)=>tx(r.cells[i]);
const has=(r,re)=>re.test(text(r));
const numRe=/^(?:RM\s*)?[+-]?(?:\d+|\d{1,3}(?:,\d{3})+)(?:\.\d+)?\s*%?$/i;
const number=s=>numRe.test(tx(s))?Number(tx(s).replace(/^RM\s*/i,'').replace(/[, %]/g,'')):null;
const seq=s=>/^\d+\.?$/.test(tx(s));
const emptyValue=s=>!tx(s)||/^(?:n\/?a|tba|[-–—]+)$/i.test(tx(s));
const MONTHS=['jan','feb','mar','apr','may','jun','jul','aug','sep','oct','nov','dec'];
const FULL_MONTHS=['january','february','march','april','may','june','july','august','september','october','november','december'];
const monthIndex=s=>{const n=String(s).toLowerCase();return MONTHS.includes(n)?MONTHS.indexOf(n):FULL_MONTHS.indexOf(n);};
function day(y,m,d){y=Number(y);m=Number(m);d=Number(d);if(y<100)y+=2000;const dt=new Date(Date.UTC(y,m-1,d));return y>=1900&&y<=2200&&dt.getUTCFullYear()===y&&dt.getUTCMonth()===m-1&&dt.getUTCDate()===d?dt.toISOString().slice(0,10):null;}
function date(s){s=tx(s);let a=s.match(/^(\d{4})[-/](\d{1,2})[-/](\d{1,2})$/);if(a)return day(a[1],a[2],a[3]);a=s.match(/^(\d{1,2})[/-](\d{1,2})[/-](\d{2}|\d{4})$/);if(a)return day(a[3],a[2],a[1]);a=s.match(/^(\d{1,2})(?:st|nd|rd|th)?\s+([a-z]{3,9})\s+(\d{2}|\d{4})$/i);if(a&&monthIndex(a[2])>=0)return day(a[3],monthIndex(a[2])+1,a[1]);return null;}
function month(s){s=tx(s);let a=s.match(/^(\d{4})[-/](\d{1,2})(?:-01)?$/);if(a)return day(a[1],a[2],1);a=s.match(/^(Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:tember)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)[\s/-]+(\d{2}|\d{4})$/i);return a?day(a[2],MONTHS.indexOf(a[1].slice(0,3).toLowerCase())+1,1):null;}
const mo=d=>d?d.slice(0,7)+'-01':null;
const footer=r=>/^prepared by\b/i.test(text(r))&&/\bpage\s+\d+\b/i.test(text(r))||/^(?:building manager\s*:|monthly report .+due date|\)mth\))\s*/i.test(text(r));
const pageMarker=r=>{const n=/^prepared by\b/i.test(text(r))?Number(text(r).match(/\bpage\s+(\d+)\b/i)?.[1]||0):0;return Number.isSafeInteger(n)&&n>=1&&n<=2000?n:0;};
const rules=[
 ['contents',/^table of contents?$/],['site',/^site information$/],['committee',/^(?:management committee|committee members)(?: for (?:the )?term.*)?$/],['organisation',/^organi[sz]ation chart$/],['dashboard',/^dashboard for the month$/],['finance_summary',/^financial position$|^billing vs collection$/],['finance',/^collection and arrears report$/],['transfers',/^sinking fund transfers?$/],['deposits',/^(?:summary of )?fixed deposits?(?: placement)?$/],['expenditure',/^approved expenditures?(?: summary)?$/],['electricity',/^electricity consumption(?: analysis)?$/],['water',/^water consumption(?: analysis)?$/],['agm',/^agm egm resolutions?$/],['operations',/^property management and building operations$/],['maintenance',/^weekly maintenance progress(?: on pending item)?$/],['complaints',/^complaints and resolution(?: summary)?$/],['lift',/^lift summary$/],['occupancy',/^occupancy overview$/],['renovation',/^renovation (?:works )?overview$/],['providers',/^service provider and contract management$/],['licensing',/^licensing and insurance overview$/],['licences',/^licen[cs]es and regulatory compliance$/],['compliance',/^compliance best practices$/],['policies',/^insurance coverage status$/],['claims',/^insurance claims? update$/],['assets',/^asset register$/],['aircon',/^air conditioning equipment register$/],['pumps',/^pump equipment register$/],['ventilation',/^mechanical ventilation systems$/],['fire',/^fire protection systems register$/]
];
function heading(r){const raw=text(r);if(!raw||/\.{4,}/.test(raw))return null;const k=norm(raw.replace(/^\s*\d+(?:\.\d+)*\.?\s+/,''));return rules.find(([,re])=>re.test(k))?.[0]||null;}
// Recognize the format only on strong document-level evidence, never from a
// lone field label. Ordinary rectangular/mixed-category CSV remains separate.
export function isPaginatedReport(rows){const markers=rows.filter(r=>pageMarker(r)>0);const kinds=new Set(rows.map(heading).filter(Boolean));return markers.length>=2&&kinds.size>=3&&rows.slice(0,15).some(r=>/^monthly report\b/i.test(text(r)));}
const TYPES={site:'site_profile_candidate',committee:'committee_member_candidate',finance:'finance_billing_collection',transfers:'sinking_fund_transfer_candidate',deposits:'fixed_deposit_candidate',expenditure:'expenditure_candidate',electricity:'finance_utilities',water:'finance_utilities',agm:'agm_resolution_candidate',maintenance:'maintenance_candidate',complaints:'complaint_candidate',lift:'lift_incident_candidate',occupancy:'occupancy_records',movements:'unit_movement_candidate',subsales:'sub_sale_candidate',renovation:'renovation_candidate',providers:'service_provider_candidate',licences:'licence_candidate',compliance:'compliance_candidate',policies:'insurance_policy_candidate',claims:'insurance_claim_candidate',aircon:'asset_candidate',pumps:'asset_candidate',ventilation:'asset_candidate',fire:'asset_candidate'};
const contextKinds=new Set(['cover','contents','organisation','dashboard','finance_summary']);
const label=k=>({finance:'Billing and collection',transfers:'Sinking fund transfers',deposits:'Fixed deposits',expenditure:'Approved expenditures',electricity:'Electricity consumption',water:'Water consumption',agm:'AGM / EGM resolutions',lift:'Lift incidents',movements:'Unit movements',subsales:'Sub-sales',providers:'Service providers',licences:'Licences',policies:'Insurance policies',claims:'Insurance claims',aircon:'Air-conditioning assets',pumps:'Pump equipment',ventilation:'Mechanical ventilation',fire:'Fire protection',organisation:'Organisation chart',contents:'Table of contents',cover:'Report cover',dashboard:'Dashboard',finance_summary:'Finance charts',licensing:'Licensing overview',operations:'Operations overview',assets:'Asset overview'}[k]||k.replace(/^./,c=>c.toUpperCase()));
const event={subsales:'sale_month',transfers:'transfer_date',expenditure:'approval_date',movements:'movement_date',complaints:'incident_date',lift:'incident_date'};
const raw=(s,v=s,rows=null)=>({raw:s,value:v,rows});
const unknown=(s,rows=null)=>raw(s,null,rows);
const words=(rs,cols)=>rs.flatMap(r=>cols.map(i=>cell(r,i))).filter(Boolean).join(' ');
const compact=(r)=>nonempty(r);
function groups(rs,start){const result=[];let g=null;for(const r of rs){if(start(r)){g=[];result.push(g);}if(g)g.push(r);}return result;}
function trimBefore(rs,re){const i=rs.findIndex(r=>has(r,re));return i<0?rs:rs.slice(0,i);}
function span(s){const m=tx(s).match(/^(\d{1,2}\/\d{1,2}\/\d{2,4})\s*[-–—]\s*(\d{1,2}\/\d{1,2}\/\d{2,4})$/);if(!m)return [null,null];const a=date(m[1]),b=date(m[2]);return a&&b&&a<=b?[a,b]:[null,null];}
function numericDate(s){return raw(s,date(s));}
// Verify the semantic order of multiline headers; empty columns may occur
// anywhere in a flattened export, but labels must occur in distinct columns.
function headerOrder(rs,patterns){
 const width=Math.max(0,...rs.map(r=>r.cells.length));
 const names=Array.from({length:width},(_,i)=>norm(words(rs,[i])));
 let previous=-1;
 for(const pattern of patterns){const matches=names.map((x,i)=>pattern.test(x)?i:-1).filter(i=>i>=0);
  if(matches.length!==1||matches[0]<=previous)return false;previous=matches[0];}
 return true;
}
const firstDate=r=>compact(r).find(v=>date(v))||'';
const isCheck=s=>/^[√✓✔]$/.test(tx(s));
const qty=s=>{const a=tx(s).match(/^(\d+)\s*(?:units?|nos?|sets?)(?:\s|$)/i);return a?Number(a[1]):null;};
function ranges(list){const a=[];for(const n of [...new Set(list)].sort((x,y)=>x-y)){const p=a.at(-1);if(p&&n===p[1]+1)p[1]=n;else a.push([n,n]);}return a;}
export function mapPaginatedReport(input,registry,forcedType,delimiter){
 const modules=registryModules(registry),rows=input.map(r=>({...r,cells:r.cells.map(String)}));
 const pages=[];let pending=[];for(const r of rows){pending.push(r);const p=pageMarker(r);if(p){for(const x of pending)x.page=p;pages.push(p);pending=[];}}
 // Footer lines after PREPARED BY are context; data on the following page
 // will be assigned by the next page marker. Page IDs are display provenance.
 for(const r of pending)r.page=(pages.at(-1)||0)+1;
 const monthCandidates=rows.slice(0,15).map(r=>month(text(r).replace(/^monthly report\s+/i,''))).filter(Boolean);
 const detectedMonth=new Set(monthCandidates).size===1?monthCandidates[0]:null;
 const marks=new Map(rows.map(r=>[r.line,{state:'unresolved',section:'cover'}]));
 const mark=(rs,state,kind)=>{for(const r of rs){const m=marks.get(r.line);if(!m)continue;if(m.state==='source'&&state!=='source')continue;marks.set(r.line,{state,section:kind});}};
 const warnings=[],sections=new Map(),records=[],seen=new Set();let detectedProperty=null;
 const warn=(kind,rs,message)=>{warnings.push({section:label(kind),page:rs[0]?.page||1,rows:ranges(rs.map(r=>r.line)),message});};
 const ctx=(rs,kind)=>mark(rs,'context',kind);
 const data=(rs,kind)=>{for(const r of rs){const m=marks.get(r.line);if(m.state==='unresolved')m.section=kind;}return rs;};
 function make(kind,rs,vals,opt={}){
  const type=TYPES[kind],module=modules[type];if(!module||forcedType&&forcedType!==type||!rs.length)return null;
  const evidence=[...new Map(rs.map(r=>[r.line,r])).values()].sort((a,b)=>a.line-b.line);const anchor=opt.anchor||evidence[0];
  const key=`${type}:csv-report:r${anchor.line}${opt.suffix||''}`;
  if(seen.has(key))throw Error(`CSV record identity collision at row ${anchor.line}.`);seen.add(key);
  const rec={record_type:type,source_record_key:key,target_scope:'report',source_values:{},proposed_values:{},field_provenance:{},field_issues:{},source_evidence:{page:anchor.page,csv_row:anchor.line,csv_row_end:evidence.at(-1).endLine,csv_row_ranges:ranges(evidence.map(r=>r.line)),parser:'csv-report-v1',method:'programmed',lines:evidence.map(r=>({page:r.page,line:r.line,text:r.cells.map(tx).join(' | ').slice(0,1200)})),ai_rows:[]}};
  const fields=module.fields.filter(f=>f.classification==='import_candidate');
  for(const f of fields){let v=vals[f.name];if(v==null)continue;if(typeof v!=='object')v=raw(v);if(!tx(v.raw))continue;const rr=v.rows?.length?v.rows:evidence;const source=String(v.raw);rec.source_values[f.name]=source.slice(0,2000);rec.field_provenance[f.name]={page:rr[0].page,line:rr[0].line,csv_row:rr[0].line,csv_row_ranges:ranges(rr.map(r=>r.line)),method:'programmed',raw:source.slice(0,2000)};
   if(v.value==null||source.length>2000){rec.field_issues[f.name]={message:source.length>2000?'Source field exceeds 2000 characters; review the original.':'Confirm the source value before saving.'};continue;}
   const p=parseValue(f,String(v.value));if(Object.hasOwn(p,'value'))rec.proposed_values[f.name]=p.value;else rec.field_issues[f.name]={message:p.issue};
  }
  for(const f of fields)if(f.requiredOnCreate&&!Object.hasOwn(rec.proposed_values,f.name)&&!rec.field_issues[f.name])rec.field_issues[f.name]={message:'Required field was not explicitly stated or could not be reconstructed. Enter the correct value.'};
  Object.assign(rec.field_issues,opt.issues||{});
  if(!Object.keys(rec.source_values).length)return null;
  const eventDate=rec.proposed_values[event[kind]],target=typeof eventDate==='string'?mo(eventDate):null;
  if(opt.month||target||detectedMonth)rec.target_report_month=opt.month||target||detectedMonth;
  const sec=sourceSection(module,type,rec);if(!sec)return null;
  const id=`csv-report-${sec}-${type}-${kind}`;
  if(!sections.has(id))sections.set(id,{section_key:id,section_name:label(kind),page_numbers:[],layout_signature:'csv-report-v1',processing_method:'programmed',diagnostics:{source_format:'csv',layout:'paginated-report'},records:[]});
  const section=sections.get(id);section.records.push(rec);section.page_numbers=[...new Set([...section.page_numbers,...evidence.map(r=>r.page)])].sort((a,b)=>a-b);
  records.push(rec);mark(evidence,'source',kind);return rec;
 }
 // Hard section boundaries prevent a prior table from consuming chart or
 // footer rows. Do not interpret the table of contents as actual sections.
 const blocks=[];let kind='cover',block={kind,rows:[]};blocks.push(block);
 for(const r of rows){if(footer(r)){ctx([r],'footer');continue;}
  let next=heading(r);if(kind==='contents'&&next!=='site')next=null;
  if(next==='licensing'&&kind==='licences'&&block.rows.length<10){ctx([r],'licences');continue;}
  if(next){kind=next;block={kind,rows:[]};blocks.push(block);ctx([r],kind);continue;}
  block.rows.push(r);data([r],kind);
 }
 const all=key=>blocks.filter(b=>b.kind===key).flatMap(b=>b.rows);
 const header=(rs,k,re)=>{const i=rs.findIndex(r=>has(r,re));if(i<0){warn(k,rs,'No supported table header was located; these rows remain unresolved.');return null;}ctx(rs.slice(0,i+1),k);return rs.slice(i+1);};
 const finish=(rs,k)=>{for(const r of rs)if(/^(?:total(?:\s|$)|percentage(?:\s|$))/i.test(text(r)))ctx([r],k);};
 for(const b of blocks)if(contextKinds.has(b.kind))ctx(b.rows,b.kind);
 // Site labels and explicit values; preserve address continuation rows.
 {
 const rs=all('site'),v={},used=[];const names={'total units':'total_units','reg address':'registered_address','registered address':'registered_address','email address':'email_address','contact number':'contact_number','service monthly billing':'service_billing_frequency','fund monthly billing':'fund_billing_frequency','total monthly billing':'total_monthly_billing','total aggregate share unit':'total_aggregate_share_units','annual billing':'annual_billing'};
 for(let i=0;i<rs.length;i++){const r=rs[i],key=norm(cell(r,0)),value=cell(r,1);if(key==='site name'&&value){detectedProperty=value;ctx([r],'site');continue;}if(names[key]&&value){let val=value,refs=[r];if(key==='total units'){const a=value.match(/=\s*(\d+)\s*$/);val=a?a[1]:value;}if(key==='reg address'||key==='registered address'){while(rs[i+1]&&!cell(rs[i+1],0)&&compact(rs[i+1]).length===1){refs.push(rs[++i]);val+=' '+compact(rs[i])[0];}}v[names[key]]=raw(val,val,refs);used.push(...refs);}else if(['service charge rate','sinking fund rate'].includes(key)&&value){const a=value.match(/^RM\s*(\d+(?:\.\d+)?)\s*per share unit\s*\/\s*(?:RM\s*)?(\d+(?:\.\d+)?)\s*per square foot$/i);if(a){const p=key.startsWith('service')?'service_charge':'sinking_fund';v[p+'_per_share_unit']=raw(value,a[1],[r]);v[p+'_per_sqft']=raw(value,a[2],[r]);used.push(r);}}}
 if(used.length)make('site',used,v);}
 {
 const rs=all('committee'),body=header(rs,'committee',/^no\.?\s+name\s+designation$/i);if(body)for(const r of body){const a=compact(r);if(a.length===3&&seq(a[0])&&a[1]&&a[2])make('committee',[r],{member_name:a[1],designation:a[2]});}}
 // Monthly financial tables: independently recognize Billing and Collection,
 // match rows by month, and validate each printed row total before proposing.
 {
 const rs=all('finance'),billed=new Map(),collected=new Map();let mode=null,confirmed=false,headerRows=[],checked=false;
 for(const r of rs){const a=compact(r);if(/^total billing$/i.test(text(r))){mode='billing';confirmed=false;checked=false;headerRows=[];ctx([r],'finance');continue;}if(/^total collection$/i.test(text(r))){mode='collection';confirmed=false;checked=false;headerRows=[];ctx([r],'finance');continue;}
  if(!mode)continue;const m=month(a[0]);if(!m){if(!checked)headerRows.push(r);if(!confirmed&&/month/i.test(text(r)))confirmed=true;if(!a.some(v=>number(v)!==null)||/^total|^\(rm\)/i.test(text(r)))ctx([r],'finance');continue;}
  if(!checked){checked=true;const expected=[/^month$/,/^service charge\b/,/^sinking fund\b/,/^other\b/,...(mode==='collection'?[/^open credit\b/,/^total collection\b/]:[/^total billing\b/])];confirmed=confirmed&&headerOrder(headerRows,expected);if(!confirmed)warn('finance',headerRows,'The financial column labels are missing, duplicated or out of order. No numeric mapping is attempted for this table.');}
  if(!confirmed)continue;if(a.slice(1).every(emptyValue)){ctx([r],'finance');continue;}const size=mode==='billing'?5:7,ns=a.slice(1).map(number);if(a.length!==size||ns.some(v=>v===null)){warn('finance',[r],'Monthly row has missing or shifted values; not imported.');continue;}
  const component=mode==='billing'?3:4;if(Math.abs(ns.slice(0,component).reduce((x,y)=>x+y,0)-ns[component])>.015){warn('finance',[r],'Printed monthly total does not reconcile; numeric fields require confirmation.');continue;}
  const map=mode==='billing'?billed:collected;if(map.has(m)){map.set(m,null);warn('finance',[r],'Duplicate monthly row; not automatically merged.');continue;}map.set(m,{r,ns,a});
 }
 // Reconcile printed totals separately from each monthly row. A mismatched
 // summary is a warning, not a reason to change the printed monthly values.
 for(const [mode,map] of [['billing',billed],['collection',collected]]){
   const start=rs.findIndex(r=>new RegExp('^total '+mode+'$','i').test(text(r))),end=mode==='billing'?rs.findIndex(r=>/^total collection$/i.test(text(r))):rs.length;
   if(start<0||end<0)continue;const part=rs.slice(start+1,end),n=mode==='billing'?4:5;
   const t=part.findIndex(r=>/^total(?:\s*\(rm\))?$/i.test(compact(r)[0]||''));if(t<0)continue;
   const printed=compact(part[t]).slice(1),summary=printed.length===n?part[t]:part[t+1];const nums=summary?(summary===part[t]?printed:compact(summary)).map(number):[];
   const values=[...map.values()].filter(Boolean);if(nums.length===n&&nums.every(x=>x!==null)&&values.length){ctx([summary],'finance');const sums=Array.from({length:n},(_,i)=>values.reduce((sum,x)=>sum+x.ns[i],0));const mismatches=nums.map((v,i)=>Math.abs(v-sums[i])>.015?i+1:0).filter(Boolean);if(mismatches.length)warn('finance',[summary],`Printed ${mode} summary column(s) ${mismatches.join(', ')} do not reconcile with visible monthly values. Review the report; no monthly values were changed.`);}
 }
 for(const [m,b] of billed){const c=collected.get(m);if(!b||!c)continue;const v={};['billing_service_charge','billing_sinking_fund','billing_other'].forEach((k,i)=>v[k]=raw(b.a[i+1],b.ns[i],[b.r]));['collection_service_charge','collection_sinking_fund','collection_other','collection_open_credit'].forEach((k,i)=>v[k]=raw(c.a[i+1],c.ns[i],[c.r]));make('finance',[b.r,c.r],v,{month:m});}
 for(const [m,b] of billed)if(b&&!collected.get(m))warn('finance',[b.r],`Missing unambiguous collection counterpart for ${m}.`);
 for(const [m,c] of collected)if(c&&!billed.get(m))warn('finance',[c.r],`Missing unambiguous billing counterpart for ${m}.`);
 }
 {
 const rs=all('transfers'),body=header(rs,'transfers',/\bno\.?\s+date of transfer\s+amount\b/i);let count=0,total=0,printed=null;if(body)for(const r of body){const a=compact(r);if(/^total amount/i.test(a[0])){printed=number(a.at(-1));ctx([r],'transfers');continue;}if(a.length===1&&seq(a[0])){ctx([r],'transfers');continue;}if(a.length===3&&seq(a[0])&&date(a[1])&&number(a[2])!==null){make('transfers',[r],{transfer_date:numericDate(a[1]),amount:a[2]});count++;total+=number(a[2]);}}
 if(printed!==null&&Math.abs(total-printed)>.015)warn('transfers',rs,`Visible transfer sum ${total.toFixed(2)} does not match printed total ${printed.toFixed(2)}.`);
 }
 {
 const rs=all('deposits'),bankRow=rs.find(r=>compact(r).length===1&&/\bbank\b/i.test(text(r))),body=header(rs,'deposits',/^no\.?\s+fd cert(?:ificate)?\s+placement date\s+rate(?:\s*%)?\s+maturity date\s+amount\b/i);if(body)for(const g of groups(body,r=>seq(cell(r,0))&&date(cell(r,2))&&date(cell(r,4)))){const r=g[0];if(number(cell(r,3))===null||number(cell(r,5))===null)continue;const cert=cell(r,1);
  const certificate=emptyValue(cert)||/\btranches?\b/i.test(cert)||/^\(?\s*(?:sinking|maintenance)\s+fund\s*\)?$/i.test(cert)?null:raw(cert,cert,[r]);
  make('deposits',[...g,...(bankRow?[bankRow]:[])],{bank_name:bankRow?raw(text(bankRow),text(bankRow),[bankRow]):null,certificate_number:certificate,placement_date:numericDate(cell(r,2)),maturity_date:numericDate(cell(r,4)),interest_rate:cell(r,3),deposit_amount:cell(r,5)},{anchor:r});}}
 // Expenditure records: AR prefix/suffix delimit records even when the date
 // appears in the middle and the company/description wraps over many rows.
 {
 const rs=all('expenditure'),body=header(rs,'expenditure',/\bdate\s+ar (?:no|number)\s+company name\s+details\b/i);if(body){const end=body.findIndex(r=>/^status\s+no\.?$/i.test(text(r))),d=end<0?body:body.slice(0,end);const suffix=r=>/^(?:\d{2}|\d{4})\/[A-Za-z]{3,9}\/\d+$/i.test(cell(r,1));
 let prefixAt=-1;
 for(let i=0;i<d.length;i++){
  if(/^[A-Za-z0-9/-]+\/AR\/(?:\d{2}|\d{4})$/i.test(cell(d[i],1)))prefixAt=i;
  if(!suffix(d[i])||prefixAt<0)continue;
  const bodyRows=d.slice(prefixAt,i+1),prefix=d[prefixAt];prefixAt=-1;
  const dated=bodyRows.filter(r=>date(cell(r,0)));if(dated.length!==1||bodyRows.some(r=>r.page!==prefix.page))continue;
  const anchor=dated[0],a=compact(anchor),amount=a.at(-2),status=a.at(-1);
  if(number(amount)===null||!(/^(?:completed|in progress|pending(?: delivery)?|cancelled|approved|fully spent|partially spent)$/i.test(status)))continue;
  const ar=cell(prefix,1)+cell(d[i],1),company=words(bodyRows,[2]);
  // A text line between two AR records can belong to either description.
  // Only attach the unambiguously bounded fragment, and do not propose it
  // as a complete description. The rest is visible in the coverage ledger.
  const desc=words(bodyRows,[3]);
  make('expenditure',bodyRows,{ar_number:raw(ar,ar,[prefix,d[i]]),approval_date:numericDate(cell(anchor,0)),expenditure_name:company,description:desc?unknown(desc,bodyRows):null,approved_amount:raw(amount,amount,[anchor]),status:raw(status,status,[anchor])},{anchor,issues:{description:{message:'Description is a bounded fragment, not necessarily the full text. Check the original PDF and enter the complete description.'}}});
 }

 if(end>=0){const summary=body.slice(end),counts=summary.slice(1).map(r=>number(compact(r).at(-1)));ctx(summary,'expenditure');const actual=records.filter(r=>r.record_type===TYPES.expenditure).length;if(counts.length&&counts.every(x=>x!==null)&&counts.reduce((x,y)=>x+y,0)!==actual)warn('expenditure',summary,`Printed status summary lists ${counts.reduce((x,y)=>x+y,0)} items, but only ${actual} identifiable detail records are present. Do not fabricate missing records.`);}}
 }
 // Utilities have numeric anchors, not reliable empty-column positions.
 // Keep only exact expected nonempty value counts, and independently parse
 // the water billing period. Join by printed month to avoid duplicate jobs.
 {
 const util=new Map();for(const k of ['electricity','water']){const rs=all(k),i=rs.findIndex(r=>/\bno\b.*\bmonth\b/i.test(text(r)));if(i<0){if(rs.length)warn(k,rs,'Utility header not found.');continue;}const first=rs.findIndex((r,j)=>j>i&&seq(compact(r)[0])&&month(compact(r)[1]));
 if(first<0){warn(k,rs,'No typed monthly data rows found.');continue;}
 const headerRows=rs.slice(0,first);const patterns=k==='electricity'?[/\bno$/, /^month$/, /^total kwh$/, /^total usage rm$/, /^total bill rm/]:[/^no$/, /^month$/, /^total m3$/, /^total bill rm$/, /^duration$/];
 if(!headerOrder(headerRows,patterns)){warn(k,headerRows,'Utility column labels are missing or out of order. Values were not mapped.');continue;}
 ctx(headerRows,k);let g=null;
 for(const r of rs.slice(first)){const a=compact(r);if(seq(a[0])&&month(a[1])){g={r,a,rs:[r]};if(a.length===2){ctx([r],k);g=null;continue;}const m=month(a[1]);let v=null;if(k==='electricity'&&a.length===7&&a.slice(2).every(x=>number(x)!==null)){v={electricity_kwh:a[2],electricity_bill_rm:a[5],electricity_total_bill_rm:a[6]};}else if(k==='water'&&a.length>=6&&a.length<=8&&number(a[2])!==null){const tail=a.slice(5).join(' '),[start,end]=span(tail);if(start&&end&&number(a[3])!==null&&number(a[4])!==null)v={water_m3:a[2],water_bill_rm:a[4],water_period_start:raw(tail,start,[r]),water_period_end:raw(tail,end,[r])};}
 if(v){const p=util.get(m)||{};if(Object.hasOwn(p,k)){p[k]=null;warn(k,[r],`Duplicate utility month ${m}; not mapped.`);}else p[k]={r,rs:g.rs,v};util.set(m,p);g.valid=!!p[k];}else{warn(k,[r],'Utility row has ambiguous numeric or date fragments.');g=null;}
 }else if(k==='water'&&g?.valid&&a.length===1&&number(a[0])!==null){g.rs.push(r);g=null;}else if(!a.some(x=>date(x))&&(/^(?:total|note\s*:)/i.test(text(r))||a.every(x=>number(x)!==null||month(x)))){ctx([r],k);g=null;} }
 if(k==='electricity'&&rs.some(r=>/faulty|inaccurate|accurate meter reading/i.test(text(r))))warn(k,rs.filter(r=>/faulty|accurate meter reading/i.test(text(r))),'The source warns about a faulty meter component. Verify readings before import.');}
 // Both utility tables write the same monthly database row. Merge disjoint
 // fields for each month so the atomic commit never targets it twice.
 for(const [m,p] of util){const e=p.electricity,w=p.water;if(e&&w){const v={};for(const x of [e,w])for(const [name,value] of Object.entries(x.v))v[name]=typeof value==='object'?value:raw(value,value,x.rs);const r=make('electricity',[...e.rs,...w.rs],v,{month:m,anchor:e.r});if(r){mark(w.rs,'source','water');const sec=[...sections.values()].find(s=>s.records.includes(r));if(sec)sec.section_name='Monthly utilities';}}else if(e)make('electricity',e.rs,e.v,{month:m});else if(w)make('water',w.rs,w.v,{month:m});}
 }
 // Meeting resolutions: only the explicit meeting title/date and bounded
 // resolution/status groups; do not turn a next-meeting note into a meeting.
 {
 const rs=all('agm'),body=header(rs,'agm',/\bno\b.*\bagm\s*\/\s*egm\b.*\bresolution\b.*\bstatus\b/i);
 if(body){const meetingRow=body.find(r=>/\b\d+(?:st|nd|rd|th)\s+(?:AGM|EGM)\b/i.test(cell(r,1))),md=body.find(r=>date(cell(r,1)));const mt=cell(meetingRow||{cells:[]},1).match(/(\d+)(?:st|nd|rd|th)\s+(AGM|EGM)/i);
  let buf=[],parent=[],pendingStatus=[];
  const flush=()=>{if(!buf.length||!mt||!md||!pendingStatus.length)return false;const phrase=words(buf,[2,3]).replace(/\s+-\s*$/,'');const sr=pendingStatus.join(' '),complete=/completed/i.test(sr);if(!phrase||!/^approved(?: and completed)?$|^completed$/i.test(sr.trim()))return false;
    const child=/^[a-z]\)/i.test(phrase),prefix=child?words(parent,[2,3]):'',full=prefix?prefix+' / '+phrase:phrase;
    make('agm',[...buf,...(child?parent:[]),meetingRow,md],{meeting:raw(cell(meetingRow,1),`${mt[1]} ${mt[2].toUpperCase()}`,[meetingRow]),meeting_date:raw(cell(md,1),date(cell(md,1)),[md]),resolution_text:full,status:raw(sr,/^completed$/i.test(sr)?'Completed':'Approved',buf),secondary_status:complete&&/^approved/i.test(sr)?raw(sr,'Completed',buf):null},{anchor:buf[0]});buf=[];pendingStatus=[];return true;};
  for(const r of body){const desc=words([r],[2,3]),st=cell(r,4);
   if(!desc&&!st){if(cell(r,1))ctx([r],'agm');continue;}
   // A new status starts a new record only after the previous status is
   // complete; ordinary-resolution numbers on following rows are retained.
   if(st&&/^approved|^completed$/i.test(st)&&pendingStatus.length&&!( /^approved and$/i.test(pendingStatus.join(' '))&&/^completed$/i.test(st)))flush();
   if(!st&&desc&&/^(?:amendments to by.laws)/i.test(desc)&&pendingStatus.length)flush();
   if(!st&&desc&&/^(?:amendments to by.laws)/i.test(desc)&&!pendingStatus.length){parent=[r];continue;}
   if(!st&&parent.length&&!buf.length&&/^resolution\s+\d+/i.test(desc)){parent.push(r);continue;}
   if(desc||st)buf.push(r);if(st)pendingStatus.push(st);
  }
  flush();
 }}

 // Maintenance and complaints have multi-line descriptions. Keep wrapped text
 // in original column order and require confirmation if geometry was lost.
 {
 const rs=all('maintenance'),body=header(rs,'maintenance',/\bfrom weekly report\b.*\bcompletion by\b.*\bchallenges?\b.*\baction\b/i);if(body)for(const g of groups(body,r=>!!cell(r,0)&&/^(?:work completed|[A-Za-z]+\s+\d{4}|\d{4})$/i.test(cell(r,1)))){const a=g[0],desc=words(g,[0]),due=cell(a,1),challenge=words(g,[2,3]),action=words(g,[4,5,6,7,8,9,10,11,12]);make('maintenance',g,{work_description:desc,challenge:challenge?unknown(challenge,g):null,action_taken:action?unknown(action,g):null,deadline:date(due)?numericDate(due):/^work completed$/i.test(due)?null:unknown(due,[a]),status:/^work completed$/i.test(due)?raw(due,'Completed',[a]):null});}}
 {
 const rs=all('complaints'),body=header(rs,'complaints',/^no\s+date\s+\(contact\)\s+location$/i);if(body)for(const g of groups(body,r=>seq(cell(r,0))&&date(cell(r,1)))){const a=g[0],due=cell(a,8);make('complaints',g,{incident_date:numericDate(cell(a,1)),unit_complainant:words(g,[2]),description:words(g,[3]),action_taken:words(g,[4,5,6,7]),deadline_is_asap:/^asap$/i.test(due)?raw(due,true,[a]):null,deadline:date(due)?numericDate(due):null});}}
 // A flattened lift matrix can shift date and checkmark columns. Only the
 // explicitly labelled mantrap summary has independently reliable lift IDs.
 {
 const rs=all('lift'),i=rs.findIndex(r=>/\bno\.?\s+date\s+lift\s+turnaround time\b/i.test(text(r))),j=rs.findIndex(r=>/^breakdown according to lifts$/i.test(text(r)));const summaries=[];
 if(i>=0){ctx(rs.slice(0,i+1),'lift');const body=j<0?rs.slice(i+1):rs.slice(i+1,j);for(const g of groups(body,r=>{const a=compact(r);return seq(a[0])&&date(a[1])&&seq(a[2]);})){const a=compact(g[0]),description=[a.slice(3).join(' '),...g.slice(1).map(text)].filter(Boolean).join(' '),hours=description.match(/^(\d+(?:\.\d+)?)\s*hours?/i);summaries.push({g,date:date(a[1]),v:{incident_date:numericDate(a[1]),lift_number:a[2],mantrap:raw('Breakdown of Mantrap',true,g),description,turnaround_hours:hours?raw(description,hours[1],g):null}});}}
 if(j>=0){const matrix=rs.slice(j+1);ctx([rs[j]],'lift');const entries=matrix.filter(r=>compact(r).some(v=>date(v))&&compact(r).some(isCheck)&&/^(?:yes|no)$/i.test(compact(r).at(-1)));const checks=entries.reduce((n,r)=>n+compact(r).filter(isCheck).length,0);
  for(const r of entries){const a=compact(r),d=firstDate(r),yes=/^yes$/i.test(a.at(-1)),marks=r.cells.map((v,i)=>isCheck(v)?i:-1).filter(i=>i>=0),matches=summaries.filter(x=>x.date===date(d)),sameYes=entries.filter(x=>firstDate(x)&&date(firstDate(x))===date(d)&&/^yes$/i.test(compact(x).at(-1)));
   for(const c of marks){const merged=yes&&marks.length===1&&matches.length===1&&sameYes.length===1?matches[0]:null;
    if(merged){merged.used=true;make('lift',[...merged.g,r],merged.v,{anchor:r,suffix:':mantrap'});}
    else{make('lift',[r],{incident_date:numericDate(d),mantrap:raw(a.at(-1),yes,[r])},{anchor:r,suffix:`:c${c+1}`,issues:{lift_number:{message:`A checkmark is present in CSV column ${c+1}, but its lift number cannot be verified from the flattened layout. Enter the lift number from the PDF.`}}});}
   }
  }
  for(const x of summaries.filter(x=>!x.used))warn('lift',x.g,'Mantrap summary has no unique YES matrix match. Review it separately to avoid a duplicate incident.');
  if(entries.length)warn('lift',entries,`${checks} checkmarks in ${entries.length} matrix rows were recovered as candidates. Unverified lift numbers are deliberately blank; compare the original PDF before selection.`);
 }else for(const x of summaries)make('lift',x.g,x.v);
 }

 {
 const rs=all('occupancy');let mode='occupancy',verified=false;
 for(const r of rs){const a=compact(r);if(/^unit movement\b/i.test(text(r))){mode='movements';verified=false;ctx([r],mode);continue;}if(/^sub.sales unit\b/i.test(text(r))){mode='subsales';verified=false;ctx([r],mode);continue;}
 if(mode==='occupancy'){if(/\bowners\b.*\btenants\b.*\bcommercial\b.*\brate\b/i.test(text(r)))verified=true;if(verified&&a.length===6&&a.slice(1,5).every(x=>number(x)!==null)&&/%$/.test(a[5]))make('occupancy',[r],{tower_component:a[0],vacant:a[1],owner_occupied:a[2],tenant_occupied:a[3],commercial_units:a[4]});else if(!a.some(x=>number(x)!==null)||/^percentage\b/i.test(text(r)))ctx([r],mode);}
 else{if(/^no\s+unit\s+(?:moving in|sub.sales).*\bdate\b.*\bremark/i.test(text(r))){verified=true;ctx([r],mode);continue;}if(/^out$/i.test(text(r))){ctx([r],mode);continue;}if(!verified||a.length<4||a.length>5||!seq(a[0]))continue;if(mode==='movements'&&date(a[3])&&/^(?:in|out|move in|move out)$/i.test(a[2]))make(mode,[r],{unit:a[1],movement:raw(a[2],/out/i.test(a[2])?'Move Out':'Move In',[r]),movement_date:numericDate(a[3]),remarks:a[4]});else if(mode==='subsales'&&month(a[3]))make(mode,[r],{unit:a[1],status:a[2],sale_month:raw(a[3],month(a[3]),[r]),remarks:a[4]});}}
 }
 {
 const rs=all('renovation'),body=header(rs,'renovation',/\bno\.?\s+unit no\.?\s+type of\b.*\bduration\b.*\bdeposit\b/i);if(body)for(const r of body){const a=compact(r);if(a.length!==7||!seq(a[0]))continue;const amount=a[4].match(/^RM\s*([\d,.]+)(?:\s*\/.*)?$/i);make('renovation',[r],{unit:a[1],renovation_type:a[2],duration:a[3],deposit_amount:raw(a[4],amount?amount[1]:null,[r]),renovation_status:raw(a[5],/^on[- ]going$/i.test(a[5])?'In Progress':a[5],[r]),refund_status:raw(a[6],/^na$/i.test(a[6])?'N/A':a[6],[r])});}}
 // Service providers: parse explicit Company/PIC/Contact and appointment
 // labels in grouped numbered rows; schedule and appointment columns may move.
 {
 const rs=all('providers'),body=header(rs,'providers',/^no\s+services\s+schedule\s+appointment$/i);if(body)for(const g of groups(body,r=>seq(cell(r,0))&&!!cell(r,1)&&/commencement date/i.test(text(r)))){const first=g[0],left=words(g,[1]),a=left.match(/^(.*?)\s+company\s*:\s*(.*?)(?=\s+pic\s*:|\s+contact\s*:|$)/i),pic=left.match(/\bpic\s*:\s*(.*?)(?=\s+contact\s*:|$)/i),contact=left.match(/\bcontact\s*:\s*(.+)$/i);if(!a)continue;const right=g.flatMap(r=>r.cells.slice(2).map(tx)).filter(Boolean),startLabel=right.findIndex(x=>/^commencement date\s*:/i.test(x)),renewalLabel=right.findIndex(x=>/^next renewal\s*:/i.test(x)),starts=startLabel>=0&&renewalLabel>startLabel?right.slice(startLabel+1,renewalLabel).filter(x=>date(x)):[],ends=renewalLabel>=0?right.slice(renewalLabel+1).filter(x=>date(x)):[];const commencement=starts.length===1?starts[0]:null,renewal=ends.length===1?ends[0]:null;const schedule=right.filter(x=>!date(x)&&!/^commencement date\s*:|^next renewal\s*:/i.test(x)).join(' ');make('providers',g,{service:a[1],company:a[2],contact:contact?.[1],notes:pic?`PIC: ${pic[1]}`:null,schedule_staffing:schedule,commencement_date:commencement?numericDate(commencement):null,renewal_date:renewal?numericDate(renewal):null});}}
 {
 const rs=all('licences'),start=rs.findIndex(r=>/\bfrom\s+to\b/i.test(text(r)));if(start>=0&&headerOrder(rs.slice(0,start+1),[/service.*rendered/,/from$/, /to$/, /renewal frequency/, /renewal status/])){ctx(rs.slice(0,start+1),'licences');for(const g of groups(rs.slice(start+1),r=>seq(cell(r,0))&&!!cell(r,1)&&!!cell(r,3))){const a=g[0],from=words(g,[2]),to=words(g,[3]);const fd=date(from),td=date(to);make('licences',g,{name:words(g,[1]),issue_date:raw(from,fd,g),expiry_date:raw(to,td,g),renewal_frequency:words(g,[4]),remarks:words(g,[5])});}}}
 {
 const rs=all('compliance'),body=header(rs,'compliance',/\bno\s+services\s+maintenance\s+status\s+next service\s+justification/i);if(body)for(const g of groups(body,r=>seq(cell(r,0))&&!!cell(r,1)&&number(cell(r,2))!==null)){const a=g[0],next=words(g,[4]);make('compliance',g,{item_practice:words(g,[1]),review_frequency:cell(a,2),status:cell(a,3),next_review_date:next?raw(next,date(next),g):null,action_remarks:words(g,[5])});}}
 // Policy-wide premium is not allocated to individual policies. Group-policy
 // limits are preserved as coverage text, not summed into a fictional amount.
 {
 const rs=all('policies'),i=rs.findIndex(r=>/\bno\s+policy\s+total sum insured\b/i.test(text(r)));if(i>=0){const meta=rs.slice(0,i),under=meta.find(r=>/\bunderwriter\s*:/i.test(text(r))),underCell=under?.cells.find(v=>/^underwriter\s*:/i.test(tx(v))),from=meta.find(r=>compact(r).includes('From')),to=meta.find(r=>compact(r).includes('To'));const sd=from?firstDate(from):'',ed=to?text(to).match(/\d{1,2}\/\d{1,2}\/\d{2,4}/)?.[0]:'';ctx(rs.slice(0,i+1),'policies');const body=rs.slice(i+1);for(const g of groups(body,r=>seq(cell(r,1))&&!!cell(r,2))){const a=g[0],p=cell(a,2),sum=cell(a,3),detail=g.slice(1).map(text).join('\n'),refs=[...g,...[under,from,to].filter(Boolean)];make('policies',refs,{policy_name:p,insurer:underCell?raw(tx(underCell),tx(underCell).replace(/^underwriter\s*:\s*/i,''),[under]):null,sum_insured:sum?raw(sum,number(sum),[a]):null,coverage_details:detail, start_date:sd?raw(sd,date(sd),[from]):null,end_date:ed?raw(ed,date(ed),[to]):null},{anchor:a});}}}
 // Insurance claims: date and numbered anchor may appear on adjacent lines.
 // Do not map Total Cost as Amount Claimed. Unclear descriptions remain raw.
 {
 const rs=all('claims'),i=rs.findIndex(r=>/\bno\s+descriptions?\s+cost\s+remarks\b/i.test(text(r)));if(i>=0){ctx(rs.slice(0,i+1),'claims');const body=rs.slice(i+1);
  for(let j=0;j<body.length;j++){const r=body[j];if(!seq(cell(r,1)))continue;let dr=r;let refs=[r];
   if(!date(cell(dr,2))&&j>0&&date(cell(body[j-1],2))&&!seq(cell(body[j-1],1))&&body[j-1].page===r.page){dr=body[j-1];refs=[dr,r];}
   const dt=cell(dr,2);if(!date(dt))continue;
   // A row with date + explicit cost has one cost value; a row with a
   // description in the next cell has the cost after that description.
   const third=cell(dr,3),fourth=cell(dr,4),thirdIsCost=number(third)!==null||/^(?:TBA|\d+(?:\.\d+)?M)$/i.test(third);const cost=thirdIsCost?third:fourth;
   const description=thirdIsCost?'':third,remarks=thirdIsCost?cell(dr,4):cell(dr,5);
   make('claims',refs,{incident_date:numericDate(dt),description:description?unknown(description,[dr]):null,amount_claimed:cost?unknown(cost,[dr]):null,remarks:remarks?unknown(remarks,[dr]):null},{anchor:r,issues:{amount_claimed:{message:'Printed column is Total Cost, not verified Amount Claimed.'},description:{message:'Claim descriptions are fragmented between numbered rows. Enter the complete description from the original report.'}}});
  }
 }}

 // Assets: carry forward explicit group/location labels only within a table.
 // Do not default quantities when the source merely lists an item or model.
 {
 const rs=all('aircon'),body=header(rs,'aircon',/\blocation\s+item\s+description\b/i);if(body){let location='';for(const r of body){const a=compact(r);if(a.length===4){location=a[0];}if(a.length!==3&&a.length!==4)continue;const [loc,item,rating]=a.slice(-3);if(!loc||!item)continue;const q=qty(item);make('aircon',[r],{category:'Air Conditioning',location:[location,loc].filter(Boolean).join(' / '),asset_item:raw(item,q!==null?'Air-conditioning unit':item,[r]),qty:raw(item,q,[r]),capacity_rating:rating});}}}
 {
 const rs=all('pumps');let loc='',room='',verified=false;for(const r of rs){const a=compact(r);if(a.length===1&&/^\d+\.\s*(?:basement|suction pump room|roof top|level)/i.test(a[0])){room=a[0].replace(/^\d+\.\s*/,'');loc='';verified=false;ctx([r],'pumps');continue;}if(/^location\s+item\s+brand$/i.test(text(r))){verified=true;ctx([r],'pumps');continue;}if(!verified||a.length<2||a.length>3)continue;if(a.length===3)loc=a[0];const [item,brand]=a.slice(-2);if(!loc||!item||!brand)continue;const q=item.match(/^(\d+)\s+(.+)$/),b=brand.match(/^(\d+(?:\.\d+)?\s*kW)\s+(.+)$/i);if(!q&&!/pump/i.test(item))continue;make('pumps',[r],{category:'Pump Equipment',location:[room,loc].filter(Boolean).join(' / '),asset_item:raw(item,q?q[2].replace(/^nos of\s*/i,''):item,[r]),qty:raw(item,q?Number(q[1]):null,[r]),brand_model:raw(brand,b?b[2]:brand,[r]),capacity_rating:b?raw(brand,b[1],[r]):null});}}
 {
 const rs=all('ventilation'),body=header(rs,'ventilation',/\bno\b.*\bblock\b.*\bventilation system\b.*\bmodel\b/i);if(body)for(let i=0;i<body.length;i++){const r=body[i],a=compact(r);if(a.length===4&&seq(a[0])&&/^block\b/i.test(a[1])&&/\bTEF\s+\d+/i.test(a[2]))make('ventilation',[r],{category:'Mechanical Ventilation',location:a[1],asset_item:a[2],brand_model:a[3]});
 else if(a.length===3&&seq(a[0])&&/^block\b/i.test(a[1])&&i>0&&compact(body[i-1]).length===1&&/^TEF\s+\d+/i.test(text(body[i-1]))){const prev=body[i-1];if(prev.page===r.page)make('ventilation',[prev,r],{category:'Mechanical Ventilation',location:a[1],asset_item:unknown(text(prev),[prev]),brand_model:unknown(a[2],[r])},{anchor:r,issues:{asset_item:{message:'Ventilation identifier appears on the preceding line. Verify it belongs to this numbered asset.'}}});}}}

 {
 const rs=all('fire'),body=header(rs,'fire',/^description\s+remarks$/i);if(body){let group='';for(const r of body){const a=compact(r);if(a.length===1&&/(?:system$|^CO2$|^fire extinguisher$|^fire damper$|^fireman intercom$)/i.test(a[0])){group=a[0];ctx([r],'fire');continue;}if(a.length!==2||!group)continue;const q=qty(a[1]);if(q!==null)make('fire',[r],{category:'Fire Protection',subcategory:/^fire damper$/i.test(a[0])?'Fire Damper':group,asset_item:a[0],qty:raw(a[1],q,[r])});else if(!emptyValue(a[1]))make('fire',[r],{category:'Fire Protection',subcategory:group,asset_item:a[0],remarks:a[1]});}}}
 // Shared bank/date combinations must not silently target the same database
 // record when the original report only prints tranche counts.
 // Keep every source-backed deposit intact. Review compares the complete
 // deposit identity (including principal), rather than suppressing bank names.
 // Explicit coverage ledger: every nonblank source row is accounted for.
 // Unknown rows never become context merely because their width changed.
 const ledger={source:[],context:[],unresolved:[]};for(const r of rows){const m=marks.get(r.line);ledger[m.state].push(r.line);}
 const grouped=new Map();for(const r of rows){const m=marks.get(r.line);if(!grouped.has(m.section))grouped.set(m.section,{section:label(m.section),source:[],context:[],unresolved:[]});grouped.get(m.section)[m.state].push(r.line);}
 const coverage=[...grouped.values()].map(x=>({section:x.section,source_rows:x.source.length,context_rows:x.context.length,unresolved_rows:x.unresolved.length,unresolved_ranges:ranges(x.unresolved)}));
 const unresolved=ledger.unresolved.length;const out=[...sections.values()];if(records.length>1000||out.length>100)throw Error('Too many report records. Split the file before importing.');
 const note=`Paginated report CSV: ${records.length} candidate records; ${rows.length} nonblank source rows accounted for (${ledger.source.length} used as evidence, ${ledger.context.length} context, ${unresolved} unresolved). Verify unresolved ranges and editable values against the original document. No records are automatically selected for this lossy export.`;
 if(forcedType)warnings.push({page:1,section:'CSV category filter',message:'Only the selected registry type is proposed. Choose Auto-detect to recover the whole report.'});
 for(const s of out)s.diagnostics={...s.diagnostics,coverage_note:note,coverage_counts:{source_rows:ledger.source.length,context_rows:ledger.context.length,unresolved_rows:ledger.unresolved.length,total:rows.length},coverage_issues:warnings.map(({section,message,rows})=>({section,message,rows})),coverage_unresolved:coverage.filter(x=>x.unresolved_rows>0).map(x=>({section:x.section,unresolved_rows:x.unresolved_rows,unresolved_ranges:x.unresolved_ranges}))};
 const preview=[...new Set(rows.map(r=>r.page))].map(page=>({page,method:'programmed',text:rows.filter(r=>r.page===page).map(r=>`Row ${r.line}: ${r.cells.map(tx).join(' | ')}`).join('\n').slice(0,12000)}));
 return {sections:out,record_count:records.length,detected_property:detectedProperty,detected_month:detectedMonth,diagnostics:[{page:1,method:'programmed',source_format:'csv',candidate_count:records.length,warning:note}],coverage_issues:warnings,csv_layout_note:note,csv_report_layout:true,csv_coverage:coverage,csv_row_ledger:{source:ranges(ledger.source),context:ranges(ledger.context),unresolved:ranges(ledger.unresolved),total:rows.length},csv_header_rows:[],csv_unmapped_headers:[],csv_delimiter:delimiter,preview};
}
