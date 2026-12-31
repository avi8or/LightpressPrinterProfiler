import Foundation
import Darwin

extension ProfileProject {
    // Measure, Build and Validate can change the selection without reassigning readings
    func retainsMergeUndo(from saved:Self)->Bool {
        var copy=self
        copy.modified=saved.modified;copy.resumeTool=saved.resumeTool
        copy.activeTarget=saved.activeTarget
        copy.activeChartID=saved.activeChartID;copy.activeGeneratedReference=saved.activeGeneratedReference
        copy.measurementSelection=saved.measurementSelection;copy.toolInputs=saved.toolInputs
        copy.validationProfileID=saved.validationProfileID
        return copy==saved
    }
}

/// Undo owns the manifests from this Add to Project operation. Other files may change independently.
struct ProjectMergeFiles {
    struct Conflict:LocalizedError {
        let file:URL
        var errorDescription:String? {"“"+file.lastPathComponent+"” changed after the copy began. Lightpress kept the later version at "+file.path+"."}
    }
    let folder:URL
    // A nil digest marks a directory the merge created, removable only while empty
    private(set) var added=[(url:URL,digest:String?)]()
    private(set) var verified=0
    private var records=[(url:URL,before:Data,after:Data)]()
    init(folder:URL){self.folder=folder}

    // Keep a second direct chart in a package to preserve both charts’ TI2 and session IDs
    static func stageChart(_ chart:ProjectChart,companions:[WorkFile],from source:URL,in stage:URL,for project:ProfileProject)throws->String {
        let files=[chart.target]+companions+chart.sessions.map(\.file)
        guard Set(chart.target.dependencies ?? []).isSubset(of:companions.map(\.id)) else{
            throw WorkError("Restore the missing attachments for "+chart.target.name+" before adding Current Work.")
        }
        var work=OpenWork(record:WorkRecord(name:chart.target.name,files:files,project:project.id,projectName:project.title))
        for (index,file) in files.enumerated() {
            guard work.urls[file.id]==nil else{throw WorkError("The chart has conflicting file IDs. Restore the original project before adding it.")}
            let url=try ProjectFolderExport.input(file,in:source)
            work.urls[file.id]=url
            if file.ext=="ti3",file.readingInfo==nil {
                guard let table=try WorkTable.read(url,indexOnly:true).first,table.sourceDigest==file.digest else{
                    throw WorkError("Restore the original "+file.name+" before adding Current Work.")
                }
                work.record.files[index].readingInfo = .init(table)
            }
        }
        work.depend(chart.target,on:companions)
        let assets=ChartAssets.attachments(for:work.record.files[0],in:files,url:work.url)
        if assets.required || companions.contains(where:{$0.name=="preset.json"}) {
            guard companions.contains(where:{$0.name=="patch-roles.csv"}) else{
                throw WorkError("Restore patch-roles.csv for "+chart.target.name+" before adding Current Work.")
            }
            work.record.requiredRoleTargets=[chart.target.id]
        }
        for session in chart.sessions {
            work.record.targets[session.file.id.uuidString]=chart.target.id.uuidString
            work.preservePatchRoles(for:session.file)
        }
        work.record.retainImportedConditions(in:project)
        let unit=ProjectFolders.category(work.record)+"/"+UUID().uuidString+".lightpresswork"
        let package=stage.appendingPathComponent(unit),copy=package.deletingLastPathComponent().appendingPathComponent(".copy-"+UUID().uuidString)
        try work.keep(to:package,staging:copy,progress:Progress(totalUnitCount:Int64(files.count)))
        let saved=try OpenWork.package(package)
        guard saved.problems.isEmpty,saved.record.files==work.record.files,saved.record.targets==work.record.targets else{
            throw WorkError("Lightpress could not verify the copy of "+chart.target.name+".")
        }
        return unit
    }

