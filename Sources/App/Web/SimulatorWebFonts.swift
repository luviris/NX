#if targetEnvironment(simulator)
import CoreText
import SwiftUI
import UIKit
import WebKit

/// Some 26.3 simulator runtimes resolve AppleColorEmoji to a seven-glyph stub.
/// Keep the workaround local to the simulator and out of the site's JS world.
@MainActor
final class SimulatorWebFonts: NSObject, WKScriptMessageHandlerWithReply {
    static var isAffected: Bool {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return version.majorVersion == 26 && version.minorVersion == 3
    }

    private static let emojiFont: CTFont? = {
        guard let root = ProcessInfo.processInfo.environment["SIMULATOR_ROOT"] else { return nil }
        let url = URL(fileURLWithPath: root).appendingPathComponent("System/Library/Fonts/CoreAddition/AppleColorEmoji-160px.ttc")
        guard let faces = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let first = faces.first else { return nil }
        let font = CTFontCreateWithFontDescriptor(first, 48, nil)
        return CTFontGetGlyphCount(font) > 1000 ? font : nil
    }()

    /// Keep the original graphemes selectable and accessible in native post cards.
    static func postText(_ value: String, style: UIFont.TextStyle) -> AttributedString? {
        guard isAffected, value.unicodeScalars.contains(where: needsEmojiFace),
              let font = emojiFont else { return nil }
        let size = UIFont.preferredFont(forTextStyle: style).pointSize
        let emoji = Font(CTFontCreateCopyWithAttributes(font, size, nil, nil))
        var text = AttributedString(value)
        for start in text.characters.indices {
            let scalars = text.characters[start].unicodeScalars
            guard !scalars.contains("\u{FE0E}"), scalars.contains(where: needsEmojiFace) else { continue }
            let end = text.characters.index(after: start)
            text[start..<end].font = emoji
        }
        return text
    }

