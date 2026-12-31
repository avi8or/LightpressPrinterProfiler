import AppKit
import CryptoKit

struct RoundMergeReceipt:Codable {
    let inputSHA256:String,baselineSHA256:String,roundSHA256:String,profileSHA256:String
    let baselineRows:Int,addedRows:Int,controlErrors:[Double],condition:String,mode:String,decision:String
    let rowSources:[String]
    var recordedConditions:[String]?
    var printJobs:[UUID]?
    var baselinePrecision:PatchPrecision?,addedPrecision:PatchPrecision?,roundRoles:[ChartPatchRole]?
}

struct CompatibleRound {
    let base:WorkTable,round:WorkTable,plan:PatchPlan,fitRows:[Int],controls:[Double]
    /// Mean signed control shift in L*, a*, b*, current minus each recipe’s earlier mean
    let shift:[Double]
    let baselinePrecision:PatchPrecision

    func requireParent(_ design:SupplementalTarget,profile:String)throws {
        if let parent=design.profileSHA256,parent != profile {throw WorkError("The chart was designed for another revision. Choose the ICC used to create this refinement chart or generate a chart for the current profile.")}
        if let input=design.fitSHA256,input != base.sourceDigest {
            throw WorkError("The refinement chart was designed for different measurements. Choose the revision with the original fitting TI3 or make a new chart.")
        }
    }

    static func checkConditions(_ records:[[String:String]])throws {
        for (i,left) in records.enumerated() {
            for right in records.dropFirst(i+1) where PrintJobSnapshot.conflict(left,right) {
                let difference=PrintJobSnapshot.compared.first{key,_ in
                    PrintJobSnapshot.conflict([key:left[key] ?? ""],[key:right[key] ?? ""])
                }
                let name=difference?.1.lowercased() ?? "print setup"
                throw WorkError("The recorded \(name) differs between these print conditions. Choose scans made with the same print settings.")
            }
        }
    }

    /// A dated calibration check doesn’t separate prints for comparison, but a merge fits both rounds as one print state
    static func checkCalibration(_ records:[[String:String]],labels:[String]?=nil)throws {
        var first:(Int,String)?
        for (index,record) in records.enumerated() {
            guard let value=record["printerCalibration"]?.trimmingCharacters(in:.whitespacesAndNewlines),PrintJobSnapshot.known(value) else{continue}
            guard let (prior,calibration)=first else{first=(index,value);continue}
            guard value != calibration else{continue}
            if let labels,labels.count==records.count {
                let a=labels[prior],b=labels[index]
                throw WorkError("\(a) and \(b) used different printer calibrations. Choose readings made under one calibration.\n\(a) · \(calibration)\n\(b) · \(value)")
            }
            throw WorkError("The recorded calibration differs between these prints (“\(calibration)” and “\(value)”). Refine with a chart printed under the original calibration, or build a new profile.")
        }
    }

