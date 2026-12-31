import Foundation

extension WorkspaceLocations {
    /// The Locate button without its panel and background task
    func reconnect(_ id:UUID,to folder:URL)throws {
        try register(LocatedProject(id,title:title(for:id),from:directory(id).standardizedFileURL,to:folder))
    }
}

private func verifyFinderOpenQueue(_ project:URL)throws {
    let queue=FinderOpenQueue(),host=NSObject(),owner=UUID()
    let pair=["A.icc","B.icc"].map{project.appendingPathComponent($0)}
    let broken=[project.appendingPathComponent("Missing.lightpresscomparison")]
    queue.append([],project:nil)
    queue.append(broken,project:nil)
    queue.append([project],project:nil)
    queue.append(pair,project:nil)
    guard queue.incomingProject==project else{throw WorkError("A queued project was invisible to the first-launch folder check.")}
    let release=FileOperationActivity.begin(in:host)
    var received=[[URL]](),owners=[UUID?](),sheet=false,blocked=false
    queue.drain(blocked:{
        if sheet {blocked=true}
        return sheet || FileOperationActivity.isBusy(in:host)
    }){urls,id in
        received.append(urls);owners.append(id)
        if urls==broken {sheet=true}
    }
    guard received.isEmpty else{throw WorkError("Finder interrupted an active file operation.")}
    release()
    let deadline=Date().addingTimeInterval(4)
    while !blocked,Date()<deadline {RunLoop.main.run(until:Date().addingTimeInterval(0.01))}
    queue.append([pair[0]],project:owner)
    queue.append([pair[1]],project:owner)
    queue.drain(blocked:{false}){_,_ in received.append([])}
    guard blocked,received==[broken] else{throw WorkError("A second request overtook a Finder error sheet.")}
    sheet=false
    while !queue.isEmpty,Date()<deadline {RunLoop.main.run(until:Date().addingTimeInterval(0.01))}
    guard received==[broken,[project],pair,[pair[0]],[pair[1]]],owners==[nil,nil,nil,owner,owner] else{
        throw WorkError("Finder lost the order, grouping or original project of queued files.")
    }
    print("Verified queued Finder opens, an error sheet, project scope and separate versus paired profiles.")
}

private func verifyProjectLoading(in root:URL)throws {
    let fm=FileManager.default,locations=WorkspaceLocations(legacy:root,defaults:appPreferences)
    let legacy=ProfileProject(id:UUID()),current=ProfileProject(id:UUID(),unfiled:true),hidden=ProfileProject(id:UUID())
    let gone=UUID(),foreign=UUID()
    let folder=root.appendingPathComponent("Current Work"),wrong=root.appendingPathComponent("Wrong")
    func put(_ p:ProfileProject,at url:URL)throws {
        try fm.createDirectory(at:url,withIntermediateDirectories:true)
        try p.nativeRecord(in:url).write(to:url.appendingPathComponent("project.json"),options:.atomic)
    }
    try put(legacy,at:root.appendingPathComponent(legacy.id.uuidString))
    try put(current,at:folder)
    try verifyFinderOpenQueue(folder)
    try put(hidden,at:root.appendingPathComponent(hidden.id.uuidString))
    try put(ProfileProject(id:UUID()),at:wrong)
    locations.mark(hidden.id,trashed:true)
    locations.remember(folder,for:current.id)
    locations.remember(wrong,for:foreign)
    locations.remember(root.appendingPathComponent("Missing"),for:gone)
    defer {
        locations.mark(hidden.id,trashed:false)
        for id in [current.id,gone,foreign] {locations.forget(id)}
    }
    let activity=TaskJournal("Loading projects…")
    let sources=ProjectLibrary.Locations(legacy:root,workspace:locations)
    let snapshot=ProjectLibrary(sources,activity:activity)
    let restored=root.appendingPathComponent(hidden.id.uuidString)
    let roots=sources.packageFolders(opening:restored),owned=ProjectFolders.packages(in:restored)
    guard Array(roots.prefix(owned.count))==owned,
          Set(roots.map(\.path)).count==roots.count,
          !sources.packageFolders(opening:folder).contains(owned[0]),locations.hidden.contains(hidden.id.uuidString) else{
        throw WorkError("Open in Place omitted hidden local packages, repeated them or changed the library before opening.")
    }
    let ids=Set(snapshot.projects.map{$0.project.id})
    guard ids.contains(legacy.id),ids.contains(current.id),!ids.contains(hidden.id),
          snapshot.unavailable[foreign]?.path==wrong.path,snapshot.unavailable[gone] != nil,
          !snapshot.packageFolders.contains(where:{$0.path.hasPrefix(wrong.path+"/")}),
          snapshot.issues[foreign] != nil,snapshot.issues[gone]==nil,activity.view().active,activity.view().tail.contains("Reading project") else{
        throw WorkError("Startup omitted a project or loaded records from an unrelated folder.")
    }
    let broken=ProfileProject(id:UUID(),name:"Proof on matte",total:20,validation:18,repeats:2)
    let incomplete=ProfileProject(id:UUID(),name:"Blue paper")
    let damaged=root.appendingPathComponent("Proof"),old=root.appendingPathComponent(incomplete.id.uuidString)
    try put(broken,at:damaged)
    locations.remember(damaged,for:broken.id)
    defer{locations.forget(broken.id)}
    try put(incomplete,at:old)
    let file=old.appendingPathComponent("project.json")
    var json=try JSONSerialization.jsonObject(with:Data(contentsOf:file)) as! [String:Any]
    json["revisions"]=[["id":UUID().uuidString,"name":"Legacy profile"]]
    let bytes=try JSONSerialization.data(withJSONObject:json)
    try bytes.write(to:file)
    let check=TaskJournal("Loading projects…")
    let mixed=ProjectLibrary(.init(legacy:root,workspace:locations),activity:check)
    guard Set(mixed.projects.map{$0.project.id})==ids,mixed.unavailable[incomplete.id]?.path==old.path,
          mixed.issues[broken.id]?.title==broken.title,mixed.issues[broken.id]?.reason.contains("18")==true,
          mixed.issues[incomplete.id]?.title==incomplete.title,mixed.issues[incomplete.id]?.reason.contains("revisions[0].added")==true,
          check.view().tail.contains(file.path),check.view().tail.contains(broken.title),
          !locations.registered.contains(incomplete.id),try Data(contentsOf:file)==bytes else{
        throw WorkError("A failed project read lost its title, record path or field, or changed its original.")
    }
    try put(incomplete,at:old)
    let retry=ProjectLibrary(.init(legacy:root,workspace:locations))
    guard retry.issues[incomplete.id]==nil,retry.unavailable[incomplete.id]==nil,
          retry.projects.contains(where:{$0.project.id==incomplete.id}) else{throw WorkError("Retry kept a resolved record error.")}
    print("Verified distinct project errors, nested missing fields, preserved originals and retry.")
    let previous=appPreferences.string(forKey:"workspace.root"),chosen=root.appendingPathComponent("Chosen projects")
    defer {appPreferences.set(previous,forKey:"workspace.root")}
    try fm.createDirectory(at:chosen,withIntermediateDirectories:true)
    try locations.choose(root)
    guard locations.usesWorkingDirectory(legacy.id) else{throw WorkError("The original blank project was not reusable.")}
    try locations.choose(chosen)
    let copy=ProfileProject(id:UUID(),name:"Copy")
    try locations.prepare(copy)
    defer{locations.forget(copy.id)}
    guard !locations.usesWorkingDirectory(legacy.id),locations.usesWorkingDirectory(copy.id) else{
        throw WorkError("New Project reused an empty project outside the selected workspace.")
    }
    let source=locations.directory(legacy.id),copyFolder=locations.directory(copy.id)
    guard let stamp=LinkedAsset.Stamp(source.appendingPathComponent("project.json")) else{throw WorkError("No source project.")}
    let locate=try WorkspaceLocations.LocatedProject(legacy.id,title:legacy.title,from:source,to:source)
    try put(legacy,at:source)
    guard (try? locations.register(locate))==nil,
          (try? ProjectDuplicate.write(copy,original:legacy,source:source,folder:copyFolder,imports:[],sourceStamp:stamp,activity:activity))==nil,
          !fm.fileExists(atPath:copyFolder.path) else{throw WorkError("Locate or Duplicate accepted a replaced record.")}
    let fresh=LinkedAsset.Stamp(source.appendingPathComponent("project.json"))
    try ProjectDuplicate.write(copy,original:legacy,source:source,folder:copyFolder,imports:[],sourceStamp:fresh,activity:activity)
    guard try locations.workingProject(copy.id).id==copy.id,activity.view().tail.contains("Verifying the duplicate") else{
        throw WorkError("The duplicate did not verify under its new identity.")
    }
    let first=try ProjectOpening(current.id,in:folder,title:"Current Work",revisions:false,loadProof:true,activity:activity)
    try first.requireCurrent(at:folder)
    let scan=folder.appendingPathComponent("scan.json")
    try Data("bad".utf8).write(to:scan)
    let second=try ProjectOpening(current.id,in:folder,title:"Current Work",revisions:false,loadProof:true,activity:activity)
    guard (try? first.requireCurrent(at:folder))==nil,case .failure=second.scan else{
        throw WorkError("Opening an example scan missed a replacement or skipped the recovery prompt.")
    }
    try put(legacy,at:folder)
    guard (try? second.requireCurrent(at:folder))==nil,(try? second.requireCurrent(at:wrong))==nil else{
        throw WorkError("A stale opening result replaced the active project.")
    }
    print("Verified loading legacy and registered records, missing, hidden and reused paths, and stale scan and project reads.")
}

/// Save panels ask before replacing a file, so an approved export must replace it without risking the earlier one
private func verifyPackageReplacement(in root:URL)throws {
    let fm=FileManager.default,exports=root.appendingPathComponent("Exports"),locked=root.appendingPathComponent("Locked")
    for folder in [exports,locked] {try fm.createDirectory(at:folder,withIntermediateDirectories:true)}
    let source=root.appendingPathComponent("Notes.txt"),url=exports.appendingPathComponent("Drift comparison.lightpresswork")
    func work(_ text:String)throws->OpenWork {
        try Data(text.utf8).write(to:source)
        let file=WorkFile(id:UUID(),path:source.lastPathComponent,digest:try OpenWork.stream(source).digest)
        return OpenWork(record:WorkRecord(name:text,files:[file]),urls:[file.id:source])
    }
    func publish(_ text:String,from parent:URL,replacing:Bool)throws->PublishedCandidatePackage {
        let work=try work(text),stage=parent.appendingPathComponent(".copy-"+UUID().uuidString)
        let package=try PublishedCandidatePackage(staging:stage,destination:url,files:work.record.files)
        if parent==locked {try fm.setAttributes([.posixPermissions:0o500],ofItemAtPath:locked.path)}
        defer{try? fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:locked.path)}
        try work.keep(to:url,staging:stage,progress:Progress(),publishing:true,replacing:replacing)
        return package
    }
    _=try publish("First",from:exports,replacing:true)
    let first=try BundlePublication.manifest(url)
    func requireFirst(_ reason:String)throws {
        guard try BundlePublication.manifest(url)==first,
              try fm.contentsOfDirectory(atPath:exports.path).allSatisfy({!$0.hasPrefix(".replaced-")}) else{throw WorkError(reason)}
    }
    guard (try? publish("Refused",from:exports,replacing:false))==nil else{throw WorkError("Saving replaced a package without approval.")}
    try requireFirst("A refused save changed the existing package.")
    guard (try? publish("Interrupted",from:locked,replacing:true))==nil else{throw WorkError("The interrupted replacement fixture did not fail.")}
    try requireFirst("An interrupted replacement lost the earlier package.")
    let second=try publish("Second",from:exports,replacing:true)
    guard try second.withPublishedPackage({try OpenWork.package($0).record.name})=="Second",
          try fm.contentsOfDirectory(atPath:exports.path).allSatisfy({!$0.hasPrefix(".replaced-")}) else{
        throw WorkError("An approved export kept the earlier package.")
    }
    // 0.1 prereleases refuse a package without these two fields
    guard let fields=try JSONSerialization.jsonObject(with:Data(contentsOf:url.appendingPathComponent("work.json"))) as? [String:Any],
          fields["relationships"] is [String:String],fields["transform"] is String else{throw WorkError("Prereleases can’t open a package this build saves.")}
}

