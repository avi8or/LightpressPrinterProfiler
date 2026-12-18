import Foundation

extension ProfileProject {
    func confirmedPrint(for file:WorkFile)->PrintJobSnapshot? {
        guard let id=confirmedPrints?[file.id.uuidString] else{return nil}
        return printJobs?.first{$0.id==id}
    }
    /// A partial scan can match multiple layouts. Return only a recorded association.
    func recordedChart(for file:WorkFile,records:[WorkRecord])->String? {
        if let digest=readingTargets?[file.id.uuidString] ?? confirmedPrint(for:file)?.targetSHA256 {return digest}
        if let chart,chart.sessions.contains(where:{$0.file.id==file.id}) {return chart.target.digest}
        let digests=Set(records.compactMap{record->String? in
            if let assignment=record.targets[file.id.uuidString] {
                return record.files.first{$0.id.uuidString==assignment}?.digest
            }
            return record.acquisition(for:file,sha256:file.digest)?.targetSHA256
        })
        return digests.count==1 ? digests.first:nil
    }
}

struct ProjectChart:Codable,Equatable {
    struct Session:Codable,Equatable {
        let file:WorkFile
        let count:Int
        var simulated:Bool?
    }
    let target:WorkFile
    let count:Int
    var sessions=[Session]()

    init(file:WorkFile,chart:WorkTable)throws {
        guard chart.kind=="CTI2",let id=chart.fields.firstIndex(of:"SAMPLE_ID"),
              let rgb=chart.indices(rgbFields),!chart.rows.isEmpty,
              Set(chart.rows.map{$0[id]}).count==chart.rows.count,
              chart.rows.allSatisfy({!$0[id].trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && chart.values($0,rgb)?.allSatisfy{(0...100).contains($0)}==true})
        else {throw WorkError("Choose an RGB .ti2 target with a unique ID and RGB values for each patch.")}
        target=file;count=chart.rows.count
    }

    mutating func importReadings(_ file:WorkFile,table:WorkTable,folder:URL)throws {
        guard let chart=try WorkTable.read(OpenWork.member(target,folder),indexOnly:true).first,
              chart.sourceDigest==target.digest else{throw WorkError("“"+target.name+"” has changed. Restore the original target before adding “"+file.name+"”.")}
        try Self.check(table,against:chart)
        sessions.append(Session(file:file,count:table.rows.count,simulated:table.simulated))
    }

    static func check(_ table:WorkTable,against chart:WorkTable?)throws {
        guard !table.rows.isEmpty,PrinterChannels(table) != nil,let map=ColumnMap.standard(table) else {
            throw WorkError("Choose an RGB, CMY or CMYK printer .ti3 with measured Lab or XYZ values.")
        }
        _=try map.samples(table)
        if let chart,!ChartMatch.assess(table,chart).verified {throw WorkError("These measurements do not match the selected target. Check the patch IDs, RGB values and chart locations.")}
    }
}

extension ProfileProject {
    struct ToolInputs:Codable,Equatable {
        var chart:String?
        var chartID:UUID?
        var generatedReference:GeneratedReference?
        var readings=[String:String]()
        var selectedReading:String? {readings[chart ?? "no-target"]}
    }
    var currentInputs:ToolInputs {
        ToolInputs(chart:activeTarget,chartID:activeChartID,generatedReference:activeGeneratedReference,
                   readings:measurementSelection ?? [:])
    }
    mutating func continueToMeasure(from design:ImportedTargetDesign)throws {
        try chooseDesign(design)
        let previous=toolInputs?[4]
        let same=previous?.chart==activeTarget && previous?.chartID==activeChartID && previous?.generatedReference==activeGeneratedReference
        useInputs(chart:activeTarget,readings:same ? previous?.selectedReading:"",for:4)
    }

    // Restore each tool’s chart and readings into the shared selection used by older project readers
    mutating func useInputs(chart:String?,readings:String?,for stage:Int) {
        if activeTarget != chart {activeTarget=chart}
        let key=chart ?? "no-target"
        if let readings {
            if measurementSelection==nil {measurementSelection=[:]}
            measurementSelection?[key]=readings
        }
        guard (4...7).contains(stage) else{return}
        var choice=toolInputs?[stage] ?? ToolInputs()
        choice.chart=chart
        choice.generatedReference=activeGeneratedReference
        choice.chartID=activeGeneratedReference==nil ? activeChartID:nil
        if let readings {choice.readings[key]=readings}
        if toolInputs==nil {toolInputs=[:]}
        toolInputs?[stage]=choice
    }

    mutating func restoreInputs(for stage:Int) {
        guard (4...6).contains(stage),let choice=toolInputs?[stage] else{return}
        useInputs(choice,for:stage)
    }

