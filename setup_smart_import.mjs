// Run once from your Flutter project root: node tools/setup_smart_import.mjs
// Downloads only pinned dependency/language assets, never any user documents.
import {execFileSync} from 'node:child_process';
import {mkdirSync,cpSync,copyFileSync,readdirSync,existsSync,writeFileSync,readFileSync} from 'node:fs';
import {resolve,join,dirname} from 'node:path';
import {fileURLToPath} from 'node:url';

const root=resolve(dirname(fileURLToPath(import.meta.url)),'..');
const build=join(root,'.dart_tool','smart_import_vendor');
const dest=join(root,'web','smart_import','vendor');
mkdirSync(build,{recursive:true});mkdirSync(dest,{recursive:true});
const manifest={name:'smart-import-local-vendor',private:true,dependencies:{'pdfjs-dist':'5.4.624','tesseract.js':'6.0.1','tesseract.js-core':'6.0.0'}};
const packageFile=join(build,'package.json');
const packageText=JSON.stringify(manifest,null,2)+'\n';
const unchanged=existsSync(packageFile)&&readFileSync(packageFile,'utf8')===packageText;
writeFileSync(packageFile,packageText);
const npmArgs=[unchanged&&existsSync(join(build,'package-lock.json'))?'ci':'install','--ignore-scripts','--no-audit','--no-fund','--omit=optional','--prefix',build];

if(process.platform==='win32')execFileSync('cmd.exe',['/d','/s','/c','npm',...npmArgs],{stdio:'inherit'});
else execFileSync('npm',npmArgs,{stdio:'inherit'});

const modules=join(build,'node_modules');
const pdf=join(modules,'pdfjs-dist');
for(const folder of ['build','cmaps','standard_fonts','wasm','iccs'])if(existsSync(join(pdf,folder)))cpSync(join(pdf,folder),join(dest,'pdf',folder),{recursive:true});
const ts=join(dest,'tesseract');mkdirSync(join(ts,'core'),{recursive:true});mkdirSync(join(ts,'lang'),{recursive:true});
for(const f of ['tesseract.min.js','worker.min.js'])copyFileSync(join(modules,'tesseract.js','dist',f),join(ts,f));
const core=join(modules,'tesseract.js-core');
for(const f of readdirSync(core))if(/\.wasm(?:\.js)?$/.test(f))copyFileSync(join(core,f),join(ts,'core',f));
for(const f of ['tesseract-core.wasm.js','tesseract-core-simd.wasm.js','tesseract-core-lstm.wasm.js','tesseract-core-simd-lstm.wasm.js'])if(!existsSync(join(ts,'core',f)))throw new Error('Missing OCR core: '+f);
for(const lang of ['eng','msa']){
  const target=join(ts,'lang',`${lang}.traineddata.gz`);
  if(existsSync(target)){const bytes=readFileSync(target);if(bytes.length>10000&&bytes[0]===31&&bytes[1]===139)continue;}
  const res=await fetch(`https://tessdata.projectnaptha.com/4.0.0/${lang}.traineddata.gz`,{signal:AbortSignal.timeout(120000)});
  if(!res.ok)throw new Error(`Could not download ${lang} language model (HTTP ${res.status})`);
  const bytes=new Uint8Array(await res.arrayBuffer());if(bytes.length<10000||bytes[0]!==31||bytes[1]!==139)throw new Error('Invalid language archive: '+lang);
  writeFileSync(target,bytes);
}
for(const [pkg,folder] of [['pdfjs-dist','pdf'],['tesseract.js','tesseract'],['tesseract.js-core','tesseract/core']]){
  for(const f of readdirSync(join(modules,pkg)))if(/^licen[cs]e/i.test(f))copyFileSync(join(modules,pkg,f),join(dest,folder,`${pkg}-${f}`));
}
// Build from the canonical modules, then create and verify PDF.js aliases.
for(const tool of ['build_smart_import.mjs','repair_smart_import_assets.mjs']) {
  execFileSync(process.execPath,[join(root,'tools',tool)],{stdio:'inherit'});
}
console.log('Smart Import assets installed and bundle verified. Keep the generated package-lock.json for reproducible builds.');
