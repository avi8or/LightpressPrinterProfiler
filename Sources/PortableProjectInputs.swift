import Foundation

extension ProjectFolderExport {
    /// Other projects can still depend on files removed from this project. Include only its recorded assets, proof and supporting documents.
    static func supportingFiles(for project:ProfileProject,in source:URL)throws->[(path:String,digest:String?)] {
        let fm=FileManager.default
        var files=[(String,String?)]()
        for url in try fm.contentsOfDirectory(at:source,includingPropertiesForKeys:nil,options:.skipsHiddenFiles) {
            if url.lastPathComponent=="scan.json" || ["txt","md","rtf","lightpresscomparison"].contains(url.pathExtension.lowercased()) {
                files.append((url.lastPathComponent,nil))
            }
        }
        for spot in project.spotChecks ?? [] {
            guard spot.file==(spot.file as NSString).lastPathComponent else{throw WorkError("“"+project.title+"” contains an invalid Spot Read filename “"+spot.file+"”. Restore the project record before exporting.")}
            let path="Spot checks/"+spot.file
            var info=stat()
            if spot.restoredWithoutFile==true,lstat(source.appendingPathComponent(path).path,&info) != 0,errno==ENOENT {continue}
            files.append((path,spot.fileSHA256))
        }
        let readings=source.appendingPathComponent("Spot readings")
        if fm.fileExists(atPath:readings.path) {
            for url in try fm.contentsOfDirectory(at:readings,includingPropertiesForKeys:nil,options:.skipsHiddenFiles) where url.pathExtension.lowercased()=="lightpressspot" {
                files.append(("Spot readings/"+url.lastPathComponent,nil))
            }
        }
        if let proof=try ProofScopeArchive.open(source) {
            files.append(("Proofing/Workspace.json",nil))
            let artwork=[proof.source,proof.artwork,proof.ramps].compactMap{$0?.asset}
            var seen=Set<String>()
            for asset in artwork+proof.sides.compactMap(\.asset) {
                let path="Proofing/Assets/"+asset.digest+"/"+asset.name
                if seen.insert(path).inserted {files.append((path,asset.digest))}
            }
        }
        for (path,_) in files where !regularMember(source.appendingPathComponent(path),in:source) {
            throw WorkError("Locate “"+path+"” in the project folder and try again.")
        }
        return files
    }

