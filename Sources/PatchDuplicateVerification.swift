import Foundation

func verifyPatchDuplicates(in root:URL)throws {
    func check(_ ok:Bool,_ detail:String)throws {
        guard ok else{throw WorkError("Duplicate review · "+detail)}
    }
    let fm=FileManager.default,dir=root.appendingPathComponent("Duplicate edits")
    try fm.createDirectory(at:dir,withIntermediateDirectories:true)
    let capacity=try TargetExport.supplementalCapacity(width:210,height:297,margin:6,instrument:"i1",sixteenBit:true)
    func job(_ preset:TargetPreset)->TargetExport {
        TargetExport(printCondition:[:],preset:preset,total:preset.plannerTotal,capacity:capacity.nominal,
                     pages:capacity.pages(for:preset.plannerTotal),width:210,fullLength:297,finalLength:297,
                     scanSpan:297,across:false,argyll:preset.menus["source"] != 1,flags:["-ii1","-T45","-M6","-R17"])
    }
    func preset(_ recipes:PatchRecipes,_ count:Int,reserve:Bool=false)->TargetPreset {
        TargetPreset(fields:["total":String(count)],menus:["source":0,"autoReserve":reserve ? 1:0],
                     rulerSpan:297,manualSpan:297,plannerTotal:count,validation:reserve ? 343:0,
                     repeats:reserve ? 86:0,boundary:0,gray:0,recipes:recipes)
    }
    let repeated=(0..<10).map{[Double($0+100)/255,17.0/255,97.0/255]}
    func manual(_ name:String)->PatchSource {
        PatchSource(name:name,kind:.custom,rows:repeated.map{PatchSourceRow(rgb:$0)})
    }
    let left=manual("A"),right=manual("B")
    let original=preset(PatchRecipes(spread:"q").replacingSources(PatchSources(items:[left,right])),3000,reserve:true)
    let prepared=try PreparedPatchLayout(job(original))
    let plan=try PatchDuplicatePlan(prepared)
    let extras=plan.suggested(includeEncoded:false)
    let saved=Set((2551..<2561)),alternate=plan.suggested(includeEncoded:false,keeping:extras)
    try check(prepared.generatedRows.count==2551 && extras==Set(2561..<2571) && alternate==saved,"the requested duplicate source did not survive")
    try check((try? plan.check(extras.union(saved),includeEncoded:true))==nil,"both occurrences were removable")
    for count in [1,4,10] {
        let selected=Set(extras.sorted().prefix(count))
        let smaller=try plan.proposal(removing:selected,includeEncoded:false,refill:false,progress:Progress())
        try check(smaller.plannerTotal==3000-count && smaller.fields["total"]==String(3000-count),"manual removal changed other counts")
    }
    let task=Progress();task.cancel()
    try check((try? plan.proposal(removing:extras,includeEncoded:false,refill:true,progress:task))==nil,"cancelled review produced a proposal")
    var cube=PatchRecipes()
    cube.values["m"]="5"
    let recipe=TaskJournal("Patch recipe",cancellation:Progress(totalUnitCount:0))
    try check(try cube.minimumBuild(gray:0,build:48,job:recipe)==125 && recipe.view().tail.contains("targen "),
              "the recipe estimate lost targen output or changed the cube count")
    recipe.cancellation?.requestFileCancellation()
    do{_=try cube.minimumBuild(gray:0,build:48,job:recipe);throw WorkError("A canceled recipe check returned a result.")}
    catch is CancellationError {}
    let old=prepared.outputRows,oldIDs=Set(old.map(\.id)),oldCodes=Set(old.map{prepared.encoding.key($0.emittedRGB)})
    let survivorIDs=oldIDs.subtracting(extras.map{old[$0].id})
    for refill in [false,true] {
        let activity=TaskJournal("Duplicate patches")
        let changed=try plan.proposal(removing:extras,includeEncoded:false,refill:refill,progress:Progress(),job:activity)
        let transcript=try activity.savedText(in:root)
        try check(transcript.contains("targen ")==refill,"the duplicate review task omitted the replacement generator or ran it during removal")
        let decoded=try JSONDecoder().decode(TargetPreset.self,from:JSONEncoder().encode(changed))
        let expected=refill ? 3000:2990
        try check(decoded==changed && changed.plannerTotal==expected && changed.menus["autoReserve"]==0 &&
                  changed.recipes?.sources?.items==[left],"review lost source identity or counts on reopen")
        let revised=try PreparedPatchLayout(job(decoded))
        let output=revised.outputRows
        try check(output.count==expected && output.filter{$0.purpose == .fit}.count==expected-429 &&
                  oldIDs.intersection(revised.outputIDs)==survivorIDs,"changed fitting count or retained fewer than 2,990 original IDs")
        try check(old.filter{$0.purpose == .holdout}==output.filter{$0.purpose == .holdout},"a held-out color changed")
        try check(decoded.recipes?.sources?.heldReserves==Array(output.suffix(429)),"saved repeat numbers no longer point to the reviewed parents")
        let parents=output.suffix(86).compactMap(\.originalID)
        try check(parents.count==86 && old.suffix(86).compactMap(\.originalID)==parents,"a repeat parent changed")
        for row in output.suffix(86) {
            guard let number=Int(row.role.dropFirst(10)),output[number-1].id==row.originalID else{throw WorkError("A repeat points to the wrong occurrence.")}
        }
        let after=Set(output.map{revised.encoding.key($0.emittedRGB)})
        try check(oldCodes.isSubset(of:after) && after.count==oldCodes.count+(refill ? 10:0),"the replacement pool did not supply new output colors")
        var export=job(decoded);export.preparedLayout=revised
        let name="Edited \(expected)",target=dir.appendingPathComponent(name)
        try export.write(to:target,chartName:name)
        let table=try WorkTable.read(target.appendingPathComponent(name+".ti2"))[0]
        let roles=try PatchPlan.resolve(readings:table,target:table,chartName:name,manifest:target.appendingPathComponent("patch-roles.csv"))
        try check(table.rows.count==expected && roles.controlCount==86 && roles.holdoutCount==343 &&
                  roles.fitCount==expected-429,"the written chart changed count or roles")
    }
    var pool=[PatchSourceRow]()
    for i in 0..<32 {
        let row=PatchSourceRow(rgb:[Double(110+i)/255,0.0,17.0/255])
        if !oldCodes.contains(prepared.encoding.key(row.rgb)){pool.append(row)}
    }
    try check(pool.count>=7,"no unique candidates for the shortfall fixture")
    do {
        _=try plan.proposal(removing:extras,includeEncoded:true,refill:true,progress:Progress()){n in
            Array(pool.prefix(7))+Array(repeating:pool[0],count:n-7)
        }
        throw WorkError("A seven-of-ten refill changed the chart.")
    }catch let e as WorkError where e.message.contains("7 unique replacements found. 3 more needed") {}
    let short=try? plan.proposal(removing:extras,includeEncoded:true,refill:true,progress:Progress()){_ in pool}
    try check(short==nil && prepared.preset==original,"a generator-count mismatch changed the draft")

    let sweep=PatchSourceReview.manualDiagnostic([left],from:original)!
    let manualLayout=try PreparedPatchLayout(job(sweep))
    try check(manualLayout.generatedRows.isEmpty && manualLayout.outputRoles==Array(repeating:"diagnostic",count:10),"manual survey became profile training data")
    var diagnostic=job(sweep);diagnostic.preparedLayout=manualLayout
    try diagnostic.write(to:dir.appendingPathComponent("Ramp"),chartName:"Ramp")
    let ramp=try ChartAssets.designs(in:dir.appendingPathComponent("Ramp"),project:UUID(),index:0)[0]
    let savedRamp=try SavedChartRecipes(ramp)
    try check(savedRamp.rows.allSatisfy{$0.role=="diagnostic"},"diagnostic roles did not survive relayout")
    try verifyDuplicateLimits()
    try verifyMixedReview(in:dir,job:job)
    try verifyValidationCoverage(in:dir)
    print("Verified 3,000 → 2,990 or 3,000 with 10 unique replacements, 343 unchanged checks and 86 stable repeat parents through TI2 replay.")
}

