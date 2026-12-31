import Foundation

struct PlannerCount {
    let budget:PatchBudget
    let recipes:PatchRecipes
    let boundary:Int

    init(text:String,validation:Int,repeats:Int,automatic:Bool,recipes original:PatchRecipes,
         grays:Int,boundaryFraction:Double,editStart:TargetPreset?=nil)throws {
        guard !text.isEmpty,text.utf8.allSatisfy({(48...57).contains($0)}),
              let total=Int(text),(1...100_000).contains(total) else{
            throw WorkError("Enter a whole number from 1 to 100,000.")
        }
        let reserves=automatic ? suggestedReserves(total):(validation,repeats)
        guard (0..<total).contains(reserves.0),(0..<total-reserves.0).contains(reserves.1) else{
            throw WorkError("Leave at least one patch for building the profile.")
        }
        // Retyping the initial total must recover the reviewed recipes and IDs even if an intermediate edit unlocked them
        var mix=editStart.map{$0.recipes ?? PatchRecipes()} ?? original
        if mix.sources?.diagnostic != true,let sources=mix.sources,let frozen=sources.generated,
           frozen.count != total-reserves.0-reserves.1-sources.count {
            // Resizing can invalidate generated rows while imported rows keep their roles
            mix=mix.replacingSources(PatchSources(items:sources.items))
        }
        budget=try PatchBudget(total:total,validation:reserves.0,repeats:reserves.1,recipes:mix)
        recipes=mix
        let available=Self.boundaryLimit(generated:budget.generated,grays:grays)
        if let editStart,editStart.plannerTotal==total {
            boundary=min(available,max(0,editStart.boundary))
        }else{boundary=Int((min(1,max(0,boundaryFraction))*Double(available)).rounded())}
    }

    static func boundaryLimit(generated:Int,grays:Int)->Int {
        let ends=plannerEnds(build:generated)
        return max(0,generated-ends.white-ends.black-grays)
    }
}

extension TargetPreset {
    func restoringCount(from earlier:TargetPreset)->TargetPreset {
        var values=fields,options=menus
        values["total"]=String(earlier.plannerTotal)
        for key in ["basis","source","autoReserve"] {options[key]=earlier.menus[key]}
        return TargetPreset(fields:values,menus:options,rulerSpan:rulerSpan,manualSpan:manualSpan,calibration:calibration,
                            plannerTotal:earlier.plannerTotal,validation:earlier.validation,repeats:earlier.repeats,
                            boundary:earlier.boundary,gray:earlier.gray,recipes:earlier.recipes,calibrationIdentity:calibrationIdentity)
    }

    mutating func restoreCountField() {
        if fields["total"] != nil {fields["total"]=String(plannerTotal)}
        if menus["autoReserve"]==1,recipes?.sources==nil,(1...100_000).contains(plannerTotal),
           (validation,repeats) != suggestedReserves(plannerTotal) {
            menus["autoReserve"]=0
        }
    }

    func checkCount(_ total:Int)throws {
        guard total==plannerTotal,(1...100_000).contains(total),fields["total"].map({Int($0)==total}) ?? true,
              menus["autoReserve"] != 1 || (validation,repeats)==suggestedReserves(total) else{
            throw WorkError("Patch Design and Target Layout disagree. Check the patch count before generating.")
        }
    }
}

extension ProfileProject {
    mutating func recoverPlannerCounts() {
        // Older gray edits could leave a stale boundary count and a negative interior remainder
        if baseline.count==6,(0...100_000).contains(baseline[0]),(-100_000..<0).contains(baseline[1]),
           baseline[0]+baseline[1]>=0 {
            baseline[0]+=baseline[1];baseline[1]=0
        }
        if let plan=layout {
            var fields=plan.fields
            if fields["total"] != nil {fields["total"]=String(total)}
            if plan.plannerTotal != total || plan.validation != validation || plan.repeats != repeats {
                var menus=plan.menus
                menus["source"]=source;menus["autoReserve"]=automatic ? 1:0
                let gray=grays.flatMap{$0.indices.contains(source) ? $0[source]:nil} ?? plan.gray
                layout=TargetPreset(fields:fields,menus:menus,rulerSpan:plan.rulerSpan,manualSpan:plan.manualSpan,
                    calibration:plan.calibration,plannerTotal:total,validation:validation,repeats:repeats,
                    boundary:boundary,gray:gray,recipes:recipes,calibrationIdentity:plan.calibrationIdentity)
                layoutLastTotal=total
            }
            layout?.restoreCountField()
        }
        if let drafts=previousTargetDrafts {
            for index in drafts.indices {previousTargetDrafts?[index].preset.restoreCountField()}
        }
    }
}
