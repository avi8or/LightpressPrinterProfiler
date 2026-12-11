import AppKit
import ImageIO

/// A chart as the instrument reads it: rows (chartread's strip passes) in reading order, each with its patches.
struct ScanChart {
    struct Row {
        let name:String,page:Int
        /// The sheet location of each patch, by position along the row; nil where a short row ends early.
        let locations:[String?]
        /// What was sent to the printer for each patch, shown as sRGB when there is no page image to draw.
        let recipes:[NSColor?]
        var patches:Int {locations.compactMap{$0}.count}
    }
    let rows:[Row],steps:Int
    /// How many rows each printed page holds.
    let passes:[Int]
    /// Each row's first location, for a chart printtarg did not randomize: chartread then takes a row as read from that
    /// end and does not recognize one read in reverse. Empty for a randomized chart (RANDOM_START), which reads either way.
    let starts:[String:String]

    let canOverlayPages:Bool

    init(_ table:WorkTable,pageCount:Int) {
        let layout=PrintedPatchLayout(table,pageCount:pageCount),rgb=table.indices(rgbFields)
        var found=[Int:[Int:Int]]()
        if layout.positions.allSatisfy({$0 != nil}) {
            for (index,place) in layout.positions.enumerated() {
                if let place {found[place.0,default:[:]][place.1]=index}
            }
        }
        steps=layout.stepLabels.count
        passes=layout.pages.map(\.count)
        canOverlayPages = !found.isEmpty && (layout.hasKnownPages || pageCount==1)
        var ordered=[Row]()
        for (page,range) in layout.pages.enumerated() {
            for pass in range {
                guard let members=found[pass] else{continue}
                let order=layout.stepLabels.indices.map{members[$0]}
                let recipes=order.map{index in index.flatMap{i in rgb.flatMap{table.values(table.rows[i],$0)}}.map{NSColor(srgbRed:$0[0]/100,green:$0[1]/100,blue:$0[2]/100,alpha:1)}}
                ordered.append(Row(name:layout.passLabels[pass],page:page,locations:order.map{$0.map{layout.locations[$0]}},recipes:recipes))
            }
        }
        rows=ordered
        // A clipped first position cannot tell the operator where to start the reader.
        starts=table.metadata["RANDOM_START"] != nil ? [:]:rows.reduce(into:[:]){if let first=$1.locations.first ?? nil {$0[$1.name]=first}}
    }
    func readCounts(in readings:WorkTable)->[String:Int] {
        guard let column=readings.fields.firstIndex(of:"SAMPLE_LOC") else{return [:]}
        let held=Set(readings.rows.map{$0[column]})
        var counts=[String:Int]()
        for row in rows {
            counts[row.name]=row.locations.compactMap{$0}.filter(held.contains).count
        }
        return counts
    }
}

