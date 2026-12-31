import Foundation

enum ProjectDuplicate {
    static func write(_ copy:ProfileProject,original:ProfileProject,source:URL,folder:URL,imports:[(URL,WorkRecord)],
                      sourceStamp:LinkedAsset.Stamp?=nil,activity:TaskJournal?=nil)throws {
        func requireSource()throws {
            guard let sourceStamp else{return}
            guard ProjectFolderExport.isNative(source),!ProjectFolderExport.isExport(source),
                  LinkedAsset.Stamp(source.appendingPathComponent("project.json"))==sourceStamp else{
                throw WorkError("The original project changed. Reopen it before making a duplicate.")
            }
        }
        try requireSource()
        activity?.phase("Checking target files and calibration")
        let fm=FileManager.default,encoder=JSONEncoder()
        guard copy.id != original.id,!fm.fileExists(atPath:folder.path),
              !folder.resolvingSymlinksInPath().path.hasPrefix(source.resolvingSymlinksInPath().path+"/") else{
            throw WorkError("Choose a separate folder for the duplicate.")
        }
        let stage=folder.deletingLastPathComponent().appendingPathComponent(".duplicate-"+UUID().uuidString)
        try fm.createDirectory(at:stage,withIntermediateDirectories:false)
        defer{try? fm.removeItem(at:stage)}

        var project=copy,original=original
        LinkedTargetFolders.resolve(&original)
        project.targets=original.targets
        if !original.targets.isEmpty {project.generatedSlots=GeneratedSlots(original.targets.indices.map(original.generatedSlot(at:)))}
        try LinkedTargetFolders.verify(original)
        for target in original.targets where (try? target.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) != true {
            throw WorkError("Locate the target folder “"+target.lastPathComponent+"” before duplicating this project.")
        }
        try project.identifyDesignFiles(in:source)
        // A reopened draft must resolve its own copy of the calibration before preview
        let design=project
        var inputs=[String:String]()
        try project.mapDesignFiles{path in
            guard !path.isEmpty,path != "none" else{return path}
            if let local=inputs[path] {return local}
            let url=URL(fileURLWithPath:path)
            guard let identity=design.designIdentity(for:path) else{
                throw WorkError("Locate “"+url.lastPathComponent+"” before duplicating this project.")
            }
            let retained=try ProjectFolderExport.keepCurve(url,in:stage,identity:identity)
            let local=folder.appendingPathComponent(String(retained.path.dropFirst(stage.path.count+1))).path
            inputs[path]=local
            return local
        }
        // The linked chart may refer to generator files that were collected into the original project
        for (url,identity) in try TargetPreset.generatorsToCollect(for:original.targets,from:source,to:stage) {
            activity?.phase("Copying "+url.lastPathComponent)
            _=try ProjectFolderExport.keepCurve(url,in:stage,identity:identity)
        }
        let packages=try ProjectFolderExport.portableInputs(for:original,source:source,imports:imports)
        let direct=ProjectFolderExport.directFiles(original)
        activity?.phase("Checking project files and saved proofs")
        for (path,digest) in try ProjectFolderExport.supportingFiles(for:original,in:source) {
            let target=stage.appendingPathComponent(path)
            try ProjectFolderExport.copyTree(source.appendingPathComponent(path),to:target)
            if let digest,try OpenWork.stream(target).digest != digest {throw WorkError("“"+path+"” changed. Check the original and try again.")}
        }
        for file in direct {
            let input=try ProjectFolderExport.input(file,in:source)
            try LinkedAsset.install(input,id:file.id,digest:file.digest,at:OpenWork.ownedMember(file,stage))
        }
        // Package IDs are library-wide, but selections and checks need their project-local file IDs
        func keep(_ work:OpenWork)throws->UUID {
            let id=UUID(),path=ProjectFolders.category(work.record)+"/"+id.uuidString+".lightpresswork"
            let package=stage.appendingPathComponent(path)
            try fm.createDirectory(at:package,withIntermediateDirectories:true)
            var record=work.record
            record.transferProject(to:project)
            for file in record.files {
                try LinkedAsset.install(work.url(file),id:file.id,digest:file.digest,at:OpenWork.ownedMember(file,package))
            }
            try encoder.encode(record).write(to:package.appendingPathComponent("work.json"),options:.withoutOverwriting)
            let saved=try OpenWork.package(package)
            guard saved.problems.isEmpty,saved.linkSlots.count==record.files.count else{throw WorkError("Check the links in “"+record.name+"” and try again.")}
            return id
        }
        var replacements=[UUID:UUID]()
        for (i,entry) in packages.enumerated() {
            let (folder,work)=entry
            activity?.phase("Checking saved work \(i+1) of \(packages.count)")
            guard let old=UUID(uuidString:folder.deletingPathExtension().lastPathComponent),replacements[old]==nil else{
                throw WorkError("Check the saved work folder “"+folder.lastPathComponent+"”.")
            }
            replacements[old]=try keep(work)
        }
        for (index,revision) in original.revisions.enumerated() {
            if let old=revision.keptWork {
                guard let id=replacements[old],let occurrence=revision.occurrence,
                      let package=ProjectFolders.package(in:stage,id:id),
                      let file=try OpenWork.package(package).record.files.first(where:{$0.id==occurrence && $0.name==revision.name}) else{
                    throw WorkError("Restore the saved profile “"+revision.name+"” before duplicating this project.")
                }
                try revision.verifyImport(file.digest)
                project.revisions[index].keptWork=id
            }else{
                let url=source.appendingPathComponent("Revisions/"+revision.id.uuidString+"/"+revision.name)
                guard ProjectFolderExport.regularMember(url,in:source) else{throw WorkError("Locate “"+revision.name+"” before duplicating this project.")}
                let file=WorkFile(id:revision.id,path:revision.name,digest:try OpenWork.stream(url).digest,
                                  paperWhiteEdit:revision.paperWhiteEdit,paperCalibration:revision.paperCalibration)
                try revision.verifyImport(file.digest)
                let work=OpenWork(record:WorkRecord(name:file.name,files:[file]),urls:[file.id:url])
                let package=try keep(work)
                project.revisions[index].keptWork=package;project.revisions[index].occurrence=file.id
            }
        }
        activity?.phase("Verifying the duplicate")
        try ProofScopeArchive.rebindCopiedRevisions(in:stage,from:original,to:project)
        let missing=try TargetPreset.missingGeneratorInputs(for:project.targets,in:stage)
        if !missing.isEmpty {throw ProjectImportPlan.MissingInputs(files:missing)}
        let record=stage.appendingPathComponent("project.json")
        try project.nativeRecord(in:folder,readingFrom:stage).write(to:record,options:.withoutOverwriting)
        guard try ProjectRecordIssue.decode(Data(contentsOf:record),matching:project.id)==project else{throw WorkError("The duplicate record for “"+project.title+"” differs from the saved settings. Reopen the original and try duplicating it again.")}
        try requireSource()
        try fm.moveItem(at:stage,to:folder)
    }
}

