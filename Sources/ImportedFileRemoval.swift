import Foundation

struct ImportedFileEntry:Equatable {
    enum Source:Hashable {case project, targetFolder, library(URL), inspection(ObjectIdentifier), opened}
    let source:Source,project:UUID?,name:String,location:String,kind:String
    let urls:[URL]
    var digests:[URL:String]=[:]
    var paths:[URL:String]=[:]
    var sources:[URL:String]=[:]
    var savedResult:String?

    static func entries(_ record:WorkRecord,source:Source,project:UUID?,location:String,url:(WorkFile)->URL?)->[Self] {
        let files=record.files
        guard Set(files.map(\.id)).count==files.count,files.allSatisfy({!["",".",".."].contains($0.name)}) else{return []}
        // Removing one input can make the saved result impossible to reproduce
        let savedResult = record.checked != nil || record.proofPair != nil ||
            !(record.checks ?? []).isEmpty || !(record.acquisitionAttempts ?? []).isEmpty ||
            !(record.joinedCuts ?? [:]).isEmpty || !(record.roundMerges ?? [:]).isEmpty || !(record.candidateFits ?? [:]).isEmpty
        var groups=[[WorkFile]]()
        if savedResult {
            if !files.isEmpty {groups=[files]}
        }else{
            var neighbors=[UUID:[UUID]]()
            for file in files {
                var dependencies=file.dependencies ?? []
                if let fitted=record.buildInputs[file.id.uuidString] {dependencies.append(fitted)}
                if record.buildInputs.values.contains(file.id) {
                    if let chart=record.targets[file.id.uuidString].flatMap(UUID.init(uuidString:)) {dependencies.append(chart)}
                    else if record.targets[file.id.uuidString]==nil {dependencies+=files.filter{$0.ext=="ti2"}.map(\.id)}
                }
                for id in dependencies {
                    neighbors[file.id,default:[]].append(id);neighbors[id,default:[]].append(file.id)
                }
            }
            var visited=Set<UUID>()
            let byID=Dictionary(files.map{($0.id,$0)},uniquingKeysWith:{first,_ in first})
            for file in files where !visited.contains(file.id) {
                var pending=[file.id],group=[WorkFile]()
                while let id=pending.popLast() {
                    guard visited.insert(id).inserted,let member=byID[id] else{continue}
                    group.append(member);pending+=neighbors[id] ?? []
                }
                groups.append(group)
            }
        }
        return groups.compactMap{group in
            let name=savedResult ? record.name:(group.first{$0.ext=="ti2"} ?? group[0]).path
            let urls=group.compactMap{url($0)?.standardizedFileURL}
            guard urls.count==group.count else{return nil}
            var entry=Self(source:source,project:project,name:name,location:location,
                        kind:savedResult ? "Saved work · \(group.count) \(group.count==1 ? "file":"files")":group.count>1 ? "Linked files · \(group.count)":"File",
                        urls:urls)
            if savedResult || group.contains(where:{record.buildInputs[$0.id.uuidString] != nil}) {entry.savedResult=record.name}
            for (file,slot) in zip(group,urls) {
                entry.digests[slot]=file.digest;entry.paths[slot]=file.path
                if let origin=record.fileSources?[file.id.uuidString]?.path.first {
                    entry.sources[slot]=origin.title+" · "+origin.name
                }
            }
            return entry
        }
    }
}

extension OpenWork {
    func removing(_ urls:Set<URL>)->OpenWork {
        var work=self
        let removed=Set(work.urls.compactMap{urls.contains($0.value.standardizedFileURL) ? $0.key:nil})
        work.record.files.removeAll{removed.contains($0.id)}
        if Set(record.name.components(separatedBy:" + "))==Set(record.files.map(\.name)),!work.record.files.isEmpty {
            work.record.name=work.record.files.map(\.name).joined(separator:" + ")
        }
        let keys=Set(removed.map(\.uuidString))
        work.record.targets=work.record.targets.filter{!keys.contains($0.value)}
        let comparison=[record.a,record.b,record.image,record.evidence].compactMap{$0}
        let keepComparison=removed.isDisjoint(with:comparison)
        return work.selection(Set(work.record.files.map(\.id)),includeComparison:keepComparison)
    }
}

