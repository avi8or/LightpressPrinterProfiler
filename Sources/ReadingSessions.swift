import Foundation

/// Stored packages remain immutable evidence. The project picker exposes the last usable
/// file of each continuation; two independent reads of identical bytes are still two sets.
struct ReadingSessions {
    let attempts:[AcquisitionAttempt]
    var superseded=Set<UUID>(),history=[UUID:[AcquisitionAttempt]](),headForPrior=[UUID:Set<UUID>]()
    var mirrorIDs=[UUID:UUID]()

    init(_ records:[AcquisitionAttempt]) {
        var seen=Set<UUID>()
        attempts=records.filter{seen.insert($0.id).inserted}.sorted{$0.date < $1.date}
        let usable=attempts.filter{$0.usable && $0.rawFile != nil}
        let byID=Dictionary(uniqueKeysWithValues:usable.map{($0.id,$0)})
        let byDigest=Dictionary(grouping:usable){$0.rawSHA256 ?? ""}
        var previous=[UUID:AcquisitionAttempt]()
        for attempt in usable {
            guard let hash=attempt.priorReadingsSHA256 else{continue}
            let candidates=(byDigest[hash] ?? []).filter{p in
                p.id != attempt.id && p.date <= attempt.date && p.targetSHA256==attempt.targetSHA256
                    && p.printJobID==attempt.printJobID && p.mode==attempt.mode
                    && p.simulated==attempt.simulated && (attempt.priorFileID==nil || p.rawFile==attempt.priorFileID)
            }
            if let id=attempt.parentAttemptID {
                if let exact=byID[id],candidates.contains(where:{$0.id==id}){previous[attempt.id]=exact}
            }else if candidates.count==1{previous[attempt.id]=candidates[0]}
            if let prior=attempt.priorFileID,prior != attempt.rawFile {superseded.insert(prior)}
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
                if let old=attempt.priorFileID {headForPrior[old,default:[]].insert(file)}
            }
        }
    }

    /// The immutable head is the commit point. If a previous application exit interrupted
    /// updating the Finder-visible file, the next open repairs it from that exact checkpoint.
    static func currentFile(for input:ProjectMeasurements.Input,session:UUID,in folder:URL)throws->URL {
        let fm=FileManager.default
        let home=folder.appendingPathComponent("Readings/Sessions/"+session.uuidString,isDirectory:true)
        let current=home.appendingPathComponent("Current.ti3")
        guard let digest=input.file.digest else{throw WorkError("The reading has no verified checkpoint.")}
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
        guard try OpenWork.stream(staged).digest==digest else{throw WorkError("The session checkpoint changed while publishing the current reading.")}
        // rename atomically replaces the directory entry and never follows an old current-file symlink.
        if rename(staged.path,current.path) != 0 {throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO)}
        return current
    }
}
