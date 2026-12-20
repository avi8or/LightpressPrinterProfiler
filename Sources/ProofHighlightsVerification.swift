import AppKit
import ColorSync

/// Unless allInside is set, the first PCS axis flags white and leaves black unflagged
func gamutFixture(sRGB:CGColorSpace,allInside:Bool)throws->WorkICC {
    guard let data=sRGB.copyICCData(),let original=ColorSyncProfileCreate(data,nil)?.takeRetainedValue(),
          let target=ColorSyncProfileCreateMutableCopy(original)?.takeRetainedValue() else {throw WorkError("Cannot create the gamut-check fixture.")}
    func set(_ name:String,channels:Int,grid:Int,values:(Int)->[UInt8]) {
        var lut=Data("mft1".utf8)
        lut.append(contentsOf:[0,0,0,0,3,UInt8(channels),UInt8(grid),0])
        for i in 0..<9 {lut.append(contentsOf:i%4==0 ? [0,1,0,0]:[0,0,0,0])}
        let identity=(0...255).map(UInt8.init)
        for _ in 0..<3 {lut.append(contentsOf:identity)}
        for i in 0..<grid*grid*grid {lut.append(contentsOf:values(i))}
        for _ in 0..<channels {lut.append(contentsOf:identity)}
        ColorSyncProfileSetTag(target,name as CFString,lut as CFData)
    }
    set("gamt",channels:1,grid:3){i in [allInside || i/9==0 ? 0:255]}
    // Distinct reverse tables make a reachable black show round-trip error and a larger perceptual shift
    for index in 0...2 {
        set("A2B"+String(index),channels:3,grid:2){i in [i>=4 ? 255:0,128,128]}
        set("B2A"+String(index),channels:3,grid:2){i in Array(repeating:index==0 ? 128:(i>=4 ? 255:75),count:3)}
    }
    guard let bytes=ColorSyncProfileCopyData(target,nil)?.takeRetainedValue() else{throw WorkError("Cannot serialize the gamut-check fixture.")}
    var output=bytes as Data
    output.replaceSubrange(12..<16,with:"prtr".utf8);output.replaceSubrange(20..<24,with:"Lab ".utf8)
    output.replaceSubrange(84..<100,with:Data(repeating:0,count:16))
    return try WorkICC(data:output,fallbackName:"Gamut check fixture")
}

/// Run before NSApplication.shared to keep verification from activating Lightpress
func verifyBackground(in root:URL)throws {
    let folder=root.appendingPathComponent("Background "+UUID().uuidString)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    try verifyRGBGenerator(in:folder)
    try verifyLayoutPatchIdentity(in:folder)
    try EarlierReadingImport.verify()
    try verifyGamutThumbnails()
    let printer:URL
    if let path=ProcessInfo.processInfo.environment["LIGHTPRESS_VERIFY_ICC"],!path.isEmpty {
        printer=URL(fileURLWithPath:path)
    }else{
        // Use a fitted printer profile to exercise absolute rendering and black point compensation
        _=try runLayoutTool(argyllTool("colprof"),in:folder,arguments:["-ql","RGB model"])
        printer=folder.appendingPathComponent("RGB model.icc")
    }
    try verifyProofCore(printer:printer,in:folder)
    try measureCachedBandUpdates()
    print("Verified target generation, sheet and roll layout, reading imports, gamut thumbnails and proof core without opening windows.")
}