    init(base:WorkTable,round:WorkTable,plan:PatchPlan,baselinePrecision:PatchPrecision)throws {
        // The baseline header would hide a simulated second round
        guard !base.simulated,!round.simulated else{throw WorkError(SimulatedInstrument.refusal)}
        guard plan.precision.printCalibration==baselinePrecision.printCalibration else {
            throw WorkError("The two rounds use different calibration curves or application stages. Choose readings from the same calibrated print process.")
        }
        guard base.sourceDigest != round.sourceDigest,base.kind=="CTI3",round.kind=="CTI3",
              base.metadata["DEVICE_CLASS"]=="OUTPUT",round.metadata["DEVICE_CLASS"]=="OUTPUT",
              Set(base.fields)==Set(round.fields),Set(base.fields).count==base.fields.count,
              base.fields.contains("SAMPLE_ID"),plan.roles.count==round.rows.count,
              PrinterChannels(base) == .rgb,PrinterChannels(round) == .rgb,
              let first=ColumnMap.standard(base),let next=ColumnMap.standard(round)
        else{throw WorkError("Choose a separate RGB chart measurement with the same color and spectral columns as the original.")}
        let keys=["COLOR_REP","SPECTRAL_BANDS","SPECTRAL_START_NM","SPECTRAL_END_NM","SPECTRAL_NORM","NORMALIZED_TO_Y_100","INSTRUMENT_TYPE_SPECTRAL","DEVCALSTD","ILLUMINANT","OBSERVER","TARGET_INSTRUMENT","INSTRUMENT_FILTER","MEASUREMENT_SOURCE"]
        guard let basis=base.comparisonBasis,basis==round.comparisonBasis else{
            throw WorkError("Both sets of readings need the same illuminant, observer and reference white.")
        }
        if let key=keys.first(where:{base.metadata[$0] != round.metadata[$0]}) {
            throw WorkError("The readings differ in \(key). Use the same instrument, filter, spectral sampling and color settings for both rounds.")
        }
        let a=try first.samples(base),b=try next.samples(round)
        // Argyll rounds RGB to about five decimals, so an original of unknown depth needs the round’s printed codes to match its repeats
        let unknownDepth=baselinePrecision.rasterBits==nil && baselinePrecision.requestedBits==nil && baselinePrecision.calibration==nil
        let byRecipe=Dictionary(grouping:a){sample->[Int] in
            let printed=unknownDepth && sample.rgb.allSatisfy{abs($0-plan.precision.delivered($0))<=0.00051/100}
            return (printed ? plan.precision:baselinePrecision).recipe(sample.rgb)
        }
        let rows=plan.roles.indices.filter{plan.roles[$0] == .fit}
        guard !rows.isEmpty else{throw WorkError("This chart has no local characterization patches. Generate and measure a local characterization chart before merging.")}
        let controlRows=plan.roles.indices.filter{plan.roles[$0] == .control}
        var shifts=[[Double]]()
        let differences=controlRows.compactMap{index->Double? in
            guard let earlier=byRecipe[plan.precision.recipe(b[index].rgb)] else{return nil}
            let now=b[index].lab,n=Double(earlier.count)
            shifts.append([now.l-earlier.map(\.lab.l).reduce(0,+)/n,now.a-earlier.map(\.lab.a).reduce(0,+)/n,now.b-earlier.map(\.lab.b).reduce(0,+)/n])
            return earlier.map{workDE00($0.lab,now)}.max()
        }
        guard !differences.isEmpty else{throw WorkError("The refinement chart needs a marked repeat patch from the original chart before the two rounds can be merged.")}
        guard rows.contains(where:{i in !(byRecipe[plan.precision.recipe(b[i].rgb)] ?? []).contains(where:{$0.lab==b[i].lab})}) else{
            throw WorkError("The profile already uses all these readings. Choose another reading of the refinement chart.")
        }
        self.base=base;self.round=round;self.plan=plan;self.fitRows=rows;self.controls=differences;self.baselinePrecision=baselinePrecision
        shift=(0..<3).map{axis in shifts.map{$0[axis]}.reduce(0,+)/Double(shifts.count)}
    }

