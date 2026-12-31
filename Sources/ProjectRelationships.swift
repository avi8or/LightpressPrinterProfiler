import Foundation

// Two impressions may have the same bytes or link to the same file. Only the saved slot identifies the occurrence.
struct ProjectReading {
    let project:UUID,file:WorkFile,slot:URL
    static let unavailable=WorkError("Lightpress couldn’t verify the saved reading. Restore the original project or reopen the reading in Manage Files.")

    func owner(in current:ProfileProject,folder:URL,packages:[(URL,WorkRecord)])throws->(URL,WorkRecord)? {
        guard current.id==project,file.ext=="ti3",file.digest != nil else{throw Self.unavailable}
        func matches(_ root:URL,_ member:WorkFile)->Bool {
            member.id==file.id && member.digest==file.digest &&
                OpenWork.ownedMember(member,root).standardizedFileURL.path==slot.standardizedFileURL.path
        }
        if ProjectFolderExport.directFiles(current).contains(where:{matches(folder,$0)}) {return nil}
        guard let owner=packages.first(where:{root,record in
            record.project==project && record.files.contains(where:{matches(root,$0)})
        }) else{throw Self.unavailable}
        return owner
    }

    struct Version {
        let original:WorkFile,chart:String?,importedCondition:[String:String]?
    }

    func version(in current:ProfileProject,folder:URL,packages:[(URL,WorkRecord)])throws->Version {
        let local=packages.filter{$0.1.project==project}
        let owner=try owner(in:current,folder:folder,packages:local)
        let files=owner?.1.files ?? ProjectFolderExport.directFiles(current)
        guard var original=files.first(where:{$0.id==file.id && $0.digest==file.digest}) else{throw Self.unavailable}
        if let (root,record)=owner {
            let work=OpenWork(record:record,urls:Dictionary(record.files.map{($0.id,OpenWork.member($0,root))},uniquingKeysWith:{a,_ in a}))
            original.requiredPatchRoles=work.requiredRoles(for:original)
        }
        if current.verificationFitApprovals?[file.id.uuidString] != nil {original.verificationOnly=true}
        let source=ProjectFileSource.current(in:current,records:local.map(\.1))[file.id.uuidString]
        let target=current.recordedChart(for:original,records:local.map(\.1)) ?? source?.print?.targetSHA256
        if original.requiredPatchRoles==nil,let target {
            let designs=Explorer.loadDesigns(for:current,folder:folder,packages:local).filter{$0.file.digest==target}
            if designs.contains(where:\.requiresRoles) {original.requiredPatchRoles = .review}
        }else if original.requiredPatchRoles==nil,let record=owner?.1,
                 record.requiredRoleTargets?.isEmpty==false || record.files.contains(where:{$0.name=="patch-roles.csv"}) {
            // Changed bytes can no longer establish which chart governed a legacy reading.
            original.requiredPatchRoles = .review
        }
        return Version(original:original,chart:target,importedCondition:source?.importedCondition)
    }

