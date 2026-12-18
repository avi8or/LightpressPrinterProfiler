import AppKit
import SwiftUI
import ImageIO

struct PatchStrip:Identifiable {
    let id:Int,name:String,slots:[Int?]
}
struct PatchSheet:Identifiable {
    let id:Int,rows:[PatchStrip]
    let stepLabels:[String],hasKnownPage:Bool,passCapacity:Int
    var paperAspect:CGFloat?,image:CGImage?,patchBounds:CGRect?
    mutating func loadPage(_ url:URL,colors:[Int:NSColor],fullPageGrid:CGRect?) {
        let recipes=rows.map{strip in strip.slots.map{$0.flatMap{colors[$0]}}}
        let page=ScanChartImage.verifiedPage(url,recipes:recipes,capacity:passCapacity,fullPageGrid:fullPageGrid,maxPixels:780)
        image=page?.image;patchBounds=page?.bounds
    }
}
struct PhysicalPatchMap {
    var draftValues:DraftPatchValues?
    var sheets:[PatchSheet]=[], colors:[Int:NSColor]=[:], descriptions:[Int:String]=[:],locations:[Int:String]=[:]
    static func label(sampleID:String,location:String?)->String {
        guard let location,!location.isEmpty else{return "Patch "+sampleID}
        return location+" · patch "+sampleID
    }
    func label(for slot:Int)->String {descriptions[slot] ?? Self.label(sampleID:String(slot+1),location:nil)}
    func colorsInSampleOrder(count:Int)->[NSColor]? {
        guard colors.count==count else{return nil}
        let ordered=(0..<count).compactMap{colors[$0]}
        return ordered.count==count ? ordered:nil
    }
    static func provisional(_ patches:[Patch],steps:Int,capacity:Int)->Self {
        var result=Self()
        let capacity=max(1,capacity),steps=max(1,steps)
        var stripIndex=0
        for first in stride(from:0,to:patches.count,by:capacity) {
            var strips=[PatchStrip]()
            for start in stride(from:first,to:min(patches.count,first+capacity),by:steps) {
                let slots=Array(start..<min(patches.count,first+capacity,start+steps))
                var n=stripIndex+1,letters=""
                while n>0 {n-=1;letters=String(UnicodeScalar(65+n%26)!)+letters;n/=26}
                strips.append(PatchStrip(id:start,name:letters,slots:slots.map(Optional.some)));stripIndex+=1
                for i in slots {result.colors[i]=patches[i].color}
            }
            result.sheets.append(PatchSheet(id:result.sheets.count,rows:strips,stepLabels:[],hasKnownPage:false,passCapacity:1+(capacity-1)/steps))
        }
        return result
    }
    mutating func append(_ table:WorkTable,pageCount:Int=0,bySampleID:Bool,pages:PrintedChartPages?=nil)throws {
        guard let loc=table.fields.firstIndex(of:"SAMPLE_LOC"),let sample=table.fields.firstIndex(of:"SAMPLE_ID"),let rgb=table.indices(rgbFields) else{throw WorkError("This chart lacks the RGB values or locations needed to show printed patches.")}
        let layout=PrintedPatchLayout(table,pageCount:pages?.count ?? pageCount)
        guard layout.positions.count==table.rows.count,layout.positions.allSatisfy({$0 != nil}),!layout.passLabels.isEmpty else{
            throw WorkError("See the RGB table for patch locations. Lightpress couldn’t map the strip labels.")
        }
        var slots=Array(repeating:Array<Int?>(repeating:nil,count:layout.stepLabels.count),count:layout.passLabels.count)
        var patches=[Int:(location:String,label:String,color:NSColor)]()
        for (index,row) in table.rows.enumerated() {
            guard row.count==table.fields.count else{throw WorkError("The chart contains an incomplete patch row.")}
            let slot:Int
            if bySampleID {
                guard let n=Int(row[sample]),n>0 else{throw WorkError("Check the printed patch ID. It must be a positive whole number.")}
                slot=n-1
            }else{slot=index}
            guard patches[slot]==nil,locations[slot]==nil else{throw WorkError("Two patches share the same ID or location. Check the printed chart.")}
            guard let values=table.values(row,rgb) else{throw WorkError("Check the patch’s printer RGB values.")}
            let position=layout.positions[index]!
            slots[position.0][position.1]=slot
            let color=NSColor(srgbRed:values[0]/100,green:values[1]/100,blue:values[2]/100,alpha:1)
            patches[slot]=(row[loc],Self.label(sampleID:row[sample],location:row[loc]),color)
        }
        for (slot,patch) in patches {
            locations[slot]=patch.location;descriptions[slot]=patch.label;colors[slot]=patch.color
        }
        let capacity=layout.pages.map(\.count).max() ?? 0
        let images=pages?.images(for:layout.pages.count)
        var fullPageGrid:CGRect?
        for (index,range) in layout.pages.enumerated() {
            let rows=range.map{i in PatchStrip(id:i,name:layout.passLabels[i],slots:slots[i])}
            var sheet=PatchSheet(id:sheets.count,rows:rows,stepLabels:layout.stepLabels,hasKnownPage:layout.hasKnownPages,passCapacity:capacity,paperAspect:layout.paperAspect)
            if layout.hasKnownPages,let url=images?[index] {
                sheet.loadPage(url,colors:colors,fullPageGrid:fullPageGrid)
                if range.count==capacity,let bounds=sheet.patchBounds {fullPageGrid=bounds}
            }
            sheets.append(sheet)
        }
    }
}
final class PhysicalPatchSelection:ObservableObject {
    @Published var map=PhysicalPatchMap() {didSet{revealSelection()}}
    fileprivate static let overviewKey="patchDesign.showSheet"
    var overview:Bool {
        get {appPreferences.object(forKey:Self.overviewKey) as? Bool ?? true}
        set {appPreferences.set(newValue,forKey:Self.overviewKey)}
    }
    @Published var marked=Set<Int>()
    @Published var replaced=Set<Int>()
    @Published var selected:Int?=0 {didSet{revealSelection()}}
    var selectedLabel:String? {selected.map{map.label(for:$0)}}
    @Published var sheetIndex=0
    @Published var message:String?="Printed locations are unavailable."
    var choose:((Int?)->Void)?
    var spotRead:((Int)->Void)?
    var menu:((Int)->NSMenu?)?

