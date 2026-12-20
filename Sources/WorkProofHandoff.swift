import Foundation

/// Omit the ICC tag because the RGB values have already been converted for the printer
private struct ProofDeviceTIFF {
    let handle:FileHandle
    init(_ url:URL,crop:ProofCrop)throws {
        let byteCount=UInt64(crop.width)*UInt64(crop.height)*6
        guard byteCount<UInt64(UInt32.max)-256 else{throw WorkError("This crop exceeds the size limit for a classic TIFF. Choose a smaller crop.")}
        var header=Data([0x49,0x49])
        func u16(_ n:UInt16){var v=n.littleEndian;withUnsafeBytes(of:&v){header.append(contentsOf:$0)}}
        func u32(_ n:UInt32){var v=n.littleEndian;withUnsafeBytes(of:&v){header.append(contentsOf:$0)}}
        func tag(_ id:UInt16,_ kind:UInt16,_ count:UInt32,_ value:UInt32){u16(id);u16(kind);u32(count);u32(value)}
        let fields:UInt16=10
        let bits=UInt32(8+2+Int(fields)*12+4)
        u16(42);u32(8);u16(fields)
        tag(256,4,1,UInt32(crop.width));tag(257,4,1,UInt32(crop.height));tag(258,3,3,bits)
        tag(259,3,1,1);tag(262,3,1,2);tag(273,4,1,bits+6);tag(277,3,1,3)
        tag(278,4,1,UInt32(crop.height));tag(279,4,1,UInt32(byteCount));tag(284,3,1,1)
        u32(0);u16(16);u16(16);u16(16)
        try header.write(to:url,options:.withoutOverwriting)
        handle=try FileHandle(forWritingTo:url);try handle.seekToEnd()
    }
    func append(_ samples:[UInt16])throws{
        try samples.withUnsafeBytes{try handle.write(contentsOf:Data($0))}
    }
}

