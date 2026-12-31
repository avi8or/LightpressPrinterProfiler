import AppKit
import UniformTypeIdentifiers

extension SpotReadState {
    fileprivate static let includeReadingHint="Select a reading in the Use column to include it in the average."
    struct Display:Equatable {
        var tone=ScanProgress.Tone.accent,title="",hint="",values=""
        var warning="",inclusion="",details=""
        var earlier:Lab?,now:Lab?
        var referenceLabel="Baseline reading",white="D50"
        var primary="Read",primaryEnabled=true
    }
    private static func figures(_ label:String,_ values:[Double])->String {
        let chromaticity=label=="Yxy" || label=="Yuv"
        return label.padding(toLength:max(8,label.count),withPad:" ",startingAt:0)+values.enumerated().map{index,value in
            String(format:chromaticity && index>0 ? " %6.4f":" %6.1f",value)
        }.joined()
    }
    /// `requested` describes the next connection and can differ from the active condition
    func display(requested:String,options:SpotOptions=SpotOptions())->Display {
        var shown=Display()
        let compares=options.basis==SpotOptions().basis
        func result(_ sample:SpotSample) {
            let used=sample.used.count,left=sample.readings.count-used
            shown.inclusion="\(used) of \(sample.readings.count) included"+(left>0 ? " · \(left) excluded":"")
            guard let lab=sample.lab else{
                shown.title=sample.name+": all readings excluded"
                shown.hint=Self.includeReadingHint;return
            }
            shown.now=lab;shown.earlier=sample.patch?.lab
            shown.white=sample.used.first?.labWhite ?? ""
            var notes=[String]()
            if let patch=sample.patch,let difference=sample.difference {
                shown.title=String(format:"%@ differs by %.1f ΔE00",patch.name,difference)
                let chroma=hypot(lab.a,lab.b)-hypot(patch.lab.a,patch.lab.b)
                // Suppress negative zero at the displayed precision
                func signed(_ value:Double)->String {abs(value)<0.05 ? "0.0":String(format:"%+.1f",value)}
                let side=patch.label
                shown.referenceLabel=patch.description
                shown.hint=side+" on the left, measured on the right. L* "+signed(lab.l-patch.lab.l)+", chroma "+signed(chroma)+"."
                let earlier=sample.readings.last?.referenceCondition ?? patch.condition
                notes.append(patch.description+" · "+(sample.readings.last?.referenceName ?? sample.name)+" · "+patch.name)
                if let earlier {notes.append((patch.suppliedByArtist==true ? "Artist’s condition · ":"Reference condition · ")+earlier)}
                let read=sample.readings.last?.condition,across=earlier.flatMap{was in read.flatMap{$0==was ? nil:(was:was,now:$0)}}
                let short=across.flatMap{$0.was.count<=4 && $0.now.count<=4 ? $0:nil}
                let measured="Measured".padding(toLength:max(8,side.count),withPad:" ",startingAt:0)
                shown.values=Self.figures(side,[patch.lab.l,patch.lab.a,patch.lab.b])+(short.map{"  "+$0.was} ?? "")+"\n"+Self.figures(measured,[lab.l,lab.a,lab.b])+(short.map{"  "+$0.now} ?? "")
            }else{
                shown.title=used>1 ? "\(sample.name): average of \(used)":sample.name
                var hue=atan2(lab.b,lab.a)*180 / .pi;if hue<0 {hue+=360}
                shown.values=Self.figures("L*a*b*",[lab.l,lab.a,lab.b])+"\n"+Self.figures("L C h",[lab.l,hypot(lab.a,lab.b),hue])
                if used==1,let reading=sample.used.first {
                    shown.values+="\n"+Self.figures("XYZ",reading.xyz)
                    if let space=reading.reportedSpace,let values=reading.reportedCoordinates {shown.values+="\n"+Self.figures(space,values)}
                }
            }
            if !["D50","D65"].contains(shown.white) {shown.warning="Preview unavailable for this Lab reference white."}
            if let first=sample.used.first {notes.append("Measured · "+first.condition+" · "+first.basis)}
            if sample.used.contains(where:{$0.simulatedReference==true}) {notes.append("Simulated baseline.")}
            if let first=sample.used.first,let white=first.paperWhite {notes.append("Brightener compensation · "+white+" · "+(first.fwaIlluminant ?? "illuminant unknown"))}
            if let spread=sample.spread {notes.append(String(format:"Spread · %.1f ΔE00 on average, %.1f maximum.",spread.average,spread.most))}
            if sample.patch==nil,sample.readings.count<perSample {shown.hint="\(sample.readings.count) of \(perSample) readings. Read again to continue."}
            shown.details=notes.joined(separator:"\n")
        }
        func ask() {
            let otherReference=last.map{reading in reading.reference != nil && reference?.contains(reading)==false} ?? false
            if compares,let target,last?.patch != target || otherReference {
                shown.title=(target.wanted ? "Read a spot to compare with ":"Read patch ")+target.name;shown.earlier=target.lab;shown.referenceLabel=target.description
                shown.hint=String(format:"%@ L* %.1f  a* %.1f  b* %.1f.",target.wanted ? "Wanted:":target.label,target.lab.l,target.lab.a,target.lab.b)
            }else if let last,last.basis==options.basis && !otherReference,let sample=current {result(sample)}
            else {
                shown.title=reference==nil || !compares ? "Read a color":reference?.wanted==true ? "Select a wanted color":"Select a patch to measure"
                shown.hint=(options.reflective && simulated==nil ? "Hold the instrument flat on the spot. ":"")+"Press Space, click “Read”, or use the instrument button if available."
            }
        }
        switch waiting {
        case .disconnected:
            shown.primary="Connect"
            if last?.used==false,let sample=current,sample.used.isEmpty {
                result(sample)
            }else{
                shown.title="Connect an instrument"
                shown.hint=options.usesMCondition ? "Check the measurement condition, then click “Connect”.":"Click “Connect” to use \(options.measurementCondition(requested))."
            }
        case .working:
            shown.primaryEnabled=false
            if !heard && readings.isEmpty {shown.title="Connecting to the instrument…"} else {ask()}
        case .instrumentCalibration(let instruction):
            shown.title="Calibrate with the instrument button";shown.hint=instruction+"."
            shown.primary="Calibrating";shown.primaryEnabled=false
        case .whiteReference:
            shown.title="Measure the white reference";shown.primary="Read White"
            shown.hint="Place the instrument on the white reference for this measurement. Press Space or use the instrument button."
        case .calibrate(let instruction):
            shown.primary="Continue"
            if instruction.contains("white reference") {
                shown.title="Place the instrument on its white tile"
                let serial=instruction.range(of:"S/N ").map{"Tile S/N "+instruction[$0.upperBound...].prefix{!$0.isWhitespace && $0 != ","}+". "} ?? ""
                shown.hint=serial+"Then choose “Continue”."
            }else{shown.title="Calibrate the instrument";shown.hint=instruction+". Then choose “Continue”."}
        case .ready:
            if options.usesMCondition,requested != condition {
                shown.tone = .warning;shown.primary="Reconnect";shown.title="Reconnect to use \(requested)?"
                shown.hint="Reconnect and calibrate again. Earlier readings keep their original conditions."
            }else if let warning {shown.title=warning.guidance.title;shown.hint=warning.guidance.advice;shown.tone = .warning}
            else{ask()}
        case .problem(let problem):
            let words=problem.guidance
            shown.primary=problem == .needsCalibration ? "Continue":"Retry";shown.tone = .danger;shown.title=words.title;shown.hint=words.advice
        case .unknown(let question):
            shown.tone = .warning;shown.primaryEnabled=false
            shown.title="Instrument response needed";shown.hint=question
            if waiting.response == .stored {
                shown.primary="Use Saved Readings";shown.primaryEnabled=true;shown.title=question;shown.hint="Import the readings on the instrument, or skip them to start a new sample."
            }else if waiting.response == .file {
                shown.primary="Choose File…";shown.primaryEnabled=true
                shown.title="Save the last spectrum";shown.hint="Choose a name and location for the spectrum file."
            }
        }
        if emissionFilterFailed,waiting == .ready || waiting == .whiteReference {
            shown.tone = .warning
            shown.warning="The emission filter failed. Readings will omit that correction."+(shown.warning.isEmpty ? "":" "+shown.warning)
        }
        return shown
    }
    var summary:String {
        guard !readings.isEmpty else{return photometry.isEmpty ? "No readings yet.":(photometry.count==1 ? "1 luminance reading":"\(photometry.count) luminance readings")}
        let combined=photometry.isEmpty ? "":"\(observationCount) readings · \(photometry.count) luminance only · "
        if let comparison {
            let checked=checkedPatches(in:samples),colours=checked.filter{$0.patch.wanted}.count,patches=checked.count-colours
            let counted=[patches==0 ? nil:patches==1 ? "1 patch":"\(patches) patches",colours==0 ? nil:colours==1 ? "1 color":"\(colours) colors"].compactMap{$0}.joined(separator:" and ")
            let compared=samples.filter{$0.patch != nil && !$0.used.isEmpty}
            let detail=compared.count>checked.count ? " across \(compared.count) samples":""
            var line=String(format:"%@ checked%@ · average %.1f ΔE00 · largest %.1f (%@)",counted,detail,comparison.mean,comparison.largest.value,comparison.largest.name)
            // A chart’s repeat spread only describes comparisons against that chart
            if let reference,let spread=reference.repeatSpread,compared.allSatisfy({$0.readings.first.map(reference.contains)==true && $0.readings.first?.simulated==false}) {line+=String(format:" · repeat variation on this chart %.1f ΔE00",spread)}
            if compared.contains(where:{$0.used.contains(where:{$0.simulatedReference==true})}) {line+=" · simulated baseline"}
            if compared.contains(where:{$0.used.contains(where:\.simulated)}) {line+=" · simulated readings"}
            return combined+line
        }
        let count=samples.count,left=readings.filter{!$0.used}.count
        let countLabel=photometry.isEmpty ? (count==1 ? "1 sample":"\(count) samples")+" · "+(readings.count==1 ? "1 reading":"\(readings.count) readings kept"):
            combined+(count==1 ? "1 color sample":"\(count) color samples")
        return countLabel+(left>0 ? " · \(left) left out of averages":"")
    }
}

final class SpotSwatchView:NSView {
    private var earlier:Lab?,now:Lab?,tone=NSColor.controlAccentColor,white="D50"
    static func color(_ lab:Lab?,white:String="D50")->NSColor? {
        guard let lab,white=="D50" || white=="D65" else{return nil}
        return TableColorSpace.lab(white=="D65" ? .d65:.d50).color([lab.l,lab.a,lab.b])
    }
    override func draw(_ dirtyRect:NSRect) {
        let frame=bounds.insetBy(dx:0.5,dy:0.5),shape=NSBezierPath(roundedRect:frame,xRadius:10,yRadius:10)
        NSGraphicsContext.saveGraphicsState();shape.addClip()
        let halves=[Self.color(earlier),Self.color(now,white:white)]
        if earlier==nil,let only=halves[1] {only.setFill();bounds.fill()}
        else if earlier != nil {
            for (index,color) in halves.enumerated() {
                (color ?? .quaternaryLabelColor).setFill()
                NSRect(x:bounds.minX+CGFloat(index)*bounds.width/2,y:bounds.minY,width:bounds.width/2,height:bounds.height).fill()
            }
        }else if let image=NSImage(systemSymbolName:"scope",accessibilityDescription:nil)?.withSymbolConfiguration(.init(pointSize:44,weight:.regular).applying(.init(paletteColors:[tone]))) {
            image.draw(in:NSRect(x:bounds.midX-image.size.width/2,y:bounds.midY-image.size.height/2,width:image.size.width,height:image.size.height))
        }
        NSGraphicsContext.restoreGraphicsState()
        NSColor.separatorColor.setStroke();shape.lineWidth=1;shape.stroke()
    }
    func show(earlier:Lab?,now:Lab?,tone:NSColor,referenceLabel left:String,white:String="D50") {
        self.earlier=earlier;self.now=now;self.tone=tone;self.white=white;needsDisplay=true
        setAccessibilityElement(true);setAccessibilityRole(.image)
        setAccessibilityLabel(now==nil ? (earlier==nil ? "No color read":left):!["D50","D65"].contains(white) ? "Color preview unavailable":earlier==nil ? "Color read":left+" and color read")
    }
}

final class SpotChartView:NSView {
    private(set) var rows=[(name:String,patches:[SpotReference.Patch])]()
    private(set) var frames=[String:NSRect]()
    var selected:String? {didSet {needsDisplay=true}}
    var done=Set<String>() {didSet {needsDisplay=true}}
    var onPick:((SpotReference.Patch)->Void)?
    /// Restores page shortcuts after selecting a patch
    weak var keys:NSView?
    override var isFlipped:Bool{true}
    private let gutter:CGFloat=30,cell:CGFloat=20
    private var printedSteps=[String:Int]()
    var inSourceOrder:Bool {!listed && !rows.isEmpty && printedSteps.isEmpty}
    private var listed=false
    private final class PatchElement:NSAccessibilityElement {
        weak var chart:SpotChartView?
        var patch:SpotReference.Patch?
        override func accessibilityFrame()->NSRect {
            guard let chart,let patch,let frame=chart.frames[patch.name],let window=chart.window else{return .zero}
            return window.convertToScreen(chart.convert(frame,to:nil))
        }
        override func accessibilityLabel()->String? {
            guard let chart,let patch else{return nil}
            let name=patch.wanted ? patch.name:"Patch "+patch.name
            return String(format:"%@, %@ L* %.1f, a* %.1f, b* %.1f",name,patch.label.lowercased(),patch.lab.l,patch.lab.a,patch.lab.b)+(patch.condition.map{(patch.suppliedByArtist==true ? ", supplied by artist as ":", read as ")+$0} ?? "")+(patch.place.map{", patch "+$0} ?? "")+(chart.done.contains(patch.name) ? ", read":"")
        }
        override func isAccessibilitySelected()->Bool {chart != nil && chart?.selected==patch?.name}
        override func accessibilityPerformPress()->Bool {
            guard let chart,let patch else{return false}
            chart.onPick?(patch);return true
        }
    }
    private var elements=[NSAccessibilityElement]()
    override func accessibilityChildren()->[Any]? {elements}
    func neighbour(of name:String?,across:Int,down:Int)->SpotReference.Patch? {
        guard let name,let strip=rows.firstIndex(where:{$0.patches.contains{$0.name==name}}),let place=rows[strip].patches.firstIndex(where:{$0.name==name}) else{return rows.first?.patches.first}
        let row=rows[min(rows.count-1,max(0,strip+down))].patches
        if down != 0,let step=printedSteps[name] {
            return row.min{abs(printedSteps[$0.name]!-step)<abs(printedSteps[$1.name]!-step)}
        }
        return row[min(row.count-1,max(0,place+across))]
    }
    func reveal(_ name:String) {if let frame=frames[name] {scrollToVisible(frame.insetBy(dx:-4,dy:-4))}}

