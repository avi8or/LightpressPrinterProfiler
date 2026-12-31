import AppKit

func verifyPatchEditorRoundTrip(in window:NSWindow)throws {
    let rows=(1...3).map{PatchSourceRow(rgb:[Double($0)/255,0,1],name:"Row \($0)")}
    let initial=PatchSource(name:"Manual swatches",kind:.custom,rows:rows)
    var received=[PatchSource]()
    PatchSourcePicker.custom(in:window,editing:initial,selected:1){source,edit in
        received.append(source)
        let review=PatchSourceReview()
        review.open(in:window,title:source.name,action:"Apply",options:["Keep colors"],diagnosticCount:nil,edit:edit){_ in}
        if received.count==1 {review.display(0,text:"Layout unavailable",valid:false)}
        else {review.display(0,text:"3 sheets",valid:true,change:.init(message:"Add one sheet.",increasesAllowance:true))}
    }
    defer{if let sheet=window.attachedSheet {window.endSheet(sheet,returnCode:.cancel)}}
    func wait(_ title:String?)throws {
        let until=Date().addingTimeInterval(3)
        while window.attachedSheet?.title != title,Date()<until {RunLoop.current.run(until:Date().addingTimeInterval(0.02))}
        if window.attachedSheet?.title != title {throw WorkError("Unexpected source sheet after review.")}
    }
    func click(_ title:String)throws {
        guard let body=window.attachedSheet?.contentView,
              let button=descendants(body,NSButton.self).first(where:{$0.title==title && $0.isEnabled}) else{throw WorkError("Missing "+title)}
        button.performClick(nil)
    }
    guard let editor=window.attachedSheet,let body=editor.contentView,
          let table=descendants(body,NSTableView.self).first else{throw WorkError("The custom source did not open.")}
    try click("Review Paper Use…");try wait("Apply")
    try click("Edit Source…");try wait("Custom RGB")
    guard window.attachedSheet===editor,table.selectedRow==1,table.numberOfRows==3,received==[initial] else{
        throw WorkError("The failed paper review lost the custom patch editor or its selection.")
    }
    try click("Review Paper Use…");try wait("Apply");try click("Keep colors")
    guard let review=window.attachedSheet,let body=review.contentView else{throw WorkError("Missing paper review.")}
    review.layoutIfNeeded()
    guard let change=descendants(body,NSButton.self).first(where:{$0.title=="Change allowance…"}),
          !change.isHiddenOrHasHiddenAncestor,change.frame.width>=change.attributedTitle.size().width,
          descendants(body,NSButton.self).contains(where:{$0.title=="Apply" && !$0.isEnabled}) else{
        throw WorkError("The required allowance change isn’t reachable before Apply.")
    }
    try click("Cancel");try wait(nil)
    guard received==[initial,initial] else{throw WorkError("Returning from review changed the source.")}
}

