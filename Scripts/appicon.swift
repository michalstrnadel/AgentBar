// Renders the AgentBar app icon (1024x1024 master PNG).
// A black macOS-grid tile with a lime character hanging from its top edge, the way
// the island hangs under the notch: two pill eyes, rounded bottom corners. The
// vector master is docs/assets/app-icon.svg; this draws the same shapes natively.
//
// Everything that shows the icon is derived from this master, so after a change:
//   swift Scripts/appicon.swift /tmp/icon_1024.png
//   Resources/AppIcon.icns      iconutil over a 16…512@2x iconset (sips -z)
//   docs/assets/app-icon.png    256x256
//   integrations/raycast/assets/icon.png   512x512
//   docs/assets/social-preview.png, demo-claude-codex.gif, demo-island.gif
//                               the generators in Scripts/demo/ (their headers)
//   demo-claude-codex-x.gif, demo-claude-codex.mp4
//                               ffmpeg from demo-claude-codex.gif at 1200x640
//   docs/assets/welcome-appearance.png   a screenshot of WelcomeWindow
// The icon this replaced on 2026-12-22 (the island as a slab of four glass lamps)
// lives in git history and docs/archive/2026-09-23-app-icon-concepts/.
import AppKit

let S: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0,
                    space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func rgb(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}
// Flip so every coordinate below reads top-down, exactly as in app-icon.svg.
ctx.translateBy(x: 0, y: S)
ctx.scaleBy(x: 1, y: -1)

let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                  cornerWidth: 186, cornerHeight: 186, transform: nil)
// The body: starts above the tile (the tile clips it) and spans its straight top
// edge, 286..738, down to y = 600 with r112 bottom corners.
let body = CGMutablePath()
body.move(to: CGPoint(x: 286, y: 40))
body.addLine(to: CGPoint(x: 738, y: 40))
body.addLine(to: CGPoint(x: 738, y: 488))
body.addArc(tangent1End: CGPoint(x: 738, y: 600), tangent2End: CGPoint(x: 626, y: 600), radius: 112)
body.addLine(to: CGPoint(x: 398, y: 600))
body.addArc(tangent1End: CGPoint(x: 286, y: 600), tangent2End: CGPoint(x: 286, y: 488), radius: 112)
body.closeSubpath()

ctx.addPath(tile); ctx.clip()
// Black is the tile minus the body (even-odd), so no dark seam rims the lime.
ctx.addRect(CGRect(x: 100, y: 100, width: 824, height: 824)); ctx.addPath(body)
ctx.setFillColor(rgb(0x000000)); ctx.fillPath(using: .evenOdd)
ctx.addPath(body); ctx.setFillColor(rgb(0xB7F34A)); ctx.fillPath()
// Eyes: 88x132 pills.
for x: CGFloat in [392, 544] {
    ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: 386, width: 88, height: 132),
                       cornerWidth: 44, cornerHeight: 44, transform: nil))
}
ctx.setFillColor(rgb(0x000000)); ctx.fillPath()

// ---- Write PNG ----
let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
