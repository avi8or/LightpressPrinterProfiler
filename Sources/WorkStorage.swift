import Foundation
import CryptoKit

/// The open directory handle identifies this package even if Finder reuses its published path
struct PublishedCandidatePackage {
    let url:URL
    private let directory:FileHandle
    private var members:Set<String>
    private var imported=[String:LinkedAsset.Stamp]()

    init(staging:URL,destination:URL,files:[WorkFile])throws{
        try FileManager.default.createDirectory(at:staging,withIntermediateDirectories:true)
        let fd=open(staging.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else{throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO)}
        directory=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        url=destination
        var names:Set<String>=["work.json","Files"]
        for file in files{
            let folder="Files/"+file.id.uuidString
            names.insert(folder);names.insert(folder+"/"+file.name)
            names.insert(folder+"/.lightpress-link");names.insert(folder+"/.lightpress-original")
        }
        members=names
    }

    init(staging:URL,destination:URL,verified work:OpenWork)throws{
        try self.init(staging:staging,destination:destination,files:work.record.files)
        // A later file in an initially empty linked slot belongs to the user
        members.formIntersection(try FileManager.default.subpathsOfDirectory(atPath:staging.path))
        for path in members {imported[path]=LinkedAsset.Stamp(staging.appendingPathComponent(path))}
    }

    private func atPublishedLocation()throws->Bool{
        var held=stat(),current=stat()
        guard fstat(directory.fileDescriptor,&held)==0 else{throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO)}
        guard lstat(url.path,&current)==0 else{
            if errno==ENOENT{return false}
            throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO)
        }
        return held.st_dev==current.st_dev && held.st_ino==current.st_ino
    }

    func withPublishedPackage<Result>(_ action:(URL)throws->Result)throws->Result{
        guard try atPublishedLocation() else{throw WorkError("The package moved or changed. To try again, put the original package back at "+url.path+".")}
        return try action(url)
    }

    func rollBackImport()throws{
        do {try withPublishedPackage{_ in try discard()}}
        catch{throw WorkError("Check the retained files at "+url.path+". "+failureDetail(error))}
    }

    func discard()throws{
        guard try atPublishedLocation() else{return}
        let fm=FileManager.default,contents=try fm.subpathsOfDirectory(atPath:url.path)
        guard contents.allSatisfy(members.contains) else{throw WorkError("The package contains additional files. Move them out before retrying removal.")}
        guard imported.allSatisfy({LinkedAsset.Stamp(url.appendingPathComponent($0.key))==$0.value}) else{
            throw WorkError("Files in the package have changed. Lightpress kept the folder for review.")
        }
        try fm.removeItem(at:url)
    }
}

struct ProfilePlacement:Codable,Equatable {
    let groupID:UUID?,name:String,fileID:UUID
}

struct PaperWhiteEdit:Codable,Equatable {
    let lab:Lab,condition:String?,source:String
}

struct WorkFile: Codable, Equatable {
    struct ReadingInfo:Codable,Equatable {
        let count:Int,mode:String?,simulated:Bool
        init(_ table:WorkTable,verifiedMode:String?=nil) {
            count=table.rows.count;mode=verifiedMode ?? ChartAcquisition.declaredMode(table);simulated=table.simulated
        }
    }
    let id: UUID
    let path: String
    var digest: String?
    var dependencies: [UUID]?
    var readingInfo:ReadingInfo?
    var comparisonEvidence:Bool?
    var verificationOnly:Bool?
    var paperWhiteEdit:PaperWhiteEdit?,paperCalibration:PrintCalibration?
    var requiredPatchRoles:PatchRoleSource?
    var name: String { (path as NSString).lastPathComponent }
    var ext: String { (name as NSString).pathExtension.lowercased() }
    var isProfile: Bool { ["icc","icm"].contains(ext) }
    var isTable: Bool { ["ti1","ti2","ti3","ti","csv","tsv","cgats","cal","it8","cie","txt"].contains(ext) }
    var isPage: Bool { ["tif","tiff"].contains(ext) }
}

