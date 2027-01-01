/* Run from repository root: node tests/preview-exceptions.test.cjs */
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),vm=require('node:vm');
const html=fs.readFileSync(path.join(__dirname,'..','admin.html'),'utf8'),script=[...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)].find(m=>!m[1].includes('src='))[2];
const start=script.indexOf('/* Preview trade exceptions:'),end=script.indexOf('async function apiExceptionQueue(',start);
assert.ok(start>=0&&end>start);
const ctx=vm.createContext({copy:v=>JSON.parse(JSON.stringify(v)),Date,Object,Map,console});
vm.runInContext(script.slice(start,end),ctx);const run=source=>vm.runInContext(source,ctx);
function get(id){ctx.id=id;return run('getDemoException(id)')}
function act(id,action,raw){ctx.id=id;ctx.a=action;ctx.raw=raw;return run('demoExceptionAction(getDemoException(id),a,validateExceptionPayload(getDemoException(id),a,raw))')}
const base={note:'가상 테스트 확인',confirmed:true};
assert.equal(run("demoExceptionQueue('due','',0).total"),1);
assert.equal(run("demoExceptionQueue('return','',0).total"),1);
assert.equal(get('EX-DEMO-002').actions.includes('record_warning'),false);
assert.throws(()=>act('EX-DEMO-001','record_warning',base),/검토/);
let row=act('EX-DEMO-001','record_warning',{...base,exceptions_checked:true});
assert.equal(row.dispatch_status,'warning');assert.equal(row.trade_status,'on_hold');assert.equal(row.test_warning_count,2);assert.equal(row.current_recommendation,'restrict_7_days');
assert.equal(row.actions.includes('record_warning'),false);
assert.throws(()=>act('EX-DEMO-001','test_refund',base),/환불/);
row=act('EX-DEMO-001','test_refund',{...base,refund_checked:true});assert.equal(row.payment_status,'refunded');
row=act('EX-DEMO-001','reverse_warning',base);assert.equal(row.test_warning_count,1);assert.equal(row.dispatch_status,'exempt');
assert.throws(()=>act('EX-DEMO-004','reject_inspection',{...base,reason:'grade_mismatch',grade:'A',payer:'seller'}),/등급/);
row=act('EX-DEMO-004','reject_inspection',{...base,reason:'grade_mismatch',grade:'B',payer:'seller'});
assert.equal(row.inspection_state,'return_pending');assert.equal(row.trade_status,'on_hold');
assert.equal(row.actions.includes('record_return'),false);row=act('EX-DEMO-004','test_refund',{...base,refund_checked:true});
assert.throws(()=>act('EX-DEMO-004','record_return',{...base,carrier:'기타',tracking:'1234567890'}),/TEST-/);
row=act('EX-DEMO-004','record_return',{...base,carrier:'기타',tracking:'TEST-RETURN-99'});assert.equal(row.inspection_state,'return_sent');
row=act('EX-DEMO-004','complete_return',base);assert.equal(row.inspection_state,'return_complete');assert.equal(row.events.length,4);assert.equal(row.inspection.return_tracking,'TEST-RETURN-99');
assert.ok(!Object.hasOwn(row,'sellerKey'));assert.equal(row.test_only,true);
assert.equal(run("exceptionIsoKst('2027-01-01T10:15')"),'2027-01-01T01:15:00.000Z');
assert.match(html,/qp_operator_preview_exception_action/);assert.match(html,/profiles\.penalty_count|실제 판매 제한|회원 판매 제한/);
console.log('PASS: demo queue filters, required review confirmations, 2nd warning, test cancellation/reversal, inspection failure and return lifecycle, KST timestamp and TEST tracking validation');