    private func revealSelection(){
        guard let selected else{
            if !map.sheets.indices.contains(sheetIndex) {sheetIndex=0}
            return
        }
        let page=map.sheets.firstIndex{$0.rows.contains{$0.slots.contains(selected)}} ?? 0
        if sheetIndex != page {sheetIndex=page}
    }
}

// Canvas draws every patch in one view, so contextual menus need a separate hit test
private struct PatchMenuSurface:NSViewRepresentable {
    let hit:(CGPoint)->Int?,state:PhysicalPatchSelection
    final class Surface:NSView {
        var hit:((CGPoint)->Int?)?
        weak var state:PhysicalPatchSelection?
        private var area:NSTrackingArea?
        override func updateTrackingAreas(){
            super.updateTrackingAreas()
            if let area{removeTrackingArea(area)}
            let track=NSTrackingArea(rect:.zero,options:[.inVisibleRect,.activeInKeyWindow,.mouseEnteredAndExited,.mouseMoved,.cursorUpdate],owner:self,userInfo:nil)
            addTrackingArea(track);area=track
        }
        override func cursorUpdate(with event:NSEvent){
            (hit?(convert(event.locationInWindow,from:nil)) == nil ? NSCursor.arrow:.pointingHand).set()
        }
        override func mouseEntered(with event:NSEvent){cursorUpdate(with:event)}
        override func mouseMoved(with event:NSEvent){cursorUpdate(with:event)}
        override func mouseExited(with event:NSEvent){NSCursor.arrow.set()}
        override var isFlipped:Bool{true}
        override func hitTest(_ point:NSPoint)->NSView? {
            guard let e=NSApp.currentEvent,e.type == .rightMouseDown || (e.type == .leftMouseDown && e.modifierFlags.contains(.control)) else{return nil}
            return super.hitTest(point)
        }
        override func menu(for event:NSEvent)->NSMenu? {
            guard let slot=hit?(convert(event.locationInWindow,from:nil)) else{return nil}
            if let menu=state?.menu?(slot){return menu}
            let menu=NSMenu()
            if let select=state?.choose {menu.addItem(RowCommand("Select patch"){select(slot)})}
            if let read=state?.spotRead {menu.addItem(RowCommand("Spot read this patch…"){read(slot)})}
            return menu
        }
    }
    func makeNSView(context:Context)->Surface {let view=Surface();view.setAccessibilityElement(false);return view}
    func updateNSView(_ view:Surface,context:Context){view.hit=hit;view.state=state}
}

