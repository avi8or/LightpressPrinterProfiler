import AppKit

enum ProofLayout:Int,CaseIterable,Codable {
    case pair,split,overlay,single
    var title:String {
        switch self {case .pair:return "Side by side";case .split:return "Split";case .overlay:return "Overlay";case .single:return "Single proof"}
    }
}

enum ProofTool:String,CaseIterable {
    case pan="Select",point="Point",line="Line",area="Area"
    var markKind:ProofMark.Kind? {
        switch self {
        case .pan,.point:return nil
        case .line:return .line
        case .area:return .area
        }
    }
    var instruction:String {
        switch self {
        case .pan:return "Click a drawing to select it. Drag it or its endpoints to edit. Drag empty artwork to pan."
        case .point:return "Press and drag to see the original pixel color. Release to set the point. Press Escape to cancel."
        case .line:return "Drag to sample a line."
        case .area:return "Drag to sample a rectangular grid."
        }
    }
}

struct ProofPresentation:Codable {
    var layout=ProofLayout.pair
    var selectedSide:Int?
    var resumesComparison:Bool?
    var previousComparisonLayout:ProofLayout?
    var swapped=false,layerVisible=true
    var opacity:CGFloat=0.5,split:CGFloat=0.5
    var framing:ProofFraming?
}

extension ProofPresentation {
    init(from decoder:Decoder)throws {
        let c=try decoder.container(keyedBy:CodingKeys.self)
        layout=try c.decode(ProofLayout.self,forKey:.layout)
        selectedSide=try c.decodeIfPresent(Int.self,forKey:.selectedSide)
        resumesComparison=try c.decodeIfPresent(Bool.self,forKey:.resumesComparison)
        previousComparisonLayout=try c.decodeIfPresent(ProofLayout.self,forKey:.previousComparisonLayout)
        swapped=try c.decode(Bool.self,forKey:.swapped)
        layerVisible=try c.decode(Bool.self,forKey:.layerVisible)
        opacity=try c.decode(CGFloat.self,forKey:.opacity)
        split=try c.decode(CGFloat.self,forKey:.split)
        framing=try c.decodeIfPresent(ProofFraming.self,forKey:.framing)
        try validate()
    }
    func validate()throws {
        guard (0...1).contains(opacity),(0...1).contains(split),(0...1).contains(selectedSide ?? 0) else{
            throw WorkError("Check the saved proof’s split, opacity and selected side.")
        }
    }
}

struct ProofViewport:Codable,Equatable {
    var zoom:CGFloat,centerX:CGFloat=0.5,centerY:CGFloat=0.5
    var fitForPair:Bool?
    init(zoom:CGFloat,centerX:CGFloat=0.5,centerY:CGFloat=0.5,fitForPair:Bool?=nil){
        self.zoom=zoom.isFinite ? min(4,max(0.25,zoom)):1
        self.centerX=centerX.isFinite ? min(1,max(0,centerX)):0.5;self.centerY=centerY.isFinite ? min(1,max(0,centerY)):0.5
        self.fitForPair=fitForPair
    }
    init(from decoder:Decoder)throws{
        let c=try decoder.container(keyedBy:CodingKeys.self)
        try self.init(zoom:c.decode(CGFloat.self,forKey:.zoom),centerX:c.decode(CGFloat.self,forKey:.centerX),
                      centerY:c.decode(CGFloat.self,forKey:.centerY),fitForPair:c.decodeIfPresent(Bool.self,forKey:.fitForPair))
    }
}

struct ProofFraming:Codable {
    var linked=true,lastB=false
    var a:ProofViewport,b:ProofViewport
    var composite:ProofViewport?
    subscript(_ side:Int)->ProofViewport{
        get{side==0 ? a:b}
        set{if side==0{a=newValue}else{b=newValue}}
    }
}

private let proofDragThreshold:CGFloat=3

