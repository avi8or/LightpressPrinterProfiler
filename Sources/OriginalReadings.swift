import Foundation

enum OriginalFitStorage:String,Codable {
    case project,session
    var explanation:String {
        switch self {
        case .project:return "Lightpress saves a separate TI3 copy in this project. You can move the source file after the copy finishes."
        case .session:return "This profile is borrowed. The TI3 stays in place and is used only for this selection. Keep it available and choose it again after reopening the app."
        }
    }
    var title:String {self == .project ? "Copy to Project":"Use for This Session"}
}

struct OriginalFitConfirmation:Codable,Equatable {
    let profileSHA256:String,readingsSHA256:String
    let storage:OriginalFitStorage,confirmed:Date,conflicts:[String]
    // A scan receipt or another project can identify a print absent from confirmedPrints
    var recordedPrint:PrintJobSnapshot?

    func verify(profile:String?,readings:String?)throws {
        guard profileSHA256==profile,readingsSHA256==readings else{
            throw WorkError("The ICC or TI3 differs from the pair confirmed as the original fit. Restore both files before continuing.")
        }
    }
}

struct MissingOriginalReadings:LocalizedError {
    var errorDescription:String?="This ICC has no usable embedded RGB measurements."
}

extension ProjectRevision {
    func originalURL(in folder:URL,borrowed:URL?)throws->URL? {
        guard let original=originalReadings else{return nil}
        let available=originalConfirmation?.storage != .session || borrowed != nil
        if available,let digest=original.digest,let url=borrowed ?? (try? ProjectFolderExport.input(original,in:folder)),
           (try? OpenWork.stream(url).digest)==digest {return url}
        if borrowed != nil || originalConfirmation?.storage == .session {
            throw MissingOriginalReadings(errorDescription:"The original TI3 moved or changed. Choose the same measurements again.")
        }
        throw WorkError("Restore the project copy of "+original.name+". It is missing or differs from the original measurements.")
    }
}

struct OriginalFitReview {
    let profile:URL,readings:URL,revision:ProjectRevision,storage:OriginalFitStorage
    let profileDigest:String,fitDigest:String,count:Int,conflicts:[String]
    private let selectedID:UUID?,assignedPrint:PrintJobSnapshot?,recordedPrint:PrintJobSnapshot?
    private let readingInfo:WorkFile.ReadingInfo
    var assertion:String {conflicts.isEmpty ? "I confirm this TI3 was used to build the profile.":"I checked the conflict and confirm this was the fit input."}

    init(_ url:URL,for revision:ProjectRevision,profile:URL,in project:ProfileProject,storage:OriginalFitStorage,
         data:ProjectMeasurements?,records:[WorkRecord])throws {
        let icc=try WorkICC(profile)
        try revision.verifyImport(icc.digest)
        guard icc.purpose=="Printer output",icc.space=="RGB ",
              let table=try WorkTable.read(url).first,PrinterChannels(table) == .rgb,!table.simulated,
              let hash=table.sourceDigest else{throw WorkError("Choose an RGB printer ICC and the original TI3 measured on that printer.")}
        try ProjectChart.check(table,against:nil)
        if let prior=revision.originalReadings,prior.digest != hash {throw WorkError("Choose the unchanged TI3 previously confirmed for this profile.")}
        try revision.originalConfirmation?.verify(profile:icc.digest,readings:hash)
        var warnings=Set<String>()
        let path=url.resolvingSymlinksInPath()
        let paths=data?.sets.filter{$0.url.resolvingSymlinksInPath()==path} ?? []
        let selected=paths.first{$0.file.id==data?.selection?.file.id}?.file ?? (paths.count==1 ? paths[0].file:nil)
        if paths.count>1 && selected==nil {throw WorkError("Select the exact measurement set in the project before choosing Use as Original.")}
        if let selected,selected.digest != hash {throw WorkError("The selected TI3 changed. Reopen the project measurements.")}
        if var input=data,let match=input.sets.first(where:{$0.file.digest==hash && (selected==nil || $0.file.id==selected?.id)}) {
            input.selection=match
            guard input.ready else{throw WorkError("Choose a complete measurement set eligible for building. Verification and comparison readings cannot establish the original fit.")}
            let work=try input.work(for:project.id),plan=try work.patchPlan(match.file,table:table)
            guard plan.individualCutOf<=1,plan.fitCount==table.rows.count else{
                throw WorkError("Choose the fitted TI3, excluding charts with held-out patches, controls or additional cuts.")
            }
            if let condition=plan.condition,PrintJobSnapshot.conflict(condition,project.condition) {
                warnings.insert("The selected chart’s print settings differ from the current project.")
            }
        }
        let local=records.filter{$0.project==project.id},sources=ProjectFileSource.current(in:project,records:local)
        selectedID=selected?.id
        let origin=selected.flatMap{sources[$0.id.uuidString]}
        let assignment=selected.flatMap{project.confirmedPrints?[$0.id.uuidString]}
        if let assignment,origin?.print?.id != assignment {throw WorkError("Restore the selected readings’ print record before attaching them.")}
        assignedPrint=origin?.confirmedIn==project.id ? origin?.print:nil
        recordedPrint=assignedPrint==nil ? origin?.print:nil
        let mode=try WorkRecord.checkedMode(of:selected,table:table,among:local)
        readingInfo=WorkFile.ReadingInfo(table,verifiedMode:mode)
        let direct=(project.chart?.sessions.map(\.file) ?? [])+(project.extraReadings ?? [])+project.revisions.compactMap(\.originalReadings)
        let matching=(direct+local.flatMap(\.files)).filter{file in
            file.ext=="ti3" && file.digest==hash && (selected==nil || selected?.id==file.id)
        }
        for file in matching {
            guard project.applyingFitApproval(to:file).verificationOnly != true,file.comparisonEvidence != true,
                  sources[file.id.uuidString]?.comparisonOnly != true else{
                throw WorkError("This TI3 is restricted to verification or comparison. Choose the original fitting data from the correct print setup.")
            }
        }
        for previous in project.revisions where previous.originalConfirmation?.profileSHA256==icc.digest && previous.originalConfirmation?.readingsSHA256 != hash {
            warnings.insert("Another revision of this ICC identifies a different TI3 as the fit input.")
        }
        for record in records {
            let matches=record.files.filter{$0.ext=="ti3" && $0.digest==hash}
            if record.project==project.id {
                for file in matches where selected==nil || selected?.id==file.id {
                    if record.isBuildSubset(file),record.candidateFits?.values.contains(where:{$0.actual==file.id}) != true {
                        throw WorkError("This TI3 contains excluded or unaveraged readings. Choose the file supplied to the fit.")
                    }
                    var active=record
                    active.files=record.files.map(project.applyingFitApproval)
                    active.fileSources=sources
                    try active.requireBuildInput(file,table:table)
                }
            }
            for candidate in record.files where candidate.isProfile && candidate.digest==icc.digest {
                if let actual=record.candidateFits?[candidate.id.uuidString]?.actual,
                   let fitted=record.files.first(where:{$0.id==actual}),let expected=fitted.digest,expected != hash {
                    if candidate.id==(revision.occurrence ?? revision.id) {
                        throw WorkError("The saved build for this revision used different measurements. Choose its fitting file “"+fitted.name+"”.")
                    }
                    warnings.insert("A saved build of the same ICC identifies a different fitting file, “"+fitted.name+"”.")
                }
                for check in record.checks ?? [] where check.profile==candidate.id && matches.contains(where:{$0.id==check.readings}) {
                    if let origin=check.origin,origin.kind != .unknown {
                        warnings.insert("A saved check for this ICC identifies these readings as “"+origin.kind.rawValue+"”.")
                    }else if let population=PatchPopulation(rawValue:check.relationship),![.fit,.embeddedMatch,.unknown].contains(population) {
                        warnings.insert("A saved check for this ICC identifies these readings as “"+population.label+"”.")
                    }
                }
            }
        }
        self.profile=profile;readings=url;self.revision=revision;self.storage=storage
        profileDigest=icc.digest;fitDigest=hash;count=table.rows.count;conflicts=warnings.sorted()
    }

