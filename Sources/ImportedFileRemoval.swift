import Foundation

struct ImportedFileEntry:Equatable {
    enum Source:Hashable {case project, targetFolder, library(URL), inspection(ObjectIdentifier), opened}
    let source:Source,project:UUID?,name:String,location:String,kind:String
    let urls:[URL]
    var digests:[URL:String]=[:]
    var paths:[URL:String]=[:]

    static func entries(_ record:WorkRecord,source:Source,project:UUID?,location:String,url:(WorkFile)->URL?)->[Self] {
        let files=record.files
        guard Set(files.map(\.id)).count==files.count,files.allSatisfy({!["",".",".."].contains($0.name)}) else{return []}
        // A saved result must travel with the inputs and receipts that reproduce it.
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
                        kind:savedResult ? "Saved work · \(group.count) files":group.count>1 ? "Linked files · \(group.count)":"File",
                        urls:urls)
            for (file,slot) in zip(group,urls){entry.digests[slot]=file.digest;entry.paths[slot]=file.path}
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

/// Stage the app's copies on the same volume so a failed manifest write or Trash operation can be undone.
enum ImportRemoval {
    static func commit(files:[URL],records:[(URL,Data)],root:URL,additionalRoots:[URL]=[],trash:(URL)throws->Void)throws {
        let fm=FileManager.default,base=root.standardizedFileURL.path+"/"
        for url in files+records.map({$0.0}) {
            let path=url.standardizedFileURL.path
            guard let allowed=([root]+additionalRoots).first(where:{path.hasPrefix($0.standardizedFileURL.path+"/")}),!url.pathComponents.contains(".."),
                  url.resolvingSymlinksInPath().standardizedFileURL.path ==
                    allowed.resolvingSymlinksInPath().appendingPathComponent(String(path.dropFirst(allowed.standardizedFileURL.path.count+1))).standardizedFileURL.path
            else{throw WorkError("This file is outside the app’s library: "+url.lastPathComponent)}
        }
        let existing=files.filter{fm.fileExists(atPath:$0.path)}
        if !existing.isEmpty && !ImportOwnership.canMove(existing,to:root) {
            throw WorkError("The selected project copies are stored on different volumes. Remove the files on one volume at a time.")
        }
        let original=try records.map{try Data(contentsOf:$0.0)}
        let staging=root.appendingPathComponent("Removed imports "+UUID().uuidString)
        var moved=[(from:URL,to:URL)](),written=0
        do{
            for (index,file) in files.enumerated() where fm.fileExists(atPath:file.path) {
                let path=file.standardizedFileURL.path
                let relative=path.hasPrefix(base) ? String(path.dropFirst(base.count)):"Other library/"+String(index)+"/"+file.lastPathComponent
                let destination=staging.appendingPathComponent(relative)
                try fm.createDirectory(at:destination.deletingLastPathComponent(),withIntermediateDirectories:true)
                try fm.moveItem(at:file,to:destination);moved.append((file,destination))
            }
            for (url,data) in records {try data.write(to:url,options:.atomic);written+=1}
            if !moved.isEmpty {try trash(staging)}
        }catch{
            var recoveryError:Error?
            for item in moved.reversed() {
                do{try fm.moveItem(at:item.to,to:item.from)}catch{recoveryError=error}
            }
            for i in (0..<written).reversed() {
                do{try original[i].write(to:records[i].0,options:.atomic)}catch{recoveryError=error}
            }
            if let recoveryError {throw WorkError("Removal failed and recovery was incomplete. Staging folder: \(staging.path)\n"+recoveryError.localizedDescription)}
            if fm.fileExists(atPath:staging.path){try fm.removeItem(at:staging)}
            throw error
        }
    }
}
