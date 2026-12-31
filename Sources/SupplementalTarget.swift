import Foundation

struct RGBPrintCalibration:Codable,Equatable {
    private let channels:[[Double]]

    private init(_ values:[[Double]])throws {
        guard values.count==3,values[0].count>=2,
              values.allSatisfy({$0.count==values[0].count && $0.allSatisfy{(0...1).contains($0)}}) else{
            throw WorkError("Choose a complete RGB printer calibration with values from 0 to 1.")
        }
        channels=values
    }
    init(from decoder:Decoder)throws {
        try self.init(decoder.singleValueContainer().decode([[Double]].self))
    }
    func encode(to encoder:Encoder)throws {
        var container=encoder.singleValueContainer()
        try container.encode(channels)
    }
    init(table:WorkTable)throws {
        guard table.kind=="CAL",table.rows.count>=2,
              table.metadata["DEVICE_CLASS"].map({$0.uppercased()=="OUTPUT"}) != false,
              let columns=table.indices(["RGB_I","RGB_R","RGB_G","RGB_B"]) else{
            throw WorkError("Choose an RGB printer calibration with input levels and three output curves.")
        }
        var values=Array(repeating:[Double](),count:3)
        for (index,row) in table.rows.enumerated() {
            guard let sample=table.values(row,columns),abs(sample[0]-Double(index)/Double(table.rows.count-1))<0.00001 else{
                throw WorkError("Choose an RGB calibration sampled at regular intervals from 0 to 1.")
            }
            // ArgyllCMS stores CAL entries at single precision, enough to change which way a half-code at 0.45 rounds
            for c in 0..<3 {
                let value=sample[c+1]
                guard (0...1).contains(value) else{throw WorkError("Calibration values must be between 0 and 1.")}
                values[c].append(Double(Float(value)))
            }
        }
        try self.init(values)
    }
    func apply(_ value:Double,channel:Int)->Double {
        let curve=channels[channel],position=min(1,max(0,value))*Double(curve.count-1)
        let i=min(Int(position),curve.count-2)
        return curve[i]+(curve[i+1]-curve[i])*(position-Double(i))
    }
    func apply(_ input:[Double])->[Double] {
        guard input.count==3 else{return input}
        return input.enumerated().map{apply($0.element,channel:$0.offset)}
    }
}

struct TargetEncoding {
    let referenceLevels:Int,outputLevels:Int
    let dithered:Bool
    private(set) var curve:RGBPrintCalibration?
    init(flags:[String]) {
        let eight=flags.contains{$0.hasPrefix("-t")},tiff=eight || flags.contains{$0.hasPrefix("-T")}
        let bits=flags.first(where:{$0.hasPrefix("-Q")}).flatMap{Int($0.dropFirst(2))}
        dithered=eight && flags.contains("-D")
        outputLevels=tiff ? (eight && !dithered ? 255:65535):1_000_000
        referenceLevels=bits.map{(1<<min(16,max(1,$0)))-1} ?? (tiff ? outputLevels:0)
    }
    init(flags:[String],calibration:URL?)throws {
        self.init(flags:flags)
        // Only -K transforms the printed values because -I merely records the curve
        if flags.contains("-K") {
            guard let calibration,let table=try WorkTable.read(calibration).first(where:{$0.kind=="CAL"}) else{
                throw WorkError("Locate the printer calibration before preparing the chart.")
            }
            curve=try RGBPrintCalibration(table:table)
        }
    }
    var distinctLevels:Int {(referenceLevels>0 ? min(referenceLevels,outputLevels):outputLevels)+1}
    func reference(_ value:Double)->Double {
        let clamped=min(1,max(0,value))
        guard referenceLevels>0 else{return clamped}
        // printtarg rounds reference ties to even before raster encoding
        return (clamped*Double(referenceLevels)).rounded(.toNearestOrEven)/Double(referenceLevels)
    }
    private func code(_ value:Double,_ channel:Int)->Int {
        let logical=reference(value)
        let actual=curve?.apply(logical,channel:channel) ?? logical
        return Int((actual*Double(outputLevels)).rounded(outputLevels==1_000_000 ? .toNearestOrEven:.toNearestOrAwayFromZero))
    }
    func key(_ rgb:[Double])->Int {
        rgb.enumerated().reduce(0){$0*(outputLevels+1)+code($1.element,$1.offset)}
    }
    func delivered(_ rgb:[Double])->[Double] {
        rgb.enumerated().map{Double(code($0.element,$0.offset))/Double(outputLevels)}
    }
    func reproducible(_ rgb:[Double])->[Double]? {
        guard rgb.count==3,rgb.allSatisfy({$0.isFinite && (0...1).contains($0)}) else{return nil}
        let actual=delivered(rgb)
        // CGATS percentage rounding must stay below half a 16-bit step
        return zip(rgb,actual).allSatisfy{abs($0-$1)<=0.00051/100} ? actual:nil
    }
}

