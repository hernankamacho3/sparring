// Sparring — service worker mínimo y seguro.
// Cachea SOLO el shell estático (./, manifest, íconos).
// Nunca cachea llamadas a supabase.co ni respuestas con tokens:
// todo lo que no sea shell del mismo origen va directo a la red, sin tocar caché.
'use strict';

const CACHE = 'sparring-shell-v4.11';
const SHELL = ['./', './manifest.webmanifest', './icon-192.png', './icon-512.png'];
const SHELL_PATHS = new Set(
  SHELL.map((path) => new URL(path, self.registration.scope).pathname)
);

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches
      .open(CACHE)
      .then((cache) => cache.addAll(SHELL))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((keys) =>
        Promise.all(keys.filter((key) => key !== CACHE).map((key) => caches.delete(key)))
      )
      .then(() => self.clients.claim())
  );
});

function hasToken(url) {
  return /(access_token|refresh_token|id_token|token|code)=/i.test(url.search + url.hash);
}

self.addEventListener('fetch', (event) => {
  const { request } = event;
  const url = new URL(request.url);

  // Solo GET del mismo origen. Supabase (supabase.co) y cualquier otro
  // origen pasan directo a la red, sin caché de por medio.
  if (request.method !== 'GET' || url.origin !== self.location.origin) return;
  if (request.headers.has('Authorization') || hasToken(url)) return;

  // Navegación: network-first; la copia en caché de ./ es solo fallback offline.
  if (request.mode === 'navigate') {
    event.respondWith(
      fetch(request)
        .then((response) => {
          if (response.ok && response.type === 'basic') {
            const copy = response.clone();
            caches.open(CACHE).then((cache) => cache.put('./', copy));
          }
          return response;
        })
        .catch(() => caches.match('./'))
    );
    return;
  }

  // Resto del shell (manifest, íconos): cache-first con refresco en segundo plano.
  if (SHELL_PATHS.has(url.pathname)) {
    event.respondWith(
      caches.match(request).then((cached) => {
        const network = fetch(request)
          .then((response) => {
            if (response.ok && response.type === 'basic') {
              const copy = response.clone();
              caches.open(CACHE).then((cache) => cache.put(request, copy));
            }
            return response;
          })
          .catch(() => cached);
        return cached || network;
      })
    );
  }
  // Cualquier otra ruta del mismo origen: red directa, sin cachear.
});