    /// Export referenced occurrences across packages without collecting unrelated files from their source project
    static func portableInputs(for project:ProfileProject,source:URL,imports:[(URL,WorkRecord)],
                               availableImports:[(URL,WorkRecord)]=[])throws->[(URL,OpenWork)] {
        let fm=FileManager.default
        var roots=imports
        let encoder=JSONEncoder()
        encoder.outputFormatting=[.sortedKeys]
        for (folder,record) in roots {
            let manifest=folder.appendingPathComponent("work.json")
            guard regularMember(manifest,in:folder),
                  try encoder.encode(JSONDecoder().decode(WorkRecord.self,from:Data(contentsOf:manifest)))==encoder.encode(record) else{
                throw WorkError("“"+record.name+"” changed. Reopen the project and try again.")
            }
        }
        let packaged=project.revisions.compactMap{revision in revision.keptWork.map{($0,revision)}}
        for (id,group) in Dictionary(grouping:packaged,by:{$0.0}) {
            if roots.contains(where:{$0.0.deletingPathExtension().lastPathComponent==id.uuidString}) {continue}
            guard let (folder,record)=availableImports.first(where:{$0.0.deletingPathExtension().lastPathComponent==id.uuidString}) else{
                throw WorkError("Restore “"+id.uuidString+".lightpresswork” to include “"+group[0].1.name+"”.")
            }
            let ids=Set(group.compactMap{$0.1.occurrence})
            var subset=OpenWork(record:record).selection(ids,includeComparison:false).record
            subset.project=project.id;subset.projectName=project.title
            roots.append((folder,subset))
        }
        let packages=Set(roots.map(\.0.resolvedPath))
        for directory in ProjectFolders.packages(in:source) where fm.fileExists(atPath:directory.path) {
            for folder in try fm.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
                where folder.pathExtension=="lightpresswork" && !packages.contains(folder.resolvedPath) {
                let manifest=folder.appendingPathComponent("work.json")
                if regularMember(manifest,in:folder),
                   let entry=try? JSONDecoder().decode(WorkRecord.self,from:Data(contentsOf:manifest)),entry.files.isEmpty {continue}
                throw WorkError("Lightpress couldn’t verify “"+folder.lastPathComponent+"”. Restore this project’s saved work and try again.")
            }
        }
        var locations=[UUID:[(URL,WorkFile,WorkRecord)]]()
        for (folder,record) in roots+availableImports.filter({!packages.contains($0.0.resolvedPath)}) {
            for file in record.files {locations[file.id,default:[]].append((folder,file,record))}
        }
        let direct=Self.directFiles(project)
        let local=WorkRecord(name:project.title,files:direct,project:project.id)
        for file in direct {locations[file.id,default:[]].append((source,file,local))}
        return try roots.map{folder,saved in
            guard saved.project==project.id else{throw WorkError("Check which project owns “"+saved.name+"” and try again.")}
            var work=OpenWork(record:saved),members=[UUID:WorkFile]()
            for file in saved.files {
                guard members.updateValue(file,forKey:file.id)==nil else{throw WorkError("The import “"+saved.name+"” repeats a file ID.")}
                work.urls[file.id]=try Self.input(file,in:folder)
            }
            var pending=saved.files.map(\.id)
            for check in saved.checks ?? [] {pending += [check.profile,check.readings]}
            if let pair=saved.proofPair {pending += [pair.a.file,pair.b.file,pair.image]}
            var seen=Set<UUID>()
            while let id=pending.popLast() {
                guard seen.insert(id).inserted else{continue}
                let key=id.uuidString,file:WorkFile
                if let existing=members[id] {file=existing}
                else {
                    guard let options=locations[id],Set(options.compactMap{$0.1.digest}).count==1,
                          let (root,required,record)=options.first(where:{fm.isReadableFile(atPath:OpenWork.member($0.1,$0.0).path)}) else {
                        throw WorkError("An input for “"+saved.name+"” is missing or has conflicting versions. Locate the original files and try again.")
                    }
                    file=required
                    work.urls[id]=try Self.input(required,in:root)
                    work.record.files.append(required)
                    work.record.targets[key]=record.targets[key]
                    work.record.buildInputs[key]=record.buildInputs[key]
                    if let fit=record.candidateFits?[key] {work.record.candidateFits=(work.record.candidateFits ?? [:]).merging([key:fit]){current,_ in current}}
                    if let basis=record.profileBases?[key] {work.record.profileBases=(work.record.profileBases ?? [:]).merging([key:basis]){current,_ in current}}
                    if let receipt=record.joinedCuts?[key] {work.record.joinedCuts=(work.record.joinedCuts ?? [:]).merging([key:receipt]){current,_ in current}}
                    if let receipt=record.roundMerges?[key] {work.record.roundMerges=(work.record.roundMerges ?? [:]).merging([key:receipt]){current,_ in current}}
                    if let origin=record.fileSources?[key] {work.record.fileSources=(work.record.fileSources ?? [:]).merging([key:origin]){current,_ in current}}
                    if record.requiredRoleTargets?.contains(id)==true {work.record.requiredRoleTargets=(work.record.requiredRoleTargets ?? [])+[id]}
                    for attempt in record.acquisitionAttempts ?? [] where attempt.rawFile==id {
                        if work.record.acquisitionAttempts?.contains(where:{$0.id==attempt.id}) != true {
                            work.record.acquisitionAttempts=(work.record.acquisitionAttempts ?? [])+[attempt]
                        }
                        if let job=record.printJobs?.first(where:{$0.id==attempt.printJobID}),work.record.printJobs?.contains(where:{$0.id==job.id}) != true {
                            work.record.printJobs=(work.record.printJobs ?? [])+[job]
                        }
                    }
                }
                pending += file.dependencies ?? []
                if let target=work.record.targets[key],target != "none" {
                    guard let uuid=UUID(uuidString:target) else{throw WorkError("The chart reference for “"+file.name+"” is invalid.")}
                    pending.append(uuid)
                }
                if let fit=work.record.candidateFits?[key] {
                    pending += [fit.source,fit.actual]+[fit.chart,fit.manifest,fit.unaveraged].compactMap{$0}
                }
                if let input=work.record.buildInputs[key] {pending.append(input)}
                if let cut=work.record.joinedCuts?[key] {
                    pending += [cut.document,cut.manifest]+cut.members.flatMap{[$0.chart,$0.raw]}
                }
            }
            for id in work.record.requiredRoleTargets ?? [] {
                let dependencies=work.record.files.first(where:{$0.id==id})?.dependencies ?? []
                guard work.record.files.contains(where:{dependencies.contains($0.id) && $0.name=="patch-roles.csv"}) else{
                    throw WorkError("Restore patch-roles.csv for “"+saved.name+"” and try again.")
                }
            }
            return (folder,work)
        }
    }

    static func directFiles(_ project:ProfileProject)->[WorkFile] {
        let chart=project.chart.map{[$0.target]+$0.sessions.map(\.file)} ?? []
        return chart+(project.chartCompanions ?? [])+(project.extraReadings ?? [])+project.revisions.compactMap(\.originalReadings)
    }

    static func input(_ file:WorkFile,in root:URL)throws->URL {
        guard file.path.components(separatedBy:"/").allSatisfy({!["",".",".."].contains($0)}),file.digest?.count==64 else{
            throw WorkError("Check the name and checksum for “"+file.name+"”.")
        }
        let slot=OpenWork.ownedMember(file,root)
        if regularMember(slot,in:root) {return slot}
        let marker=slot.deletingLastPathComponent().appendingPathComponent(".lightpress-link")
        var info=stat()
        guard regularMember(marker,in:root),lstat(slot.path,&info) != 0,errno==ENOENT,LinkedAsset.id(at:slot)==file.id else{throw WorkError("Restore “"+file.name+"” and try again.")}
        let state=LinkedAsset.availability(at:slot)
        guard state.isVerifiedOriginal else{throw WorkError("“"+file.name+"” · "+state.title+". Locate the original in Manage Files and try again.")}
        return state.location
    }
}
