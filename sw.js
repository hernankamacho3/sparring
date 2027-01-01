/* SPARRING service worker: red primero para no servir una versión vieja,
   caché como respaldo sin conexión. Solo mismo origen: la API de cuentas
   y datos nunca pasa por acá, y la sesión vive en localStorage. */
var CACHE='sparring-isotipo-v1';
var CORE=['./','./index.html','./manifest.webmanifest','./icon-isotipo-192.png','./icon-isotipo-512.png','./icon-isotipo-maskable-512.png'];
self.addEventListener('install',function(e){
  e.waitUntil(caches.open(CACHE).then(function(c){return c.addAll(CORE);})
    .then(function(){return self.skipWaiting();}).catch(function(){}));
});
self.addEventListener('activate',function(e){
  e.waitUntil(caches.keys().then(function(keys){
    return Promise.all(keys.filter(function(k){return k!==CACHE;})
      .map(function(k){return caches.delete(k);}));
  }).then(function(){return self.clients.claim();}));
});
self.addEventListener('fetch',function(e){
  var url=new URL(e.request.url);
  if(e.request.method!=='GET'||url.origin!==location.origin) return;
  if(e.request.mode==='navigate'){
    e.respondWith(fetch(e.request).then(function(res){
      var copy=res.clone();
      caches.open(CACHE).then(function(c){c.put('./index.html',copy);});
      return res;
    }).catch(function(){return caches.match('./index.html');}));
    return;
  }
  e.respondWith(caches.match(e.request).then(function(hit){
    var net=fetch(e.request).then(function(res){
      if(res.ok){var copy=res.clone();
        caches.open(CACHE).then(function(c){c.put(e.request,copy);});}
      return res;
    }).catch(function(){return hit;});
    return hit||net;
  }));
});