extension ProfileProject {
    // Pin calibration and preconditioning identities while the original folder proves their source
    mutating func identifyDesignFiles(in source:URL,unavailable:Set<String>=[])throws {
        func identify(_ path:String?,_ current:ExternalInputIdentity?)throws->ExternalInputIdentity? {
            guard let path,!path.isEmpty,path != "none",!unavailable.contains(path) else{return current}
            let file=URL(fileURLWithPath:path)
            if let current {try current.verify(file);return current}
            guard ProjectFolderExport.regularMember(file,in:source) else{
                throw WorkError("Choose “"+file.lastPathComponent+"” in Patch Design to confirm the original version.")
            }
            return try ExternalInputIdentity.capture(file)
        }
        func update(_ recipes:inout PatchRecipes?)throws {
            for key in ["c","C"] {
                guard let value=try identify(recipes?.values[key],recipes?.fileIdentities?[key]) else{continue}
                if recipes?.fileIdentities==nil {recipes?.fileIdentities=[:]}
                recipes?.fileIdentities?[key]=value
            }
        }
        func updatePreset(_ preset:inout TargetPreset)throws {
            preset.calibrationIdentity=try identify(preset.calibration,preset.calibrationIdentity)
            try update(&preset.recipes)
        }
        try update(&recipes)
        if var active=layout {try updatePreset(&active);layout=active}
        if var drafts=previousTargetDrafts {
            for i in drafts.indices {try updatePreset(&drafts[i].preset)}
            previousTargetDrafts=drafts
        }
    }

    func designIdentity(for path:String)->ExternalInputIdentity? {
        let presets=[layout].compactMap{$0}+(previousTargetDrafts ?? []).map(\.preset)
        for preset in presets where preset.calibration==path {if let identity=preset.calibrationIdentity {return identity}}
        for item in [recipes].compactMap({$0})+presets.compactMap(\.recipes) {
            for key in ["c","C"] where item.values[key]==path {if let identity=item.fileIdentities?[key] {return identity}}
        }
        return nil
    }
}
