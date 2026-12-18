import Foundation

func verifyLinkedFileStorage(in root:URL)throws {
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
    catch where canceled.isCancelled && !fm.fileExists(atPath:a.path) {}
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
    }

    try changed.write(to:source,options:.atomic)
    try check(LinkedAsset.availability(at:b).state == .modified && LinkedAsset.resolved(b)==b,"edited bytes replaced a historical input")
    let edited=try save("Edited",other,[source]),d=edited.urls[0]
    let newVersion=LinkedAsset.original(at:d)
    try check(newVersion?.id==firstOriginal.id && newVersion?.version != firstOriginal.version,"edited original lost its version history")
    do {try copy.commit(progress:Progress());throw WorkError("Copy included changed files.")}
    catch where LinkedAsset.id(at:a) != nil && !fm.fileExists(atPath:a.path) {}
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
