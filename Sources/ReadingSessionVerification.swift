import AppKit

func verifyNativeModeHistory(in root:URL)throws {
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
    var file=WorkFile(id:UUID(),path:"Partial.ti3")
    let url=OpenWork.ownedMember(file,root)
    try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
    let rows="""
    CTI3
    DEVICE_CLASS OUTPUT
    MEASUREMENT_CONDITION M2
    NUMBER_OF_FIELDS 8
    BEGIN_DATA_FORMAT
    SAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B
    END_DATA_FORMAT
    NUMBER_OF_SETS 1
    BEGIN_DATA
    1 A1 0 0 0 20 0 0
    END_DATA

    """
    try Data(rows.utf8).write(to:url)
    file.digest=try OpenWork.stream(url).digest
    let job=UUID(),now=Date(),child=UUID()
    let parent=AcquisitionAttempt(id:UUID(),date:now,targetSHA256:"chart",printJobID:job,mode:ChartAcquisition.native,
        priorReadingsSHA256:nil,rawSHA256:file.digest,outcome:.partial,observations:1,expected:2,
        spectralBands:0,exitStatus:0,message:"",rawFile:file.id,simulated:false)
    func history(_ mode:String="M2",printID:UUID?=nil,prior:UUID?=nil,simulated:Bool=false)->ReadingSessions {
        let next=AcquisitionAttempt(id:UUID(),date:now.addingTimeInterval(1),targetSHA256:"chart",printJobID:printID ?? job,mode:mode,
            priorReadingsSHA256:file.digest,rawSHA256:"new",outcome:.complete,observations:2,expected:2,
            spectralBands:0,exitStatus:0,message:"",rawFile:child,parentAttemptID:parent.id,priorFileID:prior ?? file.id,simulated:simulated)
        var saved=WorkRecord(name:"Partial",files:[file])
        saved.acquisitionAttempts=[parent,next]
        return ReadingSessions([parent,next],packages:[(root,saved)])
    }
    let linked=history()
    guard linked.history[child]?.first?.id==parent.id,linked.history[child]?.count==2,linked.superseded==[file.id],
          linked.headForPrior[file.id]==[child],linked.issues.isEmpty else{throw WorkError("The declared M2 checkpoint disappeared from the resumed scan.")}
    var separate=[history("M1"),history(printID:UUID()),history(prior:UUID()),history(simulated:true)]
    try Data((rows+"\n").utf8).write(to:url)
    separate.append(history())
    for branch in separate {
        guard branch.history.count==2,branch.history[child]?.count==1,branch.superseded.isEmpty,
              branch.headForPrior[file.id]==[file.id],!branch.issues.isEmpty else{throw WorkError("Incompatible scan checkpoints were combined.")}
    }
}