    func write(baseURL:URL,roundURL:URL,directory:URL,profileSHA:String,condition:String,mode:String,decision:String,conditionHashes:[String]=[],jobs:[UUID]=[])throws->(URL,URL,RoundMergeReceipt) {
        guard !decision.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,!condition.isEmpty,
              ChartAcquisition.modes.contains(where:{$0.0==mode}) else{throw WorkError("Record the print condition, measurement condition, and repeat patch review.")}
        for t in [base,round] {_=try WorkRecord.checkedMode(of:nil,table:t,among:[],recorded:mode)}
        let fm=FileManager.default
        let baseTables=try WorkTable.read(baseURL),roundTables=try WorkTable.read(roundURL)
        guard baseTables.first?.sourceDigest==base.sourceDigest,roundTables.first?.sourceDigest==round.sourceDigest,
              baseTables.count==roundTables.count,
              zip(baseTables.dropFirst(),roundTables.dropFirst()).allSatisfy({left,right in
                  left.kind==right.kind && left.fields==right.fields && left.rows==right.rows &&
                  left.metadata.filter{$0.key != "CREATED"}==right.metadata.filter{$0.key != "CREATED"}
              }) else{throw WorkError("“\(baseURL.lastPathComponent)” or “\(roundURL.lastPathComponent)” changed, or their calibration tables differ. Reopen the original files and check the calibration used for each print.")}
        try fm.createDirectory(at:directory,withIntermediateDirectories:false)
        do {
            let original=try Data(contentsOf:baseURL),encoding:String.Encoding=String(data:original,encoding:.utf8)==nil ? .isoLatin1:.utf8
            guard let source=String(data:original,encoding:encoding) else{throw WorkError("Couldn’t decode “\(baseURL.lastPathComponent)”. Restore the original TI3 used to build the profile.")}
            var lines=source.split(omittingEmptySubsequences:false,whereSeparator:\.endsRow).map(String.init)
            guard let start=lines.firstIndex(where:{$0.trimmingCharacters(in:.whitespaces)=="BEGIN_DATA"}),
                  let end=lines[(start+1)...].firstIndex(where:{$0.trimmingCharacters(in:.whitespaces)=="END_DATA"}),
                  let size=lines[..<start].lastIndex(where:{$0.split(whereSeparator:\.isWhitespace).first=="NUMBER_OF_SETS"})
            else{throw WorkError("The data section in “\(baseURL.lastPathComponent)” is incomplete. Restore the original TI3 from the build package.")}
            let total=base.rows.count+fitRows.count
            lines[size]="NUMBER_OF_SETS \(total)"
            let permutation=base.fields.map{round.fields.firstIndex(of:$0)!}
            let rows=base.rows+fitRows.map{i in permutation.map{round.rows[i][$0]}}
            let id=base.fields.firstIndex(of:"SAMPLE_ID")!,location=base.fields.firstIndex(of:"SAMPLE_LOC")
            let device=base.indices(rgbFields)!
            var sourceIDs=[String]()
            let merged=try rows.enumerated().map{i,original->String in
                var row=original
                let prefix=i<base.rows.count ? "A":"B"
                sourceIDs.append(prefix+"/"+row[id]);row[id]=String(i+1)
                if let location {row[location]=prefix+"-"+row[location]}
                let precision=i<base.rows.count ? baselinePrecision:plan.precision
                for column in device {
                    guard let nominal=Double(row[column]) else{throw WorkError("A reading used to build the profile is missing a printer RGB value.")}
                    let delivered=precision.delivered(nominal/100)*100
                    if abs(delivered-nominal)>0.000000001{row[column]=String(format:"%.10f",delivered)}
                }
                return base.cgatsRow(row)
            }
            lines.replaceSubrange((start+1)..<end,with:merged)
            let fit=directory.appendingPathComponent("refined-fit.ti3"),log=directory.appendingPathComponent("merge.json")
            try lines.joined(separator:"\n").write(to:fit,atomically:true,encoding:encoding)
            guard let check=try WorkTable.read(fit).first,check.rows.count==total,let hash=check.sourceDigest else{throw WorkError("Couldn’t verify all \(total) rows of the merged TI3. Check both source files and repeat the merge.")}
            var receipt=RoundMergeReceipt(inputSHA256:hash,baselineSHA256:base.sourceDigest!,roundSHA256:round.sourceDigest!,profileSHA256:profileSHA,
                baselineRows:base.rows.count,addedRows:fitRows.count,controlErrors:controls,condition:condition,mode:mode,decision:decision,rowSources:sourceIDs,recordedConditions:conditionHashes,printJobs:jobs)
            receipt.baselinePrecision=baselinePrecision;receipt.addedPrecision=plan.precision;receipt.roundRoles=plan.roles
            let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
            try encoder.encode(receipt).write(to:log,options:.withoutOverwriting)
            return (fit,log,receipt)
        }catch{try? fm.removeItem(at:directory);throw error}
    }
}

struct RoundReview {
    let round:CompatibleRound,fit:WorkFile,raw:WorkFile,plan:PatchPlan,baselineSHA256:String
    /// Known acquisition modes must agree before review
    let baselineMode:String?,roundMode:String?
    let jobs:[PrintJobSnapshot],conditionHashes:[String]
    /// Median baseline ΔE00 on the new fit rows before merging
    let newError:Double
    /// Returns nil until the operator fills any gap consistently with the recorded modes
    func mode(stated:String?)->String? {
        switch (baselineMode,roundMode) {
        case let (a?,b?):return a==b ? a:nil
        case (let known?,nil),(nil,let known?):return stated==known ? known:nil
        case (nil,nil):return stated
        }
    }
}

