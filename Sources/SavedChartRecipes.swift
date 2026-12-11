import Foundation

/// Device percentages stay as CGATS tokens. Converting the planner's swatches back to percentages loses precision.
struct SavedChartRecipes:Codable,Equatable {
    struct Row:Codable,Equatable {
        let id:String,rgb:[String],xyz:[String]?,role:String
        var normalized:[Double] {rgb.compactMap(Double.init).map{$0/100}}
        var preview:[Int] {normalized.map{Int(($0*255).rounded())}}
    }
    let name:String,digest:String,rows:[Row]
    let whitePoint:String?
    static func layoutLimitation(_ table:WorkTable)->String? {
        if table.indices(rgbFields)==nil {return "Target layout supports RGB device values. This reference uses a different device color space."}
        if !(1...100_000).contains(table.rows.count) {return "Target layout supports 1–100,000 reference patches."}
        return nil
    }
    var valid:Bool {
        !rows.isEmpty && rows.count<=100_000 && Set(rows.map(\.id)).count==rows.count && rows.allSatisfy{row in
            row.rgb.count==3 && row.normalized.count==3 && row.normalized.allSatisfy{$0.isFinite && (0...1).contains($0)}
            && (row.xyz.map{$0.count==3 && $0.allSatisfy{Double($0)?.isFinite==true}} ?? true)
            && (try? ChartPatchRole(manifestValue:row.role)) != nil
        }
    }
    init(_ source:ImportedTargetDesign)throws {
        guard let table=try WorkTable.read(source.url).first,table.kind=="CTI2",let hash=table.sourceDigest,hash==source.file.digest,
              let rgb=table.indices(rgbFields),let id=table.fields.firstIndex(of:"SAMPLE_ID") else{throw WorkError("Choose a saved RGB measurement reference whose original file is available.")}
        let expectedXYZ=table.indices(["XYZ_X","XYZ_Y","XYZ_Z"])
        let stem=(source.file.name as NSString).deletingPathExtension
        var roles=[String:String]()
        if let (file,url)=source.companions.first(where:{$0.0.name=="patch-roles.csv"}) {
            guard let csv=try WorkTable.read(url).first,file.digest==nil || csv.sourceDigest==file.digest,
                  let keys=csv.indices(["sample_id","role","chart"]) else{throw WorkError("The saved target’s patch roles have changed or are unavailable.")}
            for entry in csv.rows where entry[keys[2]]==stem {
                guard roles.updateValue(entry[keys[1]],forKey:entry[keys[0]])==nil else{throw WorkError("The saved target has duplicate patch roles.")}
            }
            guard Set(roles.keys)==Set(table.rows.map{$0[id]}) else{throw WorkError("The saved patch roles do not match this measurement reference.")}
        }else if source.requiresRoles {
            let sums=source.companions.first{$0.0.name=="SHA256SUMS"}
            let declared=try sums.map{Array(try ChartAssets.manifestHashes($0.1).keys)} ?? []
            if ChartAssets.requiresRoles(source.companions.map{$0.0.name}+declared) {
                throw WorkError("Locate the saved patch role file before creating a layout for this target.")
            }
        }
        rows=table.rows.map{entry in Row(id:entry[id],rgb:rgb.map{entry[$0]},xyz:expectedXYZ.map{cols in cols.map{entry[$0]}},role:roles[entry[id]] ?? "build")}
        name=source.file.name;digest=hash
        let white=table.metadata["APPROX_WHITE_POINT"]?.split(whereSeparator:\.isWhitespace)
        whitePoint=white?.count==3 && white?.allSatisfy({Double($0)?.isFinite==true})==true ? white?.joined(separator:" "):nil
        guard valid else{throw WorkError("The saved target needs 1–100,000 uniquely identified RGB patches with valid device values and roles.")}
    }
}
