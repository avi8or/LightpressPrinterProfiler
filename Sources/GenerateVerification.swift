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
    let capacity=try TargetExport.supplementalSheetCapacity(width:100,height:120,margin:6,instrument:"i1",sixteenBit:false)
    let total=2*capacity+1
    let preset=TargetPreset(fields:["width":"100","height":"120","total":String(total),"margin":"6","scale":"1","gapScale":"1","dpi":"45"],
                            menus:["instrument":1,"feed":1,"cuts":0,"basis":0,"guide":2,"source":1],rulerSpan:120,manualSpan:120,
                            calibration:nil,plannerTotal:total,validation:0,repeats:0,boundary:12)
    let job=TargetExport(printCondition:project.condition,preset:preset,total:total,capacity:capacity,pages:3,width:100,fullLength:120,
                         finalLength:95,scanSpan:120,across:false,argyll:false,flags:["-ii1","-t45","-M6","-R17"])
    try job.write(to:latest,chartName:"Canvas")
    // The old export has the same TI2 bytes as the latest final cut, different print filenames, and no manifest.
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
        let status=visible(NSTextField.self).map(\.stringValue).filter{!$0.isEmpty}.suffix(15)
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
    func mode(_ index:Int)throws {
        guard let picker=visible(NSSegmentedControl.self).first(where:{$0.accessibilityLabel()=="Generate view"}),picker.segmentCount==2 else{throw WorkError("Missing Current layout / Generated targets control.")}
        picker.selectedSegment=index;_=picker.sendAction(picker.action,to:picker.target)
    }
    let fullPages=["Canvas-full_01.tif","Canvas-full_02.tif"],references=["Canvas-full.ti2","Canvas-final.ti2"]
    try wait("The current export must show its two full cuts and their common TI2.") {
        generateList("Saved target",in:host)?.numberOfRows==3 && menu("Measurement reference")?.itemTitles==references && generateListTitles("Print file",in:host)==fullPages
    }
    try choose("Print file",1)
    try wait("Selecting the second TIFF must display that raster."){preview(fullPages[1])}
    guard let exports=generateList("Saved target",in:host),let viewport=exports.enclosingScrollView,
          let lastCell=exports.view(atColumn:0,row:2,makeIfNecessary:true) as? NSTableCellView,let lastName=lastCell.textField,
          viewport.documentVisibleRect.insetBy(dx:-1,dy:-1).contains(lastName.convert(lastName.bounds,to:exports)) else{
        throw WorkError("The last entry in a three-target history clips at regular width.")
    }
    try captureWindow(window,to:output.appendingPathComponent("Generate - saved cuts.png"))
    let originalFrame=window.frame
    try mode(0)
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
          fact("generatePageDetail")?.hasSuffix("\(capacity) patches")==true else{throw WorkError("The first cut and job patch counts disagree with the Argyll fixture.")}
    try captureWindow(window,to:output.appendingPathComponent("Generate - full roll cut.png"))
    selectCut(cuts.segmentCount-1)
    try wait("The last draft cut did not use its shorter prepared raster and scale.") {
        canvas.proof != nil && canvas.media.height<120 && canvas.media.width==100 && canvas.referenceLength==120
    }
    let length=dimensionValue(2*120+canvas.media.height)
    guard cuts.segmentCount==3,fact("generatePageDetail")?.hasSuffix("1 patch")==true,
          fact("generateMedia")?.contains(length+" mm of roll")==true else{
        throw WorkError("The last patch and the two full cuts must account for the displayed roll length.")
    }
    try captureWindow(window,to:output.appendingPathComponent("Generate - current roll.png"))
    window.setFrame(NSRect(origin:window.frame.origin,size:window.minSize),display:true);window.layoutIfNeeded()
    try captureWindow(window,to:output.appendingPathComponent("Generate - compact.png"))
    window.setFrame(originalFrame,display:true)
    try mode(1)
    try wait("Returning from the draft lost the selected saved TIFF."){preview(fullPages[1])}
    try choose("Measurement reference",1)
    try wait("The final TI2 must show only its own short-cut TIFF."){preview("Canvas-final.tif")}
    guard let record=button("Record Print…"),record.isEnabled else{throw WorkError("Cannot record a print from the selected cut.")}
    record.performClick(nil)
    try wait("Record Print opened the wrong occurrence of the final TI2.") {
        chosen()?.standardizedFileURL==latest.appendingPathComponent("Canvas-final.ti2").standardizedFileURL &&
            button("Show Reference in Finder")?.toolTip.map{URL(fileURLWithPath:$0).standardizedFileURL}==latest.appendingPathComponent("Canvas-final.ti2").standardizedFileURL
    }
    showGenerate()
    try wait("Returning to Generate lost its saved exports."){generateList("Saved target",in:host)?.numberOfRows==3}
    try choose("Saved target",1)
    try wait("The legacy export did not show its original print file."){preview("Legacy chart.tif")}
    guard let measure=button("Measure…"),measure.isEnabled else{throw WorkError("Cannot measure the selected legacy target.")}
    measure.performClick(nil)
    try wait("Measure resolved the duplicate digest to the wrong saved export.") {
        chosen()?.standardizedFileURL==older.appendingPathComponent("Legacy chart.ti2").standardizedFileURL && window.title=="Measure & review"
    }
    showGenerate()
    try wait("The export list disappeared."){generateList("Saved target",in:host) != nil}
    try choose("Saved target",2)
    try wait("An offline export retained the previous target or its actions.") {
        visible(NSTextField.self).contains{$0.stringValue=="Saved target folder unavailable."} &&
            button("Record Print…")?.isEnabled != true && button("Measure…")?.isEnabled != true && !preview("Legacy chart.tif")
    }
    try FileManager.default.removeItem(at:latest.appendingPathComponent(fullPages[1]))
    try choose("Saved target",0)
    try wait("A missing TIFF disappeared from its manifest-backed cut list."){generateListTitles("Print file",in:host)==fullPages}
    try choose("Print file",1)
    try wait("A missing cut showed a different image or offered to reveal it.") {
        !visible(NSImageView.self).contains{fullPages.contains($0.accessibilityLabel() ?? "") && $0.image != nil} &&
            visible(NSTextField.self).contains{$0.stringValue=="Print file missing."} &&
            button("Show in Finder")?.toolTip.map{URL(fileURLWithPath:$0).standardizedFileURL} != latest.appendingPathComponent(fullPages[1]).standardizedFileURL
    }
    try FileManager.default.removeItem(at:latest.appendingPathComponent(references[1]))
    try choose("Saved target",1);try choose("Saved target",0)
    try wait("A missing measurement reference disappeared from its export."){menu("Measurement reference")?.itemTitles==references}
    try choose("Measurement reference",1)
    try wait("A missing TI2 must disable handoff and keep its printable TIFF identifiable.") {
        visible(NSTextField.self).contains{$0.stringValue=="Measurement reference missing."} &&
            button("Measure…")?.isEnabled==false && button("Record Print…")?.isEnabled==false && preview("Canvas-final.tif")
    }
    print("Verified Generate draft cuts, saved roll references, missing print files and offline folders, legacy exports and exact Record Print / Measure handoffs.")
}
