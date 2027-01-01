/* Lightweight VM DOM test for actual inbox script; does not contact remote services. */
const fs=require('node:fs'),vm=require('node:vm'),path=require('node:path'),assert=require('node:assert/strict');
class E{
 constructor(tag='div'){this.tagName=tag;this.children=[];this.attributes={};this.hidden=false;this.disabled=false;this.open=false;this.isConnected=true;this.handlers={};this.classList={toggle(){}};this.textContent=''}
 append(...n){this.children.push(...n)} replaceChildren(){this.children=[]} setAttribute(k,v){this.attributes[k]=v} addEventListener(k,f){this.handlers[k]=f}
 querySelectorAll(t){return this.children.flatMap(c=>[...(c.tagName===t?[c]:[]),...c.querySelectorAll(t)])} focus(){} showModal(){this.open=true} close(){this.open=false;this.handlers.close?.()}
}
const code=fs.readFileSync(path.join(__dirname,'..','trade-notifications.js'),'utf8');
const ticks=()=>new Promise(r=>setImmediate(r));const ids={};
const doc={getElementById:k=>ids[k]??=new E(),createElement:t=>new E(t),addEventListener(){},hidden:false};
const win={addEventListener(){}};vm.runInNewContext(code,{window:win,document:doc,Date,Intl,Set,BigInt,setInterval(){},setTimeout:f=>setImmediate(f)});
const get=doc.getElementById,api=win.QPTradeInbox;
(async()=>{
 let opened=null; api.init({preview:true,openTrade:(id,p)=>opened=[id,p],client:()=>{throw Error('preview uses network')},login(){}});
 await ticks();assert.equal(get('qpInboxBadge').textContent,'3');get('qpInboxTrigger').onclick();await ticks();
 assert.equal(get('qpDispatchList').children.length,3);assert.equal(get('qpDispatchPanel').hidden,false);assert.match(get('qpDispatchList').children[0].children[0].children[0].textContent,/기한 초과/);assert.match(get('qpDispatchList').children[1].children[0].children[0].textContent,/임박/);assert.match(get('qpDispatchList').children[2].children[0].children[0].textContent,/시간 제외/);assert.equal(get('qpInboxList').children.length,6);get('qpInboxUnread').onclick();await ticks();assert.equal(get('qpInboxList').children.length,3);
 get('qpInboxList').querySelectorAll('button').find(b=>b.textContent==='읽음 처리').handlers.click();await ticks();await ticks();assert.equal(get('qpInboxBadge').textContent,'2');assert.equal(get('qpInboxList').children.length,2);
 get('qpInboxReadAll').onclick();await ticks();await ticks();assert.equal(get('qpInboxList').children.length,0);assert.equal(get('qpInboxBadge').hidden,true);
 get('qpInboxAll').onclick();await ticks();assert.equal(get('qpInboxList').children.length,6);
 get('qpInboxList').querySelectorAll('button')[0].handlers.click();assert.equal(opened[1],true);
 assert.equal(api.titleFor({event_code:'paid',side:'sell'})[1],'교재 사진을 제출해 주세요.');
 assert.throws(()=>api.normalizeDispatch({rows:[{}],total:1,as_of:new Date().toISOString()}));
 assert.throws(()=>api.normalize({rows:[{}],unread_count:1,latest_id:'1',next_cursor:null}));
 console.log('PASS: preview inbox count, filtering, read-one, read-all, navigation, role text and response validation');
 // Real-mode mocked server: account switch clears list and discards in-flight old-account response.
 let resolveOld,resolveOldDispatch;const response=(code='matched')=>({data:{rows:[{id:'1',trade_id:'00000000-0000-4000-8000-000000000001',side:'buy',event_code:code,book_title:'Book',created_at:new Date().toISOString(),read_at:null}],unread_count:1,latest_id:'1',next_cursor:null},error:null});
 let mode='old';const server={rpc(name){if(name==='qp_my_preview_dispatch_reminders'){if(mode==='old')return new Promise(r=>{resolveOldDispatch=r});return Promise.resolve({data:{rows:[],total:0,as_of:new Date().toISOString()},error:null})}if(mode==='old')return new Promise(r=>{resolveOld=r});return Promise.resolve({data:{rows:[],unread_count:0,latest_id:null,next_cursor:null},error:null})}};
 const live=api.init({preview:false,client:()=>server,login(){},openTrade(){}});
 live.auth('INITIAL_SESSION',{user:{id:'one'}});await ticks();get('qpInboxTrigger').onclick();await ticks();
 const old=resolveOld,oldDispatch=resolveOldDispatch;mode='new';live.auth('SIGNED_IN',{user:{id:'two'}});await ticks();await ticks();old(response());oldDispatch({data:{rows:[{trade_id:'00000000-0000-4000-8000-000000000001',book_title:'old private book',status:'due_review',remaining_seconds:null,deadline:null}],total:1,as_of:new Date().toISOString()},error:null});await ticks();assert.equal(get('qpDispatchPanel').hidden,true);assert.equal(get('qpDispatchList').children.length,0);
 assert.equal(get('qpInboxList').children.length,0);assert.equal(get('qpInboxBadge').hidden,true);
 live.auth('SIGNED_OUT',null);await ticks();assert.match(get('qpInboxStatus').textContent,/로그인하면/);
 console.log('PASS: account switch clears inbox and rejects stale response; signed-out state');
})().catch(e=>{console.error(e);process.exitCode=1});