    private(set) var changedProof=false
    struct ProofTransfer {
        fileprivate enum Destination:Equatable {case absent,empty,pristine(Data)}
        fileprivate let staged:URL,destination:Destination
    }
    private static func proofDestination(_ project:URL)->ProofTransfer.Destination? {
        let fm=FileManager.default,dir=ProofScopeArchive.folder(project)
        guard (try? fm.destinationOfSymbolicLink(atPath:dir.path))==nil else{return nil}
        guard fm.fileExists(atPath:dir.path) else{return .absent}
        guard let files=try? fm.contentsOfDirectory(atPath:dir.path).filter({$0 != ".DS_Store"}) else{return nil}
        if files.isEmpty {return .empty}
        let metadata=dir.appendingPathComponent("Workspace.json")
        guard files==["Workspace.json"],!ProofScopeArchive.hasSavedWork(in:project),
              ProjectFolderExport.regularMember(metadata,in:project),let bytes=try? Data(contentsOf:metadata),
              let prior=try? JSONDecoder().decode(ProofScopeArchive.self,from:bytes),
              prior.version==1,prior.sides.count==2,!prior.hasWork else{return nil}
        return .pristine(bytes)
    }
    static func proofConflict(from source:URL,to destination:URL)->Bool {
        ProofScopeArchive.hasSavedWork(in:source) && proofDestination(destination)==nil
    }
    static func stageProof(from source:URL,to destination:URL,staging:URL,keepDestination:Bool)throws->ProofTransfer? {
        guard try ProofScopeArchive.open(source)?.hasWork==true else{return nil}
        guard let state=proofDestination(destination) else{
            guard keepDestination else{throw WorkError("This project already has a proof. Choose which proof to keep before adding Current Work.")}
            return nil
        }
        let original=ProofScopeArchive.folder(source),copy=ProofScopeArchive.folder(staging)
        try ProjectFolderExport.copyTree(original,to:copy)
        guard try ProofScopeArchive.open(staging)?.hasWork==true,
              try BundlePublication.manifest(original)==BundlePublication.manifest(copy) else{throw WorkError("The copied proof differs from the original at "+original.path+". Finish saving the proof and try again.")}
        return ProofTransfer(staged:copy,destination:state)
    }
    mutating func publishProof(_ transfer:ProofTransfer,journal:TaskJournal?=nil)throws {
        let destination=ProofScopeArchive.folder(folder)
        guard Self.proofDestination(folder)==transfer.destination else{throw Conflict(file:destination)}
        if transfer.destination == .absent {
            try publish(transfer.staged,at:destination,journal:journal)
        }else{
            let files=try FileManager.default.contentsOfDirectory(at:transfer.staged,includingPropertiesForKeys:nil)
            for file in files where !["Workspace.json",".DS_Store"].contains(file.lastPathComponent) {
                try publish(file,at:destination.appendingPathComponent(file.lastPathComponent),journal:journal)
            }
            let saved=destination.appendingPathComponent("Workspace.json"),next=transfer.staged.appendingPathComponent("Workspace.json")
            if case .pristine(let original)=transfer.destination {
                try replace(saved,expected:original,with:Data(contentsOf:next))
            }else{try publish(next,at:saved,journal:journal)}
        }
        changedProof=true
    }
    mutating func publish(_ staged:URL,at destination:URL,journal:TaskJournal?=nil)throws {
        let fm=FileManager.default
        let parent=destination.deletingLastPathComponent()
        guard destination.resolvedPath.hasPrefix(folder.resolvedPath+"/"),
              parent.standardizedFileURL.path==folder.standardizedFileURL.path ||
              (try? fm.destinationOfSymbolicLink(atPath:parent.path))==nil else{
            throw WorkError("Choose a local project folder for the copy of "+destination.lastPathComponent+".")
        }
        if !fm.fileExists(atPath:parent.path) {
            try fm.createDirectory(at:parent,withIntermediateDirectories:false)
            added.append((parent,nil))
        }
        var entries=[(url:URL,digest:String?)](),count=verified
        func inventory(_ file:URL,at place:URL)throws {
            let values=try file.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey,.isRegularFileKey])
            guard values.isSymbolicLink != true else{throw WorkError("Cannot move a link into the project at "+place.path+".")}
            if values.isDirectory==true {
                entries.append((place,nil))
                for child in try fm.contentsOfDirectory(at:file,includingPropertiesForKeys:nil){try inventory(child,at:place.appendingPathComponent(child.lastPathComponent))}
            }else{
                guard values.isRegularFile==true else{throw WorkError("Couldn’t copy “"+file.lastPathComponent+"” to "+place.path+". Choose a regular file or folder.")}
                entries.append((place,try OpenWork.stream(file).digest))
                count+=1
                journal?.phase("Staged \(count) \(count==1 ? "file":"files") · "+place.lastPathComponent)
            }
        }
        try inventory(staged,at:destination)
        try fm.moveItem(at:staged,to:destination)
        added+=entries
        for entry in entries {
            guard let digest=entry.digest else{continue}
            guard try OpenWork.stream(entry.url).digest==digest else{throw Conflict(file:entry.url)}
            verified+=1
            journal?.phase("Verified \(verified) of \(count) \(count==1 ? "file":"files") staged · "+entry.url.lastPathComponent)
        }
    }
    private func check(_ file:URL,against expected:Data)throws {
        guard ProjectFolderExport.regularMember(file,in:file.deletingLastPathComponent()),
              try Data(contentsOf:file)==expected else{throw Conflict(file:file)}
    }
    mutating func replace(_ file:URL,expected:Data,with next:Data)throws {
        try check(file,against:expected)
        try next.write(to:file,options:.atomic)
        records.append((file,expected,next))
    }
    func checkRecords()throws {
        for item in records {try check(item.url,against:item.after)}
    }
    mutating func acceptNavigationSave(_ file:URL,data:Data) {
        if let i=records.firstIndex(where:{$0.url==file}) {records[i].after=data}
    }
    func restore(journal:TaskJournal?=nil,_ restoreWork:()throws->Void)throws {
        journal?.phase("Checking for later changes in "+folder.lastPathComponent)
        try checkRecords()
        // Keeping a changed manifest alone would leave references to removed files
        for item in added where ["work.json","Workspace.json","SHA256SUMS"].contains(item.url.lastPathComponent) {
            guard let original=item.digest,ProjectFolderExport.regularMember(item.url,in:folder),
                  (try? OpenWork.stream(item.url).digest)==original else{throw Conflict(file:item.url)}
        }
        var restored=0
        do{
            for item in records {
                journal?.phase("Restoring "+item.url.lastPathComponent)
                try check(item.url,against:item.after)
                try item.before.write(to:item.url,options:.atomic)
                restored+=1
            }
            try restoreWork()
        }catch{
            let failure=error
            journal?.phase("Undo stopped · restoring the merged records")
            var issues=[String]()
            for item in records.prefix(restored).reversed() {
                do{
                    try check(item.url,against:item.before)
                    try item.after.write(to:item.url,options:.atomic)
                }catch{issues.append(item.url.path+" — "+failureDetail(error))}
            }
            if !issues.isEmpty {throw WorkError(failureDetail(failure)+"\nReview these records before retrying.\n"+issues.joined(separator:"\n"))}
            throw failure
        }
        // Keep edited additions and any nonempty folders after restoring the source
        var left=[String](),removed=0
        let lexical=folder.standardizedFileURL.path,root=folder.resolvingSymlinksInPath().standardizedFileURL.path
        let total=added.filter{$0.digest != nil}.count
        for item in added.reversed() {
            if let expected=item.digest {
                guard ProjectFolderExport.regularMember(item.url,in:folder),(try? OpenWork.stream(item.url).digest)==expected else{continue}
                do{
                    try FileManager.default.removeItem(at:item.url);removed+=1
                    journal?.phase("Removed \(removed) of \(total) \(total==1 ? "file":"files") · "+item.url.lastPathComponent)
                }catch{left.append(item.url.path)}
            }else if item.url.resolvingSymlinksInPath().standardizedFileURL.path==root+item.url.standardizedFileURL.path.dropFirst(lexical.count),
                     rmdir(item.url.path) != 0,errno != ENOTEMPTY,errno != ENOENT {left.append(item.url.path)}
        }
        if !left.isEmpty {throw CleanupError(files:left)}
    }
    struct CleanupError:LocalizedError {
        let files:[String]
        var errorDescription:String? {"The original records are restored. Lightpress could not remove these extra copies:\n"+files.joined(separator:"\n")}
    }
}
