import Foundation
import CryptoKit

/// Preserve CGATS percentage tokens because the planner’s 8-bit previews lose precision
struct SavedChartRecipes:Codable,Equatable {
    struct Row:Codable,Equatable {
        let id:String,rgb:[String],xyz:[String]?,role:String
        var normalized:[Double] {rgb.compactMap(Double.init).map{$0/100}}
        var preview:[Int] {normalized.map{Int(($0*255).rounded())}}
    }
    let name:String,digest:String,rows:[Row]
    let whitePoint:String?
    enum RoleOrigin:String,Codable {case manifest, fallback}
    var roleOrigin:RoleOrigin?
    var roleWarning:String? {
        switch roleOrigin {
        case .manifest:return nil
        case .fallback:return "No role file. Treating all rows as build patches."
        case nil:return "This older draft doesn’t say how patch roles were assigned. Check the original target before adding patches."
        }
    }
    var revision:String?,condition:[String:String]?
    struct Cut:Codable,Equatable {
        let name:String,digest:String,ids:[String],roles:[String]
        var fileID:UUID?
    }
    var fileID:UUID?
    var splitInventory:String?,cuts:[Cut]?,purpose:SupplementalTarget?
    // A Spot reading belongs to one print and local row even if another print shares its TI2 bytes
    func spotReferences(in charts:[ImportedTargetDesign],selected:ImportedTargetDesign?=nil)->[(rows:Range<Int>,chart:ImportedTargetDesign)] {
        func match(_ name:String,_ hash:String,_ id:UUID?)->ImportedTargetDesign? {
            let matches=charts.filter{source in
                source.file.name==name && source.file.digest==hash && (id==nil || source.file.id==id) &&
                (self.cuts==nil || source.companions.contains{$0.0.name=="SHA256SUMS" && $0.0.digest==digest})
            }
            if let current=matches.first(where:{$0.file.id==selected?.file.id}) {return current}
            return matches.count==1 ? matches[0]:nil
        }
        guard let cuts else{
            guard let source=match(name,digest,fileID) else{return []}
            return [(rows.indices,source)]
        }
        var ranges=[(Range<Int>,ImportedTargetDesign)](),start=0
        for cut in cuts {
            guard let source=match(cut.name,cut.digest,cut.fileID) else{return []}
            let end=start+cut.ids.count
            ranges.append((start..<end,source));start=end
        }
        return start==rows.count ? ranges:[]
    }
    func requireSamePurpose(_ output:PatchOutput)throws {
        guard let purpose else{return}
        guard output.encoding.curve==nil,output.rows.count==purpose.patches.count,
              zip(output.rows,purpose.patches).allSatisfy({row,patch in
                  row.role==patch.role && output.encoding.reproducible(patch.rgb) != nil &&
                  output.encoding.key(row.rgb)==output.encoding.key(patch.rgb)
              }) else{
            throw WorkError("This layout changes the \(purpose.description.lowercased()) recipes. Restore the original precision, values and roles, or create a new chart.")
        }
    }
    static func layoutLimitation(_ table:WorkTable)->String? {
        if table.indices(rgbFields)==nil {return "Target Layout needs an RGB reference. This file uses a different color space."}
        if !(1...100_000).contains(table.rows.count) {return "Target Layout accepts 1–100,000 reference patches."}
        return nil
    }
    var valid:Bool {
        if let purpose {
            guard purpose.patches.count==rows.count,zip(rows,purpose.patches).allSatisfy({row,patch in
                patch.rgb.count==3 && patch.role==row.role &&
                zip(row.normalized,patch.rgb).allSatisfy{(0...1).contains($1) && abs($0-$1)<=0.0000051}
            }) else{return false}
        }
        return !rows.isEmpty && rows.count<=100_000 && Set(rows.map(\.id)).count==rows.count && rows.allSatisfy{row in
            row.rgb.count==3 && row.normalized.count==3 && row.normalized.allSatisfy{$0.isFinite && (0...1).contains($0)}
            && (row.xyz.map{$0.count==3 && $0.allSatisfy{Double($0)?.isFinite==true}} ?? true)
            && (try? ChartPatchRole(manifestValue:row.role)) != nil
        }
    }
    init(_ source:ImportedTargetDesign,reference:[WorkTable]?=nil)throws {
        guard let table=try (reference ?? WorkTable.read(source.url)).first,table.kind=="CTI2",let hash=table.sourceDigest,hash==source.file.digest,
              let rgb=table.indices(rgbFields),let id=table.fields.firstIndex(of:"SAMPLE_ID") else{throw WorkError("Choose a saved RGB measurement reference whose original file is available.")}
        let expectedXYZ=table.indices(["XYZ_X","XYZ_Y","XYZ_Z"])
        let stem=(source.file.name as NSString).deletingPathExtension
        var roles=[String:String]()
        let needsRoles=source.requiresRoles || source.generatedIndex != nil || ChartAssets.requiresRoles(source.companions.map{$0.0.name})
        let manifest:(URL,ExternalInputIdentity)?
        do {manifest=try source.recordedFile("patch-roles.csv",required:needsRoles)}
        catch is PresetInputIssue {
            throw WorkError("Restore patch-roles.csv for this target before creating a layout.")
        }
        if let (url,identity)=manifest {
            guard let csv=try WorkTable.read(url).first,csv.sourceDigest==identity.sha256,
                  let keys=csv.indices(["sample_id","role","chart"]) else{throw WorkError("The saved target’s patch roles have changed or are unavailable.")}
            if csv.rows.contains(where:{$0[keys[2]] != stem}) {
                splitInventory=source.companions.first{$0.0.name=="SHA256SUMS"}?.0.digest
            }
            for entry in csv.rows where entry[keys[2]]==stem {
                guard roles.updateValue(entry[keys[1]],forKey:entry[keys[0]])==nil else{throw WorkError("The saved target has duplicate patch roles.")}
            }
            guard Set(roles.keys)==Set(table.rows.map{$0[id]}) else{throw WorkError("The saved patch roles do not match this measurement reference.")}
            roleOrigin = .manifest
        }else{roleOrigin = .fallback}
        rows=table.rows.map{entry in Row(id:entry[id],rgb:rgb.map{entry[$0]},xyz:expectedXYZ.map{cols in cols.map{entry[$0]}},role:roles[entry[id]] ?? "build")}
        name=source.file.name;digest=hash;fileID=source.file.id
        let inventory=try source.companions.first{$0.0.name=="SHA256SUMS"}.map{try ChartAssets.manifestHashes($0.1)}
        let purposes=source.companions.filter{$0.0.name=="target-purpose.json"}
        if let (file,url)=purposes.first {
            let data=try Data(contentsOf:url)
            let identity=SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
            guard purposes.count==1,file.digest.map({$0==identity}) ?? (inventory != nil),
                  inventory.map({$0[file.name]==identity && $0[source.file.name]==hash}) ?? true,
                  let original=try? JSONDecoder().decode(SupplementalTarget.self,from:data),
                  original.patches.count==rows.count else{
                throw WorkError("Restore the original target purpose and measurement reference before changing this layout.")
            }
            // TI2 rows follow printed order, which determines the consecutive IDs in a new layout
            var seen=Set<Int>()
            let ordered=try rows.map{row->SupplementalTarget.Impression in
                guard let sample=Int(row.id),sample>0,sample<=original.patches.count,seen.insert(sample).inserted else{
                    throw WorkError("The target’s sample IDs do not match its saved purpose.")
                }
                return original.patches[sample-1]
            }
            purpose=SupplementalTarget(purpose:original.purpose,profileSHA256:original.profileSHA256,fitSHA256:original.fitSHA256,patches:ordered)
        }else if inventory?["target-purpose.json"] != nil {
            throw WorkError("Restore target-purpose.json before changing the layout of this chart.")
        }
        let white=table.metadata["APPROX_WHITE_POINT"]?.split(whereSeparator:\.isWhitespace)
        whitePoint=white?.count==3 && white?.allSatisfy({Double($0)?.isFinite==true})==true ? white?.joined(separator:" "):nil
        guard valid else{throw WorkError("The saved target needs 1–100,000 RGB patches. Each patch needs a unique ID, valid device values, and a role.")}
    }
}