    func show(_ reference:SpotReference?) {
        rows=[];printedSteps=[:];listed=reference?.wanted==true
        let patches=reference?.patches ?? []
        if listed {rows=patches.map{("",[$0])}}
        else if let layout=reference?.printedLayout,layout.positions.count==patches.count,layout.positions.allSatisfy({$0 != nil}) {
            let strips=Dictionary(grouping:patches.indices){layout.positions[$0]!.0}
            for pass in strips.keys.sorted() {
                let indices=strips[pass]!.sorted{layout.positions[$0]!.1<layout.positions[$1]!.1}
                rows.append((layout.passLabels[pass],indices.map{patches[$0]}))
                for i in indices {printedSteps[patches[i].name]=layout.positions[i]!.1}
            }
        }else{
            // Keep file order when any patch position is ambiguous
            for (index,patch) in patches.enumerated() {
                if index%20==0 {rows.append(("",[patch]))} else {rows[rows.count-1].patches.append(patch)}
            }
        }
        selected=nil;done=[];needsLayout=true;needsDisplay=true
        setAccessibilityElement(true);setAccessibilityRole(.group)
        setAccessibilityLabel(reference.map{listed ? $0.name:"Chart of "+$0.name} ?? "Chart")
        elements=rows.flatMap(\.patches).map{patch in
            let element=PatchElement();element.chart=self;element.patch=patch
            element.setAccessibilityRole(.button);element.setAccessibilityParent(self)
            return element
        }
    }
    func layout(width:CGFloat) {
        let count=printedSteps.values.max().map{$0+1} ?? rows.map(\.patches.count).max() ?? 1
        let columns=CGFloat(max(1,count)),step=min(28,max(8,(width-gutter-12)/columns))
        frames=[:]
        for (r,row) in rows.enumerated() {
            for (c,patch) in row.patches.enumerated() {
                let column=printedSteps[patch.name] ?? c
                frames[patch.name]=NSRect(x:(listed ? 6:gutter)+CGFloat(column)*step,y:6+CGFloat(r)*cell,width:step-2,height:cell-2)
            }
        }
        setFrameSize(NSSize(width:max(width,(listed ? 6:gutter)+columns*step+12),height:12+CGFloat(rows.count)*cell))
        window?.invalidateCursorRects(for:self)
    }
    private func hitRect(_ frame:NSRect)->NSRect {
        listed ? NSRect(x:0,y:frame.minY,width:bounds.width,height:frame.height):frame
    }
    override func resetCursorRects(){
        for frame in frames.values where frame.intersects(visibleRect) {addCursorRect(hitRect(frame).intersection(visibleRect),cursor:.pointingHand)}
    }
    func patch(at point:NSPoint)->SpotReference.Patch? {
        rows.lazy.flatMap(\.patches).first{frames[$0.name].map(hitRect)?.contains(point)==true}
    }
    func copyLab(_ patch:SpotReference.Patch) {
        let board=NSPasteboard.general
        board.clearContents()
        board.setString("\(patch.lab.l)\t\(patch.lab.a)\t\(patch.lab.b)",forType:.string)
    }
    override func menu(for event:NSEvent)->NSMenu? {
        guard let patch=patch(at:convert(event.locationInWindow,from:nil)) else{return nil}
        let menu=NSMenu()
        menu.addItem(RowCommand("Select "+patch.name){[weak self] in self?.onPick?(patch)})
        menu.addItem(RowCommand("Copy Lab Values"){[weak self] in self?.copyLab(patch)})
        return menu
    }
    override func mouseDown(with event:NSEvent) {
        if event.modifierFlags.contains(.control) {
            if let menu=menu(for:event){NSMenu.popUpContextMenu(menu,with:event,for:self)}
            return
        }
        if let patch=patch(at:convert(event.locationInWindow,from:nil)) {onPick?(patch)}
        if let keys {window?.makeFirstResponder(keys)}
    }
    override func draw(_ dirtyRect:NSRect) {
        let names:[NSAttributedString.Key:Any]=[.font:NSFont.systemFont(ofSize:11),.foregroundColor:NSColor.secondaryLabelColor]
        for (r,row) in rows.enumerated() {
            let y=6+CGFloat(r)*cell
            guard dirtyRect.intersects(NSRect(x:0,y:y,width:bounds.width,height:cell)) else{continue}
            (row.name as NSString).draw(at:NSPoint(x:4,y:y+2),withAttributes:names)
            for patch in row.patches {
                guard let frame=frames[patch.name] else{continue}
                (TableColorSpace.lab(.d50).color([patch.lab.l,patch.lab.a,patch.lab.b]) ?? .quaternaryLabelColor).setFill();frame.fill()
                if done.contains(patch.name) {
                    let mark=NSAttributedString(string:"✓",attributes:[.font:NSFont.systemFont(ofSize:11,weight:.bold),.foregroundColor:patch.lab.l>55 ? NSColor.black:NSColor.white])
                    mark.draw(at:NSPoint(x:frame.midX-mark.size().width/2,y:frame.midY-mark.size().height/2))
                }
                if listed {
                    let words=NSMutableAttributedString(string:patch.name+"   ",attributes:[.font:NSFont.systemFont(ofSize:12),.foregroundColor:NSColor.labelColor])
                    words.append(NSAttributedString(string:String(format:"L* %.1f  a* %.1f  b* %.1f",patch.lab.l,patch.lab.a,patch.lab.b)+(patch.condition.map{(patch.suppliedByArtist==true ? "  ·  supplied by artist as ":"  ·  read as ")+$0} ?? "")+(patch.place.map{"  ·  patch "+$0} ?? ""),attributes:names))
                    words.draw(at:NSPoint(x:frame.maxX+8,y:y+1))
                }
            }
        }
        if let selected,let frame=frames[selected] {
            let ring=NSBezierPath(rect:frame.insetBy(dx:-2,dy:-2));ring.lineWidth=2.5
            NSColor.controlAccentColor.setStroke();ring.stroke()
        }
    }
}

