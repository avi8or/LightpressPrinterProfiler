import AppKit

func verifyHiddenProjectDependencies(in root:URL)throws {
    let fm=FileManager.default,owner=root.appendingPathComponent("Owner"),other=root.appendingPathComponent("Other")
    for folder in [owner,other] {try fm.createDirectory(at:folder,withIntermediateDirectories:true)}
    let prefs=UserDefaults(suiteName:root.appendingPathComponent("Preferences").path)!
    let places=WorkspaceLocations(legacy:root,defaults:prefs)
    let file=owner.appendingPathComponent("Chart.ti2"),record=other.appendingPathComponent("project.json")
    try Data("Chart".utf8).write(to:file)
    var p=ProfileProject(id:UUID(),name:"Other")
    places.remember(other,for:p.id);places.mark(p.id,trashed:true)
    let locations=ProjectLibrary.Locations(legacy:root,workspace:places)
    func check(_ blocked:Bool)throws {
        try p.nativeRecord(in:other).write(to:record)
        let reasons=locations.hiddenBlockers(removing:[owner],excluding:nil)
        guard blocked ? reasons.contains("“Other” still uses files in this folder. Collect its files first."):reasons.isEmpty else{
            throw WorkError("Hidden project dependencies changed unexpectedly. "+reasons.joined(separator:"\n"))
        }
    }
    p.targets=[owner];try check(true)
    p.targets=[];p.recipes=PatchRecipes();p.recipes?.values=["C":file.path]
    try check(true)
    p.recipes=nil;try check(false)
    let package=other.appendingPathComponent("Measurements/"+UUID().uuidString+".lightpresswork")
    try fm.createDirectory(at:package.deletingLastPathComponent(),withIntermediateDirectories:true)
    let source=try OpenWork.open([file])
    var work=source;work.record.project=p.id
    try work.keep(to:package,staging:other.appendingPathComponent("stage"),progress:Progress(),ownership:.link)
    try check(true)
    let saved=try OpenWork.package(package)
    let entries=ImportedFileEntry.entries(saved.record,source:.library(package),project:p.id,location:p.title){OpenWork.ownedMember($0,package)}
    let group=ImportedFileEntry(source:.project,project:p.id,name:"Chart",location:p.title,kind:"Target",
                                urls:[file,owner.appendingPathComponent("patch-roles.csv"),owner.appendingPathComponent("Chart.tif")])
    guard ImportedFileEntry.removalTitle(entries)=="Remove File…",
          ImportedFileEntry.removalTitle([group,group])=="Review Removal of 3 Files…" else{
        throw WorkError("The removal command counted selected rows instead of distinct files.")
    }
    try LinkedAsset.Copy(entries).commit(progress:Progress())
    try check(false)
    let kept=root.appendingPathComponent("Kept/"+UUID().uuidString+".lightpresswork")
    try fm.createDirectory(at:kept.deletingLastPathComponent(),withIntermediateDirectories:true)
    try work.keep(to:kept,staging:root.appendingPathComponent("legacy-stage"),progress:Progress(),ownership:.link)
    try check(true)
    let legacy=try OpenWork.package(kept)
    let shared=ImportedFileEntry.entries(legacy.record,source:.library(kept),project:p.id,location:p.title){OpenWork.ownedMember($0,kept)}
    try LinkedAsset.Copy(shared).commit(progress:Progress())
    try check(false)
    try Data("{".utf8).write(to:record)
    guard locations.hiddenBlockers(removing:[owner],excluding:nil).contains(where:{$0.contains("Couldn’t check the project")}) else{
        throw WorkError("An unreadable hidden record escaped the dependency check.")
    }
    try ProfileProject(id:UUID(),targets:[owner]).nativeRecord(in:other).write(to:record)
    guard locations.hiddenBlockers(removing:[owner],excluding:nil).isEmpty else{throw WorkError("An unrelated replacement project blocked removal.")}
    try fm.moveItem(at:other,to:root.appendingPathComponent("Gone"))
    guard locations.hiddenBlockers(removing:[owner],excluding:nil).isEmpty else{throw WorkError("A removed folder blocked removal.")}
}

