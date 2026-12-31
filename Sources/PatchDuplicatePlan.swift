import Foundation

extension PreparedPatchLayout {
    func checkDuplicateRevision(_ revision:PreparedPatchLayout)throws {
        if let problem=revision.characterization.missingWhite {throw WorkError(problem)}
        let original=Dictionary(uniqueKeysWithValues:outputRows.map{($0.id,$0)})
        var occupied=Set(outputRows.map{encoding.key($0.emittedRGB)})
        for row in revision.outputRows {
            let code=revision.encoding.key(row.emittedRGB)
            if let before=original[row.id] {
                guard before.rgb==row.rgb,before.purpose==row.purpose,encoding.key(before.emittedRGB)==code else{
                    throw WorkError("A retained patch changed at the new output precision. Review the draft again.")
                }
            }else if row.purpose != .fit || !occupied.insert(code).inserted {
                throw WorkError("A replacement duplicates an existing output code. Check the layout and precision, then review again.")
            }
        }
    }
}

struct PatchDuplicatePlan {
    struct Group {
        let slots:[Int],encodedOnly:Bool
    }
    let preset:TargetPreset,encoding:TargetEncoding,rows:[PatchSourceRow],groups:[Group]
    let protected:[Int:String],names:[String]
    let intentional:Set<Int>
    private let fittingWhites:Set<Int>
    private let buildSources:IndexSet
    private let generated:Int,metadata:[String:String]?,sources:[PatchSource],held:[PatchSourceRow]

    init(_ layout:PreparedPatchLayout)throws {
        try self.init(preset:layout.preset,rows:layout.outputRows,generated:layout.generatedRows.count,
                      metadata:layout.generatedMetadata,encoding:layout.encoding)
    }

    init(preset:TargetPreset,rows:[PatchSourceRow],generated:Int,metadata:[String:String]?,encoding:TargetEncoding)throws {
        self.preset=preset;self.encoding=encoding;self.rows=rows;self.generated=generated;self.metadata=metadata
        let recipes=preset.recipes ?? PatchRecipes()
        let additions=try recipes.savedChart.map{[try PatchSource.frozen($0)]} ?? recipes.additions
        sources=additions
        let start=generated+recipes.addedCount
        guard rows.count==preset.plannerTotal,rows.count==start+preset.validation+preset.repeats,
              Set(rows.map(\.id)).count==rows.count else{
            throw WorkError("Wait for Patch Design and Target Layout to finish preparing the same patch count.")
        }
        var names=Array(repeating:preset.menus["source"]==1 ? "Lightpress mix":"ArgyllCMS targen",count:generated)
        var blocked=[Int:String](),deliberate=Set<Int>()
        // Custom RGB can supplement a profiling target, but it cannot be the only source
        var buildSources=IndexSet(integersIn:0..<generated)
        for (sourceIndex,source) in additions.enumerated() {
            let slots=names.count..<(names.count+source.rows.count)
            if PatchSources(items:[source]).permitsExactFill {buildSources.insert(integersIn:slots)}
            if source.kind == .frozen {
                for slot in slots {blocked[slot]="Fixed source"}
            }
            var label="\(sourceIndex+1) · \(source.name) · \(source.description)"
            if let image=source.image {
                label+=" · "+image.profileName
                if let printer=image.printer {
                    label+=" → "+printer.name+" · "+printer.intent.rawValue+(printer.bpc ? " · BPC":"")
                }
            }
            names.append(contentsOf:repeatElement(label,count:source.rows.count))
        }
        self.buildSources=buildSources
        names.append(contentsOf:repeatElement("Validation reserve",count:preset.validation))
        names.append(contentsOf:repeatElement("Repeat reserve",count:preset.repeats))
        self.names=names
        var byCode=[Int:[Int]](),reserves=Array(rows.dropFirst(start))
        for (slot,row) in rows.enumerated() {
            byCode[encoding.key(row.emittedRGB),default:[]].append(slot)
            if row.purpose != .fit {blocked[slot]=row.role}
            if row.role.hasPrefix("repeat of "),let parent=Int(row.role.dropFirst(10)),(1...start).contains(parent) {
                blocked[parent-1]="Original for a repeat"
                if slot>=start {reserves[slot-start].originalID=rows[parent-1].id}
            }
        }
        held=reserves
        // A shallow TIFF or calibration plateau can merge device references that colprof treats as distinct
        let white=Set(rows.indices.filter{slot in
            rows[slot].purpose == .fit && PrinterChannels.rgb.isDeviceWhite(rows[slot].emittedRGB.map(encoding.reference))
        })
        fittingWhites=white
        if white.count==1,let only=white.first,blocked[only]==nil {blocked[only]="Only paper-white build patch"}
        groups=byCode.values.filter{$0.count>1}.sorted{$0[0]<$1[0]}.map{slots in
            let fit=slots.filter{rows[$0].purpose == .fit}
            let generatedFit=fit.filter{$0<generated}
            if generatedFit.count>1 {
                let same=Dictionary(grouping:generatedFit,by:{rows[$0].rgb})
                for (rgb,positions) in same where positions.count>1 {
                    let endpoint=rgb==[1,1,1] || rgb==[0,0,0]
                    if endpoint || recipes.keepDuplicates {
                        for slot in positions where blocked[slot]==nil {
                            blocked[slot]=endpoint ? "Repeated endpoint":"Kept by targen -U"
                            deliberate.insert(slot)
                        }
                    }
                }
            }
            if fit.count<2 {for slot in fit where blocked[slot]==nil {blocked[slot]="Only build observation"}}
            return Group(slots:slots,encodedOnly:Set(slots.map{rows[$0].rgb}).count>1)
        }
        protected=blocked;intentional=deliberate
    }