private final class ProofDivider:NSControl {
    var move:((CGFloat)->Void)?
    var position:CGFloat=0.5
    private var grabOffset:CGFloat=0
    private var dragStart:CGFloat?
    private var dragged=false
    private var click:DispatchWorkItem?
    override var acceptsFirstResponder:Bool{true}
    override func menu(for event:NSEvent)->NSMenu?{superview?.menu(for:event)}
    override func mouseDown(with event:NSEvent){
        if event.modifierFlags.contains(.control){superview?.rightMouseDown(with:event);return}
        window?.makeFirstResponder(self)
        grabOffset=convert(event.locationInWindow,from:nil).x-bounds.midX
        dragStart=position;dragged=false
        NSCursor.columnResize.set()
        if event.clickCount==2{click?.cancel();click=nil;move?(0.5)}
    }
    override func mouseDragged(with event:NSEvent){
        guard let dragStart,let canvas=superview as? ProofImageView else{return}
        let area=canvas.visibleImageRect
        guard area.width>0 else{return}
        let x=canvas.convert(event.locationInWindow,from:nil).x-grabOffset-area.minX
        let sampling=canvas.inspecting || canvas.tool == .point || event.modifierFlags.contains(.option)
        guard dragged || !sampling || abs(x-dragStart*area.width)>=proofDragThreshold else{return}
        dragged=true;NSCursor.columnResize.set()
        move?(x/area.width)
    }
    override func mouseUp(with event:NSEvent){
        guard dragStart != nil,let canvas=superview as? ProofImageView else{return}
        dragStart=nil
        if !dragged,event.clickCount==1 {
            // AppKit delivers the first mouse-up before it recognizes a double-click
            let inspection=canvas.inspecting,tool=canvas.tool
            let item=DispatchWorkItem{[weak self,weak canvas] in
                guard let self,let canvas,canvas.window != nil,canvas.inspecting==inspection,canvas.tool==tool else{return}
                self.click=nil;canvas.clickDivider(with:event)
            }
            click=item;DispatchQueue.main.asyncAfter(deadline:.now()+NSEvent.doubleClickInterval,execute:item)
        }
        canvas.cursorUpdate(with:event)
    }
    func cancelDrag(){
        click?.cancel();click=nil
        guard let previous=dragStart else{return}
        dragStart=nil;move?(previous);NSCursor.arrow.set()
    }
    override func cancelOperation(_ sender:Any?){cancelDrag()}
    override func keyDown(with event:NSEvent){
        let step:CGFloat=event.modifierFlags.contains(.shift) ? 0.1:0.01
        switch event.keyCode{case 53:cancelDrag();case 123:move?(position-step);case 124:move?(position+step);case 115:move?(0);case 119:move?(1);default:super.keyDown(with:event)}
    }
    override func accessibilityPerformIncrement()->Bool{move?(position+0.05);return true}
    override func accessibilityPerformDecrement()->Bool{move?(position-0.05);return true}
    override func draw(_ dirtyRect:NSRect){
        let x=bounds.midX
        NSColor.black.withAlphaComponent(0.65).setFill();NSRect(x:x-1.5,y:0,width:3,height:bounds.height).fill()
        NSColor.white.setFill();NSRect(x:x-0.5,y:0,width:1,height:bounds.height).fill()
        let grip=NSRect(x:x-11,y:bounds.midY-15,width:22,height:30)
        NSColor(white:0.16,alpha:0.95).setFill()
        let shape=NSBezierPath(roundedRect:grip,xRadius:8,yRadius:8);shape.fill()
        NSColor.white.setStroke();shape.stroke()
        let arrows=NSBezierPath()
        for sign:CGFloat in [-1,1]{
            arrows.move(to:.init(x:x+sign*3,y:grip.midY-3));arrows.line(to:.init(x:x+sign*6,y:grip.midY));arrows.line(to:.init(x:x+sign*3,y:grip.midY+3))
        }
        arrows.lineWidth=1.5;arrows.stroke()
    }
    override func drawFocusRingMask(){NSBezierPath(roundedRect:.init(x:bounds.midX-11,y:bounds.midY-15,width:22,height:30),xRadius:8,yRadius:8).fill()}
}