final class SpotReadPage:NSObject,NSTableViewDataSource,NSTableViewDelegate {
    static let unrecordedCondition="The baseline has no recorded measurement condition. Different lighting can affect the comparison."
    typealias Source=(name:String,id:UUID,load:()throws->SpotReference)
    /// The operator must select one of several project baselines
    struct Undecided:Error {let message:String,sets:[Source];var choosingProject=false}
    let view=ScanPageView()
    let swatch=SpotSwatchView(),title=NSTextField(wrappingLabelWithString:""),hint=NSTextField(wrappingLabelWithString:""),values=label("",13)
    let inclusion=label("",12),readingWarning=NSTextField(wrappingLabelWithString:"")
    private let detailPanel=NSPopover()
    private lazy var readingDetails:WorkButton=WorkButton("Reading Details"){[weak self] in
        guard let self else{return}
        if detailPanel.isShown {detailPanel.close();return}
        let body=NSTextField(wrappingLabelWithString:readingDetails.toolTip ?? "")
        body.font = .preferredFont(forTextStyle:.body)
        body.preferredMaxLayoutWidth=340;body.widthAnchor.constraint(equalToConstant:340).isActive=true
        let heading=inspectorHeading("Reading Details")
        heading.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title3).pointSize,weight:.semibold)
        body.isSelectable=true
        detailPanel.setPaddedContent(workStack([heading,body],vertical:true),width:340,on:view.window?.screen)
        detailPanel.behavior = .transient;detailPanel.show(relativeTo:readingDetails.bounds,of:readingDetails,preferredEdge:.maxY)
    }
    let chartView=SpotChartView(),chartScroll=NSScrollView(),chartNote=label("",12),table=SortableDataTable(),result=label("",13)
    private lazy var copyLab=WorkButton("Copy Lab Values"){[weak self] in
        if let self,let patch=state.target {chartView.copyLab(patch)}
    }
    let referenceMenu=WrappingPopUpButton(),referenceNote=label("",12)
    private lazy var revealReference=WorkButton("Show in Finder"){[weak self] in
        if let url=self?.state.reference?.fileURL {NSWorkspace.shared.activateFileViewerSelecting([url])}
    }
    let brighteners=SpotChoices("Optical brighteners",SpotSurface.Brighteners.allCases.map(\.title),selected:SpotSurface.Brighteners.unsure.rawValue)
    let texture=SpotChoices("Texture",SpotSurface.Texture.allCases.map(\.title),selected:SpotSurface.Texture.smooth.rawValue)
    let conditionMenu=NSPopUpButton(frame:.zero,pullsDown:false),perSampleMenu=NSPopUpButton(frame:.zero,pullsDown:false)
    let conditionNote=NSTextField(wrappingLabelWithString:""),averagingNote=NSTextField(wrappingLabelWithString:""),instrumentNote=NSTextField(wrappingLabelWithString:"")
    let console=InstrumentConsole(windowTitle:"Spot Read Console")
    private(set) lazy var primary=WorkButton("Connect"){[weak self] in self?.runPrimary()}
    private lazy var localPrimary=WorkButton("Connect"){[weak self] in self?.runPrimary()}
    private let shortcut=label("or press Space",12)
    private lazy var localCalibrate=WorkButton("Calibrate instrument"){[weak self] in self?.session?.calibrate()}
    private(set) lazy var calibrate=WorkButton("Calibrate"){[weak self] in self?.session?.calibrate()}
    private(set) lazy var newSample=WorkButton("New Sample"){[weak self] in self?.change{$0.newSample()}}
    private(set) lazy var export=WorkButton("Export…"){[weak self] in self?.askExport()}
    private(set) lazy var saveCheck=WorkButton("Save to Project"){[weak self] in self?.saveToProject()}
    private(set) lazy var disconnect=WorkButton("Disconnect"){[weak self] in self?.endSession()}
    private(set) lazy var closest=WorkButton("Assign Last Color Reading…"){[weak self] in
        guard let self else{return}
        if state.reference?.readOnlyComparison==true {compareToPatch()}
        else {confirmAssignment()}
    }
    private lazy var clearPatch=WorkButton("Clear Patch Selection"){[weak self] in self?.change{$0.target=nil}}
    private var averagingField:NSView?
    private(set) lazy var addWanted=WorkButton("Add Wanted Color…"){[weak self] in self?.askWanted()}
    private(set) lazy var editWanted=WorkButton("Edit Wanted Color…"){[weak self] in self?.askWanted(editing:true)}
    private(set) lazy var newChart=WorkButton("New Chart from Wanted Colors…"){[weak self] in self?.askChart()}
    let chartBox=NSView()
    private var chartHeight:NSLayoutConstraint!,chartMost:NSLayoutConstraint!,chartLeast:NSLayoutConstraint!
    private var settingsWidth:NSLayoutConstraint!
    // Keep the first setting visible when the panel overflows
    private final class TopClipView:NSClipView {override var isFlipped:Bool{true}}

    private(set) var session:SpotReadSession?
    private var idle=SpotReadState()
    var state:SpotReadState {session?.state ?? idle}
    private(set) var surface=SpotSurface()
    private var preferredCondition="M1"
    private var pendingPolarisation:Bool? {
        guard let session,session.options.values["-c"]==options.values["-c"] else{return nil}
        return session.state.polarised
    }
    var requested:String {
        knownReader?.spotCondition(preferredCondition,manual:manualCondition,polarised:pendingPolarisation) ?? preferredCondition
    }
    private var manualCondition:String?,manualCount=false
    var simulated:SimulatedInstrument? {didSet {instrumentSettingsChanged()}}
    /// Test executable treated as physical input by the measurement model
    var instrument:URL?
    let notice=SimulationNotice()
    var sources:()->[Source]={[]}
    var charts:()->[Source]={[]}
    /// Port label from Settings, or nil for spotread’s default
    var selectedPort:()->String?={nil}
    var discover:((Bool,@escaping InstrumentDiscovery.Reply)->Void)?
    private var checking=false,lookup=UUID()
    private var lastDevice:(tool:URL,port:String?)?
    private var knownReader:InstrumentCapabilities?
    func instrumentSettingsChanged(){
        lookup=UUID();checking=false;lastDevice=nil
        knownReader=simulated != nil || selectedPort() != nil ? InstrumentCapabilities(device:selectedPort(),simulation:simulated):nil
        if manualCondition==nil {preferredCondition=state.reference?.condition ?? surface.condition}
        update()
    }
    private func withContext(refresh:Bool,_ perform:@escaping(SpotOptions.Context)->Void){
        guard !checking else{return}
        guard simulated==nil,instrument==nil,let discover else{perform(SpotOptions.Context(port:selectedPort(),highResolution:isConnected ? state.highResolutionSupported:nil,polarised:isConnected ? state.polarised:nil,simulation:simulated));return}
        lookup=UUID();let token=lookup
        checking=true;update()
        discover(refresh){[weak self] result in
            guard let self,self.lookup==token else{return}
            checking=false;update()
            guard let window=view.window else{return}
            switch result {
            case .success(let help):
                let evidence=lastDevice?.tool==help.executable ? lastDevice?.port:nil
                perform(SpotOptions.Context(help:help,port:selectedPort(),highResolution:state.highResolutionSupported,polarised:state.polarised,evidencePort:evidence))
            case .failure(let error):
                if refresh{failureAlert(error,operation:"Couldn’t check the Spot Read instrument").beginSheetModal(for:window)}
                else{perform(SpotOptions.Context(port:selectedPort()))}
            }
        }
    }
    private(set) var wanted:WantedColors
    private(set) var wantedForm:WantedColorForm?
    var chartProfiles:()->[CatalogProfile]={[]}
    private(set) var chartForm:WantedChartForm?
    private(set) var choosing:(alert:NSAlert,sets:NSPopUpButton)?
    /// Completion receives the saved chart folder so Spot Read can open its TI2 and plan together
    var layOutChart:((URL,[WantedChartRow],@escaping(URL)->Void)->Void)?
    /// Project copies may share a printed chart folder
    var chartOwners:((SpotReference)->[SpotChartOwner])?
    // Changing the primary title requires rebuilding the toolbar command
    var onCommands:(()->Void)?
    var onProgress:(()->Void)?
    /// Returns the project and filename for the save confirmation
    var save:((SpotReference,String,(count:Int,mean:Double,largest:(name:String,value:Double)))throws->String)?
    private var spectrumDestination:URL?
    struct Archive:Codable {
        var version:Int;let name:String,readings:[SpotReading];var photometry:[SpotPhotometry]?
        static func read(_ file:URL)throws->(name:String,state:SpotReadState) {
            let archive=try JSONDecoder().decode(Self.self,from:Data(contentsOf:file))
            let state=try archive.restored()
            return (archive.name,state)
        }
        static func save(_ snapshot:SpotReadState,to url:URL,inProject:Bool=false)throws->(name:String,ids:Set<UUID>,observations:SpotReadState.Observations) {
            let name=url.deletingPathExtension().lastPathComponent
            if inProject {try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)}
            let archive=Self(version:1,name:name,readings:snapshot.readings,photometry:snapshot.photometry)
            try JSONEncoder().encode(archive).write(to:url,options:inProject ? .withoutOverwriting:.atomic)
            return (name,Set(snapshot.readings.map(\.id)),snapshot.observations)
        }
        func restored()throws->SpotReadState {
            guard version==1 else{throw WorkError("“\(name)” uses Spot Read session version \(version). This app reads version 1. Open the file in a compatible version of Lightpress.")}
            var state=SpotReadState()
            try state.restore(readings,photometry:photometry ?? [])
            return state
        }
    }
    var projectSpotFolder:(()->URL?)?
    var projectTitle:((UUID)->String?)?
    let referenceSummary=NSTextField(wrappingLabelWithString:"")
    private lazy var saveSession=WorkButton("Save Session…"){[weak self] in guard let self,let window=view.window else{return};saveArchive(in:window)}
    private lazy var newSession=WorkButton("New Session…"){[weak self] in self?.replaceSession(nil)}
    var chooseArchiveDestination:(NSWindow,String,@escaping(URL?)->Void)->Void={window,name,chosen in
        let picker=NSSavePanel();picker.allowedContentTypes=[UTType(filenameExtension:"lightpressspot")!];picker.nameFieldStringValue=name
        picker.message="Save the Spot Read session so you can reopen it in Lightpress."
        picker.beginSheetModal(for:window){answer in chosen(answer == .OK ? picker.url:nil)}
    }
    private func saveArchive(in window:NSWindow,endingSession:Bool=false,completed:(()->Void)?=nil){
        chooseArchiveDestination(window,(readingTitle.isEmpty ? suggested(.spot):readingTitle)+".lightpressspot"){[weak self] url in
            guard let self,let url else{return}
            let write={self.writeArchive(to:url,in:window,completed:completed)}
            if endingSession {afterDisconnect(in:window,write)} else {write()}
        }
    }
    private func writeArchive(to url:URL,in window:NSWindow,inProject:Bool=false,completed:(()->Void)?=nil) {
        // Readings can arrive during the write, so only this snapshot is saved
        let snapshot=state,owner=workspace
        withFileOperation(in:window,title:"Saving Spot Read session…",work:{
            try Archive.save(snapshot,to:url,inProject:inProject)
        }){[weak self] result in
            guard let self else{return}
            do {
                let saved=try result.get()
                guard workspace==owner else{return}
                archiveSource=(url,saved.ids);exported=saved.observations;lastExport=url
                // An automatic name left in the field would name the next project save too
                if !inProject {sessionName.stringValue=saved.name}
                revealExport.isHidden=false;revealExport.toolTip=url.path
                change{$0.commandFeedback="Saved "+url.lastPathComponent}
                if let completed {DispatchQueue.main.async(execute:completed)}
            }catch is FileOperationCancelled {}catch{failureAlert(error,operation:"Couldn’t save the Spot Read session",at:url).beginSheetModal(for:window)}
        }
    }
    private func afterDisconnect(in window:NSWindow,_ action:@escaping()->Void) {
        if isConnected {sessionClosed=action;endSession(drainingFor:window)} else {action()}
    }
    func replaceSession(_ archive:Archive?,from file:URL?=nil) {
        guard let window=view.window else{return}
        do{
            let state=try archive?.restored() ?? SpotReadState()
            replaceSession((archive?.name ?? "",state),from:file)
        }
        catch{failureAlert(error,operation:"Couldn’t open the Spot Read session",at:file).beginSheetModal(for:window);return}
    }
    func replaceSession(_ restored:(name:String,state:SpotReadState),from file:URL?) {
        guard let window=view.window else{return}
        let replace={
            self.archiveSource=file.map{($0,Set(restored.state.readings.map(\.id)))}
            let count=self.state.perSample
            self.idle=restored.state;self.idle.perSample=count;self.sessionName.stringValue=restored.name;self.exported=restored.state.observations
            self.lastExport=file;self.saved=nil;self.returnToPatch=nil;self.showSession()
            self.queueDraft()
        }
        if approveDiscard(in:window,then:replace){replace()}
    }
    var compareReadings:(([ComparisonInput])->Void)?
    var nameValues:()->[String:String]={[:]}
    var ownerWindow:(()->NSWindow?)?
    var sessionClosed:(()->Void)?
    var canStartInstrument:(()->Bool)?
    var cancelHandoff:(()->Void)?
    private var workspace:UUID?
    private struct WorkspaceReading {
        let state:SpotReadState,name:String,exported:SpotReadState.Observations?,file:URL?,source:(url:URL,ids:Set<UUID>)?
        let saved:(note:String,readings:[SpotReading])?
    }
    private var workspaces=[UUID?:WorkspaceReading]()
    private var currentReading:WorkspaceReading {
        WorkspaceReading(state:state,name:readingTitle,exported:exported,file:lastExport,source:archiveSource,saved:saved)
    }
    /// A recovery draft can retain a prior archive link but cannot become the comparison source
    private struct Draft:Codable {
        let session:Archive,exported:Bool,file:URL?,source:URL?,sourceIDs:Set<UUID>?
    }
    private let draftFolder:URL?
    private var pendingDrafts=Set<UUID?>(),unreadableDrafts=[UUID?:String]()
    private var autosaveProblem:String?
    private lazy var draftIssue=WorkButton("Draft Issue…"){[weak self] in
        guard let self,let window=view.window,let detail=autosaveProblem ?? unreadableDrafts[workspace] else{return}
        failureAlert(WorkError(detail),operation:"Spot Read draft needs attention").beginSheetModal(for:window)
    }
    private var draftSave:DispatchWorkItem?
    private func draftFile(_ id:UUID?)->URL? {
        draftFolder?.appendingPathComponent((id?.uuidString ?? "Spot Read")+".json")
    }
    private func loadDraft(_ id:UUID?)throws->WorkspaceReading? {
        guard let url=draftFile(id) else{return nil}
        let data:Data
        do {data=try Data(contentsOf:url)} catch CocoaError.fileReadNoSuchFile {return nil}
        let draft=try JSONDecoder().decode(Draft.self,from:data)
        let restored=try draft.session.restored()
        return WorkspaceReading(state:restored,name:draft.session.name,exported:draft.exported ? restored.observations:nil,
                                file:draft.file,source:draft.source.map{($0,draft.sourceIDs ?? [])},saved:nil)
    }
    private func queueDraft(){queueDrafts([workspace])}
    private func queueDrafts(_ ids:Set<UUID?>){
        guard draftFolder != nil,!ids.isEmpty else{return}
        pendingDrafts.formUnion(ids)
        guard draftSave==nil else{return}
        let task=DispatchWorkItem{[weak self] in
            guard let self else{return}
            do {try flushDrafts()}
            catch {autosaveProblem="Couldn’t autosave Spot Read. Use Save Session… to keep a separate copy.\n"+failureDetail(error)}
            showResult()
        }
        draftSave=task;DispatchQueue.main.asyncAfter(deadline:.now()+0.35,execute:task)
    }
    private func flushDrafts()throws {
        draftSave?.cancel();draftSave=nil
        for id in pendingDrafts {
            guard let url=draftFile(id),let reading=id==workspace ? currentReading:workspaces[id] else{continue}
            let fm=FileManager.default
            if unreadableDrafts[id] != nil {
                if fm.fileExists(atPath:url.path) {try fm.moveItem(at:url,to:url.appendingPathExtension(UUID().uuidString))}
                unreadableDrafts[id]=nil
            }
            if reading.state.hasResults {
                let session=Archive(version:1,name:reading.name,readings:reading.state.readings,photometry:reading.state.photometry)
                let exported=reading.exported==reading.state.observations
                let draft=Draft(session:session,exported:exported,file:reading.file,source:reading.source?.url,sourceIDs:reading.source?.ids)
                try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
                try JSONEncoder().encode(draft).write(to:url,options:.atomic)
            }else if fm.fileExists(atPath:url.path) {
                try fm.removeItem(at:url)
            }
            pendingDrafts.remove(id)
        }
        autosaveProblem=nil
    }
    var hasReadingsOutsideProject:Bool {
        workspace==nil ? state.hasResults:workspaces[nil]?.state.hasResults==true
    }
    func selectWorkspace(_ id:UUID?) {
        guard workspace != id,!isConnected else{return}
        workspaces[workspace]=currentReading
        showWorkspace(id)
    }
    private func showWorkspace(_ id:UUID?) {
        let next:WorkspaceReading?
        do {next=try workspaces.removeValue(forKey:id) ?? loadDraft(id)}
        catch {unreadableDrafts[id]="Couldn’t reopen the Spot Read draft. Lightpress kept the original file.\n"+failureDetail(error,at:draftFile(id));next=nil}
        let count=state.perSample
        workspace=id;idle=next?.state ?? SpotReadState();idle.perSample=count;returnToPatch=nil
        sessionName.stringValue=next?.name ?? "";exported=next?.exported;lastExport=next?.file;archiveSource=next?.source;saved=next?.saved
        showSession()
    }
    private func showSession(){
        table.deselectAll(nil)
        preferredCondition=idle.reference?.condition ?? manualCondition ?? surface.condition
        revealExport.isHidden=lastExport==nil;revealExport.toolTip=lastExport?.path
        chartView.show(idle.reference);listSources();update()
    }
    func cancelPendingLookup(){
        lookup=UUID()
        guard checking else{return}
        checking=false;update()
    }
    func aimAtPatch(_ reference:SpotReference?,index:Int=0,unreferenced:String?=nil) {
        compare(reference.map{item in {item}})
        if let reference,reference.patches.indices.contains(index){
            let patch=reference.patches[index]
            change{$0.target=patch}
            if reference.estimated {view.layoutSubtreeIfNeeded();chartResized();chartView.reveal(patch.name)}
        }
        else if let unreferenced{change{$0.newSample();$0.commandFeedback=unreferenced+" · No baseline for this patch. The reading won’t include a ΔE00 comparison."}}
    }
    private var waitingToFinish:NSAlert?
    var options=SpotOptions()
    private var exported:SpotReadState.Observations?
    private let sessionName=LiveTextField(),reply=FormTextField()
    private let instrumentActions=NSStackView(),paperActions=NSStackView()
    private var fittedWidths=[String:CGFloat]()
    private var actionButtons=[String:NSButton]()
    private lazy var skipStored=WorkButton("Skip Saved Readings  N"){[weak self] in self?.dispatch("N")}
    private lazy var send=WorkButton("Send"){[weak self] in guard let self else{return};dispatch(reply.stringValue);reply.stringValue=""}
    private lazy var responseRow=workStack([reply,send,skipStored])
    private var replyPrompt:String?
    private var unsaved:Bool {state.hasResults && exported != state.observations}
    var readingTitle:String {sessionName.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)}
    var nameContextChanged:(()->Void)?
    func outputNameContext(_ base:[String:String],kind:FileNameKind)->OutputNameContext {
        var values=base
        values["Condition"]=state.outputCondition(spectrum:kind == .spectrum) ?? options.measurementCondition(requested)
        values["Instrument"]=state.instrumentName
        return OutputNameContext(values:values,folder:kind == .spot ? projectSpotFolder?():nil,ext:kind == .spot ? ".lightpressspot":".sp")
    }
    private func suggested(_ kind:FileNameKind)->String {outputNameContext(nameValues(),kind:kind).suggestion(kind)}
    private var lastExport:URL?
    private var archiveSource:(url:URL,ids:Set<UUID>)?
    private lazy var revealExport=WorkButton("Show Export in Finder"){[weak self] in
        if let url=self?.lastExport {NSWorkspace.shared.activateFileViewerSelecting([url])}
    }
    private var saved:(note:String,readings:[SpotReading])?
    private var listed=[Source](),rows=[Row](),shownPrimary="",reconnecting=false,asked=false
    private var stoppingCalibration=false
    struct Row {
        var name="",condition:String?,earlier:Lab?,now:Lab?,difference:Double?,reading:Int?,used=true,average=false,member=false,referenceLabel:String?,group:String?,white=""
        var emptyAverage:Bool {average && now==nil}
        var displayName:String {
            if emptyAverage {return name+" · All readings excluded"}
            return member && !used ? name+" · Excluded":name
        }
    }

    init(wanted:WantedColors,draftFolder:URL?=nil,paperWhite:Bool=false) {
        self.wanted=wanted;self.draftFolder=draftFolder
        super.init()
        build(paperWhite:paperWhite);showWorkspace(nil)
        sessionName.changed={[weak self] _ in if let self,state.hasResults {queueDraft()}}
        saveSession.toolTip="Lightpress keeps this session on your Mac. Save a separate copy to keep or share."
    }
    var isConnected:Bool {session != nil}
    func isWritingFiles(in folder:URL)->Bool {
        guard let session else{return false}
        let prefix=folder.resolvingSymlinksInPath().standardizedFileURL.path+"/"
        let outputs=SpotOptions.options.filter(\.output).compactMap{session.options.values[$0.flag]}.map{URL(fileURLWithPath:$0)}
        // An output that doesn't exist yet only resolves through its folder
        return (outputs+[spectrumDestination].compactMap{$0}).contains{
            $0.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent($0.lastPathComponent).standardizedFileURL.path.hasPrefix(prefix)
        }
    }
    func relocateFiles(from old:URL,to folder:URL) {
        func relocated(_ url:URL)->URL {WorkspaceLocations.relocatedURL(url,from:old,to:folder)}
        if let source=archiveSource {archiveSource=(relocated(source.url),source.ids)}
        lastExport=lastExport.map(relocated);revealExport.toolTip=lastExport?.path
        spectrumDestination=spectrumDestination.map(relocated)
        for (key,path) in options.values where path.hasPrefix("/") {
            options.values[key]=WorkspaceLocations.relocatedPath(path,from:old,to:folder)
        }
        relocateParkedSessions(relocated){$0.relocateReference(from:old,to:folder)}
        change{$0.relocateReference(from:old,to:folder)}
    }
    private func relocateParkedSessions(_ relocated:(URL)->URL,_ relocateReference:(inout SpotReadState)->Void) {
        var parked=workspaces
        let files=draftFolder.flatMap{try? FileManager.default.contentsOfDirectory(at:$0,includingPropertiesForKeys:nil)} ?? []
        for id in files.filter({$0.pathExtension=="json"}).compactMap({UUID(uuidString:$0.deletingPathExtension().lastPathComponent)}) where id != workspace && parked[id]==nil {
            // showWorkspace reports an unreadable draft and keeps its file
            parked[id]=try? loadDraft(id)
        }
        var moved=Set<UUID?>()
        for (id,reading) in parked {
            let file=reading.file.map(relocated),source=reading.source.map{(url:relocated($0.url),ids:$0.ids)}
            if file != reading.file || source?.url != reading.source?.url {moved.insert(id)}
            else if workspaces[id]==nil {continue}
            var state=reading.state;relocateReference(&state)
            workspaces[id]=WorkspaceReading(state:state,name:reading.name,exported:reading.exported,file:file,source:source,saved:reading.saved)
        }
        queueDrafts(moved)
    }
    var commands:[(button:NSButton,title:String,primary:Bool)] {
        (returnToPatch==nil ? []:[(backToPatch,"Back to Patch",false)])+[(calibrate,"Calibrate",false),(newSample,"New Sample",false),(export,"Export…",false),(saveCheck,"Save to Project",false),(disconnect,"Disconnect",false),(primary,primary.title,true)]
    }
    var returnToPatch:(()->Void)?
    private lazy var backToPatch=WorkButton("Back to Patch"){[weak self] in self?.returnToPatch?()}
    var menuCommands:[(button:NSButton,title:String)] {
        [(saveSession,"Save Session…"),(newSession,"New Session…"),(addWanted,"Add Wanted Color…"),(editWanted,"Edit Wanted Color…"),(newChart,"New Chart from Wanted Colors…")]
    }
    var subtitle:String {
        let state=state
        guard state.connected else{return !state.hasResults ? (simulated==nil ? "No instrument connected":"Simulated instrument, not connected"):state.summary}
        let name=[state.instrumentName,state.serial.map{"S/N "+$0}].compactMap{$0}.joined(separator:" · ")
        return [state.simulated==nil ? nil:"Simulated",name.isEmpty ? nil:name,state.condition+" requested",state.perSample>1 && !averagingTarget ? "\(state.perSample) readings per sample":nil].compactMap{$0}.joined(separator:" · ")
    }

    // MARK: Layout
    private func build(paperWhite:Bool) {
        title.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title2).pointSize,weight:.semibold);title.maximumNumberOfLines=2
        title.setAccessibilityRole(NSAccessibility.Role(rawValue:"AXHeading"))
        localPrimary.bezelColor = .controlAccentColor
        shortcut.textColor = .secondaryLabelColor
        hint.font = .preferredFont(forTextStyle:.body);hint.textColor = .secondaryLabelColor;hint.maximumNumberOfLines=3
        values.font = .monospacedSystemFont(ofSize:12,weight:.regular);values.maximumNumberOfLines=4;values.setAccessibilityLabel("Color values")
        for text in [title,hint,values] {text.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)}

        chartScroll.documentView=chartView;chartScroll.hasVerticalScroller=true;chartScroll.hasHorizontalScroller=true;chartScroll.autohidesScrollers=true;chartScroll.borderType = .noBorder
        chartScroll.drawsBackground=false;chartScroll.postsFrameChangedNotifications=true
        NotificationCenter.default.addObserver(self,selector:#selector(chartResized),name:NSView.frameDidChangeNotification,object:chartScroll)
        chartView.onPick={[weak self] patch in self?.change{$0.target=patch}};chartView.keys=view
        chartNote.textColor = .secondaryLabelColor;chartNote.lineBreakMode = .byTruncatingTail
        chartNote.setContentCompressionResistancePriority(.defaultLow,for:.horizontal);chartNote.setContentHuggingPriority(.init(1),for:.horizontal)
        closest.controlSize = .small
        copyLab.controlSize = .small
        copyLab.image=NSImage(systemSymbolName:"doc.on.doc",accessibilityDescription:copyLab.title)
        copyLab.imagePosition = .imageOnly;copyLab.setAccessibilityLabel(copyLab.title)
        copyLab.toolTip="Copy the selected reference’s Lab values"
        addWanted.toolTip="Enter Lab values or use the latest sample’s reading or average."
        editWanted.toolTip="Rename, edit, or delete the selected wanted color."
        newChart.toolTip="Preview the colors with a printer profile and make a chart to measure."
        let chartHead=workStack([chartNote,copyLab,closest]);chartHead.edgeInsets = .init(top:8,left:20,bottom:4,right:20);chartHead.distribution = .fill
        for part in [chartHead,chartScroll] as [NSView] {part.translatesAutoresizingMaskIntoConstraints=false;chartBox.addSubview(part)}
        NSLayoutConstraint.activate([chartHead.topAnchor.constraint(equalTo:chartBox.topAnchor),chartHead.leadingAnchor.constraint(equalTo:chartBox.leadingAnchor),chartHead.trailingAnchor.constraint(equalTo:chartBox.trailingAnchor),
            chartScroll.topAnchor.constraint(equalTo:chartHead.bottomAnchor),chartScroll.leadingAnchor.constraint(equalTo:chartBox.leadingAnchor,constant:14),chartScroll.trailingAnchor.constraint(equalTo:chartBox.trailingAnchor,constant:-14),
            chartScroll.bottomAnchor.constraint(equalTo:chartBox.bottomAnchor,constant:-6)])
        chartBox.clipsToBounds=true
        // Let the chart shrink before forcing the window to grow
        chartHeight=chartBox.heightAnchor.constraint(equalToConstant:0);chartHeight.priority = .init(490)
        chartMost=chartBox.heightAnchor.constraint(lessThanOrEqualToConstant:0);chartLeast=chartBox.heightAnchor.constraint(greaterThanOrEqualToConstant:0)

        for (id,name,width) in [("name","Sample",118),("earlier","Baseline",56),("now","Measured",62),("l","L*",44),("a","a*",44),("b","b*",44),("difference","ΔE00",46),("use","Use",32),("condition","Condition",72)] as [(String,String,CGFloat)] {
            let column=NSTableColumn(identifier:.init(id));column.title=name;column.width=width;column.minWidth=id=="name" ? 110:width
            column.resizingMask = id=="name" ? [.autoresizingMask,.userResizingMask]:.userResizingMask
            if ["l","a","b","difference"].contains(id) {column.headerCell.alignment = .right}
            table.addTableColumn(column);column.sortDescriptorPrototype=nil
        }
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle;table.style = .fullWidth;table.intercellSpacing=NSSize(width:3,height:2);table.rowHeight=24;table.usesAlternatingRowBackgroundColors=true
        table.delegate=self;table.dataSource=self;table.allowsEmptySelection=true;table.selectionHighlightStyle = .regular
        table.setAccessibilityLabel("Readings")
        table.actionsForRow={[weak self] displayed in
            guard let self else{return []}
            let index=table.sourceRow(displayed)
            guard rows.indices.contains(index) else{return []}
            let row=rows[index],reading=row.reading.flatMap{n in self.state.readings.first{$0.number==n}}
            guard let group=row.group ?? reading?.sampleGroup,let sample=state.samples.first(where:{$0.group==group}) else{return []}
            var items=[RowCommand("Rename Sample…"){[weak self] in self?.rename(sample)}]
            let source=row.member ? reading.map(ComparisonInput.init):ComparisonInput(sample)
            if let source {
                items.append(RowCommand("Use as Baseline"){[weak self] in self?.compareSamples(baseline:source)})
            }
            if let reading {
                items.append(RowCommand(reading.used ? "Exclude from Average":"Include in Average"){[weak self] in
                    self?.change{$0.setUsed(!reading.used,reading:reading.number)}
                })
            }
            if let lab=row.now {items.append(RowCommand("Copy Lab Values"){
                let board=NSPasteboard.general;board.clearContents()
                board.setString("\(lab.l)\t\(lab.a)\t\(lab.b)",forType:.string)
            })}
            return items
        }
        let list=NSScrollView();list.documentView=table;list.hasVerticalScroller=true;list.hasHorizontalScroller=true;list.autohidesScrollers=true;list.borderType = .noBorder

        referenceMenu.target=self;referenceMenu.action=#selector(chooseReference);referenceMenu.setAccessibilityLabel("Compare with")
        referenceNote.textColor = .secondaryLabelColor;referenceNote.cell?.wraps=true;referenceNote.lineBreakMode = .byWordWrapping
        referenceNote.setContentCompressionResistancePriority(.required,for:.vertical)
        referenceNote.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let compare=inspectorHeading("Compare with")
        revealReference.image=NSImage(systemSymbolName:"folder",accessibilityDescription:"Show in Finder")
        revealReference.imagePosition = .imageOnly;revealReference.isBordered=false
        revealReference.setAccessibilityLabel("Show reference in Finder")
        let referenceHelp=ColorChoiceInfoButton("Compare with","To check a printed patch, choose its chart estimate and click the patch you printed. For example, select B4 before measuring B4. The chart gives a rough guide. Use Validate to check a profile’s predictions.\n\nTo check whether a print changed, choose earlier readings from the same chart. To match a specified Lab color, choose Wanted Colors. Choose Nothing to record samples without a reference.")
        referenceMenu.lineBreakMode = .byTruncatingMiddle
        referenceMenu.setContentCompressionResistancePriority(.init(749),for:.horizontal)
        let subject=workStack([compare,referenceHelp,referenceMenu,revealReference,referenceNote]);subject.detachesHiddenViews=true;subject.edgeInsets = .init(top:8,left:20,bottom:10,right:20)

        referenceMenu.widthAnchor.constraint(lessThanOrEqualTo:subject.widthAnchor,multiplier:0.5).isActive=true

        func menu(_ button:NSPopUpButton,_ titles:[String],_ name:String,_ action:Selector) {
            button.addItems(withTitles:titles);button.target=self;button.action=action;button.setAccessibilityLabel(name)
            button.setContentHuggingPriority(.defaultLow,for:.horizontal)
        }
        for setting in [brighteners,texture] {setting.changed={[weak self] in self?.surfaceChanged()}}
        menu(conditionMenu,[ChartAcquisition.native]+ChartAcquisition.modes.map(\.0),"Measurement condition",#selector(conditionChanged))
        menu(perSampleMenu,(1...8).map(String.init),"Readings per sample",#selector(perSampleChanged))
        // Automatic menu validation would re-enable unsupported M3
        conditionMenu.autoenablesItems=false
        for item in conditionMenu.itemArray {item.subtitle=SpotSurface.conditionSubtitles[item.title]}
        for note in [conditionNote,averagingNote,instrumentNote] {
            note.font = .systemFont(ofSize:12);note.textColor=WorkspacePalette.paneCaption
            note.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        }
        func field(_ name:String,_ control:NSView,_ advice:String)->NSStackView {
            let heading=workStack([label(name,13),ColorChoiceInfoButton(name,advice)])
            let row=workStack([heading,control],vertical:true);row.spacing=2
            control.widthAnchor.constraint(equalTo:row.widthAnchor).isActive=true
            return row
        }
        sessionName.placeholderString=suggested(.spot);sessionName.setAccessibilityLabel("Spot reading name")
        let optionsButton=WorkButton("Session Options…"){[weak self] in
            guard let self else{return}
            withContext(refresh:false){[weak self] context in
                guard let self,let window=view.window,window.attachedSheet==nil else{return}
                SpotOptions.edit(options,in:window,running:isConnected,condition:requested,context:context,
                                 preferredCondition:preferredCondition,manual:manualCondition){[weak self] value in
                    self?.options=value;self?.knownReader=context.capabilities(override:value.values["-c"]);self?.update()
                }
            }
        }
        for group in [instrumentActions,paperActions] {
            group.orientation = .vertical;group.alignment = .leading;group.spacing=6
            group.detachesHiddenViews=true
        }
        instrumentActions.addArrangedSubview(heading("Instrument controls"))
        instrumentActions.addArrangedSubview(localCalibrate)
        for (key,title) in [("r","Set instrument reference"),("s","Save last spectrum…"),("f","Report calibrated refresh"),("F","Measure refresh"),("h","Toggle high resolution"),("t","Toggle targeting")] {
            let button=WorkButton(title+"  ("+key+")"){[weak self] in self?.dispatch(key)}
            button.isBordered=false;button.alignment = .left;button.contentTintColor = .linkColor
            button.heightAnchor.constraint(greaterThanOrEqualToConstant:20).isActive=true
            actionButtons[key]=button;instrumentActions.addArrangedSubview(button)
        }
        paperActions.addArrangedSubview(heading("Paper white"))
        for (store,title) in [(true,"Store Paper White…"),(false,"Read With Compensation…")]{
            let button=WorkButton(title){[weak self] in self?.paperWhite(store:store)};actionButtons[store ? "store":"apply"]=button;paperActions.addArrangedSubview(button)
        }
        for group in [instrumentActions,paperActions] {
            for row in group.arrangedSubviews {row.widthAnchor.constraint(equalTo:group.widthAnchor).isActive=true}
        }
        reply.placeholderString="Instrument response"
        reply.setAccessibilityLabel("Instrument response")
        responseRow.identifier = .init("spot.response")
        responseRow.detachesHiddenViews=true
        func heading(_ title:String)->NSTextField {
            let label=inspectorHeading(title)
            label.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title3).pointSize,weight:.semibold)
            return label
        }
        let condition=workStack([heading("Condition"),ColorChoiceInfoButton("Measurement condition","Match the reference print’s M condition first. If you have no reference, start with M1 for paper viewed under D50. Only M3 uses a polarizer.\n\n"+ChartAcquisition.modes.map{SpotSurface.explain($0.0)}.joined(separator:"\n\n"))])
        if paperWhite {
            table.actionsForRow=nil;table.selectionHighlightStyle = .none
            let settings=workStack([condition,conditionMenu,NSView(),heading("Readings per sample"),perSampleMenu])
            settings.distribution = .fill
            for menu in [conditionMenu,perSampleMenu] {menu.setContentHuggingPriority(.required,for:.horizontal)}
            let controls=workStack([localPrimary,shortcut,NSView(),newSample,calibrate,disconnect])
            result.lineBreakMode = .byTruncatingTail;result.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            result.font = .systemFont(ofSize:12)
            let panel=workStack([settings,title,hint,controls,responseRow,list,result,console.workspaceBar()],vertical:true)
            panel.detachesHiddenViews=true;panel.setCustomSpacing(16,after:settings);panel.setCustomSpacing(4,after:title)
            panel.translatesAutoresizingMaskIntoConstraints=false;view.addSubview(panel)
            NSLayoutConstraint.activate([panel.topAnchor.constraint(equalTo:view.topAnchor),panel.bottomAnchor.constraint(equalTo:view.bottomAnchor),
                panel.leadingAnchor.constraint(equalTo:view.leadingAnchor),panel.trailingAnchor.constraint(equalTo:view.trailingAnchor),
                list.heightAnchor.constraint(greaterThanOrEqualToConstant:100)])
            for row in panel.arrangedSubviews {row.widthAnchor.constraint(equalTo:panel.widthAnchor).isActive=true}
            list.setContentHuggingPriority(.init(1),for:.vertical)
            view.onKey={[weak self] event in
                guard let self,event.keyCode==49,primary.isEnabled,!event.isARepeat else{return false}
                runPrimary();return true
            }
            return
        }
        let warningIcon=NSImageView(image:NSImage(systemSymbolName:"exclamationmark.triangle.fill",accessibilityDescription:"Warning")!)
        warningIcon.contentTintColor = .systemOrange
        readingWarning.font = .preferredFont(forTextStyle:.callout)
        readingWarning.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let warning=workStack([warningIcon,readingWarning])
        inclusion.font = .preferredFont(forTextStyle:.callout)
        readingDetails.controlSize = .small;readingDetails.isBordered=false;readingDetails.contentTintColor = .linkColor
        readingDetails.image=NSImage(systemSymbolName:"chevron.forward",accessibilityDescription:nil);readingDetails.imagePosition = .imageTrailing
        let details=workStack([inclusion,readingDetails])
        let controls=workStack([localPrimary,shortcut])
        let words=workStack([title,warning,values,hint,details,controls],vertical:true)
        words.detachesHiddenViews=true;words.spacing=5;words.setHuggingPriority(.init(1),for:.horizontal)
        words.setContentHuggingPriority(.required,for:.vertical)
        for row in [hint,details] as [NSView] {words.setCustomSpacing(9,after:row)}
        for row in [title,warning,hint] as [NSView] {row.widthAnchor.constraint(equalTo:words.widthAnchor).isActive=true}
        let band=workStack([swatch,words]);band.spacing=18;band.edgeInsets = .init(top:10,left:20,bottom:10,right:20)
        band.distribution = .fill;band.setAccessibilityLabel("Reading")
        let averaging=field("Readings per sample",perSampleMenu,"Choose 1 to record each spot separately. For uneven color, try 3 or 4 spots within the same area. Lightpress averages that many readings before starting the next sample.\n\nWith a patch selected, readings of that patch under the same conditions share an average. Select another patch to change samples.")
        averagingField=averaging
        let textureField=field("Texture",texture,"Start with Smooth for even paper. Choose Fabric or canvas if the weave changes the reading. Try four nearby spots within the same color to average out that variation.\n\nA reader over a ridge can see a lighter patch than it sees in a dip. Move it between readings, keeping the whole opening inside the patch.")
        let settings:[NSView]=[heading("Surface"),field("Optical brighteners",brighteners,"Check the paper specifications for optical brightening agents (OBAs). Choose Yes or Not sure for an M1 suggestion. Choose No for paper you know has no brighteners. This setting suggests a measurement condition. It doesn’t turn on compensation.\n\nBrighteners use ultraviolet light to make paper look whiter. If the paper looks cooler by a window than under a lamp, check the paper specifications before comparing readings."),textureField,
            condition,conditionMenu,conditionNote,heading("Averaging"),averaging,averagingNote,clearPatch,
            heading("Instrument"),instrumentNote,optionsButton,instrumentActions,paperActions,responseRow,heading("Reading name"),sessionName]
        let panel=workStack(settings,vertical:true);panel.edgeInsets = .init(top:16,left:16,bottom:16,right:16);panel.spacing=6
        panel.detachesHiddenViews=true
        for field in [textureField,conditionNote,clearPatch,averagingNote,responseRow,instrumentActions,paperActions,optionsButton] as [NSView] {
            panel.setCustomSpacing(12,after:field)
        }
        for row in settings {row.widthAnchor.constraint(equalTo:panel.widthAnchor,constant:-32).isActive=true}
        panel.setAccessibilityLabel("Measurement settings")
        let settingsScroll=NSScrollView(),clip=TopClipView()
        settingsWidth=settingsScroll.widthAnchor.constraint(equalToConstant:260)
        view.postsFrameChangedNotifications=true
        NotificationCenter.default.addObserver(self,selector:#selector(fitSettings),name:NSView.frameDidChangeNotification,object:view)
        settingsScroll.contentView=clip;settingsScroll.documentView=panel
        settingsScroll.scrollerStyle = .legacy
        settingsScroll.hasVerticalScroller=true;settingsScroll.autohidesScrollers=true;settingsScroll.borderType = .noBorder
        settingsScroll.backgroundColor=WorkspacePalette.light(WorkspacePalette.pane,otherwise:.clear)
        panel.translatesAutoresizingMaskIntoConstraints=false
        NSLayoutConstraint.activate([panel.topAnchor.constraint(equalTo:clip.topAnchor),panel.leadingAnchor.constraint(equalTo:clip.leadingAnchor),panel.widthAnchor.constraint(equalTo:clip.widthAnchor)])

        result.cell?.wraps=true;result.maximumNumberOfLines=3;result.lineBreakMode = .byWordWrapping
        result.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        result.setAccessibilityLabel("Summary of readings")
        revealExport.isHidden=true
        let compareButton=WorkButton("Compare Samples…"){[weak self] in self?.compareSamples()}
        compareButton.toolTip="Compare your measured samples with each other. To check a printed patch, choose a chart estimate under Compare with."
        compareButton.setAccessibilityHelp(compareButton.toolTip)
        let sessionActions=workStack([result,draftIssue,NSView(),saveSession,compareButton,revealExport])
        sessionActions.detachesHiddenViews=true
        referenceSummary.font = .monospacedDigitSystemFont(ofSize:NSFont.systemFontSize,weight:.medium)
        referenceSummary.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        saveCheck.cell?.lineBreakMode = .byTruncatingMiddle
        let referenceActions=workStack([referenceSummary,NSView(),saveCheck])
        saveCheck.widthAnchor.constraint(lessThanOrEqualTo:referenceActions.widthAnchor,multiplier:0.45).isActive=true
        let resultBar=workStack([referenceActions,sessionActions],vertical:true)
        resultBar.detachesHiddenViews=true
        resultBar.spacing=4;resultBar.edgeInsets = .init(top:7,left:20,bottom:7,right:20)
        for line in [referenceActions,sessionActions] {line.widthAnchor.constraint(equalTo:resultBar.widthAnchor,constant:-40).isActive=true}

        func rule()->NSBox{let line=NSBox();line.boxType = .separator;return line}
        let rules=(0..<6).map{_ in rule()},side=rule()
        let left:[NSView]=[band,rules[1],chartBox,rules[2],list]
        let parts:[NSView]=[notice,subject,rules[0]]+left+[rules[3],resultBar,rules[4],console.host,rules[5],console.bar,settingsScroll,side]
        for part in parts {part.translatesAutoresizingMaskIntoConstraints=false;view.addSubview(part)}
        var pins=[NSLayoutConstraint]()
        func chain(_ column:[NSView]) {for (above,below) in zip(column,column.dropFirst()) {pins.append(below.topAnchor.constraint(equalTo:above.bottomAnchor))}}
        chain([notice,subject,rules[0]]+left+[rules[3],resultBar,rules[4],console.host,rules[5],console.bar])
        for part in [notice,subject,rules[0],rules[3],resultBar,rules[4],console.host,rules[5],console.bar] as [NSView] {
            pins += [part.leadingAnchor.constraint(equalTo:view.leadingAnchor),part.trailingAnchor.constraint(equalTo:view.trailingAnchor)]
        }
        for part in left {pins += [part.leadingAnchor.constraint(equalTo:view.leadingAnchor),part.trailingAnchor.constraint(equalTo:side.leadingAnchor)]}
        let bandHeight=band.heightAnchor.constraint(equalToConstant:132)
        // Prevent list jumps while allowing longer instructions to expand
        bandHeight.priority = .init(749)
        pins += [notice.topAnchor.constraint(equalTo:view.topAnchor),console.bar.bottomAnchor.constraint(equalTo:view.bottomAnchor),
            bandHeight,band.heightAnchor.constraint(greaterThanOrEqualToConstant:132),chartHeight,chartMost,chartLeast,
            swatch.widthAnchor.constraint(equalToConstant:104),swatch.heightAnchor.constraint(equalToConstant:104),
            list.heightAnchor.constraint(greaterThanOrEqualToConstant:96),
            side.topAnchor.constraint(equalTo:rules[0].bottomAnchor),side.bottomAnchor.constraint(equalTo:rules[3].topAnchor),side.widthAnchor.constraint(equalToConstant:1),
            settingsScroll.leadingAnchor.constraint(equalTo:side.trailingAnchor),settingsScroll.trailingAnchor.constraint(equalTo:view.trailingAnchor),settingsWidth,
            settingsScroll.topAnchor.constraint(equalTo:rules[0].bottomAnchor),settingsScroll.bottomAnchor.constraint(equalTo:rules[3].topAnchor)]
        NSLayoutConstraint.activate(pins)
        list.setContentHuggingPriority(.init(1),for:.vertical);list.setContentCompressionResistancePriority(.init(1),for:.vertical)
        console.send={[weak self] in self?.dispatch($0)}
        view.onKey={[weak self] event in
            guard let self else{return false}
            let moves:[UInt16:(across:Int,down:Int)]=[123:(-1,0),124:(1,0),125:(0,1),126:(0,-1)]
            if let move=moves[event.keyCode],self.state.reference != nil {
                if let next=self.chartView.neighbour(of:self.state.target?.name,across:move.across,down:move.down) {
                    self.change{$0.target=next};self.chartView.reveal(next.name)
                }
                return true
            }
            if let key=event.characters,["r","s","f","F","h","t","k"].contains(key),event.modifierFlags.intersection([.command,.control,.option]).isEmpty,!event.isARepeat {
                if key=="k",self.calibrate.isEnabled {self.dispatch(key);return true}
                if self.actionButtons[key]?.isEnabled==true{self.dispatch(key);return true}
            }
            guard event.keyCode==49,self.primary.isEnabled,!event.isARepeat else{return false}
            self.runPrimary();return true
        }
        listSources()
    }
    private func compareToPatch(){
        guard let window=view.window,let patch=state.target,patch.readOnlyComparison else{return}
        let samples=state.samples.filter{$0.lab != nil && $0.readings.first?.basis==SpotOptions().basis}
        guard !samples.isEmpty else{return}
        let sheet=NSAlert(),picker=LivePopUpButton(),result=NSTextField(wrappingLabelWithString:"")
        sheet.messageText=patch.description+" for patch "+patch.name
        sheet.informativeText="Choose the sample you measured at "+patch.name+". This comparison leaves each sample’s original reference in place."
        picker.setAccessibilityLabel("Measured sample")
        for sample in samples {
            let first=sample.readings[0]
            let title=sample.name+" · "+first.condition+" · #"+String(first.number)+(sample.readings.count>1 ? " average":"")+(first.simulated ? " · simulated":"")
            picker.addItem(withTitle:title)
        }
        let row=table.selectedSourceRow
        if rows.indices.contains(row),let index=samples.firstIndex(where:{$0.group==rows[row].group}) {picker.selectItem(at:index)}
        else if let current=state.current,let index=samples.firstIndex(where:{$0.group==current.group}) {picker.selectItem(at:index)}
        let difference=inspectorHeading("")
        difference.font = .monospacedDigitSystemFont(ofSize:NSFont.preferredFont(forTextStyle:.title2).pointSize,weight:.semibold)
        result.font = .monospacedSystemFont(ofSize:12,weight:.regular)
        result.setAccessibilityLabel("Patch comparison")
        picker.changed={[weak picker] in
            guard let index=picker?.indexOfSelectedItem,samples.indices.contains(index),let lab=samples[index].lab else{return}
            let aim=patch.lab
            difference.stringValue=String(format:"Difference   %.2f ΔE00",workDE00(aim,lab))
            let length=max(patch.label.count,8)
            func figures(_ title:String,_ value:Lab)->String {
                title.padding(toLength:length,withPad:" ",startingAt:0)+String(format:"  L*%6.1f a*%6.1f b*%6.1f",value.l,value.a,value.b)
            }
            result.stringValue=figures(patch.label,aim)+"\n"+figures("Measured",lab)
        }
        picker.changed?()
        let content=workStack([picker,difference,result],vertical:true)
        content.setCustomSpacing(16,after:picker)
        picker.lineBreakMode = .byTruncatingMiddle
        for item in content.arrangedSubviews {item.widthAnchor.constraint(equalTo:content.widthAnchor).isActive=true}
        sheet.fitAccessory(content,relativeTo:window,preferredWidth:360)
        sheet.addButton(withTitle:"Done");sheet.beginSheetModal(for:window)
    }
    private func compareSamples(baseline:ComparisonInput?=nil){
        var inputs=state.samples.compactMap(ComparisonInput.init)
        if let baseline {inputs.removeAll{$0.id==baseline.id};inputs.insert(baseline,at:0)}
        if let source=archiveSource {
            for index in inputs.indices {
                let ids=Set(inputs[index].members?.map(\.id) ?? [inputs[index].id])
                if ids.isSubset(of:source.ids){inputs[index].url=source.url}
            }
        }
        compareReadings?(inputs)
    }
    private func rename(_ sample:SpotSample){
        guard let window=view.window else{return}
        let alert=NSAlert(),field=LiveTextField(string:sample.name)
        alert.messageText="Rename sample"
        field.setAccessibilityLabel("Sample name")
        let ok=alert.addButton(withTitle:"Rename");alert.addButton(withTitle:"Cancel")
        field.changed={text in ok.isEnabled = !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty}
        alert.fitAccessory(field,relativeTo:window,preferredWidth:270);alert.window.initialFirstResponder=field
        alert.beginSheetModal(for:window){[weak self] response in
            if response == .alertFirstButtonReturn{self?.change{$0.renameGroup(sample.group,to:field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines))}}
        }
    }
    private func dispatch(_ text:String){
        guard let session else{return}
        if session.state.waiting == .ready {
            guard text.utf8.count<=1 else{change{$0.commandFeedback="Choose one instrument key."};return}
            if text=="k" {session.calibrate();return}
            if text.isEmpty || text==" " {session.read();return}
            if text=="Q" || text=="q" {endSession();return}
            if session.send(text) {change{$0.usePaperKey(text);$0.commandFeedback="Sent “"+text+"”"}}
        }else if case .unknown(let prompt)=session.state.waiting {
            if prompt.hasPrefix("Enter filename"){chooseSpectrumFile(suggestion:text);return}
            guard text.utf8.count==1 else{change{$0.commandFeedback="Choose one instrument key."};return}
            if session.send(text) {change{$0.commandFeedback="Response sent"}}
        }
    }
    private func paperWhite(store:Bool){
        guard let window=view.window,let session,state.waiting == .ready,
              session.readerCapabilities.spectral==true,session.options.reflective else{return}
        let alert=NSAlert();alert.messageText=store ? "Store paper white":"Read with compensation"
        alert.informativeText=store ? "Measure an unprinted area of this stock. Its letter identifies the paper white for this connection.":"Place the instrument on the printed color on the same stock."
        let slots=NSPopUpButton(),name=FormTextField();name.placeholderString="Paper name"
        let keys=store ? SpotReadState.paperKeys:state.paperSlots.keys.sorted()
        guard !keys.isEmpty else{return}
        for k in keys {slots.addItem(withTitle:k+(state.paperSlots[k].map{" · "+$0} ?? ""))}
        slots.setAccessibilityLabel("Paper white reference")
        slots.lineBreakMode = .byTruncatingMiddle
        name.setAccessibilityLabel("Paper name")
        let form=workStack([inspectorHeading("Paper white reference"),slots],vertical:true)
        form.spacing=5
        slots.widthAnchor.constraint(equalTo:form.widthAnchor).isActive=true
        if store {
            form.setCustomSpacing(14,after:slots)
            form.addArrangedSubview(inspectorHeading("Paper name"))
            name.placeholderString="Optional"
            form.addArrangedSubview(name)
            name.widthAnchor.constraint(equalTo:form.widthAnchor).isActive=true
        }
        alert.addButton(withTitle:store ? "Measure Paper White":"Read");alert.addButton(withTitle:"Cancel")
        alert.fitAccessory(form,relativeTo:window,preferredWidth:320)
        alert.beginSheetModal(for:window){[weak self] answer in guard let self,answer == .alertFirstButtonReturn,self.session===session,state.waiting == .ready else{return}
            let key=keys[slots.indexOfSelectedItem]
            if store {let paper=name.stringValue.trimmingCharacters(in:.whitespacesAndNewlines);change{$0.pendingPaper=(key,paper.isEmpty ? "Paper "+key:paper)}}
            dispatch(store ? key:key.lowercased())
        }
    }
    @objc private func chartResized() {chartView.layout(width:chartScroll.contentSize.width)}
    @objc private func fitSettings() {settingsWidth.constant=min(360,max(260,(view.bounds.width*0.3).rounded()))}

    // MARK: Showing the state
    private func change(_ change:(inout SpotReadState)->Void) {
        if let session {session.change(change)} else {change(&idle);update();if idle.hasResults {queueDraft()}}
    }
    private func showResult(){
        let issue=autosaveProblem ?? unreadableDrafts[workspace]
        draftIssue.isHidden=issue==nil
        let combined=state.comparison.map{_ in
            let groups=state.samples.filter{$0.patch != nil && !$0.used.isEmpty}.count
            return "Entire session · \(groups) \(groups==1 ? "sample":"samples") · "+state.summary
        }
        let message=issue?.components(separatedBy:"\n").first ?? state.commandFeedback
        let lines=[message,combined].compactMap{$0}.filter{!$0.isEmpty}
        result.stringValue=(lines.isEmpty ? state.summary:lines.joined(separator:"\n"))+(saved.map{" · "+$0.note} ?? "")
        result.toolTip=issue ?? result.stringValue
        result.textColor=issue != nil ? .systemRed:state.hasResults ? .labelColor:.secondaryLabelColor
    }
    func update() {
        nameContextChanged?()
        let state=state
        let active=session?.options ?? options
        let connectedReader=session?.readerCapabilities
        let polarised=pendingPolarisation
        var shown=state.display(requested:requested,options:active)
        if state.waiting == .ready,session?.options != options {shown.primary="Reconnect";shown.title="Reconnect to apply session options";shown.hint="The current readings stay in this session.";shown.tone = .warning}
        swatch.show(earlier:shown.earlier,now:shown.now,tone:shown.tone.color,referenceLabel:shown.referenceLabel,white:shown.white)
        title.stringValue=shown.title;title.textColor=shown.tone == .accent ? .labelColor:shown.tone.color
        readingWarning.stringValue=shown.warning;readingWarning.superview?.isHidden=shown.warning.isEmpty
        inclusion.stringValue=shown.inclusion;inclusion.superview?.isHidden=shown.inclusion.isEmpty
        if detailPanel.isShown,readingDetails.toolTip != shown.details {detailPanel.close()}
        readingDetails.toolTip=shown.details;readingDetails.isHidden=shown.details.isEmpty
        readingDetails.setAccessibilityHelp(shown.details)
        hint.stringValue=shown.hint;hint.isHidden=shown.hint.isEmpty;values.stringValue=shown.values;values.isHidden=shown.values.isEmpty
        if checking {shown.primaryEnabled=false;title.stringValue="Checking instrument options and ports…"}
        if asked {shown.primary="Finishing…";shown.primaryEnabled=false;title.stringValue="Finishing the instrument session…"}
        primary.title=shown.primary;primary.isEnabled=shown.primaryEnabled
        localPrimary.title=shown.primary;localPrimary.isEnabled=shown.primaryEnabled
        shortcut.isHidden = !shown.primaryEnabled
        shortcut.setAccessibilityLabel("Keyboard shortcut: Space")
        calibrate.isEnabled=state.waiting == .ready;disconnect.isEnabled=state.connected && !asked
        localCalibrate.isEnabled=calibrate.isEnabled;localCalibrate.title="Calibrate  (k)"
        instrumentActions.isHidden = !state.connected
        let supportsPaperWhite=active.reflective && connectedReader?.spectral==true
        paperActions.isHidden = !state.connected || !supportsPaperWhite
        sessionName.placeholderString=suggested(.spot)
        let ready=state.waiting == .ready
        for (key,button) in actionButtons {
            var enabled=ready
            if key=="r"{enabled=enabled && state.last != nil}
            if key=="s"{enabled=enabled && state.last?.spectrum != nil}
            if key=="h"{
                enabled=enabled && state.highResolutionSupported != false && connectedReader?.spectral != false
                button.toolTip=state.highResolutionSupported==false || connectedReader?.spectral==false ? "This instrument doesn’t support high resolution.":"Switch spectral resolution (Argyll key h)."
            }
            if key=="f" || key=="F"{
                let display=[2,3,4,5,6,7].contains(session?.options.mode ?? 0)
                button.isHidden = !display;enabled=enabled && display
            }
            if key=="store" || key=="apply"{enabled=enabled && supportsPaperWhite && (key=="store" || !state.paperSlots.isEmpty)}
            if key=="t"{
                let targeting=state.instrumentName?.localizedCaseInsensitiveContains("JETI")==true || state.instrument.contains{$0.key.localizedCaseInsensitiveContains("target") && $0.value.localizedCaseInsensitiveContains("yes")}
                button.isHidden = !targeting;enabled=enabled && targeting
            }
            button.isEnabled=enabled
        }
        let response=state.waiting.response
        let prompt:String?
        if response == .key,case .unknown(let text)=state.waiting {prompt=text}else{prompt=nil}
        if replyPrompt != prompt {reply.stringValue="";replyPrompt=prompt}
        for control in [reply,send] as [NSControl] {
            control.isHidden=response != .key;control.isEnabled=response == .key
        }
        skipStored.isHidden=response != .stored;skipStored.isEnabled=response == .stored
        responseRow.isHidden=response != .key && response != .stored
        localCalibrate.toolTip=calibrate.isEnabled ? "Starts calibration on the connected instrument (Argyll key k).":"Available when the instrument is ready"
        let status:InstrumentStatus
        switch state.waiting {
        case .disconnected:status = .closed
        case .working:status = state.heard ? .busy:.starting
        case .calibrate,.instrumentCalibration,.problem(.needsCalibration):status = .calibration
        case .ready,.whiteReference:status = .ready
        case .unknown:status = .input
        case .problem(.communication):status = .communication
        case .problem:status = .problem
        }
        let details=state.connected ? state.instrument.map{$0.key+" · "+$0.value}+[state.condition+" requested",shown.title]:[shown.title]
        console.showStatus(status,detail:details.joined(separator:"\n"),simulated:state.simulated != nil)
        newSample.isEnabled = !averagingTarget && !state.readings.isEmpty;export.isEnabled = state.hasResults
        let reference=state.reference
        let referenceReadings=reference.map{state.readings.filter($0.contains)} ?? []
        let standIn=referenceReadings.contains(where:\.simulated),madeUp=reference?.simulated==true || referenceReadings.contains{$0.simulatedReference==true}
        saveCheck.isEnabled=state.reference.map{$0.project != nil && state.comparison(reference:$0.key) != nil && !$0.simulated} ?? false
        saveCheck.toolTip=madeUp ? "Project checks need a measured baseline. This baseline uses simulated readings."
            :standIn ? "Project checks exclude readings from a simulated instrument."
            :state.reference.map{$0.readOnlyComparison || $0.wanted && !$0.wantedList}==true ? "Saves the check with the project that holds the chart.":"Saves the check with the project that supplied the baseline readings."
        if state.reference==nil && state.includesSimulation {saveCheck.toolTip="This session includes simulated readings or a simulated baseline. Export a separate session for review."}
        let projectAvailable=projectSpotFolder?() != nil
        if projectAvailable && state.hasResults && !state.includesSimulation && state.reference==nil {saveCheck.isEnabled=true;saveCheck.toolTip="Saves these readings to the open project."}
        saveSession.isEnabled = state.hasResults
        notice.text=state.connected ? state.simulated.map(SimulatedInstrument.notice):simulated?.notice
        if let saved,saved.readings != state.readings {self.saved=nil}

        let listing=reference?.wanted==true
        revealReference.isHidden=reference?.fileURL==nil;revealReference.toolTip=reference?.fileURL?.path
        // A printed chart preserves the wanted colors as issued
        editWanted.isEnabled=reference?.wantedList==true && state.target != nil;newChart.isEnabled=reference?.wantedList==true
        let wanted:CGFloat=reference==nil ? 0:min(190,CGFloat(chartView.rows.count)*20+12+34+6)
        chartHeight.constant=wanted;chartMost.constant=wanted;chartLeast.constant=min(wanted,90)
        chartBox.isHidden=reference==nil
        chartView.selected=state.target?.name
        copyLab.isEnabled=state.target != nil
        chartView.done=Set(referenceReadings.filter(\.used).compactMap{$0.patch?.name})
        if let target=state.target {chartNote.stringValue=(listing ? "":"Patch ")+target.name+" selected."}
        else if listing {chartNote.stringValue="Click a color or use the arrow keys."}
        else {chartNote.stringValue=(chartView.inSourceOrder ? "":"Strips run left to right here. ")+"Click a patch or use the arrow keys."}
        if chartView.inSourceOrder {chartNote.stringValue="File order · "+chartNote.stringValue}
        if reference?.readOnlyComparison==true {
            let prediction=reference?.patches.first?.absoluteD50ProfileSHA256 != nil
            closest.title="Compare to Patch…"
            closest.isEnabled=state.target != nil && state.readings.contains{$0.used && $0.basis==SpotOptions().basis}
            closest.toolTip=prediction ? "Compare a measured sample with the ICC prediction. The sample keeps its original reference.":"Select the intended patch, then compare a sample you already measured with its estimate."
            closest.setAccessibilityHelp(closest.toolTip)
            referenceNote.stringValue=prediction ? "ICC prediction · Absolute D50":"Choose the printed patch. Its estimate is a guide."
        }else{
            referenceNote.stringValue=reference.map{listing ? ($0.patches.count==1 ? "1 color":"\($0.patches.count.formatted()) colors"):($0.patches.count==1 ? "1 patch":"\($0.patches.count.formatted()) patches")+" · "+($0.condition ?? "condition not recorded")+($0.simulated ? " · simulated":"")} ?? "Choose a chart to check a printed patch."
        }

        if let destination=reference?.destination {
            referenceNote.stringValue+=" · Saves to “"+destination+"”"
            if !madeUp && !standIn {saveCheck.toolTip="Save this check to “"+destination+"”."}
        }else if reference?.purposeSHA256 != nil {
            referenceNote.stringValue+=" · Outside the project library"
            saveCheck.toolTip="Open the chart folder registered in a project to save a check."
        }
        referenceNote.toolTip=referenceNote.stringValue
        referenceSummary.isHidden=reference==nil
        saveCheck.superview?.isHidden=reference==nil && (!projectAvailable || !state.hasResults)
        referenceSummary.stringValue=state.referenceSummary ?? ""
        referenceSummary.toolTip=referenceSummary.stringValue
        let destination=reference?.project.flatMap{projectTitle?($0)} ?? reference?.destination
        saveCheck.title=reference==nil ? "Save to Project":"Save Check to "+(destination ?? "Project")
        saveCheck.setAccessibilityLabel(saveCheck.title)
        conditionMenu.selectItem(withTitle:requested)
        for item in conditionMenu.itemArray {
            let unsupported=(knownReader?.conditions.contains(item.title)==false || (item.title=="M3" && polarised==false))
            item.isEnabled = !unsupported
            if unsupported {
                item.toolTip=item.title=="M3" ? InstrumentCapabilities.m3Unavailable:"This reader cannot select this condition. Use Instrument default or choose a different reader."
            }else{item.toolTip=SpotSurface.explain(item.title)}
        }
        var notes=[String]()
        if options.usesMCondition {
            notes.append(SpotSurface.explain(requested))
            if requested=="M3",knownReader?.family=="i1pro3" || knownReader==nil {notes.append("For i1Pro 3, M3 requires the Plus model.")}
        }
        else {notes.append("\(options.measurementCondition(requested)) ignores the M condition.")}
        if let knownReader,knownReader.spectral != true {notes.append((state.connected && active != options ? "After reconnecting, color values only.":"Color values only.")+" Spectrum export and brightener compensation need a spectral reader.")}
        if options.basis != SpotOptions().basis {notes.append("Patch comparisons need reflective D50 Lab with the 2° observer.")}
        if options.usesMCondition,let baseline=reference?.condition {
            if baseline==requested {notes.append("The baseline used "+baseline+".")}
            else if requested==ChartAcquisition.native {notes.append("The baseline used "+baseline+". The reader’s default M condition is unverified.")}
            else if baseline==ChartAcquisition.native {notes.append("The baseline used Instrument default. Its M condition is unverified. You selected "+requested+".")}
            else {notes.append("The baseline used "+baseline+". You selected "+requested+". This can affect the comparison.")}
        }
        else if options.usesMCondition,let reference,!listing,!reference.readOnlyComparison {notes.append(Self.unrecordedCondition)}
        if state.connected,active != options || options.measurementCondition(requested) != state.condition {notes.append("Reconnect to apply this change.")}
        conditionNote.stringValue=notes.joined(separator:" ")
        conditionMenu.setAccessibilityHelp(conditionNote.stringValue)
        perSampleMenu.selectItem(withTitle:String(state.perSample))
        averagingField?.isHidden=averagingTarget;perSampleMenu.isEnabled = !averagingTarget
        clearPatch.isHidden = !averagingTarget
        if let target=state.target,averagingTarget {
            clearPatch.title=target.wanted ? "Clear Color Selection":"Clear Patch Selection"
            averagingNote.stringValue=target.name+" · Readings with the same settings are averaged together."
        }else if state.perSample<=1 {averagingNote.stringValue="Each reading starts a new sample."}
        else {
            let detail=active.reflective ? (surface.texture == .textured ? " Position and angle to the weave can affect the result.":" Measure different spots to capture variation across the print."):""
            averagingNote.stringValue="Each sample averages up to \(state.perSample) readings."+detail
        }
        averagingNote.isHidden=false
        if let instrument=state.instrument.first {
            instrumentNote.stringValue=instrument.key+": "+instrument.value+(state.simulated==nil ? "\nAs reported by the instrument.":"\nSimulated instrument.")
            instrumentNote.toolTip=state.instrument.map{$0.key+": "+$0.value}.joined(separator:"\n")
        }else{
            instrumentNote.stringValue=state.connected ? (state.heard ? "No instrument details available.":"Connecting…"):"Not connected."
            instrumentNote.toolTip=nil
        }

        showResult()
        let prior=selectedReadingRow
        let updated=Self.rows(state)
        if let prior,displayedCount != state.observationCount || !updated.indices.contains(table.selectedSourceRow) ||
            updated[table.selectedSourceRow].reading != prior.reading || updated[table.selectedSourceRow].group != prior.group {table.deselectAll(nil)}
        rows=updated;displayedCount=state.observationCount
        for column in table.tableColumns {
            let key=column.identifier.rawValue
            guard ["name","l","a","b","difference"].contains(key),fittedWidths[key].map({abs($0-column.width)<1}) ?? true else{continue}
            let font=NSFont.monospacedDigitSystemFont(ofSize:NSFont.preferredFont(forTextStyle:.callout).pointSize,weight:.semibold)
            let widths=rows.map{row -> CGFloat in
                let value:String
                if key=="name"{value=row.displayName}
                else{let number=["l":row.now?.l,"a":row.now?.a,"b":row.now?.b,"difference":row.difference][key] ?? nil;value=number.map{String(format:"%.1f",$0)} ?? ""}
                return (value as NSString).size(withAttributes:[.font:font]).width+(key=="name" && row.member ? 12:0)
            }
            let ideal=min(key=="name" ? 320:140,max(column.minWidth,column.headerCell.cellSize.width,ceil(widths.max() ?? 0)+16))
            if abs(ideal-column.width)>=1 {column.width=ideal}
            fittedWidths[key]=column.width
        }
        table.tableColumn(withIdentifier:.init("condition"))?.isHidden = Set(rows.compactMap(\.condition)).count<2
        let comparing=state.readings.contains{$0.patch != nil},averaging=rows.contains{$0.average}
        table.tableColumn(withIdentifier:.init("name"))?.title=comparing ? "Patch":"Sample"
        let compared=state.samples.compactMap(\.patch)
        table.tableColumn(withIdentifier:.init("earlier"))?.title=SpotReference.columnTitle(compared)
        table.tableColumn(withIdentifier:.init("earlier"))?.isHidden = !comparing
        table.tableColumn(withIdentifier:.init("difference"))?.isHidden = !comparing
        table.tableColumn(withIdentifier:.init("use"))?.isHidden = !averaging
        table.reloadData()
        if let width=table.enclosingScrollView?.contentSize.width,width>0,table.frame.width>width {
            table.sizeToFit()
        }
        updateAssignment()
        if let url=spectrumDestination,let feedback=state.commandFeedback,feedback.hasPrefix("Writing file '") {
            if feedback=="Writing file '"+url.path+"' succeeded",FileManager.default.fileExists(atPath:url.path) {
                lastExport=url;revealExport.isHidden=false;revealExport.toolTip=url.path
            }
            spectrumDestination=nil
        }else if !state.connected || state.waiting == .ready {spectrumDestination=nil}

        view.window?.toolbar?.validateVisibleItems()
        if shown.primary != shownPrimary {shownPrimary=shown.primary;onCommands?()}
        onProgress?()
    }
    static func rows(_ state:SpotReadState)->[Row] {
        var rows=state.samples.flatMap{sample->[Row] in
            // Keep a lone excluded reading selectable so it can be restored
            let lone=sample.readings.count==1 && sample.readings[0].used,mark=sample.readings[0].simulated ? " · simulated":sample.readings[0].simulatedReference==true ? " · simulated baseline":""
            let filter=sample.readings[0].emissionFilterFailed==true ? " · emission filter failed":""
            let head=Row(name:(lone ? sample.name:sample.name+" average")+mark+filter,condition:sample.readings.first?.condition,earlier:sample.patch?.lab,now:sample.lab,difference:sample.difference,
                         reading:lone ? sample.readings[0].number:nil,average:!lone,referenceLabel:sample.patch?.description,group:sample.group,white:sample.readings[0].labWhite)
            let suffix=state.photometry.isEmpty ? "":" · "+sample.name
            return lone ? [head]:[head]+sample.readings.map{reading in
                Row(name:"Reading \(reading.number)"+suffix,condition:reading.condition,now:reading.lab,reading:reading.number,used:reading.used,member:true,group:sample.group,white:reading.labWhite)
            }
        }
        if !state.photometry.isEmpty {
            let groups=Dictionary(uniqueKeysWithValues:state.samples.map{($0.group,$0.readings.last?.number ?? 0)})
            rows += state.photometry.map{Row(name:String(format:"#%d · Y %.4f · L* %.2f",$0.number,$0.y,$0.lightness),condition:$0.condition,reading:$0.number)}
            func order(_ row:Row)->Int {row.reading ?? row.group.flatMap{groups[$0]} ?? 0}
            rows.sort{order($0)>order($1)}
        }
        return rows
    }
    private var displayedCount=0
    private var selectedReadingRow:Row? {
        let index=table.selectedSourceRow
        return rows.indices.contains(index) ? rows[index]:nil
    }
    private var assignmentReading:SpotReading? {
        guard let selected=selectedReadingRow else{return state.last}
        guard !selected.average else{return nil}
        return state.readings.first{$0.number==selected.reading}
    }
    private var averagingTarget:Bool {state.target != nil && (session?.options ?? options).basis==SpotOptions().basis}
    private func confirmAssignment() {
        guard let window=view.window,window.attachedSheet==nil,let reading=assignmentReading,
              let move=state.proposedMove(reading),let destination=move.after.patch?.name else{return}
        let original=workspace,alert=NSAlert()
        alert.messageText="Move reading \(reading.number) from \(reading.sample) to \(destination)?"
        alert.informativeText=String(format:"Closest match · %.1f ΔE00. ",move.distance)+"The next reading will also use \(destination)."+(reading.used ? "":" This reading will stay excluded.")
        alert.addButton(withTitle:"Move Reading");alert.addButton(withTitle:"Cancel")
        alert.beginSheetModal(for:window){[weak self] response in
            guard let self,response == .alertFirstButtonReturn,workspace==original else{return}
            apply(move,undo:false)
        }
    }
    private func apply(_ move:SpotReadState.Move,undo:Bool) {
        var applied=false
        change{state in
            applied=state.apply(move,undo:undo)
            state.commandFeedback=applied ? nil:"The reading or reference changed. Select the reading and try again."
        }
        guard applied,let manager=view.window?.undoManager else{return}
        let original=workspace
        manager.registerUndo(withTarget:self){page in
            if page.workspace==original {page.apply(move,undo:!undo)}
        }
        manager.setActionName("Move Reading")
    }
    private var selectedSample:SpotSample? {
        guard let row=selectedReadingRow else{return state.current}
        guard let group=row.group,let sample=state.samples.first(where:{$0.group==group}) else{return nil}
        guard row.member,let reading=sample.readings.first(where:{$0.number==row.reading}) else{return sample}
        return SpotSample(group:group,name:sample.name,patch:sample.patch,readings:[reading])
    }
    private func updateAssignment() {
        guard state.reference?.readOnlyComparison != true else{return}
        let listing=state.reference?.wanted==true,reading=assignmentReading
        closest.isEnabled=state.reference != nil && reading?.basis==SpotOptions().basis
        let explicit=selectedReadingRow?.reading != nil
        closest.title="Assign Last Color Reading…"
        let target=listing ? "wanted color":"patch"
        if let reading {
            if explicit {closest.title="Assign Reading \(reading.number)…"}
            let which=explicit ? "the selected reading":"the latest reading"
            closest.toolTip="Move \(which) (#\(reading.number)) to the closest \(target) and select it for the next reading."
        }else if selectedReadingRow?.average==true {closest.toolTip="Select one color reading to reassign it."}
        else {closest.toolTip=luminanceNotice ?? "Measure a color or select a color reading to compare."}
        closest.setAccessibilityHelp(closest.toolTip)
        if state.reference != nil,let warning=luminanceNotice {referenceNote.stringValue=warning}
        else if let original=referenceNote.toolTip {referenceNote.stringValue=original}
    }
    private var luminanceNotice:String? {
        guard let row=selectedReadingRow else{return state.luminanceNotice}
        guard row.group==nil,let number=row.reading else{return nil}
        return "Reading #\(number) has luminance only. Select a color reading to compare."
    }
    func tableViewSelectionDidChange(_ notification:Notification) {updateAssignment()}
    func numberOfRows(in tableView:NSTableView)->Int {rows.count}
    func tableView(_ tableView:NSTableView,didAdd rowView:NSTableRowView,forRow row:Int){WorkspacePalette.shadeStripedRow(rowView,at:row)}
    func tableView(_ tableView:NSTableView,viewFor column:NSTableColumn?,row index:Int)->NSView? {
        guard let key=column?.identifier.rawValue,rows.indices.contains(index) else{return nil}
        let row=rows[index],size=NSFont.preferredFont(forTextStyle:.callout).pointSize
        if key=="use" {
            guard let number=row.reading,row.member else{return nil}
            let id=NSUserInterfaceItemIdentifier("spot-use")
            let box=(tableView.makeView(withIdentifier:id,owner:nil) as? NSButton) ?? NSButton(checkboxWithTitle:"",target:self,action:#selector(toggleUsed(_:)))
            box.identifier=id;box.tag=number;box.state=row.used ? .on:.off
            box.setAccessibilityLabel("Use "+row.name+" in the average")
            return box
        }
        func number(_ value:Double?)->String {value.map{String(format:"%.1f",$0)} ?? ""}
        let cell:SwatchCell
        switch key {
        case "earlier":cell=SwatchCell.render(in:tableView,text:"",color:SpotSwatchView.color(row.earlier),hint:row.referenceLabel,font:nil)
        case "now":
            let preview=SpotSwatchView.color(row.now,white:row.white)
            let hint=row.emptyAverage ? SpotReadState.includeReadingHint:preview==nil ? "Preview unavailable":"Color-managed Lab preview · "+row.white
            cell=SwatchCell.render(in:tableView,text:preview==nil ? "—":"",color:preview,hint:hint,font:nil,alignment:.center)
        case "condition":cell=SwatchCell.render(in:tableView,text:row.condition ?? "",color:nil,hint:nil,font:.systemFont(ofSize:size))
        case "name":
            let font=NSFont.systemFont(ofSize:size,weight:row.average ? .semibold:.regular)
            cell=SwatchCell.render(in:tableView,text:row.displayName,color:nil,hint:row.displayName,font:font)
            if row.member {
                let paragraph=NSMutableParagraphStyle()
                paragraph.firstLineHeadIndent=12;paragraph.lineBreakMode = .byTruncatingTail
                cell.textField?.attributedStringValue=NSAttributedString(string:row.displayName,attributes:[.font:font,.paragraphStyle:paragraph])
            }
        default:
            let value=["l":row.now?.l,"a":row.now?.a,"b":row.now?.b,"difference":row.difference][key] ?? nil
            cell=SwatchCell.render(in:tableView,text:number(value),color:nil,hint:nil,font:.monospacedDigitSystemFont(ofSize:size,weight:row.average ? .semibold:.regular),alignment:.right)
        }
        cell.textField?.textColor=key=="name" && !row.used ? .secondaryLabelColor:.labelColor
        cell.chip.alphaValue=1
        return cell
    }
    @objc private func toggleUsed(_ sender:NSButton) {
        let number=sender.tag,used=sender.state == .on
        change{$0.setUsed(used,reading:number)}
    }

    // MARK: Settings
    private func surfaceChanged() {
        let brightened=SpotSurface.Brighteners.allCases[brighteners.selection]
        let textured=SpotSurface.Texture.allCases[texture.selection]
        let changedBrighteners=brightened != surface.brighteners,changedTexture=textured != surface.texture
        surface.brighteners=brightened;surface.texture=textured
        if changedBrighteners,manualCondition==nil,state.reference?.condition==nil {preferredCondition=surface.condition}
        let count=surface.readingsPerSample
        if changedTexture && !manualCount {change{$0.perSample=count}}else{update()}
    }
    @objc private func conditionChanged() {preferredCondition=conditionMenu.titleOfSelectedItem ?? requested;manualCondition=preferredCondition;update()}
    @objc private func perSampleChanged() {
        guard !averagingTarget else{return}
        let count=Int(perSampleMenu.titleOfSelectedItem ?? "") ?? 1
        manualCount=true;change{$0.perSample=count}
    }

    // MARK: Earlier readings
    func listSources() {
        let estimates=charts()
        listed=estimates+sources()
        let chosen=state.reference
        defer{referenceMenu.showFullTitle()}
        referenceMenu.removeAllItems();referenceMenu.addItem(withTitle:"Nothing")
        for (index,source) in estimates.enumerated() {
            let item=NSMenuItem(title:source.name,action:nil,keyEquivalent:"");item.tag=index+1
            item.representedObject=source.id;referenceMenu.menu?.addItem(item)
        }
        let open=NSMenuItem(title:"Open Chart Estimates…",action:nil,keyEquivalent:"");open.tag = -5;referenceMenu.menu?.addItem(open)
        let colours=NSMenuItem(title:SpotReference.wantedName,action:nil,keyEquivalent:"");colours.tag = -3;referenceMenu.menu?.addItem(colours)
        if listed.count>estimates.count {referenceMenu.menu?.addItem(.separator())}
        for index in estimates.count..<listed.count {
            let source=listed[index]
            let item=NSMenuItem(title:"Readings · "+source.name,action:nil,keyEquivalent:"");item.tag=index+1
            item.representedObject=source.id;referenceMenu.menu?.addItem(item)
        }
        referenceMenu.menu?.addItem(.separator())
        let other=NSMenuItem(title:"Other Readings…",action:nil,keyEquivalent:"");other.tag = -1;referenceMenu.menu?.addItem(other)
        let chart=NSMenuItem(title:"Wanted Colors Chart…",action:nil,keyEquivalent:"");chart.tag = -4;referenceMenu.menu?.addItem(chart)
        guard let chosen else{referenceMenu.selectItem(at:0);return}
        if chosen.wantedList {referenceMenu.selectItem(withTag:-3);return}
        let sourceID=chosen.estimated ? chosen.occurrence:chosen.project
        if let sourceID,!chosen.wanted,chosen.printedLayout != nil,
           let match=referenceMenu.itemArray.first(where:{($0.representedObject as? UUID)==sourceID && ($0.tag<=estimates.count)==chosen.estimated}) {
            match.toolTip=chosen.fileURL?.lastPathComponent ?? chosen.name
            match.identifier=chosen.occurrence.map{.init($0.uuidString)}
            referenceMenu.select(match)
        }else{
            let item=NSMenuItem(title:chosen.name,action:nil,keyEquivalent:"")
            item.tag = -2;item.representedObject=chosen.key
            referenceMenu.menu?.insertItem(item,at:1);referenceMenu.select(item)
        }
    }
    @objc private func chooseReference() {
        let tag=referenceMenu.selectedItem?.tag ?? 0
        if tag == -2 {return}
        if tag == -5 {
            listSources()
            guard let window=view.window else{return}
            let panel=NSOpenPanel();panel.allowedContentTypes=[UTType(filenameExtension:"ti2")].compactMap{$0}
            panel.message="Choose the TI2 used to print this chart. It must include Lab or XYZ estimates."
            panel.beginSheetModal(for:window){[weak self] answer in
                guard let self,answer == .OK,let url=panel.url else{return}
                self.compare(at:url){
                    guard let table=try WorkTable.read(url).first else{throw WorkError("The selected TI2 contains no patches. Choose the original chart.")}
                    return try SpotReference(estimates:table,url:url)
                }
            }
            return
        }
        if tag == -3 {
            if wanted.all.isEmpty {listSources();askWanted()} else {showWanted(choosing:nil)}
            return
        }
        if tag == -4 {
            listSources()
            guard let window=view.window else{return}
            let panel=NSOpenPanel();panel.canChooseFiles=false;panel.canChooseDirectories=true;panel.message="Choose the folder of a chart made from wanted colors."
            panel.beginSheetModal(for:window){[weak self] answer in
                guard let self,answer == .OK,let url=panel.url else{return}
                self.compareWantedChart(url)
            }
            return
        }
        if tag == -1 {
            listSources()
            guard let window=view.window else{return}
            let panel=NSOpenPanel();panel.allowedContentTypes=[UTType(filenameExtension:"ti3")].compactMap{$0};panel.message="Choose the chart readings to compare with."
            panel.beginSheetModal(for:window){[weak self] answer in
                guard let self,answer == .OK,let url=panel.url else{return}
                self.compare(at:url){
                    guard let table=try WorkTable.read(url).first else{throw WorkError("This file has no patch readings.")}
                    return try SpotReference(name:url.lastPathComponent,table:table,condition:nil,key:url.path,fileURL:url)
                }
            }
            return
        }
        if tag==0 {compare(nil)} else if listed.indices.contains(tag-1) {compare(listed[tag-1].load)}
    }
    private func compareWantedChart(_ folder:URL) {
        compare(at:folder) {
            let reference=try SpotReference(wantedChart:folder)
            let options=self.chartOwners?(reference) ?? []
            func linked(_ owner:SpotChartOwner)throws->SpotReference {
                let choice=try SpotReference(wantedChart:folder,owner:owner)
                guard choice.digest==reference.digest,choice.purposeSHA256==reference.purposeSHA256 else{
                    throw WorkError("The wanted colors chart changed. Choose the folder again.")
                }
                return choice
            }
            guard let only=options.first else{return reference}
            if options.count==1 {return try linked(only)}
            let sources=options.map{item -> Source in (item.label,item.occurrence,{try linked(item)})}
            throw Undecided(message:"Which project should receive checks for this chart?",sets:sources,choosingProject:true)
        }
    }
    /// Changing the baseline preserves the references of existing observations
    func compare(at file:URL?=nil,_ load:(()throws->SpotReference)?) {
        do{
            let reference=try load?()
            preferredCondition=reference?.condition ?? manualCondition ?? surface.condition
            chartView.show(reference);saved=nil
            change{$0.reference=reference}
            listSources();chartResized()
        }catch let undecided as Undecided {
            listSources()
            guard let window=view.window else{return}
            let alert=NSAlert();alert.messageText=undecided.message
            alert.informativeText=undecided.choosingProject ? "These projects share the selected chart folder. Checks stay separate for each project.":"The selected set supplies the baseline for new readings. Existing readings keep their original reference."
            let sets=NSPopUpButton();sets.setAccessibilityLabel(undecided.choosingProject ? "Project for checks":"Chart readings")
            for choice in undecided.sets {
                let item=NSMenuItem(title:choice.name,action:nil,keyEquivalent:"")
                item.representedObject=choice.id;sets.menu?.addItem(item)
            }
            sets.lineBreakMode = .byTruncatingMiddle
            alert.fitAccessory(sets,relativeTo:window,preferredWidth:320)
            alert.addButton(withTitle:"Compare");alert.addButton(withTitle:"Cancel")
            choosing=(alert,sets)
            alert.beginSheetModal(for:window){[weak self] response in
                guard let self else{return}
                self.choosing=nil
                guard response == .alertFirstButtonReturn,undecided.sets.indices.contains(sets.indexOfSelectedItem) else{return}
                let load=undecided.sets[sets.indexOfSelectedItem].load
                // Wait for this sheet to close before a load error can present another
                DispatchQueue.main.async {self.compare(at:file,load)}
            }
        }catch{
            listSources()
            if let window=view.window {failureAlert(error,operation:"Couldn’t open the Spot Read baseline",at:file).beginSheetModal(for:window)}
        }
    }

    // MARK: Wanted colors
    private func showWanted(choosing name:String?) {
        guard !wanted.all.isEmpty else{compare(nil);return}
        let reference=SpotReference(wanted:wanted.all)
        compare{reference}
        if let patch=reference.patches.first(where:{$0.name==name}) {change{$0.target=patch}}
    }
    // Wanted colors retain Lab and condition without a simulation flag
    private var latestMeasured:(lab:Lab,condition:String)? {
        guard let sample=selectedSample,sample.used.allSatisfy({!$0.simulated && $0.paperWhite==nil && $0.basis==SpotOptions().basis}),let lab=sample.lab,let condition=sample.readings.last?.condition else{return nil}
        return (lab,condition)
    }
    private func askWanted(editing:Bool=false) {
        guard let window=view.window,window.attachedSheet==nil else{return}
        if let recovery=wanted.recoveryPrompt {
            let alert=NSAlert()
            alert.messageText="Recover wanted colors?"
            alert.informativeText=recovery
            alert.addButton(withTitle:"Cancel")
            alert.addButton(withTitle:"Recover List")
            alert.beginSheetModal(for:window){[weak self] response in
                guard response == .alertSecondButtonReturn else{return}
                DispatchQueue.main.async {
                    guard let self,self.view.window===window else{return}
                    do {
                        try self.wanted.recover()
                        if !self.wanted.all.isEmpty {self.showWanted(choosing:self.state.target?.name)}
                        self.askWanted(editing:editing)
                    }catch{failureAlert(error,operation:"Couldn’t recover the wanted colors").beginSheetModal(for:window)}
                }
            }
            return
        }
        let old=editing ? wanted.all.first{$0.name==state.target?.name}:nil
        if editing,old==nil {return}
        let form=WantedColorForm(editing:old,latest:latestMeasured){[weak self] color in
            guard let self else{return}
            let kept=try old.map{try self.wanted.replace($0.name,with:color)} ?? self.wanted.add(color)
            if let old,old.lab==kept.lab,old.condition==kept.condition {self.change{$0.renameWanted(old,to:kept.name)}}
            self.showWanted(choosing:kept.name)
        } remove:{[weak self] in
            guard let self,let old else{return}
            try self.wanted.delete(old.name);self.showWanted(choosing:nil)
        }
        if let warning=luminanceNotice {
            form.useLatest.toolTip=warning;form.useLatest.setAccessibilityHelp(warning)
            form.problem.stringValue=warning;form.problem.isHidden=false
        }else if latestMeasured==nil,let sample=selectedSample {
            let reason=sample.used.contains(where:{$0.paperWhite != nil}) ? "“Use Reading” needs a reading without brightener compensation. This color would lose its paper white and simulated illuminant.":sample.used.contains(where:\.simulated) ? "This sample includes readings from a simulated instrument. Measure a sample with a physical instrument to use it here.":sample.used.isEmpty ? "Include at least one reading in the sample average.":"“Use Reading” requires reflective D50 Lab with the standard 2° observer."
            form.useLatest.toolTip=reason;form.useLatest.setAccessibilityHelp(reason)
            form.problem.stringValue=reason;form.problem.isHidden=false
        }
        if !form.problem.isHidden,let body=form.sheet.contentView {form.sheet.setContentSize(body.fittingSize)}
        wantedForm=form
        window.beginSheet(form.sheet){[weak self] _ in self?.wantedForm=nil}
    }

    private func askChart() {
        guard let window=view.window,window.attachedSheet==nil,state.reference?.wantedList==true else{return}
        let form=WantedChartForm(colors:wanted.all,profiles:chartProfiles()){[weak self] profile,rows in
            self?.layOutChart?(profile,rows){folder in self?.compareWantedChart(folder)}
        }
        chartForm=form
        form.fit(in:window)
        window.beginSheet(form.sheet){[weak self] _ in self?.chartForm=nil}
    }

    // MARK: Commands
    func runPrimary() {
        guard primary.isEnabled else{return}
        switch primary.title {
        case "Connect":connect()
        case "Reconnect":endSession();reconnecting=session != nil
        case "Choose File…":chooseSpectrumFile(suggestion:"")
        case "Use Saved Readings":dispatch(" ")
        default:session?.read()
        }
    }
    func connect() {
        guard session==nil else{return}
        withContext(refresh:true){[weak self] context in self?.connect(using:context)}
    }
    private func connect(using context:SpotOptions.Context){
        guard session==nil,canStartInstrument?() != false else{return}
        do{
            let selected=options.measurementCondition(requested)
            knownReader=context.capabilities(override:options.values["-c"]);update()
            if selected=="M3",requested != "M3" {throw WorkError(InstrumentCapabilities.m3Unavailable)}
            let oneShot=options.oneShot,initial=idle.readings.count+idle.photometry.count
            lastDevice=context.help.map{($0.executable,context.device(override:options.values["-c"]))}
            console.beginning(tool:"spotread",model:simulated?.name ?? lastDevice?.port,simulated:simulated != nil || instrument != nil,mode:SpotOptions.capture[options.mode]+(options.reflective ? " · "+options.measurementCondition(requested):""),usage:context.help?.text)
            let made=try SpotReadSession(state:idle,condition:requested,executable:instrument ?? context.help?.executable,simulating:simulated,options:options,context:context){[weak self] state,status,issue in
                guard let self else{return}
                let measured=state.readings.count+state.photometry.count>initial
                let planned=oneShot && status==0 && (measured || state.calibrated)
                let unasked = !self.asked && !planned,again=self.reconnecting
                let stop="spotread "+(self.session?.signaled==true ? "stopped by signal":"exited with status")+" \(status)."
                let refused=InstrumentCapabilities.rejectedM3(state.condition,output:self.console.lastWords)
                let detail=(refused ? InstrumentCapabilities.m3Unavailable:stop+" Check the Spot Read Console and choose Connect to retry.")+(self.console.lastWords.isEmpty ? "":"\n\n"+self.console.lastWords)
                self.idle=state;self.session=nil;self.asked=false;self.reconnecting=false
                let warning=self.waitingToFinish
                self.waitingToFinish=nil
                if let warning {warning.window.sheetParent?.endSheet(warning.window,returnCode:.cancel)}
                let recovery:String?
                if unasked && self.console.lastWords.localizedCaseInsensitiveContains("error from calibration") {
                    recovery="Calibration failed. Check the calibration tile and the instrument position."
                }else if unasked && self.console.lastWords.localizedCaseInsensitiveContains("communication problem") {
                    recovery="Connection lost. Check the instrument cable before reconnecting."
                }else{recovery=nil}
                if let issue {self.idle.commandFeedback=issue+(unasked ? "\n"+detail:"")}
                else if planned {self.idle.commandFeedback=measured ? "One reading complete. "+state.summary:"Calibration complete. Reconnect to take a reading."}
                else if self.stoppingCalibration {self.idle.commandFeedback="Calibration canceled. "+state.summary}
                else if !unasked {self.idle.commandFeedback=status==0 ? "Instrument disconnected. "+state.summary:stop+" "+state.summary}
                else if let recovery {self.idle.commandFeedback=recovery+" Choose Connect to retry. "+stop}
                else {self.idle.commandFeedback=detail}
                self.stoppingCalibration=false
                self.update()
                let handoff=self.sessionClosed;self.sessionClosed=nil
                let failure=issue.map{failureAlert(WorkError(self.idle.commandFeedback ?? $0),operation:"Couldn’t save all Spot Read output")}
                if let handoff {
                    // The next action can open its own sheet or close the window, so it waits for this alert
                    let finish={
                        guard let failure,let window=self.view.window ?? self.ownerWindow?() else{handoff();return}
                        failure.beginSheetModal(for:window){_ in DispatchQueue.main.async(execute:handoff)}
                    }
                    if warning != nil {DispatchQueue.main.async(execute:finish)} else {finish()}
                }else if let failure,let window=self.view.window ?? self.ownerWindow?(),window.attachedSheet==nil {
                    failure.beginSheetModal(for:window)
                }
                else if again && issue==nil {self.connect()}
                else if unasked,let window=self.view.window ?? self.ownerWindow?(),window.attachedSheet==nil {
                    if let recovery {
                        let alert=NSAlert()
                        alert.messageText=recovery
                        alert.informativeText="Click “Retry” to reconnect. Your readings are still in this session.\n\n"+stop+" See the Spot Read Console for details."
                        alert.addButton(withTitle:"Retry");alert.addButton(withTitle:"Cancel")
                        alert.beginSheetModal(for:window){[weak self] response in
                            if response == .alertFirstButtonReturn {self?.connect()}
                        }
                        return
                    }
                    failureAlert(WorkError(detail),operation:"The Spot Read session ended unexpectedly").beginSheetModal(for:window)
                }
            }
            made.onOutput={[weak self] in self?.console.append($0)}
            made.onChange={[weak self] in
                guard let self else{return}
                update();if state.hasResults {queueDraft()}
            }
            session=made;update()
            view.window?.makeFirstResponder(view)
        }catch{
            if let window=view.window {failureAlert(error,operation:"Couldn’t start Spot Read").beginSheetModal(for:window)}
        }
    }
    /// Requests a disconnect while the session remains available for late results
    func endSession(drainingFor window:NSWindow?=nil) {
        guard let session,!asked else{return}
        if case .calibrate=session.state.waiting {stoppingCalibration=true}
        asked=true;reconnecting=false
        if session.quit() {change{$0.commandFeedback="Finishing the instrument session…"}}
        if let owner=window ?? view.window ?? ownerWindow?(){waitForFinalOutput(session,in:owner)}
    }
    private func waitForFinalOutput(_ active:SpotReadSession,in window:NSWindow) {
        DispatchQueue.main.asyncAfter(deadline:.now()+12){[weak self,weak active,weak window] in
            guard let self,let active,let window,self.session===active,asked else{return}
            guard window.attachedSheet==nil else{waitForFinalOutput(active,in:window);return}
            let alert=NSAlert();waitingToFinish=alert
            alert.messageText="Waiting for the instrument"
            alert.informativeText="Argyll is finishing this session. Stopping now keeps every result received so far. A measurement still in progress may be lost."
            alert.addButton(withTitle:"Keep Waiting")
            let stop=alert.addButton(withTitle:"Stop Instrument")
            stop.hasDestructiveAction=true;stop.keyEquivalent=""
            if self.sessionClosed != nil,self.cancelHandoff != nil{alert.addButton(withTitle:"Return to Spot Read")}
            alert.beginSheetModal(for:window){[weak self,weak active] answer in
                guard let self,let active,self.session===active else{return}
                waitingToFinish=nil
                if answer == .alertSecondButtonReturn {active.stop()}
                else if answer == .alertThirdButtonReturn {sessionClosed=nil;cancelHandoff?();waitForFinalOutput(active,in:window)}
                else {waitForFinalOutput(active,in:window)}
            }
        }
    }
    private func saveToProject() {
        let state=state
        if state.reference==nil,!state.includesSimulation,saveCheck.isEnabled,let folder=projectSpotFolder?(),let window=view.window {
            do {
                let name=readingTitle.isEmpty ? suggested(.spot):readingTitle
                try TargetDestination.validateName(name)
                writeArchive(to:folder.appendingPathComponent(name+".lightpressspot"),in:window,inProject:true)
            }catch{failureAlert(error,operation:"Couldn’t name the Spot Read session").beginSheetModal(for:window)}
            return
        }
        guard saveCheck.isEnabled,let reference=state.reference,let found=state.comparison(reference:reference.key),let save else{return}
        let unit=reference.wanted ? (found.count==1 ? "color":"colors"):(found.count==1 ? "patch":"patches")
        do{saved=("Saved \(found.count) "+unit+" to "+(try save(reference,state.export(reference:reference.key),found)),state.readings);change{$0.commandFeedback=nil}}
        catch{if let window=view.window {failureAlert(error,operation:"Couldn’t save the check for “"+reference.name+"”").beginSheetModal(for:window)}}
    }
    private func chooseSpectrumFile(suggestion:String) {
        guard let window=view.window,window.attachedSheet==nil,let active=session,
              case .unknown(let question)=active.state.waiting,question.hasPrefix("Enter filename") else{return}
        let panel=NSSavePanel()
        panel.title="Save spectrum";panel.nameFieldStringValue=suggestion.isEmpty ? suggested(.spectrum)+".sp":(suggestion as NSString).lastPathComponent
        panel.message="Save the spectrum for this reading."
        if suggestion.hasPrefix("/") {panel.directoryURL=URL(fileURLWithPath:suggestion).deletingLastPathComponent()}
        panel.beginSheetModal(for:window){[weak self,weak active] response in
            guard let self,let active,self.session===active,active.state.waiting == .unknown(question) else{return}
            guard response == .OK,let url=panel.url else{active.send("\r");return}
            do {
                try active.saveSpectrum(to:url)
                self.spectrumDestination=url;self.change{$0.commandFeedback="Saving "+url.lastPathComponent+"…"}
            }catch{failureAlert(error,operation:"Couldn’t save the Spot Read spectrum",at:url).beginSheetModal(for:window)}
        }
    }
    private func askExport() {
        guard let window=view.window,window.attachedSheet==nil else{return}
        let panel=NSSavePanel();panel.allowedContentTypes=[.commaSeparatedText];panel.nameFieldStringValue=(readingTitle.isEmpty ? suggested(.spot):readingTitle)+".csv"
        panel.message="Export Spot Read measurements as a CSV file."
        panel.prompt="Export"
        panel.beginSheetModal(for:window){answer in
            guard answer == .OK,let url=panel.url else{return}
            let snapshot=self.state,owner=self.workspace
            withFileOperation(in:window,title:"Exporting Spot Read measurements…",work:{
                let text=try snapshot.csv
                try Data(text.utf8).write(to:url,options:.atomic)
                return snapshot.observations
            }){result in
                do{
                    let saved=try result.get()
                    guard self.workspace==owner else{return}
                    self.lastExport=url;self.revealExport.isHidden=false;self.revealExport.toolTip=url.path
                    self.exported=saved;self.change{$0.commandFeedback="Exported "+url.lastPathComponent}
                }catch is FileOperationCancelled {}catch{failureAlert(error,operation:"Couldn’t export the Spot Read measurements",at:url).beginSheetModal(for:window)}
            }
        }
    }
    func approveClose(in window:NSWindow,retry:@escaping()->Void)->Bool {
        guard draftFolder != nil else{return approveDiscard(in:window,then:retry)}
        // A final observation can arrive after the quit key
        if isConnected {
            guard window.attachedSheet==nil,sessionClosed==nil else{return false}
            afterDisconnect(in:window,retry)
            return false
        }
        do {try flushDrafts();return true}
        catch {
            guard window.attachedSheet==nil else{return false}
            let alert=failureAlert(error,operation:"Couldn’t save your spot readings")
            alert.informativeText="Your readings are still open. "+alert.informativeText
            alert.addButton(withTitle:"Keep Editing");alert.addButton(withTitle:"Retry")
            alert.beginSheetModal(for:window){if $0 == .alertSecondButtonReturn {DispatchQueue.main.async(execute:retry)}}
            return false
        }
    }
    func approveDiscard(in window:NSWindow,then:@escaping()->Void)->Bool{
        if !unsaved && !isConnected {return true}
        guard window.attachedSheet==nil,sessionClosed==nil else{return false}
        guard unsaved else{
            guard isConnected else{return true}
            afterDisconnect(in:window){if self.approveDiscard(in:window,then:then){then()}}
            return false
        }
        let alert=NSAlert();alert.messageText="Save your spot readings?"
        alert.informativeText=state.summary
        alert.addButton(withTitle:"Save…");alert.addButton(withTitle:"Discard").hasDestructiveAction=true;alert.addButton(withTitle:"Cancel")
        alert.beginSheetModal(for:window){[weak self] response in guard let self else{return}
            if response == .alertFirstButtonReturn {saveArchive(in:window,endingSession:true,completed:then)}
            else if response == .alertSecondButtonReturn {afterDisconnect(in:window){self.exported=self.state.observations;DispatchQueue.main.async(execute:then)}}
        };return false
    }
    func close() {
        NotificationCenter.default.removeObserver(self)
        asked=true;reconnecting=false;session?.stop();console.close()
    }
}