enum ScanChartImage {
    /// Only put locations over page pixels if their device colors agree at the patch centers.
    static func verifiedPage(_ url:URL,recipes:[[NSColor?]],capacity:Int,fullPageGrid:CGRect?,maxPixels:Int)->(image:CGImage,bounds:CGRect)? {
        guard let steps=recipes.first?.count,steps>0,recipes.joined().contains(where:{$0 != nil}) else{return nil}
        let options:[CFString:Any]=[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:maxPixels]
        guard let source=CGImageSourceCreateWithURL(url as CFURL,nil),let thumb=CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary) else{return nil}
        let width=CGFloat(thumb.width),height=CGFloat(thumb.height)
        var candidates=[CGRect]()
        // White padding on a short final sheet can hide most of its last pass from the ink detector.
        if recipes.count<capacity,let fullPageGrid {
            var partial=fullPageGrid;partial.size.width *= CGFloat(recipes.count)/CGFloat(capacity)
            candidates.append(partial)
        }
        if let grid=grid(in:thumb) {
            candidates.append(CGRect(x:grid.minX/width,y:grid.minY/height,width:grid.width/width,height:grid.height/height))
        }
        guard !candidates.isEmpty,
              let space=CGColorSpace(name:CGColorSpace.sRGB),
              let raster=CGContext(data:nil,width:thumb.width,height:thumb.height,bitsPerComponent:8,bytesPerRow:thumb.width*4,space:space,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue),
              let pixels=raster.data?.assumingMemoryBound(to:UInt8.self) else{return nil}
        raster.draw(thumb,in:CGRect(x:0,y:0,width:width,height:height))
        for grid in candidates {
            let dx=grid.width/CGFloat(recipes.count),dy=grid.height/CGFloat(steps)
            let matches=recipes.enumerated().allSatisfy{pass,strip in
                strip.enumerated().allSatisfy{step,color in
                    let x=Int((grid.minX+(CGFloat(pass)+0.5)*dx)*width),y=Int((grid.minY+(CGFloat(step)+0.5)*dy)*height)
                    guard (0..<thumb.width).contains(x),(0..<thumb.height).contains(y) else{return false}
                    let at=(y*thumb.width+x)*4
                    // Argyll leaves its padding paper white. A printed color here belongs to another layout.
                    guard let color else{return (0..<3).allSatisfy{pixels[at+$0]>=249}}
                    // Center pixels are resampled to form the preview. Allow a few 8-bit levels of rounding.
                    return [color.redComponent,color.greenComponent,color.blueComponent].enumerated().allSatisfy{
                        abs(CGFloat(pixels[at+$0.offset])/255-$0.element)<=0.025
                    }
                }
            }
            if matches {return (thumb,grid)}
        }
        return nil
    }
    /// Turn the verified patch field so the first strip lies across the top, with its first patch at the right.
    static func rows(of page:URL,recipes:[[NSColor?]],capacity:Int,fullPageGrid:inout CGRect?)->CGImage? {
        guard let (image,bounds)=verifiedPage(page,recipes:recipes,capacity:capacity,fullPageGrid:fullPageGrid,maxPixels:2600) else{return nil}
        if recipes.count==capacity {fullPageGrid=bounds}
        let grid=bounds.applying(CGAffineTransform(scaleX:CGFloat(image.width),y:CGFloat(image.height))).integral
        guard let cut=image.cropping(to:grid),
              let context=CGContext(data:nil,width:cut.height,height:cut.width,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,
                                    bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else{return nil}
        context.translateBy(x:0,y:CGFloat(cut.width));context.rotate(by:-.pi/2)
        context.draw(cut,in:CGRect(x:0,y:0,width:cut.width,height:cut.height))
        return context.makeImage()
    }
    /// Where the patches are: the columns and lines of the page that are mostly ink. Labels and captions are too
    /// sparse to count, and marks set apart in the margin are left out, so both fall outside. Measured from the top left, in pixels.
    static func grid(in image:CGImage)->CGRect? {
        let width=image.width,height=image.height
        guard width>8,height>8,let context=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width,
            space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue) else{return nil}
        context.setFillColor(gray:1,alpha:1);context.fill(CGRect(x:0,y:0,width:width,height:height))
        context.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
        guard let data=context.data else{return nil}
        let pixels=data.bindMemory(to:UInt8.self,capacity:width*height)
        func inked(_ x:Int,_ y:Int)->Bool {pixels[y*width+x]<236}
        // The longest stretch that is mostly ink. A hairline between passes does not end it; the margin before a
        // registration mark or a caption does.
        func span(_ count:Int,_ share:(Int)->Double)->Range<Int>? {
            let bridge=max(2,count*3/1000)
            var best:Range<Int>?,start:Int?,last=0
            for at in 0..<count where share(at)>0.5 {
                if let from=start,at-last>bridge+1 {if best.map({$0.count<last+1-from}) ?? true {best=from..<last+1};start=at}
                if start==nil {start=at}
                last=at
            }
            if let from=start,best.map({$0.count<last+1-from}) ?? true {best=from..<last+1}
            return best.flatMap{$0.count>1 ? $0:nil}
        }
        func columns(_ lines:Range<Int>)->Range<Int>? {span(width){x in Double(lines.filter{inked(x,$0)}.count)/Double(lines.count)}}
        func lines(_ columns:Range<Int>)->Range<Int>? {span(height){y in Double(columns.filter{inked($0,y)}.count)/Double(columns.count)}}
        // The first pass counts the margins too, so it is taken again within the lines it found.
        guard let rough=columns(0..<height),let rows=lines(rough),let exact=columns(rows) else{return nil}
        let found=CGRect(x:exact.lowerBound,y:rows.lowerBound,width:exact.count,height:rows.count)
        return found.width>CGFloat(width)*0.3 && found.height>CGFloat(height)*0.3 ? found:nil
    }
}

extension ScanProgress.Tone {
    var color:NSColor {
        switch self {case .accent:return .controlAccentColor;case .success:return .systemGreen;case .warning:return .systemOrange;case .danger:return .systemRed}
    }
}

/// The chart, drawn as the sheet under the instrument: each row marked as it is read.
final class ScanChartView:NSView {
    override var isFlipped:Bool{true}
    let chart:ScanChart
    private(set) var images=[Int:NSImage]()
    var marks=[String:RowMark](),badPatch=[String:Int](),current:String?,tone=NSColor.controlAccentColor
    private(set) var frames=[String:NSRect]()
    private var sheets=[Int:NSRect]()
    private let left:CGFloat=40,right:CGFloat=84
    // Drawn on white paper whatever the appearance, so these do not follow it.
    private let ink=NSColor(srgbRed:0.37,green:0.37,blue:0.35,alpha:1),good=NSColor(srgbRed:0.20,green:0.51,blue:0.04,alpha:1),bad=NSColor(srgbRed:0.82,green:0.12,blue:0.15,alpha:1)

