import AppKit

private func verifyReaderRecovery()throws {
    let chart="Original chart"
    let blank=TargetPreset(fields:[:],menus:[:],rulerSpan:515,manualSpan:260,plannerTotal:48,validation:0,repeats:0,boundary:0)
    func recovered(_ commands:[[String]],over original:TargetPreset)->TargetPreset {
        var result=original
        ChartReaderSettings.recoverReader(in:&result,commands:commands,chart:chart)
        return result
    }
    func command(_ flags:[String])->[String] {["printtarg"]+flags+[chart]}
    let basic=command(["-ii1"])
    let saved=recovered([basic],over:blank)
    guard saved.menus["instrument"]==ChartReaderSettings.savedI1,saved.fields["length"]=="10",
          saved.fields["across"]=="8",saved.fields["scale"]=="1" else{throw WorkError("An i1 layout assumed a specific reader.")}
    let full=command(["-i3p","-a1.125","-P","-A1.2","-b","-S","-x","A-Z","-y","1-9","-I","../calibration.cal","-r","-R17"])
    let plus=recovered([["targen","-i41",chart],["printtarg","-ii1","Other chart"],full],over:blank)
    guard plus.menus["instrument"]==0,plus.menus["guide"]==1,plus.fields["length"]=="22.5",plus.fields["across"]=="18",
          plus.fields["gapScale"]=="1.2",plus.menus["gap"]==2,plus.menus["recognition"]==2,plus.menus["order"]==nil else{
        throw WorkError("The saved 3 Plus geometry or prepared replay order changed.")
    }
    var partial=blank
    partial.fields=["scale":"1.250","gapScale":"1.50"];partial.menus=["gap":1,"guide":2]
    let filled=recovered([basic],over:partial)
    guard filled.fields["scale"]=="1.250",filled.fields["gapScale"]=="1.50",filled.fields["length"]=="12.5",
          filled.fields["across"]=="10",filled.menus["gap"]==1 else{throw WorkError("Reader recovery replaced explicit preset values.")}
    for reader in [0,1,8] {
        var known=partial
        known.menus["instrument"]=reader
        guard recovered([basic],over:known)==known else{throw WorkError("A recorded command replaced the saved reader.")}
    }
    guard recovered([basic,full],over:partial)==partial else{throw WorkError("Multiple render commands chose a reader.")}
    for key in ["scale","gapScale"] {
        var broken=partial
        broken.fields[key]="0"
        guard recovered([basic],over:broken)==broken else{throw WorkError("Reader recovery accepted an invalid saved scale.")}
    }
    for flags in [["-x","-ii1"],["-ii1","-K"],["-ii1","-i3p"],["-iunknown"],["-ii1","-a1","-a2"],
                  ["-ii1","-A1","-A2"],["-ii1","-abad"],["-ii1","-A0"],["-ii1","-b","-n"],["-ii1","-s","-S"],
                  ["-ii1","-K","-i3p"],["-ii1","-p0x10"],["-ii1","-Q0"],["-ii1","-T0"]] {
        guard recovered([command(flags)],over:partial)==partial else{throw WorkError("Invalid reader recovery from "+flags.joined(separator:" "))}
    }
}