    func open(in current:ProfileProject,folder:URL,packages:[(URL,WorkRecord)])throws->OpenWork {
        let local=packages.filter{$0.1.project==project},records=local.map(\.1),key=file.id.uuidString
        var work:OpenWork
        if let (package,_)=try owner(in:current,folder:folder,packages:local) {
            work=try OpenWork.package(package)
            guard work.record.project==project,work.problems.isEmpty,
                  work.record.files.contains(where:{$0.id==file.id && $0.digest==file.digest && $0.name==file.name}) else{throw Self.unavailable}
        }else{
            guard let original=ProjectFolderExport.directFiles(current).first(where:{$0.id==file.id && $0.digest==file.digest}) else{throw Self.unavailable}
            let url=try ProjectFolderExport.input(original,in:folder)
            guard try OpenWork.stream(url).digest==file.digest else{throw Self.unavailable}
            let record=WorkRecord(name:original.name,files:[original],project:project,projectName:current.title)
            work=OpenWork(record:record,urls:[file.id:url])
            if LinkedAsset.id(at:slot)==file.id {work.linkSlots[file.id]=slot}
        }
        let (history,conflicts)=WorkRecord.projectedAttempts(among:records)
        guard !conflicts.contains(key) else{throw Self.unavailable}
        var attempts=work.record.acquisitionAttempts ?? [],pending=[file.id],visited=Set<UUID>()
        while let id=pending.popLast() {
            guard visited.insert(id).inserted else{continue}
            for attempt in history where attempt.rawFile==id {
                if !attempts.contains(where:{$0.id==attempt.id}) {attempts.append(attempt)}
                if let prior=attempt.priorFileID {pending.append(prior)}
            }
        }
        if !attempts.isEmpty {work.record.acquisitionAttempts=attempts}
        let sources=ProjectFileSource.current(in:current,records:records)
        var assigned=work.record.fileSources ?? [:]
        for id in visited {assigned[id.uuidString]=sources[id.uuidString]}
        if !assigned.isEmpty {work.record.fileSources=assigned}
        let chartDigest=current.recordedChart(for:file,records:records) ?? sources[key]?.print?.targetSHA256
        let assignment=work.record.targets[key]
        if let id=assignment.flatMap(UUID.init(uuidString:)) {
            guard let target=work.record.files.first(where:{$0.id==id && $0.ext=="ti2"}),
                  chartDigest==nil || chartDigest==target.digest else{throw WorkError(PatchRoleSource.problem)}
        }else if let chartDigest {
            let all=Explorer.loadDesigns(for:current,folder:folder,packages:local)
            var candidates=all.filter{$0.file.digest==chartDigest}
            if let chart=current.chart,chart.sessions.contains(where:{$0.file.id==file.id}) {
                candidates.removeAll{$0.file.id != chart.target.id}
            }else if let job=sources[key]?.print {
                candidates=ProjectRelationships.designs(for:job,in:candidates)
            }
            guard candidates.count==1,let chart=candidates.first else{throw WorkError(PatchRoleSource.problem)}
            for (member,url) in [(chart.file,chart.url)]+chart.companions {
                guard try OpenWork.stream(url).digest==member.digest else{throw Self.unavailable}
            }
            try work.attach(chart)
            work.record.targets[key]=chart.file.id.uuidString
        }
        guard let table=try WorkTable.read(try work.url(file)).first,table.sourceDigest==file.digest else{throw Self.unavailable}
        work.preservePatchRoles(for:file,table:table)
        if assignment=="none" {work.record.targets[key]="none"}
        work.record.refreshBuildSources(in:current)
        work.record.mode="File";work.record.tableIndex=0;work.record.selected=file.id
        work.managedReading=self
        return work
    }
}

extension WorkRecord {
    /// Inferred legacy IDs stay in memory because a saved match could outlive its evidence
    static func projectedAttempts(among records:[WorkRecord])->(history:[AcquisitionAttempt],conflicts:Set<String>) {
        var history=records.flatMap{$0.acquisitionAttempts ?? []}
        var seen=Set<UUID>(),repeated=Set<UUID>(),unclaimed=Set<String>()
        for hit in history where hit.usable {
            if let file=hit.rawFile {
                if !seen.insert(file).inserted {repeated.insert(file)}
            }else if let hash=hit.rawSHA256 {unclaimed.insert(hash)}
        }
        guard !repeated.isEmpty || !unclaimed.isEmpty else{return (history,[])}
        var matches=[UUID:UUID](),conflicts=Set<String>()
        for record in records {
            for file in record.files where file.ext=="ti3" {
                guard repeated.contains(file.id) || file.digest.map(unclaimed.contains)==true else{continue}
                do {
                    if let hit=try checkedAcquisition(for:file,among:records),hit.rawFile==nil {matches[hit.id]=file.id}
                }catch{conflicts.insert(file.id.uuidString)}
            }
        }
        for i in history.indices where history[i].rawFile==nil && history[i].usable {
            history[i].rawFile=matches[history[i].id]
        }
        return (history,conflicts)
    }
    /// Local identifications remain editable. Borrowed print history keeps its original owner.
    mutating func transferProject(to destination:ProfileProject) {
        if let project,project != destination.id {
            for (key,source) in fileSources ?? [:] where source.confirmedIn==project {
                fileSources?[key]?.confirmedIn=destination.id
            }
        }
        project=destination.id;projectName=destination.title
        retainImportedConditions(in:destination)
    }
    mutating func retainImportedConditions(in project:ProfileProject) {
        guard let conditions=project.importedReadingConditions else{return}
        let current=ProjectFileSource.current(in:project,records:[self])
        for file in files where file.ext=="ti3" {
            let key=file.id.uuidString
            if conditions[key] != nil {
                if fileSources==nil {fileSources=[:]}
                fileSources?[key]=current[key]
            }
        }
    }
    func isSavedValidation(check:SavedCheck,in folder:URL)->Bool {
        let file=files.first{$0.id==check.readings}
        if checked==nil {
            guard let file,evidence==file.id,name=="Check · "+file.name else{return false}
        }
        guard let file else{return true}
        if acquisitionAttempts?.contains(where:{$0.rawFile==file.id && $0.usable && $0.simulated==true})==true {return false}
        if check.table==0,let info=file.readingInfo {return !info.simulated}
        let slot=OpenWork.ownedMember(file,folder)
        let status=LinkedAsset.availability(at:slot,deferHash:Thread.isMainThread)
        guard !status.isUnavailable,let tables=try? WorkTable.read(status.location,indexOnly:check.table==0),
              tables.indices.contains(check.table),tables[check.table].sourceDigest==file.digest else{return true}
        return !tables[check.table].simulated
    }
}

