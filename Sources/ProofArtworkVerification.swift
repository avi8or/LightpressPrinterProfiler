import AppKit
import ImageIO

private func check(_ condition:Bool,_ description:String)throws {
    guard condition else{throw WorkError("Proof artwork verification failed · "+description)}
}

private func settle(_ seconds:TimeInterval=0.05) {RunLoop.main.run(until:Date().addingTimeInterval(seconds))}

private func wait(_ description:String,seconds:TimeInterval=20,_ ready:()->Bool)throws {
    let limit=Date().addingTimeInterval(seconds)
    while !ready() {
        guard Date()<limit else{throw WorkError("Proof artwork verification timed out waiting for "+description)}
        settle(0.01)
    }
}

/// Every pixel differs, so samples cannot be mistaken for one another
private func writeArtwork(_ url:URL,width:Int,height:Int,tint:Int=0)throws {
    let bytes=(0..<width*height).flatMap{i->[UInt8] in [UInt8(i%width*255/max(1,width-1)),UInt8(i/width*255/max(1,height-1)),UInt8((i+tint)%256),255]}
    guard let provider=CGDataProvider(data:Data(bytes) as CFData),let space=CGColorSpace(name:CGColorSpace.sRGB),
          let image=CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:width*4,space:space,bitmapInfo:.init(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),
                            provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent),
          let file=CGImageDestinationCreateWithURL(url as CFURL,"public.tiff" as CFString,1,nil) else{throw WorkError("Cannot create the artwork fixture.")}
    CGImageDestinationAddImage(file,image,nil)
    try check(CGImageDestinationFinalize(file),"the artwork fixture is written")
}

/// A proof on a window that is never shown
private final class ProofBench {
    let workspace:ProofWorkspace,browser=ProfileBrowser(),root:URL
    let window=HeldSheetWindow(contentRect:NSRect(x:0,y:0,width:1000,height:700),styleMask:[.titled],backing:.buffered,defer:true)
    init(_ workspace:ProofWorkspace,printers:[CatalogProfile],in root:URL)throws {
        self.workspace=workspace;self.root=root
        window.isReleasedWhenClosed=false;window.contentView=browser.view
        browser.proofWindowIsKey={_ in true}
        browser.proofSession={[unowned self] chosen in
            var work=try OpenWork.open(chosen.map(\.url))
            work.record.a=work.record.files.first(where:\.isProfile)?.id
            return try WorkInspector(work:work,library:root,projects:{[]},didKeep:{_,_,_ in},window:window)
        }
        browser.show(printers,folders:[])
        browser.setProofScope(workspace)
        settle()
    }
    convenience init(_ name:String,printer:CatalogProfile,artwork:URL,in root:URL)throws {
        try self.init(ProofBench.project(name,in:root),printers:[printer],in:root)
        try check(browser.inspect([printer.url],view:.proof),"the printer opens in Proof")
        try browser.setProofImage(artwork)
        settle()
    }
    static func project(_ name:String,in root:URL)throws->ProofWorkspace {
        let folder=root.appendingPathComponent(name),id=UUID()
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try JSONEncoder().encode(ProfileProject(id:id)).write(to:folder.appendingPathComponent("project.json"))
        return ProofWorkspace(id,folder)
    }
    func saved()throws->ProofScopeArchive {
        try browser.flushProofWrites()
        guard let archive=try ProofScopeArchive.open(workspace.folder) else{throw WorkError("The proof was not saved.")}
        return archive
    }
    /// Adds a crop, a line and a pinned detail to the open artwork through the saved proof
    func markUp()throws {
        var archive=try saved()
        archive.source = .init(asset:archive.source.asset,crop:ProofCrop(x:4,y:2,width:20,height:12),pins:[ProofPoint(x:6,y:4),ProofPoint(x:9,y:5)],
                               marks:[ProofMark(kind:.line,from:.init(x:5,y:3),to:.init(x:20,y:10),count:3)],selectedPin:nil,selectedMark:nil,assignedSRGB:false,framing:nil,
                               details:[ProofDetailPin(name:"Face",crop:.init(x:6,y:4,width:4,height:3))])
        try archive.write(workspace.folder,owner:workspace.id)
    }
    var state:State {State(crop:browser.crop,pins:browser.pins,marks:browser.marks,details:browser.details.pins)}
    struct State:Equatable {
        let crop:ProofCrop?,pins:[ProofPoint],marks:[ProofMark],details:[ProofDetailPin]
        var isEmpty:Bool {crop==nil && pins.isEmpty && marks.isEmpty && details.isEmpty}
    }
    func command(_ title:String)throws {
        guard let index=ProfileBrowser.proofCommands.firstIndex(of:title),browser.canRun(proofCommand:index) else{throw WorkError("The proof cannot run "+title)}
        let item=NSMenuItem();item.tag=index
        browser.runProofCommand(item);settle()
    }
    var status:String {descendants(browser.view,NSTextField.self).map(\.stringValue).filter{$0.contains("changed on disk")}.joined(separator:" · ")}
    func switchArtwork()throws {try command("Switch Artwork / Reference Ramps")}
    var samples:ProofSamplePanelModel {browser.sampleModel}
    func waitForSamples()throws {
        try wait("the source pixels"){samples.caption != "Reading source pixels…"}
    }
}

/// Artwork, samples and settings in Proof, on windows that are never shown
func verifyProofArtwork(printer:URL,in root:URL)throws {
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
    guard let entry=ProfileCatalog.entry(printer,source:.imported,origin:"Verification") else{throw WorkError("Cannot load the verification printer profile.")}
    let shared=ProfileBrowser.referenceImage
    ProfileBrowser.referenceImage=root.appendingPathComponent("Reference ramps.tif")
    defer{ProfileBrowser.referenceImage=shared}
    try verifyProofRecovery(in:root.appendingPathComponent("Preview recovery"))
    try verifyProofOversizedHistory(in:root.appendingPathComponent("Oversized grid"))
    try verifyProofControls(printer:printer,in:root.appendingPathComponent("Proof controls"))
    try verifyProofEditing(printer:printer,in:root.appendingPathComponent("Proof edits"))
    try verifyPaperDraft(printer:printer)
    try verifyResizedArtwork(entry,in:root.appendingPathComponent("Resized"))
    try verifyReopenedArtwork(entry,in:root.appendingPathComponent("Reopened"))
    try verifyMissingArtwork(entry,in:root.appendingPathComponent("Missing"))
    try verifySampleEditing(entry,in:root.appendingPathComponent("Samples"))
    try verifyRevisionIntents(printer,in:root.appendingPathComponent("Revisions"))
    try verifyKeptReadings(entry,in:root.appendingPathComponent("Readings"))
    try verifyLightnessSlice(entry,in:root.appendingPathComponent("Lightness"))
    try verifyDetailRename()
    try verifyOverlayStyle(in:root)
    print("Verified proof artwork changes, samples, revisions, readings, detail names and overlay style without showing a window.")
}

