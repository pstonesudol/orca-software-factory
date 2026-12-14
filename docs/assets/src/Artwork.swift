import AppKit
import ImageIO

typealias P = NSPoint
typealias C = NSColor
func rgb(_ value: Int) -> C {
    func component(_ shift: Int) -> CGFloat { CGFloat(value >> shift & 255) / 255 }
    return C(srgbRed: component(16), green: component(8), blue: component(0), alpha: 1)
}
let ink = rgb(0x10141c), panel = rgb(0x1b2230), edge = rgb(0x414d60)
let white = rgb(0xf5f7fc), muted = rgb(0xb8c5d8), mint = rgb(0x6df4ca)
let preview = "Workflow preview, illustrative data"
let ticket = "ENG-1: Add a kind column to media records"

func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
         _ fill: C, _ radius: CGFloat = 0, border: C? = nil) {
    let path = NSBezierPath(roundedRect: NSRect(x:x,y:y,width:w,height:h),
                            xRadius:radius,yRadius:radius)
    fill.setFill(); path.fill()
    if let border { border.setStroke(); path.lineWidth = 2; path.stroke() }
}
func line(_ points: [P], _ color: C, _ width: CGFloat = 4, fill: C? = nil) {
    let path = NSBezierPath()
    path.move(to: points[0])
    for p in points.dropFirst() { path.line(to:p) }
    if let fill { path.close(); fill.setFill(); path.fill() }
    path.lineJoinStyle = .round; path.lineCapStyle = .round
    path.lineWidth = width; color.setStroke(); path.stroke()
}
func text(_ value: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat,
          _ color: C = white, _ weight: NSFont.Weight = .medium, max: CGFloat) {
    let attrs: [NSAttributedString.Key:Any] = [
        .font: NSFont.systemFont(ofSize:size,weight:weight), .foregroundColor:color
    ]
    let width = (value as NSString).size(withAttributes:attrs).width
    precondition(width <= max, "\(value) needs \(width), available \(max)")
    (value as NSString).draw(at:P(x:x,y:y),withAttributes:attrs)
}
func art(_ width: Int, _ height: Int, _ draw: () -> Void) -> CGImage {
    let ctx = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,
        bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,
        bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x:0,y:CGFloat(height)); ctx.scaleBy(x:1,y:-1)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext:ctx,flipped:true)
    box(0,0,CGFloat(width),CGFloat(height),ink)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return ctx.makeImage()!
}
func png(_ image: CGImage, _ name: String) throws {
    let data = NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:])!
    try data.write(to:URL(fileURLWithPath:name+".png"))
}
func mark(_ x: CGFloat, _ y: CGFloat, _ scale: CGFloat) {
    for i in (0...2).reversed() {
        let cy = y + CGFloat(i)*scale*0.48
        line([P(x:x-scale,y:cy), P(x:x,y:cy-scale/2), P(x:x+scale,y:cy),
              P(x:x,y:cy+scale/2)],ink,scale*0.09,fill:[mint,white,muted][i])
    }
}

// Frame delays are in seconds. The poster is the owner decision point.
let steps: [(String,String,Double)] = [
    ("Todo","Linear holds the ticket for planning.",1.6),
    ("Plan released","Owner removes plan-approval-required.",2.4),
    ("agent-ready","The Factory Lead claims the ticket.",1.8),
    ("Architect","Plan the change and acceptance criteria.",1.8),
    ("Developer","Build and test in the ticket worktree.",1.8),
    ("QA","Check the change against the plan.",1.8),
    ("Code Review","Review the diff before opening the PR.",1.8),
    ("PR opened","GitHub runs the required checks.",1.8),
    ("Awaiting approval","Checks passed. The owner decides.",4.2),
    ("Owner approval","Owner adds the merge-approved label.",2.4),
    ("Squash merged","The change lands in acme/storefront.",2.6)
]
let gif = CGImageDestinationCreateWithURL(URL(fileURLWithPath:"run-trace.gif") as CFURL,
    "com.compuserve.gif" as CFString,steps.count,nil)!
CGImageDestinationSetProperties(gif,[kCGImagePropertyGIFDictionary:
    [kCGImagePropertyGIFLoopCount:0]] as CFDictionary)