struct PriorDeviceRecipes {
    let occupied:[[Double]],controls:[[Double]]
    init(_ nominal:[[Double]],precision:PatchPrecision) {
        let values=nominal.map(precision.printed)
        let eight=TargetEncoding(flags:["-t"]),sixteen=TargetEncoding(flags:["-T"])
        if precision.rasterBits==nil {
            // With unknown depth, reserve nominal and possible raster values and use 8-bit levels for controls
            occupied=values+values.map(eight.delivered)+values.map(sixteen.delivered)
            controls=values.compactMap(eight.reproducible)
        }else{
            occupied=values
            controls=precision.dithered==true ? values.compactMap(eight.reproducible):values
        }
    }
}

struct SupplementalTarget:Codable,Equatable {
    enum Purpose:String,Codable {case verification, diagnostic, characterization}
    struct Impression:Codable,Equatable {
        let rgb:[Double],role:String
        var name:String?,wanted:Lab?,condition:String?,suppliedByArtist:Bool?
    }
    let purpose:Purpose,profileSHA256:String?,fitSHA256:String?,patches:[Impression]
    var description:String {
        switch purpose {
        case .verification:return patches.contains{$0.wanted != nil} ? "Wanted colors chart":"Separate verification chart"
        case .diagnostic:return "Local diagnostic strip"
        case .characterization:return "Refinement chart"
        }
    }

    static func verification(newCount:Int,controls:Int,fit:[[Double]],avoiding:[[Double]],fitControls:[[Double]]?=nil,encoding:TargetEncoding,
                             seed:Int,profileSHA256:String?,fitSHA256:String?,accepts:([Double])->Bool={_ in true},progress:Progress?=nil)throws->Self {
        if progress?.isCancelled==true {throw CancellationError()}
        guard (1...10000).contains(newCount),(0...1000).contains(controls) else{throw WorkError("Enter 1–10,000 test patches and 0–1,000 repeat patches.")}
        let levels=encoding.distinctLevels
        var occupied=Set((fit+avoiding).compactMap(encoding.reproducible).map(encoding.key))
        guard occupied.count+newCount<=levels*levels*levels else{throw WorkError("There are too few distinct printer RGB values at this precision.")}
        var unique=Set<Int>()
        let familiar=(fitControls ?? fit).compactMap(encoding.reproducible).filter{unique.insert(encoding.key($0)).inserted}
        guard controls<=familiar.count else{throw WorkError("At this TIFF bit depth, you can reuse \(familiar.count) \(familiar.count==1 ? "repeat patch":"repeat patches") from the original chart.")}
        var patches=[Impression](),cursor=0
        progress?.totalUnitCount=Int64(newCount+controls)
        // The odd multiplier in validationCandidate visits every 24-bit code once before wrapping
        while patches.count<newCount && cursor<1<<24 {
            if cursor%64==0 {
                if progress?.isCancelled==true {throw CancellationError()}
                progress?.completedUnitCount=Int64(patches.count)
            }
            let v=validationCandidate((seed+cursor)&0xFFFFFF).map{Double($0)/255}
            cursor+=1
            if accepts(encoding.delivered(v)),occupied.insert(encoding.key(v)).inserted {patches.append(Impression(rgb:encoding.delivered(v),role:"validation"))}
        }
        guard patches.count==newCount else{throw WorkError("No more new check colors are available at this precision. Reduce the test patch count.")}
        for index in 0..<controls {
            let v=familiar[index*familiar.count/controls]
            patches.append(Impression(rgb:encoding.delivered(v),role:"control"))
        }
        progress?.completedUnitCount=Int64(patches.count)
        return Self(purpose:.verification,profileSHA256:profileSHA256,fitSHA256:fitSHA256,patches:patches)
    }