func verifyProofEditing(printer:URL,in root:URL)throws {
    _=NSApplication.shared
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
    let window=HeldSheetWindow(contentRect:NSRect(x:0,y:0,width:980,height:760),styleMask:[.titled],backing:.buffered,defer:true)
    window.isReleasedWhenClosed=false
    let art=root.appendingPathComponent("Pixels.tif")
    try writeArtwork(art,width:9,height:3)
    var work=try OpenWork.open([printer])
    work.record.a=work.record.files.first(where:\.isProfile)?.id
    let owner=try WorkInspector(work:work,library:root,projects:{[]},didKeep:{_,_,_ in},window:window)
    defer{owner.finish()}
    try owner.configureProofPair(sameProfile:true,imageURL:art)
    var line=ProofMark(kind:.line,from:.init(x:0,y:0),to:.init(x:8,y:0),count:3)
    line.remove(.init(x:4,y:0))
    owner.work.record.proofPair?.marks=[line]
    owner.work.record.proofPair?.points=[]
    let originalSide=owner.work.record.proofPair?.presentation.selectedSide
    owner.inspectTransition(side:1,selection:.mark(0))
    func panel()throws->NSView {
        try wait("source pixels",seconds:6){window.offers("Design diagnostic strip for B…")}
        guard let content=window.attachedSheet?.contentView else{throw WorkError("Missing predictions.")}
        return content
    }
    func enter(_ x:String)throws {
        let fields=descendants(try panel(),LiveTextField.self)
        for (axis,value) in [("X",x),("Y","0")] {
            guard let field=fields.first(where:{$0.accessibilityLabel()=="Source pixel "+axis+" coordinate"}) else{throw WorkError("Missing pixel field for "+axis)}
            field.stringValue=value;field.changed?(value)
        }
    }
    func tap(_ name:String)throws {
        guard let button=descendants(try panel(),NSButton.self).first(where:{$0.title==name && $0.isEnabled}) else{throw WorkError("Missing "+name)}
        _=button.sendAction(button.action,to:button.target)
    }
    try enter("8");try tap("Select pixel")
    try check(window.offers("Remove pixel (8, 0)") && owner.work.record.proofPair?.points.isEmpty==true,"a duplicate was inserted instead of selected")
    try enter("3");try tap("Add pixel")
    try tap("Remove pixel (3, 0)");try tap("Undo")
    _=try panel()
    try check(window.offers("Remove pixel (3, 0)") && owner.work.record.proofPair?.marks==[line] && owner.work.record.proofPair?.points==[.init(x:3,y:0)] &&
              owner.work.record.proofPair?.presentation.selectedSide==originalSide,"undo or predictions changed a drawing, selected pixel or print side")
    if let sheet=window.attachedSheet {window.endSheet(sheet)}
    let next=line.resampled(count:4)
    var accepted:Bool?
    ProofGridReview.present(in:window,before:line,after:next,missing:line.unrepresentedExclusions(on:next)){accepted=$0}
    try wait("grid decision",seconds:1){window.offers("Review New Samples…")}
    window.endSheet(window.attachedSheet!,returnCode:.alertSecondButtonReturn)
    try wait("grid changes",seconds:1){window.offers("Apply")}
    guard let review=window.attachedSheet?.contentView,
          let coordinates=descendants(review,NSTextView.self).first(where:{$0.accessibilityLabel()=="Changed sample coordinates"}) else{
        throw WorkError("Missing changed sample coordinates.")
    }
    let rows=coordinates.string.split(whereSeparator:\.isNewline)
    try check(rows.count>=3 && rows[0]=="Excluded pixels outside the grid (1)" &&
              rows[1].split(whereSeparator:\.isWhitespace)==["X","4","Y","0"] && rows[2]=="New samples (2)",
              "the review must list only pixel (4, 0) as excluded before the two new samples")
    try check(accepted==nil,"the review applied a grid change before a decision")
    window.endSheet(window.attachedSheet!,returnCode:.alertFirstButtonReturn)
    try check(accepted==false,"Keep Count accepted a grid change")

    owner.keepDialog(includeComparison:true)
    guard let sheet=window.attachedSheet,let content=sheet.contentView,
          let grid=descendants(content,WorkGrid.self).first,let ownership=descendants(content,ImportOptionsView.self).first else{throw WorkError("Missing proof save form.")}
    grid.table.deselectAll(nil);ownership.ownership = .copy
    try check(grid.lockedFileRows?.count==2 && window.text.contains("2 required · 0 selected · 0 related") && window.text.contains("Save copies in Current Work"),"required files could be lost or counted twice")
    ownership.ownership = .link
    try check(window.text.contains("Link originals to Current Work"),"destination ignored link ownership")
    window.endSheet(sheet,returnCode:.alertSecondButtonReturn)
    try check(owner.checkDestination(owner:nil).title(saved:false)=="Save Check to Library","an independent check was labelled as a project save")
    var project=ProfileProject(id:UUID(),name:"Paper trials")
    owner.work.record.project=project.id;owner.projectLibrary={_,_ in root.appendingPathComponent("Validation")}
    let projectSave=owner.checkDestination(owner:project)
    try check(projectSave.owner==project.title && projectSave.title(saved:true)=="Save New Check to Project History…","the check lost its project or date scope")
    project.unfiled=true
    try check(owner.checkDestination(owner:project).title(saved:false)=="Save Check to Current Work","Current Work was labelled as a named project")

    let ruler=ProofShiftRuler(side:0),editor=ProofBandEditor(ruler)
    func checkEditor(_ editor:ProofBandEditor,expected:Int)throws {
        let panel=NSPanel(contentRect:NSRect(origin:.zero,size:editor.fittingSize),styleMask:[.titled],backing:.buffered,defer:true)
        panel.contentView=editor
        panel.layoutIfNeeded()
        let inputs=descendants(editor,LiveTextField.self)
        try check(inputs.count==expected,"missing band inputs")
        for field in inputs {
            let rect=field.convert(field.bounds,to:editor)
            try check(editor.bounds.contains(rect) && rect.width>=96 && rect.height>=18,
                      "unusable "+(field.accessibilityLabel() ?? "band field")+" at \(rect)")
        }
    }
    try checkEditor(editor,expected:ruler.bands.starts.count*2)
    let fields=descendants(editor,LiveTextField.self)
    guard let start=fields.first(where:{$0.accessibilityLabel()=="Large band start in ΔE00"}),
          let hex=fields.first(where:{$0.accessibilityLabel()=="Large band sRGB hex color"}),
          let apply=descendants(editor,NSButton.self).first(where:{$0.title=="Apply"}) else{throw WorkError("Missing band controls.")}
    let saved=start.stringValue
    start.stringValue="2";start.changed?("2")
    try check(!apply.isEnabled && start.accessibilityHelp()?.contains("Large must start above")==true && start.layer?.borderWidth==1.5,"the invalid divider had no specific error")
    start.stringValue=saved;start.changed?(saved)
    hex.stringValue="BAD";hex.changed?("BAD")
    try check(!apply.isEnabled && hex.accessibilityHelp()?.contains("Large needs six sRGB hex digits")==true && start.layer?.borderWidth==0,"the validation marker did not follow the error")
    hex.stringValue="#E940AF";hex.changed?(hex.stringValue)
    try check(apply.isEnabled && hex.layer?.borderWidth==0,"a corrected color was still marked invalid")
    let single=ProofBandEditor(ruler,index:2)
    try checkEditor(single,expected:3)
    try checkEditor(ProofBandEditor(ruler,index:ruler.bands.starts.count-1),expected:2)
    guard let visible=descendants(single,LiveTextField.self).first(where:{$0.accessibilityLabel()=="Large band start in ΔE00"}),
          let opacity=descendants(single,NSSlider.self).first,
          let insert=descendants(single,NSButton.self).first(where:{$0.title=="Add divider"}) else{throw WorkError("Missing single-band controls.")}
    visible.stringValue="2";visible.changed?("2")
    let warningHeight=single.fittingSize.height
    opacity.doubleValue=45
    _=opacity.sendAction(opacity.action,to:opacity.target)
    try check(!insert.isEnabled && visible.accessibilityHelp()?.contains("Large must start above")==true &&
              visible.layer?.borderWidth==1.5,"a hidden neighbor took the validation marker after an opacity change")
    visible.stringValue=saved;visible.changed?(saved)
    try check(insert.isEnabled && visible.layer?.borderWidth==0 && single.fittingSize.height<warningHeight,
              "the popover rejected a corrected threshold or kept an empty error row")
    print("Verified prediction edits, grid review, required files, check destinations and band validation without showing a window.")
}

