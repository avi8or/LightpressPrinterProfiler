import AppKit

func verifyGamutCanvasLayout(_ browser:ProfileBrowser,inspector:ContextInspector,in window:NSWindow,output:URL)throws {
    let frame=window.frame,collapsed=inspector.item.isCollapsed
    guard let split=window.contentViewController as? NSSplitViewController,
          let listIndex=split.splitViewItems.firstIndex(where:{$0.viewController.view===browser.list}) else{
        throw WorkError("Missing the resizable profile catalog.")
    }
    let list=split.splitViewItems[listIndex],originalWidth=browser.list.bounds.width
    func resizeCatalog(_ width:CGFloat){
        let leading=browser.list.convert(browser.list.bounds,to:split.splitView).minX
        split.splitView.setPosition(leading+width,ofDividerAt:listIndex);window.layoutIfNeeded()
    }
    defer{window.setFrame(frame,display:true);inspector.item.isCollapsed=collapsed;resizeCatalog(originalWidth)}
    let folder=URL(fileURLWithPath:"/System/Library/ColorSync/Profiles")
    let longName="Adobe RGB printer profile for cotton rag paper with a matte black ink limit and a second measurement pass"
    let entries=["AdobeRGB1998.icc","sRGB Profile.icc","Generic CMYK Profile.icc"].map{folder.appendingPathComponent($0)}.compactMap{url in
        ProfileCatalog.entry(url,source:.colorSync,origin:"ColorSync",name:url.lastPathComponent=="AdobeRGB1998.icc" ? longName:nil)
    }
    browser.show(entries,folders:[])
    window.setFrame(NSRect(origin:frame.origin,size:window.minSize),display:true)
    guard let firstProfile=entries.first,browser.inspect([firstProfile.url],view:.gamut),
          let legend=descendants(browser.view,NSPopUpButton.self).first(where:{$0.titleOfSelectedItem==longName}),
          descendants(browser.view,NSTextField.self).contains(where:{$0.stringValue=="Viewing one gamut"}),
          try control(NSPopUpButton.self,"Profile B").titleOfSelectedItem=="Choose second profile…" else{
        throw WorkError("Missing the selected profile in the 2D gamut legend.")
    }
    window.layoutIfNeeded()
    let picker=try control(NSSegmentedControl.self,"Inspect view")
    let legendRect=legend.convert(legend.bounds,to:nil),pickerRect=picker.convert(picker.bounds,to:nil)
    guard legendRect.width>0,legendRect.maxY<=pickerRect.minY-1 else{
        throw WorkError("The compact gamut legend at \(legendRect) needs a row under the view picker at \(pickerRect).")
    }
    window.setFrame(frame,display:true)
    guard entries.count==3,browser.inspect([entries[0].url],view:.solid),browser.solid.count==1,browser.selected.count==1 else{
        throw WorkError("The canvas could not open a single profile from the catalog.")
    }
    let inspectorLabels=descendants(inspector.view,NSControl.self).compactMap{$0.accessibilityLabel()}
    guard !inspectorLabels.contains(where:{$0=="Reference color space" || $0.hasPrefix("Drawing style for ")}) else{
        throw WorkError("The inspector still contains 3D appearance controls.")
    }
    let first=entries[0].name,second=entries[1].name
    func control<T:NSControl>(_ type:T.Type,_ name:String)throws->T {
        guard let found=descendants(browser.view,type).first(where:{$0.accessibilityLabel()==name}),
              found.window===window,!found.isHiddenOrHasHiddenAncestor else{
            throw WorkError("Missing visible 3D canvas control · "+name)
        }
        return found
    }
    func button(_ name:String)throws->NSButton {try control(NSButton.self,name)}
    func press(_ name:String)throws {
        let item=try button(name)
        guard item.isEnabled else{throw WorkError("Disabled appearance control · "+name)}
        item.scrollToVisible(item.bounds);item.performClick(nil);window.layoutIfNeeded()
    }
    func choose(_ name:String,_ index:Int)throws {
        let menu=try control(NSPopUpButton.self,name)
        guard menu.item(at:index)?.isEnabled==true else{throw WorkError("Unavailable gamut menu choice \(name) · \(index).")}
        menu.selectItem(at:index);_=menu.sendAction(menu.action,to:menu.target)
        window.layoutIfNeeded()
    }
    func chooseProfile(_ name:String,_ id:CatalogProfile.Identity?)throws {
        let menu=try control(NSPopUpButton.self,name)
        guard let index=menu.itemArray.firstIndex(where:{ !$0.isSeparatorItem && ($0.representedObject as? CatalogProfile.Identity)==id }) else{throw WorkError("Missing profile in "+name)}
        try choose(name,index)
    }
    func checkPair(_ a:CatalogProfile.Identity,_ b:CatalogProfile.Identity?,reference:Bool=false)throws {
        let selectedA=try control(NSPopUpButton.self,"Profile A").selectedItem?.representedObject as? CatalogProfile.Identity
        let selectedB=try control(NSPopUpButton.self,"Profile B").selectedItem?.representedObject as? CatalogProfile.Identity
        let pair=[a,b].compactMap{$0}
        guard selectedA==a,selectedB==b,browser.selected.map(\.identity)==pair,
              browser.solid.count==pair.count+(reference ? 1:0) else{throw WorkError("The A/B menus, library selection, and drawn solids disagree.")}
    }
    func checkLayout(_ title:String)throws {
        window.layoutIfNeeded()
        let scene=browser.solid.view.convert(browser.solid.view.bounds,to:browser.view)
        let controls:[NSControl]=try [control(NSPopUpButton.self,"Profile A"),control(NSPopUpButton.self,"Profile B"),
                                      control(NSPopUpButton.self,"Reference color space"),
                                      button("Profile A, Solid"),button("Profile A, Wireframe"),button("Profile A, Solid + wire"),
                                      button("Profile A, Custom"),button("Profile A, Difference"),
                                      control(NSColorWell.self,"Single color for "+first),control(NSSlider.self,"Opacity of "+first)]
        if let last=controls.last {last.scrollToVisible(last.bounds)}
        guard scene.width>0,scene.height>0,browser.view.visibleRect.insetBy(dx:-1,dy:-1).contains(scene) else{
            throw WorkError("The \(title) 3D viewport is clipped: \(scene).")
        }
        for item in controls {
            let rect=item.convert(item.bounds,to:browser.view)
            guard !rect.isEmpty,item.visibleRect.insetBy(dx:-1,dy:-1).contains(item.bounds),!rect.intersects(scene),
                  browser.view.visibleRect.insetBy(dx:-1,dy:-1).contains(rect) else{
                throw WorkError("The \(title) \(item.accessibilityLabel() ?? "control") at \(rect) is clipped or covers the 3D viewport \(scene).")
            }
        }
    }
    try checkPair(entries[0].identity,nil)
    try chooseProfile("Profile B",entries[1].identity);try checkPair(entries[0].identity,entries[1].identity)
    try press("Profile A, Custom")
    try press("Profile A, Solid + wire")
    let opacity=try control(NSSlider.self,"Opacity of "+first)
    opacity.doubleValue=0.45;_=opacity.sendAction(opacity.action,to:opacity.target)
    let tint=try control(NSColorWell.self,"Single color for "+first)
    let chosenTint=NSColor(srgbRed:0.85,green:0.30,blue:0.60,alpha:1)
    tint.color=chosenTint;_=tint.sendAction(tint.action,to:tint.target)
    guard try control(NSSlider.self,"Opacity of "+second).doubleValue==1 else{throw WorkError("Changing one gamut changed the other’s opacity.")}
    try press("Profile B, Solid")
    try press("Profile B, Wireframe")
    try press("Hide Profile A");try press("Hide Profile B")
    guard descendants(browser.view,NSTextField.self).contains(where:{$0.stringValue=="All profiles hidden"}),
          let show=descendants(browser.view,NSButton.self).first(where:{$0.title=="Show profiles" && !$0.isHidden}) else{throw WorkError("Missing visibility recovery.")}
    show.performClick(nil);window.layoutIfNeeded()
    guard try button("Profile A, Solid + wire").state == .on,try button("Profile B, Wireframe").state == .on else{throw WorkError("Restoring profiles lost their styles.")}
    try chooseProfile("Profile A",entries[1].identity);try checkPair(entries[1].identity,entries[0].identity)
    for mode in [ProfileBrowser.ViewMode.gamut,.readings,.proof,.solid] {
        picker.selectedSegment=mode.rawValue;_=picker.sendAction(picker.action,to:picker.target)
        switch mode {
        case .gamut:
            guard descendants(browser.view,WorkPlot.self).first?.names==[second,first] else{throw WorkError("The slice lost the A/B order chosen in 3D.")}
        case .readings:
            let labels=descendants(browser.view,NSTextField.self).map(\.stringValue)
            guard labels.contains("A · "+second),labels.contains("B · "+first) else{throw WorkError("The readings check reversed its subjects.")}
        case .proof:
            guard try control(NSPopUpButton.self,"Profile for A").selectedItem?.representedObject as? CatalogProfile.Identity==entries[1].identity,
                  try control(NSPopUpButton.self,"Profile for B").selectedItem?.representedObject as? CatalogProfile.Identity==entries[0].identity else{throw WorkError("The proof panes lost the A/B order chosen in 3D.")}
        case .solid:try checkPair(entries[1].identity,entries[0].identity)
        }
    }
    guard try button("Profile A, Wireframe").state == .on else{throw WorkError("Swapping A and B lost the profile’s wireframe style.")}
    try chooseProfile("Profile A",entries[0].identity)
    try choose("Reference color space",4)
    try chooseProfile("Profile B",entries[2].identity);try checkPair(entries[0].identity,entries[2].identity,reference:true)
    try chooseProfile("Profile B",entries[1].identity);try checkPair(entries[0].identity,entries[1].identity,reference:true)
    guard try !button("Reference, Difference").isEnabled else{throw WorkError("The reference should not offer Difference against itself.")}
    guard try control(NSSlider.self,"Opacity of "+first).doubleValue==0.45,
          try button("Profile A, Solid + wire").state == .on,
          try control(NSColorWell.self,"Single color for "+first).color.usingColorSpace(.sRGB)==chosenTint else{throw WorkError("Switching gamuts lost its appearance settings.")}
    for (name,size) in [("regular",frame.size),("compact",window.minSize)] {
        window.setFrame(NSRect(origin:frame.origin,size:size),display:true);window.layoutIfNeeded()
        if name=="compact" {
            guard list.isCollapsed,!inspector.item.isCollapsed else{throw WorkError("The compact canvas left both profile panes open.")}
            inspector.item.isCollapsed=true;list.isCollapsed=false;window.layoutIfNeeded()
        }
        resizeCatalog(name=="regular" ? list.maximumThickness:list.minimumThickness)
        guard let row=browser.profiles.firstIndex(where:{$0.url==entries[0].url}),
              let cell=browser.table.view(atColumn:0,row:row,makeIfNecessary:true) as? NSTableCellView,
              let nameField=cell.textField,nameField.stringValue==longName,
              browser.table.rect(ofRow:row).insetBy(dx:-1,dy:-1).contains(nameField.convert(nameField.bounds,to:browser.table))
        else{throw WorkError("The \(name) catalog row clips the selected profile name.")}
        try verifyWrappedText(nameField)
        if name=="compact" {
            try checkLayout("with the compact catalog")
            inspector.togglePane();window.layoutIfNeeded()
            guard list.isCollapsed,!inspector.item.isCollapsed else{throw WorkError("Opening the compact inspector left the profile catalog covering the canvas.")}
        }
        try verifyHeaderClearance(control(NSSegmentedControl.self,"Inspect view"),in:window)
        for details in [false,true] {
            inspector.show(files:details);window.layoutIfNeeded()
            let fields=descendants(inspector.view,NSTextField.self)
            guard let title=fields.first(where:{$0.stringValue=="A · "+longName}) else{
                throw WorkError("Missing the full profile name in the \(name) inspector.")
            }
            try verifyWrappedText(title)
            if details {
                guard let digest=fields.first(where:{$0.stringValue==entries[0].digest}),!digest.stringValue.isEmpty,
                      digest.bounds.width>=title.bounds.width-2 else{
                    throw WorkError("The fingerprint cannot use the full width of the \(name) profile details.")
                }
                try verifyWrappedText(digest)
                title.scrollToVisible(title.bounds)
                try captureWindow(window,to:output.appendingPathComponent("Profile details - "+name+".png"))
            }
        }
        inspector.show(files:false);window.layoutIfNeeded()
        if let scroll=descendants(inspector.view,NSScrollView.self).first,let document=scroll.documentView{
            document.scrollToVisible(NSRect(x:0,y:document.bounds.maxY-1,width:1,height:1))
        }
        try checkLayout(name)
        try captureWindow(window,to:output.appendingPathComponent("3D gamut - "+name+".png"))
    }
    inspector.item.isCollapsed=true
    try checkLayout("with the inspector closed")
    try choose("Reference color space",0)
    try checkPair(entries[0].identity,entries[1].identity)
    try press("Profile A, Difference")
    guard try button("Profile A, Difference").toolTip?.contains(second)==true,
          descendants(browser.view,NSTextField.self).contains(where:{$0.stringValue.hasPrefix("Orange falls short · Blue exceeds · A against B")}) else{
        throw WorkError("The pair’s Difference colors have no explanation on the canvas.")
    }
    try press("Profile B, Difference")
    guard try button("Profile B, Difference").toolTip?.contains(first)==true,
          descendants(browser.view,NSTextField.self).contains(where:{$0.stringValue.hasPrefix("Orange falls short · Blue exceeds · Each profile against the other")}) else{throw WorkError("B’s Difference control needs to identify A as its comparison.")}
    try press("Profile A, True color")
    guard descendants(browser.view,NSTextField.self).contains(where:{$0.stringValue.hasPrefix("Orange falls short · Blue exceeds · B against A")}) else{throw WorkError("B’s Difference legend reverses the comparison direction.")}
    try chooseProfile("Profile B",nil);try checkPair(entries[0].identity,nil)
    guard try !button("Profile A, Difference").isEnabled else{throw WorkError("Difference needs a second gamut or a reference.")}
    let indexes=IndexSet(browser.profiles.indices.filter{entries.map(\.url).contains(browser.profiles[$0].url)})
    browser.table.selectRowIndexes(indexes,byExtendingSelection:false)
    guard browser.selected.count==3,browser.solid.count==3,descendants(browser.view,GamutAppearanceEditor.self).count==3 else{throw WorkError("Choosing A/B broke multi-profile comparison from the catalog.")}
    browser.inspect(entries.map(\.url),view:.gamut)
    guard descendants(browser.view,GamutAppearanceEditor.self).isEmpty else{throw WorkError("Switching to 2D left the 3D appearance controls on screen.")}
    print("Verified full profile names in both inspector tabs and the resizable catalog, readable fingerprints, and visible 3D gamut controls at regular and compact sizes.")
}

