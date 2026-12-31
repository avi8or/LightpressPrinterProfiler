import Foundation

/// Frozen checks already occupy source slots and do not count toward new reserves
struct PatchBudget {
    let total:Int,validation:Int,repeats:Int,generated:Int
    var fixedChecks=0,fixedControls=0,diagnostics=0
    var fitting:Int {total-validation-repeats-fixedChecks-fixedControls-diagnostics}
    var addedBuild:Int {fitting-generated}

    init(total:Int,validation:Int,repeats:Int,recipes:PatchRecipes)throws {
        guard (1...100_000).contains(total),(0..<total).contains(validation),(0..<(total-validation)).contains(repeats) else{
            throw WorkError("Choose 1–100,000 patches and leave room for a build patch.")
        }
        self.total=total;self.validation=validation;self.repeats=repeats
        generated=total-validation-repeats-recipes.addedCount
        if let saved=recipes.savedChart {
            guard total==saved.rows.count,validation==0,repeats==0 else{
                throw WorkError(saved.canExtend ? "Choose Extend as New Draft… in Patch Design to change the patch count.":saved.extensionHelp)
            }
            for row in saved.rows {
                switch try ChartPatchRole(manifestValue:row.role) {
                case .holdout:fixedChecks+=1
                case .control:fixedControls+=1
                case .diagnostic:diagnostics+=1
                case .fit:break
                case .omitted:throw WorkError("A reading omission cannot be a target patch role.")
                }
            }
            return
        }
        if recipes.diagnosticsOnly(generated:generated,validation:validation,repeats:repeats) {
            guard generated==0,validation==0,repeats==0,recipes.validSampleSource else{
                throw WorkError("Manual diagnostics only use the selected device values. Choose a new design to add fitting patches or checks.")
            }
            diagnostics=total
            return
        }
        if let held=recipes.sources?.heldReserves {
            guard held.count==validation+repeats,held.prefix(validation).allSatisfy({$0.purpose == .holdout}),
                  held.suffix(repeats).allSatisfy({$0.purpose == .control}) else{
                throw WorkError("The reviewed checks and repeats no longer match this reserve. Recalculate them before changing the reserve.")
            }
        }
        let required=recipes.completeSource ? 0:1
        guard generated>=required else{
            let missing=required-generated
            let space=missing==1 ? "one more slot":"\(missing.formatted()) more slots"
            throw WorkError("This chart needs \(space). Select fewer patches or increase the patch count.")
        }
        if let frozen=recipes.sources?.generated,frozen.count != generated {
            throw WorkError("Changing the generated count replaces the prepared colors. Review the new count in Sources.")
        }
        if let chart=recipes.sources?.items.first(where:{$0.kind == .frozen}) {
            for row in chart.rows {
                switch row.purpose {
                case .holdout:fixedChecks+=1
                case .control:fixedControls+=1
                case .diagnostic:diagnostics+=1
                case .fit:break
                case .omitted,nil:throw WorkError("Restore the original patch roles before extending this chart.")
                }
            }
        }
        guard fitting>0 else{throw WorkError("Include at least one build patch before adding repeats.")}
    }

    static func valid(total:Int,validation:Int,repeats:Int,recipes:PatchRecipes?,automatic:Bool)->Bool {
        (try? validate(total:total,validation:validation,repeats:repeats,recipes:recipes,automatic:automatic)) != nil
    }

    static func validate(total:Int,validation:Int,repeats:Int,recipes:PatchRecipes?,automatic:Bool)throws {
        let mix=recipes ?? PatchRecipes()
        guard mix.validSampleSource else{throw WorkError("The saved patch colors don’t match their source data.")}
        if let row=mix.colors.firstIndex(where:{$0.count != 3 || !$0.allSatisfy{(0...255).contains($0)}}) {
            throw WorkError("Custom patch \(row+1) needs three RGB values between 0 and 255.")
        }
        do {_=try Self(total:total,validation:validation,repeats:repeats,recipes:mix)}
        catch {throw WorkError("Patch plan (\(total) total, \(validation) validation, \(repeats) \(repeats==1 ? "repeat":"repeats")). "+error.localizedDescription)}
        guard automatic else{return}
        guard mix.sources?.heldReserves==nil,mix.sources?.diagnostic != true else{
            throw WorkError("Scale with total is incompatible with this saved set of patches.")
        }
        let scaled=suggestedReserves(total)
        guard validation==scaled.validation,repeats==scaled.repeats else{
            throw WorkError("Scale with total expects \(scaled.validation) validation and \(scaled.repeats) repeat patches. The project records \(validation) and \(repeats).")
        }
    }

    func changing(to recipes:PatchRecipes,generated requested:Int?,automatic:Bool)throws->Self {
        var target=total
        if let requested {
            guard (0...100_000).contains(requested) else{throw WorkError("Enter a generated count between 0 and 100,000.")}
            let needed=recipes.addedCount+requested
            // The same build count can fit adjacent totals with different reserves
            if automatic && needed==total-validation-repeats {
                return try Self(total:total,validation:validation,repeats:repeats,recipes:recipes)
            }
            target=needed
            if automatic {
                // Reserves never shrink as the total grows, so advancing by the shortfall cannot skip an exact fit
                while target<=100_000 {
                    let r=suggestedReserves(target),next=needed+r.validation+r.repeats
                    if next==target {break}
                    target=next
                }
            }else{target+=validation+repeats}
        }
        let r=automatic ? suggestedReserves(target):(validation,repeats)
        return try Self(total:target,validation:r.0,repeats:r.1,recipes:recipes)
    }

    func checkMinimum(recipes:PatchRecipes,argyll:Bool,gray:Int,job:TaskJournal?=nil)throws {
        guard generated>0 || gray>0 || argyll && PatchRecipes.counts.contains(where:{(Int(recipes.values[$0.0] ?? "") ?? 0)>0}) else{return}
        let minimum:Int
        if argyll {
            let customized=PatchRecipes.counts.contains{recipes.values[$0.0] != nil}
            minimum=customized ? try recipes.minimumBuild(gray:gray,build:generated,job:job):max(1,gray)
        }else{minimum=gray==0 ? 0:8+gray}
        guard generated>=minimum else{
            throw WorkError("The recipe needs \(minimum-generated) more generated patches. Reduce the samples or adjust the gray steps or patch recipe.")
        }
    }
}