private extension PatchSheet {
    var displayedSteps:Int {stepLabels.isEmpty ? rows.map{$0.slots.count}.max() ?? 0:stepLabels.count}
}

struct PhysicalPatchView:View {
    @ObservedObject var state:PhysicalPatchSelection
    @AppStorage(PhysicalPatchSelection.overviewKey,store:appPreferences) private var overview=true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var recorded:Bool {!state.map.locations.isEmpty}
    var body:some View {
        GeometryReader {geometry in
            let beside=overview && geometry.size.height<140 && geometry.size.width>=304
            let layout=beside ? AnyLayout(HStackLayout(spacing:8)):AnyLayout(VStackLayout(alignment:.leading,spacing:6))
            let sheet=state.map.sheets.indices.contains(state.sheetIndex) ? state.map.sheets[state.sheetIndex]:nil
            let pass=state.selected.flatMap{slot in sheet?.rows.firstIndex{$0.slots.contains(slot)}}
            layout {
                VStack(alignment:.leading,spacing:beside ? 4:6) {
                    if beside {modePicker;pagePicker}
                    else {
                        ViewThatFits(in:.horizontal) {
                            HStack {modePicker;Spacer(minLength:4);pagePicker}
                            VStack(alignment:.leading,spacing:4) {modePicker;pagePicker}
                        }
                    }
                    if let sheet,recorded {
                        let selection=pass.flatMap{_ in state.selectedLabel} ?? passRange(sheet)
                        Text(overview && sheet.image==nil ? "TI2 layout · \(selection)":selection)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }else{status}
                }
                if let sheet {
                    let step=pass.flatMap{sheet.rows[$0].slots.firstIndex(of:state.selected)}
                    if overview {sheetPreview(sheet,pass:pass,step:step)}
                    else{stripList(sheet,selected:pass.map{sheet.rows[$0].id},step:step)}
                }
            }.padding(8)
        }
    }
    private var modePicker:some View {
        Picker("Patch arrangement",selection:$overview) {
            Text(state.map.sheets.first?.hasKnownPage==false && recorded ? "Locations":"Printed sheet").tag(true)
            Text("Strips").tag(false)
        }.pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
    }
    @ViewBuilder private var pagePicker:some View {
        if recorded,state.map.sheets.count>1 {
            Picker("Sheet",selection:$state.sheetIndex) {
                ForEach(state.map.sheets){sheet in Text("Sheet \(sheet.id+1) of \(state.map.sheets.count)").tag(sheet.id)}
            }.labelsHidden().controlSize(.small).fixedSize()
        }else if let first=state.map.sheets.first,recorded {
            Text(first.hasKnownPage ? "Sheet 1":"All passes").font(.caption).foregroundStyle(.secondary)
        }
    }
    @ViewBuilder private var status:some View {
        if let message=state.message {
            Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }else{
            HStack(spacing:6) {
                if reduceMotion {Image(systemName:"hourglass").accessibilityHidden(true)}else{ProgressView().controlSize(.small)}
                Text("Calculating printed locations…").font(.callout)
            }
        }
    }
    private func passRange(_ sheet:PatchSheet)->String {
        guard let first=sheet.rows.first,let last=sheet.rows.last else{return ""}
        return first.id==last.id ? "Pass \(first.name)" : "Passes \(first.name)–\(last.name)"
    }
    private func stripList(_ sheet:PatchSheet,selected:Int?,step:Int?)->some View {
        ScrollViewReader {proxy in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:3,pinnedViews:[.sectionHeaders]) {
                    Section {
                        ForEach(sheet.rows){strip in
                            HStack(spacing:4) {
                                Text(recorded ? strip.name:"").font(.caption.monospacedDigit()).frame(width:32,alignment:.trailing)
                                GeometryReader {geometry in
                                    let width=geometry.size.width/CGFloat(max(1,sheet.displayedSteps))
                                    Canvas {ctx,size in
                                        for (i,item) in strip.slots.enumerated() {
                                            guard let slot=item,let color=state.map.colors[slot] else{continue}
                                            let rect=CGRect(x:CGFloat(i)*width+0.5,y:1,width:max(1,width-1),height:size.height-2)
                                            ctx.fill(Path(rect),with:.color(Color(nsColor:color)))
                                            if state.replaced.contains(slot) {markReplacement(rect,in:ctx)}
                                            if slot==state.selected || state.marked.contains(slot) {outline(rect,in:ctx)}
                                        }
                                    }.contentShape(Rectangle()).onTapGesture{point in
                                        let i=Int(point.x/max(0.01,width))
                                        state.choose?(strip.slots.indices.contains(i) ? strip.slots[i]:nil)
                                    }.overlay {if state.spotRead != nil || state.choose != nil {
                                        PatchMenuSurface(hit:{point in
                                            let i=Int(point.x/max(0.01,width));return strip.slots.indices.contains(i) ? strip.slots[i]:nil
                                        },state:state)
                                    }}
                                }
                            }.frame(height:22).id(strip.id)
                            .accessibilityElement(children:.ignore)
                            .accessibilityLabel(recorded ? "Pass \(strip.name)":"Provisional pass")
                            .accessibilityValue(strip.id==selected ? state.selectedLabel ?? "":"")
                            .accessibilityAdjustableAction{adjust($0,slots:strip.slots.compactMap{$0})}
                            .accessibilityActions {
                                if strip.id==selected,let slot=state.selected {Button("Spot read selected patch"){state.spotRead?(slot)}}
                            }
                        }
                    } header: {
                        if recorded {
                            Canvas{ctx,size in
                                let width=size.width/CGFloat(max(1,sheet.stepLabels.count))
                                axis(sheet.stepLabels,cell:width,minSpacing:28,selected:step){i,text in
                                    ctx.draw(text,at:CGPoint(x:(CGFloat(i)+0.5)*width,y:size.height/2))
                                }
                            }.padding(.leading,36).frame(height:16).background(.background).accessibilityHidden(true)
                        }
                    }
                }
            }.onAppear{if let selected {proxy.scrollTo(selected,anchor:.center)}}
            .onChange(of:state.selected){_,_ in if let selected {proxy.scrollTo(selected,anchor:.center)}}
        }
    }
    private func axis(_ labels:[String],cell:CGFloat,minSpacing:CGFloat,selected:Int?,draw:(Int,Text)->Void){
        guard cell>0,!labels.isEmpty else{return}
        let strideBy=max(1,Int(ceil(minSpacing/cell)))
        for i in stride(from:0,to:labels.count,by:strideBy) where selected.map({abs($0-i)>=strideBy}) ?? true {
            draw(i,Text(labels[i]).font(.caption2.monospacedDigit()).foregroundStyle(.secondary))
        }
        if let selected,labels.indices.contains(selected){draw(selected,Text(labels[selected]).font(.caption2.bold()).foregroundStyle(.primary))}
    }
    private func markReplacement(_ rect:CGRect,in ctx:GraphicsContext) {
        let side=min(10,min(rect.width,rect.height)*0.48)
        guard side>=3 else{return}
        var corner=Path()
        corner.move(to:CGPoint(x:rect.maxX-side,y:rect.minY))
        corner.addLine(to:CGPoint(x:rect.maxX,y:rect.minY))
        corner.addLine(to:CGPoint(x:rect.maxX,y:rect.minY+side))
        corner.closeSubpath()
        ctx.fill(corner,with:.color(.orange))
        ctx.stroke(corner,with:.color(.white),lineWidth:0.6)
    }
    private func outline(_ rect:CGRect,in ctx:GraphicsContext){
        ctx.stroke(Path(rect),with:.color(.black),lineWidth:3)
        ctx.stroke(Path(rect),with:.color(.white),lineWidth:1)
    }
    private func sheetPreview(_ sheet:PatchSheet,pass:Int?,step:Int?)->some View {
        GeometryReader {geo in
            let passes=sheet.image==nil ? sheet.passCapacity:sheet.rows.count,steps=sheet.displayedSteps
            let labels=recorded && geo.size.height>=90 && (sheet.image==nil || sheet.patchBounds != nil)
            let left:CGFloat=labels ? 32:0,top:CGFloat=labels ? 18:0
            let available=CGSize(width:max(0,geo.size.width-left),height:max(0,geo.size.height-top))
            let ratio=sheet.image.map{CGFloat($0.width)/CGFloat($0.height)} ?? sheet.paperAspect ?? CGFloat(max(1,passes))/CGFloat(max(1,steps))
            let width=min(available.width,available.height*ratio),height=width/ratio
            let paper=CGRect(x:left+(available.width-width)/2,y:top+(available.height-height)/2,width:width,height:height)
            let area=sheet.patchBounds ?? CGRect(x:0,y:0,width:1,height:1)
            let grid=CGRect(x:paper.minX+area.minX*width,y:paper.minY+area.minY*height,width:area.width*width,height:area.height*height)
            let dx=grid.width/CGFloat(max(1,passes)),dy=grid.height/CGFloat(max(1,steps))
            Canvas {ctx,_ in
                if let image=sheet.image {ctx.draw(Image(decorative:image,scale:1),in:paper)}
                guard dx>0,dy>0,sheet.image==nil || sheet.patchBounds != nil else{return}
                if labels {
                    axis(sheet.rows.map(\.name),cell:dx,minSpacing:28,selected:pass){i,text in
                        ctx.draw(text,at:CGPoint(x:grid.minX+(CGFloat(i)+0.5)*dx,y:paper.minY-8))
                    }
                    axis(sheet.stepLabels,cell:dy,minSpacing:15,selected:step){i,text in
                        ctx.draw(text,at:CGPoint(x:paper.minX-4,y:grid.minY+(CGFloat(i)+0.5)*dy),anchor:.trailing)
                    }
                }
                if sheet.image==nil {
                    for (column,strip) in sheet.rows.enumerated() {
                        for (row,item) in strip.slots.enumerated() {
                            guard let slot=item,let color=state.map.colors[slot] else{continue}
                            let rect=CGRect(x:grid.minX+CGFloat(column)*dx,y:grid.minY+CGFloat(row)*dy,width:dx,height:dy)
                            ctx.fill(Path(rect.insetBy(dx:0.25,dy:0.25)),with:.color(Color(nsColor:color)))
                        }
                    }
                }
                if !state.marked.isEmpty || !state.replaced.isEmpty {
                    for (column,strip) in sheet.rows.enumerated() {
                        for (row,item) in strip.slots.enumerated() {
                            guard let item else{continue}
                            let rect=CGRect(x:grid.minX+CGFloat(column)*dx,y:grid.minY+CGFloat(row)*dy,width:dx,height:dy)
                            if state.replaced.contains(item) {markReplacement(rect,in:ctx)}
                            if state.marked.contains(item) {outline(rect,in:ctx)}
                        }
                    }
                }
                if let pass,let step {
                    outline(CGRect(x:grid.minX+CGFloat(pass)*dx,y:grid.minY+CGFloat(step)*dy,width:dx,height:dy),in:ctx)
                }
            }.contentShape(Rectangle()).onTapGesture{point in
                guard grid.contains(point),dx>0,dy>0,sheet.image==nil || sheet.patchBounds != nil else{state.choose?(nil);return}
                let pass=Int((point.x-grid.minX)/dx),step=Int((point.y-grid.minY)/dy)
                state.choose?(sheet.rows.indices.contains(pass) && sheet.rows[pass].slots.indices.contains(step) ? sheet.rows[pass].slots[step]:nil)
            }.overlay {if state.spotRead != nil || state.choose != nil {
                PatchMenuSurface(hit:{point in
                    guard grid.contains(point),dx>0,dy>0,sheet.image==nil || sheet.patchBounds != nil else{return nil}
                    let pass=Int((point.x-grid.minX)/dx),step=Int((point.y-grid.minY)/dy)
                    return sheet.rows.indices.contains(pass) && sheet.rows[pass].slots.indices.contains(step) ? sheet.rows[pass].slots[step]:nil
                },state:state)
            }}
        }.accessibilityElement(children:.ignore)
        .accessibilityLabel(!recorded ? "Provisional patch layout":sheet.hasKnownPage ? "Printed sheet \(sheet.id+1)":"Recorded patch locations")
        .accessibilityValue(pass.flatMap{_ in state.selectedLabel} ?? passRange(sheet))
        .accessibilityAdjustableAction{adjust($0,slots:sheet.rows.flatMap{$0.slots.compactMap{$0}})}
        .accessibilityActions {
            if pass != nil,let slot=state.selected {Button("Spot read selected patch"){state.spotRead?(slot)}}
        }
    }
    private func adjust(_ direction:AccessibilityAdjustmentDirection,slots:[Int]){
        guard !slots.isEmpty else{return}
        let index=state.selected.flatMap{slots.firstIndex(of:$0)} ?? (direction == .increment ? -1:slots.count)
        state.choose?(slots[max(0,min(slots.count-1,index+(direction == .increment ? 1:-1)))])
    }
}
func patchMapView(_ state:PhysicalPatchSelection)->NSView {
    let view=NSHostingView(rootView:PhysicalPatchView(state:state));view.sizingOptions=[];return view
}
