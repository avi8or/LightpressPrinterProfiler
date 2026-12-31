import Foundation
import ImageIO

enum ChartPatchRole:String,Codable {
    case fit, holdout, control, diagnostic, omitted
    init(manifestValue:String)throws {
        switch manifestValue.lowercased() {
        case "build","characterization","fit":self = .fit
        case "validation","verification","holdout":self = .holdout
        case "control","repeat","qc":self = .control
        case "diagnostic":self = .diagnostic
        case let name where name.hasPrefix("repeat of "):self = .control
        default:throw WorkError("Unrecognized patch role “\(manifestValue)”. Check the role in patch-roles.csv before building.")
        }
    }
}

enum PrintCalibration:Codable,Equatable {
    case afterConversion(RGBPrintCalibration,sha256:String)
    case printer(sha256:String)
    case appliedToProfile
    case unknown
    var curve:RGBPrintCalibration? {
        if case .afterConversion(let curve,_)=self {return curve}
        return nil
    }
}

struct PatchPrecision:Codable,Equatable {
    var requestedBits:Int?
    var rasterBits:Int?
    var dithered:Bool?
    var printCalibration:PrintCalibration?
    var calibration:RGBPrintCalibration? {printCalibration?.curve}
    private func quantize(_ value:Double,_ bits:Int?,_ rule:FloatingPointRoundingRule)->Double {
        guard let bits,(1...16).contains(bits) else{return value}
        let levels=Double((1<<bits)-1)
        return (value*levels).rounded(rule)/levels
    }
    func delivered(_ value:Double)->Double {
        // printtarg rounds reference ties to even and the TIFF renderer rounds positive ties up
        let reference=quantize(value,requestedBits,.toNearestOrEven)
        if calibration != nil {return reference}
        return quantize(reference,dithered==true ? 16:rasterBits,.toNearestOrAwayFromZero)
    }
    // A -K chart fits pre-curve coordinates, but repeat and holdout checks compare printed codes
    func printed(_ rgb:[Double])->[Double] {
        let logical=rgb.map(delivered)
        return calibration?.apply(logical).map{quantize($0,dithered==true ? 16:rasterBits,.toNearestOrAwayFromZero)} ?? logical
    }
    func recipe(_ rgb:[Double])->[Int] {
        printed(rgb).map{Int(($0*1_000_000_000).rounded())}
    }
}

/// The indices refer to this exact TI3, even when a view is sorted in printed order.
struct ProfilePatchSelection:Codable,Equatable {
    struct Mismatch:LocalizedError {
        var errorDescription:String? {"The readings, chart or patch roles changed. Reset the patch selection in Build profile and review it again."}
    }
    let readingsSHA256:String,chartSHA256:String?,manifestSHA256:String?
    var omitted=Set<Int>()
    var finished=false

    init(_ plan:PatchPlan)throws {
        guard let digest=plan.readingsSHA256 else{throw WorkError("Reopen the original readings before choosing patches.")}
        readingsSHA256=digest
        chartSHA256=plan.chartSHA256
        manifestSHA256=plan.manifestSHA256
    }
}

