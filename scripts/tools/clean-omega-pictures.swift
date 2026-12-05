// clean-omega-pictures.swift
//
// Builds the four SCUF Omega controller pictures for GDHub (front, back, side-left, side-right)
// from SCUF's own quick-start-guide images, plus a comparison contact sheet.
//
// Usage (compiled is the way: about 5 s; `swift file.swift` interprets without optimisation and takes minutes):
//   swiftc -O scripts/tools/clean-omega-pictures.swift -o /tmp/clean-omega-pictures
//   /tmp/clean-omega-pictures <input-folder> <output-folder> [--debug <dir>] [--envision <dir>]
//   (or: swift scripts/tools/clean-omega-pictures.swift <input-folder> <output-folder> ...)
//
//   <input-folder>   holds PRD25-OMEGA-QSG-FeatureCallouts-1080x1080_1.png and
//                    PRD26-OMEGA-QSG-SideButton-1080x1080.png (treated as untrusted data; only read)
//   <output-folder>  receives omega-front.png, omega-back.png, omega-side-left.png,
//                    omega-side-right.png (the app's sizes) and preview.png (contact sheet)
//   --debug <dir>    optional: detected callouts, before/after of every filled callout, checks on white and blue
//   --envision <dir> optional: folder with envision-pro-{front,back,side-left,side-right}.png
//                    (default: <output-folder>/../../../Sources/GDHub/Resources)
//
// Facts about the inputs (measured, not assumed)
//   Both PNGs are real RGBA files: the "black background" seen in viewers is transparency, the controller
//   silhouette is already cut out with a clean anti-aliased alpha, the shell is opaque, and under the
//   feet of the front/back controllers there is SCUF's own soft drop shadow (black, low alpha).
//   The numbered callouts are opaque light-grey disks, so where one sits on the silhouette edge it also
//   adds a bump to the alpha. That means a callout has to be repaired in alpha as well as in colour.
//
// What it does
//   1. FeatureCallouts: finds every numbered callout disk that sits on a controller and rebuilds the pixels
//      under it (colour AND alpha, premultiplied) from the controller itself, in this order of preference:
//        a. a whole-hole copy (nearby offsets, the mirrored half of the controller, sub-pixel refined) whose
//           ring matches the ring around the hole; feathered. Done for all disks first, and such fills then
//           count as real shell for the rest;
//        b. exemplar (patch by patch) inpainting, kept only when its patch error is small (or the ring is the
//           touchpad's busy hex pattern);
//        c. row-/column-wise line fill where the hole sits on a straight horizontal/vertical structure;
//        d. smooth diffusion fill (alpha edge re-sharpened) with matched grain.
//      Then removes SCUF's contact shadow (pure black, partial alpha), keeps only the front and back
//      controllers, softens the outline by about a pixel, and frames each on a 670x480 canvas like the
//      Envision Pro picture.
//   2. SideButton: removes the grey circle outline (alpha = controller only), fades the grip where the
//      circle cut it, frames it on 320x480. The left side is the right side mirrored.
//   3. Writes everything, deterministically (no randomness, no clock).
//
// Frameworks: Foundation, CoreGraphics, ImageIO, Accelerate only.

import Foundation
import CoreGraphics
import ImageIO
import Accelerate

// MARK: - Constants (tuned by eye on the 2026-12 downloads; all in source-image pixels unless noted)

// Callout detection: opaque, light-grey, low-saturation fill.
let greyChannelSpread: Float = 6          // max(R,G,B) - min(R,G,B) at most this
let greyLow: Float = 175                  // channel mean range of a callout fill
let greyHigh: Float = 248
let calloutMinAlpha: Float = 250          // callouts are fully opaque
let diskMinSide = 24, diskMaxSide = 46    // bounding-box side of a callout fill
let diskMaxAspectDiff = 3                 // |w-h| at most this
let diskMinFill: Float = 0.40             // component area / (pi/4 * w * h)
let rimMargin: Float = 3.0                // hole radius = fill radius + this (anti-aliased rim and digits)
let featherWidth: Float = 3.5             // hole edge blends back to the original over this many px
let ringWidth: Float = 9.0                // matching ring around the hole, outside the hard hole
let coarseOffsetDiameters: [Float] = [1.0, 1.2, 1.4, 1.6, 1.9]   // first-pass source offsets, in callout diameters
let denseRangeMin: Float = 1.0, denseRangeMax: Float = 2.4       // dense search: offsets of this many diameters
let denseMirrorRange = 45                 // dense search around the mirrored position, +- this many px
let denseTrigger: Float = 40              // dense search runs when the coarse best score is above this
let pixelErrorCap: Float = 4 * 40 * 40    // ring score: per-pixel squared error is truncated here (4 channels, ~40 levels each)
let topForTexture = 14                    // candidates re-ranked with the texture check
let texturePenaltyWeight: Float = 6       // weight of (source hole texture - ring texture)^2
let dcClamp: Float = 30                   // largest brightness correction applied to a copied patch
let copyAbsolute: Float = 160             // a whole-hole copy is accepted if its ring score is at most this ...
let copyRelative: Float = 0.12            // ... or this fraction of the ring's own variance (busy surfaces) ...
let mirrorRelative: Float = 0.35          // ... or, for a mirrored copy, this fraction
let exemplarPatchRadius = 5               // exemplar fill: patch is (2r+1)^2 px
let exemplarSearchRadius = 70             // exemplar fill: patch sources within this many px of the hole (and of its mirror image)
let exemplarDCClamp: Float = 15           // exemplar fill: largest brightness correction per patch
let exemplarTextureWeight: Float = 1.5    // exemplar fill: penalty for a candidate patch busier/calmer than the known part
let exemplarMaxPatchError: Float = 60     // exemplar fill is kept only if its mean squared patch error is at most this ...
let busyRingTexture: Float = 12           // ... or, on a busy ring (mean gradient at least this: the touchpad's hex pattern) ...
let busyRelativeError: Float = 0.25       // ... at most this fraction of the ring's variance
let refineTop = 3                         // sub-pixel (bilinear, +-0.75 px) refinement of this many best candidates
let directionalRatio: Float = 0.3         // line fill is used when the hole's ends agree this much better along than across ...
let directionalCalm: Float = 32           // ... or when they agree this closely (sum of |difference| over 4 channels) and ...
let directionalCalmRatio: Float = 0.85    // ... at least this much better along than across
let diffusionIterations = 800
let diffuseAlphaSharpness: Float = 5      // slope of the alpha re-sharpening after a diffusion fill

// Silhouette clean-up.
let keepShadow = false                    // true keeps SCUF's drop shadow under the feet (the Envision pictures have one); it is clipped hard in places, so default off
let shadowMinAlpha: Float = 3             // alpha floor for the shadow's connected area
let shadowBlack: Float = 4                // max channel of a pure-black shadow pixel
let shadowReach = 70                      // how far (px) the soft shadow may reach from the shell
let shadowReachWhenDropped = 2            // px kept around the shell when keepShadow is false

// Framing: the controller's solid box (alpha >= 128) is fitted inside the Envision box with the same centre.
let canvasFB = (w: 670, h: 480)
let canvasSide = (w: 320, h: 480)
let sideMarginX: CGFloat = 8              // the Omega side view is wider than the Envision's: allow nearly the full canvas width

// Side view (SideButton image).
let sideInsetFromRingInner: Float = 3.0   // cut this far inside the inner edge of the outline
let sideFadeWidth: Float = 26             // the grip fades out over this many px where the circle cut it

// MARK: - Image helpers

struct Img {
    var w: Int
    var h: Int
    var p: [Float]          // RGBA, 4 per pixel, 0...255. Straight alpha unless a function says "premultiplied".
    init(w: Int, h: Int) { self.w = w; self.h = h; p = [Float](repeating: 0, count: w * h * 4) }
}

func fail(_ s: String) -> Never { FileHandle.standardError.write((s + "\n").data(using: .utf8)!); exit(1) }

let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func loadImage(_ path: String) -> Img {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { fail("cannot read \(path)") }
    let w = cg.width, h = cg.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: srgb,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    var im = Img(w: w, h: h)
    for i in 0..<(w * h) {
        let a = Float(bytes[i * 4 + 3])
        if a > 0 { for c in 0..<3 { im.p[i * 4 + c] = min(255, Float(bytes[i * 4 + c]) * 255 / a) } }
        im.p[i * 4 + 3] = a
    }
    return im
}

func premultiplied(_ im: Img) -> Img {
    var o = im
    for i in 0..<(im.w * im.h) {
        let a = im.p[i * 4 + 3] / 255
        for c in 0..<3 { o.p[i * 4 + c] = im.p[i * 4 + c] * a }
    }
    return o
}

func unpremultiplied(_ im: Img) -> Img {
    var o = im
    for i in 0..<(im.w * im.h) {
        let a = im.p[i * 4 + 3] / 255
        if a > 0.002 { for c in 0..<3 { o.p[i * 4 + c] = max(0, min(255, im.p[i * 4 + c] / a)) } }
        else { for c in 0..<3 { o.p[i * 4 + c] = 0 } }
    }
    return o
}

/// Premultiplied 8-bit RGBA bytes of a straight-alpha float image.
func premultipliedBytes(_ im: Img) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: im.w * im.h * 4)
    for i in 0..<(im.w * im.h) {
        let a = im.p[i * 4 + 3] / 255
        for c in 0..<3 { out[i * 4 + c] = UInt8(max(0, min(255, (im.p[i * 4 + c] * a).rounded()))) }
        out[i * 4 + 3] = UInt8(max(0, min(255, im.p[i * 4 + 3].rounded())))
    }
    return out
}

