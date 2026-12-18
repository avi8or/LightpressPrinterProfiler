import AppKit
import Accelerate

enum ProofHighlightMode:Int,CaseIterable,Codable {
    case outsideGamut,allShifts,allFlags
    var title:String {
        switch self {
        case .outsideGamut:return "Outside profile gamut"
        case .allShifts:return "All predicted shifts"
        case .allFlags:return "Show all gamut flags"
        }
    }
}

enum ProofBandTreatment:Int,CaseIterable,Codable {
    case magnitude,flat,predicted,outline
    var title:String {
        switch self {
        case .magnitude:return "Magnitude"
        case .flat:return "Flat"
        case .predicted:return "Print color"
        case .outline:return "Outline"
        }
    }
}

struct ProofTint:Codable,Equatable {
    let red,green,blue,alpha:Double
    init(_ color:NSColor) {
        let c=color.usingColorSpace(.sRGB)!
        red=c.redComponent;green=c.greenComponent;blue=c.blueComponent;alpha=c.alphaComponent
    }
    var color:NSColor {NSColor(srgbRed:red,green:green,blue:blue,alpha:alpha)}
    var valid:Bool {[red,green,blue,alpha].allSatisfy{(0...1).contains($0)}}
}

struct ProofBands:Equatable,Codable {
    static let capacity=8
    static let names=["Small","Medium","Large","Very large"]
    static let defaults=ProofBands(starts:[1,2.5,5,10],colors:[0x240748,0x5530bd,0xe940af,0xfff0eb].map{
        NSColor(srgbRed:CGFloat($0>>16)/255,green:CGFloat(($0>>8)&255)/255,blue:CGFloat($0&255)/255,alpha:0.75)
    })!
    static func defaults(for metric:ProofOverlayMetric)->ProofBands {
        switch metric {
        case .difference:return ProofBands(starts:[0.5,1,2,5],colors:defaults.colors)!
        case .roundTrip:return ProofBands(starts:[1,2,3,6],colors:defaults.colors)!
        default:return defaults
        }
    }
    let starts:[Double],colors:[NSColor]
    init?(starts:[Double],colors:[NSColor]) {
        guard (1...Self.capacity).contains(starts.count),colors.count==starts.count,
              starts.allSatisfy({$0.isFinite && $0>=0}),zip(starts,starts.dropFirst()).allSatisfy(<) else{return nil}
        let rgb=colors.compactMap{$0.usingColorSpace(.sRGB)}
        guard rgb.count==starts.count else{return nil}
        self.starts=starts;self.colors=rgb
    }
    private enum Keys:CodingKey {case starts,colors}
    init(from decoder:Decoder)throws {
        let c=try decoder.container(keyedBy:Keys.self)
        let starts=try c.decode([Double].self,forKey:.starts),colors=try c.decode([ProofTint].self,forKey:.colors)
        guard colors.allSatisfy(\.valid),let bands=ProofBands(starts:starts,colors:colors.map(\.color)) else{
            throw WorkError("Invalid saved color bands.")
        }
        self=bands
    }
    func encode(to encoder:Encoder)throws {
        var c=encoder.container(keyedBy:Keys.self)
        try c.encode(starts,forKey:.starts);try c.encode(colors.map(ProofTint.init),forKey:.colors)
    }
    func band(for shift:Float)->Int? {
        starts.lastIndex { Double(shift) >= $0 }
    }
    // Preserve the strict Float cutoff used by saved numeric masks
    func boundaries(inclusive:Bool)->[Double] {
        inclusive ? starts:starts.map{Double(Float($0).nextUp)}
    }
    func inserting(_ cutoff:Double)->ProofBands {
        if starts.contains(cutoff) {return self}
        let i=starts.firstIndex(where:{$0>cutoff}) ?? starts.count
        var values=starts,tints=colors
        values.insert(cutoff,at:i)
        tints.insert(colors[min(i,colors.count-1)],at:i)
        if values.count>Self.capacity {
            let drop=i==0 ? values.count-1:0
            values.remove(at:drop);tints.remove(at:drop)
        }
        return ProofBands(starts:values,colors:tints)!
    }
    func name(at index:Int)->String {
        starts.count == Self.names.count ? Self.names[index] : "Band \(index+1)"
    }
    static func load(from defaults:UserDefaults = appPreferences,key:String="ProofHighlightBands")->ProofBands {
        guard let saved=defaults.dictionary(forKey:key),let starts=saved["starts"] as? [Double],
              let stored=saved["sRGB"] as? [[Double]],stored.count==starts.count,
              stored.allSatisfy({(3...4).contains($0.count) && $0.allSatisfy{(0...1).contains($0)}}) else{return Self.defaults}
        let colors=stored.map{NSColor(srgbRed:$0[0],green:$0[1],blue:$0[2],alpha:$0.count==4 ? $0[3]:1)}
        return ProofBands(starts:starts,colors:colors) ?? Self.defaults
    }
    func save(to defaults:UserDefaults = appPreferences,key:String="ProofHighlightBands") {
        defaults.set(["starts":starts,"sRGB":colors.map{[$0.redComponent,$0.greenComponent,$0.blueComponent,$0.alphaComponent]}] as [String:Any],forKey:key)
    }
    func takingStarts(from other:ProofBands,linkedEdit:Bool=false)->ProofBands {
        var adjusted=colors
        if other.starts.count != colors.count {
            // Thresholds are shared but tints belong to each pane at surviving boundaries
            adjusted=BandScheme(name:"",colors:colors).colors(other.starts.count)
            for (i,value) in other.starts.enumerated() {
                if let previous=starts.firstIndex(of:value) {adjusted[i]=colors[previous]}
                else if linkedEdit && (value<starts[0] || value>starts.last!) {
                    let edge=value<starts[0] ? colors[0]:colors.last!
                    let tint=edge.blended(withFraction:0.5,of:.white) ?? edge
                    adjusted[i]=tint.withAlphaComponent(edge.alphaComponent)
                }
            }
        }
        return ProofBands(starts:other.starts,colors:adjusted) ?? other
    }
}