private func verifyFailedFirstSave(in root:URL)throws {
    let fm=FileManager.default,first=root.appendingPathComponent("First"),second=root.appendingPathComponent("Second")
    for folder in [first,second] {try fm.createDirectory(at:folder,withIntermediateDirectories:true)}
    let defaults=UserDefaults(suiteName:root.appendingPathComponent("Preferences").path)!
    let places=WorkspaceLocations(legacy:root.appendingPathComponent("Legacy"),defaults:defaults)
    let draft=ProfileProject(id:UUID(),name:"Draft"),importing=ProfileProject(id:UUID(),name:"Importing"),created=ProfileProject(id:UUID(),name:"Created")
    try places.choose(first)
    for project in [draft,importing,created] {try places.prepare(project)}
    let published=places.directory(importing.id),empty=places.directory(created.id)
    try fm.createDirectory(at:published.appendingPathComponent("Measurements"),withIntermediateDirectories:true)
    try fm.createDirectory(at:empty,withIntermediateDirectories:false)
    try places.prepare(draft)
    guard places.directory(draft.id).deletingLastPathComponent().path==first.path else{throw WorkError("Retry Save moved a project while its working directory was unchanged.")}
    try places.choose(second)
    for project in [draft,importing,created] {try places.prepare(project)}
    guard places.directory(draft.id).deletingLastPathComponent().path==second.path,
          places.directory(created.id).deletingLastPathComponent().path==second.path else{
        throw WorkError("Retry Save kept using the earlier working directory.")
    }
    guard places.directory(importing.id).path==published.path else{throw WorkError("A new working directory separated an import from its project record.")}
}

