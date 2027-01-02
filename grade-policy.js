/* QP-BOOKS beta inspection policy, shared by customer and operator. */
(function(root,factory){const api=factory();if(typeof module==='object'&&module.exports)module.exports=api;else root.QPGrade=api})(typeof globalThis!=='undefined'?globalThis:this,function(){
'use strict';
const labels={original:'원본 교재 (출판사 자체 분권 포함)',split:'분권·분철 교재'};
const bindingLabel=v=>v==='split'?'분권·분철':'원본';
const rules={S:{label:'최상급',short:'새 책에 준하는 교재',description:'외관 사용감·접힘·필기·풀이·정답·지운 흔적이 없어야 합니다.'},A:{label:'상급',short:'풀이 흔적 없는 교재',description:'경미한 외관 사용감, 접힘 5쪽 이하, 개념 필기 5% 이하. 문제 풀이 및 정답 표시는 없어야 하며 지운 풀이 흔적도 불가합니다.'},B:{label:'일반급',short:'일부 사용 흔적',description:'문제 풀이 흔적은 허용 범위 내에서만 인정합니다. 접힘 15쪽 이하, 개념 필기 20% 이하, 풀이·정답·지운 흔적 합산 5% 이하.'}};
function evaluate({pages,notes,problems,marked,fold,wear,stain,damage}){
 const values=[pages,notes,problems,marked,fold];
 if(values.some(v=>!Number.isSafeInteger(v)||v<0||v>1000000)||pages<1||notes>pages||fold>pages||marked>problems||!['none','light','visible'].includes(wear)||!['none','light'].includes(stain))return {grade:null,reason:'전체 수량 및 흔적 수량을 확인해 주세요.'};
 if(damage)return {grade:'reject',reason:'거래 불가 항목 해당'};
 if(notes*100>pages*20||marked*100>problems*5||fold>15)return {grade:'reject',reason:'B등급 허용 범위 초과'};
 if(notes*100>pages*5||marked>0||fold>5||wear==='visible'||stain==='light')return {grade:'B',reason:'일부 사용 흔적'};
 if(notes>0||fold>0||wear==='light')return {grade:'A',reason:'풀이 흔적 없는 교재'};
 return {grade:'S',reason:'새 책에 준하는 상태'};
}
function createCalculator(host,options={}){
 const document=host.ownerDocument;const el=(tag,cls,txt)=>{const n=document.createElement(tag);if(cls)n.className=cls;if(txt)n.textContent=txt;return n};
 const fields=el('div','qp-grade-fields'),inputs={};const controls=[];
 function field(key,label,type,choices){const wrap=el('label','qp-grade-field'),f=el(type==='select'?'select':'input');wrap.append(el('span','',label),f);if(type==='select'){if(options.operator){const opt=el('option','','선택');opt.value='';f.append(opt)}for(const [v,t] of choices){const o=el('option','',t);o.value=v;f.append(o)}}else{f.type='number';f.min='0';f.max='1000000';f.step='1';f.inputMode='numeric';f.placeholder='0';if(!options.operator)f.value=key==='pages'?'100':key==='problems'?'100':'0'}inputs[key]=f;controls.push(f);fields.append(wrap)}
 field('pages','전체 학습 페이지 (쪽)','number');field('notes','개념 필기 페이지 (쪽)','number');field('problems','전체 문제 수 (개)','number');field('marked','풀이·정답·지운 흔적 문제 (개)','number');field('fold','접힌 페이지 (쪽)','number');field('wear','외관 사용감','select',[['none','없음'],['light','경미함'],['visible','뚜렷함 (학습 지장 없음)']]);field('stain','오염','select',[['none','없음'],['light','경미함 (가림 없음)']]);field('binding','실제 제본 형태','select',Object.entries(labels));
 const dmg=el('label','qp-grade-damage'),damage=el('input');damage.type='checkbox';dmg.append(damage,el('span','','거래 불가 사유 (비정품·누락·찢어짐·내용 손실·침수·곰팡이·제본 불량 등) 있음'));controls.push(damage);
 const result=el('div','qp-grade-result');result.setAttribute('aria-live','polite');
 host.append(fields,dmg,result);
 const data=()=>Object.fromEntries(Object.entries(inputs).map(([k,v])=>[k,v.type==='number'?(v.value===''?NaN:Number(v.value)):v.value]).concat([['damage',damage.checked]]));
 const read=()=>{const d=data();if(!Object.hasOwn(labels,d.binding))return {...d,grade:null,reason:'제본 형태를 선택해 주세요.'};return {...d,...evaluate(d)}};
 function paint(){const r=read();result.dataset.grade=r.grade||'';result.replaceChildren(el('strong','',r.grade==='reject'?'거래 불가':r.grade?r.grade+'등급':'판정 대기'),el('span','',r.reason));if(options.onChange)options.onChange(r)}
 for(const c of controls){c.addEventListener('input',paint);c.addEventListener('change',paint)}paint();
 return {read,setDisabled:v=>controls.forEach(c=>c.disabled=v)};
}
return {labels,bindingLabel,rules,evaluate,createCalculator};
});
if(typeof document!=='undefined')document.addEventListener('DOMContentLoaded',()=>{for(const host of document.querySelectorAll('[data-qp-grade-calculator]'))QPGrade.createCalculator(host)});
