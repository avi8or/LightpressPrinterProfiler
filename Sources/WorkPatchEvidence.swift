import Foundation

enum PatchPopulation:String,Codable,CaseIterable {
    case fit="Build fit"
    case omitted="Omitted from build"
    case embeddedMatch="Matches embedded training table · origin unverified"
    case holdout="Same-sheet holdout · unseen recipe"
    case familiarHoldout="Same-sheet holdout · fitted recipe"
    case control="Printed control"
    case fresh="Independent check · unseen recipe"
    case familiar="Independent check · fitted recipe"
    case withinRun="Other impression · same run"
    case reread="Same-spot reread"
    case diagnostic="Diagnostic probe"
    case unknown="Relationship unknown"
    case unknownFit="Separate print · fit ancestry unknown"
    case mismatch="Different print condition"
    /// Raw values are stored population keys. Holdout labels refer to the chart because it can span sheets.
    var label:String {
        switch self {
        case .holdout:return "Characterization-chart holdout · unseen printer values"
        case .familiarHoldout:return "Characterization-chart holdout · printer values used in the build"
        case .fresh:return "Independent check · unseen printer values"
        case .familiar:return "Independent check · printer values used in the build"
        case .unknownFit:return "Separate print · original readings unknown"
        default:return rawValue
        }
    }
    static func relationshipLabel(_ recorded:String)->String {
        switch recorded {
        case "Characterization-chart holdout · unseen recipe":return holdout.label
        case "Characterization-chart holdout · fitted recipe":return familiarHoldout.label
        default:return PatchPopulation(rawValue:recorded)?.label ?? recorded
        }
    }
    var isFreshCheck:Bool {self == .fresh || self == .familiar}
    var isIndependentLocalEvidence:Bool {isFreshCheck || self == .diagnostic}
}

struct PatchOrigin:Codable,Equatable {
    enum Kind:String,Codable,CaseIterable {
        case unknown="Source not recorded", separate="Separate print run · same condition", sameRun="Other impression on the same run", reread="Rereading the same printed spots", mismatch="Different print condition"
    }
    let kind:Kind
    let reference:String
    var verifiedAcquisition:Bool?
}

struct PatchGroupStats:Codable,Equatable {
    let population:PatchPopulation,count:Int
    let median:Double,percentile95:Double,maximum:Double,worstRow:Int
    // Below 20 samples, nearest-rank P95 equals the maximum
    var displayPercentile95:Double? {count<RefineEvidence.percentileFloor ? nil:percentile95}
    var maxControlVariation:Double?
    var fittedRecipes:Int?,unseenRecipes:Int?,sourceCounts:[String:Int]?
}

