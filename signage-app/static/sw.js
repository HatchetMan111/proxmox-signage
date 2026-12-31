/* Digital Signage – Service Worker.
   Cacht NUR statische Assets und die Player-Shell (online-only App: die
   Playlist kommt immer live vom Server). /api/*, /media/* und alles außer GET
   werden nie gecacht; ohne Netz zeigt der Player eine klare Offline-Meldung
   statt einer weißen Seite. */
'use strict';

const CACHE = 'signage-shell-v1';
const SHELL = [
  '/static/icon-192.png',
  '/static/icon-512.png',
  '/static/apple-touch-icon.png',
  '/manifest.webmanifest',
];

const OFFLINE_HTML = `<!doctype html>
<html lang="de"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Offline – Digital Signage</title>
<style>html,body{height:100%;margin:0;background:#000;color:#ddd;font-family:system-ui,sans-serif;display:flex;align-items:center;justify-content:center;text-align:center;padding:1.5rem}div{max-width:32ch}h1{font-size:1.4rem}p{color:#888;font-size:.95rem;line-height:1.5}</style>
</head><body><div><h1>📡 Keine Verbindung</h1>
<p>Der Signage-Server ist gerade nicht erreichbar. Die Seite versucht es automatisch wieder, sobald eine Verbindung besteht.</p></div>
<script>setInterval(() => location.reload(), 15000)</script></body></html>`;

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(CACHE).then((cache) => cache.addAll(SHELL)).then(() => self.skipWaiting())
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((k) => k !== CACHE).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return;
  // Live-Daten und Medien nie cachen
  if (url.pathname.startsWith('/api/') || url.pathname.startsWith('/media/')) return;

  if (url.pathname.startsWith('/static/')) {
    // Statische Assets: cache-first, bei Bedarf nachladen und ablegen
    event.respondWith(
      caches.match(req).then((hit) => hit || fetch(req).then((res) => {
        if (res.ok) {
          const copy = res.clone();
          caches.open(CACHE).then((cache) => cache.put(req, copy));
        }
        return res;
      }))
    );
    return;
  }

  if (req.mode === 'navigate') {
    // Seiten: Netz zuerst; nur Player-Shell und Login offline aus dem Cache
    event.respondWith(
      fetch(req).then((res) => {
        if (res.ok && (url.pathname === '/player' || url.pathname.startsWith('/player/') || url.pathname === '/admin/login')) {
          const copy = res.clone();
          caches.open(CACHE).then((cache) => cache.put(req, copy));
        }
        return res;
      }).catch(() => caches.match(req).then((hit) => hit ||
        new Response(OFFLINE_HTML, { status: 503, headers: { 'Content-Type': 'text/html; charset=utf-8' } })
      ))
    );
  }
});