func makeCGImage(_ im: Img) -> CGImage {
    var bytes = premultipliedBytes(im)
    let ctx = CGContext(data: &bytes, width: im.w, height: im.h, bitsPerComponent: 8, bytesPerRow: im.w * 4, space: srgb,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    return ctx.makeImage()!
}

func savePNG(_ cg: CGImage, _ path: String) {
    try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                             withIntermediateDirectories: true)
    guard let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)
    else { fail("cannot write \(path)") }
    CGImageDestinationAddImage(dest, cg, nil)
    if !CGImageDestinationFinalize(dest) { fail("cannot finish \(path)") }
}

func savePNG(_ im: Img, _ path: String) { savePNG(makeCGImage(im), path) }

/// Composite a straight-alpha image over a flat colour (for debug views and the contact sheet).
func over(_ im: Img, _ bg: (Float, Float, Float)) -> Img {
    var o = Img(w: im.w, h: im.h)
    for i in 0..<(im.w * im.h) {
        let a = im.p[i * 4 + 3] / 255
        o.p[i * 4] = im.p[i * 4] * a + bg.0 * (1 - a)
        o.p[i * 4 + 1] = im.p[i * 4 + 1] * a + bg.1 * (1 - a)
        o.p[i * 4 + 2] = im.p[i * 4 + 2] * a + bg.2 * (1 - a)
        o.p[i * 4 + 3] = 255
    }
    return o
}

func crop(_ im: Img, x: Int, y: Int, w: Int, h: Int) -> Img {
    var o = Img(w: w, h: h)
    for yy in 0..<h {
        for xx in 0..<w {
            let sx = x + xx, sy = y + yy
            guard sx >= 0, sy >= 0, sx < im.w, sy < im.h else { continue }
            for c in 0..<4 { o.p[(yy * w + xx) * 4 + c] = im.p[(sy * im.w + sx) * 4 + c] }
        }
    }
    return o
}

func upscaleNearest(_ im: Img, _ k: Int) -> Img {
    var o = Img(w: im.w * k, h: im.h * k)
    for y in 0..<o.h { for x in 0..<o.w { for c in 0..<4 { o.p[(y * o.w + x) * 4 + c] = im.p[((y / k) * im.w + x / k) * 4 + c] } } }
    return o
}

func paste(_ dst: inout Img, _ src: Img, x: Int, y: Int) {
    for yy in 0..<src.h {
        for xx in 0..<src.w {
            let dx = x + xx, dy = y + yy
            guard dx >= 0, dy >= 0, dx < dst.w, dy < dst.h else { continue }
            for c in 0..<4 { dst.p[(dy * dst.w + dx) * 4 + c] = src.p[(yy * src.w + xx) * 4 + c] }
        }
    }
}

func smoothstep(_ t: Float) -> Float { let c = max(0, min(1, t)); return c * c * (3 - 2 * c) }

// MARK: - Connected components

struct Comp {
    var id: Int
    var seed = 0
    var area = 0
    var minX = Int.max, maxX = -1, minY = Int.max, maxY = -1
    var sumX = 0, sumY = 0
    var bw: Int { maxX - minX + 1 }
    var bh: Int { maxY - minY + 1 }
}

func components(_ mask: [Bool], _ w: Int, _ h: Int) -> (labels: [Int32], comps: [Comp]) {
    var labels = [Int32](repeating: -1, count: w * h)
    var comps: [Comp] = []
    var stack: [Int] = []
    for s in 0..<(w * h) where mask[s] && labels[s] < 0 {
        var c = Comp(id: comps.count)
        c.seed = s
        labels[s] = Int32(c.id)
        stack.append(s)
        while let i = stack.popLast() {
            let x = i % w, y = i / w
            c.area += 1; c.sumX += x; c.sumY += y
            c.minX = min(c.minX, x); c.maxX = max(c.maxX, x); c.minY = min(c.minY, y); c.maxY = max(c.maxY, y)
            if x > 0, mask[i - 1], labels[i - 1] < 0 { labels[i - 1] = Int32(c.id); stack.append(i - 1) }
            if x < w - 1, mask[i + 1], labels[i + 1] < 0 { labels[i + 1] = Int32(c.id); stack.append(i + 1) }
            if y > 0, mask[i - w], labels[i - w] < 0 { labels[i - w] = Int32(c.id); stack.append(i - w) }
            if y < h - 1, mask[i + w], labels[i + w] < 0 { labels[i + w] = Int32(c.id); stack.append(i + w) }
        }
        comps.append(c)
    }
    return (labels, comps)
}

func dilate(_ m: [Bool], _ w: Int, _ h: Int, _ r: Int) -> [Bool] {
    var cur = m
    for _ in 0..<r {
        var nxt = cur
        for y in 0..<h { for x in 0..<w where !cur[y * w + x] {
            if (x > 0 && cur[y * w + x - 1]) || (x < w - 1 && cur[y * w + x + 1]) || (y > 0 && cur[(y - 1) * w + x]) || (y < h - 1 && cur[(y + 1) * w + x]) {
                nxt[y * w + x] = true
            }
        } }
        cur = nxt
    }
    return cur
}

// MARK: - Callout detection

struct Disk {
    var cx: Float, cy: Float
    var r: Float                // fill radius
    var rHole: Float { r + rimMargin }
    var rOuter: Float { r + rimMargin + featherWidth }
}

/// Opaque, light-grey, low-saturation, near-circular components (straight-alpha image).
func detectDisks(_ im: Img) -> [Disk] {
    let w = im.w, h = im.h
    var m = [Bool](repeating: false, count: w * h)
    for i in 0..<(w * h) {
        let r = im.p[i * 4], g = im.p[i * 4 + 1], b = im.p[i * 4 + 2]
        let mx = max(r, g, b), mn = min(r, g, b), mean = (r + g + b) / 3
        m[i] = im.p[i * 4 + 3] >= calloutMinAlpha && (mx - mn) <= greyChannelSpread && mean >= greyLow && mean <= greyHigh
    }
    let (_, comps) = components(m, w, h)
    var out: [Disk] = []
    for c in comps {
        guard c.bw >= diskMinSide, c.bw <= diskMaxSide, c.bh >= diskMinSide, c.bh <= diskMaxSide,
              abs(c.bw - c.bh) <= diskMaxAspectDiff else { continue }
        let fill = Float(c.area) / (Float.pi / 4 * Float(c.bw * c.bh))
        guard fill >= diskMinFill else { continue }
        out.append(Disk(cx: Float(c.minX + c.maxX) / 2, cy: Float(c.minY + c.maxY) / 2,
                        r: Float(c.bw + c.bh) / 4 + 0.75))
    }
    out.sort { ($0.cy / 40).rounded() == ($1.cy / 40).rounded() ? $0.cx < $1.cx : $0.cy < $1.cy }
    return out
}

// MARK: - Callout filling (premultiplied image, 4 channels)

struct FillReport {
    var disk: Disk
    var method: String          // "copy" or "diffuse"
    var score: Float
    var detail: String
}

/// Best-fit mirror axis (x of the vertical middle) of the solid part of `solid` in the given box.
func findMirrorAxis(_ im: Img, solid: [Bool], x0: Int, x1: Int, y0: Int, y1: Int, ignore: [Bool]) -> Float {
    var best: Float = 0, bestScore = Float.greatestFiniteMagnitude
    var a2 = x0 + x1 - 40   // 2*axis, in half-pixel steps
    while a2 <= x0 + x1 + 40 {
        var sum: Float = 0, n = 0
        var y = y0
        while y < y1 {
            var x = x0
            while x < x1 {
                let mx = a2 - x
                if mx >= x0 && mx < x1 {
                    let i = y * im.w + x, j = y * im.w + mx
                    if solid[i] && solid[j] && !ignore[i] && !ignore[j] {
                        for c in 0..<3 { sum += abs(im.p[i * 4 + c] - im.p[j * 4 + c]) }
                        n += 1
                    }
                }
                x += 2
            }
            y += 2
        }
        if n > 2000 {
            let s = sum / Float(n)
            if s < bestScore { bestScore = s; best = Float(a2) / 2 }
        }
        a2 += 1
    }
    return best
}

