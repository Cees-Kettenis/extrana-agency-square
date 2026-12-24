// Run before the first stylesheet so a saved preference applies at first paint.
(() => {
  const key = "square.theme"
  const dark = window.matchMedia("(prefers-color-scheme: dark)")
  const root = document.documentElement
  let choice = "system"

  function render() {
    root.dataset.appearance = choice
    root.dataset.theme = choice === "system" ? (dark.matches ? "dark" : "light") : choice
    const select = document.getElementById("theme")
    if (select) select.value = choice
  }

  function restore() {
    try {
      const saved = localStorage.getItem(key)
      choice = saved === "dark" || saved === "light" ? saved : "system"
    } catch {
      // Storage may be blocked. The picker still works for this page.
    }
    render()
  }

  restore()
  document.addEventListener("DOMContentLoaded", render)
  window.addEventListener("phx:page-loading-stop", render)
  window.addEventListener("pageshow", restore)
  window.addEventListener("storage", event => {
    if (event.key === key || event.key === null) restore()
  })
  dark.addEventListener("change", render)
  document.addEventListener("change", event => {
    if (event.target.id !== "theme") return
    choice = event.target.value
    render()
    try {
      if (choice === "system") localStorage.removeItem(key)
      else localStorage.setItem(key, choice)
    } catch {
      // Keep this tab's in-memory selection.
    }
  })
})()