private func verifyMixedReview(in dir:URL,job:(TargetPreset)->TargetExport)throws {
    func check(_ ok:Bool,_ message:String)throws {
        guard ok else{throw WorkError("Mixed duplicate review · "+message)}
    }
    func chart(_ name:String,_ values:[(String,String,String)])throws->SavedChartRecipes {
        let rows=values.map{id,level,role in ["id":id,"rgb":Array(repeating:level,count:3),"role":role] as [String:Any]}
        let data=try JSONSerialization.data(withJSONObject:["name":name,"digest":name,"rows":rows])
        return try JSONDecoder().decode(SavedChartRecipes.self,from:data)
    }
    func neutral(_ v:Double)->[Double]{Array(repeating:v,count:3)}
    let manual=PatchSource(name:"Manual",kind:.custom,rows:[1,0.4,0.4].map{PatchSourceRow(rgb:neutral($0))})
    let other=PatchSource(name:"Second",kind:.custom,rows:[PatchSourceRow(rgb:neutral(0.4))])
    let points=(0..<3).map{ProofPoint(x:$0,y:0)},crop=ProofCrop(x:0,y:0,width:3,height:1)
    let mark=ProofMark(kind:.line,from:points[0],to:points[2],count:3)
    let drawing=PatchImageInfo.Drawings(crop:crop,pins:points+[points[0]],marks:[mark])
    let info=PatchImageInfo(imageDigest:"scan",profileName:"sRGB",profileDigest:"rgb",bits:16,mode:.original,printer:nil,
                            assignedSRGB:false,bounds:crop,drawings:drawing,requested:3)
    let rows=points.map{PatchSourceRow(rgb:neutral($0.x==2 ? 26221.0/65535:0.4),point:$0,alpha:1)}
    let photo=PatchSource(name:"Scan",kind:.image,rows:rows,image:info)
    let saved=try chart("Swatches",[("A","40","build"),("B","40.0","build"),("C","40","repeat of B")])
    let subset=try saved.subset(["A","B"],name:"Picked",editing:nil)
    let fixed=try PatchSource.frozen(chart("Fixed",[("1","100","build"),("2","91","validation"),("3","91.0","validation"),
                                                   ("4","100","repeat of 1"),("5","40","diagnostic")]))
    let sources=PatchSources(items:[manual,other,photo,subset,fixed])
    let preset=TargetPreset(fields:["total":"72"],menus:["source":1],rulerSpan:297,manualSpan:297,plannerTotal:72,
                            validation:8,repeats:2,boundary:36,gray:4,recipes:PatchRecipes().replacingSources(sources))
    let before=try PreparedPatchLayout(job(preset)),plan=try PatchDuplicatePlan(before)
    let groups=plan.groups.filter{$0.slots.filter{plan.rows[$0].purpose == .fit}.count>1}
    try check(before.generatedRows.count==48 && groups.count==3 && before.duplicateCount==14,
              "counts differ from the 72-row mixed chart")
    var shallow=job(preset)
    shallow.flags=shallow.flags.map{$0=="-T45" ? "-t45":$0}
    let eight=try PreparedPatchLayout(shallow),collision=try PatchDuplicatePlan(eight)
    let exact=collision.suggested(includeEncoded:false),encoded=collision.suggested(includeEncoded:true)
    try check(eight.duplicateCount==15 && exact.count==7 && encoded.count==8 &&
              (try? collision.check(encoded,includeEncoded:false))==nil,
              "a near match became removable without including 8-bit output collisions")
    guard let selected=plan.rows.firstIndex(where:{$0.id==subset.rows[1].id}) else{throw WorkError("Missing saved swatch B.")}
    let extra=plan.suggested(includeEncoded:false,keeping:[selected])
    try check(extra==[48,49,50,51,52,53,55] && plan.suggested(includeEncoded:false,includeIntentional:true).count>extra.count,
              "a fixed row, endpoint, repeat parent or the selected saved row was dropped")
    let all=plan.suggested(includeEncoded:false,includeIntentional:true)
    let reduced=try plan.proposal(removing:all,includeEncoded:false,includeIntentional:true,refill:false,progress:Progress())
    let smaller=try PreparedPatchLayout(job(reduced))
    try before.checkDuplicateRevision(smaller)
    func edited(_ rows:[PatchSourceRow])throws->PreparedPatchLayout {
        var list=PatchSources(items:[PatchSource(name:"Edited",kind:.custom,rows:rows)]);list.generated=before.generatedRows;list.generatedCounts=[before.generatedRows.count]
        let count=before.generatedRows.count+rows.count
        return try PreparedPatchLayout(job(TargetPreset(fields:["total":String(count)],menus:["source":1],rulerSpan:297,manualSpan:297,plannerTotal:count,
                                                        validation:0,repeats:0,boundary:36,gray:4,recipes:PatchRecipes().replacingSources(list))))
    }
    let first=PatchSourceRow(rgb:[13.0/255,17.0/255,19.0/255]),fresh=PatchSourceRow(rgb:[23.0/255,17.0/255,19.0/255])
    var moved=fresh;moved.id=first.id
    let accepted=try edited([first]);try accepted.checkDuplicateRevision(edited([first,fresh]))
    for (rows,reason) in [([first,PatchSourceRow(rgb:first.rgb)],"A replacement duplicates an existing output code."),([moved],"A retained patch changed at the new output precision.")] {
        var message="accepted"
        do {try accepted.checkDuplicateRevision(edited(rows))}catch{message=failureDetail(error)}
        try check(message.hasPrefix(reason),"expected “\(reason)”, got “\(message)”")
    }
    let typed=try PlannerCount(text:String(reduced.plannerTotal),validation:reduced.validation,repeats:reduced.repeats,
                               automatic:false,recipes:reduced.recipes ?? PatchRecipes(),grays:4,boundaryFraction:1,editStart:reduced)
    try check(reduced.boundary==29 && typed.boundary==reduced.boundary && typed.recipes==reduced.recipes,
              "retyping the reviewed count moved the boundary slider from \(reduced.boundary) to \(typed.boundary)")
    let changed=try plan.proposal(removing:extra,includeEncoded:false,refill:false,progress:Progress())
    let kept=try saved.subset(["B"],name:"Picked",editing:subset)
    var sampled=photo;sampled.rows=[rows[2]];sampled.image=info.excluding(Set(points.prefix(2)),count:1)
    try check(changed.plannerTotal==65 && changed.recipes?.additions==[sampled,kept,fixed] &&
              sampled.image?.drawings?.manual==[points[2]] && sampled.image?.drawings?.excluded==Array(points.prefix(2)),
              "a source, point exclusion, saved token or offline catalog changed")
    var export=job(changed)
    let after=try PreparedPatchLayout(export)
    try before.checkDuplicateRevision(after)
    let folder=dir.appendingPathComponent("Mixed")
    export.preparedLayout=after
    try export.write(to:folder,chartName:"Mixed")
    let reopened=try JSONDecoder().decode(TargetPreset.self,from:Data(contentsOf:folder.appendingPathComponent("preset.json")))
    let replay=try PreparedPatchLayout(job(reopened))
    let written=try SavedChartRecipes(ChartAssets.designs(in:folder,project:UUID(),index:0)[0])
    try check(reopened==changed && replay.outputRows==after.outputRows && written.rows.map(\.role)==after.outputRoles &&
              written.rows.count==65 && written.rows.filter(\.isBuildPatch).count==51,
              "reopening or reimporting the review changed a patch, ID or role")
}