func verifyWrappedText(_ field:NSTextField)throws {
    guard let cell=field.cell,let scroll=field.enclosingScrollView,let document=scroll.documentView,let font=field.font else{
        throw WorkError("The field has no scrollable document: "+field.stringValue)
    }
    let frame=field.convert(field.bounds,to:document),draw=cell.drawingRect(forBounds:field.bounds)
    let required=(field.stringValue as NSString).boundingRect(with:NSSize(width:draw.width,height:.greatestFiniteMagnitude),
        options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:font]).height
    guard frame.minX>=scroll.documentVisibleRect.minX-1,frame.maxX<=scroll.documentVisibleRect.maxX+1,
          draw.width>0,draw.height>=ceil(required)-1 else{
        throw WorkError("Clipped text “\(field.stringValue)” in \(draw.size), expected \(ceil(required)) points of height.")
    }
}

func verifyArgyllLookup(in root:URL)throws {
    let fm=FileManager.default
    let applications=root.resolvingSymlinksInPath().standardizedFileURL.appendingPathComponent("Install locations")
    let unpacked=applications.appendingPathComponent("Argyll_V3.10")
    let bin=unpacked.appendingPathComponent("bin"),partial=applications.appendingPathComponent("Argyll_V3.9/bin")
    let unrelated=applications.appendingPathComponent("Other/bin")
    for folder in [bin,partial,unrelated]{try fm.createDirectory(at:folder,withIntermediateDirectories:true)}
    func executable(_ name:String,in folder:URL)throws {
        let url=folder.appendingPathComponent(name)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to:url);try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:url.path)
    }
    for tool in ArgyllInstallation.tools{try executable(tool,in:bin)}
    try executable("colprof",in:partial);try executable("average",in:unrelated)
    let discovered=ArgyllInstallation.releaseFolders(in:applications)
    let versions=discovered.map{$0.deletingLastPathComponent().lastPathComponent}
    guard versions==["Argyll_V3.10","Argyll_V3.9"] else{throw WorkError("Unexpected ArgyllCMS release order: "+versions.joined(separator:", "))}
    guard ArgyllInstallation.find(in:[unrelated]).directory==nil else{throw WorkError("An unrelated average executable was identified as ArgyllCMS.")}
    let foreign=unrelated.appendingPathComponent("colprof")
    try Data([0x7f,0x45,0x4c,0x46]).write(to:foreign);try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:foreign.path)
    guard !ArgyllInstallation.selected(unrelated).recognized else{throw WorkError("An executable from an unsupported platform was identified as usable.")}
    guard ArgyllInstallation.find(in:[partial,bin]).directory==bin else{throw WorkError("An incomplete installation hid a complete one.")}
    let previous=appPreferences.string(forKey:ArgyllInstallation.preference)
    defer{appPreferences.set(previous,forKey:ArgyllInstallation.preference)}
    try ArgyllInstallation.useFolder(unpacked)
    guard try argyllTool("printtarg").path==bin.appendingPathComponent("printtarg").path,
          ArgyllInstallation.current().complete else{throw WorkError("A selected release folder did not reach the runtime tools.")}
    let refused=(try? ArgyllInstallation.useFolder(unrelated)) == nil
    guard refused,ArgyllInstallation.current().directory?.path==bin.path else{throw WorkError("An invalid selection replaced the working installation.")}
    try ArgyllInstallation.useFolder(partial)
    guard ArgyllInstallation.current().missing.contains("chartread"),(try? argyllTool("chartread"))==nil else{throw WorkError("The app mixed tools from different installations.")}
    try fm.moveItem(at:partial,to:applications.appendingPathComponent("Moved bin"))
    let local=ArgyllInstallation.current {ArgyllInstallation.find(in:discovered)}
    let expected=bin.appendingPathComponent("colprof").resolvingSymlinksInPath()
    guard local.complete,try local.executable("colprof").resolvingSymlinksInPath()==expected else{
        throw WorkError("A folder saved on another Mac blocked its local installation.")
    }
    let absent=ArgyllInstallation.current {ArgyllInstallation.find(in:[unrelated])}
    guard !absent.recognized,absent.directory==nil,(try? absent.executable("colprof"))==nil else{
        throw WorkError("The missing saved folder was used after automatic discovery found no tools.")
    }
    print("Verified local discovery after a saved folder disappears, manual selection, partial installs and missing tools.")
}