    init(_ chart:ScanChart){self.chart=chart;super.init(frame:.zero)}
    required init?(coder:NSCoder){fatalError()}
    func show(_ image:NSImage,page:Int){images[page]=image}

    /// Lays the rows out for a width, with room above and below so the first and last can sit mid-view.
    func layout(width:CGFloat,padding:CGFloat) {
        let across=max(120,width-left-right)
        var y=padding
        frames=[:];sheets=[:]
        for page in chart.passes.indices {
            let rows=chart.rows.filter{$0.page==page}
            guard !rows.isEmpty else{continue}
            if let image=images[page],image.size.width>0 {
                let tall=across*image.size.height/image.size.width,each=tall/CGFloat(rows.count)
                sheets[page]=NSRect(x:left,y:y,width:across,height:tall)
                for (index,row) in rows.enumerated() {frames[row.name]=NSRect(x:left,y:y+CGFloat(index)*each,width:across,height:each)}
                y+=tall
            }else{
                for row in rows {frames[row.name]=NSRect(x:left,y:y,width:across,height:26);y+=30}
            }
            y+=24
        }
        setFrameSize(NSSize(width:width,height:y-24+padding));needsDisplay=true;window?.invalidateCursorRects(for:self)
    }
    func patchFrame(_ row:ScanChart.Row,_ patch:Int)->NSRect? {
        guard let frame=frames[row.name],patch>0,patch<=row.locations.count,row.locations[patch-1] != nil else{return nil}
        let each=frame.width/CGFloat(chart.steps)
        // A page image is the sheet turned a quarter to the right, which puts a row's first patch at its right end.
        let x=frame.maxX-CGFloat(patch)*each
        return NSRect(x:x,y:frame.minY,width:each,height:frame.height)
    }
    override func draw(_ dirty:NSRect) {
        NSColor.white.setFill();dirty.fill()
        for (page,sheet) in sheets where sheet.intersects(dirty) {
            images[page]?.draw(in:sheet,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:[.interpolation:NSImageInterpolation.high.rawValue])
        }
        for row in chart.rows {
            guard let frame=frames[row.name],frame.insetBy(dx:-left-right,dy:-8).intersects(dirty) else{continue}
            let mark=marks[row.name] ?? .unread,active=row.name==current
            if images[row.page]==nil {
                for (index,color) in row.recipes.enumerated() {
                    guard let color,let patch=patchFrame(row,index+1) else{continue}
                    color.setFill();patch.insetBy(dx:1,dy:0).fill()
                }
            }
            // Rows away from the instrument recede: unread ones most, so the eye finds what is left.
            if !active {NSColor.white.withAlphaComponent(mark == .unread ? 0.6:0.2).setFill();frame.fill(using:.sourceOver)}
            if mark != .unread {
                let stroke=NSBezierPath();stroke.lineCapStyle = .round
                stroke.move(to:NSPoint(x:frame.minX-4,y:frame.midY));stroke.line(to:NSPoint(x:frame.maxX+4,y:frame.midY))
                // A light edge keeps the line legible across dark patches.
                let weight=min(5,max(3,frame.height*0.22))
                NSColor.white.setStroke();stroke.lineWidth=weight+2;stroke.stroke()
                if mark == .failed {stroke.setLineDash([8,7],count:2,phase:0)}
                (mark == .failed ? bad:good).setStroke();stroke.lineWidth=weight;stroke.stroke()
            }
            if let patch=badPatch[row.name].flatMap({patchFrame(row,$0)}) {
                let box=patch.insetBy(dx:max(1,patch.width*0.15),dy:max(1,patch.height*0.15)),cross=NSBezierPath()
                cross.move(to:NSPoint(x:box.minX,y:box.minY));cross.line(to:NSPoint(x:box.maxX,y:box.maxY))
                cross.move(to:NSPoint(x:box.maxX,y:box.minY));cross.line(to:NSPoint(x:box.minX,y:box.maxY))
                NSColor.white.setStroke();cross.lineWidth=4;cross.stroke();bad.setStroke();cross.lineWidth=2;cross.stroke()
            }
            if active {
                let outline=NSBezierPath(rect:frame.insetBy(dx:-3,dy:-3));outline.lineWidth=2.5;tone.setStroke();outline.stroke()
            }
            let size=min(12,max(7,frame.height-3))
            let name=NSAttributedString(string:row.name,attributes:[.font:NSFont.systemFont(ofSize:size,weight:active ? .bold:.regular),.foregroundColor:ink])
            name.draw(at:NSPoint(x:frame.minX-10-name.size().width,y:frame.midY-name.size().height/2))
            if mark != .unread {
                let check=NSAttributedString(string:mark == .failed ? "×":"✓",attributes:[.font:NSFont.systemFont(ofSize:min(17,max(10,frame.height)),weight:.bold),.foregroundColor:mark == .failed ? bad:good])
                let at=NSPoint(x:frame.maxX+12,y:frame.midY-check.size().height/2);check.draw(at:at)
                if mark == .kept {
                    let tag=NSAttributedString(string:"kept",attributes:[.font:NSFont.systemFont(ofSize:min(11,max(8,frame.height-4))),.foregroundColor:NSColor(srgbRed:0.15,green:0.31,blue:0.04,alpha:1)])
                    let pill=NSRect(x:at.x+check.size().width+5,y:frame.midY-tag.size().height/2-1,width:tag.size().width+12,height:tag.size().height+2)
                    NSColor(srgbRed:0.92,green:0.95,blue:0.87,alpha:1).setFill();NSBezierPath(roundedRect:pill,xRadius:pill.height/2,yRadius:pill.height/2).fill()
                    tag.draw(at:NSPoint(x:pill.minX+6,y:pill.minY+1))
                }
            }
        }
    }
    /// A row clicked on the sheet.
    var onPick:((String)->Void)?
    /// The view that takes the scan's keys, given them back when the sheet is clicked.
    weak var keys:NSView?
    func row(at point:NSPoint)->String? {frames.first{$0.value.insetBy(dx:-left,dy:0).contains(point)}?.key}
    override func mouseDown(with event:NSEvent) {
        window?.makeFirstResponder(keys)
        if let row=row(at:convert(event.locationInWindow,from:nil)) {onPick?(row)}
    }
    override func resetCursorRects(){for frame in frames.values {addCursorRect(frame,cursor:.pointingHand)}}
    override func isAccessibilityElement()->Bool{true}
    override func accessibilityRole()->NSAccessibility.Role?{.image}
    override func accessibilityLabel()->String?{"Chart"}
    override func accessibilityValue()->Any? {
        func rows(_ mark:RowMark)->[String] {chart.rows.map(\.name).filter{(marks[$0] ?? .unread)==mark}}
        func list(_ names:[String])->String {names.prefix(6).joined(separator:", ")+(names.count>6 ? " and \(names.count-6) more":"")}
        let state:[RowMark:String]=[.unread:"not read",.read:"read",.kept:"kept",.failed:"not read after a problem or a skip"]
        let kept=rows(.kept),failed=rows(.failed)
        var text="\(rows(.read).count+kept.count) of \(chart.rows.count) rows read"
        if !kept.isEmpty {text+=", kept: \(list(kept))"}
        if !failed.isEmpty {text+=". Not read after a problem or a skip: \(list(failed))"}
        if let row=current {text+=". Current row \(row): \(state[marks[row] ?? .unread]!)"+(badPatch[row].map{", patch \($0) marked"} ?? "")}
        return text
    }
}