func verifyStoredTargets(in root:URL)throws {
    try verifyReaderRecovery()
    let fm=FileManager.default,library=root.appendingPathComponent("Project")
    try fm.createDirectory(at:library,withIntermediateDirectories:true)
    func check(_ passed:Bool,_ why:String)throws {if !passed {throw WorkError("Stored target · "+why)}}
    let curve=root.appendingPathComponent("Press.cal")
    let cal="CAL\nDEVICE_CLASS OUTPUT\nCOLOR_REP iRGB\nNUMBER_OF_FIELDS 4\nBEGIN_DATA_FORMAT\nRGB_I RGB_R RGB_G RGB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 3\nBEGIN_DATA\n0 0 0 0\n0.5 0.30 0.45 0.60\n1 1 1 1\nEND_DATA\n"
    try Data(cal.utf8).write(to:curve)
    let identity=try ExternalInputIdentity.capture(curve)
    let input=try RGBPrintCalibration(table:WorkTable.read(curve)[0])
    func base(_ mode:Int)->TargetPreset {
        TargetPreset(fields:["width":"914.4","height":"515","total":"48","margin":"6","span":"260","gapScale":"1.2"],
                     menus:["feed":1,"stock":9,"cal":mode,"source":0,"cuts":1,"guide":2,"gap":1,"direction":0],
                     rulerSpan:515,manualSpan:260,calibration:mode>0 ? curve.path:nil,plannerTotal:48,
                     validation:0,repeats:0,boundary:0,gray:0,calibrationIdentity:mode>0 ? identity:nil)
    }
    func job(_ preset:TargetPreset)throws->TargetExport {
        var flags=["-ii1","-S","-T45","-M6","-r"]
        if let url=preset.calibration {flags += [preset.menus["cal"]==1 ? "-K":"-I",url]}
        return TargetExport(printCondition:[:],preset:preset,total:48,capacity:80,pages:1,width:914.4,fullLength:515,
                            finalLength:515,scanSpan:260,across:false,argyll:preset.menus["source"]==0,flags:flags)
    }
    for mode in 0...2 {
        let chart=root.appendingPathComponent("Printed \(mode)")
        try job(base(mode)).write(to:chart,chartName:"Original chart")
        guard let target=try ChartAssets.designs(in:chart,project:UUID(),index:0).first else{throw WorkError("Missing chart.")}
        if mode==0 {
            try verifyLegacyPathCollision(target,in:root)
            try verifyLegacyPaperImport(target,in:root)
            try verifyAmbiguousStock(target,in:root)
            try verifyPartialReaderDrafts(target,preset:base(0),in:root)
            try verifySharedPageNames(target,in:root)
        }
        let loose=ImportedTargetDesign(file:target.file,url:target.url,pages:[])
        let original=try SavedChartRecipes(target)
        let fresh=ProfileProject(id:UUID())
        try check(DraftPaper.opening(fresh,selected:nil).paper.stock==0,"new projects lost the default sheet")
        var received=fresh
        received.targets=[chart]
        received.activeTarget=target.file.digest
        let adopted=DraftPaper.opening(received,selected:target)
        try check(adopted.paper.feed == .roll && adopted.paper.current.width=="914.4","absent draft ignored the verified roll")
        try check(adopted.note.text.contains(target.file.name) && adopted.note.text.contains("36 in wide"),"missing selected roll description")
        var restoredPlan=base(0)
        restoredPlan.fields=["total":"48"]
        restoredPlan.menus=["source":1,"autoReserve":0,"basis":0,"guide":0,"cuts":0,"gap":0,"direction":1,"cal":0]
        adopted.apply(to:&restoredPlan)
        try check(restoredPlan.menus["cuts"]==1 && restoredPlan.menus["direction"]==0 && restoredPlan.menus["guide"]==2 &&
                  restoredPlan.fields["span"]=="260" && restoredPlan.fields["margin"]=="6" && restoredPlan.fields["gapScale"]=="1.2" &&
                  restoredPlan.fields["width"]=="914.4" && restoredPlan.manualSpan==260,"selected roll lost the saved placement")
        try check(restoredPlan.menus["instrument"]==ChartReaderSettings.savedI1 && restoredPlan.fields["length"]=="10" && restoredPlan.fields["across"]=="8" &&
                  restoredPlan.fields["scale"]=="1","a saved i1 layout fell back to i1Pro 3 Plus geometry")
        try check(restoredPlan.menus["source"]==1 && restoredPlan.menus["cal"]==0 && restoredPlan.calibration==nil &&
                  restoredPlan.calibrationIdentity==nil && restoredPlan.recipes==nil,"adopted an unrelated plan or a curve from the sender")
        var resumed=received
        var a3=base(0)
        a3.menus["cuts"]=0;a3.fields["margin"]="10"
        a3.menus["feed"]=0;a3.menus["stock"]=0;a3.fields["width"]="297";a3.fields["height"]="420"
        resumed.layout=a3
        var editing=DraftPaper.opening(resumed,selected:target)
        var savedA3=a3
        editing.apply(to:&savedA3)
        try check(savedA3.fields["margin"]=="10" && savedA3.menus["cuts"]==0,"verified target placement overwrote a draft")
        try check(editing.paper.stock==0 && editing.note.text.contains("A3") && editing.note.text.contains("36 in wide"),
                  "a saved A3 draft hid the selected roll or was overwritten by it")
        editing.paper.remember(width:"380",length:"470",stock:SheetSizePresets.customIndex)
        editing.note.draft="Edited draft · "+editing.paper.description
        try check(editing.note.text.contains("380") && editing.note.text.contains("36 in wide"),"editing hid the selected roll")
        editing.note.selected=DraftPaper.Selection(loose)
        try check(editing.note.text.contains("No stock") && !editing.note.text.contains("36 in wide"),
                  "switching to a standalone TI2 kept the previous stock label")
        editing.note.selected=nil
        try check(editing.note.text==editing.note.draft && editing.paper.current.width=="380","switching charts changed the edited draft")
        let standalone=DraftPaper.opening(received,selected:loose)
        try check(standalone.paper.missingSize && standalone.paper.feed==nil,"a loose TI2 silently selected A3")
        var invalid=base(0)
        invalid.fields["height"]=nil
        invalid.fields["margin"]="8";invalid.menus["cuts"]=nil;received.layout=invalid
        let restored=DraftPaper.opening(received,selected:target)
        restored.apply(to:&invalid)
        try check(restored.paper.current.width=="914.4" && invalid.menus["cuts"]==1 && invalid.fields["margin"]=="8",
                  "repairing the stock overwrote a draft edit or lost the roll settings")
        for (label,source) in [("complete",target),("loose",loose)] {
            let stored=try StoredTargetLayout(source)
            let needsMode=label=="loose" && mode>0
            try check(stored.needsCalibrationChoice==needsMode,"ambiguity of \(label) mode \(mode)")
            if needsMode {
                try check((try? stored.draft(over:base(0),revising:false))==nil,"silently discarded a CAL")
                let discarded=try stored.draft(over:base(0),revising:false,calibration:0)
                try check(discarded.calibration==nil && discarded.menus["cal"]==0,"explicit discard")
            }
            var current=base(0)
            if label=="complete" {current.menus["cuts"]=0}
            else{
                var legacy=current
                legacy.menus["cuts"]=nil
                try check(try stored.draft(over:legacy,revising:false,calibration:needsMode ? mode:nil).menus["cuts"]==0,
                          "missing last cut setting lost the default")
            }
            let draft=try stored.draft(over:current,revising:false,calibration:needsMode ? mode:nil)
            let kept=try PreparedTargetPreset(draft,in:library,embedded:stored.embedded,copyCurve:true).take()
            try check(kept.menus["cuts"]==1,"equal cuts became a short final cut")
            try check(kept.menus["cal"]==mode && kept.recipes?.savedChart?.rows==original.rows,"changed patch data")
            if mode>0 {
                guard let url=kept.calibration.map({URL(fileURLWithPath:$0)}) else{throw WorkError("Lost the saved curve.")}
                try check(ProjectFolderExport.regularMember(url,in:library),"curve still depends on original target")
                try check(try RGBPrintCalibration(table:WorkTable.read(url)[0])==input,"different CAL in project")
            }
            let out=root.appendingPathComponent("Layout \(label) \(mode)")
            var replay=try job(kept)
            replay.preparedLayout=try PreparedPatchLayout(replay)
            try replay.write(to:out,chartName:"Named chart")
            let tables=try WorkTable.read(out.appendingPathComponent("Named chart.ti2"))
            let files=ChartAssets.generatedPrintFiles(in:out)
            try check(files.count==1 && tables.count==(mode==0 ? 1:2),"CAL/table count or sheet count")
            if mode>0 {try check(try RGBPrintCalibration(table:tables[1])==input,"lost CAL in TI2")}
            let encoding=try TargetEncoding(flags:replay.flags,calibration:curve)
            try verifyPrintedCenters(files[0],dpi:45,bits:16,chart:tables[0],expected:original.rows.map{encoding.delivered($0.normalized)})
            let note=try String(contentsOf:out.appendingPathComponent("Target.txt"),encoding:.utf8)
            let commands=try JSONDecoder().decode([[String]].self,from:Data(contentsOf:out.appendingPathComponent("commands.json")))
            try check(note.contains(["No calibration","already applied","externally"][mode]) && note.contains("patch-roles.csv"),"missing operator handoff")
            try check(commands.contains{$0.contains("-K")}==(mode==1) && commands.contains{$0.contains("-I")}==(mode==2),"incorrect replay flags")
        }
        let removed=chart.appendingPathComponent("preset.json")
        let before=try Data(contentsOf:removed)
        try Data("{}".utf8).write(to:removed)
        try check((try? StoredTargetLayout(target))==nil,"accepted a modified preset")
        try fm.removeItem(at:removed)
        guard let missing=try ChartAssets.designs(in:chart,project:UUID(),index:0).first else{throw WorkError("Missing chart after preset removal.")}
        try check((try? StoredTargetLayout(missing))==nil,"borrowed paper after preset removal")
        let unresolved=DraftPaper.opening(received,selected:missing)
        try check(unresolved.paper.missingSize && unresolved.paper.index==2,"a missing declared preset silently authorized A3")
        unresolved.paper.apply(to:&invalid)
        try check(invalid.fields["width"]=="" && invalid.fields["height"]=="" && invalid.menus["basis"]==0,
                  "saving an unresolved draft fabricated physical dimensions")
        let located=root.appendingPathComponent("Located.json")
        try before.write(to:located)
        let recovered=try StoredTargetLayout(missing,located:["preset.json":located])
        try check(recovered.preset?.fields["width"]=="914.4","lost original width on Locate")
    }
    for name in ["en_US","fr_FR","de_DE"] {
        let locale=Locale(identifier:name),decimal=locale.decimalSeparator ?? "."
        try check(LayoutNumber.millimeters("36"+decimal+"5",locale:locale)=="927.1","decimal inches in "+name)
        try check(LayoutNumber.canonical("914"+decimal+"4",locale:locale)=="914.4","decimal mm in "+name)
        for bad in ["3,000.50","3.000,50","9 14,4","36,5 in","nan","INF","0x2a","1e2","1.2.3","1,2,3",""] {
            try check(LayoutNumber.canonical(bad,locale:locale)==nil,"invalid dimensions in "+name)
        }
    }
    var plan=base(0)
    plan.menus["stock"]=0
    var paper=DraftPaper(plan)!
    try check(paper.index==1 && paper.current.width=="914.4","36-inch roll was lost")
    paper.select(.sheets)
    paper.remember(width:"215.9",length:"279.4",stock:4)
    paper.select(.roll)
    try check(paper.current.width=="914.4","sheet allowance changed roll")
    paper.remember(width:"",length:"515",stock:9)
    paper.apply(to:&plan)
    plan.menus["stock"]=0;plan.menus["feed"]=0
    let reopened=try JSONDecoder().decode(TargetPreset.self,from:JSONEncoder().encode(plan))
    var result=DraftPaper(reopened)!
    try check(result.index==1 && result.current.width=="914.4","saved media depended on menu order or unfinished typing")
    var truncated=reopened
    truncated.fields["width"]=nil
    try check(DraftPaper(truncated)?.current.width=="914.4","a missing field discarded the saved roll history")
    result.select(.sheets)
    try check(result.stock==4 && result.current.width=="215.9","return to Letter")
    for feed in [nil,8] {
        var partial=base(0)
        partial.menus["feed"]=feed;partial.menus["stock"]=0
        var custom=DraftPaper(partial)!
        try check(custom.feed==nil,"ambiguous feed assumed")
        custom.select(.sheets)
        try check(custom.stock==SheetSizePresets.customIndex && custom.current.width=="914.4","mislabeled A3")
    }
    var a3=base(0)
    a3.menus["feed"]=0;a3.menus["stock"]=0;a3.fields["width"]="297";a3.fields["height"]="420"
    try check(DraftPaper(a3)?.stock==0,"deliberate A3 replaced")
    var previous=ProfileProject(id:UUID())
    previous.previousTargetDrafts=[.init(name:"36-inch roll",preset:base(0))]
    let missing=DraftPaper.opening(previous,selected:nil)
    try check(missing.paper.missingSize && missing.note.text.contains("Presets"),"older drafts silently opened as A3")
    previous.layout=a3
    try check(DraftPaper.opening(previous,selected:nil).paper.feed == .sheets,"an explicit A3 draft was lost")
    let refs=library.appendingPathComponent("Referenced files")
    func snapshot()throws->[String] {try fm.contentsOfDirectory(atPath:refs.path).sorted()}
    let before=try snapshot()
    var problem=base(1)
    var recipe=PatchRecipes(values:["C":root.appendingPathComponent("Missing.cal").path])
    recipe.fileIdentities=["C":ExternalInputIdentity(sha256:String(repeating:"a",count:64))]
    problem.recipes=recipe
    try check((try? PreparedTargetPreset(problem,in:library))==nil,"accepted a missing generator input")
    try check(try snapshot()==before,"a failed preset left copies behind")
    problem.recipes=nil
    try Data((cal+"# changed\n").utf8).write(to:curve)
    try check((try? PreparedTargetPreset(problem,in:library))==nil,"accepted a changed curve")
    try check(try snapshot()==before,"a changed curve left copies behind")
    print("Verified applied, recorded and uncalibrated layouts from complete and standalone TI2s, TIFF centres, handoffs, Locate and failed staging.")
}

