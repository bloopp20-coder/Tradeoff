// Draws the 1024×1024 app icon. Run: swift Tools/make-icon.swift <output.png>
import AppKit

let size: CGFloat = 1024
let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png"

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
// Flip so y grows downward, like a screen.
ctx.translateBy(x: 0, y: size)
ctx.scaleBy(x: 1, y: -1)

// Background: warm paper gradient.
let bg = CGGradient(colorsSpace: space, colors: [rgb(250, 249, 246), rgb(236, 234, 228)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: 0), end: CGPoint(x: size, y: size), options: [])

let coral = rgb(226, 125, 106)
let blue = rgb(128, 136, 216)
let lineX: CGFloat = 400

// Timeline: solid coral top half, blue lower half.
ctx.setLineCap(.round)
ctx.setLineWidth(14)
ctx.setStrokeColor(coral.copy(alpha: 0.35)!)
ctx.move(to: CGPoint(x: lineX, y: 150)); ctx.addLine(to: CGPoint(x: lineX, y: 512)); ctx.strokePath()
ctx.setStrokeColor(blue.copy(alpha: 0.35)!)
ctx.move(to: CGPoint(x: lineX, y: 512)); ctx.addLine(to: CGPoint(x: lineX, y: 874)); ctx.strokePath()

// Two task pills on the line.
func pill(_ center: CGPoint, height: CGFloat, color: CGColor) {
    let w: CGFloat = 210
    let rect = CGRect(x: center.x - w / 2, y: center.y - height / 2, width: w, height: height)
    ctx.setShadow(offset: CGSize(width: 0, height: 14), blur: 36, color: rgb(40, 36, 30, 0.18))
    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: w / 2, cornerHeight: w / 2, transform: nil))
    ctx.setFillColor(color)
    ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    // White dot = icon spot.
    ctx.setFillColor(rgb(255, 255, 255, 0.95))
    ctx.fillEllipse(in: CGRect(x: center.x - 34, y: rect.minY + w / 2 - 34, width: 68, height: 68))
}
pill(CGPoint(x: lineX, y: 330), height: 290, color: coral)
pill(CGPoint(x: lineX, y: 720), height: 210, color: blue)

// Swap arrows on the right: down-curve and up-curve.
func arrow(from: CGPoint, to: CGPoint, bulge: CGFloat, color: CGColor) {
    let control = CGPoint(x: max(from.x, to.x) + bulge, y: (from.y + to.y) / 2)
    ctx.setStrokeColor(color)
    ctx.setLineWidth(30)
    ctx.setLineCap(.round)
    ctx.move(to: from)
    ctx.addQuadCurve(to: to, control: control)
    ctx.strokePath()
    // Arrow head along the curve's last tangent.
    let angle = atan2(to.y - control.y, to.x - control.x)
    let len: CGFloat = 70
    let spread: CGFloat = .pi / 5
    ctx.setLineJoin(.round)
    ctx.move(to: CGPoint(x: to.x - len * cos(angle - spread), y: to.y - len * sin(angle - spread)))
    ctx.addLine(to: to)
    ctx.addLine(to: CGPoint(x: to.x - len * cos(angle + spread), y: to.y - len * sin(angle + spread)))
    ctx.strokePath()
}
// Outer arc: the missed task goes down to later. Inner arc: the activity comes up to now.
arrow(from: CGPoint(x: 570, y: 260), to: CGPoint(x: 570, y: 760), bulge: 300, color: rgb(76, 86, 201))
arrow(from: CGPoint(x: 580, y: 640), to: CGPoint(x: 580, y: 390), bulge: 90, color: rgb(76, 86, 201, 0.35))

let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output))
print("wrote \(output)")
