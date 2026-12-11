import AppKit

private func verifySpotRepeatContexts()throws {
    func check(_ passes:Bool,_ message:String)throws {if !passes{throw WorkError("Spot repeat measurements: "+message)}}
    var state=SpotReadState()
    state.started(condition:"M1");state.perSample=4
    func measure(_ y:Double,paper:String?=nil,white:SIMD3<Double> = SIMD3(0.9642,1,0.8249)) {
        state.selectedPaper=paper
        let xyz=SIMD3(y*0.9,y,y*0.8),relative=xyz/white
        _=state.apply(.reading(xyz:[xyz.x*100,xyz.y*100,xyz.z*100],lab:labFromRelativeXYZ(relative.x,relative.y,relative.z)))
    }
    for y in [0.1,0.2,0.3,0.4]{measure(y,paper:"Cotton Rag")}
    try check(state.samples.map(\.readings.count)==[4] && state.current?.name=="Sample 1","four repeats on one paper white")
    state.renameGroup(state.readings[0].group,to:"Cotton proof")
    state.setUsed(false,reading:4)
    let expected=labFromXYZ(0.18,0.2,0.16)
    try check(state.current?.lab.map{workDE00($0,expected)<0.00001}==true,"excluded observation altered the mean")
    measure(0.4,paper:"Cotton Rag");measure(0.4,paper:"Baryta");measure(0.4)
    try check(state.samples.map(\.readings.count)==[1,1,1,4] && state.current?.name=="Sample 4","full sample, new white and uncompensated reading")
    var advanced=SpotOptions();advanced.values=["-Q":"1964_10","-i":"D65","-w":"On"];state.basis=advanced.basis
    let white=SIMD3(0.95047,1,1.08883)
    for y in [0.001,0.002,0.1,0.3]{measure(y,white:white)}
    let y=0.403/4,relative=SIMD3(y*0.9,y,y*0.8)/white
    let other=labFromRelativeXYZ(relative.x,relative.y,relative.z)
    try check(state.current?.used.count==4 && state.current?.lab.map{workDE00($0,other)<0.00001}==true,"alternate observer and Lab white changed the XYZ mean")
    measure(0.4,white:white);state.newSample();measure(0.4,white:white)
    state.started(condition:"M0");measure(0.4,white:white)
    try check(state.current?.name=="Sample 8" && state.samples.count==8,"explicit sample change and M0 reconnect")
    var restored=SpotReadState()
    try restored.restore(state.readings)
    try check(restored.samples==state.samples && restored.csv==state.csv,"archive lost grouping, labels or exclusions")
    _=state.apply(.feedback("'H' Command ignored"));try check(state.highResolutionSupported==false,"unsupported resolution stayed available")
    state.started(condition:"M1");try check(state.highResolutionSupported==nil,"a new instrument inherited the previous capability")
    _=state.apply(.feedback("Instrument set to high resolution spectrum mode"));try check(state.highResolutionSupported==true,"missing positive resolution acknowledgement")
    var compensated=SpotReadState();compensated.perSample=4
    func storeWhite(_ key:String){compensated.pendingPaper=(key,"Rag");compensated.usePaperKey(key);_=compensated.apply(.feedback("FWA content = 1"))}
    storeWhite("A");storeWhite("B")
    for key in ["a","a","b"] {
        compensated.usePaperKey(key);_=compensated.apply(.reading(xyz:[20,20,20],lab:expected))
    }
    try check(compensated.samples.map(\.readings.count)==[1,2] && Set(compensated.readings.compactMap(\.paperWhiteID)).count==2,"distinct measured whites with the same stock name were combined")
}

