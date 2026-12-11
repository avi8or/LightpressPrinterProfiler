import AppKit

/// Exercises the same proof controls used in the workspace, at the inspector's minimum width.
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
    var sampledTarget:ProofSampleTargetDraft?
    browser.createTargetFromSamples={sampledTarget=$0}
    browser.show([entry],folders:[])
    try check(browser.inspect([printer],view:.proof),"A printer profile opens in Proof.")
    try focusVerificationWindow(window)
    window.layoutIfNeeded()
    func control<T:NSView>(_ type:T.Type,_ name:String,in root:NSView=container)throws->T {
        if name.hasPrefix("Rendering intent for "),let letter=name.last {
            let settings=try control(ProofOptionsButton.self,"Proof settings for "+String(letter),in:root)
            if settings.openContent==nil{
                window.layoutIfNeeded();settings.performClick(nil)
                try awaitUI("The settings popover opens for proof "+String(letter)){settings.openContent != nil}
            }
            if let options=settings.openContent,let field=descendants(options,type).first(where:{$0.accessibilityLabel()==name}) {return field}
        }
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
            let picker=try control(NSPopUpButton.self,name);picker.selectItem(at:index);_=picker.sendAction(picker.action,to:picker.target);window.layoutIfNeeded();return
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
    let scope=UUID(),project=output.appendingPathComponent("Proof workspace "+scope.uuidString)
    try FileManager.default.createDirectory(at:project,withIntermediateDirectories:true)
    browser.setProofScope(scope,folder:project)
    let artwork=output.appendingPathComponent("Tonal study.tif")
    try ProofPixels.reference(at:artwork);try browser.setProofImage(artwork)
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
    let nativeReference=sampledTarget
    try check(nativeReference?.rgb.count==128,"The samples-only target receives the 128 full-resolution pixel values.")
    try captureWindow(window,to:output.appendingPathComponent("proof.png"))
    try browser.flushProofWrites()
    guard let archive=try ProofScopeArchive.open(project),let asset=archive.source.asset else{throw WorkError("Source proof workspace was not archived.")}
    let archived=try asset.url(in:ProofScopeArchive.folder(project))
    try check(archive.source.marks.count==1 && archive.sides.allSatisfy{$0.intent == .perceptual} && archived != artwork && FileManager.default.fileExists(atPath:archived.path),"Portable proof preserves drawings, matched side settings, and its own copy of the artwork.")
    let damagedFolder=output.appendingPathComponent("Invalid proof "+scope.uuidString)
    var damaged=archive
    let linkedProject=output.appendingPathComponent("Linked proof "+scope.uuidString),outside=output.appendingPathComponent("Sibling "+scope.uuidString)
    for dir in [linkedProject,outside]{try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)}
    try FileManager.default.createSymbolicLink(at:ProofScopeArchive.folder(linkedProject),withDestinationURL:outside)
    do {try damaged.write(linkedProject);throw WorkError("Accepted a link outside the project.")}
    catch {try check(error.localizedDescription.contains("Cannot save proof assets outside the project"),"Portable assets cannot be written through an external link.")}
    let origin=ProofPoint(x:0,y:0)
    for mark in [ProofMark(kind:.line,from:origin,to:.init(x:Int.max,y:1),count:2),ProofMark(kind:.area,from:origin,to:.init(x:1,y:1),count:Int.max)]{
        damaged.source = .init(asset:nil,crop:nil,pins:[],marks:[mark],selectedPin:nil,selectedMark:0,assignedSRGB:false,framing:nil)
        try damaged.write(damagedFolder)
        do{_=try ProofScopeArchive.open(damagedFolder);throw WorkError("Damaged proof geometry was accepted.")}
        catch{try check(error.localizedDescription.contains("invalid endpoints or sample count"),"Damaged geometry is rejected before evaluating any of its pixels.")}
    }
    do {
        let restored=ProfileBrowser(),freshInspector=ContextInspector()
        restored.setProofScope(scope,folder:project)
        restored.createTargetFromSamples={_ in}
        restored.inspect(freshInspector,files:false)
        try awaitUI("Fresh project restores its source swatches from its own archived artwork and ICC."){restored.sampleModel.entries.count==128}
        try check(restored.sampleModel.entries.map{$0.channels.map(Double.init)}==nativeReference?.rgb,"Restored original pixel values match the target before reopening.")
        let standalone=ProfileBrowser()
        try standalone.setProofImage(artwork)
        standalone.pin(at:.init(x:0.1,y:0.1));standalone.setProofScope(nil,folder:project)
        try check(standalone.marks==archive.source.marks && standalone.pins==archive.source.pins,"First standalone attachment restores the existing on-disk drawings.")
    }
    browser.overlayControls.choose(.difference);try choose("Proof view",2)
    try awaitUI("Identical profiles and settings have a zero A–B difference."){browser.overlayControls.result.contains("0.0%") && browser.overlayControls.available}
    browser.overlayControls.choose(.shift)
    try awaitUI("A source-to-print shift has a ΔE00 legend."){browser.overlayControls.available && browser.overlayControls.result.contains("ΔE00")}
    let threshold=try control(NSTextField.self,"Overlay threshold value")
    try check(threshold.isDescendant(of:browser.view) && !threshold.isDescendant(of:pane),"The numeric cutoff is on the canvas.")
    let marked=try previewData(),startingValue=browser.overlayControls.threshold
    func typeThreshold(_ text:String)throws{
        try check(window.makeFirstResponder(threshold),"Threshold takes keyboard focus.")
        threshold.selectText(nil)
        guard let editor=threshold.currentEditor() as? NSTextView else{throw WorkError("Missing threshold field editor.")}
        editor.insertText(text,replacementRange:editor.selectedRange());window.makeFirstResponder(nil);window.layoutIfNeeded()
    }
    try typeThreshold("97.25")
    try check(browser.overlayControls.threshold==97.25 && browser.overlayControls.result.contains("0.0%") && (try previewData()) != marked,"A typed cutoff above 10 updates both the highlighted image and the affected fraction.")
    try typeThreshold(startingValue.formatted())
    try captureWindow(window,to:output.appendingPathComponent("gamut.png"))
    let roomy=window.frame
    window.setContentSize(NSSize(width:770,height:630));window.layoutIfNeeded()
    try awaitUI("Numeric control stays on the compact canvas."){
        let bounds=threshold.convert(threshold.bounds,to:browser.view)
        return browser.view.bounds.contains(bounds) && !threshold.visibleRect.isEmpty
    }
    try check(try image().visibleRect.height>=72,"The compact proof retains a usable artwork viewport.")
    try captureWindow(window,to:output.appendingPathComponent("proof-compact.png"))
    window.setFrame(roomy,display:true);window.layoutIfNeeded()
    browser.sampleModel.make()
    try check(sampledTarget?.rgb==nativeReference?.rgb,"Overlay analysis preserves the target’s source values.")
    try choose("Proof view",1);try choose("Proof tool",0)
    browser.sampleModel.remove()
    try check(descendants(browser.view,ProofImageView.self).count==1 && (try image()).accessibilityLabel()?.hasPrefix("Print proof")==true,"A single profile starts with one clean proof.")
    try captureWindow(window,to:output.appendingPathComponent("soft-proof-single.png"))
    let zoom=try control(NSPopUpButton.self,"Proof zoom"),magnify=zoom.menu!.item(withTitle:"150%")!
    _=NSApp.sendAction(magnify.action!,to:magnify.target,from:magnify);window.layoutIfNeeded()
    var canvas=try image()
    try key(124,text:"",down:true,on:canvas)
    let before=measured(canvas)
    try choose("Proof view",0)
    try check(try before.matches(measured(image())),"Original preserves the visible crop.")
    try choose("Proof view",2)
    try awaitUI("The preview has computed its warning map."){browser.highlightMap(at:0) != nil}
    canvas=try image()
    let after=measured(canvas)
    try check(before.matches(after),"Highlights preserves framing. Before \(before), after \(after).")
    try key(49,text:" ",down:true,on:canvas)
    try check(canvas.accessibilityLabel()?.hasPrefix("Original")==true,"Space shows Original.")
    try key(49,text:" ",down:false,on:canvas)
    try check(canvas.accessibilityLabel()?.hasPrefix("Highlights")==true && before.matches(MeasuredProofViewport(canvas)),"Releasing Space restores the warning and framing.")
    try key(36,text:"\r",down:true,on:canvas)
    let readout=try control(NSTextField.self,"Color under the pointer")
    try check(readout.stringValue.contains("ΔE00") && readout.stringValue.contains("Predicted color shift"),"Keyboard inspection identifies the local displacement for the selected overlay.")
    try captureWindow(window,to:output.appendingPathComponent("soft-proof-highlights.png"))
    browser.overlayControls.choose(.shift);browser.overlayControls.customBands=true;browser.overlayControls.changed()
    guard let small=descendants(browser.view,NSButton.self).first(where:{$0.accessibilityLabel()?.hasPrefix("Show only this band: Small,")==true}) else{throw WorkError("The Small band is missing.")}
    small.performClick(nil)
    try check(descendants(browser.view,NSTextField.self).contains{$0.stringValue.hasPrefix("Only Small")},"The canvas names the isolated band.")
    small.performClick(nil)
    try choose("Highlight style",1)
    try check(!(try control(NSColorWell.self,"Flat highlight color")).isHiddenOrHasHiddenAncestor,"Flat highlights expose the current paint color.")
    try choose("Highlight style",0)
    try press("Edit bands…")
    try awaitUI("Edit bands opens a sheet."){window.attachedSheet != nil}
    guard let sheet=window.attachedSheet,let form=sheet.contentView,let apply=descendants(form,NSButton.self).first(where:{$0.title=="Apply"}) else{throw WorkError("Missing edit bands form.")}
    let start=try control(LiveTextField.self,"Medium starts at, ΔE00",in:form)
    let tint=try control(NSColorWell.self,"Medium band color",in:form)
    try captureWindow(sheet,to:output.appendingPathComponent("soft-proof-band-editor.png"))
    start.stringValue="10";start.changed?(start.stringValue)
    try check(!apply.isEnabled,"A boundary above the next band cannot be applied.")
    start.stringValue="3";start.changed?(start.stringValue);tint.color=NSColor(srgbRed:0.2,green:0.4,blue:0.6,alpha:1)
    try check(apply.isEnabled,"A valid edited band enables Apply.")
    apply.performClick(nil)
    try awaitUI("Band edits commit."){window.attachedSheet==nil && browser.highlightControls.bands.starts[1]==3}
    let edited=ProofBands.load()
    try check(abs(edited.colors[1].blueComponent-0.6)<0.001 && edited.starts[1]==3 && before.matches(MeasuredProofViewport(canvas)),"Both tint and threshold persist and the canvas stays in place.")
    try press("Compare A and B")
    try check(descendants(browser.view,ProofImageView.self).count==2,"Comparing intents opens both panes.")
    try awaitUI("Both intents have preview measurements."){browser.highlightMap(at:0) != nil && browser.highlightMap(at:1) != nil}
    try choose("Proof layout",ProofLayout.overlay.rawValue)
    try choose("Selected proof for inspection and printing",1)
    try check(browser.visibleProofSides==[1] && (try image()).overlayImage==nil,"Overlay highlights isolate selected proof B.")
    try choose("Proof view",1)
    try check(try image().overlayImage != nil,"Returning to Print proof restores the blend.")
    try choose("Proof layout",ProofLayout.single.rawValue)
    try check(browser.visibleProofSides==[1],"Single proof retains selected proof B.")
    try press("Return to comparison")
    try check(try control(NSButton.self,"Focus proof B").accessibilityValue() as? String=="Selected","The restored pair keeps B selected for printing.")
    browser.comparisonWorkspaceActive=true
    try choose("Rendering intent for B",0)
    browser.showProofComparison(entry,entry)
    try check(try control(NSSegmentedControl.self,"Rendering intent for A").selectedSegment==1 && control(NSSegmentedControl.self,"Rendering intent for B").selectedSegment==0,
              "Returning to the same ICC pair in Compare retains both deliberately selected intents.")
    let settingsB=try control(ProofOptionsButton.self,"Proof settings for B")
    if let options=settingsB.openContent?.window{try captureWindow(options,to:output.appendingPathComponent("proof-settings.png"))}
    settingsB.dismiss();window.layoutIfNeeded()
    try captureWindow(window,to:output.appendingPathComponent("proof-pair.png"))
    print("Verified single proof, keyboard image inspection and peek, stable framing, editable warning preferences, paired intents and overlay selection.")
}