struct SavedCheck:Codable,Equatable {
    let profile:UUID, readings:UUID, table:Int, relationship:String
    let mapping:ColumnMap, count:Int, median:Double?, percentile95:Double?
    let worstRow:Int?,maximum:Double?
    let transform:String
    var populations:[PatchGroupStats]?
    var origin:PatchOrigin?
    var excludedCount:Int?
    var inputSHA256:String?
    var measurementNotice:String?
    var relationshipLabel:String {PatchPopulation.relationshipLabel(relationship)}

    private struct Inputs:Encodable {
        let basis:ProfileBasis,precision:PatchPrecision,fit:CandidateFitRecord?
        let files:[String:String]
    }

    static func result(in record:WorkRecord,profile:WorkFile,evidence:WorkFile,index:Int,mapping:ColumnMap,
                       measured:(table:WorkTable,mapping:ColumnMap,basis:ProfileBasis),groups:PatchEvidence,check:ProfileCheck)throws->SavedCheck {
        let stats=groups.stats(check),summary=stats.count==1 ? stats.first:nil
        let excluded=groups.populations.filter{$0 == .mismatch}.count
        let transform="Apple ColorSync · absolute colorimetric · ICC Lab · "+measured.basis.label+" · CIEDE2000 · "+measured.table.measurementSourceLabel(measured.mapping)
        var result=Self(profile:profile.id,readings:evidence.id,table:index,relationship:groups.relationship,mapping:mapping,
                        count:check.rows.count-excluded,median:summary?.median,percentile95:summary?.percentile95,
                        worstRow:summary?.worstRow,maximum:summary?.maximum,transform:transform,populations:stats,origin:groups.origin,excludedCount:excluded)
        result.measurementNotice=groups.measurementNotice
        // A replacement can change paper white or spectral settings without changing file IDs or error totals
        let key=profile.id.uuidString,fit=record.candidateFits?[key]
        let target=record.targets[evidence.id.uuidString].flatMap(UUID.init(uuidString:))
        let ids=Set([profile.id,evidence.id,record.buildInputs[key],fit?.source,fit?.actual,fit?.unaveraged,fit?.chart,fit?.manifest,target].compactMap{$0})
        var hashes=[String:String]()
        for file in record.files where ids.contains(file.id) {hashes[file.id.uuidString]=file.digest}
        guard hashes.count==ids.count else{return result}
        let input=Inputs(basis:measured.basis,precision:groups.precision,fit:fit,files:hashes)
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        result.inputSHA256=SHA256.hash(data:try encoder.encode(input)).map{String(format:"%02x",$0)}.joined()
        return result
    }
}

struct WorkRecord: Codable {
    static func read(at manifest:URL,from snapshot:Data?=nil)throws->WorkRecord {
        do {return try readRecord(Self.self,at:manifest,from:snapshot)}
        catch {throw WorkError("Couldn’t read the saved import. "+failureDetail(error))}
    }

    var roundMerges:[String:RoundMergeReceipt]?
    var joinedCuts:[String:JoinedCutReceipt]?
    var name: String
    var files: [WorkFile] = []
    var project: UUID?
    var projectName:String?
    var profilePlacement:ProfilePlacement?
    var selected: UUID?
    var a: UUID?, b: UUID?, image: UUID?, evidence: UUID?
    var evidenceTable = 0
    var mode = "Overview", lightness = 50.0, zoom = 1.0
    var printJobs:[PrintJobSnapshot]?, acquisitionAttempts:[AcquisitionAttempt]?
    var perceptual = false, compensation = false, paper = true
    var proofPair:ProofPair?
    // Nothing reads these two, but 0.1 prereleases refuse a package without them
    var relationships: [String:String] = [:],transform = "ColorSync · D50 · relative colorimetric gamut · absolute colorimetric measurement check"
    var targets: [String:String] = [:]
    var mappings: [String:ColumnMap] = [:]
    var buildInputs: [String:UUID] = [:]
    var profileBases:[String:ProfileBasis]?
    var candidateFits:[String:CandidateFitRecord]?
    var evidenceOrigins:[String:PatchOrigin]?
    var fileSources:[String:ProjectFileSource]?
    var requiredRoleTargets:[UUID]?
    var checks:[SavedCheck]?
    /// Save Check dates the saved snapshot. Build packages can contain computed checks without a date.
    var checked:Date?
    var tableIndex = 0

