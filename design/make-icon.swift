// 「私のラン」アプリアイコン（1024px）を書き出す：swift design/make-icon.swift <出力先.png>
// シリーズ共通の型：白地に、太いペンで一筆書きした黒い線だけ。角丸はiOSがかける
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png"
let size = 1024
let s = CGFloat(size) / 120 // デザインは 120×120 の座標で描いている

// ICON_LAYER=1 のときは線だけを透明な地に描く（Icon Composer 形式 App/AppIcon.icon の層。白地は icon.json の fill で塗る）
let layerOnly = ProcessInfo.processInfo.environment["ICON_LAYER"] == "1"
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: (layerOnly ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue)!
ctx.translateBy(x: 0, y: CGFloat(size)); ctx.scaleBy(x: 1, y: -1) // SVG と同じ上向きの座標
if !layerOnly {
    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
}

// ラン：腰から下の走る脚。後ろ脚は後ろへ蹴って足首で折れ、前脚は着地へ向かって足首で前へ（交差なし、一筆書き）
// M14 74 C 15 68, 17 62, 20 57 C 28 62, 38 66, 46 66 C 52 56, 54 42, 60 30
//        C 68 42, 78 50, 84 60 C 88 68, 82 82, 78 92 C 84 95, 92 95, 100 92
// 線の外接（14–100 × 30–95）を中央に寄せ、幅・高さが80に収まるよう縮める
let fit: CGFloat = min(1.2, 80 / 86, 80 / 65)
let center = (x: CGFloat(57), y: CGFloat(62.5))
let p = CGMutablePath()
func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
    CGPoint(x: (60 + (x - center.x) * fit) * s, y: (60 + (y - center.y) * fit) * s)
}
p.move(to: pt(14, 74))
p.addCurve(to: pt(20, 57), control1: pt(15, 68), control2: pt(17, 62))
p.addCurve(to: pt(46, 66), control1: pt(28, 62), control2: pt(38, 66))
p.addCurve(to: pt(60, 30), control1: pt(52, 56), control2: pt(54, 42))
p.addCurve(to: pt(84, 60), control1: pt(68, 42), control2: pt(78, 50))
p.addCurve(to: pt(78, 92), control1: pt(88, 68), control2: pt(82, 82))
p.addCurve(to: pt(100, 92), control1: pt(84, 95), control2: pt(92, 95))

ctx.addPath(p)
ctx.setStrokeColor(CGColor(srgbRed: 0x14/255, green: 0x14/255, blue: 0x14/255, alpha: 1))
ctx.setLineWidth(13 * s)
ctx.setLineCap(.round); ctx.setLineJoin(.round)
ctx.strokePath()

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
