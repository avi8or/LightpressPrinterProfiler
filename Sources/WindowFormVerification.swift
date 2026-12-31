import AppKit

func verifyProjectOverviewLayout(output:URL,stageNames:[(String,String)])throws {
    let condition="Canon · PRO-6600 · Hahnemühle · Daguerre Canvas · Normal"
    let stages=ProjectOverviewFacts.stages(goal:.create,names:stageNames,condition:true,target:true,printed:false,readChart:(false,nil),hasSavedCheck:false,refined:false,revisions:0)
    let started=ProjectOverviewFacts.Event(date:nil,what:"Project started",detail:"Make a new profile")
    var facts=ProjectOverviewFacts(title:condition,goal:.create,completed:false,standing:[("Print condition",condition),("Current profile","None yet"),("Readings","None yet"),("Latest check","Not yet checked")],stages:stages,events:[started,started])
    let window=NSWindow(contentRect:NSRect(x:0,y:0,width:1500,height:860),styleMask:[.borderless],backing:.buffered,defer:false)
    let page=ProjectOverviewPage(facts,goalChanged:{_ in},open:{_ in})
    window.contentView=page.view;window.layoutIfNeeded()
    guard let heading=descendants(page.view,NSTextField.self).first(where:{$0.stringValue=="Where it stands"}),
          let key=descendants(page.view,NSTextField.self).first(where:{$0.stringValue=="Print condition"}),
          let current=descendants(page.view,NSTextField.self).first(where:{$0.stringValue=="Current profile"}),
          let value=descendants(page.view,NSTextField.self).first(where:{$0.isSelectable && $0.stringValue==condition}),
          let steps=descendants(page.view,NSTextField.self).first(where:{$0.stringValue==facts.caption}),
          let history=descendants(page.view,WorkGrid.self).first(where:{$0.rows.count==2}) else{throw WorkError("Overview missing its status, steps or history.")}
    guard let next=descendants(page.view,WorkButton.self).first(where:{$0.keyEquivalent=="\r"}),
          next.title==facts.next?.title,next.accessibilityLabel()?.contains("Next step")==true,
          page.actions.accessibilityLabel()=="Project Actions",
          steps.accessibilityRole()==NSAccessibility.Role(rawValue:"AXHeading") else{
        throw WorkError("The project overview lost the next required step, Project Actions or the steps heading.")
    }
    let layouts:[(CGFloat,NSAppearance.Name)]=[(1500,.aqua),(520,.aqua),(770,.aqua),(1152,.aqua),(1152,.darkAqua),(770,.darkAqua),(520,.darkAqua),(1500,.darkAqua)]
    for (width,appearance) in layouts {
        window.appearance=NSAppearance(named:appearance)
        window.setContentSize(NSSize(width:width,height:600));window.layoutIfNeeded()
        func rect(_ view:NSView)->NSRect {view.convert(view.bounds,to:page.view)}
        let status=rect(heading),name=rect(key),detail=rect(value),list=rect(steps)
        guard abs(name.minX-status.minX)<4,detail.minX-name.maxX<40,detail.minX>=name.maxX-1,
              detail.maxX<=page.view.bounds.maxX,detail.width>180 else{
            throw WorkError("Overview status at \(width) pt misplaced its heading \(status), key \(name) or value \(detail).")
        }
        let compact=page.view.contentView.bounds.width<760
        guard page.view.bounds.insetBy(dx:-1,dy:-1).contains(rect(page.actions)),
              page.view.bounds.insetBy(dx:-1,dy:-1).contains(rect(next)),
              compact ? abs(status.minX-list.minX)<4 : status.minX>list.maxX,
              history.bounds.height<=history.preferredViewport().height+1 else{throw WorkError("Overview steps or history failed to fit the \(width) pt page.")}
        let first=name.union(detail),second=rect(current)
        let gap=max(first.minY-second.maxY,second.minY-first.maxY)
        guard (-1...16).contains(gap) else{
            throw WorkError("The overview leaves \(gap) pt between the first two facts at \(width) pt.")
        }
        let suffix=appearance == .darkAqua ? "-dark":""
        try captureWindow(window,to:output.appendingPathComponent("project-overview-\(Int(width))"+suffix+".png"))
        if compact {
            guard let last=descendants(page.view,NSButton.self).first(where:{$0.title==stages.last?.title}),
                  let scroll=last.enclosingScrollView,let document=scroll.documentView else{throw WorkError("Overview lost its last workflow step.")}
            last.scrollToVisible(last.bounds)
            guard scroll.documentVisibleRect.insetBy(dx:-1,dy:-1).contains(last.convert(last.bounds,to:document)) else{throw WorkError("The compact overview cannot scroll to its last workflow step.")}
            document.scrollToVisible(NSRect(x:0,y:0,width:1,height:1))
        }
    }
    facts.events=Array(repeating:started,count:32)
    let checked=Date()
    facts.events[0] = .init(date:checked,what:"Spot check",detail:"Other event")
    facts.events[1] = .init(date:checked.addingTimeInterval(-1),what:"Readings check",detail:"Older check")
    facts.events[31] = .init(date:checked,what:"Readings check",detail:"Saved comparison")
    let busy=ProjectOverviewPage(facts,goalChanged:{_ in},open:{_ in})
    window.contentView=busy.view;window.layoutIfNeeded()
    guard let log=descendants(busy.view,WorkGrid.self).first(where:{$0.rows.count==32}),
          log.hasVerticalScroller,log.documentVisibleRect.height<log.table.rect(ofRow:31).maxY else{throw WorkError("A long project history needs a scrollable table.")}
    log.table.sortDescriptors=[NSSortDescriptor(key:"1",ascending:false)]
    busy.revealCheck(checked)
    guard log.table.selectedSourceRow==31,log.documentVisibleRect.intersects(log.table.rect(ofRow:log.table.selectedRow)) else{
        throw WorkError("Show in History lost the selected check in a sorted project history.")
    }
    try verifyProjectInventory(busy,in:window)
    print("Verified leading-aligned overview status, compact history and wide-to-narrow-to-wide reflow.")
}