func verifyWorkspaceBoundaries(in root:URL)throws {
    let fm=FileManager.default,backup=root.appendingPathComponent("Backup"),child=backup.appendingPathComponent("Targets")
    let ordinary=root.appendingPathComponent("Ordinary"),record=backup.appendingPathComponent("project.json")
    for folder in [child,ordinary] {try fm.createDirectory(at:folder,withIntermediateDirectories:true)}
    let defaults=UserDefaults(suiteName:root.appendingPathComponent("Preferences").path)!
    let places=WorkspaceLocations(legacy:root,defaults:defaults)
    try Data(#"{"name":"Another editor"}"#.utf8).write(to:ordinary.appendingPathComponent("project.json"))
    try places.choose(ordinary)
    func refused()throws {
        for location in [backup,child] {
            guard (try? places.choose(location))==nil,
                  places.root.resolvingSymlinksInPath().path==ordinary.resolvingSymlinksInPath().path else{
                throw WorkError("A project or backup became the working directory. "+location.path)
            }
        }
    }
    let marker=backup.appendingPathComponent("Project files.json")
    try Data("{}".utf8).write(to:marker)
    try refused()
    try Data("{".utf8).write(to:record)
    try refused()
    let project=ProfileProject(id:UUID())
    try project.nativeRecord(in:backup).write(to:record)
    try refused()
    try fm.removeItem(at:marker)
    try Data(#"{"nativePaths":{"targets":["#.utf8).write(to:record)
    try refused()
    try fm.removeItem(at:record)
    let pending=ProfileProject(id:UUID())
    try places.choose(child);try places.prepare(pending)
    places.remember(backup,for:project.id)
    guard (try? places.prepare(pending))==nil,(try? places.prepare(ProfileProject(id:UUID())))==nil else{
        throw WorkError("A registered project accepted a nested project after its record disappeared.")
    }
    try places.choose(ordinary)
    try refused()
    places.forget(project.id)
    guard (try? places.choose(child,outside:backup))==nil else{throw WorkError("An incoming folder accepted a nested workspace.")}
    let east=ProfileProject(id:UUID(),name:"Baryta"),west=ProfileProject(id:UUID(),name:"Baryta"),untitled=UUID()
    for (name,missing) in [("West",west),("East",east)] {
        places.remember(root.appendingPathComponent(name+"/Prints"),for:missing.id)
        places.rememberTitle(missing)
    }
    places.remember(root.appendingPathComponent(untitled.uuidString),for:untitled)
    let missing=places.projectsToReconnect
    guard missing.map(\.id)==[east.id,west.id,untitled],missing.last?.name=="Unnamed project · "+untitled.uuidString.prefix(8) else{
        throw WorkError("Duplicate and untitled missing projects lost their recovery order or labels.")
    }
    let restored=root.appendingPathComponent("Recovered")
    try fm.createDirectory(at:restored,withIntermediateDirectories:true)
    try east.nativeRecord(in:restored).write(to:restored.appendingPathComponent("project.json"))
    guard (try? WorkspaceLocations.LocatedProject(west.id,title:west.title,from:places.directory(west.id),to:restored))==nil,
          places.projectsToReconnect.count==3 else{throw WorkError("A same-name project was accepted with the wrong identity.")}
    try places.register(.init(east.id,title:east.title,from:places.directory(east.id),to:restored))
    guard places.projectsToReconnect.map(\.id)==[west.id,untitled] else{throw WorkError("Reconnect removed the wrong entry.")}
}

func verifyStorageSafety(in root:URL)throws {
    try verifyWorkspaceBoundaries(in:root.appendingPathComponent("Workspace boundaries"))
    try verifyProjectLoading(in:root.appendingPathComponent("Startup"))
    try verifyPackageReplacement(in:root.appendingPathComponent("Replacement"))
    try verifyFailedFirstSave(in:root.appendingPathComponent("First save"))
    let fm=FileManager.default
    let sample=root.appendingPathComponent("Short table.ti3")
    let short="CTI3\nNUMBER_OF_SETS 19\nBEGIN_DATA_FORMAT\nSAMPLE_ID\nEND_DATA_FORMAT\nBEGIN_DATA\n1\nEND_DATA"
    try Data(short.utf8).write(to:sample)
    do{_=try WorkTable.read(sample);throw WorkError("An incomplete table was accepted.")}
    catch let problem as WorkError where [sample.path,"NUMBER_OF_SETS","19","line 8","1 row"].allSatisfy(problem.message.contains) {}
    print("Verified a malformed TI3 identifies the file, count field, expected and actual rows, and line.")
    let registered=root.appendingPathComponent("Registered"),moved=root.appendingPathComponent("Moved")
    try fm.createDirectory(at:registered,withIntermediateDirectories:true)
    let locations=WorkspaceLocations(legacy:root,defaults:appPreferences)
    let original=ProfileProject(id:UUID(),name:"Project A"),other=ProfileProject(id:UUID(),name:"Project B")
    let record=registered.appendingPathComponent("project.json")
    try JSONEncoder().encode(original).write(to:record)
    locations.remember(registered,for:original.id)
    defer {locations.forget(original.id)}
    try locations.prepare(original)
    try fm.moveItem(at:registered,to:moved)
    try fm.createDirectory(at:registered,withIntermediateDirectories:false)
    for data in [try JSONEncoder().encode(other),Data("invalid".utf8)] {
        try data.write(to:record)
        guard (try? locations.prepare(original))==nil,try Data(contentsOf:record)==data else{
            throw WorkError("Autosave accepted another project or a damaged record at the old location.")
        }
    }
    try locations.reconnect(original.id,to:moved)
    try locations.prepare(original)
    let transfer=root.appendingPathComponent("Transferred")
    let journal=TaskJournal("Transferring Project A")
    let updated=try WorkspaceLocations.copyForTransfer(original,from:moved,to:transfer,packages:[],journal:journal)
    guard journal.view().active,(try? locations.registerTransfer(updated,from:registered,to:transfer,journal:journal))==nil,
          locations.directory(original.id).path==moved.path,journal.view().state == .failed,journal.view().phase.contains(transfer.path),
          journal.view().tail.contains("Verifying"),journal.view().tail.contains("Registering") else{
        throw WorkError("The failed transfer registration changed the folder or lost the verified copy and failure in Task Log.")
    }
    let incoming=try ProjectImportPlan(moved)
    let oldRecord=moved.appendingPathComponent("project.json"),previous=try Data(contentsOf:oldRecord)
    var newer=original
    newer.total=3000
    try newer.nativeRecord(in:moved).write(to:oldRecord,options:.atomic)
    guard !incoming.canRegisterCopy(at:transfer,as:.registeredSource,in:locations),
          (try? locations.registerTransfer(updated,from:moved,to:transfer))==nil,locations.directory(original.id).path==moved.path,
          try locations.workingProject(original.id).total==3000 else{
        throw WorkError("A transfer or local import displaced a newer version of the same project.")
    }
    try previous.write(to:oldRecord,options:.atomic)
    guard incoming.canRegisterCopy(at:transfer,as:.registeredSource,in:locations) else{
        throw WorkError("An unchanged original blocked registration of a verified copy.")
    }
    let verified=transfer.appendingPathComponent("project.json"),bytes=try Data(contentsOf:verified)
    try other.nativeRecord(in:transfer).write(to:verified,options:.atomic)
    guard !incoming.canRegisterCopy(at:transfer,as:.registeredSource,in:locations),
          (try? locations.registerTransfer(updated,from:moved,to:transfer))==nil,
          locations.directory(original.id).path==moved.path else{
        throw WorkError("Registration accepted a different project at the verified destination.")
    }
    try bytes.write(to:verified,options:.atomic)
    let retry=TaskJournal("Registering verified copy")
    try locations.registerTransfer(updated,from:moved,to:transfer,journal:retry)
    guard retry.view().active,retry.view().phase.contains(original.title) else{
        throw WorkError("Registration reported success before refreshing the transferred project.")
    }
    guard locations.directory(original.id).path==transfer.path,locations.registered.filter({$0==original.id}).count==1,
          (try? locations.registerTransfer(updated,from:moved,to:transfer))==nil else{
        throw WorkError("Transfer registered the same working copy twice.")
    }
    var selected=original
    selected.targets=["First","Second","Third"].map{root.appendingPathComponent($0)}
    selected.activeTarget="same"
    selected.activeGeneratedReference = .init(folderIndex:1,filename:"Study.ti2")
    let stale=GeneratedTargetSelection(folder:selected.targets[0],reference:"Study.ti2",page:"Study_02.tif")
    let current=GeneratedTargetSelection(folder:selected.targets[1],reference:"Study.ti2",page:"Study_01.tif")
    let otherCut=GeneratedTargetSelection(folder:selected.targets[1],reference:"Trial.ti2",page:"Trial.tif")
    let shifted=GeneratedTargetSelection.opening(selected,previous:stale)
    guard shifted?.folder==selected.targets[1],shifted?.reference=="Study.ti2",shifted?.page==nil,
          GeneratedTargetSelection.opening(selected,previous:current)==current,
          GeneratedTargetSelection.opening(selected,previous:otherCut)==shifted else{
        throw WorkError("Saved Targets restored the cached print page of a different folder or cut.")
    }
    let choices=selected.targets.enumerated().map{index,folder in
        ImportedTargetDesign(file:WorkFile(id:UUID(),path:"Study.ti2",digest:"same"),
                             url:folder.appendingPathComponent("Study.ti2"),pages:[],generatedIndex:index==0 ? nil:index)
    }
    guard selected.selectedDesignIndex(in:choices)==1,selected.selectedDesignIndex(in:[choices[2],choices[0]])==nil else{
        throw WorkError("The saved-patch picker substituted a different target with the same TI2.")
    }
    var imported=selected
    imported.activeGeneratedReference=nil;imported.activeChartID=choices[0].file.id
    guard imported.selectedDesignIndex(in:choices)==0,imported.selectedDesignIndex(in:Array(choices.reversed()))==2 else{
        throw WorkError("The saved-patch picker lost a packaged TI2 occurrence.")
    }
    selected.useInputs(chart:"same",readings:"A",for:4)
    selected.useInputs(chart:"different",readings:"C",for:5)
    selected=try JSONDecoder().decode(ProfileProject.self,from:JSONEncoder().encode(selected))
    selected.restoreInputs(for:4)
    guard selected.activeGeneratedReference == .init(folderIndex:1,filename:"Study.ti2") else{
        throw WorkError("Switching tools lost the selected revision of an identical layout.")
    }
    selected.removeTargetFolders([selected.targets[0].standardizedFileURL])
    selected.restoreInputs(for:5)
    selected.restoreInputs(for:4)
    guard selected.activeGeneratedReference == .init(folderIndex:0,filename:"Study.ti2") else{
        throw WorkError("The saved tool choice switched revisions after removing an earlier target.")
    }
    let scan=WorkFile(id:UUID(),path:"Scan.ti3")
    let job=PrintJobSnapshot(id:UUID(),printed:Date(),targetSHA256:"same",name:"Print",condition:["paperName":"Cotton"],pages:[],inspection:"")
    selected.printJobs=[job];selected.confirmedPrints=[scan.id.uuidString:job.id];selected.condition=["paperName":"Gloss"]
    var measurements=ProjectMeasurements(target:nil)
    measurements.bindSources(in:selected,records:[])
    guard measurements.sources[scan.id.uuidString]?.comparisonOnly==true else{
        throw WorkError("A confirmed measurement from another paper was offered for fitting.")
    }
    selected.confirmedPrints=nil
    measurements.bindSources(in:selected,records:[])
    guard measurements.sources[scan.id.uuidString]?.comparisonOnly != true else{
        throw WorkError("Clearing an incorrect print assignment kept the conflict.")
    }
    guard !PrintJobSnapshot.conflict(["printerCalibration":"Checked Dec 1"],["printerCalibration":"Checked Dec 20"]),
          PrintJobSnapshot.conflict(["printerCalibration":"1","inkSet":"A"],["printerCalibration":"1","inkSet":"B"]) else{
        throw WorkError("A new calibration date made a print incomparable, or a different ink set did not.")
    }
    selected.printJobs?[0].condition=["paperName":"Cotton","printerCalibration":"Checked Dec 1"]
    selected.confirmedPrints=[scan.id.uuidString:job.id];selected.condition=["paperName":"Cotton","printerCalibration":"Checked Dec 20"]
    measurements.bindSources(in:selected,records:[])
    guard measurements.sources[scan.id.uuidString]?.comparisonOnly != true else{
        throw WorkError("A new calibration date withdrew the project’s own readings from fitting.")
    }
    print("Verified save identity, tool revision retention and direct print conflicts.")
    try verifyWorkspaceImport(in:root.appendingPathComponent("Incoming projects"))
    try verifyImportedReadingChoice(in:root.appendingPathComponent("Imported readings"))
    try verifyPageAttachments(in:root.appendingPathComponent("Chart pages"))
    try verifyTargetRemoval(in:root.appendingPathComponent("Removal"))
    try verifyRemovalAcrossFolders(in:root.appendingPathComponent("Removal across folders"))
    try verifySymlinkedFolders(in:root.appendingPathComponent("Symlinks"))
    try verifyPublication(in:root.appendingPathComponent("Publication"))
    let sheets=["printtarg","Printer study"],full=["bin/printtarg","Printer study-full"],last=["printtarg","Printer study-final"]
    try verifyPrinttargReceipt([sheets],roll:false)
    try verifyPrinttargReceipt([["targen","Printer study"],full,last],roll:true)
    for history in [[],[full],[full,full],[last,full],[sheets]] {
        guard (try? verifyPrinttargReceipt(history,roll:true))==nil else{throw WorkError("An incomplete or repeated roll cut passed the printtarg check.")}
    }
}

private func verifyImportedReadingChoice(in root:URL)throws {
    let fm=FileManager.default,scan=root.appendingPathComponent("Trial.ti3")
    let ti2="CTI2\nNUMBER_OF_FIELDS 5\nBEGIN_DATA_FORMAT\nSAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 2\nBEGIN_DATA\n1 A1 0 0 0\n2 A2 100 100 100\nEND_DATA\n"
    let ti3="CTI3\nDEVICE_CLASS OUTPUT\nCOLOR_REP RGB_LAB\nNUMBER_OF_FIELDS 8\nBEGIN_DATA_FORMAT\nSAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 2\nBEGIN_DATA\n1 A1 0 0 0 10 0 0\n2 A2 100 100 100 99 0 0\nEND_DATA\n"
    var prior=ProfileProject(id:UUID())
    prior.targets=["First","Second"].map{root.appendingPathComponent("Targets/"+$0)}
    for (index,folder) in prior.targets.enumerated() {
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        try Data(ti2.utf8).write(to:folder.appendingPathComponent("Trial.ti2"))
        try Data("Print \(index)".utf8).write(to:folder.appendingPathComponent("Trial.tif"))
        let role=index==0 ? "fit":"validation"
        try Data("sample_id,role,chart\n1,fit,Trial\n2,\(role),Trial\n".utf8).write(to:folder.appendingPathComponent("patch-roles.csv"))
        let hashes=try BundlePublication.manifest(folder).map{$0.value+"  "+$0.key}.joined(separator:"\n")
        try Data(hashes.utf8).write(to:folder.appendingPathComponent("SHA256SUMS"))
    }
    try Data(ti3.utf8).write(to:scan)
    let left=try ChartAssets.designs(in:prior.targets[0],project:prior.id,index:0)[0]
    let right=try ChartAssets.designs(in:prior.targets[1],project:prior.id,index:1)[0]
    try verifyGeneratedIdentity(prior,left,right,in:root)
    try verifySecondDirectChart(left,reading:scan,in:root)
    try verifyEqualChartInventory(prior,left,right,in:root)
    try prior.chooseDesign(left)
    prior.useInputs(chart:prior.activeTarget,readings:"",for:5)
    for (paired,ownership) in [(false,ImportOwnership.copy),(true,.copy),(true,.link)] {
        let files=ProjectInputFiles(paired ? [right.url,scan]:[scan])!
        let added=try files.publish(to:prior,folder:root,matching:paired ? nil:right,ownership:ownership,progress:Progress())
        let record=try OpenWork.package(added.package).record
        let choice=added.project.currentInputs
        guard let file=record.files.first(where:{$0.ext=="ti3"}),choice.selectedReading==file.id.uuidString,
              paired ? choice.chartID != nil:choice.generatedReference?.folderIndex==1 else{
            throw WorkError("An import lost the selected TI2 occurrence before the readings were offered.")
        }
        var accepted=prior
        accepted.readingTargets=added.project.readingTargets
        accepted.useInputs(choice,for:4)
        accepted.restoreInputs(for:5)
        guard accepted.activeGeneratedReference?.folderIndex==0,accepted.currentInputs.selectedReading=="" else{
            throw WorkError("Using imported readings replaced another tool’s selection.")
        }
        var reopened=try JSONDecoder().decode(ProfileProject.self,from:accepted.nativeRecord(in:root))
        reopened.restoreInputs(for:4)
        let packages=[(added.package,record)]
        let designs=Explorer.loadDesigns(for:reopened,folder:root,packages:packages)
        guard let active=reopened.selectedDesign(in:designs),active.file.id==(paired ? choice.chartID:right.file.id),
              let data=try Explorer.loadMeasurements(reopened,folder:root,designs:designs,packages:packages),
              data.selection?.file.id==file.id,data.target?.file.id==active.file.id else{
            throw WorkError("The imported reading reopened with a different chart occurrence.")
        }
        if !paired {
            let manifest=root.appendingPathComponent("project.json")
            try reopened.nativeRecord(in:root).write(to:manifest,options:.atomic)
            let journal=TaskJournal("Opening a measured chart")
            let names=Array(repeating:("Stage",""),count:11)
            var opening=try ProjectOpening(reopened.id,in:root,title:reopened.title,revisions:false,loadProof:false,activity:journal)
            var overview=opening
            try opening.prepare(at:4,overview:9,stages:names,projects:[reopened],activity:journal){packages}
            try overview.prepare(at:9,overview:9,stages:names,projects:[reopened],activity:journal){packages}
            guard opening.readingPage?.readings?.selection?.file.id==file.id,
                  opening.readingPage?.readings?.target?.file.id==active.file.id,
                  overview.facts?.title==reopened.title,
                  overview.inventory?.item(ProjectRelationships.readingID(file.id)) != nil else{
                throw WorkError("The opening worker lost the selected reading, chart or overview.")
            }
            try opening.requireCurrent(at:root)
            try overview.requireCurrent(at:root)
            let original=try Data(contentsOf:active.url)
            try original.write(to:active.url,options:.atomic)
            guard (try? opening.requireCurrent(at:root))==nil,(try? overview.requireCurrent(at:root))==nil else{
                throw WorkError("The selected TI2 was replaced between loading and opening the chart.")
            }
            print("Verified background measurement selection, overview and stale TI2 rejection.")
        }
        let graph=ProjectRelationships(reopened,folder:root,designs:designs,packages:packages,projects:[reopened])
        let row=ProjectRelationships.readingID(file.id)
        guard case .reading(let set)=graph.destinations[row],
              graph.designs(for:set).map({$0.file.id})==[active.file.id],
              graph.item(row)?.links.contains(where:{$0.1==ProjectRelationships.chartID(active.file)})==true else{
            throw WorkError("Inventory linked a reading to a different target with the same layout.")
        }
        // Without a chosen reading, nothing identifies which of the two charts it belongs to
        var unchosen=reopened
        unchosen.activeTarget=nil;unchosen.measurementSelection=nil;unchosen.toolInputs=nil
        for project in [reopened,unchosen] {
            let listing=Explorer.chartComparisonSources([(project,root)],roots:[added.package.deletingLastPathComponent()])
            guard listing.issues.isEmpty,listing.sources.filter({$0.id==file.id}).count==1 else{
                throw WorkError("Two charts with the same layout hid their readings from Compare · "+listing.issues.joined(separator:" · "))
            }
        }
        if ownership == .copy {
            let damaged=root.appendingPathComponent("Damaged \(paired)"),copy=damaged.appendingPathComponent(added.package.lastPathComponent)
            try fm.createDirectory(at:damaged,withIntermediateDirectories:true)
            try fm.copyItem(at:added.package,to:copy)
            try Data("CTI3\nBEGIN_DATA\n1\n".utf8).write(to:OpenWork.package(copy).url(file),options:.atomic)
            let listing=Explorer.chartComparisonSources([(unchosen,root)],roots:[damaged])
            guard listing.sources.isEmpty,listing.issues.count==1,listing.issues[0].contains(file.name) else{
                throw WorkError("An unreadable measurement was not reported exactly once · "+listing.issues.joined(separator:" · "))
            }
        }
        var printing=reopened
        try printing.continueToMeasure(from:active)
        guard printing.currentInputs.selectedReading==file.id.uuidString else{
            throw WorkError("Returning to Measure lost the selected reading of the same target.")
        }
        try printing.chooseDesign(left)
        guard var data=try Explorer.loadMeasurements(printing,folder:root,designs:designs,packages:packages),
              data.selection?.file.id==file.id,data.target?.file.id==active.file.id else{
            throw WorkError("The selected TI3 lost its bound reference.")
        }
        for stage in 4...7 {
            var mismatched=data
            mismatched.restrictToActiveChart(among:designs)
            mismatched.selectForTool(stage,in:printing)
            guard mismatched.sets.isEmpty,mismatched.selection==nil,mismatched.target?.file.id==left.file.id,
                  var matching=try Explorer.loadMeasurements(reopened,folder:root,designs:designs,packages:packages) else{
                throw WorkError("Switching to tool \(stage) retained a reading from the other same-TI2 layout.")
            }
            matching.restrictToActiveChart(among:designs)
            guard matching.sets.map({$0.file.id})==[file.id],matching.target?.file.id==active.file.id else{
                throw WorkError("The matching target lost its own readings in tool \(stage).")
            }
        }
        data.selectForTool(3,in:printing)
        try printing.continueToMeasure(from:left)
        guard data.target?.file.id==left.file.id,data.selection==nil,
              data.selectedDesign?.roleIdentity==left.roleIdentity,printing.currentInputs.selectedReading=="",
              printing.activeGeneratedReference?.folderIndex==0 else{
            throw WorkError("Record Print used the last measurement's page or continued with the wrong TI3.")
        }
        if ownership == .link {
            let samePath=[active,right]
            try reopened.chooseDesign(active)
            guard active.url.standardizedFileURL==right.url.standardizedFileURL,
                  reopened.activeChartID==active.file.id,reopened.activeGeneratedReference==nil,
                  reopened.selectedDesign(in:samePath)?.file.id==active.file.id else{
                throw WorkError("A linked TI2 was treated as the generated chart at its original path.")
            }
            try reopened.chooseDesign(right)
            guard reopened.activeGeneratedReference?.folderIndex==1,
                  reopened.selectedDesign(in:samePath)?.file.id==right.file.id,
                  reopened.selectedDesign(in:[active])==nil else{
                throw WorkError("A linked file replaced the generated occurrence at the same path.")
            }
        }
    }
    print("Verified offered TI3 selections with equal generated and packaged references across tool switches and reopening.")
}

private func verifySecondDirectChart(_ twin:ImportedTargetDesign,reading:URL,in root:URL)throws {
    let fm=FileManager.default,source=root.appendingPathComponent("Legacy"),stage=root.appendingPathComponent("Merged")
    func file(_ url:URL)throws->WorkFile {
        let file=WorkFile(id:UUID(),path:url.lastPathComponent,digest:try OpenWork.stream(url).digest)
        let to=OpenWork.ownedMember(file,source)
        try fm.createDirectory(at:to.deletingLastPathComponent(),withIntermediateDirectories:true)
        try fm.copyItem(at:url,to:to)
        return file
    }
    let target=try file(twin.url),page=try file(twin.pages[0]),scan=try file(reading)
    var chart=try ProjectChart(file:target,chart:WorkTable.read(twin.url)[0])
    try chart.importReadings(scan,table:WorkTable.read(reading)[0],folder:source)
    var p=ProfileProject(id:UUID())
    p.activeTarget=target.digest;p.activeChartID=target.id
    p.measurementSelection=[target.digest!:scan.id.uuidString]
    let manifest=try file(twin.url.deletingLastPathComponent().appendingPathComponent("SHA256SUMS"))
    do {
        _=try ProjectMergeFiles.stageChart(chart,companions:[page,manifest],from:source,in:stage,for:p)
        throw WorkError("Merging a second TI2 discarded its declared patch roles.")
    }catch let error as WorkError where error.message.contains("patch-roles.csv") {}
    var incomplete=target
    incomplete.dependencies=[page.id,manifest.id]
    let missing=try ProjectChart(file:incomplete,chart:WorkTable.read(twin.url)[0])
    do {
        _=try ProjectMergeFiles.stageChart(missing,companions:[page],from:source,in:stage,for:p)
        throw WorkError("Merging a second TI2 dropped a recorded dependency.")
    }catch let error as WorkError where error.message.contains("missing attachments") {}
    let unit=try ProjectMergeFiles.stageChart(chart,companions:[page],from:source,in:stage,for:p)
    try fm.moveItem(at:source,to:root.appendingPathComponent("Disconnected"))
    let package=stage.appendingPathComponent(unit),saved=try OpenWork.package(package)
    let packages=[(package,saved.record)]
    let all=Explorer.loadDesigns(for:p,folder:stage,packages:packages)+[twin]
    guard let active=p.selectedDesign(in:all),active.file.id==target.id,!active.requiresRoles,
          active.companions.map({$0.0.id})==[page.id],saved.record.project==p.id,
          saved.record.files.first(where:{$0.id==scan.id})?.readingInfo?.count==chart.sessions[0].count,
          saved.record.targets[scan.id.uuidString]==target.id.uuidString,
          var data=try Explorer.loadMeasurements(p,folder:stage,designs:all,packages:packages) else{
        throw WorkError("A second imported chart lost its original pages, identity or sessions when merged.")
    }
    data.restrictToActiveChart(among:all)
    guard data.selection?.file.id==scan.id,data.target?.file.id==target.id,data.ready else{
        throw WorkError("The merged scan no longer builds with its unmarked original chart.")
    }
    print("Verified an additional legacy chart with its own pages and session assignments after disconnecting the original.")
}

private func verifyGeneratedIdentity(_ original:ProfileProject,_ left:ImportedTargetDesign,_ right:ImportedTargetDesign,in root:URL)throws {
    func reopen(_ p:ProfileProject)throws->ProfileProject {
        var result=try JSONDecoder().decode(ProfileProject.self,from:p.nativeRecord(in:root))
        try result.validatePlannerState()
        return result
    }
    func sources(_ p:ProfileProject)->[ImportedTargetDesign] {Explorer.loadDesigns(for:p,folder:root,packages:[])}
    var p=original
    try p.chooseDesign(right)
    p.useInputs(chart:right.file.digest,readings:"",for:5)
    p.removeTargetFolders([original.targets[0].standardizedFileURL])
    p=try reopen(p)
    p.restoreInputs(for:5)
    guard p.activeGeneratedReference?.folderIndex==0,let kept=p.selectedDesign(in:sources(p)),
          kept.file.id==right.file.id,Set(kept.companions.map{$0.0.id})==Set(right.companions.map{$0.0.id}) else{
        throw WorkError("Removing the first folder changed the surviving TI2, role or page identities.")
    }
    p.targets.append(original.targets[0])
    p=try reopen(p)
    guard let later=sources(p).first(where:{$0.generatedIndex==1}),later.file.id != left.file.id,later.file.id != right.file.id else{
        throw WorkError("A newly registered folder reused an old TI2 occurrence.")
    }
    var combined=ProfileProject(id:UUID())
    combined.targets=[original.targets[0]]
    let first=sources(combined).first?.file.id
    combined.targets+=p.targets
    combined.carryTargetGroups(from:p,offset:1)
    combined=try reopen(combined)
    let merged=sources(combined)
    guard merged.count==3,merged.first(where:{$0.generatedIndex==0})?.file.id==first,
          merged.first(where:{$0.generatedIndex==1})?.file.id==right.file.id,
          merged.first(where:{$0.generatedIndex==2})?.file.id==later.file.id else{
        throw WorkError("A merge reassigned the incoming or existing target’s file identities.")
    }
    for source in merged where source.generatedIndex != 1 {
        try combined.chooseDesign(source)
        let selection=GeneratedTargetSelection.opening(combined,previous:nil)
        guard selection?.index(in:combined)==source.generatedIndex else{
            throw WorkError("Saved Targets reopened another revision of the same linked folder.")
        }
    }
    p.removeTargetFolders([p.targets[0].standardizedFileURL])
    p=try reopen(p)
    p.restoreInputs(for:5)
    guard p.activeChartID==right.file.id,p.selectedDesign(in:sources(p))==nil else{
        throw WorkError("Removing the selected target silently switched the tool to a different print.")
    }
    p.generatedSlots=GeneratedSlots([GeneratedSlot(project:p.id,index:-1)])
    guard (try? reopen(p))==nil else{throw WorkError("A malformed original target position was accepted.")}
    print("Verified stable target, role and page IDs through removal, append, merge and reopen.")
}

private func verifyEqualChartInventory(_ project:ProfileProject,_ left:ImportedTargetDesign,_ right:ImportedTargetDesign,in root:URL)throws {
    var p=project
    guard let page=right.printFiles.expected.values.first,let hash=right.file.digest else{throw WorkError("Missing printed-page fixture.")}
    let recorded=PrintJobSnapshot(id:UUID(),printed:Date(),targetSHA256:hash,name:"Right",condition:[:],pages:[page],inspection:"")
    let unknown=PrintJobSnapshot(id:UUID(),printed:Date(),targetSHA256:hash,name:"Other",condition:[:],pages:[],inspection:"")
    p.printJobs=[recorded,unknown]
    let a=ProjectRelationships.chartID(left.file),b=ProjectRelationships.chartID(right.file)
    let choice=right.refinementKey(among:[left,right])
    p.refinementCharts=[p.id.uuidString:choice]
    let reopened=try JSONDecoder().decode(ProfileProject.self,from:JSONEncoder().encode(p))
    guard right.refinementKey(among:[right])==hash,choice==b,
          ImportedTargetDesign.refinementChoice(reopened.refinementCharts?[p.id.uuidString],among:[right,left])?.file.id==right.file.id,
          ImportedTargetDesign.refinementChoice(choice,among:[left])==nil,
          ImportedTargetDesign.refinementChoice(hash,among:[left,right])==nil,
          ImportedTargetDesign.refinementChoice(hash,among:[left])?.file.id==left.file.id else{
        throw WorkError("Refine lost its selected reference or assigned an ambiguous legacy chart.")
    }
    let single=ProjectRelationships(p,folder:root,designs:[left],packages:[],projects:[p])
    let graph=ProjectRelationships(p,folder:root,designs:[right,left],packages:[],projects:[p])
    guard single.item("chart/"+hash)?.id==a,graph.item("chart/"+hash)==nil,
          graph.item(a)?.title != graph.item(b)?.title,
          graph.designs(for:recorded).map({$0.file.id})==[right.file.id],
          graph.item(ProjectRelationships.printID(recorded.id))?.links.map({$0.1})==[b],
          graph.designs(for:unknown).count==2,
          graph.item(ProjectRelationships.printID(unknown.id))?.links.isEmpty==true else{
        throw WorkError("An equal-TI2 target was collapsed or assigned to a print without proof.")
    }
    let destination=ProfileProject(id:UUID())
    let plan=try graph.reuse([b,a],in:destination)
    let package=try plan.publish(in:root.appendingPathComponent("Reuse"),ownership:.copy).url
    let record=try OpenWork.package(package).record
    let designs=Explorer.loadDesigns(for:destination,folder:root,packages:[(package,record)])
    let saved=ProjectRelationships(destination,folder:root,designs:designs,packages:[(package,record)],projects:[p,destination])
    guard designs.count==2,Set(designs.map(\.roleIdentity))==Set([left.roleIdentity,right.roleIdentity]),
          case .target(let copy)=saved.destinations[plan.selection],copy.roleIdentity==right.roleIdentity,
          saved.existingUse(of:b,from:graph)==plan.selection,saved.existingUse(of:a,from:graph) != plan.selection else{
        throw WorkError("Adding two revisions merged their file identities, print roles or source links.")
    }
    print("Verified equal TI2 inventory, recorded and ambiguous print pages, legacy links and two-revision reuse.")
}

private func verifyTargetRemoval(in root:URL)throws {
    let fm=FileManager.default,folder=root.appendingPathComponent("Targets/Study")
    let target=folder.appendingPathComponent("Study.ti2"),other=folder.appendingPathComponent("Scans/Other.ti3")
    let record=root.appendingPathComponent("project.json"),replacement=Data("removed".utf8)
    try fm.createDirectory(at:other.deletingLastPathComponent(),withIntermediateDirectories:true)
    let original=Data("project".utf8)
    try original.write(to:record)
    try Data("reference".utf8).write(to:target)
    try Data((OpenWork.stream(target).digest+"  Study.ti2\n").utf8).write(to:folder.appendingPathComponent("SHA256SUMS"))
    let previous=try ImportRemoval.TargetContents(folder)
    try Data("unlisted scan".utf8).write(to:other)
    var calls=0
    let activity=TaskJournal("Removing from Study")
    func commit(_ reviewed:ImportRemoval.TargetContents)throws {
        try ImportRemoval.commit(files:[folder],records:[(record,replacement)],root:root,targets:[folder:reviewed],expected:[original],journal:activity){stage in
            calls+=1
            guard try ImportRemoval.TargetContents(stage.appendingPathComponent("Targets/Study"))==reviewed else{
                throw WorkError("The removal changed the reviewed folder.")
            }
            try fm.moveItem(at:stage,to:root.appendingPathComponent("Test trash"))
        }
    }
    guard (try? commit(previous))==nil,calls==0,try Data(contentsOf:record)==original,activity.view().tail.contains("Restoring files"),
          fm.fileExists(atPath:other.path) else{throw WorkError("A late scan entered the Trash without review.")}
    let reviewed=try ImportRemoval.TargetContents(folder)
    guard reviewed.extra==["Scans/Other.ti3"] else{throw WorkError("Target review omitted an unlisted scan.")}
    let newer=Data("later label".utf8)
    try newer.write(to:record)
    guard (try? commit(reviewed))==nil,calls==0,try Data(contentsOf:record)==newer,
          fm.fileExists(atPath:other.path) else{throw WorkError("A queued removal replaced a newer project record.")}
    try original.write(to:record)
    enum Failure:Error {case rejected}
    do {
        try ImportRemoval.commit(files:[folder],records:[(record,replacement)],root:root,targets:[folder:reviewed],expected:[original],journal:activity){_ in
            guard try Data(contentsOf:record)==replacement else{throw WorkError("The project still pointed to a staged removal.")}
            throw Failure.rejected
        }
        throw WorkError("The rejected move was reported as a successful removal.")
    }catch Failure.rejected{}
    guard try Data(contentsOf:record)==original,try ImportRemoval.TargetContents(folder)==reviewed,
          activity.view().phase.contains("Restoring files") else{throw WorkError("A rejected move did not restore the project and its entire target folder.")}
    try commit(reviewed)
    guard calls==1,!fm.fileExists(atPath:folder.path),try Data(contentsOf:record)==replacement,
          activity.view().tail.contains("Checking the staged folder"),activity.view().tail.contains("Moving the selected files to the Trash"),
          try Data(contentsOf:root.appendingPathComponent("Test trash/Targets/Study/Scans/Other.ti3"))==Data("unlisted scan".utf8) else{
        throw WorkError("The substitute Trash did not receive exactly the reviewed folder.")
    }
    print("Verified whole-folder Trash review, an extra nested scan, revalidation after confirmation and rollback without touching the system Trash.")
}

private func verifyRemovalAcrossFolders(in root:URL)throws {
    let fm=FileManager.default,library=root.appendingPathComponent("Library"),project=root.appendingPathComponent("Project")
    func check(_ result:Bool,_ reason:String)throws {if !result{throw WorkError("Removal across folders · "+reason)}}
    let files=[library,project].map{$0.appendingPathComponent("Imports/Scan.ti3")},records=[library,project].map{$0.appendingPathComponent("project.json")}
    let before=["library record","project record"].map{Data($0.utf8)},after=["library updated","project updated"].map{Data($0.utf8)}
    for (index,file) in files.enumerated() {
        try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data("scan \(index)".utf8).write(to:file);try before[index].write(to:records[index])
    }
    var staged=[String]()
    func commit()throws {
        try ImportRemoval.commit(files:files,records:Array(zip(records,after)),root:library,additionalRoots:[project],expected:before){stage in
            staged=try BundlePublication.manifest(stage).filter{$0.value != "/"}.map(\.key).sorted()
            try fm.moveItem(at:stage,to:root.appendingPathComponent("Test trash"))
        }
    }
    func unchanged()throws->Bool {
        try records.map{try Data(contentsOf:$0)}==before && files.enumerated().allSatisfy{try Data(contentsOf:$1)==Data("scan \($0)".utf8)} &&
            fm.contentsOfDirectory(atPath:library.path).sorted()==["Imports","project.json"]
    }
    try check((try? ImportRemoval.commit(files:files,records:[],root:library){_ in staged=["moved"]})==nil && staged.isEmpty && unchanged(),
              "a file outside every approved folder was removed")
    // The second record can’t be replaced, so the first is already written when the removal fails
    try fm.setAttributes([.posixPermissions:0o500],ofItemAtPath:project.path)
    defer{try? fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:project.path)}
    try check((try? commit())==nil && staged.isEmpty && unchanged(),"a failure at the second record left files or records changed")
    try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:project.path)
    try commit()
    try check(staged==["Imports/Scan.ti3","Other library/1/Scan.ti3"],"the Trash received different files")
    try check(try records.map{try Data(contentsOf:$0)}==after && files.allSatisfy{!fm.fileExists(atPath:$0.path)},"the removal did not finish")
    print("Verified removal from a library and a project together, with rollback after the first record was saved.")
}