extension WorkInspector {
    func reviewRound(baseline:WorkFile,raw:WorkFile,target:WorkFile,job:TaskJournal?=nil)throws->RoundReview {
        if job?.cancellation?.isCancelled==true {throw CancellationError()}
        // A background review uses the sources refreshed on the main thread before it started
        if job==nil {try refreshBuildSources()}
        guard let fit=file(work.record.buildInputs[baseline.id.uuidString]),let original=try tableList(fit).first else{throw WorkError("Choose a profile revision that includes the readings used to build it.")}
        guard let chart=try WorkTable.read(work.url(target),indexOnly:true).first,let table=try tableList(raw).first,table.rows.count==chart.rows.count else{throw WorkError("Finish measuring the chart before merging its readings.")}
        try work.record.requireBuildInput(raw,table:table)
        try work.record.requireBuildInput(fit,table:original,subset:work.approvedSubset(fit,for:baseline))
        try ProjectChart.check(table,against:chart)
        work.record.targets[raw.id.uuidString]=target.id.uuidString
        try collectChartArtifacts(for:raw,table:table)
        let plan=try work.patchPlan(raw,table:table,target:target)
        let prior=work.record.candidateFits?[baseline.id.uuidString]
        let round=try CompatibleRound(base:original,round:table,plan:plan,baselinePrecision:prior?.precision ?? PatchPrecision())
        let baselineHash=try OpenWork.stream(work.url(baseline)).digest
        if let f=plan.files.first(where:{$0.name=="target-purpose.json"}) {
            guard let purpose=try? JSONDecoder().decode(SupplementalTarget.self,from:Data(contentsOf:work.url(f))) else{
                throw WorkError("Restore the refinement chart’s original target-purpose.json to verify the profile and its measurements.")
            }
            try round.requireParent(purpose,profile:baselineHash)
        }
        let record=work.record
        let baselineInput=file(prior?.source) ?? fit,roundScan=record.acquisition(for:raw,sha256:table.sourceDigest)
        try record.requireResumable(baselineInput)
        let baselineMode=try WorkRecord.checkedMode(of:baselineInput,table:original,among:[record],recorded:prior?.measurementMode)
        let roundMode=try record.buildMode(for:raw,table:table)
        let jobs=work.refinementPrintJobs(for:[(baselineInput,record.acquisition(for:baselineInput)),(raw,roundScan)])
        if let a=baselineMode,let b=roundMode,a != b {throw WorkError("“\(baselineInput.name)” used \(a) and “\(raw.name)” used \(b). Choose readings made under the same measurement condition.")}
        var origins=jobs.map(\.condition)
        if let fields=plan.condition{origins.append(fields)}
        if let source=file(prior?.source),let t=try tableList(source).first,
           let fields=try work.patchPlan(source,table:t,target:file(prior?.chart)).condition{origins.append(fields)}
        try CompatibleRound.checkConditions(origins)
        try CompatibleRound.checkCalibration(origins)
        guard let map=ColumnMap.standard(table) else{throw WorkError("Couldn’t identify measurement columns in “\(raw.name)”. Choose a complete printer TI3 with RGB and measured Lab or XYZ values.")}
        let measured=try work.measured(raw,table:table,index:0,mapping:map,for:baseline,job:job)
        let errors=try ProfileCheck(profile(baseline),table:measured.table,mapping:measured.mapping,precision:plan.precision,basis:measured.basis,cancellation:job?.cancellation).rows.filter{plan.roles[$0.index] == .fit}.map(\.error).sorted()
        return RoundReview(round:round,fit:fit,raw:raw,plan:plan,baselineSHA256:baselineHash,baselineMode:baselineMode,roundMode:roundMode,jobs:jobs,
            conditionHashes:[prior?.conditionSHA256,plan.conditionSHA256].compactMap{$0},newError:(errors[(errors.count-1)/2]+errors[errors.count/2])/2)
    }
    func mergeRound(_ review:RoundReview,baseline:WorkFile,mode:String,decision:String)throws {
        guard review.mode(stated:mode)==mode else{throw WorkError("Both sets of readings must use the same measurement condition.")}
        guard let target=review.plan.files.first(where:{$0.ext=="ti2"}) else{throw WorkError("Reopen the refinement chart before merging.")}
        let current=try reviewRound(baseline:baseline,raw:review.raw,target:target)
        guard current.baselineSHA256==review.baselineSHA256,current.jobs==review.jobs,
              current.mode(stated:mode)==mode,current.plan.manifestSHA256==review.plan.manifestSHA256,
              current.conditionHashes==review.conditionHashes else{throw WorkError("The print records or target changed. Review the repeat patches again.")}
        let condition=review.jobs.isEmpty ? "Print jobs not recorded":review.jobs.map(\.name).joined(separator:" / ")
        let (url,log,receipt)=try review.round.write(baseURL:work.url(review.fit),roundURL:work.url(review.raw),
            directory:scratch.appendingPathComponent(UUID().uuidString),profileSHA:review.baselineSHA256,condition:condition,
            mode:mode,decision:decision,conditionHashes:review.conditionHashes,jobs:review.jobs.map(\.id))
        let derived=include(url),document=include(log)
        work.depend(derived,on:[review.fit,review.raw,baseline,document]+review.plan.files)
        if work.record.roundMerges==nil {work.record.roundMerges=[:]}
        work.record.roundMerges?[derived.id.uuidString]=receipt
        for job in review.jobs where work.record.printJobs?.contains(where:{$0.id==job.id}) != true {
            work.record.printJobs=(work.record.printJobs ?? [])+[job]
        }
        if let t=try tableList(derived).first {buildDialog(derived,t)}
    }
}


