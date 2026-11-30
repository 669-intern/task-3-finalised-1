// Offline verification and PDF.js JS-extension aliases. No user files.
import {existsSync,statSync,copyFileSync,readFileSync} from 'node:fs';
import {resolve,join,dirname} from 'node:path';
import {fileURLToPath} from 'node:url';
import {bundleSource} from './build_smart_import.mjs';
const root=resolve(dirname(fileURLToPath(import.meta.url)),'..');
const base=join(root,'web','smart_import');
const needed=['extractor.js','extractor.mjs','mapper.mjs','csv_parser.mjs','excel_parser.mjs','csv_report.mjs','visual.mjs','vendor/pdf/build/pdf.mjs','vendor/pdf/build/pdf.worker.mjs',
 'vendor/tesseract/tesseract.min.js','vendor/tesseract/worker.min.js',
 'vendor/tesseract/lang/eng.traineddata.gz','vendor/tesseract/lang/msa.traineddata.gz',
 ...['tesseract-core.wasm.js','tesseract-core-simd.wasm.js','tesseract-core-lstm.wasm.js','tesseract-core-simd-lstm.wasm.js'].map(f=>'vendor/tesseract/core/'+f)];
const missing=needed.filter(f=>!existsSync(join(base,f))||!statSync(join(base,f)).isFile()||statSync(join(base,f)).size===0);
if(missing.length){console.error('Missing local Smart Import files:\n'+missing.join('\n'));console.error('Run node tools/build_smart_import.mjs if the bundle is missing, or node tools/setup_smart_import.mjs if vendor dependencies are missing.');process.exit(1);}
const {version,result}=bundleSource();
if(readFileSync(join(base,'extractor.js'),'utf8').replace(/\r\n/g,'\n')!==result){console.error('Stale or edited extractor.js. Run node tools/build_smart_import.mjs.');process.exit(1);}
for(const lang of ['eng','msa']){
  const bytes=readFileSync(join(base,'vendor','tesseract','lang',lang+'.traineddata.gz'));
  if(bytes.length<10000||bytes[0]!==31||bytes[1]!==139)throw Error('Invalid OCR language archive: '+lang);
}
for(const name of ['pdf','pdf.worker']){
  const from=join(base,'vendor','pdf','build',name+'.mjs');
  const to=join(base,'vendor','pdf','build',name+'.js');
  copyFileSync(from,to);
  if(!readFileSync(from).equals(readFileSync(to)))throw Error('PDF.js copy check failed: '+name);
}
console.log(`Smart Import ${version}: bundle and local dependencies verified; PDF.js .js aliases created. No files downloaded.`);