/// Each reuse records the source project ID and a title for when that project is unavailable
struct ProjectFileSource:Codable {
    struct Use:Codable {
        let project:UUID, title:String, item:String, name:String, copied:Date
    }
    var path:[Use]=[]
    var print:PrintJobSnapshot?
    var mode:String?
    var measured:Date?
    var confirmedIn:UUID?
    var comparisonOnly:Bool?
    var importedCondition:[String:String]?

    static func differentPaper(_ original:[String:String],_ current:[String:String])->Bool {
        ["paperName","paperManufacturer","paperSide"].contains{key in
            PrintJobSnapshot.known(original[key]) && PrintJobSnapshot.known(current[key]) &&
                original[key]?.trimmingCharacters(in:.whitespacesAndNewlines) != current[key]?.trimmingCharacters(in:.whitespacesAndNewlines)
        }
    }

    func conflicts(with project:ProfileProject)->Bool {
        guard let print else{return importedCondition != nil}
        if let importedCondition {
            guard PrintJobSnapshot.known(project.condition["paperName"]),PrintJobSnapshot.known(print.condition["paperName"]) else{return true}
            for key in ["paperManufacturer","paperSide"] where PrintJobSnapshot.known(importedCondition[key]) &&
                PrintJobSnapshot.known(project.condition[key]) && !PrintJobSnapshot.known(print.condition[key]) {return true}
        }
        return PrintJobSnapshot.conflict(print.condition,project.condition)
    }
    /// Local print identifications come from the current project, including any cleared since the check
    static func current(in project:ProfileProject,records:[WorkRecord])->[String:Self] {
        var sources=[String:Self]()
        for record in records {
            for (key,var source) in record.fileSources ?? [:] {
                if source.confirmedIn==project.id {source.print=nil;source.confirmedIn=nil}
                let imported=source.importedCondition ?? sources[key]?.importedCondition
                if sources[key]?.print==nil || source.print != nil {sources[key]=source}
                sources[key]?.importedCondition=imported
            }
        }
        for (key,condition) in project.importedReadingConditions ?? [:] {
            sources[key,default:Self()].importedCondition=condition
        }
        for revision in project.revisions {
            guard let file=revision.originalReadings,let job=revision.originalConfirmation?.recordedPrint else{continue}
            let key=file.id.uuidString
            sources[key,default:Self()].print=job
            sources[key]?.confirmedIn=nil
        }
        for (key,id) in project.confirmedPrints ?? [:] {
            guard let job=project.printJobs?.first(where:{$0.id==id}) else{continue}
            sources[key,default:Self()].print=job
            sources[key]?.confirmedIn=project.id
        }
        let jobs=Dictionary(((project.printJobs ?? [])+records.flatMap{$0.printJobs ?? []}).map{($0.id,$0)},uniquingKeysWith:{first,_ in first})
        var continued=[String:Set<String>]()
        let (attempts,ambiguous)=WorkRecord.projectedAttempts(among:records)
        for attempt in attempts where attempt.usable {
            guard let key=attempt.rawFile?.uuidString else{continue}
            if let id=attempt.printJobID,let captured=jobs[id] {
                sources[key,default:Self()].print=captured
                sources[key]?.confirmedIn=nil
            }
            if let prior=attempt.priorFileID {continued[prior.uuidString,default:[]].insert(key)}
        }
        for key in ambiguous {
            sources[key,default:Self()].print=nil
            sources[key]?.confirmedIn=nil
        }
        var conflicts=[String]()
        for (key,source) in sources {
            let limited=ambiguous.contains(key) || source.conflicts(with:project)
            sources[key]?.comparisonOnly=limited
            if limited {conflicts.append(key)}
        }
        // A later print assignment cannot clear restrictions on rows retained by chartread -r
        while let key=conflicts.popLast() {
            for child in continued[key] ?? [] where sources[child]?.comparisonOnly != true {
                sources[child,default:Self()].comparisonOnly=true
                conflicts.append(child)
            }
        }
        return sources
    }
}

struct ProjectRelationships {
    typealias Item=ProjectInventoryItem
    struct Reading {
        let file:WorkFile,url:URL
        let target:String?
        let source:ProjectFileSource