    func suggested(includeEncoded:Bool,includeIntentional:Bool=false,keeping:Set<Int>=[])->Set<Int> {
        var extras=Set<Int>()
        for group in groups {
            let fit=group.slots.filter{rows[$0].purpose == .fit}
            let selections=includeEncoded ? [fit]:Array(Dictionary(grouping:fit,by:{rows[$0].rgb}).values)
            for slots in selections {
                let editable=slots.filter{(protected[$0]==nil || includeIntentional && intentional.contains($0)) && !keeping.contains($0)}
                let white=slots.filter(fittingWhites.contains)
                let candidates=white.isEmpty ? slots:white
                let needsSurvivor=white.isEmpty ? editable.count==slots.count:editable.filter(fittingWhites.contains).count==white.count
                if needsSurvivor,let keep=candidates.first(where:buildSources.contains) ?? candidates.first {
                    extras.formUnion(editable.filter{$0 != keep})
                }else{extras.formUnion(editable)}
            }
        }
        return extras
    }

    func check(_ removing:Set<Int>,includeEncoded:Bool,includeIntentional:Bool=false,refill:Bool=false)throws {
        guard !removing.isEmpty else{throw WorkError("Select the occurrences you want to remove.")}
        if !fittingWhites.isEmpty,fittingWhites.isSubset(of:removing) {
            throw WorkError("Keep a paper-white build patch. Another color can print the same code without counting as paper white.")
        }
        var checked=Set<Int>()
        for group in groups {
            let fit=group.slots.filter{rows[$0].purpose == .fit}
            let survivors=fit.filter{!removing.contains($0)}
            let nominal=Set(survivors.map{rows[$0].rgb})
            for slot in group.slots where removing.contains(slot) {
                if let reason=protected[slot],!includeIntentional || !intentional.contains(slot) {
                    throw WorkError("Patch \(slot+1) must stay · "+reason)
                }
                guard !survivors.isEmpty else{throw WorkError("Keep at least one build patch for each output code. Check patch \(slot+1).")}
                if !includeEncoded,!nominal.contains(rows[slot].rgb) {
                    throw WorkError("Patch \(slot+1) only matches after encoding. Include output collisions explicitly to remove it.")
                }
                checked.insert(slot)
            }
        }
        guard checked==removing else{throw WorkError("Only repeated build occurrences can be removed.")}
        if refill,generated==0 {
            throw WorkError("This design has no generator for \(removing.count.formatted()) new \(patchLabel(removing.count)). Keep a build patch from an image or saved target and reduce the total.")
        }
        if !refill,buildSources.allSatisfy(removing.contains) {
            let remedy=generated>0 ? "Keep a generated patch or keep the total and add new colors.":"Keep a build patch from an image or saved target."
            throw WorkError("Reducing the total would leave only custom RGB values. "+remedy)
        }
    }

