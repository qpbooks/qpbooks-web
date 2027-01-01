/* Account form helpers; no credentials, age or identity information are stored here. */
(function(root){
'use strict';
function signupError(password,confirm,nickname){
 if(typeof password!=='string'||password.length<12||new TextEncoder().encode(password).length>72)return '비밀번호는 12자 이상, 72바이트 이하로 입력해 주세요.';
 if(password!==confirm)return '두 비밀번호가 일치하지 않습니다.';
 const nick=String(nickname||'').trim();
 if(nick.length<2||nick.length>20)return '닉네임은 2~20자로 입력해 주세요.';
 return '';
}
const signupAccepted='가입 요청을 접수했습니다. 이메일 인증 안내가 도착하면 완료해 주세요. 이미 가입한 경우 로그인 또는 비밀번호 찾기를 이용하세요.';
function authError(error,mode){
 const code=error?.code;
 if(error?.status===429||['over_email_send_rate_limit','over_request_rate_limit'].includes(code))return '요청이 너무 많습니다. 잠시 후 다시 시도해 주세요.';
 if(mode==='signup'&&['user_already_exists','email_exists','identity_already_exists'].includes(code))return signupAccepted;
 if(mode==='signup'&&['weak_password','password_too_short'].includes(code))return '다른 비밀번호를 설정해 주세요. 12자 이상이며 다른 서비스와 중복되지 않는 비밀번호를 권장합니다.';
 if(code==='email_not_confirmed')return '이메일 인증을 완료한 후 로그인해 주세요.';
 if(mode==='login'&&['invalid_credentials','user_not_found','invalid_grant','email_not_found'].includes(code))return '이메일 또는 비밀번호를 확인해 주세요.';
 return mode==='login'?'로그인하지 못했습니다. 잠시 후 다시 시도해 주세요.':'가입 요청을 처리하지 못했습니다. 잠시 후 다시 시도해 주세요.';
}
function accountState(info){
 if(!info?.user)return {email:'로그인 필요',profile:'로그인 필요',emailOk:false,profileOk:false};
 const emailOk=!!info.user.email_confirmed_at, profileOk=!info.needsProfile;
 return {email:emailOk?'이메일 인증 완료':'이메일 인증 필요',profile:profileOk?'프로필 등록 완료':'프로필 등록 필요',emailOk,profileOk};
}
const journeys={
 adult:{title:'성인 판매자',text:'실제 본인확인 업체에서 신원정보를 확인한 후 판매 등록 자격을 판정합니다. 이메일 인증만으로 확인이 완료되지 않습니다.'},
 teen:{title:'만 14~18세 판매자',text:'미성년자 거래에 필요한 법정대리인 동의 및 확인 절차를 거쳐야 합니다. 정식 운영 기준과 인증 수단은 준비 중입니다.'},
 child:{title:'만 14세 미만',text:'개인정보 처리에 동의가 필요한 경우 법정대리인 동의 및 확인이 별도로 필요합니다. 정식 이용 기준이 확정될 때까지 실제 등록을 진행하지 않습니다.'}
};
function ageExample(key){return Object.hasOwn(journeys,key)?journeys[key]:null}
root.QPAccountSafety={signupError,authError,signupAccepted,accountState,ageExample};
})(window);