        func openForMeasurement(in project:ProfileProject,chart:ImportedTargetDesign?,
                                load:(ProfileProject)throws->ProjectMeasurements?)throws->ProfileProject {
            var chosen=project
            let reference=chart?.file.name ?? target.map{"TI2 · "+String($0.prefix(10))} ?? "TI2"
            let missing=WorkError("Couldn’t verify “"+reference+"” for “"+file.name+"”. Restore the original TI2 and its patch files in Manage Files.")
            if let target {
                guard let chart,chart.file.digest==target,(try? chosen.chooseDesign(chart)) != nil else{throw missing}
            }
            // Reopening the raw URL would give the TI3 a new identity without its print or fitting restrictions
            let key=file.id.uuidString
            chosen.useInputs(chart:target,readings:key,for:4)
            let unavailable=WorkError("Couldn’t verify “"+file.name+"”. Restore the original TI3 in Manage Files or select the continued scan in Measure & Review.")
            guard let digest=file.digest,var data=try load(chosen),let selected=data.resolveSelection(key) else{throw unavailable}
            if selected.file.id==file.id {
                guard selected.file.digest==digest else{throw unavailable}
            }else{
                guard let history=data.sessions.history[selected.file.id]?.filter(\.usable),
                      history.contains(where:{$0.rawFile==selected.file.id && $0.rawSHA256==selected.file.digest}),
                      history.contains(where:{
                          ($0.rawFile==file.id && $0.rawSHA256==digest) || ($0.priorFileID==file.id && $0.priorReadingsSHA256==digest)
                      }) else{throw unavailable}
            }
            data.selection=selected
            guard data.target?.file.id==chart?.file.id else{throw missing}
            chosen.useInputs(chart:target,readings:selected.file.id.uuidString,for:4)
            return chosen
        }
    }
    enum Destination {
        case target(ImportedTargetDesign), reading(Reading), profile(ProjectRevision), print(PrintJobSnapshot)
        case validation(URL,SavedCheck), spot(SpotCheck)
    }
    let project:ProfileProject
    let folder:URL,packages:[(URL,WorkRecord)]
    private(set) var items=[Item]()
    private(set) var destinations=[String:Destination]()
    private(set) var external=[String:(UUID,String)]()
    private var indices=[String:Int]()
    private var targets=[String:[ImportedTargetDesign]]()
    private var assignedCharts=[UUID:Set<UUID>]()
    private var legacyCharts=[String:String]()
    private var profiles=[UUID:String]()
    private var readings=[UUID:String]()
    private var sources=[String:ProjectFileSource]()
    private var byDigest=[String:Set<String>]()

    static func chartID(_ file:WorkFile)->String {"chart/"+(file.digest ?? "")+"/"+file.id.uuidString}
    static func printID(_ id:UUID)->String {"print/"+id.uuidString}
    static func readingID(_ id:UUID)->String {"reading/"+id.uuidString}
    private static func date(_ date:Date)->String {date.formatted(date:.abbreviated,time:.shortened)}
    static func settings(_ condition:[String:String])->[(String,String)] {
        (PrintJobSnapshot.fields+PrintJobSnapshot.details).compactMap{key,label in
            guard let value=condition[key],PrintJobSnapshot.known(value) else{return nil}
            return (label,value)
        }
    }
    func item(_ id:String)->Item? {indices[legacyCharts[id] ?? id].map{items[$0]}}
    func designs(for job:PrintJobSnapshot)->[ImportedTargetDesign] {
        Self.designs(for:job,in:targets[job.targetSHA256] ?? [])
    }
    static func designs(for job:PrintJobSnapshot,in sources:[ImportedTargetDesign])->[ImportedTargetDesign] {
        let candidates=sources.filter{$0.file.digest==job.targetSHA256}
        guard candidates.count>1,!job.pages.isEmpty else{return candidates}
        let matched=candidates.filter{design in
            job.pages.allSatisfy{page in
                design.companions.contains{file,url in
                    file.name==page.name && file.digest==page.sha256 && design.pages.contains(url)
                }
            }
        }
        // A print may use substitute files, so an unmatched chart needs an operator decision
        return matched.isEmpty ? candidates:matched
    }
    func designs(for reading:Reading)->[ImportedTargetDesign] {
        guard let hash=reading.target else{return []}
        let candidates=targets[hash] ?? []
        if let ids=assignedCharts[reading.file.id] {
            guard ids.count==1 else{return []}
            return candidates.filter{ids.contains($0.file.id)}
        }
        if let job=reading.source.print {return designs(for:job)}
        return candidates
    }
    private static func onlyChart(_ designs:[ImportedTargetDesign])->String? {
        designs.count==1 ? chartID(designs[0].file):nil
    }
    func sourceInfo(_ id:String)->ProjectFileSource {sources[id] ?? ProjectFileSource()}
    func existingUse(of id:String,from source:Self)->String? {
        guard let row=source.item(id) else{return nil}
        if row.kind == .target,item(row.id) != nil {return row.id}
        // Two prints can have identical files, so trace reuse by project and occurrence
        let history=source.sourceInfo(id).path
        var ancestors=Set(history.map{$0.project.uuidString+"/"+$0.item}+[source.project.id.uuidString+"/"+row.id])
        for (old,current) in source.legacyCharts where current==row.id {
            ancestors.insert(source.project.id.uuidString+"/"+old)
        }
        return items.first{candidate in
            candidate.kind==row.kind && (ancestors.contains(project.id.uuidString+"/"+candidate.id) ||
                sourceInfo(candidate.id).path.contains{ancestors.contains($0.project.uuidString+"/"+$0.item)})
        }?.id
    }
    private mutating func append(_ item:Item,_ action:Destination) {
        guard indices[item.id]==nil else{return}
        indices[item.id]=items.count;items.append(item);destinations[item.id]=action
    }
    private mutating func link(_ a:String?,_ forward:String,_ b:String?,_ reverse:String){
        guard let a,let b,a != b,let i=indices[a],let j=indices[b] else{return}
        if !items[i].links.contains(where:{$0.0==forward && $0.1==b}) {items[i].links.append((forward,b))}
        if !items[j].links.contains(where:{$0.0==reverse && $0.1==a}) {items[j].links.append((reverse,a))}
    }
    private mutating func outside(_ key:String,_ label:String,_ projectID:UUID,_ other:String){
        guard let index=indices[key],projectID != project.id else{return}
        let id=projectID.uuidString+"/"+other
        guard !items[index].links.contains(where:{$0.1==id}) else{return}
        external[id]=(projectID,other)
        items[index].links.append((label,id))
    }