func verifyLinkedFileStorage(in root:URL)throws {
    try verifyHiddenProjectDependencies(in:root.appendingPathComponent("Removal"))
    func check(_ result:Bool,_ reason:String)throws {if !result{throw WorkError("Linked project files · "+reason)}}
    let fm=FileManager.default
    let owner=root.appendingPathComponent("Originals"),replacement=root.appendingPathComponent("Replacement")
    try fm.createDirectory(at:owner,withIntermediateDirectories:true)
    try fm.createDirectory(at:replacement,withIntermediateDirectories:true)
    let source=owner.appendingPathComponent("Chart.txt"),page=owner.appendingPathComponent("Chart.tif")
    let original=Data("original chart".utf8),changed=Data("edited chart".utf8)
    try original.write(to:source);try Data("printable page".utf8).write(to:page)
    let project=UUID(),other=UUID(),names=[project:"Metallic",other:"Baryta"]
    func save(_ name:String,_ id:UUID,_ inputs:[URL],same:[WorkFile]?=nil,copying:Set<UUID>=[])throws->ImportedFileEntry {
        let package=root.appendingPathComponent(name+".lightpresswork")
        var work=OpenWork(record:WorkRecord(name:name,project:id))
        if let same {
            work.record.files=same
            for (file,url) in zip(same,inputs){work.urls[file.id]=url}
        }else{
            for input in inputs{_=work.add(input)}
        }
        if inputs.count>1 {work.depend(work.record.files[0],on:[work.record.files[1]])}
        try work.keep(to:package,staging:root.appendingPathComponent(".save-"+name),progress:Progress(),ownership:.link,copying:copying)
        let saved=try OpenWork.package(package)
        guard let entry=ImportedFileEntry.entries(saved.record,source:.library(package),project:id,location:name,url:{OpenWork.ownedMember($0,package)}).first else{
            throw WorkError("Missing files in "+name)
        }
        return entry
    }
    let first=try save("First",project,[source,page]),a=first.urls[0]
    let second=try save("Second",other,first.urls.map(LinkedAsset.resolved)),b=second.urls[0]
    let firstFolder=root.appendingPathComponent("First.lightpresswork")
    let files=try OpenWork.package(firstFolder).record.files
    let checkEntry=try save("Check",project,[source,page],same:files),c=checkEntry.urls[0]
    guard let firstOriginal=LinkedAsset.original(at:a) else{throw WorkError("Missing original ID.")}
    try check(LinkedAsset.id(at:a) != LinkedAsset.id(at:b) && LinkedAsset.id(at:a)==LinkedAsset.id(at:c),"occurrences lost their identities")
    try check(LinkedAsset.original(at:b)==firstOriginal && LinkedAsset.original(at:c)==firstOriginal,"a link through a second project created a chain")
    let all=[first,second,checkEntry]
    LinkedAsset.index(all,projectNames:names,unavailable:[])
    try check(LinkedAsset.projects(using:a)==["Baryta","Metallic"],"missing reverse uses")
    LinkedAsset.index([first,checkEntry],projectNames:names,unavailable:[other])
    try check(LinkedAsset.blockingUses(of:[owner],excluding:project)==["Baryta"],"offline project lost protection")
    try check(LinkedAsset.blockingUses(of:[firstFolder]).isEmpty,"removing a link would remove an external original")

    let copy=try LinkedAsset.Copy([first,checkEntry])
    let size=try OpenWork.stream(source).size+OpenWork.stream(page).size
    try check(copy.parts.count==4 && copy.bytes==Int64(size),"copy preview double-counted the same version")
    let canceled=Progress();canceled.cancel()
    do {try copy.commit(progress:canceled);throw WorkError("Cancellation published copies.")}
    catch is FileOperationCancelled {}
    try check(LinkedAsset.id(at:a) != nil && !fm.fileExists(atPath:a.path),"a canceled copy replaced a link")
    do {try copy.commit(progress:Progress()){throw WorkError("record unavailable")};throw WorkError("Failed commit returned success.")}
    catch let failure as WorkError where failure.message=="record unavailable" {}
    try check((first.urls+checkEntry.urls).allSatisfy{LinkedAsset.id(at:$0) != nil && !fm.fileExists(atPath:$0.path)},"partial rollback")
    let failure=try save("Rollback failure",UUID(),[source,page])
    let missingSlot=failure.urls[0].deletingLastPathComponent()
    do {
        let progress=Progress()
        try LinkedAsset.Copy([failure]).commit(progress:progress) {
            try fm.moveItem(at:missingSlot,to:root.appendingPathComponent("Moved during finalization"))
            progress.cancel()
            throw FileOperationCancelled()
        }
        throw WorkError("A failed reversal was suppressed by cancellation.")
    }catch let error as WorkError {
        let recovery=error.message.components(separatedBy:"\n").last ?? ""
        try check(error.message.contains("couldn’t restore every link") && recovery.contains(".collect-") &&
                  fm.fileExists(atPath:recovery+"/.lightpress-link"),"cancellation hid the link recovery location")
        let left=try fm.contentsOfDirectory(atPath:missingSlot.deletingLastPathComponent().path).filter{$0.hasPrefix(".collect-")}
        try check(left==[(recovery as NSString).lastPathComponent],"copies of the restored links stayed in hidden folders")
        try check(!fm.fileExists(atPath:recovery+"/"+failure.urls[0].lastPathComponent) && LinkedAsset.id(at:failure.urls[1]) != nil,
                  "the recovery folder held a copy instead of the link")
    }

    try changed.write(to:source,options:.atomic)
    try check(LinkedAsset.availability(at:b).state == .modified && LinkedAsset.resolved(b)==b,"edited bytes replaced a historical input")
    let edited=try save("Edited",other,[source]),d=edited.urls[0]
    let newVersion=LinkedAsset.original(at:d)
    try check(newVersion?.id==firstOriginal.id && newVersion?.version != firstOriginal.version,"edited original lost its version history")
    let stale:Void?=try? copy.commit(progress:Progress())
    try check(stale==nil && LinkedAsset.id(at:a) != nil && !fm.fileExists(atPath:a.path),"a copy included changed files")
    let located=replacement.appendingPathComponent(source.lastPathComponent)
    try changed.write(to:located)
    let refused:Void?=try? LinkedAsset.reconnect(a,to:located,expectedDigest:files[0].digest)
    try check(refused==nil && LinkedAsset.availability(at:b).state == .modified,"same-named replacement was accepted")
    try original.write(to:located)
    let repairLog=TaskJournal("Repair links")
    try LinkedAsset.repair([(a,located,files[0].digest)],journal:repairLog)
    try check(repairLog.view().tail.contains("Checking replacement 1 of 1") && repairLog.view().phase=="Saving the verified links",
              "file repair skipped verification or publication feedback")
    try check([a,b,c].allSatisfy{LinkedAsset.resolved($0).resolvingSymlinksInPath().path==located.resolvingSymlinksInPath().path} && LinkedAsset.resolved(d).resolvingSymlinksInPath().path==source.resolvingSymlinksInPath().path,"shared repair crossed version boundaries")

    var open=try OpenWork.package(firstFolder)
    try LinkedAsset.Copy([first,checkEntry]).commit(progress:Progress())
    try check(open.refreshLinkedFiles()==Set(files.map(\.id)) && open.linkSlots.isEmpty && open.problems.isEmpty,"an open inspection kept a link after collection")
    try check(try open.url(files[0]).standardizedFileURL.path==a.standardizedFileURL.path && OpenWork.stream(open.url(files[0])).digest==files[0].digest,"inspection did not switch to the owned copy")
    let after=try OpenWork.package(firstFolder)
    let repeated=try LinkedAsset.Copy([first,checkEntry])
    try check(repeated.parts.isEmpty && repeated.bytes==0 && after.linkSlots.isEmpty && after.record.files==files,"collection changed the record or was not idempotent")
    try check(LinkedAsset.resolved(b).resolvingSymlinksInPath().path==located.resolvingSymlinksInPath().path && LinkedAsset.availability(at:a).state == .stored,"copy altered another project's links")
    let attrs=try fm.attributesOfItem(atPath:a.path),related=try fm.attributesOfItem(atPath:c.path)
    try check((attrs[.systemFileNumber] as? NSNumber)==(related[.systemFileNumber] as? NSNumber),"check saved an extra payload")
    try check(ImportRemoval.containsOnlyMembers(firstFolder,of:after.record),"ordinary package no longer removable")
    var partial=after.record;partial.files.removeFirst()
    try check(!ImportRemoval.containsOnlyMembers(firstFolder,of:partial),"Trash would include an earlier retained file")
    let revision=WorkFile(id:UUID(),path:"Profile.icc")
    var build=WorkRecord(name:"Build",files:[revision],project:other)
    build.buildInputs[revision.id.uuidString]=files[0].id
    let buildFolder=root.appendingPathComponent(UUID().uuidString+".lightpresswork")
    func blocked()->[String] {
        ImportRemoval.dependencies(removing:first.urls,from:[],packages:[(firstFolder,after.record),(buildFolder,build)])
    }
    try check(blocked()==["Build"],"removal would orphan a build input")
    build.files+=files
    try check(blocked().isEmpty,"a self-contained build blocked removal of another occurrence")
    var history=ProfileProject(id:other)
    history.revisions=[ProjectRevision(id:UUID(),name:revision.name,added:Date(),originalReadings:files[0])]
    try check(!ImportRemoval.dependencies(removing:[a],from:[(history,firstFolder)],packages:[]).isEmpty,"removal would discard original reading evidence")
    try fm.removeItem(at:located)
    try check(LinkedAsset.availability(at:b).canLocate && (try? Data(contentsOf:a))==original,"an independent copy depended on the original")
    try original.write(to:located)
    let mixed=try save("Mixed",project,[located,page],same:files,copying:[files[1].id])
    try check(LinkedAsset.id(at:mixed.urls[1])==nil && LinkedAsset.id(at:mixed.urls[0]) != nil,"temporary output was linked")
    print("Verified shared originals, version checks, offline protection, relinking, rollback and independent project copies.")
    try verifyTargetFolderLinks(root.appendingPathComponent("Target folders"))
    try verifyVolumeFallbacks(root.appendingPathComponent("Volumes"))
    try verifyOriginalStates(root.appendingPathComponent("Original states"))
}