struct PatchPlan {
    var roles:[ChartPatchRole]
    var readingsSHA256:String?
    var chartSHA256:String?
    var manifestSHA256:String?
    var conditionSHA256:String?
    var condition:[String:String]?
    var precision=PatchPrecision()
    var files:[WorkFile]=[]
    var individualCutOf=1
    var subsets=[MeasuredSubset]()
    var refitFrom:[String:Int]?
    var measurementMode:String?
    var omittedRows:[Int] {roles.indices.filter{roles[$0] == .omitted}}
    var availableCount:Int {roles.count-omittedRows.count}
    var targetCount:Int {roles.count+subsets.reduce(0){$0+$1.missing.count}}
    var fitCount:Int {roles.filter{$0 == .fit}.count}
    var holdoutCount:Int {roles.filter{$0 == .holdout}.count}
    var controlCount:Int {roles.filter{$0 == .control}.count}
    func requireFittingWhite(_ samples:[(rgb:[Double],lab:Lab)],channels:PrinterChannels)throws {
        guard roles.count==samples.count,fitCount>0 else{
            throw WorkError("None of these readings can go into the fit. Choose readings from a characterization chart.")
        }
        guard roles.indices.contains(where:{roles[$0] == .fit && channels.isDeviceWhite(samples[$0].rgb.map(precision.delivered))}) else{
            let code=channels == .rgb ? "100% on all RGB channels":"0% on all ink channels"
            throw WorkError("The fitting patches need a measured paper white (\(code)). A holdout or repeat control cannot supply it. Choose a characterization chart with a fitting white patch.")
        }
    }
    func applying(_ selection:ProfilePatchSelection?)throws->PatchPlan {
        guard let selection else{return self}
        guard readingsSHA256==selection.readingsSHA256,chartSHA256==selection.chartSHA256,manifestSHA256==selection.manifestSHA256,
              selection.omitted.allSatisfy(roles.indices.contains) else{
            throw ProfilePatchSelection.Mismatch()
        }
        var result=self
        for i in selection.omitted {result.roles[i] = .omitted}
        return result
    }

    func includingAllForRevision()throws->PatchPlan {
        guard fitCount>0,!roles.contains(.diagnostic) else{throw WorkError("An all-row refit requires the original characterization chart.")}
        var result=self
        result.refitFrom=["fit":fitCount,"holdout":holdoutCount,"control":controlCount]
        result.roles=roles.map{$0 == .omitted ? .omitted:.fit}
        return result
    }

    static func resolve(readings:WorkTable,target:WorkTable,chartName:String,manifest:URL?) throws->PatchPlan {
        let match=ChartMatch.assess(readings,target)
        guard match.verified else{throw WorkError("Patch IDs, RGB values or locations differ from “\(chartName)”. Choose the TI2 used to print these patches.")}
        var plan=PatchPlan(roles:Array(repeating:.fit,count:readings.rows.count),readingsSHA256:readings.sourceDigest,chartSHA256:target.sourceDigest)
        guard let manifest else{return plan}
        guard let csv=try WorkTable.read(manifest).first,let col=csv.indices(["sample_id","role","chart"]),
              let tid=target.fields.firstIndex(of:"SAMPLE_ID") else {throw WorkError("Check for sample_id, role and chart in patch-roles.csv and SAMPLE_ID in the target.")}
        var byID=[String:ChartPatchRole]()
        plan.individualCutOf=Set(csv.rows.map{$0[col[2]]}).count
        for row in csv.rows where row[col[2]]==chartName {
            let id=row[col[0]]
            guard byID[id]==nil else{throw WorkError("Duplicate role for \(chartName) / \(id). Restore the original patch-roles.csv with one role per sample.")}
            byID[id]=try ChartPatchRole(manifestValue:row[col[1]])
        }
        guard Set(byID.keys)==Set(target.rows.map{$0[tid]}) else {throw WorkError("The patch IDs in patch-roles.csv don’t match \(chartName). Restore the matching file before building.")}
        plan.roles=try readings.rows.indices.map{i in
            guard let j=match.slots[i],let role=byID[target.rows[j][tid]] else{throw WorkError("Reading \(i+1) has no matching role for “\(chartName)”. Restore the original TI2 and patch-roles.csv together.")}
            return role
        }
        plan.manifestSHA256=csv.sourceDigest
        return plan
    }