struct ProofHandoff {
    let pair:ProofPair,image:URL,profiles:[URL]
    var selectedSide:Int?=nil
    var disclosure:String {
        "Includes the complete original artwork, including everything outside the crop, plus printer profiles, print IDs, settings and instructions." +
        (selectedSide==nil ? " The comparison record also includes observations, confirmed printer or package names, detail names and drawing coordinates.":"")
    }
    func deviceOutputs(in folder:URL)->[Int:ProofPair.PrintUse] {
        let indices=selectedSide.map{[$0]} ?? [0,1]
        return Dictionary(uniqueKeysWithValues:indices.map { side in
            let file=folder.lastPathComponent+"/Device "+(side==0 ? "A":"B")+".tif"
            return (side,pair.convertedPrint(.controlled,side:side,destination:file))
        })
    }
    @discardableResult func write(to destination:URL)throws->[Int:ProofPair.PrintUse] {
        let fm=FileManager.default
        let parent=destination.deletingLastPathComponent(),cloud=TargetDestination.isCloud(parent)
        let staging=try BundlePublication.stagingParent(for:parent).appendingPathComponent((cloud ? "Proof handoff-" : ".proof-")+UUID().uuidString)
        var retained=false
        try fm.createDirectory(at:staging,withIntermediateDirectories:false)
        defer{if !retained{try? fm.removeItem(at:staging)}}
        let indices=selectedSide.map{[$0]} ?? [0,1]
        guard indices.allSatisfy({(0...1).contains($0)}),profiles.count==indices.count else{throw WorkError("Choose the profile for each exported proof.")}
        guard !fm.fileExists(atPath:destination.path) else{throw WorkError("Choose a new folder for the print package.")}
        let sourceDir=staging.appendingPathComponent("Source")
        try fm.createDirectory(at:sourceDir,withIntermediateDirectories:false)
        let original=sourceDir.appendingPathComponent(image.lastPathComponent)
        try fm.copyItem(at:image.resolvingSymlinksInPath(),to:original)
        guard try OpenWork.stream(original).digest==pair.imageDigest else{throw WorkError("The tagged source changed since this pair was created.")}
        let decoded=try OriginalProofImage(original)
        guard decoded.profileDigest==pair.sourceProfileDigest,pair.crop.fits(decoded.width,decoded.height) else{throw WorkError("The saved crop or source profile differs from this original.")}
        var sides=indices.map{$0==0 ? pair.a:pair.b}
        let names=indices.map{$0==0 ? "A":"B"}
        let options=indices.map{pair.options(forSide:$0)}
        let iccs=try profiles.enumerated().map{i,url->WorkICC in
            let copy=staging.appendingPathComponent("Profile "+names[i]+".icc")
            try fm.copyItem(at:url.resolvingSymlinksInPath(),to:copy);let icc=try WorkICC(copy)
            guard icc.purpose=="Printer output" else{throw WorkError("Proof "+names[i]+" uses "+icc.name+" ("+icc.purpose+"). Select a printer output profile to export this proof for printing.")}
            guard icc.digest==sides[i].digest else{throw WorkError("Printer profile "+names[i]+" changed since this pair was created.")}
            return icc
        }
        for i in sides.indices {sides[i].printCalibration=PrintCalibration.effective(sides[i].printCalibration,for:iccs[i])}
        let paper=zip(names,options).map{$0+" "+($1.simulatePaper ? "on":"off")}.joined(separator:" · ")
        let title=selectedSide==nil ? "Print proofs A and B":"Print proof "+names[0]
        let selectedPreset=selectedSide==1 ? pair.printPresetForB ?? pair.printPreset:pair.printPreset
        var handoff="""
        \(title)

        Source/\(original.lastPathComponent)
        Source profile · \(pair.sourceTag)
        Crop in pixels from the top left of the upright image · X \(pair.crop.x), Y \(pair.crop.y), width \(pair.crop.width), height \(pair.crop.height)
        Preview color management module (CMM) · \(pair.cmm)
        Paper simulation for the screen previews only · \(paper)
        Viewing light · \(pair.viewingLight.isEmpty ? "Record the light when you review the prints":pair.viewingLight)


        """
        if selectedSide==nil && (!pair.observation.isEmpty || sides.indices.contains(where:{!pair.recordedPrint(forSide:$0).summary.isEmpty})) {
            handoff+="Previous print comparison\n"
            for i in sides.indices {
                let record=pair.recordedPrint(forSide:i)
                let actual=record.bpc.map{$0 ? "on":"off"} ?? "Not recorded"
                handoff+="\(names[i]) recorded print · \(record.method.isEmpty ? "Not recorded":record.method)\n"
                handoff+="\(names[i]) recorded print BPC · \(actual)\n"
            }
            if let limit=pair.comparisonLimit {handoff+=limit+"\n"}
            if !pair.observation.isEmpty {handoff+="Observations · "+pair.observation+"\n"}
            handoff+="\n"
        }
        handoff+="Settings for this print package\n"
        if selectedSide==nil {
            handoff+=pair.a.digest==pair.b.digest ? "Use the same size, position, paper, print direction, quality and CMM for both prints.\n":"Use the same size, position and CMM for both prints. For each proof, choose the paper, print direction and quality used to make its profile.\n"
        }else{handoff+="Choose the printer, paper, print direction and quality used to make this profile.\n"}
        for i in sides.indices{
            let preset=indices[i]==0 ? pair.printPreset:(pair.printPresetForB ?? pair.printPreset)
            handoff+="\n\(names[i]) · Profile \(names[i]).icc · \(sides[i].intent.rawValue) · BPC \(options[i].compensation ? "on":"off") · \(iccs[i].name)\n"
            handoff+="\(names[i]) printer and media preset · \(preset.isEmpty ? "Record before printing":preset)\n"
            handoff+="\(names[i]) print ID · \(sides[i].printID.isEmpty ? "Pending":sides[i].printID)\n"
            if let stage=sides[i].printCalibration {handoff+=stage.instruction+"\n"}
        }
        handoff+="\nPrint from the tagged original\nOpen the original in your print app. Keep its source profile and apply the crop above.\nFor each proof, select its printer profile, rendering intent and black point compensation (BPC) setting. Turn off color correction in the printer driver.\n"
        var hashes=[String:String]()
        if sides.contains(where:{$0.printCalibration?.curve != nil}) {
            handoff+="When printing the tagged original with another app, apply the recorded -K curve once, after ICC conversion. If your print app cannot do that, use the calibrated device TIFFs.\n"
        }
        if iccs.allSatisfy({$0.space=="RGB "}) && !sides.contains(where:{$0.printCalibration == .unknown}) {
            let files=names.map{staging.appendingPathComponent("Device "+$0+".tif")}
            let writers=try files.map{try ProofDeviceTIFF($0,crop:pair.crop)}
            defer{for writer in writers{try? writer.handle.close()}}
            let transforms=try sides.indices.map{i in
                try ProofDeviceTransform(source:decoded.taggedProfile,printer:iccs[i],intent:sides[i].intent,bpc:options[i].compensation)
            }
            try decoded.readRows(in:pair.crop){data in
                for i in writers.indices{try writers[i].append(transforms[i].recipes(data,calibration:sides[i].printCalibration))}
            }
            for (i,url) in files.enumerated(){try writers[i].handle.synchronize();hashes[url.lastPathComponent]=try OpenWork.stream(url).digest}
            handoff+="\nOr print from converted TIFF files\n"+files.map(\.lastPathComponent).joined(separator:" and ")+"\n"
            handoff+="ColorSync has already converted the crop to unsigned 16-bit printer RGB. Print at the chosen size using the same bypass you used for the profiling target. Turn off profile assignment, color conversion and driver color correction to preserve the RGB values.\n"
            if sides.contains(where:{$0.printCalibration?.curve != nil}) {
                handoff+="The device TIFFs already include the recorded -K calibration. Inspect Sample Predictions reports the profile’s input coordinates before this curve.\n"
            }else{handoff+="Choose Inspect Sample Predictions to see these printer RGB values. Another print app or a different raster precision can produce different values.\n"}
        }
        let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
        if selectedSide != nil {
            struct Receipt:Encodable{let side:String,profile:ProofSide,profileName:String,options:ProofOptions,crop:ProofCrop,source:String,sourceDigest:String,sourceProfileDigest:String,cmm:String,preset:String,deviceFileDigests:[String:String]}
            let receipt=Receipt(side:names[0],profile:sides[0],profileName:iccs[0].name,options:options[0],crop:pair.crop,source:"Source/"+original.lastPathComponent,sourceDigest:pair.imageDigest,sourceProfileDigest:pair.sourceProfileDigest,cmm:pair.cmm,preset:selectedPreset,deviceFileDigests:hashes)
            try encoder.encode(receipt).write(to:staging.appendingPathComponent("Proof.json"))
        }else{
            struct Receipt:Encodable{let pair:ProofPair,source:String,profileNames:[String],deviceFileDigests:[String:String]}
            var saved=pair;saved.a=sides[0];saved.b=sides[1]
            let receipt=Receipt(pair:saved,source:"Source/"+original.lastPathComponent,profileNames:iccs.map(\.name),deviceFileDigests:hashes)
            try encoder.encode(receipt).write(to:staging.appendingPathComponent("Proof pair.json"))
        }
        try handoff.write(to:staging.appendingPathComponent("Print instructions.txt"),atomically:true,encoding:.utf8)
        do{try BundlePublication.publish(staging,to:destination,coordinated:cloud)}catch let error as PendingPublication {retained=true;throw error}
        return hashes.isEmpty ? [:]:deviceOutputs(in:destination)
    }
}

extension OriginalProofImage {
    func readRows(in crop:ProofCrop,consume:([Float])throws->Void)throws {
        guard crop.fits(width,height) else{throw WorkError("The crop falls outside the tagged original.")}
        let rows=max(1,32768/crop.width)
        for y in stride(from:0,to:crop.height,by:rows) {
            let part=ProofCrop(x:crop.x,y:crop.y+y,width:crop.width,height:min(rows,crop.height-y))
            try consume(values(part))
        }
    }
}
