import Foundation

func verifyPortableProject(in root:URL)throws {
    let fm=FileManager.default,fixture=root.appendingPathComponent(UUID().uuidString)
    let originals=fixture.appendingPathComponent("Originals"),source=fixture.appendingPathComponent("Working")
    let exports=fixture.appendingPathComponent("Exports"),library=fixture.appendingPathComponent("Restored")
    for dir in [originals,source,exports,library] {try fm.createDirectory(at:dir,withIntermediateDirectories:true)}
    defer{try? fm.removeItem(at:fixture)}
    func check(_ condition:Bool,_ message:String)throws {if !condition {throw WorkError("Portable project · "+message)}}
    var project=ProfileProject(id:UUID(),name:"Baryta")
    func link(_ name:String,_ text:String,in folder:URL)throws->WorkFile {
        let url=originals.appendingPathComponent(name)
        if !fm.fileExists(atPath:url.path) {try Data(text.utf8).write(to:url)}
        let digest=try OpenWork.stream(url).digest,file=WorkFile(id:UUID(),path:name,digest:digest)
        try LinkedAsset.install(url,id:file.id,digest:digest,at:OpenWork.ownedMember(file,folder))
        return file
    }
    let owner=UUID(),packageID=UUID()
    let other=fixture.appendingPathComponent(UUID().uuidString+".lightpresswork")
    let package=source.appendingPathComponent("Validation/"+packageID.uuidString+".lightpresswork")
    let page=try link("Trial.tif","printable page",in:other)
    let roles=try link("patch-roles.csv","sample_id,role,chart\n1,build,Trial\n",in:other)
    var chart=try link("Trial.ti2","CTI2\nNUMBER_OF_FIELDS 5\nBEGIN_DATA_FORMAT\nSAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 1\nBEGIN_DATA\n1 A1 0 0 0\nEND_DATA\n",in:other)
    chart.dependencies=[roles.id,page.id]
    let unrelated=try link("Other paper.txt","Do not export",in:other)
    var material=WorkRecord(name:"Metallic",files:[chart,page,roles,unrelated],project:owner)
    material.requiredRoleTargets=[chart.id]
    try JSONEncoder().encode(material).write(to:other.appendingPathComponent("work.json"))
    let data="CTI3\nDEVICE_CLASS OUTPUT\nNUMBER_OF_FIELDS 8\nBEGIN_DATA_FORMAT\nSAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 1\nBEGIN_DATA\n1 A1 0 0 0 12 1 0\nEND_DATA\n"
    let first=try link("Scan.ti3",data,in:source)
    let second=try link("Scan.ti3",data,in:package)
    let profile=try link("Trial.icc","recorded profile bytes",in:package)
    let revision=ProjectRevision(id:UUID(),name:profile.name,added:Date(),keptWork:packageID,occurrence:profile.id,importedSHA256:profile.digest)
    let generated=source.appendingPathComponent("Targets/Saved")
    try fm.createDirectory(at:generated,withIntermediateDirectories:true)
    for file in [page,chart,roles] {
        try fm.copyItem(at:originals.appendingPathComponent(file.name),to:generated.appendingPathComponent(file.name))
    }
    let hashes=[page,chart,roles].map{$0.digest!+"  "+$0.name}.joined(separator:"\n")
    try Data(hashes.utf8).write(to:generated.appendingPathComponent("SHA256SUMS"))
    try Data("Excluded".utf8).write(to:generated.appendingPathComponent("Removed.ti3"))
    project.targets=[generated]
    project.revisions=[revision];project.extraReadings=[first]
    project.useInputs(chart:chart.digest,readings:second.id.uuidString,for:6)
    var record=WorkRecord(name:"Saved check",files:[second,profile],project:project.id)
    record.targets[second.id.uuidString]=chart.id.uuidString
    record.buildInputs[profile.id.uuidString]=second.id
    record.checked=Date()
    record.checks=[SavedCheck(profile:profile.id,readings:second.id,table:0,relationship:"Build fit",mapping:ColumnMap(device:[2,3,4],measured:[5,6,7],xyz:false,maximum:100),count:1,median:1,percentile95:1,worstRow:0,maximum:1,transform:"D50")]
    try JSONEncoder().encode(record).write(to:package.appendingPathComponent("work.json"))
    try JSONEncoder().encode(project).write(to:source.appendingPathComponent("project.json"))
    let removed=source.appendingPathComponent("Measurements/"+UUID().uuidString+".lightpresswork")
    try fm.createDirectory(at:removed,withIntermediateDirectories:true)
    try JSONEncoder().encode(WorkRecord(name:"Removed",project:project.id)).write(to:removed.appendingPathComponent("work.json"))
    for dir in [removed,source.appendingPathComponent("Files"),source.appendingPathComponent("Targets/Old")] {
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        try Data("Excluded".utf8).write(to:dir.appendingPathComponent("Removed.ti3"))
    }
    let export=ProjectFolderExport(source:source,name:project.title,imports:[(package,record)],targets:project.targets,
        revisions:[(revision,originals.appendingPathComponent(profile.name))],availableImports:[(other,material)]){targets,_ in
            var record=project;record.targets=targets;return try JSONEncoder().encode(record)
        }
    _=try export.preview()
    let cancellation=Progress();cancellation.cancel()
    do {
        _=try export.write(in:exports,progress:cancellation)
        throw WorkError("Canceled export published a folder.")
    }catch is FileOperationCancelled {}
    try check(try fm.contentsOfDirectory(atPath:exports.path).isEmpty,"Canceled export left a private stage to retry.")
    let midCopy=Progress()
    let observer=midCopy.observe(\.completedUnitCount,options:.new){step,_ in
        if step.completedUnitCount==1 {step.requestFileCancellation()}
    }
    do {_=try export.write(in:exports,progress:midCopy);throw WorkError("An interrupted export published a folder.")}
    catch is FileOperationCancelled {}
    observer.invalidate()
    try check(midCopy.completedUnitCount==1 && (try fm.contentsOfDirectory(atPath:exports.path)).isEmpty,
              "Canceling after the first verified file left a partial export.")
    let pending=Progress()
    pending.requestFileCancellation()
    try check((try? pending.beginPublication())==nil,"A canceled task entered publication.")
    let progress=Progress(),exportLog=TaskJournal("Export")
    let portable=try export.write(in:exports,progress:progress,journal:exportLog)
    progress.requestFileCancellation()
    let event=exportLog.view()
    try check(event.tail.contains("Checking the current project files") && event.tail.contains("Copying file 1 of \(progress.totalUnitCount)") &&
              event.tail.contains("Verifying copy 1 of \(progress.totalUnitCount)") && event.phase=="Finishing export" && event.active,
              "Export did not report the checked snapshot, copy, verification and publication separately.")
    try check(!progress.isCancellable && !progress.isCancelled && progress.totalUnitCount==progress.completedUnitCount && progress.completedUnitCount>0,
              "An export accepted cancellation after finalization or reported the wrong count.")
    try check(LinkedAsset.id(at:OpenWork.ownedMember(first,source))==first.id,"Export changed a working link.")
    let members=try BundlePublication.manifest(portable)
    for file in [first,profile,chart,page,roles] {
        try check(members.values.filter{$0==file.digest}.count==1,"Expected one copy of "+file.name+".")
    }
    try check(!members.values.contains(unrelated.digest!) && !members.keys.contains{$0.contains(".lightpress-") || $0.contains("Removed.ti3")},"Export included unrelated files or local authorizations.")
    try fm.removeItem(at:originals)
    try check((try? export.write(in:exports))==nil && (try fm.contentsOfDirectory(atPath:exports.path)).count==1,"Missing originals left an incomplete export.")
    try fm.removeItem(at:other);try fm.removeItem(at:source)
    let restored=library.appendingPathComponent("Baryta")
    let importLog=TaskJournal("Import")
    _=try ProjectImportPlan(portable).copy(to:restored,filingAs:nil,recoverIncompleteChecks:false,journal:importLog)
    let imported=importLog.view()
    try check(imported.active && imported.tail.contains(restored.path) && imported.tail.contains("Restoring file 1 of ") &&
              imported.tail.contains("Checking profile 1 of 1") && imported.phase=="Verifying the saved project",
              "The portable import lost its destination or finished before verifying the saved project.")
    let saved=try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:restored.appendingPathComponent("project.json")))
    guard let local=ProjectFolders.package(in:restored,id:packageID) else{throw WorkError("The saved comparison is missing.")}
    let readProgress=Progress(totalUnitCount:0),readLog=TaskJournal("Opening",cancellation:readProgress)
    let recovered=try OpenWork.open([local],journal:readLog)
    try check(readProgress.totalUnitCount==Int64(recovered.record.files.count) && readProgress.completedUnitCount==readProgress.totalUnitCount &&
              readLog.view().tail.contains("Checking saved file 1 of "),"Opening a package did not report the number of members checked.")
    let discovery=TaskJournal("Discovering")
    let looseWork=try OpenWork.open(saved.targets,journal:discovery)
    try check(discovery.view().tail.contains("Files found · \(looseWork.record.files.count)\n"),"Folder discovery did not report the actual number of files.")
    readProgress.requestFileCancellation()
    do {_=try OpenWork.open([local],journal:readLog);throw WorkError("Opening a canceled package continued into verification.")}
    catch is FileOperationCancelled {}
    var expected=project
    expected.targets=[restored.appendingPathComponent("Targets/Saved")]
    try check(saved.targets.map(\.path)==expected.targets.map(\.path),"The restored chart still points to its old folder.")
    expected.targets=saved.targets
    try check(saved==expected && recovered.linkSlots.isEmpty && recovered.record.checks?.first?.median==1,"The restored check or selection changed.")
    try check(try OpenWork.stream(saved.targets[0].appendingPathComponent(page.name)).digest==page.digest,"The generated target lost its shared page.")
    try check(try OpenWork.stream(OpenWork.ownedMember(first,restored)).digest==second.digest && first.id != second.id,"Two observations became one.")
    let design=ImportedTargetDesign(file:chart,folder:local,members:recovered.record.files)
    let graph=ProjectRelationships(saved,folder:restored,designs:[design],packages:[(local,recovered.record)],projects:[saved])
    let reading=ProjectRelationships.readingID(second.id),target=ProjectRelationships.chartID(chart)
    try check(graph.item(target)?.links.contains{$0.1==reading}==true && graph.item(reading)?.links.contains{$0.1==target}==true,"The restored chart lost a measurement link.")
    let duplicate=library.appendingPathComponent("Duplicate")
    let loose=ProjectRevision(id:UUID(),name:"Loose.icc",added:Date())
    let looseFile=restored.appendingPathComponent("Revisions/"+loose.id.uuidString+"/"+loose.name)
    try fm.createDirectory(at:looseFile.deletingLastPathComponent(),withIntermediateDirectories:true)
    try Data("Loose revision".utf8).write(to:looseFile)
    var expanded=saved
    expanded.revisions.append(loose)
    var copy=ProfileProject(id:UUID(),name:"Duplicate")
    copy.revisions=expanded.revisions;copy.extraReadings=expanded.extraReadings;copy.toolInputs=expanded.toolInputs;copy.targets=expanded.targets
    try ProjectDuplicate.write(copy,original:expanded,source:restored,folder:duplicate,imports:[(local,recovered.record)])
    let linked=try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:duplicate.appendingPathComponent("project.json")))
    guard let packageCopy=linked.revisions.first?.keptWork,packageCopy != packageID,
          let recordCopy=ProjectFolders.package(in:duplicate,id:packageCopy),
          let looseID=linked.revisions.last?.keptWork,let looseCopy=ProjectFolders.package(in:duplicate,id:looseID) else{
        throw WorkError("The duplicate lost a profile.")
    }
    let comparison=try OpenWork.package(recordCopy),direct=try OpenWork.package(looseCopy)
    try check(comparison.record.project==copy.id && comparison.linkSlots.count==recovered.record.files.count && linked.toolInputs==saved.toolInputs,"Duplicate lost links, profile ownership or tool choices.")
    try check(linked.targets==saved.targets && !fm.fileExists(atPath:duplicate.appendingPathComponent("Targets/Saved").path),"Duplicate copied a generated target.")
    let before=Explorer.loadDesigns(for:saved,folder:restored,packages:[]),after=Explorer.loadDesigns(for:linked,folder:duplicate,packages:[])
    try check(!before.isEmpty && before.map(\.file.id)==after.map(\.file.id),"Duplication detached the generated chart from its original scans.")
    func shared(_ actual:URL?,_ expected:URL)throws {
        guard let actual,let stamp=LinkedAsset.Stamp(expected),LinkedAsset.Stamp(actual)==stamp else{
            throw WorkError("Duplicate uses "+(actual?.path ?? "no file")+" instead of "+expected.path+".")
        }
    }
    try shared(comparison.url(second),recovered.url(second))
    try shared(OpenWork.member(first,duplicate),OpenWork.member(first,restored))
    try shared(direct.urls[loose.id],looseFile)
    try check((try? ProjectFolderExport.restore(portable,in:library,projectDirectory:restored))==nil,"Restore replaced the working project.")
    let damaged=library.appendingPathComponent("Damaged")
    let pagePath=members.first{$0.value==page.digest}!.key
    try Data("replacement".utf8).write(to:portable.appendingPathComponent(pagePath),options:.atomic)
    try check((try? ProjectFolderExport.restore(portable,in:library,projectDirectory:damaged))==nil && !fm.fileExists(atPath:damaged.path),"Restore accepted a changed target page.")
    print("Verified portable project checksums, shared files, distinct readings, saved results, two-way chart links and restore without originals.")
}