func verifyWindowSizing(workspace: NSWindow, library: URL, showRevisions: ([ProjectRevision]) -> Void) throws {
    let roomy = NSRect(x: -1920, y: 80, width: 1920, height: 1040)
    let requested = NSSize(width: 1000, height: 712)
    let normal = AppWindowSizing.frame(for: requested, within: roomy)
    guard roomy.contains(normal), normal.size == requested else {
        throw WorkError("A window that fits the external display lost its requested size or position: \(normal).")
    }
    let laptop = NSRect(x: 1800, y: -96, width: 1024, height: 686)
    let compact = AppWindowSizing.frame(for: NSSize(width: 1440, height: 920), within: laptop)
    guard laptop.contains(compact), compact.width >= 780, compact.height >= 590 else {
        throw WorkError("The compact opening frame \(compact) does not fit the available display \(laptop).")
    }

    func checkToggles(_ window: NSWindow, sidebar: Bool = false, startsOpen: Bool = false) throws {
        guard let split = window.contentViewController as? NSSplitViewController,
              let pane = split.splitViewItems.first(where: { sidebar ? $0.behavior == .sidebar : $0.viewController is ContextInspector }),
              let center = split.splitViewItems.first(where: { $0.behavior == .default })?.viewController.view,
              let button = window.toolbar?.items.first(where: {
                  sidebar ? $0.itemIdentifier == Explorer.sidebarItemID : $0.itemIdentifier == ContextInspector.toolbarID
              }), let action = button.action else { throw WorkError("The window is missing its pane or toolbar action.") }
        window.layoutIfNeeded()
        let original = window.frame
        let centerWidth = center.bounds.width
        let wasCollapsed = pane.isCollapsed
        guard sidebar ? !wasCollapsed : wasCollapsed != startsOpen else { throw WorkError("Unexpected initial visibility of '\(button.label)'.") }
        let initialPaneWidth = pane.viewController.view.bounds.width
        for opening in [wasCollapsed, !wasCollapsed, wasCollapsed, !wasCollapsed] {
            var dispatched = false
            var finishedAnimation = false
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                dispatched = NSApp.sendAction(action, to: button.target, from: button)
            } completionHandler: { finishedAnimation = true }
            window.layoutIfNeeded()
            if sidebar {
                // AppKit animates the sidebar toolbar action even in a zero-duration transaction
                let target = opening ? centerWidth : centerWidth+initialPaneWidth
                let deadline = Date().addingTimeInterval(2)
                while (!finishedAnimation || pane.isCollapsed == opening || abs(center.bounds.width-target) > 1
                       || pane.viewController.view.isHiddenOrHasHiddenAncestor == opening), Date() < deadline {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.01))
                    window.layoutIfNeeded()
                }
                guard finishedAnimation, abs(center.bounds.width-target) <= 1 else {
                    throw WorkError("The sidebar did not finish resizing the center to \(target) points.")
                }
            }
            let width = center.bounds.width
            guard dispatched, pane.isCollapsed != opening, window.frame == original else {
                throw WorkError("\(window.title) toolbar '\(button.label)' \(opening ? "show" : "hide") changed \(original) to \(window.frame) or did not toggle.")
            }
            if opening {
                guard pane.viewController.view.bounds.width >= pane.minimumThickness, width > 0 else {
                    throw WorkError("The visible pane did not share the window with its content.")
                }
            }
            if pane.isCollapsed == wasCollapsed, abs(width-centerWidth) > 1 {
                throw WorkError("\(window.title) toolbar '\(button.label)' returned the center to \(width) points, expected \(centerWidth) in a \(original.width)-point window.")
            }
            if wasCollapsed, opening, width >= centerWidth {
                throw WorkError("Opening the pane did not resize the center.")
            }
        }
    }

    func atMinimumWidth(_ window: NSWindow, check: () throws -> Void) throws {
        let original = window.frame
        defer { window.setFrame(original, display: true) }
        var compact = original
        compact.size.width = window.minSize.width
        window.setFrame(compact, display: true)
        window.layoutIfNeeded()
        guard abs(window.frame.width - compact.width) <= 1 else { throw WorkError("The window could not reach its advertised minimum width: \(window.frame.width) instead of \(compact.width).") }
        try check()
    }

    let revisions = ["First RGB printer candidate with a long recording medium and quality setting.icc",
                     "Second RGB printer candidate using a different paper-specific mapping reference.icc"]
        .map { ProjectRevision(id: UUID(), name: $0, added: .distantPast) }
    try atMinimumWidth(workspace) {
        let compactFrame = workspace.frame
        showRevisions(revisions)
        workspace.layoutIfNeeded()
        guard workspace.frame == compactFrame else { throw WorkError("Opening the populated stage changed the compact window frame.") }
        try checkToggles(workspace, startsOpen: true)
        guard let root=workspace.contentView,
              let menu=descendants(root,NSPopUpButton.self).first(where:{$0.accessibilityLabel()=="Workspace destination"}),
              !menu.isHiddenOrHasHiddenAncestor,menu.itemTitles.contains("Generate Target"),
              descendants(root,ProjectPicker.self).contains(where:{$0.accessibilityLabel()=="Project" && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty}),
              (workspace.contentViewController as? NSSplitViewController)?.splitViewItems.first?.isCollapsed==true else{
            throw WorkError("Compact navigation lost its destination menu or print condition.")
        }
    }
    try checkToggles(workspace, startsOpen: true)
    try checkToggles(workspace, sidebar: true)
    showRevisions([])
    try atMinimumWidth(workspace) { try checkToggles(workspace, startsOpen: true) }

    let fixtures = library.appendingPathComponent("Window-sizing-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: fixtures, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: fixtures) }
    let profiles = try [CGColorSpace.sRGB, CGColorSpace.adobeRGB1998].enumerated().map { index, name in
        guard let bytes = CGColorSpace(name: name)?.copyICCData() else { throw WorkError("The temporary RGB fixture is unavailable.") }
        let url = fixtures.appendingPathComponent("RGB \(index+1).icc")
        try (bytes as Data).write(to: url)
        return url
    }
    // Opening two ICC profiles starts in Proof, so use one file to test standalone inspection
    let owner = try WorkInspector(work: OpenWork.open([profiles[0]]), library: library, projects: { [] }, didKeep: { _, _, _ in })
    owner.start()
    defer { owner.window.close() }
    owner.window.layoutIfNeeded()
    guard let screen = owner.window.screen?.visibleFrame, screen.insetBy(dx: -1, dy: -1).contains(owner.window.frame) else {
        throw WorkError("The separate inspector opened outside the visible display.")
    }
    if screen.width >= requested.width, owner.window.frame.width <= owner.window.minSize.width {
        throw WorkError("The separate inspector opened at its minimum width on a display with room for its preferred size.")
    }
    try checkToggles(owner.window)
    try atMinimumWidth(owner.window) { try checkToggles(owner.window) }
    owner.go("Details")
    try verifyWindowForms(owner)
    print("Verified opening frames on compact and external displays and repeated inspector toolbar toggles at default and minimum widths.")
}
