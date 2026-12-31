import Foundation

struct SavedLayoutFixture {
    let n=72
    let chart,roles,curve:URL
    let original:[[String]],expectedRoles:[String],text,manifest,calibration:String
    let originalPreset:TargetPreset

    init(_ source:URL)throws {
        try FileManager.default.createDirectory(at:source,withIntermediateDirectories:true)
        chart=source.appendingPathComponent("Original.ti2")
        roles=source.appendingPathComponent("patch-roles.csv")
        original=(0..<n).map { [n] i -> [String] in
            if i==n-1 {return [String(i+1),"A"+String(i+1),"100","100","100","95.05","100","108.88"]}
            if i==n-2 {return [String(i+1),"A"+String(i+1),"0","0","0","1","1","1"]}
            let j=i==1 ? 0:i==2 ? 3:i
            let green=i==2 ? "33.6":String((j*11)%90)
            return [String(i+1),"A"+String(i+1),"12.34567891",green,String((j*17)%98),"21","22","23"]
        }
        text="CTI2\nAPPROX_WHITE_POINT \"95.05 100 108.88\"\nNUMBER_OF_FIELDS 8\nBEGIN_DATA_FORMAT\nSAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B XYZ_X XYZ_Y XYZ_Z\nEND_DATA_FORMAT\nNUMBER_OF_SETS "+String(n)+"\nBEGIN_DATA\n"+original.map{$0.joined(separator:" ")}.joined(separator:"\n")+"\nEND_DATA\n"
        try Data(text.utf8).write(to:chart)
        expectedRoles=(0..<n).map{$0==1 ? "repeat of 1":$0==2 ? "validation":"build"}
        manifest="sample_id,role,chart\n"+expectedRoles.enumerated().map{"\($0.offset+1),\($0.element),Original"}.joined(separator:"\n")+"\n"
        try Data(manifest.utf8).write(to:roles)
        curve=source.appendingPathComponent("calibration.cal")
        calibration="CAL\nDEVICE_CLASS OUTPUT\nCOLOR_REP iRGB\nNUMBER_OF_FIELDS 4\nBEGIN_DATA_FORMAT\nRGB_I RGB_R RGB_G RGB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 3\nBEGIN_DATA\n0 0 0 0\n0.5 0.30 0.45 0.60\n1 1 1 1\nEND_DATA\n"
        try Data(calibration.utf8).write(to:curve)
        originalPreset=TargetPreset(fields:["width":"210","height":"297","margin":"6","dpi":"45","scale":"1.25","span":"160"],menus:["feed":0,"stock":1,"cal":1,"instrument":1,"guide":0,"format":0,"recognition":2],
            rulerSpan:160,manualSpan:160,calibration:"calibration.cal",plannerTotal:n,validation:0,repeats:0,boundary:0,calibrationIdentity:try ExternalInputIdentity.capture(curve))
        try JSONEncoder().encode(originalPreset).write(to:source.appendingPathComponent("preset.json"))
    }

    func verify(_ result:URL,bits:Int)throws {
        let files=try FileManager.default.contentsOfDirectory(at:result,includingPropertiesForKeys:nil)
        let refs=try files.filter{$0.pathExtension=="ti2"}.map{try WorkTable.read($0)[0]}
        let inputs=try files.filter{$0.pathExtension=="ti1"}.map{try WorkTable.read($0)[0]}
        func sortedRGB(_ tables:[WorkTable])throws->[[String]] {
            var colors=[Int:[String]]()
            for table in tables {
                guard let id=table.fields.firstIndex(of:"SAMPLE_ID"),let cols=table.indices(rgbFields) else{throw WorkError("Missing generated RGB or ID fields.")}
                for row in table.rows {
                    guard let key=Int(row[id]),colors.updateValue(cols.map{row[$0]},forKey:key)==nil else{throw WorkError("Duplicate generated patch ID.")}
                }
            }
            return colors.keys.sorted().compactMap{colors[$0]}
        }
        let flags=[bits==8 ? "-t45":"-T45","-K",curve.path]
        let encoding=try TargetEncoding(flags:flags,calibration:curve)
        let exact=try sortedRGB(inputs),printed=try sortedRGB(refs)
        let nominal=original.map{row in row[2...4].map{Double($0)!/100}}
        func sameReference(_ value:String,_ input:Double)->Bool {
            guard let value=Double(value) else{return false}
            return abs(value-encoding.reference(input)*100)<0.00051 && (bits==8 || abs(value-input*100)<0.001)
        }
        guard exact==original.map({Array($0[2...4])}),printed.count==n,
              printed[0]==printed[1],zip(printed,nominal).allSatisfy({a,b in zip(a,b).allSatisfy(sameReference)}),
              refs.count==1,let reference=refs.first,reference.fields.contains("SAMPLE_LOC"),
              try Data(contentsOf:result.appendingPathComponent("calibration.cal"))==Data(calibration.utf8),
              try Data(contentsOf:chart)==Data(text.utf8),try Data(contentsOf:roles)==Data(manifest.utf8),
              let outputRoles=try WorkTable.read(result.appendingPathComponent("patch-roles.csv")).first,
              outputRoles.rows.map({$0[1]})==expectedRoles else{throw WorkError("Relayout changed the recipe sequence, roles, source bytes or reference.")}
        let raster=files.filter{$0.pathExtension=="tif"}
        let expected=nominal.map(encoding.delivered)
        guard raster.count==1,expected[2] != expected[3] else{
            throw WorkError("The validation patch must print separately from its nearest build patch.")
        }
        try verifyPrintedCenters(raster[0],dpi:45,bits:bits,chart:reference,expected:expected)
    }