private func verifySharedPageNames(_ design:ImportedTargetDesign,in root:URL)throws {
    guard let page=design.pages.first else{throw WorkError("The page menu check needs a printed page.")}
    let stem=(design.file.name as NSString).deletingPathExtension
    let pages=try ["Left","Right","Loose"].map{name->URL in
        let folder=root.appendingPathComponent(name),url=folder.appendingPathComponent(name=="Loose" ? "Loose.tif":"Scan.tif")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try FileManager.default.copyItem(at:page,to:url);return url
    }
    let linked=(0..<2).map{(WorkFile(id:UUID(),path:"Imported/\(stem)_0\($0+1).tif"),pages[$0])}
    let view=ImportedTargetView(source:ImportedTargetDesign(file:design.file,url:design.url,pages:pages,companions:linked),layout:true,initialSelection:2)
    guard let menu=descendants(view,NSPopUpButton.self).first(where:{$0.accessibilityLabel()=="Target page"}),
          menu.itemTitles==[stem+"_01.tif",stem+"_02.tif","Loose.tif"],menu.indexOfSelectedItem==2 else{
        throw WorkError("Linked pages with one file name lost an entry in the page menu.")
    }
}

private func verifyPartialReaderDrafts(_ design:ImportedTargetDesign,preset:TargetPreset,in root:URL)throws {
    var project=ProfileProject(id:UUID()),partial=preset
    partial.fields["scale"]="1.4"
    partial.fields["paper.v1.sheetWidth"]="215.9";partial.fields["paper.v1.sheetLength"]="279.4"
    project.layout=partial
    DraftPaper.opening(project,selected:design).apply(to:&partial)
    guard partial.menus["instrument"]==ChartReaderSettings.savedI1,partial.fields["scale"]=="1.4",
          partial.fields["length"]=="14",partial.fields["across"]=="11.2",partial.fields["paper.v1.sheetWidth"]=="215.9" else{
        throw WorkError("A partial roll draft lost its scale, reader or alternate sheet size.")
    }
    var known=preset
    known.fields["width"]=nil;known.fields["scale"]="1.1";known.menus["instrument"]=0
    known.menus["guide"]=nil;known.menus["recognition"]=nil
    project.layout=known
    DraftPaper.opening(project,selected:design).apply(to:&known)
    guard known.fields["width"]=="914.4",known.menus["instrument"]==0,known.fields["length"]=="22",
          known.fields["across"]=="17.6",known.menus["guide"]==nil,known.menus["recognition"]==nil else{
        throw WorkError("Paper recovery imported another reader’s geometry or template.")
    }
    let folder=design.url.deletingLastPathComponent(),commands=folder.appendingPathComponent("commands.json")
    let changed=root.appendingPathComponent("Changed commands.json")
    try JSONEncoder().encode([["printtarg","-i3p","Original chart"]]).write(to:changed)
    let untrusted=try design.recordedPreset(located:["commands.json":changed])
    guard untrusted==preset else{throw WorkError("A changed command supplied an unverified reader.")}
    let noInventory=ImportedTargetDesign(file:design.file,url:design.url,pages:[],companions:design.companions.filter{$0.0.name != "SHA256SUMS"})
    guard try noInventory.recordedPreset()==preset else{throw WorkError("Reader recovery trusted a loose command file.")}
    var explicit=preset
    explicit.menus["instrument"]=8;explicit.fields["scale"]="1.25"
    let saved=root.appendingPathComponent("Known reader.json")
    try JSONEncoder().encode(explicit).write(to:saved)
    let member=WorkFile(id:UUID(),path:"preset.json",digest:try OpenWork.stream(saved).digest)
    let older=ImportedTargetDesign(file:design.file,url:design.url,pages:[],companions:[(member,saved)])
    guard let restored=try older.recordedPreset(),restored.menus["instrument"]==8,
          restored.fields["length"]=="12.5",restored.fields["across"]=="10" else{
        throw WorkError("A known i1Pro 3 lost its recorded patch size.")
    }
    let list=try String(contentsOf:folder.appendingPathComponent("SHA256SUMS"),encoding:.utf8)
    let inventory=root.appendingPathComponent("SHA256SUMS")
    try list.split(separator:"\n").filter{!$0.hasSuffix("  commands.json")}.joined(separator:"\n").write(to:inventory,atomically:true,encoding:.utf8)
    let limited=noInventory.companions.filter{$0.0.name != "commands.json"}+[(WorkFile(id:UUID(),path:"SHA256SUMS",digest:try OpenWork.stream(inventory).digest),inventory)]
    let undeclared=ImportedTargetDesign(file:design.file,url:design.url,pages:[],companions:limited)
    guard try undeclared.recordedPreset(located:["commands.json":commands])==preset else{throw WorkError("Locate bypassed the command inventory.")}
}

