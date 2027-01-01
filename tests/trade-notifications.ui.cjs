/* Production page, local Chromium, synthetic preview only. No external connections.
   Run: node tests/trade-notifications.ui.cjs [optional repo root] */
const {chromium}=require('playwright'),assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const root=process.argv[2]||path.join(__dirname,'..');
(async()=>{
 const browser=await chromium.launch({executablePath:process.env.CHROMIUM_PATH||'/usr/bin/chromium',headless:true,args:['--no-sandbox']});
 try{
  for(const width of [1440,390,320]){
   const page=await browser.newPage({viewport:{width,height:width===1440?900:780}});
   const errors=[];page.on('pageerror',e=>errors.push(e.message));
   await page.route('**/*',route=>{
    const u=new URL(route.request().url());
    if(u.hostname!=='qp.test')return route.abort();
    const filename=u.pathname==='/'||!u.pathname.includes('.')?'index.html':u.pathname.slice(1);
    if(filename==='recovery-forward.js')return route.fulfill({contentType:'text/javascript',body:''});
    const file=path.join(root,filename);if(!fs.existsSync(file))return route.fulfill({status:404,body:''});
    return route.fulfill({path:file,contentType:filename.endsWith('.css')?'text/css':filename.endsWith('.js')?'text/javascript':'text/html'});
   });
   await page.goto('https://qp.test/?preview=1');
   await page.locator('#qpInboxBadge').waitFor({state:'visible'});assert.equal(await page.locator('#qpInboxBadge').textContent(),'3');
   await page.locator('#qpInboxTrigger').click();
   const dialog=page.locator('#qpInbox');await dialog.waitFor({state:'visible'});
   await page.locator('.qp-inbox-row').first().waitFor();
   assert.equal(await page.locator('.qp-inbox-row').count(),6);
   assert.equal(await page.locator('.qp-inbox-row.unread').count(),3);
   await page.locator('#qpInboxUnread').click();assert.equal(await page.locator('.qp-inbox-row').count(),3);
   const boxes=await page.evaluate(()=>{const a=document.querySelector('#qpInbox').getBoundingClientRect(),h=document.querySelector('#qpInboxTrigger').getBoundingClientRect();return {dialog:a.toJSON(),bell:h.toJSON(),overflow:document.querySelector('#qpInbox').scrollWidth-document.querySelector('#qpInbox').clientWidth,bodyOverflow:document.documentElement.scrollWidth-innerWidth}});
   assert.ok(boxes.dialog.left>=0&&boxes.dialog.right<=width&&boxes.overflow<=1&&boxes.bodyOverflow<=1,JSON.stringify(boxes));
   if(process.env.SCREENSHOT_DIR)await page.screenshot({path:path.join(process.env.SCREENSHOT_DIR,'inbox-'+width+'.png')});
   await page.locator('.qp-inbox-read').first().click();
   await page.waitForFunction(()=>document.querySelectorAll('.qp-inbox-row').length===2);
   assert.equal(await page.locator('#qpInboxBadge').textContent(),'2');
   await page.locator('#qpInboxAll').click();assert.equal(await page.locator('.qp-inbox-row').count(),6);
   await page.locator('#qpInboxReadAll').click();
   await page.locator('#qpInboxBadge').waitFor({state:'hidden'});assert.equal(await page.locator('.qp-inbox-row.unread').count(),0);
   await page.locator('#qpInboxUnread').click();assert.match(await page.locator('#qpInboxStatus').textContent(),/안 읽은 알림이 없습니다/);
   await page.locator('#qpInboxAll').click();
   await page.locator('.qp-inbox-row-actions button').first().click();await dialog.waitFor({state:'hidden'});
   await page.locator('#view-mypage').waitFor({state:'visible'});
   await page.locator('#qpInboxMember').click();await dialog.waitFor({state:'visible'});
   assert.equal(await page.locator('.qp-inbox-row.unread').count(),0);
   await page.keyboard.press('Escape');await dialog.waitFor({state:'hidden'});
   assert.deepEqual(errors,[]);console.log('PASS '+width+'px: demo badge, filter, individual/bulk read, empty state, link, close/reopen and responsive overflow');
   await page.close();
  }
 }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