    /// Averaging changes colprof’s input. The source retains the merge and its original observations.
    func originalInput(for profile:UUID)->UUID? {
        candidateFits?[profile.uuidString]?.source ?? buildInputs[profile.uuidString]
    }
    func refinement(for profile:UUID)->RoundMergeReceipt? {
        originalInput(for:profile).flatMap{roundMerges?[$0.uuidString]}
    }

    func isBuildSubset(_ file:WorkFile)->Bool {
        guard file.ext=="ti3" else{return false}
        for (profile,fit) in candidateFits ?? [:] where fit.source != file.id {
            if file.id==fit.actual || file.id==fit.unaveraged {return true}
            if file.dependencies?.contains(fit.source)==true,
               files.first(where:{$0.id.uuidString==profile})?.dependencies?.contains(file.id)==true {return true}
        }
        return false
    }
}

struct OpenWork {
    var record: WorkRecord
    var urls: [UUID:URL] = [:]
    var linkSlots:[UUID:URL]=[:]
    var importProblems:[String]=[]
    var scratch=[ScratchFolder]()
    var managedReading:ProjectReading?
    var problems:[String] {
        importProblems+record.files.compactMap{file in
            guard let slot=linkSlots[file.id],urls[file.id]==slot else{return nil}
            return "Locate "+file.name
        }
    }
    mutating func refreshLinkedFiles()->Set<UUID> {
        var changed=Set<UUID>()
        for (id,slot) in linkSlots {
            let location=LinkedAsset.resolved(slot)
            if location==slot,LinkedAsset.id(at:slot)==nil,ProjectFolderExport.regularMember(slot,in:slot.deletingLastPathComponent()) {
                linkSlots[id]=nil;changed.insert(id)
            }
            if urls[id] != location {urls[id]=location;changed.insert(id)}
        }
        return changed
    }
    mutating func add(_ url:URL, path:String? = nil) -> WorkFile {
        let item = WorkFile(id:UUID(),path:path ?? url.lastPathComponent)
        record.files.append(item); urls[item.id] = url
        return item
    }
    func url(_ file:WorkFile) throws -> URL {
        guard let url=linkSlots[file.id] ?? urls[file.id] else { throw WorkError("“\(record.name)” has no location for “\(file.path)”. Locate the original in Manage Files or add it again.") }
        return LinkedAsset.resolved(url)
    }
    static func open(_ inputs:[URL],journal:TaskJournal?=nil) throws -> OpenWork {
        if inputs.count == 1, let url=inputs.first, url.pathExtension.lowercased()=="lightpresswork" {
            var work=try package(url,journal:journal,progress:journal?.cancellation)
            journal?.phase("Checking saved target references")
            try work.bindProjectTargets(in:url)
            return work
        }
        let fm=FileManager.default
        var work=OpenWork(record:WorkRecord(name:inputs.map(\.lastPathComponent).joined(separator:" + ")))
        func discovered() {
            let count=work.record.files.count
            if count==1 || count.isMultiple(of:100) {journal?.phase("Files found · \(count)")}
        }
        for input in inputs {
            if journal?.cancellation?.isCancelled==true {throw FileOperationCancelled()}
            let keys:[URLResourceKey]=[.isRegularFileKey,.isSymbolicLinkKey,.isDirectoryKey]
            let flags=try input.resourceValues(forKeys:Set(keys))
            if flags.isRegularFile == true { _=work.add(input);discovered();continue }
            guard flags.isDirectory == true else { throw WorkError("Choose a regular file or project folder. Lightpress couldn’t open "+input.path+".") }
            var issues:[String]=[]
            guard let entries=fm.enumerator(at:input,includingPropertiesForKeys:keys,options:[.skipsHiddenFiles,.skipsPackageDescendants],errorHandler:{url,error in issues.append(failureDetail(error,at:url));return true}) else { throw WorkError("Couldn’t list the files at "+input.path+". Check the folder’s read permissions and try again.") }
            for case let file as URL in entries {
                if journal?.cancellation?.isCancelled==true {throw FileOperationCancelled()}
                do {
                    let flags=try file.resourceValues(forKeys:Set(keys))
                    guard flags.isSymbolicLink != true,flags.isRegularFile == true,let relative=file.relativePath(in:input) else {continue}
                    _=work.add(file,path:inputs.count==1 ? relative:input.lastPathComponent+"/"+relative)
                    discovered()
                } catch { issues.append(failureDetail(error,at:file)) }
            }
            work.importProblems += issues
        }
        journal?.phase("Files found · \(work.record.files.count)")
        for target in work.record.files where target.ext=="ti2" {
            if journal?.cancellation?.isCancelled==true {throw FileOperationCancelled()}
            journal?.phase("Checking target files")
            try work.bindChartArtifacts(target)
        }
        if inputs.count==2 && work.record.files.count==2 && work.record.files.allSatisfy(\.isProfile) {
            work.record.a=work.record.files[0].id;work.record.b=work.record.files[1].id;work.record.mode="Proof"
        } else if work.record.files.count==1 {
            work.record.selected=work.record.files[0].id;work.record.mode="File"
        } else { work.record.files.sort{$0.path.localizedStandardCompare($1.path) == .orderedAscending} }
        return work
    }

