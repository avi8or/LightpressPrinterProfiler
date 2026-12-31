import AppKit

func verifyWantedSafety(in folder:URL,profile:URL)throws {
    func check(_ value:Bool,_ detail:String)throws {if !value{throw WorkError("Wanted chart · "+detail)}}
    let a=try WantedColor(name:"Orange",l:"50",a:"30",b:"22",condition:"D50 · 2° · M1")
    var b=try WantedColor(name:"Gold",l:"70",a:"15",b:"55",condition:"M1")
    b.suppliedByArtist=true
    let wanted=[a,b]
    try check((try? WantedColor(name:"Other",l:"50",a:"0",b:"0",condition:"D65 / 10°"))==nil,"D65/10° accepted for D50 scoring")
    var filtered=WantedColor(name:"Filtered",lab:a.lab,condition:SpotOptions(values:["filter":"D65"]).measurementCondition("M1"))
    try check(filtered.condition=="D65 filter" && filtered.compatible && !WantedColor(name:"Typed",lab:a.lab,condition:"D65").compatible,"a D50 reading through the D65 filter was refused as a D65 reference")
    filtered.suppliedByArtist=true
    try check(!filtered.compatible,"an artist’s D65 reference passed as a filter reading")
    let read=([50.0,30,22],"M1")
    for l in ["50.0000"," 50 ","50,0000"] {
        let parsed=try WantedColor(name:a.name,l:l,a:"30",b:"22")
        try check(WantedColorForm.measuredCondition(for:parsed.lab,read:read)=="M1","equivalent Lab formatting lost a captured condition")
    }
    try check(WantedColorForm.measuredCondition(for:Lab(l:51,a:30,b:22),read:read)==nil,"a real edit retained the measured condition")
    let key="spotRead.wantedColours.v1"
    guard let defaults=UserDefaults(suiteName:folder.appendingPathComponent("Wanted checks").path) else{throw WorkError("Missing isolated preferences.")}
    let malformed=Data(#"[{"name":"Gray","lab":{"l":50,"a":0,"b":0}},{"name":"Broken","lab":{"l":50,"a":1}},{"name":"Good","lab":{"l":60,"a":5,"b":2}}]"#.utf8)
    defaults.set(malformed,forKey:key)
    var damaged=WantedColors(defaults:defaults)
    try check(damaged.all.count==2 && damaged.recoveryPrompt?.contains("lab.b")==true &&
              damaged.recoveryPrompt?.contains("Broken")==true && (try? damaged.add(a))==nil &&
              defaults.data(forKey:key)==malformed,"adding or cancelling recovery overwrote a partly readable collection")
    try damaged.recover()
    try check(defaults.dictionaryRepresentation().contains{$0.key.hasPrefix(key+".backup.") && ($0.value as? Data)==malformed},"original bytes not backed up")
    try damaged.add(b)
    let reread=WantedColors(defaults:defaults)
    try check(reread.all.count==3 && reread.all.last==b && reread.recoveryPrompt==nil,"intact entries or an artist declaration were lost")
    let unknown=Data(#"{"colors":[]}"#.utf8)
    defaults.set(unknown,forKey:key)
    var unsupported=WantedColors(defaults:defaults)
    try check(unsupported.recoveryPrompt != nil && (try? unsupported.add(b))==nil && defaults.data(forKey:key)==unknown,"an unknown container became an empty collection")
    defaults.set(["wrong":"container"],forKey:key)
    var stale=WantedColors(defaults:defaults)
    defaults.set(["new":"collection"],forKey:key)
    try check((try? stale.recover())==nil && defaults.dictionary(forKey:key)?["new"] as? String=="collection","a stale recovery replaced newer preferences")
    try check(try WantedChartForm.entry(["","",""])==nil,"an intentional clear failed")
    for fields in [["256","1","2"],["","3","4"],["-1","6","5"],["a","1","4"]] {
        do {_=try WantedChartForm.entry(fields);throw WorkError("Invalid RGB comparison accepted.")}
        catch let error as WorkError where error.message.hasPrefix("Enter ") {}
    }
    let lookup=try WantedChart.lookup(wanted,profile:profile)
    try verifySupplementalTasks(in:folder,profile:profile,rows:lookup)
    let progress=Progress(totalUnitCount:0),job=TaskJournal("Wanted colors",cancellation:progress)
    let converted=try WantedChart.recipes(wanted.map(\.lab),profile:profile,job:job)
    try check(converted==lookup.map(\.rgb) && job.view().phase.contains("2 of 2") &&
              job.view().tail.contains("xicclu -fb -ia -pl") && !job.view().tail.contains("[RGB]"),
              "live lookup changed the RGB rows, omitted progress or exposed data rows in the log")
    progress.requestFileCancellation()
    do{_=try WantedChart.recipes([a.lab],profile:profile,job:job);throw WorkError("A canceled lookup started.")}
    catch is CancellationError {}
    let printer=try WorkICC(profile),tags=Set(printer.tags.map(\.signature))
    try check(tags.contains("B2A1") && !tags.contains("B2D3") && lookup.count==2 && lookup[0].source?.digest==printer.digest,
              "absolute intent failed with a conventional printer LUT")
    guard let data=CGColorSpace(name:CGColorSpace.sRGB)?.copyICCData() else{throw WorkError("sRGB unavailable.")}
    let reference=folder.appendingPathComponent("Reference.icc")
    try (data as Data).write(to:reference)
    let eight=TargetEncoding(flags:["-t45"]),deep=TargetEncoding(flags:["-T45"])
    let unapproved=try WantedChart.lookup(wanted,profile:reference),display=try WorkICC(reference)
    let approved=unapproved.map{row in var copy=row;copy.source?.accepted=true;return copy}
    try check((try? WantedChart.delivered(unapproved,encoding:eight,profile:display))==nil &&
              (try WantedChart.delivered(approved,encoding:eight,profile:display)).count==2,"the printer class override was not explicit")
    try Data(contentsOf:profile).write(to:reference)
    try check((try? WantedChart.delivered(approved,encoding:eight,profile:WorkICC(reference)))==nil,"a profile swap reused stale printer values")
    try check(try approved[0].source?.printer().digest != printer.digest,"ICC snapshot changed with its linked file")
    let bad=folder.appendingPathComponent("Broken.icc")
    try Data("No profile".utf8).write(to:bad)
    let failure=TaskJournal("Broken profile")
    do{_=try WantedChart.recipes([a.lab],profile:bad,job:failure);throw WorkError("A broken profile returned RGB.")}
    catch let error as WorkError where ["ArgyllCMS","xicclu","status","RGB printer profile"].allSatisfy(error.message.contains) {}
    try check(failure.view().tail.localizedCaseInsensitiveContains("error"),"missing xicclu diagnostic")
    let file=try FilePrint(space:CGColorSpace.sRGB,printer:printer,intent:.relative,bpc:false)
    var checks=0
    do {
        _=try file.nearest(to:wanted.map(\.lab),cancelled:{checks+=1;return checks>=4})
        throw WorkError("A superseded nearest-color search reached completion.")
    }catch is CancellationError {}
    let pair=zip(wanted,[0.499,0.4995]).map{WantedChartRow(color:$0,rgb:[$1,0.3,0.6],printable:$0.lab,difference:0,source:lookup[0].source)}
    let raster=try WantedChart.delivered(pair,encoding:eight,profile:printer)
    let other=try WantedChart.delivered(pair,encoding:deep,profile:printer)
    try check(raster[0].rgb==raster[1].rgb && raster[0].printable==raster[1].printable &&
              raster[1].difference==workDE00(b.lab,raster[1].printable) && other[0].rgb != other[1].rgb,"prediction ignored delivery precision")
    let plan=WantedChart.target(raster,encoding:eight,profileSHA256:printer.digest)
    try check(PatchOutput(supplemental:plan,encoding:eight).duplicateCount==1 && plan.patches.count==2,"a named aim was dropped")
    try verifyWantedRelayout(plan,in:folder)
    print("Verified immutable printer lookup, class confirmation, D50 aims, 8-/16-bit delivery, relayout, store recovery and cancelled RGB search.")
}

private func verifySupplementalTasks(in folder:URL,profile:URL,rows:[WantedChartRow])throws {
    let copy=folder.appendingPathComponent("Chart source.icc")
    try Data(contentsOf:profile).write(to:copy)
    let work=try OpenWork.open([copy]),file=work.record.files[0]
    let inputs=try SupplementalChartDialog.inputs(work,profile:file,wanted:rows)
    let deep=TargetEncoding(flags:["-T45"])
    let target=try inputs.make(.wanted(inputs.previews[0]),encoding:deep)
    guard inputs.matches(work),target.patches.map(\.rgb)==inputs.previews[0].map(\.rgb) else{
        throw WorkError("The chart worker changed a wanted aim or the source identity.")
    }
    var changed=work
    changed.record.project=UUID()
    guard !inputs.matches(changed) else{throw WorkError("Another project accepted stale chart inputs.")}
    changed=work;changed.record.targets[file.id.uuidString]=UUID().uuidString
    guard !inputs.matches(changed) else{throw WorkError("A chart reassignment accepted earlier inputs.")}
    let progress=Progress(totalUnitCount:0);progress.cancel()
    do {
        _=try inputs.make(.verification(12,0),encoding:deep,progress:progress)
        throw WorkError("A canceled supplemental design returned a chart.")
    }catch is CancellationError {}
    let verify=try inputs.make(.verification(12,0),encoding:deep)
    guard verify.patches.count==12 else{throw WorkError("The verification chart worker lost patches.")}
    try Data("Replaced".utf8).write(to:copy,options:.atomic)
    guard (try? inputs.make(.wanted(inputs.previews[0]),encoding:deep))==nil else{
        throw WorkError("A changed printer profile was accepted after the paper estimate.")
    }
}

private func verifyWantedRelayout(_ purpose:SupplementalTarget,in folder:URL)throws {
    func export(_ name:String,_ preset:TargetPreset,supplemental:SupplementalTarget?)throws->URL {
        let url=folder.appendingPathComponent(name)
        let length=supplemental==nil ? 320.0:297.0
        let job=TargetExport(printCondition:[:],preset:preset,total:2,capacity:300,pages:1,width:210,fullLength:length,
                             finalLength:length,scanSpan:length,across:false,argyll:false,flags:["-ii1","-t45","-M6","-R73"],supplemental:supplemental)
        try job.write(to:url,chartName:name)
        return url
    }
    var preset=TargetPreset(fields:[:],menus:["source":1,"format":1],rulerSpan:297,manualSpan:297,plannerTotal:2,validation:0,repeats:0,boundary:0)
    let initial=try export("Aims",preset,supplemental:purpose)
    let design=try ChartAssets.designs(in:initial,project:UUID(),index:0)[0]
    let saved=try SavedChartRecipes(design)
    var recipes=PatchRecipes(colors:saved.rows.map(\.preview));recipes.savedChart=saved
    preset.recipes=recipes
    let revised=try export("Aims revised",preset,supplemental:nil)
    let chart=try SpotReference(wantedChart:revised)
    guard chart.patches.count==purpose.patches.count,chart.patches.allSatisfy({patch in
        purpose.patches.contains{$0.name==patch.name && $0.wanted==patch.lab && $0.condition==patch.condition && $0.suppliedByArtist==patch.suppliedByArtist}
    }) else{throw WorkError("New Layout lost a wanted name, Lab aim or measurement condition.")}
    let purposeURL=initial.appendingPathComponent("target-purpose.json")
    try Data("{}".utf8).write(to:purposeURL)
    guard (try? SavedChartRecipes(design))==nil else{throw WorkError("A changed purpose record was accepted.")}
    let offline=ImportedTargetDesign(file:design.file,url:initial.appendingPathComponent("Missing.ti2"),pages:[])
    let unrelated=try SupplementalChartDialog.history(earlier:[offline],associated:[],requireNovelty:false)
    guard unrelated.isEmpty,(try? SupplementalChartDialog.history(earlier:[offline],associated:[],requireNovelty:true))==nil else{
        throw WorkError("Local and novelty checks used the same project history.")
    }
    let simulated=folder.appendingPathComponent("commands.json")
    try JSONEncoder().encode([["printtarg","-K","printer.cal","Aims"]]).write(to:simulated)
    let command=WorkFile(id:UUID(),path:"commands.json",digest:try OpenWork.stream(simulated).digest)
    let calibrated=ImportedTargetDesign(file:design.file,url:design.url,pages:[],companions:[(command,simulated)])
    guard try SupplementalChartDialog.history(earlier:[calibrated],associated:[],requireNovelty:false).isEmpty,
          (try? SupplementalChartDialog.history(earlier:[],associated:[calibrated],requireNovelty:false))==nil else{
        throw WorkError("Local calibration checks were not tied to the selected profile.")
    }
}
