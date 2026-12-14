import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: "Resources/Brand.xcassets")
let icon = root.appendingPathComponent("AppIcon.appiconset")
try FileManager.default.createDirectory(at: icon, withIntermediateDirectories: true)
let colors = CGColorSpaceCreateDeviceRGB()
func color(_ r: Double, _ g: Double, _ b: Double) -> CGColor {
    CGColor(colorSpace: colors, components: [r,g,b,1])!
}
var entries: [[String:String]] = []
for mac in [false,true] {
    for pt in mac ? [16,32,128,256,512] : [1024] {
        for scale in mac ? [1,2] : [1] {
            let pixels = pt * scale
            let g = CGContext(data:nil,width:pixels,height:pixels,bitsPerComponent:8,bytesPerRow:0,space:colors,
                              bitmapInfo: mac ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)!
            let unit = CGFloat(pixels)/1024
            g.scaleBy(x:unit, y:unit)
            if mac {
                g.translateBy(x:83,y:83)
                g.scaleBy(x:0.838,y:0.838)
                g.addPath(CGPath(roundedRect:CGRect(x:0,y:0,width:1024,height:1024),cornerWidth:218,cornerHeight:218,transform:nil))
                g.clip()
            }
            let grad = CGGradient(colorsSpace:colors, colors:[color(0.16,0.43,0.36),color(0.035,0.18,0.155)] as CFArray, locations:[0,1])!
            g.drawLinearGradient(grad,start:CGPoint(x:180,y:1000),end:CGPoint(x:820,y:20),options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
            g.setLineCap(.round)
            g.setLineWidth(78)
            for (i,range) in [(450,565),(365,700),(262,788),(400,648),(493,581)].enumerated() {
                let x = 512+(i-2)*128
                g.setStrokeColor(i == 2 ? color(0.80,0.97,0.70) : color(0.98,0.975,0.89))
                g.move(to: CGPoint(x:x,y:range.0))
                g.addLine(to: CGPoint(x:x,y:range.1))
                g.strokePath()
            }
            g.setFillColor(color(0.80,0.97,0.70))
            g.fillEllipse(in:CGRect(x:602,y:212,width:78,height:78))
            let name = mac ? "Mac-\(pt)@\(scale)x.png" : "Phone.png"
            let dest = CGImageDestinationCreateWithURL(icon.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest,g.makeImage()!,nil)
            precondition(CGImageDestinationFinalize(dest))
            var entry = ["filename":name,"idiom":mac ? "mac":"universal","size":"\(pt)x\(pt)"]
            if mac { entry["scale"] = "\(scale)x" } else { entry["platform"] = "ios" }
            entries.append(entry)
        }
    }
}
let info: [String:Any] = ["author":"xcode","version":1]
try JSONSerialization.data(withJSONObject:["images":entries,"info":info],options:[.prettyPrinted,.sortedKeys]).write(to:icon.appendingPathComponent("Contents.json"))
try JSONSerialization.data(withJSONObject:["info":info]).write(to:root.appendingPathComponent("Contents.json"))