func verifyPaperDraft(printer:URL)throws {
    _=NSApplication.shared
    guard let entry=ProfileCatalog.entry(printer,source:.imported,origin:"Preview") else{throw WorkError("Missing paper test profile.")}
    let window=HeldSheetWindow(contentRect:NSRect(x:0,y:0,width:960,height:720),styleMask:[.titled],backing:.buffered,defer:true)
    window.isReleasedWhenClosed=false
    let page=SpotReadPage(wanted:WantedColors(defaults:appPreferences),paperWhite:true)
    defer{page.close()}
    var attempts=[PaperProfileCopy]()
    let editor=PaperWhiteEditor(name:entry.name,original:.init(l:98,a:0,b:1),mode:"M1",current:nil,spot:page,preview:{_ in}){edit,back in
        PaperProfileDestination.choose(on:window,profile:entry,edit:edit,owner:nil,projects:[],active:nil,back:back){request,_,recovery in
            attempts.append(request)
            recovery.offer(WorkError("No room for the profile."),in:window)
        }
    }
    editor.show(on:window)
    editor.methods.selectedSegment=2;_=editor.methods.sendAction(editor.methods.action,to:editor.methods.target)
    for (field,value) in zip(editor.fields,["96.5","1","-1"]) {field.stringValue=value}
    editor.update()
    try check(window.text.contains("Unknown measurement condition"),"a paper reading with no known condition lacked guidance")
    editor.condition.selectItem(withTitle:"M1");editor.update()
    try check(window.text.contains("The profile and paper use M1."),"a matching measurement condition lacked confirmation")
    editor.condition.selectItem(withTitle:"M2");editor.update()
    guard let save=descendants(editor.sheet.contentView!,NSButton.self).first(where:{$0.title=="Save Profile…"}) else{throw WorkError("Missing Save Profile action.")}
    try check(window.text.contains("Profile M1 · Paper M2") && save.isEnabled,"a mismatch was hidden or blocked")
    let original=editor.edit
    _=save.sendAction(save.action,to:save.target)
    // HeldSheetWindow doesn't attach an on-screen parent to the editor's sheet.
    window.endSheet(editor.sheet)
    guard let sheet=window.attachedSheet,let content=sheet.contentView,
          let name=descendants(content,LiveTextField.self).first(where:{$0.accessibilityLabel()=="Profile name"}) else{throw WorkError("Missing paper destination.")}
    name.stringValue="Matte proof";name.changed?(name.stringValue)
    window.endSheet(sheet,returnCode:.alertFirstButtonReturn)
    try wait("paper retry",seconds:1){window.offers("Try Again…")}
    window.endSheet(window.attachedSheet!,returnCode:.alertFirstButtonReturn)
    try wait("the proposed paper name",seconds:1){window.offers("Back to Paper White") && window.text.contains("Matte proof")}
    window.endSheet(window.attachedSheet!,returnCode:.alertSecondButtonReturn)
    try wait("paper draft",seconds:1){window.attachedSheet===editor.sheet}
    try check(editor.edit==original && editor.methods.selectedSegment==2 && !editor.reader.isConnected && page.state.readings.isEmpty &&
              attempts.count==1 && attempts.first?.edit==original && attempts.first?.name=="Matte proof","a failed save changed the draft or retried without consent")
    editor.fields[0].stringValue="nan";editor.update()
    try check(editor.edit==nil && !save.isEnabled,"an invalid paper reading could be saved")
    window.endSheet(editor.sheet)
    try check(window.attachedSheet==nil && attempts.count==1,"cancel retried the save")
    print("Verified paper-white condition feedback, retained draft and name, retry and cancellation without connecting a reader.")
}