    mutating func useInputs(_ choice:ToolInputs,for stage:Int) {
        if activeTarget != choice.chart {activeTarget=choice.chart}
        activeGeneratedReference=choice.generatedReference.flatMap{targets.indices.contains($0.folderIndex) ? $0:nil}
        activeChartID=activeGeneratedReference==nil ? choice.chartID:nil
        useInputs(chart:choice.chart,readings:choice.selectedReading,for:stage)
    }

    mutating func rememberInputs(_ data:ProjectMeasurements,for stage:Int) {
        guard (4...6).contains(stage) else{return}
        let previous=toolInputs?[stage]?.readings[data.key]
        let selection=data.selection?.file.id.uuidString ?? previous ?? (data.sets.isEmpty ? nil:"")
        useInputs(chart:data.target?.file.digest,readings:selection,for:stage)
    }
}

struct ProjectMeasurements {
    struct Input {
        let file:WorkFile,url:URL,table:WorkTable
        init(_ file:WorkFile,_ url:URL,indexOnly:Bool=false)throws {
            guard let table=try WorkTable.read(url,indexOnly:indexOnly).first,table.sourceDigest==file.digest else{throw WorkError(file.name+" has changed since import.")}
            self.file=file;self.url=url;self.table=table
        }
    }
    private let activeTarget:Input?
    private var assigned=[UUID:(Input,ImportedTargetDesign)]()
    private var activePatchFiles=[(WorkFile,URL)](),activeRequiresRoles=false
    init(target:Input?) {activeTarget=target}
    private var assignment:(Input,ImportedTargetDesign)? {selection.flatMap{assigned[$0.file.id]}}
    var target:Input? {assignment?.0 ?? activeTarget}
    var sets=[Input](),issues=[String]()
    var selection:Input?
    var reference:(WorkFile,URL)?
    var patchFiles:[(WorkFile,URL)] {
        get {assignment?.1.companions ?? activePatchFiles}
        set {activePatchFiles=newValue}
    }
    var rolesRequired:Bool {
        get {assignment?.1.requiresRoles ?? activeRequiresRoles}
        set {activeRequiresRoles=newValue}
    }
    mutating func bindTargets(_ bindings:[UUID:ImportedTargetDesign])throws {
        var loaded=[UUID:Input]()
        for input in sets {
            guard let source=bindings[input.file.id] else{continue}
            guard source.file.digest==activeTarget?.file.digest else{throw WorkError("The chart assigned to "+input.file.name+" is missing. Reopen the original target before building.")}
            if source.requiresRoles,!source.companions.contains(where:{$0.0.name=="patch-roles.csv"}) {
                throw WorkError("The target assigned to "+input.file.name+" needs patch-roles.csv. Restore the original before building.")
            }
            let reference=try loaded[source.file.id] ?? Input(source.file,source.url)
            loaded[source.file.id]=reference
            assigned[input.file.id]=(reference,source)
        }
    }
    mutating func restrictToActiveChart(among designs:[ImportedTargetDesign],including copies:Set<UUID>=[]) {
        guard let file=activeTarget?.file,designs.contains(where:{$0.file.id != file.id && $0.file.digest==file.digest}) else{return}
        if sets.contains(where:{assigned[$0.file.id]==nil}) {
            issues.append("Several charts share this layout. Import unassigned readings with their matching TI2 to identify the print and patch roles.")
        }
        sets.removeAll{
            guard let assigned=assigned[$0.file.id]?.0.file.id else{return true}
            return assigned != file.id && !copies.contains(assigned)
        }
        if let selection,!sets.contains(where:{$0.file.id==selection.file.id}) {self.selection=nil}
    }
    var unfinishedScans=Set<String>()
    private(set) var sources=[String:ProjectFileSource]()
    var comparisonOnly:Bool {
        guard let selection else{return false}
        return sources[selection.file.id.uuidString]?.comparisonOnly==true
    }
    mutating func bindSources(in project:ProfileProject,records:[WorkRecord]) {
        sources=ProjectFileSource.current(in:project,records:records)
    }
    var sessions=ReadingSessions([]),currentFiles=[UUID:URL]()
    var forBuild:Self {
        var result=self
        result.sets=sets.filter(canBuild)
        if !result.sets.contains(where:{$0.file.id==selection?.file.id}) {result.selection=nil}
        return result
    }
    func currentURL(_ input:Input)->URL {currentFiles[input.file.id] ?? input.url}
    mutating func restoreSessionFiles(in folder:URL,project:ProfileProject,packages:[(URL,WorkRecord)]) {
        currentFiles.removeAll()
        for input in sets {
            guard let id=sessions.mirrorIDs[input.file.id],ownsScan(input,in:folder,packages:packages) else{continue}
            do {currentFiles[input.file.id]=try ReadingSessions.currentFile(for:input,session:id,in:folder)}
            catch {
                let name=project.readingNames?[input.file.id.uuidString] ?? input.file.name
                let session=String(id.uuidString.prefix(8))
                issues.append(name+" · "+session+" · Couldn’t update Current.ti3. Using the saved checkpoint “"+input.url.lastPathComponent+"”. "+failureDetail(error))
            }
        }
    }
    func ownsScan(_ input:Input,in folder:URL,packages:[(URL,WorkRecord)])->Bool {
        let id=input.file.id
        guard sessions.mirrorIDs[id] != nil,sources[id.uuidString]?.path.isEmpty != false else{return false}
        return packages.contains{package,record in
            guard record.acquisitionAttempts?.contains(where:{$0.usable && $0.rawFile==id})==true,
                  let raw=record.files.first(where:{$0.id==id && $0.digest==input.file.digest}) else{return false}
            let slot=OpenWork.ownedMember(raw,package)
            return ProjectFolderExport.regularMember(slot,in:folder) && slot.resolvingSymlinksInPath().path==input.url.resolvingSymlinksInPath().path
        }
    }
    mutating func selectForTool(_ stage:Int,in project:ProfileProject) {
        // Record Print follows the selected chart’s pages even if an earlier TI3 shares its layout
        if stage==3 {selection=nil;return}
        guard (5...7).contains(stage) else{return}
        if let key=project.toolInputs?[stage]?.readings[self.key] {
            selection=resolveSelection(key)
        }else if sets.count>1 {
            selection=nil
        }
    }
    func resolveSelection(_ key:String?)->Input? {
        if let key {
            if let id=UUID(uuidString:key) {
                if let exact=sets.first(where:{$0.file.id==id}){return exact}
                if let heads=sessions.headForPrior[id],heads.count==1{return sets.first{heads.contains($0.file.id)}}
            }
            let hits=sets.filter{$0.file.digest==key}
            if hits.count==1{return hits[0]}
            let prior=sessions.attempts.filter{$0.rawSHA256==key}.compactMap(\.rawFile)
            let heads=Set(prior.flatMap{sessions.headForPrior[$0] ?? []})
            if heads.count==1{return sets.first{heads.contains($0.file.id)}}
            // An empty key records a declined choice, so only nil allows automatic selection
            return nil
        }
        return sets.count==1 ? sets[0]:nil
    }
    var key:String {target?.file.digest ?? "no-target"}
    var simulated:Bool {selection?.table.simulated ?? false}
    var ready:Bool {
        selection.map(canBuild) ?? false
    }
    func isFitSource(_ input:Input)->Bool {
        input.file.verificationOnly != true && input.file.comparisonEvidence != true &&
            sources[input.file.id.uuidString]?.comparisonOnly != true && !input.table.simulated
    }
    private func canBuild(_ input:Input)->Bool {isFitSource(input) && isComplete(input)}
    func isComplete(_ input:Input)->Bool {
        if let receipt=sessions.history[input.file.id]?.last(where:{$0.usable && $0.rawFile==input.file.id}) {return receipt.outcome == .complete}
        if let hash=input.file.digest,unfinishedScans.contains(hash){return false}
        return target.map{$0.table.rows.count==input.table.rows.count} ?? true
    }
    mutating func include(_ file:WorkFile,_ url:URL,unassigned:Bool=false) {
        // Identical readings can come from separate impressions of the same chart
        guard !sessions.superseded.contains(file.id),!sets.contains(where:{$0.file.id==file.id}) else{return}
        do{
            let input=try Input(file,url)
            if unassigned,let target,!ChartMatch.assess(input.table,target.table).verified {return}
            try ProjectChart.check(input.table,against:unassigned ? nil:target?.table)
            sets.append(input)
        }catch{
            let detail=failureDetail(error,at:url)
            issues.append(detail.prefix(while:{$0 != "\n"}).contains(file.name) ? detail:file.name+" · "+detail)
        }
    }
    func work(for project:UUID)throws->OpenWork {
        guard let selection else{throw WorkError("Select a project measurement set.")}
        var work=OpenWork(record:WorkRecord(name:selection.file.name))
        for input in [target,selection].compactMap({$0}) {
            guard try OpenWork.stream(input.url).digest==input.file.digest else{throw WorkError(input.file.name+" has changed since import.")}
            work.record.files.append(input.file);work.urls[input.file.id]=input.url
        }
        if let reference {work.record.files.append(reference.0);work.urls[reference.0.id]=reference.1}
        if let target {
            for (file,url) in patchFiles where work.urls[file.id]==nil {
                work.record.files.append(file);work.urls[file.id]=url
            }
            work.depend(target.file,on:patchFiles.map{$0.0})
            if rolesRequired{work.record.requiredRoleTargets=[target.file.id]}
        }
        if let source=sources[selection.file.id.uuidString] {work.record.fileSources=[selection.file.id.uuidString:source]}
        work.record.project=project;work.record.targets[selection.file.id.uuidString]=target?.file.id.uuidString
        work.record.selected=selection.file.id;work.record.mode="File"
        return work
    }
}