func verifySavedPatchIdentity(in root:URL)throws {
    let fm=FileManager.default
    var project=ProfileProject(id:UUID()),charts=[ImportedTargetDesign]()
    for index in 0...1 {
        let folder=root.appendingPathComponent("Revision \(index+1)")
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        project.targets.append(folder)
        let reference="CTI2\nNUMBER_OF_FIELDS 4\nBEGIN_DATA_FORMAT\nSAMPLE_ID RGB_R RGB_G RGB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 3\nBEGIN_DATA\n1 10 20 30\n2 40 50 60\n3 70 80 90\nEND_DATA\n"
        try Data(reference.utf8).write(to:folder.appendingPathComponent("Test.ti2"))
        let role=index==0 ? "build":"validation"
        let roles="sample_id,role,chart\n1,build,Test\n2,"+role+",Test\n3,validation,Test\n"
        try Data(roles.utf8).write(to:folder.appendingPathComponent("patch-roles.csv"))
        charts += try project.generatedDesigns(at:index)
    }
    try project.chooseDesign(charts[1])
    func verified(_ design:ImportedTargetDesign)throws->SavedChartRecipes {
        try SavedChartRecipes.verified(design,revision:nil,progress:Progress(totalUnitCount:-1))
    }
    for order in [charts,Array(charts.reversed())] {
        let names=PatchSourcePicker.titles(order,revisions:[nil,nil])
        let revisions=["Group · revision 1","Group · revision 2"]
        guard names==order.map({$0.file.name+" · "+$0.url.deletingLastPathComponent().lastPathComponent}),
              PatchSourcePicker.titles(order,revisions:revisions)==revisions.map({"Test.ti2 · "+$0}),
              PatchSourcePicker.titles([order[0]],revisions:[revisions[0]])==["Test.ti2"] else{
            throw WorkError("The saved patch picker lost a stable folder or revision label.")
        }
        guard let selected=project.selectedDesign(in:order),selected.file.id==charts[1].file.id,
              try verified(selected).rows.filter(\.isBuildPatch).map(\.id)==["1"] else{
            throw WorkError("The picker chose another revision with the same TI2 data.")
        }
    }
    let colliding=charts.map{ImportedTargetDesign(file:$0.file,url:charts[0].url,pages:[])}
    let identifiers=PatchSourcePicker.titles(colliding,revisions:[nil,nil])
    guard Set(identifiers).count==2,zip(colliding,identifiers).allSatisfy({item,label in
        label.hasPrefix("Test.ti2 · "+item.file.id.uuidString.prefix(8))
    }) else{throw WorkError("Two saved targets with one folder lost their occurrence IDs.")}
    guard project.selectedDesign(in:[charts[0]])==nil else{throw WorkError("The picker replaced a missing revision.")}
    project.activeTarget=charts[1].file.digest
    guard project.selectedDesign(in:charts)==nil else{throw WorkError("A digest-only choice silently selected a revision.")}
    let intact=try verified(charts[1]),folder=project.targets[1]
    let roles=folder.appendingPathComponent("patch-roles.csv")
    let bytes=try Data(contentsOf:roles)
    try fm.removeItem(at:roles)
    let damaged=try project.generatedDesigns(at:1)[0]
    guard (try? StoredTargetLayout(damaged))==nil,(try? verified(damaged))==nil,
          try PatchSource.extending(intact,from:[damaged]).saved?.rows==intact.rows else{
        throw WorkError("A missing role file changed a verified draft or permitted a new layout.")
    }
    let standalone=ImportedTargetDesign(file:damaged.file,url:damaged.url,pages:[])
    var fallback=try verified(standalone)
    guard fallback.roleOrigin == .fallback,(try? PatchSource.extending(fallback,from:[damaged]))==nil else{
        throw WorkError("An unverified draft bypassed the required role check.")
    }
    let explicit="sample_id,role,chart\n1,build,Test\n2,build,Test\n3,build,Test\n"
    try Data(explicit.utf8).write(to:roles)
    do {
        _=try StoredTargetLayout(charts[1])
        throw WorkError("The layout accepted changed roles for the original target.")
    }catch let error as WorkError where error.localizedDescription=="Restore patch-roles.csv for this target before creating a layout." {}
    let declared=try verified(project.generatedDesigns(at:1)[0])
    try bytes.write(to:roles)
    let restored=try StoredTargetLayout(project.generatedDesigns(at:1)[0])
    func reopen(_ saved:SavedChartRecipes)throws->SavedChartRecipes {
        try JSONDecoder().decode(SavedChartRecipes.self,from:JSONEncoder().encode(saved))
    }
    guard restored.saved==intact,declared.rows==fallback.rows,try reopen(declared).roleWarning==nil,
          try reopen(fallback).roleWarning=="No role file. Treating all rows as build patches." else{
        throw WorkError("Saved patch sets lost their role origin.")
    }
    fallback.roleOrigin=nil
    guard try reopen(fallback).roleWarning?.contains("older draft")==true else{
        throw WorkError("A legacy draft claimed verified roles.")
    }
}