func verifyProofRecovery(in root:URL,gray:URL?=nil)throws {
    _=NSApplication.shared
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
    let shared=ProfileBrowser.referenceImage
    ProfileBrowser.referenceImage=root.appendingPathComponent("Verification ramps.tif")
    defer{ProfileBrowser.referenceImage=shared}
    let system=URL(fileURLWithPath:"/System/Library/ColorSync/Profiles")
    let original=try Data(contentsOf:system.appendingPathComponent("sRGB Profile.icc"))
    let replacement=try Data(contentsOf:system.appendingPathComponent("Display P3.icc"))
    let file=root.appendingPathComponent("Sample.icc")
    try original.write(to:file)
    guard let rgb=ProfileCatalog.entry(file,source:.imported,origin:"Proof"),
          let p3=ProfileCatalog.entry(system.appendingPathComponent("Display P3.icc"),source:.imported,origin:"Proof") else{
        throw WorkError("Missing RGB verification profiles.")
    }
    let art=root.appendingPathComponent("Original.tif"),other=root.appendingPathComponent("Second.tif")
    try writeArtwork(art,width:48,height:32)
    try writeArtwork(other,width:48,height:32,tint:90)
    let bench=try ProofBench(ProofBench.project("History",in:root),printers:[rgb,p3],in:root),browser=bench.browser
    browser.displayColorSpace={_ in .sRGB}
    func verifyReplacement()throws {
        try replacement.write(to:file,options:.atomic)
        browser.inspect([rgb],view:.gamut)
        try check(descendants(browser.view,WorkPlot.self).isEmpty && descendants(browser.view,NSTextField.self).contains{$0.stringValue.contains("This profile changed.")},
                  "A replacement ICC drew a gamut under the previous identity.")
        try original.write(to:file,options:.atomic)
        browser.show([rgb,p3],folders:[])
        browser.inspect([rgb],view:.gamut)
        try check(descendants(browser.view,WorkPlot.self).first?.samples.first?.digest==rgb.digest,"The original ICC failed to recover.")
    }
    try verifyReplacement()
    try verifyReplacement()
    browser.inspect([rgb],view:.proof)
    try browser.setProofImage(art)
    browser.pin(at:.init(x:0.2,y:0.5))
    try bench.waitForSamples()
    browser.pin(at:.init(x:0.7,y:0.5))
    try bench.waitForSamples()
    try check(bench.samples.selectedPixel==browser.pins.last && bench.samples.selection == .pin(1),"The previous pixel survived a new selection.")
    let old=try OpenWork.stream(art).digest,new=try OpenWork.stream(other).digest
    guard let keeper=try browser.proofSession?([rgb,p3]),let undo=bench.window.undoManager else{throw WorkError("Missing proof history fixture.")}
    keeper.work.record.b=keeper.work.record.files.first(where:{$0.name==p3.url.lastPathComponent})?.id
    try keeper.configureProofPair(sameProfile:false,imageURL:other)
    keeper.work.record.proofPair?.presentation.selectedSide=1
    keeper.work.record.proofPair?.presentation.swapped=true
    keeper.work.record.proofPair?.presentation.layout = .single
    keeper.work.record.proofPair?.points=[.init(x:5,y:4),.init(x:31,y:11)]
    undo.removeAllActions()
    try autoreleasepool {try browser.proof(keeper)}
    settle()
    func verifyHistory()throws {
        NotificationCenter.default.post(name:NSWindow.didUpdateNotification,object:bench.window)
        let buttons=descendants(browser.view,ProofHistoryButton.self)
        try check(buttons.count==2,"The proof toolbar lost a history button.")
        for button in buttons {
            let available=button.redo ? undo.canRedo:undo.canUndo
            let title=available ? (button.redo ? undo.redoMenuItemTitle:undo.undoMenuItemTitle):button.title
            try check(button.isEnabled==available && button.toolTip==title && button.accessibilityLabel()==title,
                      "The proof history action does not match "+title+".")
        }
    }
    try verifyHistory()
    try check(browser.liveProofFiles.isSuperset(of:[old,new]) && undo.canUndo,"The archived artwork lost its undo reference.")
    autoreleasepool {undo.undo()};settle()
    try verifyHistory()
    try check(browser.liveProofFiles.isSuperset(of:[old,new]) && undo.canRedo,"The replaced artwork lost its redo reference.")
    autoreleasepool {undo.redo()};settle()
    try verifyHistory()
    undo.removeAllActions();settle()
    try verifyHistory()
    try check(!browser.liveProofFiles.contains(old) && browser.liveProofFiles.contains(new),
              "Expected only the second artwork after discarding history. Old \(browser.liveProofFiles.contains(old)), new \(browser.liveProofFiles.contains(new)), undo \(undo.canUndo), redo \(undo.canRedo), selected \(browser.highlightSide).")
    try check(browser.highlightSide==1,"A saved single proof lost B when the positions were swapped.")
    let active=try browser.keeper()
    guard let pair=active.work.record.proofPair else{throw WorkError("Missing proof pair after redo.")}
    var handoff:(UUID,[[Double]])?
    active.onDiagnosticTarget={handoff=($0.id,$1)}
    try bench.command("Inspect Sample Predictions…")
    try wait("side B predictions",seconds:4){bench.window.offers("Design diagnostic strip for B…")}
    func tap(_ title:String)throws{
        guard let content=bench.window.attachedSheet?.contentView,
              let button=descendants(content,NSButton.self).first(where:{$0.title==title}),button.isEnabled else{
            throw WorkError("Missing prediction command "+title)
        }
        button.performClick(nil)
    }
    try tap("Inspect side A")
    try tap("Design diagnostic strip for A…")
    let inputs=try active.work.proofInputs(pair)
    let predictions=try TransitionAnalysis(source:inputs.original,pair:pair,profiles:inputs.profiles).samples
    try check(handoff?.0==pair.a.file && handoff?.1==predictions.map{$0.recipes[0]} && browser.highlightSide==1,
              "Changing diagnostic side did not change the recipes independently of the print side.")
    let named=try verifyNamedProfile(in:root.appendingPathComponent("Unsupported preview"))
    let comparison=ProfileBrowser()
    comparison.comparisonWorkspaceActive=true
    comparison.show([named],folders:[])
    try check(comparison.inspect([named],view:.proof) && descendants(comparison.view,NSTextField.self).contains{
        $0.stringValue.contains("Add Profiles to Library")
    },"a catalog with no alternatives needs a route to add profiles")
    let printer=gray.flatMap{ProfileCatalog.entry($0,source:.imported,origin:"Paper test")}
    comparison.show([named,rgb]+[printer].compactMap{$0},folders:[])
    try check(comparison.inspect([named],view:.proof),"missing unsupported comparison")
    comparison.pressProofView("Color Analysis")
    func visibleBands()->[ProofShiftRuler] {
        descendants(comparison.view,ProofShiftRuler.self).filter{!$0.isHiddenOrHasHiddenAncestor}
    }
    guard let toggle=descendants(comparison.view,NSButton.self).first(where:{$0.title=="Show Band Settings"}),
          let choose=descendants(comparison.view,NSPopUpButton.self).first(where:{$0.accessibilityLabel()=="Choose profile for A"}),
          let usable=choose.itemArray.first(where:{$0.representedObject as? CatalogProfile.Identity==rgb.identity}) else{
        throw WorkError("An unsupported pair needs both profile recovery and band settings.")
    }
    let choices=choose.itemArray.filter{$0.representedObject is CatalogProfile.Identity}
    try check(usable.isEnabled && choices.last?.isEnabled==false && choices.last?.representedObject as? CatalogProfile.Identity==named.identity,
              "unavailable profiles must appear disabled after usable choices")
    if let printer,printer.purpose=="Printer output" {
        try check(choices.first?.representedObject as? CatalogProfile.Identity==printer.identity && choices.first?.isEnabled==true,
                  "proof recovery must offer printer profiles before preview-only profiles")
    }
    try check(visibleBands().isEmpty && !toggle.isHiddenOrHasHiddenAncestor,"the failed preview still shows color scales")
    toggle.performClick(nil)
    try check(visibleBands().count==2,"band settings cannot be edited while the preview is unavailable")
    toggle.performClick(nil)
    try check(visibleBands().isEmpty,"band settings did not collapse")
    choose.select(usable);_=choose.sendAction(choose.action,to:choose.target)
    try check(visibleBands().count==2 && descendants(comparison.view,ProofImageView.self).map{$0.image != nil}==[true,false],
              "recovering A must restore analysis without replacing B")
    if gray != nil {
        guard let printer else{throw WorkError("Missing gray verification printer.")}
        try verifyPaperRecovery(printer,rgb:rgb,art:art,in:root)
    }
    print("Verified ICC changes, sample focus, undo and redo asset retention, and the side-specific diagnostic strip.")
}

func verifyProofOversizedHistory(in root:URL)throws {
    _=NSApplication.shared
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
    let shared=ProfileBrowser.referenceImage
    ProfileBrowser.referenceImage=root.appendingPathComponent("Verification ramps.tif")
    defer{ProfileBrowser.referenceImage=shared}
    let artwork=root.appendingPathComponent("Legacy.tif")
    try writeArtwork(artwork,width:330,height:316)
    let url=URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/sRGB Profile.icc")
    guard let rgb=ProfileCatalog.entry(url,source:.imported,origin:"Proof") else{throw WorkError("Missing RGB verification profile.")}
    let bench=try ProofBench("Legacy",printer:rgb,artwork:artwork,in:root)
    guard let undo=bench.window.undoManager else{throw WorkError("Missing proof undo manager.")}
    var archive=try bench.saved()
    let areas=[ProofMark(kind:.area,from:.init(x:0,y:0),to:.init(x:315,y:315),count:316),
               ProofMark(kind:.area,from:.init(x:316,y:0),to:.init(x:329,y:13),count:14,excluded:[0])]
    archive.source = .init(asset:archive.source.asset,crop:nil,pins:[],marks:areas,selectedPin:nil,selectedMark:1,assignedSRGB:false,framing:nil)
    try archive.write(bench.workspace.folder,owner:bench.workspace.id)
    bench.browser.setProofScope(bench.workspace,reload:true)
    settle();undo.removeAllActions()
    bench.samples.changeCount(13);settle()
    let smaller=[areas[0],areas[1].resampled(count:13)]
    try check(bench.browser.marks==smaller && !bench.samples.canMake && undo.canUndo,"Reducing the oversized area failed or read too many samples.")
    bench.samples.changeCount(14)
    try check(bench.browser.marks==smaller,"A manual change grew the oversized area.")
    undo.undo();settle()
    try check(try bench.saved().source.marks==areas && bench.samples.selection == .mark(1) &&
              bench.samples.allEntries.isEmpty && !bench.samples.canMake && undo.canRedo,"Undo failed to restore the legacy grid and exclusions.")
    undo.redo();settle()
    try check(try bench.saved().source.marks==smaller && !bench.samples.canMake,"Redo failed to restore the smaller grid.")
    print("Verified that Undo restores an oversized grid without loading its samples.")
}

