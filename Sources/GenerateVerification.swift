import AppKit

func generateList(_ name:String,in host:NSView)->NSTableView? {
    descendants(host,NSTableView.self).first{$0.accessibilityLabel()==name && !$0.isHiddenOrHasHiddenAncestor}
}

func generateListTitles(_ name:String,in host:NSView)->[String] {
    guard let list=generateList(name,in:host) else{return []}
    return (0..<list.numberOfRows).compactMap{list.dataSource?.tableView?(list,objectValueFor:list.tableColumns.first,row:$0) as? String}
}

func makeGenerateVerificationProject(in root:URL)throws->ProfileProject {
    var project=ProfileProject(id:UUID())
    project.name="Daguerre Canvas · target study"
    project.condition=["printerMake":"Canon","printerModel":"PRO-6600","paperName":"Daguerre Canvas"]
    let exports=root.appendingPathComponent("Target exports")
    try FileManager.default.createDirectory(at:exports,withIntermediateDirectories:true)
    let older=exports.appendingPathComponent("Canvas proof 01"),latest=exports.appendingPathComponent("Canvas proof 02")
    let capacity=try TargetExport.supplementalCapacity(width:100,height:120,margin:6,instrument:"i1",sixteenBit:false).nominal
    let total=2*capacity+1
    let preset=TargetPreset(fields:["width":"100","height":"120","total":String(total),"margin":"6","scale":"1","gapScale":"1","dpi":"45"],
                            menus:["instrument":8,"feed":1,"cuts":0,"basis":0,"guide":2,"source":1,"format":1],rulerSpan:120,manualSpan:120,
                            calibration:nil,plannerTotal:total,validation:0,repeats:0,boundary:12)
    let job=TargetExport(printCondition:project.condition,preset:preset,total:total,capacity:capacity,pages:3,width:100,fullLength:120,
                         finalLength:95,scanSpan:120,across:false,argyll:false,flags:["-ii1","-t45","-M6","-R17"])
    try job.write(to:latest,chartName:"Canvas")
    // The duplicate TI2 tests whether handoff keeps the selected export’s own files
    try FileManager.default.createDirectory(at:older,withIntermediateDirectories:false)
    for ext in ["ti2","tif"] {
        try FileManager.default.copyItem(at:latest.appendingPathComponent("Canvas-final."+ext),to:older.appendingPathComponent("Legacy chart."+ext))
    }
    project.total=total;project.source=1;project.layout=preset
    project.targets=[exports.appendingPathComponent("Offline export"),older,latest]
    return project
}