    // Filter the first data block without reformatting spectra or trailing calibration tables
    static func writeSubset(_ source:URL,rows:Set<Int>,to output:URL,devicePrecision:PatchPrecision?=nil)throws {
        try writeSubset(Data(contentsOf:source),rows:rows,to:output,devicePrecision:devicePrecision)
    }
    static func writeSubset(_ data:Data,rows:Set<Int>,to output:URL,devicePrecision:PatchPrecision?=nil)throws {
        guard !rows.isEmpty else{throw WorkError("There are no readings for the selected patches. Choose measured patches or finish measuring the target.")}
        let encoding:String.Encoding=String(data:data,encoding:.utf8)==nil ? .isoLatin1:.utf8
        guard let text=String(data:data,encoding:encoding) else{throw WorkError("Couldn’t decode the TI3 text. Export the original readings again as UTF-8 or Latin-1.")}
        var normalized=[Int:[(Int,String)]]()
        if let p=devicePrecision,let t=try WorkTable.read(data).first,let rgb=t.indices(rgbFields){
            guard rows.allSatisfy(t.rows.indices.contains) else{throw WorkError("The selected patch rows changed. Reopen the readings.")}
            for i in rows {
                let raw=t.rows[i]
                normalized[i]=try rgb.compactMap{ col in
                    guard let n=Double(raw[col]),n.isFinite else{throw WorkError("Reading \(i+1) has an invalid \(t.fields[col]) value. Check the original TI3 before averaging patches.")}
                    let value=p.delivered(n/100)*100
                    return abs(value-n)>0.00000001 ? (col,String(format:"%.10f",value)):nil
                }
            }
        }
        let tokens=try NSRegularExpression(pattern:#""(?:""|[^"])*"|[^\s#]+"#)
        var active=false,finished=false,number=0,result=""
        var next=text.startIndex
        while next<text.endIndex {
            let start=next,end=text[start...].firstIndex(where:\.endsRow) ?? text.endIndex
            next=end<text.endIndex ? text.index(after:end):end
            let line=text[start..<end]
            let tag=line.split(whereSeparator:\.isWhitespace).first
            var copy=true,replacement:String?
            if !finished {
                if !active && tag=="NUMBER_OF_SETS"{replacement="NUMBER_OF_SETS \(rows.count)"}
                if active && tag=="END_DATA"{active=false;finished=true}
                else if active,let tag,!tag.hasPrefix("#"){
                    copy=rows.contains(number)
                    if let changes=normalized[number],!changes.isEmpty {
                        let original=String(line),updated=NSMutableString(string:original)
                        let spans=tokens.matches(in:original,range:NSRange(original.startIndex..<original.endIndex,in:original))
                        for (col,value) in changes.sorted(by:{$0.0>$1.0}) where col<spans.count{updated.replaceCharacters(in:spans[col].range,with:value)}
                        replacement=updated as String
                    }
                    number+=1
                }
                else if tag=="BEGIN_DATA"{active=true}
            }
            if copy{result += replacement.map{$0+text[end..<next]} ?? String(text[start..<next])}
        }
        guard finished,rows.allSatisfy({(0..<number).contains($0)}),let resultData=result.data(using:encoding) else{throw WorkError("Couldn’t preserve the selected TI3 rows. Reopen the complete source file and select the patches again.")}
        try resultData.write(to:output,options:.atomic)
    }
}

struct CandidateFitRecord:Codable {
    let source:UUID, actual:UUID
    let chartSHA256:String?, manifestSHA256:String?, conditionSHA256:String?
    let precision:PatchPrecision
    let fitCount:Int, holdoutCount:Int,controlCount:Int
    let chart:UUID?,manifest:UUID?
    var unaveraged:UUID?,fittedRecipes:Int?
    /// Fall back to D50 and the 1931 2° observer only when neither the fit nor the profile records a basis
    var basis:ProfileBasis?
    var usedSpectra:Bool?
    var measurementMode:String?
    var omittedRows:[Int]?