private func verifySpotComparisons(in root:URL)throws {
    func check(_ test:Bool,_ message:String)throws {if !test{throw WorkError("Spot comparison: "+message)}}
    var state=SpotReadState();state.started(condition:"M1");state.perSample=3
    for y in [0.12,0.28,0.54] {let lab=labFromXYZ(y,y,y);_=state.apply(.reading(xyz:[y*100,y*100,y*100],lab:lab))}
    state.setUsed(false,reading:1);state.renameGroup(state.readings[0].group,to:"Proof")
    state.started(condition:"M0");_=state.apply(.reading(xyz:[72,72,72],lab:labFromXYZ(0.72,0.72,0.72)))
    state.renameGroup(state.readings[3].group,to:"Proof")
    let archive=SpotReadPage.Archive(version:1,name:"Two papers",readings:state.readings)
    let comparisonFolder=root.appendingPathComponent("Comparison project",isDirectory:true)
    try FileManager.default.createDirectory(at:comparisonFolder,withIntermediateDirectories:true)
    let file=comparisonFolder.appendingPathComponent("Two papers.lightpressspot");try JSONEncoder().encode(archive).write(to:file)
    let inputs=try ComparisonInput.samples(in:file),report=ReadingComparison(inputs:inputs,baseline:inputs[1].id)
    let expected=labFromXYZ(0.41,0.41,0.41)
    try check(inputs.count==2 && inputs[0].id != inputs[1].id && !state.readings.contains(where:{$0.id==inputs[1].id}),"equal names confused sample and member identities")
    try check(inputs[1].members?.map(\.used)==[false,true,true] && workDE00(inputs[1].lab!,expected)<1e-7,"imported sample differs from the displayed XYZ mean")
    try check(report.results().first?.condition=="M1 → M0" && abs(report.results()[0].median!-workDE00(expected,inputs[0].lab!))<1e-7,"mixed-condition sample delta")
    let saved=try JSONDecoder().decode(ReadingComparison.self,from:JSONEncoder().encode(report.snapshot()))
    try check(saved.csv==report.csv && saved.csv.contains("excluded") && saved.csv.contains(state.readings[0].id.uuidString),"aggregate provenance did not round-trip")
    let document=ComparisonWindow()
    document.show([])
    func command(_ title:String)throws->NSButton{
        guard let body=document.window.contentView,let button=descendants(body,NSButton.self).first(where:{$0.title==title}) else{throw WorkError("Missing comparison action "+title)}
        return button
    }
    func waitFor(_ test:()->Bool)throws {
        let end=Date().addingTimeInterval(3)
        while !test(),Date()<end{RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
        try check(test(),"comparison sheet did not finish")
    }
    try check(try !command("Save Comparison…").isEnabled && !command("Export CSV…").isEnabled && command("Add Files…").isEnabled,"empty comparison allowed an invalid archive or hid file import")
    let owner=UUID(),otherOwner=UUID()
    document.show(inputs,values:["Project":"Paper study"],project:owner)
    try check(document.nameValues(for:otherOwner)==nil,"another project with the same title inherited the comparison filename context")
    try check(document.window.isDocumentEdited,"new sample comparison is missing its first save prompt")
    document.show([inputs[0]],values:["Project":"Paper study"],project:otherOwner)
    guard let discard=document.window.attachedSheet else{throw WorkError("Replacing an unsaved comparison skipped confirmation.")}
    document.window.endSheet(discard,returnCode:.alertThirdButtonReturn)
    try waitFor{document.window.attachedSheet==nil}
    try check(document.nameValues(for:owner)?["Project"]=="Paper study" && document.nameValues(for:otherOwner)==nil,"Cancel replaced the current comparison")
    var destination:URL?=nil
    document.chooseDestination={_,_,_,chosen in chosen(destination)}
    try command("Save Comparison…").performClick(nil)
    try check(document.window.isDocumentEdited,"canceling Save removed the dirty state")
    destination=root.appendingPathComponent("Missing comparison directory/Report.lightpresscomparison")
    try command("Save Comparison…").performClick(nil)
    guard let failure=document.window.attachedSheet,document.window.isDocumentEdited else{throw WorkError("Comparison write failure lost its draft.")}
    document.window.endSheet(failure);try waitFor{document.window.attachedSheet==nil}
    let archiveURL=comparisonFolder.appendingPathComponent("Displayed samples.lightpresscomparison"),csvURL=root.appendingPathComponent("Displayed samples.csv")
    destination=archiveURL;try command("Save Comparison…").performClick(nil);destination=csvURL;try command("Export CSV…").performClick(nil)
    try check(try String(contentsOf:csvURL,encoding:.utf8)==ReadingComparison(inputs:inputs,baseline:inputs[0].id).csv && document.window.representedURL==archiveURL && command("Show Comparison in Finder").isEnabled && command("Show CSV in Finder").isEnabled,"export replaced the archive or changed the stored comparison")
    document.window.close()
    try document.open(archiveURL)
    try check(document.nameValues(for:owner)?["Project"]=="Paper study" && document.nameValues(for:otherOwner)==nil,"saved filename context lost its owning project")
    let renamed=root.appendingPathComponent("Renamed comparison project",isDirectory:true)
    try FileManager.default.moveItem(at:comparisonFolder,to:renamed)
    document.relocateFiles(in:ProfileProject(id:owner,name:"Renamed study"),from:comparisonFolder,to:renamed)
    let renamedFile=renamed.appendingPathComponent(file.lastPathComponent),renamedArchive=renamed.appendingPathComponent(archiveURL.lastPathComponent)
    try check(try document.window.representedURL==renamedArchive && document.nameValues(for:owner)?["Project"]=="Renamed study" && command("Show Baseline in Finder").isEnabled,"renamed folder lost the comparison archive, filename context or baseline")
    destination=renamedArchive;try command("Save Comparison…").performClick(nil)
    let resaved=try JSONDecoder().decode(ReadingComparison.self,from:Data(contentsOf:renamedArchive))
    try check(resaved.inputs.map(\.id)==inputs.map(\.id) && resaved.inputs.allSatisfy{$0.url==renamedFile} && resaved.csv==ReadingComparison(inputs:inputs,baseline:inputs[0].id).csv,"resaving the comparison lost its input paths or results")
    document.window.close()
    let moved=root.appendingPathComponent("Moved average.lightpressspot")
    try FileManager.default.moveItem(at:renamedFile,to:moved)
    try check(try inputs[1].sourceMatches(moved),"moved archive identity")
    var withoutFirst=state;for number in 1...3{withoutFirst.setUsed(false,reading:number)}
    try check(withoutFirst.samples.compactMap(ComparisonInput.init).count==1,"all-excluded sample offered as a color")

    let page=SpotReadPage(wanted:WantedColors(defaults:appPreferences)),window=NSWindow(contentRect:.init(x:0,y:0,width:840,height:760),styleMask:[.titled],backing:.buffered,defer:false)
    window.isReleasedWhenClosed=false;window.contentView=page.view;defer{window.close()}
    page.replaceSession(archive,from:moved);window.layoutIfNeeded()
    var clicked=[ComparisonInput]();page.compareReadings={clicked=$0}
    let table=page.table
    let rows=SpotReadPage.rows(page.state)
    guard let raw=rows.firstIndex(where:{$0.member && $0.reading==1}),let average=rows.firstIndex(where:\.average) else{throw WorkError("Missing Spot Read table rows.")}
    table.selectSourceRow(average)
    func invoke(_ row:Int)throws{
        let rect=table.rect(ofRow:row),point=table.convert(NSPoint(x:rect.midX,y:rect.midY),to:nil)
        guard let event=NSEvent.mouseEvent(with:.rightMouseDown,location:point,modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1),
              let menu=table.menu(for:event),let action=menu.item(withTitle:"Use as Baseline") else{throw WorkError("Spot sample row menu is missing.")}
        menu.performActionForItem(at:menu.index(of:action))
    }
    try invoke(raw);try check(clicked.first?.id==state.readings[0].id && clicked.first?.url==moved,"right-clicking an excluded member used the selected average")
    try invoke(average);try check(clicked.first?.id==inputs[1].id && clicked.count==2,"average row, archive and live identities disagree")
    let console=page.console
    console.beginning(tool:"spotread",model:nil,simulated:false);console.append("Instrument Type: i1Pro3\n")
    console.beginning(tool:"spotread",model:nil,simulated:false);console.append("Initializing\n")
    try check(console.reportedDriver==nil && console.text.string.contains("i1Pro3") && !console.lastWords.contains("i1Pro3"),"prior console banner became current identification")
    console.append("Instrument Type: DTP41\n");try check(console.reportedDriver=="dtp41","second device banner was lost")

    let prompt="Insert a fresh sheet and press any key:"
    for end in ["","\n","\r\n"] {
        for split in [1,100] {
            var spot=SpotreadReader(),chart=ChartreadReader(),spotEvents=[SpotEvent](),chartEvents=[ScanEvent](),rest=Substring(prompt+end)
            while !rest.isEmpty {let piece=String(rest.prefix(split));rest=rest.dropFirst(split);spotEvents+=spot.feed(piece);chartEvents+=chart.feed(piece)}
            try check(spotEvents==[.unknownPrompt(prompt)] && chartEvents==[.unknownPrompt(prompt)],"unknown prompt with line ending or fragmentation")
            try check(!spot.feed("\nDiagnostic details:\n").contains{if case .unknownPrompt=$0{return true};return false} && chart.feed("\nDiagnostic details:\n").isEmpty,"ordinary colon misidentified as prompt")
        }
    }

    let help=InstrumentPort.Help(executable:root.appendingPathComponent("spotread"),text:"Usage:\n -c listno\n 1 = 'A'\n 2 = 'B'\n -F filter\n -H\n -e\n -Y A\n")
    var options=SpotOptions(),context=SpotOptions.Context(help:help,port:"B",highResolution:false,evidencePort:"B")
    try check(try options.command(condition:"M1",context:context)==["-v","-c","2","-s","-F5"],"resolved port/filter differs from command preview")
    options.values=["-H":"On"];try check((try? options.command(condition:"M1",context:context))==nil,"known negative response was ignored")
    options.values["-c"]="1";try check((try? options.command(condition:"M1",context:context)) != nil,"new port inherited the previous device's negative response")
    options.values=["mode":"Emission","rate":"60"];try check((try? options.command(condition:"M1",context:context))==nil,"missing specific -Y rate option treated as supported")
    options.values=["mode":"Emission","integration":"On"];try check(try options.command(condition:"M1",context:context)==["-v","-c","2","-s","-e","-Y","A"],"emission launch kept a reflection filter")
    context.highResolution=nil;options.values=["-H":"On"];try check((try? options.command(condition:"M1",context:context)) != nil,"unknown instrument prevented trying a supported tool option")
    context.highResolution=false
    SpotOptions.edit(SpotOptions(),in:window,running:false,condition:"M1",context:context){_ in}
    guard let sheet=window.attachedSheet,let body=sheet.contentView,let tabs=descendants(body,NSTabView.self).first,
          let timing=tabs.tabViewItems.first(where:{$0.label=="Timing"}) else{throw WorkError("The session options sheet is missing its timing controls.")}
    let full=sheet.contentLayoutRect.size
    for size in [sheet.contentMinSize,full] {
        sheet.setContentSize(size)
        for (index,tab) in tabs.tabViewItems.enumerated() {
            tabs.selectTabViewItem(tab);sheet.layoutIfNeeded()
            guard let viewport=tab.view as? NSScrollView,let doc=viewport.documentView,
                  let grid=descendants(doc,NSGridView.self).first,
                  let heading=descendants(body,NSTextField.self).first(where:{$0.stringValue=="Spot Read session options"}),
                  let apply=descendants(body,NSButton.self).first(where:{$0.title=="Apply"}) else{throw WorkError("Incomplete Spot Read tab: "+tab.label)}
            let clip=viewport.convert(viewport.bounds,to:body),preview=descendants(body,NSTextField.self).first{$0.accessibilityLabel()=="Command or connection issue"}
            if size==sheet.contentMinSize,tab.label=="Capture"{try captureWindow(sheet,to:root.appendingPathComponent("Spot options - Capture compact.png"))}
            try check(grid.numberOfRows==SpotOptions.options.filter{$0.group==index}.count &&
                      !clip.intersects(heading.convert(heading.bounds,to:body)) && !clip.intersects(apply.convert(apply.bounds,to:body)) &&
                      preview.map{!clip.intersects($0.convert($0.bounds,to:body))}==true,"Spot Read "+tab.label+" overlaps its heading, command preview or buttons.")
            var bottom:CGFloat=0
            for row in 0..<grid.numberOfRows {
                guard let title=grid.cell(atColumnIndex:0,rowIndex:row).contentView,let controls=grid.cell(atColumnIndex:1,rowIndex:row).contentView else{throw WorkError("Missing Spot Read option row.")}
                let labelRect=title.convert(title.bounds,to:doc),controlRect=controls.convert(controls.bounds,to:doc)
                try check(controlRect.width>=doc.bounds.width*0.49 && controlRect.maxX<=doc.bounds.maxX+1 &&
                          labelRect.minX<=20 && labelRect.width<=180 && labelRect.maxX<=controlRect.minX+1 &&
                          controlRect.minY>=bottom-1,"Spot Read "+tab.label+" has clipped or overlapping controls in "+((title as? NSTextField)?.stringValue ?? String(row+1))+" · label \(labelRect), controls \(controlRect), viewport \(doc.bounds), previous bottom \(bottom)")
                bottom=controlRect.maxY
            }
            guard let last=grid.cell(atColumnIndex:1,rowIndex:grid.numberOfRows-1).contentView else{throw WorkError("Spot Read tab is empty.")}
            _=last.scrollToVisible(last.bounds);sheet.layoutIfNeeded()
            let lastBottom=last.convert(last.bounds,to:doc).maxY
            try check(lastBottom<=viewport.documentVisibleRect.maxY+1,"Cannot scroll to the last option in Spot Read "+tab.label)
            if size==sheet.contentMinSize,["Color","Service"].contains(tab.label){
                try check(viewport.documentVisibleRect.minY>0,"The compact "+tab.label+" tab did not scroll.")
                try captureWindow(sheet,to:root.appendingPathComponent("Spot options - "+tab.label+" bottom.png"))
            }
            viewport.contentView.scroll(to:.zero);viewport.reflectScrolledClipView(viewport.contentView)
            if size==full || tab.label=="Timing" {
                try captureWindow(sheet,to:root.appendingPathComponent("Spot options - "+tab.label+(size==full ? "":" compact")+".png"))
            }
        }
    }
    tabs.selectTabViewItem(timing)
    guard let timingView=timing.view,let resolution=descendants(timingView,NSPopUpButton.self).first(where:{$0.accessibilityLabel()=="High spectral resolution"}) else{throw WorkError("Missing high-resolution option.")}
    let reason="The instrument reported that high resolution is unavailable."
    try check(!resolution.isEnabled && resolution.accessibilityHelp()==reason && descendants(timingView,NSTextField.self).contains(where:{$0.stringValue==reason && !$0.isHidden}),"disabled option lacks an accessible, visible reason")
    let preview=descendants(body,NSTextField.self).first(where:{$0.stringValue.hasPrefix("spotread -v ")})?.stringValue
    window.endSheet(sheet,returnCode:.alertSecondButtonReturn);try waitFor{window.attachedSheet==nil}
    var unavailable=SpotOptions(),unknown=context
    unavailable.values["-H"]="On";unknown.help=nil
    SpotOptions.edit(unavailable,in:window,running:false,condition:"M1",context:unknown){_ in}
    guard let warningSheet=window.attachedSheet,let content=warningSheet.contentView,let choices=descendants(content,NSTabView.self).first,
          let tab=choices.tabViewItems.first(where:{$0.label=="Timing"}),let pane=tab.view,
          let apply=descendants(content,NSButton.self).first(where:{$0.title=="Apply"}) else{throw WorkError("Missing Spot Read options recovery sheet.")}
    choices.selectTabViewItem(tab);warningSheet.layoutIfNeeded()
    guard let high=descendants(pane,LivePopUpButton.self).first(where:{$0.accessibilityLabel()=="High spectral resolution"}) else{throw WorkError("Missing Spot Read high-resolution setting.")}
    try check(!apply.isEnabled && high.isEnabled && descendants(content,NSTextField.self).contains(where:{$0.stringValue.contains("did not report which options")}),"Spot Read cannot explain and clear a saved unsupported option without tool help.")
    try captureWindow(warningSheet,to:root.appendingPathComponent("Spot options - unavailable.png"))
    high.selectItem(withTitle:"Off");high.changed?()
    try check(apply.isEnabled,"Clearing the unsupported Spot Read setting did not restore Apply.")
    window.endSheet(warningSheet,returnCode:.cancel);try waitFor{window.attachedSheet==nil}
    let replay="""
    #!/bin/bash
    stty -icanon -echo
    echo "spotread $*" > "${0%/*}/launched-arguments"
    echo 'Press space to take a reading:'
    IFS= read -r -n 1 key
    """
    try Data(replay.utf8).write(to:help.executable);try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:help.executable.path)
    page.selectedPort={"B"};page.discover={_,reply in reply(.success(help))};page.connect()
    try waitFor{page.state.waiting == .ready}
    let commandLine=try String(contentsOf:root.appendingPathComponent("launched-arguments"),encoding:.utf8).trimmingCharacters(in:.newlines)
    try check(preview==commandLine,"the options preview differs from the actual launched arguments")
    page.endSession();try waitFor{!page.isConnected}

    let helpTool=root.appendingPathComponent("mock-spot-help"),probeCount=root.appendingPathComponent("help-count")
    let script="""
    #!/bin/sh
    echo '?' >> "${0%/*}/help-count"
    sleep 0.1
    echo 'Usage: spotread'
    """
    try Data(script.utf8).write(to:helpTool);try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:helpTool.path)
    let discovery=InstrumentDiscovery{_ in helpTool}
    var replies=[Result<InstrumentPort.Help,Error>]()
    discovery.request("spotread",active:true){replies.append($0)}
    try check(replies.count==1 && (try? replies[0].get())==nil && !FileManager.default.fileExists(atPath:probeCount.path),"discovery probed an active instrument")
    discovery.request("spotread",active:false,refresh:true){replies.append($0)}
    discovery.request("spotread",active:false,refresh:true){replies.append($0)}
    try waitFor{replies.count==3};discovery.request("spotread",active:true,refresh:true){replies.append($0)}
    try check(try replies.count==4 && replies[3].get().text.contains("Usage:") && String(contentsOf:probeCount,encoding:.utf8)=="?\n","simultaneous or active help requests started another subprocess")
    let curve=root.appendingPathComponent("Reference.sp")
    let spectrum=Data("SPECT\nNUMBER_OF_FIELDS 2\nBEGIN_DATA_FORMAT\nSPEC_400 SPEC_700\nEND_DATA_FORMAT\nNUMBER_OF_SETS 1\nBEGIN_DATA\n0.25 0.50\nEND_DATA\n".utf8)
    try spectrum.write(to:curve);let identity=try ExternalInputIdentity.capture(curve)
    options.values=["-R":curve.path];options.identities=["-R":identity];try options.validateInputs()
    try verifyExternalInputRow(at:curve,contents:spectrum,identity:identity)
    try (spectrum+Data("\n".utf8)).write(to:curve)
    try check((try? options.validateInputs())==nil,"same-name replacement available for use")
    try spectrum.write(to:curve);try options.validateInputs()
    options.values=["-i":curve.path];options.identities=["-i":identity];try options.validateInputs()
    try check(options.basis.contains(identity.sha256) && options.arguments==["-i",curve.path],"custom illuminant did not carry its measured identity and resolved path")
}

