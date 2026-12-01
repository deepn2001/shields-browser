import Foundation

/// JavaScript injected into pages for Shields, Night Mode and Reader Mode.
enum ShieldScripts {
    static let messageHandlerName = "shieldsCounter"

    // MARK: - Blocked-request counter

    /// Watches the page for requests to known tracker domains and reports each
    /// one, so the Shields badge can show how many were blocked. The requests
    /// themselves are blocked by the WebKit content rule list.
    static let counterSource: String = {
        let data = (try? JSONSerialization.data(withJSONObject: ContentBlocker.blockedDomains)) ?? Data("[]".utf8)
        let domains = String(decoding: data, as: UTF8.self)
        return #"""
        (function () {
          if (window.__browserShieldsCounter) { return; }
          window.__browserShieldsCounter = true;
          var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\#(messageHandlerName);
          if (!handler) { return; }
          var domains = \#(domains);
          var seen = {};
          function matchDomain(host) {
            if (!host) { return null; }
            host = String(host).toLowerCase();
            for (var i = 0; i < domains.length; i++) {
              var d = domains[i];
              if (host === d || host.endsWith('.' + d)) { return d; }
            }
            return null;
          }
          var firstParty = matchDomain(location.hostname);
          function check(url) {
            if (!url) { return; }
            var parsed;
            try { parsed = new URL(String(url), location.href); } catch (e) { return; }
            if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') { return; }
            var d = matchDomain(parsed.hostname);
            if (!d || d === firstParty || seen[parsed.href]) { return; }
            seen[parsed.href] = true;
            try { handler.postMessage({ domain: d }); } catch (e) {}
          }
          var ATTRS = { SCRIPT: 'src', IMG: 'src', IFRAME: 'src', LINK: 'href', VIDEO: 'src', AUDIO: 'src', SOURCE: 'src', EMBED: 'src' };
          var SELECTOR = 'script[src],img[src],iframe[src],link[href],video[src],audio[src],source[src],embed[src]';
          function inspect(el) {
            var attr = ATTRS[el.tagName];
            if (attr) { check(el.getAttribute(attr)); }
          }
          function scan(node) {
            if (!node || node.nodeType !== 1) { return; }
            inspect(node);
            var list = node.querySelectorAll ? node.querySelectorAll(SELECTOR) : [];
            for (var i = 0; i < list.length; i++) { inspect(list[i]); }
          }
          new MutationObserver(function (mutations) {
            for (var i = 0; i < mutations.length; i++) {
              var m = mutations[i];
              if (m.type === 'attributes') { inspect(m.target); continue; }
              for (var j = 0; j < m.addedNodes.length; j++) { scan(m.addedNodes[j]); }
            }
          }).observe(document, { childList: true, subtree: true, attributes: true, attributeFilter: ['src', 'href'] });
          if (window.fetch) {
            var originalFetch = window.fetch;
            window.fetch = function (input) {
              try { check(typeof input === 'string' ? input : (input && input.url) || input); } catch (e) {}
              return originalFetch.apply(this, arguments);
            };
          }
          var originalOpen = XMLHttpRequest.prototype.open;
          XMLHttpRequest.prototype.open = function (method, url) {
            try { check(url); } catch (e) {}
            return originalOpen.apply(this, arguments);
          };
          if (navigator.sendBeacon) {
            var originalBeacon = navigator.sendBeacon;
            navigator.sendBeacon = function (url) {
              try { check(url); } catch (e) {}
              return originalBeacon.apply(navigator, arguments);
            };
          }
          var imgSrc = Object.getOwnPropertyDescriptor(HTMLImageElement.prototype, 'src');
          if (imgSrc && imgSrc.set && imgSrc.configurable) {
            Object.defineProperty(HTMLImageElement.prototype, 'src', {
              configurable: true,
              enumerable: imgSrc.enumerable,
              get: imgSrc.get,
              set: function (value) {
                try { check(value); } catch (e) {}
                imgSrc.set.call(this, value);
              }
            });
          }
        })();
        """#
    }()

    // MARK: - Fingerprinting protection

    /// Adds small, per-site random noise to canvas and audio readouts and
    /// hides hardware details. The noise stays the same for a site during a
    /// session, so pages behave consistently, but differs between sites.
    static func fingerprintSource(seed: UInt32) -> String {
        #"""
        (function () {
          if (window.__browserFarbling) { return; }
          window.__browserFarbling = true;
          var SEED = \#(seed) >>> 0;
          function step(s) { s ^= s << 13; s >>>= 0; s ^= s >>> 17; s ^= s << 5; return s >>> 0; }
          function noisePixels(data) {
            var s = SEED || 1;
            for (var i = 0; i < data.length; i += 4 * 61) {
              s = step(s);
              data[i] = data[i] ^ (s & 1);
            }
          }
          try {
            var getImageData = CanvasRenderingContext2D.prototype.getImageData;
            CanvasRenderingContext2D.prototype.getImageData = function () {
              var image = getImageData.apply(this, arguments);
              noisePixels(image.data);
              return image;
            };
            var farbledCopy = function (canvas) {
              try {
                var w = canvas.width, h = canvas.height;
                if (!w || !h || w * h > 4000000) { return null; }
                var copy = document.createElement('canvas');
                copy.width = w; copy.height = h;
                var ctx = copy.getContext('2d');
                ctx.drawImage(canvas, 0, 0);
                var image = getImageData.call(ctx, 0, 0, w, h);
                noisePixels(image.data);
                ctx.putImageData(image, 0, 0);
                return copy;
              } catch (e) { return null; }
            };
            var toDataURL = HTMLCanvasElement.prototype.toDataURL;
            HTMLCanvasElement.prototype.toDataURL = function () {
              return toDataURL.apply(farbledCopy(this) || this, arguments);
            };
            var toBlob = HTMLCanvasElement.prototype.toBlob;
            if (toBlob) {
              HTMLCanvasElement.prototype.toBlob = function () {
                return toBlob.apply(farbledCopy(this) || this, arguments);
              };
            }
          } catch (e) {}
          try {
            if (window.AudioBuffer) {
              var getChannelData = AudioBuffer.prototype.getChannelData;
              var farbled = new WeakSet();
              AudioBuffer.prototype.getChannelData = function () {
                var data = getChannelData.apply(this, arguments);
                if (!farbled.has(data)) {
                  farbled.add(data);
                  var s = SEED || 1;
                  for (var i = 0; i < data.length; i += 97) {
                    s = step(s);
                    data[i] = data[i] + ((s % 1000) / 1000 - 0.5) * 1e-7;
                  }
                }
                return data;
              };
            }
            if (window.AnalyserNode) {
              var getFloat = AnalyserNode.prototype.getFloatFrequencyData;
              AnalyserNode.prototype.getFloatFrequencyData = function (array) {
                getFloat.apply(this, arguments);
                var s = SEED || 1;
                for (var i = 0; i < array.length; i += 53) {
                  s = step(s);
                  array[i] = array[i] + ((s % 1000) / 1000 - 0.5) * 0.1;
                }
              };
            }
          } catch (e) {}
          try {
            var cores = 2 + (SEED % 3) * 2;
            Object.defineProperty(Navigator.prototype, 'hardwareConcurrency', {
              configurable: true,
              get: function () { return cores; }
            });
          } catch (e) {}
          function patchGL(proto) {
            if (!proto) { return; }
            var getParameter = proto.getParameter;
            proto.getParameter = function (p) {
              if (p === 37445) { return 'Apple Inc.'; }
              if (p === 37446) { return 'Apple GPU'; }
              return getParameter.apply(this, arguments);
            };
          }
          try {
            patchGL(window.WebGLRenderingContext && WebGLRenderingContext.prototype);
            patchGL(window.WebGL2RenderingContext && WebGL2RenderingContext.prototype);
          } catch (e) {}
        })();
        """#
    }

    // MARK: - Night Mode

    /// Forces a dark appearance on light pages by inverting them (and
    /// re-inverting media). Pages that are already dark are left alone.
    static let nightModeSource = #"""
    (function () {
      var id = '__browser_night_mode';
      if (document.getElementById(id)) { return; }
      var style = document.createElement('style');
      style.id = id;
      style.textContent =
        'html{filter:invert(1) hue-rotate(180deg) !important;}' +
        'img,video,picture,canvas,iframe,embed,object,svg image,[style*="background-image"]{filter:invert(1) hue-rotate(180deg) !important;}';
      (document.head || document.documentElement).appendChild(style);
      function channels(color) {
        var m = color && color.match(/[\d.]+/g);
        return m ? m.map(parseFloat) : null;
      }
      function isTransparent(color) {
        var c = channels(color);
        return !c || c.length < 3 || (c.length >= 4 && c[3] === 0);
      }
      function isDark(color) {
        if (isTransparent(color)) { return false; }
        var c = channels(color);
        return (0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]) / 255 < 0.4;
      }
      function check() {
        if (!style.isConnected) { return; }
        style.disabled = true;
        var bodyBg = document.body ? getComputedStyle(document.body).backgroundColor : '';
        var htmlBg = getComputedStyle(document.documentElement).backgroundColor;
        var alreadyDark = isDark(bodyBg) || (isTransparent(bodyBg) && isDark(htmlBg));
        style.disabled = alreadyDark;
      }
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', check);
      } else {
        check();
      }
      window.addEventListener('load', check);
    })();
    """#

    static let nightModeRemovalSource = #"""
    (function () {
      var style = document.getElementById('__browser_night_mode');
      if (style) { style.remove(); }
    })();
    """#

    // MARK: - Reader Mode

    /// Function body run with callAsyncJavaScript. Finds the main article and
    /// returns it as JSON for the native reader view.
    static let readerSource = #"""
    function textOf(el) { return (el.innerText || el.textContent || '').replace(/\s+/g, ' ').trim(); }
    function score(el) {
      var total = 0;
      var ps = el.querySelectorAll('p');
      for (var i = 0; i < ps.length; i++) {
        var t = textOf(ps[i]);
        if (t.length > 40) { total += t.length; }
      }
      return total;
    }
    var best = null, bestScore = 0;
    var candidates = document.querySelectorAll('article, main, [role="main"], [itemprop="articleBody"], .post-content, .entry-content, .article-body, .article-content, .story-body, #content, .content');
    for (var i = 0; i < candidates.length; i++) {
      var s = score(candidates[i]);
      if (s > bestScore) { best = candidates[i]; bestScore = s; }
    }
    if (!best || bestScore < 600) {
      var parents = new Map();
      var ps = document.querySelectorAll('p');
      for (var j = 0; j < ps.length; j++) {
        var t = textOf(ps[j]);
        if (t.length > 40 && ps[j].parentElement) {
          var p = ps[j].parentElement;
          parents.set(p, (parents.get(p) || 0) + t.length);
        }
      }
      parents.forEach(function (value, key) {
        if (value > bestScore) { best = key; bestScore = value; }
      });
    }
    if (!best || bestScore < 300) { return null; }
    var blocks = [];
    var nodes = best.querySelectorAll('h1,h2,h3,h4,p,li,blockquote,pre,img,figcaption');
    for (var k = 0; k < nodes.length && blocks.length < 800; k++) {
      var el = nodes[k];
      if (el.closest('nav,aside,footer,form,button,[role="navigation"],[aria-hidden="true"]')) { continue; }
      var tag = el.tagName.toLowerCase();
      if (tag === 'img') {
        var src = el.currentSrc || el.src;
        var width = el.naturalWidth || el.width || 0;
        if (src && src.indexOf('data:') !== 0 && width >= 200) { blocks.push({ type: 'image', text: src }); }
        continue;
      }
      if ((tag === 'p' || tag === 'li') && el.closest('blockquote')) { continue; }
      if (tag === 'p' && el.closest('li')) { continue; }
      if (tag === 'li' && el.querySelector('p')) { continue; }
      var text = tag === 'pre' ? (el.innerText || '').trim() : textOf(el);
      if (!text) { continue; }
      var type = 'paragraph';
      if (tag.charAt(0) === 'h') { type = 'heading'; }
      else if (tag === 'blockquote') { type = 'quote'; }
      else if (tag === 'li') { type = 'listItem'; }
      else if (tag === 'pre') { type = 'code'; }
      else if (tag === 'figcaption') { type = 'caption'; }
      blocks.push({ type: type, text: text });
    }
    function meta(selector) {
      var m = document.querySelector(selector);
      return m && m.content ? m.content.trim() : '';
    }
    var title = meta('meta[property="og:title"]') || document.title || '';
    if (blocks.length && blocks[0].type === 'heading' && blocks[0].text === title) { blocks.shift(); }
    return JSON.stringify({
      title: title,
      byline: meta('meta[name="author"]') || meta('meta[property="article:author"]'),
      site: meta('meta[property="og:site_name"]') || location.hostname.replace(/^www\./, ''),
      blocks: blocks
    });
    """#
}
