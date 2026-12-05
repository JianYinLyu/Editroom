import AppKit
import AVFoundation
import CoreImage

/// Captions' look: the settings on the caption track, and what's set on single captions and words.
extension SelfTest {
    /// An image on a clear frame of this size: RGBA bytes, the top row first.
    static func pixels(_ image: CIImage?, _ size: CGSize) -> [UInt8] {
        let w = Int(size.width), h = Int(size.height)
        var data = [UInt8](repeating: 0, count: w * h * 4)
        guard let image, let cg = TimelineCompositor.context.createCGImage(image, from: CGRect(origin: .zero, size: size)) else { return data }
        data.withUnsafeMutableBytes { buf in
            if let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        return data
    }

    /// Where the pixels at least this opaque are: left, right, top and bottom (rows from the top).
    static func inked(_ data: [UInt8], _ size: CGSize, alpha: UInt8 = 200) -> (x0: Int, x1: Int, y0: Int, y1: Int)? {
        let w = Int(size.width), h = Int(size.height)
        var x0 = w, x1 = -1, y0 = h, y1 = -1
        for y in 0..<h {
            for x in 0..<w where data[(y * w + x) * 4 + 3] >= alpha {
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
            }
        }
        return x1 < 0 ? nil : (x0, x1, y0, y1)
    }

    /// Captions as they were drawn before they had a font, spacing or shadow of their own, kept here to check that
    /// a caption track with none of those set still draws the same, pixel for pixel.
    private static func firstCaption(words: [String], lit: Int?, style: CaptionStyle, output: CGSize) -> CIImage? {
        let pt = CGFloat(style.size) * min(output.width, output.height) / 1080
        let ns = { (c: RGBA) in NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a) }
        let font = NSFont.systemFont(ofSize: pt, weight: .heavy)
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byWordWrapping
        func text(fill: Bool) -> NSAttributedString {
            let s = NSMutableAttributedString()
            for (i, w) in words.enumerated() {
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
        let w = Int(tw + pad * 2), h = Int(th + pad * 2)
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.setLineJoin(.round)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let r = CGRect(x: pad, y: pad, width: tw, height: th)
        if style.outline { outline.draw(with: r, options: opts) }
        fill.draw(with: r, options: opts)
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = ctx.makeImage() else { return nil }
        let drawn = CIImage(cgImage: cg)
        let e = drawn.extent
        let cy = (1 - style.y) * output.height
        let y = min(max(cy - e.height / 2, 0), output.height - e.height)
        return drawn.transformed(by: CGAffineTransform(translationX: ((output.width - e.width) / 2).rounded(), y: y.rounded()))
    }

    private static func said(_ words: [(String, Double)], end: Double) -> CaptionBlock {
        var out: [CaptionBlock.Word] = []
        for (i, w) in words.enumerated() {
            out.append(CaptionBlock.Word(start: w.1, end: i + 1 < words.count ? words[i + 1].1 - 0.05 : end - 0.3, text: w.0,
                                         source: w.1, covers: [w.1]))
        }
        return CaptionBlock(clipID: UUID(), assetID: UUID(), start: words[0].1, end: end, words: out)
    }

    /// The caption track's own look: font, spacing, shadow, place, lines, words appearing, and how long captions run.
    static func captionStyle(_ video: MediaAsset) -> Bool {
        let size = CGSize(width: 1280, height: 720)
        // Nothing new set: the same picture as ever, and the same file.
        let plain = CaptionStyle()
        let phrase = ["so", "here's", "the", "thing."]
        let now = pixels(CaptionRenderer.image(words: phrase, lit: 1, style: plain, output: size), size)
        let then = pixels(firstCaption(words: phrase, lit: 1, style: plain, output: size), size)
        var noOutline = plain
        noOutline.outline = false
        noOutline.size = 96
        let same = now == then && inked(now, size) != nil
            && pixels(CaptionRenderer.image(words: phrase, lit: nil, style: noOutline, output: size), size)
                == pixels(firstCaption(words: phrase, lit: nil, style: noOutline, output: size), size)
        let old = try? JSONDecoder().decode(CaptionStyle.self, from: Data(#"{"size":64,"y":0.78,"highlight":true}"#.utf8))
        let keys = ((try? JSONSerialization.jsonObject(with: JSONEncoder().encode(plain))) as? [String: Any]).map { Set($0.keys) }
        var set = plain
        set.fontName = "Helvetica"; set.tracking = 4; set.shadow = TextShadow(); set.align = .left; set.x = 0.2
        set.lineChars = 18; set.lineHeight = 0.9; set.reveal = true; set.linger = 2; set.phraseChars = 60
        let kept = (try? JSONDecoder().decode(CaptionStyle.self, from: JSONEncoder().encode(set))) == set
        let files = old == plain && keys == ["size", "y", "highlight", "textColor", "highlightColor", "outline", "outlineColor"]
            && kept && plain.isPlain && !set.isPlain

        // Words appearing as they're said: one layer a word, each to the next word, none past the caption.
        var reveal = plain
        reveal.reveal = true
        reveal.highlight = false
        reveal.shadow = TextShadow()
        let two = said([("hello", 1), ("world", 1.5)], end: 3)
        let steps = CaptionRenderer.layers([two], style: reveal)
        let timed = steps.count == 2 && steps[0].shown == 1 && steps[0].lit == nil && steps[0].start == 1 && steps[0].end == 1.5
            && steps[1].shown == nil && steps[1].start == 1.5 && steps[1].end == 3
        var both = reveal
        both.highlight = true
        let lit = CaptionRenderer.layers([two], style: both).map(\.lit) == [0, 1]
        // A caption cut short by the next: no word's layer outlasts it.
        let short = said([("one", 1), ("two", 1.5), ("three", 2.5)], end: 2)
        let cut = CaptionRenderer.layers([short], style: plain)
        let clamped = cut.count == 2 && cut.allSatisfy { $0.end <= 2 && $0.start < $0.end }
        // The word to come leaves nothing behind (no outline, no shadow), and the one showing doesn't move.
        var unmoved = false, clear = false
        if steps.count == 2 {
            let first = pixels(steps[0].image(output: size), size), second = pixels(steps[1].image(output: size), size)
            let w = Int(size.width), h = Int(size.height)
            // Where the second word is: opaque with both showing, not with one.
            var from = w
            for y in 0..<h {
                for x in 0..<w where second[(y * w + x) * 4 + 3] >= 200 && first[(y * w + x) * 4 + 3] < 200 { from = min(from, x) }
            }
            if from < w, let all = inked(second, size), let one = inked(first, size), one.x1 < from {
                clear = true
                unmoved = one.x0 == all.x0
                for y in 0..<h {
                    for x in 0..<w {
                        let i = (y * w + x) * 4
                        if x >= from + 24, first[i + 3] != 0 { clear = false }
                        if x < from - 24, first[i..<i + 4] != second[i..<i + 4] { unmoved = false }
                    }
                }
            }
        }

        // Left, right: that edge of the words sits at the place across, and stays inside the frame.
        var edge = plain
        edge.outline = false
        edge.highlight = false
        edge.lineChars = 40
        edge.align = .left
        edge.x = 0.25
        let leftBox = inked(pixels(CaptionRenderer.layers([said([("left", 1), ("edge", 2)], end: 3)], style: edge).first?.image(output: size), size), size)
        edge.align = .right
        edge.x = 0.75
        let rightBox = inked(pixels(CaptionRenderer.layers([said([("right", 1), ("edge", 2)], end: 3)], style: edge).first?.image(output: size), size), size)
        edge.x = 0.99
        edge.align = .left
        let insideBox = inked(pixels(CaptionRenderer.layers([said([("kept", 1), ("inside", 2)], end: 3)], style: edge).first?.image(output: size), size), size)
        // With no place set, they rest at the margin on their side rather than starting from the middle.
        edge.x = nil
        let restBox = inked(pixels(CaptionRenderer.layers([said([("rests", 1), ("here", 2)], end: 3)], style: edge).first?.image(output: size), size), size)
        let aligned = abs((leftBox?.x0 ?? -99) - 320) <= 8 && abs((rightBox?.x1 ?? -99) - 960) <= 8
            && (insideBox?.x1 ?? 9999) < 1280 && (insideBox?.x0 ?? 0) > 900
            && abs((restBox?.x0 ?? -99) - 90) <= 8

        // A font that isn't there falls back to the system's; one that is draws in it.
        var fonted = plain
        fonted.fontName = "No Such Font 4821"
        let missing = CaptionRenderer.layers([two], style: fonted).first
        fonted.fontName = "Helvetica"
        let found = CaptionRenderer.layers([two], style: fonted).first
        let fallback = missing?.font == nil && inked(pixels(missing?.image(output: size), size), size) != nil
            && found?.font != nil && pixels(found?.image(output: size), size) != pixels(missing?.image(output: size), size)

        // Lines broken by their words alone: the same on a wide frame and a tall one, and never wider than the frame.
        var lines = plain
        lines.lineChars = 12
        let six = said([("how", 1), ("do", 1.2), ("farmers", 1.4), ("grow", 1.8), ("their", 2), ("carrots", 2.3)], end: 4)
        let broken = CaptionRenderer.layers([six], style: lines).first
        let wide = broken?.image(output: CGSize(width: 1920, height: 1080))?.extent.height
        let tall = broken?.image(output: CGSize(width: 1080, height: 1920))?.extent.height
        lines.lineChars = 200
        lines.size = 220
        let long = inked(pixels(CaptionRenderer.layers([six], style: lines).first?.image(output: size), size), size, alpha: 1)
        let breaks = broken?.breaks == [2, 4, 5] && wide != nil && wide == tall
            && long.map { $0.x1 - $0.x0 < Int(size.width * 0.96) && $0.x0 > 0 && $0.x1 < Int(size.width) - 1 } == true

        // A set line height is the whole step from one line to the next.
        let portrait = CGSize(width: 1080, height: 1920)
        func high(_ lh: Double) -> CGFloat? {
            var st = plain
            st.lineChars = 12; st.lineHeight = lh; st.outline = false
            return CaptionRenderer.layers([six], style: st).first?.image(output: portrait)?.extent.height
        }
        var spaced = false
        if let a = high(1), let b = high(1.2) {
            // Four lines, so three steps between them and the last line's own height.
            let pt = CGFloat(plain.size)
            spaced = abs((b - a) - 4 * 0.2 * pt) <= 2
            if !spaced { log("CAPTION SPACED \(a) \(b) pt=\(pt)") }
        }

        // How long captions run, and how long one waits for the next.
        var p = Project()
        p.width = 1280; p.height = 720; p.fps = 30
        p.assets = [video]
        let clip = Clip(trackID: p.audioTracks[0].id, kind: .audio, assetID: video.id, start: 5, duration: 3, sourceStart: 1)
        p.clips = [clip]
        p.addCaptions([clip.id])
        let heard: [(String, Double, Double)] = [("so", 1.1, 1.3), ("here's", 1.35, 1.6), ("the", 1.62, 1.7), ("thing.", 1.72, 2.0),
                                                 ("we", 2.8, 2.95), ("made", 3.0, 3.3), ("it", 3.35, 3.5)]
        let script = Transcript(words: heard.map { Transcript.Word(start: $0.1, end: $0.2, text: $0.0) }, language: "en")
        let asIs = CaptionLayout.blocks(p) { _ in script }
        p.captions?.style.linger = 10
        let waits = CaptionLayout.blocks(p) { _ in script }
        p.captions?.style.linger = 0.1
        let briefly = CaptionLayout.blocks(p) { _ in script }
        p.captions?.style.linger = nil
        // One that can't stay until the next leaves as speech left out of the captions starts; one that can, stays.
        var quiet = p
        quiet.captionFixes = [video.id: [CaptionFix(start: 2.8, text: ""), CaptionFix(start: 3.0, text: "")]]
        quiet.captions?.style.linger = 1
        let gap = CaptionLayout.blocks(quiet) { _ in script }
        quiet.captions?.style.linger = 5
        let across = CaptionLayout.blocks(quiet) { _ in script }
        let leaves = gap.count == 2 && abs(gap[0].end - 6.8) < 0.001 && gap[0].until != nil && asIs.first?.until == nil
            && across.count == 2 && across[0].end == across[1].start
        p.captions?.style.phraseChars = 8
        let shorter = CaptionLayout.blocks(p) { _ in script }
        var stays = false
        if asIs.count == 2, waits.count == 2, briefly.count == 2 {
            stays = asIs[0].end < asIs[1].start - 0.2 && waits[0].end == waits[1].start && waits[1].end == p.duration
                && abs(briefly[0].end - (asIs[0].end + 0.1)) < 1e-9 && waits.map(\.text) == asIs.map(\.text)
        }
        let lengths = shorter.count > asIs.count && shorter.map(\.text).joined(separator: " ") == asIs.map(\.text).joined(separator: " ")

        // What a full caption costs to draw (five lines, a shadow), once: it's kept after.
        var heavy = plain
        heavy.fontName = "Helvetica"; heavy.tracking = 4; heavy.shadow = TextShadow(); heavy.lineChars = 14; heavy.size = 120; heavy.outline = false
        let many = said((0..<14).map { ("word\($0)", 1 + Double($0) * 0.2) }, end: 5)
        var cost: [String] = []
        for side in [1080.0, 2160.0] {
            let t = CACurrentMediaTime()
            let made = CaptionRenderer.layers([many], style: heavy).first?.image(output: CGSize(width: side, height: side * 16 / 9))
            cost.append(String(format: "%.0f:%.1fms", side, (CACurrentMediaTime() - t) * 1000) + (made == nil ? "!" : ""))
        }

        let good = same && files && timed && lit && clamped && clear && unmoved && aligned && fallback && breaks && spaced && stays && leaves && lengths
        log("CAPTION STYLE \(good ? "OK" : "FAIL") same=\(same) files=\(files) timed=\(timed) lit=\(lit) clamped=\(clamped) clear=\(clear) unmoved=\(unmoved) aligned=\(aligned) \(leftBox.map { "\($0.x0)" } ?? "-")/\(rightBox.map { "\($0.x1)" } ?? "-") fallback=\(fallback) breaks=\(breaks) \(broken?.breaks ?? []) spaced=\(spaced) stays=\(stays) leaves=\(leaves) lengths=\(lengths) draw=\(cost)")
        return good
    }

}