/// Folder listings follow symlinks, so reach the same folder through a shorter and a longer name
private func verifySymlinkedFolders(in root:URL)throws {
    let fm=FileManager.default,real=root.appendingPathComponent("Actual folder")
    func check(_ result:Bool,_ reason:String)throws {if !result{throw WorkError("Symlinked folder · "+reason)}}
    try fm.createDirectory(at:real,withIntermediateDirectories:true)
    for (index,name) in ["S","A much longer name for the folder that holds every project"].enumerated() {
        let link=root.appendingPathComponent(name)
        try fm.createSymbolicLink(at:link,withDestinationURL:real)
        let library=link.appendingPathComponent("Library \(index)"),target=library.appendingPathComponent("Targets/Study")
        try fm.createDirectory(at:target.appendingPathComponent("Scans"),withIntermediateDirectories:true)
        for (file,text) in ["Study.ti2":"chart","Study.tif":"page","Scans/Other.ti3":"scan"] {try Data(text.utf8).write(to:target.appendingPathComponent(file))}
        try Data((OpenWork.stream(target.appendingPathComponent("Study.ti2")).digest+"  Study.ti2\n"+OpenWork.stream(target.appendingPathComponent("Study.tif")).digest+"  Study.tif\n").utf8)
            .write(to:target.appendingPathComponent("SHA256SUMS"))

        let chart=target.appendingPathComponent("Study.ti2")
        try check(try ChartAssets.companions(for:chart).map(\.lastPathComponent)==["SHA256SUMS","Study.tif"],"a chart was refused with its page beside it")
        try check(try ChartAssets.designs(in:target,project:UUID(),index:0).map{$0.pages.map(\.lastPathComponent)}==[["Study.tif"]] &&
                  ChartAssets.generatedPrintFiles(in:target).map(\.lastPathComponent)==["Study.tif"],"a target folder lost its page")
        let listed=try fm.contentsOfDirectory(at:library,includingPropertiesForKeys:nil)
        try check(listed.map{$0.relativePath(in:library)}==["Targets"] && listed[0].path != library.appendingPathComponent("Targets").path,"a listed item lost its place in the folder")
        try check(library.relativePath(in:library)==nil && library.appendingPathExtension("copy").relativePath(in:library)==nil,"a neighboring folder counted as a member")
        let absent=library.appendingPathComponent("New/File")
        try check(absent.relativePath(in:library)=="New/File" && absent.resolvedPath==real.resolvedPath+"/Library \(index)/New/File","a new file had no place in the folder")
        let destination=root.appendingPathComponent("Recovered \(index)")
        let relocate=WorkspaceLocations.matchingRelocation(from:real.appendingPathComponent("Library \(index)"),to:destination)
        try check(relocate(absent)?.path==destination.appendingPathComponent("New/File").path && relocate(library.appendingPathExtension("copy"))==nil,
                  "Locate Later kept the staging path or included a neighboring folder")
        let page=try fm.contentsOfDirectory(at:target,includingPropertiesForKeys:nil).filter{$0.pathExtension=="tif"}
        try check(page.count==1 && ProjectFolderExport.regularMember(page[0],in:target),"a listed page was refused")
        let outside=root.appendingPathComponent("Outside.tif"),alias=target.appendingPathComponent("Alias.tif")
        try Data("other".utf8).write(to:outside)
        try fm.createSymbolicLink(at:alias,withDestinationURL:outside)
        try check(alias.relativePath(in:target)=="Alias.tif" && !ProjectFolderExport.regularMember(alias,in:target) &&
                  !ProjectFolderExport.regularMember(target.appendingPathComponent("../../../../Outside.tif"),in:target),"a redirected file counted as a member")
        try fm.removeItem(at:alias)

        try check(try ImportRemoval.TargetContents(target).extra==["Scans/Other.ti3"],"the folder review misnamed its files")
        try check(try OpenWork.open([target]).record.files.map(\.path).sorted()==["SHA256SUMS","Scans/Other.ti3","Study.ti2","Study.tif"],"opened files lost their names")

        let model=library.appendingPathComponent("Referenced files/Kept/Paper.mpp")
        try fm.createDirectory(at:model.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data("model".utf8).write(to:model)
        var recipe=PatchRecipes(values:["c":"/Sender/Paper.mpp"])
        recipe.fileIdentities=["c":try ExternalInputIdentity.capture(model)]
        let preset=TargetPreset(fields:[:],menus:[:],rulerSpan:0,manualSpan:0,calibration:nil,plannerTotal:48,validation:0,repeats:0,boundary:0,recipes:recipe)
        let generated=library.appendingPathComponent("Targets/Generated")
        try fm.createDirectory(at:generated,withIntermediateDirectories:true)
        try JSONEncoder().encode(preset).write(to:generated.appendingPathComponent("preset.json"))
        try check(try TargetPreset.missingGeneratorInputs(for:[generated],in:library).isEmpty &&
                  TargetPreset.generatorFiles(for:generated,in:library).map(\.0)==[model],"a retained generator profile was reported missing")

        // Projects saved before nativePaths can hold an identical copy of a target that still exists
        let incoming=link.appendingPathComponent("Incoming \(index)")
        try fm.removeItem(at:target.appendingPathComponent("Scans"))
        try fm.createDirectory(at:incoming.appendingPathComponent("Targets"),withIntermediateDirectories:true)
        try fm.copyItem(at:target,to:incoming.appendingPathComponent("Targets/Study"))
        var old=ProfileProject(id:UUID(),name:"Older");old.targets=[target]
        let record=try JSONEncoder().encode(old)
        try old.locateNativeInputs(from:record,in:incoming)
        try check(old.targets.count==1 && old.targets[0].isSameLocation(as:incoming.appendingPathComponent("Targets/Study")),"an older project lost its own copy of a target")

        let staged=link.appendingPathComponent("Staged \(index).txt")
        try Data("added".utf8).write(to:staged)
        var changes=ProjectMergeFiles(folder:library)
        try changes.publish(staged,at:library.appendingPathComponent("Spot checks/Added.txt"))
        try check(try Data(contentsOf:library.appendingPathComponent("Spot checks/Added.txt"))==Data("added".utf8),"Add to Project refused a new folder")
        var collecting=ProfileProject(id:UUID(),name:"Collect");collecting.targets=[incoming.appendingPathComponent("Targets/Study")]
        let home=link.appendingPathComponent("Collecting \(index)")
        try fm.createDirectory(at:home,withIntermediateDirectories:true)
        try collecting.nativeRecord(in:home).write(to:home.appendingPathComponent("project.json"))
        defer{LinkedTargetFolders.forget(collecting.id)}
        try ProjectCollection(collecting,folder:home,legacy:root.appendingPathComponent("Kept")).commit(progress:Progress())
        try check(try Data(contentsOf:home.appendingPathComponent("Targets/Study/Study.tif"))==Data("page".utf8),"Collect Files refused a new folder")

        let export=root.appendingPathComponent("Export \(index)")
        try fm.createDirectory(at:export,withIntermediateDirectories:true)
        try Data("export".utf8).write(to:export.appendingPathComponent("Item"))
        try BundlePublication.publish(export,to:link.appendingPathComponent("Export \(index)"),coordinated:true)
        try check(try Data(contentsOf:real.appendingPathComponent("Export \(index)/Item"))==Data("export".utf8),"an export into a linked folder was refused")
    }
    print("Verified import, removal, collection, Add to Project and export through symlinked folders.")
}

private func verifyPublication(in root:URL)throws {
    let fm=FileManager.default,local=root.appendingPathComponent("Local/Target"),parent=root.appendingPathComponent("Cloud")
    let destination=parent.appendingPathComponent("Target"),project=UUID()
    func check(_ result:Bool,_ reason:String)throws {if !result{throw WorkError("Publication · "+reason)}}
    func publish(retry:Bool)throws {try BundlePublication.publish(local,to:destination,coordinated:true,retry:retry,project:project)}
    try fm.createDirectory(at:local,withIntermediateDirectories:true)
    try Data("chart".utf8).write(to:local.appendingPathComponent("Chart.ti2"))
    do{try publish(retry:false);throw WorkError("Publication · an unavailable destination accepted an export")}
    catch is PendingPublication {}
    guard let receipt=try BundlePublication.pending(in:local.deletingLastPathComponent()).first else{throw WorkError("Publication · the failed export was not kept")}
    try BundlePublication.requirePending(receipt)
    try fm.createDirectory(at:parent,withIntermediateDirectories:true)
    try Data("extra".utf8).write(to:local.appendingPathComponent("Added.txt"))
    do{try publish(retry:true);throw WorkError("Publication · a changed local export was published")}
    catch is PendingPublication {}
    try fm.removeItem(at:local.appendingPathComponent("Added.txt"))
    try Data("window position".utf8).write(to:local.appendingPathComponent(".DS_Store"))
    try check(try BundlePublication.manifest(local).keys.sorted()==["Chart.ti2"],"a Finder settings file counted as an export file")

    // Hold the destination the way a slow cloud drive does
    let held=DispatchSemaphore(value:0),release=DispatchSemaphore(value:0),finished=DispatchSemaphore(value:0)
    DispatchQueue.global().async{
        NSFileCoordinator().coordinate(writingItemAt:parent,options:.forMerging,error:nil){_ in held.signal();release.wait()}
    }
    held.wait()
    var outcome:Result<Void,Error>?
    DispatchQueue.global().async{outcome=Result{try publish(retry:true)};finished.signal()}
    func isSaving(_ work:()throws->Void)->Bool {
        do{try work();return false}
        catch let error as WorkError {return error.message=="Lightpress is still saving “Target”. Wait for it to finish, then try again."}
        catch{return false}
    }
    let deadline=Date().addingTimeInterval(10)
    while !isSaving({try BundlePublication.requirePending(receipt)}),Date()<deadline {usleep(2000)}
    let listed=isSaving{try BundlePublication.requirePending(receipt)},second=DispatchSemaphore(value:0)
    var repeated=false
    DispatchQueue.global().async{repeated=isSaving{try publish(retry:true)};second.signal()}
    // A second save that gets through waits for the held folder
    let refused=second.wait(timeout:.now()+5) == .success
    release.signal();finished.wait()
    if !refused {second.wait()}
    try check(listed && refused && repeated,"a second save started while the first was running")
    try outcome?.get()
    try check(try Data(contentsOf:destination.appendingPathComponent("Chart.ti2"))==Data("chart".utf8) && fm.contentsOfDirectory(atPath:parent.path)==["Target"],
              "a Finder settings file stopped the retry")
    try BundlePublication.requirePending(receipt)
    try receipt.finish()
    try receipt.finish()
    do{try BundlePublication.requirePending(receipt);throw WorkError("Publication · a finished export could be retried")}
    catch let error as WorkError where error.message=="“Target” is no longer waiting to be saved. Choose “Pending Exports…” again to see the current list." {}
    print("Verified a pending export with Finder settings, refusal while a save is running and a finished export.")
}

private func verifyPageAttachments(in folder:URL)throws {
    let fm=FileManager.default
    try fm.createDirectory(at:folder,withIntermediateDirectories:true)
    let chart=folder.appendingPathComponent("Study.ti2"),second=folder.appendingPathComponent("Study_02.ti2")
    let page=folder.appendingPathComponent("Study_02.tif"),sums=folder.appendingPathComponent("SHA256SUMS")
    for url in [chart,second,page] {try Data(url.lastPathComponent.utf8).write(to:url)}
    func inventory(_ files:[URL])throws {
        let hashes=try files.map{try OpenWork.stream($0).digest+"  "+$0.lastPathComponent+"\n"}.joined()
        try Data(hashes.utf8).write(to:sums)
    }
    try inventory([chart,second,page])
    let valid=try Data(contentsOf:sums),firstDigest=try OpenWork.stream(page).digest
    for invalid in ["",firstDigest+"  ../Study_02.tif",firstDigest+"  Study_02.tif\n"+firstDigest+"  Study_02.tif","partial Study_02.tif"] {
        try Data(invalid.utf8).write(to:sums)
        guard (try? ChartAssets.companions(for:chart))==nil else{throw WorkError("An invalid page inventory was used to associate TIFF files.")}
    }
    try valid.write(to:sums)
    try fm.removeItem(at:second)
    let loose=try OpenWork.open([chart,page,sums])
    let package=folder.appendingPathComponent("Study.lightpresswork")
    try loose.keep(to:package,staging:folder.appendingPathComponent(".stage"),progress:Progress())
    let saved=try OpenWork.package(package)
    guard let target=saved.record.files.first(where:{$0.ext=="ti2"}),
          !(try ChartAssets.companions(for:chart)).map(\.lastPathComponent).contains(page.lastPathComponent),
          ImportedTargetDesign(file:target,folder:package,members:saved.record.files).pages.isEmpty else{
        throw WorkError("A missing second reference let another chart claim its print page.")
    }
    try Data(second.lastPathComponent.utf8).write(to:second)
    guard !(try ChartAssets.companions(for:chart)).map(\.lastPathComponent).contains(page.lastPathComponent) else{throw WorkError("Restoring a second chart reassigned its page.")}
    try fm.removeItem(at:second)
    try inventory([chart,page])
    let project=UUID()
    let design=try ChartAssets.designs(in:folder,project:project,index:0)[0]
    let displayed=design.printFiles,selection=displayed.checkedPages().files
    guard design.pages.map(\.resolvedPath)==[page.resolvedPath],PrintedChartPages.number(of:page,for:chart.lastPathComponent)==2,design.printedPages.count==0,
          selection.map(\.resolvedPath)==[page.resolvedPath] else{throw WorkError("The partial chart relabeled sheet two or hid a verified page.")}
    try Data("different page".utf8).write(to:page)
    let rechecked=displayed.checkedPages()
    guard (try? displayed.verify(selection))==nil,rechecked.files.isEmpty,rechecked.unavailable==[page.lastPathComponent] else {
        throw WorkError("A changed last print page stayed available in the open print record.")
    }
    let changed=try ChartAssets.designs(in:folder,project:project,index:0)[0]
    guard changed.printFiles.checkedPages().files.isEmpty,changed.printFiles.checkedPages().unavailable==[page.lastPathComponent],
          (try? changed.printFiles.verify([page]))==nil,
          try PrintJobSnapshot.readPages([page],targetPages:nil).first?.sha256==OpenWork.stream(page).digest else{
        throw WorkError("Changed print bytes reached the target page list or couldn’t be recorded as an explicit substitute.")
    }
    try fm.removeItem(at:page)
    guard displayed.checkedPages().files.isEmpty else{throw WorkError("A missing print page stayed available.")}
    try Data(page.lastPathComponent.utf8).write(to:page)
    guard displayed.checkedPages().files==selection else{throw WorkError("A restored print page did not verify against the original inventory.")}
    let group=ImportedFileEntry(source:.project,project:project,name:chart.lastPathComponent,location:"Project",kind:"Chart",urls:[page,chart])
    func canVersion(_ url:URL)->Bool {
        ProjectFilesPanel.Item(group:group,slot:url,state:.init(state:.modified,location:url,isLinked:true)).canAddVersion
    }
    guard !canVersion(page),!canVersion(folder.appendingPathComponent("patch-roles.csv")),canVersion(chart) else{
        throw WorkError("A chart companion was offered for import as a standalone project version.")
    }
}

private func verifyWorkspaceImport(in folder:URL)throws {
    let fm=FileManager.default
    let received=folder.appendingPathComponent("Downloads"),source=received.appendingPathComponent("Working")
    let library=folder.appendingPathComponent("Local"),archive=received.appendingPathComponent("Portable")
    let external=received.appendingPathComponent("First/Targets/Sheet"),owned=source.appendingPathComponent("Targets/Sheet")
    let spot=source.appendingPathComponent("Spot checks/Spot.csv"),model=received.appendingPathComponent("Printer.mpp")
    let curve=received.appendingPathComponent("Limit.cal")
    for dir in [external,owned,library,archive,spot.deletingLastPathComponent()] {
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
    }
    func check(_ result:Bool,_ reason:String)throws {if !result{throw WorkError("Workspace import · "+reason)}}
    try Data("saved model".utf8).write(to:model)
    try Data("saved curve".utf8).write(to:curve)
    try Data("spot payload".utf8).write(to:spot)
    var project=ProfileProject(id:UUID(),name:"Cotton")
    var recipes=PatchRecipes()
    recipes.values["c"]=model.path;recipes.fileIdentities=["c":try ExternalInputIdentity.capture(model)]
    let curveID=try ExternalInputIdentity.capture(curve)
    project.layout=TargetPreset(fields:["width":"914.4"],menus:[:],rulerSpan:0,manualSpan:0,calibration:curve.path,
        plannerTotal:48,validation:0,repeats:0,boundary:12,calibrationIdentity:curveID)
    var preset=project.layout!
    preset.recipes=recipes
    let receipt=try JSONEncoder().encode(preset)
    var pages=[String]()
    for (index,target) in [external,owned].enumerated() {
        try Data("shared layout".utf8).write(to:target.appendingPathComponent("Study.ti2"))
        let page=target.appendingPathComponent("Study.tif")
        try Data("sheet \(index)".utf8).write(to:page)
        pages.append(try OpenWork.stream(page).digest)
        try receipt.write(to:target.appendingPathComponent("preset.json"))
        let manifest=try BundlePublication.manifest(target).map{$0.value+"  "+$0.key}.joined(separator:"\n")
        try Data(manifest.utf8).write(to:target.appendingPathComponent("SHA256SUMS"))
    }
    project.spotChecks=[SpotCheck(id:UUID(),date:Date(),file:spot.lastPathComponent,condition:"M1",patches:1,mean:1,largest:1,
        largestPatch:"A1",fileSHA256:try OpenWork.stream(spot).digest)]
    project.targets=[external,owned]
    project.activeTarget=try OpenWork.stream(external.appendingPathComponent("Study.ti2")).digest
    project.activeGeneratedReference = .init(folderIndex:0,filename:"Study.ti2")
    let metadata=source.appendingPathComponent("project.json")
    try project.nativeRecord(in:source).write(to:metadata)
    let copied=received.appendingPathComponent("Finder copy")
    try fm.copyItem(at:source,to:copied)
    let local=library.appendingPathComponent("Copied")
    _=try ProjectFolderExport.restoreNative(copied,to:local)
    let portable=try ProjectFolderExport(source:source,name:project.title,imports:[],targets:project.targets,revisions:[],referenced:[curve]){targets,paths in
        var record=project;record.targets=targets;record.layout?.calibration=paths.first
        return try JSONEncoder().encode(record)
    }.write(in:archive)
    try verifyPortableDependencies(portable,legacyCurve:curve,workspace:library)
    try verifyNativeDependencies(copied,curve:curve,model:model,workspace:library)
    let nested=portable.appendingPathComponent("Targets")
    let prefs=WorkspaceLocations(legacy:library,defaults:appPreferences)
    let unrelated=folder.appendingPathComponent("Other projects"),otherRecord=unrelated.appendingPathComponent("project.json")
    try fm.createDirectory(at:unrelated,withIntermediateDirectories:true)
    try Data(#"{"name":"Another app"}"#.utf8).write(to:otherRecord)
    try prefs.choose(unrelated)
    let existing=ProfileProject(id:UUID()),pending=ProfileProject(id:UUID())
    try prefs.prepare(pending)
    try existing.nativeRecord(in:unrelated).write(to:otherRecord)
    prefs.remember(unrelated,for:existing.id)
    try prefs.prepare(existing)
    prefs.forget(existing.id)
    try check((try? prefs.prepare(pending))==nil && (try? prefs.prepare(ProfileProject(id:UUID())))==nil &&
              (try? prefs.copyDestination(project,from:portable))==nil,"a saved workspace became a project but still accepted new work")
    try prefs.choose(received)
    try prefs.choose(library)
    let alias=folder.appendingPathComponent("Alias")
    try fm.createSymbolicLink(at:alias,withDestinationURL:owned)
    for location in [source,owned,alias,portable,nested] {
        try check(fm.fileExists(atPath:location.path) && (try? prefs.choose(location))==nil && prefs.root.isSameLocation(as:library),
                  "a project or backup became the workspace at "+location.path)
    }
    let transfer=owned.appendingPathComponent("Transfer")
    try check((try? WorkspaceLocations.copyForTransfer(project,from:copied,to:transfer,packages:[]))==nil &&
              !fm.fileExists(atPath:transfer.path),"transfer nested a working copy inside another project")
    func note(_ url:URL)->String? {ImportOptionsView.projectDescription(for:[url],workspace:prefs)}
    try check(note(received)==nil && note(curve)==nil && note(source)?.contains(prefs.root.path)==true &&
        note(source)?.contains("linked")==true && note(portable)?.contains("backup")==true,"project selection described the wrong import")
    let unregistered=prefs.directory(project.id)
    try fm.copyItem(at:portable,to:unregistered)
    try check(try ProjectImportPlan(unregistered).action(in:prefs) == .add && (try? prefs.workingProject(project.id))==nil,
              "an unregistered backup in a legacy slot blocked a managed import")
    prefs.remember(source,for:project.id);prefs.mark(project.id,trashed:true)
    try check(note(source)?.contains("registered")==true,"a hidden registered project looked like loose files")
    let nativePlan=try ProjectImportPlan(source),backupPlan=try ProjectImportPlan(portable)
    try check(nativePlan.action(in:prefs) == .registeredSource && backupPlan.action(in:prefs) == .alreadyRegistered,
              "a hidden, intact original was displaced by a second copy")
    let missingOriginal=prefs.destination(project,in:library)
    prefs.remember(missingOriginal,for:project.id)
    try check(backupPlan.action(in:prefs) == .recover,"a removed project could not be restored")
    prefs.mark(project.id,trashed:false)
    try check(backupPlan.action(in:prefs) == .recover && nativePlan.action(in:prefs) == .recover,
              "a missing original could only be reconnected in place")
    let originalBackup=try BundlePublication.manifest(portable)
    try check((try? prefs.reconnect(project.id,to:portable))==nil && prefs.directory(project.id).path==missingOriginal.path,
              "Locate treated a portable backup as a working folder")
    prefs.remember(portable,for:project.id)
    try check((try? prefs.prepare(project))==nil && (try? prefs.workingProject(project.id))==nil &&
              (try? prefs.rename(project.id,to:"Rewritten"))==nil && backupPlan.action(in:prefs) == .recover,
              "an older backup registration allowed autosave or blocked recovery")
    try check(try BundlePublication.manifest(portable)==originalBackup,"inspecting a backup changed its files")
    prefs.remember(source,for:project.id)
    try check(backupPlan.action(in:prefs) == .alreadyRegistered,"an intact registered project offered replacement")
    prefs.forget(project.id)
    let incoming=received.appendingPathComponent("Current Work"),filed=library.appendingPathComponent("Filed")
    try fm.createDirectory(at:incoming,withIntermediateDirectories:false)
    var current=ProfileProject(id:UUID())
    current.unfiled=true
    let archived=try current.nativeRecord(in:incoming)
    try archived.write(to:incoming.appendingPathComponent("project.json"))
    let legacy=library.appendingPathComponent(current.id.uuidString)
    try fm.copyItem(at:incoming,to:legacy)
    try check(try ProjectImportPlan(legacy).action(in:prefs) == .registeredSource &&
              ProjectImportPlan(incoming).action(in:prefs) == .alreadyRegistered,
              "legacy Current Work lost its association with external imports")
    try check((try? ProjectFolderExport.restoreNative(incoming,to:filed))==nil,"an imported Current Work silently displaced the local one")
    _=try ProjectFolderExport.restoreNative(incoming,to:filed,filingAs:"Separate")
    let copy=try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:filed.appendingPathComponent("project.json")))
    try check(copy.name=="Separate" && copy.unfiled != true,"an imported Current Work retained its unfiled status")
    try check(try Data(contentsOf:incoming.appendingPathComponent("project.json"))==archived,"filing incoming Current Work changed the original")
    var hidden=copy
    let packageID=UUID(),kept=library.appendingPathComponent("Kept")
    let package=filed.appendingPathComponent("Profiles/"+packageID.uuidString+".lightpresswork")
    var profile=WorkFile(id:UUID(),path:"Cotton.icc")
    let location=OpenWork.ownedMember(profile,package)
    try fm.createDirectory(at:location.deletingLastPathComponent(),withIntermediateDirectories:true)
    try Data("profile".utf8).write(to:location)
    profile.digest=try OpenWork.stream(location).digest
    let record=WorkRecord(name:"Profile",files:[profile],project:hidden.id)
    try JSONEncoder().encode(record).write(to:package.appendingPathComponent("work.json"))
    hidden.revisions=[ProjectRevision(id:UUID(),name:profile.name,added:Date(),keptWork:packageID,
                                      occurrence:profile.id,importedSHA256:profile.digest)]
    try hidden.nativeRecord(in:filed).write(to:filed.appendingPathComponent("project.json"))
    let found=try Explorer.linkedImports(hidden,in:filed,legacy:kept,visible:[kept])
    try check(found.map(\.0.resolvedPath)==[package.resolvedPath],"a hidden project’s ICC package was omitted from its import")
    let restored=library.appendingPathComponent("Recovered hidden project")
    _=try ProjectImportPlan(filed).copy(to:restored,filingAs:nil,recoverIncompleteChecks:false,externalImports:found.map(\.0))
    let retained=restored.appendingPathComponent("Profiles/"+packageID.uuidString+".lightpresswork")
    try check(try OpenWork.stream(OpenWork.ownedMember(profile,retained)).digest==profile.digest,"the hidden project’s ICC was lost")
    for location in [portable,nested] {
        try check((try? prefs.choose(location,outside:portable))==nil && prefs.root.isSameLocation(as:library),"the backup became the working directory")
        try check((try? ProjectFolderExport.restore(portable,in:location))==nil,"a backup received a working project")
    }
    let collision=prefs.destination(project,in:library)
    prefs.remember(collision,for:project.id)
    _=try ProjectFolderExport.restore(portable,in:library,projectDirectory:collision)
    let beforeMove=try prefs.workingProject(project.id)
    LinkedTargetFolders.remember(beforeMove)
    var sharing=ProfileProject(id:UUID())
    sharing.targets=[beforeMove.targets[0]]
    LinkedTargetFolders.remember(sharing)
    let moved=received.appendingPathComponent("Moved workspace")
    try fm.moveItem(at:collision,to:moved)
    let movedTarget=WorkspaceLocations.relocatedURL(beforeMove.targets[0],from:collision,to:moved)
    try LinkedTargetFolders.reconnect(beforeMove.targets[0],project:sharing.id,to:movedTarget)
    try check(backupPlan.action(in:prefs) == .recover,"a missing workspace project blocked recovery to its original path")
    _=try backupPlan.copy(to:collision,filingAs:nil,recoverIncompleteChecks:false)
    try check(backupPlan.canRegisterCopy(at:collision,as:.recover,in:prefs) && backupPlan.action(in:prefs) == .alreadyRegistered,
              "a successful restore could not recover the old registration")
    prefs.registerImportedCopy(collision,for:project.id)
    try prefs.requireProject(project.id)
    var rebound=try prefs.workingProject(project.id)
    LinkedTargetFolders.resolve(&rebound)
    try check(rebound.targets.allSatisfy{$0.path.hasPrefix(collision.path+"/")},"an old bookmark redirected the restored target back to the sender")
    LinkedTargetFolders.resolve(&sharing)
    try check(sharing.targets.first?.isSameLocation(as:movedTarget)==true,"import changed a shared target bookmark in another project")
    prefs.forget(project.id)
    let destination=try prefs.copyDestination(project,from:portable)
    try check(destination.path != collision.path,"an existing folder was reused")
    _=try ProjectFolderExport.restore(portable,in:library,projectDirectory:destination)
    let damaged=library.appendingPathComponent("Damaged")
    let changed=copied.appendingPathComponent("Targets/Sheet/Study.tif")
    try Data("changed".utf8).write(to:changed)
    try check((try? ProjectFolderExport.restoreNative(copied,to:damaged))==nil && !fm.fileExists(atPath:damaged.path),"substituted sheet was published")
    let checkFile=portable.appendingPathComponent("Spot checks/Spot.csv")
    try Data("changed".utf8).write(to:checkFile)
    try check((try? ProjectFolderExport.restore(portable,in:library,recoverIncompleteChecks:true,projectDirectory:damaged))==nil,"a modified spot file bypassed verification")
    try fm.removeItem(at:checkFile)
    do {
        _=try ProjectFolderExport.restore(portable,in:library,projectDirectory:damaged)
        throw WorkError("Missing spot file was restored as complete.")
    }catch let error as ProjectFolderExport.IncompleteChecks {
        try check(error.files==["Spot.csv"] && !fm.fileExists(atPath:damaged.path),"missing spot check recovery was not offered")
    }
    _=try ProjectFolderExport.restore(portable,in:library,recoverIncompleteChecks:true,projectDirectory:damaged)
    try check(!fm.fileExists(atPath:damaged.appendingPathComponent("Spot checks/Spot.csv").path),"recovery invented missing readings")
    try fm.removeItem(at:external)
    let incomplete=library.appendingPathComponent("Incomplete")
    try check((try? ProjectFolderExport.restoreNative(source,to:incomplete))==nil && !fm.fileExists(atPath:incomplete.path),"a missing external target was silently replaced")
    try fm.removeItem(at:received)
    for root in [local,collision,destination,damaged] {
        let saved=try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:root.appendingPathComponent("project.json")))
        try check(saved.targets.count==2 && saved.activeGeneratedReference==project.activeGeneratedReference && saved.layout?.fields["width"]=="914.4","chart identity or 36-inch layout changed")
        for (index,target) in saved.targets.enumerated() {
            let files=try LinkedTargetFolders.targetFiles(target,project:saved.id)
            try check(target.path.hasPrefix(root.path+"/") && files["Study.tif"]==pages[index],"two revisions with the same layout used the same print file")
        }
        try check(try Data(contentsOf:saved.targets[0].appendingPathComponent("preset.json"))==receipt,"the target receipt changed")
        var restored=preset
        try restored.resolveStoredInputs(in:root)
        guard let localModel=restored.recipes?.values["c"],let localCurve=saved.layout?.calibration else{throw WorkError("Missing restored generator inputs.")}
        let own=root.resolvingSymlinksInPath().path+"/"
        try check([localModel,localCurve].allSatisfy{URL(fileURLWithPath:$0).resolvingSymlinksInPath().path.hasPrefix(own)},"the copy still uses the sender’s files")
        try curveID.verify(URL(fileURLWithPath:localCurve))
        try recipes.fileIdentities!["c"]!.verify(URL(fileURLWithPath:localModel))
        try Data("substitution".utf8).write(to:URL(fileURLWithPath:localModel))
        var changed=preset
        try check((try? changed.resolveStoredInputs(in:root))==nil,"Revise accepted a different profile")
    }
    print("Verified offline native and portable copies, per-revision page identity, 36-inch layout, stored generator files, workspace boundaries and selective spot recovery.")
}

