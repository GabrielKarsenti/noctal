import CoreGraphics
import Foundation
import ImageIO

@main struct NoctalIcon {
    static func main() {
        let mac = CommandLine.arguments.contains("--mac")
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let c = CGContext(data:nil,width:1024,height:1024,bitsPerComponent:8,bytesPerRow:0,
            space:space,bitmapInfo:mac ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.translateBy(x:0,y:1024)
        c.scaleBy(x:1,y:-1)
        if mac {
            c.translateBy(x:100,y:100)
            c.scaleBy(x:824/1024,y:824/1024)
            c.addPath(CGPath(roundedRect:CGRect(x:0,y:0,width:1024,height:1024),cornerWidth:224,cornerHeight:224,transform:nil))
            c.clip()
        }
        func gradient(_ a: [CGFloat], _ b: [CGFloat]) {
            let g = CGGradient(colorSpace:space, colorComponents:a+b, locations:[0,1],count:2)!
            c.drawLinearGradient(g,start:CGPoint(x:710,y:48),end:CGPoint(x:270,y:970),options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
        }
        gradient([0.18,0.19,0.43,1],[0.026,0.045,0.122,1])
        let square = CGRect(x:112,y:134,width:766,height:766)
        c.saveGState()
        c.addPath(NoctalMark.moon(square))
        c.clip()
        gradient([1,1,1,1],[0.58,0.74,1,1])
        c.restoreGState()
        c.setFillColor(red:1,green:0.79,blue:0.46,alpha:1)
        c.addPath(NoctalMark.star(square))
        c.fillPath()
        let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath:CommandLine.arguments[1]) as CFURL,
            "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest,c.makeImage()!,nil)
        precondition(CGImageDestinationFinalize(dest))
    }
}