    private static func needsEmojiFace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isEmojiPresentation || scalar == "\u{FE0F}" || scalar == "\u{20E3}"
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, let text = message.body as? String,
              text.utf8.count <= 96, text.count == 1,
              text.unicodeScalars.contains(where: { $0.properties.isEmoji }),
              let font = Self.emojiFont else { replyHandler(nil, nil); return }

        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        guard width > 0, width <= 60 else { replyHandler(nil, nil); return }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: CGSize(width: 56, height: 56), format: format).pngData { context in
            let cg = context.cgContext
            cg.translateBy(x: 0, y: 56)
            cg.scaleBy(x: 1, y: -1)
            cg.textPosition = CGPoint(x: (56 - width) / 2, y: (56 - ascent + descent) / 2)
            CTLineDraw(line, cg)
        }
        replyHandler(data.base64EncodedString(), nil)
    }

    static let script = WKUserScript(source: #"""
    (() => {
      if (!/(^|\.)(x|twitter)\.com$/i.test(location.hostname) || !document.head || !document.body) return;
      const fonts = 'font-family:Arial,"PingFang SC","Hiragino Sans","Apple SD Gothic Neo","Geeza Pro","Kohinoor Devanagari","Thonburi","STIXGeneral","Apple Color Emoji",sans-serif !important';
      const style = document.createElement('style');
      style.textContent =
        ':where(div,span,button,a,input,textarea,select,option) {' + fonts + '}' +
        '.nx-local-glyph {display:inline-block;width:1.1em;height:1.1em;vertical-align:-.2em;background:center/contain no-repeat;overflow:hidden;white-space:nowrap;color:transparent!important;-webkit-text-fill-color:transparent}';
      document.head.append(style);

      // Document styles do not cross the open shadow roots in X's chat
      // settings. Share one sheet, leaving the component DOM intact.
      const sheet = new CSSStyleSheet();
      sheet.replaceSync(':host, div,span,button,a,input,textarea,select,option,p,label,li,h1,h2,h3,h4,strong,small {' + fonts + '}');
      // Shadow attachment itself does not generate a mutation. Recheck after
      // navigation and when a component has asynchronously mounted a child.
      function styleComponents(container) {
        for (const el of container.querySelectorAll('div')) {
          const root = el.shadowRoot;
          if (!root) continue;
          if (!root.adoptedStyleSheets.includes(sheet)) {
            root.adoptedStyleSheets = [...root.adoptedStyleSheets, sheet];
            components.observe(root, {childList:true, subtree:true});
          }
          styleComponents(root);
        }
      }
      const componentRoute = /^\/(?:settings\/direct_messages|(?:i\/)?(?:chat|calls?|money))(?:\/|$)/;
      let path, check, retry;
      function scheduleComponents() {
        if (path !== location.pathname) {
          path = location.pathname;
          clearTimeout(check);
          clearTimeout(retry);
          check = null;
          if (!componentRoute.test(path)) return;
          retry = setTimeout(() => styleComponents(document), 1800);
        }
        if (check != null || !componentRoute.test(path)) return;
        check = setTimeout(() => {
          check = null;
          styleComponents(document);
        }, 180);
      }
      const components = new MutationObserver(scheduleComponents);
      components.observe(document.body, {childList:true, subtree:true});
      scheduleComponents();

      const ctx = document.createElement('canvas').getContext('2d');
      if (!ctx || !Intl.Segmenter) return;
      ctx.font = '32px "Apple Color Emoji"';
      if (ctx.measureText('😀').width < 64) return;

      const cache = new Map();
      const segments = new Intl.Segmenter(undefined, {granularity:'grapheme'});
      const isEmoji = /[\p{Emoji_Presentation}\uFE0F\u20E3]/u;
      const scope = '[data-testid="tweetText"],[data-testid="User-Name"],[data-testid="UserName"],[data-testid="UserCell"],[data-testid="UserDescription"],.nx-inline-translation';
      const excluded = '.nx-local-glyph,[contenteditable="true"],textarea,button,svg,script,style';
      function glyph(text) {
        if (!cache.has(text)) {
          if (cache.size >= 128) cache.delete(cache.keys().next().value);
          cache.set(text, window.webkit.messageHandlers.nxGlyph.postMessage(text).catch(() => null));
        }
        return cache.get(text);
      }
      async function render(original) {
        // Links and mention spans may sit between text runs. Keep those
        // siblings, their event handlers and the rest of the post intact.
        const el = original.parentElement;
        if (!el || el.closest(excluded)) return;
        const text = original.data;
        if (!isEmoji.test(text)) return;
        const icons = [];
        for (const part of segments.segment(text)) {
          if (isEmoji.test(part.segment) && !part.segment.includes('\uFE0E')) icons.push(part);
          if (icons.length > 128) return;
        }
        if (!icons.length) return;
        const images = await Promise.all(icons.map(item => glyph(item.segment)));
        if (!el.isConnected || original.parentElement !== el || original.data !== text ||
            !images.some(Boolean) || !el.closest(scope) || el.closest(excluded) || el.isContentEditable) return;
        const content = document.createDocumentFragment();
        let offset = 0;
        icons.forEach(({index,segment}, i) => {
          if (!images[i]) return;
          if (offset < index) content.append(text.slice(offset,index));
          const span = document.createElement('span');
          span.className = 'nx-local-glyph';
          span.textContent = segment;
          span.style.backgroundImage = 'url(data:image/png;base64,' + images[i] + ')';
          content.append(span);
          offset = index + segment.length;
        });
        if (offset < text.length) content.append(text.slice(offset));
        original.replaceWith(content);
      }
      function scanText(root) {
        const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
        while (walker.nextNode()) {
          if (isEmoji.test(walker.currentNode.data)) render(walker.currentNode);
        }
      }
      function scan(node) {
        if (!node.isConnected || (node.nodeType === 3 && !isEmoji.test(node.data))) return;
        const el = node.nodeType === 1 ? node : node.parentElement;
        if (!el || el.closest('.nx-local-glyph')) return;
        if (el.closest(scope)) {
          if (node.nodeType === 3) render(node);
          else if (node.nodeType === 1) scanText(node);
        } else if (node.nodeType === 1 && node.childElementCount) {
          node.querySelectorAll(scope).forEach(scanText);
        }
      }
      new MutationObserver(rows => {
        for (const row of rows) {
          if (row.type === 'characterData') scan(row.target);
          else row.addedNodes.forEach(scan);
        }
      }).observe(document.body, {subtree:true,childList:true,characterData:true});
      scan(document.body);
    })();
    """#, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)
}
#endif
