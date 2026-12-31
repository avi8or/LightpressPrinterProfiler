import Foundation

/// A shared target preserves sample positions. Approximate matches must be one-to-one after grouping true repeats.
struct SharedPatches {
    struct Pair:Equatable,Codable {
        let name:String,rgb:[Double],earlier:Lab,now:Lab,difference:Double
        let earlierMembers:[String],nowMembers:[String]
    }
    /// Sorted by descending ΔE00
    let pairs:[Pair]
    /// Source row groups parallel the sorted pairs
    let sourceRows:[(earlier:[Int],now:[Int])]
    let median:Double,p95:Double

    let matching:String
    init?(now:WorkTable,earlier:WorkTable,nowPrecision:PatchPrecision?=nil,earlierPrecision:PatchPrecision?=nil,commonTarget:Bool=false) {
        guard let basis=now.comparisonBasis,basis==earlier.comparisonBasis,
              let channels=PrinterChannels(now),channels==PrinterChannels(earlier) else{return nil}
        let exact=nowPrecision != nil && earlierPrecision != nil
        let matched=commonTarget ? ChartMatch.assess(now,earlier).slots:nil
        func recipes(_ table:WorkTable,_ precision:PatchPrecision?,slots:[Int:Int]?)->[String:(name:String,rgb:[Double],lab:Lab,members:[String],rows:[Int])]? {
            guard let map=ColumnMap.standard(table),let samples=try? map.samples(table) else{return nil}
            let place=table.fields.firstIndex(of:"SAMPLE_LOC") ?? table.fields.firstIndex(of:"SAMPLE_ID")
            var found=[String:(name:String,rgb:[Double],labs:[Lab],members:[String],rows:[Int])]()
            for (index,sample) in samples.enumerated() {
                let name=place.map{table.rows[index][$0]} ?? String(index+1)
                let key:String
                if let slots {
                    guard let slot=slots[index] else{continue}
                    key=String(slot)
                }else{
                    if exact,let precision {key=precision.recipe(sample.rgb).map(String.init).joined(separator:",")}
                    else{key=sample.rgb.map{$0==0 ? "0":String($0)}.joined(separator:",")}
                }
                found[key,default:(name,sample.rgb,[],[],[])].labs.append(sample.lab)
                found[key]?.rows.append(index)
                found[key]?.members.append(name+" ("+sample.rgb.map{String(format:"%.6f",$0*100)}.joined(separator:" ")+")")
            }
            return found.mapValues{entry in
                let count=Double(entry.labs.count)
                return (entry.name,entry.rgb,Lab(l:entry.labs.map(\.l).reduce(0,+)/count,a:entry.labs.map(\.a).reduce(0,+)/count,b:entry.labs.map(\.b).reduce(0,+)/count),entry.members,entry.rows)
            }
        }
        let earlierSlots=matched.map{Dictionary(uniqueKeysWithValues:$0.values.map{($0,$0)})}
        guard let new=recipes(now,nowPrecision,slots:matched),let old=recipes(earlier,earlierPrecision,slots:earlierSlots) else{return nil}
        var candidates=[String:String](),ambiguous=0
        if commonTarget || exact {
            for key in new.keys where old[key] != nil {candidates[key]=key}
        }else{
            func bucket(_ rgb:[Double])->[Int]{rgb.map{Int(($0*1000).rounded())}}
            let a=Dictionary(grouping:new.keys){bucket(new[$0]!.rgb)},b=Dictionary(grouping:old.keys){bucket(old[$0]!.rgb)}
            for (code,keys) in a {
                guard let earlier=b[code] else{continue}
                if keys.count==1,earlier.count==1 {candidates[keys[0]]=earlier[0];continue}
                // Rounding can group distinct colors whose exact pairs would be lost by averaging
                let index=Dictionary(grouping:earlier){old[$0]!.rgb}
                for key in keys {
                    if let prior=index[new[key]!.rgb],prior.count==1 {candidates[key]=prior[0]}
                    else{ambiguous+=1}
                }
            }
        }
        var method=commonTarget ? "Target identity, sample ID and device \(channels.rawValue)":exact ? "Exact delivered device codes":"Approximate \(channels.rawValue) groups (nearest 0.1% per channel)"
        if ambiguous>0 {method+=" · \(ambiguous) ambiguous comparison recipes omitted"}
        if !commonTarget && (old.count != candidates.count || new.count != candidates.count) {
            method+=" · Groups omitted from baseline: \(old.count-candidates.count), comparison: \(new.count-candidates.count)"
        }
        if let white=earlier.metadata["LIGHTPRESS_LAB_REFERENCE"] {method+=" · baseline Lab relative to \(white), compared in D50 Lab"}
        matching=method
        var shared=[(pair:Pair,earlier:[Int],now:[Int])]()
        for (key,patch) in new {
            guard let priorKey=candidates[key],let prior=old[priorKey] else{continue}
            let pair=Pair(name:patch.name,rgb:patch.rgb,earlier:prior.lab,now:patch.lab,difference:workDE00(prior.lab,patch.lab),earlierMembers:prior.members,nowMembers:patch.members)
            guard pair.difference.isFinite else{return nil}
            shared.append((pair,prior.rows,patch.rows))
        }
        guard !shared.isEmpty else{return nil}
        // A saved comparison must reopen in the same order even when labels and ΔE tie.
        shared.sort {
            if $0.pair.difference != $1.pair.difference {return $0.pair.difference > $1.pair.difference}
            let order=$0.pair.name.localizedStandardCompare($1.pair.name)
            return order == .orderedSame ? $0.now.lexicographicallyPrecedes($1.now):order == .orderedAscending
        }
        pairs=shared.map{$0.pair}
        sourceRows=shared.map{($0.earlier,$0.now)}
        let rising=pairs.map(\.difference).sorted(),count=rising.count
        median=count%2==1 ? rising[count/2]:(rising[count/2-1]+rising[count/2])/2
        p95=rising[min(count-1,Int((Double(count)*0.95).rounded(.up))-1)]
    }
    func summary(conditions:(now:String?,earlier:String?))->String {
        let largest=pairs[0]
        var line=(pairs.count==1 ? "1 shared patch":"\(pairs.count.formatted()) shared patches")
            + String(format:" · median %.1f ΔE00",median)
        if pairs.count>=RefineEvidence.percentileFloor {line+=String(format:" · 95%% within %.1f",p95)}
        line+=String(format:" · largest %.1f (%@)",largest.difference,largest.name)
        if let now=conditions.now,let earlier=conditions.earlier,now != earlier {
            line+=" · Comparison \(now) · baseline \(earlier)."
        }
        return line
    }
}

struct DriftComparisonReceipt:Codable {
    struct Input:Codable {
        let name:String,occurrence:UUID,sha256:String,condition:String?,precision:PatchPrecision?,attempt:AcquisitionAttempt?,printJob:PrintJobSnapshot?
        var sourceOccurrence:UUID?
    }
    let date:Date,inputs:[Input],matching:String,summary:String,pairs:[SharedPatches.Pair]
    var simulated:Bool
}