func verifyProofControls(printer:URL,in root:URL)throws {
    _=NSApplication.shared
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
    let shared=ProfileBrowser.referenceImage
    ProfileBrowser.referenceImage=root.appendingPathComponent("Ramps.tif")
    defer{ProfileBrowser.referenceImage=shared}
    let first=UUID(),second=UUID(),art=root.appendingPathComponent("Paper.tif")
    try writeArtwork(art,width:24,height:16)
    let entries=try [first,first,second].map{project->CatalogProfile in
        guard var profile=ProfileCatalog.entry(printer,source:.project,origin:project==first ? "Atlas":"Metro",name:"Matte",occurrence:UUID()) else{
            throw WorkError("Missing verification ICC.")
        }
        profile.projectID=project
        return profile
    }
    let bench=try ProofBench(ProofBench.project("Controls",in:root),printers:entries,in:root)
    let browser=bench.browser
    func choices()throws->[CatalogProfile.Identity:String] {
        let menu=browser.paperProfileMenu()
        try check(menu.title=="Choose paper profile for "+(browser.highlightSide==0 ? "B":"A"),"Compare papers omitted the destination.")
        var result=[CatalogProfile.Identity:String]()
        for item in menu.items {
            if let id=item.representedObject as? CatalogProfile.Identity {result[id]=item.title}
        }
        try check(result.count==3 && Set(result.values).count==3,"Same-name printer revisions merged in Compare papers.")
        return result
    }
    browser.inspect([entries[0]],view:.proof)
    let names=try choices()
    browser.show(Array(entries.reversed()),folders:[])
    browser.inspect([entries[0]],view:.proof)
    try check(try names==choices(),"Catalog sorting changed profile labels.")
    guard let sheet=browser.proofMenu.itemArray.first(where:{$0.tag==10}) else{throw WorkError("Missing test-sheet action.")}
    func expect(_ title:String)throws {
        let main=NSMenuItem(title:"",action:sheet.action,keyEquivalent:"");main.tag=10
        for item in [main,sheet] {
            try check(browser.validateMenuItem(item) && item.title==title,"Expected “"+title+"”, got “"+item.title+"”.")
        }
    }
    try expect("Choose artwork for a test sheet…")
    try browser.setProofImage(art);browser.pin(at:.init(x:0.25,y:0.5))
    try expect("Inspect and pin a detail for a test sheet…")
    browser.runProofCommand(sheet)
    try check(browser.details.inspecting && browser.details.pins.isEmpty,"Inspect guidance treated a Point as a pinned detail.")
    browser.details.pin();try expect("Preview Test Sheets…")
    browser.details.remove();try expect("Inspect and pin a detail for a test sheet…")
    let item=browser.paperProfileMenu().items.first{($0.representedObject as? CatalogProfile.Identity)==entries[2].identity}
    guard let item,let action=item.action,NSApp.sendAction(action,to:item.target,from:item),
          let focus=descendants(browser.view,ProofOutputButton.self).first(where:{$0.title=="B"}) else{
        throw WorkError("The duplicate printer could not open on B.")
    }
    focus.performClick(nil)
    try check(browser.highlightSide==1 && focus.image != nil && focus.accessibilityValue() as? String=="Selected","Output B lacks its selection cue.")
    try check(try names==choices(),"Selecting B changed printer labels.")
    func footer()->String {
        descendants(browser.view,NSTextField.self).first{$0.stringValue.hasPrefix("Output B · ")}?.stringValue ?? ""
    }
    let before=footer()
    try check(before.contains(names[entries[2].identity] ?? "Missing B") && before.contains(" · BPC "),"The footer omits the chosen revision or BPC.")
    guard let toggle=descendants(browser.view,NSButton.self).first(where:{$0.accessibilityLabel()=="Simulate paper for B"}) else{throw WorkError("Missing paper simulation toggle.")}
    toggle.performClick(nil)
    try check(footer()==before,"A preview-only effect changed the output footer.")
    let moved=root.appendingPathComponent("Moved.tif")
    try FileManager.default.moveItem(at:art,to:moved)
    for (index,heading) in [(8,"Couldn’t prepare Proof B for printing"),(3,"Couldn’t inspect sample predictions")] {
        let command=NSMenuItem();command.tag=index;browser.runProofCommand(command)
        guard let alert=bench.window.attachedSheet,bench.window.text.contains(heading),bench.window.text.contains("Choose Image"),bench.window.text.contains(art.lastPathComponent) else{
            throw WorkError("Missing-artwork recovery omitted "+heading+" or the original file name.")
        }
        bench.window.endSheet(alert)
    }
    try browser.setProofImage(moved)
    try check(!browser.pins.isEmpty,"Locating the same artwork lost its point.")
    let draft=ProofPlacementDraft(),prior=draft.selection
    defer{draft.selection=prior;draft.save()}
    for answer in [NSApplication.ModalResponse.alertThirdButtonReturn,.alertSecondButtonReturn,.alertFirstButtonReturn] {
        draft.selection=prior == .above ? .inspector:.above
        var resumed=false
        try check(!draft.approveClose(in:bench.window){resumed=true},"A pending placement closed without a choice.")
        guard let panel=bench.window.attachedSheet,bench.window.offers("Save Placement"),bench.window.offers("Discard Placement"),bench.window.offers("Cancel") else{
            throw WorkError("Placement recovery needs Save, Discard and Cancel.")
        }
        bench.window.endSheet(panel,returnCode:answer);settle()
        try check(resumed==(answer != .alertThirdButtonReturn) && draft.hasChanges==(answer == .alertThirdButtonReturn) &&
                  (ProofControlPlacement.current != prior)==(answer == .alertFirstButtonReturn),"Closing Settings applied the wrong placement choice.")
    }
    print("Verified printer labels, output selection, paper simulation, test-sheet guidance, missing artwork and placement recovery.")
}