func verifyGenerateWorkspace(in window:NSWindow,project:ProfileProject,output:URL,showGenerate:()->Void,chosen:()->URL?)throws {
    guard let host=window.contentView else{throw WorkError("Missing Generate workspace.")}
    let latest=project.targets[2],older=project.targets[1]
    func wait(_ description:String,until condition:()->Bool)throws {
        let deadline=Date().addingTimeInterval(20)
        repeat{
            window.layoutIfNeeded()
            if condition(){return}
            RunLoop.current.run(until:Date().addingTimeInterval(0.02))
        }while Date()<deadline
        try? captureWindow(window,to:output.appendingPathComponent("Generate - failure.png"))
        let status=visible(NSTextField.self).map(\.stringValue).filter{!$0.isEmpty}.prefix(26)
        throw WorkError("Generate verification: "+description+" Window: "+window.title+"; selected reference: "+(chosen()?.path ?? "none")+"; "+status.joined(separator:" | "))
    }
    func visible<T:NSView>(_ type:T.Type)->[T]{descendants(host,type).filter{!$0.isHiddenOrHasHiddenAncestor}}
    func menu(_ label:String)->NSPopUpButton?{visible(NSPopUpButton.self).first{$0.accessibilityLabel()==label}}
    func choose(_ label:String,_ index:Int)throws {
        if let list=generateList(label,in:host),(0..<list.numberOfRows).contains(index) {
            list.selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false);return
        }
        guard let picker=menu(label),picker.itemArray.indices.contains(index) else{throw WorkError("Missing choice in "+label)}
        picker.selectItem(at:index);_=picker.sendAction(picker.action,to:picker.target)
    }
    func button(_ title:String)->NSButton?{visible(NSButton.self).first{$0.title==title}}
    func preview(_ name:String)->Bool {visible(NSImageView.self).contains{$0.image != nil && $0.accessibilityLabel()==name}}
    func mode(_ tab:GenerateWorkspace.Tab)throws {
        guard let pages=visible(PageNavigation.self).first(where:{$0.accessibilityLabel()=="Generate Target page"}),
              let index=GenerateWorkspace.Tab.allCases.firstIndex(of:tab),pages.isEnabled(forSegment:index) else{
            throw WorkError("Missing Generate Target tab "+tab.rawValue)
        }
        pages.selectedSegment=index;_=pages.sendAction(pages.action,to:pages.target)
    }
    func action(_ id:String)->NSButton? {visible(NSButton.self).first{$0.identifier?.rawValue==id}}
    let fullPages=["Canvas-full_01.tif","Canvas-full_02.tif"],references=["Canvas-full.ti2","Canvas-final.ti2"]
    try wait("The current export must show its two full cuts and their common TI2.") {
        generateList("Saved target",in:host)?.numberOfRows==3 && menu("Measurement reference")?.itemTitles==references && generateListTitles("Print file",in:host)==fullPages
    }
    try choose("Print file",1)
    try wait("Selecting the second TIFF must display that raster."){preview(fullPages[1])}
    let firstCount=try WorkTable.read(latest.appendingPathComponent(references[0]),indexOnly:true).first!.rows.count
    // A fixture created under /var may be reported under /private/var
    let revealed=button("Show in Finder")?.toolTip.map{URL(fileURLWithPath:$0).standardizedFileURL}
    guard button("Record print for 2 files…")?.isEnabled==true,button("Measure "+firstCount.formatted()+" patches…")?.isEnabled==true,
          revealed==latest.appendingPathComponent(fullPages[1]).standardizedFileURL else{
        throw WorkError("Selecting TIFF 2 changed the scope of the reference actions or Finder.")
    }
    guard let exports=generateList("Saved target",in:host),let viewport=exports.enclosingScrollView,
          let lastCell=exports.view(atColumn:0,row:2,makeIfNecessary:true) as? NSTableCellView,let lastName=lastCell.textField,
          viewport.documentVisibleRect.insetBy(dx:-1,dy:-1).contains(lastName.convert(lastName.bounds,to:exports)) else{
        throw WorkError("The last entry in a three-target history clips at regular width.")
    }
    try captureWindow(window,to:output.appendingPathComponent("Generate - saved cuts.png"))
    let originalFrame=window.frame
    try mode(.output)
    try wait("The prepared roll layout never appeared."){visible(LayoutPaper.self).contains{$0.identifier?.rawValue=="generatePreview" && $0.proof != nil}}
    guard let canvas=visible(LayoutPaper.self).first(where:{$0.identifier?.rawValue=="generatePreview"}),
          let cuts=visible(NSSegmentedControl.self).first(where:{$0.identifier?.rawValue=="generateCutPicker"}),cuts.segmentCount>=2 else{
        throw WorkError("The prepared roll needs selectable cuts.")
    }
    func selectCut(_ i:Int){cuts.selectedSegment=i;_=cuts.sendAction(cuts.action,to:cuts.target)}
    func fact(_ id:String)->String?{visible(NSTextField.self).first{$0.identifier?.rawValue==id}?.stringValue}
    selectCut(0)
    try wait("First cut preview or dimensions missing."){canvas.proof != nil && canvas.media.height==120}
    let capacity=(project.total-1)/2
    guard fact("generateSummary")=="\(project.total) patches on 3 roll cuts",
          fact("generatePageDetail")?.contains(" in ")==true,
          fact("generatePageDetail")?.hasSuffix("\(capacity) patches")==true,
          visible(NSTextField.self).contains(where:{$0.stringValue.hasSuffix("target-full")}) else{throw WorkError("The first cut, command or patch counts disagree with the Argyll fixture.")}
    try captureWindow(window,to:output.appendingPathComponent("Generate - full roll cut.png"))
    selectCut(cuts.segmentCount-1)
    try wait("The last draft cut did not use its shorter prepared raster and scale.") {
        canvas.proof != nil && canvas.media.height<120 && canvas.media.width==100 && canvas.referenceLength==120
    }
    let length=dimensionValue(2*120+canvas.media.height)
    guard cuts.segmentCount==3,fact("generatePageDetail")?.hasSuffix("1 patch")==true,
          visible(NSTextField.self).contains(where:{$0.stringValue.hasSuffix("target-final")}),
          fact("generateMedia")?.contains(length+" mm of roll")==true else{
        throw WorkError("The last patch and the two full cuts must account for the displayed roll length.")
    }
    try captureWindow(window,to:output.appendingPathComponent("Generate - current roll.png"))
    window.setFrame(NSRect(origin:window.frame.origin,size:window.minSize),display:true);window.layoutIfNeeded()
    for id in ["generateSummary","generateMedia","generatePageDetail"] {
        guard let field=visible(NSTextField.self).first(where:{$0.identifier?.rawValue==id}),
              field.frame.height>=field.intrinsicContentSize.height-0.5,field.frame.height>0,
              canvas.frame.height>=215,cuts.selectedSegment==2 else{throw WorkError("Compact Output clipped "+id+" or changed the selected cut.")}
    }
    try captureWindow(window,to:output.appendingPathComponent("Generate - compact.png"))
    window.setFrame(originalFrame,display:true)
    try mode(.design)
    guard button("Patch Recipes…") != nil,button("Scale with total") != nil,
          ["Slots reserved for validation","Slots reserved for repeats","Gray-axis patches"].allSatisfy({name in visible(FormTextField.self).contains{$0.accessibilityLabel()==name}}),
          menu("Start with")?.itemTitles==["Patch count","Sheet allowance","Roll allowance","Saved patches…"] else{
        throw WorkError("Patch Design lost its recipe, allocation or starting choices.")
    }
    func arrangement()->NSSegmentedControl? {
        visible(NSSegmentedControl.self).first{$0.segmentCount==2 && $0.label(forSegment:1)=="Strips"}
    }
    try wait("Patch Design has no arrangement picker."){arrangement() != nil}
    for index in [1,0] {
        guard let picker=arrangement() else{throw WorkError("Missing patch arrangement.")}
        picker.selectedSegment=index;_=picker.sendAction(picker.action,to:picker.target)
        try mode(.layout);try mode(.design)
        try wait("Patch Design forgot the chosen arrangement."){arrangement()?.selectedSegment==index && PhysicalPatchSelection().overview==(index==0)}
    }
    try mode(.layout)
    window.layoutIfNeeded()
    guard let item=window.toolbar?.items.first(where:{$0.itemIdentifier.rawValue=="generateTargets"}),
          let command=item.view as? NSButton,command.title=="Generate Targets…",
          command.frame.width>=ceil(command.attributedTitle.size().width),command.isEnabled==item.isEnabled else{
        throw WorkError("Target Layout clipped the Generate Targets command or showed an outdated state.")
    }
    func chooseSection(_ name:String,_ labels:[String],_ index:Int)throws {
        guard let tabs=visible(PageNavigation.self).first(where:{$0.accessibilityLabel()==name}),
              (0..<tabs.segmentCount).compactMap({tabs.label(forSegment:$0)})==labels else{
            throw WorkError("Missing "+name)
        }
        tabs.selectedSegment=index;_=tabs.sendAction(tabs.action,to:tabs.target);window.layoutIfNeeded()
    }
    let layout=["Media","Reader","Placement"],outputTabs=["Files","Encoding"]
    try chooseSection("Layout tabs",layout,0)
    guard menu("Start with")?.indexOfSelectedItem==0,menu("Media feed")?.indexOfSelectedItem==1 else{
        throw WorkError("Target Layout did not retain the patch count and roll feed.")
    }
    try chooseSection("Layout tabs",layout,1)
    guard menu("Instrument") != nil,menu("Packing") != nil else{throw WorkError("Reader lost instrument or packing choices.")}
    try chooseSection("Layout tabs",layout,2)
    guard menu("Scan direction") != nil,menu("Patch labels") != nil else{throw WorkError("Placement lost direction or labels.")}
    try mode(.output)
    try chooseSection("Output tabs",outputTabs,0)
    guard menu("Format")?.itemTitles==["16-bit TIFF","8-bit TIFF","PostScript","EPS"],menu("Calibration")?.itemTitles==["None","Apply and Embed","Embed Only"] else{
        throw WorkError("File settings lost print formats or calibration modes.")
    }
    try wait("Output did not return to the verified layout."){button("Generate Targets…")?.isEnabled==true}
    guard let name=visible(LiveTextField.self).first(where:{$0.accessibilityLabel()=="Target name"}),
          !name.stringValue.isEmpty,let generate=button("Generate Targets…") else{throw WorkError("Missing target name or generation command.")}
    let suggested=name.stringValue
    name.stringValue="  ";name.changed?(name.stringValue)
    guard !generate.isEnabled else{throw WorkError("Generation accepted a blank target name.")}
    name.stringValue=suggested;name.changed?(suggested)
    guard generate.isEnabled else{throw WorkError("Generation did not recover after fixing a target name.")}
    try chooseSection("Output tabs",outputTabs,1)
    guard menu("Verbose log") != nil,menu("CMY encoding")==nil,menu("CUPS CMM ticket")==nil,
          visible(NSTextField.self).contains(where:{$0.stringValue=="CUPS tickets apply to PostScript and EPS."}) else{
        throw WorkError("TIFF Encoding exposed unavailable settings or hid diagnostics.")
    }
    try mode(.saved)
    try wait("Returning from the draft lost the selected saved TIFF."){preview(fullPages[1])}
    try choose("Measurement reference",1)
    try wait("The final TI2 must show only its own short-cut TIFF."){preview("Canvas-final.tif")}
    guard let record=button("Record print for 1 file…"),record.isEnabled else{throw WorkError("Cannot record a print from the selected cut.")}
    record.performClick(nil)
    try wait("Record Print opened the wrong occurrence of the final TI2.") {
        chosen()?.standardizedFileURL==latest.appendingPathComponent("Canvas-final.ti2").standardizedFileURL &&
            button("Show Reference in Finder")?.toolTip.map{URL(fileURLWithPath:$0).standardizedFileURL}==latest.appendingPathComponent("Canvas-final.ti2").standardizedFileURL
    }
    showGenerate()
    try wait("Returning to Generate lost its saved exports."){generateList("Saved target",in:host)?.numberOfRows==3}
    try choose("Saved target",1)
    try wait("The legacy export must identify the unverified TIFF without presenting it as the original.") {
        visible(NSTextField.self).contains{$0.stringValue.hasPrefix("No saved checksum identifies Legacy chart.tif")} &&
            !preview("Legacy chart.tif") && !preview("Canvas-final.tif")
    }
    guard let measure=button("Measure 1 patch…"),measure.isEnabled else{throw WorkError("Cannot measure the selected legacy target.")}
    measure.performClick(nil)
    try wait("Measure resolved the duplicate digest to the wrong saved export.") {
        chosen()?.standardizedFileURL==older.appendingPathComponent("Legacy chart.ti2").standardizedFileURL && window.title=="Measure & review"
    }
    showGenerate()
    try wait("The export list disappeared."){generateList("Saved target",in:host) != nil}
    try choose("Saved target",2)
    try wait("An offline export retained the previous target or its actions.") {
        visible(NSTextField.self).contains{$0.stringValue.contains(project.targets[0].path) && $0.stringValue.contains("Reconnect")} &&
            action("recordReference")?.isEnabled != true && action("measureReference")?.isEnabled != true && !preview("Legacy chart.tif")
    }
    try FileManager.default.removeItem(at:latest.appendingPathComponent(fullPages[1]))
    try choose("Saved target",0)
    try wait("A missing TIFF disappeared from its manifest-backed cut list."){generateListTitles("Print file",in:host)==fullPages}
    try choose("Print file",1)
    try wait("A missing cut showed a different image or offered to reveal it.") {
        !visible(NSImageView.self).contains{fullPages.contains($0.accessibilityLabel() ?? "") && $0.image != nil} &&
            visible(NSTextField.self).contains{$0.stringValue.contains(latest.appendingPathComponent(fullPages[1]).path) && $0.stringValue.contains("Restore")} &&
            button("Show in Finder")?.isEnabled==false && button("Record print for 2 files…")?.isEnabled==true
    }
    try FileManager.default.removeItem(at:latest.appendingPathComponent(references[1]))
    try choose("Saved target",1);try choose("Saved target",0)
    try wait("A missing measurement reference disappeared from its export."){menu("Measurement reference")?.itemTitles==references}
    try choose("Measurement reference",1)
    try wait("A missing TI2 must disable handoff and keep its printable TIFF identifiable.") {
        visible(NSTextField.self).contains{$0.stringValue=="Measurement reference missing."} &&
            action("measureReference")?.isEnabled==false && action("recordReference")?.isEnabled==false && preview("Canvas-final.tif")
    }
    try mode(.output)
    try chooseSection("Output tabs",outputTabs,1)
    try choose("Verbose log",0)
    try chooseSection("Output tabs",outputTabs,0)
    func start(_ title:String)throws->NSButton {
        try wait("Generate did not become available before "+title){button("Generate Targets…")?.isEnabled==true}
        button("Generate Targets…")?.performClick(nil)
        guard let form=window.attachedSheet?.contentView,
              let field=descendants(form,LiveTextField.self).first(where:{$0.accessibilityLabel()=="Target name"}),
              let confirm=descendants(form,NSButton.self).first(where:{$0.title=="Generate in Project"}) else{
            throw WorkError("Generate Targets did not offer the disposable project folder.")
        }
        field.stringValue=title;field.changed?(title)
        guard confirm.isEnabled else{throw WorkError("Generate in Project rejected "+title)}
        confirm.performClick(nil)
        // A small export can finish on the next run loop turn
        let deadline=Date().addingTimeInterval(4)
        while button("Generating…")==nil,Date()<deadline {
            _=RunLoop.current.run(mode:.default,before:Date().addingTimeInterval(0.01))
        }
        window.layoutIfNeeded()
        guard button("Generating…")?.isEnabled==false,let cancel=button("Cancel"),cancel.isEnabled,
              visible(NSProgressIndicator.self).contains(where:{$0.accessibilityLabel()=="Task in progress" && !$0.visibleRect.isEmpty}),
              visible(NSTextField.self).contains(where:{$0.stringValue=="Generating "+title || $0.stringValue.hasPrefix(title+" · ")}) else{
            throw WorkError("Generating "+title+" did not immediately disable Generate and show the task, spinner and Cancel.")
        }
        return cancel
    }
    let interrupted="Canvas-cancel",live="Canvas-live"
    let cancel=try start(interrupted)
    guard let stop=cancel.action,NSApp.sendAction(stop,to:cancel.target,from:cancel),!cancel.isEnabled else{
        throw WorkError("Cancel did not acknowledge the active target.")
    }
    try wait("A canceled target did not finish or release Generate.") {
        button("Generate Targets…")?.isEnabled==true &&
        visible(NSTextField.self).contains{$0.stringValue=="Canceled "+interrupted+" before publication."}
    }
    _=try start(live)
    guard let item=NSApp.mainMenu?.item(withTitle:"View")?.submenu?.item(withTitle:"Show Task Log"),
          item.isEnabled,let show=item.action,NSApp.sendAction(show,to:item.target,from:item),
          let panel=NSApp.windows.first(where:{$0.isVisible && $0.title=="Task Log"}),let log=panel.contentView else{
        throw WorkError("View → Show Task Log failed during target generation.")
    }
    defer{panel.close()}
    guard let text=descendants(log,NSTextView.self).first(where:{$0.accessibilityLabel()=="Task output"}),
          descendants(log,NSPopUpButton.self).contains(where:{$0.titleOfSelectedItem?.hasPrefix("Generating "+live+" · ")==true}),
          !text.string.contains("Saved "+live+" · ") else{throw WorkError("Task Log did not open on the running target.")}
    try wait("The target did not report its saved location in the footer and Task Log.") {
        text.string.contains("Saved "+live+" · ") && visible(NSTextField.self).contains{$0.stringValue.hasPrefix("Saved "+live+" · ")}
    }
    guard let saved=chosen()?.deletingLastPathComponent(),saved.lastPathComponent==live,
          saved.resolvingSymlinksInPath().path.hasPrefix(output.resolvingSymlinksInPath().path+"/"),
          !FileManager.default.fileExists(atPath:saved.deletingLastPathComponent().appendingPathComponent(interrupted).path),
          !ChartAssets.generatedPrintFiles(in:saved).isEmpty else{
        throw WorkError("Generate published the canceled target or failed to select the completed project target.")
    }
    let report=try String(contentsOf:saved.appendingPathComponent("generation.log"),encoding:.utf8)
    guard let geometry=report.split(whereSeparator:{$0.isNewline}).first(where:{$0.contains("Test patches per row = ")}),
          text.string.contains("printtarg "),text.string.contains(String(geometry)),
          button("Cancel")==nil,descendants(log,NSButton.self).contains(where:{$0.title=="Save Full Log…" && $0.isEnabled}) else{
        throw WorkError("Task Log lost the printtarg command, its reported row count, or the ability to save the transcript.")
    }
    print("Verified Generate cancellation, immediate busy feedback and View → Show Task Log through printtarg output and saved target registration.")
    print("Verified Generate draft cuts, saved roll references, missing print files and offline folders, legacy exports and exact Record Print / Measure handoffs.")
}