private func verifyProjectInventory(_ page:ProjectOverviewPage,in window:NSWindow)throws {
    let rows=[
        ProjectInventoryItem(id:"chart",kind:.target,title:"Verification.ti2",detail:"512 patches",
                             links:[("Measured as","set")],reusable:true),
        ProjectInventoryItem(id:"first",kind:.measurement,title:"Earlier.ti3",detail:"512 patches"),
        ProjectInventoryItem(id:"set",kind:.measurement,title:"Verification.ti3",detail:"512 patches · M1",
                             links:[("Chart","chart"),("Source project · Metallic","external")],
                             openTitle:"Measure & review",reusable:true,confirmable:true)
    ]
    var actions=[String]()
    page.installInventory(rows,open:{actions.append("open "+$0)},reuse:{actions.append("reuse "+$0)},
                          confirm:{actions.append("confirm "+$0)},external:{actions.append("source "+$0)})
    func click(_ title:String)throws {
        guard let button=descendants(page.view,WorkButton.self).first(where:{$0.title==title}) else{throw WorkError("Missing project action “\(title)”.")}
        button.performClick(nil);window.layoutIfNeeded()
    }
    page.showItem("chart");window.layoutIfNeeded()
    try click("Verification.ti3")
    guard let grid=descendants(page.view,WorkGrid.self).first,grid.table.selectedSourceRow==1,
          descendants(page.view,PageNavigation.self).first?.label(forSegment:3)=="Measurements (2)" else{
        throw WorkError("The project must include both sets and select the linked one.")
    }
    window.setContentSize(NSSize(width:520,height:600));window.layoutIfNeeded()
    guard let picker=descendants(page.view,NSPopUpButton.self).first(where:{$0.accessibilityLabel()=="Project section"}),
          !picker.isHiddenOrHasHiddenAncestor,picker.titleOfSelectedItem=="Measurements (2)" else{
        throw WorkError("The compact project picker lost the measurement section.")
    }
    try click("Identify Print…");try click("Use in Another Project…");try click("Measure & review")
    try click("Source project · Metallic");try click("Verification.ti2")
    guard actions==["confirm set","reuse set","open set","source external"],picker.titleOfSelectedItem=="Targets (1)" else{
        throw WorkError("A relationship opened the wrong record or changed the active tool.")
    }
    picker.selectItem(at:0);_=picker.sendAction(picker.action,to:picker.target);window.layoutIfNeeded()
    guard descendants(page.view,WorkGrid.self).contains(where:{$0.table.accessibilityLabel()=="Project history"}) else{
        throw WorkError("Returning to Overview lost project history.")
    }
}

func verifyTaskFooter(_ page:NSView,in window:NSWindow)throws {
    let minimum=window.minSize
    window.setFrame(NSRect(origin:window.frame.origin,size:minimum),display:true)
    window.layoutIfNeeded()
    let before=window.frame.width
    let progress=Progress(totalUnitCount:2)
    progress.isCancellable=true
    let title="Generating target · "+String(repeating:"Cotton Rag ",count:12)+"36″"
    let job=TaskConsole.shared.begin(title,cancellation:progress)
    defer{job.finish("Canceled test target",canceled:true)}
    func checkSize()throws {
        try verifyWorkspaceControlInsets(page,in:window)
        guard abs(window.frame.width-minimum.width)<=1 else{
            throw WorkError("Spot Read requested \(minimum.width) pt, measured \(before) before the task and \(window.frame.width) with the task running.")
        }
    }
    func visible<T:NSView>(_ view:T?,_ name:String)throws->T {
        guard let view else{throw WorkError("Missing \(name) in the live task footer at \(window.frame.width) pt.")}
        guard !view.isHiddenOrHasHiddenAncestor,!view.visibleRect.isEmpty else{
            throw WorkError("Task footer \(name) is hidden=\(view.isHiddenOrHasHiddenAncestor), frame \(view.frame), visible \(view.visibleRect) in \(window.frame.size).")
        }
        return view
    }
    try checkSize()
    let buttons=descendants(page,NSButton.self)
    let open=try visible(buttons.first{$0.title=="Task Log…"},"Task Log")
    let cancel=try visible(buttons.first{$0.title=="Cancel"},"Cancel")
    let status=try visible(descendants(page,NSTextField.self).first{$0.stringValue==title},"current task title")
    let indicators=descendants(page,NSProgressIndicator.self)
    _=try visible(indicators.first{$0.accessibilityLabel()=="Task in progress"},"progress indicator among \(indicators.count) indicators")
    guard open.isEnabled,cancel.isEnabled else{throw WorkError("Task Log enabled=\(open.isEnabled), Cancel enabled=\(cancel.isEnabled) during a cancellable task.")}
    let first="Preparing patches 🟠"
    job.append(first+"\n")
    open.performClick(nil)
    guard let panel=NSApp.windows.first(where:{$0.isVisible && $0.title=="Task Log"}),let content=panel.contentView,
          let output=descendants(content,NSTextView.self).first(where:{$0.accessibilityLabel()=="Task output"}),
          output.isSelectable,!output.isEditable,output.string==first+"\n" else{
        throw WorkError("Task Log did not immediately open the active task’s selectable output.")
    }
    defer{panel.close()}
    let selection=NSRange(location:0,length:first.utf16.count)
    output.setSelectedRange(selection)
    let next="Prepared patches "+String(repeating:"100, ",count:30)+"101"
    job.append(next+"\n")
    let deadline=Date().addingTimeInterval(3)
    while !output.string.hasSuffix(next+"\n"),Date()<deadline {RunLoop.current.run(until:Date().addingTimeInterval(0.02))}
    try checkSize()
    guard output.string==first+"\n"+next+"\n",output.selectedRange()==selection,
          descendants(page,NSTextField.self).contains(where:{$0.stringValue.hasSuffix(next) && !$0.visibleRect.isEmpty}) else{
        throw WorkError("Live output lost the selected text or failed to reach the footer and Task Log.")
    }
    cancel.performClick(nil)
    guard progress.isCancelled,!cancel.isEnabled,status.stringValue=="Canceling…" else{
        throw WorkError("The task footer did not request and acknowledge cancellation.")
    }
}

func verifyWorkspaceControlInsets(_ page:NSView,in window:NSWindow)throws {
    window.layoutIfNeeded()
    let area=window.contentLayoutRect
    for control in descendants(page,NSControl.self) where control is NSButton || control is NSTextField || control is NSSegmentedControl {
        // A scroll viewport can legitimately clip part of a row
        guard control.enclosingScrollView==nil,!control.isHiddenOrHasHiddenAncestor,!control.visibleRect.isEmpty,
              let parent=control.superview else{continue}
        let rect=parent.convert(control.alignmentRect(forFrame:control.frame),to:nil)
        guard rect.width>1,rect.height>1,area.intersects(rect) else{continue}
        let inset=min(rect.minX-area.minX,area.maxX-rect.maxX,rect.minY-area.minY)
        guard inset>=8 else{
            let name=control.accessibilityLabel() ?? (control as? NSButton)?.title ?? (control as? NSTextField)?.stringValue ?? "Control"
            throw WorkError("“"+name+"” in "+window.title+" is too close to the window edge (\(inset) pt).")
        }
    }
}

func verifyHeaderClearance(_ control:NSView,in window:NSWindow)throws {
    window.layoutIfNeeded()
    guard control.window===window,let parent=control.superview,!control.isHiddenOrHasHiddenAncestor else{
        throw WorkError("The header control in \(window.title) is missing.")
    }
    let rect=parent.convert(control.alignmentRect(forFrame:control.frame),to:nil)
    let clearance=window.contentLayoutRect.maxY-rect.maxY
    guard rect.height>0,clearance>=8 else{
        throw WorkError("The header control in \(window.title) has only \(clearance) points below the title bar.")
    }
}

