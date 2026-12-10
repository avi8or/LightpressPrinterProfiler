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
    browser.revealHighlightInspector={ [weak inspector] in inspector?.show(files:false) }
    browser.show([entry],folders:[])
    try check(browser.inspect([printer],view:.proof),"A printer profile opens in Proof.")
    try focusVerificationWindow(window)
    window.layoutIfNeeded()
    func control<T:NSView>(_ type:T.Type,_ name:String,in root:NSView=container)throws->T {
        guard let found=descendants(root,type).first(where:{$0.accessibilityLabel()==name}) else{throw WorkError("Missing native proof control · "+name)}
        return found
    }
    func press(_ name:String,in root:NSView=container)throws {
        guard let button=descendants(root,NSButton.self).first(where:{$0.title==name}) else{throw WorkError("Missing native proof button · "+name)}
        button.performClick(nil);window.layoutIfNeeded()
    }
    func choose(_ name:String,_ index:Int)throws {
        let control=try control(NSSegmentedControl.self,name)
        control.selectedSegment=index;_=control.sendAction(control.action,to:control.target);window.layoutIfNeeded()
    }
    func image()throws->ProofImageView{
        guard let image=descendants(browser.view,ProofImageView.self).first else{throw WorkError("Missing native proof canvas.")}
        return image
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
    try check(descendants(browser.view,ProofImageView.self).count==1 && (try image()).accessibilityLabel()?.hasPrefix("Print proof")==true,"A single profile starts with one clean proof.")
    try captureWindow(window,to:output.appendingPathComponent("soft-proof-single.png"))
    let zoom=try control(NSSlider.self,"Zoom")
    zoom.doubleValue=min(zoom.maxValue,zoom.doubleValue*1.6);_=zoom.sendAction(zoom.action,to:zoom.target);window.layoutIfNeeded()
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
    try check(readout.stringValue.contains("ΔE00") && readout.stringValue.localizedCaseInsensitiveContains("gamut"),"Keyboard inspection identifies the local color shift and gamut classification.")
    try captureWindow(window,to:output.appendingPathComponent("soft-proof-highlights.png"))
    guard let small=descendants(pane,NSButton.self).first(where:{$0.accessibilityLabel()?.hasPrefix("Show only this band: Small,")==true}) else{throw WorkError("The Small band is missing.")}
    small.performClick(nil)
    try check(descendants(pane,NSTextField.self).contains{$0.stringValue.hasPrefix("Only Small")},"The readout names the isolated band.")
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
    try press("Compare intents")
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
    try check(try control(NSSegmentedControl.self,"Selected proof for inspection and printing").selectedSegment==1,"The restored pair keeps B selected for printing.")
    print("Verified single proof, keyboard image inspection and peek, stable framing, editable warning preferences, paired intents and overlay selection.")
}