enum ImportRemoval {
    /// A copied check may reuse an occurrence ID. Only references outside the surviving record need another owner.
    static func dependencies(removing urls:[URL],from projects:[(ProfileProject,URL)],packages:[(URL,WorkRecord)],restoring id:UUID?=nil)->[String] {
        let paths=Set(urls.map{$0.standardizedFileURL.path})
        func includes(_ url:URL)->Bool {paths.contains(url.standardizedFileURL.path)}
        func selected(_ file:WorkFile,in root:URL)->Bool {includes(OpenWork.ownedMember(file,root))}
        var removed=Set<UUID>(),members=[UUID:Set<UUID>](),uses=Set<String>()
        for (folder,record) in packages {
            let whole=includes(folder) || projects.contains{project,root in
                includes(root) && folder.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path+"/")
            }
            let ids=Set(record.files.filter{whole || selected($0,in:folder)}.map(\.id))
            guard !ids.isEmpty else{continue}
            removed.formUnion(ids)
            if let id=UUID(uuidString:folder.deletingPathExtension().lastPathComponent){members[id]=ids}
        }
        for (project,root) in projects {
            let direct=ProjectFolderExport.directFiles(project)
            removed.formUnion(direct.filter{includes(root) || selected($0,in:root)}.map(\.id))
            if includes(root) {continue}
            // Legacy projects recorded only a layout digest, which can match TI2s with different reserved rows
            let local=packages.filter{$0.1.project==project.id}
            var lost=Set<String>(),unidentified=false
            let removingChart=project.chart.map{selected($0.target,in:root) || (project.chartCompanions ?? []).contains(where:{selected($0,in:root)})} ?? false
            if let chart=project.chart,removingChart {
                if let digest=chart.target.digest {lost.insert(digest)}
                else{unidentified=true}
            }
            for target in project.targets where includes(target) {
                let sums=target.appendingPathComponent("SHA256SUMS")
                let files=ProjectFolderExport.regularMember(sums,in:target) ? try? ChartAssets.manifestHashes(sums):nil
                let digests=files?.filter{($0.key as NSString).pathExtension.lowercased()=="ti2"}.map(\.value) ?? []
                if digests.isEmpty {unidentified=true}
                lost.formUnion(digests)
            }
            for (folder,record) in local {
                let discarded=Set(record.files.filter{includes(folder) || selected($0,in:folder)}.map(\.id))
                for target in record.files where target.ext=="ti2" && (discarded.contains(target.id) || !discarded.isDisjoint(with:target.dependencies ?? [])) {
                    if let digest=target.digest {lost.insert(digest)}
                    else{unidentified=true}
                }
            }
            if !lost.isEmpty || unidentified {
                if project.id != id {
                    let jobs=(project.printJobs ?? []).filter{!$0.targetSHA256.isEmpty && lost.contains($0.targetSHA256)}
                    if !jobs.isEmpty {
                        for job in detachedPrints(jobs,project:project,folder:root,packages:local,removing:includes) {
                            uses.insert(project.title+" · Print · "+job.name)
                        }
                    }
                }
                func protect(_ file:WorkFile,in folder:URL,record:WorkRecord?=nil) {
                    guard !includes(folder),!selected(file,in:folder) else{return}
                    if let record,let assignment=record.targets[file.id.uuidString] {
                        if assignment=="none" {return}
                        if let target=record.files.first(where:{$0.id.uuidString==assignment}),
                           !selected(target,in:folder),
                           !record.files.contains(where:{target.dependencies?.contains($0.id)==true && selected($0,in:folder)}) {return}
                    }
                    if let digest=project.recordedChart(for:file,records:local.map(\.1)),unidentified || lost.contains(digest) {
                        // Undoing the folder import can leave the project’s original chart and sessions intact
                        if project.id==id,record==nil,!removingChart,let chart=project.chart,chart.target.digest==digest,
                           chart.sessions.contains(where:{$0.file.id==file.id}) {return}
                        uses.insert(project.title+" · "+(project.readingNames?[file.id.uuidString] ?? file.name))
                    }
                }
                for file in direct where file.ext=="ti3" {protect(file,in:root)}
                for (folder,record) in local {
                    for file in record.files where file.ext=="ti3" {protect(file,in:folder,record:record)}
                }
            }
            for revision in project.revisions {
                let name=project.title+" · "+revision.title
                if let id=revision.keptWork,let ids=members[id],revision.occurrence.map(ids.contains) ?? true {
                    let owned=packages.contains{$0.0.deletingPathExtension().lastPathComponent==id.uuidString && $0.1.project==project.id}
                    if !owned || revision.occurrence==nil {uses.insert(name)}
                    continue
                }
                let profile=root.appendingPathComponent("Revisions/"+revision.id.uuidString+"/"+revision.name)
                if let original=revision.originalReadings,selected(original,in:root),!includes(profile) {uses.insert(name)}
            }
        }
        guard !removed.isEmpty else{return uses.sorted()}
        for (folder,record) in packages {
            let id=UUID(uuidString:folder.deletingPathExtension().lastPathComponent)
            let excluded=id.flatMap{members[$0]} ?? []
            let remaining=record.files.filter{!excluded.contains($0.id)}
            guard !remaining.isEmpty else{continue}
            var inputs=[UUID]()
            for file in remaining {
                let key=file.id.uuidString
                inputs += file.dependencies ?? []
                if let build=record.buildInputs[key]{inputs.append(build)}
                if let target=record.targets[key].flatMap(UUID.init(uuidString:)){inputs.append(target)}
                if let fit=record.candidateFits?[key] {
                    inputs += [fit.source,fit.actual]+[fit.chart,fit.manifest,fit.unaveraged].compactMap{$0}
                }
                if let cut=record.joinedCuts?[key] {
                    inputs += [cut.document,cut.manifest]+cut.members.flatMap{[$0.chart,$0.raw]}
                }
            }
            for check in record.checks ?? [] {inputs += [check.profile,check.readings]}
            if let pair=record.proofPair {inputs += [pair.a.file,pair.b.file,pair.image]}
            for attempt in record.acquisitionAttempts ?? [] {
                inputs += [attempt.priorFileID,attempt.rawFile,attempt.receipt,attempt.transcript].compactMap{$0}
            }
            if !Set(inputs).subtracting(remaining.map(\.id)).isDisjoint(with:removed) {uses.insert(record.name)}
        }
        return uses.sorted()
    }

    // Several paper sizes can share a layout digest, so use recorded page hashes to distinguish them
    private static func detachedPrints(_ jobs:[PrintJobSnapshot],project:ProfileProject,folder:URL,packages:[(URL,WorkRecord)],
                                       removing:(URL)->Bool)->[PrintJobSnapshot] {
        let layouts=Set(jobs.map(\.targetSHA256))
        var candidates=[String:[(kept:Bool,pages:[PrintJobSnapshot.Page])]]()
        func register(_ target:WorkFile,_ files:[WorkFile],in root:URL) {
            guard let hash=target.digest,layouts.contains(hash) else{return}
            let assets=ChartAssets.attachments(for:target,in:files){OpenWork.member($0,root)}
            let kept = !removing(root) && !([target]+assets.pages+assets.sidecars).contains{removing(OpenWork.ownedMember($0,root))}
            let pages=assets.pages.compactMap{file in file.digest.map{PrintJobSnapshot.Page(name:file.name,sha256:$0)}}
            candidates[hash,default:[]].append((kept,pages))
        }
        if let chart=project.chart {register(chart.target,[chart.target]+(project.chartCompanions ?? []),in:folder)}
        for (root,record) in packages {
            for file in record.files where file.ext=="ti2" {register(file,record.files,in:root)}
        }
        for directory in project.targets {
            let manifest=directory.appendingPathComponent("SHA256SUMS")
            guard ProjectFolderExport.regularMember(manifest,in:directory),let files=try? ChartAssets.manifestHashes(manifest) else{continue}
            let charts=files.keys.filter{($0 as NSString).pathExtension.lowercased()=="ti2"}
            let ambiguous=ChartAssets.ambiguousPageStems(charts)
            for name in charts {
                guard let hash=files[name],layouts.contains(hash) else{continue}
                let chart=directory.appendingPathComponent(name)
                let pages=files.compactMap{file,hash -> PrintJobSnapshot.Page? in
                    guard ChartAssets.printedPage(directory.appendingPathComponent(file),for:chart,excluding:ambiguous) else{return nil}
                    return .init(name:file,sha256:hash)
                }
                candidates[hash,default:[]].append((!removing(directory),pages))
            }
        }
        return jobs.filter{job in
            let charts=candidates[job.targetSHA256] ?? []
            let matching=charts.filter{candidate in job.pages.allSatisfy(candidate.pages.contains)}
            return !(matching.isEmpty ? charts:matching).contains(where:{$0.kept})
        }
    }

    static func trashMembers(_ slot:URL)throws->[URL] {
        let folder=slot.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().lastPathComponent=="Files",UUID(uuidString:folder.lastPathComponent) != nil else{return [slot]}
        let linked=LinkedAsset.id(at:slot) != nil
        let names=linked ? [".lightpress-link",".lightpress-original"]:[slot.lastPathComponent]
        let fm=FileManager.default
        guard fm.fileExists(atPath:folder.path) else{return []}
        let contents=try fm.contentsOfDirectory(atPath:folder.path)
        let members=names.filter(contents.contains).map{folder.appendingPathComponent($0)}
        guard members.allSatisfy({ProjectFolderExport.regularMember($0,in:folder)}) else{
            throw WorkError("Check “"+slot.lastPathComponent+"” in Finder before moving it to the Trash.")
        }
        return members.count==contents.count ? [folder]:members
    }

    // Remove from Project can leave unlisted files in the package
    static func containsOnlyMembers(_ folder:URL,of record:WorkRecord)->Bool {
        let fm=FileManager.default
        func only(_ url:URL,_ names:Set<String>)->Bool {
            guard let contents=try? fm.contentsOfDirectory(atPath:url.path) else{return false}
            return names.isSuperset(of:contents)
        }
        let files=folder.appendingPathComponent("Files")
        return only(folder,["Files","work.json"]) && only(files,Set(record.files.map{$0.id.uuidString})) &&
            record.files.allSatisfy{file in
                let slot=OpenWork.ownedMember(file,folder)
                return (try? trashMembers(slot)) == [slot.deletingLastPathComponent()]
            }
    }

    struct TargetContents:Equatable {
        private var files=[String:LinkedAsset.Stamp](),directories=Set<String>()
        private(set) var extra=[String]()
        init(_ folder:URL)throws {
            let keys:Set<URLResourceKey>=[.isDirectoryKey,.isSymbolicLinkKey]
            let issue=WorkError("Check the contents of “"+folder.path+"” in Finder before moving it to the Trash.")
            let root=try folder.resourceValues(forKeys:keys)
            guard root.isDirectory==true,root.isSymbolicLink != true else{throw issue}
            var complete=true
            guard let scan=FileManager.default.enumerator(at:folder,includingPropertiesForKeys:Array(keys),
                                                       errorHandler:{_,_ in complete=false;return false}) else{throw issue}
            for case let url as URL in scan {
                let flags=try url.resourceValues(forKeys:keys)
                guard flags.isSymbolicLink != true else{throw issue}
                let path=String(url.path.dropFirst(folder.path.count+1))
                if flags.isDirectory==true {directories.insert(path)}
                else if let stamp=LinkedAsset.Stamp(url) {files[path]=stamp}
                else{throw issue}
            }
            guard complete else{throw issue}
            let sums=folder.appendingPathComponent("SHA256SUMS")
            var declared=Set<String>()
            if files["SHA256SUMS"] != nil,let manifest=try? ChartAssets.manifestHashes(sums) {
                declared=Set(manifest.keys);declared.insert("SHA256SUMS")
            }
            extra=Set(files.keys).subtracting(declared).sorted()
        }
    }

    static func commit(files:[URL],records:[(URL,Data)],root:URL,additionalRoots:[URL]=[],
                       targets:[URL:TargetContents]=[:],expected:[Data]?=nil,journal:TaskJournal?=nil,trash:(URL)throws->Void)throws {
        let fm=FileManager.default,base=root.standardizedFileURL.path+"/"
        journal?.phase("Checking the selected files and saved records")
        for url in files+records.map({$0.0}) {
            let path=url.standardizedFileURL.path
            guard let allowed=([root]+additionalRoots).first(where:{path.hasPrefix($0.standardizedFileURL.path+"/")}),!url.pathComponents.contains(".."),
                  url.resolvingSymlinksInPath().standardizedFileURL.path ==
                    allowed.resolvingSymlinksInPath().appendingPathComponent(String(path.dropFirst(allowed.standardizedFileURL.path.count+1))).standardizedFileURL.path
            else{throw WorkError("This file is outside the app’s library: "+url.lastPathComponent)}
        }
        let existing=files.filter{fm.fileExists(atPath:$0.path)}
        // Use the same volume so failed metadata or Trash operations can roll back file moves
        if !existing.isEmpty && !ImportOwnership.canMove(existing,to:root) {
            throw WorkError("These files are on different volumes. Remove files from one volume at a time.")
        }
        let original=try records.map{try Data(contentsOf:$0.0)}
        let changed=WorkError("A saved record changed during removal. Review the files again.")
        if let expected,original != expected {throw changed}
        let staging=root.appendingPathComponent("Removed imports "+UUID().uuidString)
        var moved=[(from:URL,to:URL)](),written=0
        do{
            for (index,file) in files.enumerated() where fm.fileExists(atPath:file.path) {
                journal?.phase("Staging \(moved.count+1) of \(existing.count) · "+file.lastPathComponent)
                let path=file.standardizedFileURL.path
                let relative=path.hasPrefix(base) ? String(path.dropFirst(base.count)):"Other library/"+String(index)+"/"+file.lastPathComponent
                let destination=staging.appendingPathComponent(relative)
                try fm.createDirectory(at:destination.deletingLastPathComponent(),withIntermediateDirectories:true)
                try fm.moveItem(at:file,to:destination);moved.append((file,destination))
                // Recheck the staged folder while rollback is possible because Finder can add a scan during confirmation
                if let approved=targets[file] {
                    journal?.phase("Checking the staged folder · "+file.lastPathComponent)
                    guard try TargetContents(destination)==approved else{
                        throw WorkError("The contents of “"+file.lastPathComponent+"” changed. Review the folder again before moving it to the Trash.")
                    }
                }
            }
            for (url,data) in records {
                journal?.phase("Updating record \(written+1) of \(records.count) · "+url.lastPathComponent)
                guard try Data(contentsOf:url)==original[written] else{throw changed}
                try data.write(to:url,options:.atomic);written+=1
            }
            if !moved.isEmpty {
                journal?.phase("Moving the selected files to the Trash")
                try trash(staging)
            }
        }catch{
            journal?.phase("Restoring files and saved records")
            var recovery=[String]()
            for item in moved.reversed() {
                do{try fm.moveItem(at:item.to,to:item.from)}catch{recovery.append("Couldn’t return “"+item.to.path+"” to “"+item.from.path+"”. "+failureDetail(error))}
            }
            for i in (0..<written).reversed() {
                do{
                    guard try Data(contentsOf:records[i].0)==records[i].1 else{throw changed}
                    try original[i].write(to:records[i].0,options:.atomic)
                }catch{recovery.append("Couldn’t restore “"+records[i].0.path+"”. "+failureDetail(error))}
            }
            if !recovery.isEmpty {throw WorkError("Removal failed. "+failureDetail(error)+"\n\nCheck these items before retrying.\n"+recovery.joined(separator:"\n"))}
            if fm.fileExists(atPath:staging.path){try fm.removeItem(at:staging)}
            throw error
        }
    }
}