func verifyProofHighlights(in folder:URL)throws {
    func check(_ condition:Bool,_ detail:String)throws {
        if !condition {throw WorkError("Proof highlights: "+detail)}
    }
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    let space=CGColorSpace(name:CGColorSpace.sRGB)!
    let width=257,height=513
    let bytesBefore=Data(repeating:127,count:width*height*4)
    guard let source=CGDataProvider(data:bytesBefore as CFData),
          let sample=CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:width*4,
              space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:.init(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),
              provider:source,decode:nil,shouldInterpolate:false,intent:.defaultIntent) else{throw WorkError("Missing overlay fixture.")}
    let red=NSColor(srgbRed:1,green:0,blue:0,alpha:1)
    let painted=try ProofPixels.tintImage(over:sample,colors:[red]){$0.isMultiple(of:3) ? nil:(0,1)}
    var expected=bytesBefore
    for pixel in 0..<(width*height) where !pixel.isMultiple(of:3) {
        expected[pixel*4]=255;expected[pixel*4+1]=0;expected[pixel*4+2]=0
    }
    try check((painted.dataProvider?.data as Data?)==expected && (sample.dataProvider?.data as Data?)==bytesBefore,
              "each tile covers exactly its own RGB pixels and preserves the unused byte and clean proof")
    let flags:[UInt8]=[1,0,0,0,1,1,0,0,1,0,1,1,0, 0,1,1,0,0,0,1,0,0,1,0,0,1]
    let bytes=flags.flatMap{(v:UInt8)->[UInt8] in let c:UInt8=v==0 ? 0:255;return [c,c,c,255]}
    let url=folder.appendingPathComponent("Gamut check samples.tif")
    guard let fixture=CGImage(width:13,height:2,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:52,space:space,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),provider:CGDataProvider(data:Data(bytes) as CFData)!,decode:nil,shouldInterpolate:false,intent:.defaultIntent),
          let writer=CGImageDestinationCreateWithURL(url as CFURL,"public.tiff" as CFString,1,nil) else{throw WorkError("Cannot create the highlight samples.")}
    CGImageDestinationAddImage(writer,fixture,nil)
    try check(CGImageDestinationFinalize(writer),"write the tagged fixture")
    let pixels=try ProofPixels(url),paper=try gamutFixture(sRGB:space,allInside:false)
    try check(pixels.gamutFlags(for:paper)==flags,"ICC gamut flag polarity, rows, and pixel order")
    try check(pixels.gamutFlags(for:try gamutFixture(sRGB:space,allInside:true))==flags.map{_ in 0},"success with zero flags")
    let plain=try WorkICC(data:space.copyICCData()! as Data,fallbackName:"sRGB")
    try check(pixels.gamutFlags(for:plain)==nil,"a missing gamut check is unavailable")
    let base=try pixels.originalImage(in:.sRGB),original=try pixels.lab(),printed=try pixels.lab(printedBy:plain)
    let shifts=ProofPixels.predictedShifts(original:original,printed:printed)
    try check(shifts.count==flags.count && shifts.allSatisfy{$0<0.05},"original and paper-relative prediction coincide on the identity profile")
    let relative=try pixels.lab(printedBy:paper),perceptual=try pixels.lab(printedBy:paper,perceptual:true)
    let relativeShifts=ProofPixels.predictedShifts(original:original,printed:relative)
    let perceptualShifts=ProofPixels.predictedShifts(original:original,printed:perceptual)
    try check(relativeShifts[0]<1 && perceptualShifts[0]>10 && perceptualShifts[1]>10 && pixels.gamutFlags(for:paper)==flags,"a flagged near-match and an in-gamut perceptual shift stay distinct")
    try check(ProofPixels.difference(original,relative)[1]>3 && (try paper.predict([0,0,0]))[0].distance(Lab(l:0,a:0,b:0))<3,"a reachable color with a large relative-table round trip")
    func encoded(_ l:Double,_ a:Double,_ b:Double)->[Float]{[Float(l/100),Float((a+127.5)/255),Float((b+127.5)/255)]}
    let known=ProofPixels.predictedShifts(original:encoded(50,2.6772,-79.7751),printed:encoded(50,0,-82.7485))
    try check(abs(known[0]-2.0425)<0.0002,"CIEDE2000 reference value")
    let orderedDifferences=(1...20).map(Float.init)
    try check(ProfileBrowser.ProofFigures.percentile95(orderedDifferences)==19,"a 20-pixel crop reports its 19th difference at P95")
    let bands=ProofBands.defaults
    try check([Float(0),0.9999,1,2.4999,2.5,4.9999,5,9.9999,10].map(bands.band(for:))==[nil,nil,0,0,1,1,2,2,3],"unrounded band boundaries")
    try check(ProofBands(starts:[0,2,2,10],colors:bands.colors)==nil && ProofBands(starts:[-1,1,5,10],colors:bands.colors)==nil && ProofBands(starts:[0,1,5,.infinity],colors:bands.colors)==nil,"reject invalid and overlapping bands")
    let preferences=UserDefaults(suiteName:folder.appendingPathComponent("Band preferences").path)!
    let edited=ProofBands(starts:[0,2,5.5,12],colors:Array(bands.colors.reversed()))!
    edited.save(to:preferences)
    let stored=ProofBands.load(from:preferences)
    try check(stored.starts==edited.starts && zip(stored.colors,edited.colors).allSatisfy{lhs,rhs in
        abs(lhs.redComponent-rhs.redComponent)<0.00001 && abs(lhs.greenComponent-rhs.greenComponent)<0.00001 && abs(lhs.blueComponent-rhs.blueComponent)<0.00001
    },"save and restore all starts and tints")

    var simulated=Array(repeating:Float(0.2),count:flags.count)
    simulated[1]=7;simulated[4]=12
    let analysis=ProofHighlightAnalysis(shifts:simulated,outside:flags)
    try check(analysis.outsideShare==Double(flags.reduce(0,+))/Double(flags.count) && analysis.shares(bands:bands,mode:.outsideGamut)==[0,0,0,1/Double(flags.count)] && analysis.shares(bands:bands,mode:.allShifts)==[0,0,1/Double(flags.count),1/Double(flags.count)],"inside shifted and outside nearly unchanged use the full crop denominator")
    func rgb(_ image:CGImage,_ pixel:Int)->[UInt8] {Array((image.dataProvider!.data! as Data)[pixel*4..<pixel*4+3])}
    try check(rgb(base,0)==[255,255,255] && rgb(base,1)==[0,0,0],"tagged-original display conversion preserves the clean test image")
    let pending=ProofSampleFrames()
    let clean=[ProofDetailFrame(title:"Original",image:base),ProofDetailFrame(title:"B",image:base)]
    pending.update({clean},sides:[1],status:{$0==1 ? "Pending":nil})
    try check(pending.messages["B"]=="Pending" && pending.frames[1].analysis==nil,"sample review reports pending shifts on B")
    pending.update({[clean[0],ProofDetailFrame(title:"B",image:base,analysis:analysis)]},sides:[1],status:{_ in nil})
    try check(pending.messages.isEmpty && pending.frames[1].analysis?.shifts==simulated,"the same review receives completed shifts")
    pending.update({throw WorkError("Invalid image")},sides:[1],status:{_ in nil})
    try check(pending.frames.isEmpty && pending.failure=="Invalid image","sample review clears failed previews")
    let masked=try analysis.composite(over:base,bands:bands,mode:.outsideGamut,from:2,only:nil,flat:nil)
    let every=try analysis.composite(over:base,bands:bands,mode:.allShifts,from:0,only:nil,flat:nil)
    let allFlags=try analysis.composite(over:base,bands:bands,mode:.allFlags,from:2,only:nil,flat:.cyan)
    let isolated=try analysis.composite(over:base,bands:bands,mode:.allShifts,from:3,only:2,flat:nil)
    let transparent=ProofBands(starts:bands.starts,colors:bands.colors.map{$0.withAlphaComponent(0)})!
    let clear=try analysis.composite(over:base,bands:transparent,mode:.allShifts,from:0,only:nil,flat:nil)
    try check(flags.indices.allSatisfy{rgb(clear,$0)==rgb(base,$0)} &&
              analysis.shares(bands:transparent,mode:.allShifts)==analysis.shares(bands:bands,mode:.allShifts),
              "zero opacity removes the paint without changing selected coverage")
    try check(rgb(masked,0)==rgb(base,0) && rgb(masked,1)==rgb(base,1) && rgb(masked,4)==rgb(every,4) && rgb(masked,4) != rgb(base,4),"gamut membership filters shifts while tint remains stable")
    try check(rgb(allFlags,0) != rgb(base,0) && rgb(allFlags,1)==rgb(base,1) && rgb(every,1) != rgb(base,1) && rgb(isolated,1)==rgb(every,1) && rgb(isolated,4)==rgb(base,4),"flat all-flags, inside shifts and isolated bands")

    let opaque=ProofBands(starts:bands.starts,colors:bands.colors.map{$0.withAlphaComponent(1)})!
    for style in ProofBandTreatment.allCases {
        let off=try analysis.composite(over:base,bands:transparent,mode:.allShifts,from:0,only:nil,flat:nil,treatment:style)
        let on=try analysis.composite(over:base,bands:opaque,mode:.allShifts,from:0,only:nil,flat:nil,treatment:style)
        let affected=style == .predicted ? 0:1
        try check(flags.indices.allSatisfy{rgb(off,$0)==rgb(base,$0)} && rgb(on,affected) != rgb(base,affected) &&
                  analysis.shares(bands:opaque,mode:.allShifts)==analysis.shares(bands:transparent,mode:.allShifts),"opacity controls "+style.title+" without changing coverage")
    }
    let empty=ProofShiftDistribution([])
    try check(empty.median==nil && empty.percentile95==nil && empty.count(atOrAbove:0)==0,"empty distributions have no quantiles")
    let near:[Float]=[99,5,4.9999,5.0001,0,15]
    let exact=ProofShiftDistribution(near)
    try check(exact.overflow==2 && exact.bins.reduce(0,+)==near.count && exact.count(atOrAbove:5)==4 &&
              exact.count(atOrAbove:5.00001)==3 && exact.count(atOrAbove:100)==0,"bins retain overflow and do not round cutoffs")
    try check(exact.median==(Double(near[1])+Double(near[3]))/2 && exact.percentile95==99 &&
              ProofShiftDistribution(orderedDifferences).percentile95==19,"median and nearest-rank 95th percentile")

    let isolatedDefaults=UserDefaults(suiteName:folder.appendingPathComponent("Overlay migration").path)!
    let controls=ProofOverlayControls(defaults:isolatedDefaults),undo=UndoManager()
    controls.undoManager=undo
    let settings=controls.bands
    var commits=0
    settings.committed={_ in commits+=1}
    try check(controls.inclusive && controls.cutoffsLinked && controls.shiftCutoff(for:0)==5,
              "new sessions show colored bands with the shared inclusive cutoff")
    let atLimit=ProofShiftDistribution([0,5,6])
    for limit in [0.0,5] {
        var numeric=ProofOverlaySettings()
        numeric.customBands=false;numeric.thresholds[.shift]=limit
        controls.settings=numeric
        for source:ProofOverlaySide? in [.a,.b,nil] {
            controls.shareShift(source)
            try check(controls.inclusive && controls.qualifyingCount(atLimit,side:0)==(limit==0 ? 3:2),"changing mask source preserves the inclusive boundary")
        }
    }
    try check((try? settings.composite(ProofHighlightAnalysis(shifts:[1],outside:nil),over:base))==nil,"a mismatched analysis map reports a paint failure")
    commits=0
    var numeric=ProofOverlaySettings()
    numeric.customBands=false;numeric.thresholds[.shift]=7;numeric.unlinkedB=12
    numeric.thresholds[.difference]=2.71828;numeric.thresholds[.roundTrip]=0
    controls.settings=numeric
    let inclusive=try settings.composite(analysis,over:base)
    let strict=try ProofPixels.warningImage(over:base,distance:simulated,threshold:7,graded:true,color:.systemPink)
    try check(rgb(inclusive,1) != rgb(base,1) && rgb(strict,1)==rgb(base,1),"at the cutoff inclusive and legacy masks differ")
    var other=simulated
    other[1]=1
    let bMap=ProofHighlightAnalysis(shifts:other,outside:nil)
    let independent=try settings.composite(bMap,over:base,side:1)
    try check(rgb(independent,1)==rgb(base,1) && bMap.outsideShare==nil,"separate cutoffs classify B independently")
    try check(!settings.linked && controls.shiftCutoff(for:0)==7 && controls.shiftCutoff(for:1)==12,"unlinked numeric cutoffs migrate exactly")
    let roundTrip=try JSONDecoder().decode(ProofOverlaySettings.self,from:JSONEncoder().encode(controls.settings))
    undo.beginUndoGrouping()
    settings.setLink(true,undo:undo)
    undo.endUndoGrouping()
    try check(settings.linked && controls.shiftCutoff(for:1)==7,"relink copies A into B")
    undo.undo()
    try check(!settings.linked && controls.shiftCutoff(for:1)==12 && commits==2,"Undo restores independent B")
    var legacy=numeric
    legacy.eachProof=nil;legacy.unlinkedB=nil;legacy.side = .b
    controls.settings=try JSONDecoder().decode(ProofOverlaySettings.self,from:JSONEncoder().encode(legacy))
    try check(!controls.inclusive && controls.threshold==7 && settings.shift.sharedSource == .b,"a restored version 1 overlay retains its source and strict comparator")
    let legacyImage=try settings.composite(analysis,over:base,side:1)
    try check(controls.qualifyingCount(analysis.distribution,side:1)==1 && rgb(legacyImage,1)==rgb(base,1) && rgb(legacyImage,4) != rgb(base,4),"strict statistics and rendering exclude pixels exactly at the cutoff")
    controls.shareShift(nil)
    try check(controls.inclusive && settings.shift.sharedSource==nil,"an explicit source change updates a legacy overlay")
    controls.settings=roundTrip
    try check(!settings.linked && controls.shiftCutoff(for:1)==12,"independent cutoffs survive a workspace round trip")
    controls.choose(.difference)
    try check(controls.threshold==2.71828 && !settings.configuration.inclusive,"A–B retains an exact strict cutoff")
    controls.choose(.roundTrip,source:.b)
    try check(controls.threshold==0 && !settings.configuration.inclusive && controls.side == .b,"round-trip zero cutoff and selected source")
    controls.choose(.shift)
    let separate=ProofBands(starts:[1,2.5,5,10],colors:bands.colors.reversed().map{$0.withAlphaComponent(0.42)})!
    settings.setBands(bands,side:0,undo:nil,first:1);settings.setBands(separate,side:1,undo:nil,first:2)
    var display=settings.configuration;display.includeTail=false;settings.setDisplay(display,undo:nil)
    let saved=try JSONEncoder().encode(controls.settings)
    edited.save(to:isolatedDefaults)
    let reopened=ProofOverlayControls(defaults:isolatedDefaults)
    reopened.settings=try JSONDecoder().decode(ProofOverlaySettings.self,from:saved)
    try check(reopened.shiftCutoff(for:0)==2.5 && reopened.shiftCutoff(for:1)==5 && !reopened.bands.linked &&
              !reopened.bands.includeTail && abs(reopened.bands.palette(for:1).colors[0].alphaComponent-0.42)<0.001 &&
              reopened.bands.shown(analysis,side:1)==settings.shown(analysis,side:1) && ProofBands.load(from:isolatedDefaults)==edited,
              "saved boundaries, colors, opacity, cutoff, upper visibility and counts reopen without replacing new-work defaults")
    reopened.choose(.difference)
    try check(reopened.threshold==2.71828,"other analyses retain their own saved configuration")

    do {
        let pendingControls=ProofOverlayControls(defaults:preferences),pendingUndo=UndoManager()
        pendingControls.undoManager=pendingUndo
        let inspector=pendingControls.bands
        var changes=0
        let panel=inspector.panel(sides:[.init(name:"A",analysis:nil,status:"Pending")],controls:pendingControls){changes+=1}
        defer{withExtendedLifetime(panel){}}
        guard let button=descendants(panel,ProofShiftRuler.self).first else {
            throw WorkError("Missing first band in the highlight inspector.")
        }
        let next=ProofBands(starts:[1,2,3],colors:[.cyan,.magenta,.orange])!
        let queue=OperationQueue(),key=ProofPreviewCache.Choice(profile:paper.digest,perceptual:true,compensation:false)
        queue.maxConcurrentOperationCount=1;queue.isSuspended=true
        let cache=ProofPreviewCache(queue:queue),prior=inspector.palette(for:0)
        var ready=false
        cache.keep([key])
        cache.measure(pixels,through:paper,choice:key) {
            guard case let .success(map)?=cache.result(for:key) else{return}
            pending.update({[clean[0],.init(title:"B",image:base,analysis:map)]},sides:[1],status:{_ in nil})
            ready=inspector.refresh(panel,with:[.init(name:"A",analysis:map,status:nil)])
        }
        button.onDrag?(next)
        queue.isSuspended=false
        let deadline=Date().addingTimeInterval(5)
        while !ready && Date()<deadline {RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
        try check(ready && pending.frames.last?.analysis != nil && descendants(panel,ProofShiftRuler.self).first===button && inspector.palette(for:0)==next,"completed analysis must retain the ruler, sample review and draft")
        pendingUndo.beginUndoGrouping();button.onApply?(next,1);pendingUndo.endUndoGrouping()
        try check(inspector.palette(for:0)==next && inspector.first(at:0)==1,"the edited palette must still apply after analysis")
        pendingUndo.undo()
        try check(inspector.palette(for:0)==prior,"undo after delayed analysis must restore the previous palette")
        button.onIsolate?(0)
        inspector.prepareForDisplay(sides:[1,0])
        try check(inspector.editingSide==0 && inspector.clearIsolation(),"reordering both previews keeps the selected band")
        button.onIsolate?(0)
        let beforeSwitch=changes
        inspector.prepareForDisplay(sides:[1])
        try check(inspector.editingSide==1 && !inspector.clearIsolation() && changes==beforeSwitch,"switching to B clears isolation before painting without a callback")
        inspector.prepareForDisplay(sides:[0])
        button.onIsolate?(0)
        let beforeReset=changes
        inspector.resetIsolation()
        try check(!inspector.clearIsolation() && changes==beforeReset,"changing source on the same side silently clears isolation")
    }
    let editor=ProofHighlightInspector(defaults:preferences)
    let variable=ProofBands(starts:[2,8,11],colors:[.blue,.green,.red])!
    editor.setLink(false,undo:nil)
    editor.setBands(variable,side:1,undo:nil)
    try check(editor.palette(for:0).starts==edited.starts && editor.palette(for:1).starts==variable.starts,"band editors can diverge")
    undo.beginUndoGrouping()
    editor.setLink(true,undo:undo)
    undo.endUndoGrouping()
    try check(editor.palette(for:1).starts==edited.starts && editor.palette(for:1).colors[0]==variable.colors[0],"relink shares starts without changing existing tints")
    undo.undo()
    try check(editor.palette(for:1)==variable && !editor.linked,"Undo restores B's original bands and colors")
    for indices in [[0,2,3],[0,1,2,3]] {
        let a=indices.count==3 ? bands:ProofBands(starts:[1,10],colors:[.red,.green])!
        let b=ProofBands(starts:indices.map{bands.starts[$0]},colors:indices.map{bands.colors[3-$0]})!
        editor.setBands(a,side:0,undo:nil);editor.setBands(b,side:1,undo:nil)
        undo.beginUndoGrouping();editor.setLink(true,undo:undo);undo.endUndoGrouping()
        let linked=editor.palette(for:1)
        try check(linked.starts==a.starts && a.starts.indices.allSatisfy{i in
            guard let j=b.starts.firstIndex(of:a.starts[i]) else{return true}
            return linked.colors[i]==b.colors[j]
        },"relink retained B tints on every shared boundary")
        undo.undo()
        try check(!editor.linked && editor.palette(for:1)==b,"undo restored B after a change in band count")
    }
    do {
        let paired=ProofHighlightInspector(defaults:isolatedDefaults)
        paired.setLink(true,undo:nil)
        paired.setBands(bands,side:0,undo:nil,first:2)
        paired.setBands(separate,side:1,undo:nil,first:2)
        let panel=paired.panel(sides:[.init(name:"A",analysis:analysis,status:nil),.init(name:"B",analysis:analysis,status:nil,side:1)]){}
        defer{withExtendedLifetime(panel){}}
        let tracks=descendants(panel,ProofShiftRuler.self)
        try check(tracks.count==2,"one shift control per proof")
        tracks[1].onIsolate?(2)
        try check(paired.isolation(at:0)==nil && paired.isolation(at:1)==2,"linked dividers leave isolation local to B")
        tracks[0].onIsolate?(1)
        try check(paired.isolation(at:0)==1 && paired.isolation(at:1)==2 && paired.clearIsolation(),"the two tracks can isolate different ranges")
        tracks[1].onEdit?(separate.inserting(3.75))
        try check(paired.palette(for:0).starts==[1,2.5,3.75,5,10] && paired.palette(for:0).colors[3]==bands.colors[2] &&
                  paired.cutoff(for:0)==5 && paired.cutoff(for:1)==5,"inserting a B divider keeps A’s original colors and the cutoffs")
        tracks[1].onEdit?(separate)
        try check(paired.palette(for:0)==bands && paired.palette(for:1)==separate,"removing the added divider restores both palettes")
    }
    let ruler=ProofShiftRuler(side:1)
    ruler.setFrameSize(NSSize(width:450,height:60))
    ruler.bands=ProofBands(starts:[0,0.1,0.2,5],colors:bands.colors)!
    func hit(_ x:CGFloat)->NSPoint {NSPoint(x:x,y:42)}
    try check(ruler.divider(at:hit(1))==0 && ruler.divider(at:hit(2))==1 &&
              ruler.movableDivider(at:hit(1))==nil && ruler.movableDivider(at:hit(3))==nil &&
              ruler.movableDivider(at:hit(5))==2 && ruler.movableDivider(at:hit(13))==2 &&
              ruler.movableDivider(at:hit(14))==nil && ruler.movableDivider(at:NSPoint(x:6,y:2))==nil,
              "crowded and locked dividers use the same hit regions for selection, hover and dragging")
    ruler.onEdit={[weak ruler] in ruler?.bands=$0}
    try check(!ruler.accessibilityPerformIncrement() && !ruler.accessibilityPerformDecrement(),"a locked divider cannot move through accessibility")
    ruler.bands=bands
    try check(ruler.accessibilityPerformIncrement() && ruler.bands.starts[0]==1.1 &&
              ruler.accessibilityPerformDecrement() && ruler.bands==bands,"accessibility adjusts the same 0.1 steps")
    let slider=ValueSlider(value:.constant(0),bounds:0...100,step:1)
    try check(slider.snapped(39.6)==40 && slider.snapped(-1)==0 && slider.snapped(101)==100,"overlay opacity uses whole percentages")
    let noTail=try analysis.composite(over:base,bands:variable,mode:.allShifts,from:0,only:nil,flat:nil,includeTail:false)
    try check(rgb(noTail,1) != rgb(base,1) && rgb(noTail,4)==rgb(base,4),"hide only the upper tail")
    let contour=try analysis.composite(over:base,bands:variable,mode:.allShifts,from:0,only:nil,flat:.cyan,includeTail:false,treatment:.outline)
    let predicted=try analysis.composite(over:base,bands:variable,mode:.allShifts,from:0,only:nil,flat:nil,includeTail:false,treatment:.predicted)
    try check(rgb(contour,1) != rgb(base,1) && rgb(contour,4)==rgb(base,4) &&
              rgb(predicted,1)==rgb(base,1) && rgb(predicted,4) != rgb(base,4),"outline and print-color treatment target the same pixels")
}

private func measureCachedBandUpdates()throws {
    let width=1600,height=1268
    let samples=(0..<width*height).map{Float($0%1500)/100}
    let map=ProofHighlightAnalysis(shifts:samples,outside:nil)
    guard let context=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,
                                space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue),
          let base=context.makeImage() else{throw WorkError("Cannot create the proof timing fixture.")}
    var times=[Double]()
    for index in 0...20 {
        try autoreleasepool {
            let bands=ProofBands(starts:[1,2.5,3.0+Double(index)/5,10],colors:ProofBands.defaults.colors)!
            let start=ProcessInfo.processInfo.systemUptime
            for _ in 0...1 {
                let image=try map.composite(over:base,bands:bands,mode:.allShifts,from:2,only:nil,flat:nil)
                guard image.width==width,map.shares(bands:bands,mode:.allShifts)[2]>0 else{throw WorkError("Incomplete overlay update.")}
            }
            if index>0 {times.append(1000*(ProcessInfo.processInfo.systemUptime-start))}
        }
    }
    print(String(format:"Cached pair of 1,600 × 1,268 overlays · p95 %.1f ms over 20 divider changes.",times.sorted()[18]))
}
