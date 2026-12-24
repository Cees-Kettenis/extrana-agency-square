// Run against the isolated loopback fixture server. No form is submitted.
const { chromium } = require("playwright-core")
const assert = require("node:assert/strict")
const port = Number(process.argv[2])
assert(Number.isInteger(port) && port > 0 && port <= 65535, "Supply a local fixture port")
const base = "http://localhost:" + port

async function check(browser) {
  const page = await browser.newPage()
  page.setDefaultTimeout(6000)
  const visit = async path => {
    await page.goto(base + path)
    await page.waitForSelector(".phx-connected")
    await page.evaluate(() => document.fonts.ready)
  }
  await visit("/login")
  await page.click("#demo-role-1 button")
  await page.waitForSelector("#queue")

  for (const lang of ["en", "ms", "zh"]) {
    await page.context().addCookies([{name: "square_locale", value: lang, url: base}])
    await visit("/calendar/new?enquiry_id=501")
    assert.equal(await page.inputValue("#language"), lang)
    for (const width of [320, 375, 390, 768, 1440]) {
      await page.setViewportSize({width, height: 840})
      const box = name => page.locator("#booking_" + name).boundingBox()
      const [date, time, duration, from, until] = await Promise.all(
        ["date", "time", "duration", "available_from", "available_until"].map(box)
      )
      const context = lang + " at " + width
      assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), context)
      for (const [a, b] of [[time, duration], [from, until]]) {
        if (width === 320) {
          assert.equal(a.x, b.x, context)
          assert(b.y > a.y, context)
        } else {
          assert.equal(a.y, b.y, context)
          assert(a.x + a.width < b.x, context)
        }
        assert.equal(a.height, b.height, context)
      }
      assert.equal(date.x, from.x, context)
      assert(Math.abs(duration.x + duration.width - until.x - until.width) < 1, context)
    }
  }
  await page.setViewportSize({width: 375, height: 812})
  await visit("/calendar/new")
  await page.click("#booking-new-enquiry")
  await page.selectOption("#enquiry_listing_id", "403")
  await page.fill("#enquiry_message", "On a weekday")
  await page.click("#switch-customer")
  await page.fill("#enquiry_name", "Sample Contact")
  await page.fill("#enquiry_email", "test@example.invalid")
  await page.click("#switch-customer")
  await page.waitForSelector("#enquiry_contact_id")
  await page.click("#switch-customer")
  await page.waitForSelector("#new-customer")
  assert.equal(await page.inputValue("#enquiry_name"), "Sample Contact")
  assert.equal(await page.inputValue("#enquiry_email"), "test@example.invalid")
  assert.equal(await page.inputValue("#enquiry_message"), "On a weekday")
  assert.equal(await page.inputValue("#enquiry_listing_id"), "403")

  await visit("/rentals/601")
  await page.fill("#payment_reference", "Test reference")
  await page.click("#use-rent-due")
  assert.equal(Number(await page.inputValue("#payment_amount")), 1800)
  assert.equal(await page.inputValue("#payment_reference"), "Test reference")
  await page.fill("#payment_amount", "700")
  assert.equal(await page.inputValue("#payment_amount"), "700")
  console.log("Booking layout passed in 3 languages at 5 widths. Payment amount remains editable.")
}

async function main() {
  const browser = await chromium.launch({executablePath: process.env.CHROMIUM || "/usr/bin/chromium"})
  try { await check(browser) } finally { await browser.close() }
}
main().catch(error => { console.error(error); process.exitCode = 1 })
