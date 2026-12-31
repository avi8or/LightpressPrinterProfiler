import Foundation

/// Each continuation exposes its last usable file. Independent scans can share a digest.
struct ReadingSessions {
    let attempts:[AcquisitionAttempt]
    var superseded=Set<UUID>(),history=[UUID:[AcquisitionAttempt]](),headForPrior=[UUID:Set<UUID>]()
    var mirrorIDs=[UUID:UUID]()
    var issues=[String]()

    init(_ records:[AcquisitionAttempt],packages:[(URL,WorkRecord)]=[]) {
        var seen=Set<UUID>()
        attempts=records.filter{seen.insert($0.id).inserted}.sorted{$0.date < $1.date}
        let usable=attempts.filter{$0.usable && $0.rawFile != nil}
        let byID=Dictionary(uniqueKeysWithValues:usable.map{($0.id,$0)})
        let byDigest=Dictionary(grouping:usable){$0.rawSHA256 ?? ""}
        let acquired=Set(usable.compactMap(\.rawFile)).union(packages.flatMap{($0.1.acquisitionAttempts ?? []).compactMap(\.rawFile)})
        func sameCondition(_ parent:AcquisitionAttempt,_ child:AcquisitionAttempt)->Bool {
            if parent.mode==child.mode {return true}
            guard parent.mode==ChartAcquisition.native,parent.outcome == .partial,
                  child.parentAttemptID==parent.id,let id=child.priorFileID,id==parent.rawFile else{return false}
            for (folder,record) in packages {
                guard let file=record.files.first(where:{$0.id==id && $0.digest==parent.rawSHA256}),
                      let input=try? ProjectMeasurements.Input(file,OpenWork.member(file,folder),indexOnly:true) else{continue}
                return ChartAcquisition.declaredMode(input.table)==child.mode &&
                    (try? WorkRecord.checkedMode(of:file,table:input.table,among:packages.map(\.1)))==child.mode
            }
            return false
        }
        var previous=[UUID:AcquisitionAttempt](),imported=[UUID:UUID]()
        for attempt in usable {
            guard let hash=attempt.priorReadingsSHA256 else{continue}
            let candidates=(byDigest[hash] ?? []).filter{p in
                p.id != attempt.id && p.rawFile != attempt.rawFile && p.date <= attempt.date && p.targetSHA256==attempt.targetSHA256
                    && p.printJobID==attempt.printJobID
                    && p.simulated==attempt.simulated && (attempt.priorFileID==nil || p.rawFile==attempt.priorFileID)
                    && sameCondition(p,attempt)
            }
            if let id=attempt.parentAttemptID {
                if let exact=byID[id],candidates.contains(where:{$0.id==id}){previous[attempt.id]=exact}
            }else if candidates.count==1{previous[attempt.id]=candidates[0]}
            if previous[attempt.id]==nil {
                if let prior=attempt.priorFileID,attempt.parentAttemptID==nil,!acquired.contains(prior) {
                    // An imported partial TI3 has no acquisition receipt of its own.
                    imported[attempt.id]=prior
                    superseded.insert(prior)
                }else if attempt.parentAttemptID != nil || attempt.priorFileID != nil {
                    issues.append((attempt.name ?? "Chart reading")+" · Kept checkpoints separate. The previous file, print or measurement condition could not be verified.")
                }
            }
        }
        for parent in previous.values {if let file=parent.rawFile{superseded.insert(file)}}
        let heads=usable.filter{!superseded.contains($0.rawFile!)}
        let mirrorCounts=Dictionary(grouping:heads.compactMap(\.sessionID),by:{$0}).mapValues(\.count)
        for head in heads {
            let file=head.rawFile!
            if let id=head.sessionID,mirrorCounts[id]==1 {mirrorIDs[file]=id}
            var branch=[head],visited:Set<UUID>=[head.id]
            while let last=branch.last,let parent=previous[last.id],visited.insert(parent.id).inserted {branch.append(parent)}
            let ids=Set(branch.map(\.id))
            let others=attempts.filter{attempt in
                !attempt.usable && (attempt.parentAttemptID.map(ids.contains) ?? false)
            }
            history[file]=(branch+others).sorted{$0.date < $1.date}
            for attempt in branch {
                if let old=attempt.rawFile {headForPrior[old,default:[]].insert(file)}
                if let old=imported[attempt.id] {headForPrior[old,default:[]].insert(file)}
            }
        }
    }

    /// The saved checkpoint is authoritative if publication of Current.ti3 was interrupted
    static func currentFile(for input:ProjectMeasurements.Input,session:UUID,in folder:URL)throws->URL {
        let fm=FileManager.default
        let home=folder.appendingPathComponent("Readings/Sessions/"+session.uuidString,isDirectory:true)
        let current=home.appendingPathComponent("Current.ti3")
        guard let digest=input.file.digest else{throw WorkError("No verified copy of these readings is available.")}
        if ProjectFolderExport.regularMember(current,in:folder),try OpenWork.stream(current).digest==digest{return current}
        let root=folder.resolvingSymlinksInPath().standardizedFileURL
        let relative="Readings/Sessions/"+session.uuidString
        guard root.appendingPathComponent(relative).resolvingSymlinksInPath().standardizedFileURL.path==root.appendingPathComponent(relative).path else{
            throw WorkError("The session folder points outside the project.")
        }
        try fm.createDirectory(at:home,withIntermediateDirectories:true)
        let staged=home.appendingPathComponent("."+UUID().uuidString+".ti3")
        defer{try? fm.removeItem(at:staged)}
        try fm.copyItem(at:input.url,to:staged)
        guard try OpenWork.stream(staged).digest==digest else{throw WorkError("The reading file changed while Lightpress was saving it.")}
        // rename replaces the directory entry atomically without following a destination symlink
        if rename(staged.path,current.path) != 0 {throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO)}
        return current
    }
}
