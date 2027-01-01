const assert=require('node:assert/strict');
const vm=require('node:vm');
const fs=require('node:fs');
const path=require('node:path');
const base=path.join(__dirname,'..');
const read=p=>fs.readFileSync(path.join(base,p),'utf8');
const script=read('reset-password.js');
function setup({hash='',search='',owner='recovery-member',user=owner,event='PASSWORD_RECOVERY',emailError,updateError,sdk=true}={}){
 const nodes=new Map(),calls=[];let now=100000,timer=null;class Clock extends Date{static now(){return now}}
 function node(id){if(!nodes.has(id))nodes.set(id,{id,hidden:true,disabled:false,value:'',textContent:'',dataset:{},events:{},reportValidity(){return true},focus(){},addEventListener(t,fn){this.events[t]=fn}});return nodes.get(id)}
 const auth={
   onAuthStateChange(fn){if(event)queueMicrotask(()=>fn(event,{user:{id:owner}}));return {data:{subscription:{unsubscribe(){calls.push(['unsubscribe'])}}}}},
   async getUser(){return {data:{user:{id:user}},error:null}},
   async resetPasswordForEmail(email,options){calls.push(['reset',email,options]);return {error:emailError}},
   async updateUser(options){calls.push(['update',Object.keys(options)]);return {data:{user:{id:owner}},error:updateError}},
   async signOut(options){calls.push(['signOut',options]);return {error:null}}
 };
 const location={hash,search,protocol:'https:'};
 const context=vm.createContext({document:{getElementById:node},location,history:{replaceState(...args){calls.push(['replace',args[2]]);location.hash='';location.search=''}},window:{supabase:sdk?{createClient(url,key,options){calls.push(['client',options]);return {auth}}}:undefined},URLSearchParams,TextEncoder,Date:Clock,setInterval:fn=>{timer=fn;return 1},clearInterval:()=>{timer=null},setTimeout,clearTimeout,queueMicrotask});
 vm.runInContext(script,context);
 return {node,calls,context,advance(ms){now+=ms;timer?.()},async submit(id){await node(id).events.submit({currentTarget:node(id),preventDefault(){}})},async tick(){await new Promise(r=>setImmediate(r))}}
}
(async()=>{
 const root=read('recovery-forward.js');
 for(const [hash,expected] of [['#type=recovery&access_token=x&refresh_token=y','/reset-password.html#type=recovery&access_token=x&refresh_token=y'],['#error_code=otp_expired','/reset-password.html#error_code=otp_expired'],['#type=signup&access_token=x',undefined],['',undefined]]){
  let result;const win={};vm.runInNewContext(root,{URLSearchParams,window:win,location:{hash,search:'',replace(s){result=s}}});assert.equal(result,expected);assert.equal(!!win.qpRecoveryForwarding,!!expected)
 }
 const request=setup();await request.tick();
 assert.equal(request.node('requestForm').hidden,false);
 assert.equal(request.node('passwordForm').hidden,true);
 assert.equal(request.calls[0][1].auth.persistSession,false);assert.equal(request.calls[0][1].auth.detectSessionInUrl,false);
 request.node('email').value='tester@example.invalid';await request.submit('requestForm');
 assert.equal(request.calls.find(c=>c[0]==='reset')[2].redirectTo,'https://qpbooks-web.vercel.app/');
 assert.match(request.node('message').textContent,/등록된 이메일이라면/);
 assert.equal(request.node('requestButton').disabled,true);assert.match(request.node('requestButton').textContent,/60초/);await request.submit('requestForm');assert.equal(request.calls.filter(c=>c[0]==='reset').length,1);request.advance(60000);assert.equal(request.node('requestButton').disabled,false);assert.equal(request.node('requestCooldown').hidden,true);
 const unknown=setup({emailError:{code:'user_not_found'}});await unknown.tick();await unknown.submit('requestForm');assert.equal(unknown.node('message').textContent,request.node('message').textContent);
 const rate=setup({emailError:{status:429}});await rate.tick();await rate.submit('requestForm');assert.equal(rate.node('message').dataset.error,'true');assert.match(rate.node('message').textContent,/너무 많습니다/);assert.equal(rate.node('requestButton').disabled,true);assert.match(rate.node('message').textContent,/60초 후에도/);
 const preview=setup({search:'?preview=1'});await preview.tick();assert.equal(preview.calls.length,0);assert.equal(preview.node('requestButton').disabled,true);await preview.submit('requestForm');assert.equal(preview.calls.length,0);
 const sdkFail=setup({sdk:false});await sdkFail.tick();assert.equal(sdkFail.node('requestButton').disabled,true);
 const error=setup({hash:'#error_code=otp_expired'});await error.tick();assert.match(error.node('message').textContent,/만료/);assert.equal(error.node('passwordForm').hidden,true);
 const fake=setup({hash:'#type=recovery'});await fake.tick();assert.equal(fake.node('passwordForm').hidden,true);
 const invalid=setup({hash:'#type=recovery&access_token=fake&refresh_token=fake',user:'other-user'});await invalid.tick();assert.equal(invalid.node('passwordForm').hidden,true);assert.match(invalid.node('message').textContent,/유효하지/);
 const recovery=setup({hash:'#type=recovery&access_token=fake&refresh_token=fake'});await recovery.tick();assert.equal(recovery.node('passwordForm').hidden,false);assert.equal(recovery.node('requestForm').hidden,true);assert.equal(recovery.calls[0][1].auth.detectSessionInUrl,true);assert.equal(recovery.calls.find(c=>c[0]==='replace')[1],'/reset-password.html');
 recovery.node('password').value='long password 123';recovery.node('confirmPassword').value='different password';await recovery.submit('passwordForm');assert.match(recovery.node('message').textContent,/일치하지/);assert.equal(recovery.calls.some(c=>c[0]==='update'),false);
 recovery.node('confirmPassword').value='long password 123';await recovery.submit('passwordForm');assert.match(recovery.node('heading').textContent,/변경 완료/);assert.equal(recovery.node('password').value,'');assert.equal(recovery.calls.find(c=>c[0]==='signOut')[1].scope,'global');assert.equal(recovery.node('complete').hidden,false);
 const failed=setup({hash:'#type=recovery&access_token=fake&refresh_token=fake',updateError:{code:'same_password'}});await failed.tick();failed.node('password').value=failed.node('confirmPassword').value='long password 123';await failed.submit('passwordForm');assert.match(failed.node('message').textContent,/다른 비밀번호/);assert.equal(failed.node('passwordForm').hidden,false);
 assert.match(read('reset-password.html'),/integrity="sha384-/);assert.ok(read('index.html').includes('if(window.qpRecoveryForwarding)return;')); 
 console.log('PASS: reset request, generic response, rate-limit, preview, invalid and expired callbacks, owner check, validation, update/sign-out, and callback-routing tests');
})().catch(e=>{console.error(e);process.exitCode=1});