/// How a partly read chart is described wherever it is listed, so the page and its menus agree.
struct ScanCoverage:Equatable {
    let read:Int,total:Int
    var fraction:Double {total>0 ? min(1,Double(read)/Double(total)):0}
    /// Never rounds up to a whole chart: 99.6% is not finished.
    var percent:Int {read>=total ? 100:min(99,Int((fraction*100).rounded(.down)))}
    var title:String {read>=total ? "Scan not finished":"Partly scanned · \(percent)%"}
    var detail:String {
        let counts="\(read.formatted()) of \(total.formatted()) patches read."
        return read>=total ? counts+" The instrument stopped before saving cleanly. Continue the scan to finish it.":counts+" Continue the scan to read the rest; it opens at the first unread row."
    }
}

/// Takes the keys the scan answers with, so no button has to be found while holding the instrument.
final class ScanPageView:NSView {
    var onKey:((NSEvent)->Bool)?
    override var acceptsFirstResponder:Bool{true}
    override func keyDown(with event:NSEvent){
        if event.modifierFlags.intersection([.command,.control,.option]).isEmpty,onKey?(event)==true {return}
        super.keyDown(with:event)
    }
    override func mouseDown(with event:NSEvent){window?.makeFirstResponder(self)}
    // The page is put back whenever its stage refreshes; the scan's keys must come back to it each time.
    override func viewDidMoveToWindow(){DispatchQueue.main.async{[weak self] in if let self,let window=self.window,window.attachedSheet==nil {window.makeFirstResponder(self)}}}
}

