import SwiftUI

/// Drawn in a 132 × 112 point space about each node's centre. The top,
/// front and right planes share the same axes so all details align at any scale.
enum MeshHardware {
    private typealias Paint = (GraphicsContext) -> Void

    private static func rect(_ c: GraphicsContext, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat,
                             _ h: CGFloat, _ r: CGFloat, _ rgb: Int, _ end: Int? = nil) {
        let p = Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r)
        let first = Color(dotRGB: rgb)
        if let end {
            c.fill(p, with: .linearGradient(Gradient(colors: [first, Color(dotRGB: end)]),
                                          startPoint: CGPoint(x: x, y: y), endPoint: CGPoint(x: x + w, y: y + h)))
        } else {
            c.fill(p, with: .color(first))
        }
    }

    static func laptop(_ context: GraphicsContext) {
        var base = context
        base.concatenate(CGAffineTransform(a: 0.9, b: -0.22, c: 0.65, d: 0.38, tx: -51, ty: 22))
        for z in stride(from: 3, through: 1, by: -1) {
            var edge = context
            edge.concatenate(CGAffineTransform(a: 0.9, b: -0.22, c: 0.65, d: 0.38, tx: -51, ty: 22 + CGFloat(z)))
            rect(edge, 0, 0, 90, 49, 4, 0x607492, 0x9dafc9)
        }
        rect(base, 0, 0, 90, 49, 4, 0xb5c7dd, 0xf4fbff)
        rect(base, 5, 3, 80, 25, 2, 0x4f6689, 0x8294b0)
        for row in 0..<5 {
            for col in 0..<12 {
                rect(base, 6.5 + CGFloat(col) * 6.45, 4 + CGFloat(row) * 4.8, 5.3, 3.7, 0.65, 0x122039)
            }
        }
        rect(base, 29, 30, 32, 16, 2, 0x92a7c0)
        rect(base, 29.7, 30.7, 30.6, 14.6, 1.5, 0xd1dfef)
        var lid = context
        lid.concatenate(CGAffineTransform(a: 0.9, b: -0.22, c: 0.125, d: 0.89, tx: -59, ty: -35))
        rect(lid, -1.2, -1.2, 92.4, 66.2, 5, 0xc3e0ff, 0x6683a7)
        rect(lid, 0, 0, 90, 64, 4.5, 0x16253d, 0x071223)
        rect(lid, 3, 3, 84, 57, 2.5, 0x1ca4ff, 0x3d23c9)
        lid.clip(to: Path(roundedRect: CGRect(x: 3, y: 3, width: 84, height: 57), cornerRadius: 2.5))
        for i in 0..<3 {
            let dy = CGFloat(i) * 10
            var wave = Path()
            wave.move(to: CGPoint(x: 0, y: 40 + dy))
            wave.addCurve(to: CGPoint(x: 90, y: 4 + dy), control1: CGPoint(x: 35, y: 8 + dy),
                          control2: CGPoint(x: 55, y: 60 + dy))
            wave.addLine(to: CGPoint(x: 90, y: 65))
            wave.addLine(to: CGPoint(x: 0, y: 65))
            wave.closeSubpath()
            let shades = [[0x82fff4, 0x4578fc], [0x169cfa, 0x4828c6], [0x2446da, 0x111765]][i]
            lid.fill(wave, with: .linearGradient(Gradient(colors: shades.map { Color(dotRGB: $0) }),
                                                 startPoint: CGPoint(x: 40, y: 25), endPoint: CGPoint(x: 78, y: 61)))
        }
        rect(lid, 38, 1, 14, 5, 1.8, 0x091126)
    }

    private struct Deck {
        let canvas: GraphicsContext
        let origin: CGPoint

        func box(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat, _ w: CGFloat, _ d: CGFloat, _ h: CGFloat,
                 top: Int, front: Int, side: Int, surface: Paint? = nil, fascia: Paint? = nil, ports: Paint? = nil) {
            let u = origin.x + 0.88 * x + 0.66 * y
            let v = origin.y - 0.32 * x + 0.49 * y - z - h
            var face = canvas
            face.concatenate(CGAffineTransform(a: 0.88, b: -0.32, c: 0, d: 1,
                                               tx: u + d * 0.66, ty: v + d * 0.49))
            rect(face, 0, 0, w, h, 0.4, front)
            fascia?(face)
            var edge = canvas
            edge.concatenate(CGAffineTransform(a: 0.66, b: 0.49, c: 0, d: 1,
                                               tx: u, ty: v))
            rect(edge, 0, 0, d, h, 0.4, side)
            ports?(edge)
            var plane = canvas
            plane.concatenate(CGAffineTransform(a: 0.88, b: -0.32, c: 0.66, d: 0.49, tx: u, ty: v))
            rect(plane, 0, 0, w, d, 0.8, top)
            surface?(plane)
        }
    }

    static func board(_ context: GraphicsContext) {
        let deck = Deck(canvas: context, origin: CGPoint(x: -62, y: 2))
        deck.box(0, 0, 0, 92, 64, 4, top: 0x1caa83, front: 0x087060, side: 0x095752, surface: { top in
            rect(top, 1, 1, 90, 62, 2, 0x50dba2, 0x0a8379)
            for n in 0..<8 {
                let offset = CGFloat(n) * 2.5
                rect(top, 16 + offset, 14, 1, 35, 0, 0x08796b)
                rect(top, 35, 16 + offset, 46, 1, 0, 0x89edbb)
            }
            for x: CGFloat in [5, 86] {
                for y: CGFloat in [5, 59] {
                    rect(top, x - 3, y - 3, 6, 6, 3, 0xffdc74)
                    rect(top, x - 1.6, y - 1.6, 3.2, 3.2, 1.6, 0x17596a)
                }
            }
            for i in 0..<5 {
                rect(top, 58 + CGFloat(i) * 5, 43, 3.3, 6, 0.6, 0x234151)
                rect(top, 58 + CGFloat(i) * 5, 43, 3.3, 1.5, 0.4, 0xffdf93)
            }
        })
        deck.box(25, 2, 4, 54, 7, 3, top: 0x1e3347, front: 0x0e293a, side: 0x153348, surface: { top in
            for i in 0..<18 {
                for y: CGFloat in [1, 4.4] {
                    rect(top, CGFloat(i) * 3 + 1, y, 1.7, 1.7, 0.4, 0xffdc6e)
                }
            }
        })
        deck.box(65, 16, 4, 15, 20, 3, top: 0x15283b, front: 0x0d1c2e, side: 0x213955)
        deck.box(34, 16, 4, 25, 26, 5, top: 0x203548, front: 0x101b32, side: 0x172035, surface: { top in
            rect(top, 2, 2, 21, 22, 1.4, 0xf4ffff, 0x7a9fb3)
            rect(top, 6, 9, 13, 1.5, 0.5, 0x76929d)
            rect(top, 6, 13, 9, 1, 0.4, 0x76929d)
        })
        for i in 0..<3 {
            deck.box(-2, CGFloat(i) * 19 + 5, 4, 23, 17, 15, top: 0xe1f3ff, front: 0x92aac3, side: 0x5b778e,
                     ports: { edge in
                rect(edge, 1, 1, 15, 13, 0.8, 0x12263b)
                for y: CGFloat in [4, 10] { rect(edge, 3, y, 11, 2, 0, i == 1 ? 0x259ef6 : 0x92a9bf) }
            })
        }
        for x: CGFloat in [28, 49, 66] {
            deck.box(x, 54, 4, 13, 12, 6, top: 0xd6e6ed, front: 0x9ab0bc, side: 0x586784,
                     fascia: { rect($0, 1, 1, 11, 4, 0.8, 0x10293a) })
        }
    }

    static func server(_ context: GraphicsContext, light: Color) {
        let deck = Deck(canvas: context, origin: CGPoint(x: -50, y: 21))
        for i in 0..<3 {
            let z = CGFloat(i) * 18
            if i > 0 {
                deck.box(2, 2, z - 3, 72, 46, 3, top: 0x0c202f, front: 0x102441, side: 0x071327)
            }
            deck.box(0, 0, z, 76, 50, 15, top: 0xd8ecff, front: 0x96b5db, side: 0x6284b4, surface: { top in
                rect(top, 1, 1, 74, 48, 1, 0xf3f9ff, 0xa1bfe4)
                if i == 2 {
                    for n in 0..<7 { rect(top, 25 + CGFloat(n) * 4, 17, 1.7, 16, 0.6, 0x88a9cd) }
                }
            }, fascia: { face in
                rect(face, 2, 1.5, 72, 12, 2, 0x253e62, 0x0a1a34)
                for n in 0..<15 { rect(face, 6 + CGFloat(n) * 3, 4, 1.2, 7, 0.6, 0x7893b1) }
                for x: CGFloat in [57, 65] {
                    face.fill(Path(ellipseIn: CGRect(x: x, y: 5.4, width: 4, height: 4)), with: .color(light))
                }
            }, ports: { edge in
                rect(edge, 1, 1, 48, 13, 1, 0x9fbde2, 0x4c6d97)
            })
        }
    }
}
