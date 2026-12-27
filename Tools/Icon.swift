import AppKit
import Foundation

let path=URL(fileURLWithPath:CommandLine.arguments[1])
// Original vector handset and signal. The icon contains no fonts or external artwork.
func render(size:Int)->Data {
    let cs=CGColorSpace(name:CGColorSpace.sRGB)!
    let ctx=CGContext(data:nil,width:size,height:size,bitsPerComponent:8,bytesPerRow:size*4,space:cs,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale=Double(size)/1024
    ctx.scaleBy(x:scale,y:scale)
    let r=CGRect(x:86,y:86,width:852,height:852)
    let tile=CGPath(roundedRect:r,cornerWidth:196,cornerHeight:196,transform:nil)
    ctx.saveGState()
    ctx.setShadow(offset:CGSize(width:0,height:-18),blur:34,color:CGColor(red:0,green:0.15,blue:0.23,alpha:0.28))
    ctx.addPath(tile);ctx.setFillColor(CGColor(gray:1,alpha:1));ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(tile);ctx.clip()
    let gradient=CGGradient(colorsSpace:cs,colors:[
        CGColor(red:0.05,green:0.91,blue:0.73,alpha:1),
        CGColor(red:0.015,green:0.70,blue:0.63,alpha:1),
        CGColor(red:0.015,green:0.43,blue:0.77,alpha:1)
    ] as CFArray,locations:[0,0.48,1])!
    ctx.drawLinearGradient(gradient,start:CGPoint(x:330,y:980),end:CGPoint(x:690,y:18),options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
    ctx.setStrokeColor(CGColor(gray:1,alpha:0.27));ctx.setLineWidth(10);ctx.addPath(tile);ctx.strokePath()
    ctx.setFillColor(CGColor(gray:1,alpha:0.085))
    ctx.fillEllipse(in:CGRect(x:-350,y:580,width:1460,height:980))
    let p=CGMutablePath()
    p.move(to:CGPoint(x:249,y:696))
    p.addCurve(to:CGPoint(x:316,y:772),control1:CGPoint(x:247,y:738),control2:CGPoint(x:279,y:756))
    p.addCurve(to:CGPoint(x:392,y:760),control1:CGPoint(x:348,y:785),control2:CGPoint(x:375,y:786))
    p.addLine(to:CGPoint(x:457,y:643))
    p.addCurve(to:CGPoint(x:448,y:573),control1:CGPoint(x:472,y:614),control2:CGPoint(x:472,y:596))
    p.addLine(to:CGPoint(x:402,y:531))
    p.addCurve(to:CGPoint(x:495,y:433),control1:CGPoint(x:422,y:495),control2:CGPoint(x:456,y:459))
    p.addCurve(to:CGPoint(x:525,y:417),control1:CGPoint(x:506,y:426),control2:CGPoint(x:516,y:421))
    p.addLine(to:CGPoint(x:570,y:466))
    p.addCurve(to:CGPoint(x:637,y:472),control1:CGPoint(x:590,y:488),control2:CGPoint(x:613,y:486))
    p.addLine(to:CGPoint(x:751,y:411))
    p.addCurve(to:CGPoint(x:769,y:331),control1:CGPoint(x:784,y:393),control2:CGPoint(x:791,y:368))
    p.addCurve(to:CGPoint(x:672,y:254),control1:CGPoint(x:751,y:287),control2:CGPoint(x:726,y:250))
    p.addCurve(to:CGPoint(x:249,y:696),control1:CGPoint(x:490,y:265),control2:CGPoint(x:264,y:483))
    p.closeSubpath()
    ctx.setShadow(offset:CGSize(width:0,height:-7),blur:22,color:CGColor(red:0.0,green:0.24,blue:0.4,alpha:0.20))
    ctx.setFillColor(CGColor(gray:1,alpha:1))
    ctx.addPath(p);ctx.fillPath()
    ctx.setStrokeColor(CGColor(gray:1,alpha:1));ctx.setLineWidth(42);ctx.setLineCap(.round)
    for (i,h) in [54.0,152,226,110].enumerated(){
        let x=538+Double(i)*71
        ctx.move(to:CGPoint(x:x,y:667-h/2));ctx.addLine(to:CGPoint(x:x,y:667+h/2));ctx.strokePath()
    }
    let rep=NSBitmapImageRep(cgImage:ctx.makeImage()!)
    return rep.representation(using:.png,properties:[:])!
}
try FileManager.default.createDirectory(at:path,withIntermediateDirectories:true)
for points in [16,32,128,256,512] {
    for scale in 1...2 {
        let name="icon_\(points)x\(points)"+(scale==2 ? "@2x":"")+".png"
        try render(size:points*scale).write(to:path.appendingPathComponent(name))
    }
}
if CommandLine.arguments.count>2 {
    let codes=["icp4","ic11","icp5","ic12","ic07","ic13","ic08","ic14","ic09","ic10"]
    func section(_ tag:String,_ body:Data)->Data {
        var result=Data(tag.utf8)
        var length=UInt32(body.count+8).bigEndian
        withUnsafeBytes(of:&length){result.append(contentsOf:$0)}
        result.append(body)
        return result
    }
    var entries=Data()
    for (i,points) in [16,32,128,256,512].enumerated() {
        for scale in 1...2 {
            let name="icon_\(points)x\(points)"+(scale==2 ? "@2x":"")+".png"
            entries.append(section(codes[i*2+scale-1], try Data(contentsOf:path.appendingPathComponent(name))))
        }
    }
    let target=URL(fileURLWithPath:CommandLine.arguments[2])
    try section("icns",entries).write(to:target)
    guard let image=NSImage(contentsOf:target),image.isValid else{exit(1)}
    print("Icon OK",image.representations.count)
}