/// Counts and percentiles use exact shifts because the final histogram bin combines all values ≥ 15
struct ProofShiftDistribution {
    static let limit=15
    static let binsPerUnit=4
    private let ordered:[Float]
    let bins:[Int]
    var total:Int { ordered.count }
    var overflow:Int { bins.last ?? 0 }
    var median:Double? {
        guard total>0 else{return nil}
        return (Double(ordered[(total-1)/2])+Double(ordered[total/2]))/2
    }
    var percentile95:Double? {
        total>0 ? Double(ordered[Int(ceil(0.95*Double(total)))-1]):nil
    }
    init(_ shifts:[Float]) {
        var values=shifts
        if !values.isEmpty {
            let size=vDSP_Length(values.count)
            vDSP_vsort(&values,size,1)
        }
        ordered=values
        let last=Self.limit*Self.binsPerUnit
        var bins=Array(repeating:0,count:last+1)
        for value in values {
            let i=value >= Float(Self.limit) ? last:Int(value*Float(Self.binsPerUnit))
            bins[i]+=1
        }
        self.bins=bins
    }
    func count(atOrAbove cutoff:Double)->Int {
        var lower=0, upper=total
        while lower < upper {
            let mid=lower+(upper-lower)/2
            if Double(ordered[mid]) < cutoff {lower=mid+1} else {upper=mid}
        }
        return total-lower
    }
}

