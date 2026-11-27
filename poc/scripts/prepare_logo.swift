import Foundation
import CoreGraphics
import ImageIO

let source = URL(fileURLWithPath:CommandLine.arguments[1])
let resources = URL(fileURLWithPath:CommandLine.arguments[2])
let iconset = URL(fileURLWithPath:CommandLine.arguments[3])

func canvas(width: Int, height: Int) -> CGContext {
    CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,
              space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
}

func writePNG(_ image: CGImage, to url: URL) {
    let output = CGImageDestinationCreateWithURL(url as CFURL,"public.png" as CFString,1,nil)!
    CGImageDestinationAddImage(output,image,nil)
    precondition(CGImageDestinationFinalize(output),"无法写入图标")
}

let original = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(source as CFURL,nil)!,0,nil)!
let pixels = canvas(width:original.width,height:original.height)
pixels.draw(original,in:CGRect(x:0,y:0,width:original.width,height:original.height))
let rgba = pixels.data!.assumingMemoryBound(to:UInt8.self)
var left = original.width, right = -1, top = original.height, bottom = -1
for y in 0..<original.height {
    for x in 0..<original.width where rgba[(y * original.width + x)*4 + 3] != 0 {
        left = min(left,x)
        right = max(right,x)
        top = min(top,y)
        bottom = max(bottom,y)
    }
}
let content = CGRect(x:left,y:top,width:right-left+1,height:bottom-top+1)
let mark = original.cropping(to:content)!
writePNG(mark,to:resources.appendingPathComponent("Logo.png"))

try FileManager.default.createDirectory(at:iconset,withIntermediateDirectories:true)
for points in [16,32,128,256,512] {
    for scale in [1,2] {
        let size = points * scale
        let edge = Double(size)
        let context = canvas(width:size,height:size)
        let plate = CGRect(x:edge*0.10,y:edge*0.10,width:edge*0.80,height:edge*0.80)
        context.setFillColor(CGColor(gray:1,alpha:1))
        context.addPath(CGPath(roundedRect:plate,cornerWidth:edge*0.18,cornerHeight:edge*0.18,transform:nil))
        context.fillPath()
        let width = edge * 0.50, height = width * Double(mark.height) / Double(mark.width)
        context.interpolationQuality = .high
        context.draw(mark,in:CGRect(x:(edge-width)/2,y:(edge-height)/2,width:width,height:height))
        let suffix = scale == 2 ? "@2x" : ""
        writePNG(context.makeImage()!,to:iconset.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
    }
}
