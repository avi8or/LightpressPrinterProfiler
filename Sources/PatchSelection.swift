import Foundation

enum PatchSelection {
    static func slots(in patches:[Patch],kind:String)->Set<Int> {
        var slots=Set<Int>()
        for patch in patches where patch.kind==kind {
            slots.insert(patch.slot)
            if kind=="Repeat",let original=patch.originalSlot,patches.indices.contains(original) {slots.insert(original)}
        }
        return slots
    }

    static func replacements(in patches:[Patch],generated:Int,baseline:[Int])->Set<Int> {
        guard baseline.count==6,baseline.prefix(4).allSatisfy({(0...100000).contains($0)}) else{return []}
        let oldSize=baseline.prefix(4).reduce(0,+)
        // Resizing can change the last block’s permutation and turn some of its slots into endpoints
        return Set(patches.prefix(min(generated,oldSize)).compactMap{patch in
            let before=recipe(patch.slot,baseline[0],oldSize,grays:baseline[2])
            return before.rgb==patch.rgb ? nil:patch.slot
        })
    }
}

extension PhysicalPatchMap {
    var sortRanks:[Int:Int] {
        var ranks=[Int:Int]()
        for sheet in sheets {
            for strip in sheet.rows {
                for slot in strip.slots.compactMap({$0}) {ranks[slot]=ranks.count}
            }
        }
        return ranks
    }
}
