// One worker for all languages. Keep only the display preference, never records.
self.addEventListener("install", event => event.waitUntil(self.skipWaiting()))
self.addEventListener("activate", event => event.waitUntil(self.clients.claim()))
self.addEventListener("message", event => {
  const language = event.data?.language
  if (!Object.hasOwn(offlinePages, language)) return
  event.waitUntil(caches.open("square-preferences").then(cache =>
    cache.put("/__language", new Response(language))))
})

async function offline() {
  const preference = await caches.match("/__language").catch(() => null)
  const language = await preference?.text()
  return new Response(offlinePages[language] || offlinePages.en, {
    status: 503,
    headers: {"Content-Type":"text/html; charset=utf-8","Cache-Control":"no-store","Referrer-Policy":"no-referrer"}
  })
}

self.addEventListener("fetch", event => {
  if (event.request.mode !== "navigate" || event.request.method !== "GET") return
  event.respondWith(fetch(event.request).catch(offline))
})
