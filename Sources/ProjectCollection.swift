import Foundation

/// Collect only recorded inputs because adjacent files can belong to other projects
struct ProjectCollection {
    private struct Member {
        let source:URL,path:String,digest:String
    }
    private struct Transfer {
        let source:URL,destination:URL,files:[Member]
    }
    private struct Legacy {
        let manifest:URL,original:Data,empty:Data
    }
    private let links:LinkedAsset.Copy,folder:URL,record:Data
    private let transfers:[Transfer],legacy:[Legacy]
    let project:ProfileProject,bytes:Int64,count:Int
    var names:[String] {links.parts.map{$0.source.path}+transfers.map{$0.source.path}}

    init(_ current:ProfileProject,folder:URL,legacy shared:URL)throws {
        let fm=FileManager.default,metadata=folder.appendingPathComponent("project.json")
        self.folder=folder
        guard ProjectFolderExport.regularMember(metadata,in:folder) else{throw WorkError("Restore the project record before collecting files.")}
        record=try Data(contentsOf:metadata)
        var saved=try ProjectRecordIssue.decode(record,matching:current.id),original=current
        LinkedTargetFolders.resolve(&saved)
        LinkedTargetFolders.resolve(&original)
        guard saved==original else{throw WorkError("The project changed. Review its files again.")}
        var updated=original,copies=[Transfer](),retirements=[Legacy]()
        let root=folder.resolvingSymlinksInPath().standardizedFileURL.path+"/"
        func local(_ url:URL)->Bool {url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root)}
        func destination(_ source:URL,category:String)throws->URL {
            let parent=folder.appendingPathComponent(category)
            guard parent.resolvedPath==folder.resolvedPath+"/"+category else{throw WorkError("Choose a project folder without redirected subfolders.")}
            var dest=parent.appendingPathComponent(source.lastPathComponent),number=1
            while fm.fileExists(atPath:dest.path) || copies.contains(where:{$0.destination.path.caseInsensitiveCompare(dest.path) == .orderedSame}) {
                guard source.pathExtension != "lightpresswork" else{throw WorkError("A saved import already uses “"+source.lastPathComponent+"”. Check both copies before collecting.")}
                number+=1;dest=parent.appendingPathComponent(String(number)+" – "+source.lastPathComponent)
            }
            return dest
        }
        updated.targets=try original.targets.map{source in
            let path=source.resolvingSymlinksInPath().path
            guard !root.hasPrefix(path+"/") else{throw WorkError("The source folder contains the project. Choose a separate target folder.")}
            let attributes=try source.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            guard attributes.isDirectory==true,attributes.isSymbolicLink==false else{throw WorkError("Locate the target folder “"+source.lastPathComponent+"”.")}
            let inventory=try LinkedTargetFolders.targetFiles(source,project:original.id)
            guard !inventory.isEmpty else{throw WorkError("Locate the original files for “"+source.lastPathComponent+"”.")}
            if local(source) {return source}
            if let prior=copies.first(where:{$0.source.resolvingSymlinksInPath().path==path}) {return prior.destination}
            let dest=try destination(source,category:"Targets")
            let files=inventory.map{Member(source:source.appendingPathComponent($0.key),path:$0.key,digest:$0.value)}
            copies.append(Transfer(source:source,destination:dest,files:files))
            return dest
        }
        for (url,identity) in try TargetPreset.generatorsToCollect(for:original.targets,from:folder,to:folder) {
            let dest=try destination(url,category:"Referenced files")
            copies.append(Transfer(source:url,destination:dest,files:[Member(source:url,path:"",digest:identity.sha256)]))
        }
        try updated.identifyDesignFiles(in:folder)
        let design=updated
        try updated.mapDesignFiles{path in
            let url=URL(fileURLWithPath:path)
            guard ProjectFolderExport.regularMember(url,in:url.deletingLastPathComponent()),let identity=design.designIdentity(for:path) else{
                throw WorkError("Locate “"+url.lastPathComponent+"” in Patch Design before collecting.")
            }
            if local(url) {return path}
            for transfer in copies {
                if let member=transfer.files.first(where:{$0.source.resolvingSymlinksInPath().path==url.resolvingSymlinksInPath().path}) {
                    return member.path.isEmpty ? transfer.destination.path:transfer.destination.appendingPathComponent(member.path).path
                }
            }
            let dest=try destination(url,category:"Referenced files")
            copies.append(Transfer(source:url,destination:dest,files:[Member(source:url,path:"",digest:identity.sha256)]))
            return dest.path
        }

