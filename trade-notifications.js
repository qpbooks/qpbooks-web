/* Member-only preview trade alerts. This script receives no other member's details. */
(function(){
'use strict';
const words={
 matched:['테스트 거래가 체결되었습니다','테스트 결제 및 배송 정보를 확인해 주세요.','구매자의 테스트 결제를 기다려 주세요.'],
 paid:['테스트 결제가 기록되었습니다','판매자의 교재 사진 접수를 기다려 주세요.','교재 사진을 제출해 주세요.'],
 cancelled:['미결제 테스트 거래가 취소되었습니다','거래 상세에서 취소 기록을 확인하세요.'],
 photo_submitted:['교재 사진이 접수되었습니다','QP의 사진 확인을 기다려 주세요.'],
 photo_approved:['교재 사진이 승인되었습니다','QP 입고를 기다려 주세요.','발송 안내를 확인하고 입고 송장 정보를 등록해 주세요.'],
 photo_wait:['교재 사진 보완이 요청되었습니다','판매자가 사진을 다시 제출하면 QP에서 확인합니다.'],
 photo_changes:['교재 사진 보완이 필요합니다','새 사진 제출을 위해 거래 내역을 확인해 주세요.'],
 dispatch_confirmed:['테스트 발송 확인이 기록되었습니다','QP 입고 확인을 기다려 주세요.'],
 dispatch_correction:['테스트 발송 기록이 정정되었습니다','거래 상세에서 현재 상태를 확인하세요.'],
 dispatch_exempt:['발송 지연 검토에서 예외 처리되었습니다','테스트 처리 결과입니다.'],
 dispatch_reopened:['발송 지연 검토가 다시 열렸습니다','테스트 거래 상태를 확인해 주세요.'],
 dispatch_warning:['테스트 발송 지연 경고가 기록되었습니다','실제 이용 제한이나 제재가 적용된 것은 아닙니다.'],
 warning_reversed:['테스트 발송 경고가 철회되었습니다','테스트 예외 처리 결과를 확인해 주세요.'],
 received:['QP 입고 확인이 기록되었습니다','교재 검수 결과를 기다려 주세요.'],
 inspecting:['교재 검수가 시작되었습니다','QP의 검수 결과를 기다려 주세요.'],
 inspection_passed:['교재 검수를 통과했습니다','다음 단계의 테스트 배송 기록을 기다려 주세요.'],
 inspection_rejected:['교재 검수 불합격이 기록되었습니다','테스트 환불 및 반송 처리 상태를 확인하세요.'],
 rejection_withdrawn:['검수 불합격 기록이 철회되었습니다','현재 거래 상태를 확인하세요.'],
 hold:['거래 검토가 필요합니다','QP가 확인 중입니다. 거래 상세에서 진행 상태를 확인하세요.'],
 resume:['거래 진행이 재개되었습니다','거래 상세에서 현재 단계를 확인하세요.'],
 shipped:['구매자 발송 기록이 등록되었습니다','테스트 배송 정보를 확인해 주세요.','구매자에게 전달되는 테스트 배송 단계입니다.'],
 delivered:['배송 완료가 기록되었습니다','테스트 배송 완료 상태를 확인하세요.','테스트 정산 상태를 확인해 주세요.'],
 refund_requested:['테스트 환불 요청이 등록되었습니다','QP의 확인 결과를 기다려 주세요.'],
 refund_rejected:['테스트 환불 요청이 반려되었습니다','거래 상세에서 현재 상태를 확인하세요.'],
 refunded:['테스트 환불이 기록되었습니다','실제 환불이나 송금은 발생하지 않았습니다.'],
 settled:['테스트 정산 완료가 기록되었습니다','실제 송금은 발생하지 않았습니다. 거래 내역에서 확인하세요.'],
 return_sent:['테스트 반송 기록이 등록되었습니다','실제 택배 발송은 발생하지 않았습니다.'],
 return_complete:['테스트 반송 완료가 기록되었습니다','테스트 예외 처리 결과를 확인하세요.']
};
const fallback=['거래 상태가 변경되었습니다','거래 상세에서 현재 상태를 확인하세요.'];
const idOk=x=>typeof x==='string'&&/^[1-9]\d{0,18}$/.test(x);
const uuidOk=x=>typeof x==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(x);
const titleFor=r=>{const message=Object.prototype.hasOwnProperty.call(words,r.event_code)?words[r.event_code]:fallback;return [message[0],r.side==='sell'&&message[2]?message[2]:message[1]]};
function normalize(d){
 if(!d||!Array.isArray(d.rows)||d.rows.length>20||!Number.isSafeInteger(d.unread_count)||d.unread_count<0||!(d.latest_id===null||idOk(d.latest_id))||!(d.next_cursor===null||idOk(d.next_cursor)))throw Error('invalid notification response');
 const seen=new Set();
 for(const r of d.rows){if(!r||!idOk(r.id)||seen.has(r.id)||!uuidOk(r.trade_id)||!['buy','sell'].includes(r.side)||typeof r.event_code!=='string'||typeof r.book_title!=='string'||!Number.isFinite(Date.parse(r.created_at))||(r.read_at!==null&&!Number.isFinite(Date.parse(r.read_at))))throw Error('invalid notification row');seen.add(r.id)}
 return d;
}
const dispatchLabels={
 counting:'발송 기한 진행 중',tracking_only:'송장 등록 · 접수 확인 대기',photo_wait:'QP 사진 검토 중 · 시간 제외',
 due_review:'발송 기한 초과 · 확인 필요',late_acceptance:'기한 이후 접수 · 확인 필요',
 tracking_changed:'송장 변경 · 재확인 필요',hold:'거래 보류 · QP 확인 중'
};
const dispatchClock=new Intl.DateTimeFormat('ko-KR',{timeZone:'Asia/Seoul',year:'numeric',month:'2-digit',day:'2-digit',hour:'2-digit',minute:'2-digit',hour12:false});
function normalizeDispatch(d){
 if(!d||!Array.isArray(d.rows)||d.rows.length>5||!Number.isSafeInteger(d.total)||d.total<d.rows.length||!Number.isFinite(Date.parse(d.as_of)))throw Error('invalid dispatch summary');
 const seen=new Set();
 for(const r of d.rows){
  if(!r||!uuidOk(r.trade_id)||seen.has(r.trade_id)||typeof r.book_title!=='string'||!Object.hasOwn(dispatchLabels,r.status))throw Error('invalid dispatch reminder');
  const counting=['counting','tracking_only','photo_wait'].includes(r.status);
  if(counting?(!Number.isSafeInteger(r.remaining_seconds)||r.remaining_seconds<0||r.remaining_seconds>172800):r.remaining_seconds!==null)throw Error('invalid remaining time');
  if(r.deadline!==null&&(!['counting','tracking_only'].includes(r.status)||!Number.isFinite(Date.parse(r.deadline))))throw Error('invalid deadline');
  seen.add(r.trade_id);
 }
 return d;
}
function dispatchPresentation(r){
 const running=['counting','tracking_only'].includes(r.status),review=['due_review','late_acceptance','tracking_changed'].includes(r.status);
 const urgent=running&&r.remaining_seconds<=43200;
 const m=Math.ceil((r.remaining_seconds||0)/60),duration=m>=60?Math.floor(m/60)+'시간 '+m%60+'분':m+'분';
 return {tone:review?'overdue':urgent?'urgent':'',title:urgent?'발송 기한 임박 · '+dispatchLabels[r.status]:dispatchLabels[r.status],
  detail:running?(r.deadline?'예상 기한 '+dispatchClock.format(new Date(r.deadline))+' (한국시간) · ':'')+'남은 기준 시간 '+duration:
  r.status==='photo_wait'?'QP 확인 시간은 제외됩니다. 남은 기준 시간 '+duration:
  review?'QP가 실제 접수 및 예외 사유를 확인합니다. 자동 제재는 없습니다.':'현재 거래 상태를 확인해 주세요.'};
}
function init(opts){
 const $=id=>document.getElementById(id), dialog=$('qpInbox'), list=$('qpInboxList'), status=$('qpInboxStatus');
 const all=$('qpInboxAll'), unread=$('qpInboxUnread'), refresh=$('qpInboxRefresh'), readAll=$('qpInboxReadAll'), more=$('qpInboxMore'), login=$('qpInboxLogin'), badge=$('qpInboxBadge'), trigger=$('qpInboxTrigger');
 const dispatchPanel=$('qpDispatchPanel'),dispatchList=$('qpDispatchList'),dispatchStatus=$('qpDispatchStatus'),dispatchCount=$('qpDispatchCount'),dispatchMore=$('qpDispatchMore');
 let dispatchSeq=0,dispatchBusy=false;
 let owner=null,ready=opts.preview,filter=false,rows=[],cursor=null,latest=null,count=0,seq=0,loading=false,writing=false,known=false,failed=false,requestBadge=0,openFrom=null;
 const now=Date.now(), demo=opts.preview?[['6','sell','photo_changes','2027 수능 대비 실전모의고사'],['5','buy','shipped','2027 기출문제집'],['4','sell','settled','2027 정보처리기사 필기'],['3','buy','inspection_passed','2027 한국사능력검정시험'],['2','sell','paid','2027 수능 대비 실전모의고사'],['1','buy','matched','2027 기출문제집']].map((x,i)=>({id:x[0],side:x[1],event_code:x[2],book_title:x[3],trade_id:'00000000-0000-4000-8000-00000000000'+x[0],created_at:new Date(now-i*3600000).toISOString(),read_at:i>=3?new Date(now).toISOString():null})):[];
 const hasAccess=()=>opts.preview||!!owner;
 const current=()=>opts.preview?'demo':owner;
 const node=(tag,cls,content)=>{const e=document.createElement(tag);if(cls)e.className=cls;if(content!=null)e.textContent=content;return e};
 const demoDispatch=()=>({as_of:new Date().toISOString(),total:3,rows:[
  {trade_id:'00000000-0000-4000-8000-000000000006',book_title:'2027 수능 대비 실전모의고사',status:'due_review',remaining_seconds:null,deadline:null},
  {trade_id:'00000000-0000-4000-8000-000000000002',book_title:'2027 행정법총론',status:'counting',remaining_seconds:28800,deadline:new Date(Date.now()+72*3600000).toISOString()},
  {trade_id:'00000000-0000-4000-8000-000000000004',book_title:'2027 한국사능력검정시험',status:'photo_wait',remaining_seconds:129600,deadline:null}
 ]});
 function clearDispatch(){dispatchSeq++;dispatchBusy=false;dispatchPanel.hidden=true;dispatchList.replaceChildren();dispatchStatus.textContent='';dispatchCount.textContent='';dispatchMore.hidden=true}
 async function refreshDispatch(){
  if(!dialog.open||!hasAccess()||document.hidden||dispatchBusy)return;
  const ticket=++dispatchSeq,who=current();dispatchBusy=true;
  try{
   let d;
   if(opts.preview)d=demoDispatch();
   else{const {data,error}=await opts.client().rpc('qp_my_preview_dispatch_reminders');if(error)throw error;d=data}
   d=normalizeDispatch(d);
   if(ticket!==dispatchSeq||who!==current()||!dialog.open)return;
   dispatchList.replaceChildren();dispatchPanel.hidden=d.total===0;dispatchCount.textContent=d.total+'건';
   dispatchStatus.textContent=d.total?'확인 시각 '+dispatchClock.format(new Date(d.as_of))+' (한국시간)':'';
   dispatchMore.hidden=d.total<=d.rows.length;
   for(const r of d.rows){
    const view=dispatchPresentation(r),row=node('li','qp-dispatch-row '+view.tone),copy=node('div');
    copy.append(node('strong','',view.title),node('p','qp-dispatch-title',r.book_title),node('p','',view.detail));
    const go=node('button','','거래 보기');go.type='button';go.addEventListener('click',()=>openTrade(r));row.append(copy,go);dispatchList.append(row);
   }
  }catch(e){
   if(ticket!==dispatchSeq||who!==current()||!dialog.open)return;
   dispatchPanel.hidden=false;dispatchList.replaceChildren();dispatchMore.hidden=true;dispatchCount.textContent='';
   dispatchStatus.textContent=e?.code==='42501'?'이메일 인증 후 발송 기한을 확인할 수 있습니다.':'발송 기한을 확인하지 못했습니다. 새로고침해 주세요.';
  }finally{if(ticket===dispatchSeq)dispatchBusy=false}
 }
 function setStatus(message='',error=false){status.textContent=message;status.classList.toggle('error',error)}
 function paintBadge(n){count=n;badge.hidden=!n;badge.textContent=n>99?'99+':String(n);trigger.setAttribute('aria-label',n?'거래 알림, 안 읽은 알림 '+n+'개':'거래 알림')}
 function controls(){
  const access=hasAccess(),busy=loading||writing;
  all.disabled=unread.disabled=!access||busy;
  refresh.disabled=!access||busy;readAll.disabled=!access||busy||!known||!latest||count===0||failed;
  more.hidden=!access||!cursor||failed;more.disabled=busy;
  login.hidden=access||!ready;
  $('qpInboxFooter').hidden=more.hidden&&login.hidden;
  all.setAttribute('aria-pressed',String(!filter));unread.setAttribute('aria-pressed',String(filter));
  list.querySelectorAll('button').forEach(b=>b.disabled=busy);
 }
 function reset(){clearDispatch();seq++;requestBadge++;rows=[];cursor=null;latest=null;loading=writing=known=failed=false;filter=false;list.replaceChildren();paintBadge(0);setStatus();controls()}
 function paint(){
  list.replaceChildren();
  const fmt=new Intl.DateTimeFormat('ko-KR',{timeZone:'Asia/Seoul',month:'2-digit',day:'2-digit',hour:'2-digit',minute:'2-digit',hour12:false});
  for(const r of rows){
   const row=node('li','qp-inbox-row'+(r.read_at?'':' unread')),dot=node('span','qp-inbox-dot');dot.setAttribute('aria-hidden','true');
   const box=node('div'),top=node('div','qp-inbox-row-top');
   top.append(node('span','qp-inbox-role',(r.side==='buy'?'구매':'판매')+(r.read_at?' · 읽음':' · 안 읽음')));
   const time=node('time','qp-inbox-time',fmt.format(new Date(r.created_at)));time.dateTime=r.created_at;top.append(time);
   const msg=titleFor(r); box.append(top,node('h3','',msg[0]),node('p','qp-inbox-book',r.book_title),node('p','qp-inbox-message',msg[1]));
   const actions=node('div','qp-inbox-row-actions'),go=node('button','',opts.preview?'거래 체험 보기':'거래 내역 보기');go.type='button';go.addEventListener('click',()=>openTrade(r));actions.append(go);
   if(!r.read_at){const mark=node('button','qp-inbox-read','읽음 처리');mark.type='button';mark.addEventListener('click',()=>markRead(r.id));actions.append(mark)}
   box.append(actions);row.append(dot,box);list.append(row);
  }
  controls();
 }
 function demoGet(before,onlyUnread){const found=demo.filter(r=>(!before||BigInt(r.id)<BigInt(before))&&(!onlyUnread||!r.read_at));return {rows:found.slice(0,20).map(r=>({...r})),unread_count:demo.filter(r=>!r.read_at).length,latest_id:demo[0]?.id||null,next_cursor:found.length>20?found[19].id:null}}
 async function get(before=null,onlyUnread=false){if(opts.preview)return demoGet(before,onlyUnread);const {data,error}=await opts.client().rpc('qp_my_trade_notifications',{p_before:before,p_unread_only:onlyUnread});if(error)throw error;return normalize(data)}
 async function fetchList(append=false){
  if(!dialog.open||loading||writing)return;
  if(!hasAccess()){setStatus(ready?'로그인하면 내 거래 알림을 확인할 수 있습니다.':'로그인 상태를 확인하는 중입니다.');controls();return}
  const who=current(),ticket=++seq;requestBadge++;loading=true;failed=false;
  if(!append){rows=[];cursor=null;list.replaceChildren();known=false}
  setStatus('알림을 불러오는 중…');controls();
  try{
   const d=await get(append?cursor:null,filter);
   if(ticket!==seq||who!==current()||!dialog.open)return;
   rows=append?[...rows,...d.rows.filter(r=>!rows.some(x=>x.id===r.id))]:d.rows;cursor=d.next_cursor;latest=d.latest_id;known=true;paintBadge(d.unread_count);paint();
   setStatus(rows.length?'':filter?'안 읽은 알림이 없습니다.':'아직 거래 알림이 없습니다. 거래가 체결되면 이곳에 표시됩니다.');
  }catch(e){if(ticket!==seq||who!==current())return;failed=true;setStatus(e?.code==='42501'?'이메일 인증과 회원 정보 등록을 완료한 뒤 이용해 주세요.':'알림을 불러오지 못했습니다. 새로고침해 주세요.',true)}
  finally{if(ticket===seq){loading=false;controls()}}
 }
 async function refreshBadge(){
  if(!hasAccess()||document.hidden||loading||writing)return;
  const who=current(),ticket=++requestBadge;
  try{const d=await get();if(ticket!==requestBadge||who!==current()||loading||writing)return;paintBadge(d.unread_count);if(!dialog.open)latest=d.latest_id;controls()}catch{/* preserve last known count on network error */}
 }
 async function markRead(id=null){
  if(!hasAccess()||loading||writing||!known||failed||(!id&&!latest))return false;
  const who=current(),ticket=seq,bound=latest;requestBadge++;writing=true;controls();
  try{
   if(opts.preview){for(const r of demo)if(!r.read_at&&(id?r.id===id:BigInt(r.id)<=BigInt(bound)))r.read_at=new Date().toISOString()}
   else{const {error}=await opts.client().rpc('qp_read_trade_notifications',{p_id:id,p_through:id?null:bound});if(error)throw error}
   if(who!==current()||ticket!==seq)return false;
   writing=false;if(dialog.open)await fetchList();else await refreshBadge();return true;
  }catch{if(ticket===seq&&who===current())setStatus('읽음 처리를 확인하지 못했습니다. 다시 시도해 주세요.',true);return false}
  finally{if(ticket===seq){writing=false;controls()}}
 }
 function close(){if(dialog.open)dialog.close()}
 function open(){if(dialog.open)return;openFrom=document.activeElement;filter=false;dialog.showModal();fetchList();refreshDispatch()}
 function openTrade(r){close();opts.openTrade(r.trade_id,opts.preview)}
 function auth(event,session){
  if(opts.preview)return;
  const incoming=session?.user?.id||null;
  if(!ready||event==='SIGNED_OUT'||incoming!==owner){owner=incoming;ready=true;reset();if(dialog.open)setTimeout(()=>{fetchList();refreshDispatch()},0)}
  else ready=true;
  if(!dialog.open)setTimeout(()=>refreshBadge(),0);
 }
 dialog.addEventListener('close',()=>{clearDispatch();seq++;requestBadge++;loading=writing=false;rows=[];cursor=null;list.replaceChildren();setStatus();controls();if(openFrom?.isConnected)openFrom.focus();refreshBadge()});
 $('qpInboxClose').onclick=close;trigger.onclick=open;$('qpInboxMember').onclick=open;
 all.onclick=()=>{if(filter){filter=false;fetchList()}};
 unread.onclick=()=>{if(!filter){filter=true;fetchList()}};
 refresh.onclick=()=>{fetchList();refreshDispatch()};dispatchMore.onclick=()=>{close();opts.openTrade(null,opts.preview)};more.onclick=()=>fetchList(true);readAll.onclick=()=>markRead();
 login.onclick=()=>{close();opts.login()};
 $('qpInboxPreview').hidden=!opts.preview;
 const refreshVisible=()=>{refreshBadge();refreshDispatch()};window.addEventListener('focus',refreshVisible);document.addEventListener('visibilitychange',()=>{if(!document.hidden)refreshVisible()});setInterval(refreshVisible,60000);
 controls();if(opts.preview)refreshBadge();
 return {auth,refresh:refreshBadge};
}
window.QPTradeInbox={init,titleFor,normalize,normalizeDispatch,dispatchPresentation};
})();