    static func verifyRaster(in root:URL)throws {
        let source=root.appendingPathComponent("Saved"),project=root.appendingPathComponent("Project")
        let fixture=try SavedLayoutFixture(source)
        try FileManager.default.createDirectory(at:project,withIntermediateDirectories:true)
        guard let chart=try ChartAssets.designs(in:source,project:UUID(),index:0).first else{throw WorkError("Missing saved chart.")}
        let stored=try StoredTargetLayout(chart)
        let draft=try stored.draft(over:fixture.originalPreset,revising:false)
        var preset=try PreparedTargetPreset(draft,in:project,embedded:stored.embedded,copyCurve:true).take()
        guard let curve=preset.calibration else{throw WorkError("Missing relayout calibration.")}
        for bits in [8,16] {
            preset.menus["format"]=bits==8 ? 1:0
            let flags=["-ii1","-a1.25","-P","-M6","-S","-R17",bits==8 ? "-t45":"-T45","-K",curve]
            var job=TargetExport(printCondition:[:],preset:preset,total:fixture.n,capacity:80,pages:1,width:210,fullLength:297,
                                 finalLength:297,scanSpan:160,across:false,argyll:false,flags:flags)
            job.preparedLayout=try PreparedPatchLayout(job)
            let output=root.appendingPathComponent("Reprint \(bits)")
            try job.write(to:output)
            try fixture.verify(output,bits:bits)
        }
        let fm=FileManager.default,selection=root.appendingPathComponent("Selected curve.cal")
        try fm.createSymbolicLink(at:selection,withDestinationURL:fixture.curve)
        let owned=try PreparedTargetPreset(draft,in:project,located:["cal":selection]).take()
        try fm.removeItem(at:selection)
        guard let path=owned.calibration,ProjectFolderExport.regularMember(URL(fileURLWithPath:path),in:project),
              try Data(contentsOf:URL(fileURLWithPath:path))==Data(fixture.calibration.utf8) else{
            throw WorkError("Selecting a curve through a link left a dependency on the link.")
        }
        var stale=TargetExport(printCondition:[:],preset:preset,total:fixture.n,capacity:80,pages:1,width:210,fullLength:297,
            finalLength:297,scanSpan:160,across:false,argyll:false,flags:["-ii1","-a1.25","-P","-M6","-S","-T45","-K",curve])
        let unsafe=root.appendingPathComponent("Changed calibration")
        let original=URL(fileURLWithPath:curve)
        try fm.removeItem(at:original)
        try fm.createSymbolicLink(at:original,withDestinationURL:fixture.curve)
        do {
            try stale.write(to:unsafe)
            throw WorkError("A substituted curve link was used by printtarg.")
        } catch let error where error.localizedDescription.contains("calibration curve") {}
        stale.flags.removeLast()
        do {
            try stale.write(to:unsafe)
            throw WorkError("A calibration option with no file was accepted.")
        } catch let error where error.localizedDescription.contains("Check the calibration option") {}
        guard !fm.fileExists(atPath:unsafe.path) else{throw WorkError("A failed export left a target folder.")}
        print("Verified calibrated 8- and 16-bit saved-layout TIFFs, copied external curves and rejection of substituted project links.")
    }
}
