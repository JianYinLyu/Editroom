import AppKit
import CoreImage

/// One caption as it's drawn: its words, which one is lit (the one being said), and when. Drawn in the
/// output's own frame, after any crop to another shape, so captions stay whole and in place on a
/// vertical or square export of a wide sequence.
struct CaptionLayer: Hashable {
    let start: Double
    let end: Double
    let words: [String]
    let lit: Int?
    let style: CaptionStyle
    /// How many of the words show (the rest are yet to be said); nil shows them all.
    var shown: Int? = nil
    /// The words that start a new line; nil wraps at the frame's width.
    var breaks: [Int]? = nil
    /// The font's PostScript name; nil is the system font.
    var font: String? = nil

    /// Drawn as captions always were: nothing set that needs more.
    var isPlain: Bool { style.isPlain && shown == nil && breaks == nil && font == nil }

    /// The caption placed on a frame of this size.
    func image(output: CGSize) -> CIImage? { CaptionRenderer.image(self, output: output) }
}

enum CaptionRenderer {
    /// Each caption, split by word when the word being said lights up or words appear as they're said.
    static func layers(_ blocks: [CaptionBlock], style: CaptionStyle) -> [CaptionLayer] {
        var out: [CaptionLayer] = []
        let font = style.fontName.flatMap { $0.isEmpty ? nil : postScriptName($0, bold: style.isBold) }
        for b in blocks {
            let words = b.words.map(\.text)
            let breaks = lineStarts(b.words, lineChars: style.lineChars)
            func layer(_ start: Double, _ end: Double, lit: Int?, shown: Int?) -> CaptionLayer {
                CaptionLayer(start: start, end: end, words: words, lit: lit, style: style, shown: shown, breaks: breaks, font: font)
            }
            guard style.highlight || style.reveals, words.count > 1 else {
                out.append(layer(b.start, b.end, lit: style.highlight ? 0 : nil, shown: nil))
                continue
            }
            for (i, w) in b.words.enumerated() {
                // Never past the caption's own end: one cut short by the next would show under it.
                let start = min(i == 0 ? b.start : w.start, b.end)
                let end = min(i + 1 < b.words.count ? b.words[i + 1].start : b.end, b.end)
                guard end > start else { continue }
                out.append(layer(start, end, lit: style.highlight ? i : nil, shown: style.reveals && i + 1 < words.count ? i + 1 : nil))
            }
        }
        return out
    }

    /// The words that start a new line: where the next word would pass `lineChars`.
    /// nil when it isn't set, and the caption wraps at the frame's width.
    static func lineStarts(_ words: [CaptionBlock.Word], lineChars: Int?) -> [Int]? {
        guard let lineChars else { return nil }
        var starts: [Int] = []
        var count = 0
        for (i, w) in words.enumerated() {
            if i > 0, count + 1 + w.text.count > max(1, lineChars) {
                starts.append(i)
                count = w.text.count
            } else {
                count += (i > 0 ? 1 : 0) + w.text.count
            }
        }
        return starts
    }

    /// The face a family and weight come to, by name: looked up once (on the main thread) so drawing needn't.
    static func postScriptName(_ family: String, bold: Bool) -> String? {
        if let f = NSFontManager.shared.font(withFamily: family, traits: bold ? .boldFontMask : [], weight: 5, size: 12) { return f.fontName }
        return NSFont(name: family, size: 12)?.fontName
    }

    private struct Key: Hashable {
        /// The caption, less its times and its place in the frame (placed after drawing).
        let layer: CaptionLayer
        let w: Int
        let h: Int
    }

    /// A drawn caption: its image, the margin round the text in it, and the text's size.
    private struct Drawn {
        let image: CIImage
        let pad: CGFloat
        let text: CGSize
        var bytes: Int { Int(image.extent.width * image.extent.height) * 4 }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [Key: Drawn] = [:]
    nonisolated(unsafe) private static var order: [Key] = []
    nonisolated(unsafe) private static var held = 0
    /// Drawn captions kept, in bytes of picture: the oldest go first.
    private static let limit = 48 << 20

    /// As captions were first drawn: these words in this style, centred.
    static func image(words: [String], lit: Int?, style: CaptionStyle, output: CGSize) -> CIImage? {
        image(CaptionLayer(start: 0, end: 0, words: words, lit: lit, style: style), output: output)
    }

