// Adapted from Pogomeetups' AtlasMap. Load local Leaflet only for visible maps.
let library
function leaflet() {
  if (!library) {
    const css = document.createElement("link")
    css.rel = "stylesheet"
    css.href = "/vendor/leaflet/leaflet.css"
    const script = document.createElement("script")
    script.src = "/vendor/leaflet/leaflet.js"
    library = Promise.all([css, script].map(asset => new Promise((resolve, reject) => {
      asset.onload = resolve
      asset.onerror = reject
      document.head.append(asset)
    }))).then(() => window.L).catch(error => {
      library = null
      throw error
    })
  }
  return library
}

export default {
  mounted() {
    this.data = this.el.dataset
    this.warning = this.el.nextElementSibling
    this.listener = new AbortController()
    if (this.data.mode === "edit") this.bindEditor()
    this.resize = new ResizeObserver(() => this.map?.invalidateSize())
    this.resize.observe(this.el)
    this.visible = new IntersectionObserver(([entry]) => {
      if (!entry.isIntersecting) return
      this.visible.disconnect()
      leaflet().then(L => {
        if (!this.listener.signal.aborted) this.start(L)
      }).catch(() => { this.warning.hidden = false })
    })
    this.visible.observe(this.el)
  },

  start(L) {
    this.L = L
    this.map = L.map(this.el, {scrollWheelZoom: false, zoomControl: false, maxZoom: 17})
    L.control.zoom({zoomInTitle: this.data.zoomIn, zoomOutTitle: this.data.zoomOut}).addTo(this.map)
    this.map.attributionControl.setPrefix(false)
    L.tileLayer(this.data.tileUrl, {
      // Send the origin for attribution, never the path, filters or access tokens.
      referrerPolicy: "origin",
      attribution: '&copy; <a href="https://www.openstreetmap.org/copyright" target="_blank" rel="noopener noreferrer">OpenStreetMap</a>'
    }).on("tileerror", () => { this.warning.hidden = false })
      .on("load", () => { this.warning.hidden = !!this.el.querySelector(".leaflet-tile-loaded") })
      .addTo(this.map)
    this.markers = L.featureGroup().addTo(this.map)
    if (this.data.mode === "edit") {
      this.map.doubleClickZoom.disable()
      this.map.on("click", ({latlng}) => {
        const {lat, lng} = latlng.wrap()
        this.setPin(lat.toFixed(2), lng.toFixed(2))
      })
    }
    this.updated()
  },

  updated() {
    if (this.data.mode === "edit") {
      // LiveView updates the sibling coordinate fields in the same patch.
      cancelAnimationFrame(this.frame)
      this.frame = requestAnimationFrame(() => this.drawInput())
      return
    }
    if (!this.map) return
    if (this.data.mode === "results") return this.results()
    if (this.data.mode === "home") return this.circle(JSON.parse(this.data.points)[0])
  },

  results() {
    const L = this.L
    if (this.data.points !== this.lastPoints) {
      this.lastPoints = this.data.points
      this.markers.clearLayers()
      for (const pin of JSON.parse(this.lastPoints)) {
        const number = document.createElement("span")
        number.textContent = pin.id
        const icon = L.divIcon({className: "area-pin", html: number, iconSize: [36,36]})
        const marker = L.marker([pin.lat, pin.lng], {icon, title: pin.label, riseOnHover: true})
        marker.on("click", () => this.pushEvent("pin", {id: String(pin.id)}))
        marker.on("add", () => {
          const element = marker.getElement()
          element.dataset.pin = pin.id
          element.setAttribute("aria-label", pin.label)
        })
        marker.addTo(this.markers)
      }
      this.map.fitBounds(this.markers.getBounds(), {padding: [42,42], maxZoom: 14, animate: false})
    }
    this.markers.eachLayer(marker => {
      const pin = marker.getElement()
      pin.setAttribute("aria-pressed", String(pin.dataset.pin === this.data.selected))
    })
  },

  bindEditor() {
    const editor = this.el.closest(".map-editor")
    const opts = {signal: this.listener.signal}
    this.lat = editor.querySelector("#listing_latitude")
    this.lon = editor.querySelector("#listing_longitude")
    this.clear = editor.querySelector("#clear-pin")
    this.clear.addEventListener("click", () => this.setPin("", ""), opts)
    for (const input of [this.lat, this.lon]) input.addEventListener("change", () => this.drawInput(), opts)
    this.drawInput()
  },

  setPin(lat, lon) {
    this.lat.value = lat
    this.lon.value = lon
    this.drawInput()
    // The existing listing form serializes both coordinates in one change.
    this.lat.dispatchEvent(new Event("input", {bubbles: true}))
  },

  drawInput() {
    const lat = this.lat.valueAsNumber, lon = this.lon.valueAsNumber
    this.clear.disabled = !this.lat.value && !this.lon.value
    if (!this.map) return
    if (Math.abs(lat) <= 90 && Math.abs(lon) <= 180) {
      // Keep the current neighbourhood in view when clearing or replacing a pin.
      this.lastBounds = this.data.bounds
      this.circle([Number(lat.toFixed(2)), Number(lon.toFixed(2))])
    } else {
      this.lastCircle = null
      this.markers.clearLayers()
      if (this.lastBounds !== this.data.bounds) {
        this.lastBounds = this.data.bounds
        this.map.fitBounds(JSON.parse(this.lastBounds), {padding: [12,12], maxZoom: 12, animate: false})
      }
    }
  },

  circle(point) {
    const key = point.join(",")
    if (key === this.lastCircle) return
    this.lastCircle = key
    this.markers.clearLayers()
    this.L.circle(point, {
      radius: 800, color: "#005fa7", weight: 2, fillOpacity: 0.16, interactive: false
    }).addTo(this.markers)
    if (!this.map.getZoom() || this.map.getZoom() < 12 || this.data.mode === "home") {
      this.map.fitBounds(this.L.latLng(point).toBounds(1600), {padding: [12,12], animate: false})
    } else if (!this.map.getBounds().contains(point)) {
      this.map.setView(point, Math.min(this.map.getZoom(), 14), {animate: false})
    }
  },

  destroyed() {
    cancelAnimationFrame(this.frame)
    this.listener.abort()
    this.resize.disconnect()
    this.visible.disconnect()
    this.map?.remove()
  }
}
