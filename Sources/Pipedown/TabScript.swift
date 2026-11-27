import Foundation

/// The script Pipedown runs inside a web page to read and to set the page's level.
///
/// A browser plays all its tabs through one process, so the system cannot tell one tab from another;
/// the level of a tab has to be set in the page. The level is a multiplier under the page's own
/// volume: the page's `volume` property is replaced with one that remembers what the page asked for
/// and gives the player that value times the level. The page reads back what it wrote, so its own
/// volume slider keeps working and the page never fights the level.
///
/// Nothing runs in the page between calls: the level reaches a new player when the page starts it
/// (`play`) or sets its volume.
enum TabScript {
    /// - Parameters:
    ///   - level: the level to set, from 0 to 1; nil only reads.
    ///   - force: true sets the level; false sets it only where the page has none yet (what a site
    ///     starts with after a reload).
    ///   - host: when given, the page must still be of that site, or nothing is done.
    /// The script answers `""` for a page with no sound of interest, `"moved"` for another site,
    /// otherwise `"<1 when playing, else 0>|<level>|<number of players that can be heard>|<address of the site's picture>"`.
    static func source(level: Double?, force: Bool, host: String? = nil) -> String {
        let hostLiteral = host.flatMap { try? JSONSerialization.data(withJSONObject: [$0]) }
            .flatMap { String(data: $0, encoding: .utf8) }.map { "\($0)[0]" } ?? "null"
        return "(\(body))(\(level.map { String($0) } ?? "null"), \(force), \(hostLiteral));"
    }

    private static let body = """
    function (level, force, host) {
      if (host && location.hostname !== host) return 'moved';
      var st = window.__pipedown;

      // Every player of the page, also inside shadow roots and frames of the same site.
      function walk(root, out) {
        var all = root.querySelectorAll('*');
        for (var i = 0; i < all.length; i++) {
          var e = all[i], tag = e.tagName;
          if (tag === 'VIDEO' || tag === 'AUDIO') out.push(e);
          else if (tag === 'IFRAME') {
            try { var w = e.contentWindow; if (w && w.document) { if (st) st.hook(w); walk(w.document, out); } } catch (x) {}
          }
          if (e.shadowRoot) walk(e.shadowRoot, out);
        }
        return out;
      }

      if (level !== null && (force || !st)) {
        if (!st) {
          st = window.__pipedown = { factor: 1, page: new WeakMap(), known: new WeakSet(), refs: [], wins: new WeakSet(), native: null };
          // Gives a player the page's volume times the level.
          st.fit = function (e) {
            var v = st.page.get(e);
            if (v === undefined) { v = st.native.get.call(e); st.page.set(e, v); }
            st.native.set.call(e, v * st.factor);
            if (!st.known.has(e)) { st.known.add(e); st.refs.push(new WeakRef(e)); }
          };
          st.hook = function (w) {
            if (st.wins.has(w)) return;
            st.wins.add(w);
            var P = w.HTMLMediaElement.prototype, d = Object.getOwnPropertyDescriptor(P, 'volume'), play = P.play;
            if (!st.native) st.native = d;
            Object.defineProperty(P, 'volume', {
              configurable: true, enumerable: d.enumerable,
              get: function () { var v = st.page.get(this); return v === undefined ? d.get.call(this) : v; },
              set: function (v) {
                v = Number(v);
                // A value the browser refuses gets the browser's own error.
                if (!(v >= 0 && v <= 1)) { d.set.call(this, v); return; }
                st.page.set(this, v);
                st.fit(this);
              }
            });
            P.play = function () { try { st.fit(this); } catch (x) {} return play.apply(this, arguments); };
            w.document.addEventListener('play', function (ev) {
              var t = ev.target;
              if (t && (t.tagName === 'VIDEO' || t.tagName === 'AUDIO')) { try { st.fit(t); } catch (x) {} }
            }, true);
          };
          st.hook(window);
        }
        st.factor = level;
        walk(document, []).forEach(st.fit);
        // Players the page keeps outside the document.
        st.refs = st.refs.filter(function (r) { var e = r.deref(); if (e) st.fit(e); return !!e; });
      }

      var players = walk(document, []);
      if (st) st.refs.forEach(function (r) { var e = r.deref(); if (e && players.indexOf(e) < 0) players.push(e); });
      var heard = players.filter(function (e) {
        return !e.muted && (!e.srcObject || !e.srcObject.getAudioTracks || e.srcObject.getAudioTracks().length > 0);
      });
      var factor = st ? st.factor : 1;
      if (!heard.length && factor === 1) return '';
      var playing = heard.some(function (e) { return !e.paused && !e.ended && e.readyState > 1; });
      // The site's picture, as the browser shows it in the tab: the largest one the page names.
      var icon = '';
      try {
        var links = document.querySelectorAll('link[rel~="icon"]'), best = -1;
        for (var i = 0; i < links.length; i++) {
          var size = parseInt(links[i].getAttribute('sizes')) || 0;
          if (links[i].href && size >= best) { best = size; icon = links[i].href; }
        }
      } catch (x) {}
      if (!icon) icon = location.origin + '/favicon.ico';
      return (playing ? '1' : '0') + '|' + factor + '|' + heard.length + '|' + icon;
    }
    """
}
