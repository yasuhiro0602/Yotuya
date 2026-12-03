// 上智生のみかた — prototype service worker (same-origin only)
//
// VERSION is stamped at deploy time by deploy/deploy_prototype.py: the
// __INDEX_HASH__ placeholder below is replaced with the first 10 hex chars
// of the deployed index.html's MD5. Every index change therefore produces a
// byte-different sw.js, so browsers always pick up the new service worker
// (and, on activate, the old cache is deleted). Never hardcode a version
// here — if the placeholder is missing, the deploy script refuses to run.
const VERSION = "__INDEX_HASH__";
const CACHE_NAME = "sophia-prototype-" + VERSION;

const PRECACHE_URLS = [
  "./",
  "./index.html",
  "./courses-light.js",
  "./manifest.webmanifest",
  "./splash.jpg",
  "./icons/icon-192.png",
  "./icons/icon-512.png",
  "./icons/icon-180.png",
];

self.addEventListener("install", (event) => {
  event.waitUntil(
    caches
      .open(CACHE_NAME)
      .then((cache) =>
        // Add one by one so a single failure cannot break SW installation.
        Promise.allSettled(
          PRECACHE_URLS.map((url) =>
            cache.add(url).catch((err) => {
              console.warn("[sw] precache failed:", url, err);
            })
          )
        )
      )
      .then(() => self.skipWaiting())
  );
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((keys) =>
        Promise.all(
          keys
            .filter((key) => key !== CACHE_NAME)
            .map((key) => caches.delete(key))
        )
      )
      .then(() => self.clients.claim())
  );
});

function isNavigationRequest(request, url) {
  return (
    request.mode === "navigate" ||
    url.pathname === "/" ||
    url.pathname.endsWith("/") ||
    url.pathname.endsWith("/index.html")
  );
}

self.addEventListener("fetch", (event) => {
  const { request } = event;
  if (request.method !== "GET") return;
  const url = new URL(request.url);
  // Same-origin only: Firebase / Google / CDN traffic goes straight to network.
  if (url.origin !== self.location.origin) return;

  if (isNavigationRequest(request, url)) {
    // NETWORK-FIRST for the app shell: always serve the freshest index.html
    // the server has; the cache is only an offline fallback. The fresh copy
    // replaces the cached one so the fallback stays current too.
    event.respondWith(
      fetch(request)
        .then((response) => {
          if (response && response.ok) {
            const clone = response.clone();
            event.waitUntil(
              caches
                .open(CACHE_NAME)
                .then((cache) => cache.put(request, clone))
                .catch(() => {})
            );
          }
          return response;
        })
        .catch(() =>
          caches
            .match(request, { ignoreSearch: true })
            .then(
              (cached) =>
                cached ||
                caches.match("./index.html", { ignoreSearch: true })
            )
        )
    );
    return;
  }

  // STALE-WHILE-REVALIDATE for everything else (courses data, icons,
  // splash, manifest): instant from cache when present, but always refetch
  // in the background so the cache converges to the deployed version.
  event.respondWith(
    caches.match(request, { ignoreSearch: true }).then((cached) => {
      const network = fetch(request)
        .then((response) => {
          if (response && response.ok) {
            const clone = response.clone();
            caches
              .open(CACHE_NAME)
              .then((cache) => cache.put(request, clone))
              .catch(() => {});
          }
          return response;
        })
        .catch(() => cached);
      if (cached) {
        // Keep the SW alive until the background refresh lands.
        event.waitUntil(network.catch(() => {}));
        return cached;
      }
      return network;
    })
  );
});
