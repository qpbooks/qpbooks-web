/* Run from repository root: node tests/trade-policy.test.cjs */
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const root=path.join(__dirname,'..');
const index=fs.readFileSync(path.join(root,'index.html'),'utf8'),admin=fs.readFileSync(path.join(root,'admin.html'),'utf8');
function script(html){return [...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)].find(m=>!m[1].includes('src='))[2]}
function between(s,a,b){const i=s.indexOf(a),j=s.indexOf(b,i+a.length);assert.ok(i>=0&&j>i);return s.slice(i,j)}
const guide=between(index,'<section id="view-guide"','<section id="view-mypage"'),sell=between(index,'<section id="view-sell"','<section id="view-guide"'),detail=between(index,'<template id="detailPolicyTemplate"','</template>'),adminRules=between(admin,'<details class="policy-admin-fold"','</details>');
const tables=[guide,sell,detail,adminRules].map(h=>between(h,'<table class="policy-grade-table">','</table>'));
assert.ok(tables.every(t=>t===tables[0]),'Grade definitions must remain consistent across surfaces');
for(const rules of [guide,sell,adminRules]){
 for(const phrase of ['정품만 거래','불법 복제본·비정품','48시간','주말·공휴일','택배사 실제 접수','7일 판매 제한','30일 판매 제한','영구 판매 제한 검토','금전 패널티를 부과하지 않습니다'])assert.ok(rules.includes(phrase),phrase);
}
assert.match(guide,/판매자.*실비 부담/);assert.match(guide,/구매자.*3,500원/);
assert.match(guide,/판매자 귀책으로 검수 불합격·반송 시 판매자 부담, QP 귀책으로 인한 반송은 QP 부담/);
assert.match(guide,/실제 결제·발송·패널티는 실행하지 않습니다/);
const a=script(admin),i=script(index);
const ctx=vm.createContext({});
vm.runInContext(between(a,'function inspectionMemo(','function checkedTransition('),ctx);
function memo(action,grade,note,genuine,complete){ctx.args=[{grade:'A'},action,grade,note,genuine,complete];return vm.runInContext('inspectionMemo(...args)',ctx)}
assert.throws(()=>memo('pass_inspection','A','',false,true),/정품/);
assert.throws(()=>memo('pass_inspection','A','',true,false),/정품/);
assert.throws(()=>memo('pass_inspection','B','',true,true),/일치/);
assert.throws(()=>memo('pass_inspection','A','x'.repeat(500),true,true),/500/);
assert.match(memo('pass_inspection','A','확인 완료',true,true),/정품.*체결 등급 일치 \(A\)\n확인 완료/);
assert.equal(memo('hold','B','비정품 의심',false,false),'비정품 의심');
assert.ok(a.includes('passing&&(!authenticCheck.checked||!completeCheck.checked||grade.value!==row.grade||!bindingMatches)'));
assert.ok(a.includes('apiTransition(row,action.value,grade.value,finalMemo)'));
const nodes=new Map(),get=id=>{if(!nodes.has(id)) nodes.set(id,{});return nodes.get(id)};
const c=vm.createContext({$:get,entry:{side:'sell',grade:'A'}});
vm.runInContext(between(i,'const TRADE_GRADES=','function renderBookDetail(')+between(i,'function renderEntryRules()','function paintEntryFees()')+'renderEntryRules()',c);
assert.equal(get('sellerRuleConfirm').required,true);assert.equal(get('sellerRuleConfirm').checked,false);assert.equal(get('sellerRuleLabel').hidden,false);
assert.match(get('entryGradeRule').textContent,/문제 풀이 및 정답 표시는 없어야/);
assert.match(get('entryDeliveryRule').textContent,/48시간/);assert.match(get('entryDeliveryRule').textContent,/테스트 단계에서는 실제 제재가 없습니다/);
c.entry={side:'buy',grade:'B'};vm.runInContext('renderEntryRules()',c);
assert.equal(get('sellerRuleConfirm').required,false);assert.equal(get('sellerRuleLabel').hidden,true);
assert.match(get('entryGradeRule').textContent,/문제 풀이 흔적은 허용/);assert.match(get('entryDeliveryRule').textContent,/3,500원/);
assert.ok(i.includes("entry.side==='sell'&&!$('sellerRuleConfirm').checked"));
console.log('PASS: grade/fee/dispatch rules consistent; seller acknowledgements; operator checks, matching grade, 500-character limit, audit memo and hold path');
