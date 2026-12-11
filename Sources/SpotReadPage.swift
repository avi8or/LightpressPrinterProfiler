import AppKit
import UniformTypeIdentifiers

extension SpotReadState {
    /// The words and colors of the page's top band.
    struct Display:Equatable {
        var tone=ScanProgress.Tone.accent,title="",hint="",values=""
        var earlier:Lab?,now:Lab?
        /// The color on the left is one the person asked for, not an earlier reading.
        var wanted=false
        /// The one command the moment calls for, and whether it can be given yet.
        var primary="Read",primaryEnabled=true
    }
    private static func figures(_ label:String,_ values:[Double])->String {
        label.padding(toLength:8,withPad:" ",startingAt:0)+values.map{String(format:"%7.1f",$0)}.joined()
    }
    /// `requested` is the condition chosen on the page, which takes effect only when the instrument reconnects.
    func display(requested:String)->Display {
        var shown=Display()
        func result() {
            guard let sample=current else{return}
            let used=sample.used.count,left=sample.readings.count-used
            // A sample with every reading left out has no figures of its own; none of its readings' are shown in its place.
            guard let lab=sample.lab else{
                shown.title=sample.name+": no reading in use"
                shown.hint="\(left) reading"+(left==1 ? "":"s")+" taken, \(left) left out.";return
            }
            shown.now=lab;shown.earlier=sample.patch?.lab;shown.wanted=sample.patch?.wanted==true
            if let patch=sample.patch,let difference=sample.difference {
                shown.title=String(format:"%@ differs by %.1f ΔE00",patch.name,difference)
                let chroma=hypot(lab.a,lab.b)-hypot(patch.lab.a,patch.lab.b)
                // A change that rounds to nothing is written as 0.0, never as −0.0.
                func signed(_ value:Double)->String {abs(value)<0.05 ? "0.0":String(format:"%+.1f",value)}
                let side=patch.wanted ? "Wanted":"Baseline"
                shown.hint=side+" on the left, measured on the right. L* "+signed(lab.l-patch.lab.l)+", chroma "+signed(chroma)+"."
                // A wanted color or a chart read under another condition than this reading: both are stated beside their figures.
                let earlier=sample.readings.last?.referenceCondition ?? patch.condition
                if patch.suppliedByArtist==true,let earlier {shown.hint += " Artist supplied the reference condition "+earlier+"."}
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
            if sample.readings.count>1 {notes.append("\(sample.readings.count) readings taken"+(left>0 ? ", \(left) left out.":"."))}
            if let spread=sample.spread {notes.append(String(format:"Spread: %.1f ΔE00 average, %.1f at most.",spread.average,spread.most))}
            if sample.patch==nil,sample.readings.count<perSample {notes.append("Reading \(sample.readings.count) of \(perSample): move the instrument and read again.")}
            if !notes.isEmpty {shown.hint=(shown.hint.isEmpty ? "":shown.hint+" ")+notes.joined(separator:" ")}
        }
        func ask() {
            let otherReference=last.map{reading in reading.reference != nil && reference?.contains(reading)==false} ?? false
            if let target,last?.patch != target || otherReference {
                shown.title=(target.wanted ? "Read the color to compare with ":"Read patch ")+target.name;shown.earlier=target.lab;shown.wanted=target.wanted
                shown.hint=String(format:target.wanted ? "Wanted: L* %.1f  a* %.1f  b* %.1f.":"Baseline L* %.1f  a* %.1f  b* %.1f.",target.lab.l,target.lab.a,target.lab.b)
            }else if last != nil && !otherReference {result()}
            else {
                shown.title=reference==nil ? "Read a color":reference?.wanted==true ? "Click the wanted color to compare with":"Click the patch you are about to read"
                shown.hint="Hold the instrument flat on the spot. Choose “Read”, press Space, or use the instrument’s button."
            }
        }
        switch waiting {
        case .disconnected:
            shown.title="Connect an instrument";shown.primary="Connect"
            shown.hint="Select a measurement condition under “Condition”, then click “Connect”. If you change the condition later, click “Reconnect” to apply it."
        case .working:
            shown.primaryEnabled=false
            if !heard && readings.isEmpty {shown.title="Connecting to the instrument…"} else {ask()}
        case .calibrate(let instruction):
            shown.primary="Continue"
            if instruction.contains("white reference") {
                shown.title="Place the instrument on its white tile"
                let serial=instruction.range(of:"S/N ").map{"Tile S/N "+instruction[$0.upperBound...].prefix{!$0.isWhitespace && $0 != ","}+". "} ?? ""
                shown.hint=serial+"Then choose “Continue”."
            }else{shown.title="Calibrate the instrument";shown.hint=instruction+". Then choose “Continue”."}
        case .ready:
            if requested != condition {
                shown.tone = .warning;shown.primary="Reconnect";shown.title="Reconnect to use \(requested)?"
                shown.hint="“Reconnect” applies the new condition and asks for calibration again. Readings so far stay, marked \(condition)."
            }else{ask()}
        case .problem(let problem):
            let words=problem.guidance
            shown.primary=problem == .needsCalibration ? "Continue":"Retry";shown.tone = .danger;shown.title=words.title;shown.hint=words.advice
        case .unknown(let question):
            shown.tone = .warning;shown.primaryEnabled=false
            shown.title="Instrument response needed";shown.hint=question
            if question=="Use saved readings from the instrument?" {
                shown.primary="Use Saved Readings";shown.primaryEnabled=true;shown.title=question;shown.hint="“Use Saved Readings” brings in the readings held in the instrument. “Skip Saved Readings” starts a new sample."
            }else if question.hasPrefix("Enter filename") {
                shown.primary="Choose File…";shown.primaryEnabled=true
                shown.title="Save the last spectrum";shown.hint="“Choose File…” lets you name the spectrum and select where to save it."
            }
        }
        return shown
    }
    /// What has been read, in a line.
    var summary:String {
        guard !readings.isEmpty else{return photometry.isEmpty ? "No readings yet.":"\(photometry.count) luminance observations"}
        if let comparison {
            // Counted as what they are: patches of a chart, wanted colors, or each when both were read against.
            let checked=checkedPatches(in:samples),colours=checked.filter{$0.patch.wanted}.count,patches=checked.count-colours
            let counted=[patches==0 ? nil:patches==1 ? "1 patch":"\(patches) patches",colours==0 ? nil:colours==1 ? "1 color":"\(colours) colors"].compactMap{$0}.joined(separator:" and ")
            let compared=samples.filter{$0.patch != nil && !$0.used.isEmpty}
            let detail=compared.count>checked.count ? " across \(compared.count) samples":""
            var line=String(format:"%@ checked%@ · average %.1f ΔE00 · largest %.1f (%@)",counted,detail,comparison.mean,comparison.largest.value,comparison.largest.name)
            // The spread belongs to one chart, so it is given only when every patch counted was read against that chart.
            if let reference,let spread=reference.repeatSpread,compared.allSatisfy({$0.readings.first.map(reference.contains)==true && $0.readings.first?.simulated==false}) {line+=String(format:" · the chart’s own repeat readings varied by %.1f",spread)}
            return line
        }
        let count=samples.count,left=readings.filter{!$0.used}.count
        return (count==1 ? "1 sample":"\(count) samples")+" · "+(readings.count==1 ? "1 reading":"\(readings.count) readings kept")+(left>0 ? " · \(left) left out of averages":"")
    }
}

/// The latest color, and beside it the earlier reading of the same patch when there is one to compare.
final class SpotSwatchView:NSView {
    private var earlier:Lab?,now:Lab?,tone=NSColor.controlAccentColor
    private static func color(_ lab:Lab?)->NSColor? {lab.flatMap{TableColorSpace.lab(.d50).color([$0.l,$0.a,$0.b])}}
    override func draw(_ dirtyRect:NSRect) {
        let frame=bounds.insetBy(dx:0.5,dy:0.5),shape=NSBezierPath(roundedRect:frame,xRadius:10,yRadius:10)
        NSGraphicsContext.saveGraphicsState();shape.addClip()
        let halves=[Self.color(earlier),Self.color(now)]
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
    func show(earlier:Lab?,now:Lab?,tone:NSColor,wanted:Bool=false) {
        self.earlier=earlier;self.now=now;self.tone=tone;needsDisplay=true
        setAccessibilityElement(true);setAccessibilityRole(.image)
        let left=wanted ? "Wanted color":"Baseline reading"
        setAccessibilityLabel(now==nil ? (earlier==nil ? "No color read":left):earlier==nil ? "Color read":left+" and color read")
    }
}

/// The reference's patches as they lie on its chart, to say which one the next reading is of.
final class SpotChartView:NSView {
    private(set) var rows=[(name:String,patches:[SpotReference.Patch])]()
    private(set) var frames=[String:NSRect]()
    var selected:String? {didSet {needsDisplay=true}}
    var done=Set<String>() {didSet {needsDisplay=true}}
    var onPick:((SpotReference.Patch)->Void)?
    /// Where key presses go after a click, so the page's keys keep working.
    weak var keys:NSView?
    override var isFlipped:Bool{true}
    private let gutter:CGFloat=30,cell:CGFloat=20
    private var printedSteps=[String:Int]()
    var inSourceOrder:Bool {!listed && !rows.isEmpty && printedSteps.isEmpty}
    /// Wanted colors have no place on a sheet: they are listed one to a row, each beside its name and values.
    private var listed=false
    /// One patch as VoiceOver meets it: a button that chooses the patch, placed where the patch is drawn now.
    private final class PatchElement:NSAccessibilityElement {
        weak var chart:SpotChartView?
        var patch:SpotReference.Patch?
        override func accessibilityFrame()->NSRect {
            guard let chart,let patch,let frame=chart.frames[patch.name],let window=chart.window else{return .zero}
            return window.convertToScreen(chart.convert(frame,to:nil))
        }
        // Said afresh each time, so a patch that has been read or is the one chosen is heard as such.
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
    /// The patch one step from the chosen one, along its strip or across to the next; the first patch when none is chosen.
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
            // Readings without places, or with any place that does not decode, wrap in the order they were stored.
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
    }
    func patch(at point:NSPoint)->SpotReference.Patch? {
        // A listed color is chosen anywhere along its row, its name included.
        rows.lazy.flatMap(\.patches).first{frames[$0.name].map{self.listed ? NSRect(x:0,y:$0.minY,width:self.bounds.width,height:$0.height):$0}?.contains(point)==true}
    }
    override func mouseDown(with event:NSEvent) {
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

/// Spot Read: one color at a time from the instrument, shown as it is read, averaged over a sample when
/// asked, and compared with the earlier reading of the same patch when a chart's readings are chosen.
final class SpotReadPage:NSObject,NSTableViewDataSource,NSTableViewDelegate {
    static let unrecordedCondition="These readings do not record their condition. Differences may include the effect of illumination."
    /// A set of earlier readings on offer, loaded only when chosen.
    typealias Source=(name:String,load:()throws->SpotReference)
    /// A project holding several sets of chart readings with none chosen: its sets, so one is picked here.
    struct Undecided:Error {let message:String,sets:[Source]}
    let view=ScanPageView()
    let swatch=SpotSwatchView(),title=NSTextField(wrappingLabelWithString:""),hint=NSTextField(wrappingLabelWithString:""),values=label("",13)
    let chartView=SpotChartView(),chartScroll=NSScrollView(),chartNote=label("",12),table=SortableDataTable(),result=label("",13)
    let referenceMenu=NSPopUpButton(frame:.zero,pullsDown:false),referenceNote=label("",12)
    private lazy var revealReference=WorkButton("Show in Finder"){[weak self] in
        if let url=self?.state.reference?.fileURL {NSWorkspace.shared.activateFileViewerSelecting([url])}
    }
    let brighteners=NSPopUpButton(frame:.zero,pullsDown:false),texture=NSPopUpButton(frame:.zero,pullsDown:false)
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
    private(set) lazy var closest=WorkButton("Find Closest Patch"){[weak self] in self?.change{$0.assignClosest()}}
    private(set) lazy var addWanted=WorkButton("Add Wanted Color…"){[weak self] in self?.askWanted()}
    private(set) lazy var editWanted=WorkButton("Edit Wanted Color…"){[weak self] in self?.askWanted(editing:true)}
    private(set) lazy var newChart=WorkButton("New Chart from Wanted Colors…"){[weak self] in self?.askChart()}
    let chartBox=NSView()
    private var chartHeight:NSLayoutConstraint!,chartMost:NSLayoutConstraint!,chartLeast:NSLayoutConstraint!
    private var settingsWidth:NSLayoutConstraint!
    /// Settings scroll from their top when the page is too short for them all.
    private final class TopClipView:NSClipView {override var isFlipped:Bool{true}}

    private(set) var session:SpotReadSession?
    /// The readings and settings while no instrument is connected. A session carries them while it runs.
    private var idle=SpotReadState()
    var state:SpotReadState {session?.state ?? idle}
    private(set) var surface=SpotSurface()
    /// The condition chosen on the page. It reaches the instrument when it next connects.
    private(set) var requested="M1"
    private var manualCondition:String?,manualCount=false
    /// The stand-in chosen in Settings, run in place of spotread from the next connection on.
    var simulated:SimulatedInstrument? {didSet {instrumentSettingsChanged()}}
    /// Runs in place of spotread with nothing said of it, for verification alone: the page then treats what it
    /// reads as measured, which is the only way to check what it does with real readings.
    var instrument:URL?
    let notice=SimulationNotice()
    var sources:()->[Source]={[]}
    /// The place in spotread's port list of the port chosen in Settings, or nil for the first listed.
    var selectedPort:()->String?={nil}
    var discover:((Bool,@escaping InstrumentDiscovery.Reply)->Void)?
    private var checking=false,lookup=UUID()
    private var lastDevice:(tool:URL,port:String?)?
    func instrumentSettingsChanged(){lookup=UUID();checking=false;lastDevice=nil;update()}
    private func withContext(refresh:Bool,_ perform:@escaping(SpotOptions.Context)->Void){
        guard !checking else{return}
        guard simulated==nil,instrument==nil,let discover else{perform(SpotOptions.Context(highResolution:isConnected ? state.highResolutionSupported:nil,polarised:isConnected ? state.polarised:nil));return}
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
                if refresh{NSAlert(error:error).beginSheetModal(for:window)}
                else{perform(SpotOptions.Context(port:selectedPort()))}
            }
        }
    }
    private(set) var wanted:WantedColors
    /// The sheet asking for a wanted color, while it is up.
    private(set) var wantedForm:WantedColorForm?
    /// The profiles a chart of the wanted colors can be printed through, and the sheet showing them through one.
    var chartProfiles:()->[CatalogProfile]={[]}
    private(set) var chartForm:WantedChartForm?
    /// The question asking which of a project's sets to compare with, while it is up.
    private(set) var choosing:(alert:NSAlert,sets:NSPopUpButton)?
    /// Lays out a chart of these colors through a profile, and gives the folder it was saved in.
    var layOutChart:((URL,[WantedChartRow],@escaping(URL)->Void)->Void)?
    /// The project that holds a chart of this digest, if any: a check against a printed chart of wanted colors is kept there.
    var chartOwner:((String)->UUID?)?
    /// The toolbar shows the primary command by name, so it is rebuilt when that name changes.
    var onCommands:(()->Void)?
    var onProgress:(()->Void)?
    /// Keeps a check with the project its earlier readings belong to, and returns where it was kept.
    var save:((SpotReference,String,(count:Int,mean:Double,largest:(name:String,value:Double)))throws->String)?
    private var spectrumDestination:URL?
    struct Archive:Codable {var version:Int;let name:String,readings:[SpotReading];var photometry:[SpotPhotometry]?}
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
            let write={
                do{try self.writeArchive(to:url);completed?()}
                catch{NSAlert(error:error).beginSheetModal(for:window)}
            }
            if endingSession {afterDisconnect(in:window,write)} else {write()}
        }
    }
    private func writeArchive(to url:URL,options:Data.WritingOptions = .atomic)throws {
        let snapshot=state,name=url.deletingPathExtension().lastPathComponent
        let archive=Archive(version:1,name:name,readings:snapshot.readings,photometry:snapshot.photometry)
        try JSONEncoder().encode(archive).write(to:url,options:options)
        archiveSource=(url,Set(snapshot.readings.map(\.id)))
        sessionName.stringValue=name;exportedCSV=snapshot.csv;lastExport=url
        revealExport.isHidden=false;revealExport.toolTip=url.path
        change{$0.commandFeedback="Saved "+url.lastPathComponent}
    }
    private func afterDisconnect(in window:NSWindow,_ action:@escaping()->Void) {
        if isConnected {sessionClosed=action;endSession(drainingFor:window)} else {action()}
    }
    func replaceSession(_ archive:Archive?,from file:URL?=nil) {
        guard let window=view.window else{return}
        var restored=SpotReadState()
        do{if let archive {guard archive.version==1 else{throw WorkError("Unsupported spot session version.")};try restored.restore(archive.readings,photometry:archive.photometry ?? [])}}
        catch{NSAlert(error:error).beginSheetModal(for:window);return}
        let replace={self.archiveSource=file.map{($0,Set(restored.readings.map(\.id)))};self.idle=restored;self.sessionName.stringValue=archive?.name ?? "";self.exportedCSV=self.idle.csv;self.lastExport=file;self.revealExport.isHidden=file==nil;self.saved=nil;self.update()}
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
    func selectWorkspace(_ id:UUID?) {
        guard workspace != id,!isConnected else{return}
        workspaces[workspace]=WorkspaceReading(state:idle,name:readingTitle,exported:exportedCSV,file:lastExport,source:archiveSource,saved:saved)
        let next=workspaces[id];workspace=id;idle=next?.state ?? SpotReadState();returnToPatch=nil
        sessionName.stringValue=next?.name ?? "";exportedCSV=next?.exported;lastExport=next?.file;archiveSource=next?.source;saved=next?.saved
        requested=idle.reference?.condition ?? manualCondition ?? surface.condition
        revealExport.isHidden=lastExport==nil;revealExport.toolTip=lastExport?.path
        chartView.show(idle.reference);listSources();update()
    }
    func cancelPendingLookup(){lookup=UUID();checking=false}
    func aimAtPatch(_ reference:SpotReference?,index:Int=0,unreferenced:String?=nil) {
        compare(reference.map{item in {item}})
        if let reference,reference.patches.indices.contains(index){change{$0.target=reference.patches[index]}}
        else if let unreferenced{change{$0.newSample();$0.commandFeedback=unreferenced+" · No colorimetric baseline. Capture a reading without a delta."}}
    }
    private var waitingToFinish:NSAlert?
    private var options=SpotOptions(),exportedCSV:String?
    private let sessionName=FormTextField(),reply=FormTextField()
    private var fittedWidths=[String:CGFloat]()
    private var actionButtons=[String:NSButton]()
    private lazy var skipStored=WorkButton("Skip Saved Readings  N"){[weak self] in self?.dispatch("N")}
    private var unsaved:Bool {state.hasResults && exportedCSV != state.csv}
    var readingTitle:String {sessionName.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)}
    var nameContextChanged:(()->Void)?
    func outputNameContext(_ base:[String:String],kind:FileNameKind)->OutputNameContext {
        var values=base;values["Condition"]=requested;values["Instrument"]=state.instrumentName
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
    struct Row {var name="",condition:String?,earlier:Lab?,now:Lab?,difference:Double?,reading:Int?,used=true,average=false,member=false,wanted=false,group:String?}

    init(wanted:WantedColors) {
        self.wanted=wanted
        super.init()
        build();update()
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
    /// Commands kept to the Actions menu, so the toolbar holds what a reading session uses and fits the window.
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
        title.font = .systemFont(ofSize:22,weight:.semibold);title.maximumNumberOfLines=2
        hint.font = .systemFont(ofSize:14);hint.textColor = .secondaryLabelColor;hint.maximumNumberOfLines=3
        values.font = .monospacedSystemFont(ofSize:12,weight:.regular);values.maximumNumberOfLines=3;values.setAccessibilityLabel("Color values")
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
        addWanted.toolTip="A wanted color can use entered Lab values or the latest reading."
        editWanted.toolTip="The selected wanted color can be renamed, edited or deleted."
        newChart.toolTip="Predicts how the wanted colors will print through a profile and creates a chart for measurement."
        // The command sits in the strip above the chart, which does not scroll.
        let chartHead=workStack([chartNote,closest]);chartHead.edgeInsets = .init(top:8,left:20,bottom:4,right:20);chartHead.distribution = .fill
        for part in [chartHead,chartScroll] as [NSView] {part.translatesAutoresizingMaskIntoConstraints=false;chartBox.addSubview(part)}
        NSLayoutConstraint.activate([chartHead.topAnchor.constraint(equalTo:chartBox.topAnchor),chartHead.leadingAnchor.constraint(equalTo:chartBox.leadingAnchor),chartHead.trailingAnchor.constraint(equalTo:chartBox.trailingAnchor),
            chartScroll.topAnchor.constraint(equalTo:chartHead.bottomAnchor),chartScroll.leadingAnchor.constraint(equalTo:chartBox.leadingAnchor,constant:14),chartScroll.trailingAnchor.constraint(equalTo:chartBox.trailingAnchor,constant:-14),
            chartScroll.bottomAnchor.constraint(equalTo:chartBox.bottomAnchor,constant:-6)])
        chartBox.clipsToBounds=true
        // The chart has the height its strips need, and gives some of it up before the window is made to grow.
        chartHeight=chartBox.heightAnchor.constraint(equalToConstant:0);chartHeight.priority = .init(490)
        chartMost=chartBox.heightAnchor.constraint(lessThanOrEqualToConstant:0);chartLeast=chartBox.heightAnchor.constraint(greaterThanOrEqualToConstant:0)

        for (id,name,width) in [("name","Sample",118),("earlier","Baseline",56),("now","Measured",62),("l","L*",44),("a","a*",44),("b","b*",44),("difference","ΔE00",46),("use","Use",32),("condition","Condition",72)] as [(String,String,CGFloat)] {
            let column=NSTableColumn(identifier:.init(id));column.title=name;column.width=width;column.minWidth=id=="name" ? 110:width
            // Only the name gives or takes room: figures and swatches keep their width.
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
                board.setString(String(format:"%.2f\t%.2f\t%.2f",lab.l,lab.a,lab.b),forType:.string)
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
        menu(brighteners,SpotSurface.Brighteners.allCases.map(\.title),"Optical brighteners",#selector(surfaceChanged))
        menu(texture,SpotSurface.Texture.allCases.map(\.title),"Texture",#selector(surfaceChanged))
        menu(conditionMenu,ChartAcquisition.modes.map(\.0),"Measurement condition",#selector(conditionChanged))
        menu(perSampleMenu,(1...8).map(String.init),"Readings per sample",#selector(perSampleChanged))
        // Left to validate itself, the menu would enable M3 again each time it opened.
        conditionMenu.autoenablesItems=false
        brighteners.selectItem(at:surface.brighteners.rawValue)
        for note in [conditionNote,averagingNote,instrumentNote] {
            note.font = .systemFont(ofSize:12);note.textColor=WorkspacePalette.paneCaption
            note.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        }
        func heading(_ text:String)->NSTextField {
            let made=label(text.uppercased(),11,.semibold);made.textColor=WorkspacePalette.paneCaption
            made.setAccessibilityRole(NSAccessibility.Role(rawValue:"AXHeading"));return made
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
                SpotOptions.edit(options,in:window,running:isConnected,condition:requested,context:context){[weak self] value in self?.options=value;self?.update()}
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
        let settings:[NSView]=[heading("Surface"),field("Optical brighteners",brighteners),field("Texture",texture),
            heading("Condition"),conditionMenu,conditionNote,heading("Averaging"),field("Readings per sample",perSampleMenu),averagingNote,
            heading("Instrument"),instrumentNote,localCalibrate,optionsButton,actions,responseRow,heading("Reading name"),sessionName]
        let panel=workStack(settings,vertical:true);panel.edgeInsets = .init(top:12,left:14,bottom:12,right:14);panel.spacing=6
        for mark in [3,6,9] {panel.setCustomSpacing(16,after:settings[mark-1])}
        for row in settings {row.widthAnchor.constraint(equalTo:panel.widthAnchor,constant:-28).isActive=true}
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
        let resultBar=workStack([result,saveSession,compareButton,revealExport]);resultBar.detachesHiddenViews=true;resultBar.edgeInsets = .init(top:7,left:20,bottom:7,right:20)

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
        // The band keeps its height so the list does not jump as its words change; long advice may still grow it.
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
        // Forward only enabled instrument shortcuts. Other typing belongs to the focused control.
        view.onKey={[weak self] event in
            guard let self else{return false}
            // The arrows choose the patch to read, as the patches lie on the chart, so no mouse is needed between readings.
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
            change{$0.usePaperKey(text);$0.commandFeedback="Sent “"+text+"”"}
            session.send(text)
        }else if case .unknown(let prompt)=session.state.waiting {
            if prompt.hasPrefix("Enter filename"){chooseSpectrumFile(suggestion:text);return}
            session.send(text.count==1 ? text:text+"\r");change{$0.commandFeedback="Response sent"}
        }else if !text.isEmpty || session.state.waiting != .working {session.send(text.isEmpty ? "\r":text);change{$0.commandFeedback="Response sent"}}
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
        if let session {session.change(change)} else {change(&idle);update()}
    }
    func update() {
        nameContextChanged?()
        let state=state
        var shown=state.display(requested:session?.options.reflective==false || session?.options.values["filter"] != nil ? state.condition:requested)
        if state.waiting == .ready,session?.options != options {shown.primary="Reconnect";shown.title="Reconnect to apply session options";shown.hint="The current readings stay in this session.";shown.tone = .warning}
        swatch.show(earlier:shown.earlier,now:shown.now,tone:shown.tone.color,wanted:shown.wanted)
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
                enabled=enabled && state.highResolutionSupported != false
                button.toolTip=state.highResolutionSupported==false ? "This instrument reported that high resolution is unavailable.":"Requests a change in spectral resolution from the instrument (Argyll key h)."
            }
            if key=="f" || key=="F"{enabled=enabled && [2,3,4,5,6,7].contains(session?.options.mode ?? 0)}
            if key=="store" || key=="apply"{enabled=enabled && session?.options.reflective==true && (key=="store" || !state.paperSlots.isEmpty)}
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
        case .calibrate,.problem(.needsCalibration):status = .calibration
        case .ready:status = .ready
        case .unknown:status = .input
        case .problem(.communication):status = .communication
        case .problem:status = .problem
        }
        let details=state.connected ? state.instrument.map{$0.key+" · "+$0.value}+[state.condition+" requested",shown.title]:[shown.title]
        console.showStatus(status,detail:details.joined(separator:"\n"),simulated:state.simulated != nil)
        newSample.isEnabled=state.target==nil && !state.readings.isEmpty;export.isEnabled = state.hasResults
        // Only a check against a project's own readings, or a printed chart of wanted colors a project holds, has a project to be kept with.
        // And only measured readings, on both sides, are kept: one from a stand-in would sit among a project's records as if real.
        // A stand-in's new readings are left out of the check; earlier readings from one keep no check at all.
        let reference=state.reference
        let referenceReadings=reference.map{state.readings.filter($0.contains)} ?? []
        let standIn=referenceReadings.contains(where:\.simulated),madeUp=reference?.simulated==true
        saveCheck.isEnabled=state.reference.map{$0.project != nil && state.comparison(reference:$0.key) != nil && !$0.simulated} ?? false
        saveCheck.toolTip=madeUp ? "This baseline uses simulated readings. Comparisons with this baseline cannot be saved as project checks."
            :standIn ? "Readings from a simulated instrument are not kept with a project"
            :state.reference.map{$0.wanted && !$0.wantedList}==true ? "Saves the check with the project that holds the chart.":"Saves the check with the project that supplied the baseline readings."
        if projectSpotFolder?() != nil && state.hasResults && state.photometry.allSatisfy({!$0.simulated}) && state.readings.allSatisfy({!$0.simulated}) && state.reference==nil {saveCheck.isEnabled=true;saveCheck.toolTip="Saves these readings to the open project."}
        saveSession.isEnabled = state.hasResults
        // While connected the strip speaks of the session; otherwise of what the next connection will be.
        notice.text=state.connected ? state.simulated.map(SimulatedInstrument.notice):simulated?.notice
        // Any change to the readings, a tick included, makes the page differ from what was saved.
        if let saved,saved.readings != state.readings {self.saved=nil}

        let listing=reference?.wanted==true
        revealReference.isHidden=reference?.fileURL==nil;revealReference.toolTip=reference?.fileURL?.path
        // A printed chart's colors are as they were when it was made: only the list itself is changed or charted.
        editWanted.isEnabled=reference?.wantedList==true && state.target != nil;newChart.isEnabled=reference?.wantedList==true
        let wanted:CGFloat=reference==nil ? 0:min(190,CGFloat(chartView.rows.count)*20+12+34+6)
        chartHeight.constant=wanted;chartMost.constant=wanted;chartLeast.constant=min(wanted,90)
        chartBox.isHidden=reference==nil
        // Only what was read against the chart now shown: another chart's patch of the same name is another patch.
        chartView.selected=state.target?.name
        chartView.done=Set(referenceReadings.compactMap{$0.patch?.name})
        if let target=state.target {chartNote.stringValue=(listing ? "":"Patch ")+target.name+" selected."}
        else if listing {chartNote.stringValue="A click or arrow key selects the wanted color for comparison."}
        else {chartNote.stringValue=(chartView.inSourceOrder ? "":"Strips run left to right here. ")+"Click a patch or use the arrow keys."}
        if chartView.inSourceOrder {chartNote.stringValue="File order · "+chartNote.stringValue}
        closest.isEnabled=reference != nil && state.last?.basis==SpotOptions().basis;closest.title=listing ? "Find Closest Wanted Color":"Find Closest Patch"
        closest.toolTip=listing ? "Assigns the latest reading to the nearest wanted color.":"Assigns the latest reading to the patch with the nearest baseline color."
        referenceNote.stringValue=reference.map{listing ? ($0.patches.count==1 ? "1 color":"\($0.patches.count.formatted()) colors"):"\($0.patches.count.formatted()) patches · "+($0.condition ?? "condition not recorded")+($0.simulated ? " · simulated":"")} ?? ""

        conditionMenu.selectItem(withTitle:requested)
        // An instrument that says it cannot polarise is not offered M3; one that does not say is.
        conditionMenu.item(withTitle:"M3")?.isEnabled = !state.connected || state.polarised != false
        var notes=[SpotSurface.explain(requested)]
        if let baseline=reference?.condition {
            notes.append(baseline==requested ? "The baseline records “"+baseline+"”.":"The baseline records “"+baseline+"”. The requested condition is “"+requested+"”. A different measurement condition can affect the comparison.")
        }
        else if reference != nil,!listing {notes.append(Self.unrecordedCondition)}
        if state.connected,requested != state.condition {notes.append("Takes effect when the instrument reconnects.")}
        conditionNote.stringValue=notes.joined(separator:" ")
        perSampleMenu.selectItem(withTitle:String(state.perSample))
        averagingNote.stringValue=state.perSample<=1 ? "Each reading is a sample of its own.":surface.texture == .textured ? "The sample averages its readings. Both the spot measured and the angle to the weave can affect the result.":"The sample averages its readings. Measuring different spots captures variation across the print."
        averagingNote.isHidden=false
        instrumentNote.stringValue=state.instrument.isEmpty ? (state.connected ? (state.heard ? "It printed nothing about itself.":"Connecting…"):"Not connected."):state.instrument.prefix(8).map{$0.key+": "+$0.value}.joined(separator:"\n")+(state.simulated==nil ? "\nAs reported by the instrument.":"\nAs printed by the stand-in.")

        result.stringValue=state.commandFeedback ?? state.summary+(saved.map{" · "+$0.note} ?? "")
        result.toolTip=result.stringValue;result.textColor=state.readings.isEmpty ? .secondaryLabelColor:.labelColor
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
        // The column is named for what its rows are compared with, and for neither when the list holds both.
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
        }

        view.window?.toolbar?.validateVisibleItems()
        if shown.primary != shownPrimary {shownPrimary=shown.primary;onCommands?()}
        onProgress?()
    }
    static func rows(_ state:SpotReadState)->[Row] {
        state.samples.flatMap{sample->[Row] in
            // A lone reading left out is listed as an average's are, so its Use box can count it again.
            let lone=sample.readings.count==1 && sample.readings[0].used,mark=sample.readings[0].simulated ? " · simulated":""
            let head=Row(name:(lone ? sample.name:sample.name+" average")+mark,condition:sample.readings.first?.condition,earlier:sample.patch?.lab,now:sample.lab,difference:sample.difference,
                         reading:lone ? sample.readings[0].number:nil,average:!lone,wanted:sample.patch?.wanted==true,group:sample.group)
            return lone ? [head]:[head]+sample.readings.enumerated().map{index,reading in
                Row(name:"Reading \(index+1)",condition:reading.condition,now:reading.lab,reading:reading.number,used:reading.used,member:true)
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
        func color(_ lab:Lab?)->NSColor? {lab.flatMap{TableColorSpace.lab(.d50).color([$0.l,$0.a,$0.b])}}
        func number(_ value:Double?)->String {value.map{String(format:"%.1f",$0)} ?? ""}
        let cell:SwatchCell
        switch key {
        case "earlier":cell=SwatchCell.render(in:tableView,text:"",color:color(row.earlier),hint:row.wanted ? "Wanted color":"Baseline reading",font:nil)
        case "now":cell=SwatchCell.render(in:tableView,text:"",color:color(row.now),hint:"Color-managed Lab preview",font:nil)
        case "condition":cell=SwatchCell.render(in:tableView,text:row.condition ?? "",color:nil,hint:nil,font:.systemFont(ofSize:size))
        case "name":cell=SwatchCell.render(in:tableView,text:row.name,color:nil,hint:nil,font:.systemFont(ofSize:size,weight:row.average ? .semibold:.regular))
        default:
            let value=["l":row.now?.l,"a":row.now?.a,"b":row.now?.b,"difference":row.difference][key] ?? nil
            cell=SwatchCell.render(in:tableView,text:number(value),color:nil,hint:nil,font:.monospacedDigitSystemFont(ofSize:size,weight:row.average ? .semibold:.regular),alignment:.right)
        }
        // A reading left out of its average is still there, shown faintly.
        cell.textField?.textColor=row.used ? .labelColor:.tertiaryLabelColor;cell.chip.alphaValue=row.used ? 1:0.35
        return cell
    }
    @objc private func toggleUsed(_ sender:NSButton) {
        let number=sender.tag,used=sender.state == .on
        change{$0.setUsed(used,reading:number)}
    }

    // MARK: Settings
    @objc private func surfaceChanged() {
        let brightened=SpotSurface.Brighteners(rawValue:brighteners.indexOfSelectedItem) ?? .unsure
        let textured=SpotSurface.Texture(rawValue:texture.indexOfSelectedItem) ?? .smooth
        let changedBrighteners=brightened != surface.brighteners,changedTexture=textured != surface.texture
        surface.brighteners=brightened;surface.texture=textured
        // Only the answer about brighteners bears on the condition: a change of texture leaves a condition chosen by hand.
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
    /// Fills the menu afresh, so projects made or opened since are on offer.
    func listSources() {
        listed=sources()
        let chosen=state.reference?.name
        referenceMenu.removeAllItems();referenceMenu.addItem(withTitle:"Nothing")
        let colours=NSMenuItem(title:SpotReference.wantedName,action:nil,keyEquivalent:"");colours.tag = -3;referenceMenu.menu?.addItem(colours)
        if !listed.isEmpty {referenceMenu.menu?.addItem(.separator())}
        for (index,source) in listed.enumerated() {
            let item=NSMenuItem(title:source.name,action:nil,keyEquivalent:"");item.tag=index+1;referenceMenu.menu?.addItem(item)
        }
        referenceMenu.menu?.addItem(.separator())
        let other=NSMenuItem(title:"Other Readings…",action:nil,keyEquivalent:"");other.tag = -1;referenceMenu.menu?.addItem(other)
        let chart=NSMenuItem(title:"Wanted Colors Chart…",action:nil,keyEquivalent:"");chart.tag = -4;referenceMenu.menu?.addItem(chart)
        // Readings or a chart chosen from a file are not among the projects, so they get an entry of their own.
        if let chosen,state.reference?.wantedList != true,!listed.contains(where:{$0.name==chosen}) {
            let item=NSMenuItem(title:chosen,action:nil,keyEquivalent:"");item.tag = -2;referenceMenu.menu?.insertItem(item,at:1)
        }
        if state.reference?.wantedList==true {referenceMenu.selectItem(withTag:-3)} else {referenceMenu.selectItem(withTitle:chosen ?? "Nothing")}
    }
    @objc private func chooseReference() {
        let tag=referenceMenu.selectedItem?.tag ?? 0
        if tag == -2 {return}
        if tag == -3 {
            // With none yet there is nothing to compare with, so the first is asked for here.
            if wanted.all.isEmpty {listSources();askWanted()} else {showWanted(choosing:nil)}
            return
        }
        if tag == -4 {
            listSources()
            guard let window=view.window else{return}
            let panel=NSOpenPanel();panel.canChooseFiles=false;panel.canChooseDirectories=true;panel.message="Choose the folder of a chart made from wanted colors."
            panel.beginSheetModal(for:window){[weak self] answer in
                guard let self,answer == .OK,let url=panel.url else{return}
                self.compare{try SpotReference(wantedChart:url,owner:self.chartOwner)}
            }
            return
        }
        if tag == -1 {
            listSources()
            guard let window=view.window else{return}
            let panel=NSOpenPanel();panel.allowedContentTypes=[UTType(filenameExtension:"ti3")].compactMap{$0};panel.message="Choose the chart readings to compare with."
            panel.beginSheetModal(for:window){[weak self] answer in
                guard let self,answer == .OK,let url=panel.url else{return}
                self.compare{
                    guard let table=try WorkTable.read(url).first else{throw WorkError("These readings hold no patches.")}
                    return try SpotReference(name:url.lastPathComponent,table:table,condition:nil,key:url.path,fileURL:url)
                }
            }
            return
        }
        if tag==0 {compare(nil)} else if listed.indices.contains(tag-1) {compare(listed[tag-1].load)}
    }
    /// Sets what new readings are compared with. Readings already taken keep the patch they were read as.
    func compare(_ load:(()throws->SpotReference)?) {
        do{
            let reference=try load?()
            requested=reference?.condition ?? manualCondition ?? surface.condition
            // The note that a check was saved is about the readings it was compared with.
            chartView.show(reference);saved=nil
            change{$0.reference=reference}
            listSources();chartResized()
        }catch let undecided as Undecided {
            listSources()
            guard let window=view.window else{return}
            let alert=NSAlert();alert.messageText=undecided.message;alert.informativeText="The selected set supplies the baseline for new readings. Existing readings keep their original reference."
            let sets=NSPopUpButton();sets.setAccessibilityLabel("Chart readings")
            sets.addItems(withTitles:undecided.sets.map(\.name))
            alert.accessoryView=sets;sets.sizeToFit();alert.addButton(withTitle:"Compare");alert.addButton(withTitle:"Cancel")
            choosing=(alert,sets)
            alert.beginSheetModal(for:window){[weak self] response in
                guard let self else{return}
                self.choosing=nil
                guard response == .alertFirstButtonReturn,undecided.sets.indices.contains(sets.indexOfSelectedItem) else{return}
                let load=undecided.sets[sets.indexOfSelectedItem].load
                // The sheet is still closing; a set that cannot be read puts up another.
                DispatchQueue.main.async {self.compare(load)}
            }
        }catch{
            listSources()
            if let window=view.window {NSAlert(error:error).beginSheetModal(for:window)}
        }
    }

    // MARK: Wanted colors
    /// Compares new readings with the wanted colors, with one of them chosen as the next to read against.
    private func showWanted(choosing name:String?) {
        guard !wanted.all.isEmpty else{compare(nil);return}
        let reference=SpotReference(wanted:wanted.all)
        compare{reference}
        if let patch=reference.patches.first(where:{$0.name==name}) {change{$0.target=patch}}
    }
    /// The latest color on the page, when it was measured: one from a stand-in would be kept as if real.
    private var latestMeasured:(lab:Lab,condition:String)? {
        guard let sample=state.current,sample.used.allSatisfy({!$0.simulated && $0.basis==SpotOptions().basis}),let lab=sample.lab,let condition=sample.readings.last?.condition else{return nil}
        return (lab,condition)
    }
    private func askWanted(editing:Bool=false) {
        guard let window=view.window,window.attachedSheet==nil else{return}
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
            let reason=sample.used.contains(where:\.simulated) ? "This sample contains readings from a simulated instrument. “Use Latest Reading” requires a measurement from a physical instrument.":sample.used.isEmpty ? "This sample has no readings included in its average.":"“Use Latest Reading” requires reflective D50 Lab with the standard 2° observer."
            form.useLatest.toolTip=reason;form.useLatest.setAccessibilityHelp(reason)
            form.problem.stringValue=reason;form.problem.isHidden=false
        }
        wantedForm=form
        window.beginSheet(form.sheet){[weak self] _ in self?.wantedForm=nil}
    }

    private func askChart() {
        guard let window=view.window,window.attachedSheet==nil,state.reference?.wantedList==true else{return}
        let form=WantedChartForm(colors:wanted.all,profiles:chartProfiles()){[weak self] profile,rows in
            // Once laid out and saved, the chart is what the next readings are compared with.
            self?.layOutChart?(profile,rows){folder in self?.compare{try SpotReference(wantedChart:folder,owner:self?.chartOwner)}}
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
            try options.validateInputs()
            let args=try options.command(condition:requested,context:context)
            lastDevice=context.help.map{($0.executable,context.device(override:options.values["-c"]))}
            // A stand-in reads -c's number as a file name, so it is never given one.
            console.beginning(tool:"spotread",model:simulated?.name,simulated:simulated != nil || instrument != nil,mode:SpotOptions.capture[options.mode]+(options.reflective ? " · "+requested:""),usage:context.help?.text)
            let made=try SpotReadSession(state:idle,condition:requested,executable:instrument ?? context.help?.executable,simulating:simulated,options:options,resolvedArguments:args){[weak self] state,status in
                guard let self else{return}
                let unasked = !self.asked,again=self.reconnecting
                self.idle=state;self.session=nil;self.asked=false;self.reconnecting=false
                if let alert=self.waitingToFinish {
                    self.waitingToFinish=nil;alert.window.sheetParent?.endSheet(alert.window,returnCode:.cancel)
                }
                if !unasked {self.idle.commandFeedback=status==0 ? "Instrument disconnected. "+state.summary:"Instrument stopped with status \(status). "+state.summary}
                if unasked {self.idle.commandFeedback="Instrument session ended"+(status==0 ? ".":" with status \(status).")+" "+self.console.lastWords}
                self.update()
                let handoff=self.sessionClosed;self.sessionClosed=nil
                if let handoff {handoff()}
                else if again {self.connect()}
                // spotread ending by itself would otherwise leave the page disconnected without a word.
                else if unasked,let window=self.view.window ?? self.ownerWindow?(),window.attachedSheet==nil {
                    let words=self.console.lastWords
                    NSAlert(error:WorkError("The instrument session ended"+(status==0 ? ".":" with status \(status).")+(words.isEmpty ? "":"\n\n"+words))).beginSheetModal(for:window)
                }
            }
            made.onOutput={[weak self] in self?.console.append($0)}
            made.onChange={[weak self] in self?.update()}
            session=made;update()
            view.window?.makeFirstResponder(view)
        }catch{
            if let window=view.window {NSAlert(error:error).beginSheetModal(for:window)}
        }
    }
    /// Leave the terminal open until its final output has arrived or the operator chooses to stop.
    func endSession(drainingFor window:NSWindow?=nil) {
        guard let session,!asked else{return}
        // Asked to end for its own sake: a reconnection waiting on an earlier ending is called off.
        asked=true;reconnecting=false;session.quit()
        change{$0.commandFeedback="Finishing the instrument session…"}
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
        if state.reference==nil,saveCheck.isEnabled,let folder=projectSpotFolder?() {
            do {
                try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                let name=readingTitle.isEmpty ? suggested(.spot):readingTitle
                try TargetDestination.validateName(name)
                try writeArchive(to:folder.appendingPathComponent(name+".lightpressspot"),options:.withoutOverwriting)
            }catch{if let window=view.window{NSAlert(error:error).beginSheetModal(for:window)}}
            return
        }
        guard saveCheck.isEnabled,let reference=state.reference,let found=state.comparison(reference:reference.key),let save else{return}
        let unit=reference.wanted ? (found.count==1 ? "color":"colors"):(found.count==1 ? "patch":"patches")
        do{saved=("Saved \(found.count) "+unit+" to "+(try save(reference,state.export(reference:reference.key),found)),state.readings);update()}
        catch{if let window=view.window {NSAlert(error:error).beginSheetModal(for:window)}}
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
            // spotread reads a C line of up to 499 bytes from the terminal.
            guard url.path.utf8.count<499,url.path.rangeOfCharacter(from:.controlCharacters)==nil else{
                self.change{$0.commandFeedback="Choose a shorter path without control characters."};return
            }
            self.spectrumDestination=url;self.change{$0.commandFeedback="Saving "+url.lastPathComponent+"…"}
            active.send(url.path+"\r")
        }
    }
    private func askExport(in owner:NSWindow?=nil,completed:(()->Void)?=nil) {
        guard let window=owner ?? view.window,window.attachedSheet==nil else{return}
        let panel=NSSavePanel();panel.allowedContentTypes=[.commaSeparatedText];panel.nameFieldStringValue=(readingTitle.isEmpty ? suggested(.spot):readingTitle)+".csv"
        panel.beginSheetModal(for:window){answer in
            guard answer == .OK,let url=panel.url else{return}
            let text=self.state.csv
            do{
                try Data(text.utf8).write(to:url,options:.atomic)
                self.lastExport=url;self.revealExport.isHidden=false;self.revealExport.toolTip=url.path
                self.exportedCSV=text;self.change{$0.commandFeedback="Exported "+url.lastPathComponent};completed?()
            }catch{NSAlert(error:error).beginSheetModal(for:window)}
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
            else if response == .alertSecondButtonReturn {afterDisconnect(in:window){self.exportedCSV=self.state.csv;then()}}
        };return false
    }
    /// The page is going away for good: the instrument is released and the console window goes with it.
    func close() {
        NotificationCenter.default.removeObserver(self)
        asked=true;reconnecting=false;session?.stop();console.close()
    }
}
