// Expose the existing AudioBox test helpers in memory only, without editing the reference checkout.
import {createRequire} from 'node:module';
import {readFile, writeFile, mkdir} from 'node:fs/promises';
import {resolve, join} from 'node:path';
import {pathToFileURL} from 'node:url';
import {execFileSync} from 'node:child_process';

const root = resolve(process.argv[2]);
const out = resolve('build/p1');
await mkdir(out, {recursive:true});
const require = createRequire(join(root,'package.json'));
const {chromium} = require('playwright');
const harness = join(root, 'test/browser');
const {startServer} = await import(pathToFileURL(join(harness,'server.mjs')));
const source = await readFile(join(harness,'measure.js'),'utf8');
const browser = await chromium.launch();
const server = await startServer();
try {
  const page = await browser.newPage();
  await page.goto(server.origin+'/test/browser/measure-page.html');
  await page.waitForFunction(() => window.PipoToyMasterPresets && window.__audioboxMeasure);
  await page.addScriptTag({content:source.replace('const SR = 48000;',
    'const SR = 48000; global.ref = {makeSource,renderPreset,modules};')});
  const meta = await page.evaluate(() => {
    const {Presets} = ref.modules();
    window.inputPCM = ref.makeSource();
    return Presets.MASTER_PRESETS;
  });
  for (const [key,value] of Object.entries({bass:6,warmth:4,clarity:6,width:150,loudness:6,harshness:80})) {
    meta['only-'+key] = {...meta.neutral,[key]:value};
  }
  await writeFile(join(out,'presets.json'),JSON.stringify(meta,null,2));
  const jobs = [['source',null,null]];
  for (const engine of ['standard-v1','super-v1']) {
    for (const [id,settings] of Object.entries(meta)) jobs.push([engine+'-'+id,engine,settings]);
  }
  for (const [name,engine,settings] of jobs) {
    const encoded = await page.evaluate(async ({engine,settings}) => {
      const b = engine ? await ref.renderPreset(inputPCM,settings,engine) : inputPCM;
      const pcm = new Float32Array(b.length*2);
      for(let c=0;c<2;c++) b.getChannelData(c).forEach((v,i)=>pcm[2*i+c]=v);
      const bytes=new Uint8Array(pcm.buffer);
      let str='';
      for(let i=0;i<bytes.length;i+=16384) str+=String.fromCharCode(...bytes.subarray(i,i+16384));
      return btoa(str);
    },{engine,settings});
    if(!/^[a-z0-9_-]+$/i.test(name)) throw Error(name);
    execFileSync('ffmpeg',['-v','error','-y','-f','f32le','-ar','48000','-ac','2','-i','pipe:0',
      '-c:a','pcm_f32le',join(out,name+'.wav')],{input:Buffer.from(encoded,'base64')});
    console.log(name);
  }
} finally { await browser.close(); await server.close(); }
