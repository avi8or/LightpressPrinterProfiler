import Foundation

struct PatchSourceRow:Codable,Equatable {
    var id=UUID().uuidString
    var rgb:[Double]
    var name:String?,point:ProofPoint?,alpha:Double?,originalID:String?,tokens:[String]?,xyz:[String]?
    var role="build"
    var preview:[Int] {rgb.map{Int(($0*255).rounded())}}
    var purpose:ChartPatchRole? {try? ChartPatchRole(manifestValue:role)}
    var valid:Bool {
        guard !id.isEmpty,rgb.count==3,rgb.allSatisfy({(0...1).contains($0)}),
              alpha.map({$0>0 && $0<=1}) ?? true,purpose != nil else{return false}
        if let tokens {
            guard tokens.count==3,tokens.compactMap(Double.init).map({$0/100})==rgb else{return false}
        }
        return xyz.map{$0.count==3 && $0.allSatisfy{Double($0)?.isFinite==true}} ?? true
    }
}

struct PatchSource:Codable,Equatable {
    enum Kind:String,Codable {case image,custom,saved,frozen}
    var id=UUID().uuidString
    var name:String,kind:Kind,rows:[PatchSourceRow]
    var image:PatchImageInfo?,saved:SavedChartRecipes?
    var description:String {
        switch kind {
        case .image:return image?.modeLabel ?? "Image samples"
        case .custom:return "Device values"
        case .saved:return "Saved build rows"
        case .frozen:return "Fixed patches"
        }
    }
    var valid:Bool {
        guard !id.isEmpty,!name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              !rows.isEmpty,rows.allSatisfy(\.valid),kind == .frozen || rows.allSatisfy({$0.purpose == .fit}) else{return false}
        switch kind {
        case .image:return saved==nil && image?.valid(rows:rows)==true
        case .custom:return image==nil && saved==nil && rows.allSatisfy{$0.rgb==$0.preview.map{Double($0)/255}}
        case .saved,.frozen:
            guard image==nil,let saved,saved.valid else{return false}
            let originals=Dictionary(uniqueKeysWithValues:saved.rows.map{($0.id,$0)})
            let ids=rows.compactMap(\.originalID)
            guard Set(ids).count==rows.count,kind != .frozen || ids==saved.rows.map(\.id) else{return false}
            return rows.allSatisfy{row in
                guard let id=row.originalID,let original=originals[id] else{return false}
                return original.rgb==row.tokens && original.xyz==row.xyz && original.role==row.role && original.normalized==row.rgb
            }
        }
    }
}

struct PatchSources:Codable,Equatable {
    var version=1
    var items:[PatchSource]
    var generated:[PatchSourceRow]?,generatedCounts:[Int]?,generatedMetadata:[String:String]?
    var heldReserves:[PatchSourceRow]?
    var reviewedBuild:Bool {generated?.isEmpty==false && (heldReserves != nil || generatedCounts?.count==1)}

    static func removingOnly(_ items:[PatchSource],from original:[PatchSource])->Bool {
        guard items.reduce(0,{$0+$1.rows.count})<original.reduce(0,{$0+$1.rows.count}) else{return false}
        var previous=original.makeIterator()
        for item in items {
            var next=previous.next()
            while let source=next,source.id != item.id {next=previous.next()}
            guard var old=next else{return false}
            if item==old {continue}
            guard old.kind == .custom,!item.rows.isEmpty else{return false}
            let remaining=Set(item.rows.map(\.id))
            old.rows.removeAll{!remaining.contains($0.id)}
            guard old==item else{return false}
        }
        return true
    }
    var diagnostic:Bool?
    var count:Int {items.reduce(0){$0+$1.rows.count}}
    var permitsExactFill:Bool {diagnostic==true || items.contains{$0.kind != .custom && $0.rows.contains{$0.purpose == .fit}}}
    var valid:Bool {
        let frozen=generated ?? []
        let reserves=heldReserves ?? []
        guard version==(heldReserves != nil || diagnostic==true ? 2:1),count+frozen.count+reserves.count<=100_000,!items.isEmpty || !frozen.isEmpty,
              Set(items.map(\.id)).count==items.count,items.filter({$0.kind == .frozen}).count<=1,
              items.allSatisfy(\.valid),frozen.allSatisfy({$0.valid && $0.purpose == .fit}) else{return false}
        if diagnostic==true {
            guard generated==[],heldReserves==nil,items.allSatisfy({$0.kind == .custom}) else{return false}
        }
        if let counts=generatedCounts {
            guard [1,3].contains(counts.count),counts.allSatisfy({(0...100_000).contains($0)}),counts.reduce(0,+)==frozen.count else{return false}
        }
        if let metadata=generatedMetadata {
            guard !frozen.isEmpty,metadata.isEmpty || metadata["APPROX_WHITE_POINT"] != nil,metadata.allSatisfy({key,value in
                guard !value.contains(where:\.isNewline) else{return false}
                let fields=value.split(whereSeparator:\.isWhitespace)
                if key=="APPROX_WHITE_POINT" {
                    return fields.count==3 && fields.allSatisfy{Double($0).map{$0.isFinite && $0>0}==true}
                }
                return ["TOTAL_INK_LIMIT","TEXT_SPACER_TOTAL_INK_LIMIT"].contains(key) &&
                    fields.count==1 && Double(fields[0]).map(PatchRecipes.inkLimits.contains)==true
            }) else{return false}
        }
        var seen=Set<String>()
        for row in frozen where !seen.insert(row.id).inserted {return false}
        for source in items {for row in source.rows where !seen.insert(row.id).inserted {return false}}
        if let heldReserves {
            guard generated != nil else{return false}
            let parentIDs=seen
            for row in heldReserves {
                guard row.valid,seen.insert(row.id).inserted else{return false}
                if row.purpose == .control {
                    guard let parent=row.originalID,parentIDs.contains(parent),row.role.hasPrefix("repeat of ") else{return false}
                }else if row.purpose != .holdout {return false}
            }
        }
        return true
    }
}

extension PatchRecipes {
    // Legacy drafts need distinct IDs even for identical swatches
    var additions:[PatchSource] {
        if let sources {return sources.items}
        guard savedChart==nil,!colors.isEmpty else{return []}
        if let sampled {
            let rows=sampled.rows.enumerated().map{i,row in
                PatchSourceRow(id:"sample-\(i)",rgb:row.rgb,point:row.point,alpha:row.alpha)
            }
            return [PatchSource(id:"image-"+sampled.imageDigest,name:"Image samples",kind:.image,rows:rows,image:PatchImageInfo(legacy:sampled))]
        }
        let rows=colors.enumerated().map{i,rgb in PatchSourceRow(id:"custom-\(i)",rgb:rgb.map{Double($0)/255})}
        return [PatchSource(id:"manual",name:"Custom RGB",kind:.custom,rows:rows)]
    }

    func replacingSources(_ list:PatchSources)->Self {
        var result=self
        result.sampled=nil;result.savedChart=nil
        result.colors=[]
        if !list.items.isEmpty || list.generated?.isEmpty==false {
            var saved=list
            if saved.heldReserves != nil || saved.diagnostic==true {saved.version=2}
            result.sources=saved
        }
        return result
    }
}