struct PatchEvidence {
    let populations:[PatchPopulation]
    let precision:PatchPrecision
    let recipeSeen:[Bool?], physicalSources:[String]
    var independentControls=Set<Int>()
    var controlVariation:[Int:Double]=[:]
    var controlIssue:String?
    var measurementNotice:String?
    let origin:PatchOrigin?
    var relationship:String {
        let groups=Set(populations)
        guard groups.count==1,let group=groups.first else{return "Mixed evidence"}
        return group == .unknownFit ? group.rawValue:group.label
    }
    func detail(for row:Int)->String {
        let group=populations[row]
        let values=recipeSeen[row].map{$0 ? "printer values used in the build":"unseen printer values"} ?? "original readings unknown"
        switch group {
        case .fresh,.familiar,.unknownFit:return group.label+(measurementNotice.map{" · "+$0} ?? "")
        case .holdout,.familiarHoldout:return group.label
        case .fit:return origin?.verifiedAcquisition==true ? group.label+" · "+physicalSources[row]:group.label
        case .reread,.withinRun,.mismatch:return group.label+" · "+values
        default:return group.label+" · "+values+" · "+physicalSources[row]
        }
    }
    func stats(_ check:ProfileCheck)->[PatchGroupStats] {
        let groups=Dictionary(grouping:check.rows){populations[$0.index]}
        return PatchPopulation.allCases.compactMap{ key in
            guard key != .mismatch,let rows=groups[key],let worst=rows.first else{return nil}
            let errors=Array(rows.reversed()).map(\.error)
            let sources=Dictionary(grouping:rows){physicalSources[$0.index]}.mapValues(\.count)
            return PatchGroupStats(population:key,count:rows.count,median:(errors[(errors.count-1)/2]+errors[errors.count/2])/2,percentile95:errors[Int(ceil(0.95*Double(rows.count)))-1],maximum:worst.error,worstRow:worst.index,maxControlVariation:rows.compactMap{controlVariation[$0.index]}.max(),fittedRecipes:rows.filter{recipeSeen[$0.index]==true}.count,unseenRecipes:rows.filter{recipeSeen[$0.index]==false}.count,sourceCounts:sources)
        }
    }
    private struct Observation:Hashable {
        let device:[Int],lab:[Double]
        init(_ sample:(rgb:[Double],lab:Lab),precision:PatchPrecision) {
            device=precision.recipe(sample.rgb)
            lab=[sample.lab.l,sample.lab.a,sample.lab.b].map{($0*1_000_000).rounded()}
        }
    }
    // ArgyllCMS 3.5.0 cgats.c writes six significant digits, so even a full table match cannot establish provenance
    static func matchesEmbedded(_ table:WorkTable,_ fit:WorkTable)->Bool {
        guard table.fields==fit.fields,table.rows.count==fit.rows.count,!table.rows.isEmpty,
              table.metadata["COLOR_REP"]==fit.metadata["COLOR_REP"],let id=table.fields.firstIndex(of:"SAMPLE_ID"),
              Set(table.rows.map{$0[id]}).count==table.rows.count else{return false}
        let location=table.fields.firstIndex(of:"SAMPLE_LOC")
        for (sample,saved) in zip(table.rows,fit.rows) {
            for j in sample.indices where sample[j] != saved[j] {
                guard j != id,j != location,let a=Double(sample[j]),let b=Double(saved[j]),a.isFinite,b.isFinite else{return false}
                if a==b {continue}
                guard a != 0,abs(a-b)<=0.500001*pow(10,floor(log10(abs(a)))-5) else{return false}
            }
        }
        return true
    }
    static func classify(table:WorkTable,mapping:ColumnMap,plan:PatchPlan,fit:WorkTable?,fitPlan:PatchPlan?,raw:WorkTable?,rawPlan:PatchPlan?,origin:PatchOrigin?,entireFit:Bool,contributors:WorkTable?=nil,roundInputs:[RoundFitInput]=[],retainedRoles:[ChartPatchRole]?=nil,embeddedOnly:Bool=false,progress:Progress?=nil,controlLabs:((WorkTable,ColumnMap)throws->[Lab])?=nil)throws->PatchEvidence {
        if progress?.isCancelled==true {throw CancellationError()}
        let observations=try mapping.samples(table)
        guard plan.roles.count==observations.count else{throw WorkError("The chart lists \(plan.roles.count) patch roles for \(observations.count) readings. Choose the TI3 and roles from the same chart.")}
        let fitSamples=try fit.flatMap{ t in try ColumnMap.standard(t)?.samples(t) } ?? []
        let fitPrecision=fitPlan?.precision ?? PatchPrecision()
        let contributorSamples=try contributors.flatMap{t in try ColumnMap.standard(t)?.samples(t)} ?? []
        let allFitted=fitSamples+contributorSamples
        var fitted=Set(allFitted.map{Observation($0,precision:fitPrecision)})
        let nominal=PatchPrecision()
        var nominalFit=Set(allFitted.map{Observation($0,precision:nominal)})
        let rawSamples=try raw.flatMap{t in try ColumnMap.standard(t)?.samples(t)} ?? []
        var oldRoles=[Observation:Set<ChartPatchRole>](),nominalRoles=[Observation:Set<ChartPatchRole>]()
        if let rawPlan,rawPlan.roles.count==rawSamples.count{
            for (s,r) in zip(rawSamples,rawPlan.roles) {
                oldRoles[Observation(s,precision:rawPlan.precision),default:[]].insert(r)
                nominalRoles[Observation(s,precision:nominal),default:[]].insert(r)
            }
        }
        var precisions=[fitPrecision]
        if let rawPlan,!precisions.contains(rawPlan.precision){precisions.append(rawPlan.precision)}
        for input in roundInputs {
            guard let map=ColumnMap.standard(input.table),input.roles.count==input.table.rows.count else{throw WorkError("Couldn’t match the saved readings to the patch roles for this round. Restore the original TI3 and patch-roles.csv from the same round.")}
            if !precisions.contains(input.precision){precisions.append(input.precision)}
            for (sample,role) in zip(try map.samples(input.table),input.roles) {
                let observation=Observation(sample,precision:input.precision),original=Observation(sample,precision:nominal)
                oldRoles[observation,default:[]].insert(role);nominalRoles[original,default:[]].insert(role)
                if role == .fit {
                    fitted.insert(observation);nominalFit.insert(original)
                }
            }
        }
        let historical=precisions.filter{$0 != nominal}
        var seen=Set(fitted.map(\.device))
        // ICC tables can lack raster depth. Test for a shared printed code without inferring a shared observation.
        if fitPrecision==nominal,plan.precision != nominal,roundInputs.isEmpty {
            seen.formUnion(allFitted.lazy.map{plan.precision.recipe($0.rgb)})
        }
        let knownOrigin=origin?.kind ?? .unknown
        let completeMatch=embeddedOnly && fit.map{matchesEmbedded(table,$0)}==true
        let originalSource=raw?.sourceDigest != nil && raw?.sourceDigest==table.sourceDigest && raw?.sourceTableIndex==table.sourceTableIndex
        // Equal readings can belong to different patches, so use positions only for a verified split before repeat averaging
        let input=contributors ?? fit,inputSamples=contributors==nil ? fitSamples:contributorSamples
        var confirmed=retainedRoles
        if let confirmed,confirmed.count != observations.count {throw WorkError("The saved roles don’t match the number of patches in the original readings. Restore the patch roles used for this build.")}
        if originalSource,let rawPlan,rawPlan.roles.count != observations.count {
            throw WorkError("The saved patch selection doesn’t match the original readings. Restore the TI3 used for this build.")
        }
        if originalSource,!embeddedOnly,let raw,let rawPlan,let input,!inputSamples.isEmpty,
           rawSamples.count==observations.count,rawPlan.fitCount==inputSamples.count,ColumnMap.standard(table)==mapping,
           let sample=raw.fields.firstIndex(of:"SAMPLE_ID"),let fittedID=input.fields.firstIndex(of:"SAMPLE_ID") {
            let indices=rawPlan.roles.indices.filter{rawPlan.roles[$0] == .fit}
            if indices.enumerated().allSatisfy({j,i in
                raw.rows[i][sample]==input.rows[j][fittedID] &&
                Observation(rawSamples[i],precision:fitPrecision)==Observation(inputSamples[j],precision:fitPrecision)
            }) {confirmed=rawPlan.roles}
        }
        let fromBuild=originalSource || confirmed != nil
        var groups=[PatchPopulation](),knownRecipes=[Bool?](),sources=[String](),freshControls=Set<Int>()
        for (i,s) in observations.enumerated() {
            if i.isMultiple(of:1024),progress?.isCancelled==true {throw CancellationError()}
            let obs=Observation(s,precision:plan.precision)
            let original=Observation(s,precision:nominal)
            let alternatives=plan.precision==nominal ? historical.map{Observation(s,precision:$0)}:[]
            let familiar=seen.contains(obs.device) || alternatives.contains{seen.contains($0.device)}
            var priorRoles=(oldRoles[obs] ?? []).union(nominalRoles[original] ?? [])
            for alternate in alternatives{priorRoles.formUnion(oldRoles[alternate] ?? [])}
            let rawRole=priorRoles.count==1 ? priorRoles.first:nil
            let role=plan.roles[i]
            let population:PatchPopulation
            let verifiedControl=origin?.verifiedAcquisition==true && knownOrigin == .separate && role == .control && !entireFit && !fromBuild
            if knownOrigin == .mismatch {population = .mismatch}
            else if entireFit {population = .fit}
            else if completeMatch {population = .embeddedMatch}
            else if verifiedControl{population = .control}
            else if confirmed?[i] == .omitted || (originalSource && rawPlan?.roles[i] == .omitted) {population = .omitted}
            else if confirmed?[i] == .control {population = .control}
            else if confirmed?[i] == .holdout {population=familiar ? .familiarHoldout:.holdout}
            else if fitted.contains(obs) || nominalFit.contains(original) || alternatives.contains(where:fitted.contains){population=embeddedOnly ? .unknown:.fit}
            else if knownOrigin == .reread{population = .reread}
            else if (originalSource || rawRole != nil) && (rawRole == .holdout || originalSource && role == .holdout){
                population=familiar ? .familiarHoldout:.holdout
            }else if (originalSource || rawRole != nil) && (rawRole == .control || originalSource && role == .control){population = .control}
            else if !priorRoles.isEmpty{population = .unknown}
            else if knownOrigin == .separate || knownOrigin == .sameRun{
                switch role {
                case .control:population = .control
                case .diagnostic:population = knownOrigin == .sameRun ? .withinRun:(fitSamples.isEmpty ? .unknownFit:.diagnostic)
                default:
                    if knownOrigin == .sameRun {population = .withinRun}
                    else if fitSamples.isEmpty {population = .unknownFit}
                    else {population=familiar ? .familiar:.fresh}
                }
            }else{population = .unknown}
            groups.append(population)
            knownRecipes.append(fitSamples.isEmpty ? nil:familiar)
            let newControl=population == .control && knownOrigin == .separate && !fitSamples.isEmpty && (verifiedControl || !fromBuild && priorRoles.isEmpty)
            if newControl{freshControls.insert(i);sources.append(knownOrigin.rawValue)}
            else if population == .fit {sources.append(!entireFit && origin?.verifiedAcquisition==true ? knownOrigin.rawValue+" · matches training values":"Fitted observation")}
            else if fromBuild || rawRole != nil {sources.append("Original characterization sheet")}
            else{sources.append(knownOrigin.rawValue)}
        }
        var result=PatchEvidence(populations:groups,precision:plan.precision,recipeSeen:knownRecipes,physicalSources:sources,independentControls:freshControls,origin:origin)
        guard groups.contains(.control) else{return result}
        // Only the impression differences use converted coordinates because provenance depends on the original readings
        do {
            func labs(_ t:WorkTable,_ map:ColumnMap)throws->[Lab] {
                if let controlLabs{return try controlLabs(t,map)}
                guard let basis=table.comparisonBasis,t.comparisonBasis==basis else{throw WorkError("Control readings use different color bases. Use measurements with the same illuminant, observer and reference white.")}
                return try map.samples(t).map(\.lab)
            }
            var priors=roundInputs,priorByRecipe=[[Int]:[Lab]]()
            if let original=contributors ?? fit {
                priors.append(RoundFitInput(table:original,roles:Array(repeating:.fit,count:original.rows.count),precision:fitPrecision))
            }
            let incoming=Dictionary(grouping:observations.indices,by:{plan.precision.recipe(observations[$0].rgb)})
            let current=try labs(table,mapping)
            for item in priors {
                guard let map=ColumnMap.standard(item.table) else{continue}
                let saved=try labs(item.table,map),samples=try map.samples(item.table)
                for i in item.roles.indices where item.roles[i] == .fit {
                    priorByRecipe[item.precision.recipe(samples[i].rgb),default:[]].append(saved[i])
                }
            }
            for (key,indices) in incoming {
                let controls=indices.filter{groups[$0] == .control}
                guard !controls.isEmpty else{continue}
                let previous=priorByRecipe[key] ?? []
                guard indices.count>1 || !previous.isEmpty else{continue}
                let colors=Set(indices.map{current[$0]}+previous)
                var maximum=[Lab:Double]()
                for i in controls {
                    if progress?.isCancelled==true {throw CancellationError()}
                    let sample=current[i]
                    if maximum[sample]==nil {maximum[sample]=colors.lazy.map{workDE00(sample,$0)}.max()}
                    result.controlVariation[i]=maximum[sample]
                }
            }
        }catch is CancellationError {throw CancellationError()}
        catch{
            result.controlIssue="Control comparison unavailable. "+failureDetail(error)
        }
        return result
    }
}

