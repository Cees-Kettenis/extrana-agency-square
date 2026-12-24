// Use only the isolated loopback fixtures. No private records are needed.
const { chromium } = require("playwright-core")
const assert = require("node:assert/strict")
const root = "http://localhost:4000"
const screens = [
  "/", "/saved", "/compare", "/homes/403", "/brochure/403", "/visit/403", "/activate",
  "/today", "/account", "/team", "/coverage", "/transfer", "/agency", "/activity", "/inbox",
  "/calendar", "/calendar/new", "/planner", "/messages", "/messages?tab=permissions",
  "/messages?tab=templates", "/messages?tab=outbox", "/enquiries", "/enquiries/501",
  "/enquiries/501?matches=1", "/contacts", "/contacts/101", "/access/101", "/owners",
  "/listings", "/listings/401", "/listings/401/edit", "/properties", "/properties/204",
  "/maintenance", "/rentals", "/rentals/601", "/statements/101", "/commissions",
  "/assistant", "/assistant?enquiry_id=501", "/search"
]

async function run(browser, width) {
  const page = await browser.newPage({ viewport: { width, height: 860 }, colorScheme: width < 500 ? "dark" : "light" })
  page.setDefaultTimeout(7000)
  const errors = []
  const texts = {}
  page.on("pageerror", err => errors.push(err.message))
  page.on("response", response => {
    if (response.status() >= 400) errors.push([new URL(response.url()).pathname, response.status()])
  })
  const visit = async (path, lang) => {
    const response = await page.goto(root + path)
    assert(response.ok(), path)
    assert.equal(response.headers()["content-language"], lang)
    await page.waitForSelector("html[lang=" + lang + "] .phx-connected")
    await page.waitForLoadState("load")
    assert.equal(await page.inputValue("#language"), lang, path)
    await page.evaluate(() => document.fonts.ready)
    const over = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth)
    if (over > 0) errors.push([path, lang, over])
    if (process.env.SQUARE_SNAPSHOTS) {
      texts[lang + path] = await page.locator("body").innerText()
      if (["/", "/today", "/login", "/enquiries/501"].includes(path))
        await page.screenshot({path: "tmp/l10n/" + width + lang + path.replaceAll("/", "_") + ".png"})
    }
  }
  const change = async lang => {
    await page.selectOption("#language", lang)
    await page.waitForSelector("html[lang=" + lang + "] .phx-connected")
    await page.waitForLoadState("load")
    assert.equal(await page.inputValue("#language"), lang)
  }
  try {
    await visit("/login","en")
    assert.equal(await page.locator("h1").innerText(),"Staff sign in")
    await change("ms")
    await visit("/login","ms")
    await page.click("#demo-role-1 button")
    await page.waitForSelector("#queue")
    for (const [lang, title, query] of [["ms","Hari ini","kondo 2 bilik bawah RM3,000"], ["zh","今天","低于RM3,000 的 2 房共管公寓"]]) {
      if (lang === "zh") await change(lang)
      for (const path of screens) {
        await visit(path,lang)
        if (path === "/today") {
          assert.equal(await page.locator("h1").innerText(),title)
          assert.match(await page.innerText("#queue"),/Farah Lee/)
        }
        if (path === "/") {
          await page.fill("#filter_q",query)
          await page.waitForSelector("#homes-401")
          await page.waitForFunction(() => document.querySelectorAll(".sq-card").length === 1)
          await page.click("#homes-401")
          await page.waitForSelector("#public-enquiry")
          assert.equal(await page.getAttribute("html","lang"),lang)
        }
      }
    }
    await visit("/homes/403?area=George+Town","zh")
    await page.fill("#enquiry_name","Today")
    let warned
    page.once("dialog", dialog => {
      warned = dialog.message()
      return dialog.dismiss()
    })
    await page.selectOption("#language","en")
    assert.match(warned,/切换语言/)
    assert.equal(await page.inputValue("#language"),"zh")
    assert.equal(await page.inputValue("#enquiry_name"),"Today")
    page.once("dialog", dialog => dialog.accept())
    await change("en")
    assert.equal(new URL(page.url()).searchParams.get("area"),"George Town")
    await visit("/today","en")
    assert.equal(await page.locator("h1").innerText(),"Today")
    await change("zh")
    await page.waitForFunction(async () => (await (await caches.match("/__language"))?.text()) === "zh")
    await page.context().setOffline(true)
    const offline = await page.goto(root+"/login")
    assert.equal(offline.status(),503)
    assert.equal(await page.locator("h1").innerText(), "连接已断开")
    assert.deepEqual(errors, [["/login",503]])
    console.log(width, screens.length, "routes checked in Malay and Chinese, English default and return passed")
  } catch (error) {
    console.error(new URL(page.url()).pathname, errors)
    throw error
  } finally {
    if (process.env.SQUARE_SNAPSHOTS)
      require("node:fs").writeFileSync("tmp/l10n/pages-" + width + ".json",JSON.stringify(texts))
    await page.close()
  }
}
async function main() {
  const browser = await chromium.launch({executablePath:process.env.CHROMIUM || "/usr/bin/chromium"})
  try {
    for (const width of [375,1440]) await run(browser,width)
  } finally { await browser.close() }
}
main().catch(error=>{console.error(error);process.exitCode=1})