    /// The caption at the style's place in the frame. Drawn once and kept.
    static func image(_ layer: CaptionLayer, output: CGSize) -> CIImage? {
        guard !layer.words.isEmpty, output.width > 0, output.height > 0 else { return nil }
        let style = layer.style
        var look = style
        look.y = 0
        look.x = nil
        let key = Key(layer: CaptionLayer(start: 0, end: 0, words: layer.words, lit: layer.lit, style: look, shown: layer.shown,
                                          breaks: layer.breaks, font: layer.font),
                      w: Int(output.width), h: Int(output.height))
        lock.lock()
        let hit = cache[key]
        lock.unlock()
        let plain = layer.isPlain
        let made = hit ?? (plain ? draw(words: layer.words, lit: layer.lit, style: style, output: output) : draw(layer, output: output))
        guard let drawn = made else { return nil }
        if hit == nil {
            lock.lock()
            if cache[key] == nil {
                cache[key] = drawn
                order.append(key)
                held += drawn.bytes
                while held > limit, order.count > 1 {
                    if let old = cache.removeValue(forKey: order.removeFirst()) { held -= old.bytes }
                }
            }
            lock.unlock()
        }
        let cy = (1 - style.y) * output.height
        if plain {
            // Centred, its middle at the style's height, kept inside the frame.
            let e = drawn.image.extent
            let y = min(max(cy - e.height / 2, 0), output.height - e.height)
            return drawn.image.transformed(by: CGAffineTransform(translationX: ((output.width - e.width) / 2).rounded(), y: y.rounded()))
        }
        // The text itself (not its margin) with its left, middle or right at the style's place, kept inside the frame.
        let t = drawn.text
        let ax = style.across * output.width
        var x = ax - t.width / 2
        if style.alignment == .left { x = ax } else if style.alignment == .right { x = ax - t.width }
        x = max(0, min(x, output.width - t.width))
        let y = max(0, min(cy - t.height / 2, output.height - t.height))
        return drawn.image.transformed(by: CGAffineTransform(translationX: (x - drawn.pad).rounded(), y: (y - drawn.pad).rounded()))
    }