struct RoundFitInput {
    let table:WorkTable,roles:[ChartPatchRole],precision:PatchPrecision
    var file:WorkFile?
    var recordedRoles=false
}

extension OpenWork {
    func approvedSubset(_ fit:WorkFile,for profile:WorkFile)throws->MeasuredSubset? {
        guard (try? record.requireCompletedScan(fit,sha256:fit.digest))==nil else{return nil}
        let ids=Set(record.files.first{$0.id==profile.id}?.dependencies ?? [])
        let receipts=record.files.filter{ids.contains($0.id) && $0.name=="build.json"}
        guard receipts.count==1,let receipt=receipts.first else{return nil}
        let bytes=try Data(contentsOf:url(receipt))
        guard SHA256.hash(data:bytes).map({String(format:"%02x",$0)}).joined()==receipt.digest,
              let settings=try JSONSerialization.jsonObject(with:bytes) as? [String:Any] else{throw WorkError("The build record for “\(profile.name)” has changed. Restore the original build.json before refining this profile.")}
        return try MeasuredSubset.approved(in:settings,for:fit.digest)
    }
    func refinementPrintJobs(for inputs:[(WorkFile,AcquisitionAttempt?)])->[PrintJobSnapshot] {
        var seen=Set<UUID>(),jobs=[PrintJobSnapshot]()
        for (file,scan) in inputs {
            if let identified=record.fileSources?[file.id.uuidString]?.print,seen.insert(identified.id).inserted {
                jobs.append(identified)
            }
            var ids=[scan?.printJobID].compactMap{$0}
            if let (_,join)=joinedCutSource(for:file) {ids += join.members.compactMap(\.printJobID)}
            ids += record.roundMerges?[file.id.uuidString]?.printJobs ?? []
            for id in ids where seen.insert(id).inserted {
                if let job=record.printJobs?.first(where:{$0.id==id}) {jobs.append(job)}
            }
        }
        return jobs
    }