extension OpenWork {
    // A saved comparison can include unrelated measurements for the other profile
    mutating func adoptCheck(_ check:SavedCheck,from package:OpenWork,as profile:WorkFile)throws->WorkFile {
        guard check.profile==profile.id,let raw=package.record.files.first(where:{$0.id==check.readings}),
              package.record.files.contains(where:{$0.id==profile.id && $0.digest != nil}) else{
            throw WorkError("The saved check no longer matches “\(profile.name)”. Restore the ICC and readings used for that check.")
        }
        let source=package.selection([profile.id,raw.id],includeComparison:false)
        let key=raw.id.uuidString,tableKey=key+"/\(check.table)",originKey=profile.id.uuidString+"/"+tableKey
        let conflict=WorkError("The saved sources for “"+raw.name+"” disagree. Check the print and measurement records in Manage Files.")
        let prior=record.evidenceOrigins?[originKey],incoming=source.record.evidenceOrigins?[originKey] ?? check.origin
        if let a=prior?.kind,let b=incoming?.kind,a != .unknown,b != .unknown,a != b {throw conflict}
        if let a=record.targets[key],let b=source.record.targets[key],a != b {throw conflict}
        let original=record.fileSources?[key],reading=source.record.fileSources?[key]
        if let a=original?.path.first,let b=reading?.path.first,a.project != b.project || a.item != b.item {throw conflict}
        if let a=original?.print,let b=reading?.print,a.id != b.id || PrintJobSnapshot.conflict(a.condition,b.condition) {throw conflict}
        let mode=try WorkRecord.checkedMode(of:raw,table:nil,among:[record,source.record])
        var combined=self
        let existing=Dictionary(uniqueKeysWithValues:record.files.map{($0.id,$0)})
        for file in source.record.files where file.id != profile.id {
            if let current=existing[file.id] {
                guard current.digest.map({$0==file.digest}) ?? true,try Self.stream(url(current)).digest==file.digest else{
                    throw WorkError("“"+file.name+"” differs from its saved copy. Restore the original in Manage Files.")
                }
            }else{
                combined.record.files.append(file)
                combined.urls[file.id]=try source.url(file)
                combined.linkSlots[file.id]=source.linkSlots[file.id]
            }
        }
        try combined.inheritFit(for:profile,from:source)
        combined.record.targets.merge(source.record.targets){old,_ in old}
        var attempts=combined.record.acquisitionAttempts ?? []
        for attempt in source.record.acquisitionAttempts ?? [] where !attempts.contains(where:{$0.id==attempt.id}) {attempts.append(attempt)}
        combined.record.acquisitionAttempts=attempts
        var jobs=combined.record.printJobs ?? []
        for job in source.record.printJobs ?? [] where !jobs.contains(where:{$0.id==job.id}) {jobs.append(job)}
        combined.record.printJobs=jobs
        if let reading {
            var merged=original ?? reading
            if merged.path.isEmpty {merged.path=reading.path}
            if merged.print==nil {merged.print=reading.print;merged.confirmedIn=reading.confirmedIn}
            merged.measured=merged.measured ?? reading.measured
            merged.importedCondition=merged.importedCondition ?? reading.importedCondition
            merged.mode=mode
            if reading.comparisonOnly==true {merged.comparisonOnly=true}
            if combined.record.fileSources==nil {combined.record.fileSources=[:]}
            combined.record.fileSources?[key]=merged
        }
        combined.record.mappings[tableKey]=check.mapping
        if let origin=incoming,origin.kind != .unknown || prior==nil {
            if combined.record.evidenceOrigins==nil {combined.record.evidenceOrigins=[:]}
            combined.record.evidenceOrigins?[originKey]=origin
        }
        self=combined
        return existing[raw.id] ?? raw
    }