    func restoringOmissions(in plan:PatchPlan)throws->PatchPlan {
        guard let omittedRows,!omittedRows.isEmpty else{return plan}
        var selection=try ProfilePatchSelection(plan)
        selection.omitted=Set(omittedRows)
        var result=try plan.applying(selection)
        if fitCount != result.fitCount,fitCount==result.availableCount,holdoutCount==0,controlCount==0 {
            result=try result.includingAllForRevision()
        }
        guard result.chartSHA256==chartSHA256,result.manifestSHA256==manifestSHA256,
              result.fitCount==fitCount,result.holdoutCount==holdoutCount,result.controlCount==controlCount,
              result.omittedRows==omittedRows else{
            throw WorkError("The omitted patches don’t match the saved profile. Restore its original readings and chart.")
        }
        return result
    }
}

// The choice in the inspector is editable. The chart that set aside patches is part of the reading.
struct PatchRoleSource:Codable,Equatable {
    let chart:String?,chartSHA256:String?,manifestSHA256:String?
    static let review=Self(chart:nil,chartSHA256:nil,manifestSHA256:nil)
    static let problem="Choose the original chart to preserve held-out patches."
}

extension OpenWork {
    func requiredRoles(for reading:WorkFile,table:WorkTable?=nil)->PatchRoleSource? {
        let stored=record.files.first{$0.id==reading.id} ?? reading
        if let saved=stored.requiredPatchRoles ?? reading.requiredPatchRoles {return saved}
        let assigned=record.targets[reading.id.uuidString].flatMap(UUID.init(uuidString:))
        let linked=Set(stored.dependencies ?? [])
        var requirements=[PatchRoleSource]()
        for chart in record.files where chart.ext=="ti2" {
            let recorded=assigned==chart.id || linked.contains(chart.id)
            guard recorded || (assigned==nil && table != nil) else{continue}
            let assets=ChartAssets.attachments(for:chart,in:record.files,url:url)
            let roles=assets.sidecars.filter{$0.name=="patch-roles.csv"}
            guard assets.required || !roles.isEmpty || record.requiredRoleTargets?.contains(chart.id)==true else{continue}
            if !recorded,let table {
                guard let layout=try? WorkTable.read(try url(chart),indexOnly:true).first else{return .review}
                guard ChartMatch.assess(table,layout).verified else{continue}
            }
            guard roles.count<=1 else{return .review}
            func digest(_ file:WorkFile)->String? {file.digest ?? (try? Self.stream(try url(file)).digest)}
            let source=PatchRoleSource(chart:chart.name,chartSHA256:digest(chart),manifestSHA256:roles.first.flatMap(digest))
            if !requirements.contains(source) {requirements.append(source)}
        }
        if requirements.count>1 {return .review}
        if requirements.isEmpty {
            let charts=Set(record.files.filter{$0.ext=="ti2"}.map(\.id))
            if assigned==nil && (record.requiredRoleTargets ?? []).contains(where:{!charts.contains($0)}) {return .review}
            if record.files.contains(where:{$0.name=="patch-roles.csv" && (charts.isEmpty || linked.contains($0.id))}) {return .review}
        }
        return requirements.first ?? (record.requiredRoleTargets?.contains(reading.id)==true ? .review:nil)
    }

    mutating func preservePatchRoles(for reading:WorkFile,table:WorkTable?=nil) {
        guard let i=record.files.firstIndex(where:{$0.id==reading.id}),record.files[i].requiredPatchRoles==nil else{return}
        let source=requiredRoles(for:reading,table:table)
        record.files[i].requiredPatchRoles=source
    }