private func verifyPaperRecovery(_ gray:CatalogProfile,rgb:CatalogProfile,art:URL,in root:URL)throws {
    let source=try ProofPixels(art),icc=try gray.verifiedICC()
    guard (try? source.render(icc,perceptual:true,bpc:false,paper:true))==nil,
          (try? source.render(icc,perceptual:true,bpc:false,paper:false)) != nil else{
        print("The supplied ICC does not reproduce a paper-only transform failure on this display.")
        return
    }
    let bench=try ProofBench(ProofBench.project("Paper",in:root),printers:[gray,rgb],in:root),browser=bench.browser
    browser.displayColorSpace={_ in .sRGB}
    func action(_ title:String)throws->NSButton{
        guard let button=descendants(browser.view,NSButton.self).first(where:{$0.title==title || $0.accessibilityLabel()==title}) else{
            throw WorkError("Missing paper recovery control "+title)
        }
        return button
    }
    func selectView(_ index:Int)throws {
        guard let picker=descendants(browser.view,NSSegmentedControl.self).first(where:{$0.accessibilityLabel()=="Proof view"}) else{
            throw WorkError("Missing Proof view control.")
        }
        picker.selectedSegment=index
        _=picker.sendAction(picker.action,to:picker.target)
    }
    browser.inspect([rgb],view:.proof)
    try browser.setProofImage(art)
    try selectView(0)
    guard let profile=descendants(browser.view,NSPopUpButton.self).first(where:{$0.accessibilityLabel()=="Profile for A"}),
          let index=profile.itemArray.firstIndex(where:{$0.representedObject as? CatalogProfile.Identity == gray.identity}) else{
        throw WorkError("The gray profile could not be chosen while viewing Original.")
    }
    profile.selectItem(at:index)
    _=profile.sendAction(profile.action,to:profile.target)
    let original=descendants(browser.view,ProofImageView.self).first
    try check(try original?.image != nil && original?.accessibilityLabel()?.hasPrefix("Original")==true &&
              bench.saved().sides[0].asset?.digest==rgb.digest,"An unsupported profile hid Original or overwrote the saved proof.")
    try selectView(1)
    try action("Show without paper simulation").performClick(nil)
    try check(try bench.saved().sides[0].asset?.digest==gray.digest,"An accepted recovery did not save the chosen profile.")
    for layout in [ProofLayout.single,.pair,.split] {
        browser.inspect([rgb],view:.proof)
        browser.inspect(layout == .single ? [gray]:[gray,rgb],view:.proof)
        try browser.setProofImage(art)
        if layout == .split {try action("Split").performClick(nil)}
        let images=descendants(browser.view,ProofImageView.self)
        try check(images.first?.image==nil && images.first?.overlayImage==nil,"An unavailable preview retained its prior pixels.")
        if layout == .pair {try check(images[1].image != nil,"A failed A preview hid the supported B preview.")}
        try check(try action("Simulate paper for A").state == .on,"A failed preview silently turned paper simulation off.")
        try action("Show without paper simulation").performClick(nil)
        let saved=try bench.saved()
        try check(images.first?.image != nil && !saved.sides[0].paper && saved.sides[1].paper,"The retry changed B or failed to render A.")
        try action("Simulate paper for A").performClick(nil)
        try check(try images.first?.image==nil && !bench.saved().sides[0].paper,"A failed repaint overwrote the working settings or left stale pixels.")
        browser.setProofScope(bench.workspace,reload:true)
        try check(try action("Simulate paper for A").state == .off,"The working preview was lost on reopen.")
    }
    print("Verified explicit paper-simulation recovery in Single, Pair and Split, including failed repaints and reopening.")
}

private func verifyResizedArtwork(_ printer:CatalogProfile,in root:URL)throws {
    let other=try ProofBench.project("Other",in:root)
    for parked in ["project","ramps"] {
        for (size,kept) in [((40,20),true),((60,40),false)] {
            let art=root.appendingPathComponent("Art \(parked) \(kept).tif")
            try writeArtwork(art,width:40,height:20)
            let bench=try ProofBench("\(parked) \(kept)",printer:printer,artwork:art,in:root),browser=bench.browser
            browser.pin(at:NSPoint(x:0.6,y:0.4))
            let pins=browser.pins
            if parked=="project" {browser.setProofScope(other)}else{try bench.switchArtwork()}
            settle()
            try check(browser.pins.isEmpty,"the proof is parked")
            try writeArtwork(art,width:size.0,height:size.1,tint:90)
            let digest=try OpenWork.stream(art).digest
            if parked=="project" {browser.setProofScope(bench.workspace)}else{try bench.switchArtwork()}
            try wait("the changed artwork"){bench.status.contains("changed on disk")}
            try check(browser.pins==(kept ? pins:[]),"returning from another \(parked) after the artwork became \(size.0) × \(size.1) left \(browser.pins)")
            try check(bench.status.contains("The new size reset the crop")==(!kept),"the message says whether the drawings were cleared · "+bench.status)
            try check(try bench.saved().source.asset?.digest==digest,"the changed artwork is saved")
        }
    }
}

private func verifyReopenedArtwork(_ printer:CatalogProfile,in root:URL)throws {
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
    let art=root.appendingPathComponent("Photo.tif")
    try writeArtwork(art,width:40,height:20)
    let first=try ProofBench("Project",printer:printer,artwork:art,in:root)
    try first.markUp()
    func reopen()throws->ProofBench {try ProofBench(first.workspace,printers:[printer],in:root)}

    let again=try reopen(),marked=again.state
    try check(marked.crop != nil && marked.pins.count==2 && marked.marks.count==1 && marked.details.count==1,"the saved proof reopens with its crop, samples and details · \(marked)")
    try again.browser.setProofImage(art);settle()
    try check(again.state==marked,"choosing the same artwork after a relaunch keeps its crop, samples and details")
    again.browser.pin(at:NSPoint(x:0.9,y:0.9))
    let stored=try again.saved().source
    try check(stored.pins==again.browser.pins && stored.pins.count==3 && stored.crop==marked.crop && stored.details==marked.details,"the kept proof is saved")

    let ramps=try reopen(),before=ramps.state
    try ramps.switchArtwork()
    try check(ramps.state.isEmpty,"the reference ramps open without the artwork’s samples")
    ramps.browser.pin(at:NSPoint(x:0.5,y:0.5))
    let onRamps=ramps.browser.pins
    try ramps.browser.setProofImage(art);settle()
    let returned=try ramps.saved()
    try check(ramps.state==before && returned.source.pins==before.pins && returned.source.crop==before.crop && returned.source.details==before.details,
              "choosing the same artwork from the reference ramps returns to it as it was")
    try ramps.switchArtwork()
    try check(ramps.browser.pins==onRamps,"the reference ramps keep their own samples")

    // The held artwork can also change on disk before it is chosen again
    let photo=root.appendingPathComponent("Edited.tif")
    try writeArtwork(photo,width:40,height:20)
    let edited=try ProofBench("Edited",printer:printer,artwork:photo,in:root)
    edited.browser.pin(at:NSPoint(x:0.3,y:0.3))
    let pins=edited.browser.pins
    try edited.switchArtwork()
    try writeArtwork(photo,width:40,height:20,tint:50)
    try edited.browser.setProofImage(photo);settle()
    try check(try edited.browser.pins==pins && edited.saved().source.asset?.digest==OpenWork.stream(photo).digest,"choosing re-exported artwork of the same size from the ramps keeps its samples over the new pixels")

    let different=root.appendingPathComponent("Different.tif")
    try writeArtwork(different,width:40,height:20,tint:120)
    let replaced=try reopen()
    try replaced.browser.setProofImage(different);settle()
    try check(replaced.state.isEmpty,"a different image starts without the previous image’s samples")
}

