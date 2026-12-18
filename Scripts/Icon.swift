import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let width = size * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: width,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let factor = CGFloat(width) / 1024
        NSGraphicsContext.current!.cgContext.scaleBy(x: factor, y: factor)
        let tile = NSBezierPath(roundedRect: NSRect(x: 96,y: 96,width: 832,height: 832), xRadius: 192,yRadius: 192)
        NSGradient(starting: NSColor(srgbRed: 0.1,green: 0.82,blue: 0.78,alpha: 1),
                   ending: NSColor(srgbRed: 0.08,green: 0.32,blue: 0.9,alpha: 1))!.draw(in: tile, angle: -60)
        let plane = NSBezierPath()
        plane.move(to: .init(x: 240, y: 548))
        for (x,y) in [(786,770),(573,232),(479,451),(694,681),(448,486)] {
            plane.line(to: .init(x: x, y: y))
        }
        plane.close()
        NSColor.white.setFill()
        plane.fill()
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try rep.representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent(name))
    }
}