func verifyExternalInputRow(at source:URL,contents:Data,identity:ExternalInputIdentity)throws {
    func check(_ ok:Bool,_ message:String)throws{if !ok{throw WorkError("External input: "+message)}}
    func wait(_ predicate:()->Bool)throws {
        let deadline=Date().addingTimeInterval(5)
        while !predicate(),Date()<deadline{RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
        try check(predicate(),"the asynchronous input check did not settle")
    }
    let fm=FileManager.default,root=source.deletingLastPathComponent().appendingPathComponent("Input row "+UUID().uuidString)
    let first=root.appendingPathComponent("First"),second=root.appendingPathComponent("Second"),delayed=root.appendingPathComponent("Delayed.sp")
    try fm.createDirectory(at:root,withIntermediateDirectories:true);try contents.write(to:delayed)
    let entered=DispatchSemaphore(value:0),release=DispatchSemaphore(value:0)
    var destination=first,commits=[URL](),destinationOnMain=true
    let row=ExternalInputRow(path:source.path,identity:identity,title:"Reference spectrum",extensions:["sp"],validate:{url in
        try check(!Thread.isMainThread,"selection validation ran on the main thread")
        if url==delayed {entered.signal();try check(release.wait(timeout:.now()+5) == .success,"delayed check did not resume")}
        try SpotOptions.validateFile(url,key:"-R")
    },copyTo:{destinationOnMain = destinationOnMain && Thread.isMainThread;return destination},changed:{url,_ in
        try check(Thread.isMainThread,"selection commit ran outside the main thread");commits.append(url);return url
    })
    func button(_ title:String)->Bool{descendants(row,NSButton.self).contains{$0.title==title && !$0.isHidden}}
    func status(_ text:String)->Bool{descendants(row,NSTextField.self).contains{!$0.isHidden && $0.stringValue.hasPrefix(text) && ($0.accessibilityLabel() ?? "").contains(text)}}
    try check(status("Checking…"),"initial verification has no accessible progress")
    try wait{button("Show in Finder")}
    try (contents+Data("\n".utf8)).write(to:source);row.refresh()
    try wait{status("Changed") && button("Locate…") && button("Choose…")}
    row.update(path:root.appendingPathComponent("Missing.sp").path,identity:identity)
    try wait{status("Missing") && button("Locate…")}
    try contents.write(to:source);row.update(path:source.path,identity:identity)
    try wait{button("Show in Finder")}
    row.selectFile(delayed,locate:true)
    try check(status("Checking…") && entered.wait(timeout:.now()+2) == .success,"selection did not leave the main thread")
    destination=second;release.signal()
    try wait{button("Show in Finder")}
    let provisional=first.appendingPathComponent("Referenced files")
    try wait{(try? fm.contentsOfDirectory(atPath:provisional.path))?.isEmpty==true}
    try check(commits.isEmpty && fm.fileExists(atPath:source.path),"the first project received a stale selection or lost its original")
    row.selectFile(source,locate:false)
    try wait{commits.count==1 && button("Show in Finder")}
    try check(destinationOnMain && ProjectFolderExport.regularMember(commits[0],in:second),"the selected project did not own the accepted copy")
    let wrong=root.appendingPathComponent("Wrong.sp");try (contents+Data("\n".utf8)).write(to:wrong)
    row.selectFile(wrong,locate:true);try wait{button("Show in Finder")}
    try check(commits.count==1 && fm.fileExists(atPath:commits[0].path),"a failed locate displaced the previous selection")
    destination=root.appendingPathComponent("Canceled")
    row.selectFile(delayed,locate:false)
    try check(entered.wait(timeout:.now()+2) == .success,"the second delayed check did not begin")
    row.update(path:"",identity:nil);release.signal()
    let canceled=destination.appendingPathComponent("Referenced files")
    try wait{(try? fm.contentsOfDirectory(atPath:canceled.path))?.isEmpty==true}
    try check(commits.count==1 && !button("Show in Finder") && !button("Locate…") && !status("Checking…") && button("Choose…"),"a stale selection replaced an empty row")
}

private func verifySpotSaveTiming(in root:URL)throws {
    let page=SpotReadPage(wanted:WantedColors(defaults:appPreferences))
    let window=NSWindow(contentRect:NSRect(x:0,y:0,width:820,height:640),styleMask:[.titled],backing:.buffered,defer:false)
    window.isReleasedWhenClosed=false;window.contentView=page.view
    defer{page.close();window.close()}
    let tool=root.appendingPathComponent("spot-save-fixture")
    // The final observation deliberately arrives after the quit key, as an in-flight hardware result can.
    let script="""
    #!/bin/bash
    stty -icanon -echo
    sample() { echo 'Result is XYZ: 20 20 20, D50 Lab: 51 0 0'; }
    sample
    echo 'Press space to take a reading:'
    while IFS= read -r -n 1 key; do
      sample
      if [[ "$key" == q ]]; then sleep 2; echo 'Result is Y: 4, L*: 21'; exit 0; fi
      echo 'Press space to take a reading:'
    done
    """
    try Data(script.utf8).write(to:tool)
    try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:tool.path)
    func wait(_ message:String,_ until:()->Bool)throws {
        let limit=Date().addingTimeInterval(8)
        while !until() {if Date()>limit{throw WorkError("Spot save timing: "+message)};RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
    }
    page.instrument=tool;page.connect()
    try wait("instrument ready"){page.state.readings.count==1 && page.state.waiting == .ready}
    var chosen:((URL?)->Void)?
    page.chooseArchiveDestination={_,_,answer in chosen=answer}
    guard let save=page.menuCommands.first(where:{$0.title=="Save Session…"})?.button else{throw WorkError("Missing Save Session")}
    save.performClick(nil)
    page.session?.read();try wait("second reading while choosing a filename"){page.state.readings.count==2}
    let first=root.appendingPathComponent("Live.lightpressspot")
    chosen?(first);chosen=nil
    func read(_ url:URL)throws->SpotReadPage.Archive {try JSONDecoder().decode(SpotReadPage.Archive.self,from:Data(contentsOf:url))}
    guard try read(first).readings.count==2,page.isConnected else{throw WorkError("Save Session missed the reading that arrived in the picker.")}
    page.session?.read();try wait("third reading"){page.state.readings.count==3}
    func chooseSaveBeforeReplacing()throws {
        page.replaceSession(nil)
        guard let sheet=window.attachedSheet else{throw WorkError("Replacing an unsaved session skipped the save question.")}
        window.endSheet(sheet,returnCode:.alertFirstButtonReturn);try wait("save destination"){chosen != nil}
    }
    try chooseSaveBeforeReplacing();chosen?(nil);chosen=nil
    guard page.isConnected,page.state.readings.count==3 else{throw WorkError("Canceling the picker ended the session.")}
    try chooseSaveBeforeReplacing()
    let final=root.appendingPathComponent("Final.lightpressspot")
    chosen?(final);chosen=nil
    try wait("drain and replace"){!page.isConnected && page.state.readings.isEmpty}
    let saved=try read(final)
    guard saved.readings.count==4,saved.photometry?.count==1 else{throw WorkError("The last instrument output was lost before replacing the session.")}
    page.replaceSession(saved,from:final)
    guard page.state.readings.count==4,page.state.photometry.count==1 else{throw WorkError("Reopen lost the final observations.")}
    page.connect();try wait("new observation after reopening"){page.state.readings.count==5}
    try chooseSaveBeforeReplacing();chosen?(root.appendingPathComponent("Missing folder/Fail.lightpressspot"));chosen=nil
    try wait("write failure"){!page.isConnected && window.attachedSheet != nil}
    guard page.state.readings.count==6,page.state.photometry.count==2 else{throw WorkError("A failed save replaced the session.")}
    window.endSheet(window.attachedSheet!);try wait("dismiss write error"){window.attachedSheet==nil}
    try chooseSaveBeforeReplacing()
    let retry=root.appendingPathComponent("Retried.lightpressspot")
    chosen?(retry);try wait("retry completion"){page.state.readings.isEmpty}
    guard try read(retry).readings.count==6 else{throw WorkError("Retry omitted the preserved readings.")}
    page.connect();try wait("ordinary connection"){page.state.readings.count==1 && page.state.waiting == .ready}
    var handoffs=0
    page.sessionClosed={handoffs+=1};page.endSession()
    guard page.primary.title=="Finishing…",page.isConnected else{throw WorkError("Disconnect released the instrument before its final response.")}
    try wait("ordinary disconnect"){!page.isConnected}
    guard page.state.readings.count==2,page.state.photometry.count==1,handoffs==1 else{throw WorkError("Ordinary disconnect lost the late luminance or handed over twice.")}
}

func verifyDirectRevisionIntegrity(in root:URL)throws {
    let fm=FileManager.default,encoder=JSONEncoder(),decoder=JSONDecoder()
    let source=root.appendingPathComponent("Source"),exports=root.appendingPathComponent("Exports"),library=root.appendingPathComponent("Restored")
    for dir in [source,exports,library] {try fm.createDirectory(at:dir,withIntermediateDirectories:true)}
    func check(_ condition:@autoclosure ()throws->Bool,_ detail:String)throws {
        guard try condition() else{throw WorkError("Direct ICC revision: "+detail)}
    }
    func rejects(_ reason:String,_ action:()throws->Void)throws {
        do {try action()} catch let error as WorkError where error.localizedDescription.contains(reason) {return}
        throw WorkError("Direct ICC revision accepted a replacement ("+reason+").")
    }
    let original=try Data(contentsOf:URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/Generic CMYK Profile.icc"))
    var replacement=original
    replacement.replaceSubrange(4..<8,with:"test".utf8) // ICC header's preferred CMM signature
    let revision=try ProjectRevision.imported(original,name:"Working.icc")
    let other=try ProjectRevision.imported(replacement,name:revision.name)
    try check(revision.importedSHA256 != nil && revision.importedSHA256 != other.importedSHA256,"distinct printer profiles need distinct checksums")
    var project=ProfileProject(id:UUID(),name:"ICC identity")
    project.revisions=[revision]
    let relative="Revisions/"+revision.id.uuidString+"/"+revision.name,icc=source.appendingPathComponent(relative)
    try fm.createDirectory(at:icc.deletingLastPathComponent(),withIntermediateDirectories:true)
    try original.write(to:icc)
    let metadata=source.appendingPathComponent("project.json")
    try encoder.encode(project).write(to:metadata)
    func export()throws->URL {
        try ProjectFolderExport(source:source,name:project.title,imports:[],targets:[],revisions:[(project.revisions[0],icc)]){_,_ in try encoder.encode(project)}.write(in:exports)
    }
    func restore(_ portable:URL,_ name:String)throws->ProfileProject {
        let destination=library.appendingPathComponent(name)
        _=try ProjectFolderExport.restore(portable,in:library,projectDirectory:destination)
        return try decoder.decode(ProfileProject.self,from:Data(contentsOf:destination.appendingPathComponent("project.json")))
    }
    func omitExportChecksums(_ portable:URL)throws {
        let url=portable.appendingPathComponent("Project files.json")
        var inventory=try JSONSerialization.jsonObject(with:Data(contentsOf:url)) as! [String:Any]
        inventory.removeValue(forKey:"revisionSHA256")
        try JSONSerialization.data(withJSONObject:inventory).write(to:url)
    }
    let portable=try export(),shown="ICC profiles/r1/"+revision.name
    let transferred=root.appendingPathComponent("Transfer")
    let copy=try WorkspaceLocations.copyForTransfer(project,from:source,to:transferred,packages:[])
    try check(copy.revisions==[revision] && fm.contentsEqual(atPath:transferred.appendingPathComponent(relative).path,andPath:icc.path),"unchanged transfer lost the recorded bytes")
    try replacement.write(to:icc)
    try rejects("recorded at import") {_=try export()}
    let failedTransfer=root.appendingPathComponent("Failed transfer")
    try rejects("recorded at import") {_=try WorkspaceLocations.copyForTransfer(project,from:source,to:failedTransfer,packages:[])}
    try check(!fm.fileExists(atPath:failedTransfer.path) && (try fm.contentsOfDirectory(atPath:exports.path)).count==1,"failed transfer or export published partial output")
    try fm.moveItem(at:source,to:root.appendingPathComponent("Moved source"))
    try check(try restore(portable,"Good").revisions==[revision] && Data(contentsOf:library.appendingPathComponent("Good/"+relative))==original,"restore after moving the source lost revision identity")
    try replacement.write(to:portable.appendingPathComponent(shown))
    try rejects("recorded at import") {_=try restore(portable,"Changed")}
    try omitExportChecksums(portable)
    try rejects("recorded at import") {_=try restore(portable,"Import checksum only")}
    try fm.moveItem(at:root.appendingPathComponent("Moved source"),to:source)
    project.revisions[0].importedSHA256=nil
    try encoder.encode(project).write(to:metadata)
    let legacy=try export()
    try check(try restore(legacy,"Legacy export").revisions==project.revisions,"legacy restore invented an import checksum")
    try original.write(to:legacy.appendingPathComponent(shown))
    try rejects("recorded at export") {_=try restore(legacy,"Changed legacy export")}
    try omitExportChecksums(legacy)
    try check(try restore(legacy,"Old inventory").revisions==project.revisions,"old inventory lost compatibility")
    for name in ["Changed","Import checksum only","Changed legacy export"] {
        try check(!fm.fileExists(atPath:library.appendingPathComponent(name).path),"failed restore published "+name)
    }
}

private func verifyProjectFolderRename(in root:URL)throws {
    let defaults=UserDefaults(suiteName:root.appendingPathComponent("Workspace preferences").path)!
    let fm=FileManager.default,locations=WorkspaceLocations(legacy:root,defaults:defaults)
    func check(_ condition:@autoclosure ()throws->Bool,_ message:String)throws {
        if try !condition(){throw WorkError("Project folder rename: "+message)}
    }
    func read(_ folder:URL)throws->ProfileProject {
        try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:folder.appendingPathComponent("project.json")))
    }
    var project=ProfileProject(id:UUID())
    defer{locations.forget(project.id)}
    let old=locations.destination(project,in:root),owned=old.appendingPathComponent("chart.cal")
    let external=root.appendingPathComponent(old.lastPathComponent+" external.icc")
    try fm.createDirectory(at:old,withIntermediateDirectories:true)
    try locations.choose(old)
    let evidence=Data("calibration fixture".utf8)
    try evidence.write(to:owned)
    try Data("external fixture".utf8).write(to:external)
    let baseline=old.appendingPathComponent("Earlier.ti3")
    let chart="CTI3\nDEVICE_CLASS \"OUTPUT\"\nNUMBER_OF_FIELDS 6\nBEGIN_DATA_FORMAT\nRGB_R RGB_G RGB_B LAB_L LAB_A LAB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 1\nBEGIN_DATA\n50 50 50 52 0 0\nEND_DATA\n"
    try Data(chart.utf8).write(to:baseline)
    let reference=try SpotReference(name:"Earlier",table:WorkTable.read(baseline)[0],condition:"M1",project:project.id,key:baseline.path,fileURL:baseline)
    let page=SpotReadPage(wanted:WantedColors(defaults:appPreferences))
    defer{page.close()}
    page.compare{reference}
    let patch=reference.patches[0]
    page.chartView.onPick?(patch)
    var recipes=PatchRecipes()
    recipes.values=["C":owned.path,"c":external.path]
    project.targets=[owned,external];project.recipes=recipes
    project.layout=TargetPreset(fields:[:],menus:[:],rulerSpan:0,manualSpan:0,calibration:owned.path,plannerTotal:48,validation:0,repeats:0,boundary:12,recipes:recipes)
    // Older versions saved this title while the folder still carried its first, untitled name.
    project.name="Cotton Rag";project.condition=["paperName":"Studio Rag"]
    try JSONEncoder().encode(project).write(to:old.appendingPathComponent("project.json"))
    locations.remember(old,for:project.id);locations.rememberTitle(project)
    let suffix=" – "+project.id.uuidString.prefix(8)
    let repaired=try locations.rename(project.id,to:"Cotton Rag"),folder=locations.directory(project.id)
    try check(folder.path==root.appendingPathComponent("Cotton Rag"+suffix).path && !fm.fileExists(atPath:old.path),"saving the existing title did not repair an untitled folder")
    let input=folder.appendingPathComponent("chart.cal")
    page.relocateFiles(from:old,to:folder)
    try check(page.state.reference?.fileURL?.path==folder.appendingPathComponent(baseline.lastPathComponent).path && page.state.reference?.key==reference.key && page.state.reference?.digest==reference.digest && page.state.target==patch,"Spot Read lost the baseline file, reading identity or selected patch")
    try check(repaired.id==project.id && repaired.targets.map(\.path)==[input.path,external.path] && repaired.layout?.calibration==input.path,"project identity, targets or calibration path changed incorrectly")
    try check(repaired.recipes?.values==["C":input.path,"c":external.path] && repaired.layout?.recipes==repaired.recipes && Data(contentsOf:input)==evidence,"recipe inputs or file contents changed incorrectly")
    try check(try read(folder)==repaired,"returned record differs from the saved record")
    let reopened=WorkspaceLocations(legacy:root,defaults:defaults)
    try check(reopened.root.path==folder.path,"the chosen working directory was lost when its folder was renamed")
    _=try reopened.rename(project.id,to:"cotton rag")
    let names=try fm.contentsOfDirectory(atPath:root.path)
    try check(names.contains("cotton rag"+suffix) && !names.contains("Cotton Rag"+suffix),"a case-only rename did not change the spelling in Finder")
    let current=reopened.directory(project.id)
    let same=try reopened.rename(project.id,to:"cotton rag")
    try check(same.title=="cotton rag" && reopened.directory(project.id).path==current.path && (try read(current))==same,"repeating the rename lost the project")

    let blocked=root.appendingPathComponent("Occupied"+suffix)
    let marker=blocked.appendingPathComponent("Existing file")
    try fm.createDirectory(at:blocked,withIntermediateDirectories:false)
    try evidence.write(to:marker)
    let before=try Data(contentsOf:current.appendingPathComponent("project.json"))
    try check((try? reopened.rename(project.id,to:"Occupied"))==nil,"an occupied destination was accepted")
    try check(reopened.directory(project.id).path==current.path && reopened.title(for:project.id)==same.title && Data(contentsOf:current.appendingPathComponent("project.json"))==before && Data(contentsOf:marker)==evidence,"a refused rename changed the project or the occupied folder")
    let automatic=try reopened.rename(project.id,to:nil)
    try check(automatic.name==nil && reopened.directory(project.id).lastPathComponent=="Studio Rag"+suffix,"clearing the name did not restore the automatic title")

    let legacy=ProfileProject(id:UUID(),name:"Legacy")
    defer{locations.forget(legacy.id)}
    let uuidFolder=root.appendingPathComponent(legacy.id.uuidString)
    try fm.createDirectory(at:uuidFolder,withIntermediateDirectories:false)
    var unfiled=legacy;unfiled.unfiled=true
    try JSONEncoder().encode(unfiled).write(to:uuidFolder.appendingPathComponent("project.json"))
    try check((try? locations.rename(unfiled.id,to:"Wrong"))==nil && (try read(uuidFolder))==unfiled,"unfiled work was renamed")
    try JSONEncoder().encode(legacy).write(to:uuidFolder.appendingPathComponent("project.json"))
    let renamed=try locations.rename(legacy.id,to:"Paper / Proof")
    let fresh=WorkspaceLocations(legacy:root,defaults:defaults)
    try check(fresh.registered.contains(legacy.id) && fresh.title(for:legacy.id)==renamed.title && fresh.directory(legacy.id).lastPathComponent=="Paper - Proof – "+legacy.id.uuidString.prefix(8) && (try read(fresh.directory(legacy.id)))==renamed,"legacy UUID folder did not reopen under its safe new name")
    let nested=ProfileProject(id:UUID(),name:"Inner")
    let outer=fresh.directory(legacy.id),inner=fresh.destination(nested,in:outer)
    try fm.createDirectory(at:inner,withIntermediateDirectories:false)
    try JSONEncoder().encode(nested).write(to:inner.appendingPathComponent("project.json"))
    fresh.remember(inner,for:nested.id)
    try check((try? fresh.rename(legacy.id,to:"Moved outer"))==nil && (try read(outer))==renamed && (try read(inner))==nested,"renaming a containing folder detached its nested project")
    print("Verified project folder renames, retained file references, case-only changes and destination collisions.")
}