/// Stand in for exFAT, which has neither an atomic folder swap nor hard links
private func verifyVolumeFallbacks(_ root:URL)throws {
    let fm=FileManager.default,folder=root.appendingPathComponent("Folder"),stage=root.appendingPathComponent("Stage")
    func check(_ result:Bool,_ reason:String)throws {if !result{throw WorkError("Volume fallback · "+reason)}}
    func fails(_ code:Int32)->(String,String)->Int32 {{_,_ in errno=code;return -1}}
    func reset()throws {
        try? fm.removeItem(at:root)
        for (url,text) in [(folder,"link"),(stage,"copy")] {
            try fm.createDirectory(at:url,withIntermediateDirectories:true)
            try Data(text.utf8).write(to:url.appendingPathComponent("Item"))
        }
    }
    func text(_ url:URL)->String? {try? String(contentsOf:url.appendingPathComponent("Item"),encoding:.utf8)}
    func names()throws->[String] {try fm.contentsOfDirectory(atPath:root.path).sorted()}
    try reset()
    try LinkedAsset.exchange(folder,with:stage,atomically:fails(ENOTSUP))
    try check(text(folder)=="copy" && text(stage)=="link" && names()==["Folder","Stage"],"the folders did not trade places")
    try LinkedAsset.exchange(folder,with:stage)
    try check(text(folder)=="link" && text(stage)=="copy","the atomic swap did not trade places")
    try check((try? LinkedAsset.exchange(folder,with:stage,atomically:fails(EPERM)))==nil && text(folder)=="link" && names()==["Folder","Stage"],
              "a refused swap was attempted another way")
    try fm.removeItem(at:stage)
    try check((try? LinkedAsset.exchange(folder,with:stage,atomically:fails(ENOTSUP)))==nil && text(folder)=="link" && names()==["Folder"],
              "a swap that failed midway did not return the original")
    // The kernel refuses a hard link to a locked file, as exFAT does for every file
    let source=folder.appendingPathComponent("Item"),copy=root.appendingPathComponent("Copy")
    try fm.setAttributes([.immutable:true],ofItemAtPath:source.path)
    defer{for url in [source,copy] {try? fm.setAttributes([.immutable:false],ofItemAtPath:url.path)}}
    try check((try? fm.linkItem(at:source,to:copy))==nil,"the fixture allowed a hard link")
    try LinkedAsset.linkOrCopy(source,to:copy)
    try check(try Data(contentsOf:copy)==Data("link".utf8) && LinkedAsset.Stamp(copy)?.inode != LinkedAsset.Stamp(source)?.inode,"a volume without hard links got no copy")
    print("Verified folder swaps and copies on volumes without atomic swaps or hard links.")
}

