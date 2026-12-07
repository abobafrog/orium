import AppKit
import ImageIO
import UniformTypeIdentifiers

// Monochrome menu-only templates; app icons below use the supplied master.
func render(size: Int, dark: Bool = true, transparent: Bool = false, badge: Int = 0, template: Bool = false) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: transparent ? 4 : 3, hasAlpha: transparent, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(size)
    if !transparent { (dark ? NSColor(srgbRed: 0.065, green: 0.076, blue: 0.095, alpha: 1) : NSColor(srgbRed: 0.94, green: 0.95, blue: 0.97, alpha: 1)).setFill(); NSBezierPath(rect:NSRect(x:0,y:0,width:s,height:s)).fill() }
    let ink = template ? NSColor.black : (dark ? NSColor(srgbRed:0.80,green:0.83,blue:0.88,alpha:1) : NSColor(srgbRed:0.24,green:0.27,blue:0.32,alpha:1))
    ink.setStroke()
    let ring = NSBezierPath(ovalIn:NSRect(x:s*0.23,y:s*0.23,width:s*0.54,height:s*0.54));ring.lineWidth=s*0.055;ring.stroke()
    let orbit=NSBezierPath(ovalIn:NSRect(x:s*0.11,y:s*0.37,width:s*0.78,height:s*0.26));orbit.lineWidth=s*0.025
    let transform=AffineTransform(translationByX:s/2,byY:s/2); var rotate=transform;rotate.rotate(byDegrees:28);rotate.translate(x:-s/2,y:-s/2);orbit.transform(using:rotate);orbit.stroke()
    if badge == 1 { ink.setFill(); NSBezierPath(ovalIn:NSRect(x:s*0.72,y:s*0.12,width:s*0.16,height:s*0.16)).fill() }
    if badge == 2 { let slash=NSBezierPath();slash.move(to:NSPoint(x:s*0.22,y:s*0.15));slash.line(to:NSPoint(x:s*0.78,y:s*0.85));slash.lineWidth=s*0.045;slash.stroke() }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using:.png,properties:[:])!
}
func write(_ path: String, _ bytes: Data) throws {
    let url=URL(fileURLWithPath:path);try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true);try bytes.write(to:url)
}

// Preserve the supplied artwork exactly; these are native asset-size conversions.
let masterURL=URL(fileURLWithPath:"assets/brand/ORIUM-master.png")
guard let master=NSImage(contentsOf:masterURL),master.size.width>0,master.size.width==master.size.height else {fatalError("Square owner-supplied ORIUM master required")}
func resized(_ size:Int)->Data {
    guard let source=CGImageSourceCreateWithURL(masterURL as CFURL,nil),let image=CGImageSourceCreateImageAtIndex(source,0,nil),let context=CGContext(data:nil,width:size,height:size,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else {fatalError("Master image cannot be decoded")}
    context.interpolationQuality = .high;context.draw(image,in:CGRect(x:0,y:0,width:size,height:size))
    let data=NSMutableData();guard let resized=context.makeImage(),let destination=CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil) else {fatalError("Icon context unavailable")}
    CGImageDestinationAddImage(destination,resized,nil);guard CGImageDestinationFinalize(destination) else {fatalError("PNG encoding failed")};return data as Data
}

try write("apps/ios/Zvyaz/Assets.xcassets/AppIcon.appiconset/Icon.png",resized(1024))
try write("build/orium-brand/icon-dark.png",resized(1024))
try write("build/orium-brand/icon-light.png",resized(1024))
try write("apps/ios/Zvyaz/Assets.xcassets/LaunchMark.imageset/mark.png",resized(256))
try write("apps/ios/Zvyaz/Assets.xcassets/LaunchMark.imageset/mark-dark.png",resized(256))
// Small monochrome status templates keep their existing legible vector form.
try write("apps/macos/ORIUMMenuTemplate.png",render(size:44,transparent:true,template:true))
try write("apps/macos/ORIUMMenuActiveTemplate.png",render(size:44,transparent:true,badge:1,template:true))
try write("apps/macos/ORIUMMenuStoppedTemplate.png",render(size:44,transparent:true,badge:2,template:true))
for size in [16,32,128,256,512] {
    try write("build/ORIUM.iconset/icon_\(size)x\(size).png",resized(size))
    try write("build/ORIUM.iconset/icon_\(size)x\(size)@2x.png",resized(size*2))
}
for size in [16,24,32,48,64,128,256] {try write("build/orium-brand/windows-\(size).png",resized(size))}
print("Prepared native icon sizes from the owner-supplied ORIUM master; no artwork redrawn")
