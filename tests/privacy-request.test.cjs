const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path'),crypto=require('node:crypto');
const source=fs.readFileSync(path.join(__dirname,'..','support.js'),'utf8');
class Element{
 constructor(id=''){this.id=id;this.children=[];this.hidden=false;this.disabled=false;this.value='';this.textContent='';this.className='';this.classList={toggle(){}}}
 append(...nodes){this.children.push(...nodes)} replaceChildren(...nodes){this.children=nodes} setAttribute(){} querySelector(){return new Element()} reset(){if(this.id==='ticketForm'){for(const id of ['category','subject','body','privacyType'])nodes.get(id).value=''}}
}
const nodes=new Map(),get=id=>{if(!nodes.has(id))nodes.set(id,new Element(id));return nodes.get(id)};
for(const id of ['category','subject','body','privacyType'])get(id);
(async()=>{
 vm.runInNewContext(source,{document:{getElementById:get,createElement:()=>new Element(),title:''},location:{search:'?privacy=1&preview=1'},URLSearchParams,Date,Intl,Number,Object,Array,JSON,crypto:{randomUUID:crypto.randomUUID},window:{},setTimeout,confirm:()=>true});
 assert.equal(get('privacyGuide').hidden,false);assert.equal(get('category').value,'account');assert.equal(get('category').disabled,true);
 assert.equal(get('subject').value,'개인정보 열람 요청');
 get('privacyType').value='회원탈퇴 요청';get('privacyType').onchange();
 assert.equal(get('subject').value,'회원탈퇴 요청');
 get('body').value='회원탈퇴 절차를 안내해 주세요.';
 await get('ticketForm').onsubmit({preventDefault(){}});
 assert.match(get('submitMsg').textContent,/접수되었습니다/);assert.equal(get('rows').children.length,1);assert.equal(get('category').disabled,true);assert.equal(get('category').value,'account');
 assert.equal(get('subject').value,'개인정보 열람 요청');
 console.log('PASS: privacy request preset/account type, request kind selection, demo submission and reset; no account deletion')
})().catch(e=>{console.error(e);process.exitCode=1});