func verifyReadingSessionRemediation(in folder:URL)throws {
    try verifyNativeModeHistory(in:folder.appendingPathComponent("Native M2"))
    try EarlierReadingImport.verify()
    let fm=FileManager.default
    try fm.createDirectory(at:folder,withIntermediateDirectories:true)
    func check(_ ok:Bool,_ why:String)throws{if !ok{throw WorkError("Reading session verification: "+why)}}
    let target=folder.appendingPathComponent("Chart.ti2")
    let rows=["1 B1 0 0 0","2 A10 50 50 50","3 A2 100 100 100"]
    func chart(_ count:Int,measured:Bool)->Data {
        let fields="SAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B"+(measured ? " LAB_L LAB_A LAB_B":"")
        let data=rows.prefix(count).enumerated().map{i,row in row+(measured ? " \(20+i*30) 1 2":"")}
        return Data(([(measured ? "CTI3\nDEVICE_CLASS OUTPUT\nMEASUREMENT_CONDITION M1":"CTI2"),"NUMBER_OF_FIELDS "+(measured ? "8":"5"),"BEGIN_DATA_FORMAT",fields,"END_DATA_FORMAT","NUMBER_OF_SETS \(count)","BEGIN_DATA"]+data+["END_DATA",""]).joined(separator:"\n").utf8)
    }
    try chart(3,measured:false).write(to:target)
    guard let simulator=SimulatedInstrument.all.first(where:{$0.id=="i1pro3"}) else{throw WorkError("Missing scripted i1Pro 3.")}
    let refused=folder.appendingPathComponent("RGB-only simulation")
    let attemptWithoutXYZ=Result{try ChartAcquisition(target:target,readings:nil,mode:"M1",job:nil,previous:nil,folder:refused,simulating:simulator)}
    guard case .failure(let error)=attemptWithoutXYZ,error.localizedDescription.contains("XYZ"),!fm.fileExists(atPath:refused.path) else{
        throw WorkError("A simulated reader needs expected XYZ values before starting the scan.")
    }
    let chartFile=WorkFile(id:UUID(),path:target.lastPathComponent,digest:try OpenWork.stream(target).digest)
    let table=try ProjectMeasurements.Input(chartFile,target)
    var work=OpenWork(record:WorkRecord(name:"Lineage fixture"),urls:[chartFile.id:target])
    work.record.files=[chartFile]
    func attempt(_ count:Int,previous:AcquisitionAttempt?,prior:WorkFile?)throws->(AcquisitionAttempt,ProjectMeasurements.Input){
        var acquisition=try ChartAcquisition(target:target,readings:try prior.map(work.url),mode:"M1",job:nil,previous:previous,folder:folder.appendingPathComponent(UUID().uuidString))
        acquisition.name="Print 01";try chart(count,measured:true).write(to:acquisition.raw)
        let receipt=try acquisition.finish(status:0),file=try work.retain(receipt,acquisition:acquisition,target:chartFile,prior:prior)
        return try (work.record.acquisitionAttempts!.last!,ProjectMeasurements.Input(file,work.url(file)))
    }
    let (a,first)=try attempt(1,previous:nil,prior:nil),original=try Data(contentsOf:first.url)
    let stable=try ReadingSessions.currentFile(for:first,session:a.sessionID!,in:folder)
    let (b,second)=try attempt(2,previous:a,prior:first.file),(c,last)=try attempt(3,previous:b,prior:second.file)
    let moved=try ReadingSessions.currentFile(for:last,session:c.sessionID!,in:folder)
    try check(stable==moved && fm.contentsEqual(atPath:stable.path,andPath:last.url.path),"a resumed set must publish one stable current TI3")
    try check(try Data(contentsOf:first.url)==original,"a later checkpoint changed a build input")
    try original.write(to:stable,options:.atomic)
    _=try ReadingSessions.currentFile(for:last,session:c.sessionID!,in:folder)
    try check(fm.contentsEqual(atPath:stable.path,andPath:last.url.path),"a stale current file must recover from the committed checkpoint")
    let (other,repeatRead)=try attempt(3,previous:nil,prior:nil)
    var data=ProjectMeasurements(target:table)
    data.sessions=ReadingSessions([c,a,b,c,other])
    for input in [first,second,last,repeatRead] {data.include(input.file,input.url)}
    try check(data.sets.count==2 && data.sessions.history[last.file.id]?.map(\.id)==[a.id,b.id,c.id],"one head per read with all immutable attempts")
    try check(data.resolveSelection(first.file.id.uuidString)?.file.id==last.file.id && data.resolveSelection(last.file.digest)==nil,"legacy ancestor and ambiguous equal-content selection")
    try check(data.resolveSelection(last.file.id.uuidString)?.file.id==last.file.id && data.forBuild.sets.count==2,"independent complete reads sharing bytes remain selectable")
    try check(data.forBuild.selection==nil,"Build must not silently choose a reading when several match")
    var unavailable=data
    unavailable.sets=[last]
    unavailable.selection=first
    try check(unavailable.forBuild.selection==nil && unavailable.resolveSelection(repeatRead.file.id.uuidString)==nil,
              "a different complete set must not replace an unavailable or partial selection")
    try check(unavailable.resolveSelection("")==nil && unavailable.resolveSelection(nil)?.file.id==last.file.id,
              "declining an imported set must preserve an empty selection")
    var project=ProfileProject(id:UUID())
    var chooser=data
    chooser.selection=last
    chooser.selectForTool(5,in:project)
    try check(chooser.selection==nil,"a first visit to Build should ask which of multiple sets to use")
    project.useInputs(chart:data.key,readings:last.file.id.uuidString,for:5)
    project.useInputs(chart:data.key,readings:repeatRead.file.id.uuidString,for:6)
    project.useInputs(chart:"other chart",readings:"other reading",for:4)
    var saved=try JSONDecoder().decode(ProfileProject.self,from:JSONEncoder().encode(project))
    saved.restoreInputs(for:5)
    try check(saved.activeTarget==data.key && saved.measurementSelection?[data.key]==last.file.id.uuidString,
              "Build must reopen with its own chart and measurements")
    saved.restoreInputs(for:6)
    chooser.selectForTool(6,in:saved)
    try check(chooser.selection?.file.id==repeatRead.file.id,"Validate should resolve its own file, even for identical TI3 bytes")
    try check(saved.measurementSelection?[data.key]==repeatRead.file.id.uuidString,
              "Validate must preserve its separate equal-content scan")
    saved.restoreInputs(for:4)
    try check(saved.activeTarget=="other chart" && saved.measurementSelection?["other chart"]=="other reading",
              "Measure & review must remember its own chart")
    let fields=["SAMPLE_ID","SAMPLE_LOC"],values=table.table.rows.map{Array($0.prefix(2))}
    let title="Session verification patches "+UUID().uuidString
    let grid=WorkGrid(fields,values,title:title,locations:table.table)
    try check((0..<3).map{grid.table.sourceRow($0)}==[2,1,0],"printed locations A2/A10/B1 must take precedence over file order")
    var clicked:Int?
    _=grid.offerSpotRead{clicked=$0}
    let action=grid.table.actionsForRow?(0).first
    if let action{_ = NSApp.sendAction(action.action!,to:action.target,from:action)}
    try check(clicked==2,"the contextual command used a different physical patch")
    grid.table.sortDescriptors=[NSSortDescriptor(key:"0",ascending:false)]
    let reordered=WorkGrid(Array(fields.reversed()),values.map{Array($0.reversed())},title:title,locations:table.table)
    try check(reordered.table.sortDescriptors.first?.key=="1" && reordered.table.sortDescriptors.first?.ascending==false && reordered.table.selectedSourceRow==2,"restored sort column and selection must follow semantic identity")
    let measured=try SpotReference(name:"Measured · Print 01",table:last.table,condition:"M1")
    let page=SpotReadPage(wanted:WantedColors(defaults:appPreferences));page.aimAtPatch(measured,index:2)
    try check(page.state.target?.location=="A2","a spot check must aim at the exact selected source row")
    try check(page.referenceMenu.itemTitles.contains("Open Chart Estimates…") &&
              descendants(page.view,NSButton.self).contains{$0.title=="Compare Samples…"},
              "Spot Read needs separate controls for chart estimates and sample comparisons")
    try check((try? SpotReference(estimates:table.table,url:target))==nil,"a printer RGB recipe alone is not a color estimate")
    let estimates=folder.appendingPathComponent("Estimated.ti2")
    let aim=["CTI2","NUMBER_OF_FIELDS 8","BEGIN_DATA_FORMAT","SAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B",
             "END_DATA_FORMAT","NUMBER_OF_SETS 3","BEGIN_DATA",rows[1]+" 62 3 4",rows[2]+" 90 0 0",rows[0]+" 20 1 2","END_DATA",""]
    try Data(aim.joined(separator:"\n").utf8).write(to:estimates)
    let chartTable=try WorkTable.read(estimates)[0],owner=UUID()
    let file=WorkFile(id:UUID(),path:estimates.lastPathComponent,digest:chartTable.sourceDigest)
    let expected=try SpotReference(estimates:chartTable,url:estimates,file:file,project:owner)
    try check(expected.patches[0].name=="A10" && expected.patches[0].lab==Lab(l:62,a:3,b:4) &&
              expected.condition==nil && expected.repeatSpread==nil,"chart estimates must keep their own values and carry no instrument condition")
    for mode in [MeasurementDifferencesView.Reference.chart,.nothing] {
        var result:(Int,Int?)?
        let review=MeasurementDifferencesView(readings:second.table,target:chartTable,requested:mode){result=($0,$1)}
        guard let grid=descendants(review,WorkGrid.self).first,let command=grid.table.actionsForRow?(0).first(where:{$0.title=="Spot read this patch…"}) else{
            throw WorkError("Missing Spot Read action in the partial chart.")
        }
        _=NSApp.sendAction(command.action!,to:command.target,from:command)
        try check(result?.0==1 && result?.1==(mode == .chart ? 0:nil),"the selected reference must follow patch A10 through a sorted partial scan")
    }
    var spot=SpotReadState()
    spot.started(condition:"M1");spot.reference=expected;spot.target=expected.patches[0]
    let actual=Lab(l:60,a:1,b:2)
    _=spot.apply(.reading(xyz:[27,28,24],lab:actual));_=spot.apply(.ready)
    let display=spot.display(requested:"M1")
    try check(display.referenceLabel=="Chart estimate" && display.values.hasPrefix("Estimate") &&
              spot.current?.difference==workDE00(actual,expected.patches[0].lab),"spot ΔE00 must use the intended patch estimate")
    spot.target=expected.patches[1];spot.assignClosest()
    try check(spot.target==expected.patches[1] && spot.last?.patch==expected.patches[0],"a closest-color search must not change the intended chart patch")
    spot.ended()
    let archive=folder.appendingPathComponent("Estimates.lightpressspot")
    _=try SpotReadPage.Archive.save(spot,to:archive)
    let restored=try SpotReadPage.Archive.read(archive)
    let exported=try restored.state.csv
    try check(exported.contains("Estimate L*") && exported.contains("Chart estimate") &&
              restored.state.last?.patch==expected.patches[0],"restoring an estimate must preserve its reference and export labels")
    let window=NSWindow(contentRect:NSRect(x:0,y:0,width:880,height:720),styleMask:[.titled],backing:.buffered,defer:false)
    window.isReleasedWhenClosed=false;window.contentView=page.view;defer{window.close()}
    page.replaceSession(.init(version:1,name:"Estimate comparison",readings:restored.state.readings))
    page.charts={[(expected.name,file.id,{expected})]}
    page.sources={[("Previous print",owner,{measured})]}
    page.listSources();page.referenceMenu.selectItem(withTitle:expected.name)
    _=page.referenceMenu.sendAction(page.referenceMenu.action,to:page.referenceMenu.target)
    page.chartView.onPick?(expected.patches[1]);window.layoutIfNeeded()
    try? captureWindow(window,to:folder.appendingPathComponent("Chart estimate.png"))
    try check(page.referenceMenu.titleOfSelectedItem==expected.name && page.state.target?.name=="A2" &&
              page.closest.title=="Compare to Patch…" && page.closest.isEnabled && !page.conditionNote.stringValue.contains(SpotReadPage.unrecordedCondition),
              "the chosen estimate was relabeled as a measured baseline")
    page.closest.performClick(nil)
    guard let sheet=window.attachedSheet,let content=sheet.contentView,
          descendants(content,NSTextField.self).contains(where:{$0.stringValue.contains(String(format:"%.2f ΔE00",workDE00(actual,expected.patches[1].lab)))}) else{
        throw WorkError("The saved sample did not compare with the selected patch A2.")
    }
    window.endSheet(sheet)
    try check(page.state.readings==restored.state.readings,"the comparison relabeled an existing sample")
    print("Verified Spot Read compares with the chosen TI2 patch, including reordered partial scans, archives and a read-only comparison of an earlier sample.")
    try check(abs(workDE00(Lab(l:50,a:2.6772,b:-79.7751),Lab(l:50,a:0,b:-82.7485))-2.0425)<0.0001,"reported delta must use CIEDE2000")
    print("Verified native reading session heads, stable TI3 recovery, immutable checkpoints, physical patch sort, row context and spot reference.")
    try verifyNativeLinkedFiles(in:folder.appendingPathComponent("Native linked import"),target:target)
}

