// Local-only water-bill raster preview and allowlisted pixel extraction.
const MAX_FILE=10*1024*1024, MAX_PIXELS=4_000_000;
const vendor=p=>new URL('./vendor/'+p,import.meta.url).href;
const fail=m=>{throw new Error(m);};
function canvas(w,h){const c=document.createElement('canvas');c.width=w;c.height=h;return c;}
function validDimensions(w,h){return Number.isInteger(w)&&Number.isInteger(h)&&w>=1&&h>=1&&w*h<=MAX_PIXELS;}
const b64=url=>url.split(',')[1];
export async function renderPage(bytes,mime,page,expectedHash){
  const source=new Uint8Array(bytes);
  if(!source.length||source.length>MAX_FILE||!Number.isInteger(page)||page<1||page>50||!/^[0-9a-f]{64}$/.test(expectedHash))fail('Invalid source or page.');
  const hash=Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',source)),x=>x.toString(16).padStart(2,'0')).join('');
  if(hash!==expectedHash)fail('This is not the original file for the import job (SHA-256 mismatch).');
  let task=null,bitmap=null,c=null,p=null;
  try{
    if(mime==='application/pdf'){
      let pdfjs;try{pdfjs=await import(vendor('pdf/build/pdf.js'));}catch(e){throw new Error('PDF.js module could not load: '+String(e?.message||e).slice(0,180)+'. Run node tools/repair_smart_import_assets.mjs.');}
      pdfjs.GlobalWorkerOptions.workerSrc=vendor('pdf/build/pdf.worker.js');
      task=pdfjs.getDocument({data:source.slice(),cMapUrl:vendor('pdf/cmaps/'),cMapPacked:true,standardFontDataUrl:vendor('pdf/standard_fonts/'),wasmUrl:vendor('pdf/wasm/'),isEvalSupported:false,enableXfa:false});
      const pdf=await task.promise;
      if(pdf.numPages>50||page>pdf.numPages)fail('Page is outside the supported document.');
      p=await pdf.getPage(page);
      const v=p.getViewport({scale:1});
      const scale=Math.min(2.5,Math.sqrt(MAX_PIXELS/(v.width*v.height)),2500/Math.max(v.width,v.height));
      const vp=p.getViewport({scale});
      c=canvas(Math.max(1,Math.floor(vp.width)),Math.max(1,Math.floor(vp.height)));
      await p.render({canvasContext:c.getContext('2d'),viewport:vp,background:'#ffffff'}).promise;
    }else{
      if(!['image/png','image/jpeg','image/webp'].includes(mime)||page!==1)fail('Unsupported image or page.');
      bitmap=await createImageBitmap(new Blob([source],{type:mime}));
      if(bitmap.width*bitmap.height>60_000_000)fail('Image resolution is too large.');
      const scale=Math.min(1,Math.sqrt(MAX_PIXELS/(bitmap.width*bitmap.height)),2500/Math.max(bitmap.width,bitmap.height));
      c=canvas(Math.max(1,Math.floor(bitmap.width*scale)),Math.max(1,Math.floor(bitmap.height*scale)));
      const ctx=c.getContext('2d');ctx.fillStyle='#fff';ctx.fillRect(0,0,c.width,c.height);ctx.drawImage(bitmap,0,0,c.width,c.height);
    }
    if(!validDimensions(c.width,c.height))fail('Invalid page dimensions.');
    return {data:b64(c.toDataURL('image/png')),width:c.width,height:c.height,page,sha256:hash};
  }finally{p?.cleanup();bitmap?.close();if(c){c.width=0;c.height=0;}if(task)await task.destroy().catch(()=>{});}
}
const intersect=(a,b)=>a[0]<b[2]&&a[2]>b[0]&&a[1]<b[3]&&a[3]>b[1];
const area=b=>(b[2]-b[0])*(b[3]-b[1]);
// Convert normalized, user-drawn kept boxes to disjoint integer pixels.
// The complement of the anchors inside their bounding crop is fully masked.
export function planCrop(width,height,boxes){
  if(!validDimensions(width,height)||!Array.isArray(boxes)||boxes.length<1||boxes.length>3)fail('Select one to three evidence regions.');
  const kept=boxes.map(b=>{
    if(!Array.isArray(b)||b.length!==4||!b.every(n=>Number.isFinite(n)&&n>=0&&n<=1)||b[0]>=b[2]||b[1]>=b[3])fail('Invalid evidence rectangle.');
    const r=[Math.ceil(b[0]*width),Math.ceil(b[1]*height),Math.floor(b[2]*width),Math.floor(b[3]*height)];
    if(r[2]-r[0]<8||r[3]-r[1]<8)fail('Evidence rectangle is too small.');
    return r;
  });
  if(kept.some((b,i)=>kept.slice(i+1).some(c=>intersect(b,c))))fail('Evidence regions must not overlap.');
  const bound=[Math.min(...kept.map(b=>b[0])),Math.min(...kept.map(b=>b[1])),Math.max(...kept.map(b=>b[2])),Math.max(...kept.map(b=>b[3]))];
  if(kept.reduce((n,b)=>n+area(b),0)>width*height*.40||area(bound)>width*height*.70)fail('Choose smaller, focused evidence regions; whole pages cannot be sent.');
  const w=bound[2]-bound[0],h=bound[3]-bound[1];
  const local=kept.map(b=>[b[0]-bound[0],b[1]-bound[1],b[2]-bound[0],b[3]-bound[1]]);
  const xs=[...new Set([0,w,...local.flatMap(b=>[b[0],b[2]])])].sort((a,b)=>a-b);
  const ys=[...new Set([0,h,...local.flatMap(b=>[b[1],b[3]])])].sort((a,b)=>a-b);
  const masks=[];
  for(let y=0;y<ys.length-1;y++)for(let x=0;x<xs.length-1;x++){
    const b=[xs[x],ys[y],xs[x+1],ys[y+1]];
    if(!local.some(k=>intersect(b,k)))masks.push(b);
  }
  if(masks.length>50)fail('Too many redaction areas. Select fewer regions.');
  const normalize=b=>[b[0]/w,b[1]/h,b[2]/w,b[3]/h];
  return {bound,kept,local,w,h,anchorBoxes:local.map(normalize),maskBoxes:masks.map(normalize)};
}
export async function makeCrop(page,boxes){
  const plan=planCrop(page.width,page.height,boxes);
  const bitmap=await createImageBitmap(new Blob([Uint8Array.from(atob(page.data),x=>x.charCodeAt(0))],{type:'image/png'}));
  let input=null,output=null;
  try{
    if(bitmap.width!==page.width||bitmap.height!==page.height)fail('Local preview dimensions changed.');
    input=canvas(bitmap.width,bitmap.height);const src=input.getContext('2d',{willReadFrequently:true});src.drawImage(bitmap,0,0);
    output=canvas(plan.w,plan.h);const dst=output.getContext('2d');dst.fillStyle='#000';dst.fillRect(0,0,plan.w,plan.h);
    // Copy only approved pixels; do not draw the original full crop into output.
    for(let i=0;i<plan.kept.length;i++){
      const [x,y,r,b]=plan.kept[i];dst.putImageData(src.getImageData(x,y,r-x,b-y),plan.local[i][0],plan.local[i][1]);
    }
    const data=b64(output.toDataURL('image/png'));
    if(data.length>600000||Math.floor(data.length*3/4)-(data.endsWith('==')?2:data.endsWith('=')?1:0)>450000)fail('Crop exceeds 450 KB. Select a smaller area.');
    return {kind:'image',section:'water_bill',page:page.page,mimeType:'image/png',data,maskBoxes:plan.maskBoxes,anchorBoxes:plan.anchorBoxes};
  }finally{bitmap.close();if(input){input.width=0;input.height=0;}if(output){output.width=0;output.height=0;}}
}
const reply=async fn=>{try{return JSON.stringify({ok:true,result:await fn()});}catch(e){return JSON.stringify({ok:false,error:String(e?.message||'Visual extraction preparation failed.').slice(0,500)});}};
globalThis.smartImportVisualPage=(bytes,mime,page,hash)=>reply(()=>renderPage(bytes,mime,page,hash));
globalThis.smartImportVisualCrop=(page,boxes)=>reply(()=>makeCrop(JSON.parse(page),JSON.parse(boxes)));