final class ProofImageView:NSImageView {
    private var anchor:(point:NSPoint,origin:NSPoint,panning:Bool)?
    private var placingPin:NSPoint?
    private let divider=ProofDivider()
    var overlayImage:NSImage?
    var presentation=ProofPresentation()
    var onSplit:((CGFloat)->Void)?
    var onSample:((NSPoint)->Void)?
    var pointPreview:((NSPoint)->NativeProofSample?)?
    var sampleBits=8
    let pointHUD=ProofPointPreview(frame:.zero)
    var previewSample:NativeProofSample? {pointHUD.sample}
    var onFocus:(()->Void)?
    var onPeekOriginal:((Bool)->Void)?
    var onCleanPeek:((Bool)->Void)?
    var onEscape:(()->Void)?
    var onInspectCenter:((NSPoint)->Void)?
    var onDetail:((NSPoint)->Void)?
    var onDetailMove:((Int,Int)->Void)?
    var onMenu:((ProofDrawing?,Bool,NSPoint)->NSMenu?)?
    var detailRect:NSRect? {didSet{if oldValue != detailRect {needsDisplay=true}}}
    var inspecting=false {
        didSet {
            guard oldValue != inspecting else{return}
            cancelDrag();refreshCursor()
        }
    }
    var onZoom:((CGFloat)->Void)?
    /// Report normalized image coordinates, or nil on exit
    var onHover:((NSPoint?)->Void)?
    override func updateTrackingAreas(){
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self {removeTrackingArea(area)}
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.mouseMoved,.mouseEnteredAndExited,.cursorUpdate,.activeInKeyWindow,.inVisibleRect],owner:self))
        refreshCursor()
    }
    override func mouseEntered(with event:NSEvent){mouseMoved(with:event)}
    override func mouseMoved(with event:NSEvent){
        guard bounds.width>0,bounds.height>0 else{return}
        let point=convert(event.locationInWindow,from:nil)
        cursorUpdate(with:event)
        onHover?(bounds.contains(point) ? normalized(point):nil)
    }
    override func mouseExited(with event:NSEvent){if held == nil && NSEvent.pressedMouseButtons==0 {NSCursor.arrow.set()};onHover?(nil)}
    override var acceptsFirstResponder:Bool{true}
    override var isFlipped:Bool {true}
    override init(frame:NSRect){
        super.init(frame:frame)
        divider.isHidden=true;divider.focusRingType = .exterior
        divider.setAccessibilityElement(true);divider.setAccessibilityRole(.slider)
        divider.setAccessibilityLabel("Proof split position")
        divider.setAccessibilityMinValue(0);divider.setAccessibilityMaxValue(100)
        divider.toolTip="Drag to reveal more of either proof. Double-click to center the divider."
        divider.move={[weak self] in self?.onSplit?(min(1,max(0,$0)))}
        addSubview(divider)
    }
    required init?(coder:NSCoder){fatalError()}
    var visibleImageRect:NSRect{
        bounds.intersection(enclosingScrollView?.contentView.documentVisibleRect ?? bounds)
    }
    func updateDivider(){
        let split=overlayImage != nil && presentation.layout == .split
        let area=visibleImageRect
        divider.isHidden = !split || area.isEmpty
        guard !divider.isHidden else{return}
        let frame=NSRect(x:area.minX+area.width*presentation.split-13,y:area.minY,width:26,height:area.height)
        if divider.frame != frame{divider.frame=frame;needsDisplay=true}
        divider.position=presentation.split
        divider.setAccessibilityValue(Int((presentation.split*100).rounded()))
    }
    /// Pins use normalized image coordinates in pinning order
    var pins=[NSPoint](){didSet{needsDisplay=true}}
    /// Later pins are computed samples. They can be inspected, but a line, area or crop can start on them.
    var editablePins:Int?
    /// Endpoints and samples use the same normalized coordinates as pins
    var marks=[(kind:ProofMark.Kind,from:NSPoint,to:NSPoint,samples:[NSPoint])](){didSet{needsDisplay=true}}
    var tool=ProofTool.pan {
        didSet {
            guard tool != oldValue else{return}
            cancelDrag();refreshCursor()
        }
    }
    var onMark:((NSPoint,NSPoint)->Void)?
    struct Handle:OptionSet {
        let rawValue:Int
        static let fromX=Handle(rawValue:1),fromY=Handle(rawValue:2),toX=Handle(rawValue:4),toY=Handle(rawValue:8)
        static let start:Handle=[.fromX,.fromY],end:Handle=[.toX,.toY],body:Handle=[]
    }
    var selection:ProofDrawing? {didSet{needsDisplay=true}}
    var onSelect:((ProofDrawing?)->Void)?,onEdit:((ProofDrawing,Handle,NSPoint,NSPoint)->Void)?
    var onNudge:((Int,Int)->Void)?,onDelete:(()->Void)?
    private var moving:(item:ProofDrawing,handle:Handle,start:NSPoint,end:NSPoint)?
    private var draft:(from:NSPoint,to:NSPoint)?
    private var held:NSCursor?
    private func place(_ p:NSPoint)->NSPoint {NSPoint(x:p.x*bounds.width,y:p.y*bounds.height)}
    private func handles(_ kind:ProofMark.Kind,_ a:NSPoint,_ b:NSPoint)->[(NSPoint,Handle)] {
        var result:[(NSPoint,Handle)]=[(a,.start),(b,.end)]
        guard kind == .area else{return result}
        result.append((.init(x:a.x,y:b.y),[.fromX,.toY]))
        result.append((.init(x:b.x,y:a.y),[.toX,.fromY]))
        if abs(a.x-b.x)>=36 {
            let x=(a.x+b.x)/2
            result.append((.init(x:x,y:a.y),.fromY));result.append((.init(x:x,y:b.y),.toY))
        }
        if abs(a.y-b.y)>=36 {
            let y=(a.y+b.y)/2
            result.append((.init(x:a.x,y:y),.fromX));result.append((.init(x:b.x,y:y),.toX))
        }
        return result
    }
    override func draw(_ dirtyRect:NSRect){
        paint()
        func outline(_ kind:ProofMark.Kind,_ a:NSPoint,_ b:NSPoint){
            let path=NSBezierPath()
            if kind == .area {path.appendRect(NSRect(x:min(a.x,b.x),y:min(a.y,b.y),width:abs(a.x-b.x),height:abs(a.y-b.y)))} else {path.move(to:a);path.line(to:b)}
            for (color,width) in [(NSColor.white,3.0),(.black,1.0)] {color.setStroke();path.lineWidth=width;path.stroke()}
        }
        if let rect=detailRect {
            outline(.area,place(rect.origin),place(.init(x:rect.maxX,y:rect.maxY)))
        }
        var editing=moving
        if let edit=moving {
            if edit.start==edit.end {editing=nil}
            else if case .mark=edit.item,!moved(from:edit.start,to:edit.end){editing=nil}
        }
        for (index,mark) in marks.enumerated() where editing?.item != .mark(index) {
            outline(mark.kind,place(mark.from),place(mark.to))
            for sample in mark.samples {dot(place(sample),3,.white,true);dot(place(sample),2,.black,true)}
            if selection == .mark(index){
                for (p,_) in handles(mark.kind,place(mark.from),place(mark.to)){
                    dot(p,6,.white,true);dot(p,4,.controlAccentColor,true)
                }
            }
        }
        if let draft,let kind=tool.markKind {outline(kind,draft.from,draft.to)}
        let cursor: NSPoint?
        if case .pin=editing?.item {cursor=editing?.end} else {cursor=placingPin}
        drawPins(excluding:editing?.item,cursor:cursor)
        if let placingPin,visibleImageRect.contains(placingPin){
            dot(placingPin,7,.white,false);dot(placingPin,6,.black,false)
        }
        if let moving=editing {
            let delta=NSPoint(x:moving.end.x-moving.start.x,y:moving.end.y-moving.start.y)
            switch moving.item {
            case .pin:
                let here=NSPoint(x:min(max(moving.end.x,0),bounds.width),y:min(max(moving.end.y,0),bounds.height))
                dot(here,7,.white,false);dot(here,6,.black,false)
            case .mark(let i) where marks.indices.contains(i):
                let mark=marks[i],h=moving.handle
                let a=place(mark.from),b=place(mark.to)
                var dx=delta.x,dy=delta.y
                if h == .body {
                    dx=min(bounds.width-max(a.x,b.x),max(-min(a.x,b.x),dx))
                    dy=min(bounds.height-max(a.y,b.y),max(-min(a.y,b.y),dy))
                }
                func adjusted(_ p:NSPoint,_ x:Handle,_ y:Handle)->NSPoint {
                    NSPoint(x:min(bounds.width,max(0,p.x+(h == .body || h.contains(x) ? dx:0))),
                            y:min(bounds.height,max(0,p.y+(h == .body || h.contains(y) ? dy:0))))
                }
                let first=adjusted(a,.fromX,.fromY),last=adjusted(b,.toX,.toY)
                outline(mark.kind,first,last)
                for (p,_) in handles(mark.kind,first,last){dot(p,6,.white,true);dot(p,4,.controlAccentColor,true)}
            default:break
            }
        }
    }
    private func drawPins(excluding moving:ProofDrawing?,cursor:NSPoint?){
        guard !pins.isEmpty else{return}
        let visible=visibleImageRect
        let locations=pins.map(place)
        let indices=locations.indices.filter{moving != .pin($0) && visible.contains(locations[$0])}
        var occupied=[NSRect]()
        func caption(_ i:Int){
            let p=locations[i],number=String(i+1)
            let width=ceil((number as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:11)]).width)+6
            let y=max(visible.minY,min(p.y-8,visible.maxY-16))
            let options=[p.x+9,p.x-width-9].map{NSRect(x:$0,y:y,width:width,height:16)}.filter(visible.contains)
            let available=options.first{rect in
                let clear=rect.insetBy(dx:-7,dy:-7)
                if let cursor,clear.contains(cursor) {return false}
                return !occupied.contains{rect.intersects($0)} && !indices.contains{clear.contains(locations[$0])}
            }
            guard let rect=available ?? (selection == .pin(i) ? options.first:nil) else{return}
            NSColor.black.withAlphaComponent(0.5).setFill()
            NSBezierPath(roundedRect:rect,xRadius:4,yRadius:4).fill()
            write(number,NSPoint(x:rect.minX+3,y:rect.minY+1),11,.white)
            occupied.append(rect)
        }
        for i in indices{
            let p=locations[i]
            dot(p,6,.white,false);dot(p,5,.black,false)
            if selection == .pin(i){dot(p,3,.controlAccentColor,true)}
        }
        if case .pin(let i)=selection,indices.contains(i){caption(i)}
        if indices.count<=512 {for i in indices where selection != .pin(i){caption(i)}}
    }
    private func paint(){
        image?.draw(in:bounds,from:.zero,operation:.copy,fraction:1,respectFlipped:true,hints:nil)
        guard let overlayImage else{return}
        let state=presentation
        NSGraphicsContext.saveGraphicsState()
        defer{NSGraphicsContext.restoreGraphicsState()}
        if state.layout == .split{
            let area=visibleImageRect
            guard !area.isEmpty else{return}
            let x=area.minX+state.split*area.width
            NSBezierPath(rect:NSRect(x:x,y:bounds.minY,width:max(0,bounds.maxX-x),height:bounds.height)).addClip()
        }else if !state.layerVisible{return}
        overlayImage.draw(in:bounds,from:.zero,operation:.sourceOver,fraction:state.layout == .split ? 1:state.opacity,respectFlipped:true,hints:nil)
    }
    private func normalized(_ point:NSPoint)->NSPoint {
        NSPoint(x:(point.x-bounds.minX)/bounds.width,y:(point.y-bounds.minY)/bounds.height)
    }
    private func moved(from start:NSPoint,to end:NSPoint)->Bool {
        hypot(end.x-start.x,end.y-start.y)>=proofDragThreshold
    }
    private func drawing(at point:NSPoint,forMenu:Bool=false)->(ProofDrawing,Handle)? {
        func distance(_ p:NSPoint)->CGFloat {hypot(point.x-p.x,point.y-p.y)}
        var nearestPin:Int?,radius:CGFloat=11
        for i in pins.indices where tool.markKind==nil || i<(editablePins ?? pins.count) {
            let gap=distance(place(pins[i]))
            if gap<=radius{nearestPin=i;radius=gap}
        }
        if let nearestPin{return (.pin(nearestPin),.body)}
        var interior:(ProofDrawing,Handle)?
        for i in marks.indices.reversed(){
            let m=marks[i],a=place(m.from),b=place(m.to)
            if let nearest=handles(m.kind,a,b).min(by:{distance($0.0)<distance($1.0)}),distance(nearest.0)<=8 {
                return (.mark(i),nearest.1)
            }
            let dx=b.x-a.x,dy=b.y-a.y
            if m.kind == .area {
                let box=NSRect(x:min(a.x,b.x),y:min(a.y,b.y),width:abs(dx),height:abs(dy))
                if box.insetBy(dx:-6,dy:-6).contains(point) && !box.insetBy(dx:6,dy:6).contains(point){return (.mark(i),.body)}
                if interior==nil,(tool == .pan || forMenu),box.contains(point){interior=(.mark(i),.body)}
                continue
            }
            guard m.kind == .line,dx*dx+dy*dy>0 else{continue}
            let t=min(1,max(0,((point.x-a.x)*dx+(point.y-a.y)*dy)/(dx*dx+dy*dy)))
            if distance(.init(x:a.x+t*dx,y:a.y+t*dy))<=6{return (.mark(i),.body)}
        }
        if forMenu,detailRect?.contains(normalized(point))==true{return nil}
        return interior
    }
    private var canPan:Bool {
        let area=visibleImageRect
        return bounds.width>area.width+0.01 || bounds.height>area.height+0.01
    }
    func cursor(at point:NSPoint,option:Bool=false)->NSCursor {
        guard visibleImageRect.contains(point) else{return .arrow}
        if !divider.isHidden,divider.frame.contains(point){return .columnResize}
        if inspecting || option{return .crosshair}
        if let (item,handle)=drawing(at:point){
            if handle == .body{return .openHand}
            guard case .mark(let index)=item,marks[index].kind == .area else{return .crosshair}
            if handle == .fromX || handle == .toX{return .columnResize}
            if handle == .fromY || handle == .toY{return .rowResize}
            let m=marks[index]
            let descending=(m.from.x<m.to.x) == (m.from.y<m.to.y)
            return .frameResize(position:descending == (handle == .start || handle == .end) ? .bottomRight:.topRight,directions:.all)
        }
        return tool == .pan ? (canPan ? .openHand:.arrow):.crosshair
    }
    private func refreshCursor(){
        guard let window,window.isVisible,window.isKeyWindow,!isHiddenOrHasHiddenAncestor,NSEvent.pressedMouseButtons==0 else{return}
        let point=convert(window.mouseLocationOutsideOfEventStream,from:nil)
        if visibleImageRect.contains(point){cursor(at:point,option:NSEvent.modifierFlags.contains(.option)).set()}
    }
    override func cursorUpdate(with event:NSEvent){
        let point=convert(event.locationInWindow,from:nil)
        (held ?? cursor(at:point,option:event.modifierFlags.contains(.option))).set()
    }
    override func menu(for event:NSEvent)->NSMenu? {
        let point=convert(event.locationInWindow,from:nil)
        guard visibleImageRect.contains(point) else{return nil}
        let target=drawing(at:point,forMenu:true)?.0
        return onMenu?(target,target==nil && detailRect?.contains(normalized(point))==true,point)
    }
    override func rightMouseDown(with event:NSEvent){
        if let menu=menu(for:event){NSMenu.popUpContextMenu(menu,with:event,for:self)}
    }
    // A divider drag moves the split, but a click can still inspect or sample the covered pixel
    fileprivate func clickDivider(with event:NSEvent){
        let point=convert(event.locationInWindow,from:nil)
        guard visibleImageRect.contains(point) else{return}
        if inspecting {onDetail?(normalized(point))}
        else if tool == .point || event.modifierFlags.contains(.option) {onSample?(normalized(point))}
    }
    private func previewPoint(_ place:NSPoint,near cursor:NSPoint){
        guard let sample=pointPreview?(place) else{pointHUD.hide();return}
        pointHUD.show(sample,bits:sampleBits,near:cursor,in:self)
    }
    private func cancelDrag(){
        anchor=nil;moving=nil;placingPin=nil;draft=nil;needsDisplay=true
        pointHUD.hide()
        if held != nil {held=nil;NSCursor.arrow.set()}
    }
    override func cancelOperation(_ sender:Any?){
        if held != nil {cancelDrag();refreshCursor();return}
        endPeeks();onEscape?()
    }
    override func mouseDown(with event:NSEvent){
        if event.modifierFlags.contains(.control){rightMouseDown(with:event);return}
        window?.makeFirstResponder(self);onFocus?()
        let point=convert(event.locationInWindow,from:nil)
        guard visibleImageRect.contains(point) else{return}
        let option=event.modifierFlags.contains(.option)
        let shape=cursor(at:point,option:option)
        held=shape == .openHand ? .closedHand:shape
        held?.set()
        if inspecting {onDetail?(normalized(point));return}
        if !option,let (item,handle)=drawing(at:point){
            moving=(item,handle,point,point);onSelect?(item)
            if case .pin(let i)=item,pins.indices.contains(i){previewPoint(pins[i],near:point)}
            return
        }
        if tool.markKind != nil {
            draft=(point,point)
            return
        }
        if tool == .point || event.modifierFlags.contains(.option) {
            placingPin=point;needsDisplay=true
            previewPoint(normalized(point),near:point)
            return
        }
        guard let scroll=enclosingScrollView else{return}
        anchor=(event.locationInWindow,scroll.contentView.bounds.origin,false)
    }
    override func mouseDragged(with event:NSEvent){
        held?.set()
        let imagePoint=convert(event.locationInWindow,from:nil)
        if let edit=moving {
            guard edit.start != edit.end || moved(from:edit.start,to:imagePoint) else{return}
            moving?.end=imagePoint;needsDisplay=true
            if case .pin=edit.item{
                held = .crosshair;held?.set()
                previewPoint(normalized(imagePoint),near:imagePoint)
            }
            return
        }
        if draft != nil {draft?.to=imagePoint;needsDisplay=true;return}
        if placingPin != nil{
            placingPin=imagePoint;needsDisplay=true
            if visibleImageRect.contains(imagePoint){previewPoint(normalized(imagePoint),near:imagePoint)}
            else{pointHUD.hide()}
            return
        }
        guard canPan,let anchor,let scroll=enclosingScrollView as? LinkedProofScroll else{return}
        let point=event.locationInWindow,dy=point.y-anchor.point.y
        guard anchor.panning || moved(from:anchor.point,to:point) else{return}
        self.anchor?.panning=true
        scroll.move(to:.init(x:anchor.origin.x+anchor.point.x-point.x,y:anchor.origin.y+(scroll.contentView.isFlipped ? dy : -dy)))
    }
    override func mouseUp(with event:NSEvent){
        defer{held=nil;cursorUpdate(with:event)}
        pointHUD.hide()
        let end=convert(event.locationInWindow,from:nil)
        if let edit=moving{
            moving=nil;needsDisplay=true
            if case .pin(let i)=edit.item,pins.indices.contains(i){
                // Use the pin center as the drag origin so release matches the cursor preview
                if edit.start != edit.end || moved(from:edit.start,to:end){onEdit?(edit.item,edit.handle,pins[i],normalized(end))}
            }else if moved(from:edit.start,to:end){onEdit?(edit.item,edit.handle,normalized(edit.start),normalized(end))}
            return
        }
        if placingPin != nil {
            placingPin=nil;needsDisplay=true
            if visibleImageRect.contains(end){onSample?(normalized(end))}
            return
        }
        if let start=draft?.from {
            draft=nil;needsDisplay=true
            if bounds.width>0,bounds.height>0,moved(from:start,to:end){onMark?(normalized(start),normalized(end))}
            else{onSelect?(nil)}
        }
        if let anchor,!anchor.panning,!moved(from:anchor.point,to:event.locationInWindow){onSelect?(nil)}
        anchor=nil
    }
    override func magnify(with event:NSEvent){if let onZoom{onZoom(1+event.magnification)}else{super.magnify(with:event)}}
    override func keyDown(with event:NSEvent){
        if event.keyCode==53 {cancelOperation(nil);return}
        if event.modifierFlags.intersection([.command,.option,.control]).isEmpty {
            if event.charactersIgnoringModifiers?.lowercased()=="h",let onCleanPeek {
                if !event.isARepeat {onCleanPeek(true)}
                return
            }
            if inspecting {
                let step=event.modifierFlags.contains(.shift) ? 10:1
                switch event.keyCode {
                case 123:onDetailMove?(-step,0);return
                case 124:onDetailMove?(step,0);return
                case 125:onDetailMove?(0,step);return
                case 126:onDetailMove?(0,-step);return
                default:break
                }
            }
        }
        if !inspecting,selection != nil,event.modifierFlags.intersection([.command,.option,.control]).isEmpty {
            switch event.keyCode{
            case 51,117:onDelete?();return
            case 123:onNudge?(-1,0);return
            case 124:onNudge?(1,0);return
            case 125:onNudge?(0,1);return
            case 126:onNudge?(0,-1);return
            default:break
            }
        }
        if event.keyCode==49, event.modifierFlags.intersection([.command,.option,.control]).isEmpty {
            if !event.isARepeat {onPeekOriginal?(true)}
            return
        }
        if event.keyCode==36 || event.keyCode==76 {
            let center=visibleImageRect
            if !center.isEmpty {
                let point=normalized(NSPoint(x:center.midX,y:center.midY))
                if inspecting {onDetail?(point)} else {onInspectCenter?(point)}
            }
            return
        }
        switch event.charactersIgnoringModifiers{
        case "+","=":onZoom?(1.25);return
        case "-","−":onZoom?(0.8);return
        default:break
        }
        guard let scroll=enclosingScrollView as? LinkedProofScroll else{super.keyDown(with:event);return}
        var origin=scroll.contentView.bounds.origin
        let step:CGFloat=event.modifierFlags.contains(.shift) ? 100:24
        switch event.keyCode {
        case 123:origin.x-=step
        case 124:origin.x+=step
        case 125:origin.y+=step
        case 126:origin.y-=step
        default:super.keyDown(with:event);return
        }
        onFocus?();scroll.move(to:origin)
    }
    override func keyUp(with event:NSEvent){
        if event.keyCode==49 {onPeekOriginal?(false);return}
        if event.charactersIgnoringModifiers?.lowercased()=="h",let onCleanPeek {onCleanPeek(false);return}
        super.keyUp(with:event)
    }
    override func becomeFirstResponder()->Bool {
        let accepted=super.becomeFirstResponder()
        if accepted {onFocus?()}
        return accepted
    }
    @objc private func didResignKey(_ note:Notification){cancelDrag();divider.cancelDrag();endPeeks()}
    private func endPeeks(){
        onPeekOriginal?(false);onCleanPeek?(false)
    }
    override func viewWillMove(toWindow newWindow:NSWindow?){
        if let window {
            cancelDrag()
            NotificationCenter.default.removeObserver(self,name:NSWindow.didResignKeyNotification,object:window)
            if window.firstResponder === self {endPeeks()}
        }
        super.viewWillMove(toWindow:newWindow)
        if let newWindow {
            NotificationCenter.default.addObserver(self,selector:#selector(didResignKey(_:)),name:NSWindow.didResignKeyNotification,object:newWindow)
        }
    }
    override func resignFirstResponder()->Bool {
        cancelDrag();endPeeks()
        return super.resignFirstResponder()
    }
}

