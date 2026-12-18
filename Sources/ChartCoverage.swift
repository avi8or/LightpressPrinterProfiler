import AppKit

final class ChartCoverage:ImportedChartCanvas {
    private enum Display {case recipes([NSColor?]),coverage(Set<Int>)}
    private let display:Display,printed:PrintedPatchLayout
    private let passLabelWidth:CGFloat,stepLabelWidth:CGFloat
    private let sheetCapacity:Int
    private let pagePicker=NSPopUpButton(),locationLabel=NSTextField(labelWithString:"")
    private weak var topRuler:PatchAxisRuler?,sideRuler:PatchAxisRuler?
    private weak var topEdge:NSLayoutConstraint?,sideEdge:NSLayoutConstraint?
    private var hovered:Int?
    private let rowAt:[SIMD2<Int>:Int]
    private var page=0
    var locations:[String] {printed.locations}
    var positions:[(Int,Int)?] {printed.positions}
    private var passes:Range<Int> {printed.pages.indices.contains(page) && printed.hasKnownPages ? printed.pages[page]:0..<printed.passLabels.count}
    var onPatch:((Int)->Void)?
    var spotRead:((Int)->Void)?
    override func menu(for event:NSEvent)->NSMenu?{
        guard let read=spotRead,let slot=selectable(at:convert(event.locationInWindow,from:nil)) else{return super.menu(for:event)}
        let menu=NSMenu();menu.items=[RowCommand("Spot read this patch…"){[weak self] in self?.onPatch?(slot);read(slot)}];return menu
    }

    var selected:Int? {didSet{
        if let selected,positions.indices.contains(selected),let p=positions[selected] {
            if !passes.contains(p.0),let next=printed.pages.firstIndex(where:{$0.contains(p.0)}) {showPage(next)}
            let patch=cell(pass:p.0,step:p.1)
            if zoom>fitScale,!bounds.contains(NSPoint(x:patch.midX,y:patch.midY)){
                pan(dx:bounds.midX-patch.midX,dy:bounds.midY-patch.midY)
            }
        }
        hovered=nil;refreshLocation();redraw()
    }}

    init(_ target:WorkTable,covered:Set<Int>?=nil,pageCount:Int=0) {
        printed=PrintedPatchLayout(target,pageCount:pageCount)
        sheetCapacity=printed.pages.map(\.count).max() ?? 0
        passLabelWidth=Self.axisWidth(printed.passLabels);stepLabelWidth=Self.axisWidth(printed.stepLabels)
        var byCell=[SIMD2<Int>:Int]()
        for (i,p) in printed.positions.enumerated(){if let p{byCell[SIMD2(p.0,p.1)]=i}}
        rowAt=byCell
        let description:String
        if let covered {
            display = .coverage(covered)
            description="Measurement coverage. \(covered.count) of \(target.rows.count) \(target.rows.count==1 ? "patch":"patches") read."
        }else{
            let device=SwatchColumn.standard(target.fields).first{column in
                switch column.space {case .rgb,.cmyk,.gray:return true;case .lab,.xyz:return false}
            }
            display = .recipes(target.rows.enumerated().map{device?.color(in:$0.element,at:$0.offset)})
            description=device.map{"Recorded patch locations. "+$0.space.hint+"."} ?? "Recorded patch locations."
        }
        super.init(frame:.zero)
        clipsToBounds=true;setAccessibilityElement(true);setAccessibilityRole(.image);setAccessibilityLabel(description)
        toolTip="Strips run down the page from the labels at the top. Point to a patch to see its printed location. Pinch to zoom, drag to pan, or press 0 to fit."
        setAccessibilityHelp(toolTip)
    }
    required init?(coder:NSCoder){fatalError()}