private func verifyNativeDependencies(_ folder:URL,curve:URL,model:URL,workspace:URL)throws {
    let fm=FileManager.default,plan=try ProjectImportPlan(folder)
    let destination=workspace.appendingPathComponent("Recovered native")
    let savedCurve=curve.appendingPathExtension("away"),savedModel=model.appendingPathExtension("away")
    let before=try BundlePublication.manifest(folder)
    try fm.moveItem(at:curve,to:savedCurve)
    try fm.moveItem(at:model,to:savedModel)
    func copy(_ relink:[String]=[])throws {
        _=try plan.copy(to:destination,filingAs:nil,recoverIncompleteChecks:false,relinking:relink)
    }
    let review:[String]
    do{try copy();throw WorkError("A native import silently abandoned automatic generation.")}
    catch let missing as ProjectImportPlan.MissingInputs {review=missing.files}
    guard review.contains("Draft · "+curve.lastPathComponent),review.contains(where:{$0.hasSuffix(model.lastPathComponent)}),
          !fm.fileExists(atPath:destination.path) else{throw WorkError("The native import did not list every unavailable design input.")}
    for file in [curve,model] {
        try Data("different bytes".utf8).write(to:file)
        guard (try? copy(review))==nil,!fm.fileExists(atPath:destination.path) else{
            throw WorkError("Approval to locate an external dependency later accepted a different file.")
        }
        try fm.removeItem(at:file)
    }
    try copy(review)
    let restored=try ProjectImportPlan(destination).project
    guard let path=restored.layout?.calibration,path.hasPrefix(destination.path+"/"),!fm.fileExists(atPath:path),
          restored.layout?.calibrationIdentity==plan.project.layout?.calibrationIdentity,
          !restored.targets.isEmpty,try BundlePublication.manifest(folder)==before else{
        throw WorkError("Recovery lost the original curve identity or changed the native project.")
    }
    try fm.moveItem(at:savedCurve,to:curve);try fm.moveItem(at:savedModel,to:model)
    var damaged=restored
    damaged.layout?.calibration=destination.appendingPathComponent("Referenced files/Absent.cal").path
    try damaged.nativeRecord(in:destination).write(to:destination.appendingPathComponent("project.json"),options:.atomic)
    let other=workspace.appendingPathComponent("Missing owned file")
    let blocked=Result {try ProjectImportPlan(destination).copy(to:other,filingAs:nil,recoverIncompleteChecks:false)}
    guard case .failure(let cause)=blocked,!(cause is ProjectImportPlan.MissingInputs),!fm.fileExists(atPath:other.path) else{
        throw WorkError("A missing owned calibration file was ignored or treated as an optional sender link.")
    }
    print("Verified explicit recovery of missing external native inputs, strict changed-file checks and required owned files.")
}

