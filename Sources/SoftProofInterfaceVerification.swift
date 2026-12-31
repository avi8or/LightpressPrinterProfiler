import AppKit

func verifySoftProofInterface(printer:URL,in output:URL)throws {
    func check(_ condition:Bool,_ message:String)throws {
        guard condition else{throw WorkError("Soft proof interface · "+message)}
    }
    func awaitUI(_ message:String,_ ready:()->Bool)throws {
        let deadline=Date().addingTimeInterval(30)
        while !ready(),Date()<deadline{RunLoop.main.run(until:Date().addingTimeInterval(0.02))}
        try check(ready(),message)
    }
    guard verificationPreferences != nil,let entry=ProfileCatalog.entry(printer,source:.imported,origin:"Verification") else{
        throw WorkError("The proof interface check requires a disposable library and printer profile.")
    }
    let savedBands=ProofBands.load()
    ProofBands.defaults.save();defer{savedBands.save()}
    let browser=ProfileBrowser(),inspector=ContextInspector()
    let window=NSWindow(contentRect:NSRect(x:0,y:0,width:1152,height:790),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
    window.isReleasedWhenClosed=false;window.title="Print proof"
    defer{window.close()}
    let container=NSView(),pane=inspector.view
    window.contentView=container
    for view in [browser.view,pane]{view.translatesAutoresizingMaskIntoConstraints=false;container.addSubview(view)}
    NSLayoutConstraint.activate([
        browser.view.leadingAnchor.constraint(equalTo:container.leadingAnchor),browser.view.topAnchor.constraint(equalTo:container.topAnchor),
        browser.view.bottomAnchor.constraint(equalTo:container.bottomAnchor),browser.view.trailingAnchor.constraint(equalTo:pane.leadingAnchor),
        pane.topAnchor.constraint(equalTo:container.topAnchor),pane.bottomAnchor.constraint(equalTo:container.bottomAnchor),
        pane.trailingAnchor.constraint(equalTo:container.trailingAnchor),pane.widthAnchor.constraint(equalToConstant:236)])
    inspector.setTabs(["Compare","Files"]);inspector.populate={ [weak browser] inspector,files in browser?.inspect(inspector,files:files) }
    browser.selectionChanged={ [weak inspector] in inspector?.refresh() }
    var sampledTargets=[ProofSampleTargetDraft]()
    browser.createTargetFromSamples={sampledTargets.append($0)}
    browser.show([entry],folders:[])
    try check(browser.inspect([printer],view:.proof),"A printer profile opens in Proof.")
    try focusVerificationWindow(window)
    window.layoutIfNeeded()
    func control<T:NSView>(_ type:T.Type,_ name:String,in root:NSView=container)throws->T {
        guard let found=descendants(root,type).first(where:{$0.accessibilityLabel()==name}) else{
            try? captureWindow(window,to:output.appendingPathComponent("proof-control-failure.png"))
            let available=descendants(root,type).compactMap{$0.accessibilityLabel()}.joined(separator:", ")
            throw WorkError("Missing native proof control · "+name+" · available: "+available)
        }
        return found
    }
    func press(_ name:String,in root:NSView=container)throws {
        if let sheet=descendants(root,NSPopUpButton.self).first(where:{$0.accessibilityLabel()=="Proof layout"}),let item=sheet.menu?.items.dropFirst().first(where:{$0.title==name}){
            _=NSApp.sendAction(item.action!,to:item.target,from:item);window.layoutIfNeeded();return
        }
        guard let button=descendants(root,NSButton.self).first(where:{$0.title==name}) else{throw WorkError("Missing native proof button · "+name)}
        button.performClick(nil);window.layoutIfNeeded()
    }
    func choose(_ name:String,_ index:Int)throws {
        if name=="Proof layout" {try press(ProofLayout(rawValue:index)!.title);return}
        if name=="Selected proof for inspection and printing" {
            (try control(NSButton.self,index==0 ? "Focus proof A":"Focus proof B")).performClick(nil);window.layoutIfNeeded();return
        }
        if name=="Proof tool" {
            let tool=ProofTool.allCases[index]
            try control(NSButton.self,tool == .pan ? "Pan":tool.rawValue).performClick(nil)
            window.layoutIfNeeded();return
        }
        if name.hasPrefix("Rendering intent for "),let letter=name.last {
            try control(NSButton.self,(index==0 ? "Relative":"Perceptual")+" for "+String(letter)).performClick(nil)
            window.layoutIfNeeded();return
        }
        let control=try control(NSSegmentedControl.self,name)
        control.selectedSegment=index;_=control.sendAction(control.action,to:control.target);window.layoutIfNeeded()
    }
    func image()throws->ProofImageView{
        guard let image=descendants(browser.view,ProofImageView.self).first else{throw WorkError("Missing native proof canvas.")}
        return image
    }
    func previewData()throws->Data {
        guard let shown=try image().image?.cgImage(forProposedRect:nil,context:nil,hints:nil),
              let data=shown.dataProvider?.data else{throw WorkError("Cannot inspect the current proof pixels.")}
        return data as Data
    }
    func measured(_ image:ProofImageView)->MeasuredProofViewport{
        window.layoutIfNeeded()
        var value=MeasuredProofViewport(image),stableSince=Date()
        let deadline=Date().addingTimeInterval(1)
        while Date().timeIntervalSince(stableSince)<0.08 && Date()<deadline{
            RunLoop.main.run(until:Date().addingTimeInterval(0.02));window.layoutIfNeeded()
            let next=MeasuredProofViewport(image)
            if !value.matches(next){stableSince=Date()}
            value=next
        }
        return value
    }
    func key(_ code:UInt16,text:String,down:Bool,on canvas:ProofImageView)throws {
        guard let event=NSEvent.keyEvent(with:down ? .keyDown:.keyUp,location:.zero,modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,
                                         context:nil,characters:text,charactersIgnoringModifiers:text,isARepeat:false,keyCode:code) else{throw WorkError("Cannot form a proof keyboard event.")}
        if down{canvas.keyDown(with:event)}else{canvas.keyUp(with:event)}
    }
    func verifySelection()throws {
        let id=UUID(),folder=output.appendingPathComponent("Proof selections")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try JSONEncoder().encode(ProfileProject(id:id,unfiled:true)).write(to:folder.appendingPathComponent("project.json"))
        guard let other=ProfileCatalog.entry(URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/Generic CMYK Profile.icc"),source:.colorSync,origin:"Verification") else{throw WorkError("Missing CMYK proof fixture.")}
        func saved(_ layout:ProofLayout,_ pair:[CatalogProfile],_ message:String)throws {
            try browser.flushProofWrites()
            let snapshot=try ProofScopeArchive.open(folder)
            try check(snapshot?.presentation.layout==layout && snapshot?.sides.compactMap{$0.asset?.digest}==pair.map(\.digest),message)
        }
        browser.show([entry,other],folders:[])
        let workspace=ProofWorkspace(id,folder)
        browser.setProofScope(workspace)
        try check(browser.inspect([entry,other],view:.gamut),"Both profiles are available.")
        try choose("Inspect view",ProfileBrowser.ViewMode.proof.rawValue)
        try saved(.pair,[entry,other],"Entering Proof saves the two profiles in display order.")
        guard let row=browser.profiles.firstIndex(where:{$0.identity==entry.identity}) else{throw WorkError("Missing printer row.")}
        browser.table.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false)
        try saved(.single,[entry,entry],"Selecting one row replaces the saved pair before the next layout pass.")
        browser.table.deselectAll(nil)
        try saved(.single,[entry,entry],"An empty selection preserves the last proof.")
        try check(browser.inspect([other],view:.gamut),"The other gamut opens.")
        try saved(.single,[entry,entry],"Browsing gamuts preserves the last proof.")
        let reopened=ProfileBrowser()
        reopened.show([entry,other],folders:[]);reopened.setProofScope(workspace)
        try check(reopened.selected.map(\.digest)==[entry.digest],"A fresh browser restores only the last proof profile.")
        try check(browser.inspect([other],view:.proof),"The selected profile opens directly in Proof.")
        try saved(.single,[other,other],"Opening a profile directly in Proof saves the displayed profile.")
        browser.show([entry],folders:[])
        print("Verified proof selection on activation, row change, deselection, gamut browsing, reopen and direct inspection.")
    }
    try verifySelection()
    let scope=UUID(),project=output.appendingPathComponent("Proof workspace "+scope.uuidString)
    try FileManager.default.createDirectory(at:project,withIntermediateDirectories:true)
    try JSONEncoder().encode(ProfileProject(id:scope,unfiled:true)).write(to:project.appendingPathComponent("project.json"))
    browser.setProofScope(ProofWorkspace(scope,project))
    try check(browser.selected.isEmpty,"A blank project starts without the previous workspace’s printer.")
    try check(browser.inspect([printer],view:.proof),"The printer can be selected in the new project.")
    let artwork=output.appendingPathComponent("Tonal study.tif")
    try ProofPixels.reference(at:artwork);try browser.setProofImage(artwork)
    try check(inspector.tabTitles == ["Image","Selection","Profiles"] && browser.proofInspector.tab == .image,
              "Opening artwork selects the image analysis inspector.")
    try choose("Proof tool",ProofTool.allCases.firstIndex(of:.line)!)
    let countField=try control(LiveTextField.self,"Samples along a line")
    try check(countField.isDescendant(of:browser.view) && !countField.isDescendant(of:pane),"Source drawing controls are on the proof canvas.")
    try check(window.makeFirstResponder(countField),"Sample count accepts keyboard focus.")
    countField.selectText(nil)
    guard let fieldEditor=countField.currentEditor() as? NSTextView else{throw WorkError("Sample count has no field editor.")}
    fieldEditor.insertText("128",replacementRange:fieldEditor.selectedRange());window.makeFirstResponder(nil)
    let raster=try image()
    func mouse(_ type:NSEvent.EventType,_ x:CGFloat,_ y:CGFloat)->NSEvent {
        NSEvent.mouseEvent(with:type,location:raster.convert(NSPoint(x:raster.bounds.width*x,y:raster.bounds.height*y),to:nil),
                           modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
    }
    raster.mouseDown(with:mouse(.leftMouseDown,0.12,0.17))
    raster.mouseDragged(with:mouse(.leftMouseDragged,0.88,0.83))
    raster.mouseUp(with:mouse(.leftMouseUp,0.88,0.83))
    try awaitUI("The canvas loads 128 samples typed in the count field."){browser.sampleModel.canMake && browser.sampleModel.entries.count==128}
    browser.sampleModel.make()
    try check(sampledTargets.count==1 && sampledTargets.first?.rgb.count==128,"One samples-only target receives the 128 full-resolution pixel values.")
    try captureWindow(window,to:output.appendingPathComponent("proof.png"))
    try browser.flushProofWrites()
    guard let archive=try ProofScopeArchive.open(project),let asset=archive.source.asset else{throw WorkError("Source proof workspace was not archived.")}
    let archived=try asset.url(in:ProofScopeArchive.folder(project))
    try check(archive.source.marks.count==1 && archive.sides.allSatisfy{$0.intent == .perceptual} && archived != artwork && FileManager.default.fileExists(atPath:archived.path),"Portable proof preserves drawings, matched side settings, and its own copy of the artwork.")
    let damagedFolder=output.appendingPathComponent("Invalid proof "+scope.uuidString)
    var damaged=archive
    damaged.source.asset?.input=artwork
    for i in damaged.sides.indices {damaged.sides[i].asset?.input=printer}
    let linkedProject=output.appendingPathComponent("Linked proof "+scope.uuidString),outside=output.appendingPathComponent("Sibling "+scope.uuidString)
    for dir in [linkedProject,outside]{try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)}
    try FileManager.default.createSymbolicLink(at:ProofScopeArchive.folder(linkedProject),withDestinationURL:outside)
    do {try damaged.write(linkedProject);throw WorkError("Accepted a link outside the project.")}
    catch let error as WorkError where error.message.contains("regular file inside the project") {
        try check(try FileManager.default.contentsOfDirectory(atPath:outside.path).isEmpty,"Portable assets cannot be written through an external link.")
    }
    let origin=ProofPoint(x:0,y:0)
    let broken=ProofScopeArchive.folder(damagedFolder)
    try FileManager.default.createDirectory(at:broken,withIntermediateDirectories:true)
    for mark in [ProofMark(kind:.line,from:origin,to:.init(x:Int.max,y:1),count:2),ProofMark(kind:.area,from:origin,to:.init(x:1,y:1),count:Int.max)]{
        damaged.source = .init(asset:nil,crop:nil,pins:[],marks:[mark],selectedPin:nil,selectedMark:0,assignedSRGB:false,framing:nil)
        try JSONEncoder().encode(damaged).write(to:broken.appendingPathComponent("Workspace.json"),options:.atomic)
        do{_=try ProofScopeArchive.open(damagedFolder);throw WorkError("Damaged proof geometry was accepted.")}
        catch{try check(error.localizedDescription.contains("invalid endpoints or sample count"),"Damaged geometry is rejected before evaluating any of its pixels.")}
    }
    do {
        let restored=ProfileBrowser(),freshInspector=ContextInspector()
        restored.setProofScope(ProofWorkspace(scope,project))
        restored.createTargetFromSamples={_ in}
        restored.inspect(freshInspector,files:false)
        try awaitUI("Fresh project restores its source swatches from its own archived artwork and ICC."){restored.sampleModel.entries.count==128}
        try check(restored.sampleModel.entries.map{$0.channels.map(Double.init)}==sampledTargets.first?.rgb,"Restored original pixel values match the target before reopening.")
        let workspaceBrowser=ProfileBrowser()
        try workspaceBrowser.setProofImage(artwork)
        workspaceBrowser.pin(at:.init(x:0.1,y:0.1));workspaceBrowser.setProofScope(ProofWorkspace(scope,project))
        try check(workspaceBrowser.marks==archive.source.marks && workspaceBrowser.pins==archive.source.pins,"Opening the workspace without a project restores saved drawings.")
    }
    browser.overlayControls.choose(.difference);try choose("Proof view",2)
    func zeroShare(_ side:Int)->Bool {
        guard let map=browser.analysisMap(side),browser.overlayControls.available else{return false}
        return browser.highlightControls.shown(map,side:side)==0 && browser.overlayControls.result.components(separatedBy:" · ").contains(ProofOverlayControls.share(0))
    }
    try awaitUI("Identical profiles and settings have a zero A–B difference."){zeroShare(0)}
    let shared=descendants(browser.view,ProofShiftRuler.self)
    try check(shared.count==1 && shared[0].unit=="ΔE*ab" && browser.overlayControls.threshold==2,"A–B has one shared colored bar in the original units.")
    browser.overlayControls.choose(.roundTrip,source:.b)
    try check(descendants(browser.view,ProofShiftRuler.self).map(\.side)==[1] && browser.overlayControls.threshold==3,"Transform error has one colored bar for its source.")
    browser.overlayControls.choose(.flags)
    try check(descendants(browser.view,ProofShiftRuler.self).isEmpty,"Gamut Analysis uses binary flags.")
    browser.overlayControls.choose(.shift)
    try awaitUI("A source-to-print shift has a ΔE00 legend."){browser.overlayControls.available && browser.overlayControls.result.contains("ΔE00")}
    guard let threshold=descendants(browser.view,ProofShiftRuler.self).first else{throw WorkError("Missing colored shift cutoff.")}
    try check(threshold.isDescendant(of:browser.view) && !threshold.isDescendant(of:pane),"The cutoff is on the canvas.")
    let marked=try previewData(),startingValue=threshold.bands
    threshold.onApply?(ProofBands(starts:[1,2.5,97.25,99],colors:startingValue.colors)!,2)
    try check(browser.overlayControls.threshold==97.25 && zeroShare(threshold.side) && (try previewData()) != marked,"An exact cutoff above 10 updates both the highlighted image and the affected fraction.")
    threshold.onApply?(startingValue,2)
    window.layoutIfNeeded()
    try captureWindow(window,to:output.appendingPathComponent("gamut.png"))
    let roomy=window.frame
    window.setContentSize(NSSize(width:770,height:630));window.layoutIfNeeded()
    try awaitUI("Colored ruler stays on the compact canvas."){
        let bounds=threshold.convert(threshold.bounds,to:browser.view)
        return browser.view.bounds.contains(bounds) && !threshold.visibleRect.isEmpty
    }
    guard let tools=descendants(browser.view,ProofToolRow.self).first else{throw WorkError("Missing Line tools.")}
    let frames=tools.subviews.filter{!$0.isHidden}.map(\.frame)
    for (i,frame) in frames.enumerated() {
        try check(tools.bounds.contains(frame) && !frames.prefix(i).contains(where:{$0.intersects(frame)}),
                  "Compact Line toolbar has room for the count, commands and zoom. \(frames)")
    }
    try check(try image().visibleRect.height>=72,"The compact proof retains a usable artwork viewport.")
    try captureWindow(window,to:output.appendingPathComponent("proof-compact.png"))
    window.setFrame(roomy,display:true);window.layoutIfNeeded()
    try check(sampledTargets.count==1,"Changing views must not redeliver the first target.")
    browser.sampleModel.make()
    try awaitUI("The overlay delivers a new target."){sampledTargets.count>=2}
    try check(sampledTargets.count==2 && sampledTargets.last?.rgb==sampledTargets.first?.rgb,"The overlay delivers exactly one target with the original source values.")
    try choose("Proof view",1);try choose("Proof tool",0)
    browser.sampleModel.remove()
    try check(descendants(browser.view,ProofImageView.self).count==1 && (try image()).accessibilityLabel()?.hasPrefix("Print proof")==true,"A single profile starts with one clean proof.")
    try captureWindow(window,to:output.appendingPathComponent("soft-proof-single.png"))
    let zoom=try control(NSPopUpButton.self,"Proof zoom"),magnify=zoom.menu!.item(withTitle:"1.5× Fit")!
    _=NSApp.sendAction(magnify.action!,to:magnify.target,from:magnify);window.layoutIfNeeded()
    var canvas=try image()
    try key(124,text:"",down:true,on:canvas)
    let before=measured(canvas)
    try choose("Proof view",0)
    try check(try before.matches(measured(image())),"Original preserves the visible crop.")
    try choose("Proof view",2)
    try awaitUI("The preview has computed its warning map."){browser.highlightMap(at:0) != nil}
    try check(sampledTargets.count==2,"A deferred overlay update must not deliver another target.")
    canvas=try image()
    let after=measured(canvas)
    try check(before.matches(after),"Color Analysis preserves framing. Before \(before), after \(after).")
    try key(49,text:" ",down:true,on:canvas)
    try check(canvas.accessibilityLabel()?.hasPrefix("Original")==true,"Space shows Original.")
    try key(49,text:" ",down:false,on:canvas)
    try check(canvas.accessibilityLabel()?.hasPrefix("Color Analysis")==true && before.matches(MeasuredProofViewport(canvas)),"Releasing Space restores the warning and framing.")
    let highlightedPixels=try previewData()
    try key(4,text:"h",down:true,on:canvas)
    try check(canvas.accessibilityLabel()?.hasPrefix("Print proof")==true,"Holding H hides the analysis overlay.")
    try key(4,text:"h",down:false,on:canvas)
    try check(try previewData()==highlightedPixels && before.matches(MeasuredProofViewport(canvas)),"Releasing H restores the same highlighted pixels and framing.")
    try key(36,text:"\r",down:true,on:canvas)
    let readout=try control(NSTextField.self,"Color under the pointer")
    try check(readout.stringValue.contains("ΔE00") && readout.stringValue.contains("Predicted color shift"),"Keyboard inspection identifies the local displacement for the selected overlay.")
    try captureWindow(window,to:output.appendingPathComponent("soft-proof-highlights.png"))
    browser.overlayControls.choose(.shift)
    try awaitUI("The color bar is visible below the proof.") {
        guard let ruler=descendants(browser.view,ProofShiftRuler.self).first else{return false}
        guard let stage=descendants(browser.view,ProofStage.self).first else{return false}
        return ruler.visibleRect.height >= 58 && ruler.bounds.width > 300 &&
            ruler.convert(ruler.bounds,to:nil).maxY <= stage.convert(stage.bounds,to:nil).minY
    }
    try captureWindow(window,to:output.appendingPathComponent("proof-bands.png"))
    // Compare framing after expansion because opening the editor changes the available height
    let expanded=measured(canvas)
    guard let small=descendants(browser.view,ProofShiftRuler.self).first else{throw WorkError("The Small band is missing.")}
    small.onIsolate?(0)
    try check(descendants(browser.view,NSTextField.self).contains{$0.stringValue.hasPrefix("Only Small")},"The canvas names the isolated band.")
    small.onClear?()
    var config=browser.highlightControls.configuration
    config.treatment = .flat;browser.highlightControls.setDisplay(config,undo:nil)
    try check(browser.highlightControls.configuration.treatment == .flat,"Flat overlays retain their paint choice.")
    config.treatment = .magnitude;browser.highlightControls.setDisplay(config,undo:nil)
    try press("Edit A bands…")
    try awaitUI("Edit A bands… opens a sheet."){window.attachedSheet != nil}
    guard let sheet=window.attachedSheet,let form=sheet.contentView,let apply=descendants(form,NSButton.self).first(where:{$0.title=="Apply"}) else{throw WorkError("Missing band editor.")}
    try check(descendants(form,NSButton.self).contains{$0.title=="Add divider"},"The band editor names the divider you can add.")
    let start=try control(LiveTextField.self,"Medium band start in ΔE00",in:form)
    let tint=try control(NSColorWell.self,"Medium band color",in:form)
    try captureWindow(sheet,to:output.appendingPathComponent("soft-proof-band-editor.png"))
    start.stringValue="10";start.changed?(start.stringValue)
    try check(!apply.isEnabled,"A boundary above the next band cannot be applied.")
    try check(start.accessibilityHelp()?.contains("Medium must start")==true && (start.layer?.borderWidth ?? 0)>0 &&
              descendants(form,NSButton.self).contains{$0.title=="Show Field" && !$0.isHidden},
              "The invalid boundary lacks its own rule or focus action.")
    let hex=try control(LiveTextField.self,"Very large band sRGB hex color",in:form),priorHex=hex.stringValue
    hex.stringValue="#12";hex.changed?(hex.stringValue)
    try check(!apply.isEnabled && hex.accessibilityHelp()?.contains("Very large needs six sRGB hex digits")==true,"The hex error omitted the band.")
    hex.stringValue=priorHex;hex.changed?(hex.stringValue)
    try check(!apply.isEnabled && hex.accessibilityHelp()==nil,"Correcting the hex value also cleared an invalid divider.")
    start.stringValue="3";start.changed?(start.stringValue);tint.color=NSColor(srgbRed:0.2,green:0.4,blue:0.6,alpha:1)
    try check(apply.isEnabled,"A valid edited band enables Apply.")
    apply.performClick(nil)
    try awaitUI("Band edits commit."){window.attachedSheet==nil && browser.highlightControls.bands.starts[1]==3}
    let edited=ProofBands.load()
    try check(abs(edited.colors[1].blueComponent-0.6)<0.001 && edited.starts[1]==3 && expanded.matches(measured(canvas)),"Both tint and threshold persist and the canvas stays in place.")
    try press("Compare A and B")
    try check(descendants(browser.view,ProofImageView.self).count==2,"Comparing intents opens both panes.")
    try awaitUI("Both intents have preview measurements."){browser.highlightMap(at:0) != nil && browser.highlightMap(at:1) != nil}
    window.layoutIfNeeded()
    let tracks=descendants(browser.view,ProofShiftRuler.self)
    try check(tracks.map(\.side)==[0,1] && tracks.allSatisfy{$0.visibleRect.height>=58 && $0.bounds.width>160},
              "A and B each have a visible colored band bar.")
    try captureWindow(window,to:output.appendingPathComponent("proof-paired-bands.png"))
    let bar=tracks[1]
    func dividerEvent(_ type:NSEvent.EventType,_ value:CGFloat)->NSEvent {
        let point=bar.convert(NSPoint(x:bar.bounds.width*value/15,y:bar.bounds.maxY-18),to:nil)
        return NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,
                                  context:nil,eventNumber:0,clickCount:1,pressure:1)!
    }
    let startDrag=dividerEvent(.leftMouseDown,5)
    try check(container.hitTest(container.superview!.convert(startDrag.locationInWindow,from:nil)) === bar,
              "The divider is directly clickable without opening another control.")
    bar.mouseDown(with:startDrag)
    bar.mouseDragged(with:dividerEvent(.leftMouseDragged,6))
    try awaitUI("Dragging B previews both linked cutoffs without writing preferences.") {
        tracks[0].bands.starts[2]==6 && browser.overlayControls.shiftCutoff(for:1)==6 && ProofBands.load().starts[2]==5
    }
    bar.mouseDragged(with:dividerEvent(.leftMouseDragged,7))
    bar.mouseUp(with:dividerEvent(.leftMouseUp,7))
    try check(tracks.allSatisfy{$0.bands.starts[2]==7} && ProofBands.load().starts[2]==7,
              "One continuous drag commits the final threshold once.")
    bar.mouseDown(with:dividerEvent(.leftMouseDown,7))
    bar.mouseDragged(with:dividerEvent(.leftMouseDragged,5))
    bar.mouseUp(with:dividerEvent(.leftMouseUp,5))
    try check(browser.overlayControls.shiftCutoff(for:0)==5,"Dragging back restores the original cutoff.")
    try choose("Selected proof for inspection and printing",1)
    try press("Inspect")
    try check(browser.highlightSide==1 && browser.proofInspector.tab == .selection && browser.details.selection != nil && browser.details.pins.isEmpty,
              "Inspect follows the B header without changing the print side or pinning the detail.")
    try press("Return to Image",in:pane)
    try check(browser.proofInspector.tab == .image && browser.details.selection == nil,"Returning to Image clears the temporary detail.")
    try choose("Selected proof for inspection and printing",0)
    try choose("Proof layout",ProofLayout.overlay.rawValue)
    try choose("Selected proof for inspection and printing",1)
    try check(browser.visibleProofSides==[1] && (try image()).overlayImage==nil,"Color Analysis in Overlay isolates selected proof B.")
    try check(descendants(browser.view,ProofShiftRuler.self).map(\.side)==[1],"The isolated proof and its band editor both switch to B.")
    try choose("Proof view",1)
    try check(try image().overlayImage != nil,"Returning to Print proof restores the blend.")
    try choose("Proof layout",ProofLayout.single.rawValue)
    try check(browser.visibleProofSides==[1],"Single proof retains selected proof B.")
    try press("Return to comparison")
    try check(try control(NSButton.self,"Focus proof B").accessibilityValue() as? String=="Selected","The restored pair keeps B selected for printing.")
    browser.comparisonWorkspaceActive=true
    try choose("Rendering intent for B",0)
    browser.showProofComparison(entry,entry)
    try check(try control(ProofIntentChoice.self,"Rendering intent for A").selectedSegment==1 && control(ProofIntentChoice.self,"Rendering intent for B").selectedSegment==0,
              "Returning to the same ICC pair in Compare retains both deliberately selected intents.")
    try captureWindow(window,to:output.appendingPathComponent("proof-pair.png"))
    try awaitUI("Both profiles finish measuring after switching intents."){browser.highlightMap(at:0) != nil && browser.highlightMap(at:1) != nil}
    window.layoutIfNeeded()
    try captureWindow(window,to:output.appendingPathComponent("proof-ready.png"))
    print("Verified single proof, keyboard image inspection and peek, stable framing, editable warning preferences, paired intents and overlay selection.")
}
