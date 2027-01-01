const {chromium}=require('playwright');
const http=require('node:http'),fs=require('node:fs'),path=require('node:path'),assert=require('node:assert/strict');
const root=path.join(__dirname,'..');
const server=http.createServer((req,res)=>{const file=path.join(root,new URL(req.url,'http://localhost').pathname);if(!file.startsWith(root)||!fs.existsSync(file)||!fs.statSync(file).isFile()){res.writeHead(404);res.end();return}const ext=path.extname(file);res.writeHead(200,{'Content-Type':({'.js':'application/javascript','.css':'text/css','.html':'text/html; charset=utf-8'})[ext]||'text/plain'});res.end(fs.readFileSync(file))});
(async()=>{
 await new Promise(r=>server.listen(0,'127.0.0.1',r));const base='http://127.0.0.1:'+server.address().port;
 const browser=await chromium.launch({headless:true,executablePath:'/usr/bin/chromium',args:['--no-sandbox']});
 try{
  const member=await browser.newPage({viewport:{width:390,height:844}});let errors=[];
  member.on('pageerror',e=>errors.push(e.message));await member.route('https://**/*',r=>r.abort()); 
  await member.goto(base+'/support.html?preview=1');
  await member.locator('#content').waitFor({state:'visible'});
  await member.locator('#subject').fill('2027 <img src=x onerror=alert(1)> 교재');
  await member.locator('#body').fill('최신 교재를 등록해 주세요.');
  await member.locator('#send').click();
  await member.getByText('접수되었습니다.',{exact:false}).waitFor();
  assert.equal(await member.locator('.ticket').count(),1);
  assert.equal(await member.locator('.ticket img').count(),0);
  await member.locator('.ticket summary').click();assert.equal(await member.locator('.ticket-body').innerText(),'최신 교재를 등록해 주세요.');
  await member.locator('#filterStatus').selectOption('answered');await member.getByText('접수된 문의가 없습니다.').waitFor();
  assert(await member.evaluate(()=>document.documentElement.scrollWidth<=innerWidth));
  const op=await browser.newPage({viewport:{width:1360,height:900}});op.on('pageerror',e=>errors.push(e.message));await op.route('https://**/*',r=>r.abort());await op.goto(base+'/support.html?mode=operator&preview=1');await op.locator('.ticket').waitFor();
  assert.equal(await op.locator('#composePanel').isVisible(),false);
  await op.locator('.ticket summary').click();await op.locator('.ticket textarea').fill('교재 발행 여부를 확인하겠습니다.');op.once('dialog',d=>d.accept());await op.getByRole('button',{name:'답변 등록'}).click();
  await op.getByText('접수된 문의가 없습니다.').waitFor();await op.locator('#filterStatus').selectOption('answered');await op.locator('.ticket summary').click();await op.getByText('교재 발행 여부를 확인하겠습니다.',{exact:true}).waitFor();
  assert.equal(await op.getByRole('button',{name:'답변 등록'}).count(),0);
  const anon=await browser.newPage();await anon.route('https://**/*',r=>r.abort());
  await anon.addInitScript(()=>{window.supabase={createClient:()=>({auth:{getUser:async()=>({data:{user:null}}),onAuthStateChange:()=>{}},rpc:()=>{throw Error('unauthorized RPC')}})}});
  await anon.goto(base+'/support.html?mode=operator');await anon.getByText('이메일 인증된 회원만 이용할 수 있습니다').waitFor();assert.equal(await anon.locator('#content').isVisible(),false);
  const nonop=await browser.newPage();await nonop.route('https://**/*',r=>r.abort());
  await nonop.addInitScript(()=>{window.supabase={createClient:()=>({auth:{getUser:async()=>({data:{user:{id:'member',email_confirmed_at:'now'}}}),onAuthStateChange:()=>{}},rpc:async(name)=>{if(name!=='qp_is_operator')throw Error('unauthorized RPC');return {data:false}}})}});
  await nonop.goto(base+'/support.html?mode=operator');await nonop.getByText('접근 권한이 없습니다').waitFor();assert.equal(await nonop.locator('#content').isVisible(),false);
  assert.deepEqual(errors,[]);
  console.log('PASS: mobile member submission, filters, escaped input, desktop operator reply, anonymous and member operator gates');
 }finally{await browser.close();server.close()}
})().catch(e=>{console.error(e);server.close();process.exitCode=1});
