import Foundation
import CoreGraphics
import ImageIO

let source = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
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

func read(_ name: String) -> CGImage {
    let url = source.appendingPathComponent(name + ".webp")
    return CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(url as CFURL,nil)!,0,nil)!
}

let light = read("light")
let dark = read("dark")
// 用户交付的两个透明字标保留原图像素。裁剪坐标按这两张固定源图记录。
precondition(light.width == 2134 && light.height == 737 && dark.width == 2172 && dark.height == 724)
writePNG(light.cropping(to:CGRect(x:103,y:96,width:1882,height:606))!,
         to:resources.appendingPathComponent("BrandLight.png"))
writePNG(dark.cropping(to:CGRect(x:62,y:76,width:1960,height:599))!,
         to:resources.appendingPathComponent("BrandDark.png"))
let mark = light.cropping(to:CGRect(x:103,y:96,width:606,height:606))!

try FileManager.default.createDirectory(at:iconset,withIntermediateDirectories:true)
for points in [16,32,128,256,512] {
    for scale in [1,2] {
        let size = points * scale
        let edge = Double(size)
        let context = canvas(width:size,height:size)
        let plate = CGRect(x:edge*0.08,y:edge*0.08,width:edge*0.84,height:edge*0.84)
        context.setFillColor(CGColor(gray:1,alpha:1))
        context.addPath(CGPath(roundedRect:plate,cornerWidth:edge*0.18,cornerHeight:edge*0.18,transform:nil))
        context.fillPath()
        let width = edge * 0.61
        // 以外圈左右轮廓的中点对齐白底，而非按含门影的方形裁片对齐。
        let ringCenter = 332.5
        let offset = (Double(mark.width) / 2 - ringCenter) * width / Double(mark.width)
        context.interpolationQuality = .high
        context.draw(mark,in:CGRect(x:(edge-width)/2 + offset,y:(edge-width)/2,width:width,height:width))
        let suffix = scale == 2 ? "@2x" : ""
        writePNG(context.makeImage()!,to:iconset.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
    }
}
