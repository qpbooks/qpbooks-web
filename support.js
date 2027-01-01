'use strict';
(() => {
const el = id => document.getElementById(id);
const make = (tag, text='', cls='')=>{const e=document.createElement(tag);e.textContent=text;if(cls)e.className=cls;return e};
const params=new URLSearchParams(location.search),demo=params.get('preview')==='1',operator=params.get('mode')==='operator';
const privacyRequest=!operator&&params.get('privacy')==='1';
const cats={catalog:'교재 등록 요청',trade:'호가·거래 문의',inspection:'검수·등급 문의',shipping:'배송·반송 문의',account:'회원·계정 문의',other:'기타'};
const pageSize=20, demoRows=operator?[{id:'demo-1',category:'catalog',subject:'2027년판 교재 등록 요청',body:'예시 교재의 최신판 등록이 가능할까요?',created_at:new Date().toISOString(),status:'pending',reply:null,replied_at:null}]:[];
let sb=null,userId=null,authorized=false,authSeq=0,listSeq=0,page=0,busy=false,replyBusy=false,pending=null;
const say=(id,text,type='')=>{el(id).textContent=text;el(id).className=type};
const fmt=t=>t?new Intl.DateTimeFormat('ko-KR',{dateStyle:'short',timeStyle:'short',timeZone:'Asia/Seoul'}).format(new Date(t)):'';
const errText=e=>e?.code==='42501'?'로그인 및 접근 권한을 확인해 주세요.':e?.code==='40001'?'이미 답변되었거나 변경되었습니다. 새로고침해 주세요.':e?.code==='22023'?'입력값을 확인해 주세요.':e?.message==='Support daily limit'?'하루 접수 한도(5건)를 초과했습니다.':'처리 결과를 확인하지 못했습니다. 새로고침 후 재시도해 주세요.';
function gate(title,text,login=false,profile=false){
 authorized=false;userId=null;listSeq++;pending=null;busy=replyBusy=false;
 el('rows').replaceChildren();el('ticketForm').reset();el('profileForm').reset();say('submitMsg','');say('profileMsg','');el('content').hidden=true;el('refresh').hidden=true;el('gate').hidden=false;el('gateTitle').textContent=title;el('gateText').textContent=text;el('loginLink').hidden=!login;el('retry').hidden=false;el('profileForm').hidden=!profile;
}
function configurePrivacyRequest(reset=false){
 const enabled=privacyRequest&&!operator;el('privacyGuide').hidden=!enabled;
 if(!enabled)return;
 el('category').value='account';
 if(reset)el('privacyType').value='개인정보 열람 요청';
 el('subject').value=el('privacyType').value;
 const body=el('body');if(body.value==='회원탈퇴를 요청합니다.'&&el('privacyType').value!=='회원탈퇴 요청')body.value='';if(el('privacyType').value==='회원탈퇴 요청'&&!body.value.trim())body.value='회원탈퇴를 요청합니다.';
 el('body').placeholder='요청하시는 내용과 관련 상황을 설명해 주세요. 민감한 개인정보는 입력하지 마세요.';
}
el('privacyType').onchange=()=>configurePrivacyRequest(false);
function ready(uid){userId=uid;authorized=true;el('gate').hidden=true;el('content').hidden=false;el('refresh').hidden=false;el('composePanel').hidden=operator;el('content').querySelector('.layout').classList.toggle('operator',operator);page=0;if(!operator&&params.get('category')==='catalog')el('category').value='catalog';if(privacyRequest)configurePrivacyRequest(true);el('send').disabled=false;for(const id of ['category','subject','body','privacyType'])el(id).disabled=false;if(privacyRequest)el('category').disabled=true;load()}
async function rpc(name,args){const {data,error}=await sb.rpc(name,args);if(error)throw error;return data}
async function checkAuth(){
 const seq=++authSeq;
 if(demo){ready('demo');return}
 if(!sb){gate('연결할 수 없습니다','인터넷 연결을 확인하고 다시 시도해 주세요.');return}
 try{
  const {data,error}=await sb.auth.getUser();
  if(seq!==authSeq)return;
  if(error||!data?.user||!data.user.email_confirmed_at){gate('이메일 인증된 회원만 이용할 수 있습니다','로그인 또는 이메일 인증을 완료한 후 다시 열어 주세요.',true);return}
  if(operator){const ok=await rpc('qp_is_operator',{});if(seq!==authSeq)return;if(ok!==true){gate('접근 권한이 없습니다','지정된 운영자만 문의 답변을 등록할 수 있습니다.',true);return}}
  else{const {data:p,error:e}=await sb.from('profiles').select('id').eq('id',data.user.id).maybeSingle();if(seq!==authSeq)return;if(e)throw e;if(!p){gate('회원 정보 등록','문의 접수에 사용할 닉네임을 등록해 주세요.',false,true);return}}
  if(authorized&&userId===data.user.id)return;
  ready(data.user.id)
 }catch(e){if(seq===authSeq)gate('연결 확인 실패','다시 확인해 주세요.',true)}
}
async function init(){
 if(demo){el('demoBanner').hidden=false;await checkAuth();return}
 try{
  if(!window.supabase)await new Promise((resolve,reject)=>{const s=document.createElement('script');s.src='https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2';s.onload=resolve;s.onerror=reject;document.head.append(s)});
  if(!sb){sb=window.supabase.createClient('https://nkcfjzshvchanjdsgmgl.supabase.co','sb_publishable_YmAzoN96_Wp-Xu_e2RG_Gw_QV43KT8D');
   sb.auth.onAuthStateChange((event,session)=>{
    if(event==='SIGNED_OUT'||(authorized&&session?.user?.id!==userId)){++authSeq;gate('로그인 상태가 변경되었습니다','새 계정으로 다시 확인해 주세요.',true)}
    if(['SIGNED_OUT','SIGNED_IN','USER_UPDATED'].includes(event)&&(!authorized||event==='USER_UPDATED'))setTimeout(checkAuth,0)
   });
  }await checkAuth()
 }catch(e){gate('연결 확인 실패','인터넷 연결을 확인하고 다시 시도해 주세요.')}
}
function listDemo(status,category,p){const scope=demoRows.filter(t=>!category||t.category===category),filtered=scope.filter(t=>!status||t.status===status);return {total:filtered.length,pending:scope.filter(t=>t.status==='pending').length,rows:filtered.slice(p*pageSize,(p+1)*pageSize)}}
function validRow(r){return r&&typeof r.id==='string'&&Object.hasOwn(cats,r.category)&&typeof r.subject==='string'&&typeof r.body==='string'&&['pending','answered'].includes(r.status)}
async function load(){
 if(!authorized)return;
 const seq=++listSeq,owner=userId,status=el('filterStatus').value||null,category=el('filterCategory').value||null,target=page;
 el('rows').replaceChildren();say('listMsg','조회 중…','muted');el('prev').disabled=el('next').disabled=true;
 try{
  const data=demo?listDemo(status,category,target):await rpc('qp_list_support_tickets',{p_operator:operator,p_status:status,p_category:category,p_page:target});
  if(seq!==listSeq||!authorized||owner!==userId)return;
  if(!Array.isArray(data?.rows)||!data.rows.every(validRow)||!Number.isSafeInteger(data.total)||!Number.isSafeInteger(data.pending))throw Error('Invalid list');
  el('summary').textContent='대기 '+data.pending+'건 · 전체 '+data.total+'건';
  if(target>0&&!data.rows.length){page--;load();return}
  say('listMsg',data.rows.length?'':'접수된 문의가 없습니다.','muted');
  for(const t of data.rows)el('rows').append(renderTicket(t));
  el('page').textContent=(target+1)+' 페이지';el('prev').disabled=target===0;el('next').disabled=(target+1)*pageSize>=data.total
 }catch(e){if(seq===listSeq&&authorized)say('listMsg',errText(e),'error')}
}
function renderTicket(t){
 const details=make('details','','ticket'),summary=make('summary'),head=make('div','','ticket-head');
 head.append(make('strong',t.subject),make('span',t.status==='pending'?'답변 대기':'답변 완료','chip'+(t.status==='answered'?' done':'')));
 summary.append(head,make('span',cats[t.category]+' · '+fmt(t.created_at),'muted small'));details.append(summary,make('div',t.body,'ticket-body'));
 if(t.status==='answered'){
  const answer=make('div','','answer');answer.append(make('b','QP 답변 · '+fmt(t.replied_at)),make('span',t.reply||''));details.append(answer)
 }else if(operator){
  const form=make('form'),label=make('label','운영자 답변'),input=make('textarea'),button=make('button','답변 등록','primary'),msg=make('p');input.required=true;input.minLength=2;input.maxLength=1500;input.rows=4;input.placeholder='내용을 확인한 후 답변을 입력하세요.';label.append(input);msg.setAttribute('role','status');button.type='submit';form.append(label,make('p','답변은 회원에게 공개되며 등록 후 수정할 수 없습니다. 개인정보나 결제 정보를 기재하지 마세요.','muted small'),button,msg);details.append(form);
  form.onsubmit=async e=>{
   e.preventDefault();if(replyBusy||!authorized||!operator)return;const reply=input.value.trim();if(reply.length<2){msg.textContent='두 글자 이상 입력하세요.';return}if(!confirm('이 답변을 회원에게 등록할까요?'))return;
   const owner=userId,seq=authSeq;replyBusy=true;button.disabled=true;input.disabled=true;
   try{if(demo){t.reply=reply;t.status='answered';t.replied_at=new Date().toISOString()}else await rpc('qp_reply_support_ticket',{p_id:t.id,p_reply:reply});
    if(authorized&&owner===userId&&seq===authSeq){await load()}
   }catch(e){if(authorized&&owner===userId&&seq===authSeq){msg.textContent=errText(e);msg.className='error'}}
   finally{if(owner===userId&&seq===authSeq){replyBusy=false;button.disabled=false;input.disabled=false}}
  }
 }
 return details
}
el('ticketForm').onsubmit=async e=>{
 e.preventDefault();if(!authorized||busy||operator)return;
 const category=el('category').value,subject=el('subject').value.trim(),body=el('body').value.trim(),key=JSON.stringify([category,subject,body]);
 if(!Object.hasOwn(cats,category)||subject.length<2||body.length<5){say('submitMsg','제목 2자, 내용 5자 이상 입력해 주세요.','error');return}
 if(!pending||pending.key!==key)pending={key,id:crypto.randomUUID()};
 const owner=userId,seq=authSeq;busy=true;el('send').disabled=true;for(const id of ['category','subject','body','privacyType'])el(id).disabled=true;say('submitMsg','접수 중…');
 try{
  if(demo){if(demoRows.length>=5)throw {message:'Support daily limit'};demoRows.unshift({id:pending.id,category,subject,body,created_at:new Date().toISOString(),status:'pending',reply:null,replied_at:null})}
  else await rpc('qp_create_support_ticket',{p_request_id:pending.id,p_category:category,p_subject:subject,p_body:body});
  if(!authorized||owner!==userId||seq!==authSeq)return;
  pending=null;el('ticketForm').reset();if(privacyRequest)configurePrivacyRequest(true);el('filterStatus').value=el('filterCategory').value='';page=0;say('submitMsg','접수되었습니다. 문의 내역에서 답변을 확인할 수 있습니다.','success');await load()
 }catch(e){if(authorized&&owner===userId&&seq===authSeq)say('submitMsg',errText(e),'error')}
 finally{if(owner===userId&&seq===authSeq){busy=false;el('send').disabled=false;for(const id of ['category','subject','body','privacyType'])el(id).disabled=false;if(privacyRequest)el('category').disabled=true}}
};
el('profileForm').onsubmit=async e=>{
 e.preventDefault();const seq=authSeq,button=el('profileForm').querySelector('button');button.disabled=true;
 try{const nickname=el('nickname').value.trim();if(nickname.length<2||nickname.length>20)throw Error('Invalid nickname');const {data,error}=await sb.auth.getUser();if(error||!data?.user?.email_confirmed_at||seq!==authSeq)throw Error('Verification required');
 const {error:writeError}=await sb.from('profiles').insert({id:data.user.id,nickname});if(writeError)throw writeError;await checkAuth()
 }catch(e){if(seq===authSeq)say('profileMsg',e?.code==='23505'?'사용 중인 닉네임입니다. 다른 닉네임으로 시도하거나 다시 확인해 주세요.':'회원 정보 등록에 실패했습니다.','error')}finally{button.disabled=false}
};
for(const id of ['filterStatus','filterCategory'])el(id).onchange=()=>{page=0;load()};
el('refresh').onclick=()=>load();el('prev').onclick=()=>{if(page>0){page--;load()}};el('next').onclick=()=>{page++;load()};el('retry').onclick=()=>init();
if(operator){document.title='문의 관리 | 큐피북스';el('title').textContent='문의 관리';el('subtitle').textContent='접수된 요청을 확인하고 회원에게 답변합니다.';el('queueTitle').textContent='문의 처리 대기열';el('filterStatus').value='pending';el('backLink').textContent='관리자 페이지';el('backLink').href='/admin.html'+(demo?'?preview=1':'')}
else if(demo){el('backLink').href='/mypage?preview=1'}
if(privacyRequest){document.title='개인정보 요청 | 큐피북스';el('title').textContent='개인정보·회원탈퇴 요청';el('subtitle').textContent='권리행사 요청을 안전하게 접수하고 본인의 답변 내역을 확인할 수 있습니다.'}
init();
})();