    func attach(in folder:URL,confirmed:Bool)throws->ProjectRevision {
        guard confirmed else{throw WorkError("Confirm the original fit input before attaching readings.")}
        guard try OpenWork.stream(profile).digest==profileDigest else{throw WorkError("The ICC changed. Review the profile again.")}
        let id=storage == .project ? UUID():(selectedID ?? UUID())
        let file=WorkFile(id:id,path:readings.lastPathComponent,digest:fitDigest,readingInfo:readingInfo)
        let source=readings.resolvingSymlinksInPath()
        let changed=WorkError("The TI3 changed. Review the readings again.")
        guard try source.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true else{throw changed}
        if storage == .project {
            let fm=FileManager.default,dest=OpenWork.ownedMember(file,folder)
            let directory=dest.deletingLastPathComponent(),files=directory.deletingLastPathComponent()
            try fm.createDirectory(at:files,withIntermediateDirectories:true)
            var info=stat()
            guard lstat(files.path,&info)==0,info.st_mode & S_IFMT == S_IFDIR else{throw WorkError("Restore the project’s Files folder before attaching readings.")}
            try fm.createDirectory(at:directory,withIntermediateDirectories:false)
            do {
                try fm.copyItem(at:source,to:dest)
                guard ProjectFolderExport.regularMember(dest,in:folder),try OpenWork.stream(dest).digest==fitDigest else{throw changed}
            }catch{
                if ProjectFolderExport.regularMember(dest,in:folder) {_=unlink(dest.path)}
                _=rmdir(directory.path)
                throw error
            }
        }else if try OpenWork.stream(source).digest != fitDigest {
            throw changed
        }
        var copy=revision
        copy.originalReadings=file
        copy.originalConfirmation=OriginalFitConfirmation(profileSHA256:profileDigest,readingsSHA256:fitDigest,storage:storage,confirmed:Date(),conflicts:conflicts,recordedPrint:recordedPrint)
        return copy
    }
    func register(_ updated:ProjectRevision,in project:inout ProfileProject)throws {
        guard storage == .project,let index=project.revisions.firstIndex(of:revision),
              let original=updated.originalReadings,updated.id==revision.id,original.digest==fitDigest else{
            throw WorkError("The profile changed. Choose the original measurements again.")
        }
        if let selectedID {
            guard project.confirmedPrints?[selectedID.uuidString]==assignedPrint?.id,
                  assignedPrint.map({project.printJobs?.contains($0)==true}) ?? true else{
                throw WorkError("The print record changed. Choose the original measurements again.")
            }
            // Identical TI3 files can have different print assignments
            if let assignedPrint {project.confirmedPrints?[original.id.uuidString]=assignedPrint.id}
        }
        project.revisions[index]=updated
    }
    func discardCopy(_ updated:ProjectRevision,in folder:URL) {
        guard storage == .project,let file=updated.originalReadings,file.digest==fitDigest else{return}
        let dest=OpenWork.ownedMember(file,folder)
        guard ProjectFolderExport.regularMember(dest,in:folder),(try? OpenWork.stream(dest).digest)==fitDigest else{return}
        if unlink(dest.path)==0 {_=rmdir(dest.deletingLastPathComponent().path)}
    }
}
