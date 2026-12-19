"use strict";
// Keeps a copy of the app's own files. Internet first (so customers get the newest page),
// the saved copy only when there is no internet. Bookings themselves always need internet.
const CACHE_NAME = "picklebook-v1";
const FILES = [
  "./", "index.html", "style.css", "config.js", "common.js", "booking.js", "pwa.js",
  "manifest.webmanifest", "icons/favicon.svg", "icons/icon-192.png",
];

self.addEventListener("install", (event) => {
  event.waitUntil(caches.open(CACHE_NAME).then((cache) => cache.addAll(FILES)));
  self.skipWaiting();
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((names) => Promise.all(names.filter((n) => n.startsWith("picklebook-") && n !== CACHE_NAME).map((n) => caches.delete(n))))
      .then(() => self.clients.claim()),
  );
});

self.addEventListener("fetch", (event) => {
  const request = event.request;
  if (request.method !== "GET" || new URL(request.url).origin !== self.location.origin) return;
  event.respondWith(
    fetch(request)
      .then((response) => {
        if (response.ok) {
          const copy = response.clone();
          caches.open(CACHE_NAME).then((cache) => cache.put(request, copy));
        }
        return response;
      })
      .catch(() => caches.match(request, { ignoreSearch: true }).then((saved) => saved || Response.error())),
  );
});