    func patchEvidence(profile:WorkFile,icc:WorkICC,evidence:WorkFile,table:WorkTable,index:Int,mapping:ColumnMap,savedOrigin:PatchOrigin?=nil,job:TaskJournal?=nil,progress:Progress?=nil)throws->PatchEvidence {
        // Match the recorded observations because spectral conversion can change their Lab values
        if !CandidateBuild.spectral(table) {try table.require(basis(of:profile))}
        func file(_ id:UUID?)->WorkFile? {record.files.first{$0.id==id}}
        let receipt=record.candidateFits?[profile.id.uuidString]
        let fitted=file(receipt?.actual ?? record.buildInputs[profile.id.uuidString])
        let rawFile=file(receipt?.source)
        let fit:WorkTable?
        if let fitted {fit=try WorkTable.read(try url(fitted)).first}
        else if let bytes=icc.training {fit=try? WorkTable.read(bytes).first}
        else{fit=nil}
        let raw:WorkTable?
        if let rawFile {raw=rawFile.id==fitted?.id ? fit:try WorkTable.read(try url(rawFile)).first}
        else{raw=nil}
        let plain=PatchPlan(roles:Array(repeating:.fit,count:table.rows.count))
        var plan:PatchPlan
        if index==0,table.kind=="CTI3",mapping.device.count==3,ColumnMap.standard(table)==mapping{
            if fitted?.id==evidence.id {var result=plain;result.precision=receipt?.precision ?? PatchPrecision();plan=result}
            else{plan=try patchPlan(evidence,table:table)}
        }else{plan=plain}
        var fitPlan=PatchPlan(roles:Array(repeating:.fit,count:fit?.rows.count ?? 0))
        fitPlan.precision=receipt?.precision ?? PatchPrecision()
        let rawPlan:PatchPlan?
        let joined=rawFile.flatMap{record.joinedCuts?[$0.id.uuidString]}
        let merged=record.refinement(for:profile.id)
        let roundInputs=try rawFile.map(mergedFitInputs) ?? []
        if let rawFile,let raw,receipt?.chart != nil || joined != nil || receipt?.omittedRows != nil {
            let original=try patchPlan(rawFile,table:raw,target:file(receipt?.chart))
            rawPlan=try receipt?.restoringOmissions(in:original) ?? original
        }
        else{rawPlan=nil}
        var origin=savedOrigin ?? record.evidenceOrigins?[profile.id.uuidString+"/"+evidence.id.uuidString+"/\(index)"]
        let trainingAttempt=(rawFile ?? fitted).flatMap{record.acquisition(for:$0)},checkAttempt=record.acquisition(for:evidence,sha256:table.sourceDigest)
        let baselineJob=trainingAttempt.flatMap{a in record.printJobs?.first{$0.id==a.printJobID}} ?? (rawFile ?? fitted).flatMap{record.fileSources?[$0.id.uuidString]?.print}
        let observedJob=checkAttempt.flatMap{a in record.printJobs?.first{$0.id==a.printJobID}} ?? record.fileSources?[evidence.id.uuidString]?.print
        // A saved assertion can outlive the receipts that verified it
        origin?.verifiedAcquisition=nil
        var baselineMode:String?,observedMode:String?,conflict:String?
        do {
            baselineMode=try WorkRecord.checkedMode(of:rawFile ?? fitted,table:raw ?? fit,among:[record],recorded:receipt?.measurementMode)
            observedMode=try WorkRecord.checkedMode(of:index==0 ? evidence:nil,table:table,among:[record])
        }catch let error as WorkError {conflict=error.message}
        if let conflict {
            origin=PatchOrigin(kind:.mismatch,reference:conflict)
        }else if record.fileSources?[evidence.id.uuidString]?.comparisonOnly==true {
            origin=PatchOrigin(kind:.mismatch,reference:"The original print settings differ from this project’s settings.")
        }else if let a=baselineMode,let b=observedMode,a != b {
            origin=PatchOrigin(kind:.mismatch,reference:"Measurement conditions \(a) and \(b) differ.")
        }else if let observedJob,joined != nil || merged != nil {
            let jobs=Set((joined?.members.compactMap(\.printJobID) ?? [])+(merged?.printJobs ?? []))
            let member=(rawFile?.id==evidence.id && raw?.sourceDigest==table.sourceDigest) ||
                joined?.members.contains{$0.raw==evidence.id && $0.rawSHA256==table.sourceDigest}==true ||
                roundInputs.contains{$0.file?.id==evidence.id && $0.table.sourceDigest==table.sourceDigest}
            if record.printJobs?.contains(where:{jobs.contains($0.id) && PrintJobSnapshot.conflict($0.condition,observedJob.condition)})==true {
                origin=PatchOrigin(kind:.mismatch,reference:"The original print and this check used different settings.")
            }else if jobs.contains(observedJob.id),!member,origin?.kind != .mismatch {
                origin=PatchOrigin(kind:.reread,reference:observedJob.name+" · same printed chart")
            }
        }else if let a=baselineJob,let b=observedJob {
            let different=PrintJobSnapshot.conflict(a.condition,b.condition)
            if different{origin=PatchOrigin(kind:.mismatch,reference:a.name+" / "+b.name)}
            else if a.id==b.id,raw?.sourceDigest != table.sourceDigest {
                origin=PatchOrigin(kind:.reread,reference:b.name+" · same printed chart")
            }else if a.id != b.id,let ac=a.conditionID,ac==b.conditionID,baselineMode != nil,baselineMode==observedMode,origin?.kind == .separate {
                origin?.verifiedAcquisition=trainingAttempt != nil && checkAttempt != nil
            }
        }else if let ac=rawPlan?.condition,let bc=plan.condition,PrintJobSnapshot.conflict(ac,bc){
            origin=PatchOrigin(kind:.mismatch,reference:"The saved chart conditions differ.")
        }
        let same=index==0 && (fitted?.id==evidence.id || (fitted != nil && origin?.verifiedAcquisition != true && fit?.sourceDigest != nil && fit?.sourceDigest==table.sourceDigest))
        let contributors=try file(receipt?.unaveraged).flatMap{try WorkTable.read(try url($0)).first}
        var retainedRoles:[ChartPatchRole]?
        if let receipt,fitted != nil,index==0,ColumnMap.standard(table)==mapping,let digest=table.sourceDigest {
            let recorded=roundInputs.filter{$0.file?.id==evidence.id && $0.table.sourceDigest==digest}
            if recorded.count==1,let round=recorded.first,round.recordedRoles {
                retainedRoles=round.roles
                plan.precision=round.precision
            }else if let parent=joinedCutSource(for:evidence),roundInputs.contains(where:{$0.recordedRoles && $0.file?.id==parent.0.id}) {
                retainedRoles=plan.roles
            }else if let raw,let rawPlan,rawPlan.fitCount==receipt.fitCount,rawPlan.controlCount==receipt.controlCount,rawPlan.holdoutCount==receipt.holdoutCount {
                // A later fit can include the whole chart, so its predecessor’s split no longer applies
                if let roles=joined?.roles(for:evidence.id,digest:digest,in:rawPlan.roles) {
                    retainedRoles=roles
                    plan.precision=receipt.precision
                }else if file(evidence.id)?.dependencies?.contains(receipt.source)==true,table.fields==raw.fields {
                    for role in [ChartPatchRole.holdout,.control] {
                        let rows=rawPlan.roles.indices.filter{rawPlan.roles[$0]==role}
                        if rows.count==table.rows.count,rows.map({raw.rows[$0]})==table.rows {
                            retainedRoles=Array(repeating:role,count:rows.count)
                            plan.precision=receipt.precision
                            break
                        }
                    }
                }
            }
            if retainedRoles==nil {
                for parent in roundInputs where parent.recordedRoles {
                    guard let id=parent.file?.id,let roles=record.joinedCuts?[id.uuidString]?.roles(for:evidence.id,digest:digest,in:parent.roles) else{continue}
                    retainedRoles=roles
                    plan.precision=parent.precision
                    break
                }
            }
        }
        var result=try PatchEvidence.classify(table:table,mapping:mapping,plan:plan,fit:fit,fitPlan:fitPlan,raw:index==0 ? raw:nil,rawPlan:index==0 ? rawPlan:nil,origin:origin,entireFit:same,contributors:contributors,roundInputs:roundInputs,retainedRoles:retainedRoles,embeddedOnly:fitted==nil,progress:progress ?? job?.cancellation){source,map in
            let input:WorkFile?
            if source.sourceDigest==table.sourceDigest{input=evidence}
            else if source.sourceDigest==fit?.sourceDigest{input=fitted}
            else if source.sourceDigest==contributors?.sourceDigest{input=file(receipt?.unaveraged)}
            else{input=roundInputs.first{$0.table.sourceDigest==source.sourceDigest}?.file}
            if let input {
                let result=try measured(input,table:source,index:input.id==evidence.id ? index:0,mapping:map,for:profile,job:job,progress:progress)
                return try result.mapping.samples(result.table).map(\.lab)
            }
            guard let bytes=icc.training else{throw WorkError("“\(profile.name)” has no embedded control readings. Restore the original measurement files from the build.")}
            let t=try source.under(basis(of:profile),bytes:bytes,job:job,progress:progress)
            guard let standard=ColumnMap.standard(t) else{throw WorkError("Couldn’t identify measurement columns in “\(profile.name)”. Restore the original TI3 used to build the profile.")}
            return try standard.samples(t).map(\.lab)
        }
        if origin?.kind != .mismatch,baselineMode==nil || observedMode==nil {
            let missing=baselineMode != nil ? "this check":observedMode != nil ? "the original readings":"the original readings and this check"
            let statement=origin?.kind == .separate ? " The operator reported a separate print run.":""
            result.measurementNotice="Measurement condition unknown for "+missing+"."+statement
        }
        return result
    }
}
