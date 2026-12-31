import AppKit
import ImageIO

/// Rows follow chartread strip order
struct ScanChart {
    struct Row {
        let name:String,page:Int
        /// A nil entry preserves an empty patch position on the printed sheet
        let locations:[String?]
        /// Printer RGB shown as an sRGB approximation when no raster is available
        let recipes:[NSColor?]
        var patches:Int {locations.compactMap{$0}.count}
    }
    let rows:[Row],steps:Int
    /// Strip count per printed page
    let passes:[Int]
    /// A clipped strip can lack a start. By default chartread needs RANDOM_START and a bidirectional reader to detect reverse passes.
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
        // A clipped first patch gives no reliable starting location
        starts=rows.reduce(into:[:]){if let first=$1.locations.first ?? nil {$0[$1.name]=first}}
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
    static func verifiedPage(_ url:URL,recipes:[[NSColor?]],capacity:Int,fullPageGrid:CGRect?,maxPixels:Int)->(image:CGImage,bounds:CGRect)? {
        guard let steps=recipes.first?.count,steps>0,recipes.joined().contains(where:{$0 != nil}) else{return nil}
        let options:[CFString:Any]=[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:maxPixels]
        guard let source=CGImageSourceCreateWithURL(url as CFURL,nil),let thumb=CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary) else{return nil}
        let width=CGFloat(thumb.width),height=CGFloat(thumb.height)
        var candidates=[CGRect]()
        // White padding can hide the last pass on a short sheet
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
                    // Argyll leaves unused positions paper white
                    guard let color else{return (0..<3).allSatisfy{pixels[at+$0]>=249}}
                    // Preview resampling can shift center values by a few 8-bit levels
                    return [color.redComponent,color.greenComponent,color.blueComponent].enumerated().allSatisfy{
                        abs(CGFloat(pixels[at+$0.offset])/255-$0.element)<=0.025
                    }
                }
            }
            if matches {return (thumb,grid)}
        }
        return nil
    }
    /// Rotates the first strip to the top with its first patch on the right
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
    /// Returns the patch field in pixels from the top left
    static func grid(in image:CGImage)->CGRect? {
        let width=image.width,height=image.height
        guard width>8,height>8,let context=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width,
            space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue) else{return nil}
        context.setFillColor(gray:1,alpha:1);context.fill(CGRect(x:0,y:0,width:width,height:height))
        context.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
        guard let data=context.data else{return nil}
        let pixels=data.bindMemory(to:UInt8.self,capacity:width*height)
        func inked(_ x:Int,_ y:Int)->Bool {pixels[y*width+x]<236}
        // Bridge hairlines between passes while excluding separated registration marks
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
        // A full-page estimate includes margins that dilute the ink coverage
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

final class ScanChartView:NSView {
    override var isFlipped:Bool{true}
    let chart:ScanChart
    private(set) var images=[Int:NSImage]()
    var marks=[String:RowMark](),badPatch=[String:Int](),current:String?,tone=NSColor.controlAccentColor
    private(set) var frames=[String:NSRect]()
    private var sheets=[Int:NSRect]()
    private let left:CGFloat=84,right:CGFloat
    // The chart stays white in Dark Mode, so its ink colors must stay dark
    private let ink=NSColor(srgbRed:0.37,green:0.37,blue:0.35,alpha:1),good=NSColor(srgbRed:0.20,green:0.51,blue:0.04,alpha:1),bad=NSColor(srgbRed:0.82,green:0.12,blue:0.15,alpha:1)

    init(_ chart:ScanChart){
        self.chart=chart
        let font=NSFont.boldSystemFont(ofSize:12)
        let widest=chart.rows.map{($0.name as NSString).size(withAttributes:[.font:font]).width}.max() ?? 0
        right=max(40,ceil(widest)+20)
        super.init(frame:.zero)
    }
    required init?(coder:NSCoder){fatalError()}
    func show(_ image:NSImage,page:Int){images[page]=image}