        // Filtering out a damaged legacy record could make a project appear to have no files to collect
        var packages=[URL](),unreadable=[String]()
        for base in ProjectFolders.packages(in:folder)+[shared] where fm.fileExists(atPath:base.path) {
            let children:[URL]
            do {children=try fm.contentsOfDirectory(at:base,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)}
            catch {unreadable.append(failureDetail(error,at:base));continue}
            for package in children where package.pathExtension=="lightpresswork" {
                let manifest=package.appendingPathComponent("work.json")
                guard ProjectFolderExport.regularMember(manifest,in:base==shared ? shared:folder) else{
                    unreadable.append("Missing or redirected import record at "+manifest.path);continue
                }
                let work:WorkRecord
                do {work=try WorkRecord.read(at:manifest)}
                catch {unreadable.append(failureDetail(error));continue}
                if work.files.isEmpty || base==shared && work.project != original.id {continue}
                packages.append(package.resolvingSymlinksInPath())
            }
        }
        guard unreadable.isEmpty else{
            throw WorkError("The file inventory for “"+current.title+"” is incomplete. Check these locations before collecting files.\n\n"+unreadable.sorted().joined(separator:"\n\n"))
        }
        for revision in original.revisions where revision.keptWork==nil {
            let file=folder.appendingPathComponent("Revisions/"+revision.id.uuidString+"/"+revision.name)
            guard ProjectFolderExport.regularMember(file,in:folder) else{
                throw WorkError("The file inventory is incomplete. Restore the saved profile at “"+file.path+"”.")
            }
            try revision.verifyImport(OpenWork.stream(file).digest)
        }
        var external=[URL](),digests=[URL:String]()
        func include(_ file:WorkFile,in owner:URL)throws {
            let input=try ProjectFolderExport.input(file,in:owner)
            if owner==folder,try OpenWork.stream(input).digest != file.digest {throw WorkError("Locate the original “"+file.name+"” before collecting.")}
            if !local(input) {
                let slot=OpenWork.ownedMember(file,owner)
                external.append(slot);digests[slot]=file.digest
            }
        }
        for file in ProjectFolderExport.directFiles(original) {try include(file,in:folder)}
        var imports=[(URL,WorkRecord)]()
        for package in packages {
            let manifest=package.appendingPathComponent("work.json")
            guard ProjectFolderExport.regularMember(manifest,in:package) else{throw WorkError("Restore the import record in “"+package.lastPathComponent+"”.")}
            let data=try Data(contentsOf:manifest),work=try OpenWork.package(package)
            guard work.record.project==original.id,!work.record.files.isEmpty,work.problems.isEmpty,
                  try Data(contentsOf:manifest)==data else{throw WorkError("Check the files in “"+package.path+"” before collecting.")}
            imports.append((package,work.record))
            if local(package) {
                for file in work.record.files {try include(file,in:package)}
                continue
            }
            // Keep old files for possible links from other projects and the package ID for saved revisions
            let dest=try destination(package,category:ProjectFolders.category(work.record))
            var members=[Member(source:manifest,path:"work.json",digest:try OpenWork.stream(manifest).digest)]
            for file in work.record.files {
                let source=try ProjectFolderExport.input(file,in:package)
                let path="Files/"+file.id.uuidString+"/"
                if local(source) {
                    // A legacy link into this project can still use its original grant
                    for name in [".lightpress-link",".lightpress-original"] {
                        let marker=package.appendingPathComponent(path+name)
                        if name==".lightpress-original",!fm.fileExists(atPath:marker.path) {continue}
                        guard ProjectFolderExport.regularMember(marker,in:package) else{throw WorkError("Locate “"+file.name+"” before collecting files.")}
                        members.append(Member(source:marker,path:path+name,digest:try OpenWork.stream(marker).digest))
                    }
                    continue
                }
                guard let hash=file.digest else{throw WorkError("Check the checksum on “"+file.name+"”.")}
                members.append(Member(source:source,path:path+file.name,digest:hash))
            }
            copies.append(Transfer(source:package,destination:dest,files:members))
            let empty=WorkRecord(name:work.record.name,project:original.id)
            retirements.append(Legacy(manifest:manifest,original:data,empty:try JSONEncoder().encode(empty)))
        }
        try ProjectFolders.requireRevisionPackages(original,in:folder,legacy:shared,records:imports)
        let row=ImportedFileEntry(source:.project,project:original.id,name:original.title,location:folder.path,kind:"Files",urls:external,digests:digests)
        links=try LinkedAsset.Copy([row])
        var sizes=[String:Int64]()
        for part in links.parts {sizes[part.source.path]=max(sizes[part.source.path] ?? 0,part.size)}
        for member in copies.flatMap(\.files) {
            let path=member.source.resolvingSymlinksInPath().path
            guard let stamp=LinkedAsset.Stamp(member.source) else{throw WorkError("Locate “"+member.source.lastPathComponent+"” and try again.")}
            sizes[path]=Int64(stamp.size)
        }
        project=updated;transfers=copies;legacy=retirements;bytes=sizes.values.reduce(0,+);count=sizes.count
        if let space=ProjectFolderExport.availableSpace(in:folder),space<bytes {
            throw WorkError("Free up "+ByteCountFormatter.string(fromByteCount:bytes-space,countStyle:.file)+" in the project folder and try again.")
        }
    }

    func commit(progress:Progress,journal:TaskJournal?=nil,writeRecord:(Data,URL)throws->Void={try $0.write(to:$1,options:.atomic)})throws {
        let fm=FileManager.default,stage=folder.appendingPathComponent(".collect-"+UUID().uuidString)
        try check(progress)
        if !transfers.isEmpty {try fm.createDirectory(at:stage,withIntermediateDirectories:false)}
        do {try collect(in:stage,progress:progress,journal:journal,writeRecord:writeRecord)}
        catch {
            if transfers.isEmpty {throw error}
            try BundlePublication.discardStage(stage,after:error)
        }
        if !transfers.isEmpty {_=rmdir(stage.path)}
    }

    private func collect(in stage:URL,progress:Progress,journal:TaskJournal?,writeRecord:(Data,URL)throws->Void)throws {
        let fm=FileManager.default
        let metadata=folder.appendingPathComponent("project.json")
        var moved=[Transfer](),staged=[String:URL](),retired=[Legacy]()
        progress.totalUnitCount=Int64(transfers.reduce(links.parts.count){$0+$1.files.count})
        for (i,item) in transfers.enumerated() {
            let target=stage.appendingPathComponent(String(i))
            for member in item.files {
                try check(progress)
                journal?.phase("Collecting file \(progress.completedUnitCount+1) of \(progress.totalUnitCount)")
                let file=member.path.isEmpty ? target:target.appendingPathComponent(member.path)
                let source=member.source.resolvingSymlinksInPath().path
                if let prior=staged[source] {
                    try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
                    try LinkedAsset.linkOrCopy(prior,to:file)
                }else{
                    guard ProjectFolderExport.regularMember(member.source,in:member.source.deletingLastPathComponent()) else{
                        throw WorkError("Locate “"+member.source.lastPathComponent+"” and try again.")
                    }
                    try ProjectFolderExport.copyTree(member.source,to:file)
                    staged[source]=file
                }
                journal?.phase("Verifying file \(progress.completedUnitCount+1) of \(progress.totalUnitCount)")
                guard ProjectFolderExport.regularMember(file,in:stage),try OpenWork.stream(file,progress:progress).digest==member.digest else{
                    throw WorkError("“"+member.source.lastPathComponent+"” changed during the copy. Try again.")
                }
                if member.path != "work.json" {try fm.setAttributes([.posixPermissions:0o444],ofItemAtPath:file.path)}
                progress.completedUnitCount+=1
            }
            if item.destination.pathExtension=="lightpresswork",try !OpenWork.package(target).problems.isEmpty {
                throw WorkError("Check the links in “"+item.destination.lastPathComponent+"” and try again.")
            }
        }
        try links.commit(progress:progress,reusing:staged,journal:journal) {
            try check(progress)
            journal?.phase("Checking the project record")
            guard try Data(contentsOf:metadata)==record else{throw WorkError("The project changed during the copy. Review its files again.")}
            do{
                for (i,item) in transfers.enumerated(){
                    try check(progress)
                    journal?.phase("Saving item \(i+1) of \(transfers.count)")
                    try fm.createDirectory(at:item.destination.deletingLastPathComponent(),withIntermediateDirectories:true)
                    try fm.moveItem(at:stage.appendingPathComponent(String(i)),to:item.destination)
                    moved.append(item)
                }
                let missing=try TargetPreset.missingGeneratorInputs(for:project.targets,in:folder)
                if !missing.isEmpty {throw ProjectImportPlan.MissingInputs(files:missing)}
                for (index,old) in legacy.enumerated() {
                    try check(progress)
                    journal?.phase("Updating import \(index+1) of \(legacy.count)")
                    guard try Data(contentsOf:old.manifest)==old.original else{throw WorkError("A saved import changed. Review the project files again.")}
                    try writeRecord(old.empty,old.manifest)
                    retired.append(old)
                }
                try check(progress)
                if !moved.isEmpty {
                    journal?.phase("Saving the project record")
                    try writeRecord(project.nativeRecord(in:folder),metadata)
                }
            }catch{
                journal?.phase("Restoring the previous project files")
                var keep=Set<String>(),recovery=[String]()
                for old in retired.reversed() {
                    do {
                        guard try Data(contentsOf:old.manifest)==old.empty else{throw WorkError("The import changed.")}
                        try writeRecord(old.original,old.manifest)
                    }catch{
                        keep.insert(old.manifest.deletingLastPathComponent().path)
                        recovery.append(old.manifest.path+" · "+failureDetail(error))
                    }
                }
                for item in moved.reversed() {
                    let url=item.destination
                    if keep.contains(item.source.path) {recovery.append("Retained copy · "+url.path);continue}
                    do {
                        if item.files.count==1,item.files.first?.path=="" {
                            guard try OpenWork.stream(url).digest==item.files.first?.digest else{throw WorkError("The copy changed.")}
                        }else{
                            var expected=[String:String]()
                            for file in item.files {
                                expected[file.path]=file.digest
                                var parent=(file.path as NSString).deletingLastPathComponent
                                while !parent.isEmpty {
                                    expected[parent]="/";parent=(parent as NSString).deletingLastPathComponent
                                }
                            }
                            guard try BundlePublication.manifest(url)==expected else{throw WorkError("The folder changed.")}
                        }
                        try fm.removeItem(at:url)
                    }catch{recovery.append(url.path+" · "+failureDetail(error))}
                }
                if !recovery.isEmpty {
                    throw WorkError(failureDetail(error)+"\nReview these locations to recover files that Lightpress couldn’t restore automatically.\n"+recovery.joined(separator:"\n"))
                }
                throw error
            }
        }
        LinkedTargetFolders.remember(project)
    }
    private func check(_ progress:Progress)throws{
        if progress.isCancelled {throw FileOperationCancelled()}
    }
}