private func verifyValidationCoverage(in root:URL)throws {
    for bits in [8,16] {
        let capacity=try TargetExport.supplementalCapacity(width:914.4,height:260,margin:6,instrument:"i1",sixteenBit:bits==16)
        for total in [300,3000] {
            let count=try PlannerCount(text:String(total),validation:0,repeats:0,automatic:true,recipes:PatchRecipes(spread:"q"),grays:0,boundaryFraction:0)
            let budget=count.budget,name="Checks \(total) \(bits)"
            let preset=TargetPreset(fields:["total":String(total),"width":"914.4","height":"260"],menus:["source":0,"feed":1,"checks":1,"format":bits==16 ? 0:1,"autoReserve":1],
                                    rulerSpan:260,manualSpan:260,plannerTotal:budget.total,validation:budget.validation,repeats:budget.repeats,boundary:0,gray:0,recipes:count.recipes)
            let journal=TaskJournal(name),folder=root.appendingPathComponent(name)
            var job=TargetExport(printCondition:[:],preset:preset,total:total,capacity:capacity.nominal,pages:capacity.pages(for:total),
                                 width:914.4,fullLength:260,finalLength:260,scanSpan:260,across:false,argyll:true,
                                 flags:["-ii1",bits==16 ? "-T45":"-t45","-M6","-R17"]).reporting(to:journal)
            let layout=try PreparedPatchLayout(job)
            job.preparedLayout=layout
            try job.write(to:folder)
            let table=try WorkTable.read(folder.appendingPathComponent("target.ti2"))[0]
            let plan=try PatchPlan.resolve(readings:table,target:table,chartName:"target",manifest:folder.appendingPathComponent("patch-roles.csv"))
            guard let rgb=table.indices(rgbFields) else{throw WorkError(name+" has no RGB columns.")}
            var fit=Set<Int>(),reserved=Set<Int>(),controls=Set<Int>(),faces=0,edges=0,axis=0
            for (row,role) in zip(table.rows,plan.roles) {
                guard let values=table.values(row,rgb) else{throw WorkError(name+" has an invalid color.")}
                let code=layout.encoding.key(values.map{$0/100})
                switch role {
                case .fit:fit.insert(code)
                case .holdout:
                    reserved.insert(code)
                    let ends=values.filter{$0==0 || $0==100}.count
                    if ends==1 {faces+=1}
                    if ends>=2 {edges+=1}
                    if values[0]==values[1],values[1]==values[2] {axis+=1}
                case .control:controls.insert(code)
                case .diagnostic,.omitted:throw WorkError(name+" gained a diagnostic or omitted patch.")
                }
            }
            let stats=layout.characterization,log=try journal.savedText(in:root)
            guard plan.roles.count==total,plan.holdoutCount==budget.validation,reserved.count==budget.validation,
                  plan.controlCount==budget.repeats,controls.isSubset(of:fit),reserved.isDisjoint(with:fit),
                  faces>0,edges>0,axis>0,stats.faces==faces,stats.edges==edges,stats.axis==axis,
                  log.contains("targen "),log.contains("printtarg ") else{throw WorkError(name+" lost protected rows, coverage or live output.")}
            print("\(name) bit · \(reserved.count) held out, \(faces) on faces, \(edges) on edges or corners, \(axis) with equal RGB.")
        }
    }
}

