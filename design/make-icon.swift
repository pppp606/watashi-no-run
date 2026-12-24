// 「私のラン」アプリアイコン（1024px）を書き出す：swift design/make-icon.swift <出力先.png>
// シリーズ共通の型：白地に、太いペンで一筆書きした黒い線だけ。角丸はiOSがかける
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png"
let size = 1024
let s = CGFloat(size) / 120 // デザインは 120×120 の座標で描いている

let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
ctx.translateBy(x: 0, y: CGFloat(size)); ctx.scaleBy(x: 1, y: -1) // SVG と同じ上向きの座標
ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

// ラン：左下から前へ流れ、一度輪を描いて右へ抜ける線
// M14 88 C 34 90, 52 76, 62 58 C 72 40, 70 20, 54 22 C 36 24, 38 50, 60 60 C 74 67, 90 70, 106 60
let p = CGMutablePath()
func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
p.move(to: pt(14, 88))
p.addCurve(to: pt(62, 58), control1: pt(34, 90), control2: pt(52, 76))
p.addCurve(to: pt(54, 22), control1: pt(72, 40), control2: pt(70, 20))
p.addCurve(to: pt(60, 60), control1: pt(36, 24), control2: pt(38, 50))
p.addCurve(to: pt(106, 60), control1: pt(74, 68), control2: pt(90, 70))

ctx.addPath(p)
ctx.setStrokeColor(CGColor(srgbRed: 0x14/255, green: 0x14/255, blue: 0x14/255, alpha: 1))
ctx.setLineWidth(13 * s)
ctx.setLineCap(.round); ctx.setLineJoin(.round)
ctx.strokePath()

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