/// Scanning a chart, as the Measure & review page shows it: what to do now, the sheet with each row marked as it
/// is read, and chartread's own words in a console underneath.
final class ScanPage:NSObject {
    let view=ScanPageView(),chart:ScanChart,name:String
    let chartView:ScanChartView,scroll=NSScrollView()
    let letter=label("",96,.semibold),title=NSTextField(wrappingLabelWithString:""),hint=NSTextField(wrappingLabelWithString:""),key=label("",13)
    private(set) lazy var useAnyway=WorkButton("Use Anyway"){[weak self] in self?.session?.useAnyway()}
    private lazy var answerPrompt=WorkButton("Continue"){[weak self] in self?.session?.anyKey()}
    private lazy var saveScan=WorkButton("Finish…"){[weak self] in self?.askFinish()}
    private(set) lazy var skip=WorkButton("Skip Row"){[weak self] in self?.session?.skipRow()}
    private(set) lazy var calibrate=WorkButton("Calibrate…"){[weak self] in self?.askCalibrate()}
    private(set) lazy var finish=WorkButton("Finish…"){[weak self] in self?.askFinish()}
    private(set) lazy var stop=WorkButton("Stop Scan"){[weak self] in self?.askStop()}
    /// chartread's moves between rows, beside the row they act on: up and down as the rows lie on the sheet.
    let stepper=NSSegmentedControl(images:[NSImage(systemSymbolName:"chevron.up",accessibilityDescription:"Previous row")!,NSImage(systemSymbolName:"chevron.down",accessibilityDescription:"Next row")!],trackingMode:.momentary,target:nil,action:nil)
    private(set) lazy var nextUnread=WorkButton("Next Unread"){[weak self] in self?.session?.move(.nextUnread)}
    let meter=NSProgressIndicator()
    private(set) var session:ScanSession?
    /// Set when the scan is being saved only to reopen it, so the instrument calibrates again.
    private(set) var recalibrating=false
    var onProgress:(()->Void)?
    private var pauseWhenReady=false
    func pauseForHandoff() {
        guard let session,session.isRunning else{return}
        if session.progress.takesCommands {
            pauseWhenReady=false
            if session.progress.holdsReadings {session.finish()}else{stopped=true;session.stop()}
        }else if !session.progress.holdsReadings,session.progress.waiting != .working {
            pauseWhenReady=false;stopped=true;session.stop()
        }else{
            pauseWhenReady=true;hint.stringValue="Waiting for the instrument to finish its current action before pausing."
        }
    }
    func cancelPendingPause(){pauseWhenReady=false}
    func stopForHandoff(){pauseWhenReady=false;stopped=true;session?.stop()}

    private(set) lazy var instrumentConsole=InstrumentConsole(windowTitle:"Scan Console",subtitle:name)
    var console:NSTextView {instrumentConsole.text}
    var consoleLine:NSTextField {instrumentConsole.line}
    var entry:NSTextField {instrumentConsole.entry}
    var consoleWindow:NSWindow? {instrumentConsole.window}
    private var shownRow:String?,asking=false,sheet:NSWindow?
    /// Whether the person ended the scan themselves, so its ending needs no explaining.
    private(set) var stopped=false
    /// chartread's last words, for when it ends by itself.
    var lastWords:String {instrumentConsole.lastWords}

    /// The stand-in this scan runs on in place of an instrument, when one is chosen in Settings.
    let simulated:SimulatedInstrument?
    private(set) lazy var notice=SimulationNotice(simulated?.notice)
    init(chart:ScanChart,pages:[URL?],name:String,simulated:SimulatedInstrument?=nil) {
        self.chart=chart;self.name=name;self.simulated=simulated;chartView=ScanChartView(chart)
        super.init()
        build()
        // Page images are large; the rows are drawn from the chart's recipes until each is ready.
        guard chart.canOverlayPages,!pages.isEmpty else{return}
        DispatchQueue.global(qos:.userInitiated).async{[weak self] in
            let byPage=Dictionary(grouping:chart.rows,by:\.page),capacity=chart.passes.max() ?? 0
            var fullPageGrid:CGRect?
            for (index,url) in pages.enumerated() {
                guard self != nil else{return}
                guard let url,let rows=byPage[index],rows.count==chart.passes[index],
                      let image=ScanChartImage.rows(of:url,recipes:rows.map(\.recipes),capacity:capacity,fullPageGrid:&fullPageGrid) else{continue}
                DispatchQueue.main.async{[weak self] in
                    guard let self else{return}
                    self.chartView.show(NSImage(cgImage:image,size:NSSize(width:image.width,height:image.height)),page:index)
                    self.fitChart();self.centre(animated:false)
                }
            }
        }
    }
    var isRunning:Bool {session?.isRunning ?? false}
    var commands:[(button:NSButton,title:String)] {[(skip,"Skip Row"),(calibrate,"Calibrate…"),(finish,"Finish…"),(stop,"Stop Scan")]}
    var subtitle:String {
        guard let progress=session?.progress else{return name}
        return [simulated==nil ? nil:"Simulated",name,"\(progress.patchesRead) of \(progress.patchTotal) patches read (\(Int((progress.fraction*100).rounded(.down)))%)",session?.acquisition.mode].compactMap{$0}.joined(separator:" · ")
    }