private final class ProofClip:NSClipView {
    override func constrainBoundsRect(_ proposed:NSRect)->NSRect{
        var rect=super.constrainBoundsRect(proposed)
        if let size=documentView?.frame.size{
            if size.width<rect.width{rect.origin.x=(size.width-rect.width)/2}
            if size.height<rect.height{rect.origin.y=(size.height-rect.height)/2}
        }
        return rect
    }
}

func profileIssueDetails(_ message:String)->NSStackView {
    let separator=message.range(of:"\n/",options:.backwards)
    let reason=NSTextField(wrappingLabelWithString:separator.map{String(message[..<$0.lowerBound])} ?? message)
    reason.isSelectable=true;reason.textColor = .secondaryLabelColor;reason.alignment = .center
    reason.toolTip=message
    let details=workStack([reason],vertical:true)
    details.alignment = .centerX;details.spacing=6
    if let separator {
        let path=String(message[message.index(after:separator.lowerBound)...])
        let file=NSTextField(labelWithString:path)
        file.font = .preferredFont(forTextStyle:.caption1);file.textColor = .secondaryLabelColor
        file.alignment = .center;file.isSelectable=true;file.toolTip=path
        file.lineBreakMode = .byTruncatingMiddle;file.maximumNumberOfLines=1
        file.setAccessibilityLabel("ICC file path");file.setAccessibilityValue(path)
        details.addArrangedSubview(file)
    }
    for field in details.arrangedSubviews {
        field.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        field.widthAnchor.constraint(equalTo:details.widthAnchor).isActive=true
    }
    return details
}