private func verifyOriginalStates(_ root:URL)throws {
    let fm=FileManager.default,owner=root.appendingPathComponent("Owner"),trash=owner.appendingPathComponent(".Trash")
    func check(_ result:Bool,_ reason:String)throws {if !result{throw WorkError("Original states · "+reason)}}
    try fm.createDirectory(at:trash,withIntermediateDirectories:true)
    let source=owner.appendingPathComponent("Scan.ti3"),bytes=Data("scan".utf8)
    try bytes.write(to:source)
    let digest=try OpenWork.stream(source).digest,project=UUID()
    func link(_ name:String)throws->URL {
        let file=WorkFile(id:UUID(),path:"Scan.ti3",digest:digest),slot=OpenWork.ownedMember(file,root.appendingPathComponent(name))
        try LinkedAsset.install(source,id:file.id,digest:digest,at:slot)
        return slot
    }
    let slot=try link("Links")
    func badge()->ImportFileAvailability.State {LinkedAsset.availability(at:slot,deferHash:true).state}
    // Changing the date starts a background checksum. Running out of file handles before it opens the file makes only that check fail.
    var date=1000.0
    func failCheck()throws {
        var limit=rlimit()
        guard getrlimit(RLIMIT_NOFILE,&limit)==0 else{throw WorkError("Couldn’t read the file handle limit.")}
        var exhausted=limit
        exhausted.rlim_cur=3
        for _ in 0..<200 {
            date+=1
            try fm.setAttributes([.modificationDate:Date(timeIntervalSince1970:date)],ofItemAtPath:source.path)
            _=badge()
            setrlimit(RLIMIT_NOFILE,&exhausted)
            usleep(20_000)
            setrlimit(RLIMIT_NOFILE,&limit)
            if badge() == .unavailable {return}
        }
        throw WorkError("Original states · the fixture did not fail a background check")
    }
    try failCheck()
    var updates=0
    let observation=FileAvailabilityObservation{updates+=1}
    try withExtendedLifetime(observation) {
        NotificationCenter.default.post(name:LinkedAsset.didRelocate,object:nil)
        try check(updates==1 && badge() == .unavailable,"a finished check restarted itself")
        NotificationCenter.default.post(name:NSApplication.didBecomeActiveNotification,object:nil)
        try check(updates==2 && badge() == .checking,"returning to the app did not retry a failed check")
    }
    let deadline=Date().addingTimeInterval(10)
    while badge() == .checking,Date()<deadline {usleep(2000)}
    try check(badge() == .linked,"a retried check did not recover")
    try failCheck()
    try check(LinkedAsset.availability(at:slot).state == .linked && badge() == .linked,"opening a recovered original kept an earlier failure")

    let discarded=trash.appendingPathComponent("Scan.ti3")
    try fm.moveItem(at:source,to:discarded)
    let state=LinkedAsset.availability(at:slot)
    try check(state.state == .trashed && state.title=="In Trash" && state.canLocate && state.symbol=="exclamationmark.triangle.fill","an original in the Trash showed no warning")
    try check(LinkedAsset.resolved(slot).isSameLocation(as:discarded),"open work lost an original that is still in the Trash")
    let entry=ImportedFileEntry(source:.project,project:project,name:"Scan.ti3",location:"Paper",kind:"Readings",urls:[slot])
    try LinkedAsset.Copy([entry]).commit(progress:Progress())
    try check(try Data(contentsOf:slot)==bytes && LinkedAsset.availability(at:slot).state == .stored,"an original could not be rescued from the Trash")

    let target=owner.appendingPathComponent("Target"),thrown=trash.appendingPathComponent("Target")
    try fm.createDirectory(at:target,withIntermediateDirectories:true)
    try Data("chart".utf8).write(to:target.appendingPathComponent("Chart.ti2"))
    var linked=ProfileProject(id:project);linked.targets=[target]
    LinkedTargetFolders.remember(linked)
    defer{LinkedTargetFolders.forget(project)}
    try fm.moveItem(at:target,to:thrown)
    try check(LinkedTargetFolders.location(of:target,project:project).isSameLocation(as:target) &&
              LinkedTargetFolders.availability(target,project:project,in:nil,volumes:nil).state == .missing,"a target folder in the Trash stayed in use")
    try fm.copyItem(at:thrown,to:target)
    LinkedTargetFolders.resolve(&linked)
    try check(linked.targets.count==1 && linked.targets[0].isSameLocation(as:target),"a backup at the original location was ignored")
    try fm.removeItem(at:target)
    let returned=owner.appendingPathComponent("Returned")
    try fm.moveItem(at:thrown,to:returned)
    try check(LinkedTargetFolders.location(of:target,project:project).isSameLocation(as:returned),"a target folder taken out of the Trash was not found")

    let real=owner.appendingPathComponent("Profiles"),alias=root.appendingPathComponent("Alias")
    try fm.createDirectory(at:real,withIntermediateDirectories:true)
    try fm.createSymbolicLink(at:alias,withDestinationURL:real)
    for name in ["Paper.icc","Other.icc"] {try Data(name.utf8).write(to:real.appendingPathComponent(name))}
    let icc=WorkFile(id:UUID(),path:"Paper.icc"),iccSlot=OpenWork.ownedMember(icc,root.appendingPathComponent("Links"))
    try LinkedAsset.install(real.appendingPathComponent("Paper.icc"),id:icc.id,digest:nil,at:iccSlot)
    let row=ImportedFileEntry(source:.library(root),project:nil,name:"Paper.icc",location:"Unassigned imports",kind:"ICC profile",urls:[iccSlot])
    let opened=["Paper.icc","Other.icc"].map(alias.appendingPathComponent)
    try check(Explorer.unlisted(opened,in:[row])==[opened[1]],"a profile opened through a link was listed twice")
    print("Verified originals and target folders in the Trash, retried file checks and profiles opened through a link.")
}

