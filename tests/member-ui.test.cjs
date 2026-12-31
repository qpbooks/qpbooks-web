/* Run: node tests/member-ui.test.cjs (from repo root).
   A minimal DOM harness tests the production inline script's rendering/finance actions.
   No browser, database, payment API, or external network calls are made. */
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),vm=require('node:vm');
class Element {
  constructor(tag='div'){this.tagName=tag.toUpperCase();this.children=[];this.dataset={};this.style={setProperty(){}};this.attributes={};this.textContent='';this.className='';this.value='';this.hidden=false;this.disabled=false;this.open=false;this.classList={contains:k=>this.className.split(' ').includes(k),add:k=>{this.className+=' '+k},remove:k=>{this.className=this.className.split(' ').filter(x=>x!==k).join(' ')},toggle:k=>{const has=this.classList.contains(k);has?this.classList.remove(k):this.classList.add(k);return !has}}}
  append(...nodes){this.children.push(...nodes)} replaceChildren(...nodes){this.children=nodes} get lastChild(){return this.children.at(-1)}
  setAttribute(k,v){this.attributes[k]=String(v)} removeAttribute(k){delete this.attributes[k]}
  addEventListener(){} querySelectorAll(){return []} contains(n){return this.children.includes(n)}
  focus(){} showModal(){this.open=true} close(){this.open=false}
}
const nodes=new Map(),get=id=>{if(!nodes.has(id))nodes.set(id,new Element());return nodes.get(id)};
const document={getElementById:get,createElement:t=>new Element(t),addEventListener(){},querySelectorAll(){return []},body:new Element('body')};
const w={addEventListener(){},matchMedia(){return {matches:true}},scrollTo(){}};
const fixture={id:'11111111-1111-4111-8111-111111111111',side:'sell',grade:'S',price:25000,inspection_status:'pending_photo',photo_status:'not_submitted',created_at:'2026-12-31T00:00:00Z',workflow_revision:0,fee_policy_revision:1,inspection_fee:0,shipping_fee:0,settled_amount:25000,settlement_status:'not_ready'};
const file=process.argv[2]||path.join(__dirname,'..','index.html');
const html=fs.readFileSync(file,'utf8'),scripts=[...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)].filter(m=>!m[1].includes('src='));
assert.equal(scripts.length,1);
const ctx=vm.createContext({window:w,document,location:{protocol:'https:',search:'',pathname:'/mypage'},URLSearchParams,URL,Blob,console,confirm:()=>true,fixture,setTimeout(){},clearTimeout(){},crypto:require('node:crypto').webcrypto});
const code=scripts[0][2].replace(/syncRoute\(\);\s*initSupabase\(\);\s*$/,'');
vm.runInContext(code,ctx);
const run=source=>vm.runInContext(source,ctx);
const flatten=node=>[node.textContent,...node.children.flatMap(flatten)].join(' ');
for(const state of ['awaiting_payment','refund_requested','refunded','cancelled']){
 const text=flatten(run(`renderOwnTradeRow({...fixture,payment_status:"${state}"},"테스트 교재")`));
 assert.doesNotMatch(text,/사진 제출 대기|사진 제출 /,state+' exposed photo action');
 if(['awaiting_payment','cancelled'].includes(state))assert.doesNotMatch(text,/QP 입고 송장 정보/);
 assert.doesNotMatch(text,/사진 확인 QP 입고 실물 검수 출고 대기 배송 중 완료/);
}
const paid=flatten(run('renderOwnTradeRow({...fixture,payment_status:"paid"},"테스트 교재")'));
assert.match(paid,/사진 제출/);assert.match(paid,/QP 입고 송장 정보/);
const buyer=flatten(run('renderOwnTradeRow({...fixture,side:"buy",payment_status:"awaiting_payment"},"테스트 교재")'));
assert.match(buyer,/테스트 결제/);assert.doesNotMatch(buyer,/판매자 사진 제출 대기/);
console.log('PASS: actual member script renders correct financial statuses and gates photo/shipping actions');
