/* Run: node tests/admin-queue.test.cjs from repo root (no network or database writes). */
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const html=fs.readFileSync(process.argv[2]||path.join(__dirname,'..','admin.html'),'utf8');
const source=[...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)].find(m=>!m[1].includes('src='))[2];
const a=source.indexOf('function financeQueueMatches('),z=source.indexOf('async function apiLog(',a);
assert.ok(a>=0&&z>a);
const sample=[
 {id:'pending',title:'Example pending',inspection_status:'pending_photo',payment_status:'awaiting_payment',settlement_status:'not_ready'},
 {id:'refund',title:'Example refund',inspection_status:'on_hold',payment_status:'refund_requested',settlement_status:'blocked'},
 {id:'eligible',title:'Example eligible',inspection_status:'delivered',payment_status:'paid',settlement_status:'eligible'},
 {id:'recorded',title:'Example recorded',inspection_status:'delivered',payment_status:'paid',settlement_status:'recorded'},
 {id:'cancelled',title:'Example cancelled',inspection_status:'pending_photo',payment_status:'cancelled',settlement_status:'blocked'},
 ...Array.from({length:30},(_,i)=>({id:'row'+i,title:'Other',inspection_status:'received',payment_status:'paid',settlement_status:'not_ready'}))
].map((r,i)=>({...r,created_at:new Date(1700000000000+i*1000).toISOString()}));
const context=vm.createContext({demo:true,demoData:sample,copy:x=>JSON.parse(JSON.stringify(x)),demoAdminFin:r=>r,rpc:async()=>{throw new Error('unexpected live RPC')}});
vm.runInContext(source.slice(a,z),context);const run=s=>vm.runInContext(s,context);
(async()=>{
 const all=await run('apiList("","","",0)');assert.equal(all.total,35);assert.equal(all.rows.length,25);
 assert.equal(all.finance_counts.awaiting_payment,1);assert.equal(all.finance_counts.refund_requested,1);assert.equal(all.finance_counts.settlement_due,1);assert.equal(all.finance_counts.settled,1);assert.equal(all.finance_counts.total,35);
 assert.equal(all.active_counts.pending_photo||0,0);assert.equal(all.active_counts.on_hold||0,0);
 for(const [f,id] of [['awaiting_payment','pending'],['refund_requested','refund'],['settlement_due','eligible'],['settled','recorded'],['cancelled','cancelled']]){
  context.f=f;const d=await run('apiList("",f,"",0)');assert.equal(d.total,1);assert.equal(d.rows[0].id,id);
 }
 assert.equal((await run('apiList("delivered","refund_requested","",0)')).total,0);
 assert.equal((await run('apiList("","settlement_due","",1)')).rows.length,0);
 assert.equal((await run('apiList("","paid","Example",0)')).total,2);
 context.demo=false;context.rpc=async(name,args)=>({name,args});const real=await run('apiList("delivered","settlement_due","abc",2)');
 assert.equal(real.name,'qp_operator_trade_queue');assert.equal(real.args.p_finance,'settlement_due');assert.equal(real.args.p_page,2);assert.equal(real.args.p_search,'abc');
 console.log('PASS: admin finance queue filters before pagination, active counts exclude terminal/refund/unpaid, live RPC contract');
})().catch(e=>{console.error(e);process.exit(1)});