    private static func measurementFiles(in p:ProfileProject,folder:URL,local:[(URL,WorkRecord)])->[(WorkFile,URL)] {
        var inputs=[(WorkFile,URL)]()
        let direct=(p.chart?.sessions.map(\.file) ?? [])+(p.extraReadings ?? [])+p.revisions.compactMap(\.originalReadings)
        inputs += direct.map{($0,folder)}
        for (root,record) in local {
            for file in record.files where file.ext=="ti3" && !record.isBuildSubset(file) && !record.isComparisonEvidence(file) {
                inputs.append((file,root))
            }
        }
        var seen=Set<UUID>()
        return inputs.filter{seen.insert($0.0.id).inserted}
    }

    static func originalMeasurements(at url:URL,in project:ProfileProject,folder:URL,packages:[(URL,WorkRecord)])throws->ProjectMeasurements? {
        let local=packages.filter{$0.1.project==project.id},path=url.resolvingSymlinksInPath()
        let matches=measurementFiles(in:project,folder:folder,local:local).filter{file,root in
            OpenWork.member(file,root).resolvingSymlinksInPath()==path
        }
        guard let (file,_)=matches.first else{return nil}
        guard matches.count==1 else{throw WorkError("Several project measurements link to this TI3. Select the intended set in Measure & Review, then choose Use as Original.")}
        // The file picker can return a TI3 from another chart with different exclusions
        var selection=project
        selection.activeTarget=project.recordedChart(for:file,records:local.map(\.1))
        selection.useInputs(chart:selection.activeTarget,readings:file.id.uuidString,for:4)
        let designs=Explorer.loadDesigns(for:selection,folder:folder,packages:local)
        guard let measurements=try Explorer.loadMeasurements(selection,folder:folder,designs:designs,packages:local),
              measurements.selection?.file.id==file.id else{
            throw WorkError("Reopen the selected TI3 and its chart in Measure & Review to verify the original readings.")
        }
        return measurements
    }

    struct PrintReading {
        let file:WorkFile,slot:URL,name:String
        let origin:String
        var label:String {name+" · "+origin+(file.digest==nil ? " · filename only":"")}

        func verifiedURL()throws->URL {
            let asset=LinkedAsset.availability(at:slot)
            guard !asset.isUnavailable,try file.digest.map({try OpenWork.stream(asset.location).digest==$0}) ?? true else{
                throw WorkError("The original "+file.name+" is unavailable or changed. Locate the saved readings in Manage Files.")
            }
            return asset.location
        }
    }

    static func printReadings(_ job:UUID,in p:ProfileProject,folder:URL,packages:[(URL,WorkRecord)])->[PrintReading] {
        let local=packages.filter{$0.1.project==p.id},records=local.map(\.1)
        let sources=ProjectFileSource.current(in:p,records:records)
        let attempts=WorkRecord.projectedAttempts(among:records).history.filter{$0.usable && $0.printJobID==job}
        let acquired=Set(attempts.compactMap(\.rawFile)),simulated=Set(attempts.filter{$0.simulated==true}.compactMap(\.rawFile))
        return measurementFiles(in:p,folder:folder,local:local).compactMap{file,root in
            let key=file.id.uuidString
            guard let source=sources[key],source.print?.id==job else{return nil}
            let origin:String
            if simulated.contains(file.id) || file.readingInfo?.simulated==true {origin="Simulated"}
            else if acquired.contains(file.id) {origin="Acquired"}
            else {origin=source.confirmedIn != nil ? "Confirmed":"Recorded"}
            let name=p.readingNames?[key] ?? WorkRecord.readingsTitle(file,among:records)
            return PrintReading(file:file,slot:OpenWork.ownedMember(file,root),name:name,origin:origin)
        }
    }

