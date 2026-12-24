// Only the loopback test server supports fixture roles and the reset below.
const {chromium} = require("playwright-core")
const assert = require("node:assert/strict")
const root = "http://localhost:4000"
if (!process.argv.includes("--confirm-reset")) throw Error("Start the fixture server and pass --confirm-reset.")

async function check(browser, width, lang) {
  const page = await browser.newPage({viewport:{width, height:880}, colorScheme:width === 375 ? "dark":"light"})
  const errors = []
  page.on("pageerror", error => errors.push(error.message))
  page.setDefaultTimeout(7000)
  // Keep repeated UI checks independent of tile servers and exercise missing tiles.
  let offline = false
  let loaded = 0
  await page.route("https://tile.openstreetmap.org/**", route => {
    if (route.request().headers().referer !== root + "/") errors.push("Unexpected map referrer")
    loaded++
    return offline ? route.abort() : route.fulfill({path:"priv/static/images/square-192.png"})
  })
  const go = async path => {
    await page.goto(root+path)
    await page.waitForSelector(".phx-connected")
  }
  const fits = async () => {
    await page.evaluate(()=>document.fonts.ready)
    assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth),width)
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
    await page.selectOption("#language", lang)
    await page.waitForSelector("html[lang="+lang+"] .phx-connected")
    await go("/")
    assert.equal(loaded, 0)
    await page.click("#show-map")
    const marker = ".area-pin[data-pin='1']"
    await page.locator("#results-map").scrollIntoViewIfNeeded()
    await page.waitForSelector("#results-map .leaflet-tile-loaded")
    assert.equal(await page.locator(".area-pin").count(), 3)
    await page.click(marker)
    await page.waitForSelector("#pin-1[aria-pressed=true]")
    await page.waitForSelector(marker+"[aria-pressed=true]")
    assert.equal(await page.locator(".sq-card").count(),3)
    await fits()
    await page.click("#homes-403")
    await page.click("#home-area summary")
    await page.locator("#home-map").scrollIntoViewIfNeeded()
    await page.waitForSelector("#home-map .leaflet-overlay-pane path")
    await fits()
    await page.click("#back-to-results")
    await page.waitForSelector("#pin-1[aria-pressed=true]")
    await page.click("#pin-1")
    await page.waitForFunction(()=>document.querySelectorAll(".sq-card").length===5)
    await page.selectOption("#filter_area","Gurney Drive")
    await page.locator("#results-map").scrollIntoViewIfNeeded()
    await page.waitForFunction(()=>document.querySelectorAll(".area-pin").length===1)
    await go("/listings/new")
    const mapBounds = JSON.parse(await page.getAttribute("#location-picker","data-bounds"))
    assert(mapBounds[0][1] < 100 && mapBounds[1][1] > 119)
    for (const [address,state,lon] of [
      ["Jalan Perak, 50450 Kuala Lumpur", "Kuala Lumpur", 101.71],
      ["Jalan Gaya, 88000 Kota Kinabalu", "Sabah", 116.08],
      ["Main Bazaar, Kuching, Sarawak", "Sarawak", 110.35]
    ]) {
      await page.fill("#listing_address",address)
      await page.locator("#pin-matched").filter({hasText:state}).waitFor()
      assert(Math.abs(Number(await page.inputValue("#listing_longitude"))-lon) < 0.04)
      await fits()
    }
    await page.fill("#listing_address","Jalan Perak")
    await page.waitForFunction(()=>document.querySelector("#listing_longitude").value==="")
    assert.equal(await page.locator("#pin-matched").count(), 0)
    await page.fill("#listing_address","A-9-1, Skyridge Garden, 11200 Tanjung Bungah")
    await page.waitForSelector("#pin-matched")
    assert.equal(await page.inputValue("#listing_latitude"),"5.45")
    assert.equal(await page.inputValue("#listing_longitude"),"100.3")
    assert.equal(await page.locator("#property-area").getAttribute("open"), null)
    await page.click("#property-area > summary")
    await page.locator("#location-picker").scrollIntoViewIfNeeded()
    await page.waitForSelector("#location-picker .leaflet-overlay-pane path")
    await page.click("#clear-pin")
    await page.waitForFunction(()=>document.querySelector("#location-picker").dataset.points==='["",""]')
    assert(await page.isVisible("#location-picker"))
    await page.click(".map-actions summary")
    // Wait for LiveView to acknowledge each field independently, in both orders.
    const coordinates = width === 375 ? [["latitude","5.45"],["longitude","100.3"]] :
      [["longitude","100.3"],["latitude","5.45"]]
    for (const [field, value] of coordinates) {
      const selector = "#listing_" + field
      await page.fill(selector, value)
      await page.waitForFunction(([key,value]) => {
        const values = JSON.parse(document.querySelector("#location-picker").dataset.points)
        return values[key === "latitude" ? 0 : 1] === value
      }, [field, value])
      assert(await page.isVisible(selector), field + " closed after autosave")
      assert.equal(await page.evaluate(() => document.activeElement.id), "listing_" + field)
    }
    await page.waitForSelector("#location-picker .leaflet-overlay-pane path")
    await page.fill("#listing_address", "12, Queensbay Mall, Bayan Lepas")
    await page.waitForSelector("#use-location")
    assert.equal(await page.inputValue("#listing_latitude"), "5.45")
    await page.click("#use-location")
    await page.waitForSelector("#pin-matched")
    assert.equal(await page.inputValue("#listing_latitude"), "5.33")
    await page.fill("#listing_address", "Unit 3, Skyridge Garden, 11200 Tanjung Bungah")
    await page.waitForFunction(()=>document.querySelector("#listing_latitude").value==="5.45")
    assert.equal(await page.inputValue("#listing_longitude"), "100.3")
    assert(await page.isVisible("#listing_longitude"))
    await page.fill("#listing_address", "No match on this road")
    await page.waitForFunction(()=>document.querySelector("#listing_latitude").value==="")
    assert.equal(await page.inputValue("#listing_longitude"), "")
    await page.fill("#listing_address", "20, Gurney Plaza, Persiaran Gurney")
    await page.waitForSelector("#pin-matched")
    assert.equal(await page.inputValue("#listing_latitude"), "5.44")
    await page.click("#clear-pin")
    await page.waitForFunction(()=>!document.querySelector("#pin-matched"))
    await page.fill("#listing_title","Updated title")
    await fits()
    await go("/listings/401/edit")
    await page.click("#property-area > summary")
    await page.locator("#location-picker").scrollIntoViewIfNeeded()
    await page.waitForSelector("#location-picker .leaflet-overlay-pane path")
    await page.click("#clear-pin")
    await page.waitForSelector("#location-picker .leaflet-overlay-pane path",{state:"detached"})
    assert.equal(await page.inputValue("#listing_latitude"),"")
    await page.locator("#location-picker").click({position:{x:93,y:69}})
    await page.waitForSelector("#location-picker .leaflet-overlay-pane path")
    const lat = await page.inputValue("#listing_latitude")
    const lon = await page.inputValue("#listing_longitude")
    assert.match(lat,/^5\.\d\d$/)
    assert.match(lon,/^100\.\d\d$/)
    assert.notEqual(lat,"5.44")
    await page.waitForSelector("#listing-saved")
    await fits()
    await page.click("#listing-editor button[type=submit].primary")
    await page.waitForURL(root+"/listings/401")
    offline = true
    await go("/homes/401")
    assert.deepEqual(JSON.parse(await page.getAttribute("#home-map","data-points")),[[Number(lat),Number(lon)]])
    await page.click("#home-area summary")
    await page.locator("#home-map").scrollIntoViewIfNeeded()
    await page.waitForSelector("#home-area .map-warning:visible")
    await page.waitForSelector("#public-enquiry")
    offline = false
    await go("/listings/401/edit")
    await page.fill("#listing_area", "Kota Kinabalu")
    await page.fill("#listing_address", "Unit 7C, Jalan Gaya, 88000 Kota Kinabalu, Sabah")
    await page.locator("#use-location").filter({hasText:"Sabah"}).waitFor()
    assert.equal(await page.inputValue("#listing_latitude"),lat)
    await page.click("#use-location")
    await page.waitForSelector("#pin-matched")
    const pin = await Promise.all(["latitude","longitude"].map(async key =>
      Number(await page.inputValue("#listing_" + key))))
    assert(Math.abs(pin[0]-5.98) < 0.04 && Math.abs(pin[1]-116.08) < 0.04)
    await page.click("#listing-editor button[type=submit].primary")
    await page.waitForURL(root+"/listings/401")
    await go("/homes/401")
    assert.deepEqual(JSON.parse(await page.getAttribute("#home-map","data-points")),[pin])
    assert(!(await page.content()).includes("Unit 7C"))
    await go("/")
    await page.click("#show-map")
    await page.locator("#results-map").scrollIntoViewIfNeeded()
    await page.waitForSelector("#results-map .area-pin")
    await page.selectOption("#filter_area","Kota Kinabalu")
    await page.waitForFunction(()=>document.querySelectorAll(".area-pin").length===1)
    await fits()
    await reset()
    assert.deepEqual(errors,[])
    console.log(width,lang,"map filters, address lookup, coordinate autosave, manual override, save and unavailable tiles passed")
  } catch(error) {
    console.error(new URL(page.url()).pathname, errors)
    if (process.env.SQUARE_SNAPSHOTS) await page.screenshot({path:"tmp/l10n/map-error.png"})
    throw error
  } finally { await page.close() }
}

;(async () => {
  const browser = await chromium.launch({executablePath:process.env.CHROMIUM || "/usr/bin/chromium"})
  try {
    await check(browser,375,"ms")
    await check(browser,1440,"zh")
  } finally { await browser.close() }
})().catch(error => { console.error(error); process.exitCode = 1 })