private func verifyMissingArtwork(_ printer:CatalogProfile,in root:URL)throws {
    let fm=FileManager.default
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    let art=root.appendingPathComponent("Photo.tif"),moved=root.appendingPathComponent("Moved.tif")
    try writeArtwork(art,width:40,height:20)
    let bench=try ProofBench("Moved artwork",printer:printer,artwork:art,in:root),browser=bench.browser
    browser.pin(at:NSPoint(x:0.2,y:0.2))
    let pins=browser.pins,held=try browser.keeper()
    try fm.moveItem(at:art,to:moved)
    try browser.setProofImage(moved);settle()
    try check(try browser.pins==pins && browser.keeper()===held,"choosing artwork that moved keeps its samples and open comparison")

    // macOS can clean the temporary folder that holds the reference image
    try bench.switchArtwork()
    let ramps=try browser.keeper()
    guard let id=ramps.work.record.proofPair?.image,let file=ramps.file(id) else{throw WorkError("The reference proof has no image.")}
    let reference=try ramps.work.url(file)
    guard reference.standardizedFileURL==ProfileBrowser.referenceImage.standardizedFileURL,reference.path.hasPrefix(root.deletingLastPathComponent().path+"/") else{
        throw WorkError("The check must delete only its own reference image.")
    }
    browser.pin(at:NSPoint(x:0.5,y:0.5))
    let onRamps=browser.pins,digest=try OpenWork.stream(reference).digest
    try fm.removeItem(at:reference)
    let recovered=Result{try browser.keeper()}
    try check((try? recovered.get())===ramps && (try? OpenWork.stream(reference).digest)==digest && browser.pins==onRamps,"a deleted reference image is created again before it is used · \(recovered)")

    // Manage Files can delete the image while the ramps are showing
    let switching=0
    try check(browser.canRun(proofCommand:switching),"the ramps offer a return to the artwork")
    browser.forgetFiles([moved.standardizedFileURL])
    try check(!browser.canRun(proofCommand:switching),"the ramps offer a return to a deleted image")
}

private func verifySampleEditing(_ printer:CatalogProfile,in root:URL)throws {
    let fm=FileManager.default
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    let art=root.appendingPathComponent("Samples.tif"),aside=root.appendingPathComponent("Aside.tif")
    try writeArtwork(art,width:200,height:100)
    let bench=try ProofBench("Samples",printer:printer,artwork:art,in:root),browser=bench.browser,model=bench.samples
    var created=[ProofSampleTargetDraft]()
    browser.createTargetFromSamples={created.append($0)}
    for i in 0..<6 {browser.pin(at:NSPoint(x:0.1+Double(i)*0.15,y:0.5))}
    try bench.waitForSamples()
    let six=model.allEntries.map(\.point)
    try check(six.count==6,"six samples are read")
    model.deselect()
    func exclude(_ point:ProofPoint)throws {model.exclude(point);try bench.waitForSamples()}
    model.selectedPixel=six[3]
    try exclude(six[3])
    try check(model.selectedPixel==six[4],"excluding a pixel selects the next one")
    try exclude(six[4])
    try check(model.selectedPixel==six[5],"a second exclusion removes the neighbor and moves on")
    try exclude(six[5])
    try check(model.selectedPixel==six[2] && browser.pins.count==3 && Set(browser.pins)==Set(six.prefix(3)),"excluding the last pixel selects the previous one")

    // A click on Create Target waits for its own samples only
    browser.pin(at:NSPoint(x:0.95,y:0.9))
    model.make()
    try check(created.isEmpty,"the target waits for its source pixels")
    try bench.waitForSamples()
    try check(created.count==1 && created[0].points.count==4,"a waiting Create Target runs once its samples load")
    browser.pin(at:NSPoint(x:0.05,y:0.1))
    model.make();model.remove()
    try bench.waitForSamples()
    try check(created.count==1 && browser.pins.count==4,"changing the drawings cancels a waiting Create Target")
    browser.pin(at:NSPoint(x:0.05,y:0.1))
    try bench.waitForSamples()
    try check(created.count==1 && browser.pins.count==5,"drawing the same samples again created a target without a click")

    // The artwork's drive can drop out while a sample is added
    try fm.moveItem(at:art,to:aside)
    browser.pin(at:NSPoint(x:0.4,y:0.8))
    model.make()
    try bench.waitForSamples()
    try check(!model.canMake && model.allEntries.isEmpty,"unreadable artwork disables Create Target")
    try fm.moveItem(at:aside,to:art)
    NotificationCenter.default.post(name:NSApplication.didBecomeActiveNotification,object:nil)
    try wait("the samples to load after the artwork returns"){model.canMake}
    try check(model.allEntries.count==6 && created.count==1,"artwork that returns loads its samples without creating a target")

    // Points still being found must not arrive behind the coordinate sheet
    guard let auto=browser.autoPointButton else{throw WorkError("The Proof toolbar is missing Auto.")}
    auto.performClick(nil)
    try check(browser.autoPointButton?.isEnabled==false,"Auto starts finding points")
    let pins=browser.pins
    model.add()
    guard let sheet=bench.window.attachedSheet else{throw WorkError("The coordinate sheet did not open.")}
    try check(browser.autoPointButton?.isEnabled==true,"opening the coordinate sheet cancels Auto")
    settle(1)
    try check(browser.pins==pins,"Auto added points behind the coordinate sheet")
    bench.window.endSheet(sheet,returnCode:.alertSecondButtonReturn)
    settle()
    try check(browser.pins==pins,"canceling the coordinate sheet changed the samples")
}

private func verifyRevisionIntents(_ printer:URL,in root:URL)throws {
    let fm=FileManager.default,art=root.appendingPathComponent("Photo.tif")
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    try writeArtwork(art,width:40,height:20)
    let revisions=["First","Second"].map{root.appendingPathComponent($0+".icc")}
    for url in revisions {try fm.copyItem(at:printer,to:url)}
    let ids=[UUID(),UUID()]
    let entries=try zip(revisions,ids).map{url,id->CatalogProfile in
        guard let entry=ProfileCatalog.entry(url,source:.imported,origin:"Verification",occurrence:id) else{throw WorkError("Cannot load a profile revision.")}
        return entry
    }
    let bench=try ProofBench(ProofBench.project("Project",in:root),printers:entries,in:root),browser=bench.browser
    browser.proofSession={chosen in
        let files=zip(revisions,ids).map{WorkFile(id:$1,path:$0.lastPathComponent)}
        var record=WorkRecord(name:"Revisions",files:files)
        record.a=chosen.first?.occurrence;record.b=chosen.last?.occurrence;record.mode="Proof"
        let work=OpenWork(record:record,urls:Dictionary(uniqueKeysWithValues:zip(ids,revisions)))
        return try WorkInspector(work:work,library:root,projects:{[]},didKeep:{_,_,_ in},window:bench.window)
    }
    try check(browser.inspect(entries,view:.proof),"both revisions open in Proof")
    try browser.setProofImage(art);settle()
    func choose(_ intents:[Int])throws {
        for (letter,segment) in zip(["A","B"],intents) {
            guard let control=descendants(browser.view,ProofIntentChoice.self).first(where:{$0.accessibilityLabel()=="Rendering intent for "+letter}) else{throw WorkError("Missing the intent for "+letter)}
            control.selectedSegment=segment;_=control.sendAction(control.action,to:control.target)
        }
        settle()
    }
    for (step,intents) in [[1,0],[0,1],[1,0]].enumerated() {
        try choose(intents)
        guard let pair=try browser.keeper().work.record.proofPair else{throw WorkError("The revisions have no comparison.")}
        try check([pair.a.file,pair.b.file]==ids && [pair.a.intent.perceptual,pair.b.intent.perceptual]==intents.map{$0==1},"step \(step): exchanging intents recorded a side under the other revision’s file")
    }
}