private func verifyTargetFolderLinks(_ root:URL)throws {
    let fm=FileManager.default,owner=root.appendingPathComponent("Owner"),folder=owner.appendingPathComponent("Target")
    let moved=owner.appendingPathComponent("Renamed"),replacement=root.appendingPathComponent("Replacement")
    try fm.createDirectory(at:folder,withIntermediateDirectories:true)
    for name in ["Chart.ti2","Chart.tif","patch-roles.csv"] {
        try Data(name.utf8).write(to:folder.appendingPathComponent(name))
    }
    let hashes=try BundlePublication.manifest(folder).map{$0.value+"  "+$0.key}.joined(separator:"\n")
    try Data(hashes.utf8).write(to:folder.appendingPathComponent("SHA256SUMS"))
    var a=ProfileProject(id:UUID()),b=ProfileProject(id:UUID())
    a.targets=[folder];b.targets=[folder]
    LinkedTargetFolders.remember(a);LinkedTargetFolders.remember(b)
    func entry(_ project:ProfileProject)->ImportedFileEntry {
        ImportedFileEntry(source:.targetFolder,project:project.id,name:"Target",location:"Studio",kind:"Target folder",urls:project.targets)
    }
    let titles=[a.id:"Metallic",b.id:"Baryta"]
    LinkedAsset.index([entry(a),entry(b)],projectNames:titles,unavailable:[])
    guard LinkedAsset.projects(using:folder)==["Baryta","Metallic"],
          LinkedAsset.blockingUses(of:[owner],excluding:a.id)==["Baryta"] else{throw WorkError("A duplicate lost its shared target folder.")}
    try fm.moveItem(at:folder,to:moved)
    LinkedTargetFolders.resolve(&a)
    LinkedAsset.index([entry(a)],projectNames:titles,unavailable:[b.id])
    guard a.targets.first?.resolvingSymlinksInPath().path==moved.resolvingSymlinksInPath().path else{throw WorkError("The folder bookmark did not follow a rename.")}
    try fm.createDirectory(at:folder,withIntermediateDirectories:false)
    try Data("other chart".utf8).write(to:folder.appendingPathComponent("Chart.ti2"))
    let next=try OpenWork.stream(folder.appendingPathComponent("Chart.ti2")).digest
    try Data((next+"  Chart.ti2\n").utf8).write(to:folder.appendingPathComponent("SHA256SUMS"))
    var pair=a
    pair.targets.append(folder)
    let metadata=owner.appendingPathComponent("project.json")
    try pair.nativeRecord(in:owner).write(to:metadata)
    LinkedTargetFolders.remember(pair)
    LinkedTargetFolders.resolve(&pair)
    let locations=pair.targets.map{$0.resolvingSymlinksInPath().path}
    guard locations==[moved,folder].map({$0.resolvingSymlinksInPath().path}),
          try LinkedTargetFolders.targetFiles(folder,project:a.id)["Chart.ti2"]==next,
          try LinkedTargetFolders.targetFiles(moved,project:a.id)["Chart.ti2"] != next else{
        throw WorkError("A new target in a vacated folder displaced the earlier revision.")
    }
    let library=root.appendingPathComponent("Copies"),exports=root.appendingPathComponent("Exports")
    for dir in [library,exports] {try fm.createDirectory(at:dir,withIntermediateDirectories:true)}
    let native=library.appendingPathComponent("Native"),portable=library.appendingPathComponent("Portable")
    _=try ProjectFolderExport.restoreNative(owner,to:native)
    let backup=try ProjectFolderExport(source:owner,name:pair.title,imports:[],targets:pair.targets,revisions:[]){targets,_ in
        var saved=pair;saved.targets=targets
        return try JSONEncoder().encode(saved)
    }.write(in:exports)
    _=try ProjectFolderExport.restore(backup,in:library,projectDirectory:portable)
    let expected=try pair.targets.map{try OpenWork.stream($0.appendingPathComponent("Chart.ti2")).digest}
    for root in [native,portable] {
        let copy=try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:root.appendingPathComponent("project.json")))
        guard try copy.targets.map({try OpenWork.stream($0.appendingPathComponent("Chart.ti2")).digest})==expected else{
            throw WorkError("Copying two revisions lost the target saved under a reused name.")
        }
    }
    pair.targets.removeLast()
    LinkedTargetFolders.remember(pair)
    try Data("replacement".utf8).write(to:folder.appendingPathComponent("Chart.ti2"))
    let third=try OpenWork.stream(folder.appendingPathComponent("Chart.ti2")).digest
    try Data((third+"  Chart.ti2\n").utf8).write(to:folder.appendingPathComponent("SHA256SUMS"))
    pair.targets.append(folder)
    LinkedTargetFolders.remember(pair)
    guard try LinkedTargetFolders.targetFiles(folder,project:a.id)["Chart.ti2"]==third else{
        throw WorkError("A removed target kept the next revision’s bookmark.")
    }
    guard LinkedAsset.blockingUses(of:[moved],excluding:a.id)==["Baryta"] else{throw WorkError("A folder rename lost its offline dependent.")}
    let member=WorkFile(id:UUID(),path:"Chart.ti2"),slot=OpenWork.ownedMember(member,root)
    try LinkedAsset.install(moved.appendingPathComponent(member.name),id:member.id,digest:nil,at:slot)
    try fm.copyItem(at:moved,to:replacement)
    try fm.removeItem(at:moved)
    let page=replacement.appendingPathComponent("Chart.tif")
    try Data("other page".utf8).write(to:page)
    let rejected:Void?=try? LinkedTargetFolders.reconnect(moved,project:a.id,to:replacement)
    guard rejected==nil,LinkedAsset.availability(at:slot).isUnavailable else{throw WorkError("A changed page replaced a shared target.")}
    try Data("Chart.tif".utf8).write(to:page)
    let folderLog=TaskJournal("Relink folder")
    try LinkedTargetFolders.reconnect(moved,project:a.id,to:replacement,journal:folderLog)
    guard folderLog.view().tail.contains("Checking target file 1 of "),folderLog.view().phase=="Reconnecting the verified target folder" else{
        throw WorkError("Target repair lost the checked file count or the final relinking phase.")
    }
    LinkedTargetFolders.resolve(&a);LinkedTargetFolders.resolve(&b)
    try LinkedTargetFolders.verify(a)
    guard a.targets.first?.resolvingSymlinksInPath().path==replacement.resolvingSymlinksInPath().path,a.targets==b.targets,
          LinkedAsset.resolved(slot).resolvingSymlinksInPath().path==replacement.resolvingSymlinksInPath().appendingPathComponent(member.name).path else{throw WorkError("Target repair missed a project or a linked reference.")}
    print("Verified shared target folders, folder renames, offline dependents and verified repair of references and printable pages.")
}