func verifyNativeLinkedFiles(in root:URL,target:URL)throws {
    let fm=FileManager.default
    let source=root.appendingPathComponent("Source"),destination=root.appendingPathComponent("Restored"),originals=root.appendingPathComponent("Originals")
    try fm.createDirectory(at:originals,withIntermediateDirectories:true)
    var project=ProfileProject(id:UUID())
    let packageID=UUID(),packagePath="Readings/"+packageID.uuidString+".lightpresswork",package=source.appendingPathComponent(packagePath)
    var profile=NSColorSpace.sRGB.iccProfileData!
    profile.replaceSubrange(12..<16,with:"prtr".utf8)
    let files=[("Chart.ti2",try Data(contentsOf:target),source),("Printer.icc",profile,package)]
    let stamp=Date(timeIntervalSince1970:1_590_000_000)
    var members=[WorkFile]()
    for (name,bytes,folder) in files {
        let original=originals.appendingPathComponent(name)
        try bytes.write(to:original)
        try fm.setAttributes([.modificationDate:stamp],ofItemAtPath:original.path)
        let file=WorkFile(id:UUID(),path:name,digest:try OpenWork.stream(original).digest)
        try LinkedAsset.install(original,id:file.id,digest:file.digest!,at:OpenWork.ownedMember(file,folder))
        members.append(file)
    }
    project.chart=try ProjectChart(file:members[0],chart:WorkTable.read(target)[0])
    project.revisions=[ProjectRevision(id:UUID(),name:members[1].name,added:stamp,keptWork:packageID,occurrence:members[1].id,importedSHA256:members[1].digest)]
    let manifest=package.appendingPathComponent("work.json")
    try JSONEncoder().encode(WorkRecord(name:"Retained",files:[members[1]],project:project.id)).write(to:manifest)
    let record=source.appendingPathComponent("project.json")
    try JSONEncoder().encode(project).write(to:record)
    let restoredPackage=destination.appendingPathComponent(packagePath)
    func check(_ result:Bool,_ reason:String)throws {if !result{throw WorkError("Native linked import: "+reason)}}
    try check(try ProjectFolderExport.restoreNative(source,to:destination)==project.id,"restored identity")
    func rejectsImport(_ name:String,containing expected:String)throws {
        let dest=root.appendingPathComponent(name)
        do {_=try ProjectFolderExport.restoreNative(source,to:dest)}
        catch {
            try check(error.localizedDescription.contains(expected) && !fm.fileExists(atPath:dest.path),"a failed import must identify "+expected+" and publish nothing")
            return
        }
        throw WorkError("Expected native import to fail for "+expected)
    }
    try Data("different ICC".utf8).write(to:originals.appendingPathComponent(files[1].0))
    try rejectsImport("Mismatched",containing:files[1].0)
    let offline=root.appendingPathComponent("Offline")
    try fm.moveItem(at:originals,to:offline)
    // Bookmarks can still resolve disposable originals after a same-volume move
    try fm.removeItem(at:offline)
    try rejectsImport("Missing",containing:files[0].0)
    let loaded=try OpenWork.package(restoredPackage)
    try check(loaded.linkSlots.isEmpty && loaded.record.files==[members[1]],"retained occurrence identity and ownership")
    for (n,folder) in [destination,restoredPackage].enumerated() {
        let file=members[n],owned=OpenWork.ownedMember(file,folder)
        try check(LinkedAsset.id(at:owned)==nil && ProjectFolderExport.regularMember(owned,in:folder),"a marker survived publication")
        try check(try OpenWork.stream(owned).digest==file.digest && ProjectFolderExport.FileDates(owned).mtime?.seconds==Int(stamp.timeIntervalSince1970),"changed file bytes or modification time")
    }
    try check(try Data(contentsOf:manifest)==Data(contentsOf:restoredPackage.appendingPathComponent("work.json")),"the retained history changed")
    try check(try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:destination.appendingPathComponent("project.json")))==project,"the project or its profile occurrence changed")
    print("Verified native linked chart and retained ICC import, file dates, offline reopening and atomic rejection of missing or altered originals.")
}