func verifyPatchRecipeSheet(_ sheet:NSWindow,in host:NSWindow,output:URL,suffix:String)throws {
    sheet.layoutIfNeeded()
    guard host.attachedSheet===sheet,let content=sheet.contentView,
          let gray=descendants(content,LiveTextField.self).first(where:{$0.accessibilityLabel()=="Equal RGB gray steps"}),
          let scroll=gray.enclosingScrollView,scroll.enclosingScrollView==nil,let document=scroll.documentView,
          let last=descendants(document,NSButton.self).first(where:{$0.title=="Keep duplicate generated patches"}),
          let apply=descendants(content,NSButton.self).first(where:{$0.title=="Apply"}),
          let cancel=descendants(content,NSButton.self).first(where:{$0.title=="Cancel"}),
          let note=descendants(content,NSTextField.self).first(where:{$0.accessibilityLabel()=="Problem with this form"})
    else{throw WorkError("The patch recipe sheet needs one scrollable form and an Apply and Cancel footer.")}
    func inViewport(_ view:NSView)->Bool {
        scroll.documentVisibleRect.insetBy(dx:-1,dy:-1).contains(view.convert(view.bounds,to:document))
    }
    let footerVisible=[apply,cancel,note].allSatisfy { view in
        view.enclosingScrollView==nil && content.bounds.contains(view.convert(view.bounds,to:content))
    }
    guard inViewport(gray),footerVisible,scroll.documentVisibleRect.width>=document.bounds.width-1,
          sheet.frame.width<=host.frame.width+1,sheet.frame.height<=host.contentLayoutRect.height+1
    else{throw WorkError("Patch recipe fields or footer clipped at \(host.contentLayoutRect.size): document \(document.bounds), viewport \(scroll.documentVisibleRect).")}
    try captureWindow(sheet,to:output.appendingPathComponent("Patch recipes – "+suffix+".png"))
    last.scrollToVisible(last.bounds);sheet.layoutIfNeeded()
    guard inViewport(last) else{throw WorkError("The final patch recipe checkbox is unreachable.")}
    for title in ["Preconditioning profile","Ink-limit calibration"] {
        guard let mode=descendants(content,LivePopUpButton.self).first(where:{$0.accessibilityLabel()==title}),mode.indexOfSelectedItem==0 else{throw WorkError("Missing Argyll default for "+title)}
        guard let row=descendants(content,ExternalInputRow.self).first(where:{$0.accessibilityLabel()==title+" file"}),row.window===sheet else{throw WorkError("The file chooser is detached for "+title)}
        if title=="Preconditioning profile",let profile=CGColorSpace(name:CGColorSpace.sRGB)?.copyICCData() {
            let url=output.appendingPathComponent("Example RGB.icc")
            try (profile as Data).write(to:url)
            row.selectFile(url,locate:false)
            let deadline=Date().addingTimeInterval(3)
            while mode.indexOfSelectedItem != 2,Date()<deadline {RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
            sheet.layoutIfNeeded();row.scrollToVisible(row.bounds)
            guard mode.indexOfSelectedItem==2,!row.isHiddenOrHasHiddenAncestor,inViewport(row),apply.isEnabled else{throw WorkError("The selected profile is missing or clipped.")}
            try captureWindow(sheet,to:output.appendingPathComponent("Selected profile – "+suffix+".png"))
        }
        mode.selectItem(withTitle:"None");mode.sendAction(mode.action,to:mode.target)
        mode.scrollToVisible(mode.bounds);sheet.layoutIfNeeded()
        guard apply.isEnabled,mode.indexOfSelectedItem==1,inViewport(mode) else{throw WorkError("Explicit None did not work for "+title)}
    }
    guard let log=descendants(content,LiveTextField.self).first(where:{$0.accessibilityLabel()=="targen log level"}) else{throw WorkError("Missing generator logging control.")}
    log.stringValue="1.5";log.changed?(log.stringValue)
    guard !apply.isEnabled else{throw WorkError("The recipe sheet accepted fractional log levels.")}
    log.stringValue="2";log.changed?(log.stringValue);log.scrollToVisible(log.bounds);sheet.layoutIfNeeded()
    try captureWindow(sheet,to:output.appendingPathComponent("Generator options – "+suffix+".png"))
    gray.scrollToVisible(gray.bounds)
    let saved=gray.stringValue
    guard apply.isEnabled else{throw WorkError("Apply should be available for the starting patch recipe.")}
    gray.stringValue="1";gray.changed?(gray.stringValue);sheet.layoutIfNeeded()
    let rejected = !apply.isEnabled && note.stringValue=="Choose zero or at least two gray steps."
    gray.stringValue=saved;gray.changed?(saved)
    guard inViewport(gray),rejected,apply.isEnabled else{throw WorkError("The patch recipe form lost its first row or live validation.")}
}

func verifyFileNameSettings(in window:NSWindow,tabs:NSTabViewController,output:URL)throws {
    let key=FileNameKind.reading.key,saved=appPreferences.stringArray(forKey:key)
    defer{
        if let saved {appPreferences.set(saved,forKey:key)}else{appPreferences.removeObject(forKey:key)}
        tabs.selectedTabViewItemIndex=0
    }
    tabs.selectedTabViewItemIndex=3;window.layoutIfNeeded()
    guard let scroll=tabs.tabView.selectedTabViewItem?.viewController?.view as? NSScrollView,let form=scroll.documentView,
          let menu=descendants(form,NSPopUpButton.self).first,let field=descendants(form,NSTokenField.self).first,
          let restore=descendants(form,NSButton.self).first(where:{$0.title=="Restore Default"}) else{throw WorkError("Missing File Names controls.")}
    func readPattern(){menu.selectItem(withTitle:FileNameKind.reading.rawValue);_=menu.sendAction(menu.action,to:menu.target);window.layoutIfNeeded()}
    appPreferences.removeObject(forKey:key);readPattern()
    let initial=window.frame.height
    func fits(_ control:NSView)->Bool {scroll.documentVisibleRect.insetBy(dx:-1,dy:-1).contains(control.convert(control.bounds,to:form))}
    guard fits(field),fits(restore),let cell=field.cell,
          field.frame.height>=cell.cellSize(forBounds:field.bounds).height-1 else{throw WorkError("The chart-reading pattern clips in Settings.")}
    try captureWindow(window,to:output.appendingPathComponent("File Names – chart reading.png"))
    guard window.makeFirstResponder(field),let editor=field.currentEditor() as? NSTextView else{throw WorkError("The filename pattern is not editable.")}
    editor.insertText(String(repeating:" next-print-setting",count:28),replacementRange:NSRange(location:editor.string.utf16.count,length:0))
    window.layoutIfNeeded()
    guard let container=editor.textContainer,let manager=editor.layoutManager else{throw WorkError("Missing native filename text layout.")}
    manager.ensureLayout(for:container)
    guard manager.usedRect(for:container).height<=field.frame.height,window.frame.height>initial,window.firstResponder===editor else{
        throw WorkError("Typing a multiline filename failed to grow the field and pane while keeping keyboard focus.")
    }
    window.makeFirstResponder(nil)
    let screenHeight=window.screen?.visibleFrame.height ?? 1200
    appPreferences.set(Array(repeating:"{Instrument}",count:Int(screenHeight)),forKey:key);readPattern()
    guard form.bounds.height>scroll.contentSize.height,window.frame.height<=screenHeight+1,
          window.makeFirstResponder(field),field.currentEditor() != nil else{throw WorkError("An oversized filename pattern must scroll inside an editable pane.")}
    window.makeFirstResponder(nil);window.layoutIfNeeded();restore.scrollToVisible(restore.bounds);window.layoutIfNeeded()
    guard fits(restore) else{throw WorkError("Restore Default cannot be reached below a long filename.")}
    _=restore.sendAction(restore.action,to:restore.target);window.layoutIfNeeded()
    guard abs(window.frame.height-initial)<=1,fits(restore) else{throw WorkError("Restoring the pattern did not return Settings to its content height.")}
    tabs.selectedTabViewItemIndex=4;window.layoutIfNeeded()
    guard tabs.tabView.selectedTabViewItem?.label=="Measuring",let controller=tabs.tabView.selectedTabViewItem?.viewController,
          abs(window.frame.height-window.frameRect(forContentRect:NSRect(origin:.zero,size:controller.preferredContentSize)).height)<=1 else{
        throw WorkError("Measuring inherited the filename pane height.")
    }
    print("Verified filename pattern wrapping, live editing, screen-bounded scrolling, Restore Default and switching panes.")
}

func verifyProfileSettings(in window:NSWindow,tabs:NSTabViewController,output:URL)throws {
    let original=ProfileDefaults.copyright,automatic=ProfileDefaults.useProjectPrinter
    defer{
        ProfileDefaults.copyright=original;ProfileDefaults.useProjectPrinter=automatic
        tabs.selectedTabViewItemIndex=0
    }
    guard let index=tabs.tabViewItems.firstIndex(where:{$0.label=="Profiles"}) else{throw WorkError("Missing Profiles settings.")}
    tabs.selectedTabViewItemIndex=index;window.layoutIfNeeded()
    guard let bar=window.titlebarAccessoryViewControllers.first?.view,let pages=descendants(bar,PageNavigation.self).first,
          pages.visibleRect.contains(pages.bounds),pages.bounds.width>=pages.intrinsicContentSize.width-1 else{
        throw WorkError("The Settings page labels must fit the title bar.")
    }
    guard let pane=tabs.tabView.selectedTabViewItem?.viewController?.view,
          let printer=descendants(pane,NSButton.self).first(where:{$0.title.contains("printer manufacturer")}),
          let field=descendants(pane,LiveTextField.self).first(where:{$0.accessibilityLabel()=="Default copyright"}),
          printer.state == .on,field.stringValue.isEmpty,printer.visibleRect.contains(printer.bounds),field.visibleRect.contains(field.bounds),
          window.makeFirstResponder(field),let editor=field.currentEditor() as? NSTextView else{
        throw WorkError("New profile defaults should show the printer option on and a blank, editable copyright notice.")
    }
    editor.insertText("© 2026 Sample Press",replacementRange:NSRange(location:0,length:0))
    window.makeFirstResponder(nil)
    let printerInfo=["printerMake":" Canon ","printerModel":"PRO-6600"]
    guard ProfileDefaults.metadata(for:printerInfo)==["A":"Canon","M":"PRO-6600","C":"© 2026 Sample Press"],
          ProfileDefaults.metadata(for:["printerMake":" ","printerModel":"P900"])==["M":"P900","C":"© 2026 Sample Press"] else{
        throw WorkError("Profile defaults must use only the printer fields the project supplies.")
    }
    try captureWindow(window,to:output.appendingPathComponent("Profiles settings.png"))
    printer.performClick(nil)
    guard ProfileDefaults.metadata(for:printerInfo)==["C":"© 2026 Sample Press"] else{throw WorkError("Disabling printer autofill should keep the copyright notice.")}
    printer.performClick(nil);field.stringValue=original
    print("Verified profile defaults, missing printer details and the printer autofill switch.")
}

func verifySavedTargetAccessibility(_ layout:ImportedTargetView,filename:String)throws {
    guard let window=layout.window,let activity=descendants(layout,CanvasActivityView.self).first,activity.isHidden,
          let image=descendants(layout,NSImageView.self).first(where:{$0.image != nil && $0.accessibilityLabel()==filename}),
          let cell=image.cell,cell.accessibilityRole() == .image,cell.accessibilityLabel()==filename else{
        throw WorkError("The saved target page has no accessible image named "+filename+".")
    }
    func reachable(_ target:AnyObject)->Bool {
        var visited=Set<ObjectIdentifier>()
        func visit(_ node:AnyObject)->Bool {
            if node === target {return true}
            guard visited.insert(ObjectIdentifier(node)).inserted,let element=node as? NSAccessibilityProtocol else{return false}
            return (element.accessibilityChildren() ?? []).contains{visit($0 as AnyObject)}
        }
        return visit(window)
    }
    guard reachable(cell),!reachable(activity) else{throw WorkError("The accessibility tree does not match the loaded target page.")}
    guard let zoom=descendants(layout,NSSegmentedControl.self).first(where:{$0.accessibilityLabel()=="Chart zoom"}) else{
        throw WorkError("The saved chart page has no zoom controls.")
    }
    let fitted=image.frame
    try pressPatchZoomSegment(zoom,1)
    guard image.frame.width>fitted.width*1.2,image.frame.height>fitted.height*1.2 else{throw WorkError("Zoom In did not enlarge the saved chart page.")}
    try pressPatchZoomSegment(zoom,2)
    guard image.frame==fitted else{throw WorkError("Fit did not restore the whole chart page.")}
    activity.show("Opening page…")
    defer{activity.show(nil)}
    guard reachable(activity),activity.accessibilityRole() == .progressIndicator,activity.accessibilityLabel()=="Opening page…" else{
        throw WorkError("The saved target’s loading status cannot be reached from the window accessibility tree.")
    }
}

func verifyLibraryMetadata()throws {
    let window=NSWindow(contentRect:NSRect(x:0,y:0,width:640,height:220),styleMask:.borderless,backing:.buffered,defer:false)
    let grid=WorkGrid(["Name","Weight","Used by"],[["Zulu","Not recorded","None"],["Alpha","330","1 project"]],title:"Test papers "+UUID().uuidString)
    grid.libraryMetadataColumns=1..<2
    window.contentView=grid
    let table=grid.table
    table.sortDescriptors=[NSSortDescriptor(key:"0",ascending:true)]
    table.moveColumn(1,toColumn:2)
    window.layoutIfNeeded()
    guard let field=(table.view(atColumn:2,row:1,makeIfNecessary:true) as? NSTableCellView)?.textField,
          field.stringValue=="Not recorded",field.textColor == .secondaryLabelColor else{
        throw WorkError("Sorting or moving a paper column lost the missing weight.")
    }
    table.selectSourceRow(0)
    guard field.textColor == .labelColor else{throw WorkError("A selected paper kept a dimmed weight.")}
    table.selectSourceRow(1)
    guard field.textColor == .secondaryLabelColor else{throw WorkError("A missing weight looked recorded after moving its column.")}
}

func verifyPrinterSetupTabbing(in form:NSView)throws {
    guard let window=form.window else{throw WorkError("New Project did not open its printer setup.")}
    var fields:[FormTextField] {descendants(form,FormTextField.self)}
    func field(_ id:String)throws->FormTextField {
        guard let field=fields.first(where:{$0.identifier?.rawValue==id}) else{throw WorkError("Missing setup field "+id)}
        return field
    }
    let make=try field("printerMake"),model=try field("printerModel")
    func tab(to expected:FormTextField,backwards:Bool=false)throws {
        let key=backwards ? "\u{19}":"\t"
        let event=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:backwards ? [.shift]:[],
            timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
            characters:key,charactersIgnoringModifiers:key,isARepeat:false,keyCode:48)!
        var buttons=Set<ObjectIdentifier>()
        window.sendEvent(event)
        while NSApp.isFullKeyboardAccessEnabled,let button=window.firstResponder as? NSButton,
              button.isDescendant(of:form),buttons.insert(ObjectIdentifier(button)).inserted,
              button.accessibilityLabel()?.hasPrefix("About ")==true || button.title=="Additional settings" {
            window.sendEvent(event)
        }
        guard let editor=expected.currentEditor(),editor===window.firstResponder else{
            let actual=fields.first{$0.currentEditor() != nil}?.accessibilityLabel() ?? String(describing:window.firstResponder.map{type(of:$0)})
            throw WorkError("New Project "+(backwards ? "Shift-Tab":"Tab")+" should focus "+(expected.accessibilityLabel() ?? "")+"; focused "+actual)
        }
    }
    window.layoutIfNeeded()
    guard window.makeFirstResponder(make),let editor=make.currentEditor() as? NSTextView else{throw WorkError("Could not edit Manufacturer.")}
    editor.selectAll(nil);editor.insertText("Tab printer",replacementRange:editor.selectedRange())
    try tab(to:model)
    guard let modelEditor=model.currentEditor() as? NSTextView else{throw WorkError("Could not edit Printer model.")}
    modelEditor.selectAll(nil);modelEditor.insertText("Tab model",replacementRange:modelEditor.selectedRange())
    let remaining=try ["paperManufacturer","paperName","paperSide","baseMedium","qualitySetting","colorBypass"].map(field)
    for next in remaining {try tab(to:next)}
    guard let disclosure=descendants(form,NSButton.self).first(where:{$0.title=="Additional settings"}),
          disclosure.state == .off else{throw WorkError("Expected the collapsed Additional settings in New Project.")}
    disclosure.performClick(nil)
    defer{disclosure.performClick(nil)}
    window.layoutIfNeeded()
    let detail=try ["printerUnit","inkSet","printerCalibration","firmware","driverVersion",
                    "inkUsage","inkBehavior","printApp","printDirection"].map(field)
    for next in detail {try tab(to:next)}
    for previous in ([make,model]+remaining+detail).dropLast().reversed(){try tab(to:previous,backwards:true)}
    window.makeFirstResponder(nil)
}

