// How bright is the recording, ten times a second, and a sheet of small pictures as text
import AVFoundation
import AppKit
let a = AVURLAsset(url: URL(fileURLWithPath: CommandLine.arguments[1]))
let g = AVAssetImageGenerator(asset: a)
g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
g.maximumSize = CGSize(width: 120, height: 260)
let d = a.duration.seconds
func small(_ t: Double) -> CGImage? { try? g.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil) }
var line = "", from = -1.0
var t = 0.0
while t < d {
  if let i = small(t) {
    let w = 24, h = 52; var px = [UInt8](repeating: 0, count: w * h)
    let c = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
    c.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
    let m = px.map { Int($0) }.max()!, s = px.map { Int($0) }.reduce(0, +) / px.count
    let dark = m < 40
    if dark, from < 0 { from = t }
    if !dark, from >= 0 { print("SEE dark \(String(format: "%.1f-%.1f", from, t))"); from = -1 }
    if Int((t * 10).rounded()) % 10 == 0 { line += "\(s) " }
  }
  t += 0.1
}
if from >= 0 { print("SEE dark from \(from) to the end \(d)") }
print("SEE mean each second: \(line)")
let n = 60, cols = 15, W = 60, H = 130
let c = CGContext(data: nil, width: cols * W, height: 4 * H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
for k in 0..<n { if let i = small(d * Double(k) / Double(n)) { c.draw(i, in: CGRect(x: (k % cols) * W, y: (3 - k / cols) * H, width: W, height: H)) } }
let j = NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .jpeg, properties: [.compressionFactor: 0.5])!
let b = j.base64EncodedString(); var x = b.startIndex
while x < b.endIndex { let e = b.index(x, offsetBy: 200, limitedBy: b.endIndex) ?? b.endIndex; print("PIC " + b[x..<e]); x = e }
