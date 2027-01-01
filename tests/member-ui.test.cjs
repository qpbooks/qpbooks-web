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
// Regression: legacy general categories must not make correctly titled books unfindable.
const subjects=[
 [{category:'자격증',subCategory:'국가기술·전문자격',title:'2026 시나공 정보처리기사 필기 기출문제집',aliases:['정처기']},'정보처리기사',true],
 [{category:'자격증',subCategory:'국가기술·전문자격',title:'2026 시나공 정보처리기사 필기 기출문제집',aliases:['정처기']},'전기기사',false],
 [{category:'공무원',subCategory:'5급·7급·9급·경찰',title:'2027 9급 공무원 행정법 기출문제집',aliases:[]},'9급 공채',true],
 [{category:'공무원',subCategory:'5급·7급·9급·경찰',title:'2027 9급 공무원 행정법 기출문제집',aliases:[]},'5급 공채',false],
 [{category:'수능',subCategory:'국어·수학·영어·탐구',title:'2027 대비 시대인재 서바이벌 국어 실전모의고사',aliases:[]},'국어',true],
 [{category:'수능',subCategory:'국어·수학·영어·탐구',title:'2027 대비 시대인재 서바이벌 국어 실전모의고사',aliases:[]},'수학',false],
 [{category:'수능',subCategory:'국어·수학·영어·탐구',title:'2027 수능 수학 n제 실전편',aliases:[]},'수학',true],
 [{category:'수능',subCategory:'수학',title:'2026 김범찬 모의고사',aliases:[]},'수학',true],
 [{category:'수능',subCategory:'국어',title:'국어 자료에 수학 관련 지문 포함',aliases:[]},'수학',false],
 [{category:'자격증',subCategory:'기타',title:'정처기 필기',aliases:['정처기']},'정보처리기사',true],
 [{category:'공무원',subCategory:'5급·7급·9급·경찰',title:'2027 9급 교재',aliases:[]},'5급·7급·9급·경찰',true]
];
for(const [book,selected,expected] of subjects){
 ctx.testBook=book;ctx.testSubject=selected;
 assert.equal(run('matchesSubcategory(testBook,testSubject)'),expected,book.title+' / '+selected);
}
console.log('PASS: 11 legacy/canonical exam-subcategory filter cases');
const photoStatuses=[['not_submitted','판매자 사진 제출 대기'],['draft','사진 준비 중'],['submitted','사진 제출 완료 · QP 확인 중'],['changes_requested','사진 보완 요청'],['approved','사진 확인 완료']];
for(const [state,label] of photoStatuses){
 ctx.photoState=state;
 assert.equal(run('memberTradeStatus({...fixture,payment_status:"paid",photo_status:photoState})'),label);
}
assert.equal(run('memberTradeStatus({...fixture,payment_status:"refund_requested",photo_status:"submitted"})'),'환불 요청 · 거래 중지');
console.log('PASS: member status reflects actual photo review and payment priority');
