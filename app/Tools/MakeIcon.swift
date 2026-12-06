// 生成 App 图标：暖白底上一个陶土色的不规则圆和一张笑脸，和 App 里的形象一致。
// 用法：swift Tools/MakeIcon.swift DailyArch/Assets.xcassets/AppIcon.appiconset
import AppKit
import CoreGraphics

func blobPath(center: CGPoint, radius: CGFloat) -> CGPath {
    let count = 8
    let pts: [CGPoint] = (0..<count).map { i in
        let a = Double(i) / Double(count) * 2 * .pi
        let r = Double(radius) * (0.90 + 0.06 * sin(Double(i) * 2.4 + 1) + 0.04 * sin(Double(i) * 1.7))
        return CGPoint(x: center.x + CGFloat(cos(a) * r), y: center.y + CGFloat(sin(a) * r))
    }
    let path = CGMutablePath()
    path.move(to: pts[0])
    for i in 0..<count {
        let p0 = pts[(i + count - 1) % count], p1 = pts[i], p2 = pts[(i + 1) % count], p3 = pts[(i + 2) % count]
        path.addCurve(to: p2,
                      control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                      control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
    }
    path.closeSubpath()
    return path
}

func color(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

/// mac 为 true 时画成带留白的圆角方块（macOS 图标的惯例），否则铺满（iOS 会自己裁圆角）。
func render(size: Int, mac: Bool) -> Data {
    let s = CGFloat(size)
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // 坐标系翻成左上角为原点，和 App 里的画法一致
    ctx.translateBy(x: 0, y: s)
    ctx.scaleBy(x: 1, y: -1)

    let plate = mac ? CGRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8) : CGRect(x: 0, y: 0, width: s, height: s)
    if mac {
        ctx.addPath(CGPath(roundedRect: plate, cornerWidth: plate.width * 0.225, cornerHeight: plate.width * 0.225, transform: nil))
        ctx.setFillColor(color(0xFAF9F5))
        ctx.fillPath()
        ctx.addPath(CGPath(roundedRect: plate.insetBy(dx: s * 0.002, dy: s * 0.002), cornerWidth: plate.width * 0.223, cornerHeight: plate.width * 0.223, transform: nil))
        ctx.setStrokeColor(color(0xDEDBD0))
        ctx.setLineWidth(s * 0.004)
        ctx.strokePath()
    } else {
        ctx.setFillColor(color(0xFAF9F5))
        ctx.fill(plate)
    }

    let face = plate.width * 0.62
    let origin = CGPoint(x: plate.midX - face / 2, y: plate.midY - face / 2)
    ctx.addPath(blobPath(center: CGPoint(x: plate.midX, y: plate.midY), radius: face / 2))
    ctx.setFillColor(color(0xD97757))
    ctx.fillPath()

    // 五官：48×48 画板，四周留 10% 的边
    let inner = face * 0.8
    let u = inner / 48
    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: origin.x + face * 0.1 + x * u, y: origin.y + face * 0.1 + y * u) }
    ctx.setFillColor(color(0x141413))
    for (cx, cy) in [(CGFloat(18), CGFloat(20)), (30, 19)] {
        let c = pt(cx, cy)
        ctx.fillEllipse(in: CGRect(x: c.x - 1.6 * u, y: c.y - 2.8 * u, width: 3.2 * u, height: 5.6 * u))
    }
    ctx.setStrokeColor(color(0x141413))
    ctx.setLineWidth(2.6 * u)
    ctx.setLineCap(.round)
    ctx.move(to: pt(15, 28))
    ctx.addCurve(to: pt(33, 27), control1: pt(19, 34), control2: pt(28, 34))
    ctx.strokePath()

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
try render(size: 1024, mac: false).write(to: out.appendingPathComponent("ios-1024.png"))
var images = [#"{ "filename" : "ios-1024.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" }"#]
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = "mac-\(points)@\(scale)x.png"
    try render(size: points * scale, mac: true).write(to: out.appendingPathComponent(name))
    images.append(#"{ "filename" : "\#(name)", "idiom" : "mac", "scale" : "\#(scale)x", "size" : "\#(points)x\#(points)" }"#)
}
let contents = "{\n  \"images\" : [\n    " + images.joined(separator: ",\n    ") + "\n  ],\n  \"info\" : { \"author\" : \"xcode\", \"version\" : 1 }\n}\n"
try contents.write(to: out.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
print("wrote \(images.count) icons")