    /// Recover roles from the pinned sources because a TI3 may also contain excluded controls
    func mergedFitInputs(_ source:WorkFile)throws->[RoundFitInput] {
        var inputs=[RoundFitInput](),visited=Set<UUID>()
        let index=Dictionary(uniqueKeysWithValues:record.files.map{($0.id,$0)})
        func read(_ f:WorkFile)throws->WorkTable{
            guard let table=try WorkTable.read(url(f)).first,table.kind=="CTI3" else{throw WorkError("“"+f.path+"” has no readable CTI3 table. Restore the refinement TI3 from the original build.")}
            guard f.digest==nil || f.digest==table.sourceDigest else{throw WorkError("“"+f.path+"” has changed. Restore the original refinement file before continuing.")}
            return table
        }
        func collect(_ file:WorkFile)throws {
            guard let merge=record.roundMerges?[file.id.uuidString],visited.insert(file.id).inserted else{return}
            let deps=(file.dependencies ?? []).compactMap{index[$0]}
            func member(_ digest:String,matching matches:(WorkFile)->Bool)throws->WorkFile {
                for f in deps where matches(f) {
                    if try (f.digest ?? OpenWork.stream(url(f)).digest)==digest{return f}
                }
                throw WorkError("The refinement is missing a source file with SHA-256 "+String(digest.prefix(12))+". Restore the complete build package for “"+file.name+"”.")
            }
            let baseline=try member(merge.baselineSHA256){$0.ext=="ti3"},added=try member(merge.roundSHA256){$0.ext=="ti3"}
            let profile=try member(merge.profileSHA256){$0.isProfile},parent=record.candidateFits?[profile.id.uuidString]
            let base=try read(baseline),round=try read(added)
            guard base.sourceDigest==merge.baselineSHA256,round.sourceDigest==merge.roundSHA256,base.rows.count==merge.baselineRows else{throw WorkError("The refinement’s original measurements changed. Restore “\(baseline.name)” and “\(added.name)” from the saved build.")}
            let basePrecision=merge.baselinePrecision ?? parent?.precision ?? PatchPrecision()
            inputs.append(RoundFitInput(table:base,roles:Array(repeating:.fit,count:base.rows.count),precision:basePrecision,file:baseline))
            if let unaveraged=parent?.unaveraged.flatMap({index[$0]}){
                let table=try read(unaveraged)
                inputs.append(RoundFitInput(table:table,roles:Array(repeating:.fit,count:table.rows.count),precision:basePrecision,file:unaveraged))
            }
            if let parent,let parentSource=index[parent.source] {
                let chart=parent.chart.flatMap{index[$0]},joined=record.joinedCuts?[parent.source.uuidString]
                if parentSource.id != baseline.id,chart != nil || joined != nil || parent.omittedRows != nil {
                    let table=try read(parentSource),plan=try parent.restoringOmissions(in:patchPlan(parentSource,table:table,target:chart))
                    let all=parent.fitCount==table.rows.count && parent.holdoutCount==0 && parent.controlCount==0
                    guard all || (plan.fitCount==parent.fitCount && plan.holdoutCount==parent.holdoutCount && plan.controlCount==parent.controlCount) else{
                        throw WorkError("The original chart’s patch roles differ from the saved fit. Restore the chart used for that revision.")
                    }
                    let roles=all ? Array(repeating:ChartPatchRole.fit,count:table.rows.count):plan.roles
                    inputs.append(RoundFitInput(table:table,roles:roles,precision:plan.precision,file:parentSource,recordedRoles:!all))
                }
                try collect(parentSource)
            }
            try collect(baseline)
            let roles:[ChartPatchRole],precision:PatchPrecision,recorded:Bool
            if let known=merge.roundRoles,let actual=merge.addedPrecision {roles=known;precision=actual;recorded=true}
            else {
                // Legacy rowSources use A/ for baseline IDs and B/ for added SAMPLE_ID values
                guard let id=round.fields.firstIndex(of:"SAMPLE_ID") else{throw WorkError("“\(added.name)” has no SAMPLE_ID column. Restore the original refinement TI3.")}
                let rows=merge.rowSources.dropFirst(merge.baselineRows)
                let accepted=Set(rows.map{String($0.dropFirst(2))}),plan=try patchPlan(added,table:round)
                roles=zip(round.rows,plan.roles).map{row,role in accepted.contains(row[id]) ? .fit:(role == .fit ? .diagnostic:role)}
                precision=plan.precision
                recorded=plan.manifestSHA256 != nil && roles==plan.roles && rows.allSatisfy{$0.hasPrefix("B/")} &&
                    rows.count==accepted.count && Set(round.rows.map{$0[id]}).count==round.rows.count &&
                    plan.files.contains{$0.ext=="ti2" && $0.id.uuidString==record.targets[added.id.uuidString]}
            }
            guard roles.count==round.rows.count,roles.filter({$0 == .fit}).count==merge.addedRows else{throw WorkError("The patch roles don’t match the readings used to refine this profile. Restore “\(added.name)” and its matching patch-roles.csv.")}
            inputs.append(RoundFitInput(table:round,roles:roles,precision:precision,file:added,recordedRoles:recorded))
        }
        try collect(index[source.id] ?? source)
        return inputs
    }
}