    // Leave room to center the first and last rows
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
        let x=frame.maxX-CGFloat(patch)*each
        return NSRect(x:x,y:frame.minY,width:each,height:frame.height)
    }
    func labelFrame(for strip:NSRect)->NSRect {
        NSRect(x:strip.maxX+10,y:strip.minY,width:right-20,height:strip.height)
    }
    private func rowArea(_ strip:NSRect)->NSRect {
        NSRect(x:0,y:strip.minY,width:bounds.width,height:strip.height)
    }
    override func draw(_ dirty:NSRect) {
        NSColor.white.setFill();dirty.fill()
        for (page,sheet) in sheets where sheet.intersects(dirty) {
            images[page]?.draw(in:sheet,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:[.interpolation:NSImageInterpolation.high.rawValue])
        }
        for row in chart.rows {
            guard let frame=frames[row.name],rowArea(frame).insetBy(dx:0,dy:-8).intersects(dirty) else{continue}
            let mark=marks[row.name] ?? .unread,active=row.name==current
            if images[row.page]==nil {
                for (index,color) in row.recipes.enumerated() {
                    guard let color,let patch=patchFrame(row,index+1) else{continue}
                    color.setFill();patch.insetBy(dx:1,dy:0).fill()
                }
            }
            if !active {NSColor.white.withAlphaComponent(mark == .unread ? 0.6:0.2).setFill();frame.fill(using:.sourceOver)}
            if mark != .unread {
                let stroke=NSBezierPath();stroke.lineCapStyle = .round
                stroke.move(to:NSPoint(x:frame.minX-4,y:frame.midY));stroke.line(to:NSPoint(x:frame.maxX+4,y:frame.midY))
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
            name.draw(at:NSPoint(x:labelFrame(for:frame).minX,y:frame.midY-name.size().height/2))
            if mark != .unread {
                let check=NSAttributedString(string:mark == .failed ? "×":"✓",attributes:[.font:NSFont.systemFont(ofSize:min(17,max(10,frame.height)),weight:.bold),.foregroundColor:mark == .failed ? bad:good])
                let at=NSPoint(x:frame.minX-12-check.size().width,y:frame.midY-check.size().height/2);check.draw(at:at)
                if mark == .kept {
                    let tag=NSAttributedString(string:"kept",attributes:[.font:NSFont.systemFont(ofSize:min(11,max(8,frame.height-4))),.foregroundColor:NSColor(srgbRed:0.15,green:0.31,blue:0.04,alpha:1)])
                    let pill=NSRect(x:at.x-5-tag.size().width-12,y:frame.midY-tag.size().height/2-1,width:tag.size().width+12,height:tag.size().height+2)
                    NSColor(srgbRed:0.92,green:0.95,blue:0.87,alpha:1).setFill();NSBezierPath(roundedRect:pill,xRadius:pill.height/2,yRadius:pill.height/2).fill()
                    tag.draw(at:NSPoint(x:pill.minX+6,y:pill.minY+1))
                }
            }
        }
    }
    var onPick:((String)->Void)?
    private(set) var isPickingRow=false
    var canChooseRow=false {didSet{if oldValue != canChooseRow {window?.invalidateCursorRects(for:self)}}}
    weak var keys:NSView?
    func row(at point:NSPoint)->String? {frames.first{rowArea($0.value).contains(point)}?.key}
    override func mouseDown(with event:NSEvent) {
        guard canChooseRow else{return}
        if event.modifierFlags.contains(.control) {
            if let menu=menu(for:event){NSMenu.popUpContextMenu(menu,with:event,for:self)}
            return
        }
        window?.makeFirstResponder(keys)
        guard let row=row(at:convert(event.locationInWindow,from:nil)) else{return}
        isPickingRow=true
        defer{isPickingRow=false}
        onPick?(row)
    }
    override func menu(for event:NSEvent)->NSMenu? {
        guard canChooseRow,let row=row(at:convert(event.locationInWindow,from:nil)) else{return nil}
        let menu=NSMenu(),go=menu.addItem(withTitle:"Go to Row \(row)",action:#selector(goToRow(_:)),keyEquivalent:"")
        go.target=self;go.representedObject=row
        return menu
    }
    @objc private func goToRow(_ item:NSMenuItem) {
        guard canChooseRow,let row=item.representedObject as? String else{return}
        window?.makeFirstResponder(keys);onPick?(row)
    }
    override func resetCursorRects(){
        guard canChooseRow else{return}
        for frame in frames.values {
            let area=rowArea(frame).intersection(visibleRect)
            if !area.isEmpty {addCursorRect(area,cursor:.pointingHand)}
        }
    }
    override func isAccessibilityElement()->Bool{true}
    override func accessibilityRole()->NSAccessibility.Role?{.image}
    override func accessibilityLabel()->String?{"Chart"}
    override func accessibilityValue()->Any? {
        func rows(_ mark:RowMark)->[String] {chart.rows.map(\.name).filter{(marks[$0] ?? .unread)==mark}}
        func list(_ names:[String])->String {names.prefix(6).joined(separator:", ")+(names.count>6 ? " and \(names.count-6) more":"")}
        let state:[RowMark:String]=[.unread:"not read",.read:"read",.kept:"kept",.failed:"skipped or failed"]
        let kept=rows(.kept),failed=rows(.failed)
        var text="\(rows(.read).count+kept.count) of \(chart.rows.count) "+(chart.rows.count==1 ? "row":"rows")+" read"
        if !kept.isEmpty {text+=", kept: \(list(kept))"}
        if !failed.isEmpty {text+=". Skipped or failed: \(list(failed))"}
        if let row=current {text+=". Current row \(row): \(state[marks[row] ?? .unread]!)"+(badPatch[row].map{", patch \($0) marked"} ?? "")}
        return text
    }
}

struct ScanCoverage:Equatable {
    let read:Int,total:Int
    var fraction:Double {total>0 ? min(1,Double(read)/Double(total)):0}
    // A full patch count can still precede a failed save
    var percent:Int {total<=0 ? 0:read>=total ? 100:min(99,Int(Double(read)*100/Double(total)))}
    var percentageText:String {read>0 && percent==0 ? "<1%":"\(percent)%"}
    var title:String {read>=total ? "Reading not finished":"Partial reading · "+percentageText}
    var counts:String {"\(read.formatted()) of \(total.formatted()) "+(total==1 ? "patch":"patches")+" read"}
    var detail:String {
        counts+(read>=total ? ". Choose “Continue Reading” to finish saving.":". Choose “Continue Reading” to finish this chart.")
    }
}

final class ScanPageView:NSView {
    var onKey:((NSEvent)->Bool)?
    override var acceptsFirstResponder:Bool{true}
    override func keyDown(with event:NSEvent){
        if event.modifierFlags.intersection([.command,.control,.option]).isEmpty,onKey?(event)==true {return}
        super.keyDown(with:event)
    }
    override func mouseDown(with event:NSEvent){window?.makeFirstResponder(self)}
    // Stage refresh can detach the page and lose keyboard focus
    override func viewDidMoveToWindow(){DispatchQueue.main.async{[weak self] in if let self,let window=self.window,window.attachedSheet==nil {window.makeFirstResponder(self)}}}
}

final class ScanPage:NSObject {
    let view=ScanPageView(),chart:ScanChart,name:String
    let chartView:ScanChartView,scroll=NSScrollView()
    let letter=label("",96,.semibold),title=NSTextField(wrappingLabelWithString:""),hint=NSTextField(wrappingLabelWithString:""),key=label("",13)
    private(set) lazy var useAnyway=WorkButton("Keep Reading"){[weak self] in self?.session?.useAnyway()}
    private lazy var answerPrompt=WorkButton("Continue"){[weak self] in self?.session?.anyKey()}
    private lazy var answer=workStack([answerPrompt,useAnyway])
    private(set) lazy var saveScan=WorkButton("Save Partial…"){[weak self] in self?.askFinish()}
    private(set) lazy var skip=WorkButton("Skip Row"){[weak self] in self?.session?.skipRow()}
    private(set) lazy var calibrate=WorkButton("Calibrate…"){[weak self] in self?.askCalibrate()}
    private(set) lazy var stop=WorkButton("Stop Scan"){[weak self] in self?.askStop()}
    let stepper=NSSegmentedControl(images:[NSImage(systemSymbolName:"chevron.up",accessibilityDescription:"Previous row")!,NSImage(systemSymbolName:"chevron.down",accessibilityDescription:"Next row")!],trackingMode:.momentary,target:nil,action:nil)
    private(set) lazy var nextUnread=WorkButton("Next Unread"){[weak self] in self?.session?.move(.nextUnread)}
    let meter=NSProgressIndicator(),coverage=label("",12,.medium)
    private(set) var session:ScanSession?
    /// Requests a fresh calibration by restarting chartread after this attempt
    private(set) var recalibrating=false
    var onProgress:(()->Void)?
    private var pauseWhenReady=false
    var requiresManualCompletion:Bool {session?.progress.pause == .manual}
    func pauseForHandoff() {
        guard let session,session.isRunning else{return}
        pauseWhenReady=false
        switch session.progress.pause {
        case .save:session.finish()
        case .stop:stopped=true;session.stop(forEmptyHandoff:true)
        case .manual:hint.stringValue="Finish this measurement using the instrument console."
        case .wait:pauseWhenReady=true;hint.stringValue="The scan will pause when the instrument finishes."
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
    /// An intentional stop suppresses the unexpected-exit warning
    private(set) var stopped=false

    let simulated:SimulatedInstrument?
    private(set) lazy var notice=SimulationNotice(simulated?.notice)
    init(chart:ScanChart,pages:[URL?],name:String,simulated:SimulatedInstrument?=nil) {
        self.chart=chart;self.name=name;self.simulated=simulated;chartView=ScanChartView(chart)
        super.init()
        build()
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
    var commands:[(button:NSButton,title:String)] {[(skip,"Skip Row"),(calibrate,"Calibrate…"),(stop,"Stop Scan")]}
    var subtitle:String {
        guard let progress=session?.progress else{return name}
        let read=ScanCoverage(read:progress.patchesRead,total:progress.patchTotal)
        return [simulated==nil ? nil:"Simulated",name,read.counts+" ("+read.percentageText+")",session?.acquisition.mode].compactMap{$0}.joined(separator:" · ")
    }

    private func build() {
        letter.alignment = .center;letter.setAccessibilityLabel("Row")
        title.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title2).pointSize,weight:.semibold);title.maximumNumberOfLines=2
        title.setAccessibilityRole(NSAccessibility.Role(rawValue:"AXHeading"))
        hint.font = .preferredFont(forTextStyle:.body);hint.textColor = .secondaryLabelColor;hint.maximumNumberOfLines=3
        key.lineBreakMode = .byWordWrapping;key.maximumNumberOfLines=3
        key.font = .preferredFont(forTextStyle:.callout);key.textColor = .secondaryLabelColor
        for text in [title,hint,key] {
            text.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            text.setContentCompressionResistancePriority(.required,for:.vertical)
            text.setContentHuggingPriority(.required,for:.vertical)
        }
        useAnyway.setContentCompressionResistancePriority(.required,for:.horizontal)
        let words=workStack([title,hint,answer,key],vertical:true)
        answer.detachesHiddenViews=true
        answer.setContentHuggingPriority(.required,for:.vertical)
        words.spacing=4;words.detachesHiddenViews=true
        words.setHuggingPriority(.required,for:.vertical)
        words.setContentHuggingPriority(.required,for:.vertical)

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
        skip.toolTip="Move to the next unread row. Skipping keeps any readings already accepted for this row."
        skip.setAccessibilityHelp(skip.toolTip)
        let overview=workStack([coverage,zoom]),moves=workStack([stepper,nextUnread]),actions=workStack([skip,saveScan])
        let tools=workStack([overview,moves,actions],vertical:true)
        coverage.font = .monospacedDigitSystemFont(ofSize:NSFont.preferredFont(forTextStyle:.callout).pointSize,weight:.medium)
        coverage.setAccessibilityLabel("Patches read and measurement condition")
        coverage.lineBreakMode = .byTruncatingTail;coverage.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        overview.widthAnchor.constraint(equalTo:moves.widthAnchor).isActive=true
        saveScan.widthAnchor.constraint(greaterThanOrEqualToConstant:ceil(saveScan.fittingSize.width)).isActive=true
        let moveWidth=stepper.fittingSize.width + moves.spacing + nextUnread.fittingSize.width
        moves.widthAnchor.constraint(greaterThanOrEqualToConstant:ceil(moveWidth)).isActive=true
        for control in [stepper as NSView,nextUnread,skip,saveScan] {control.setContentCompressionResistancePriority(.required,for:.horizontal)}
        tools.alignment = .trailing;tools.spacing=10
        let band=workStack([letter,words,tools]);band.spacing=18;band.edgeInsets = .init(top:10,left:20,bottom:10,right:20)
        band.distribution = .fill;band.setAccessibilityLabel("Scan status")
        words.setHuggingPriority(.init(1),for:.horizontal)
        for group in [moves,tools] {group.setHuggingPriority(.required,for:.horizontal)}
        meter.isIndeterminate=false;meter.minValue=0;meter.maxValue=1;meter.style = .bar;meter.controlSize = .small
        meter.setAccessibilityLabel("Chart read")
        chartView.onPick={[weak self] in self?.session?.go(to:$0)};chartView.keys=view

        func rule()->NSBox{let line=NSBox();line.boxType = .separator;return line}
        let rules=[rule(),rule()]
        let bar=instrumentConsole.bar
        let parts:[NSView]=[notice,band,meter,scroll,rules[0],instrumentConsole.host,rules[1],bar]
        for part in parts {part.translatesAutoresizingMaskIntoConstraints=false;view.addSubview(part)}
        var pins=[NSLayoutConstraint]()
        for (above,below) in zip(parts,parts.dropFirst()) {pins.append(below.topAnchor.constraint(equalTo:above.bottomAnchor))}
        for part in parts {pins += [part.leadingAnchor.constraint(equalTo:view.leadingAnchor),part.trailingAnchor.constraint(equalTo:view.trailingAnchor)]}
        let bandHeight=band.heightAnchor.constraint(equalToConstant:132)
        // Keep the chart still as advice changes while allowing long messages to expand
        bandHeight.priority = .defaultHigh
        pins += [notice.topAnchor.constraint(equalTo:view.topAnchor),bar.bottomAnchor.constraint(equalTo:view.bottomAnchor),bandHeight,
            band.heightAnchor.constraint(greaterThanOrEqualToConstant:132),band.heightAnchor.constraint(greaterThanOrEqualTo:words.heightAnchor,constant:20),
            letter.widthAnchor.constraint(greaterThanOrEqualToConstant:86),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant:140)]
        NSLayoutConstraint.activate(pins)
        scroll.setContentHuggingPriority(.init(1),for:.vertical);scroll.setContentCompressionResistancePriority(.init(1),for:.vertical)
        view.onKey={[weak self] in self?.answerKey($0) ?? false}
        instrumentConsole.send={[weak self] text in
            guard let session=self?.session else{return}
            let singleKey=session.progress.answersKey || session.progress.atStripMenu || session.progress.atPatchMenu
            session.send(singleKey && text.count==1 ? text:text+"\r")
        }
    }

    func attach(_ session:ScanSession) {
        self.session=session
        session.onOutput={[weak self] in self?.instrumentConsole.append($0)}
        session.onChange={[weak self] in self?.update()}
        update()
    }
    private func answerKey(_ event:NSEvent)->Bool {
        guard let session,!event.isARepeat else{return false}
        return session.shortcut(event.keyCode)
    }
    @objc private func step(_ sender:NSSegmentedControl){session?.move(sender.selectedSegment==0 ? .previous:.next)}

    func update() {
        guard let session else{return}
        let progress=session.progress,shown=progress.display
        letter.stringValue=shown.letter;letter.textColor=shown.tone == .accent ? Self.letterColor:shown.tone.color
        letter.font = .systemFont(ofSize:shown.letter.count>2 ? 64:96,weight:.semibold)
        title.stringValue=shown.title;hint.stringValue=shown.hint;hint.isHidden=shown.hint.isEmpty
        key.stringValue=shown.key;useAnyway.isHidden = !shown.useAnyway
        useAnyway.isEnabled=shown.useAnyway
        if shown.useAnyway {
            let row=progress.current
            useAnyway.title=row.map{"Keep as Row "+$0} ?? "Keep Reading"
            useAnyway.toolTip=row.map{"These values will be assigned to row "+$0+"."} ?? "Keep the values for the requested patch."
            useAnyway.setAccessibilityHelp(useAnyway.toolTip)
        }
        key.isHidden=shown.key.isEmpty
        answerPrompt.isHidden = !progress.answersKey && !progress.atPatchMenu;answerPrompt.title=progress.atPatchMenu ? "Read Patch":progress.waiting == .key ? "Retry":"Continue"
        answerPrompt.bezelColor=progress.answersKey ? .controlAccentColor:nil
        answer.isHidden=answerPrompt.isHidden && useAnyway.isHidden
        saveScan.title=progress.saveTitle
        saveScan.isEnabled=progress.canSave
        saveScan.bezelColor=progress.canSave && progress.waiting != .key ? .controlAccentColor:nil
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
        chartView.needsDisplay=true;chartView.canChooseRow=progress.canMove(.next)
        coverage.stringValue="\(progress.patchesRead) of \(progress.patchTotal) · \(session.acquisition.mode)"
        coverage.toolTip=subtitle
        skip.isEnabled=progress.takesCommands
        calibrate.isEnabled=progress.canFinish
        stepper.isEnabled=progress.canMove(.next);nextUnread.isEnabled=progress.canMove(.nextUnread)
        meter.doubleValue=progress.fraction;meter.setAccessibilityValue(ScanCoverage(read:progress.patchesRead,total:progress.patchTotal).counts)
        stop.isEnabled=session.isRunning
        view.window?.toolbar?.validateVisibleItems()
        if progress.focus != shownRow {
            // ScanSession publishes the destination synchronously, before chartread reaches it.
            shownRow=progress.focus
            if !chartView.isPickingRow {centre(animated:true)}
        }
        if case .unknown=progress.waiting,!instrumentConsole.isOpen,consoleWindow==nil {instrumentConsole.show(true)}
        if case .unread=progress.waiting,!asking {askUnread()}
        onProgress?()
        if pauseWhenReady,session.progress.pause != .wait {pauseForHandoff()}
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
    func centre(animated:Bool) {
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
    func presentScanAlert(_ alert:NSAlert,in window:NSWindow,answer:@escaping(NSApplication.ModalResponse)->Void) {
        sheet=alert.window
        alert.beginSheetModal(for:window){[weak self,weak panel=alert.window] response in
            guard let self,let panel,sheet===panel else{return}
            sheet=nil
            if response != .abort {
                answer(response)
                // The reader can ask about unread patches while another sheet is open
                if !stopped,!asking,case .unread=session?.progress.waiting {askUnread()}
            }
        }
    }
    /// A destructive action makes Continue Scanning the Return key default
    private func ask(_ message:String,_ detail:String,_ action:String,_ other:String,losing:Bool=false,then:@escaping()->Void) {
        guard let window=view.window,window.attachedSheet==nil else{return}
        let alert=NSAlert();alert.messageText=message;alert.informativeText=detail
        if losing {
            alert.addButton(withTitle:other).keyEquivalent="\r"
            let stop=alert.addButton(withTitle:action);stop.hasDestructiveAction=true;stop.keyEquivalent=""
        }
        else {alert.addButton(withTitle:action);alert.addButton(withTitle:other)}
        presentScanAlert(alert,in:window){if $0 == (losing ? .alertSecondButtonReturn:.alertFirstButtonReturn) {then()}}
    }
    func askStop() {
        guard let session,session.isRunning else{return}
        guard session.task.isRunning || session.checkingDevice else{title.stringValue="Finishing the chart scan…";hint.stringValue="Reading the final instrument output.";stop.isEnabled=false;return}
        ask("Stop this scan?","Stopping discards new readings from this scan. To save them, continue scanning and click “"+saveScan.title+"”.","Stop Scan","Continue Scanning",losing:true){[weak self] in self?.stopped=true;session.stop()}
    }
    private var partialAdvice:String {
        let resume="Save the patches you’ve read. In Measure & review, choose “Continue Reading” to resume with the same print and reader."
        if simulated != nil {return resume}
        return resume+"\n\nTo leave damaged rows unread, click “Finish Measuring” after saving, then “Build Profile…”. For multiple cuts, use “Build from All Cuts…” in Build profile."
    }
    private func askFinish() {
        guard let session else{return}
        let progress=session.progress
        if !progress.holdsReadings {
            ask("Nothing has been read yet","There’s nothing to save. Stop the scan or continue measuring.","Stop Scan","Continue Scanning",losing:true){[weak self] in self?.stopped=true;session.stop()}
        }else if progress.unfinished {
            ask(progress.unreadTitle,partialAdvice,"Save Partial Reading","Continue Scanning"){session.finish()}
        }else{session.finish()}
    }
    private func askCalibrate() {
        guard let session else{return}
        ask("Calibrate the instrument again?","Lightpress will save your readings and reopen the scan for calibration before the next row.","Calibrate","Cancel"){[weak self] in
            // The reader can reach its own calibration prompt while this sheet is open
            guard !session.progress.holdsReadings || session.progress.canFinish else{return}
            self?.recalibrating=true
            if session.progress.holdsReadings {session.finish()} else {session.stop()}
        }
    }
    // Only unsolicited finish requests still need confirmation
    private func askUnread() {
        guard let session,let window=view.window,window.attachedSheet==nil else{return}
        asking=true
        let alert=NSAlert();alert.messageText=session.progress.unreadTitle
        alert.informativeText=(session.progress.firstUnread.map{"The first unread patch is "+$0+". "} ?? "")+partialAdvice
        alert.addButton(withTitle:"Save Partial Reading");alert.addButton(withTitle:"Continue Scanning")
        presentScanAlert(alert,in:window){[weak self] in self?.asking=false;session.answerUnread($0 == .alertFirstButtonReturn)}
    }

    func close() {
        NotificationCenter.default.removeObserver(self)
        // A pending sheet would block saving the finished attempt
        if let sheet,let window=sheet.sheetParent,window.attachedSheet===sheet {window.endSheet(sheet,returnCode:.abort)}
        instrumentConsole.close()
    }
}
