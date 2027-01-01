// Run after tests/guide.sh. All dimensions use a top-left origin.
import AppKit
let base = "img/guide/"
func color(_ n: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(n >> 16)/255, green: CGFloat(n >> 8 & 255)/255, blue: CGFloat(n & 255)/255, alpha: 1)
}
let ink = color(0x102447)
func page(_ name: String, _ h: CGFloat, _ draw: () -> Void) throws {
    let dst = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 3200, pixelsHigh: Int(2*h), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: dst)!
    NSGraphicsContext.current = ctx
    ctx.cgContext.translateBy(x: 0, y: 2*h)
    ctx.cgContext.scaleBy(x: 2, y: -2)
    NSGraphicsContext.current = NSGraphicsContext(cgContext:ctx.cgContext, flipped:true)
    color(0xf2f5fc).setFill()
    NSRect(x:0,y:0,width:1600,height:h).fill()
    draw()
    try dst.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:base+name+".png"))
}
func label(_ str:String,_ x:CGFloat,_ y:CGFloat,_ size:CGFloat,_ weight:NSFont.Weight = .bold) {
    (str as NSString).draw(at:NSPoint(x:x,y:y),withAttributes:[.font:NSFont.systemFont(ofSize:size,weight:weight),.foregroundColor:ink])
}
let palette = [0xffe6a3,0xbae9df,0xc9dcff,0xffd5bd]
func box(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat,_ c:Int) {
    color(c).setFill()
    NSBezierPath(roundedRect:NSRect(x:x,y:y,width:w,height:h),xRadius:24,yRadius:24).fill()
}
try page("features", 922) {
    label("One inbox for all your accounts", 292, 24, 64, .heavy)
    let shot = NSImage(contentsOfFile:base+"unified.png")!
    let r = NSRect(x:240,y:134,width:1120,height:1120*shot.size.height/shot.size.width)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = ink.withAlphaComponent(0.25)
    shadow.shadowOffset = .init(width:0,height:-10)
    shadow.shadowBlurRadius = 32
    shadow.set()
    shot.draw(in:r,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
    NSGraphicsContext.restoreGraphicsState()
    func call(_ i:Int,_ y:CGFloat,_ a:String,_ b:String,_ tx:CGFloat,_ ty:CGFloat) {
        let left = i < 2
        let x:CGFloat = left ? 14 : 1372
        let start = NSPoint(x:left ? x+190 : x+24,y:y+64)
        let end = NSPoint(x:r.minX+r.width*tx,y:r.minY+r.height*ty)
        let path = NSBezierPath()
        path.move(to:start)
        path.curve(to:end, controlPoint1:NSPoint(x:start.x,y:end.y),controlPoint2:NSPoint(x:end.x+(left ? -95 : 95),y:end.y))
        ink.setStroke()
        path.lineWidth = 4
        path.lineCapStyle = .round
        path.stroke()
        let dx:CGFloat = left ? -14 : 14
        path.removeAllPoints()
        path.move(to:NSPoint(x:end.x+dx,y:end.y-8))
        path.line(to:end)
        path.line(to:NSPoint(x:end.x+dx,y:end.y+8))
        path.stroke()
        box(x,y,214,124,palette[i])
        label(a,x+16,y+20,29)
        label(b,x+16,y+58,29)
    }
    call(0,176,"Star what","matters",0.243,0.11)
    call(1,612,"Ask about","your mail",0.157,0.765)
    call(2,155,"Block web","requests",0.907,0.085)
    call(3,772,"See today’s","totals",0.504,0.984)
}
try page("report-windows", 642) {
    label("Which messages count?",48,24,55,.heavy)
    label("Example at 11 AM with daily reports delivered at 8 AM",50,99,31,.medium)
    for (i,row) in [("/today   /t","Mail dated today since midnight","11 hours"),
                    ("/report   /r","Arrivals and moves since 8 AM yesterday","27 hours"),
                    ("/reportfull   /rf","Same arrivals listed by current folder","27 hours"),
                    ("/week   /w","Since midnight seven calendar days ago","7 days + 11 hours")].enumerated() {
        let y=CGFloat(164+i*116)
        box(42,y,1516,98,0xffffff)
        box(42,y,296,98,palette[i])
        label(row.0,68,y+28,34)
        label(row.1,366,y+30,32,.medium)
        label(row.2,1220,y+28,34)
    }
}