    static func local(selected:[[Double]],neighbors:[[Double]],training:Bool,fitControls:[[Double]],encoding:TargetEncoding,
                      profileSHA256:String?,fitSHA256:String?)throws->Self {
        guard !selected.isEmpty,(selected+neighbors+fitControls).allSatisfy({$0.count==3 && $0.allSatisfy{$0.isFinite && (0...1).contains($0)}}) else{
            throw WorkError("Select an RGB transition in the tagged image first.")
        }
        let roundsDiagnosticRGB = !training && encoding.outputLevels==255
        guard roundsDiagnosticRGB || selected.allSatisfy({encoding.reproducible($0) != nil}) else{
            if encoding.outputLevels>255 {throw WorkError("This chart can’t preserve the selected RGB values exactly. Choose different positions in the image.")}
            throw WorkError("Use a 16-bit TIFF to preserve the selected printer RGB values exactly.")
        }
        var seen=Set<Int>()
        let probes=(selected+neighbors).filter{seen.insert(encoding.key($0)).inserted}.map(encoding.delivered)
        var patches=probes.map{Impression(rgb:$0,role:training ? "build":"diagnostic")}
        // Repeat selected colors to estimate variation across the chart
        var repeated=Set<Int>()
        for rgb in selected where repeated.insert(encoding.key(rgb)).inserted {patches.append(Impression(rgb:encoding.delivered(rgb),role:"control"))}
        if training {
            var shared=Set<Int>()
            let distinct=fitControls.compactMap(encoding.reproducible).filter{shared.insert(encoding.key($0)).inserted}
            guard !distinct.isEmpty else{throw WorkError("Local characterization needs at least one repeat patch from the original chart. Try a 16-bit TIFF or choose “Diagnostic strip”.")}
            for i in 0..<min(3,distinct.count) {
                patches.append(Impression(rgb:encoding.delivered(distinct[i*distinct.count/min(3,distinct.count)]),role:"control"))
            }
        }
        return Self(purpose:training ? .characterization:.diagnostic,profileSHA256:profileSHA256,fitSHA256:fitSHA256,patches:patches)
    }

    func localStrip(count:Int,selected:[[Double]],encoding:TargetEncoding)throws->Self {
        let requested=Set(selected.map(encoding.key))
        var remaining=count-patches.filter({$0.role=="control"}).count
        guard remaining>=requested.count,count<=patches.count else{throw WorkError("Keep every selected color and repeat patch on this strip.")}
        // local() puts all selected values before their optional neighbors.
        let kept=patches.filter{row in
            if row.role=="control" {return true}
            guard remaining>0 else{return false}
            remaining-=1
            return true
        }
        guard requested.isSubset(of:Set(kept.filter{$0.role != "control"}.map{encoding.key($0.rgb)})) else{
            throw WorkError("The proposed strip lost a selected printer value.")
        }
        return Self(purpose:purpose,profileSHA256:profileSHA256,fitSHA256:fitSHA256,patches:kept)
    }
}