func verifyPatchSourcePicker(in root:URL)throws {
    try verifySavedPatchIdentity(in:root.appendingPathComponent("Role identity"))
    let folder=root.appendingPathComponent("Saved patch set")
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    let chart=folder.appendingPathComponent("Portrait.ti2"),manifest=folder.appendingPathComponent("patch-roles.csv")
    let condition=folder.appendingPathComponent("print-condition.json")
    let lines=[
        "A 10.12345678 27 95 1 2 3",
        "B 10.12345678 27 95 1 2 3",
        "C 55 60 75 1 2 3",
        "D 10.12345678 27 95 1 2 3",
        "E 80 80 100 1 2 3",
        "F 10.12345679 27 95 1 2 3",
        "G 70 60 75 1 2 3"
    ]
    let target="""
    CTI2
    APPROX_WHITE_POINT "95.05 100 108.88"
    NUMBER_OF_FIELDS 7
    BEGIN_DATA_FORMAT
    SAMPLE_ID RGB_R RGB_G RGB_B XYZ_X XYZ_Y XYZ_Z
    END_DATA_FORMAT
    NUMBER_OF_SETS \(lines.count)
    BEGIN_DATA
    \(lines.joined(separator:"\n"))
    END_DATA

    """
    let roles="sample_id,role,chart\nA,build,Portrait\nB,fit,Portrait\nC,validation,Portrait\nD,repeat of A,Portrait\nE,diagnostic,Portrait\nF,characterization,Portrait\nG,build,Portrait\n"
    let paper=["paper":"Cotton"]
    try Data(target.utf8).write(to:chart)
    try Data(roles.utf8).write(to:manifest)
    try JSONEncoder().encode(paper).write(to:condition)
    let inventory=try [chart,manifest,condition].map{try OpenWork.stream($0).digest+"  "+$0.lastPathComponent}.joined(separator:"\n")
    try Data(inventory.utf8).write(to:folder.appendingPathComponent("SHA256SUMS"))
    guard let source=try ChartAssets.designs(in:folder,project:UUID(),index:0).first else{throw WorkError("Missing test chart.")}
    func read(_ source:ImportedTargetDesign)throws->SavedChartRecipes {
        try SavedChartRecipes.verified(source,revision:"Portrait · revision 2",progress:Progress(totalUnitCount:-1))
    }
    let saved=try read(source)
    let duplicate=try ChartAssets.designs(in:folder,project:UUID(),index:1)[0]
    let matches=[duplicate,source]
    var legacy=saved
    legacy.fileID=nil
    guard saved.spotReferences(in:matches,selected:duplicate).first?.chart.file.id==source.file.id,
          legacy.spotReferences(in:matches).isEmpty,
          legacy.spotReferences(in:matches,selected:source).first?.chart.file.id==source.file.id,
          saved.spotReferences(in:[duplicate]).isEmpty else{throw WorkError("Spot Read used a different occurrence of the same saved chart.")}
    let eligible=saved.rows.filter(\.isBuildPatch)
    guard eligible.map(\.id)==["A","B","F","G"] else{throw WorkError("The saved chart has four selectable build patches.")}
    for order in [eligible,Array(eligible.reversed())] {
        let ids=Set([order[0].id,order[2].id])
        let picked=try saved.subset(ids,name:"Rows 1 and 3",editing:nil)
        let expected=order[0].id=="A" ? ["A","F"]:["B","G"]
        guard picked.rows.compactMap(\.originalID)==expected else{throw WorkError("The saved subset kept the complement of the two selected rows.")}
    }
    let chosen=try saved.subset(["A","B","F"],name:"Portrait",editing:nil)
    let copy=try JSONDecoder().decode(PatchSource.self,from:JSONEncoder().encode(chosen))
    guard copy.valid,copy==chosen,copy.saved?.condition==paper,copy.saved?.revision=="Portrait · revision 2",
          copy.rows.compactMap(\.originalID)==["A","B","F"],copy.rows[0].rgb==copy.rows[1].rgb,copy.rows[0].rgb != copy.rows[2].rgb,
          copy.rows[2].tokens?.first=="10.12345679",copy.rows[2].xyz==["1","2","3"],Set(copy.rows.map(\.id)).count==3 else{
        throw WorkError("Saving a patch subset lost the original IDs, XYZ, roles or device precision.")
    }
    let edited=try saved.subset(["B","F"],name:"Portrait subset",editing:copy)
    let frozen=try PatchSource.frozen(saved)
    guard edited.id==chosen.id,edited.rows==Array(chosen.rows.dropFirst()),frozen.valid,frozen.rows.map(\.role)==saved.rows.map(\.role),
          frozen.saved?.whitePoint=="95.05 100 108.88" else{throw WorkError("Changing the subset replaced surviving rows or lost frozen roles.")}
    for id in ["C","D","E"] where (try? saved.subset(["A",id],name:"Invalid",editing:nil)) != nil {
        throw WorkError("A saved check became a fitting patch.")
    }
    var missing=source;missing.companions.removeAll{$0.0.name=="patch-roles.csv"}
    guard (try? read(missing))==nil else{throw WorkError("A missing role manifest became a generated target.")}
    try Data("{}".utf8).write(to:condition)
    guard (try? read(source))==nil else{throw WorkError("An altered target companion was accepted.")}
    var entry=DevicePatchEntry()
    for invalid in ["","-1","2.5","256"] {
        entry.fields=["Shadow",invalid,"0","255"]
        guard entry.accepted==nil else{throw WorkError("Invalid custom RGB number accepted.")}
    }
    entry.fields=["Shadow","10","0","255"]
    guard let row=entry.accepted,row.preview==[10,0,255],row.name=="Shadow",DevicePatchEntry(row).accepted==row else{
        throw WorkError("Editing a custom RGB patch lost its identity or channel values.")
    }
    try verifyFrozenCuts(in:root)
    print("Verified saved patch subsets, complete split roll reprints, Spot Read source rows, protected roles, source checksums and named device RGB edits.")
}