    mutating func bindChartArtifacts(_ target:WorkFile)throws {
        let parent=try url(target).deletingLastPathComponent(),fm=FileManager.default
        let keys=["patch-roles.csv","preset.json","target-purpose.json","print-condition.json","SHA256SUMS","commands.json","calibration.cal"]
        let linked=Set(target.dependencies ?? [])
        if (record.requiredRoleTargets ?? []).contains(target.id) || record.files.contains(where:{linked.contains($0.id) && keys.prefix(3).contains($0.name)}){return}
        let stem=(target.name as NSString).deletingPathExtension
        var files=record.files.filter{linked.contains($0.id)}
        let marked=try ChartAssets.requiresRoles(in:parent) || fm.fileExists(atPath:parent.appendingPathComponent("preset.json").path)
        if !marked {
            // Legacy packages put each occurrence in a separate UUID directory
            let filesFolder=parent.deletingLastPathComponent(),root=filesFolder.deletingLastPathComponent()
            guard filesFolder.lastPathComponent=="Files",parent.lastPathComponent==target.id.uuidString else{return}
            let relative=(target.path as NSString).deletingLastPathComponent
            let saved=record.files.filter{ f in
                (f.path as NSString).deletingLastPathComponent==relative &&
                urls[f.id]?.standardizedFileURL==Self.member(f,root).standardizedFileURL
            }
            let manifests=saved.filter{$0.name=="patch-roles.csv"},charts=saved.filter{$0.ext=="ti2"}
            let matching=manifests.filter{ f in
                guard let csv=try? WorkTable.read(try url(f)).first,let c=csv.fields.firstIndex(of:"chart") else{return false}
                return csv.rows.contains{$0[c]==stem}
            }
            let inventory=ChartAssets.attachments(for:target,in:saved,url:url)
            let declared=inventory.required || matching.count>0 || charts.count==1 && (!manifests.isEmpty || saved.contains(where:{keys[1...2].contains($0.name)}))
            guard declared else{return}
            record.requiredRoleTargets=Array(Set((record.requiredRoleTargets ?? [])+[target.id]))
            guard matching.count==1,charts.filter({$0.name==target.name}).count==1 else{return}
            let companions=saved.filter{keys.dropFirst().contains($0.name)}+inventory.pages
            depend(target,on:files+matching+companions)
            return
        }
        let chart=parent.appendingPathComponent(target.name)
        let members=try fm.contentsOfDirectory(at:parent,includingPropertiesForKeys:nil,options:[.skipsHiddenFiles])
        let ambiguous=try ChartAssets.ambiguousPageStems(in:members)
        let pages=members.filter{ChartAssets.printedPage($0,for:chart,excluding:ambiguous)}
        for name in keys+pages.map(\.lastPathComponent) {
            let path=parent.appendingPathComponent(name)
            guard ProjectFolderExport.regularMember(path,in:parent) else{continue}
            let f=record.files.first{urls[$0.id]?.standardizedFileURL==path.standardizedFileURL} ?? add(path,path:parent.lastPathComponent+"/"+name)
            if !files.contains(where:{$0.id==f.id}){files.append(f)}
        }
        depend(target,on:files)
        record.requiredRoleTargets=Array(Set((record.requiredRoleTargets ?? [])+[target.id]))
    }