func verifyPrinterInputOutline(in form:NSView,output:URL)throws {
    guard let window=form.window,let field=descendants(form,FormTextField.self).first(where:{$0.identifier?.rawValue=="printerModel"}),
          let row=field.superview,field.accessibilityLabel()=="Printer model",field.isEditable else{
        throw WorkError("Printer setup needs a labeled, editable model field.")
    }
    window.layoutIfNeeded()
    for x in [2.0,field.bounds.width/2,field.bounds.width-2] {
        let point=field.convert(NSPoint(x:x,y:field.bounds.midY),to:row)
        guard row.hitTest(row.convert(point,to:row.superview)) === field else{throw WorkError("The visible model field and its click target differ.")}
    }
    func contrast(_ first:NSColor,_ second:NSColor)->Double {
        func luminance(_ color:NSColor)->Double {
            func linear(_ c:Double)->Double {c<=0.04045 ? c/12.92:pow((c+0.055)/1.055,2.4)}
            return 0.2126*linear(color.redComponent)+0.7152*linear(color.greenComponent)+0.0722*linear(color.blueComponent)
        }
        let a=luminance(first),b=luminance(second)
        return (max(a,b)+0.05)/(min(a,b)+0.05)
    }
    guard let frame=window.contentView?.superview else{throw WorkError("Missing the native window frame.")}
    let previous=window.appearance
    defer{window.appearance=previous}
    window.makeFirstResponder(nil)
    for name in [NSAppearance.Name.aqua,.darkAqua] {
        window.appearance=NSAppearance(named:name);window.displayIfNeeded()
        let crop=field.convert(field.bounds,to:frame).insetBy(dx:-5,dy:0)
        guard let image=frame.bitmapImageRepForCachingDisplay(in:crop) else{throw WorkError("Could not render the model field.")}
        frame.cacheDisplay(in:crop,to:image)
        let scale=CGFloat(image.pixelsWide)/crop.width
        func pixel(_ x:CGFloat)->NSColor? {image.colorAt(x:Int((x*scale).rounded()),y:image.pixelsHigh/2)?.usingColorSpace(.sRGB)}
        guard let background=pixel(1),let edge=pixel(5),let fill=pixel(10) else{throw WorkError("Missing rendered field colors.")}
        let ratio=min(contrast(edge,background),contrast(edge,fill))
        let increased=WorkspacePalette.inputOutline(for:field.effectiveAppearance,increaseContrast:true)
        let increasedRatio=min(contrast(increased,background),contrast(increased,fill))
        guard edge.alphaComponent>=0.99,ratio>=3,increasedRatio>=7 else{throw WorkError("Insufficient model field contrast in \(name.rawValue): \(ratio), increased \(increasedRatio).")}
        try captureWindow(window,to:output.appendingPathComponent("Printer setup – "+name.rawValue+".png"))
        print(String(format:"Printer model boundary · %@ · %.2f:1 rendered · %.2f:1 with the increased-contrast palette",name.rawValue,ratio,increasedRatio))
    }
    guard window.makeFirstResponder(field),field.currentEditor() != nil,field.focusRingType != .none else{throw WorkError("The outlined model field lost native text editing or its focus ring.")}
    window.makeFirstResponder(nil)
}