    init(_ p:ProfileProject, folder:URL, designs:[ImportedTargetDesign], packages:[(URL,WorkRecord)], projects:[ProfileProject]) {
        project=p;self.folder=folder
        let local=packages.filter{$0.1.project==p.id},records=local.map(\.1)
        self.packages=local
        let (history,ambiguous)=WorkRecord.projectedAttempts(among:records)
        let attempts=history.filter(\.usable)
        let sessions=ReadingSessions(attempts,packages:local)
        let origin=ProjectFileSource.current(in:p,records:records)
        if let chart=p.chart {
            for session in chart.sessions {assignedCharts[session.file.id,default:[]].insert(chart.target.id)}
        }
        for record in records {
            for (file,target) in record.targets {
                if let id=UUID(uuidString:file),let chart=UUID(uuidString:target) {assignedCharts[id,default:[]].insert(chart)}
            }
        }
        for design in designs {
            if let hash=design.file.digest {targets[hash,default:[]].append(design)}
        }
        for design in designs {
            guard let hash=design.file.digest else{continue}
            let key=Self.chartID(design.file)
            let repeated=(targets[hash]?.count ?? 0)>1
            if !repeated {legacyCharts["chart/"+hash]=key}
            let pages=design.pages.map(\.lastPathComponent)
            let title=design.file.name+(repeated ? " · "+String(design.file.id.uuidString.prefix(8)):"")
            var row=Item(id:key,kind:.target,title:title,detail:pages.isEmpty ? "Patch reference":"\(pages.count) printable "+(pages.count==1 ? "file":"files"))
            row.origin="Recorded"
            row.fields=[("File",design.file.name)]+pages.map{("Print file",$0)}
            if repeated {row.fields.append(("Reference",design.url.path))}
            if p.chart?.target.id==design.file.id {row.location=OpenWork.ownedMember(design.file,folder)}
            else if let root=local.first(where:{$0.1.files.contains(design.file)})?.0 {row.location=OpenWork.ownedMember(design.file,root)}
            else {row.location=design.url}
            row.openTitle="Open in Record Print";row.reusable=true
            append(row,.target(design))
            sources[key]=origin[design.file.id.uuidString]
        }
        var jobs=[UUID:PrintJobSnapshot]()
        for job in (p.printJobs ?? [])+records.flatMap({$0.printJobs ?? []}) where jobs[job.id]==nil {
            jobs[job.id]=job
            let key=Self.printID(job.id)
            var row=Item(id:key,kind:.print,title:job.name,detail:Self.date(job.printed))
            row.origin="Recorded"
            row.fields=Self.settings(job.condition)+job.pages.map{("Printed file",$0.name)}
            if !job.inspection.isEmpty {row.fields.append(("Inspection",job.inspection))}
            let matches=self.designs(for:job)
            if !matches.isEmpty && p.printJobs?.contains(where:{$0.id==job.id})==true {row.openTitle="Open Print Record"}
            if matches.count>1 {row.fields.append(("Target","Several references match. Choose one when opening this record."))}
            append(row,.print(job))
            link(key,"Target",Self.onlyChart(matches),"Printed as")
        }
        let inputs=Self.measurementFiles(in:p,folder:folder,local:local)
        let files=Dictionary(inputs.map{($0.0.id,$0.0)},uniquingKeysWith:{a,_ in a})
        for (file,root) in inputs {
            let key=Self.readingID(file.id)
            readings[file.id]=key
            if let hash=file.digest {byDigest[hash,default:[]].insert(key)}
            let scan=ambiguous.contains(file.id.uuidString) ? nil:sessions.history[file.id]?.last(where:{$0.rawFile==file.id}) ?? attempts.first{$0.rawFile==file.id}
            var source=origin[file.id.uuidString] ?? ProjectFileSource()
            if let captured=scan?.printJobID.flatMap({jobs[$0]}) {source.print=captured;source.confirmedIn=nil}
            source.mode=source.mode ?? scan?.mode ?? file.readingInfo?.mode
            source.measured=source.measured ?? scan?.date
            let slot=OpenWork.ownedMember(file,root)
            let availability=LinkedAsset.availability(at:slot,deferHash:Thread.isMainThread)
            let url=availability.location
            let chart=source.print?.targetSHA256 ?? p.recordedChart(for:file,records:records)
            let complete=p.chart?.sessions.first{$0.file.id==file.id}
            let name=p.readingNames?[file.id.uuidString] ?? (scan==nil ? source.path.last?.name ?? file.name:WorkRecord.readingsTitle(file,among:records))
            let sim=scan?.simulated ?? complete?.simulated ?? file.readingInfo?.simulated ?? false
            var parts=[String]()
            if let count=scan?.observations ?? complete?.count ?? file.readingInfo?.count {parts.append("\(count) patches")}
            if let date=source.measured {parts.append(Self.date(date))}
            if let mode=source.mode {parts.append(mode)}
            if sim {parts.append("Simulated")}
            let prior=sessions.superseded.contains(file.id)
            if prior {parts.append("Earlier reading")}
            let partial=scan?.outcome == .partial || (complete != nil && complete?.count != p.chart?.count)
            if partial {parts.append("Incomplete")}
            if source.comparisonOnly==true {parts.append("Comparison only")}
            if let status=p.verificationStatus(of:file) {parts.append(status)}
            let input=Reading(file:file,url:url,target:chart,source:source)
            var row=Item(id:key,kind:.measurement,title:name,detail:parts.isEmpty ? file.name:parts.joined(separator:" · "))
            row.location=slot
            row.fields=[("File",file.name),("Reading ID",file.id.uuidString)]
            if let condition=source.importedCondition,source.comparisonOnly==true {
                row.fields.append(("Imported paper",condition["paperName"] ?? "Different paper"))
                row.fields.append(("Use","Comparison only. Identify a print made with this project’s settings before building."))
            }
            if let hash=file.digest {row.fields.append(("SHA-256 prefix",String(hash.prefix(10))))}
            if let print=source.print {
                row.origin=source.confirmedIn != nil ? "Confirmed":"Recorded"
                row.fields.append(("Print",print.name+" · "+Self.date(print.printed)))
                row.fields += Self.settings(print.condition)
            }else{
                let candidates=jobs.values.filter{$0.targetSHA256==chart}
                if candidates.count==1,let only=candidates.first {
                    row.origin="Suggested";row.fields.append(("Possible print",only.name+" · unconfirmed"))
                }else{row.origin="Unknown";row.fields.append(("Print","Not identified"))}
            }
            if availability.isUnavailable && availability.state != .checking {row.fields.append(("File unavailable","Locate it in Manage Files."))}
            else if !prior {row.openTitle="Open in Measure & Review";row.reusable = !sim && !partial}
            row.confirmable=scan?.printJobID==nil && (source.print==nil || source.confirmedIn==p.id) && !sim && !prior
            append(row,.reading(input));sources[key]=source
            link(key,"Target",Self.onlyChart(self.designs(for:input)),"Readings")
            if let print=source.print {link(key,"Measured from",Self.printID(print.id),"Readings")}
        }
        for revision in p.revisions {
            let key="profile/"+revision.id.uuidString
            profiles[revision.id]=key
            let occurrence=revision.occurrence ?? revision.id
            profiles[occurrence]=key
            let title=p.profileLabel(revision)+(p.currentProfile?.id==revision.id ? " · Current":"")
            var row=Item(id:key,kind:.profile,title:title,detail:Self.date(revision.added))
            row.origin="Recorded";row.fields=[("File",revision.name)]
            if let package=revision.keptWork {
                if let (root,record)=local.first(where:{$0.0.deletingPathExtension().lastPathComponent==package.uuidString}),
                   let file=record.files.first(where:{$0.id==occurrence}) {
                    row.location=OpenWork.ownedMember(file,root)
                }
            }else{
                row.location=folder.appendingPathComponent("Revisions/"+revision.id.uuidString+"/"+revision.name)
            }
            row.reusable=row.location != nil
            sources[key]=origin[occurrence.uuidString]
            row.openTitle="Open in Validate"
            append(row,.profile(revision))
            link(key,"Original readings",revision.originalReadings.flatMap{readings[$0.id]},"Original for")
        }
        for (root,record) in local {
            for (profileID,key) in profiles {
                let ref=profileID.uuidString
                if let fit=record.candidateFits?[ref] {
                    link(key,"Built from",readings[fit.source],"Used to build")
                    if let hash=fit.chartSHA256 {
                        let matches=(targets[hash] ?? []).filter{fit.chart==nil || fit.chart==$0.file.id}
                        link(key,"Target",Self.onlyChart(matches),"Profile")
                    }
                    if let index=indices[key],let profile=record.files.first(where:{$0.id==profileID}) {
                        for file in record.files where record.isBuildSubset(file) &&
                            (file.id==fit.actual || file.id==fit.unaveraged || profile.dependencies?.contains(file.id)==true) {
                            let field=file.id==fit.actual ? "Fitted rows":file.id==fit.unaveraged ? "Before averaging":"Build subset"
                            if !items[index].fields.contains(where:{$0.0==field && $0.1==file.name}) {
                                items[index].fields.append((field,file.name))
                            }
                        }
                    }
                }else if let source=record.buildInputs[ref] {link(key,"Build readings",readings[source],"Used to build")}
            }
            for (key,cut) in record.joinedCuts ?? [:] {
                for member in cut.members {link(UUID(uuidString:key).flatMap{readings[$0]},"Includes",readings[member.raw],"Joined into")}
            }
            for (key,merge) in record.roundMerges ?? [:] {
                for hash in [merge.baselineSHA256,merge.roundSHA256] {
                    if let match=byDigest[hash],match.count==1 {link(UUID(uuidString:key).flatMap{readings[$0]},"Includes",match.first,"Combined into")}
                }
            }
            for (n,check) in (record.checks ?? []).enumerated() where record.isSavedValidation(check:check,in:root) {
                let key="validation/"+root.lastPathComponent+"/\(n)"
                let label=profiles[check.profile].flatMap{item($0)?.title} ?? record.files.first{$0.id==check.profile}?.name ?? record.name
                let name=readings[check.readings].flatMap{item($0)?.title} ?? files[check.readings]?.name ?? "Unknown readings"
                let date=record.checked.map(Self.date) ?? "Date not recorded"
                var row=Item(id:key,kind:.validation,title:label+" · "+name,detail:date+" · "+check.relationshipLabel)
                row.origin="Recorded"
                row.fields=[("Profile",label),("Readings",name),("Evidence",check.relationshipLabel)]
                if let o=check.origin {
                    row.fields.append(("Print source",o.kind.rawValue))
                    if !o.reference.isEmpty {row.fields.append(("Reference",o.reference))}
                }
                for group in check.populations ?? [] {
                    row.fields.append((group.population.label,String(format:"%d patches · median %.2f · worst %.2f ΔE00",group.count,group.median,group.maximum)))
                }
                row.openTitle="Open Saved Check"
                append(row,.validation(root,check))
                link(key,"Profile",profiles[check.profile],"Checked in")
                link(key,"Readings",readings[check.readings],"Used in check")
            }
        }
        for spot in p.spotChecks ?? [] {
            let key="spot/"+spot.id.uuidString
            var row=Item(id:key,kind:.spot,title:spot.name ?? spot.file,detail:Self.date(spot.date)+" · \(spot.patches) patches")
            row.origin="Recorded";row.fields=[("File",spot.file),("Condition",spot.condition),("Mean",String(format:"%.2f ΔE00",spot.mean))]
            let status=spot.status(in:folder)
            row.fields.append(("Readings",status.detail))
            row.openTitle=status.available ? "Show in Finder":"Locate…"
            append(row,.spot(spot))
            if let hash=spot.referenceSHA256 {
                if let occurrence=spot.referenceOccurrence {
                    if let input=readings[occurrence],byDigest[hash]?.contains(input)==true {link(key,"Compared with",input,"Spot check")}
                }else if let set=byDigest[hash],set.count==1 {link(key,"Compared with",set.first,"Spot check")}
            }
        }
        let names=Dictionary(projects.map{($0.id,$0.title)},uniquingKeysWith:{a,_ in a})
        for (id,source) in sources {
            for hop in source.path {
                let name=names[hop.project] ?? hop.title
                if let index=indices[id] {items[index].fields.append(("Added from",name+" · "+hop.name+" · "+Self.date(hop.copied)))}
                if names[hop.project] != nil {outside(id,"Source project · "+name,hop.project,hop.item)}
            }
        }
        for (_,record) in packages {
            guard let owner=record.project,owner != p.id,let name=names[owner] else{continue}
            for file in record.files {
                guard let source=record.fileSources?[file.id.uuidString] else{continue}
                let id:String?
                if file.isProfile {
                    id=projects.first{$0.id==owner}?.revisions.first{$0.occurrence==file.id}.map{"profile/"+$0.id.uuidString}
                }else if file.ext=="ti2" {id=Self.chartID(file)}
                else if file.ext=="ti3" {id=Self.readingID(file.id)}
                else {continue}
                for hop in source.path where hop.project==p.id {
                    if let id {outside(legacyCharts[hop.item] ?? hop.item,"Used in · "+name,owner,id)}
                }
            }
        }
        for index in items.indices where items[index].kind == .profile {
            if !items[index].links.contains(where:{["Built from","Build readings","Original readings"].contains($0.0)}) {
                items[index].fields.append(("Build readings","Unknown. This project has no record of the training data."))
            }
        }
    }
}