    func patchPlan(_ reading:WorkFile,table:WorkTable,target supplied:WorkFile?=nil,subset:MeasuredSubset?=nil)throws->PatchPlan {
        if let joined=try joinedCutPlan(reading,table:table){return joined}
        if let merge=record.roundMerges?[reading.id.uuidString] {
            guard merge.inputSHA256==table.sourceDigest,merge.baselineRows+merge.addedRows==table.rows.count else{throw WorkError("“\(reading.name)” doesn’t match the saved build record. Restore the combined readings from that build.")}
            var precision=PatchPrecision()
            precision.printCalibration=merge.baselinePrecision?.printCalibration ?? merge.addedPrecision?.printCalibration
            return PatchPlan(roles:Array(repeating:.fit,count:table.rows.count),readingsSHA256:table.sourceDigest,precision:precision)
        }
        let assignment=record.targets[reading.id.uuidString]
        let source=requiredRoles(for:reading,table:table)
        if source == .review,supplied==nil,assignment.flatMap(UUID.init(uuidString:))==nil {throw WorkError(PatchRoleSource.problem)}
        let target:WorkFile?
        if let supplied {target=record.files.first(where:{$0.id==supplied.id}) ?? supplied}
        else if assignment=="none" {target=nil}
        else if let assignment {
            guard let assigned=record.files.first(where:{$0.id.uuidString==assignment}) else{throw WorkError("The target assigned to “\(reading.name)” is missing. Choose “Associate target…” and select the original TI2.\nTarget ID · \(assignment)")}
            target=assigned
        }else {
            let matches=record.files.filter{$0.ext=="ti2"}.compactMap{ f->WorkFile? in
                guard let c=try? WorkTable.read(try url(f),indexOnly:true).first,ChartMatch.assess(table,c).verified else{return nil};return f
            }
            if matches.count>1 {throw WorkError("Several TI2 charts match. Choose “Associate target…” to link these readings to one chart.")}
            target=matches.first
        }
        guard let target else {
            if source != nil {throw WorkError(PatchRoleSource.problem)}
            if subset != nil {throw WorkError("Restore the original patch reference before using the measured patches.")}
            let deps=Set(record.files.first{$0.id==reading.id}?.dependencies ?? reading.dependencies ?? []),parent=try url(reading).deletingLastPathComponent()
            let known=record.files.filter{$0.name=="patch-roles.csv"}.contains{deps.contains($0.id) || (try? url($0).deletingLastPathComponent())==parent}
            guard !known,record.requiredRoleTargets?.contains(reading.id) != true,try !ChartAssets.requiresRoles(in:parent) else{
                throw WorkError("Choose the TI2 that matches patch-roles.csv. Use “Associate target…” for “\(reading.name)”.")
            }
            return PatchPlan(roles:Array(repeating:.fit,count:table.rows.count),readingsSHA256:table.sourceDigest)
        }
        let charts=try WorkTable.read(url(target))
        guard let chart=charts.first else{throw WorkError("“\(target.name)” has no readable target table. Restore the TI2 used to print this chart.")}
        let chartName=(target.name as NSString).deletingPathExtension
        let inventory=ChartAssets.attachments(for:target,in:record.files,url:url)
        let required=inventory.required || (record.requiredRoleTargets ?? []).contains(target.id) || (record.requiredRoleTargets ?? []).contains(reading.id)
        let parent=try url(target).deletingLastPathComponent()
        func artifact(_ name:String)throws->WorkFile? {
            let files=inventory.sidecars.filter{$0.name==name}
            guard files.count<2 else{throw WorkError("More than one \(name) is linked to \(target.name). Reopen the original target folder with the matching file.")}
            return files.first
        }
        let manifest=try artifact("patch-roles.csv"),preset=try artifact("preset.json"),purpose=try artifact("target-purpose.json")
        let known=try required || preset != nil || purpose != nil || ChartAssets.requiresRoles(in:parent)
        guard manifest != nil || !known else {throw WorkError("The target is missing patch-roles.csv. Restore the original chart folder before building.")}
        var plan=try PatchPlan.resolve(readings:table,target:chart,chartName:chartName,manifest:try manifest.map(url))
        if let source {
            guard plan.manifestSHA256 != nil,
                  source.chart.map({$0==target.name}) ?? true,
                  source.chartSHA256.map({$0==plan.chartSHA256}) ?? true,
                  source.manifestSHA256.map({$0==plan.manifestSHA256}) ?? true else{throw WorkError(PatchRoleSource.problem)}
        }
        if let subset {
            guard MeasuredSubset(reading:reading,table:table,target:target,chart:chart)==subset else{
                throw WorkError("The chart or measurements changed. Review the unread patches again before building.")
            }
            plan.subsets=[subset]
        }
        let condition=try artifact("print-condition.json")
        plan.files=[target,manifest,preset,purpose,condition].compactMap{$0}
        if let condition{
            plan.conditionSHA256=try Self.stream(url(condition)).digest
            plan.condition=try readRecord([String:String].self,at:url(condition))
        }
        let input=try preset.map{try readRecord(TargetPreset.self,at:url($0))}
        if let b=Int(input?.fields["bits"] ?? ""),(1...16).contains(b){plan.precision.requestedBits=b}
        let page=inventory.pages.first
        if let page,let src=CGImageSourceCreateWithURL(try url(page) as CFURL,nil),
           let props=CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [CFString:Any],let b=props[kCGImagePropertyDepth] as? Int,(1...16).contains(b) {
            let dithered=b==8 && input?.menus["dither"]==1 && input?.menus["format"]==1
            plan.precision.dithered=dithered ? true:nil
            plan.precision.rasterBits=dithered ? 16:b
            plan.files.append(page)
        }
        let commandFile=try artifact("commands.json")
        let commands=try commandFile.map{try readRecord([[String]].self,at:url($0))} ?? []
        let printCommands=commands.filter{($0.first as NSString?)?.lastPathComponent=="printtarg" && ($0.last as NSString?)?.lastPathComponent==chartName}
        let calibrationFlags=printCommands.flatMap{$0.dropFirst().dropLast()}.filter{$0.hasPrefix("-K") || $0.hasPrefix("-I")}
        let mode=input?.menus["cal"] ?? 0
        if mode != 0 || !calibrationFlags.isEmpty {
            guard printCommands.count==1,calibrationFlags.count==1,let flag=calibrationFlags.first,
                  mode==0 || mode==(flag.hasPrefix("-K") ? 1:2),
                  let commandFile,let curve=try artifact("calibration.cal") else{
                throw WorkError("Restore this target’s commands.json and calibration.cal to verify where the calibration was applied.")
            }
            let path=try url(curve)
            try input?.calibrationIdentity?.verify(path)
            guard let table=try WorkTable.read(path).first(where:{$0.kind=="CAL"}),let digest=table.sourceDigest,
                  curve.digest.map({$0==digest}) ?? true else{throw WorkError("The recorded printer calibration is missing or has changed. Restore calibration.cal and commands.json from the original target folder.")}
            if flag.hasPrefix("-K") {
                plan.precision.printCalibration = .afterConversion(try RGBPrintCalibration(table:table),sha256:digest)
                if plan.precision.requestedBits==nil {plan.precision.requestedBits=plan.precision.rasterBits}
            }else{plan.precision.printCalibration = .printer(sha256:digest)}
            plan.files += [commandFile,curve]
        }else if charts.contains(where:{$0.kind=="CAL"}) {plan.precision.printCalibration = .unknown}
        if let checksum=try artifact("SHA256SUMS"){
            let expected=try ChartAssets.manifestHashes(url(checksum))
            for f in plan.files {
                guard let digest=expected[f.name] else{throw WorkError("“"+f.name+"” is not listed in SHA256SUMS. Restore the original checksum list for this target.")}
                guard try Self.stream(url(f)).digest==digest else{throw WorkError("Target checksum mismatch for "+f.name+". Restore the original chart files.")}
            }
            plan.files.append(checksum)
        }
        return plan
    }