    func withZoomControls(_ title:String)->NSView {
        var tools:[NSView]=[inspectorHeading(title)]
        if printed.hasKnownPages,printed.pages.count>1 {
            for i in printed.pages.indices {pagePicker.addItem(withTitle:"Sheet \(i+1) of \(printed.pages.count)")}
            pagePicker.selectItem(at:page);pagePicker.controlSize = .small;pagePicker.setAccessibilityLabel("Printed sheet")
            pagePicker.target=self;pagePicker.action=#selector(choosePage);tools.append(pagePicker)
        }else if !printed.hasKnownPages {
            let note=NSTextField(labelWithString:"Sheet breaks unknown")
            note.font = .preferredFont(forTextStyle:.callout);note.textColor = .secondaryLabelColor;tools.append(note)
        }
        locationLabel.font = .preferredFont(forTextStyle:.callout);locationLabel.textColor = .secondaryLabelColor
        locationLabel.lineBreakMode = .byTruncatingMiddle
        tools += [locationLabel,NSView(),patchZoomControls(for:self)]
        let heading=workStack(tools)
        heading.setContentHuggingPriority(.required,for:.vertical)
        let plot=NSView(),top=PatchAxisRuler(chart:self,across:true),side=PatchAxisRuler(chart:self,across:false)
        topRuler=top;sideRuler=side
        for view in [self,top,side]{plot.addSubview(view);view.translatesAutoresizingMaskIntoConstraints=false}
        let topEdge=top.bottomAnchor.constraint(equalTo:topAnchor),sideEdge=side.trailingAnchor.constraint(equalTo:leadingAnchor)
        self.topEdge=topEdge;self.sideEdge=sideEdge
        let sideWidth=min(80,max(22,stepLabelWidth+7))
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo:plot.leadingAnchor,constant:sideWidth),trailingAnchor.constraint(equalTo:plot.trailingAnchor),
            topAnchor.constraint(equalTo:plot.topAnchor,constant:19),bottomAnchor.constraint(equalTo:plot.bottomAnchor),
            topEdge,sideEdge,top.leadingAnchor.constraint(equalTo:leadingAnchor),
            top.trailingAnchor.constraint(equalTo:trailingAnchor),top.heightAnchor.constraint(equalToConstant:19),
            side.topAnchor.constraint(equalTo:topAnchor),side.bottomAnchor.constraint(equalTo:bottomAnchor),side.widthAnchor.constraint(equalToConstant:sideWidth)
        ])
        let group=workStack([heading,plot],vertical:true);group.alignment = .width;group.spacing=4
        let missing=positions.count-rowAt.count
        if missing>0 {
            let note=NSTextField(labelWithString:missing==1 ? "1 patch has no mapped location.":"\(missing) patches have no mapped location.")
            note.font = .preferredFont(forTextStyle:.callout);note.textColor = .secondaryLabelColor;group.addArrangedSubview(note)
        }
        return group
    }
    private func showPage(_ index:Int){
        page=index;pagePicker.selectItem(at:index);hovered=nil;constrainNavigation();refreshLocation();redraw()
    }
    @objc private func choosePage(){
        let index=pagePicker.indexOfSelectedItem
        guard printed.pages.indices.contains(index) else{return}
        showPage(index);fitView()
        if let slot=firstSelectableSlot {onPatch?(slot)}
    }
    var firstSelectableSlot:Int? {
        var first:(pass:Int,step:Int,slot:Int)?
        for (slot,p) in positions.enumerated() {
            guard let p,passes.contains(p.0) else{continue}
            if case .coverage(let read)=display,!read.contains(slot){continue}
            if first.map({(p.0,p.1)<($0.pass,$0.step)}) ?? true {first=(p.0,p.1,slot)}
        }
        return first?.slot
    }
    override var navigationExtent:NSRect? {
        guard let ratio=printed.paperAspect,bounds.width>0,bounds.height>0 else{return bounds}
        let width=min(bounds.width,bounds.height*ratio)
        return CGRect(x:0,y:0,width:width,height:width/ratio)
    }
    override func constrainNavigation(){
        super.constrainNavigation()
        // Pin each ruler once its sheet edge leaves the viewport
        if let sideEdge,sideEdge.constant != max(0,offset.x){sideEdge.constant=max(0,offset.x)}
        if let topEdge,topEdge.constant != max(0,offset.y){topEdge.constant=max(0,offset.y)}
        if hovered != nil{hovered=nil;refreshLocation()}
        redraw()
    }
    private func redraw(){needsDisplay=true;topRuler?.needsDisplay=true;sideRuler?.needsDisplay=true}
    private var cellSize:NSSize {
        let size=navigationExtent?.size ?? .zero
        // Keep strip widths constant on a partial final sheet
        return NSSize(width:size.width/CGFloat(max(1,sheetCapacity)),height:size.height/CGFloat(max(1,printed.stepLabels.count)))
    }
    private func cell(pass:Int,step:Int)->NSRect {
        let size=cellSize
        return NSRect(origin:displayed(NSPoint(x:CGFloat(pass-passes.lowerBound)*size.width,y:CGFloat(step)*size.height)),
                      size:NSSize(width:size.width*zoom,height:size.height*zoom))
    }
    private func slot(at point:NSPoint)->Int? {
        let origin=displayed(.zero),size=cellSize
        guard size.width>0,size.height>0 else{return nil}
        let x=(point.x-origin.x)/(size.width*zoom),y=(point.y-origin.y)/(size.height*zoom)
        guard x>=0,x<CGFloat(passes.count),y>=0,y<CGFloat(printed.stepLabels.count) else{return nil}
        return rowAt[SIMD2(passes.lowerBound+Int(x),Int(y))]
    }
    private func selectable(at point:NSPoint)->Int? {
        guard let slot=slot(at:point) else{return nil}
        if case .coverage(let read)=display,!read.contains(slot) {return nil}
        return slot
    }
    override func pick(at point:NSPoint){if let slot=selectable(at:point){onPatch?(slot)}}
    override func cursor(at point:NSPoint)->NSCursor {
        onPatch != nil && selectable(at:point) != nil ? .pointingHand:super.cursor(at:point)
    }
    override func mouseMoved(with event:NSEvent){
        super.mouseMoved(with:event)
        let slot=slot(at:convert(event.locationInWindow,from:nil))
        if hovered != slot {hovered=slot;refreshLocation()}
    }
    override func mouseExited(with event:NSEvent){super.mouseExited(with:event);hovered=nil;refreshLocation()}
    private func refreshLocation(){
        let slot=hovered ?? selected
        let value:String
        if let slot,positions.indices.contains(slot),let p=positions[slot],passes.contains(p.0){
            value=locations[slot]
            locationLabel.toolTip="Strip \(printed.passLabels[p.0]) · Position \(printed.stepLabels[p.1])"
        }else if let slot,positions.indices.contains(slot),positions[slot]==nil {
            value=locations[slot].isEmpty ? "unmapped":locations[slot]+" · unmapped"
            locationLabel.toolTip="This location could not be placed on the chart."
        }else{value="";locationLabel.toolTip=nil}
        locationLabel.stringValue=value.isEmpty ? "":"Location "+value
        let sheet=printed.hasKnownPages ? "Sheet \(page+1) of \(printed.pages.count). ":""
        setAccessibilityValue([sheet,locationLabel.stringValue,locationLabel.toolTip ?? ""].filter{!$0.isEmpty}.joined(separator:" "))
    }
    override func draw(_ dirtyRect:NSRect) {
        WorkspacePalette.controlCanvas.setFill();dirtyRect.fill()
        for (i,p) in positions.enumerated(){
            guard let p,passes.contains(p.0) else{continue}
            let rect=cell(pass:p.0,step:p.1).insetBy(dx:0.3,dy:0.3)
            guard rect.intersects(dirtyRect) else{continue}
            switch display {
            case .recipes(let colors):(colors[i] ?? .quaternaryLabelColor).setFill()
            case .coverage(let read):(selected==i ? NSColor.systemOrange:read.contains(i) ? NSColor.systemTeal:NSColor.quaternaryLabelColor).setFill()
            }
            rect.fill()
            if selected==i {NSColor.black.setStroke();rect.frame(withWidth:3);NSColor.white.setStroke();rect.frame(withWidth:1)}
        }
    }

    private static let rulerFont=NSFont.monospacedSystemFont(ofSize:10,weight:.regular)
    private static func axisWidth(_ labels:[String])->CGFloat {
        let longest=labels.max{$0.count<$1.count} ?? ""
        return ceil((longest as NSString).size(withAttributes:[.font:Self.rulerFont]).width)
    }
    fileprivate func drawRuler(across:Bool,in box:NSRect) {
        let labels=across ? printed.passLabels:printed.stepLabels
        let range=across ? passes:labels.indices
        guard !range.isEmpty else{return}
        let spacing=(across ? cellSize.width:cellSize.height)*zoom
        guard spacing>0 else{return}
        let origin=across ? offset.x:offset.y,limit=across ? box.width:box.height
        let gap=across ? passLabelWidth+5:14
        let stride=max(1,Int(ceil(min(CGFloat(range.count),gap/spacing))))
        let first=Int(min(CGFloat(range.count),max(0,floor(-origin/spacing))))
        let last=Int(max(-1,min(CGFloat(range.count-1),ceil((limit-origin)/spacing))))
        guard first<=last else{return}
        let selectedPosition=selected.flatMap{positions.indices.contains($0) ? positions[$0]:nil}
        let highlight=selectedPosition.flatMap{passes.contains($0.0) ? (across ? $0.0:$0.1):nil}
        var occupied=CGRect.null
        func tick(_ i:Int,selected:Bool) {
            let center=origin+(CGFloat(i-range.lowerBound)+0.5)*spacing
            guard center>=0,center<=limit else{return}
            let text=labels[i] as NSString
            let attrs:[NSAttributedString.Key:Any]=[.font:Self.rulerFont,.foregroundColor:selected ? NSColor.labelColor:NSColor.secondaryLabelColor]
            let size=text.size(withAttributes:attrs)
            let rect=NSRect(x:across ? min(max(0,center-size.width/2),max(0,box.width-size.width)):box.width-size.width-4,
                            y:across ? box.height-size.height-1:min(max(0,center-size.height/2),max(0,box.height-size.height)),width:size.width,height:size.height)
            guard !rect.intersects(occupied) else{return}
            text.draw(in:rect,withAttributes:attrs)
            if selected{occupied=rect.insetBy(dx:-2,dy:-1)}
        }
        if let highlight,range.contains(highlight){tick(highlight,selected:true)}
        let start=((first+stride-1)/stride)*stride
        if start<=last {for i in Swift.stride(from:start,through:last,by:stride){tick(range.lowerBound+i,selected:false)}}
    }
}

private final class PatchAxisRuler:NSView {
    private weak var chart:ChartCoverage?
    private let across:Bool
    init(chart:ChartCoverage,across:Bool){self.chart=chart;self.across=across;super.init(frame:.zero);setAccessibilityElement(false)}
    required init?(coder:NSCoder){fatalError()}
    override var isFlipped:Bool{true}
    override func hitTest(_ point:NSPoint)->NSView? {nil}
    override func draw(_ dirtyRect:NSRect){chart?.drawRuler(across:across,in:bounds)}
}
