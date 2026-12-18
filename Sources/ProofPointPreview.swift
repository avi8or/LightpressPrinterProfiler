import AppKit

/// A sibling of the scroll view can use the margins around a narrow crop
final class ProofPointPreview:NSView {
    private(set) var sample:NativeProofSample?
    private var title="",values="",position=""
    override var isFlipped:Bool {true}
    override func hitTest(_ point:NSPoint)->NSView? {nil}

    func hide(){
        sample=nil;removeFromSuperview()
    }

    func show(_ pixel:NativeProofSample,bits:Int,near cursor:NSPoint,in image:ProofImageView){
        guard let pane=image.enclosingScrollView,let host=pane.superview else{hide();return}
        sample=pixel
        let channels=pixel.channels
        let model=channels.count==1 ? "Gray":channels.count==3 ? "RGB":"CMYK"
        title="Source \(model) · \(bits)-bit"
        let integral=(1...16).contains(bits) && channels.allSatisfy{(0...1).contains($0)}
        if integral {
            let scale=Float((1<<bits)-1)
            values=channels.map{String(Int(($0*scale).rounded()))}.joined(separator:"  ")
        }else{
            values=channels.map{String(format:"%.5g",$0)}.joined(separator:"  ")
        }
        position="X \(pixel.point.x)   Y \(pixel.point.y)"
        if pixel.alpha<1 {position+=String(format:"   α %.1f%%",pixel.alpha*100)}
        setAccessibilityElement(true);setAccessibilityRole(.staticText)
        setAccessibilityLabel(title);setAccessibilityValue(values+" · "+position)

        let readouts=[(title,11.0),(values,13.0),(position,11.0)]
        let measured=readouts.map{($0.0 as NSString).size(withAttributes:[.font:NSFont.monospacedDigitSystemFont(ofSize:$0.1,weight:.medium)]).width}.max() ?? 0
        let width=max(channels.count==4 ? 250:218,ceil(measured)+74),height:CGFloat=66
        var room=host.convert(pane.contentView.bounds,from:pane.contentView).intersection(host.visibleRect).insetBy(dx:5,dy:5)
        if room.width<width || room.height<height {room=host.visibleRect.insetBy(dx:5,dy:5)}
        let point=host.convert(cursor,from:image)
        let x=point.x+width+18<=room.maxX ? point.x+18:point.x-width-18
        let y=point.y+height+18<=room.maxY ? point.y+18:point.y-height-18
        frame=NSRect(x:max(room.minX,min(room.maxX-width,x)).rounded(),
                     y:max(room.minY,min(room.maxY-height,y)).rounded(),width:width,height:height)
        if superview !== host {host.addSubview(self)}
        needsDisplay=true
    }

    override func draw(_ dirtyRect:NSRect){
        guard let sample else{return}
        let plate=NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:11,yRadius:11)
        NSColor(white:0.09,alpha:0.96).setFill();plate.fill()
        NSColor.white.withAlphaComponent(0.35).setStroke();plate.stroke()
        let box=NSRect(x:10,y:10,width:46,height:46)
        let swatch=NSBezierPath(roundedRect:box,xRadius:6,yRadius:6)
        NSGraphicsContext.saveGraphicsState()
        swatch.addClip()
        if sample.alpha<1 {
            NSColor.white.setFill();box.fill();NSColor.lightGray.setFill()
            for y in 0..<8 {for x in 0..<8 where (x+y)%2==0 {
                NSRect(x:box.minX+CGFloat(6*x),y:box.minY+CGFloat(6*y),width:6,height:6).fill()
            }}
        }
        if let color=sample.color {color.setFill();swatch.fill()}
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.withAlphaComponent(0.55).setStroke();swatch.stroke()
        func line(_ text:String,_ y:CGFloat,_ size:CGFloat,_ opacity:CGFloat){
            (text as NSString).draw(at:NSPoint(x:65,y:y),withAttributes:[
                .font:NSFont.monospacedDigitSystemFont(ofSize:size,weight:.medium),
                .foregroundColor:NSColor.white.withAlphaComponent(opacity)])
        }
        line(title,8,11,0.8);line(values,24,13,1);line(position,43,11,0.8)
    }
}