private func verifyLegacyPathCollision(_ design:ImportedTargetDesign,in root:URL)throws {
    let incoming=root.appendingPathComponent("Received"),sender=root.appendingPathComponent("Earlier location")
    let local=incoming.appendingPathComponent("Targets/Roll"),old=sender.appendingPathComponent("Targets/Roll")
    let destination=root.appendingPathComponent("Ambiguous import")
    try ProjectFolderExport.copyTree(design.url.deletingLastPathComponent(),to:local)
    try ProjectFolderExport.copyTree(local,to:old)
    var project=ProfileProject(id:UUID())
    project.targets=[old];project.activeTarget=design.file.digest
    project.activeGeneratedReference = .init(folderIndex:0,filename:design.file.name)
    let legacy=try JSONEncoder().encode(project)
    try legacy.write(to:incoming.appendingPathComponent("project.json"))
    guard let page=ChartAssets.generatedPrintFiles(in:old).first else{throw WorkError("Missing print for the relocation check.")}
    let sums=old.appendingPathComponent("SHA256SUMS"),inventory=try String(contentsOf:sums,encoding:.utf8)
    let original=try Data(contentsOf:page),digest=try OpenWork.stream(page).digest
    try (original+Data([1])).write(to:page,options:.atomic)
    let changed=try OpenWork.stream(page).digest
    try inventory.replacingOccurrences(of:digest,with:changed).write(to:sums,atomically:true,encoding:.utf8)
    guard try LinkedTargetFolders.targetFiles(old,project:nil)[page.lastPathComponent]==changed,
          (try? ProjectFolderExport.restoreNative(incoming,to:destination))==nil,
          !FileManager.default.fileExists(atPath:destination.path) else{
        throw WorkError("A legacy TI2 match silently selected a different printable page at the original path.")
    }
    var modern=project
    try modern.locateNativeInputs(from:project.nativeRecord(in:incoming),in:incoming)
    guard modern.targets==[old] else{throw WorkError("Explicit external ownership was lost.")}
    try inventory.write(to:sums,atomically:true,encoding:.utf8)
    var copy=project
    guard (try? copy.locateNativeInputs(from:legacy,in:incoming))==nil else{throw WorkError("Matching inventories concealed a changed page.")}
    try original.write(to:page,options:.atomic)
    try copy.locateNativeInputs(from:legacy,in:incoming)
    guard copy.targets.first?.path==local.path else{throw WorkError("An identical print still depended on the sender.")}
    let extra=old.appendingPathComponent("Generator/Other.ti1")
    try Data("unlisted".utf8).write(to:extra)
    copy=project
    guard (try? copy.locateNativeInputs(from:legacy,in:incoming))==nil else{throw WorkError("A nested file escaped the target inventory.")}

    let curve=sender.appendingPathComponent("Referenced files/Press.cal"),stored=incoming.appendingPathComponent("Referenced files/Press.cal")
    try ProjectFolderExport.copyTree(root.appendingPathComponent("Press.cal"),to:curve)
    try ProjectFolderExport.copyTree(curve,to:stored)
    project.targets=[];project.activeTarget=nil
    project.layout=try design.recordedPreset()
    project.layout?.calibration=curve.path
    let draft=try JSONEncoder().encode(project)
    copy=project
    try copy.locateNativeInputs(from:draft,in:incoming)
    guard copy.layout?.calibration==stored.path else{throw WorkError("An identical legacy curve was not rebound.")}
    try Data("another curve".utf8).write(to:curve,options:.atomic)
    copy=project
    guard (try? copy.locateNativeInputs(from:draft,in:incoming))==nil else{throw WorkError("A different legacy curve was accepted.")}
    print("Verified legacy path conflicts for identical TI2s, changed print pages and calibration files.")
}

