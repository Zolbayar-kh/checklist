// Oddo service worker: instant start from the saved app, background updates, offline fallback, push.
const CACHE = 'checklist-v117';
const CORE = ['./', 'index.html', 'config.js', 'vendor/supabase.js', 'manifest.webmanifest',
  'icons/icon-192.png', 'icons/icon-512.png', 'icons/apple-touch-icon.png'];

self.addEventListener('install', e => {
  e.waitUntil(caches.open(CACHE).then(c => c.addAll(CORE)).catch(() => {}).then(() => self.skipWaiting()));
});

self.addEventListener('activate', e => {
  e.waitUntil(caches.keys()
    .then(keys => Promise.all(keys.filter(k => k !== CACHE).map(k => caches.delete(k))))
    .then(() => self.clients.claim()));
});

// App shell: answer from the saved copy instantly, refresh it in the background,
// and tell the open app when a newer version has been saved (stale-while-revalidate).
// Other same-origin files: network first, saved copy when offline.
const SHELL = /\/(index\.html)?$/;
function tagOf(r) { return r ? (r.headers.get('etag') || r.headers.get('last-modified') || r.headers.get('content-length') || '') : ''; }
async function refresh(req, old) {
  try {
    const res = await fetch(req, { cache: 'no-cache' });
    if (!res || !res.ok) return null;
    const c = await caches.open(CACHE);
    await c.put('index.html', res.clone());
    if (old && tagOf(old) && tagOf(res) && tagOf(old) !== tagOf(res)) {
      const list = await self.clients.matchAll({ type: 'window' });
      list.forEach(w => w.postMessage({ type: 'update' }));
    }
    return res;
  } catch (e) { return null; }
}
self.addEventListener('fetch', e => {
  const req = e.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  if (url.origin !== location.origin) return; // Supabase, fonts etc. go straight to the network
  const shell = req.mode === 'navigate' && SHELL.test(url.pathname.replace(/\/checklist\b/, ''));
  if (shell) {
    e.respondWith(caches.match('index.html').then(hit => {
      const net = refresh(req, hit);
      if (hit) { e.waitUntil(net); return hit; }
      return net.then(r => r || caches.match('./') || Response.error());
    }));
    return;
  }
  // versioned assets (library, icons): saved copy first; the cache is renewed with every release
  if (/\/(vendor|icons)\//.test(url.pathname)) {
    e.respondWith(caches.match(req, { ignoreSearch: true }).then(hit => hit || fetch(req).then(res => {
      if (res && res.ok) { const copy = res.clone(); caches.open(CACHE).then(c => c.put(req, copy)); }
      return res;
    })));
    return;
  }
  e.respondWith(
    fetch(req, { cache: 'no-cache' }).then(res => {
      if (res && res.ok) { const copy = res.clone(); caches.open(CACHE).then(c => c.put(req, copy)); }
      return res;
    }).catch(() => caches.match(req, { ignoreSearch: true })
      .then(hit => hit || (req.mode === 'navigate' ? caches.match('index.html') : Response.error())))
  );
});

// Push notifications (sent by the Supabase "push" function)
self.addEventListener('push', e => {
  let m = {};
  try { m = e.data ? e.data.json() : {}; } catch (err) { m = { title: 'Oddo', body: e.data ? e.data.text() : '' }; }
  e.waitUntil(self.registration.showNotification(m.title || 'Oddo', {
    body: m.body || '', tag: m.tag || undefined, renotify: !!m.tag,
    icon: 'icons/icon-192.png', badge: 'icons/icon-192.png', data: { url: m.url || '' }
  }));
});
self.addEventListener('notificationclick', e => {
  e.notification.close();
  const q = (e.notification.data && e.notification.data.url) || '';
  const target = new URL('./' + q, self.registration.scope).href;
  e.waitUntil(self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then(list => {
    for (const c of list) {
      if (c.url.startsWith(self.registration.scope) && 'focus' in c) { c.postMessage({ type: 'nav', url: q }); return c.focus(); }
    }
    return self.clients.openWindow(target);
  }));
});