    private static func context(_ w: Int, _ h: Int) -> CGContext? {
        guard w > 0, h > 0, w < 16384, h < 16384 else { return nil }
        return CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                         bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    /// Heavy words in the text colour, with an outline if it has one, the lit one in the highlight colour.
    private static func draw(words: [String], lit: Int?, style: CaptionStyle, output: CGSize) -> Drawn? {
        let pt = CGFloat(style.size) * min(output.width, output.height) / 1080
        let ns = { (c: RGBA) in NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a) }
        let font = NSFont.systemFont(ofSize: pt, weight: .heavy)
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byWordWrapping
        func text(fill: Bool) -> NSAttributedString {
            let s = NSMutableAttributedString()
            for (i, w) in words.enumerated() {
                // A little wider than a plain space: the outline eats into the gap.
                if i > 0 { s.append(NSAttributedString(string: " ", attributes: [.font: font, .kern: pt * 0.06])) }
                var attrs: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: para]
                if fill {
                    attrs[.foregroundColor] = ns(i == lit ? style.highlightColor : style.textColor)
                } else {
                    attrs[.foregroundColor] = ns(style.outlineColor)
                    attrs[.strokeColor] = ns(style.outlineColor)
                    attrs[.strokeWidth] = 22.0
                }
                s.append(NSAttributedString(string: w, attributes: attrs))
            }
            s.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: s.length))
            return s
        }
        let fill = text(fill: true), outline = text(fill: false)
        let opts: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let bounds = fill.boundingRect(with: CGSize(width: output.width * 0.86, height: .greatestFiniteMagnitude), options: opts)
        let pad = ceil(pt * 0.3)
        let tw = ceil(bounds.width), th = ceil(bounds.height)
        guard let ctx = context(Int(tw + pad * 2), Int(th + pad * 2)) else { return nil }
        ctx.setLineJoin(.round)
        let g = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = g
        let r = CGRect(x: pad, y: pad, width: tw, height: th)
        if style.outline { outline.draw(with: r, options: opts) }
        fill.draw(with: r, options: opts)
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = ctx.makeImage() else { return nil }
        return Drawn(image: CIImage(cgImage: cg), pad: pad, text: CGSize(width: tw, height: th))
    }

    /// Captions in a chosen font, or with spacing, a shadow or set lines. Words yet to be said are drawn clear, so
    /// the ones showing never move as the rest arrive. `shrink` fits lines that would pass the frame's edges.
    private static func draw(_ layer: CaptionLayer, output: CGSize, shrink: CGFloat = 1) -> Drawn? {
        let style = layer.style, words = layer.words
        // Sizes are given for a frame 1080 pixels on its shorter side.
        let k = min(output.width, output.height) / 1080 * shrink
        let pt = CGFloat(style.size) * k
        let ns = { (c: RGBA) in NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a) }
        func font(_ size: CGFloat) -> NSFont {
            if let name = layer.font, let f = NSFont(name: name, size: size) { return f }
            return NSFont.systemFont(ofSize: size, weight: style.isBold ? .heavy : .medium)
        }
        let para = NSMutableParagraphStyle()
        para.alignment = style.alignment == .left ? .left : style.alignment == .right ? .right : .center
        para.lineBreakMode = .byWordWrapping
        if let lh = style.lineHeight {
            para.minimumLineHeight = pt * CGFloat(lh)
            para.maximumLineHeight = pt * CGFloat(lh)
        }
        let tracking = (style.tracking ?? 0) != 0 ? style.tracking : nil
        let gap: CGFloat = style.outline ? pt * 0.06 : 0
        let breaks = layer.breaks.map(Set.init)
        // Unbroken lines are as long as their words; otherwise they wrap inside the frame.
        let width = breaks != nil ? CGFloat(1e7) : output.width * 0.86
        let base = font(pt)
        func text(fill: Bool) -> NSAttributedString {
            let s = NSMutableAttributedString()
            for (i, w) in words.enumerated() {
                if i > 0 {
                    if breaks?.contains(i) == true {
                        s.append(NSAttributedString(string: "\u{2028}", attributes: [.font: base]))
                    } else {
                        // A little wider than a plain space when outlined: the outline eats into the gap.
                        var attrs: [NSAttributedString.Key: Any] = [.font: base]
                        if tracking == nil, gap > 0 { attrs[.kern] = gap }
                        s.append(NSAttributedString(string: " ", attributes: attrs))
                    }
                }
                var attrs: [NSAttributedString.Key: Any] = [.font: base]
                if layer.shown.map({ i >= $0 }) ?? false {
                    attrs[.foregroundColor] = NSColor.clear
                    if !fill { attrs[.strokeColor] = NSColor.clear; attrs[.strokeWidth] = 22.0 }
                } else if fill {
                    attrs[.foregroundColor] = ns(i == layer.lit ? style.highlightColor : style.textColor)
                } else {
                    attrs[.foregroundColor] = ns(style.outlineColor)
                    attrs[.strokeColor] = ns(style.outlineColor)
                    attrs[.strokeWidth] = 22.0
                }
                s.append(NSAttributedString(string: w, attributes: attrs))
            }
            s.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: s.length))
            // As titles do it: the system's letter spacing, by the caption's size.
            if let tracking {
                let amount = CGFloat(tracking / 100) * pt
                s.addAttribute(.tracking, value: amount, range: NSRange(location: 0, length: s.length))
                if gap > 0 {
                    let str = s.string as NSString
                    for i in 0..<str.length where str.character(at: i) == 0x20 {
                        s.addAttribute(.tracking, value: amount + gap, range: NSRange(location: i, length: 1))
                    }
                }
            }
            return s
        }
        let fill = text(fill: true)
        // A set line height is the whole distance from one line to the next: the font's own gap isn't added to it.
        let opts: NSString.DrawingOptions = style.lineHeight != nil ? [.usesLineFragmentOrigin] : [.usesLineFragmentOrigin, .usesFontLeading]
        let bounds = fill.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: opts)
        if breaks != nil, shrink == 1, bounds.width > output.width * 0.92 {
            return draw(layer, output: output, shrink: output.width * 0.92 / bounds.width)
        }
        let shadow = style.showsShadow ? style.shadow : nil
        let reach = shadow.map { CGFloat($0.blur * 1.5 + $0.distance) * k } ?? 0
        // Room for the outline and the shadow.
        let pad = ceil(pt * 0.3 + reach)
        let tw = ceil(bounds.width) + 1, th = ceil(bounds.height)
        guard let ctx = context(Int(tw + pad * 2), Int(th + pad * 2)) else { return nil }
        ctx.setLineJoin(.round)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let r = CGRect(x: pad, y: pad, width: tw, height: th)
        if let shadow {
            // One shadow for the letters and their outline together, not one for each.
            let s = shadow.color
            ctx.setShadow(offset: shadow.offset(scale: k), blur: CGFloat(shadow.blur) * k,
                          color: CGColor(srgbRed: s.r, green: s.g, blue: s.b, alpha: CGFloat(shadow.opacity)))
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        if style.outline { text(fill: false).draw(with: r, options: opts) }
        fill.draw(with: r, options: opts)
        if shadow != nil { ctx.endTransparencyLayer() }
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = ctx.makeImage() else { return nil }
        return Drawn(image: CIImage(cgImage: cg), pad: pad, text: CGSize(width: tw, height: th))
    }
}