private func verifyDuplicateLimits()throws {
    func check(_ ok:Bool,_ detail:String)throws {guard ok else{throw WorkError("Duplicate constraints · "+detail)}}
    func model(_ colors:[[Double]],_ flags:[String],repeats:Int=0)throws->PatchDuplicatePlan {
        let encoding=TargetEncoding(flags:flags),rows=colors.map{PatchSourceRow(rgb:$0)}
        let output=try PatchOutput(generated:rows,sources:[],validation:0,repeats:repeats,encoding:encoding)
        let preset=TargetPreset(fields:[:],menus:["source":1],rulerSpan:0,manualSpan:0,
                                plannerTotal:output.rows.count,validation:0,repeats:repeats,boundary:0)
        return try PatchDuplicatePlan(preset:preset,rows:output.rows,generated:colors.count,metadata:nil,encoding:encoding)
    }
    let a=[0.4,0.4,0.4],b=[0.4001,0.4001,0.4001],w=[1.0,1.0,1.0]
    let eight=try model([w,w,a,b],["-t45"]),deep=try model([w,w,a,b],["-T45"])
    try check(eight.suggested(includeEncoded:false).isEmpty && eight.suggested(includeEncoded:true)==[3] &&
              deep.suggested(includeEncoded:true).isEmpty && eight.suggested(includeEncoded:false,includeIntentional:true)==[1],
              "endpoint protection or explicit precision choice")
    let near=[0.999,0.999,0.999]
    let precision=try model([near,w,a],["-t45","-Q16"])
    let repeatedWhite=try model([near,w,w,a],["-t45","-Q16"])
    let eightWhite=try model([near,w,a],["-t45"])
    try check(precision.suggested(includeEncoded:true)==[0] && (try? precision.check([1],includeEncoded:true))==nil &&
              repeatedWhite.suggested(includeEncoded:true,includeIntentional:true)==[0,2] &&
              (try? repeatedWhite.check([1,2],includeEncoded:true,includeIntentional:true))==nil &&
              (try? repeatedWhite.check([0,1],includeEncoded:true,includeIntentional:true)) != nil &&
              (try? eightWhite.check([1],includeEncoded:true)) != nil,"kept only a white output code without a white TI2 reference")
    let shifted=try model([w,w,a],["-T45"],repeats:1)
    let fewer=try shifted.proposal(removing:[1],includeEncoded:false,includeIntentional:true,refill:false,progress:Progress())
    let shiftedBack=try JSONDecoder().decode(TargetPreset.self,from:JSONEncoder().encode(fewer))
    try check(shifted.rows.last?.role=="repeat of 3" && shiftedBack.recipes?.sources?.heldReserves?.last?.role=="repeat of 2",
              "a saved repeat points to the previous slot after removing an endpoint")
    let one=try model([w,a,a],["-T45"],repeats:1)
    try check(one.rows.last?.rgb==a && one.suggested(includeEncoded:true)==[2],"inked repeat parent is removable")
    let custom=PatchSource(name:"Last source",kind:.custom,rows:[one.rows[2]])
    var mixed=one.preset
    mixed.recipes=PatchRecipes().replacingSources(PatchSources(items:[custom]))
    let final=try PatchDuplicatePlan(preset:mixed,rows:one.rows,generated:2,metadata:nil,encoding:one.encoding)
    let reviewed=try final.proposal(removing:[2],includeEncoded:false,refill:false,progress:Progress())
    guard let mix=reviewed.recipes,mix.sources?.items==[],mix.sources?.generated==Array(one.rows.prefix(2)) else{
        throw WorkError("Removing the final source changed the reviewed generator rows.")
    }
    let grown=try PlannerCount(text:"3000",validation:0,repeats:1,automatic:false,recipes:mix,grays:0,boundaryFraction:0,editStart:reviewed)
    let restored=try PlannerCount(text:"3",validation:0,repeats:1,automatic:false,recipes:grown.recipes,grays:0,boundaryFraction:0,editStart:reviewed)
    try check(grown.budget.generated==2999 && grown.recipes.sources==nil && restored.recipes==mix,
              "a generated-only review failed to resize or restore its repeat parent")
    let manual=PatchSource(name:"Manual",kind:.custom,rows:[PatchSourceRow(rgb:w)])
    func whitePlan(_ generated:[PatchSourceRow],_ items:[PatchSource])throws->PatchDuplicatePlan {
        let mix=PatchRecipes().replacingSources(PatchSources(items:items,generated:generated))
        let preset=TargetPreset(fields:["total":"2"],menus:["source":1],rulerSpan:297,manualSpan:297,
                                plannerTotal:2,validation:0,repeats:0,boundary:0,gray:0,recipes:mix)
        try preset.validatePlannerState()
        let output=try PatchOutput(generated:generated,sources:items,validation:0,repeats:0,encoding:deep.encoding,recipes:mix)
        return try PatchDuplicatePlan(preset:preset,rows:output.rows,generated:generated.count,metadata:nil,encoding:deep.encoding)
    }
    let whites=try whitePlan([PatchSourceRow(rgb:w)],[manual])
    let keepManual=whites.suggested(includeEncoded:false,keeping:[1])
    try check(keepManual==[0],"the chosen manual white was removed")
    do {
        _=try whites.proposal(removing:keepManual,includeEncoded:false,refill:false,progress:Progress())
        throw WorkError("Reduction left only custom RGB values.")
    }catch let error as WorkError where error.message.contains("Keep a generated patch") {}
    let refill=try whites.proposal(removing:keepManual,includeEncoded:false,refill:true,progress:Progress())
    let reduced=try whites.proposal(removing:[1],includeEncoded:false,refill:false,progress:Progress())
    try check(refill.plannerTotal==2 && refill.recipes?.additions==[manual] &&
              refill.recipes?.sources?.generated?.first?.rgb != w && reduced.plannerTotal==1 &&
              reduced.recipes?.sources?.generated==[whites.rows[0]],"switching survivors or refill mode lost a white")
    let sample=PatchRecipes.SampleSource(imageDigest:"white",profileName:"sRGB",profileDigest:"rgb",bits:8,conversion:nil,
                                         rows:[.init(rgb:w,point:nil,alpha:nil)])
    let image=PatchSource(name:"Photo",kind:.image,rows:[PatchSourceRow(rgb:w)],image:PatchImageInfo(legacy:sample))
    let imported=try whitePlan([],[manual,image])
    let extras=imported.suggested(includeEncoded:false)
    let photo=try imported.proposal(removing:extras,includeEncoded:false,refill:false,progress:Progress())
    try check(extras==[0] && photo.recipes?.additions==[image] && photo.plannerTotal==1,
              "the surviving image sample required an unnecessary generator")
    do {
        _=try imported.proposal(removing:extras,includeEncoded:false,refill:true,progress:Progress())
        throw WorkError("A generator-free design fabricated a replacement.")
    }catch let error as WorkError where error.message.contains("no generator") {}
    let several=try model([w,[0.3,0.5,0.8],a,w],["-T45"],repeats:2)
    try check(several.rows.suffix(2).contains(where:{$0.rgb==a}) && PatchOutput.repeatSlots([a,w],count:1)==[0] &&
              PatchOutput.repeatSlots([w],count:1)==[0],"the inked neutral or white-only fallback is missing")
    var colors=[[Double]]()
    for i in 0..<64 {colors.append([i%4,i/4%4,i/16].map{Double($0)/3})}
    colors.append(colors[1])
    let full=try model(colors,["-t45","-Q2"])
    do {
        _=try full.proposal(removing:[64],includeEncoded:true,refill:true,progress:Progress())
        throw WorkError("The saturated 2-bit chart accepted a refill.")
    }catch let error as WorkError where error.message.contains("Every output code") {}
}