private func verifyFrozenCuts(in root:URL)throws {
    let folder=root.appendingPathComponent("Split patch set")
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    func write(_ file:String,_ text:String)throws->String {
        let url=folder.appendingPathComponent(file)
        try Data(text.utf8).write(to:url)
        return try OpenWork.stream(url).digest+"  "+file+"\n"
    }
    let header="CTI2\nAPPROX_WHITE_POINT \"95.05 100 108.88\"\nNUMBER_OF_FIELDS 4\nBEGIN_DATA_FORMAT\nSAMPLE_ID RGB_R RGB_G RGB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 2\nBEGIN_DATA\n"
    func designs(_ first:String="12")throws->[ImportedTargetDesign] {
        var sums=try write("Roll-full.ti2",header+"1 55 60 75\n2 90 90 90\nEND_DATA\n")
        sums+=try write("Roll-final.ti2",header+"1 "+first+" 60 75\n3 55 60 75\nEND_DATA\n")
        sums+=try write("patch-roles.csv","sample_id,role,chart\n1,build,Roll-full\n2,validation,Roll-full\n1,build,Roll-final\n3,repeat of 1,Roll-final\n")
        _=try write("SHA256SUMS",sums)
        return try ChartAssets.designs(in:folder,project:UUID(),index:0)
    }
    let both=try designs()
    guard both.count==2 else{throw WorkError("Missing split fixtures.")}
    let partial=try SavedChartRecipes(both[0])
    guard (try? PatchSource.frozen(partial))==nil else{throw WorkError("A legacy draft exported just the first cut of a roll.")}
    let selected=try SavedChartRecipes(both[1])
    let full=try PatchSource.extending(selected,from:both.reversed())
    var stale=both[1]
    let receipt=stale.companions.firstIndex{$0.0.name=="SHA256SUMS"}!
    stale.companions[receipt].0.digest="unrelated"
    guard try PatchSource.extending(selected,from:[stale]+both).saved==full.saved else{
        throw WorkError("A different print's copy of the same TI2 hid the saved split inventory.")
    }
    let output=try PatchOutput(generated:[],sources:[full],validation:0,repeats:0,encoding:TargetEncoding(flags:["-T45"]))
    let reopened=try JSONDecoder().decode(PatchSource.self,from:JSONEncoder().encode(full))
    guard reopened==full,full.valid,full.saved?.cuts?.map(\.ids)==[["1","2"],["1","3"]],
          full.saved?.whitePoint=="95.05 100 108.88",output.roles==["build","validation","build","repeat of 1"],
          (try? PatchSource.extending(selected,from:[both[1]]))==nil,
          (try? PatchSource.extending(selected,from:[]))==nil else{throw WorkError("A frozen split target lost a cut, its roles or its repeat link.")}
    guard var legacy=full.saved else{throw WorkError("Missing complete saved roll.")}
    legacy.cuts=legacy.cuts?.map{var cut=$0;cut.fileID=nil;return cut}
    let restored=try JSONDecoder().decode(SavedChartRecipes.self,from:JSONEncoder().encode(legacy))
    guard try PatchSource.extending(restored,from:[]).saved==legacy,restored.spotReferences(in:both).count==2 else{
        throw WorkError("An older complete roll required new reference IDs.")
    }
    let changed=try designs("55"),other=try SavedChartRecipes(changed[0])
    guard (try? PatchSource.extending(selected,from:changed))==nil,
          (try? PatchSource.extending(other,from:changed))==nil else{throw WorkError("An unrelated cut or ambiguous repeat was accepted.")}

    let paper=TargetPreset(fields:["width":"914.4","height":"515","dpi":"45","total":"4"],menus:["feed":1,"cal":0],rulerSpan:515,manualSpan:260,
                           plannerTotal:4,validation:0,repeats:0,boundary:0)
    func savedRoll(finalCalibration:String="")throws->[ImportedTargetDesign] {
        var sums=try write("Roll-full.ti2",header+"1 55 60 75\n2 100 100 100\nEND_DATA\n")
        sums+=try write("Roll-final.ti2",header+"3 12 60 75\n4 55 60 75\nEND_DATA\n"+finalCalibration)
        sums+=try write("patch-roles.csv","sample_id,role,chart\n1,build,Roll-full\n2,build,Roll-full\n3,validation,Roll-final\n4,repeat of 1,Roll-final\n")
        sums+=try write("preset.json",String(decoding:JSONEncoder().encode(paper),as:UTF8.self))
        _=try write("SHA256SUMS",sums)
        return try ChartAssets.designs(in:folder,project:UUID(),index:0)
    }
    let roll=try savedRoll()
    var a3=paper
    a3.menus["feed"]=0;a3.fields["width"]="297";a3.fields["height"]="420"
    guard roll.count==2 else{throw WorkError("Missing controls-only final cut.")}
    let original=try roll.flatMap{try SavedChartRecipes($0).rows.map(\.rgb)}
    for cut in roll {
        guard (try? StoredTargetLayout(cut,related:[cut]))==nil else{throw WorkError("An incomplete roll became a printable layout.")}
        let stored=try StoredTargetLayout(cut,related:roll)
        guard try stored.draft(over:a3,revising:true)==paper else{throw WorkError("Revising a complete roll changed the saved plan.")}
        let draft=try stored.draft(over:a3,revising:false)
        let preset=try JSONDecoder().decode(TargetPreset.self,from:JSONEncoder().encode(draft))
        guard let set=preset.recipes?.savedChart,preset.plannerTotal==4,set.canExtend,
              preset.fields["width"]=="914.4",preset.menus["feed"]==1,set.rows.map(\.rgb)==original,
              set.rows.map(\.id)==["1","2","3","4"],set.rows.map(\.role)==["build","build","validation","repeat of 1"] else{
            throw WorkError("New Layout from "+cut.file.name+" dropped part of the roll or separated a repeat from its parent.")
        }
        let held=try PatchSource.extending(set,from:[])
        let references=set.spotReferences(in:roll.reversed())
        guard references.map(\.rows)==[0..<2,2..<4],references.map(\.chart.file.id)==roll.map(\.file.id),
              set.spotReferences(in:[cut]).isEmpty else{throw WorkError("Spot Read lost the source row or cut in a saved layout.")}
        let patches=try PatchOutput(generated:[],sources:[held],validation:0,repeats:0,encoding:TargetEncoding(flags:["-T45"]))
        guard patches.roles==["build","build","validation","repeat of 1"],
              try PatchSource.extending(SavedChartRecipes(cut),from:roll).saved==set else{throw WorkError("A combined roll lost its repeat link on extension.")}
        if cut.file.name=="Roll-final.ti2" {
            var job=TargetExport(printCondition:[:],preset:preset,total:4,capacity:80,pages:1,width:914.4,fullLength:515,
                                 finalLength:515,scanSpan:260,across:false,argyll:false,flags:["-ii1","-T45","-M6","-S"])
            job.preparedLayout=try PreparedPatchLayout(job)
            let output=root.appendingPathComponent("Combined roll")
            try job.write(to:output)
            let printed=try ChartAssets.designs(in:output,project:UUID(),index:0)
            guard printed.count==1,try SavedChartRecipes(printed[0]).rows.sorted(by:{$0.id<$1.id}).map(\.role)==patches.roles else{
                throw WorkError("Regeneration from a controls-only final cut changed patch roles.")
            }
        }
    }
    let curve="CAL\nDEVICE_CLASS OUTPUT\nCOLOR_REP iRGB\nNUMBER_OF_FIELDS 4\nBEGIN_DATA_FORMAT\nRGB_I RGB_R RGB_G RGB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 2\nBEGIN_DATA\n0 0 0 0\n1 1 1 1\nEND_DATA\n"
    let mismatch=try savedRoll(finalCalibration:curve)
    guard mismatch.count==2,try WorkTable.read(mismatch[1].url).last?.kind=="CAL",
          (try? StoredTargetLayout(mismatch[0],related:mismatch))==nil else{
        throw WorkError("A split layout accepted a calibration present on only one cut.")
    }
}