func fillDisks(_ im: inout Img, disks: [Disk], mirrorAxis: Float, debugDir: String?, tag: String) -> [FillReport] {
    let w = im.w, h = im.h
    // pending: pixels of holes not yet filled (no ring evidence). holeAll: every hole region, never used as a source.
    var pending = [Bool](repeating: false, count: w * h)
    var holeAll = [Bool](repeating: false, count: w * h)
    // Overlapping holes: a pixel stays pending / unusable until every hole covering it is done.
    var pendCount = [UInt8](repeating: 0, count: w * h)
    var holeCount = [UInt8](repeating: 0, count: w * h)
    for d in disks {
        let R = Int(d.rOuter.rounded(.up)) + 1
        for dy in -R...R { for dx in -R...R {
            let x = Int(d.cx.rounded()) + dx, y = Int(d.cy.rounded()) + dy
            guard x >= 0, y >= 0, x < w, y < h else { continue }
            let ddx = Float(x) - d.cx, ddy = Float(y) - d.cy
            if (ddx * ddx + ddy * ddy).squareRoot() <= d.rOuter { pendCount[y * w + x] += 1; holeCount[y * w + x] += 1; pending[y * w + x] = true; holeAll[y * w + x] = true }
        } }
    }
    let before = im
    var reports: [FillReport] = []

    // Summed-area table of the hole regions: tells in O(1) whether a patch touches any hole.
    var holeInt = [Int32](repeating: 0, count: (w + 1) * (h + 1))
    func rebuildHoleInt() {
        for y in 0..<h { var row: Int32 = 0; for x in 0..<w {
            row += holeAll[y * w + x] ? 1 : 0
            holeInt[(y + 1) * (w + 1) + x + 1] = holeInt[y * (w + 1) + x + 1] + row
        } }
    }
    rebuildHoleInt()

    // Gradient magnitude of the untouched image and its summed-area table (texture check of exemplar patches).
    var gmag = [Float](repeating: 0, count: w * h)
    for y in 0..<h { for x in 0..<w {
        let i = y * w + x
        var t: Float = 0
        if x + 1 < w { for c in 0..<3 { t += abs(im.p[i * 4 + c] - im.p[(i + 1) * 4 + c]) } }
        if y + 1 < h { for c in 0..<3 { t += abs(im.p[i * 4 + c] - im.p[(i + w) * 4 + c]) } }
        gmag[i] = t / 6
    } }
    var gInt = [Double](repeating: 0, count: (w + 1) * (h + 1))
    for y in 0..<h { var row: Double = 0; for x in 0..<w {
        row += Double(gmag[y * w + x])
        gInt[(y + 1) * (w + 1) + x + 1] = gInt[y * (w + 1) + x + 1] + row
    } }

    func inside(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < w && y < h }

    /// Bilinear sample of the four premultiplied channels; nil if any corner is outside, or inside a hole.
    func sample(_ x: Float, _ y: Float, allowPending: Bool) -> [Float]? {
        let x0 = Int(x.rounded(.down)), y0 = Int(y.rounded(.down))
        guard x0 >= 0, y0 >= 0, x0 + 1 < w, y0 + 1 < h else { return nil }
        let fx = x - Float(x0), fy = y - Float(y0)
        var out: [Float] = [0, 0, 0, 0]
        for (ox, oy, wt) in [(0, 0, (1 - fx) * (1 - fy)), (1, 0, fx * (1 - fy)), (0, 1, (1 - fx) * fy), (1, 1, fx * fy)] where wt > 0 {
            let j = (y0 + oy) * w + x0 + ox
            if allowPending ? false : holeAll[j] { return nil }
            if allowPending && pending[j] { return nil }
            for c in 0..<4 { out[c] += im.p[j * 4 + c] * wt }
        }
        return out
    }

    // Two passes: first only whole-hole copies (they are as good as the original shell and become sources for the
    // rest); then the fallbacks for whatever is left.
    var done = [Bool](repeating: false, count: disks.count)
    var reportAt = [FillReport?](repeating: nil, count: disks.count)
    for pass in 0..<2 { for (diskIndex, d) in disks.enumerated() {
        if done[diskIndex] { continue }
        let ringR = Int((d.rHole + ringWidth).rounded(.up)) + 1
        let icx = Int(d.cx.rounded()), icy = Int(d.cy.rounded())
        var holeOffsets: [(Int, Int, Float)] = []     // dx, dy, weight
        var ringOffsets: [(Int, Int)] = []
        for dy in -ringR...ringR { for dx in -ringR...ringR {
            let ddx = Float(icx + dx) - d.cx, ddy = Float(icy + dy) - d.cy
            let dist = (ddx * ddx + ddy * ddy).squareRoot()
            if dist <= d.rOuter {
                let wgt = dist <= d.rHole ? 1 : 1 - smoothstep((dist - d.rHole) / featherWidth)
                holeOffsets.append((dx, dy, wgt))
            } else if dist <= d.rHole + ringWidth {
                ringOffsets.append((dx, dy))
            }
        } }
        let hardOffsets = holeOffsets.filter { $0.2 >= 1 }

        // Target ring pixels that carry real evidence.
        var tRing: [(Int, Int)] = []
        for (dx, dy) in ringOffsets {
            let x = icx + dx, y = icy + dy
            if inside(x, y) && !pending[y * w + x] { tRing.append((dx, dy)) }
        }
        let tRingSparse = tRing.enumerated().filter { $0.offset % 3 == 0 }.map { $0.element }
        let tIdx = tRing.map { (icy + $0.1) * w + icx + $0.0 }

        func textureAt(_ i: Int) -> Float {
            var t: Float = 0
            let x = i % w, y = i / w
            if x + 1 < w { for c in 0..<3 { t += abs(im.p[i * 4 + c] - im.p[(i + 1) * 4 + c]) } }
            if y + 1 < h { for c in 0..<3 { t += abs(im.p[i * 4 + c] - im.p[(i + w) * 4 + c]) } }
            return t / 6
        }
        var ringTexture: Float = 0
        for i in tIdx { ringTexture += textureAt(i) }
        ringTexture /= Float(max(1, tIdx.count))

        struct Cand { var cx: Int; var cy: Int; var mir: Bool }

        // Integer-position candidate: (score, dc offsets) or nil if invalid / worse than `bound`.
        func evaluate(_ c: Cand, sparse: Bool, bound: Float) -> (Float, [Float])? {
            func srcIndex(_ dx: Int, _ dy: Int) -> Int? {
                let sx = c.mir ? c.cx - dx : c.cx + dx
                let sy = c.cy + dy
                return inside(sx, sy) ? sy * w + sx : nil
            }
            for (dx, dy, _) in holeOffsets {
                guard let j = srcIndex(dx, dy), !holeAll[j] else { return nil }
            }
            let ring = sparse ? tRingSparse : tRing
            var diffs: [Float] = [0, 0, 0]
            var nDC = 0
            var pairs: [(Int, Int)] = []
            pairs.reserveCapacity(ring.count)
            for (dx, dy) in ring {
                guard let j = srcIndex(dx, dy), !pending[j] else { continue }
                pairs.append((((icy + dy) * w + (icx + dx)), j))
            }
            let n = pairs.count
            if n < ring.count * 6 / 10 || n < 60 { return nil }
            for (i, j) in pairs where im.p[i * 4 + 3] >= 254.5 && im.p[j * 4 + 3] >= 254.5 {
                for k in 0..<3 { diffs[k] += im.p[i * 4 + k] - im.p[j * 4 + k] }
                nDC += 1
            }
            let off = nDC > 20 ? diffs.map { max(-dcClamp, min(dcClamp, $0 / Float(nDC))) } : [0, 0, 0]
            var sumSq: Float = 0
            let limit = bound * Float(n * 4)
            for (i, j) in pairs {
                let aj = im.p[j * 4 + 3] / 255
                var px: Float = 0
                for k in 0..<3 { let e = im.p[i * 4 + k] - im.p[j * 4 + k] - off[k] * aj; px += e * e }
                let ea = im.p[i * 4 + 3] - im.p[j * 4 + 3]
                px += ea * ea
                sumSq += min(px, pixelErrorCap)      // truncated: one odd feature in the ring (a slot, a label) must not veto a match
                if sumSq > limit { return nil }
            }
            let dcPenalty = (off[0] * off[0] + off[1] * off[1] + off[2] * off[2]) / 3 * 0.35
            return (sumSq / Float(n * 4) + dcPenalty, off)
        }

        // Sub-pixel candidate (bilinear): full ring.
        func evaluateFrac(_ cx: Float, _ cy: Float, _ mir: Bool) -> (Float, [Float])? {
            func src(_ dx: Int, _ dy: Int, _ hole: Bool) -> [Float]? {
                let sx = mir ? cx - Float(dx) : cx + Float(dx)
                return sample(sx, cy + Float(dy), allowPending: !hole)
            }
            for (dx, dy, _) in holeOffsets where dx % 2 == 0 && dy % 2 == 0 { if src(dx, dy, true) == nil { return nil } }
            var pairs: [(Int, [Float])] = []
            for (dx, dy) in tRing {
                if let s = src(dx, dy, false) { pairs.append(((icy + dy) * w + icx + dx, s)) }
            }
            let n = pairs.count
            if n < tRing.count * 6 / 10 || n < 60 { return nil }
            var diffs: [Float] = [0, 0, 0]; var nDC = 0
            for (i, s) in pairs where im.p[i * 4 + 3] >= 254.5 && s[3] >= 254.5 {
                for k in 0..<3 { diffs[k] += im.p[i * 4 + k] - s[k] }
                nDC += 1
            }
            let off = nDC > 20 ? diffs.map { max(-dcClamp, min(dcClamp, $0 / Float(nDC))) } : [0, 0, 0]
            var sumSq: Float = 0
            for (i, s) in pairs {
                let aj = s[3] / 255
                var px: Float = 0
                for k in 0..<3 { let e = im.p[i * 4 + k] - s[k] - off[k] * aj; px += e * e }
                let ea = im.p[i * 4 + 3] - s[3]
                px += ea * ea
                sumSq += min(px, pixelErrorCap)
            }
            let dcPenalty = (off[0] * off[0] + off[1] * off[1] + off[2] * off[2]) / 3 * 0.35
            return (sumSq / Float(n * 4) + dcPenalty, off)
        }

        var scored: [(Float, Cand, [Float])] = []
        var bestSoFar = Float.greatestFiniteMagnitude
        func consider(_ c: Cand, sparse: Bool) {
            let bound = bestSoFar == Float.greatestFiniteMagnitude ? bestSoFar : max(bestSoFar * 3, 60)
            if let (s, off) = evaluate(c, sparse: sparse, bound: bound) {
                scored.append((s, c, off))
                bestSoFar = min(bestSoFar, s)
            }
        }

        // Coarse candidates: 8 directions at 1.0-1.9 diameters, and the mirrored position with jitter.
        let dirs: [(Float, Float)] = [(1, 0), (-1, 0), (0, 1), (0, -1), (0.7071, 0.7071), (-0.7071, 0.7071), (0.7071, -0.7071), (-0.7071, -0.7071)]
        for k in coarseOffsetDiameters { for (ux, uy) in dirs {
            consider(Cand(cx: icx + Int((ux * k * 2 * d.r).rounded()), cy: icy + Int((uy * k * 2 * d.r).rounded()), mir: false), sparse: false)
        } }
        let mcx = Int((2 * mirrorAxis - d.cx).rounded())
        var jy = -8
        while jy <= 8 {
            var jx = -8
            while jx <= 8 { consider(Cand(cx: mcx + jx, cy: icy + jy, mir: true), sparse: false); jx += 2 }
            jy += 2
        }
        let coarseBest = scored.map { $0.0 }.min() ?? Float.greatestFiniteMagnitude

        // Dense search: every pixel offset in an annulus of 1.0-2.4 diameters, and around the mirrored position.
        if coarseBest > denseTrigger {
            let rMin = denseRangeMin * 2 * d.r, rMax = denseRangeMax * 2 * d.r
            let rM = Int(rMax.rounded(.up))
            for dy in -rM...rM { for dx in -rM...rM {
                let dist = (Float(dx * dx + dy * dy)).squareRoot()
                if dist < rMin || dist > rMax { continue }
                consider(Cand(cx: icx + dx, cy: icy + dy, mir: false), sparse: true)
            } }
            for dy in -denseMirrorRange...denseMirrorRange { for dx in -denseMirrorRange...denseMirrorRange {
                consider(Cand(cx: mcx + dx, cy: icy + dy, mir: true), sparse: true)
            } }
        }

        // Re-rank the best candidates with the full ring and a texture check of the source's hole interior.
        scored.sort { $0.0 < $1.0 }
        func textureTerm(_ cx: Int, _ cy: Int, _ mir: Bool) -> Float {
            var tex: Float = 0
            for (dx, dy, _) in hardOffsets {
                let sx = mir ? cx - dx : cx + dx, sy = cy + dy
                tex += textureAt(sy * w + sx)
            }
            tex /= Float(max(1, hardOffsets.count))
            return texturePenaltyWeight * (tex - ringTexture) * (tex - ringTexture)
        }
        var ranked: [(Float, Cand, [Float])] = []
        for (_, c, _) in scored.prefix(topForTexture) {
            guard let (s, off) = evaluate(c, sparse: false, bound: Float.greatestFiniteMagnitude) else { continue }
            ranked.append((s + textureTerm(c.cx, c.cy, c.mir), c, off))
        }
        ranked.sort { $0.0 < $1.0 }
        var bestScore = ranked.first?.0 ?? Float.greatestFiniteMagnitude
        var best: (cx: Float, cy: Float, mir: Bool, off: [Float])? = ranked.first.map { (Float($0.1.cx), Float($0.1.cy), $0.1.mir, $0.2) }
        var subPixel = false
        // Sub-pixel refinement of the best few: patterns such as the touchpad's hex lattice need it.
        for (_, c, _) in ranked.prefix(refineTop) {
            let tex = textureTerm(c.cx, c.cy, c.mir)
            var fy: Float = -0.75
            while fy <= 0.751 {
                var fx: Float = -0.75
                while fx <= 0.751 {
                    if fx != 0 || fy != 0, let (s, off) = evaluateFrac(Float(c.cx) + fx, Float(c.cy) + fy, c.mir), s + tex < bestScore - 0.5 {
                        bestScore = s + tex; best = (Float(c.cx) + fx, Float(c.cy) + fy, c.mir, off); subPixel = true
                    }
                    fx += 0.25
                }
                fy += 0.25
            }
        }

        // How much structure does the ring have? A match is judged against that, so busy surfaces (hex pattern)
        // are not held to the standard of flat shell.
        var ringVar: Float = 0
        do {
            var mean: [Float] = [0, 0, 0, 0]
            for i in tIdx { for c in 0..<4 { mean[c] += im.p[i * 4 + c] } }
            let n = Float(max(1, tIdx.count))
            mean = mean.map { $0 / n }
            for i in tIdx { for c in 0..<4 { let e = im.p[i * 4 + c] - mean[c]; ringVar += e * e } }
            ringVar /= n * 4
        }
        // The controller is near-symmetric, so a mirrored copy of the other half is held to a looser standard
        // (lighting differs a little; the geometry is the same).
        let acceptLimit = max(copyAbsolute, copyRelative * ringVar, (best?.mir ?? false) ? mirrorRelative * ringVar : 0)

        var report: FillReport
        if let b = best, bestScore <= acceptLimit {
            for (dx, dy, wgt) in holeOffsets {
                guard inside(icx + dx, icy + dy) else { continue }
                let sx = b.mir ? b.cx - Float(dx) : b.cx + Float(dx), sy = b.cy + Float(dy)
                guard let s = sample(sx, sy, allowPending: false) ?? sample(sx, sy, allowPending: true) else { continue }
                let i = (icy + dy) * w + (icx + dx)
                let aj = s[3] / 255
                for k in 0..<3 {
                    let v = max(0, min(255, s[k] + b.off[k] * aj))
                    im.p[i * 4 + k] = v * wgt + im.p[i * 4 + k] * (1 - wgt)
                }
                im.p[i * 4 + 3] = s[3] * wgt + im.p[i * 4 + 3] * (1 - wgt)
            }
            report = FillReport(disk: d, method: subPixel ? "copy+subpixel" : "copy", score: bestScore,
                                detail: String(format: "ring var %.0f, source (%.2f,%.2f)%@ offset (%.2f,%.2f)", ringVar, b.cx, b.cy,
                                               b.mir ? " mirrored" : "", b.cx - Float(icx), b.cy - Float(icy)))
            // A good copy is as real as the rest of the shell: later holes may use it as a source.
            for (dx, dy, _) in holeOffsets where inside(icx + dx, icy + dy) {
                let j = (icy + dy) * w + icx + dx
                holeCount[j] -= 1; holeAll[j] = holeCount[j] > 0
            }
            rebuildHoleInt()
        } else {
            if pass == 0 { continue }
            var tmp = im
            let ex = exemplarFill(&tmp, d, holeAll: holeAll, holeInt: holeInt, pending: pending, mirrorAxis: mirrorAxis, gmag: gmag, gInt: gInt)
            if let (how, meanSq) = ex, meanSq <= exemplarMaxPatchError || (ringTexture >= busyRingTexture && meanSq <= busyRelativeError * ringVar) {
                im = tmp
                report = FillReport(disk: d, method: "exemplar", score: bestScore, detail: String(format: "ring var %.0f texture %.1f, %@", ringVar, ringTexture, how))
            } else {
                var how = "diffuse+grain"
                if let dir = directionalFill(&im, d, holeOffsets: holeOffsets, pending: pending) { how = "line fill: " + dir }
                else { diffuse(&im, d, holeOffsets: holeOffsets, pending: pending) }
                addGrain(&im, d, holeOffsets: holeOffsets, ringIdx: tIdx)
                report = FillReport(disk: d, method: how, score: bestScore,
                                    detail: String(format: "ring var %.0f texture %.1f, exemplar rejected: %@", ringVar, ringTexture, ex?.0 ?? "no patches"))
            }
        }
        for (dx, dy, _) in holeOffsets where inside(icx + dx, icy + dy) {
            let j = (icy + dy) * w + icx + dx
            pendCount[j] -= 1; pending[j] = pendCount[j] > 0
        }
        done[diskIndex] = true
        reportAt[diskIndex] = report
    } }
    reports = reportAt.compactMap { $0 }

    if let dir = debugDir {
        // Before/after tiles on mid blue-grey, 3x.
        let tile = 76, k = 3, cols = 4
        let rows = (disks.count + cols - 1) / cols
        var sheet = Img(w: cols * (tile * k * 2 + 12), h: rows * (tile * k + 8))
        for i in 0..<(sheet.w * sheet.h) { sheet.p[i * 4] = 70; sheet.p[i * 4 + 1] = 70; sheet.p[i * 4 + 2] = 90; sheet.p[i * 4 + 3] = 255 }
        let bg: (Float, Float, Float) = (90, 130, 190)
        let bi = over(unpremultiplied(before), bg), ai = over(unpremultiplied(im), bg)
        for (n, d) in disks.enumerated() {
            let x = Int(d.cx.rounded()) - tile / 2, y = Int(d.cy.rounded()) - tile / 2
            let a = upscaleNearest(crop(bi, x: x, y: y, w: tile, h: tile), k)
            let b = upscaleNearest(crop(ai, x: x, y: y, w: tile, h: tile), k)
            let ox = (n % cols) * (tile * k * 2 + 12), oy = (n / cols) * (tile * k + 8)
            paste(&sheet, a, x: ox, y: oy)
            paste(&sheet, b, x: ox + tile * k + 4, y: oy)
        }
        savePNG(sheet, dir + "/\(tag)-fills-before-after.png")
    }
    return reports
}

