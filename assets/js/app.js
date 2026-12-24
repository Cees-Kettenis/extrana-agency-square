// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// You can include dependencies in two ways.
//
// The simplest option is to put them in assets/vendor and
// import them using relative paths:
//
//     import "../vendor/some-package.js"
//
// Alternatively, you can `npm install some-package --prefix assets` and import
// them using a path starting with the package name:
//
//     import "some-package"
//
// If you have dependencies that try to import CSS, esbuild will generate a separate `app.css` file.
// To load it, simply add a second `<link>` to your `root.html.heex` file.

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/square"
import topbar from "../vendor/topbar"
import ListingMap from "./listing_map"

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks: {...colocatedHooks, ListingMap},
})

// Show progress bar on live navigation and form submits
window.addEventListener("phx:page-loading-start", () => {
  const colour = getComputedStyle(document.documentElement).getPropertyValue("--highlight").trim()
  topbar.config({barColors: {0: colour}, shadowColor: "rgba(0, 0, 0, .3)"})
  topbar.show(300)
})
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

// connect if there are any LiveViews on the page
liveSocket.connect()

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

// The lines below enable quality of life phoenix_live_reload
// development features:
//
//     1. stream server logs to the browser console
//     2. click on elements to jump to their definitions in your code editor
//
if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ({detail: reloader}) => {
    // Enable server log streaming to client.
    // Disable with reloader.disableServerLogs()
    reloader.enableServerLogs()

    // Open configured PLUG_EDITOR at file:line of the clicked element's HEEx component
    //
    //   * click with "c" key pressed to open at caller location
    //   * click with "d" key pressed to open at function component definition location
    let keyDown
    window.addEventListener("keydown", e => keyDown = e.key)
    window.addEventListener("keyup", _e => keyDown = null)
    window.addEventListener("click", e => {
      if(keyDown === "c"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtCaller(e.target)
      } else if(keyDown === "d"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtDef(e.target)
      }
    }, true)

    window.liveReloader = reloader
  })
}


window.addEventListener("keydown", event => {
  if (event.key === "/" && !event.target.closest("input, textarea, select, [contenteditable]")) {
    const input = document.querySelector("#global-search input")
    if (input) {
      event.preventDefault()
      input.focus()
    }
  }
})
window.addEventListener("square:print", () => window.print())

window.addEventListener("square:fill-rent", ({target: button}) => {
  const amount = button.form.elements.namedItem("payment[amount]")
  amount.value = button.dataset.amount
  amount.dispatchEvent(new Event("input", {bubbles: true}))
  amount.focus()
})

// Plain HTTP on a local network may only allow manual copying.
window.addEventListener("square:copy", async ({target: button}) => {
  const source = document.getElementById(button.dataset.source)
  if (!source) return
  const label = button.textContent
  try {
    await navigator.clipboard.writeText(source.value ?? source.textContent)
    button.textContent = document.body.dataset.copied
  } catch {
    if (source.select) {
      source.focus()
      source.select()
    } else {
      const range = document.createRange()
      range.selectNodeContents(source)
      const selection = window.getSelection()
      selection.removeAllRanges()
      selection.addRange(range)
    }
    button.textContent = document.body.dataset.selectCopy
  }
  button.disabled = true
  setTimeout(() => {
    button.textContent = label
    button.disabled = false
  }, 2200)
})

// Language is a non-sensitive display preference. Reloading also resets the
// connected LiveView process, so confirm before discarding unfinished data.
const editedForms = new Set()
document.addEventListener("input", ({target}) => {
  if (target.form && target.form.id !== "global-search" && target.matches("input,textarea,select")) {
    editedForms.add(target.form)
  }
})
document.addEventListener("submit", ({target}) => editedForms.delete(target))
window.addEventListener("phx:page-loading-stop", () => {
  for (const form of editedForms) if (!form.isConnected) editedForms.delete(form)
})
document.addEventListener("change", ({target}) => {
  if (target.id !== "language") return
  const language = target.value
  if (!["en","ms","zh"].includes(language) || language === document.documentElement.lang) return
  if ([...editedForms].some(form => form.isConnected && form.querySelector('button[type=submit],button:not([type])')) &&
      !window.confirm(document.body.dataset.languageWarning)) {
    target.value = document.documentElement.lang
    return
  }
  const secure = location.protocol === "https:" ? "; Secure" : ""
  document.cookie = `square_locale=${language}; Max-Age=31536000; Path=/; SameSite=Lax${secure}`
  // Navigate with GET, including on a form validation response.
  location.replace(location.pathname + location.search)
})

if (window.isSecureContext && "serviceWorker" in navigator) {
  navigator.serviceWorker.register("/sw.js")
    .then(() => navigator.serviceWorker.ready)
    .then(reg => reg.active?.postMessage({ language: document.documentElement.lang }))
    .catch(() => {})
  let install
  const showInstall = () => {
    const button = document.getElementById("install-app")
    if (button) button.hidden = !install
  }
  window.addEventListener("beforeinstallprompt", event => {
    event.preventDefault()
    install = event
    showInstall()
  })
  window.addEventListener("phx:page-loading-stop", showInstall)
  window.addEventListener("click", event => {
    if (event.target.id === "install-app" && install) {
      install.prompt()
      install = null
      showInstall()
    }
  })
}
