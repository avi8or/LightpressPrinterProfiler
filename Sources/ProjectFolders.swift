import Foundation

enum ProjectFolders {
    // Readings keeps packages from older libraries discoverable
    static let names=["Measurements","Profiles","Validation","Targets","Readings"]
    static func packages(in project:URL)->[URL] {
        names.map{project.appendingPathComponent($0,isDirectory:true)}
    }
    /// Leaves the project folder in place if it holds anything besides empty category folders
    static func removeEmpty(_ project:URL) {
        for folder in packages(in:project)+[project] {_=rmdir(folder.path)}
    }
    static func package(in project:URL,id:UUID)->URL? {
        packages(in:project).map{$0.appendingPathComponent(id.uuidString+".lightpresswork")}
            .first{FileManager.default.fileExists(atPath:$0.path)}
    }
    static func requireRevisionPackages(_ project:ProfileProject,in folder:URL,legacy:URL,records:[(URL,WorkRecord)])throws {
        let roots=packages(in:folder)+[legacy]
        let index=Dictionary(grouping:records,by:{$0.0.lastPathComponent})
        for revision in project.revisions {
            guard let id=revision.keptWork else{continue}
            let name=id.uuidString+".lightpresswork"
            if let matches=index[name],matches.count==1,let member=matches[0].1.files.first(where:{file in
                revision.occurrence.map{$0==file.id} ?? (file.name==revision.name)
            }) {
                try revision.verifyImport(member.digest)
                continue
            }
            let paths=roots.map{$0.appendingPathComponent(name).path}
            let existing=paths.filter{FileManager.default.fileExists(atPath:$0)}
            let detail=existing.isEmpty ? "No package named “"+name+"” was found in these folders.\n"+roots.map(\.path).joined(separator:"\n"):
                "Check the saved package at these locations.\n"+existing.joined(separator:"\n")
            throw WorkError("The file inventory is incomplete. Restore the saved profile “"+revision.name+"”.\n"+detail)
        }
    }
    static func category(_ record:WorkRecord)->String {
        if record.checked != nil {return "Validation"}
        if record.files.contains(where:\.isProfile) {return "Profiles"}
        if record.acquisitionAttempts?.isEmpty==false || record.files.contains(where:{$0.ext=="ti3"}) {return "Measurements"}
        return record.files.contains(where:{$0.ext=="ti2"}) ? "Targets":"Measurements"
    }

    /// Copies inputs linked inside the old project so checks survive removal of that folder
    static func retainInternalInputs(of project:ProfileProject,from source:URL,in staging:URL)throws {
        let fm=FileManager.default,stage=staging.resolvingSymlinksInPath()
        let prefix=source.resolvingSymlinksInPath().path+"/"
        var slots=[URL](),digests=[URL:String](),local=[String:URL]()
        func include(_ file:WorkFile,in folder:URL) {
            let slot=OpenWork.ownedMember(file,folder)
            guard LinkedAsset.id(at:slot) != nil else{return}
            let location=LinkedAsset.availability(at:slot).location.resolvingSymlinksInPath()
            guard location.path.hasPrefix(prefix) else{return}
            slots.append(slot);digests[slot]=file.digest
            let copied=stage.appendingPathComponent(String(location.path.dropFirst(prefix.count)))
            if ProjectFolderExport.regularMember(copied,in:stage) {local[location.path]=copied}
        }
        for file in ProjectFolderExport.directFiles(project) {include(file,in:stage)}
        for root in packages(in:stage) where fm.fileExists(atPath:root.path) {
            for package in try fm.contentsOfDirectory(at:root,includingPropertiesForKeys:nil,options:.skipsHiddenFiles) where package.pathExtension=="lightpresswork" {
                let record=try WorkRecord.read(at:package.appendingPathComponent("work.json"))
                for file in record.files {include(file,in:package)}
            }
        }
        guard !slots.isEmpty else{return}
        let entry=ImportedFileEntry(source:.project,project:project.id,name:project.title,location:source.path,kind:"Files",urls:slots,digests:digests)
        try LinkedAsset.Copy([entry]).commit(progress:Progress(),reusing:local)
    }
}