    // Legacy imports kept assignments only in project.json, so a standalone TI3 could turn every row into a fitting patch
    private mutating func bindProjectTargets(in package:URL)throws {
        let readings=record.files.filter{$0.ext=="ti3" && (record.targets[$0.id.uuidString]==nil || record.targets[$0.id.uuidString]=="none" && $0.requiredPatchRoles==nil)}
        let parent=package.deletingLastPathComponent(),folder=parent.deletingLastPathComponent()
        let metadata=folder.appendingPathComponent("project.json")
        guard !readings.isEmpty,let id=record.project,ProjectFolders.names.contains(parent.lastPathComponent),
              ProjectFolderExport.regularMember(metadata,in:folder) else{return}
        let project=try ProjectRecordIssue.decode(Data(contentsOf:metadata),matching:id)
        guard project.id==id else{throw WorkError("This import belongs to another project. Open its original project to check the assigned chart.")}
        for file in readings {
            let key=file.id.uuidString
            let detached=record.targets[key]=="none"
            guard let digest=project.recordedChart(for:file,records:[record]) else{continue}
            let missing=WorkError("Open these readings in the project’s Build view to use their assigned target and patch roles.")
            var charts=[ImportedTargetDesign]()
            if let chart=project.chart,chart.target.digest==digest {
                charts.append(ImportedTargetDesign(file:chart.target,folder:folder,members:[chart.target]+(project.chartCompanions ?? [])))
            }
            for index in project.targets.indices {
                let designs=try project.generatedDesigns(at:index)
                charts += designs.filter{$0.file.digest==digest}
            }
            for root in ProjectFolders.packages(in:folder) where FileManager.default.fileExists(atPath:root.path) {
                for item in try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil,options:.skipsHiddenFiles) where item.pathExtension=="lightpresswork" {
                    let json=item.appendingPathComponent("work.json")
                    guard ProjectFolderExport.regularMember(json,in:folder) else{throw missing}
                    let saved=try WorkRecord.read(at:json)
                    guard saved.project==id else{continue}
                    for target in saved.files where target.ext=="ti2" && target.digest==digest {
                        charts.append(ImportedTargetDesign(file:target,folder:item,members:saved.files,requiresRoles:saved.requiredRoleTargets?.contains(target.id)==true))
                    }
                }
            }
            guard let chart=charts.first,charts.allSatisfy({$0.file.id==chart.file.id}) else{
                if detached,let i=record.files.firstIndex(where:{$0.id==file.id}) {record.files[i].requiredPatchRoles = .review;continue}
                throw missing
            }
            for (file,url) in [(chart.file,chart.url)]+chart.companions {
                guard try OpenWork.stream(url).digest==file.digest else{throw missing}
            }
            try attach(chart)
            record.targets[key]=chart.file.id.uuidString
            preservePatchRoles(for:file)
            if detached {record.targets[key]="none"}
        }
    }

    func selection(_ selected:Set<UUID>,includeComparison:Bool)->OpenWork {
        var result=self,ids=selected
        if includeComparison {ids.formUnion([record.a,record.b,record.image,record.evidence].compactMap{$0})}
        else {
            result.record.a=nil;result.record.b=nil;result.record.image=nil;result.record.evidence=nil
            result.record.proofPair=nil
            result.record.checks=nil;result.record.checked=nil
        }
        var visited=Set<UUID>()
        // An unchecked record can repeat an ID. Opening or exporting its package reports the problem.
        let index=Dictionary(record.files.map{($0.id,$0)},uniquingKeysWith:{first,_ in first})
        var pending=Array(ids)
        while let id=pending.popLast(){
            guard visited.insert(id).inserted else{continue}
            var deps=index[id]?.dependencies ?? []
            if let input=record.buildInputs[id.uuidString]{deps.append(input)}
            if let fit=record.candidateFits?[id.uuidString]{deps += [fit.source,fit.actual]+[fit.chart,fit.manifest].compactMap{$0}}
            if let ref=record.targets[id.uuidString],let target=UUID(uuidString:ref){deps.append(target)}
            if index[id]?.ext=="ti3",record.targets[id.uuidString]==nil {deps += record.files.filter{$0.ext=="ti2"}.map(\.id)}
            ids.formUnion(deps);pending += deps
        }
        result.record.files=record.files.filter{ids.contains($0.id)}
        result.record.acquisitionAttempts=record.acquisitionAttempts?.filter{attempt in
            [attempt.rawFile,attempt.receipt,attempt.transcript].compactMap{$0}.contains(where:ids.contains)
        }
        var jobIDs=Set((result.record.acquisitionAttempts ?? []).compactMap(\.printJobID))
        for id in ids {
            if let jobs=record.roundMerges?[id.uuidString]?.printJobs {jobIDs.formUnion(jobs)}
            if let joined=record.joinedCuts?[id.uuidString] {jobIDs.formUnion(joined.members.compactMap(\.printJobID))}
        }
        let targetHashes=Set(result.record.files.filter{$0.ext=="ti2"}.compactMap(\.digest))
        result.record.printJobs=record.printJobs?.filter{jobIDs.contains($0.id) || targetHashes.contains($0.targetSHA256)}
        result.urls=urls.filter{ids.contains($0.key)}
        result.linkSlots=linkSlots.filter{ids.contains($0.key)}
        let keys=Set(ids.map(\.uuidString))
        result.record.targets=record.targets.filter{keys.contains($0.key)}
        result.record.fileSources=record.fileSources?.filter{keys.contains($0.key)}
        result.record.mappings=record.mappings.filter{keys.contains(String($0.key.prefix(36)))}
        result.record.buildInputs=record.buildInputs.filter{keys.contains($0.key)}
        result.record.profileBases=record.profileBases?.filter{keys.contains($0.key)}
        result.record.candidateFits=record.candidateFits?.filter{keys.contains($0.key)}
        result.record.requiredRoleTargets=record.requiredRoleTargets?.filter(ids.contains)
        result.record.joinedCuts=record.joinedCuts?.filter{keys.contains($0.key)}
        result.record.roundMerges=record.roundMerges?.filter{keys.contains($0.key)}
        result.record.evidenceOrigins=record.evidenceOrigins?.filter{ entry in
            let components=entry.key.split(separator:"/")
            return components.count==3 && keys.contains(String(components[0])) && keys.contains(String(components[1]))
        }
        if (!includeComparison && ["Compare","Gamut","Overlay","Proof","Check"].contains(record.mode)) || record.selected.map({!ids.contains($0)}) == true {
            result.record.selected=result.record.files.first?.id;result.record.tableIndex=0
            if !includeComparison || record.mode=="File"{result.record.mode=result.record.files.count==1 ? "File":"Overview"}
        }
        return result
    }
    mutating func depend(_ file:WorkFile,on dependencies:[WorkFile]){
        if let index=record.files.firstIndex(where:{$0.id==file.id}){record.files[index].dependencies=dependencies.map(\.id)}
    }
    static func package(_ directory:URL) throws -> OpenWork {
        try package(directory,journal:nil,progress:nil)
    }
    static func package(_ directory:URL,journal:TaskJournal?,progress:Progress?) throws -> OpenWork {
        let root=directory.resolvingSymlinksInPath().standardizedFileURL
        func safe(_ url:URL) throws -> URL {
            guard url.standardizedFileURL.path==url.resolvingSymlinksInPath().standardizedFileURL.path,
                  url.path.hasPrefix(root.path+"/"),try url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true else {throw WorkError("The package needs the original file at "+url.path+". Restore the package without shortcuts or redirected folders.")}
            return url
        }
        let manifest=try safe(root.appendingPathComponent("work.json"))
        let record=try WorkRecord.read(at:manifest)
        var work=OpenWork(record:record)
        progress?.totalUnitCount=Int64(record.files.count)
        progress?.completedUnitCount=0
        for (index,file) in record.files.enumerated() {
            if progress?.isCancelled==true {throw FileOperationCancelled()}
            journal?.phase("Checking saved file \(index+1) of \(record.files.count)")
            let problem:String?
            if work.urls[file.id] != nil {problem="reuses the ID of an earlier file"}
            else if ["",".",".."].contains(file.name) {problem="has an invalid file name"}
            else if file.digest?.count != 64 {problem="has no valid SHA-256 checksum"}
            else {problem=nil}
            if let problem {
                throw WorkError("File \(index+1) (“\(file.path)”) \(problem). Restore the original package from backup.\n"+manifest.path)
            }
            let slot=ownedMember(file,root)
            let url:URL
            if !FileManager.default.fileExists(atPath:slot.path),LinkedAsset.id(at:slot) != nil {
                let parent=slot.deletingLastPathComponent()
                guard parent.path==parent.resolvingSymlinksInPath().standardizedFileURL.path else{throw WorkError("The link for “"+file.path+"” is in a redirected folder. Restore the original package at "+root.path+".")}
                work.linkSlots[file.id]=slot
                url=LinkedAsset.resolved(slot)
                if url==slot {work.urls[file.id]=slot;progress?.completedUnitCount+=1;continue}
            }else{url=try safe(slot)}
            guard try stream(url,progress:progress).digest==file.digest else {
                throw WorkError("“\(file.path)” differs from the checksum saved for “\(record.name)”. Restore the original file or import the changed version separately.\n"+url.path)
            }
            work.urls[file.id]=url
            progress?.completedUnitCount+=1
        }
        for target in record.files where target.ext=="ti2" && work.problems.isEmpty {try work.bindChartArtifacts(target)}
        if let pair=record.proofPair,let image=work.urls[pair.image],work.problems.isEmpty {try pair.validateGeometry(at:image)}
        return work
    }
    static func member(_ file:WorkFile,_ directory:URL)->URL {LinkedAsset.resolved(ownedMember(file,directory))}
    static func ownedMember(_ file:WorkFile,_ directory:URL)->URL {
        directory.appendingPathComponent("Files").appendingPathComponent(file.id.uuidString).appendingPathComponent(file.name)
    }
    static func stream(_ url:URL, to output:FileHandle?=nil, progress:Progress?=nil)throws->(digest:String,size:Int) {
        let input=try FileHandle(forReadingFrom:url);defer{try? input.close()}
        var hash=SHA256(),size=0
        while true {
            if progress?.isCancelled == true {throw FileOperationCancelled()}
            guard let bytes=try input.read(upToCount:1024*1024),!bytes.isEmpty else{break}
            hash.update(data:bytes);try output?.write(contentsOf:bytes);size+=bytes.count
        }
        return (hash.finalize().map{String(format:"%02x",$0)}.joined(),size)
    }

    // Retry trusts a receipt only after the closed copy and source both match its digest
    func keep(to destination:URL, staging:URL, progress:Progress,ownership:ImportOwnership = .copy,copying:Set<UUID> = [],job:TaskJournal?=nil,publishing:Bool=false,replacing:Bool=false)throws {
        let fm=FileManager.default, receipt=staging.appendingPathComponent("receipt.json")
        try fm.createDirectory(at:staging,withIntermediateDirectories:true)
        var saved=(try? JSONDecoder().decode([String:String].self,from:Data(contentsOf:receipt))) ?? [:]
        var manifest=record
        let tempRoots=[fm.temporaryDirectory,URL(fileURLWithPath:"/tmp",isDirectory:true)].map{$0.resolvingSymlinksInPath().path+"/"}
        func temporary(_ url:URL)->Bool {
            let path=url.resolvingSymlinksInPath().path
            return tempRoots.contains{path.hasPrefix($0)}
        }
        let temporaryDestination=temporary(destination.deletingLastPathComponent())
        // Recompute checks from the retained inputs because the inspected files may have changed
        manifest.checks=nil
        for (index,file) in record.files.enumerated() {
            guard !progress.isCancelled else{throw FileOperationCancelled()}
            job?.phase("Adding file \(index+1) of \(record.files.count)")
            let source=try url(file), target=Self.ownedMember(file,staging)
            let key=file.id.uuidString
            var digest:String
            // Another inspector can discard its scratch files before this package is reopened
            let transient=ownership == .link && !temporaryDestination && temporary(source)
            if ownership == .link && !copying.contains(file.id) && !transient {
                digest=try LinkedAsset.install(source,id:file.id,digest:file.digest,at:target,progress:progress)
            }else if let prior=saved[key], (try? Self.stream(source,progress:progress).digest)==prior,
               (try? Self.stream(target,progress:progress).digest)==prior {digest=prior}
            else {
                try fm.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
                let temp=target.deletingLastPathComponent().appendingPathComponent(".copy-"+UUID().uuidString)
                defer {try? fm.removeItem(at:temp)}
                guard fm.createFile(atPath:temp.path,contents:nil) else {throw WorkError("Couldn’t copy “\(file.name)” into \(destination.path). Check free space and write permissions on the destination.")}
                let handle=try FileHandle(forWritingTo:temp)
                do {digest=try Self.stream(source,to:handle,progress:progress).digest;try handle.close()} catch {try? handle.close();throw error}
                guard file.digest.map({$0==digest}) ?? true else {throw WorkError("“\(source.path)” changed after inspection. Restore the original or reopen the changed file before adding it.")}
                guard try Self.stream(temp,progress:progress).digest==digest else{throw WorkError("The copy of “"+file.name+"” at "+destination.path+" differs from the original. Check the destination drive and retry.")}
                if fm.fileExists(atPath:target.path){try fm.removeItem(at:target)}
                try fm.moveItem(at:temp,to:target)
                try fm.setAttributes([.posixPermissions:0o444],ofItemAtPath:target.path)
                saved[key]=digest;try JSONEncoder().encode(saved).write(to:receipt,options:.atomic)
            }
            manifest.files[index].digest=digest;progress.completedUnitCount=Int64(index+1)
        }
        if let evidence=manifest.files.first(where:{$0.id==record.evidence}),
           let tables=try? WorkTable.read(Self.member(evidence,staging)),tables.indices.contains(record.evidenceTable) {
            let idx=record.evidenceTable,t=tables[idx],key=evidence.id.uuidString+"/\(idx)"
            // A dated check requires a result for every selected profile
            if !t.simulated,let map=record.mappings[key] ?? ColumnMap.standard(t){
                let snapshot=OpenWork(record:manifest,urls:Dictionary(uniqueKeysWithValues:manifest.files.map{($0.id,Self.member($0,staging))}))
                job?.phase("Checking profiles against measurements")
                manifest.checks=try [record.a,record.b].compactMap{ id in
                    guard let f=manifest.files.first(where:{$0.id==id}),let p=try? WorkICC(Self.member(f,staging)),p.channels==map.device.count,
                          !t.explicitlyEmissive else{return nil}
                    do {
                        let m=try snapshot.measured(evidence,table:t,index:idx,mapping:map,for:f,job:job,progress:progress)
                        let evidenceGroups=try snapshot.patchEvidence(profile:f,icc:p,evidence:evidence,table:t,index:idx,mapping:map,job:job,progress:progress)
                        let c=try ProfileCheck(p,table:m.table,mapping:m.mapping,precision:evidenceGroups.precision,basis:m.basis)
                        return try SavedCheck.result(in:manifest,profile:f,evidence:evidence,index:idx,mapping:map,measured:m,groups:evidenceGroups,check:c)
                    }catch is CancellationError {throw FileOperationCancelled()}
                    catch{
                        if record.checked != nil {throw error}
                        job?.append("Saved “"+f.name+"” without a check. "+failureDetail(error)+"\n")
                        return nil
                    }
                }
            }
        }
        if record.checked != nil {
            let expected=[record.a,record.b].compactMap{$0}
            guard !expected.isEmpty,manifest.checks?.map(\.profile)==expected else{throw WorkError("Lightpress couldn’t check every selected profile. Choose compatible printer readings and try again.")}
        }
        job?.phase(record.project==nil ? "Saving the library record":"Saving the package record")
        try JSONEncoder().encode(manifest).write(to:staging.appendingPathComponent("work.json"),options:.atomic)
        if fm.fileExists(atPath:receipt.path){try fm.removeItem(at:receipt)}
        // The enclosing project transfer may still permit cancellation after this package is staged
        if publishing {try progress.beginPublication()}
        else if progress.isCancelled {throw FileOperationCancelled()}
        guard replacing,fm.fileExists(atPath:destination.path) else{return try fm.moveItem(at:staging,to:destination)}
        // The staged folder keeps its identity, which registration checks after publication
        let prior=destination.deletingLastPathComponent().appendingPathComponent(".replaced-"+UUID().uuidString)
        try fm.moveItem(at:destination,to:prior)
        do {try fm.moveItem(at:staging,to:destination)}
        catch {
            let failure=error
            do {try fm.moveItem(at:prior,to:destination)}
            catch {throw WorkError(failureDetail(failure)+"\n\nThe earlier “"+destination.lastPathComponent+"” is now at "+prior.path+". Move it back in Finder.\n\n"+failureDetail(error))}
            throw failure
        }
        try? fm.removeItem(at:prior)
    }
}
