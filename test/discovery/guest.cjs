// Run against a loopback fixture instance. Pass its port as the first argument.
// Each viewport starts with an empty browser and removes its own saved records.
const { chromium } = require('playwright-core')
const assert = require('node:assert/strict')
const port = Number(process.argv[2])
assert(Number.isInteger(port) && port > 0 && port <= 65535, 'Supply the port of a local test instance')

async function visit(browser, width) {
  const page = await browser.newPage({
    viewport: {width, height: 840},
    colorScheme: width === 375 ? 'dark' : 'light'
  })
  const errors = []
  page.on('pageerror', error => errors.push(error.message))
  page.setDefaultTimeout(6000)
  const click = selector => page.locator(selector).click()
  const check = async selector => {
    await page.locator('.phx-connected ' + selector).first().waitFor()
    await page.evaluate(() => document.fonts.ready)
    assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth),
      'Page overflow at ' + width + 'px on ' + selector)
  }
  await page.route('https://tile.openstreetmap.org/**', route => route.abort())
  await page.goto('http://localhost:' + port + '/')
  await check('#home-filters')
  assert.equal(await page.locator('.sq-wordmark').innerText(), 'Straits Realty')
  for (const id of [401,403]) {
    await click('#save-home-' + id)
    await check('#save-home-' + id + '[aria-pressed=true]')
  }
  await click('#show-map')
  await check('#pin-1')
  await page.selectOption('#filter_near', 'Gurney Drive')
  await check('#homes-403 .ds-commute')
  await click('#save-search')
  await click('#saved-search')
  await check('#saved-searches [id^=alerts-]')
  for (const state of ['true', 'false']) {
    await click('#saved-searches [id^=alerts-]')
    await check('#saved-searches [aria-pressed=' + state + ']')
  }
  await click('[id^=remove-search-]')
  await page.locator('.ds-search').waitFor({state: 'detached'})
  await click('#compare-homes')
  await check('.ds-comparison')
  await click('.ds-comparison a[href="/homes/401"]')
  await check('#book-visit')
  await click('.ds-costs summary')
  await page.fill('#costs_utilities', '300')
  await check('#cost-total:has-text("8,100")')
  await click('#back-to-results')
  await check('#home-filters')
  await page.fill('#filter_q', '2 bed condo under RM3,000')
  await check('#listing-count:has-text("1 listing")')
  await click('#homes-401')
  await check('#public-enquiry')
  await click('#book-visit')
  await check('#request-viewing')
  await page.goBack()
  await check('#brochure')
  await click('#brochure')
  await check('#print-brochure')
  await page.route('https://tile.openstreetmap.org/**', route => route.abort())
  await page.goto('http://localhost:' + port + '/saved')
  await check('#favourites #homes-401')
  for (const id of [401,403]) {
    await click('#save-home-' + id)
    await page.locator('#homes-' + id).waitFor({state:'detached'})
  }
  await page.close()
  assert.deepEqual(errors, [])
  console.log('Guest journey passed at ' + width + 'px')
}

async function run() {
  const browser = await chromium.launch({executablePath: process.env.CHROMIUM || '/usr/bin/chromium'})
  try {
    for (const width of [320,375,1440]) await visit(browser, width)
  } finally {
    await browser.close()
  }
}
run().catch(error => { console.error(error); process.exitCode = 1 })
