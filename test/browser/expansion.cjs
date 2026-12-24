// This runner resets only the fictional fixture agency on the loopback test server.
const assert = require('node:assert/strict')
const {chromium} = require('playwright-core')
const base = 'http://localhost:4000'
if (!process.argv.includes('--confirm-reset')) throw Error('Start the fixture server first and pass --confirm-reset.')

async function check(browser, width, height) {
  const errors = []
  const pages = await Promise.all(['staff','guest','owner'].map(async () => {
    const p = await browser.newPage({viewport:{width,height},colorScheme:width<500?'dark':'light'})
    p.setDefaultTimeout(6000)
    p.on('pageerror', e=>errors.push(e.message))
    p.on('response', response=>{ if(response.status()>=500) errors.push(response.status()) })
    p.on('dialog', dialog=>dialog.accept())
    return p
  }))
  const [staff,guest,owner] = pages
  const fit = async (p,label) => {
    await p.evaluate(()=>document.fonts.ready)
    const overflow=await p.evaluate(()=>document.documentElement.scrollWidth-innerWidth)
    if(overflow>0) errors.push(label+' overflow by '+overflow+'px')
  }
  const go = async(p,path,label=path) => {
    const url=new URL(path,base)
    assert.equal(url.origin,base)
    const response=await p.goto(url.href)
    assert(response.ok(),label)
    await p.waitForSelector('.phx-connected')
    await fit(p,label)
    return response
  }
  const issue = async(role,id,p) => {
    await go(staff,'/access/'+id)
    await staff.click('#issue-'+role)
    const link=await staff.inputValue('#portal-url')
    const resp=await go(p,link,role)
    assert.match(resp.headers()['cache-control'],/no-store/)
    assert.equal(resp.headers()['referrer-policy'],'no-referrer')
  }
  try {
    await go(staff,'/login')
    await staff.click('#demo-role-1 button')
    await staff.waitForSelector('#queue')
    await go(staff,'/demo')
    await staff.click('#reset')
    await staff.click('#restore')
    await staff.waitForSelector('#queue')
    for(const path of ['/today','/inbox','/planner','/agency','/coverage','/transfer','/transfer?tab=listings','/commissions','/properties','/properties/204','/maintenance','/assistant','/assistant?enquiry_id=501','/assistant?listing_id=401','/search','/listings/401/edit','/brochure/401','/saved','/compare','/','/homes/403']){
      await go(staff,path)
      if (process.env.SQUARE_SNAPSHOTS && ['/today','/','/homes/403','/properties/204','/inbox'].includes(path)) await staff.screenshot({path:'tmp/screen-'+width+path.replaceAll('/','-')+'.png'})
    }
    await go(guest,'/homes/401')
    await guest.fill('#enquiry_name','Taylor Lim')
    await guest.fill('#enquiry_email','taylor@example.invalid')
    await guest.fill('#enquiry_message','Can I see the place?')
    await guest.click('#submit-enquiry')
    await guest.click('#add-viewing')
    await guest.waitForSelector('.phx-connected #guest_at')
    assert.equal(await guest.locator('#guest_name').count(),0)
    await guest.selectOption('#guest_at',{index:1})
    await guest.click('#submit-viewing')
    await guest.waitForSelector('.phx-connected #private-visit-link')
    await go(staff,'/enquiries/501?matches=1')
    await staff.click('#shortlist-403')
    await staff.click('#shortlist-404')
    await staff.click('#preview-shortlist')
    await staff.click('#share-link')
    const shared=await staff.inputValue('#collection-url')
    const resp=await go(guest,shared,'shortlist')
    assert.match(resp.headers()['cache-control'],/no-store/)
    await guest.click('#favourite-403')
    await staff.locator('#homes-403',{hasText:'Guest favourite'}).waitFor()
    await guest.click('#pick-403 a[href="/visit/403"]')
    await guest.waitForSelector('.phx-connected #guest_at')
    await fit(guest,'request')
    await guest.selectOption('#guest_at',{index:1})
    await guest.fill('#guest_name','Lina Guest')
    await guest.fill('#guest_email','lina-guest@example.invalid')
    await guest.click('#submit-viewing')
    await guest.waitForSelector('.phx-connected #move-visit')
    await fit(guest,'reservation')
    const earlier=await guest.innerText('#visit-current')
    await guest.click('#move-visit')
    await guest.selectOption('#guest_at',{index:1})
    await guest.click('#submit-viewing')
    await guest.waitForSelector('#cancel-visit')
    assert.notEqual(earlier,await guest.innerText('#visit-current'))
    await guest.click('#cancel-visit')
    await guest.waitForSelector('#cancel-visit',{state:'detached'})
    await issue('owner',101,owner)
    await owner.waitForSelector('#portal-statement')
    await issue('tenant',104,guest)
    await guest.fill('#tenant-report textarea','Kitchen tap is leaking')
    await guest.click('#tenant-report .primary')
    await owner.locator('#portal-repairs',{hasText:'Kitchen tap is leaking'}).waitFor()
    await go(staff,'/maintenance')
    await staff.click('#repair-list a')
    await staff.waitForSelector('.phx-connected #repair-quote')
    await staff.fill('#repair_contractor','Island Plumbing')
    await staff.fill('#repair_work','Replace kitchen tap')
    await staff.fill('#repair_quote','140')
    await staff.click('#repair-quote .primary')
    await owner.click('button[id^=approve-]')
    await staff.waitForSelector('#repair-schedule')
    await fit(staff,'repair')
    await go(staff,'/access/101')
    await staff.click('#revoke-owner')
    await owner.waitForSelector('#portal-unavailable')
    await go(staff,'/search')
    await staff.waitForSelector('#results a[href="/contacts/101"],#results a[href^="/maintenance/"]')
    await staff.click('#clear-recent')
    await staff.waitForSelector('#clear-recent',{state:'detached'})
    await staff.evaluate(()=>navigator.serviceWorker.ready.then(()=>true))
    await staff.context().setOffline(true)
    const offline = await staff.goto(base+'/today')
    assert.equal(offline.status(),503)
    assert.equal(errors.pop(),503)
    await staff.getByText('Connection lost').waitFor()
    await staff.context().setOffline(false)
    assert.deepEqual(errors,[])
    console.log(width,height,'passed')
  } catch (e) {
    console.error(width,errors)
    throw e
  } finally {
    for(const p of pages) await p.close()
  }
}
async function main(){
  const browser=await chromium.launch({executablePath:process.env.CHROMIUM||'/usr/bin/chromium'})
  try{
    await check(browser,375,812)
    await check(browser,1440,900)
  }finally{await browser.close()}
}
main().catch(e=>{console.error(e);process.exitCode=1})