    private func build() {
        letter.alignment = .center;letter.setAccessibilityLabel("Row")
        title.font = .systemFont(ofSize:22,weight:.semibold);title.maximumNumberOfLines=2
        hint.font = .systemFont(ofSize:14);hint.textColor = .secondaryLabelColor;hint.maximumNumberOfLines=3
        key.lineBreakMode = .byWordWrapping;key.maximumNumberOfLines=2
        for text in [title,hint,key] {text.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)}
        useAnyway.toolTip="Accepts the flagged reading for this row without another scan."
        let answer=workStack([answerPrompt,useAnyway,saveScan,key]),words=workStack([title,hint,answer],vertical:true)
        answer.detachesHiddenViews=true
        words.spacing=4

        scroll.documentView=chartView;scroll.hasVerticalScroller=true;scroll.hasHorizontalScroller=true;scroll.autohidesScrollers=true
        scroll.allowsMagnification=true;scroll.minMagnification=0.5;scroll.maxMagnification=6
        scroll.drawsBackground=true;scroll.backgroundColor = .white;scroll.borderType = .noBorder
        scroll.postsFrameChangedNotifications=true
        NotificationCenter.default.addObserver(self,selector:#selector(chartResized),name:NSView.frameDidChangeNotification,object:scroll)
        let zoom=NSSegmentedControl(images:[NSImage(systemSymbolName:"minus.magnifyingglass",accessibilityDescription:"Zoom out")!,NSImage(systemSymbolName:"plus.magnifyingglass",accessibilityDescription:"Zoom in")!],
                                    trackingMode:.momentary,target:self,action:#selector(zoom(_:)))
        zoom.controlSize = .small;zoom.setAccessibilityLabel("Chart zoom")
        zoom.setToolTip("Zoom out",forSegment:0);zoom.setToolTip("Zoom in",forSegment:1)
        zoom.setWidth(28,forSegment:0);zoom.setWidth(28,forSegment:1);zoom.setContentHuggingPriority(.required,for:.horizontal)
        stepper.target=self;stepper.action=#selector(step(_:));stepper.setAccessibilityLabel("Move between rows")
        stepper.setToolTip("Previous row (↑)",forSegment:0);stepper.setToolTip("Next row (↓)",forSegment:1)
        nextUnread.toolTip="Go to the next row that has not been read";nextUnread.controlSize = .regular
        // Moving sits above looking: the row controls change what chartread reads next, zoom only the view.
        let moves=workStack([stepper,nextUnread]),tools=workStack([moves,zoom],vertical:true)
        let moveWidth=stepper.fittingSize.width + moves.spacing + nextUnread.fittingSize.width
        moves.widthAnchor.constraint(greaterThanOrEqualToConstant:ceil(moveWidth)).isActive=true
        for control in [stepper as NSView,nextUnread] {control.setContentCompressionResistancePriority(.required,for:.horizontal)}
        tools.alignment = .trailing;tools.spacing=10
        let band=workStack([letter,words,tools]);band.spacing=18;band.edgeInsets = .init(top:10,left:20,bottom:10,right:20)
        band.distribution = .fill;band.setAccessibilityLabel("Scan status")
        // The words take the room; the controls keep their size at the band's trailing edge.
        words.setHuggingPriority(.init(1),for:.horizontal)
        for group in [moves,tools] {group.setHuggingPriority(.required,for:.horizontal)}
        meter.isIndeterminate=false;meter.minValue=0;meter.maxValue=1;meter.style = .bar;meter.controlSize = .small
        meter.setAccessibilityLabel("Chart read")
        chartView.onPick={[weak self] in self?.session?.go(to:$0)};chartView.keys=view

        func rule()->NSBox{let line=NSBox();line.boxType = .separator;return line}
        let rules=[rule(),rule()]
        // The meter takes the place of a rule under the band: how far the chart is read, at a glance.
        let bar=instrumentConsole.bar
        let parts:[NSView]=[notice,band,meter,scroll,rules[0],instrumentConsole.host,rules[1],bar]
        for part in parts {part.translatesAutoresizingMaskIntoConstraints=false;view.addSubview(part)}
        var pins=[NSLayoutConstraint]()
        for (above,below) in zip(parts,parts.dropFirst()) {pins.append(below.topAnchor.constraint(equalTo:above.bottomAnchor))}
        for part in parts {pins += [part.leadingAnchor.constraint(equalTo:view.leadingAnchor),part.trailingAnchor.constraint(equalTo:view.trailingAnchor)]}
        let bandHeight=band.heightAnchor.constraint(equalToConstant:132)
        // The band keeps its height so the chart does not jump as its words change; long advice may still grow it.
        bandHeight.priority = .defaultHigh
        pins += [notice.topAnchor.constraint(equalTo:view.topAnchor),bar.bottomAnchor.constraint(equalTo:view.bottomAnchor),bandHeight,
            band.heightAnchor.constraint(greaterThanOrEqualToConstant:132),letter.widthAnchor.constraint(greaterThanOrEqualToConstant:120),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant:140)]
        NSLayoutConstraint.activate(pins)
        scroll.setContentHuggingPriority(.init(1),for:.vertical);scroll.setContentCompressionResistancePriority(.init(1),for:.vertical)
        view.onKey={[weak self] in self?.answerKey($0) ?? false}
        instrumentConsole.send={[weak self] text in
            guard let session=self?.session else{return}
            let singleKey=session.progress.answersKey || session.progress.atStripMenu
            session.send(singleKey && text.count==1 ? text:text+"\r")
        }
    }