struct ProofHighlightAnalysis {
    let shifts:[Float]
    let distribution:ProofShiftDistribution
    /// A missing gamut check yields nil and a valid all-inside check yields all zeros
    let outside:[UInt8]?
    private let flagged:ProofShiftDistribution?
    init(shifts:[Float],outside:[UInt8]?) {
        self.shifts=shifts
        distribution=ProofShiftDistribution(shifts)
        if let outside,outside.count==shifts.count {
            self.outside=outside
            var selected=[Float]()
            for i in shifts.indices where outside[i]==1 {selected.append(shifts[i])}
            flagged=ProofShiftDistribution(selected)
        } else {
            self.outside=nil
            flagged=nil
        }
    }
    var outsideShare:Double? {
        guard let flagged,!shifts.isEmpty else{return nil}
        return Double(flagged.total)/Double(shifts.count)
    }
    func shares(bands:ProofBands,mode:ProofHighlightMode,inclusive:Bool=true)->[Double] {
        let index=mode == .allShifts ? distribution:flagged
        let counts=bands.boundaries(inclusive:inclusive).map{index?.count(atOrAbove:$0) ?? 0}+[0]
        return zip(counts,counts.dropFirst()).map{Double($0-$1)/Double(max(1,shifts.count))}
    }
    /// Composite in the proof’s display space so editing bands can reuse the clean RGBX image
    func composite(over base:CGImage,bands:ProofBands,mode:ProofHighlightMode,from first:Int,only:Int?,flat:NSColor?,
                   includeTail:Bool=true,treatment:ProofBandTreatment = .magnitude,inclusive:Bool=true)throws->CGImage {
        let w=base.width,h=base.height
        guard shifts.count==w*h,mode == .allShifts || outside?.count==shifts.count else{throw WorkError("The analysis map does not match this proof.")}
        let starts=bands.boundaries(inclusive:inclusive)
        let lower=only ?? first
        let upper=only.map{$0+1} ?? (includeTail ? starts.count:starts.count-1)
        let opacity=bands.colors.map{Float($0.alphaComponent)}
        func classification(_ pixel:Int)->Int? {
            if mode != .allShifts && outside?[pixel] != 1 {return nil}
            if mode == .allFlags {return 0}
            let value=Double(shifts[pixel])
            guard value>=starts[lower],upper==starts.count || value<starts[upper] else{return nil}
            var band=lower
            while band+1<upper && value>=starts[band+1] {band+=1}
            return band
        }
        if treatment == .predicted {
            return try ProofPixels.tintImage(over:base,colors:[NSColor(srgbRed:0.45,green:0.45,blue:0.45,alpha:1)]){pixel in
                classification(pixel)==nil ? (0,opacity[lower]):nil
            }
        }
        if treatment == .outline {
            let selected=shifts.indices.map{classification($0) != nil}
            return try ProofPixels.tintImage(over:base,colors:[flat ?? .systemPink]){i in
                guard let band=classification(i) else{return nil}
                let edge=i<w || i>=w*(h-1) || i%w==0 || i%w==w-1
                return edge || !selected[i-w] || !selected[i+w] || !selected[i-1] || !selected[i+1] ? (0,opacity[band]):nil
            }
        }
        let uniform=flat != nil || mode == .allFlags || treatment == .flat
        let colors=uniform ? [flat ?? .magenta]:bands.colors
        return try ProofPixels.tintImage(over:base,colors:colors){pixel in
            guard let band=classification(pixel) else{return nil}
            if uniform {return (0,mode == .allFlags ? 0.65:opacity[band])}
            return (band,opacity[band])
        }
    }
}

extension ProofPixels {
    static func tintImage(over base:CGImage,colors:[NSColor],paint:(Int)->(Int,Float)?)throws->CGImage {
        let w=base.width,h=base.height
        guard base.bitsPerPixel==32,base.bitsPerComponent==8,base.bytesPerRow==w*4,
              let imageSpace=base.colorSpace,let space=NSColorSpace(cgColorSpace:imageSpace),
              let data=base.dataProvider?.data,(data as Data).count>=w*h*4 else{throw WorkError("The preview has an unsupported pixel format for highlights. Reopen the proof to refresh the preview.")}
        let palette=colors.compactMap{$0.usingColorSpace(space)}.map{color in
            [color.redComponent,color.greenComponent,color.blueComponent].map{Float(min(1,max(0,$0))*255)}
        }
        guard palette.count==colors.count else{throw WorkError("The highlight colors couldn’t be converted to this display. Try a built-in color scheme or check the display profile.")}
        var bytes=Data(data as Data)
        bytes.withUnsafeMutableBytes{(buffer:UnsafeMutableRawBufferPointer) in
            let rgb=buffer.bindMemory(to:UInt8.self)
            // Workers write disjoint ranges and concurrentPerform joins before the pixel buffer is released
            let count=w*h,tile=65536
            DispatchQueue.concurrentPerform(iterations:(count+tile-1)/tile){index in
                let start=index*tile
                for pixel in start..<min(count,start+tile) {
                    guard let (band,strength)=paint(pixel) else{continue}
                    let offset=pixel*4,color=palette[band]
                    for channel in 0..<3 {
                        rgb[offset+channel]=UInt8((Float(rgb[offset+channel])*(1-strength)+color[channel]*strength).rounded())
                    }
                }
            }
        }
        guard let provider=CGDataProvider(data:bytes as CFData),
              let image=CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:base.bytesPerRow,space:imageSpace,bitmapInfo:base.bitmapInfo,provider:provider,decode:nil,shouldInterpolate:base.shouldInterpolate,intent:base.renderingIntent)
        else{throw WorkError("Couldn’t draw highlights on the \(w) × \(h) preview. Reopen the proof and try a built-in color scheme.")}
        return image
    }
}
