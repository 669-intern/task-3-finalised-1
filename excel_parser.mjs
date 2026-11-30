// Bounded local Office Open XML reader. No network, formulas are not executed.
// Standard .xlsx only; encrypted workbooks, macros and legacy BIFF are rejected.
import {mapCsvRows} from './csv_parser.mjs';
const XLSX_MAX_TOTAL=48*1024*1024, XLSX_MAX_ENTRY=16*1024*1024, XLSX_MAX_ENTRIES=2048;
const XLSX_NS='http://schemas.openxmlformats.org/spreadsheetml/2006/main';
const REL_NS='http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const PKG_NS='http://schemas.openxmlformats.org/package/2006/relationships';
const failX=message=>{throw Error('Excel: '+message);};
const childrenX=(el,name,ns=XLSX_NS)=>Array.from(el?.children||[]).filter(n=>n.localName===name&&n.namespaceURI===ns);
const childX=(el,name,ns=XLSX_NS)=>childrenX(el,name,ns)[0];
const utf8X=bytes=>new TextDecoder('utf-8',{fatal:true}).decode(bytes);
const crcTableX=Uint32Array.from({length:256},(_,i)=>{let n=i;for(let j=0;j<8;j++)n=n&1?0xedb88320^(n>>>1):n>>>1;return n>>>0;});
function crcX(bytes){let n=0xffffffff;for(const b of bytes)n=crcTableX[(n^b)&255]^(n>>>8);return (n^0xffffffff)>>>0;}
function archiveX(bytes){
 const v=new DataView(bytes.buffer,bytes.byteOffset,bytes.byteLength),n=bytes.length;
 const u16=p=>v.getUint16(p,true),u32=p=>v.getUint32(p,true);let e=-1;
 for(let p=n-22;p>=Math.max(0,n-65557);p--)if(u32(p)===0x06054b50&&p+22+u16(p+20)===n){e=p;break;}
 if(e<0||u16(e+4)||u16(e+6)||u16(e+8)!==u16(e+10))failX('not a supported .xlsx ZIP package. Save a new Excel Workbook (.xlsx).');
 const count=u16(e+10),offset=u32(e+16),size=u32(e+12);
 if(!count||count>XLSX_MAX_ENTRIES||offset+size!==e)failX('ZIP directory is invalid or exceeds limits.');
 const entries=new Map(),ranges=[];let p=offset,total=0;
 for(let i=0;i<count;i++){
  if(p+46>e||u32(p)!==0x02014b50)failX('invalid ZIP directory.');
  const flags=u16(p+8),method=u16(p+10),crc=u32(p+16),packed=u32(p+20),plain=u32(p+24),nl=u16(p+28),xl=u16(p+30),cl=u16(p+32),local=u32(p+42),end=p+46+nl+xl+cl;
  if(end>e||!nl||u16(p+34)||flags&~0x80e||![0,8].includes(method)||plain>XLSX_MAX_ENTRY||packed>n||local+30>offset)failX('encrypted, unsupported or oversized ZIP entry.');
  const name=utf8X(bytes.subarray(p+46,p+46+nl));p=end;
  if(!name||name.startsWith('/')||name.includes('\\')||name.includes('\0')||name.split('/').some(x=>x==='..'||x==='.')||entries.has(name))failX('invalid or duplicate package path.');
  if(u32(local)!==0x04034b50||u16(local+6)!==flags||u16(local+8)!==method)failX('ZIP local header mismatch.');
  const lnl=u16(local+26),start=local+30+lnl+u16(local+28),last=start+packed;
  if(last>offset||start>offset||lnl!==nl||utf8X(bytes.subarray(local+30,local+30+lnl))!==name||method===0&&packed!==plain)failX('invalid ZIP entry bounds.');
  total+=plain;if(total>XLSX_MAX_TOTAL)failX('workbook expands beyond 48 MB. Split the workbook.');
  entries.set(name,{start,last,plain,method,crc});ranges.push([local,last]);
 }
 ranges.sort((a,b)=>a[0]-b[0]);if(p!==e||ranges.some((r,i)=>i&&r[0]<ranges[i-1][1]))failX('overlapping ZIP entries.');
 return {entries,async read(name){
   const x=entries.get(name);if(!x)failX('required workbook part is missing: '+name);
   let result;if(x.method===0)result=bytes.slice(x.start,x.last);else{
    if(typeof DecompressionStream!=='function')failX('update Chrome or Edge to a current version.');
    const stream=new Blob([bytes.subarray(x.start,x.last)]).stream().pipeThrough(new DecompressionStream('deflate-raw')).getReader();
    const out=new Uint8Array(x.plain);let used=0;
    try{for(;;){const {done,value}=await stream.read();if(done)break;if(used+value.length>x.plain){await stream.cancel();failX('ZIP expanded beyond its declared size.');}out.set(value,used);used+=value.length;}}finally{stream.releaseLock();}
    if(used!==x.plain)failX('ZIP size mismatch.');result=out;
   }
   if(result.length!==x.plain||crcX(result)!==x.crc)failX('damaged ZIP entry.');return result;
 }};
}
async function xmlX(zip,path,root,namespace=XLSX_NS){
 const text=utf8X(await zip.read(path));if(/<!\s*(?:DOCTYPE|ENTITY)\b/i.test(text))failX('XML declarations containing entities are not supported.');
 const doc=new DOMParser().parseFromString(text,'application/xml'),el=doc.documentElement;
 if(doc.getElementsByTagName('parsererror').length||el.localName!==root||el.namespaceURI!==namespace)failX('invalid or unsupported XML part: '+path);return el;
}
function targetX(path){
 if(!path||/[\\?#%:\x00-\x1f]/.test(path))failX('invalid workbook relationship.');
 const bits=(path.startsWith('/')?path.slice(1):'xl/'+path).split('/'),out=[];
 for(const bit of bits){if(bit==='..'){if(!out.length)failX('relationship escapes package.');out.pop();}else if(bit&&bit!=='.')out.push(bit);}
 return out.join('/');
}
function richX(el){return Array.from(el?.children||[]).map(n=>n.localName==='t'&&n.namespaceURI===XLSX_NS?n.textContent:n.localName==='r'&&n.namespaceURI===XLSX_NS?childX(n,'t')?.textContent||'':'').join('');}
function dateStyleX(id,fmt){
 if([14,15,16,17,22,27,28,29,30,31,34,35,36,50,51,52,53,54,55,56,57,58].includes(id))return true;
 if(!fmt)return false;const clean=fmt.replace(/"[^"]*"|\\.|\[[^\]]*\]|_.|\*./g,'').toLowerCase();return /[dy]/.test(clean)||/m{3,}/.test(clean);
}
function numberX(raw,id,fmt,date1904){
 if(!/^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:e[+-]?\d+)?$/i.test(raw)||!Number.isFinite(Number(raw)))failX('invalid numeric cell.');
 const n=Number(raw);
 if(dateStyleX(id,fmt)){
  if(n<0||n>110000||!date1904&&Math.floor(n)===60)failX('invalid Excel calendar date.');
  const d=new Date(Date.UTC(date1904?1904:1899,date1904?0:11,date1904?1:31)+(Math.floor(n)-(!date1904&&n>=61?1:0))*86400000),iso=d.toISOString().slice(0,10);
  // Month-only formats must map as month, not an unrelated day.
  return fmt&&/m/i.test(fmt.replace(/"[^"]*"/g,''))&&!/d/i.test(fmt.replace(/"[^"]*"/g,''))&&/y/i.test(fmt)?iso.slice(0,7):iso;
 }
 const cleaned=(fmt||'').replace(/"[^"]*"|\\.|\[[^\]]*\]/g,'');
 if(id===9||id===10||cleaned.includes('%'))return String(Number((n*100).toPrecision(15)))+'%';
 if(/^0{2,}$/.test(cleaned)&&Number.isSafeInteger(n)&&n>=0)return String(n).padStart(cleaned.length,'0');
 return raw;
}
function cellX(c,shared,styles,formats,date1904,formulaState){
 const type=c.getAttribute('t')||'n',v=childX(c,'v'),f=childX(c,'f'),raw=v?.textContent??'';
 if(f){formulaState.count++;if(!v||!raw.trim())failX('formula without a cached result at '+c.getAttribute('r')+'. Recalculate and save in Excel.');}
 if(type==='inlineStr')return richX(childX(c,'is'));
 if(type==='s'){if(!/^\d+$/.test(raw)||Number(raw)>=shared.length)failX('invalid shared-string reference.');return shared[Number(raw)];}
 if(type==='str')return raw;
 if(type==='b'){if(!['0','1'].includes(raw))failX('invalid boolean cell.');return raw==='1'?'true':'false';}
 if(type==='e')failX('Excel error cell '+c.getAttribute('r')+'. Correct the workbook and save again.');
 if(type==='d'){if(!/^\d{4}-\d{2}-\d{2}(?:T.*)?$/.test(raw))failX('invalid ISO date cell.');return raw.slice(0,10);}
 if(type!=='n')failX('unsupported cell type: '+type);
 if(!raw)return '';
 const s=Number(c.getAttribute('s')||0);if(!Number.isInteger(s)||s<0||s>=styles.length)failX('invalid cell style.');const id=styles[s];return numberX(raw,id,formats.get(id),date1904);
}
function sheetRowsX(el,shared,styles,formats,date1904){
 const rows=[],formulaState={count:0};let previous=0,maxWidth=0;
 for(const r of childrenX(childX(el,'sheetData'),'row')){
  const line=Number(r.getAttribute('r')||previous+1);if(!Number.isInteger(line)||line<=previous||line>1048576)failX('invalid worksheet row number.');previous=line;
  const cells=[];let last=-1;
  for(const c of childrenX(r,'c')){
   const ref=c.getAttribute('r'),m=ref?.match(/^([A-Z]{1,3})([1-9]\d*)$/);if(!m||Number(m[2])!==line)failX('invalid worksheet cell reference.');
   const col=[...m[1]].reduce((x,b)=>x*26+b.charCodeAt(0)-64,0)-1;if(col<=last)failX('out-of-order or duplicate worksheet cells.');last=col;
   const val=cellX(c,shared,styles,formats,date1904,formulaState);
   if(!val.trim())continue;if(col>=80||val.length>2000||/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/.test(val))failX('cell '+ref+' exceeds column, length or text limits.');
   cells[col]=val;maxWidth=Math.max(maxWidth,col+1);
  }
  if(cells.some(v=>v?.trim())){rows.push({line,endLine:line,cells});if(rows.length>2000)failX('worksheet exceeds 2000 non-empty rows. Split the workbook.');}
 }
 for(const row of rows)row.cells=Array.from({length:maxWidth},(_,i)=>row.cells[i]??'');return {rows,formulaCount:formulaState.count};
}
export async function mapExcel(bytes,registry,forcedType=null){
 const zip=archiveX(bytes);
 if(!zip.entries.has('[Content_Types].xml')||!zip.entries.has('xl/workbook.xml')||[...zip.entries.keys()].some(n=>/vbaProject\.bin$|^xl\/externalLinks\//i.test(n)))failX('only ordinary .xlsx workbooks without macros or external workbook links are supported.');
 const book=await xmlX(zip,'xl/workbook.xml','workbook'),rels=await xmlX(zip,'xl/_rels/workbook.xml.rels','Relationships',PKG_NS),links=new Map();
 for(const r of childrenX(rels,'Relationship',PKG_NS)){const id=r.getAttribute('Id'),type=r.getAttribute('Type')||'';if(!id||links.has(id))failX('invalid workbook relationship IDs.');if(r.getAttribute('TargetMode')==='External')continue;links.set(id,{type,path:targetX(r.getAttribute('Target'))});}
 const findPart=suffix=>[...links.values()].find(l=>l.type===REL_NS+'/'+suffix)?.path;
 let shared=[];const ss=findPart('sharedStrings');if(ss){const root=await xmlX(zip,ss,'sst');shared=childrenX(root,'si').map(richX);if(shared.length>100000||shared.some(v=>v.length>2000))failX('shared-string limits exceeded.');}
 let styles=[0],formats=new Map();const st=findPart('styles');if(st){const root=await xmlX(zip,st,'styleSheet');for(const el of childrenX(childX(root,'numFmts'),'numFmt'))formats.set(Number(el.getAttribute('numFmtId')),el.getAttribute('formatCode')||'');const xfs=childrenX(childX(root,'cellXfs'),'xf');if(xfs.length)styles=xfs.map(x=>Number(x.getAttribute('numFmtId')||0));}
 const date1904=['true','1'].includes(childX(book,'workbookPr')?.getAttribute('date1904'));
 const sheets=childrenX(childX(book,'sheets'),'sheet');if(!sheets.length||sheets.length>25)failX('workbook must contain 1 to 25 worksheets. Split larger workbooks.');
 const sections=[],sheetNotes=[],warnings=[],months=new Set(),properties=new Set();let count=0,totalRows=0;
 for(let i=0;i<sheets.length;i++){
  const s=sheets[i],name=s.getAttribute('name')||`Sheet ${i+1}`,index=i+1,state=s.getAttribute('state');
  if(state&&state!=='visible'){sheetNotes.push({sheet:name,status:'skipped',message:'Hidden worksheet was not scanned.'});continue;}
  const rel=links.get(s.getAttributeNS(REL_NS,'id'));if(!rel||rel.type!==REL_NS+'/worksheet'){sheetNotes.push({sheet:name,status:'skipped',message:'Not a data worksheet.'});continue;}
  const {rows,formulaCount}=sheetRowsX(await xmlX(zip,rel.path,'worksheet'),shared,styles,formats,date1904);totalRows+=rows.length;if(totalRows>5000)failX('workbook exceeds 5000 non-empty source rows. Split it.');
  if(!rows.length){sheetNotes.push({sheet:name,status:'empty',message:'Empty worksheet.'});continue;}
  let result;try{result=mapCsvRows(rows,registry,forcedType);}catch(e){sheetNotes.push({sheet:name,status:'unmapped',message:String(e.message||e).replace(/CSV/g,'Excel').slice(0,300)});continue;}
  if(!result.record_count){sheetNotes.push({sheet:name,status:'unmapped',message:'No supported records detected.'});continue;}
  count+=result.record_count;if(count>1000||sections.length+result.sections.length>100)failX('more than 1000 candidates or 100 sections. Split the workbook.');
  if(result.detected_month)months.add(result.detected_month);if(result.detected_property)properties.add(result.detected_property);
  const warning=result.diagnostics?.map(d=>d.warning).filter(Boolean).join(' ').replace(/CSV/g,'Excel')||'';
  sheetNotes.push({sheet:name,status:'mapped',records:result.record_count,message:[formulaCount?`${formulaCount} formula cell(s): cached values only; verify against Excel.`:'',warning].filter(Boolean).join(' ').slice(0,500)});
  const mark=o=>{if(o&&typeof o==='object'){if(Number.isInteger(o.line))o.excel_row=o.line;else if(Number.isInteger(o.csv_row))o.excel_row=o.csv_row;if(Number.isInteger(o.page))o.excel_report_page=o.page;o.page=index;o.excel_sheet=name;}};
  for(const sec of result.sections){sec.section_key=`xlsx-s${index}-${sec.section_key}`;sec.page_numbers=[index];sec.diagnostics={...sec.diagnostics,source_format:'xlsx',excel_sheet:name,excel_sheet_index:index};
   for(const r of sec.records){r.source_record_key=`xlsx-s${index}:${r.source_record_key}`;mark(r.source_evidence);for(const line of r.source_evidence?.lines||[])mark(line);for(const field of Object.values(r.field_provenance||{}))mark(field);}
   sections.push(sec);
  }
  for(const w of result.coverage_issues||[])warnings.push({...w,excel_sheet:name,page:index});
 }
 if(sections.length)sections[0].diagnostics={...sections[0].diagnostics,excel_sheets:sheetNotes};
 return {sections,record_count:count,detected_month:months.size===1?[...months][0]:null,detected_property:properties.size===1?[...properties][0]:null,excel_sheets:sheetNotes,coverage_issues:warnings,diagnostics:sheetNotes.map((s,i)=>({page:i+1,method:'programmed',source_format:'xlsx',candidate_count:s.records||0,warning:s.message||null})),preview:[]};
}