    func proposal(removing:Set<Int>,includeEncoded:Bool,includeIntentional:Bool=false,refill:Bool,progress:Progress,job:TaskJournal?=nil,
                  candidates:((Int)throws->[PatchSourceRow])?=nil)throws->TargetPreset {
        try check(removing,includeEncoded:includeEncoded,includeIntentional:includeIntentional,refill:refill)
        if progress.isCancelled {throw CancellationError()}
        var mix=rows.prefix(generated).enumerated().compactMap{removing.contains($0.offset) ? nil:$0.element}
        var position=generated,items=[PatchSource]()
        for var source in sources {
            let old=source.rows,begin=position
            position+=old.count
            source.rows=old.enumerated().compactMap{removing.contains(begin+$0.offset) ? nil:$0.element}
            if source.rows.isEmpty {continue}
            if source.rows.count != old.count,let image=source.image {
                let points=Set(old.compactMap(\.point)).subtracting(source.rows.compactMap(\.point))
                source.image=image.excluding(points,count:source.rows.count)
            }
            items.append(source)
        }
        let recipes=preset.recipes ?? PatchRecipes()
        if refill {
            let count=removing.count,levels=encoding.distinctLevels
            var codes=Set(rows.map{encoding.key($0.emittedRGB)}),nominal=Set(rows.map(\.rgb))
            let available=levels*levels*levels-codes.count
            func shortage(_ found:Int,_ why:String)->WorkError {
                WorkError("\(found.formatted()) unique \(found==1 ? "replacement":"replacements") found. \((count-found).formatted()) more needed to keep \(rows.count.formatted()). "+why+" Reduce the total or keep more patches.")
            }
            guard available>0 else{throw shortage(0,"Every output code at this precision is occupied.")}
            let limit=try PatchInkLimit(recipes,generatedLimit:metadata?["TOTAL_INK_LIMIT"])
            let poolCount=min(100_000,max(generated+count*2,32+count*4))
            job?.phase("Generating \(poolCount.formatted()) candidates for \(count.formatted()) unique \(count==1 ? "replacement":"replacements")")
            let pool=try candidates?(poolCount) ?? generate(poolCount,progress:progress,job:job)
            guard pool.count==poolCount else{throw WorkError("Requested \(poolCount) candidates. The generator returned \(pool.count). No patches changed.")}
            var added=0
            for row in pool {
                if progress.isCancelled {throw CancellationError()}
                guard row.valid,row.purpose == .fit,!nominal.contains(row.rgb) else{continue}
                let rgb=row.emittedRGB
                guard limit?.accepts(rgb) != false,codes.insert(encoding.key(rgb)).inserted else{continue}
                nominal.insert(row.rgb);mix.append(row);added+=1
                if added==count {break}
            }
            guard added==count else{
                let reason=available<count ? "The original precision allows at most \(available) new \(available==1 ? "code":"codes").":"The generator supplied no more usable colors in \(poolCount.formatted()) candidates."
                throw shortage(added,reason)
            }
        }
        let list=PatchSources(items:items,generated:mix,generatedCounts:mix.isEmpty ? nil:[mix.count],
                             generatedMetadata:mix.isEmpty ? nil:metadata,heldReserves:held)
        let revised=recipes.replacingSources(list)
        var fields=preset.fields,menus=preset.menus
        let total=rows.count-(refill ? 0:removing.count)
        fields["total"]=String(total)
        menus["basis"]=0;menus["autoReserve"]=0
        let grays=menus["source"]==1 ? preset.gray ?? 4:0
        let boundary=min(preset.boundary,PlannerCount.boundaryLimit(generated:mix.count,grays:grays))
        var result=TargetPreset(fields:fields,menus:menus,rulerSpan:preset.rulerSpan,manualSpan:preset.manualSpan,
                                calibration:preset.calibration,plannerTotal:total,validation:preset.validation,repeats:preset.repeats,
                                boundary:boundary,gray:preset.gray,recipes:revised,calibrationIdentity:preset.calibrationIdentity)
        let output=try PatchOutput(generated:mix,sources:items,validation:preset.validation,repeats:preset.repeats,encoding:encoding,recipes:revised)
        result.recipes?.sources?.heldReserves=Array(output.rows.suffix(held.count))
        try result.validatePlannerState()
        let byID=Dictionary(uniqueKeysWithValues:output.rows.map{($0.id,$0)})
        guard byID.count==total,rows.indices.allSatisfy({removing.contains($0) ? byID[rows[$0].id]==nil:byID[rows[$0].id]?.rgb==rows[$0].rgb}) else{
            throw WorkError("The replacement would change a retained patch. No patches changed.")
        }
        return result
    }

    private func generate(_ count:Int,progress:Progress,job:TaskJournal?)throws->[PatchSourceRow] {
        if preset.menus["source"]==1 {
            var result=[PatchSourceRow]()
            let available=max(0,count-8),gray=min(preset.gray ?? 4,available)
            let boundary=min(preset.boundary,available-gray)
            for i in 0..<count {
                if progress.isCancelled {throw CancellationError()}
                let value=recipe(i,boundary,count,grays:gray).rgb.map{Double($0)/255}
                result.append(PatchSourceRow(rgb:value,name:"Lightpress mix · candidate \(i+1) of \(count)"))
            }
            return result
        }
        let fm=FileManager.default,dir=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false)
        defer{try? fm.removeItem(at:dir)}
        let args=try (preset.recipes ?? PatchRecipes()).arguments(build:count,gray:preset.gray ?? 0)
        _=try runLayoutTool(argyllTool("targen"),in:dir,arguments:args+["Pool"],progress:progress,transcript:job?.append)
        guard let table=try WorkTable.read(dir.appendingPathComponent("Pool.ti1")).first,table.kind=="CTI1",
              let rgb=table.indices(rgbFields),let xyz=table.indices(["XYZ_X","XYZ_Y","XYZ_Z"]) else{
            throw WorkError("ArgyllCMS returned an unreadable list of candidate patches.")
        }
        return try table.rows.enumerated().map{index,row in
            guard let recipe=table.values(row,rgb) else{throw WorkError("ArgyllCMS targen returned invalid RGB values for candidate \(index+1). Review the generator settings or remove duplicates without refilling.")}
            return PatchSourceRow(rgb:recipe.map{$0/100},name:"ArgyllCMS targen · candidate \(index+1) of \(count)",
                                  tokens:rgb.map{row[$0]},xyz:xyz.map{row[$0]})
        }
    }
}