    mutating func inheritFit(for profile:WorkFile,from package:OpenWork)throws {
        guard let original=package.record.files.first(where:{$0.id==profile.id}) else{return}
        if let digest=original.digest,try Self.stream(url(profile)).digest != digest {throw WorkError("“\(profile.name)” doesn’t match its saved build record. Restore the ICC from the original build.")}
        let selected=package.selection([original.id],includeComparison:false)
        var joined=record.joinedCuts ?? [:];joined.merge(selected.record.joinedCuts ?? [:]){old,_ in old};record.joinedCuts=joined
        for file in selected.record.files where record.files.allSatisfy({$0.id != file.id}) {
            record.files.append(file);urls[file.id]=try selected.url(file);linkSlots[file.id]=selected.linkSlots[file.id]
        }
        if let i=record.files.firstIndex(where:{$0.id==profile.id}){record.files[i].dependencies=original.dependencies}
        var jobs=record.printJobs ?? [];for j in selected.record.printJobs ?? [] where !jobs.contains(where:{$0.id==j.id}){jobs.append(j)}
        record.printJobs=jobs
        var attempts=record.acquisitionAttempts ?? [];for a in selected.record.acquisitionAttempts ?? [] where !attempts.contains(where:{$0.id==a.id}){attempts.append(a)}
        record.acquisitionAttempts=attempts
        record.buildInputs.merge(selected.record.buildInputs){old,_ in old}
        if let merges=selected.record.roundMerges {
            var current=record.roundMerges ?? [:];current.merge(merges){old,_ in old};record.roundMerges=current
        }
        var fits=record.candidateFits ?? [:];fits.merge(selected.record.candidateFits ?? [:]){old,_ in old};record.candidateFits=fits
        if let bases=selected.record.profileBases {
            record.profileBases=(record.profileBases ?? [:]).merging(bases){old,_ in old}
        }
        record.targets.merge(selected.record.targets){old,_ in old}
        if let sources=selected.record.fileSources {
            record.fileSources=(record.fileSources ?? [:]).merging(sources){existing,_ in existing}
        }
        var origins=record.evidenceOrigins ?? [:];origins.merge(selected.record.evidenceOrigins ?? [:]){old,_ in old};record.evidenceOrigins=origins
        record.requiredRoleTargets=Array(Set((record.requiredRoleTargets ?? [])+(selected.record.requiredRoleTargets ?? [])))
    }
}
