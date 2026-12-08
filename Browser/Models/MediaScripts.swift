import Foundation

/// Page scripts for finding and downloading pictures and videos.
enum MediaScripts {
    static let messageHandlerName = "shieldsMedia"

    /// Long-press a picture or video (even under overlays, as in Telegram and
    /// WhatsApp Web) to save it. Normal pictures keep the built-in menu.
    static let longPressSource = #"""
(function () {
  if (window.__shieldsLongPress) return;
  window.__shieldsLongPress = true;
  var style = document.createElement('style');
  style.textContent = 'video, img[src^="blob:"], img[src^="data:"] { -webkit-touch-callout: none !important; }';
  function addStyle() {
    var root = document.head || document.documentElement;
    if (root) { root.appendChild(style); return true; }
    return false;
  }
  if (!addStyle()) document.addEventListener('DOMContentLoaded', addStyle);
  var timer = null, sx = 0, sy = 0;
  function abs(u) { try { return new URL(u, document.baseURI).href; } catch (e) { return null; } }
  function background(el) {
    var bg = getComputedStyle(el).backgroundImage;
    var m = bg && bg.match(/url\(["']?([^"')]+)["']?\)/);
    return m ? m[1] : null;
  }
  function find(x, y) {
    var els = document.elementsFromPoint(x, y);
    for (var i = 0; i < els.length; i++) {
      var el = els[i];
      if (el.tagName === 'VIDEO') {
        var src = el.currentSrc || el.src;
        if (!src) { var s = el.querySelector('source[src]'); if (s) src = s.src; }
        if (src) return { kind: 'video', src: abs(src) };
      }
      if (el.tagName === 'IMG') {
        var isrc = el.currentSrc || el.src;
        if (!isrc) continue;
        var local = /^(blob|data):/.test(isrc);
        // The built-in menu already offers to save normal pictures that are touched directly.
        if (!local && i === 0) return null;
        return { kind: 'image', src: abs(isrc) };
      }
    }
    for (var j = 0; j < els.length && j < 6; j++) {
      var u = background(els[j]);
      if (!u) continue;
      var r = els[j].getBoundingClientRect();
      if (r.width >= 60 && r.height >= 60) return { kind: 'image', src: abs(u) };
    }
    return null;
  }
  function cancel() { if (timer) { clearTimeout(timer); timer = null; } }
  document.addEventListener('touchstart', function (e) {
    cancel();
    if (e.touches.length !== 1) return;
    sx = e.touches[0].clientX; sy = e.touches[0].clientY;
    timer = setTimeout(function () {
      timer = null;
      var media = find(sx, sy);
      if (!media || !media.src) return;
      try { window.getSelection().removeAllRanges(); } catch (err) {}
      try { window.webkit.messageHandlers.shieldsMedia.postMessage(media); } catch (err) {}
    }, 600);
  }, { capture: true, passive: true });
  document.addEventListener('touchmove', function (e) {
    if (!timer || !e.touches.length) return;
    if (Math.abs(e.touches[0].clientX - sx) > 10 || Math.abs(e.touches[0].clientY - sy) > 10) cancel();
  }, { capture: true, passive: true });
  document.addEventListener('touchend', cancel, { capture: true, passive: true });
  document.addEventListener('touchcancel', cancel, { capture: true, passive: true });
  window.addEventListener('scroll', cancel, { capture: true, passive: true });
})();
"""#

    /// Lists the pictures and videos on the page (run with callAsyncJavaScript).
    static let scanSource = #"""
const out = [];
const seen = new Set();
function abs(u) { try { return new URL(u, document.baseURI).href; } catch (e) { return null; } }
function thumbFrom(el, w, h) {
  try {
    if (!w || !h) return null;
    const c = document.createElement('canvas');
    const s = Math.min(1, 200 / Math.max(w, h));
    c.width = Math.max(1, Math.round(w * s));
    c.height = Math.max(1, Math.round(h * s));
    c.getContext('2d').drawImage(el, 0, 0, c.width, c.height);
    return c.toDataURL('image/jpeg', 0.6);
  } catch (e) { return null; }
}
function add(kind, src, el, w, h, poster) {
  if (!src || out.length >= 300) return;
  if (!/^(https?:|blob:|data:)/.test(src)) return;
  if (src.startsWith('data:') && src.length < 400) return;
  const key = kind + '|' + src;
  if (seen.has(key)) return;
  seen.add(key);
  let thumb = null;
  const local = src.startsWith('blob:') || src.startsWith('data:');
  if (el && el.tagName === 'IMG' && local && el.complete) thumb = thumbFrom(el, el.naturalWidth, el.naturalHeight);
  if (el && el.tagName === 'VIDEO' && !poster && el.readyState >= 2) thumb = thumbFrom(el, el.videoWidth, el.videoHeight);
  out.push({ kind: kind, src: src, width: Math.round(w) || 0, height: Math.round(h) || 0, poster: poster || null, thumb: thumb });
}
function videoSource(v) {
  let src = v.currentSrc || v.src;
  if (!src) { const s = v.querySelector('source[src]'); if (s) src = s.src; }
  return src ? abs(src) : null;
}
function scan(doc) {
  doc.querySelectorAll('video').forEach(function (v) {
    add('video', videoSource(v), v, v.videoWidth || v.clientWidth, v.videoHeight || v.clientHeight, v.poster ? abs(v.poster) : null);
  });
  doc.querySelectorAll('img').forEach(function (img) {
    const w = img.naturalWidth, h = img.naturalHeight;
    if (img.complete && w && h && w < 48 && h < 48) return;
    add('image', abs(img.currentSrc || img.src), img, w || img.width, h || img.height, null);
  });
  const all = doc.querySelectorAll('body *');
  const view = doc.defaultView;
  for (let i = 0; i < all.length && i < 5000; i++) {
    const el = all[i];
    const bg = view.getComputedStyle(el).backgroundImage;
    if (!bg || bg === 'none') continue;
    const m = bg.match(/url\(["']?([^"')]+)["']?\)/);
    if (!m) continue;
    const r = el.getBoundingClientRect();
    if (r.width < 60 || r.height < 60) continue;
    add('image', abs(m[1]), null, r.width, r.height, null);
  }
  doc.querySelectorAll('iframe').forEach(function (f) {
    try { if (f.contentDocument) scan(f.contentDocument); } catch (e) {}
  });
}
scan(document);
return JSON.stringify(out);
"""#

    /// Downloads one item inside the page, so it works for blob: files and
    /// signed-in content. Arguments: src, kind. Returns { id, size, type }.
    static let prepareSource = #"""
const cache = window.__shieldsGrab || (window.__shieldsGrab = {});
async function fromRanges(first, type) {
  const range = first.headers.get('Content-Range') || '';
  const m = range.match(/bytes\s+(\d+)-(\d+)\/(\d+|\*)/);
  const total = m && m[3] !== '*' ? parseInt(m[3], 10) : 0;
  const parts = [await first.blob()];
  let got = parts[0].size;
  let guard = 0;
  while (total && got < total && guard++ < 50000) {
    const r = await fetch(src, { credentials: 'include', headers: { Range: 'bytes=' + got + '-' } });
    if (r.status === 200) return await r.blob();
    if (r.status !== 206) throw new Error('HTTP ' + r.status);
    const b = await r.blob();
    if (!b.size) break;
    parts.push(b);
    got += b.size;
  }
  return new Blob(parts, { type: type });
}
async function viaFetch() {
  const options = { credentials: 'include' };
  if (/^https?:/.test(src)) options.headers = { Range: 'bytes=0-' };
  const res = await fetch(src, options);
  const type = res.headers.get('Content-Type') || '';
  if (res.status === 206) return await fromRanges(res, type);
  if (!res.ok) throw new Error('HTTP ' + res.status);
  return await res.blob();
}
function viaCanvas() {
  return new Promise(function (resolve, reject) {
    const img = Array.from(document.images).find(function (i) { return (i.currentSrc || i.src) === src; });
    if (!img || !img.naturalWidth) { reject(new Error('not found')); return; }
    const c = document.createElement('canvas');
    c.width = img.naturalWidth; c.height = img.naturalHeight;
    try { c.getContext('2d').drawImage(img, 0, 0); } catch (e) { reject(e); return; }
    c.toBlob(function (b) { b ? resolve(b) : reject(new Error('canvas')); }, 'image/png');
  });
}
let blob;
try {
  blob = await viaFetch();
} catch (e) {
  if (kind !== 'image') throw e;
  blob = await viaCanvas();
}
if (!blob || !blob.size) throw new Error('empty');
const key = 'm' + Date.now() + Math.random().toString(36).slice(2);
cache[key] = blob;
return { id: key, size: blob.size, type: blob.type || '' };
"""#

    /// Returns part of a prepared file as base64. Arguments: id, offset, length.
    static let chunkSource = #"""
const blob = (window.__shieldsGrab || {})[id];
if (!blob) throw new Error('gone');
const bytes = new Uint8Array(await blob.slice(offset, offset + length).arrayBuffer());
let s = '';
for (let i = 0; i < bytes.length; i += 0x8000) {
  s += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
}
return btoa(s);
"""#

    /// Frees a prepared file. Argument: id.
    static let releaseSource = #"""
if (window.__shieldsGrab) delete window.__shieldsGrab[id];
return true;
"""#
}