    func attach(_ session:ScanSession) {
        self.session=session
        session.onOutput={[weak self] in self?.instrumentConsole.append($0)}
        session.onChange={[weak self] in self?.update()}
        update()
    }
    /// A key answers a calibration or a problem. At any other moment it is not for the scan.
    private func answerKey(_ event:NSEvent)->Bool {
        guard let session else{return false}
        // The arrows move between rows, as the rows lie on the sheet. They are never an answer.
        if event.keyCode==126 || event.keyCode==125 {session.move(event.keyCode==126 ? .previous:.next);return true}
        guard session.progress.answersKey else{return false}
        session.anyKey();return true
    }
    @objc private func step(_ sender:NSSegmentedControl){session?.move(sender.selectedSegment==0 ? .previous:.next)}

    func update() {
        guard let session else{return}
        let progress=session.progress,shown=progress.display
        letter.stringValue=shown.letter;letter.textColor=shown.tone == .accent ? Self.letterColor:shown.tone.color
        // Long row names shrink to stay in the band.
        letter.font = .systemFont(ofSize:shown.letter.count>2 ? 64:96,weight:.semibold)
        title.stringValue=shown.title;hint.stringValue=shown.hint;hint.isHidden=shown.hint.isEmpty
        key.stringValue=shown.key;useAnyway.isHidden = !shown.useAnyway
        key.font = .systemFont(ofSize:progress.answersKey ? 17:13,weight:progress.answersKey ? .semibold:.regular)
        key.textColor=progress.answersKey ? .labelColor:.secondaryLabelColor
        answerPrompt.isHidden = !progress.answersKey;answerPrompt.title=progress.waiting == .key ? "Retry":"Continue"
        saveScan.isHidden = !progress.allRead || !progress.takesCommands
        let status:InstrumentStatus
        switch progress.waiting {
        case .finished:status = .closed
        case .calibration:status = .calibration
        case .calibrated:status = .calibrated
        case .scan:status = .ready
        case .read:status = .received
        case .unknown,.unread:status = .input
        case .key:status = progress.problem == .communication ? .communication:progress.problem == .needsCalibration ? .calibration:.problem
        case .working:status = progress.current==nil ? .starting:.busy
        }
        instrumentConsole.showStatus(status,detail:[name,session.acquisition.mode,shown.title,shown.hint].filter{!$0.isEmpty}.joined(separator:"\n"),simulated:simulated != nil)
        chartView.marks=progress.marks;chartView.badPatch=progress.badPatch;chartView.current=progress.focus;chartView.tone=shown.tone.color
        chartView.needsDisplay=true
        for button in [skip,calibrate,finish,nextUnread] {button.isEnabled=progress.takesCommands}
        stepper.isEnabled=progress.takesCommands;nextUnread.isEnabled=progress.takesCommands && progress.unreadRows>0
        meter.doubleValue=progress.fraction;meter.setAccessibilityValue("\(Int((progress.fraction*100).rounded(.down))) percent")
        stop.isEnabled=session.isRunning
        view.window?.toolbar?.validateVisibleItems()
        if progress.focus != shownRow {shownRow=progress.focus;centre(animated:true)}
        if case .unknown=progress.waiting,!instrumentConsole.isOpen,consoleWindow==nil {instrumentConsole.show(true)}
        if case .unread=progress.waiting,!asking {askUnread()}
        onProgress?()
        if pauseWhenReady,session.progress.takesCommands {pauseForHandoff()}
    }

    static var letterColor:NSColor {
        switch appPreferences.string(forKey:"scan.letterColor") {
        case "System text":return .labelColor
        case "System accent":return .controlAccentColor
        default:return WorkspacePalette.light(NSColor(srgbRed:0.21,green:0.38,blue:0.03,alpha:1),
                                              otherwise:NSColor(srgbRed:0.73,green:0.94,blue:0.38,alpha:1))
        }
    }