private func verifyKeptReadings(_ printer:CatalogProfile,in root:URL)throws {
    let bench=try ProofBench(ProofBench.project("Project",in:root),printers:[printer],in:root),browser=bench.browser
    var sessions=0
    browser.readingsSession={chosen in
        sessions+=1
        var work=try OpenWork.open(chosen.map(\.url))
        work.record.a=work.record.files.first(where:\.isProfile)?.id
        return try WorkInspector(work:work,library:root,projects:{[]},didKeep:{_,_,_ in},window:bench.window)
    }
    try check(browser.inspect([printer],view:.readings),"the profile opens in Readings")
    let started=sessions
    try check(started>0,"Readings opens a check for the profile")
    var installed=printer;installed.installedAt=root.appendingPathComponent("Installed.icc");installed.origin="Renamed"
    browser.show([installed],folders:[]);settle()
    try check(sessions==started,"installing a profile discarded its open check and any readings chosen for it")
    var rebased=installed;rebased.basis=ProfileBasis(illuminant:"D65",observer:"1964_10")
    browser.show([rebased],folders:[]);settle()
    try check(sessions==started+1,"a check survived a change of viewing conditions")
}

private func verifyLightnessSlice(_ printer:CatalogProfile,in root:URL)throws {
    let bench=try ProofBench(ProofBench.project("Project",in:root),printers:[printer],in:root),browser=bench.browser
    try check(browser.inspect([printer],view:.gamut),"the profile opens in Gamut")
    try wait("the gamut slice"){!descendants(browser.view,WorkPlot.self).isEmpty}
    guard let plot=descendants(browser.view,WorkPlot.self).first else{return}
    for (value,shown) in [(50.9,51.0),(50.4,50),(94.5,95)] {
        let slider=NSSlider(value:value,minValue:5,maxValue:95,target:nil,action:nil)
        _=browser.perform(NSSelectorFromString("adjust:"),with:slider)
        try check(plot.lightness==shown && plot.accessibilityLabel()?.contains("L* \(Int(shown)).")==true,"a slider at \(value) draws L* \(plot.lightness) under “\(plot.accessibilityLabel() ?? "")”")
    }
}

private func verifyDetailRename()throws {
    let window=NSWindow(contentRect:NSRect(x:0,y:0,width:300,height:500),styleMask:[.titled],backing:.buffered,defer:true)
    window.isReleasedWhenClosed=false
    let full=ProofCrop(x:0,y:0,width:400,height:200)
    for command in ["Next detail","Previous detail","Unpin Detail","Pinned details"] {
        let stage=ProofStage(count:1,aspect:2,zoom:1,presentation:.init()),details=ProofDetails()
        details.restore([ProofDetailPin(name:"Sky",crop:.init(x:0,y:0,width:20,height:20)),ProofDetailPin(name:"Skin",crop:.init(x:50,y:50,width:20,height:20))])
        details.attach(stage,area:full,width:400,height:200)
        let host=NSView(frame:NSRect(x:0,y:0,width:300,height:500));window.contentView=host;host.addSubview(details.panel)
        details.panel.frame=host.bounds
        details.choose(details.pins[0])
        let buttons=descendants(details.panel,WorkButton.self),list=descendants(details.panel,NSPopUpButton.self).first
        func button(_ name:String)throws->WorkButton {
            guard let found=buttons.first(where:{$0.accessibilityLabel()==name || $0.title==name}) else{throw WorkError("The detail inspector is missing "+name)}
            return found
        }
        func press(_ name:String)throws {let found=try button(name);_=found.sendAction(found.action,to:found.target)}
        let first=details.pins[0].id,second=details.pins[1].id
        try press("Rename detail")
        guard let editor=window.firstResponder as? NSTextView,let name=editor.delegate as? NSTextField else{throw WorkError("Rename did not start editing.")}
        editor.selectAll(nil);editor.insertText("Shadows",replacementRange:editor.selectedRange())
        if command=="Pinned details" {
            list?.selectItem(at:2);_=list?.sendAction(list?.action,to:list?.target)
        }else{try press(command)}
        try check(!name.isEditable && !name.isBezeled && name.currentEditor()==nil,command+" left the detail name in editing")
        if command=="Unpin Detail" {
            try check(details.pins.map(\.id)==[second] && details.pins[0].name=="Skin",command+" renamed or removed another detail")
        }else{
            try check(details.pins.first{$0.id==first}?.name=="Shadows" && details.selectedID==second && name.stringValue=="Skin",
                      command+" lost the typed name · \(details.pins.map(\.name)) · showing \(name.stringValue)")
        }
    }
}

private func verifyOverlayStyle(in root:URL)throws {
    guard let defaults=UserDefaults(suiteName:root.appendingPathComponent("Overlay style").path) else{throw WorkError("Cannot create the overlay preferences.")}
    let first=ProofHighlightInspector(defaults:defaults),undo=UndoManager()
    try check(first.configuration.mode == .allShifts && first.configuration.treatment == .magnitude,"overlays start with every shift by magnitude")
    var flat=first.configuration;flat.treatment = .flat;flat.mode = .outsideGamut
    first.setDisplay(flat,undo:nil)
    let start=first.configuration,colors=[NSColor.red,.green,.blue].map{ProofTint($0.usingColorSpace(.sRGB)!)}
    for tint in colors {first.setTint(tint,undo:undo);settle()}
    try check(first.configuration.tint==colors[2],"the last color of a drag is kept")
    undo.undo();settle()
    try check(first.configuration==start && !undo.canUndo,"one Undo returns to the color before a drag")
    first.setTint(colors[0],undo:undo);settle(1.2)
    first.setTint(colors[1],undo:undo);settle()
    undo.undo();settle()
    try check(first.configuration.tint==colors[0] && undo.canUndo,"a color chosen after a pause has its own Undo")

    let next=ProofOverlayControls(defaults:defaults)
    let style=next.bands.shift
    try check(style.treatment == .flat && style.mode == .outsideGamut && style.tint==colors[0],"a new proof starts with the last overlay style · \(style)")
    // A proof saved before bands could be edited has only its numeric cutoffs
    next.settings=ProofOverlaySettings(customBands:false)
    let legacy=next.bands.shift
    try check(legacy.treatment == .magnitude && legacy.mode == .allShifts && legacy.tint==ProofTint(.magenta),"an earlier proof took on the current overlay style · \(legacy)")
    // Proofs from December 13 have editable bands but no saved style
    for (each,mode) in [(true,ProofHighlightMode.allShifts),(false,.outsideGamut)] {
        next.settings=try JSONDecoder().decode(ProofOverlaySettings.self,from:JSONEncoder().encode(ProofOverlaySettings(eachProof:each)))
        let banded=next.bands.shift
        try check(banded.treatment == .magnitude && banded.mode==mode && banded.tint==ProofTint(.magenta),"a proof saved with bands but no style took on the current overlay style · \(banded)")
    }
    next.restore(nil)
    try check(next.bands.shift==style,"a proof without saved overlay settings lost the last overlay style · \(next.bands.shift)")
    for (key,value) in [("ProofHighlightMode",99 as Any),("ProofHighlightTreatment","flat"),("ProofHighlightTint",Data([1]))] {defaults.set(value,forKey:key)}
    let repaired=ProofOverlayControls(defaults:defaults).bands.shift
    try check(repaired.treatment == .magnitude && repaired.mode == .allShifts && repaired.tint==ProofTint(.magenta),"unreadable overlay preferences changed the defaults · \(repaired)")
}
