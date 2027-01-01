// Send only Auth recovery callbacks to the isolated password reset page;
// do not let the ordinary market SDK consume the recovery session.
(()=>{const h=new URLSearchParams(location.hash.slice(1));const q=new URLSearchParams(location.search);if(h.get('type')==='recovery'||h.has('error_code')||q.has('error_code')){window.qpRecoveryForwarding=true;location.replace('/reset-password.html'+location.search+location.hash)}})();
