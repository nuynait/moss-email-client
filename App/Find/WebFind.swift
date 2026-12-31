import AppKit
import MossMailCore
import WebKit

/// The find inside an email shown as a web page (`h`, DESIGN.md §47). The app's own script, in a world the page can't
/// see, reads the page's text and marks the matches as CSS highlights: the page itself isn't changed, and its scripts
/// stay off. It compares letters the way `TextFinder` does.
@MainActor
enum WebFind {
    struct Result { let count: Int, current: CGRect? }

    static let world = WKContentWorld.world(name: "find")
    /// Goes into the page: how the two kinds of marks look on white.
    static let style = "::highlight(mm-find){background-color:#FFF0A3;color:#4A3D00}::highlight(mm-now){background-color:#FF9F1C;color:#2B1700}"

    static func mark(_ view: WKWebView, _ marks: FindMarks?, _ done: @escaping (Result) -> Void) {
        view.callAsyncJavaScript(script, arguments: ["words": marks?.finder.folded ?? [], "starts": marks?.finder.wordStart ?? false, "now": marks?.current ?? -1],
                                 in: nil, in: world) { r in
            guard case .success(let v) = r, let n = (v as? [Any])?.compactMap({ ($0 as? NSNumber)?.doubleValue }), let count = n.first else { return }
            done(Result(count: Int(count), current: n.count == 5 ? CGRect(x: n[1], y: n[2], width: n[3], height: n[4]) : nil))
        }
    }

    private static let script = #"""
    const H = CSS.highlights;
    H.delete("mm-find"); H.delete("mm-now");
    if (!words.length || !document.body) return [0];
    if (!window.mmText) {
      // The text as the finder compares it, and where each of its characters stands in the page.
      const text = [], node = [], from = [], to = [], seen = new Map(), blocks = new Map();
      const shown = e => { let s = seen.get(e); if (s === undefined) { s = !/^(STYLE|SCRIPT|NOSCRIPT|TITLE|TEXTAREA|TEMPLATE)$/.test(e.tagName) && e.checkVisibility({visibilityProperty: true, opacityProperty: true}); seen.set(e, s); } return s; };
      const block = e => { let b = blocks.get(e); if (b === undefined) { b = e === document.body || !/^(inline|contents)$/.test(getComputedStyle(e).display) ? e : block(e.parentElement); blocks.set(e, b); } return b; };
      const fold = c => {
        const u = c.codePointAt(0);
        if (u < 0x80) return u <= 0x20 ? " " : c.toLowerCase();
        if (/\s/.test(c) || u === 0xFFFC) return " ";
        if (u === 0xAD || u === 0x34F || (u >= 0x200B && u <= 0x200F) || u === 0x2060 || (u >= 0xFE00 && u <= 0xFE0F) || (u >= 0x300 && u <= 0x36F)) return "";
        if ((u >= 0x2018 && u <= 0x201B) || u === 0x2032 || u === 0x2BC) return "'";
        if ((u >= 0x201C && u <= 0x201F) || u === 0x2033) return '"';
        if ((u >= 0x2010 && u <= 0x2015) || u === 0x2212) return "-";
        if (u >= 0xFF01 && u <= 0xFF5E) return String.fromCodePoint(u - 0xFEE0).toLowerCase();
        if (u >= 0x3400 && u <= 0xD7FF) return c;
        return String.fromCodePoint(c.toLowerCase().normalize("NFD").codePointAt(0));
      };
      const stop = () => { if (text.length && text[text.length - 1] !== "\u0001") { text.push("\u0001"); node.push(null); from.push(0); to.push(0); } };
      const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
      let last = null;
      for (let n; n = walk.nextNode();) {
        if (n.nodeType === 1) { if (n.tagName === "BR") stop(); continue; }
        const e = n.parentElement;
        if (!e || !shown(e)) continue;
        const b = block(e);
        if (b !== last) { stop(); last = b; }
        let i = 0;
        for (const c of n.data) {
          const f = fold(c), at = i;
          i += c.length;
          if (f === "" || (f === " " && (!text.length || text[text.length - 1] === " " || text[text.length - 1] === "\u0001"))) continue;
          text.push(f); node.push(n); from.push(at); to.push(i);
        }
      }
      // A character may fold to one outside the first plane: positions are counted in units, not characters.
      const place = []; let all = "";
      text.forEach((t, k) => { for (let j = 0; j < t.length; j++) place.push(k); all += t; });
      window.mmText = {all, place, node, from, to};
    }
    const {all, place, node, from, to} = window.mmText, found = [];
    const inWord = i => { const c = i > 0 ? all[i - 1] : " "; return /[\p{L}\p{N}]/u.test(c) && !/[\u3040-\u30FF\u3400-\u9FFF]/.test(c); };
    for (const w of words) for (let i = all.indexOf(w); i >= 0; i = all.indexOf(w, i + 1)) if (!starts || !inWord(i)) found.push([i, i + w.length]);
    found.sort((a, b) => a[0] - b[0] || b[1] - a[1]);
    const marks = []; let end = 0;
    for (const [a, b] of found) {
      if (a < end) continue;
      end = b;
      const r = new Range(), s = place[a], e = place[b - 1];
      if (!node[s] || !node[e]) continue;
      r.setStart(node[s], from[s]); r.setEnd(node[e], to[e]);
      marks.push(r);
    }
    const one = marks[now];
    H.set("mm-find", new Highlight(...marks.filter(r => r !== one)));
    if (!one) return [marks.length];
    H.set("mm-now", new Highlight(one));
    const box = one.getBoundingClientRect();
    return [marks.length, box.x + scrollX, box.y + scrollY, box.width, box.height];
    """#
}