final class ProofStage:NSView {
    let panes:[LinkedProofScroll],images:[ProofImageView]
    private let singleSide:Int
    let aspect:CGFloat
    var analysisHeight:CGFloat=0
    let paired:Bool,swapped:Bool
    private(set) var framing:ProofFraming
    private var arranging=false,previousSize=NSSize.zero
    private var failures=[Int:(side:Int,name:String,issue:ProofPreviewCache.Failure,view:NSView)]()
    var onFrameChange:(()->Void)?
    init(count:Int,aspect:CGFloat,zoom:CGFloat,presentation:ProofPresentation){
        singleSide=presentation.selectedSide==1 ? 1:0
        self.aspect=aspect;paired=count==2 && presentation.layout == .pair;swapped=presentation.swapped
        let initial=ProofViewport(zoom:zoom,fitForPair:count==2 && presentation.layout == .pair)
        framing=presentation.framing ?? ProofFraming(a:initial,b:initial)
        if framing.linked{framing.b=framing.a}
        panes=(0..<count).map{_ in LinkedProofScroll()};images=(0..<count).map{_ in ProofImageView(frame:.zero)}
        super.init(frame:.zero)
        for (i,pane) in panes.enumerated(){
            let image=images[i]
            pane.contentView=ProofClip();pane.hasHorizontalScroller=true;pane.hasVerticalScroller=true
            pane.scrollerStyle = .overlay;pane.autohidesScrollers=true
            pane.backgroundColor=WorkspacePalette.proofSurround;pane.documentView=image
            image.toolTip="Drag to pan.";addSubview(pane)
            image.onFocus={[weak self] in self?.focus(i)}
            image.onZoom={[weak self] factor in self?.zoom(by:factor,at:i)}
            pane.onZoom=image.onZoom;pane.onFocus=image.onFocus;pane.onPan={[weak self] in self?.panned(i)}
        }
    }
    required init?(coder:NSCoder){fatalError()}
    func replaceCanvas(at place:Int,side:Int,name:String,issue:ProofPreviewCache.Failure?,action:(ProofPreviewCache.Failure)->NSView) {
        if let current=failures[place] {
            if current.side==side,current.name==name,current.issue==issue {return}
            current.view.removeFromSuperview();failures[place]=nil
        }else if issue==nil {return}
        if let issue {
            let wrapper=NSScrollView(),document=WorkFlippedView()
            wrapper.documentView=document;wrapper.hasVerticalScroller=true;wrapper.autohidesScrollers=true
            wrapper.backgroundColor = .controlBackgroundColor
            let letter=side==0 ? "A":"B"
            let title=NSTextField(wrappingLabelWithString:"Proof "+letter+" unavailable")
            title.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title2).pointSize,weight:.semibold)
            title.setAccessibilityRole(NSAccessibility.Role(rawValue:"AXHeading"))
            title.toolTip=name;title.setAccessibilityHelp(name)
            let reason=profileIssueDetails(issue.canDisablePaper ? "This profile can’t simulate the paper color. You can still preview the print colors.":issue.reason)
            let retry=action(issue)
            let content=workStack([title,reason,retry],vertical:true)
            content.alignment = .centerX;content.spacing=8
            content.setCustomSpacing(14,after:reason)
            retry.widthAnchor.constraint(lessThanOrEqualTo:content.widthAnchor).isActive=true
            title.alignment = .center
            for field in [title,reason] as [NSView] {
                field.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
                field.widthAnchor.constraint(equalTo:content.widthAnchor).isActive=true
            }
            document.translatesAutoresizingMaskIntoConstraints=false;content.translatesAutoresizingMaskIntoConstraints=false
            document.addSubview(content)
            let width=content.widthAnchor.constraint(equalToConstant:310);width.priority = .defaultHigh
            let height=document.heightAnchor.constraint(equalTo:wrapper.contentView.heightAnchor);height.priority = .defaultLow
            NSLayoutConstraint.activate([
                document.leadingAnchor.constraint(equalTo:wrapper.contentView.leadingAnchor),
                document.topAnchor.constraint(equalTo:wrapper.contentView.topAnchor),
                document.widthAnchor.constraint(equalTo:wrapper.contentView.widthAnchor),height,
                document.heightAnchor.constraint(greaterThanOrEqualTo:content.heightAnchor,constant:24),
                content.centerXAnchor.constraint(equalTo:document.centerXAnchor),content.centerYAnchor.constraint(equalTo:document.centerYAnchor),
                content.widthAnchor.constraint(lessThanOrEqualTo:document.widthAnchor,constant:-16),width
            ])
            addSubview(wrapper);failures[place]=(side,name,issue,wrapper)
        }
        arrange()
    }
    override func layout(){super.layout();if bounds.size != previousSize{arrange()}}
    override func draw(_ dirtyRect:NSRect) {
        guard paired else{return}
        NSColor.separatorColor.setFill()
        NSRect(x:floor(bounds.midX),y:0,width:1,height:bounds.height).fill()
    }
    func side(at place:Int)->Int{panes.count==1 ? singleSide:(swapped ? 1-place:place)}
    private func viewport(_ place:Int)->ProofViewport{
        if !paired,panes.count==2,!framing.linked{return framing.composite ?? framing[framing.lastB ? 1:0]}
        return framing[side(at:place)]
    }
    func zoom(at place:Int)->CGFloat{viewport(place).zoom}
    private func store(_ value:ProofViewport,at place:Int){
        if !paired,panes.count==2,!framing.linked{framing.composite=value}
        else if framing.linked{framing.a=value;framing.b=value}
        else{framing[side(at:place)]=value;framing.composite=nil}
    }
    private func focus(_ place:Int){
        guard paired else{return}
        let b=side(at:place)==1
        if framing.lastB != b{framing.lastB=b;onFrameChange?()}
    }
    func zoom(by factor:CGFloat,at place:Int=0){
        guard factor.isFinite,factor>0 else{return}
        focus(place)
        var v=viewport(place)
        if v.zoom==1 || v.fitForPair==nil{v.fitForPair=paired}
        v.zoom=min(4,max(0.25,v.zoom*factor));store(v,at:place)
        arrange();onFrameChange?()
    }
    func setLinked(_ linked:Bool){
        guard paired,framing.linked != linked else{return}
        let source=framing[framing.lastB ? 1:0]
        framing.linked=linked;framing.a=source;framing.b=source;framing.composite=nil
        arrange();onFrameChange?()
    }
    private func centeredBounds(_ place:Int,_ v:ProofViewport)->NSRect{
        let size=images[place].frame.size,viewport=panes[place].contentView.bounds.size
        return NSRect(origin:NSPoint(x:v.centerX*size.width-viewport.width/2,y:v.centerY*size.height-viewport.height/2),size:viewport)
    }
    private func panned(_ place:Int){
        let pane=panes[place],size=images[place].frame.size
        guard !arranging,!pane.isHidden,size.width>0,size.height>0 else{return}
        let clip=pane.contentView.bounds,old=viewport(place)
        // AppKit can round the restored origin after layout. That must not switch Split to the other proof.
        let expected=pane.contentView.constrainBoundsRect(centeredBounds(place,old))
        let halfPixel=0.5/(window?.backingScaleFactor ?? 1)
        guard abs(clip.minX-expected.minX)>halfPixel || abs(clip.minY-expected.minY)>halfPixel else{return}
        let v=ProofViewport(zoom:old.zoom,centerX:clip.midX/size.width,centerY:clip.midY/size.height,fitForPair:old.fitForPair)
        if paired{framing.lastB=side(at:place)==1}
        store(v,at:place)
        if paired,framing.linked{
            arranging=true
            let peer=panes[1-place]
            if peer.contentView.bounds.size==clip.size && images[1-place].frame.size==size{peer.move(to:clip.origin)}
            else{peer.move(to:centeredBounds(1-place,v).origin)}
            arranging=false
        }
        onFrameChange?()
    }
    private func arrange(){
        guard bounds.width>0,bounds.height>0,!arranging else{return}
        arranging=true;defer{arranging=false};previousSize=bounds.size
        let gap:CGFloat=8,width=paired ? (bounds.width-gap)/2:bounds.width
        for (i,pane) in panes.enumerated(){
            pane.isHidden=(i>0 && !paired) || failures[i] != nil
            failures[i]?.view.frame=NSRect(x:i==0 ? 0:width+gap,y:0,width:width,height:bounds.height)
        }
        for (i,pane) in panes.enumerated() where !pane.isHidden{
            let v=viewport(i),fitPair=v.zoom==1 ? paired:(v.fitForPair ?? paired)
            // Keep a zoomed detail at the same scale when band controls change height
            let availableHeight=bounds.height+(v.zoom==1 ? 0:analysisHeight)
            let imageWidth=min(fitPair ? (bounds.width-gap)/2:bounds.width,availableHeight*aspect)*v.zoom
            pane.frame=NSRect(x:i==0 ? 0:width+gap,y:0,width:width,height:bounds.height)
            pane.tile();images[i].setFrameSize(.init(width:imageWidth,height:imageWidth/aspect))
            pane.move(to:centeredBounds(i,v).origin);images[i].updateDivider()
        }
    }
}
