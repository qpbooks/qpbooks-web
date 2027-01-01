const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),vm=require('node:vm');
class E{constructor(){this.children=[];this.hidden=false;this.textContent='';this.disabled=false;this.classList={toggle(){}}}append(...c){this.children.push(...c)}replaceChildren(...c){this.children=c}}
const nodes=new Map(),get=k=>nodes.get(k)||nodes.set(k,new E()).get(k),window={};
vm.runInNewContext(fs.readFileSync(path.join(__dirname,'..','finance-audit.js'),'utf8'),{window,document:{getElementById:get,createElement:()=>new E()},Number,Date,Intl,Object,Array});
const Q=window.QPFinanceAudit,tick=()=>new Promise(r=>setImmediate(r));
(async()=>{
 assert.equal(Q.money(5000),'5,000원');assert.equal(Q.money(null),'확인 필요');
 assert.throws(()=>Q.normalize({...Q.demoResult(),test_only:false}));assert.throws(()=>Q.normalize({...Q.demoResult(),totals:{...Q.demoResult().totals,paid_event_amount:-1}}));
 const demo=Q.init({demo:true,authorized:()=>true,rpc:()=>{throw Error('network in demo')},openTrade(){}});
 demo.open();await tick();assert.equal(get('auditContent').hidden,false);assert.equal(get('auditResult').textContent,'확인 필요');assert.equal(get('auditRows').children.length,1);
 demo.clear();assert.equal(get('auditContent').hidden,true);assert.equal(get('auditRows').children.length,0);
 let authorized=true,resolve;
 const live=Q.init({demo:false,authorized:()=>authorized,rpc:()=>new Promise(r=>{resolve=r}),openTrade(){}});
 live.open();authorized=false;live.clear();resolve(Q.demoResult());await tick();assert.equal(get('auditContent').hidden,true);
 assert.equal(get('auditRows').children.length,0);
 authorized=true;live.open();resolve({...Q.demoResult(),rows:[],totals:Object.fromEntries(Object.keys(Q.demoResult().totals).map(k=>[k,0]))});await tick();
 assert.equal(get('auditResult').textContent,'검사 대상 없음');assert.equal(get('auditContent').hidden,false);
 console.log('PASS: admin demo renders warnings, zero-trade state, input checks and stale authorization response cleared');
})().catch(e=>{console.error(e);process.exitCode=1});