func verifyWorkflowRevision(in root:URL)throws {
    let fm=FileManager.default
    func check(_ condition:@autoclosure ()throws->Bool,_ explanation:String)throws{
        if try !condition(){throw WorkError("Workflow revision: "+explanation)}
    }
    func folder(_ name:String)throws->URL{
        let url=root.appendingPathComponent(name,isDirectory:true)
        try fm.createDirectory(at:url,withIntermediateDirectories:true);return url
    }
    try verifyProjectFolderRename(in:folder("Project folder rename"))
    try verifyLayoutPatchIdentity(in:folder("Printed sheet identity"))
    try verifyDirectRevisionIntegrity(in:folder("Direct ICC revision integrity"))
    let legacy=try folder("Legacy"),first=try folder("Studio"),second=try folder("Second workspace")
    let exportSource=try folder("Source for stage round trips"),exportParent=try folder("Stage exports"),stageLibrary=try folder("Restored stages")
    for stage in Array(workflowTools.indices)+[workflowTools.count] {
        var project=ProfileProject(id:UUID(),name:"Stage "+String(stage))
        project.stage=stage
        let roundTrip=ProjectFolderExport(source:exportSource,name:project.title,imports:[],targets:[],revisions:[]){_,_ in try JSONEncoder().encode(project)}
        let exported=try roundTrip.write(in:exportParent)
        if workflowTools.indices.contains(stage) {
            try check(try ProjectFolderExport.restore(exported,in:stageLibrary)==project.id,"restore stage "+String(stage))
        }else{
            do{_=try ProjectFolderExport.restore(exported,in:stageLibrary);throw WorkError("Invalid project stage restored")}
            catch let error as WorkError where error.localizedDescription.contains("incomplete"){}
        }
    }
    for sphere in ["50,0,0,10","50,,0,0,10","50,bad,0,0,10"] {
        var mix=PatchRecipes();mix.values["F"]=sphere
        try check(((try? mix.arguments(build:48,gray:4)) != nil)==(sphere=="50,0,0,10"),"sphere validation for "+sphere)
    }
    try verifySpotRepeatContexts();try verifySpotComparisons(in:root);try verifySpotSaveTiming(in:root)
    let locations=WorkspaceLocations(legacy:legacy,defaults:appPreferences)
    let old=ProfileProject(id:UUID(),name:"Original"),original=legacy.appendingPathComponent(old.id.uuidString)
    try fm.createDirectory(at:original,withIntermediateDirectories:true)
    try JSONEncoder().encode(old).write(to:original.appendingPathComponent("project.json"))
    try locations.choose(first)
    var project=ProfileProject(id:UUID(),name:"Cotton Rag proofs")
    try locations.prepare(project)
    let local=locations.directory(project.id),target=local.appendingPathComponent("Targets/Study")
    try fm.createDirectory(at:target,withIntermediateDirectories:true)
    try Data("target evidence".utf8).write(to:target.appendingPathComponent("notes"))
    let sourceCurve=root.appendingPathComponent("Chart.cal")
    try Data("CAL\nNUMBER_OF_FIELDS 4\nBEGIN_DATA_FORMAT\nRGB_I RGB_R RGB_G RGB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 2\nBEGIN_DATA\n0 0 0 0\n1 1 1 1\nEND_DATA\n".utf8).write(to:sourceCurve)
    try PatchRecipes.validateFile(sourceCurve,key:"C")
    let identity=try ExternalInputIdentity.capture(sourceCurve)
    var mix=PatchRecipes();mix.values["C"]=sourceCurve.path;mix.fileIdentities=["C":identity]
    try mix.keepSelectedInputs(in:local)
    guard let managed=mix.values["C"] else{throw WorkError("The calibration filename was lost.")}
    project.recipes=mix
    project.layout=TargetPreset(fields:[:],menus:["cal":1],rulerSpan:0,manualSpan:0,calibration:managed,plannerTotal:48,validation:0,repeats:0,boundary:12,recipes:mix,calibrationIdentity:identity)
    project.targets=[target];try JSONEncoder().encode(project).write(to:local.appendingPathComponent("project.json"))
    try locations.choose(second)
    try check(locations.directory(old.id).path==original.path && locations.directory(project.id)==local,"choosing a workspace moved a project")
    let transferred=try locations.transfer(project,to:second)
    try check(transferred.layout?.calibration==transferred.recipes?.values["C"] && transferred.recipes?.values["C"] != managed,"the transfer retained the source recipe path")
    try check(locations.directory(project.id).deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path==second.resolvingSymlinksInPath().standardizedFileURL.path && fm.fileExists(atPath:target.path),"transfer changed the original or kept the old registration")
    try check(try Data(contentsOf:transferred.targets[0].appendingPathComponent("notes"))==Data("target evidence".utf8),"transferred target bytes")
    let previous=locations.directory(project.id),moved=second.appendingPathComponent("Moved proof project")
    try fm.moveItem(at:previous,to:moved)
    let reopenedLocations=WorkspaceLocations(legacy:legacy,defaults:appPreferences)
    try check(reopenedLocations.registered.contains(project.id) && reopenedLocations.title(for:project.id)==project.title,"missing workspace lost its project identity or title")
    do{try reopenedLocations.reconnect(project.id,to:original);throw WorkError("Located the wrong project")}
    catch let error as WorkError where error.localizedDescription.contains("original folder"){}
    try check(reopenedLocations.directory(project.id).path==previous.path,"wrong project replaced the registration")
    try reopenedLocations.reconnect(project.id,to:moved)
    let relocated=try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:moved.appendingPathComponent("project.json")))
    let restoredInput=relocated.recipes?.values["C"] ?? ""
    try check(restoredInput.hasPrefix(moved.path+"/") && restoredInput==relocated.layout?.calibration && restoredInput==relocated.layout?.recipes?.values["C"],"reconnect lost the owned recipe or layout input")
    try identity.verify(URL(fileURLWithPath:restoredInput))
    try check(relocated.id==project.id && reopenedLocations.directory(project.id).path==moved.path && fm.fileExists(atPath:relocated.targets[0].appendingPathComponent("notes").path),"relocated project lost its target")
    let external=try folder("External"),source=external.appendingPathComponent("test.txt")
    try Data("print evidence".utf8).write(to:source)
    let work=try OpenWork.open([source]),file=work.record.files[0]
    let digest=try OpenWork.stream(source).digest
    let future=root.appendingPathComponent("Future project/Readings")
    let devices=URL(fileURLWithPath:"/dev",isDirectory:true),otherVolume=devices.appendingPathComponent("null")
    try check(ImportOwnership.canMove([source],to:future),"a future project folder on the source volume disabled Move")
    try check(!ImportOwnership.canMove([source,otherVolume],to:future),"a selection spanning volumes enabled Move")
    try check(!ImportOwnership.canMove([external.appendingPathComponent("Missing")],to:root),"a missing original enabled Move")
    let redirect=external.appendingPathComponent("Link to another volume")
    try fm.createSymbolicLink(at:redirect,withDestinationURL:otherVolume)
    try check(!ImportOwnership.canMove([redirect],to:root),"a symlink into another volume enabled Move")
    let refused:Void?=try? ImportOwnership.finishMove([source],copied:[source.standardizedFileURL:digest],to:devices)
    try check(refused==nil && fm.fileExists(atPath:source.path),"a cross-volume Move removed its original")
    for mode in [ImportOwnership.copy,.link,.move] {
        let path=root.appendingPathComponent("Import-\(mode.rawValue).lightpresswork")
        try work.keep(to:path,staging:root.appendingPathComponent("Staging-\(mode.rawValue)"),progress:Progress(totalUnitCount:1),ownership:mode)
        let kept=try OpenWork.package(path),url=try kept.url(file),slot=OpenWork.ownedMember(file,path.resolvingSymlinksInPath().standardizedFileURL)
        try check(try OpenWork.stream(url).digest==digest,"import readback")
        if mode == .link {
            try check(!fm.fileExists(atPath:slot.path) && LinkedAsset.id(at:slot)==file.id,"link copied source bytes")
            let originalVolume=try source.resourceValues(forKeys:[.volumeUUIDStringKey,.volumeNameKey])
            var live=kept
            try check(LinkedAsset.availability(at:slot).state == .linked,"available link lost its identity")
            try fm.removeItem(at:source)
            let missing=try OpenWork.package(path)
            try check(!missing.problems.isEmpty && finderButton(try missing.url(file)).title=="Locate…","missing import had no recovery action")
            try check(live.refreshLinkedFiles()==[file.id] && !live.problems.isEmpty && (try live.url(file))==slot,"open import kept its stale source after disconnection")
            if let uuid=originalVolume.volumeUUIDString,let name=originalVolume.volumeName {
                try check(LinkedAsset.availability(at:slot,mountedVolumeIDs:[uuid]).state == .missing,"missing file on a mounted volume was marked offline")
                try check(LinkedAsset.availability(at:slot,mountedVolumeIDs:[]).offlineVolume==name,"unmounted source lost its drive name")
            }
            let key="import.link."+file.id.uuidString
            var legacy=try JSONSerialization.jsonObject(with:appPreferences.data(forKey:key)!) as! [String:Any]
            legacy.removeValue(forKey:"volumeUUID");legacy.removeValue(forKey:"volumeName")
            appPreferences.set(try JSONSerialization.data(withJSONObject:legacy),forKey:key)
            try check(LinkedAsset.availability(at:slot).state == .unavailable,"legacy link guessed an offline drive")
            appPreferences.removeObject(forKey:key)
            let other=root.appendingPathComponent("Replacement evidence.txt")
            try Data("different print".utf8).write(to:other)
            let rejected:Void?=try? LinkedAsset.reconnect(slot,to:other,expectedDigest:digest)
            try check(rejected==nil && LinkedAsset.availability(at:slot).canLocate,"wrong contents replaced a broken link")
            try Data("print evidence".utf8).write(to:other)
            try LinkedAsset.reconnect(slot,to:other,expectedDigest:digest)
            try check(live.refreshLinkedFiles()==[file.id] && live.problems.isEmpty && (try live.url(file)).resolvingSymlinksInPath().path==other.resolvingSymlinksInPath().path,"Locate failed to restore the open import")
            try Data("print evidence".utf8).write(to:source)
        }else{try check(fm.fileExists(atPath:slot.path) && LinkedAsset.availability(at:slot).state == .stored,"owned import missing")}
        if mode == .move {
            try check(fm.fileExists(atPath:source.path),"original removed before the record was saved")
            try ImportOwnership.finishMove([source],copied:[source.standardizedFileURL:digest],to:path)
            try check(!fm.fileExists(atPath:source.path) && fm.fileExists(atPath:slot.path),"move removed its project copy")
        }
    }
    let staged=try folder("Verified local output"),dest=try folder("Provider destination"),published=dest.appendingPathComponent("Chart")
    try Data("TI2 sample".utf8).write(to:staged.appendingPathComponent("Chart.ti2"))
    try Data("TIFF sample".utf8).write(to:staged.appendingPathComponent("Chart.tif"))
    let expected=try BundlePublication.manifest(staged)
    try fm.createDirectory(at:published,withIntermediateDirectories:true)
    try Data("Incomplete output".utf8).write(to:published.appendingPathComponent("Chart.ti2"))
    do{try BundlePublication.publish(staged,to:published,coordinated:true);throw WorkError("Expected a publication collision")}
    catch let saved as PendingPublication {
        try check(try BundlePublication.manifest(saved.local)==expected,"failed publication lost its verified local copy")
        try fm.removeItem(at:published)
        try BundlePublication.publish(saved.local,to:saved.destination,coordinated:true,retry:true)
    }
    try check(try BundlePublication.manifest(published)==expected,"coordinated retry/readback")
    let recoverable=try folder("Pending Exports"),owner=UUID()
    let retained=recoverable.appendingPathComponent("Target local"),provider=root.appendingPathComponent("Detached provider"),remote=provider.appendingPathComponent("Named target")
    try fm.copyItem(at:published,to:retained)
    do{try BundlePublication.publish(retained,to:remote,coordinated:true,project:owner);throw WorkError("Published to an unavailable destination")}
    catch is PendingPublication{}
    let corrupt=recoverable.appendingPathComponent("Unreadable.pending-export")
    try Data("incomplete record".utf8).write(to:corrupt)
    var damaged=[URL]()
    let pending=try BundlePublication.pending(in:recoverable){damaged.append($0)}
    try check(damaged.map(\.lastPathComponent)==[corrupt.lastPathComponent] && fm.fileExists(atPath:corrupt.path),"unreadable receipt hid healthy pending exports or was removed")
    guard pending.count==1,let receipt=pending.first else{throw WorkError("No recovery record after closing the failed export")}
    try check(receipt.project==owner && receipt.files==expected && receipt.destination.path==remote.path,"pending export lost project, destination or digests")
    let companion=retained.appendingPathComponent("Chart.ti2"),originalBytes=try Data(contentsOf:companion)
    try Data("altered".utf8).write(to:companion);try fm.createDirectory(at:provider,withIntermediateDirectories:true)
    do{try BundlePublication.publish(receipt.local,to:receipt.destination,coordinated:true,retry:true);throw WorkError("A modified retained bundle was published")}
    catch let error as PendingPublication{try check(error.cause.localizedDescription.contains("changed") && !fm.fileExists(atPath:remote.path),"retry accepted altered local files")}
    try originalBytes.write(to:companion)
    for _ in 0..<2 {try BundlePublication.publish(receipt.local,to:receipt.destination,coordinated:true,retry:true)}
    try check(try BundlePublication.pending(in:recoverable).count==1 && BundlePublication.manifest(remote)==expected,"repeated retry before attaching to the project")
    try receipt.finish()
    try check(try BundlePublication.pending(in:recoverable).isEmpty && !fm.fileExists(atPath:retained.path),"completed export remained pending")
    for offline in [true,false] {
        let label=offline ? "Unavailable":"Read only",parent=root.appendingPathComponent(label,isDirectory:true)
        let local=root.appendingPathComponent(label+" local copy"),output=parent.appendingPathComponent("Chart")
        try fm.copyItem(at:published,to:local)
        if !offline{
            try fm.createDirectory(at:parent,withIntermediateDirectories:false)
            try fm.setAttributes([.posixPermissions:0o500],ofItemAtPath:parent.path)
        }
        defer{try? fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:parent.path)}
        do{try BundlePublication.publish(local,to:output,coordinated:true);throw WorkError("An unavailable provider reported success.")}
        catch let pending as PendingPublication {
            try check(try BundlePublication.manifest(pending.local)==expected && !fm.fileExists(atPath:output.path),"provider failure lost the local copy or published incomplete files")
            if offline {
                try check(!fm.fileExists(atPath:parent.path),"publication recreated an unavailable destination")
                try fm.createDirectory(at:parent,withIntermediateDirectories:false)
            }else{try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:parent.path)}
            try BundlePublication.publish(pending.local,to:pending.destination,coordinated:true,retry:true)
            try check(try BundlePublication.manifest(output)==expected,"reconnected provider changed a companion file")
        }
    }
    var context=FileNameKind.context(["printerMake":"Canon","printerModel":"PRO-6600","paperName":"Cotton Rag"])
    context["Print"]="Run-02";context["Condition"]="M1"
    let name=FileNameKind.reading.name(context)
    try check(name=="PRO-6600_Cotton-Rag_Run-02_M1_Read-01","unexpected reading name "+name)
    try Data().write(to:dest.appendingPathComponent(name+".ti3"))
    try check(FileNameKind.reading.suggested(context,in:dest,ext:".ti3").hasSuffix("Read-02"),"sequence collision")
    try check(FileNameKind.reading.suggested(context,in:nil,reserved:[name.lowercased()]).hasSuffix("Read-02"),"project reading-name collision")
    let literal=["Proof-","{Printer make}","_","{Model}","_","{Unit}","_","{Paper}","-Final"]
    var noMake=context;noMake["Printer make"]=nil
    try check(FileNameKind.proof.name(noMake,pattern:literal)=="Proof-PRO-6600_Cotton-Rag-Final","optional fields removed literal wording or doubled a separator")
    try check(FileNameKind.proof.name(context,pattern:literal)=="Proof-Canon_PRO-6600_Cotton-Rag-Final","literal prefix changed with a populated field")
    try check(FileNameKind.proof.name([:],pattern:["{Unit}","_","Épreuve 版","-","{Print}"])=="Épreuve 版","Unicode fixed wording was lost")
    try check(FileNameKind.proof.name([:],pattern:["{Unit}","_","{Print}"])=="Proof","empty pattern fallback")
    let literalKey=FileNameKind.proof.key,previousPattern=appPreferences.stringArray(forKey:literalKey)
    defer{if let previousPattern{appPreferences.set(previousPattern,forKey:literalKey)}else{appPreferences.removeObject(forKey:literalKey)}}
    let editor=FileNameSettings(width:480)
    guard let kind=descendants(editor,NSPopUpButton.self).first,let tokens=descendants(editor,NSTokenField.self).first else{throw WorkError("Missing native filename editor")}
    kind.selectItem(withTitle:FileNameKind.proof.rawValue);_=kind.sendAction(kind.action,to:kind.target)
    let paste=NSPasteboard.withUniqueName();defer{paste.releaseGlobally()}
    paste.setString(literal.joined(),forType:.string)
    tokens.objectValue=editor.tokenField(tokens,readFrom:paste);_=tokens.sendAction(tokens.action,to:tokens.target)
    try check(FileNameKind.proof.parts==literal,"the native filename editor changed the literal text or token order")
    let preview=FileNameKind.proof.name(noMake,pattern:literal)
    try check(FileNameKind.proof.suggested(noMake,in:nil)==preview && FileNameKind.proof.suggested(noMake,in:nil,reserved:[preview,preview+"-2"])==preview+"-3","preview, generated name or fixed-name collision")
    var current:OutputNameContext?=OutputNameContext(values:context)
    let liveNames=FileNameSettings(width:480){_ in current}
    guard let typeMenu=descendants(liveNames,NSPopUpButton.self).first else{throw WorkError("Filename type picker missing")}
    func visibleName()->String {descendants(liveNames,NSTextField.self).map(\.stringValue).first{$0.hasPrefix("Preview · ") || $0.hasPrefix("Example · ")} ?? ""}
    for kind in FileNameKind.allCases {
        typeMenu.selectItem(withTitle:kind.rawValue);_=typeMenu.sendAction(typeMenu.action,to:typeMenu.target)
        try check(visibleName()=="Preview · "+kind.suggested(context,in:nil),"Settings and the output action disagree for "+kind.rawValue)
    }
    typeMenu.selectItem(withTitle:FileNameKind.reading.rawValue);_=typeMenu.sendAction(typeMenu.action,to:typeMenu.target)
    var nextProjectValues=FileNameKind.context(["printerModel":"Epson P900","paperName":"Baryta"],project:"Evening prints")
    nextProjectValues["Print"]="Sheet 03"
    let firstStem=FileNameKind.reading.suggested(nextProjectValues,in:nil)
    current=OutputNameContext(values:nextProjectValues,reserved:[firstStem])
    liveNames.refreshPreview();let collision=visibleName();liveNames.refreshPreview()
    try check(collision==visibleName() && collision=="Preview · "+FileNameKind.reading.suggested(nextProjectValues,in:nil,reserved:[firstStem]) && collision.contains("Sheet-03"),"a project or print change must refresh the preview without allocating a sequence")
    let instant=Date(timeIntervalSince1970:123456)
    let timed=["{Date}","_","{Time}","_","{Sequence}"]
    try check(current?.suggestion(.reading,pattern:timed,at:instant)==FileNameKind.reading.name(nextProjectValues,sequence:1,pattern:timed,at:instant),"time variables must use a single snapshot")
    current=nil;liveNames.refreshPreview()
    try check(visibleName().hasPrefix("Example · "),"closing the project must label the example")
    var customMix=PatchRecipes();customMix.values["m"]="5"
    try check(try customMix.minimumBuild(gray:0,build:48)==125,"a 5-step RGB cube requires 125 build patches")
    var inputs=[ComparisonInput]()
    for i in 0..<5 {
        let table=WorkTable(sourceDigest:"digest-\(i)",kind:"CTI3",metadata:["DEVICE_CLASS":"OUTPUT"],fields:["SAMPLE_ID"]+rgbFields+labFields,rows:[["1","20","20","20",String(30+i),"0","0"],["2","20","20","20",String(38+i),"1","2"]])
        let file=WorkFile(id:UUID(),path:"Printer \(i).ti3",digest:table.sourceDigest)
        inputs.append(try ComparisonInput(file,table:table,url:root.appendingPathComponent(file.path),name:file.name,condition:i==0 ? "M0":"M1",target:"one target",precision:nil))
    }
    var report=ReadingComparison(inputs:inputs,baseline:inputs[0].id)
    try check(report.results().count==4 && report.results().allSatisfy{$0.pairs.count==2 && $0.condition=="M0 → M1" && $0.median != nil && $0.p95 != nil},"four mixed-condition comparisons by patch identity")
    let comparison=ComparisonWindow()
    comparison.show(inputs)
    guard let content=comparison.window.contentView else{throw WorkError("Missing comparison window.")}
    let table=descendants(content,WorkGrid.self).first
    try check(table?.table.numberOfRows==4 && table?.table.tableColumns.first?.title=="Comparison","the native comparison table omitted a candidate")
    for appearance in [NSAppearance.Name.aqua,.darkAqua,.accessibilityHighContrastAqua,.accessibilityHighContrastDarkAqua] {
        comparison.window.appearance=NSAppearance(named:appearance)
        for width in [700,1080] {
            comparison.window.setContentSize(NSSize(width:width,height:540));comparison.window.layoutIfNeeded()
            try check(table?.table.tableColumns.allSatisfy{$0.width>0}==true,"numeric columns collapsed")
        }
        comparison.window.displayIfNeeded()
        if let view=comparison.window.contentView?.superview,let image=view.bitmapImageRepForCachingDisplay(in:view.bounds) {
            view.cacheDisplay(in:view.bounds,to:image)
            try image.representation(using:.png,properties:[:])?.write(to:root.appendingPathComponent("Comparison-"+appearance.rawValue+".png"))
        }
    }
    comparison.window.orderOut(nil)
    report.baseline=inputs[3].id
    let opened=try JSONDecoder().decode(ReadingComparison.self,from:JSONEncoder().encode(report.snapshot()))
    try check(opened.csv==report.csv && opened.baseline==inputs[3].id,"comparison reopen/export changed the baseline or results")
    func checkReopenedPicker(_ saved:ReadingComparison,extra:ComparisonInput,spot:Bool)throws {
        let file=root.appendingPathComponent(spot ? "Color comparison.lightpresscomparison":"Printer comparison.lightpresscomparison")
        try JSONEncoder().encode(saved.snapshot()).write(to:file)
        let reopened=ComparisonWindow()
        let body=reopened.window.contentView!
        var available=[ComparisonWindow.Source](),requested=0,showedProgress=false
        reopened.projectSources={base,reply in
            if base.id==saved.baseline,(base.lab != nil)==spot{requested+=1}
            showedProgress=descendants(body,NSProgressIndicator.self).contains{!$0.isHiddenOrHasHiddenAncestor}
            reply(.init(sources:available))
        }
        try reopened.open(file);defer{reopened.window.orderOut(nil)}
        let baseline=descendants(body,NSPopUpButton.self).first
        try check(baseline?.titleOfSelectedItem==saved.inputs.first(where:{$0.id==saved.baseline})?.name,"opening the file changed the selected baseline")
        let oldCount=saved.inputs.count
        guard let add=descendants(body,NSButton.self).first(where:{$0.title=="Add from Projects…"}),add.isEnabled else{throw WorkError("A reopened comparison has no project picker")}
        let existing=saved.inputs[0]
        available=[(existing.id,"Already included",{existing}),(extra.id,extra.name,{extra})]
        add.performClick(nil)
        guard let sheet=reopened.window.attachedSheet,let panel=sheet.contentView,let choices=descendants(panel,WorkGrid.self).first else{throw WorkError("Project picker did not open")}
        try check(showedProgress && descendants(body,NSProgressIndicator.self).isEmpty,"project discovery shows progress until the available readings are ready")
        try check(requested==1 && choices.table.numberOfRows==1,"picker failed to refresh or included an existing input")
        choices.table.selectSourceRow(0);reopened.window.endSheet(sheet,returnCode:.alertFirstButtonReturn)
        let limit=Date().addingTimeInterval(5)
        while baseline?.numberOfItems==oldCount && Date()<limit{RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
        try check(baseline?.numberOfItems==oldCount+1 && baseline?.titleOfSelectedItem==saved.inputs.first(where:{$0.id==saved.baseline})?.name,"adding a project input after reopen changed the baseline or omitted the input")
    }
    var sixth=inputs[0];sixth.id=UUID();sixth.name="Sixth printer";sixth.url=root.appendingPathComponent("Sixth.ti3")
    try checkReopenedPicker(report,extra:sixth,spot:false)
    report.inputs[4].table?.metadata["OBSERVER"]="1964_10";try check(report.results().last?.pairs.isEmpty==true,"incompatible bases produced a delta")
    try check(InstrumentDriver.families.count==21 && InstrumentDriver.families.allSatisfy{InstrumentDriver.family($0.1[0])==$0.0},"public Argyll driver family mapping")
    for (family,models) in InstrumentDriver.families {
        var replay=SpotreadReader(),events=[SpotEvent]()
        let prompt="Instrument Type: "+models[0]+"\r\nPress space to take a reading:"
        for chunk in prompt.utf8.map({String(UnicodeScalar($0))}){events += replay.feed(chunk)}
        try check(events.contains(.instrument(key:"Instrument Type",value:models[0])) && events.contains(.ready),"split identification or ready prompt for "+family)
    }
    var parser=SpotreadReader(),state=SpotReadState();state.started(condition:"M0")
    for fragment in ["Result is XYZ: 20 20"," 20, LCh: 51 20 90\nResult is Y: 4, L*: 21\n"] {for event in parser.feed(fragment){_=state.apply(event)}}
    try check(state.readings.count==1 && abs(state.readings[0].lab.b-20)<0.00001 && state.photometry.count==1,"alternate Argyll output was lost")
    try check(state.csv.contains("LCh") && state.csv.contains("Luminance"),"alternate observations missing from CSV")
    let archive=SpotReadPage.Archive(version:1,name:"Paper study",readings:state.readings,photometry:state.photometry)
    let read=try JSONDecoder().decode(SpotReadPage.Archive.self,from:JSONEncoder().encode(archive))
    var restored=SpotReadState();try restored.restore(read.readings,photometry:read.photometry ?? [])
    try check(restored.csv==state.csv,"spot session changed on reopen")
    let measured=ComparisonInput(restored.readings[0])
    var another=measured;another.id=UUID();another.name="Second spot"
    try checkReopenedPicker(ReadingComparison(inputs:[measured],baseline:measured.id),extra:another,spot:true)
    let preset=TargetPreset(fields:[:],menus:[:],rulerSpan:0,manualSpan:0,calibration:nil,plannerTotal:97,validation:2,repeats:2,boundary:12,gray:4,recipes:PatchRecipes(colors:[[128,42,219]]))
    let capacity=try TargetExport.supplementalSheetCapacity(width:100,height:120,margin:6,instrument:"i1",sixteenBit:false)
    for roll in [false,true] {
        let count=capacity+1,pages=2,leaf=roll ? "Roll":"Sheets"
        var job=TargetExport(printCondition:[:],preset:preset,total:count,capacity:capacity,pages:pages,width:100,fullLength:120,finalLength:roll ? 95:120,scanSpan:120,across:false,argyll:true,flags:["-ii1","-t45","-M6","-R17"])
        let preview=try PreparedPatchLayout(job),output=root.appendingPathComponent(leaf+" output")
        job.preparedLayout=preview;try job.write(to:output,chartName:"Printer study")
        func locations(_ url:URL)throws->PhysicalPatchMap{
            var map=PhysicalPatchMap()
            for design in try ChartAssets.designs(in:url,project:project.id,index:0){
                let t=try WorkTable.read(design.url,indexOnly:true)[0]
                try map.append(t,bySampleID:true,pages:design.printedPages)
            }
            return map
        }
        let a=try locations(preview.folder),b=try locations(output)
        try check(a.sheets.count==pages && a.colors.count==count && a.descriptions==b.descriptions && a.sheets.map{$0.rows.map(\.slots)}==b.sheets.map{$0.rows.map(\.slots)},"\(leaf) preview disagreed with exported TI2")
        for (slot,color) in a.colors {
            try check(color==b.colors[slot],"\(leaf) changed sample \(slot+1)'s device value at export")
        }
        let history=try JSONDecoder().decode([[String]].self,from:Data(contentsOf:output.appendingPathComponent("commands.json")))
        try check(history.filter{($0.first as NSString?)?.lastPathComponent=="printtarg"}.allSatisfy{$0.last?.hasPrefix("Printer study")==true},
                  "\(leaf) has the wrong named chart in its printtarg receipt")
    }
    let inkPreset=TargetPreset(fields:[:],menus:[:],rulerSpan:0,manualSpan:0,calibration:nil,plannerTotal:48,validation:5,repeats:1,boundary:0,gray:0,
                               recipes:PatchRecipes(values:["e":"5","B":"3","l":"200","T":"150"]))
    var vector=TargetExport(printCondition:[:],preset:inkPreset,total:48,capacity:80,pages:1,width:210,fullLength:297,finalLength:297,scanSpan:297,across:false,
                            argyll:true,flags:["-ii1","-m6","-R17"])
    let prepared=try PreparedPatchLayout(vector)
    try check(prepared.generatedCounts==[34,0,8],"the 42-row advanced recipe needs 34 other RGBs and eight endpoint samples")
    vector.preparedLayout=prepared
    for name in ["Named study","build-recipes"] {
        let output=root.appendingPathComponent(name)
        try vector.write(to:output,chartName:name)
        let raw=try WorkTable.read(output.appendingPathComponent("Generator/build-recipes.ti1"),indexOnly:true)[0]
        let assembled=try WorkTable.read(output.appendingPathComponent(name+".ti1"),indexOnly:true)[0]
        let ti2=try WorkTable.read(output.appendingPathComponent(name+".ti2"),indexOnly:true)[0]
        try check(raw.rows.count==42 && assembled.rows.count==48 && ti2.rows.count==48,"raw targen recipes were overwritten by the assembled chart")
        for table in [raw,assembled,ti2] {
            try check(table.metadata["TOTAL_INK_LIMIT"].flatMap(Double.init)==200 && table.metadata["TEXT_SPACER_TOTAL_INK_LIMIT"].flatMap(Double.init)==150,"ink limits missing from generated chart")
        }
        let design=try ChartAssets.designs(in:output,project:project.id,index:0)[0]
        let opened=ImportedTargetView(source:design,layout:false)
        let shown=descendants(opened,WorkGrid.self).first?.rows.compactMap(\.first) ?? []
        try check(shown.filter{$0=="Fit"}.count==42 && shown.filter{$0=="Holdout"}.count==5 && shown.filter{$0=="Control"}.count==1,
                  "reopening the generated chart did not restore the roles for its actual printed samples")
        let ps=try String(contentsOf:output.appendingPathComponent(name+".ps"),encoding:.utf8)
        let history=try JSONDecoder().decode([[String]].self,from:Data(contentsOf:output.appendingPathComponent("commands.json")))
        try check(ps.contains("Chart \""+name+"\"") && history.map{$0.last ?? ""}==["Generator/build-recipes",name],"page caption, raw artifact or executed command has the wrong identity")
    }
    var partialSheets=PhysicalPatchMap()
    let fourPasses=WorkTable(kind:"CTI2",metadata:["PASSES_IN_STRIPS2":"3,1","PAPER_SIZE":"300x200"],fields:["SAMPLE_ID","SAMPLE_LOC"]+rgbFields,
                             rows:[["1","A1","0","0","0"],["2","B1","15","15","15"],["3","C1","50","50","50"],["4","D1","75","75","75"]])
    try partialSheets.append(fourPasses,pageCount:2,bySampleID:true)
    let cut=WorkTable(kind:"CTI2",metadata:["PASSES_IN_STRIPS2":"1","PAPER_SIZE":"100x200"],fields:fourPasses.fields,rows:[["5","A1","90","90","90"]])
    try partialSheets.append(cut,pageCount:1,bySampleID:true)
    let sheetSelection=PhysicalPatchSelection();sheetSelection.map=partialSheets;sheetSelection.selected=3
    try check(partialSheets.sheets.map(\.passCapacity)==[3,3,1] && partialSheets.sheets.map(\.paperAspect)==[1.5,1.5,0.5] && sheetSelection.sheetIndex==1,
              "the short last sheet keeps its pass scale and table selection, while a separate cut uses its own")
    var legacyChart=fourPasses;legacyChart.metadata=["PASSES_IN_STRIPS":"j2","STEPS_IN_PASS":"1"]
    try check(PrintedPatchLayout(legacyChart).pages==[0..<45,45..<47],"legacy base-62 strip counts preserve the sheet break after pass 45")
    let siblings=["sheet_03.tif","sheet_01.tif","sheet_03.tiff","sheet_04.ps"].map{root.appendingPathComponent($0)}
    try check(PrintedChartPages(chartName:"sheet.ti2",files:siblings.map{($0.lastPathComponent,$0)}).images(for:4)==[siblings[1],nil,nil,nil],
              "missing and duplicate page numbers leave gaps after the first TIFF")
    let renamed=root.appendingPathComponent("Relocated.tiff")
    let study=WorkFile(id:UUID(),path:"Study_02.ti2"),linkedPage=WorkFile(id:UUID(),path:"Study_02.tif")
    let numberedName=ImportedTargetDesign(file:study,url:root.appendingPathComponent(study.name),pages:[renamed],companions:[(linkedPage,renamed)]).printedPages
    let missingFirst=PrintedChartPages(chartName:"Study.ti2",files:[("Study_01.ps",siblings[0]),("Study_02.tif",renamed)])
    try check(numberedName.count==1 && numberedName.images(for:1)==[renamed] && missingFirst.images(for:1)==[nil] && missingFirst.images(for:2)==[nil,renamed],
              "the recorded TI2 stem distinguishes a renamed single-page TIFF from an image of sheet two")
    let adjacent=[WorkFile(id:UUID(),path:"Study.ti2"),study,linkedPage,WorkFile(id:UUID(),path:"Study_01.tif")]
    let firstChart=ImportedTargetDesign(file:adjacent[0],folder:root,members:adjacent),secondChart=ImportedTargetDesign(file:study,folder:root,members:adjacent)
    try check(firstChart.pages.map(\.lastPathComponent)==["Study_01.tif"] && secondChart.pages.isEmpty,
              "a TIFF that could belong to two neighboring charts is not attached to either")
    var packed=fourPasses;packed.metadata["TARGET_INSTRUMENT"]="X-Rite DTP41"
    let formats=["chart.ps","chart.tif"].map{root.appendingPathComponent($0)}
    var packedMap=PhysicalPatchMap();try packedMap.append(packed,bySampleID:true,pages:PrintedChartPages(chartName:"chart.ti2",files:formats.map{($0.lastPathComponent,$0)}))
    try check(packedMap.sheets.count==1 && packedMap.sheets[0].hasKnownPage==false,
              "two formats of the same DTP41 sheet cannot establish a page break between two reader strips")
    var conflicting=cut;conflicting.rows=[["6","A1","0","0","0"],["1","A2","100","0","0"]]
    let before=partialSheets.locations
    var rejected=false
    do{try partialSheets.append(conflicting,pageCount:1,bySampleID:true)}catch{rejected=true}
    try check(rejected && partialSheets.locations==before && partialSheets.sheets.count==3,
              "sample ID 1 on a later cut cannot replace the first sheet's patch or leave sample 6 behind")
    conflicting.rows[0][0]="1"
    var importedRows=PhysicalPatchMap();try importedRows.append(conflicting,pageCount:1,bySampleID:false)
    try check(importedRows.locations==[0:"A1",1:"A2"],"imported RGB rows with repeated sample IDs keep their separate locations")
    conflicting.rows[1][0]="3"
    var skippedSample=PhysicalPatchMap();try skippedSample.append(conflicting,pageCount:1,bySampleID:true)
    try check(skippedSample.colorsInSampleOrder(count:2)==nil && partialSheets.colorsInSampleOrder(count:5)?.count==5,
              "the cube accepts continuous sample IDs and rejects a gap even when its patch count matches")
    let coldSource=recoverable.appendingPathComponent("Interrupted printer target"),coldDestination=root.appendingPathComponent("Offline volume/Printer target")
    try fm.copyItem(at:root.appendingPathComponent("Sheets output"),to:coldSource)
    do{try BundlePublication.publish(coldSource,to:coldDestination,coordinated:true,project:project.id);throw WorkError("Offline export reported success")}
    catch is PendingPublication{}
    let spotFolder=moved.appendingPathComponent("Spot readings")
    try fm.createDirectory(at:spotFolder,withIntermediateDirectories:true)
    try fm.copyItem(at:root.appendingPathComponent("Final.lightpressspot"),to:spotFolder.appendingPathComponent("Final.lightpressspot"))
    print("Verified workspace transfer, missing project and linked file recovery, verified export retries, filename patterns, live Spot Read save and drain, repeat averages, reopened comparison pickers, and every randomized patch on sheets and roll cuts.")
}