private func verifyPortableDependencies(_ backup:URL,legacyCurve:URL,workspace:URL)throws {
    let fm=FileManager.default
    let source=backup.deletingLastPathComponent().appendingPathComponent("Older backup")
    try fm.copyItem(at:backup,to:source)
    let manifest=source.appendingPathComponent("Project files.json"),record=source.appendingPathComponent("project.json")
    let original=try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:record))
    let destination=workspace.appendingPathComponent("Review incomplete inputs")
    func copy(_ relink:[String]=[])throws {
        _=try ProjectImportPlan(source).copy(to:destination,filingAs:nil,recoverIncompleteChecks:false,relinking:relink)
    }
    var bad=original
    bad.layout?.calibrationIdentity=ExternalInputIdentity(sha256:String(repeating:"f",count:64))
    try JSONEncoder().encode(bad).write(to:record)
    guard (try? copy())==nil,!fm.fileExists(atPath:destination.path) else{throw WorkError("A mismatched calibration was restored from a backup.")}
    bad=original
    bad.layout?.calibration="Referenced files/unavailable/Curve.cal"
    try JSONEncoder().encode(bad).write(to:record)
    guard (try? copy())==nil,!fm.fileExists(atPath:destination.path) else{throw WorkError("An absent relative calibration was restored as complete.")}
    bad.layout?.calibration=legacyCurve.path
    try JSONEncoder().encode(bad).write(to:record)
    func needsRelink(_ approved:[String]=[])throws->[String] {
        do{try copy(approved);throw WorkError("A partial backup was silently accepted.")}
        catch let issue as ProjectImportPlan.MissingInputs {
            guard !fm.fileExists(atPath:destination.path) else{throw WorkError("A partial project was published before confirmation.")}
            return issue.files
        }
    }
    let initial=try needsRelink()
    guard initial==["Draft · "+legacyCurve.lastPathComponent] else{throw WorkError("The sender’s absolute calibration path was used without permission.")}
    var archived=bad.layout!
    archived.calibration=legacyCurve.deletingLastPathComponent().appendingPathComponent("Second/"+legacyCurve.lastPathComponent).path
    bad.previousTargetDrafts=[.init(name:"Different source",preset:archived)]
    try JSONEncoder().encode(bad).write(to:record)
    let both=try needsRelink(initial)
    guard both==["2 files · "+initial[0]] else{throw WorkError("Different unavailable curves with identical names shared one approval.")}
    var inventory=try JSONSerialization.jsonObject(with:Data(contentsOf:manifest)) as! [String:Any]
    var members=inventory["members"] as! [String:String]
    guard let model=members.keys.first(where:{$0.hasSuffix("/Printer.mpp")}) else{throw WorkError("Missing generator model in the backup fixture.")}
    members[model]=nil;inventory["members"]=members
    try JSONSerialization.data(withJSONObject:inventory).write(to:manifest)
    let review=try needsRelink(both)
    guard review.contains(where:{$0.hasSuffix("Printer.mpp")}) else{throw WorkError("An unavailable generator file escaped review.")}
    let before=try BundlePublication.manifest(source)
    try copy(review)
    let restored=try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:destination.appendingPathComponent("project.json")))
    guard let path=restored.layout?.calibration,path.hasPrefix(destination.path+"/"),!fm.fileExists(atPath:path),
          let other=restored.previousTargetDrafts?.first?.preset.calibration,other != path,other.hasPrefix(destination.path+"/"),
          try BundlePublication.manifest(source)==before else{throw WorkError("Relinking a legacy draft changed the backup or reused a sender path.")}
    print("Verified missing and changed draft inputs, approval of legacy relinking and source preservation.")
}
