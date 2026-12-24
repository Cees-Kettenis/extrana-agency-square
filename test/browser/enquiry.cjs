// Run only against the isolated fixture server on loopback.
const {chromium} = require("playwright-core")
const assert = require("node:assert/strict")
const root = "http://localhost:4000"
if (!process.argv.includes("--confirm-reset")) throw Error("Start the fixture server and pass --confirm-reset.")

async function check(browser, width) {
  const page = await browser.newPage({
    viewport:{width, height:900}, colorScheme:width === 375 ? "light":"dark",
    permissions:["clipboard-read","clipboard-write"]
  })
  page.setDefaultTimeout(6000)
  const errors = []
  page.on("pageerror", error => errors.push(error.message))
  const go = async path => {
    await page.goto(root + path)
    await page.waitForSelector(".phx-connected")
  }
  const fits = async name => {
    await page.evaluate(() => document.fonts.ready)
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth),width,name)
    if (process.env.SQUARE_SNAPSHOTS) await page.screenshot({path:"tmp/enquiry/"+width+name+".png", fullPage:true})
  }
  const reset = async () => {
    await go("/demo")
    await page.click("#reset")
    await page.click("#restore")
    await page.waitForSelector("#queue")
  }
  try {
    await go("/login")
    await page.click("#demo-role-1 button")
    await page.waitForSelector("#queue")
    await reset()
    await go("/enquiries/501")
    await fits("enquiry")
    const message = await page.innerText("#customer-message blockquote")
    const entries = page.locator("#crm-history li")
    const count = await entries.count()
    await page.click("#save-enquiry")
    await page.getByText("No changes to save.").waitFor()
    assert.equal(await entries.count(), count)
    const note = "Call the building manager before the visit"
    await page.fill("#enquiry-note textarea",note)
    await page.click("#save-enquiry")
    await entries.filter({hasText:note}).waitFor()
    assert.equal(await page.inputValue("#enquiry-note textarea"),"")
    assert.equal(await page.innerText("#customer-message blockquote"),message)
    assert.equal(await page.inputValue("#enquiry_status"),"new")
    await page.click("#enquiry-notes")
    await page.locator("#team-notes").filter({hasText:note}).waitFor()
    await fits("notes")
    await page.click("main a[href='/enquiries/501']")
    await page.click("#customer-enquiry #enquiry-assistant")
    await page.waitForSelector("#record-reply")
    assert(!(await page.inputValue("#draft_body")).includes(note))
    await fits("reply")
    const reply = "Yes, the room is available for a viewing."
    await page.fill("#draft_body",reply)
    await page.click("#copy-draft")
    await page.waitForFunction(text=>navigator.clipboard.readText().then(s=>s===text),reply)
    await page.click("#save-draft")
    await page.waitForSelector("#writer-notice")
    page.once("dialog",dialog=>dialog.dismiss())
    await page.click("#record-reply")
    await page.click("main a[href='/enquiries/501']")
    assert.equal(await page.inputValue("#enquiry_status"),"new")
    await page.click("#enquiry-assistant")
    page.once("dialog",dialog=>dialog.accept())
    await page.click("#record-reply")
    await page.waitForSelector("#enquiry-update")
    assert.equal(await page.inputValue("#enquiry_status"),"contacted")
    assert.equal(await page.innerText("#customer-message blockquote"),message)
    assert.equal(await entries.filter({hasText:"Reply recorded manually"}).count(),1)
    await page.click("main a[href='/contacts/105']")
    await page.click("#contact-marketing")
    await page.waitForSelector("#compose-form")
    assert.equal(await page.inputValue("#draft_segment"),"contact:105")
    await fits("marketing")
    await page.click("#back-to-contact")
    await page.waitForSelector("#contact-marketing")
    assert.deepEqual(errors,[])
    await reset()
    console.log(width,"internal updates, shared notes, draft, copy, manual reply confirmation and marketing passed")
  } finally { await page.close() }
}

;(async () => {
  const browser = await chromium.launch({executablePath:process.env.CHROMIUM || "/usr/bin/chromium"})
  try {
    await check(browser,1440)
    await check(browser,375)
  } finally { await browser.close() }
})().catch(error=>{console.error(error); process.exitCode=1})
