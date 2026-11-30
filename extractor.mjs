import './visual.mjs';
import {mapCsv} from './csv_parser.mjs';
import {mapExcel} from './excel_parser.mjs';
import {mapPages,groupRows,registryModules,detectTables,attachTableText} from './mapper.mjs';

// Bump this version when the browser scan contract or behavior changes.
export const ENGINE_VERSION = '3f6-excel-1';

// Only local, same-origin dependencies. No PDF/image is sent over the network.
const base = new URL('./vendor/',import.meta.url);
const url = p => new URL(p,base).href;
let ocrLibrary;
const MAX_PAGES=50, MAX_PIXELS=12_000_000, MAX_WORDS=25000;
const MIN_OCR_CONFIDENCE=70;
const errorText=e=>String(e?.message||e).slice(0,180);
function script(src){return new Promise((resolve,reject)=>{const s=document.createElement('script');s.src=src;s.onload=resolve;s.onerror=()=>{s.remove();reject(new Error('Local OCR library is missing. Run node tools/setup_smart_import.mjs first.'));};document.head.appendChild(s);});}
async function ocrWorker(){
  if(!globalThis.Tesseract){ocrLibrary??=script(url('tesseract/tesseract.min.js')).catch(e=>{ocrLibrary=null;throw e;});await ocrLibrary;}
  return globalThis.Tesseract.createWorker('eng+msa',1,{
    workerPath:url('tesseract/worker.min.js'),corePath:url('tesseract/core/'),langPath:url('tesseract/lang/'),
    workerBlobURL:false,gzip:true,cacheMethod:'none'
  });
}
function tsvItems(data,w,h){
  const items=[];
  for(const row of String(data.tsv??'').split(/\r?\n/).slice(1)){
    const a=row.split('\t');if(a.length<12||a[0]!=='5')continue;
    const text=a.slice(11).join('\t').trim();if(!text)continue;
    const [left,top,width,height,confidence]=a.slice(6,11).map(Number);
    if(![left,top,width,height,confidence].every(Number.isFinite)||width<=0||height<=0||confidence<0||confidence>100||left<0||top<0||left+width>w+1||top+height>h+1)continue;
    items.push({text,x:left/w*1000,y:(top+height/2)/h*1000,w:width/w*1000,h:height/h*1000,confidence});
    if(items.length>MAX_WORDS)throw new Error('Page has too many OCR words. Split or crop the document.');
  }
  if(!items.length&&String(data.text||'').trim())throw new Error('OCR returned text without reliable word positions. Update the local OCR assets.');
  return items;
}
function pdfItems(content,viewport){
  const items=[];let ignored=0;
  for(const i of content.items){
    if(typeof i.str!=='string'||!i.str.trim())continue;
    if(!i.transform?.slice(0,6).every(Number.isFinite)||i.transform.length<6){ignored++;continue;}
    const [a,b,,,tx,ty]=i.transform, len=Math.hypot(a,b);
    if(!len){ignored++;continue;}
    const [x,y]=viewport.convertToViewportPoint(tx,ty);
    const [ex,ey]=viewport.convertToViewportPoint(tx+a/len,ty+b/len);
    const dx=ex-x,dy=ey-y,scale=Math.hypot(dx,dy);
    // Vertical/strongly rotated writing is not a horizontal table cell.
    // Keep this out of the coordinate mapper and request OCR in Auto mode.
    if(!scale||Math.abs(dy)>Math.abs(dx)*.18||dx<0){ignored++;continue;}
    const h=Math.abs(i.height||i.transform[3]||1)*scale,w=Math.abs(i.width||0)*scale;
    if(![x,y,h,w].every(Number.isFinite)||h<=0||w<=0){ignored++;continue;}
    const item={text:i.str,x:x/viewport.width*1000,y:(y-h/2)/viewport.height*1000,w:w/viewport.width*1000,h:h/viewport.height*1000};
    if(item.x< -10||item.x+item.w>1010||item.y<0||item.y>1000){ignored++;continue;}
    items.push(item);
    if(items.length>MAX_WORDS)throw new Error('Page has too many text elements. Split the document.');
  }
  return {items,ignored};
}
function canvasFor(w,h){
  const c=document.createElement('canvas');c.width=Math.max(1,Math.floor(w));c.height=Math.max(1,Math.floor(h));return c;
}
function renderScale(viewport,maxPixels,maxScale){return Math.min(maxScale,Math.sqrt(maxPixels/Math.max(1,viewport.width*viewport.height)),5000/Math.max(viewport.width,viewport.height));}
async function recognize(worker,canvas){
  const {data}=await worker.recognize(canvas,{}, {text:true,tsv:true});
  return tsvItems(data,canvas.width,canvas.height);
}
function coveredByNative(ocr,native){
  // OCR word may correspond to part of a long PDF text item. Compare geometry,
  // not spelling: never overwrite native text with an OCR interpretation.
  const x0=ocr.x,x1=ocr.x+ocr.w,y0=ocr.y-ocr.h/2,y1=ocr.y+ocr.h/2;
  return native.some(n=>{
    const a=Math.min(x1,n.x+n.w+3)-Math.max(x0,n.x-3),b=Math.min(y1,n.y+n.h/2+3)-Math.max(y0,n.y-n.h/2-3);
    return a>0&&b>0&&a*b>=.35*ocr.w*ocr.h;
  });
}
function mergeNativeOcr(native,ocr){
  // Bucket by y to avoid quadratic comparisons on dense pages.
  const bands=new Map();for(const n of native){for(let b=Math.floor((n.y-n.h/2-3)/25);b<=Math.floor((n.y+n.h/2+3)/25);b++){const l=bands.get(b)||[];l.push(n);bands.set(b,l);}}
  const added=[],seen=new Set();let overlap=0;
  for(const o of ocr){const key=[o.text,Math.round(o.x),Math.round(o.y),Math.round(o.w),Math.round(o.h)].join('|');if(seen.has(key))continue;seen.add(key);
    const candidates=new Set();for(let b=Math.floor((o.y-o.h/2)/25);b<=Math.floor((o.y+o.h/2)/25);b++)for(const n of bands.get(b)||[])candidates.add(n);
    if(coveredByNative(o,[...candidates]))overlap++;else added.push(o);
  }
  if(native.length+added.length>MAX_WORDS)throw new Error('Combined page text exceeds the scan limit. Split or crop the document.');
  return {items:[...native,...added],added:added.length,overlap};
}
function emptyInkCells(tables,rgba,w,h){
  // Blank cells are normal. Request OCR only if a cell has appreciable ink
  // away from its ruled edges but no embedded text. Bounded sampling.
  let count=0,visited=0;
  for(const t of tables)for(const r of t.rows)for(const c of r.cells){
    if(++visited>2500)return count;
    if(c.text||c.continued)continue;
    const x0=Math.ceil(c.x0*w/1000)+5,x1=Math.floor(c.x1*w/1000)-5,y0=Math.ceil(c.y0*h/1000)+5,y1=Math.floor(c.y1*h/1000)-5;
    if(x1-x0<8||y1-y0<5)continue;
    const step=Math.max(1,Math.ceil(Math.sqrt((x1-x0)*(y1-y0)/1200)));let n=0,dark=0;
    for(let y=y0;y<y1;y+=step)for(let x=x0;x<x1;x+=step){const k=(y*w+x)*4;n++;if(rgba[k+3]>20&&Math.max(rgba[k],rgba[k+1],rgba[k+2])<175)dark++;}
    const frac=dark/Math.max(1,n);if(dark>=5&&frac>=.015&&frac<.65)count++;
  }
  return count;
}
async function largeImage(page,pdfjs,viewport){
  // PDF image XObjects are drawn in a transformed unit square. A substantial
  // image can contain a scanned table even when a native title/footer exists.
  const O=pdfjs.OPS;if(!O||typeof page.getOperatorList!=='function')return false;
  const {fnArray,argsArray}=await page.getOperatorList();
  let m=[1,0,0,1,0,0],stack=[];
  const imageOps=new Set([O.paintImageXObject,O.paintInlineImageXObject,O.paintJpegXObject].filter(v=>v!==undefined));
  const multiply=(a,b)=>[a[0]*b[0]+a[2]*b[1],a[1]*b[0]+a[3]*b[1],a[0]*b[2]+a[2]*b[3],a[1]*b[2]+a[3]*b[3],a[0]*b[4]+a[2]*b[5]+a[4],a[1]*b[4]+a[3]*b[5]+a[5]];
  for(let i=0;i<fnArray.length;i++){const f=fnArray[i],a=argsArray[i];
    if(f===O.save||f===O.paintFormXObjectBegin){stack.push(m.slice());if(f===O.paintFormXObjectBegin&&a?.[0]?.length===6)m=multiply(m,a[0]);}
    else if(f===O.restore||f===O.paintFormXObjectEnd)m=stack.pop()||[1,0,0,1,0,0];
    else if(f===O.transform&&a?.length===6)m=multiply(m,a);
    else if(imageOps.has(f)){
      const p=[[0,0],[1,0],[0,1],[1,1]].map(([x,y])=>viewport.convertToViewportPoint(m[0]*x+m[2]*y+m[4],m[1]*x+m[3]*y+m[5]));
      const xs=p.map(v=>v[0]),ys=p.map(v=>v[1]);const w=Math.max(0,Math.min(viewport.width,Math.max(...xs))-Math.max(0,Math.min(...xs))),h=Math.max(0,Math.min(viewport.height,Math.max(...ys))-Math.max(0,Math.min(...ys)));
      if(w*h>=viewport.width*viewport.height*.12)return true;
    }
  }
  return false;
}
function pageEntry(page,items,tables,method,notes,metrics){
  const low=items.filter(x=>Number.isFinite(x.confidence)&&x.confidence<MIN_OCR_CONFIDENCE).length;
  if(low)notes.push(`${low} low-confidence OCR word(s). Check source before accepting.`);
  return {page,method,items,tables:attachTableText(tables,items),warning:notes.length?notes.join(' ').slice(0,1000):null,scan_metrics:{...metrics,low_confidence_words:low}};
}
async function scan(bytes,name,mime,registryJson,mode,forcedType){
  const source = new Uint8Array(bytes);if(!source.length||source.length>10*1024*1024)throw new Error('Document must be no larger than 10 MB.');
  if(!['application/pdf','image/png','image/jpeg','image/webp','text/csv','application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'].includes(mime))throw new Error('Unsupported file type.');
  if(!['auto','text','ocr'].includes(mode))throw new Error('Invalid scan mode.');
  if(!globalThis.crypto?.subtle)throw new Error('Open the app using localhost or HTTPS for file hashing.');
  const sha256=Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',source))).map(v=>v.toString(16).padStart(2,'0')).join('');
  const registry=JSON.parse(registryJson);registryModules(registry);
  if(mime==='text/csv'||mime==='application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'){
    const result=mime==='text/csv'?mapCsv(source,registry,forcedType||null):await mapExcel(source,registry,forcedType||null);
    return JSON.stringify({...result,engine_version:ENGINE_VERSION,sha256,size_bytes:source.byteLength,mime_type:mime,registry_version:registry.version,registry_sha256:registry.sha256});
  }
  const pages=[];let worker=null,pdf=null,task=null,pdfjsVersion=null,imageResult=null;
  const getWorker=async()=>worker??=await ocrWorker();
  try{
    if(mime==='application/pdf'){
      let pdfjs;try{pdfjs=await import(url('pdf/build/pdf.js'));}catch(e){throw new Error('PDF.js module could not load: '+String(e?.message||e).slice(0,180)+'. Run node tools/repair_smart_import_assets.mjs; inspect the Network tab if it persists.');}
      pdfjsVersion=typeof pdfjs.version==='string'?pdfjs.version:null;
      pdfjs.GlobalWorkerOptions.workerSrc=url('pdf/build/pdf.worker.js');
      task=pdfjs.getDocument({data:source.slice(),cMapUrl:url('pdf/cmaps/'),cMapPacked:true,standardFontDataUrl:url('pdf/standard_fonts/'),wasmUrl:url('pdf/wasm/'),isEvalSupported:false,enableXfa:false});
      pdf=await task.promise;
      if(pdf.numPages<1||pdf.numPages>MAX_PAGES)throw new Error('This development scanner supports up to 50 pages per document. Split a larger PDF.');
      for(let i=1;i<=pdf.numPages;i++){
        let page=null,canvas=null;let native=[],grids=[];const notes=[],metrics={native_words:0,ocr_words:0,ocr_added:0,ocr_overlap:0,ocr_attempted:false,ocr_reason:null};
        try{
          page=await pdf.getPage(i);
          const viewport=page.getViewport({scale:1});
          if(!(viewport.width>0&&viewport.height>0&&Number.isFinite(viewport.width*viewport.height)))throw Error('Invalid page dimensions.');
          let ignored=0;
          if(mode!=='ocr')try{const p=pdfItems(await page.getTextContent(),viewport);native=p.items;ignored=p.ignored;}
          catch(e){notes.push('Embedded text unavailable: '+errorText(e));}
          metrics.native_words=native.length;
          const textLength=native.map(x=>x.text).join(' ').replace(/\s/g,'').length;
          let reason=mode==='ocr'?'Forced OCR':mode==='auto'&&textLength<80?'Sparse embedded text':mode==='auto'&&ignored>0?'Rotated or invalid text positions':null;
          // Render once at bounded resolution for grid detection. OCR only
          // re-renders when higher resolution is needed.
          const scale=renderScale(viewport,4_000_000,2),v=page.getViewport({scale});
          canvas=canvasFor(v.width,v.height);
          try{
            const ctx=canvas.getContext('2d',{willReadFrequently:true});
            await page.render({canvasContext:ctx,viewport:v,background:'#ffffff'}).promise;
            const raster=ctx.getImageData(0,0,canvas.width,canvas.height);
            grids=detectTables(raster.data,canvas.width,canvas.height,4);
            const nativeTables=attachTableText(grids,native);
            if(mode==='auto'&&!reason){const ink=emptyInkCells(nativeTables,raster.data,canvas.width,canvas.height);metrics.unread_grid_cells=ink;if(ink>=2)reason='Visible table content without embedded text';}
          }catch(e){notes.push('Grid reconstruction unavailable: '+errorText(e));canvas.width=0;canvas.height=0;canvas=null;}
          if(mode==='auto'&&!reason){try{if(await largeImage(page,pdfjs,viewport))reason='Substantial embedded image';}catch(e){notes.push('Image layout inspection unavailable: '+errorText(e));}}
          let items=native,method='programmed';
          if(reason){metrics.ocr_attempted=true;metrics.ocr_reason=reason;
            try{
              const oScale=renderScale(viewport,MAX_PIXELS,3),ov=page.getViewport({scale:oScale});
              if(!canvas||oScale>scale*1.15){if(canvas){canvas.width=0;canvas.height=0;}canvas=canvasFor(ov.width,ov.height);await page.render({canvasContext:canvas.getContext('2d'),viewport:ov,background:'#ffffff'}).promise;}
              const words=await recognize(await getWorker(),canvas);metrics.ocr_words=words.length;
              if(!grids.length)try{const ctx=canvas.getContext('2d',{willReadFrequently:true});grids=detectTables(ctx.getImageData(0,0,canvas.width,canvas.height).data,canvas.width,canvas.height,4);}catch(e){notes.push('OCR grid reconstruction unavailable: '+errorText(e));}
              if(mode==='ocr'||!native.length){items=words;method='ocr';metrics.ocr_added=words.length;}
              else{const merged=mergeNativeOcr(native,words);items=merged.items;metrics.ocr_added=merged.added;metrics.ocr_overlap=merged.overlap;method=merged.added?'mixed':'programmed';}
              if(!words.length)notes.push('OCR found no readable words. Check the original page.');
            }catch(e){notes.push('OCR could not complete: '+errorText(e)+'. '+(native.length?'Embedded text retained.':'This page needs another scan.'));metrics.ocr_failed=true;}
          }else if(mode==='text'&&(textLength<80||ignored))notes.push('Some content may be image-based or rotated. Try Automatic or Force OCR.');
          if(!items.length)notes.push('No readable text recovered on this page.');
          pages.push(pageEntry(i,items,grids,method,notes,metrics));
        }catch(e){notes.push('Page could not be read: '+errorText(e));metrics.page_failed=true;pages.push(pageEntry(i,native,grids,'programmed',notes,metrics));}
        finally{if(canvas){canvas.width=0;canvas.height=0;}try{page?.cleanup();}catch{}}
      }
    }else{
      if(mode==='text')throw new Error('Images require OCR. Choose Automatic or Force OCR.');
      const image=await createImageBitmap(new Blob([source],{type:mime}));
      try{
        if(image.width*image.height>60_000_000)throw new Error('Image resolution is too large. Resize and select again.');
        const scale=Math.min(2,Math.sqrt(MAX_PIXELS/Math.max(1,image.width*image.height)),5000/Math.max(image.width,image.height));
        // Photos can give very different OCR results at different resolutions.
        // Only retry when there are no candidates, or a water bill is partial.
        // All attempts are local, bounded and independently mapped; never
        // concatenate alternative OCR readings into one fictitious table.
        const nativeScale=Math.min(1,Math.sqrt(MAX_PIXELS/Math.max(1,image.width*image.height)),5000/Math.max(image.width,image.height));
        const waterValues=result=>{
          const all=result?.sections?.flatMap(s=>s.records)||[];
          return all.length===1&&all[0].record_type==='water_bill'?all[0].proposed_values:null;
        };
        const countWater=v=>v?['water_m3','water_bill_rm'].filter(k=>Number.isFinite(v[k])).length:0;
        let best=null,failures=[];
        const attempts=[{scale,label:'Image OCR',contrast:false,psm:'6'},
          {scale:nativeScale,label:'Automatic page-layout OCR',contrast:false,psm:'3'},
          {scale:nativeScale,label:'Contrast-enhanced sparse-text OCR',contrast:true,psm:'11'}];
        for(const attempt of attempts){
          const canvas=canvasFor(image.width*attempt.scale,image.height*attempt.scale);
          try{
            const ctx=canvas.getContext('2d',{willReadFrequently:true});
            if(ctx.fillRect){ctx.fillStyle='#fff';ctx.fillRect(0,0,canvas.width,canvas.height);}
            ctx.drawImage(image,0,0,canvas.width,canvas.height);
            // Grayscale and stretch the central 96% of the luminance range;
            // preserve decimal points and avoid destructive binary thresholding.
            if(attempt.contrast&&ctx.getImageData&&ctx.putImageData){
              const raster=ctx.getImageData(0,0,canvas.width,canvas.height),d=raster.data,hist=new Uint32Array(256),n=d.length/4;
              for(let i=0;i<d.length;i+=4)hist[Math.round(.299*d[i]+.587*d[i+1]+.114*d[i+2])]++;
              let lo=0,hi=255,c=0;while(lo<255&&c+hist[lo]<n*.02)c+=hist[lo++];c=0;while(hi>0&&c+hist[hi]<n*.02)c+=hist[hi--];
              if(hi-lo>20)for(let i=0;i<d.length;i+=4){const g=Math.max(0,Math.min(255,Math.round((.299*d[i]+.587*d[i+1]+.114*d[i+2]-lo)*255/(hi-lo))));d[i]=d[i+1]=d[i+2]=g;}
              ctx.putImageData(raster,0,0);
            }
            const activeWorker=await getWorker();
            if(typeof activeWorker.setParameters==='function')await activeWorker.setParameters({tessedit_pageseg_mode:attempt.psm});
            const items=await recognize(activeWorker,canvas),notes=[];let grids=[];
            try{grids=detectTables(ctx.getImageData(0,0,canvas.width,canvas.height).data,canvas.width,canvas.height,4);}catch(e){notes.push('Image grid reconstruction unavailable: '+errorText(e));}
            if(!items.length)notes.push('OCR found no readable text. Use a clearer image.');
            const entry=pageEntry(1,items,grids,'ocr',notes,{native_words:0,ocr_words:items.length,ocr_added:items.length,ocr_overlap:0,ocr_attempted:true,ocr_reason:attempt.label,ocr_psm:Number(attempt.psm)});
            const result=mapPages([entry],registry,forcedType||null),next=waterValues(result),previous=waterValues(best?.result);
            // Keep the first successful non-water mapping. Improve a partial
            // water candidate only if shared numeric values agree. Do not
            // exchange a known consumption or charge for a conflicting one.
            const compatible=!previous||next&&['water_m3','water_bill_rm'].every(k=>!Number.isFinite(previous[k])||next[k]===previous[k]);
            if(!best||(!best.result.record_count&&(result.record_count||items.length>best.entry.items.length))||previous&&compatible&&countWater(next)>countWater(previous))best={entry,result};
            if(best.result.record_count&&(!waterValues(best.result)||countWater(waterValues(best.result))===2))break;
          }catch(e){failures.push(errorText(e));}
          finally{canvas.width=0;canvas.height=0;}
        }
        if(!best)throw new Error('Image OCR could not complete. '+(failures[0]||'Check local OCR assets and retry.'));
        pages.push(best.entry);imageResult=best.result;
      }finally{image.close();}
    }
    const result=imageResult??mapPages(pages,registry,forcedType||null);
    if(!pages.some(p=>p.items.length)&&pages.some(p=>p.scan_metrics?.ocr_failed||p.scan_metrics?.page_failed))throw Error('No page could be read. '+(pages.find(p=>p.warning)?.warning||'Check local scanner assets and retry.'));
    // Full extracted text is not sent to staging. Return capped local inspection text.
    const preview=pages.map(p=>({page:p.page,method:p.method,text:groupRows(p.items).map(r=>r.text).join('\n').slice(0,12000)}));
    return JSON.stringify({...result,engine_version:ENGINE_VERSION,...(pdfjsVersion?{pdfjs_version:pdfjsVersion}:{}),sha256,size_bytes:source.byteLength,mime_type:mime,registry_version:registry.version,registry_sha256:registry.sha256,preview});
  }finally{
    if(worker)await worker.terminate().catch(()=>{});
    if(task)await task.destroy().catch(()=>{});
  }
}
// Resolve a JSON envelope even for a failed scan: errors are rendered by Flutter.
globalThis.smartImportScan = async (...args) => {
  try{return JSON.stringify({ok:true,result:JSON.parse(await scan(...args))});}
  catch(e){return JSON.stringify({ok:false,error:String(e?.message||'Document could not be scanned.').slice(0,500)});}
};

if (typeof globalThis.smartImportScan !== 'function' ||
    typeof globalThis.smartImportVisualPage !== 'function' ||
    typeof globalThis.smartImportVisualCrop !== 'function') {
  throw new Error('Smart Import browser entry did not register all functions.');
}
globalThis.smartImportAssetVersion = ENGINE_VERSION;