/// Exemplar-based inpainting (Criminisi et al.): the hole is filled from its boundary inwards, patch by patch,
/// each time with the best-matching patch (over the part of the patch that is already known) taken from the
/// controller itself, directly or mirrored. Structure (edges, buttons, hex pattern) continues across the hole.
func exemplarFill(_ im: inout Img, _ d: Disk, holeAll: [Bool], holeInt: [Int32], pending: [Bool], mirrorAxis: Float,
                  gmag: [Float], gInt: [Double]) -> (String, Float)? {
    let w = im.w, h = im.h
    var errSum: Float = 0, errN = 0
    let pr = exemplarPatchRadius
    let omegaR = d.rHole + 0.5
    func dist(_ x: Int, _ y: Int) -> Float { let dx = Float(x) - d.cx, dy = Float(y) - d.cy; return (dx * dx + dy * dy).squareRoot() }
    var unknown = Set<Int>()
    let R0 = Int(omegaR.rounded(.up)) + 1
    let icx = Int(d.cx.rounded()), icy = Int(d.cy.rounded())
    for y in (icy - R0)...(icy + R0) { for x in (icx - R0)...(icx + R0) where x >= 0 && y >= 0 && x < w && y < h && dist(x, y) <= omegaR {
        unknown.insert(y * w + x)
    } }
    if unknown.isEmpty { return nil }
    func inOwn(_ j: Int) -> Bool { dist(j % w, j / w) <= d.rOuter }
    func isKnown(_ j: Int) -> Bool { !unknown.contains(j) && (!pending[j] || inOwn(j)) }
    var conf = [Int: Float]()
    func clear(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Bool {
        guard x0 >= 0, y0 >= 0, x1 < w, y1 < h else { return false }
        let a = holeInt[(y1 + 1) * (w + 1) + x1 + 1] - holeInt[y0 * (w + 1) + x1 + 1] - holeInt[(y1 + 1) * (w + 1) + x0] + holeInt[y0 * (w + 1) + x0]
        return a == 0
    }
    // Candidate patch centres: direct and mirrored.
    var cands: [(Int, Int, Bool)] = []
    let mcx = Int((2 * mirrorAxis - d.cx).rounded())
    for qy in (icy - exemplarSearchRadius)...(icy + exemplarSearchRadius) {
        for qx in (icx - exemplarSearchRadius)...(icx + exemplarSearchRadius) where clear(qx - pr, qy - pr, qx + pr, qy + pr) {
            cands.append((qx, qy, false))
        }
        for qx in (mcx - exemplarSearchRadius)...(mcx + exemplarSearchRadius) where clear(qx - pr, qy - pr, qx + pr, qy + pr) {
            cands.append((qx, qy, true))
        }
    }
    if cands.isEmpty { return nil }
    func gray(_ j: Int) -> Float { (im.p[j * 4] + im.p[j * 4 + 1] + im.p[j * 4 + 2]) / 3 + 0.5 * im.p[j * 4 + 3] }
    var steps = 0
    var mirroredUses = 0, directUses = 0
    while !unknown.isEmpty && steps < 400 {
        steps += 1
        // Fill front and priorities.
        var bestP: Float = -1, bestJ = -1
        for j in unknown.sorted() {
            let x = j % w, y = j / w
            var nb = 0
            for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && ny >= 0 && nx < w && ny < h && isKnown(ny * w + nx) { nb += 1 }
            if nb == 0 { continue }
            var cs: Float = 0
            var gx: Float = 0, gy: Float = 0, gm: Float = -1
            for oy in -pr...pr { for ox in -pr...pr {
                let px = x + ox, py = y + oy
                guard px > 0, py > 0, px < w - 1, py < h - 1 else { continue }
                let q = py * w + px
                if isKnown(q) {
                    cs += conf[q] ?? 1
                    if isKnown(q - 1) && isKnown(q + 1) && isKnown(q - w) && isKnown(q + w) {
                        let ggx = (gray(q + 1) - gray(q - 1)) / 2, ggy = (gray(q + w) - gray(q - w)) / 2
                        let m = ggx * ggx + ggy * ggy
                        if m > gm { gm = m; gx = ggx; gy = ggy }
                    }
                }
            }}
            let conf0 = cs / Float((2 * pr + 1) * (2 * pr + 1))
            // Front normal from the known/unknown mask around p.
            var nx: Float = 0, ny: Float = 0
            for oy in -1...1 { for ox in -1...1 {
                let px = x + ox, py = y + oy
                guard px >= 0, py >= 0, px < w, py < h else { continue }
                let m: Float = isKnown(py * w + px) ? 1 : 0
                nx += m * Float(ox); ny += m * Float(oy)
            }}
            let nl = (nx * nx + ny * ny).squareRoot()
            if nl > 0 { nx /= nl; ny /= nl }
            let data = gm >= 0 ? abs(-gy * nx + gx * ny) / 255 + 0.001 : 0.001
            let pr0 = conf0 * data
            if pr0 > bestP { bestP = pr0; bestJ = j }
        }
        if bestJ < 0 { return nil }
        let px = bestJ % w, py = bestJ / w
        // Known part of the target patch.
        var known: [(Int, Int, [Float])] = []
        var cs: Float = 0
        for oy in -pr...pr { for ox in -pr...pr {
            let x = px + ox, y = py + oy
            guard x >= 0, y >= 0, x < w, y < h else { continue }
            let j = y * w + x
            if isKnown(j) { known.append((ox, oy, [im.p[j * 4], im.p[j * 4 + 1], im.p[j * 4 + 2], im.p[j * 4 + 3]])); cs += conf[j] ?? 1 }
        }}
        let patchConf = cs / Float((2 * pr + 1) * (2 * pr + 1))
        // Texture of the known part of the target patch, compared with the whole candidate patch.
        var tgtTex: Float = 0
        for (ox, oy, _) in known { tgtTex += gmag[(py + oy) * w + px + ox] }
        tgtTex /= Float(max(1, known.count))
        let patchArea = Float((2 * pr + 1) * (2 * pr + 1))
        let texWeight = exemplarTextureWeight * Float(known.count) * 4
        var bestSSD = Float.greatestFiniteMagnitude
        var bestC: (Int, Int, Bool)? = nil
        var bestRaw: Float = 0
        for c in cands {
            var sum: Float = 0
            var ok = true
            for (ox, oy, v) in known {
                let sx = c.2 ? c.0 - ox : c.0 + ox, sy = c.1 + oy
                let j = sy * w + sx
                let e0 = v[0] - im.p[j * 4], e1 = v[1] - im.p[j * 4 + 1], e2 = v[2] - im.p[j * 4 + 2], e3 = v[3] - im.p[j * 4 + 3]
                sum += e0 * e0 + e1 * e1 + e2 * e2 + e3 * e3
                if sum > bestSSD { ok = false; break }
            }
            if ok {
                let x0 = c.0 - pr, y0 = c.1 - pr, x1 = c.0 + pr + 1, y1 = c.1 + pr + 1
                let candTex = Float(gInt[y1 * (w + 1) + x1] - gInt[y0 * (w + 1) + x1] - gInt[y1 * (w + 1) + x0] + gInt[y0 * (w + 1) + x0]) / patchArea
                let ddx = Float(c.0 - px), ddy = Float(c.1 - py)
                let total = sum + texWeight * (candTex - tgtTex) * (candTex - tgtTex) + 0.0005 * Float(known.count) * (ddx * ddx + ddy * ddy).squareRoot()
                if total < bestSSD { bestSSD = total; bestC = c; bestRaw = sum }
            }
        }
        guard let c = bestC else { return nil }
        errSum += bestRaw / Float(known.count * 4); errN += 1
        // Brightness correction from the overlap (opaque pixels only), then copy into the unknown pixels.
        var diffs: [Float] = [0, 0, 0]; var nDC: Float = 0
        for (ox, oy, v) in known where v[3] >= 254.5 {
            let sx = c.2 ? c.0 - ox : c.0 + ox, sy = c.1 + oy
            let j = sy * w + sx
            if im.p[j * 4 + 3] >= 254.5 { for k in 0..<3 { diffs[k] += v[k] - im.p[j * 4 + k] }; nDC += 1 }
        }
        let off = nDC > 8 ? diffs.map { max(-exemplarDCClamp, min(exemplarDCClamp, $0 / nDC)) } : [0, 0, 0]
        for oy in -pr...pr { for ox in -pr...pr {
            let x = px + ox, y = py + oy
            guard x >= 0, y >= 0, x < w, y < h else { continue }
            let j = y * w + x
            guard unknown.contains(j) else { continue }
            let sx = c.2 ? c.0 - ox : c.0 + ox, sy = c.1 + oy
            let sj = sy * w + sx
            let aj = im.p[sj * 4 + 3] / 255
            for k in 0..<3 { im.p[j * 4 + k] = max(0, min(255, im.p[sj * 4 + k] + off[k] * aj)) }
            im.p[j * 4 + 3] = im.p[sj * 4 + 3]
            unknown.remove(j)
            conf[j] = patchConf
        }}
        if c.2 { mirroredUses += 1 } else { directUses += 1 }
    }
    let meanSq = errN > 0 ? errSum / Float(errN) : 0
    return unknown.isEmpty ? ("\(steps) patches (\(directUses) direct, \(mirroredUses) mirrored), patch error \(Int(meanSq))", meanSq) : nil
}

/// Deterministic pseudo-random value in [0,1) from integer coordinates.
func hash01(_ x: Int, _ y: Int, _ k: Int) -> Float {
    var h = UInt32(truncatingIfNeeded: x &* 73856093) ^ UInt32(truncatingIfNeeded: y &* 19349663) ^ UInt32(truncatingIfNeeded: k &* 83492791)
    h ^= h >> 13; h = h &* 0x5bd1e995; h ^= h >> 15
    return Float(h & 0xFFFFFF) / Float(0x1000000)
}

/// Adds fine grain to a smooth (diffused) fill so it does not look like a smudge: pixel noise whose strength is
/// measured on the calm opaque pixels of the ring around the hole.
func addGrain(_ im: inout Img, _ d: Disk, holeOffsets: [(Int, Int, Float)], ringIdx: [Int]) {
    let w = im.w
    var res: [Float] = []
    for i in ringIdx where im.p[i * 4 + 3] >= 254.5 {
        let x = i % w, y = i / w
        guard x > 0, y > 0, x < w - 1, y < im.h - 1 else { continue }
        var r: Float = 0
        for c in 0..<3 { r += im.p[i * 4 + c] - (im.p[(i - 1) * 4 + c] + im.p[(i + 1) * 4 + c] + im.p[(i - w) * 4 + c] + im.p[(i + w) * 4 + c]) / 4 }
        res.append(r / 3)
    }
    guard res.count > 40 else { return }
    // Robust spread (median absolute deviation) so edges in the ring do not inflate it.
    let sorted = res.sorted()
    let med = sorted[sorted.count / 2]
    let mad = res.map { abs($0 - med) }.sorted()[res.count / 2]
    let sigma = min(6, mad * 1.4826 / 1.118)
    let icx = Int(d.cx.rounded()), icy = Int(d.cy.rounded())
    for (dx, dy, wg) in holeOffsets {
        let x = icx + dx, y = icy + dy
        guard x >= 0, y >= 0, x < w, y < im.h else { continue }
        let i = y * w + x
        guard im.p[i * 4 + 3] >= 254.5 else { continue }
        // Sum of four uniforms ~ gaussian (variance 1/3).
        var n: Float = -2
        for k in 0..<4 { n += hash01(x, y, k) }
        let v = n * 1.7320508 * sigma * wg
        for c in 0..<3 { im.p[i * 4 + c] = max(0, min(255, im.p[i * 4 + c] + v)) }
    }
}

/// Row-wise or column-wise linear fill for holes on straight horizontal/vertical structure (the G-key strip,
/// the touchpad's lower frame): each row (column) is interpolated between the known pixels on its two ends.
/// Chosen only when the ends agree much better along that direction than across it; otherwise nil.
func directionalFill(_ im: inout Img, _ d: Disk, holeOffsets: [(Int, Int, Float)], pending: [Bool]) -> String? {
    let w = im.w, h = im.h
    let icx = Int(d.cx.rounded()), icy = Int(d.cy.rounded())
    var members = Set<Int>()
    for (dx, dy, _) in holeOffsets { let x = icx + dx, y = icy + dy; if x >= 0, y >= 0, x < w, y < h { members.insert(y * w + x) } }
    func known(_ x: Int, _ y: Int) -> Int? {
        guard x >= 0, y >= 0, x < w, y < h else { return nil }
        let j = y * w + x
        return (members.contains(j) || pending[j]) ? nil : j
    }
    // Extent of the hole along each row / column, and the known pixels just beyond it.
    struct Line { var a: Int; var b: Int }          // first, last unknown coordinate
    var rows: [Int: Line] = [:], cols: [Int: Line] = [:]
    for i in members {
        let x = i % w, y = i / w
        if var r = rows[y] { r.a = min(r.a, x); r.b = max(r.b, x); rows[y] = r } else { rows[y] = Line(a: x, b: x) }
        if var c = cols[x] { c.a = min(c.a, y); c.b = max(c.b, y); cols[x] = c } else { cols[x] = Line(a: y, b: y) }
    }
    var rowDiff: Float = 0, rowN = 0, colDiff: Float = 0, colN = 0
    var rowEnds: [Int: (Int, Int)] = [:], colEnds: [Int: (Int, Int)] = [:]
    for (y, l) in rows { if let j0 = known(l.a - 1, y), let j1 = known(l.b + 1, y) {
        rowEnds[y] = (j0, j1)
        for c in 0..<4 { rowDiff += abs(im.p[j0 * 4 + c] - im.p[j1 * 4 + c]) }; rowN += 1 } }
    for (x, l) in cols { if let j0 = known(x, l.a - 1), let j1 = known(x, l.b + 1) {
        colEnds[x] = (j0, j1)
        for c in 0..<4 { colDiff += abs(im.p[j0 * 4 + c] - im.p[j1 * 4 + c]) }; colN += 1 } }
    guard rowN > rows.count * 8 / 10, colN > cols.count * 8 / 10 else { return nil }
    let rowScore = rowDiff / Float(rowN), colScore = colDiff / Float(colN)
    let horizontal = rowScore < colScore
    let ratio = horizontal ? rowScore / max(colScore, 0.001) : colScore / max(rowScore, 0.001)
    let bestAlong = horizontal ? rowScore : colScore
    guard ratio < directionalRatio || (bestAlong <= directionalCalm && ratio < directionalCalmRatio) else { return nil }
    var wmap = [Int: Float]()
    for (dx, dy, wg) in holeOffsets { let x = icx + dx, y = icy + dy; if x >= 0, y >= 0, x < w, y < h { wmap[y * w + x] = wg } }
    let src = im
    for i in members.sorted() {
        let x = i % w, y = i / w
        let wg = wmap[i] ?? 0
        let t: Float, j0: Int, j1: Int
        if horizontal, let e = rowEnds[y], let l = rows[y] { j0 = e.0; j1 = e.1; t = Float(x - (l.a - 1)) / Float(l.b + 1 - (l.a - 1)) }
        else if !horizontal, let e = colEnds[x], let l = cols[x] { j0 = e.0; j1 = e.1; t = Float(y - (l.a - 1)) / Float(l.b + 1 - (l.a - 1)) }
        else { continue }
        for c in 0..<4 {
            let v = src.p[j0 * 4 + c] * (1 - t) + src.p[j1 * 4 + c] * t
            im.p[i * 4 + c] = v * wg + src.p[i * 4 + c] * (1 - wg)
        }
    }
    return horizontal ? "row-wise (ends agree \(String(format: "%.2f", ratio)) vs across)" : "column-wise (ends agree \(String(format: "%.2f", ratio)) vs across)"
}

/// Laplace (smooth) fill of the hole+feather area in all four premultiplied channels, then the alpha edge is
/// re-sharpened so a silhouette crossing the hole stays crisp. Blended with the original by the hole weights.
func diffuse(_ im: inout Img, _ d: Disk, holeOffsets: [(Int, Int, Float)], pending: [Bool]) {
    let w = im.w, h = im.h
    let icx = Int(d.cx.rounded()), icy = Int(d.cy.rounded())
    var unknown = Set<Int>()
    for (dx, dy, _) in holeOffsets {
        let x = icx + dx, y = icy + dy
        if x >= 0, y >= 0, x < w, y < h { unknown.insert(y * w + x) }
    }
    let idx = unknown.sorted()
    var work = im
    var mean: [Float] = [0, 0, 0, 0]; var cnt: Float = 0
    for i in idx {
        let x = i % w, y = i / w
        for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && ny >= 0 && nx < w && ny < h {
            let j = ny * w + nx
            if !unknown.contains(j) && !pending[j] { for c in 0..<4 { mean[c] += im.p[j * 4 + c] }; cnt += 1 }
        }
    }
    if cnt > 0 { mean = mean.map { $0 / cnt } }
    for i in idx { for c in 0..<4 { work.p[i * 4 + c] = mean[c] } }
    for _ in 0..<diffusionIterations {
        for i in idx {
            let x = i % w, y = i / w
            var s: [Float] = [0, 0, 0, 0]; var n: Float = 0
            for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && ny >= 0 && nx < w && ny < h {
                let j = ny * w + nx
                if pending[j] && !unknown.contains(j) { continue }
                for c in 0..<4 { s[c] += work.p[j * 4 + c] }
                n += 1
            }
            if n > 0 { for c in 0..<4 { work.p[i * 4 + c] = s[c] / n } }
        }
    }
    // Re-sharpen the alpha edge; keep premultiplied colour consistent with the new alpha.
    for i in idx {
        let a = work.p[i * 4 + 3]
        if a > 2 && a < 253 {
            let sharp = smoothstep((a / 255 - 0.5) * diffuseAlphaSharpness + 0.5) * 255
            let colourScale = sharp / a
            for c in 0..<3 { work.p[i * 4 + c] = min(255, work.p[i * 4 + c] * colourScale) }
            work.p[i * 4 + 3] = sharp
        }
    }
    var wmap = [Int: Float]()
    for (dx, dy, wg) in holeOffsets { let x = icx + dx, y = icy + dy; if x >= 0, y >= 0, x < w, y < h { wmap[y * w + x] = wg } }
    for i in idx {
        let wg = wmap[i] ?? 0
        for c in 0..<4 { im.p[i * 4 + c] = work.p[i * 4 + c] * wg + im.p[i * 4 + c] * (1 - wg) }
    }
}

/// Softens the outline by about one pixel: edge alpha is only ever lowered (never raised), so no new pixels with
/// invented colour appear outside the shell and no dark fringe is introduced.
func softenEdge(_ im: inout Img) {
    let w = im.w, h = im.h
    var a = [Float](repeating: 0, count: w * h)
    for i in 0..<(w * h) { a[i] = im.p[i * 4 + 3] }
    var tmp = a, out = a
    for y in 0..<h { for x in 1..<(w - 1) { tmp[y * w + x] = 0.25 * a[y * w + x - 1] + 0.5 * a[y * w + x] + 0.25 * a[y * w + x + 1] } }
    for y in 1..<(h - 1) { for x in 0..<w { out[y * w + x] = 0.25 * tmp[(y - 1) * w + x] + 0.5 * tmp[y * w + x] + 0.25 * tmp[(y + 1) * w + x] } }
    for i in 0..<(w * h) where a[i] > 0 { im.p[i * 4 + 3] = min(a[i], out[i]) }
}

// MARK: - Framing

struct Box { var x0: Int, x1: Int, y0: Int, y1: Int
    var w: Int { x1 - x0 + 1 }; var h: Int { y1 - y0 + 1 } }

func opaqueBox(_ im: Img, threshold: Float = 128) -> Box? {
    var b = Box(x0: im.w, x1: -1, y0: im.h, y1: -1)
    for y in 0..<im.h { for x in 0..<im.w where im.p[(y * im.w + x) * 4 + 3] > threshold {
        b.x0 = min(b.x0, x); b.x1 = max(b.x1, x); b.y0 = min(b.y0, y); b.y1 = max(b.y1, y)
    } }
    return b.x1 < 0 ? nil : b
}

/// Draws the part of `src` inside `region`, scaled, with its centre at (centreX, centreY) of a transparent canvas.
func place(_ src: Img, region: Box, scale: CGFloat, centreX: CGFloat, centreY: CGFloat, canvasW: Int, canvasH: Int,
           mirrored: Bool = false) -> Img {
    let cropped = crop(src, x: region.x0, y: region.y0, w: region.w, h: region.h)
    let cg = makeCGImage(cropped)
    var bytes = [UInt8](repeating: 0, count: canvasW * canvasH * 4)
    let ctx = CGContext(data: &bytes, width: canvasW, height: canvasH, bitsPerComponent: 8, bytesPerRow: canvasW * 4, space: srgb,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    let dw = CGFloat(region.w) * scale, dh = CGFloat(region.h) * scale
    let rect = CGRect(x: centreX - dw / 2, y: CGFloat(canvasH) - (centreY + dh / 2), width: dw, height: dh)   // origin bottom left
    if mirrored {
        ctx.translateBy(x: CGFloat(canvasW), y: 0)
        ctx.scaleBy(x: -1, y: 1)
    }
    ctx.draw(cg, in: rect)
    var o = Img(w: canvasW, h: canvasH)
    for i in 0..<(canvasW * canvasH) {
        let a = Float(bytes[i * 4 + 3])
        if a > 0 { for c in 0..<3 { o.p[i * 4 + c] = min(255, Float(bytes[i * 4 + c]) * 255 / a) } }
        o.p[i * 4 + 3] = a
    }
    return o
}

func describe(_ b: Box, _ cw: Int, _ ch: Int) -> String {
    let fw = Double(b.w) / Double(cw), fh = Double(b.h) / Double(ch)
    let cx = (Double(b.x0) + Double(b.w) / 2) / Double(cw), cy = (Double(b.y0) + Double(b.h) / 2) / Double(ch)
    return String(format: "x %d-%d  y %d-%d  size %dx%d px = %.3f x %.3f of canvas, centre (%.3f, %.3f)",
                  b.x0, b.x1, b.y0, b.y1, b.w, b.h, fw, fh, cx, cy)
}

// MARK: - Side view

/// The SideButton image: controller (alpha) plus a grey circle outline that the grip runs into.
func buildSide(_ src: Img, debugDir: String?) -> Img {
    let w = src.w, h = src.h
    var solid = [Bool](repeating: false, count: w * h)
    for i in 0..<(w * h) { solid[i] = src.p[i * 4 + 3] >= 128 }
    guard let ob = opaqueBox(src) else { fail("side image has no opaque pixels") }
    let cx = Float(ob.x0 + ob.x1) / 2, cy = Float(ob.y0 + ob.y1) / 2
    let rOuter = Float(min(ob.w, ob.h)) / 2
    // Outline thickness: median length of the opaque run walking inwards from the rim, over 36 directions.
    var runs: [Int] = []
    for k in 0..<36 {
        let ang = Float(k) * Float.pi / 18 + 0.05
        var t = 0
        var rr = rOuter - 0.5
        while rr > rOuter - 60 {
            let px = Int((cx + cos(ang) * rr).rounded()), py = Int((cy + sin(ang) * rr).rounded())
            guard px >= 0, py >= 0, px < w, py < h, solid[py * w + px] else { break }
            t += 1; rr -= 1
        }
        runs.append(t)
    }
    runs.sort()
    let ringThick = Float(runs[runs.count / 2])
    let rCut = rOuter - ringThick - sideInsetFromRingInner
    print(String(format: "side: circle centre (%.1f, %.1f), outer radius %.1f, outline %.0f px, cut radius %.1f", cx, cy, rOuter, ringThick, rCut))
    // Keep only what is inside the cut circle; fade the grip out where the circle clipped it.
    var o = src
    for y in 0..<h { for x in 0..<w {
        let dx = Float(x) - cx, dy = Float(y) - cy
        let d = (dx * dx + dy * dy).squareRoot()
        let i = y * w + x
        if d > rCut { o.p[i * 4 + 3] = 0; continue }
        o.p[i * 4 + 3] *= smoothstep((rCut - d) / sideFadeWidth)
    } }
    // Drop leftovers: keep the biggest component.
    var sol2 = [Bool](repeating: false, count: w * h)
    for i in 0..<(w * h) { sol2[i] = o.p[i * 4 + 3] >= 8 }
    let (labels, comps) = components(sol2, w, h)
    guard let big = comps.max(by: { $0.area < $1.area }) else { fail("no controller in side image") }
    for i in 0..<(w * h) where Int(labels[i]) != big.id { o.p[i * 4 + 3] = 0 }
    if let dir = debugDir {
        savePNG(over(o, (255, 255, 255)), dir + "/side-cutout-on-white.png")
        savePNG(over(o, (90, 130, 190)), dir + "/side-cutout-on-blue.png")
    }
    return o
}

// MARK: - Main

var positional: [String] = []
var debugDir: String? = nil
var envisionDir: String? = nil
do {
    var it = CommandLine.arguments.dropFirst().makeIterator()
    while let a = it.next() {
        if a == "--debug" { debugDir = it.next() } else if a == "--envision" { envisionDir = it.next() } else { positional.append(a) }
    }
}
guard positional.count == 2 else {
    fail("usage: clean-omega-pictures <input-folder> <output-folder> [--debug <dir>] [--envision <dir>]")
}
let inDir = positional[0], outDir = positional[1]
let envDir = envisionDir ?? ((outDir as NSString).appendingPathComponent("../../../Sources/GDHub/Resources") as NSString).standardizingPath
if let d = debugDir { try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true) }

// Envision framing (reference).
let envNames = ["front", "back", "side-left", "side-right"]
var envImgs: [String: Img] = [:]
var envBoxes: [String: Box] = [:]
for n in envNames {
    let im = loadImage(envDir + "/envision-pro-\(n).png")
    envImgs[n] = im
    envBoxes[n] = opaqueBox(im)!
    print("Envision \(n): \(describe(envBoxes[n]!, im.w, im.h))")
}

// 1. Front and back.
let callouts = loadImage(inDir + "/PRD25-OMEGA-QSG-FeatureCallouts-1080x1080_1.png")
let W = callouts.w, H = callouts.h
var solid0 = [Bool](repeating: false, count: W * H)
for i in 0..<(W * H) { solid0[i] = callouts.p[i * 4 + 3] >= 128 }
let (labels0, comps0) = components(solid0, W, H)
let bigTwo = Array(comps0.sorted { $0.area > $1.area }.prefix(2)).sorted { $0.sumY / $0.area < $1.sumY / $1.area }
guard bigTwo.count == 2 else { fail("expected two controllers, found \(comps0.count) components") }
let frontC = bigTwo[0], backC = bigTwo[1]
print("front: bbox x \(frontC.minX)-\(frontC.maxX) y \(frontC.minY)-\(frontC.maxY) area \(frontC.area)")
print("back:  bbox x \(backC.minX)-\(backC.maxX) y \(backC.minY)-\(backC.maxY) area \(backC.area)")

// Callouts: all detected, and those that sit in (touch) one of the two controllers.
let allDisks = detectDisks(callouts)
let disks = allDisks.filter { d in
    let i = Int(d.cy.rounded()) * W + Int(d.cx.rounded())
    let l = Int(labels0[i])
    return l >= 0 && (l == frontC.id || l == backC.id)
}
print("callout-like disks: \(allDisks.count), on a controller: \(disks.count)")
if let dir = debugDir {
    var marked = over(callouts, (90, 130, 190))
    for d in allDisks {
        let onCtl = disks.contains { $0.cx == d.cx && $0.cy == d.cy }
        for y in Int(d.cy - d.rHole - 2)...Int(d.cy + d.rHole + 2) { for x in Int(d.cx - d.rHole - 2)...Int(d.cx + d.rHole + 2) {
            let dx = Float(x) - d.cx, dy = Float(y) - d.cy
            if abs((dx * dx + dy * dy).squareRoot() - d.rHole) < 0.8 {
                let i = y * W + x
                marked.p[i * 4] = onCtl ? 255 : 255; marked.p[i * 4 + 1] = onCtl ? 40 : 220; marked.p[i * 4 + 2] = onCtl ? 40 : 0
            }
        } }
    }
    savePNG(marked, dir + "/callouts-detected.png")
}

var pm = premultiplied(callouts)

// Mirror axes (vertical middle of each controller), measured away from the callouts.
var ignoreMask = [Bool](repeating: false, count: W * H)
for d in disks {
    for y in Int(d.cy - d.rOuter - 1)...Int(d.cy + d.rOuter + 1) { for x in Int(d.cx - d.rOuter - 1)...Int(d.cx + d.rOuter + 1) {
        let dx = Float(x) - d.cx, dy = Float(y) - d.cy
        if (dx * dx + dy * dy).squareRoot() <= d.rOuter + 1, x >= 0, y >= 0, x < W, y < H { ignoreMask[y * W + x] = true }
    } }
}
let frontAxis = findMirrorAxis(callouts, solid: solid0, x0: frontC.minX, x1: frontC.maxX + 1, y0: frontC.minY, y1: frontC.maxY + 1, ignore: ignoreMask)
let backAxis = findMirrorAxis(callouts, solid: solid0, x0: backC.minX, x1: backC.maxX + 1, y0: backC.minY, y1: backC.maxY + 1, ignore: ignoreMask)
print(String(format: "mirror axes: front x=%.1f (box centre %.1f), back x=%.1f (box centre %.1f)",
             frontAxis, Float(frontC.minX + frontC.maxX) / 2, backAxis, Float(backC.minX + backC.maxX) / 2))

let frontDisks = disks.filter { Int(labels0[Int($0.cy.rounded()) * W + Int($0.cx.rounded())]) == frontC.id }
let backDisks = disks.filter { Int(labels0[Int($0.cy.rounded()) * W + Int($0.cx.rounded())]) == backC.id }
var reports: [FillReport] = []
reports += fillDisks(&pm, disks: frontDisks, mirrorAxis: frontAxis, debugDir: debugDir, tag: "front")
reports += fillDisks(&pm, disks: backDisks, mirrorAxis: backAxis, debugDir: debugDir, tag: "back")
for r in reports {
    print(String(format: "  callout at (%4.0f, %4.0f): %@ score %6.1f  %@", r.disk.cx, r.disk.cy, r.method, r.score, r.detail))
}
// Premultiplied colour can never exceed alpha; and nearly transparent pixels (SCUF's soft shadow) are black.
for i in 0..<(W * H) {
    let a = pm.p[i * 4 + 3]
    for c in 0..<3 { pm.p[i * 4 + c] = min(pm.p[i * 4 + c], a) }
}
var repaired = unpremultiplied(pm)
for i in 0..<(W * H) {
    let a = repaired.p[i * 4 + 3]
    if a < 24 { let f = a / 24; for c in 0..<3 { repaired.p[i * 4 + c] *= f } }
}
if let dir = debugDir { savePNG(over(repaired, (90, 130, 190)), dir + "/callouts-removed-on-blue.png"); savePNG(repaired, dir + "/callouts-removed.png") }

// SCUF's contact shadow is pure black with partial alpha (and ends in a hard-edged ellipse under each foot). Unless
// it is wanted, remove it: black, not fully opaque pixels are shadow; the shell's own edge pixels are never pure black.
if !keepShadow {
    for i in 0..<(W * H) {
        let a = repaired.p[i * 4 + 3]
        if a < 252 && max(repaired.p[i * 4], repaired.p[i * 4 + 1], repaired.p[i * 4 + 2]) <= shadowBlack {
            repaired.p[i * 4 + 3] = 0; for c in 0..<3 { repaired.p[i * 4 + c] = 0 }
        }
    }
}
// Keep the two controllers (with their own soft shadow), drop every other object. Every translucent pixel is
// handed to the nearest solid component (multi-source flood, limited reach) and kept only if that is a controller.
var solid1 = [Bool](repeating: false, count: W * H)
for i in 0..<(W * H) { solid1[i] = repaired.p[i * 4 + 3] >= 128 }
let (labels1, comps1) = components(solid1, W, H)
let two1 = Array(comps1.sorted { $0.area > $1.area }.prefix(2)).sorted { $0.sumY / $0.area < $1.sumY / $1.area }
var owner = [Int32](repeating: -1, count: W * H)
do {
    let reach = keepShadow ? shadowReach : shadowReachWhenDropped
    var frontier: [Int] = []
    for i in 0..<(W * H) where solid1[i] { owner[i] = labels1[i]; frontier.append(i) }
    var step = 0
    while !frontier.isEmpty && step < reach {
        var next: [Int] = []
        for i in frontier {
            let x = i % W, y = i / W
            for j in [x > 0 ? i - 1 : -1, x < W - 1 ? i + 1 : -1, y > 0 ? i - W : -1, y < H - 1 ? i + W : -1] where j >= 0 {
                if owner[j] < 0 && repaired.p[j * 4 + 3] >= shadowMinAlpha { owner[j] = owner[i]; next.append(j) }
            }
        }
        frontier = next
        step += 1
    }
}
let keepLabels = Set(two1.map { Int32($0.id) })
for i in 0..<(W * H) where !(owner[i] >= 0 && keepLabels.contains(owner[i])) {
    repaired.p[i * 4 + 3] = 0; for c in 0..<3 { repaired.p[i * 4 + c] = 0 }
}
if let dir = debugDir {
    savePNG(over(repaired, (255, 255, 255)), dir + "/front-back-on-white.png")
    savePNG(over(repaired, (90, 130, 190)), dir + "/front-back-on-blue.png")
}

softenEdge(&repaired)
var omega: [String: Img] = [:]
func frame(_ name: String, from full: Img, comp: Comp, canvas: (w: Int, h: Int)) -> Img {
    // Only this controller (and its own shadow): the crop margin must not show the other controller's edge.
    var m = full
    for i in 0..<(W * H) where Int(owner[i]) != comp.id { m.p[i * 4 + 3] = 0; for c in 0..<3 { m.p[i * 4 + c] = 0 } }
    let region = Box(x0: max(0, comp.minX - 40), x1: min(m.w - 1, comp.maxX + 40), y0: max(0, comp.minY - 40), y1: min(m.h - 1, comp.maxY + 40))
    let ob = Box(x0: comp.minX - region.x0, x1: comp.maxX - region.x0, y0: comp.minY - region.y0, y1: comp.maxY - region.y0)
    let tgt = envBoxes[name]!
    let scale = min(CGFloat(tgt.w) / CGFloat(ob.w), CGFloat(tgt.h) / CGFloat(ob.h))
    let tcx = CGFloat(tgt.x0) + CGFloat(tgt.w) / 2, tcy = CGFloat(tgt.y0) + CGFloat(tgt.h) / 2
    let ocx = CGFloat(ob.x0) + CGFloat(ob.w) / 2, ocy = CGFloat(ob.y0) + CGFloat(ob.h) / 2
    let centreX = tcx + (CGFloat(region.w) / 2 - ocx) * scale
    let centreY = tcy + (CGFloat(region.h) / 2 - ocy) * scale
    print(String(format: "%@: source box %dx%d, scale %.4f", name, ob.w, ob.h, Double(scale)))
    return place(m, region: region, scale: scale, centreX: centreX, centreY: centreY, canvasW: canvas.w, canvasH: canvas.h)
}
omega["front"] = frame("front", from: repaired, comp: two1[0], canvas: canvasFB)
omega["back"] = frame("back", from: repaired, comp: two1[1], canvas: canvasFB)

// 2. Side.
let sideSrc = loadImage(inDir + "/PRD26-OMEGA-QSG-SideButton-1080x1080.png")
var sideCut = buildSide(sideSrc, debugDir: debugDir)
softenEdge(&sideCut)
do {
    guard let ob = opaqueBox(sideCut) else { fail("empty side cut-out") }
    print("side source box: \(ob.w)x\(ob.h)")
    let tgt = envBoxes["side-right"]!
    let maxW = CGFloat(canvasSide.w) - 2 * sideMarginX
    let scale = min(maxW / CGFloat(ob.w), CGFloat(tgt.h) / CGFloat(ob.h))
    let tcx = CGFloat(canvasSide.w) / 2, tcy = CGFloat(tgt.y0) + CGFloat(tgt.h) / 2
    let region = Box(x0: max(0, ob.x0 - 6), x1: min(sideCut.w - 1, ob.x1 + 6), y0: max(0, ob.y0 - 6), y1: min(sideCut.h - 1, ob.y1 + 6))
    // Centre of the opaque box inside the region.
    let ocx = CGFloat(ob.x0 - region.x0) + CGFloat(ob.w) / 2, ocy = CGFloat(ob.y0 - region.y0) + CGFloat(ob.h) / 2
    let centreX = tcx + (CGFloat(region.w) / 2 - ocx) * scale
    let centreY = tcy + (CGFloat(region.h) / 2 - ocy) * scale
    omega["side-right"] = place(sideCut, region: region, scale: scale, centreX: centreX, centreY: centreY,
                                canvasW: canvasSide.w, canvasH: canvasSide.h)
    // Left side: the same picture mirrored horizontally about the canvas middle.
    let right = omega["side-right"]!
    var left = Img(w: right.w, h: right.h)
    for y in 0..<right.h { for x in 0..<right.w { for c in 0..<4 { left.p[(y * right.w + x) * 4 + c] = right.p[(y * right.w + (right.w - 1 - x)) * 4 + c] } } }
    omega["side-left"] = left
    print(String(format: "side: scale %.4f", Double(scale)))
}

// 3. Outputs.
for n in envNames {
    guard let im = omega[n] else { fail("missing \(n)") }
    if let dir = debugDir {
        savePNG(upscaleNearest(over(im, (128, 128, 128)), 2), dir + "/final-\(n)-on-grey-2x.png")
        savePNG(upscaleNearest(over(im, (255, 255, 255)), 2), dir + "/final-\(n)-on-white-2x.png")
    }
    savePNG(im, outDir + "/omega-\(n).png")
    print("Omega \(n): \(describe(opaqueBox(im)!, im.w, im.h))")
}

// Contact sheet: Envision row above Omega row, on mid grey, same scale.
let gap = 24
let rowW = canvasFB.w * 2 + canvasSide.w * 2 + gap * 5
var sheet = Img(w: rowW, h: canvasFB.h * 2 + gap * 3)
for i in 0..<(sheet.w * sheet.h) { sheet.p[i * 4] = 128; sheet.p[i * 4 + 1] = 128; sheet.p[i * 4 + 2] = 128; sheet.p[i * 4 + 3] = 255 }
for (row, set) in [envImgs, omega].enumerated() {
    var x = gap
    let y = gap + row * (canvasFB.h + gap)
    for n in envNames {
        let im = over(set[n]!, (128, 128, 128))
        paste(&sheet, im, x: x, y: y)
        x += im.w + gap
    }
}
savePNG(sheet, outDir + "/preview.png")
print("done")
