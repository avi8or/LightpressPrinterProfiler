import Foundation

func verifyPatchOutput(in root:URL)throws {
    func check(_ ok:Bool,_ message:String)throws {
        if !ok {throw WorkError("Patch output verification · "+message)}
    }
    let fm=FileManager.default,folder=root.appendingPathComponent("Patch output "+UUID().uuidString)
    try fm.createDirectory(at:folder,withIntermediateDirectories:true)
    let cap=try TargetExport.supplementalCapacity(width:100,height:120,margin:6,instrument:"i1",sixteenBit:true).nominal
    func job(_ n:Int,_ recipes:PatchRecipes,validation:Int=0,repeats:Int=0,roll:Bool=false,argyll:Bool=true)->TargetExport {
        let p=TargetPreset(fields:[:],menus:["source":argyll ? 0:1],rulerSpan:120,manualSpan:120,plannerTotal:n,validation:validation,repeats:repeats,boundary:0,gray:0,recipes:recipes)
        return TargetExport(printCondition:[:],preset:p,total:n,capacity:cap,pages:(n+cap-1)/cap,width:100,fullLength:120,
                            finalLength:roll ? 95:120,scanSpan:120,across:false,argyll:argyll,flags:["-ii1","-T45","-M6","-R17"])
    }
    func replay(_ job:TargetExport,_ preview:PreparedPatchLayout,_ name:String)throws->URL {
        var output=job;output.preparedLayout=preview
        let dest=folder.appendingPathComponent(name)
        try output.write(to:dest,chartName:name)
        let saved=try JSONDecoder().decode(TargetPreset.self,from:Data(contentsOf:dest.appendingPathComponent("preset.json")))
        try saved.validatePlannerState()
        try check(saved==job.preset,"mixed preset lost its accepted device values")
        var ids=Set<Int>()
        for suffix in job.finalLength<job.fullLength ? ["-full","-final"]:[""] {
            let chart=name+suffix
            let before=try WorkTable.read(preview.folder.appendingPathComponent("target"+suffix+".ti2"))[0]
            let after=try WorkTable.read(dest.appendingPathComponent(chart+".ti2"))[0]
            try check(before.fields==after.fields && before.rows==after.rows,"prepared positions or device values changed in "+chart)
            var scan=after;scan.kind="CTI3";scan.rows.reverse()
            let plan=try PatchPlan.resolve(readings:scan,target:after,chartName:chart,manifest:dest.appendingPathComponent("patch-roles.csv"))
            for (index,row) in scan.rows.enumerated() {
                guard let column=scan.fields.firstIndex(of:"SAMPLE_ID"),let id=Int(row[column]),(1...job.total).contains(id),ids.insert(id).inserted,
                      try ChartPatchRole(manifestValue:preview.outputRoles[id-1])==plan.roles[index] else{
                    throw WorkError("Incorrect patch role or ambiguous sample ID on "+chart)
                }
            }
        }
        try check(ids.count==job.total,"lost samples across cuts")
        return dest
    }

    for n in [1,96] {
        let samples=(0..<n).map{i in
            PatchRecipes.SampleSource.Row(rgb:[Double(max(1,i)*541)/65535,0.278,0.836],point:ProofPoint(x:i,y:3),alpha:1)
        }
        var sampled=PatchRecipes(colors:samples.map{$0.rgb.map{Int(($0*255).rounded())}})
        sampled.sampled = .init(imageDigest:"source",profileName:"sRGB",profileDigest:"profile",bits:16,conversion:nil,rows:samples)
        let strip=job(n,sampled,argyll:false)
        let prepared=try PreparedPatchLayout(strip)
        let budget=try PatchBudget(total:n,validation:0,repeats:0,recipes:sampled)
        try check(budget.fitting==0 && budget.diagnostics==n && prepared.characterization.missingWhite==nil &&
                  prepared.outputRows.allSatisfy{$0.purpose == .diagnostic},"an isolated Proof selection was treated as profiling data")
        let name="Proof samples "+String(n)
        let dest=try replay(strip,prepared,name)
        let handoff=try String(contentsOf:dest.appendingPathComponent("Target.txt"),encoding:.utf8)
        let saved=try JSONDecoder().decode(TargetPreset.self,from:Data(contentsOf:dest.appendingPathComponent("preset.json")))
        guard let design=try ChartAssets.designs(in:dest,project:UUID(),index:0).first,
              try design.fittingPurpose() == .diagnostic else{throw WorkError("The saved sample chart was offered for fitting.")}
        try check(saved.recipes?.additions.flatMap{$0.rows.map(\.rgb)}==samples.map(\.rgb) && handoff.contains("no profile-building patches"),
                  "diagnostic handoff or original 16-bit samples lost")
        let mixed=try PreparedPatchLayout(job(n+12,sampled,argyll:false))
        try check(mixed.characterization.fit==n+12 && mixed.characterization.missingWhite==nil,
                  "a mixed profiling chart lost its build roles")
    }
    for (limit,percent) in [("240","240"),("240.25","240.25")] {
        var refusal=""
        do {_=try PreparedPatchLayout(job(48,PatchRecipes(values:["l":limit]),argyll:false))}catch{refusal=failureDetail(error)}
        try check(refusal.contains("Lightpress mix can’t follow the \(percent)% ink limit in Patch Recipes. Clear Ink limit there"),"Lightpress mix did not explain how to clear its ink limit · "+refusal)
    }
    _=try PreparedPatchLayout(job(48,PatchRecipes(values:["l":"300"]),argyll:false))
    let base=job(9,PatchRecipes(),validation:1,repeats:1,argyll:false)
    let original=try replay(base,PreparedPatchLayout(base),"Original")
    let design=try ChartAssets.designs(in:original,project:UUID(),index:0)[0]
    let saved=try SavedChartRecipes(design)
    let frozen=try PatchSource.frozen(saved)
    let extra=try saved.subset(["1"],name:"Reused white",editing:nil)
    let exact=job(10,PatchRecipes().replacingSources(PatchSources(items:[extra,frozen])))
    let preview=try PreparedPatchLayout(exact)
    try check(preview.generatedRows.isEmpty && !preview.commands.contains{($0.first as NSString?)?.lastPathComponent=="targen"} &&
              preview.outputRoles.last=="repeat of 2" && preview.outputRoles[8]=="validation","fixed chart relabeled or regenerated")
    _=try replay(exact,preview,"Exact")
    var conflicting=extra;conflicting.rows=[frozen.rows[7]];conflicting.rows[0].role="build"
    var broken=frozen;broken.rows[8].role="repeat of 999"
    let deep=TargetEncoding(flags:["-T"])
    let pair=[PatchSourceRow(rgb:[1,0,0]),PatchSourceRow(rgb:[1,0,0])]
    let first=try PatchOutput(generated:pair,sources:[],validation:2,repeats:4,encoding:deep)
    let added=PatchSourceRow(rgb:validationCandidate(0).map{Double($0)/255})
    let shifted=try PatchOutput(generated:[added]+pair,sources:[],validation:2,repeats:6,encoding:deep)
    let checks=first.rows.filter{$0.purpose == .holdout}
    let ids=Set(shifted.rows.map(\.id))
    try check(!ids.contains(checks[0].id) && shifted.rows.first(where:{$0.purpose == .holdout})==checks[1] &&
              ids.count==shifted.rows.count && first.rows.suffix(4).map(\.id)==shifted.rows.suffix(4).map(\.id),
              "validation and repeat identity followed a slot instead of the surviving patch")
    for bad in [[conflicting,frozen],[broken]] {
        try check((try? PatchOutput(generated:[],sources:bad,validation:0,repeats:0,encoding:deep))==nil,"conflicting saved holdout or unresolved repeat")
    }
    let raw=job(cap-2,PatchRecipes(values:["l":"300"],spread:"r"))
    let spread=try PreparedPatchLayout(raw)
    let mix=PatchSources(items:[extra,frozen],generated:spread.generatedRows,generatedCounts:spread.generatedCounts,generatedMetadata:spread.generatedMetadata)
    let roll=job(cap+11,PatchRecipes().replacingSources(mix),validation:2,repeats:1,roll:true)
    let split=try PreparedPatchLayout(roll)
    try check(split.generatedRows==spread.generatedRows && split.generatedMetadata==spread.generatedMetadata &&
              split.outputRows.last?.originalID != nil && split.outputRGB.last != [1,1,1],"growing the roll lost its generated set or repeated only paper white")
    let journal=TaskJournal("Export roll")
    _=try replay(roll.reporting(to:journal),split,"Roll")
    let progress=try journal.savedText(in:root)
    var cursor=progress.startIndex
    for stage in ["Rendering full cuts","Checking Roll-full.ti2","Verified \(cap.formatted()) of \(roll.total.formatted()) patches",
                  "Rendering final cut","Checking Roll-final.ti2","Verified \(roll.total.formatted()) of \(roll.total.formatted()) patches",
                  "Verifying files","Saving to"] {
        guard let match=progress.range(of:stage,range:cursor..<progress.endIndex) else{
            throw WorkError("Missing or out-of-order roll progress · "+stage)
        }
        cursor=match.upperBound
    }
    let near=PatchSource(name:"Adjacent",kind:.image,rows:[32768.0,32769.0].map{PatchSourceRow(rgb:[$0/65535,0,1])})
    for (flags,expected) in [(["-T45"],0),(["-t45"],1),(["-t45","-D"],0),(["-T45","-Q6"],1)] {
        let encoding=TargetEncoding(flags:flags)
        let output=try PatchOutput(generated:[],sources:[near],validation:4,repeats:1,encoding:encoding)
        try check(output.duplicateCount==expected && output.rows.count==7 && Set(output.rgb.dropLast().map(encoding.key)).count==6-expected,
                  "collision or validation accounting at "+flags.joined(separator:" "))
    }
    let colors=(0..<150).map{validationCandidate($0).map{Double($0)/255}}
    let info=PatchRecipes.SampleSource(imageDigest:"fixture",profileName:"sRGB",profileDigest:"profile",bits:8,conversion:nil,
                                      rows:colors.map{.init(rgb:$0,point:nil,alpha:nil)})
    let photo=PatchSource(name:"Test image",kind:.image,rows:colors.map{PatchSourceRow(rgb:$0)},image:PatchImageInfo(legacy:info))
    let custom=PatchSource(name:"Device values",kind:.custom,rows:(0..<20).map{PatchSourceRow(rgb:[Double($0)/255,1,0])})
    let mixed=job(1500,PatchRecipes().replacingSources(PatchSources(items:[photo,custom])),validation:30,argyll:false)
    let prepared=try PreparedPatchLayout(mixed)
    try check(prepared.generatedRows.count==1300 && Set(prepared.outputRGB.prefix(1470)).isDisjoint(with:prepared.outputRGB.suffix(30)),
              "a generated validation color was also used for fitting")
    let package=try replay(mixed,prepared,"Trial")
    let chart=try WorkTable.read(package.appendingPathComponent("Trial.ti2"))[0]
    // The synthetic readings test colprof directly because normal builds reject simulated inputs
    let fields=chart.fields.joined(separator:" "),records=chart.rows.reversed().map{$0.joined(separator:" ")}
    let file=folder.appendingPathComponent("Fixture.ti3")
    let text=["CTI3","DEVICE_CLASS OUTPUT","COLOR_REP iRGB_XYZ","ORIGINATOR \"\(SimulatedInstrument.originator)\"",
              "NUMBER_OF_FIELDS \(chart.fields.count)","BEGIN_DATA_FORMAT",fields,"END_DATA_FORMAT","NUMBER_OF_SETS \(records.count)","BEGIN_DATA"]
    try (text+records+["END_DATA",""]).joined(separator:"\n").write(to:file,atomically:true,encoding:.utf8)
    let readings=try WorkTable.read(file)[0]
    let plan=try PatchPlan.resolve(readings:readings,target:chart,chartName:"Trial",manifest:package.appendingPathComponent("patch-roles.csv"))
    try check(plan.fitCount==1470 && plan.holdoutCount==30 && readings.simulated,"mixed measurement partition")
    for (role,name) in [(ChartPatchRole.fit,"Fitting"),(.holdout,"Validation")] {
        let indices=Set(plan.roles.indices.filter{plan.roles[$0]==role})
        try PatchPlan.writeSubset(file,rows:indices,to:folder.appendingPathComponent(name+".ti3"))
    }
    _=try runLayoutTool(argyllTool("colprof"),in:folder,arguments:["-ql","Fitting"])
    let profile=try WorkICC(folder.appendingPathComponent("Fitting.icc"))
    let held=try WorkTable.read(folder.appendingPathComponent("Validation.ti3"))[0]
    let report=try ProfileCheck(profile,table:held,mapping:ColumnMap.standard(held)!)
    let trained=try WorkTable.read(folder.appendingPathComponent("Fitting.ti3"))[0]
    try check(trained.rows.count==1470 && report.rows.count==30,"mixed fit or validation counts")
    print("Verified mixed chart replay, exact fill, split rolls, frozen Argyll colors, reordered readings, repeat links, delivered precision and a 1,470-row fit with 30 held out.")
}