private func verifyLegacyPaperImport(_ design:ImportedTargetDesign,in root:URL)throws {
    let fm=FileManager.default,workspace=root.appendingPathComponent("Projects")
    try fm.createDirectory(at:workspace,withIntermediateDirectories:true)
    for portable in [false,true] {
        let label=portable ? "Prior portable":"Prior native"
        let incoming=root.appendingPathComponent(label),target=incoming.appendingPathComponent("Targets/Roll")
        let destination=workspace.appendingPathComponent(label)
        try ProjectFolderExport.copyTree(design.url.deletingLastPathComponent(),to:target)
        var p=ProfileProject(id:UUID())
        p.targets=[portable ? URL(string:"Targets/Roll")!:root.appendingPathComponent("Unavailable sender/Targets/Roll")]
        p.activeTarget=design.file.digest
        p.activeGeneratedReference = .init(folderIndex:0,filename:design.file.name)
        try JSONEncoder().encode(p).write(to:incoming.appendingPathComponent("project.json"))
        if portable {
            let legacy=["imports":[String](),"revisions":[]]
            try JSONEncoder().encode(legacy).write(to:incoming.appendingPathComponent("Project files.json"))
        }
        let plan=try ProjectImportPlan(incoming)
        _=try plan.copy(to:destination,filingAs:nil,recoverIncompleteChecks:false)
        try fm.moveItem(at:incoming,to:root.appendingPathComponent("Offline "+label))
        for _ in 0..<2 {
            var reopened=try ProjectImportPlan(destination).project
            let sources=Explorer.loadDesigns(for:reopened,folder:destination,packages:[])
            guard let active=reopened.selectedDesign(in:sources),active.file.digest==design.file.digest,
                  active.url.relativePath(in:destination) != nil else{throw WorkError(label+" lost its selected reference.")}
            let activity=TaskJournal("Opening a saved roll")
            let names=Array(repeating:("Stage",""),count:workflowTools.count)
            let project=try ProjectOpening(reopened.id,in:destination,title:reopened.title,revisions:false,loadProof:false,activity:activity)
            for stage in [1,2,generateStage] {
                var loaded=project
                try loaded.prepare(at:stage,overview:9,stages:names,projects:[reopened],activity:activity){[]}
                try loaded.requireCurrent(at:destination)
                guard loaded.designs.first?.url==active.url,loaded.draftPaper?.paper.current.width=="914.4",
                      loaded.draftPaper?.note.text.contains("36 in wide")==true else{throw WorkError(label+" opened before checking its layout.")}
            }
            let opening=DraftPaper.opening(reopened,selected:active)
            guard opening.paper.feed == .roll,opening.paper.current.width=="914.4",opening.paper.current.length=="515",
                  try active.verifiedPaper()==opening.paper,active.printFiles.expected.values.map(\.sha256).sorted()==design.printFiles.expected.values.map(\.sha256).sorted()
            else{throw WorkError(label+" reopened on different paper or lost the recorded print.")}
            guard var draft=try active.recordedPreset() else{throw WorkError("Missing original preset.")}
            if let existing=reopened.layout {draft=existing}
            else{draft.fields=["total":"48"];draft.menus=["source":0,"cal":0]}
            opening.apply(to:&draft)
            guard draft.menus["instrument"]==ChartReaderSettings.savedI1,draft.menus["cuts"]==1,draft.fields["margin"]=="6",draft.menus["guide"]==2,
                  draft.fields["span"]=="260",draft.menus["direction"]==0 else{throw WorkError(label+" lost its roll layout.")}
            reopened.layout=draft
            try reopened.nativeRecord(in:destination).write(to:destination.appendingPathComponent("project.json"),options:.atomic)
        }
    }
    print("Verified legacy native and portable 36-inch stock and page identities after two offline openings.")
}

