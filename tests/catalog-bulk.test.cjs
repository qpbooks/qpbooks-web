/* Run from repository root: node tests/catalog-bulk.test.cjs */
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,'..','admin.html'),'utf8');
const admin=[...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)].find(m=>!m[1].includes('src='))[2];
const start=admin.indexOf('function catalogValidate(b)'),end=admin.indexOf('async function apiCatalogList',start);
const a=admin.indexOf('/* Bounded CSV/Excel import:'),z=admin.indexOf('// Logistics information',a);
assert.ok(start>=0&&end>start&&a>=0&&z>a);
const nodes=new Map(),calls=[];let mode='normal';
class E{constructor(id){this.id=id;this.value='';this.checked=false;this.hidden=false;this.disabled=false;this.children=[];this.textContent='';this.open=false;this.files=[];}append(...x){this.children.push(...x)}replaceChildren(...x){this.children=x}addEventListener(){}showModal(){this.open=true}close(){this.open=false}remove(){} click(){}}
const get=id=>nodes.has(id)?nodes.get(id):(nodes.set(id,new E(id)),nodes.get(id));
const harness=`
const catalogCategories=['수능','공무원','국가고시','자격증'],coverPathPattern=/^[a-f0-9-]+[.]jpg$/;
const $=get,el=(tag,cls,text)=>{const e=new E(tag);e.className=cls||'';e.textContent=text||'';return e};
let authorized=true,demo=false,bookBusy=false,bookFileBusy=false,catalogPage=0;
let catalogDemoRows=[];
async function loadCatalog(){calls.push({name:'loadCatalog'})}
async function apiCatalogSave(){throw Error('not used in live mode')}
`;
const ctx=vm.createContext({get,E,calls,TextEncoder,TextDecoder,Blob,URL,console,setTimeout(){},rpc:async(name,args)=>{
 calls.push({name,args});
 if(name==='qp_operator_catalog_duplicate_checks')return args.p_books.map(b=>b.title==='기존 교재');
 if(name==='qp_operator_catalog_import_batch'){if(mode==='fail')throw Error('network');return args.p_books.map(b=>b.title==='DB 중복'?{status:'duplicate'}:{status:'saved',id:'mock-'+b.title})}
 throw Error('Unexpected RPC '+name);
}});
vm.runInContext(harness+admin.slice(start,end)+admin.slice(a,z),ctx);
const run=s=>vm.runInContext(s,ctx);
const header='교재명,카테고리,세부 분류,대비 연도,교재 유형,출판사·학원,강사·저자,검색 별칭';
const row='"수학, 실전 N제",수능,수학,2027 대비,N제,테스트출판사,편집부,"N제,실전"';
function parse(s){ctx.input=s;return run('parseCatalogCsv(input)')}
(async()=>{
 let rows=parse('\uFEFF'+header+'\r\n'+row+'\r\n\r\n'+row+'\n빈강사,수능,국어,2027,기출,출판사,,');
 assert.equal(rows[0].status,'ready');assert.equal(rows[0].line,2);assert.equal(rows[0].value.year_tag,'2027');assert.equal(rows[0].value.catalog_visible,false);assert.equal(rows[0].value.cover_path,null);assert.equal(rows[0].value.aliases.length,2);
 assert.equal(rows[1].status,'duplicate');assert.equal(rows[1].line,4);assert.equal(rows[2].status,'invalid');assert.match(rows[2].message,/강사·저자/);
 const tsv=header.replace(/,/g,'\t')+'\n'+'TSV 교재\t자격증\t정보처리기사\t2027\t기출\t출판사\t편집부\t';
 assert.equal(parse(tsv)[0].value.category,'자격증');
 const multi=parse(header+'\n"제목\n두 번째 줄",수능,수학,2027,기출,출판사,편집부,\n'+row);assert.equal(multi[0].line,2);assert.equal(multi[1].line,4);
 assert.throws(()=>parse(header+'\n"bad'),/따옴표/);assert.throws(()=>parse(header+'\n'+Array(501).fill(row).join('\n')),/최대/);assert.throws(()=>parse(header+'\n'+'a\u0000b'),/인코딩/);
 ctx.buf=Uint8Array.from(Buffer.concat([Buffer.from([255,254]),Buffer.from(tsv,'utf16le')])).buffer;assert.equal(run('parseCatalogCsv(decodeCatalogFile(buf))[0].value.title'),'TSV 교재');
 // EUC-KR bytes for '수능': C1F6? use known Korean bytes from Node-independent fixture (수=BCF6, 능=B4C9).
 ctx.buf=Uint8Array.from([0xbc,0xf6,0xb4,0xc9]).buffer;assert.equal(run('decodeCatalogFile(buf)'),'수능');
 const formula=parse(header+'\n=1+1,수능,수학,2027,기출,출판사,편집부,');ctx.formula=formula;assert.match(run('makeBulkReport(formula)'),/"'=1\+1"/);
 // End-to-end UI harness: one duplicate check for 52 candidate rows; 25 + 25 + 1 insert requests.
 const generated=Array.from({length:52},(_,i)=>[(i===0?'기존 교재':i===1?'DB 중복':'테스트-'+i),'수능','수학','2027','기출','출판사','편집부',''].join(',')).join('\n');
 run('openBulk()');get('bulkMode').value='paste';get('bulkMode').onchange();get('bulkPaste').value=header+'\n'+generated;get('bulkPaste').oninput();
 await get('bulkCheck').onclick();assert.equal(calls.filter(c=>c.name==='qp_operator_catalog_duplicate_checks').length,1);assert.equal(run('bulkRows.filter(r=>r.status==="ready").length'),51);
 assert.equal(get('bulkCommit').disabled,true);get('bulkConfirm').checked=true;get('bulkConfirm').onchange();assert.equal(get('bulkCommit').disabled,false);
 await get('bulkCommit').onclick();assert.deepEqual(calls.filter(c=>c.name==='qp_operator_catalog_import_batch').map(c=>c.args.p_books.length),[25,25,1]);assert.equal(run('bulkRows.filter(r=>r.status==="saved").length'),50);assert.equal(run('bulkRows.filter(r=>r.status==="duplicate").length'),2);
 get('bulkResultFilter').value='duplicate';get('bulkResultFilter').onchange();assert.equal(get('bulkRows').children.length,2);
 // A failed request marks only that batch uncertain, later rows unprocessed; no blind retries.
 run('resetBulk()');get('bulkMode').value='paste';get('bulkMode').onchange();get('bulkPaste').value=header+'\n'+generated;await get('bulkCheck').onclick();get('bulkConfirm').checked=true;mode='fail';
 await get('bulkCommit').onclick();assert.equal(run('bulkRows.filter(r=>r.status==="unknown").length'),25);assert.equal(run('bulkRows.filter(r=>r.status==="failed").length'),26);assert.equal(get('bulkCommit').disabled,true);
 console.log('PASS: CSV/TSV/UTF-16/CP949, source rows, precise validation, formula-safe report, 25-book batches, filtered results, uncertain network response handling.');
})().catch(e=>{console.error(e);process.exitCode=1});
