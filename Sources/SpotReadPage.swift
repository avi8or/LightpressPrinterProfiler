import AppKit
import UniformTypeIdentifiers

extension SpotReadState {
    struct Display:Equatable {
        var tone=ScanProgress.Tone.accent,title="",hint="",values=""
        var earlier:Lab?,now:Lab?
        var wanted=false,white="D50"
        var primary="Read",primaryEnabled=true
    }
    private static func figures(_ label:String,_ values:[Double])->String {
        let chromaticity=label=="Yxy" || label=="Yuv"
        return label.padding(toLength:8,withPad:" ",startingAt:0)+values.enumerated().map{index,value in
            String(format:chromaticity && index>0 ? " %6.4f":" %6.1f",value)
        }.joined()
    }
    /// `requested` describes the next connection and can differ from the active condition
    func display(requested:String,options:SpotOptions=SpotOptions())->Display {
        var shown=Display()
        let compares=options.basis==SpotOptions().basis
        func result() {
            guard let sample=current else{return}
            let used=sample.used.count,left=sample.readings.count-used
            guard let lab=sample.lab else{
                shown.title=sample.name+": all readings excluded"
                shown.hint="Select a reading in the Use column to include it in the average.";return
            }
            shown.now=lab;shown.earlier=sample.patch?.lab;shown.wanted=sample.patch?.wanted==true
            shown.white=sample.used.first?.labWhite ?? ""
            if let patch=sample.patch,let difference=sample.difference {
                shown.title=String(format:"%@ differs by %.1f ΔE00",patch.name,difference)
                let chroma=hypot(lab.a,lab.b)-hypot(patch.lab.a,patch.lab.b)
                // Suppress negative zero at the displayed precision
                func signed(_ value:Double)->String {abs(value)<0.05 ? "0.0":String(format:"%+.1f",value)}
                let side=patch.wanted ? "Wanted":"Baseline"
                shown.hint=side+" on the left, measured on the right. L* "+signed(lab.l-patch.lab.l)+", chroma "+signed(chroma)+"."
                let earlier=sample.readings.last?.referenceCondition ?? patch.condition
                if patch.suppliedByArtist==true,let earlier {shown.hint += " The artist specified "+earlier+" for the reference."}
                let read=sample.readings.last?.condition,across=earlier.flatMap{was in read.flatMap{$0==was ? nil:(was:was,now:$0)}}
                shown.values=Self.figures(side,[patch.lab.l,patch.lab.a,patch.lab.b])+(across.map{"  "+$0.was} ?? "")+"\n"+Self.figures("Measured",[lab.l,lab.a,lab.b])+(across.map{"  "+$0.now} ?? "")
            }else{
                shown.title=used>1 ? "\(sample.name): average of \(used)":sample.name
                var hue=atan2(lab.b,lab.a)*180 / .pi;if hue<0 {hue+=360}
                shown.values=Self.figures("L*a*b*",[lab.l,lab.a,lab.b])+"\n"+Self.figures("L C h",[lab.l,hypot(lab.a,lab.b),hue])
                if used==1,let reading=sample.used.first {
                    shown.values+="\n"+Self.figures("XYZ",reading.xyz)
                    if let space=reading.reportedSpace,let values=reading.reportedCoordinates {shown.values+="\n"+Self.figures(space,values)}
                }
            }
            var notes=[String]()
            if !["D50","D65"].contains(shown.white) {notes.append("Preview unavailable for this Lab reference white.")}
            if sample.used.contains(where:{$0.simulatedReference==true}) {notes.append("Simulated baseline.")}
            if let first=sample.used.first,let white=first.paperWhite {notes.append("Brightener compensation · "+white+" · "+(first.fwaIlluminant ?? "illuminant unknown"))}
            if sample.readings.count>1 {notes.append("\(sample.readings.count) readings taken"+(left>0 ? ", \(left) left out.":"."))}
            if let spread=sample.spread {notes.append(String(format:"Spread: %.1f ΔE00 on average, %.1f maximum.",spread.average,spread.most))}
            if sample.patch==nil,sample.readings.count<perSample {notes.append("\(sample.readings.count) of \(perSample) readings. Read again to continue.")}
            if !notes.isEmpty {shown.hint=(shown.hint.isEmpty ? "":shown.hint+" ")+notes.joined(separator:" ")}
        }
        func ask() {
            let otherReference=last.map{reading in reading.reference != nil && reference?.contains(reading)==false} ?? false
            if compares,let target,last?.patch != target || otherReference {
                shown.title=(target.wanted ? "Read a spot to compare with ":"Read patch ")+target.name;shown.earlier=target.lab;shown.wanted=target.wanted
                shown.hint=String(format:target.wanted ? "Wanted: L* %.1f  a* %.1f  b* %.1f.":"Baseline L* %.1f  a* %.1f  b* %.1f.",target.lab.l,target.lab.a,target.lab.b)
            }else if let last,last.basis==options.basis && !otherReference {result()}
            else {
                shown.title=reference==nil || !compares ? "Read a color":reference?.wanted==true ? "Select a wanted color":"Select a patch to measure"
                shown.hint=(options.reflective && simulated==nil ? "Hold the instrument flat on the spot. ":"")+"Press Space, click “Read”, or use the instrument button if available."
            }
        }
        switch waiting {
        case .disconnected:
            shown.title="Connect an instrument";shown.primary="Connect"
            shown.hint=options.usesMCondition ? "Check the measurement condition, then click “Connect”.":"Click “Connect” to use \(options.measurementCondition(requested))."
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
            if question=="Use saved readings from the instrument?" {
                shown.primary="Use Saved Readings";shown.primaryEnabled=true;shown.title=question;shown.hint="Import the readings on the instrument, or skip them to start a new sample."
            }else if question.hasPrefix("Enter filename") {
                shown.primary="Choose File…";shown.primaryEnabled=true
                shown.title="Save the last spectrum";shown.hint="Choose a name and location for the spectrum file."
            }
        }
        if emissionFilterFailed,waiting == .ready || waiting == .whiteReference {
            shown.tone = .warning
            shown.hint="The emission filter failed. Readings will omit that correction. "+shown.hint
        }
        return shown
    }
    var summary:String {
        guard !readings.isEmpty else{return photometry.isEmpty ? "No readings yet.":(photometry.count==1 ? "1 luminance reading":"\(photometry.count) luminance readings")}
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
            return line
        }
        let count=samples.count,left=readings.filter{!$0.used}.count
        return (count==1 ? "1 sample":"\(count) samples")+" · "+(readings.count==1 ? "1 reading":"\(readings.count) readings kept")+(left>0 ? " · \(left) left out of averages":"")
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
    func show(earlier:Lab?,now:Lab?,tone:NSColor,wanted:Bool=false,white:String="D50") {
        self.earlier=earlier;self.now=now;self.tone=tone;self.white=white;needsDisplay=true
        setAccessibilityElement(true);setAccessibilityRole(.image)
        let left=wanted ? "Wanted color":"Baseline reading"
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
            return String(format:patch.wanted ? "%@, wanted L* %.1f, a* %.1f, b* %.1f":"Patch %@, baseline L* %.1f, a* %.1f, b* %.1f",patch.name,patch.lab.l,patch.lab.a,patch.lab.b)+(patch.condition.map{(patch.suppliedByArtist==true ? ", supplied by artist as ":", read as ")+$0} ?? "")+(patch.place.map{", patch "+$0} ?? "")+(chart.done.contains(patch.name) ? ", read":"")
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
    let chartView=SpotChartView(),chartScroll=NSScrollView(),chartNote=label("",12),table=SortableDataTable(),result=label("",13)
    private lazy var copyLab=WorkButton("Copy Lab Values"){[weak self] in
        if let self,let patch=state.target {chartView.copyLab(patch)}
    }
    let referenceMenu=NSPopUpButton(frame:.zero,pullsDown:false),referenceNote=label("",12)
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
    private let shortcut=label("Press Space",16,.semibold)
    private lazy var localCalibrate=WorkButton("Calibrate instrument"){[weak self] in self?.session?.calibrate()}
    private(set) lazy var calibrate=WorkButton("Calibrate"){[weak self] in self?.session?.calibrate()}
    private(set) lazy var newSample=WorkButton("New Sample"){[weak self] in self?.change{$0.newSample()}}
    private(set) lazy var export=WorkButton("Export…"){[weak self] in self?.askExport()}
    private(set) lazy var saveCheck=WorkButton("Save to Project"){[weak self] in self?.saveToProject()}
    private(set) lazy var disconnect=WorkButton("Disconnect"){[weak self] in self?.endSession()}
    private(set) lazy var closest=WorkButton("Assign to Closest Patch"){[weak self] in self?.change{$0.assignClosest()}}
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
    private(set) var requested="M1"
    private var manualCondition:String?,manualCount=false
    var simulated:SimulatedInstrument? {didSet {instrumentSettingsChanged()}}
    /// Test executable treated as physical input by the measurement model
    var instrument:URL?
    let notice=SimulationNotice()
    var sources:()->[Source]={[]}
    /// Port label from Settings, or nil for spotread’s default
    var selectedPort:()->String?={nil}
    var discover:((Bool,@escaping InstrumentDiscovery.Reply)->Void)?
    private var checking=false,lookup=UUID()
    private var lastDevice:(tool:URL,port:String?)?
    private var knownReader:InstrumentCapabilities?
    func instrumentSettingsChanged(){
        lookup=UUID();checking=false;lastDevice=nil
        knownReader=simulated != nil || selectedPort() != nil ? InstrumentCapabilities(device:selectedPort(),simulation:simulated):nil
        if manualCondition==nil {requested=state.reference?.condition ?? surface.condition}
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
        static func read(_ file:URL)throws->(name:String,state:SpotReadState,csv:String) {
            let archive=try JSONDecoder().decode(Self.self,from:Data(contentsOf:file))
            let state=try archive.restored()
            return (archive.name,state,state.csv)
        }
        static func save(_ snapshot:SpotReadState,to url:URL,inProject:Bool=false)throws->(name:String,ids:Set<UUID>,csv:String) {
            let name=url.deletingPathExtension().lastPathComponent
            if inProject {try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)}
            let archive=Self(version:1,name:name,readings:snapshot.readings,photometry:snapshot.photometry)
            try JSONEncoder().encode(archive).write(to:url,options:inProject ? .withoutOverwriting:.atomic)
            return (name,Set(snapshot.readings.map(\.id)),snapshot.csv)
        }
        func restored()throws->SpotReadState {
            guard version==1 else{throw WorkError("“\(name)” uses Spot Read session version \(version). This app reads version 1. Open the file in a compatible version of Lightpress.")}
            var state=SpotReadState()
            try state.restore(readings,photometry:photometry ?? [])
            return state
        }
    }
    var projectSpotFolder:(()->URL?)?
    private lazy var saveSession=WorkButton("Save Session…"){[weak self] in guard let self,let window=view.window else{return};saveArchive(in:window)}
    private lazy var newSession=WorkButton("New Session…"){[weak self] in self?.replaceSession(nil)}
    var chooseArchiveDestination:(NSWindow,String,@escaping(URL?)->Void)->Void={window,name,chosen in
        let picker=NSSavePanel();picker.allowedContentTypes=[UTType(filenameExtension:"lightpressspot")!];picker.nameFieldStringValue=name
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
                archiveSource=(url,saved.ids);sessionName.stringValue=saved.name;exportedCSV=saved.csv;lastExport=url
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
            replaceSession((archive?.name ?? "",state,state.csv),from:file)
        }
        catch{failureAlert(error,operation:"Couldn’t open the Spot Read session",at:file).beginSheetModal(for:window);return}
    }
    func replaceSession(_ restored:(name:String,state:SpotReadState,csv:String),from file:URL?) {
        guard let window=view.window else{return}
        let replace={
            self.archiveSource=file.map{($0,Set(restored.state.readings.map(\.id)))}
            self.idle=restored.state;self.sessionName.stringValue=restored.name;self.exportedCSV=restored.csv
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
        let state:SpotReadState,name:String,exported:String?,file:URL?,source:(url:URL,ids:Set<UUID>)?
        let saved:(note:String,readings:[SpotReading])?
    }
    private var workspaces=[UUID?:WorkspaceReading]()
    private var currentReading:WorkspaceReading {
        WorkspaceReading(state:state,name:readingTitle,exported:exportedCSV,file:lastExport,source:archiveSource,saved:saved)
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
        return WorkspaceReading(state:restored,name:draft.session.name,exported:draft.exported ? restored.csv:nil,
                                file:draft.file,source:draft.source.map{($0,draft.sourceIDs ?? [])},saved:nil)
    }
    private func queueDraft(){
        guard draftFolder != nil else{return}
        pendingDrafts.insert(workspace)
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
                let exported=reading.exported.map{$0==reading.state.csv} ?? false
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
        workspace=id;idle=next?.state ?? SpotReadState();returnToPatch=nil
        sessionName.stringValue=next?.name ?? "";exportedCSV=next?.exported;lastExport=next?.file;archiveSource=next?.source;saved=next?.saved
        showSession()
    }
    private func showSession(){
        requested=idle.reference?.condition ?? manualCondition ?? surface.condition
        revealExport.isHidden=lastExport==nil;revealExport.toolTip=lastExport?.path
        chartView.show(idle.reference);listSources();update()
    }
    func cancelPendingLookup(){lookup=UUID();checking=false}
    func aimAtPatch(_ reference:SpotReference?,index:Int=0,unreferenced:String?=nil) {
        compare(reference.map{item in {item}})
        if let reference,reference.patches.indices.contains(index){change{$0.target=reference.patches[index]}}
        else if let unreferenced{change{$0.newSample();$0.commandFeedback=unreferenced+" · No baseline for this patch. The reading won’t include a ΔE00 comparison."}}
    }
    private var waitingToFinish:NSAlert?
    private var options=SpotOptions(),exportedCSV:String?
    private let sessionName=LiveTextField(),reply=FormTextField()
    private var fittedWidths=[String:CGFloat]()
    private var actionButtons=[String:NSButton]()
    private lazy var skipStored=WorkButton("Skip Saved Readings  N"){[weak self] in self?.dispatch("N")}
    private var unsaved:Bool {state.hasResults && exportedCSV != state.csv}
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
    struct Row {var name="",condition:String?,earlier:Lab?,now:Lab?,difference:Double?,reading:Int?,used=true,average=false,member=false,wanted=false,group:String?,white=""}

    init(wanted:WantedColors,draftFolder:URL?=nil) {
        self.wanted=wanted;self.draftFolder=draftFolder
        super.init()
        build();showWorkspace(nil)
        sessionName.changed={[weak self] _ in if let self,state.hasResults {queueDraft()}}
        saveSession.toolTip="Lightpress keeps this session on your Mac. Save a separate copy to keep or share."
    }
    var isConnected:Bool {session != nil}
    func isWritingFiles(in folder:URL)->Bool {
        guard let session else{return false}
        let prefix=folder.resolvingSymlinksInPath().standardizedFileURL.path+"/"
        let outputs=SpotOptions.options.filter(\.output).compactMap{session.options.values[$0.flag]}.map{URL(fileURLWithPath:$0)}
        return (outputs+[spectrumDestination].compactMap{$0}).contains{$0.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(prefix)}
    }
    func relocateFiles(from old:URL,to folder:URL) {
        func relocated(_ url:URL)->URL {WorkspaceLocations.relocatedURL(url,from:old,to:folder)}
        if let source=archiveSource {archiveSource=(relocated(source.url),source.ids)}
        lastExport=lastExport.map(relocated);revealExport.toolTip=lastExport?.path
        spectrumDestination=spectrumDestination.map(relocated)
        for (key,path) in options.values where path.hasPrefix("/") {
            options.values[key]=WorkspaceLocations.relocatedPath(path,from:old,to:folder)
        }
        change{$0.relocateReference(from:old,to:folder)}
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
        guard state.connected else{return state.readings.isEmpty ? (simulated==nil ? "No instrument connected":"Simulated instrument, not connected"):state.summary}
        let name=[state.instrumentName,state.serial.map{"S/N "+$0}].compactMap{$0}.joined(separator:" · ")
        return [state.simulated==nil ? nil:"Simulated",name.isEmpty ? nil:name,state.condition+" requested",state.perSample>1 ? "\(state.perSample) readings per sample":nil].compactMap{$0}.joined(separator:" · ")
    }

    // MARK: Layout
    private func build() {
        title.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title2).pointSize,weight:.semibold);title.maximumNumberOfLines=2
        title.setAccessibilityRole(NSAccessibility.Role(rawValue:"AXHeading"))
        hint.font = .preferredFont(forTextStyle:.body);hint.textColor = .secondaryLabelColor;hint.maximumNumberOfLines=3
        values.font = .monospacedSystemFont(ofSize:12,weight:.regular);values.maximumNumberOfLines=4;values.setAccessibilityLabel("Color values")
        for text in [title,hint,values] {text.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)}
        let words=workStack([title,hint,values,workStack([localPrimary,shortcut])],vertical:true);words.spacing=4;words.setHuggingPriority(.init(1),for:.horizontal)
        let band=workStack([swatch,words]);band.spacing=18;band.edgeInsets = .init(top:10,left:20,bottom:10,right:20)
        band.distribution = .fill;band.setAccessibilityLabel("Reading")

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
        copyLab.toolTip="Copy the selected baseline’s Lab values"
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
            column.resizingMask = .userResizingMask
            if ["l","a","b","difference"].contains(id) {column.headerCell.alignment = .right}
            table.addTableColumn(column);column.sortDescriptorPrototype=nil
        }
        table.columnAutoresizingStyle = .noColumnAutoresizing;table.style = .fullWidth;table.intercellSpacing=NSSize(width:3,height:2);table.rowHeight=24;table.usesAlternatingRowBackgroundColors=true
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
        referenceNote.textColor = .secondaryLabelColor;referenceNote.lineBreakMode = .byTruncatingTail
        referenceNote.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let compare=label("Compare with",13);compare.textColor = .secondaryLabelColor
        let subject=workStack([compare,referenceMenu,revealReference,referenceNote]);subject.detachesHiddenViews=true;subject.edgeInsets = .init(top:6,left:20,bottom:8,right:20)

        func menu(_ button:NSPopUpButton,_ titles:[String],_ name:String,_ action:Selector) {
            button.addItems(withTitles:titles);button.target=self;button.action=action;button.setAccessibilityLabel(name)
            button.setContentHuggingPriority(.defaultLow,for:.horizontal)
        }
        for setting in [brighteners,texture] {setting.changed={[weak self] in self?.surfaceChanged()}}
        menu(conditionMenu,[ChartAcquisition.native]+ChartAcquisition.modes.map(\.0),"Measurement condition",#selector(conditionChanged))
        menu(perSampleMenu,(1...8).map(String.init),"Readings per sample",#selector(perSampleChanged))
        // Automatic menu validation would re-enable unsupported M3
        conditionMenu.autoenablesItems=false
        for note in [conditionNote,averagingNote,instrumentNote] {
            note.font = .systemFont(ofSize:12);note.textColor=WorkspacePalette.paneCaption
            note.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        }
        func field(_ name:String,_ control:NSView)->NSStackView {
            let row=workStack([label(name,13),control],vertical:true);row.spacing=2
            control.widthAnchor.constraint(equalTo:row.widthAnchor).isActive=true
            return row
        }
        sessionName.placeholderString=suggested(.spot);sessionName.setAccessibilityLabel("Spot reading name")
        let optionsButton=WorkButton("Session Options…"){[weak self] in
            guard let self else{return}
            withContext(refresh:false){[weak self] context in
                guard let self,let window=view.window,window.attachedSheet==nil else{return}
                knownReader=context.capabilities(override:options.values["-c"]);update()
                SpotOptions.edit(options,in:window,running:isConnected,condition:requested,context:context){[weak self] value in
                    self?.options=value;self?.knownReader=context.capabilities(override:value.values["-c"]);self?.update()
                }
            }
        }
        let actions=workStack([],vertical:true)
        for (key,title) in [("r","Set instrument reference"),("s","Save last spectrum…"),("f","Report calibrated refresh"),("F","Measure refresh"),("h","Toggle high resolution"),("t","Toggle targeting")] {
            let button=WorkButton(title+"  "+key){[weak self] in self?.dispatch(key)};button.controlSize = .small
            actionButtons[key]=button;actions.addArrangedSubview(button)
        }
        for (store,title) in [(true,"Store Paper White…"),(false,"Read With Compensation…")]{
            let button=WorkButton(title){[weak self] in self?.paperWhite(store:store)};actionButtons[store ? "store":"apply"]=button;actions.addArrangedSubview(button)
        }
        reply.placeholderString="Instrument response"
        let send=WorkButton("Send"){[weak self] in guard let self else{return};dispatch(reply.stringValue);reply.stringValue=""}
        let responseRow=workStack([reply,send,skipStored]);responseRow.identifier = .init("spot.response")
        let settings:[NSView]=[inspectorHeading("Surface"),field("Optical brighteners",brighteners),field("Texture",texture),
            inspectorHeading("Condition"),conditionMenu,conditionNote,inspectorHeading("Averaging"),field("Readings per sample",perSampleMenu),averagingNote,
            inspectorHeading("Instrument"),instrumentNote,localCalibrate,optionsButton,actions,responseRow,inspectorHeading("Reading name"),sessionName]
        let panel=workStack(settings,vertical:true);panel.edgeInsets = .init(top:12,left:16,bottom:12,right:16);panel.spacing=8
        for mark in [3,6,9,15] {panel.setCustomSpacing(12,after:settings[mark-1])}
        for row in settings {row.widthAnchor.constraint(equalTo:panel.widthAnchor,constant:-32).isActive=true}
        panel.setAccessibilityLabel("Measurement settings")
        let settingsScroll=NSScrollView(),clip=TopClipView()
        settingsWidth=settingsScroll.widthAnchor.constraint(equalToConstant:260)
        view.postsFrameChangedNotifications=true
        NotificationCenter.default.addObserver(self,selector:#selector(fitSettings),name:NSView.frameDidChangeNotification,object:view)
        settingsScroll.contentView=clip;settingsScroll.documentView=panel
        settingsScroll.hasVerticalScroller=true;settingsScroll.autohidesScrollers=true;settingsScroll.borderType = .noBorder
        settingsScroll.backgroundColor=WorkspacePalette.light(WorkspacePalette.pane,otherwise:.clear)
        panel.translatesAutoresizingMaskIntoConstraints=false
        NSLayoutConstraint.activate([panel.topAnchor.constraint(equalTo:clip.topAnchor),panel.leadingAnchor.constraint(equalTo:clip.leadingAnchor),panel.widthAnchor.constraint(equalTo:clip.widthAnchor)])

        result.lineBreakMode = .byTruncatingTail;result.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        result.setAccessibilityLabel("Summary of readings")
        revealExport.isHidden=true
        let compareButton=WorkButton("Compare Readings…"){[weak self] in self?.compareSamples()}
        let resultBar=workStack([result,draftIssue,saveSession,compareButton,revealExport]);resultBar.detachesHiddenViews=true;resultBar.edgeInsets = .init(top:7,left:20,bottom:7,right:20)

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
        guard let window=view.window,let session,state.waiting == .ready else{return}
        let alert=NSAlert();alert.messageText=store ? "Store paper white":"Read with compensation"
        alert.informativeText=store ? "Measure an unprinted area of this stock. Its letter identifies the paper white for this connection.":"Place the instrument on the printed color on the same stock."
        let slots=NSPopUpButton(),name=FormTextField();name.placeholderString="Paper name"
        let keys=store ? SpotReadState.paperKeys:state.paperSlots.keys.sorted()
        guard !keys.isEmpty else{return}
        for k in keys {slots.addItem(withTitle:k+(state.paperSlots[k].map{" · "+$0} ?? ""))}
        let form=workStack(store ? [slots,name]:[slots]);alert.addButton(withTitle:store ? "Measure Paper White":"Read");alert.addButton(withTitle:"Cancel")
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
        result.stringValue=issue?.components(separatedBy:"\n").first ?? (state.commandFeedback ?? state.summary)+(saved.map{" · "+$0.note} ?? "")
        result.toolTip=issue ?? result.stringValue
        result.textColor=issue != nil ? .systemRed:state.readings.isEmpty ? .secondaryLabelColor:.labelColor
    }
    func update() {
        nameContextChanged?()
        let state=state
        let active=session?.options ?? options
        if let knownReader {requested=knownReader.spotCondition(requested,manual:manualCondition,polarised:state.connected ? state.polarised:nil)}
        var shown=state.display(requested:requested,options:active)
        if state.waiting == .ready,session?.options != options {shown.primary="Reconnect";shown.title="Reconnect to apply session options";shown.hint="The current readings stay in this session.";shown.tone = .warning}
        swatch.show(earlier:shown.earlier,now:shown.now,tone:shown.tone.color,wanted:shown.wanted,white:shown.white)
        title.stringValue=shown.title;title.textColor=shown.tone == .accent ? .labelColor:shown.tone.color
        hint.stringValue=shown.hint;hint.isHidden=shown.hint.isEmpty;values.stringValue=shown.values;values.isHidden=shown.values.isEmpty
        if checking {shown.primaryEnabled=false;title.stringValue="Checking instrument options and ports…"}
        if asked {shown.primary="Finishing…";shown.primaryEnabled=false;title.stringValue="Finishing the instrument session…"}
        primary.title=shown.primary;primary.isEnabled=shown.primaryEnabled
        localPrimary.title=shown.primary;localPrimary.isEnabled=shown.primaryEnabled
        shortcut.isHidden = !shown.primaryEnabled
        shortcut.setAccessibilityLabel("Keyboard shortcut: Space")
        calibrate.isEnabled=state.waiting == .ready;disconnect.isEnabled=state.connected && !asked
        localCalibrate.isEnabled=calibrate.isEnabled;localCalibrate.title="Calibrate  k"
        sessionName.placeholderString=suggested(.spot)
        let ready=state.waiting == .ready
        for (key,button) in actionButtons {
            var enabled=ready
            if key=="r"{enabled=enabled && state.last != nil}
            if key=="s"{enabled=enabled && state.last?.spectrum != nil}
            if key=="h"{
                enabled=enabled && state.highResolutionSupported != false && knownReader?.spectral != false
                button.toolTip=state.highResolutionSupported==false || knownReader?.spectral==false ? "This instrument doesn’t support high resolution.":"Switch spectral resolution (Argyll key h)."
            }
            if key=="f" || key=="F"{enabled=enabled && [2,3,4,5,6,7].contains(session?.options.mode ?? 0)}
            if key=="store" || key=="apply"{enabled=enabled && session?.options.reflective==true && knownReader?.spectral==true && (key=="store" || !state.paperSlots.isEmpty)}
            if key=="t"{enabled=enabled && (state.instrumentName?.localizedCaseInsensitiveContains("JETI")==true || state.instrument.contains{$0.key.localizedCaseInsensitiveContains("target") && $0.value.localizedCaseInsensitiveContains("yes")})}
            button.isEnabled=enabled
        }
        skipStored.isHidden = state.waiting != .unknown("Use saved readings from the instrument?")
        reply.isHidden = !skipStored.isHidden
        if case .unknown(let prompt)=state.waiting {reply.superview?.isHidden=prompt.hasPrefix("Enter filename")}else{reply.superview?.isHidden=true}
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
        newSample.isEnabled=state.target==nil && !state.readings.isEmpty;export.isEnabled = state.hasResults
        let reference=state.reference
        let referenceReadings=reference.map{state.readings.filter($0.contains)} ?? []
        let standIn=referenceReadings.contains(where:\.simulated),madeUp=reference?.simulated==true || referenceReadings.contains{$0.simulatedReference==true}
        saveCheck.isEnabled=state.reference.map{$0.project != nil && state.comparison(reference:$0.key) != nil && !$0.simulated} ?? false
        saveCheck.toolTip=madeUp ? "Project checks need a measured baseline. This baseline uses simulated readings."
            :standIn ? "Project checks exclude readings from a simulated instrument."
            :state.reference.map{$0.wanted && !$0.wantedList}==true ? "Saves the check with the project that holds the chart.":"Saves the check with the project that supplied the baseline readings."
        if state.reference==nil && state.includesSimulation {saveCheck.toolTip="This session includes simulated readings or a simulated baseline. Export a separate session for review."}
        if projectSpotFolder?() != nil && state.hasResults && !state.includesSimulation && state.reference==nil {saveCheck.isEnabled=true;saveCheck.toolTip="Saves these readings to the open project."}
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
        closest.isEnabled=reference != nil && state.last?.basis==SpotOptions().basis;closest.title=listing ? "Assign to Closest Wanted Color":"Assign to Closest Patch"
        closest.toolTip=listing ? "Move the latest reading to the closest wanted color and select it for the next reading.":"Move the latest reading to the patch with the closest baseline color and select it for the next reading."
        referenceNote.stringValue=reference.map{listing ? ($0.patches.count==1 ? "1 color":"\($0.patches.count.formatted()) colors"):($0.patches.count==1 ? "1 patch":"\($0.patches.count.formatted()) patches")+" · "+($0.condition ?? "condition not recorded")+($0.simulated ? " · simulated":"")} ?? ""

        if let destination=reference?.destination {
            referenceNote.stringValue+=" · Saves to “"+destination+"”"
            if !madeUp && !standIn {saveCheck.toolTip="Save this check to “"+destination+"”."}
        }else if reference?.purposeSHA256 != nil {
            referenceNote.stringValue+=" · Outside the project library"
            saveCheck.toolTip="Open the chart folder registered in a project to save a check."
        }
        referenceNote.toolTip=referenceNote.stringValue
        conditionMenu.selectItem(withTitle:requested)
        for item in conditionMenu.itemArray {
            let unsupported=(knownReader?.conditions.contains(item.title)==false || (item.title=="M3" && state.connected && state.polarised==false))
            item.isEnabled = !unsupported
            item.toolTip=unsupported ? "This reader cannot select this condition. Use Instrument default or choose a different reader.":nil
        }
        var notes=[String]()
        if options.usesMCondition {notes.append(SpotSurface.explain(requested))}
        else {notes.append("\(options.measurementCondition(requested)) ignores the M condition.")}
        if let knownReader,knownReader.spectral != true {notes.append("Color values only. Spectrum export and brightener compensation need a spectral reader.")}
        if options.basis != SpotOptions().basis {notes.append("Patch comparisons need reflective D50 Lab with the 2° observer.")}
        if options.usesMCondition,let baseline=reference?.condition {
            if baseline==requested {notes.append("The baseline used "+baseline+".")}
            else if requested==ChartAcquisition.native {notes.append("The baseline used "+baseline+". The reader’s default M condition is unverified.")}
            else if baseline==ChartAcquisition.native {notes.append("The baseline used Instrument default. Its M condition is unverified. You selected "+requested+".")}
            else {notes.append("The baseline used "+baseline+". You selected "+requested+". This can affect the comparison.")}
        }
        else if options.usesMCondition,reference != nil,!listing {notes.append(Self.unrecordedCondition)}
        if state.connected,options.measurementCondition(requested) != state.condition {notes.append("Reconnect to apply this change.")}
        conditionNote.stringValue=notes.joined(separator:" ")
        perSampleMenu.selectItem(withTitle:String(state.perSample))
        if let target=state.target,active.basis==SpotOptions().basis {
            let item=target.wanted ? "color":"patch"
            averagingNote.stringValue="Readings of the same \(item) under the same conditions share an average. The count applies only when no \(item) is selected."
        }else if state.perSample<=1 {averagingNote.stringValue="Each reading starts a new sample."}
        else {
            let detail=active.reflective ? (surface.texture == .textured ? " Position and angle to the weave can affect the result.":" Measure different spots to capture variation across the print."):""
            averagingNote.stringValue="Each sample averages up to \(state.perSample) readings."+detail
        }
        averagingNote.isHidden=false
        instrumentNote.stringValue=state.instrument.isEmpty ? (state.connected ? (state.heard ? "No instrument details available.":"Connecting…"):"Not connected."):state.instrument.prefix(8).map{$0.key+": "+$0.value}.joined(separator:"\n")+(state.simulated==nil ? "\nAs reported by the instrument.":"\nSimulated instrument.")

        showResult()
        rows=Self.rows(state)
        rows.insert(contentsOf:state.photometry.reversed().map{Row(name:String(format:"Y %.4f · L* %.2f",$0.y,$0.lightness),condition:$0.condition,reading:$0.number)},at:0)
        for column in table.tableColumns {
            let key=column.identifier.rawValue
            guard ["name","l","a","b","difference"].contains(key),fittedWidths[key].map({abs($0-column.width)<1}) ?? true else{continue}
            let font=NSFont.monospacedDigitSystemFont(ofSize:NSFont.preferredFont(forTextStyle:.callout).pointSize,weight:.semibold)
            let widths=rows.map{row -> CGFloat in
                let value:String
                if key=="name"{value=row.name}
                else{let number=["l":row.now?.l,"a":row.now?.a,"b":row.now?.b,"difference":row.difference][key] ?? nil;value=number.map{String(format:"%.1f",$0)} ?? ""}
                return (value as NSString).size(withAttributes:[.font:font]).width
            }
            let ideal=min(key=="name" ? 320:140,max(column.minWidth,column.headerCell.cellSize.width,ceil(widths.max() ?? 0)+16))
            if abs(ideal-column.width)>=1 {column.width=ideal}
            fittedWidths[key]=column.width
        }
        table.tableColumn(withIdentifier:.init("condition"))?.isHidden = Set(state.readings.map(\.condition)).count<2
        let comparing=state.readings.contains{$0.patch != nil},averaging=rows.contains{$0.average}
        table.tableColumns[0].title=comparing ? "Patch":"Sample"
        let compared=state.samples.compactMap(\.patch)
        table.tableColumn(withIdentifier:.init("earlier"))?.title=compared.allSatisfy(\.wanted) ? "Wanted":compared.contains(where:\.wanted) ? "Against":"Baseline"
        table.tableColumn(withIdentifier:.init("earlier"))?.isHidden = !comparing
        table.tableColumn(withIdentifier:.init("difference"))?.isHidden = !comparing
        table.tableColumn(withIdentifier:.init("use"))?.isHidden = !averaging
        table.reloadData()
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
        state.samples.flatMap{sample->[Row] in
            // Keep a lone excluded reading selectable so it can be restored
            let lone=sample.readings.count==1 && sample.readings[0].used,mark=sample.readings[0].simulated ? " · simulated":sample.readings[0].simulatedReference==true ? " · simulated baseline":""
            let filter=sample.readings[0].emissionFilterFailed==true ? " · emission filter failed":""
            let head=Row(name:(lone ? sample.name:sample.name+" average")+mark+filter,condition:sample.readings.first?.condition,earlier:sample.patch?.lab,now:sample.lab,difference:sample.difference,
                         reading:lone ? sample.readings[0].number:nil,average:!lone,wanted:sample.patch?.wanted==true,group:sample.group,white:sample.readings[0].labWhite)
            return lone ? [head]:[head]+sample.readings.enumerated().map{index,reading in
                Row(name:"Reading \(index+1)",condition:reading.condition,now:reading.lab,reading:reading.number,used:reading.used,member:true,white:reading.labWhite)
            }
        }
    }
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
        case "earlier":cell=SwatchCell.render(in:tableView,text:"",color:SpotSwatchView.color(row.earlier),hint:row.wanted ? "Wanted color":"Baseline reading",font:nil)
        case "now":
            let preview=SpotSwatchView.color(row.now,white:row.white)
            cell=SwatchCell.render(in:tableView,text:"",color:preview,hint:preview==nil ? "Preview unavailable":"Color-managed Lab preview · "+row.white,font:nil)
        case "condition":cell=SwatchCell.render(in:tableView,text:row.condition ?? "",color:nil,hint:nil,font:.systemFont(ofSize:size))
        case "name":cell=SwatchCell.render(in:tableView,text:row.name,color:nil,hint:nil,font:.systemFont(ofSize:size,weight:row.average ? .semibold:.regular))
        default:
            let value=["l":row.now?.l,"a":row.now?.a,"b":row.now?.b,"difference":row.difference][key] ?? nil
            cell=SwatchCell.render(in:tableView,text:number(value),color:nil,hint:nil,font:.monospacedDigitSystemFont(ofSize:size,weight:row.average ? .semibold:.regular),alignment:.right)
        }
        cell.textField?.textColor=row.used ? .labelColor:.tertiaryLabelColor;cell.chip.alphaValue=row.used ? 1:0.35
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
        if changedBrighteners,manualCondition==nil,state.reference?.condition==nil {requested=surface.condition}
        let count=surface.readingsPerSample
        if changedTexture && !manualCount {change{$0.perSample=count}}else{update()}
    }
    @objc private func conditionChanged() {requested=conditionMenu.titleOfSelectedItem ?? requested;manualCondition=requested;update()}
    @objc private func perSampleChanged() {
        let count=Int(perSampleMenu.titleOfSelectedItem ?? "") ?? 1
        manualCount=true;change{$0.perSample=count}
    }

    // MARK: Earlier readings
    func listSources() {
        listed=sources()
        let chosen=state.reference
        referenceMenu.removeAllItems();referenceMenu.addItem(withTitle:"Nothing")
        let colours=NSMenuItem(title:SpotReference.wantedName,action:nil,keyEquivalent:"");colours.tag = -3;referenceMenu.menu?.addItem(colours)
        if !listed.isEmpty {referenceMenu.menu?.addItem(.separator())}
        for (index,source) in listed.enumerated() {
            let item=NSMenuItem(title:source.name,action:nil,keyEquivalent:"");item.tag=index+1
            item.representedObject=source.id;referenceMenu.menu?.addItem(item)
        }
        referenceMenu.menu?.addItem(.separator())
        let other=NSMenuItem(title:"Other Readings…",action:nil,keyEquivalent:"");other.tag = -1;referenceMenu.menu?.addItem(other)
        let chart=NSMenuItem(title:"Wanted Colors Chart…",action:nil,keyEquivalent:"");chart.tag = -4;referenceMenu.menu?.addItem(chart)
        guard let chosen else{referenceMenu.selectItem(at:0);return}
        if chosen.wantedList {referenceMenu.selectItem(withTag:-3);return}
        if let project=chosen.project,!chosen.wanted,let match=referenceMenu.itemArray.first(where:{($0.representedObject as? UUID)==project}) {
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
            requested=reference?.condition ?? manualCondition ?? surface.condition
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
            alert.accessoryView=sets;sets.sizeToFit();alert.addButton(withTitle:"Compare");alert.addButton(withTitle:"Cancel")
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
        guard let sample=state.current,sample.used.allSatisfy({!$0.simulated && $0.paperWhite==nil && $0.basis==SpotOptions().basis}),let lab=sample.lab,let condition=sample.readings.last?.condition else{return nil}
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
        if latestMeasured==nil,let sample=state.current {
            let reason=sample.used.contains(where:{$0.paperWhite != nil}) ? "“Use Reading” needs a reading without brightener compensation. This color would lose its paper white and simulated illuminant.":sample.used.contains(where:\.simulated) ? "This sample includes readings from a simulated instrument. Measure a sample with a physical instrument to use it here.":sample.used.isEmpty ? "Include at least one reading in the sample average.":"“Use Reading” requires reflective D50 Lab with the standard 2° observer."
            form.useLatest.toolTip=reason;form.useLatest.setAccessibilityHelp(reason)
            form.problem.stringValue=reason;form.problem.isHidden=false
        }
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
            knownReader=context.capabilities(override:options.values["-c"]);update()
            let oneShot=options.oneShot,initial=idle.readings.count+idle.photometry.count
            lastDevice=context.help.map{($0.executable,context.device(override:options.values["-c"]))}
            console.beginning(tool:"spotread",model:simulated?.name ?? lastDevice?.port,simulated:simulated != nil || instrument != nil,mode:SpotOptions.capture[options.mode]+(options.reflective ? " · "+options.measurementCondition(requested):""),usage:context.help?.text)
            let made=try SpotReadSession(state:idle,condition:requested,executable:instrument ?? context.help?.executable,simulating:simulated,options:options,context:context){[weak self] state,status,issue in
                guard let self else{return}
                let measured=state.readings.count+state.photometry.count>initial
                let planned=oneShot && status==0 && (measured || state.calibrated)
                let unasked = !self.asked && !planned,again=self.reconnecting
                let stop="spotread "+(self.session?.signaled==true ? "stopped by signal":"exited with status")+" \(status)."
                let detail=stop+" Check the Spot Read Console and choose Connect to retry."+(self.console.lastWords.isEmpty ? "":"\n\n"+self.console.lastWords)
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
                if let handoff {
                    if warning != nil {DispatchQueue.main.async(execute:handoff)} else {handoff()}
                }else if let issue,let window=self.view.window ?? self.ownerWindow?(),window.attachedSheet==nil {
                    failureAlert(WorkError(self.idle.commandFeedback ?? issue),operation:"Couldn’t save all Spot Read output").beginSheetModal(for:window)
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
            alert.addButton(withTitle:"Keep Waiting");alert.addButton(withTitle:"Stop Instrument")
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
    private func askExport(in owner:NSWindow?=nil,completed:(()->Void)?=nil) {
        guard let window=owner ?? view.window,window.attachedSheet==nil else{return}
        let panel=NSSavePanel();panel.allowedContentTypes=[.commaSeparatedText];panel.nameFieldStringValue=(readingTitle.isEmpty ? suggested(.spot):readingTitle)+".csv"
        panel.beginSheetModal(for:window){answer in
            guard answer == .OK,let url=panel.url else{return}
            let snapshot=self.state,owner=self.workspace
            withFileOperation(in:window,title:"Exporting Spot Read measurements…",work:{
                let text=snapshot.csv
                try Data(text.utf8).write(to:url,options:.atomic)
                return text
            }){result in
                do{
                    let text=try result.get()
                    guard self.workspace==owner else{return}
                    self.lastExport=url;self.revealExport.isHidden=false;self.revealExport.toolTip=url.path
                    self.exportedCSV=text;self.change{$0.commandFeedback="Exported "+url.lastPathComponent};completed?()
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
            else if response == .alertSecondButtonReturn {afterDisconnect(in:window){self.exportedCSV=self.state.csv;DispatchQueue.main.async(execute:then)}}
        };return false
    }
    func close() {
        NotificationCenter.default.removeObserver(self)
        asked=true;reconnecting=false;session?.stop();console.close()
    }
}