    // MARK: Chart
    @objc private func chartResized(){fitChart();centre(animated:false)}
    func fitChart() {
        let visible=scroll.contentSize
        guard visible.width>0 else{return}
        chartView.layout(width:visible.width,padding:max(40,visible.height/2))
    }
    /// Brings the row on the instrument to the middle of the view, easing to a stop.
    func centre(animated:Bool) {
        // Before chartread names a row, the first one still to read is where the scan will begin.
        let marks=session?.progress.marks ?? [:]
        guard let row=session?.progress.focus ?? chart.rows.first(where:{marks[$0.name] != .read})?.name ?? chart.rows.first?.name,let frame=chartView.frames[row] else{return}
        let clip=scroll.contentView
        var origin=clip.bounds.origin
        origin.y=max(0,min(chartView.frame.height-clip.bounds.height,frame.midY-clip.bounds.height/2))
        guard animated,view.window != nil,!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else{clip.setBoundsOrigin(origin);scroll.reflectScrolledClipView(clip);return}
        NSAnimationContext.runAnimationGroup{context in
            context.duration=0.9;context.timingFunction=CAMediaTimingFunction(controlPoints:0.22,1,0.36,1)
            clip.animator().setBoundsOrigin(origin)
        }completionHandler:{[weak self] in self.map{$0.scroll.reflectScrolledClipView($0.scroll.contentView)}}
    }
    @objc private func zoom(_ sender:NSSegmentedControl) {
        let clip=scroll.contentView.bounds,factor:CGFloat=sender.selectedSegment==0 ? 0.8:1.25
        scroll.animator().setMagnification(max(scroll.minMagnification,min(scroll.maxMagnification,scroll.magnification*factor)),centeredAt:NSPoint(x:clip.midX,y:clip.midY))
    }

    // MARK: Commands
    /// `losing` is for an action that throws readings away: carrying on is then the default, so Return cannot lose them.
    private func ask(_ message:String,_ detail:String,_ action:String,_ other:String,losing:Bool=false,then:@escaping()->Void) {
        guard let window=view.window,window.attachedSheet==nil else{return}
        let alert=NSAlert();alert.messageText=message;alert.informativeText=detail
        if losing {alert.addButton(withTitle:other);alert.addButton(withTitle:action).hasDestructiveAction=true}
        else {alert.addButton(withTitle:action);alert.addButton(withTitle:other)}
        sheet=alert.window
        alert.beginSheetModal(for:window){[weak self] in self?.sheet=nil;if $0 == (losing ? .alertSecondButtonReturn:.alertFirstButtonReturn) {then()}}
    }
    func askStop() {
        guard let session,session.isRunning else{return}
        guard session.task.isRunning else{title.stringValue="Finishing the chart scan…";hint.stringValue="Reading the final instrument output.";stop.isEnabled=false;return}
        ask("Stop this scan?","Rows read since the scan started are not saved. To save them and read the rest later, choose “Finish…”.","Stop Scan","Continue Scanning",losing:true){[weak self] in self?.stopped=true;session.stop()}
    }
    private func askFinish() {
        guard let session else{return}
        let progress=session.progress
        if !progress.holdsReadings {
            ask("Nothing has been read yet","Finishing now saves nothing. Stop the scan, or carry on with row \(progress.current ?? "").","Stop Scan","Continue Scanning",losing:true){[weak self] in self?.stopped=true;session.stop()}
        }else if progress.unfinished {
            ask(progress.unreadTitle,"The rows read so far are saved. Resume this scan later to read the rest; a profile cannot be built until then.","Save Partial Scan","Continue Scanning"){session.finish()}
        }else{session.finish()}
    }
    private func askCalibrate() {
        guard let session else{return}
        ask("Calibrate the instrument again?","The rows read so far are saved and the scan reopens, so the instrument calibrates before the next row.","Calibrate","Cancel"){[weak self] in
            self?.recalibrating=true
            if session.progress.holdsReadings {session.finish()} else {session.stop()}
        }
    }
    /// chartread asking by itself whether to finish with patches unread: nothing here asked it to finish.
    private func askUnread() {
        guard let session,let window=view.window,window.attachedSheet==nil else{return}
        asking=true
        let alert=NSAlert();alert.messageText=session.progress.unreadTitle
        alert.informativeText="The rows read so far are saved. Resume this scan later to read the rest."
        alert.addButton(withTitle:"Save Partial Scan");alert.addButton(withTitle:"Continue Scanning")
        sheet=alert.window
        alert.beginSheetModal(for:window){[weak self] in self?.asking=false;self?.sheet=nil;if $0 != .abort {session.answerUnread($0 == .alertFirstButtonReturn)}}
    }

    @objc func toggleConsole() {instrumentConsole.toggle()}
    /// Moves the console to a window of its own, or brings it back.
    @objc func popOutConsole() {instrumentConsole.togglePopOut()}
    /// The page is going away: its console window goes with it.
    func close() {
        NotificationCenter.default.removeObserver(self)
        // A question about a scan that has ended has nothing left to decide, and would hold up saving it.
        if let sheet,let window=view.window,window.attachedSheet===sheet {window.endSheet(sheet,returnCode:.abort)}
        instrumentConsole.close()
    }
}
