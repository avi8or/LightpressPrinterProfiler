import AppKit

func verifyReadingSessionRemediation(in folder:URL)throws {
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
    try check(data.selectionKey(for:last)==last.file.id.uuidString && data.forBuild.sets.count==2,"independent complete reads sharing bytes remain selectable")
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
    try check(abs(workDE00(Lab(l:50,a:2.6772,b:-79.7751),Lab(l:50,a:0,b:-82.7485))-2.0425)<0.0001,"reported delta must use CIEDE2000")
    print("Verified native reading session heads, stable TI3 recovery, immutable checkpoints, physical patch sort, row context and spot reference.")
    try verifyNativeLinkedFiles(in:folder.appendingPathComponent("Native linked import"),target:target)
}

private func verifyNativeLinkedFiles(in root:URL,target:URL)throws {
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
    // A same-volume rename can still resolve a macOS bookmark. Remove the disposable originals as well.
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