func verifyClippedRowClick(_ table:NSTableView,atTop:Bool)throws {
    guard let window=table.window,let clip=table.enclosingScrollView?.contentView else{throw WorkError("The table must be in a window for the row click check.")}
    let row=table.numberOfRows/2+(atTop ? 0:1),rect=table.rect(ofRow:row)
    let inset=clip.contentInsets.top
    table.scroll(NSPoint(x:table.visibleRect.minX,y:rect.midY-(atTop ? inset:table.visibleRect.height)))
    window.layoutIfNeeded()
    let before=table.visibleRect,hit=before.divided(atDistance:inset,from:.minYEdge).remainder.intersection(rect)
    guard !hit.isEmpty,hit.height<rect.height else{
        throw WorkError("Couldn’t partially clip row \(row) for the click check: \(rect) in \(before).")
    }
    let location=table.convert(NSPoint(x:hit.midX,y:hit.midY),to:nil)
    func event(_ type:NSEvent.EventType)->NSEvent {
        NSEvent.mouseEvent(with:type,location:location,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
            windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
    }
    let down=event(.leftMouseDown),up=event(.leftMouseUp)
    NSApp.postEvent(up,atStart:true)
    table.mouseDown(with:down)
    if let pending=NSApp.nextEvent(matching:.leftMouseUp,until:.distantPast,inMode:.default,dequeue:false),pending === up {
        _=NSApp.nextEvent(matching:.leftMouseUp,until:.distantPast,inMode:.default,dequeue:true)
        table.mouseUp(with:up)
    }
    window.layoutIfNeeded()
    guard table.selectedRow==row else{
        throw WorkError("Clicking partially visible row \(row) left row \(table.selectedRow) selected.")
    }
    guard table.visibleRect.origin==before.origin else{
        throw WorkError("Clicking partially visible row \(row) moved the table from \(before) to \(table.visibleRect).")
    }
    table.scrollRowToVisible(row)
    guard table.visibleRect.minY+inset<=rect.minY,table.visibleRect.maxY>=rect.maxY else{
        throw WorkError("Explicitly revealing row \(row) did not bring it into view after the click.")
    }
}

func verifyWindowForms(_ owner:WorkInspector)throws {
    let swatches=SortableDataTable(frame:.zero)
    for (index,field) in ["A · measured Lab","A · predicted Lab"].enumerated() {
        swatches.addSwatchColumn(before:String(index),description:field+" · Color-managed Lab preview")
    }
    guard swatches.tableColumns.map({$0.headerCell.accessibilityLabel() ?? ""})==["A, measured Lab swatch","A, predicted Lab swatch"] else{
        throw WorkError("VoiceOver must distinguish measured and predicted colors for the same profile.")
    }
    weak var watched:LiveTextField?
    autoreleasepool {
        let input=LiveTextField(string:""),confirm=NSButton()
        watched=input
        let gate=formGate(input,confirm:confirm,watching:[input]){input.stringValue.isEmpty ? "Required":nil}
        withExtendedLifetime(gate.view){}
    }
    guard watched==nil else{throw WorkError("A dismissed form retained a field captured by its validator.")}
    do {
        let input=LiveTextField(string:"Valid"),ok=NSButton()
        let gate=formGate(input,confirm:ok,watching:[input]){
            do {try TargetDestination.validateName(input.stringValue);return nil}
            catch{return error.localizedDescription}
        }
        gate.view.widthAnchor.constraint(equalToConstant:280).isActive=true
        gate.view.frame.size=gate.view.fittingSize
        guard let note=descendants(gate.view,NSTextField.self).first(where:{$0.accessibilityLabel()=="Problem with this form"}) else{
            throw WorkError("The naming form has no validation message.")
        }
        for name in [".Chart","-Chart",String(repeating:"A",count:181)] {
            input.stringValue=name;gate.refresh();gate.view.layoutSubtreeIfNeeded()
            let size=note.cell?.cellSize(forBounds:NSRect(x:0,y:0,width:note.bounds.width,height:300))
            guard !ok.isEnabled,!note.stringValue.isEmpty,note.toolTip==note.stringValue,
                  let size,size.height<=note.bounds.height+1,note.bounds.width>0 else{
                throw WorkError("A naming correction is missing or clipped at the minimum width.")
            }
        }
        input.stringValue="Valid";gate.refresh()
        guard ok.isEnabled,note.toolTip==nil else{throw WorkError("The previous name error survived a correction.")}
    }
    let parent=owner.window
    func dismiss(_ sheet:NSWindow) {
        parent.endSheet(sheet,returnCode:.cancel)
        let deadline=Date().addingTimeInterval(2)
        while parent.attachedSheet != nil,Date()<deadline{RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
    }
    func visible(_ view:NSView,in host:NSView)->Bool {
        view.window===host.window && !view.isHiddenOrHasHiddenAncestor && !view.bounds.isEmpty &&
            host.bounds.insetBy(dx:-1,dy:-1).contains(view.convert(view.bounds,to:host))
    }
    do {
        let sheet=NSAlert(),name=LiveTextField(string:"Cotton Rag")
        sheet.messageText="Rename paper"
        let rename=sheet.addButton(withTitle:"Rename")
        sheet.addButton(withTitle:"Cancel")
        let gate=formGate(name,confirm:rename,watching:[name]){name.stringValue.isEmpty ? "Enter a paper name.":nil}
        sheet.fitAccessory(gate.view,relativeTo:parent,preferredWidth:340)
        sheet.window.initialFirstResponder=name
        sheet.beginSheetModal(for:parent)
        defer{dismiss(sheet.window)}
        sheet.window.layoutIfNeeded()
        guard let host=sheet.window.contentView,visible(name,in:host),name.bounds.width>=min(340,parent.contentLayoutRect.width-48)-1 else{
            throw WorkError("The name field collapsed when AppKit presented the sheet.")
        }
    }
    func checkTable(fields:[String],rows:[[String]])throws->NSSize {
        owner.gridSheet("Table metadata",fields,rows)
        guard let sheet=parent.attachedSheet else{throw WorkError("Missing table detail window.")}
        defer{dismiss(sheet)}
        sheet.layoutIfNeeded()
        guard let host=sheet.contentView,let grid=descendants(host,WorkGrid.self).first,
              let done=descendants(host,NSButton.self).first(where:{$0.title=="Done"}),visible(done,in:host)
        else{throw WorkError("The table sheet hides its Done button.")}
        let last=grid.table.frameOfCell(atColumn:fields.count-1,row:rows.count-1)
        if rows.count>1{
            guard !grid.documentVisibleRect.contains(last),sheet.frame.width<=parent.frame.width+1,sheet.frame.height<=parent.contentLayoutRect.height+1 else{
                throw WorkError("The long table did not open within its window: sheet \(sheet.frame.size), window content \(parent.contentLayoutRect.size).")
            }
            grid.table.scrollRowToVisible(rows.count-1);grid.table.scrollColumnToVisible(fields.count-1)
        }
        guard !last.isEmpty,grid.table.visibleRect.insetBy(dx:-1,dy:-1).contains(last) else{
            throw WorkError("The final table cell is unreachable in the sheet: \(last) vs \(grid.table.visibleRect).")
        }
        return host.bounds.size
    }
    let short=try checkTable(fields:["Field","Value"],rows:[["Instrument","i1Pro"]])
    let fields=(1...16).map{"Measurement \($0)"}
    let long=try checkTable(fields:fields,rows:Array(repeating:fields,count:180))
    guard short.height<long.height,short.width<long.width else{throw WorkError("The two table sheets opened at the same size.")}

    let alert=NSAlert();alert.messageText="Choose completed scans";alert.informativeText="One completed scan per cut."
    alert.addButton(withTitle:"Continue");alert.addButton(withTitle:"Cancel")
    let entries=(1...60).map{NSTextField(string:"Scan \($0)")}
    let form=NSGridView(views:entries.enumerated().map{[NSTextField(labelWithString:"Cut \($0.offset+1)"),$0.element]})
    alert.fitAccessory(form,relativeTo:parent,preferredWidth:420);alert.beginSheetModal(for:parent)
    let sheet=alert.window
    do{
        defer{dismiss(sheet)}
        guard let scroll=alert.accessoryView as? NSScrollView,let document=scroll.documentView,let host=sheet.contentView,
              let first=entries.first else{throw WorkError("Missing scrollable form, fields or sheet content.")}
        func checkField(_ field:NSTextField)throws {
            let deadline=Date().addingTimeInterval(2)
            repeat{
                sheet.layoutIfNeeded()
                let rect=field.convert(field.bounds,to:document)
                if parent.attachedSheet===sheet,sheet.isVisible,!rect.isEmpty,field.window===sheet,
                   alert.buttons.allSatisfy({visible($0,in:host)}),scroll.documentVisibleRect.insetBy(dx:-1,dy:-1).contains(rect){return}
                RunLoop.current.run(until:Date().addingTimeInterval(0.01))
            }while Date()<deadline
            let frames=alert.buttons.map{$0.convert($0.bounds,to:host)}
            throw WorkError("Field \(field.stringValue) at \(field.convert(field.bounds,to:document)) exceeds viewport \(scroll.documentVisibleRect), or buttons \(frames) exceed sheet \(host.bounds).")
        }
        try checkField(first)
        guard abs(form.frame.width-scroll.contentSize.width)<=1,abs(document.frame.width-form.frame.width)<=1 else{
            throw WorkError("The form width \(form.frame.width) does not fit the sheet viewport \(scroll.contentSize.width).")
        }
        func focus(_ field:NSTextField)throws {
            guard !field.isHiddenOrHasHiddenAncestor,field.isEnabled,field.isEditable,sheet.makeFirstResponder(field),field.currentEditor() != nil else{
                throw WorkError("\(field.stringValue) cannot receive keyboard focus.")
            }
            field.scrollToVisible(field.bounds);try checkField(field)
        }
        entries[29].isHidden=true
        guard (try? focus(entries[29]))==nil else{throw WorkError("A hidden middle entry passed the visibility check.")}
        entries[29].isHidden=false
        for field in entries {try focus(field)}
    }
    do {
        let recovery=NSAlert(),name=String(repeating:"Cotton Rag 308 ",count:16)
        let paths=(1...40).map{"/Projects/\(name)/Reading \($0).ti3"}.joined(separator:"\n")
        let detail="Reconnect the drive and try again."
        recovery.messageText="Copy incomplete"
        recovery.addButton(withTitle:"Retry");recovery.addButton(withTitle:"Cancel")
        recovery.showLocations([("Partial copy of “"+name+"”",paths)],relativeTo:parent,detail:detail)
        recovery.beginSheetModal(for:parent)
        defer{dismiss(recovery.window)}
        recovery.window.layoutIfNeeded()
        guard let scroll=recovery.accessoryView as? NSScrollView,let document=scroll.documentView,
              let host=recovery.window.contentView else{throw WorkError("The long recovery list should scroll.")}
        let labels=descendants(document,NSTextField.self)
        guard let title=labels.first(where:{$0.stringValue.contains(name) && !$0.isSelectable}),title.bounds.height>30,
              labels.contains(where:{$0.stringValue==paths && $0.isSelectable && $0.bounds.width>200}),
              let last=labels.first(where:{$0.stringValue==detail && $0.isSelectable}) else{
            throw WorkError("Recovery needs a wrapping heading and selectable file locations and details.")
        }
        last.scrollToVisible(last.bounds)
        guard scroll.documentVisibleRect.insetBy(dx:-1,dy:-1).contains(last.convert(last.bounds,to:document)),
              recovery.buttons.allSatisfy({visible($0,in:host)}) else{throw WorkError("Recovery details or actions are out of reach.")}
    }

    try verifyFileInspectorTables(owner)

    let original=owner.work
    defer{owner.work=original}
    func gatedSheet(_ confirmTitle:String)throws->(sheet:NSWindow,confirm:NSButton,note:NSTextField) {
        guard let sheet=parent.attachedSheet,let host=sheet.contentView,
              let confirm=descendants(host,NSButton.self).first(where:{$0.title==confirmTitle}),
              let note=descendants(host,NSTextField.self).first(where:{$0.accessibilityLabel()=="Problem with this form"})
        else{throw WorkError("The \(confirmTitle) sheet should open with its button and a problem line.")}
        sheet.layoutIfNeeded();return (sheet,confirm,note)
    }
    func choose(_ popUp:NSPopUpButton,_ index:Int){popUp.selectItem(at:index);popUp.sendAction(popUp.action,to:popUp.target)}
    let csv=owner.scratch.appendingPathComponent("Six columns.csv")
    try "Red,Green,Blue,Lightness,Redness,Yellowness\n200,100,50,50,10,-10\n".write(to:csv,atomically:true,encoding:.utf8)
    let columns=owner.include(csv)
    guard let six=try owner.tableList(columns).first else{throw WorkError("The six-column CSV did not read as a table.")}
    owner.mapDialog(columns,six,index:0)
    do{
        let (sheet,confirm,note)=try gatedSheet("Use mapping")
        defer{if parent.attachedSheet===sheet{dismiss(sheet)}}
        guard !confirm.isEnabled else{throw WorkError("Interpret columns with no column chosen, expected Use mapping off at opening, got it on.")}
        let popUps=descendants(sheet.contentView!,LivePopUpButton.self)
        let picks=popUps.filter{$0.itemTitles.first=="Choose column"}.sorted{$0.convert($0.bounds,to:nil).minY>$1.convert($1.bounds,to:nil).minY}
        guard picks.count==6,let units=popUps.first(where:{$0.itemTitles.first=="Choose RGB range"}),
              let kind=popUps.first(where:{$0.itemTitles.first=="Choose measured values"}) else{
            throw WorkError("Interpret columns, expected six column pop-ups and the two unit pop-ups, got \(popUps.map(\.itemTitles)).")
        }
        guard picks.suffix(3).allSatisfy({!$0.isEnabled}) else{throw WorkError("Measurement columns should wait for a choice of measured units.")}
        choose(kind,1)
        guard picks.allSatisfy({$0.isEnabled}) else{throw WorkError("Choosing D50 Lab did not enable its measurement columns.")}
        for (i,p) in picks.enumerated() {choose(p,i+1)}
        choose(units,1)
        guard !confirm.isEnabled else{throw WorkError("Interpret columns with a 0–1 range for device values up to 200, expected Use mapping off, got it on.")}
        guard note.stringValue=="Check the values in data row 1 and the device range." else{throw WorkError("Interpret columns with a 0–1 range for device values up to 200, expected “Check the values in data row 1 and the device range.”, got “\(note.stringValue)”.")}
        choose(units,3)
        guard confirm.isEnabled else{throw WorkError("Interpret columns with a 0–255 range, expected Use mapping on, got it off with “\(note.stringValue)”.")}
        confirm.performClick(nil)
        let deadline=Date().addingTimeInterval(2)
        while owner.work.record.mappings[columns.id.uuidString+"/0"]==nil,Date()<deadline{RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
        let expected=ColumnMap(device:[0,1,2],measured:[3,4,5],xyz:false,maximum:255),stored=owner.work.record.mappings[columns.id.uuidString+"/0"]
        guard stored==expected else{throw WorkError("Confirming Interpret columns, expected the mapping \(expected) stored, got \(String(describing:stored)).")}
    }
    let printer=WorkFile(id:UUID(),path:"Proof printer.icc")
    owner.identifyEvidence(for:printer,side:1,reading:columns,index:0)
    do{
        let (sheet,confirm,note)=try gatedSheet("Record source")
        defer{dismiss(sheet)}
        guard descendants(sheet.contentView!,NSTextField.self).contains(where:{$0.stringValue.contains("Profile B · "+printer.name) && $0.stringValue.contains("Readings · "+columns.name+" · table 1")}),
              let origin=descendants(sheet.contentView!,LivePopUpButton.self).first,
              let reference=descendants(sheet.contentView!,LiveTextField.self).first(where:{$0.placeholderString=="Print ID, reading name or setup record"})
        else{throw WorkError("Record source should hold a Source pop-up and a Job reference field.")}
        guard origin.titleOfSelectedItem==PatchOrigin.Kind.unknown.rawValue else{throw WorkError("Record source with nothing recorded, expected Source to open on “\(PatchOrigin.Kind.unknown.rawValue)”, got “\(origin.titleOfSelectedItem ?? "")”.")}
        guard confirm.isEnabled else{throw WorkError("Record source on “Source not recorded” with no reference, expected Record source on, got it off.")}
        choose(origin,1)
        guard !confirm.isEnabled else{throw WorkError("Record source on “\(origin.titleOfSelectedItem ?? "")” with no reference, expected Record source off, got it on.")}
        guard note.stringValue=="Enter a job, reading or setup reference." else{throw WorkError("Record source with no reference, expected “Enter a job, reading or setup reference.”, got “\(note.stringValue)”.")}
        reference.stringValue="Run 12";reference.changed?(reference.stringValue)
        guard confirm.isEnabled else{throw WorkError("Record source with a reference typed, expected Record source on, got it off with “\(note.stringValue)”.")}
    }
    guard let bytes=CGColorSpace(name:CGColorSpace.sRGB)?.copyICCData() else{throw WorkError("Missing RGB reference for the proof geometry check.")}
    let file=owner.scratch.appendingPathComponent("Geometry reference.icc")
    try (bytes as Data).write(to:file);owner.work.record.a=owner.include(file).id
    try owner.configureProofPair(sameProfile:true)
    owner.work.record.proofPair?.points=(0..<32).map{ProofPoint(x:$0,y:0)}
    owner.inspectTransition(selection:nil)
    try awaitPredictionPanel(owner)
    guard let proof=parent.attachedSheet else{throw WorkError("Missing transition sheet.")}
    defer{dismiss(proof)}
    proof.layoutIfNeeded()
    guard let host=proof.contentView,let chart=descendants(host,ProofSlice.self).first,
          let scroll=chart.enclosingScrollView,let grid=descendants(host,WorkGrid.self).first,
          let changeSide=descendants(host,NSButton.self).first(where:{$0.title=="Inspect side B"}),
          let done=descendants(host,NSButton.self).first(where:{$0.title=="Done"}),done.enclosingScrollView==nil,
          visible(done,in:host),grid.table.visibleRect.maxY>=grid.table.rect(ofRow:5).maxY-1
    else{throw WorkError("The opening proof sheet clips its sample table or Done button.")}
    try verifyHeaderClearance(changeSide,in:proof)
    // The first layout still has the stack's provisional height during sheet presentation.
    RunLoop.current.run(until:Date().addingTimeInterval(0.4))
    try verifyHeaderClearance(changeSide,in:proof)
    proof.setContentSize(NSSize(width:host.bounds.width,height:proof.contentMinSize.height));proof.layoutIfNeeded()
    RunLoop.current.run(until:Date().addingTimeInterval(0.2))
    try verifyHeaderClearance(changeSide,in:proof)
    guard visible(done,in:host),let document=scroll.documentView,document.bounds.height>scroll.documentVisibleRect.height else{
        throw WorkError("The compact proof sheet cannot scroll while Done stays visible.")
    }
    print("Verified table sheets from \(short) to \(long), all 60 form rows, and the proof sheet at its opening and minimum heights.")
}

private func verifyFileInspectorTables(_ parent:WorkInspector)throws {
    let files=try (1...8).map{i in
        let url=parent.scratch.appendingPathComponent("Viewport \(i).csv")
        let data=(1...(i==8 ? 1200:1)).map{"\($0),patch"}.joined(separator:"\n")
        try ("Index,Label\n"+data+"\n").write(to:url,atomically:true,encoding:.utf8)
        return url
    }
    let work=try OpenWork.open(files)
    let owner=try WorkInspector(work:work,library:parent.library,projects:{[]},didKeep:{_,_,_ in})
    owner.start();defer{owner.window.close()}
    owner.go("Overview")
    guard let browse=descendants(owner.body,NSButton.self).first(where:{$0.title.hasPrefix("Browse files")}) else{
        throw WorkError("The overview is missing its file browser.")
    }
    browse.performClick(nil)
    guard let sheet=owner.window.attachedSheet,let content=sheet.contentView,
          let grid=descendants(content,WorkGrid.self).first,
          let inspect=descendants(content,NSButton.self).first(where:{$0.title=="Inspect file"}),
          let last=work.record.files.firstIndex(where:{$0.name=="Viewport 8.csv"}) else{throw WorkError("Missing sortable file chooser.")}
    grid.table.sortDescriptors=[NSSortDescriptor(key:"0",ascending:false)]
    grid.table.selectSourceRow(last)
    _=try owner.tableList(work.record.files[last])
    inspect.performClick(nil);owner.window.layoutIfNeeded()
    guard owner.work.record.selected==work.record.files[last].id,let rows=descendants(owner.body,WorkGrid.self).first else{throw WorkError("The sorted file selection opened the wrong table.")}
    for size in [NSSize(width:1180,height:780),NSSize(width:740,height:520)] {
        owner.window.setContentSize(size);owner.window.layoutIfNeeded()
        guard let doc=owner.outer.documentView,doc.bounds.height<=owner.outer.documentVisibleRect.height+1,
              rows.table.numberOfRows==1200,rows.documentVisibleRect.height<rows.table.bounds.height else{
            throw WorkError("The large file has competing vertical scroll areas at \(size): page \(owner.outer.documentView!.bounds.height), viewport \(owner.outer.documentVisibleRect.height), table \(rows.frame.height).")
        }
        for ascending in [true,false] {
            let table=rows.table
            table.sortDescriptors=[NSSortDescriptor(key:"0",ascending:ascending)]
            table.selectSourceRow(1199)
            let displayed=table.selectedRow
            guard table.selectedSourceRow==1199,displayed==(ascending ? 1199:0),
                  table.visibleRect.intersects(table.rect(ofRow:displayed)) else{
                throw WorkError("The last source row is unreachable after sorting the Index column at \(size).")
            }
        }
    }
    print("Verified a sorted Overview selection and a 1,200-row file with one vertical scroll range at two window sizes.")
}