private func verifyAmbiguousStock(_ roll:ImportedTargetDesign,in root:URL)throws {
    let sheet=root.appendingPathComponent("Cut sheets")
    let fm=FileManager.default
    try fm.createDirectory(at:sheet,withIntermediateDirectories:true)
    try fm.copyItem(at:roll.url,to:sheet.appendingPathComponent(roll.file.name))
    guard var preset=try roll.recordedPreset() else{throw WorkError("Missing stock test preset.")}
    preset.menus["feed"]=0
    preset.menus["stock"]=SheetSizePresets.customIndex
    try JSONEncoder().encode(preset).write(to:sheet.appendingPathComponent("preset.json"))
    var project=ProfileProject(id:UUID())
    project.targets=[roll.url.deletingLastPathComponent(),sheet]
    project.activeTarget=roll.file.digest
    let designs=try project.targets.indices.flatMap{try project.generatedDesigns(at:$0)}
    let cache=ChartPaperCache()
    func title(_ design:ImportedTargetDesign)throws->String {
        let done=DispatchSemaphore(value:0)
        var label:String?
        cache.read(design){value in
            if !Thread.isMainThread {label=value.title}
            done.signal()
        }
        guard done.wait(timeout:.now()+5) == .success,let label else{throw WorkError("Chart stock blocked the main thread.")}
        return label
    }
    let titles=try designs.map(title)
    var noChoice=project
    noChoice.activeTarget=nil
    guard designs.count==2,try designs[0].verifiedPaper()?.feed == .roll,try designs[1].verifiedPaper()?.feed == .sheets,
          titles[0].contains("36 in wide"),titles[1].contains("Custom sheet"),
          noChoice.selectedDesign(in:designs)==nil,project.selectedDesign(in:[designs[0]])?.file.id==designs[0].file.id,
          project.hasAmbiguousChart(in:designs),project.selectedDesign(in:designs)==nil,
          DraftPaper.opening(project,selected:project.selectedDesign(in:designs)).paper.missingSize else{
        throw WorkError("An old TI2 checksum silently chose between roll and sheet stock.")
    }
    for design in designs {
        try project.chooseDesign(design)
        project=try JSONDecoder().decode(ProfileProject.self,from:JSONEncoder().encode(project))
        let preferred=project.selectedDesign(in:Array(designs.reversed()))
        guard preferred?.file.id==design.file.id,try preferred?.verifiedPaper()==design.verifiedPaper() else{
            throw WorkError("Choosing the original stock did not survive a reorder and project reopen.")
        }
    }
    try Data("{}".utf8).write(to:sheet.appendingPathComponent("preset.json"),options:.atomic)
    guard try title(designs[1])=="Stock unavailable",try title(designs[0])==titles[0] else{
        throw WorkError("A replaced preset reused cached stock or changed a different target.")
    }
    print("Verified explicit roll or sheet selection for two identical TI2 references.")
}
