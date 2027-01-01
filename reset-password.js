'use strict';
// Recovery uses a memory-only Supabase Auth client to avoid replacing an
// existing member session or keeping a recovered session in localStorage.
const $=id=>document.getElementById(id);
const projectUrl='https://nkcfjzshvchanjdsgmgl.supabase.co';
const publishableKey='sb_publishable_YmAzoN96_Wp-Xu_e2RG_Gw_QV43KT8D';
const callbackUrl='https://qpbooks-web.vercel.app/';
const resetPage='/reset-password.html';
const params=new URLSearchParams(location.hash.slice(1));
const query=new URLSearchParams(location.search);
const recovery=params.get('type')==='recovery'&&params.has('access_token')&&params.has('refresh_token');
const linkError=params.has('error')||params.has('error_code')||query.has('error')||query.has('error_code');
let client=null,recoveryOwner=null,busy=false,requestUntil=0,requestTimer=null;
const accepted='요청을 접수했습니다. 등록된 이메일이라면 재설정 링크가 도착합니다. 스팸 메일함도 확인해 주세요.';
function message(text='',error=false){$('message').textContent=text;$('message').dataset.error=String(error)}
function clearAddress(){if(location.hash||location.search)history.replaceState(null,'',resetPage)}
function showRequest(note='',error=false){$('heading').textContent='비밀번호 찾기';$('intro').textContent='회원가입에 사용한 이메일을 입력해 주세요. 비밀번호 재설정 링크를 보내드립니다.';$('passwordForm').hidden=true;$('complete').hidden=true;$('requestForm').hidden=false;message(note,error)}
function showPassword(){ $('heading').textContent='새 비밀번호 설정';$('intro').textContent='인증이 완료되었습니다. 새로운 비밀번호를 설정해 주세요.';$('requestForm').hidden=true;$('passwordForm').hidden=false;message();$('password').focus()}
function hideForms(){ $('requestForm').hidden=true;$('passwordForm').hidden=true }
function clearSecrets(){ $('password').value='';$('confirmPassword').value='' }
function updateRequestButton(){
 const remaining=Math.max(0,Math.ceil((requestUntil-Date.now())/1000));const button=$('requestButton');
 button.disabled=busy||!client||remaining>0;button.textContent=remaining>0?'다시 요청 ('+remaining+'초)':'재설정 메일 요청';
 $('requestCooldown').hidden=remaining===0;
 if(remaining===0&&requestTimer!==null){clearInterval(requestTimer);requestTimer=null}
}
function startRequestCooldown(){
 requestUntil=Date.now()+60000;updateRequestButton();
 if(requestTimer===null)requestTimer=setInterval(updateRequestButton,1000);
}
function emailError(error){
 const code=error?.code;
 if(code==='user_not_found'||code==='email_not_found')return {text:accepted,error:false};
 if(error?.status===429||['over_email_send_rate_limit','over_request_rate_limit'].includes(code))return {text:'메일 요청이 너무 많습니다. 기존 메일 및 스팸함을 확인해 주세요. 서버 발송 제한이 해제된 뒤 다시 시도해야 하며, 60초 후에도 요청이 제한될 수 있습니다.',error:true,cooldown:true};
 return {text:'메일을 요청하지 못했습니다. 잠시 후 다시 시도하거나 운영자에게 문의해 주세요.',error:true};
}
async function initialize(){
 if(query.get('preview')==='1'||location.protocol==='file:'){showRequest('미리보기에서는 이메일을 발송하지 않습니다.');$('requestButton').disabled=true;return}
 if(!window.supabase){clearAddress();showRequest('인증 서버 연결을 확인하지 못했습니다. 새로고침해 주세요.',true);$('requestButton').disabled=true;return}
 client=window.supabase.createClient(projectUrl,publishableKey,{auth:{persistSession:false,autoRefreshToken:false,detectSessionInUrl:recovery&&!linkError,flowType:'implicit',storageKey:'qp-recovery-only-v1'}});
 if(linkError||(!recovery&&(location.hash||query.has('code')||query.has('token_hash')))){
  clearAddress();showRequest('이메일 인증 링크가 만료되었거나 유효하지 않습니다. 새 링크를 요청해 주세요.',true);return
 }
 if(!recovery){showRequest();return}
 $('heading').textContent='인증 확인 중';$('intro').textContent='잠시만 기다려 주세요.';hideForms();
 // The client validates the callback. Never treat a hash parameter alone as authorization.
 let subscription,timeout;
 try{
  const recoveryEvent=new Promise((resolve,reject)=>{
   timeout=setTimeout(()=>reject(Error('recovery timeout')),15000);
   ({data:{subscription}}=client.auth.onAuthStateChange((event,session)=>{
    if(event==='PASSWORD_RECOVERY'&&session?.user?.id)resolve(session.user.id);
   }));
  });
  const owner=await recoveryEvent;
  const {data,error}=await client.auth.getUser();
  if(error||!data?.user?.id||data.user.id!==owner)throw Error('invalid recovery');
  recoveryOwner=owner;
  clearAddress();
  showPassword();
 }catch{
  recoveryOwner=null;clearAddress();showRequest('재설정 링크가 만료되었거나 유효하지 않습니다. 새 링크를 요청해 주세요.',true);
 }finally{clearTimeout(timeout);subscription?.unsubscribe()}
}
$('requestForm').addEventListener('submit',async e=>{
 e.preventDefault();
 if(!client||busy||Date.now()<requestUntil||!e.currentTarget.reportValidity())return;
 busy=true;updateRequestButton();message();
 try{
  const {error}=await client.auth.resetPasswordForEmail($('email').value.trim(),{redirectTo:callbackUrl});
  if(error){const result=emailError(error);message(result.text,result.error);if(!result.error||result.cooldown)startRequestCooldown()}else{message(accepted);startRequestCooldown()}
 }catch {message('인증 서버에 연결하지 못했습니다. 잠시 후 다시 시도해 주세요.',true)}
 finally{busy=false;updateRequestButton()}
});
$('passwordForm').addEventListener('submit',async e=>{
 e.preventDefault();
 if(!client||busy||!recoveryOwner||!e.currentTarget.reportValidity())return;
 const password=$('password').value;
 if(password.length<12||new TextEncoder().encode(password).length>72){message('비밀번호는 12자 이상, 72바이트 이하로 입력해 주세요.',true);return}
 if(password!==$('confirmPassword').value){message('두 비밀번호가 일치하지 않습니다.',true);return}
 busy=true;$('passwordButton').disabled=true;message();
 try{
  const current=await client.auth.getUser();
  if(current.error||current.data?.user?.id!==recoveryOwner){recoveryOwner=null;clearSecrets();showRequest('인증이 만료되었습니다. 새로운 링크를 요청해 주세요.',true);return}
  const {data,error}=await client.auth.updateUser({password});
  if(error||data?.user?.id!==recoveryOwner){message(error?.code==='same_password'?'이전에 사용한 비밀번호와 다른 비밀번호를 입력해 주세요.':'비밀번호 변경에 실패했습니다. 다른 비밀번호를 입력하거나 새 링크를 요청해 주세요.',true);return}
  recoveryOwner=null;clearSecrets();hideForms();
  $('heading').textContent='비밀번호 변경 완료';$('intro').textContent='새 비밀번호로 다시 로그인해 주세요.';$('complete').hidden=false;$('backLink').hidden=true;
  // Revoke outstanding refresh sessions for this recovered account; no tokens persisted by this page.
  try{await client.auth.signOut({scope:'global'})}catch{}
  message('비밀번호가 변경되었습니다.');
 }catch{message('인증 서버에 연결하지 못했습니다. 잠시 후 다시 시도해 주세요.',true)}
 finally{busy=false;$('passwordButton').disabled=false}
});
initialize();