for (i,step) in steps.enumerated() {
    let image = art(1200,600) {
        mark(73,61,28)
        text(ticket,128,47,44,white,.semibold,max:1030)
        box(44,147,1112,310,panel,26,border:edge)
        text(String(format:"%02d",i+1),84,185,65,mint,.bold,max:96)
        text(step.0,205,177,76,white,.bold,max:905)
        text(step.1,84,289,46,muted,max:1035)
        for j in steps.indices {
            box(84+CGFloat(j)*95,393,81,14,j <= i ? mint : edge,7)
        }
        text(preview,48,502,38,muted,max:805)
        text("\(i+1) / \(steps.count)",975,502,38,white,.semibold,max:180)
    }
    if step.0 == "Awaiting approval" { try png(image,"run-trace-poster") }
    CGImageDestinationAddImage(gif,image,[kCGImagePropertyGIFDictionary:
        [kCGImagePropertyGIFDelayTime:step.2]] as CFDictionary)
}
precondition(CGImageDestinationFinalize(gif))

try png(art(1600,800) {
    mark(116,100,59)
    text("Orca Software Factory",216,62,96,white,.bold,max:1330)
    for (i,title) in ["Linear","Factory run","GitHub PR"].enumerated() {
        let x = CGFloat(i)*508+54
        box(x,247,476,370,panel,30,border:i == 2 ? mint : edge)
        text(title,x+32,278,48,i == 2 ? mint : muted,.semibold,max:412)
        box(x+32,365,412,2,edge)
        if i < 2 {
            line([P(x:x+476,y:432),P(x:x+508,y:432)],edge,5)
            box(x+484,424,16,16,muted,8)
        }
    }
    for (i,s) in ["ENG-1: Add a","kind column to","media records"].enumerated() {
        text(s,86,391+CGFloat(i)*63,51,white,.semibold,max:412)
    }
    for (i,s) in ["Build","QA","Code Review"].enumerated() {
        let y = CGFloat(i)*63+391
        line([P(x:597,y:y+29),P(x:609,y:y+41),P(x:633,y:y+14)],white,6)
        text(s,657,y,48,white,.semibold,max:348)
    }
    text("Awaiting",1102,383,57,white,.bold,max:412)
    text("approval",1102,448,57,white,.bold,max:412)
    text("Checks passed",1102,533,46,mint,max:412)
    text("acme/storefront",58,689,42,white,max:520)
    text(preview,655,683,52,muted,max:890)
},"hero")

// Exploded stack: the ticket travels down the numbered planes.
let layers = [
    ("Linear intake","Owner removes","plan-approval-required","and adds agent-ready."),
    ("Orca desktop","Factory Lead bot assigns","workers to each stage.","needs-human stops work."),
    ("Git worktree","One per ticket for build,","QA and code review.","Reviewed head: a61bc42"),
    ("GitHub PR","Required checks pass.","Review covers the head.","PR head: a61bc42"),
    ("Owner approval","In onApproval mode:","merge-approved or /merge","then recheck and squash.")
]
try png(art(1100,1500) {
    text("From intake to merge",54,38,68,white,.bold,max:1000)
    text("Optional idea lane: approve-split before tickets",55,140,42,mint,max:1000)
    for i in layers.indices {
        let y = CGFloat(i)*250+328
        if i < 4 { box(174,y,4,250,edge) }
        let color = i == 0 || i == 4 ? mint : muted
        for depth: CGFloat in [24,0] {
            let cy = y+depth
            line([P(x:42,y:cy),P(x:176,y:cy-78),P(x:310,y:cy),P(x:176,y:cy+78)],
                 color,3,fill:depth == 0 ? panel : edge)
        }
        text("0\(i+1)",138,y-36,58,color,.bold,max:100)
        let (title,a,b,c) = layers[i]
        text(title,358,y-103,55,white,.bold,max:710)
        for (n,s) in [a,b,c].enumerated() {
            text(s,358,y-30+CGFloat(n)*52,45,n == 2 && (i == 2 || i == 3) ? mint : muted,max:710)
        }
    }
},"architecture")
