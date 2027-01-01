(function(){
'use strict';
const labels={fee_snapshot:'수수료 스냅샷 누락·오류',amount_mismatch:'예정액과 저장 금액 불일치',event_revision:'금융 이벤트 순번 불일치',event_chain:'결제 상태·금액 기록 불일치',workflow_finance:'검수·배송과 결제 상태 불일치',timestamp_order:'처리 시각 순서 이상'};
const financeLabels={awaiting_payment:'결제 대기',paid:'결제 완료',refund_requested:'환불 검토',refunded:'환불 완료',cancelled:'미결제 취소'};
const moneyKeys=[['paid_event_amount','테스트 결제 기록'],['refund_event_amount','테스트 환불 기록'],['settle_event_amount','테스트 정산 기록'],['settlement_due_amount','배송 완료 · 정산 가능액'],['unsettled_amount','결제 완료 · 미정산 예정액']];
const countKeys=[['trades','전체 테스트 체결'],['awaiting_payment','결제 대기'],['paid','결제 완료'],['refund_requested','환불 검토'],['refunded','환불 완료'],['cancelled','미결제 취소'],['settlement_due','정산 가능'],['settled','정산 완료']];
const money=v=>Number.isSafeInteger(v)&&v>=0?v.toLocaleString('ko-KR')+'원':'확인 필요';
const count=v=>Number.isSafeInteger(v)&&v>=0?v.toLocaleString('ko-KR')+'건':'확인 필요';
function normalize(d){
 if(d?.test_only!==true||!d.totals||!Array.isArray(d.rows)||d.rows.length>25||!Number.isSafeInteger(d.page)||d.page<0||!Number.isFinite(Date.parse(d.as_of)))throw Error('invalid audit response');
 for(const [k] of [...moneyKeys,...countKeys,['flagged']])if(!Number.isSafeInteger(d.totals[k])||d.totals[k]<0)throw Error('invalid audit amount or count');
 for(const r of d.rows)if(typeof r.trade_id!=='string'||typeof r.title!=='string'||!Array.isArray(r.issues)||!r.issues.length||!r.issues.every(x=>typeof x==='string'))throw Error('invalid audit record');
 return d;
}
function demoResult(page=0){const totals={trades:5,awaiting_payment:1,paid:2,refund_requested:1,refunded:1,cancelled:0,settled:1,settlement_due:1,flagged:1,paid_event_amount:122000,refund_event_amount:29500,settle_event_amount:22000,settlement_due_amount:30000,unsettled_amount:30000};
 return {test_only:true,as_of:new Date().toISOString(),page,totals,rows:page===0?[{trade_id:'DEMO-AUDIT-001',title:'예시 · 2027 수험서 거래',payment_status:'refund_requested',expected_buyer:29500,recorded_buyer:28500,expected_seller:25000,recorded_seller:25000,issues:['amount_mismatch']}]:[]}
}
function init(opts){
 const $=x=>document.getElementById(x),node=(tag,cls,txt)=>{const n=document.createElement(tag);if(cls)n.className=cls;if(txt!=null)n.textContent=txt;return n};
 let seq=0,page=0,flagged=0;
 const panel=$('auditContent'),status=$('auditStatus'),rows=$('auditRows');
 const statusText=(txt,error=false)=>{status.textContent=txt;status.classList.toggle('error',error)};
 const card=(label,value,highlight=false)=>{let box=node('div','audit-stat'+(highlight?' highlight':''));box.append(node('span','',label),node('strong','',value));return box};
 function clear(){seq++;panel.hidden=true;rows.replaceChildren();$('auditMoney').replaceChildren();$('auditCounts').replaceChildren();statusText('');page=0;flagged=0;}
 function render(result){
  const t=result.totals;flagged=t.flagged;
  $('auditMoney').replaceChildren(...moneyKeys.map(([key,name],i)=>card(name,money(t[key]),i===3)));
  $('auditCounts').replaceChildren(...countKeys.map(([key,name])=>card(name,count(t[key]))));
  $('auditCount').textContent='전체 테스트 거래 '+count(t.trades)+' · 불일치 '+count(flagged);
  $('auditResult').textContent=flagged?'확인 필요':t.trades?'검사 기준상 일치':'검사 대상 없음';$('auditResult').classList.toggle('warn',flagged>0);
  rows.replaceChildren();
  if(!flagged)rows.append(node('div','audit-empty',t.trades?'현재 검사 기준에서 발견된 불일치가 없습니다. PG·은행 대사는 별도 확인이 필요합니다.':'아직 체결된 테스트 거래가 없습니다. 거래가 생기면 기록과 금액을 검사합니다.'));
  for(const r of result.rows){
   const row=node('div','audit-row'),info=node('div'),values=node('div','audit-values'),flags=node('div','audit-flags');
   info.append(node('h3','',r.title),node('p','audit-trade-id',r.trade_id),node('p','',financeLabels[r.payment_status]||'상태 확인 필요'));
   for(const issue of r.issues)flags.append(node('span','audit-flag',Object.prototype.hasOwnProperty.call(labels,issue)?labels[issue]:'기타 기록 이상'));
   info.append(flags);
   for(const [name,a,b] of [['구매자 예정 / 저장',r.expected_buyer,r.recorded_buyer],['판매자 예정 / 저장',r.expected_seller,r.recorded_seller]]){const line=node('div');line.append(node('span','',name),node('strong','',money(a)+' / '+money(b)));values.append(line)}
   row.append(info,values);
   if(!opts.demo){const btn=node('button','outline','거래 조회');btn.type='button';btn.onclick=()=>opts.openTrade(r.trade_id);row.append(btn)}
   rows.append(row)
  }
  const totalPages=Math.max(1,Math.ceil(flagged/25));$('auditPager').hidden=totalPages<=1;$('auditPage').textContent=(page+1)+' / '+totalPages;$('auditPrev').disabled=page===0;$('auditNext').disabled=(page+1)>=totalPages;
  panel.hidden=false;statusText('기준 시각 '+new Intl.DateTimeFormat('ko-KR',{timeZone:'Asia/Seoul',dateStyle:'medium',timeStyle:'short'}).format(new Date(result.as_of))+(opts.demo?' · 가상 불일치 예시':' · 전체 테스트 거래'));
 }
 async function load(){
  const ticket=++seq;if(!opts.authorized())return;
  panel.hidden=true;statusText('거래 기록과 금액을 대조하는 중…');$('auditRefresh').disabled=true;
  try{const r=normalize(opts.demo?demoResult(page):await opts.rpc('qp_operator_preview_finance_audit',{p_page:page}));if(ticket!==seq||!opts.authorized())return;
   if(r.totals.flagged>0&&!r.rows.length&&page>0){page=Math.max(0,Math.ceil(r.totals.flagged/25)-1);return load()}render(r);
  }catch{if(ticket===seq&&opts.authorized()){panel.hidden=true;statusText('대사 정보를 불러오지 못했습니다. 새로고침 후 다시 확인해 주세요.',true)}}
  finally{if(ticket===seq)$('auditRefresh').disabled=false}
 }
 $('auditRefresh').onclick=()=>{page=0;load()};$('auditPrev').onclick=()=>{if(page>0){page--;load()}};$('auditNext').onclick=()=>{if((page+1)*25<flagged){page++;load()}};
 return {open(){page=0;load()},clear(){clear();$('auditRefresh').disabled=false}};
}
window.QPFinanceAudit={init,normalize,demoResult,money};
})();
