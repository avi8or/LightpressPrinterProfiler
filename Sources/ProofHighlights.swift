import AppKit

enum ProofHighlightMode:Int,CaseIterable {
    case outsideGamut,allShifts,allFlags
    var title:String {
        switch self {
        case .outsideGamut:return "Outside profile gamut"
        case .allShifts:return "All predicted shifts"
        case .allFlags:return "Show all gamut flags"
        }
    }
}

struct ProofBands:Equatable {
    static let names=["Small","Medium","Large","Very large"]
    static let defaults=ProofBands(starts:[1,2.5,5,10],colors:[
        NSColor(srgbRed:0.73,green:0.88,blue:1,alpha:1),
        NSColor(srgbRed:0.25,green:0.59,blue:0.93,alpha:1),
        NSColor(srgbRed:1,green:0.68,blue:0.12,alpha:1),
        NSColor(srgbRed:0.92,green:0.26,blue:0.12,alpha:1)])!
    let starts:[Double],colors:[NSColor]
    init?(starts:[Double],colors:[NSColor]) {
        guard starts.count==Self.names.count,colors.count==starts.count,
              starts.allSatisfy({$0.isFinite && $0>=0}),zip(starts,starts.dropFirst()).allSatisfy(<) else{return nil}
        let rgb=colors.compactMap{$0.usingColorSpace(.sRGB)?.withAlphaComponent(1)}
        guard rgb.count==starts.count else{return nil}
        self.starts=starts;self.colors=rgb
    }
    func band(for shift:Float)->Int? {
        let distance=Double(shift)
        if distance>=starts[3]{return 3}
        if distance>=starts[2]{return 2}
        if distance>=starts[1]{return 1}
        return distance>=starts[0] ? 0:nil
    }
    private static let key="ProofHighlightBands"
    static func load(from defaults:UserDefaults = appPreferences)->ProofBands {
        guard let saved=defaults.dictionary(forKey:key),let starts=saved["starts"] as? [Double],
              let stored=saved["sRGB"] as? [[Double]],stored.count==names.count,
              stored.allSatisfy({$0.count==3 && $0.allSatisfy{(0...1).contains($0)}}) else{return Self.defaults}
        let colors=stored.map{NSColor(srgbRed:$0[0],green:$0[1],blue:$0[2],alpha:1)}
        return ProofBands(starts:starts,colors:colors) ?? Self.defaults
    }
    func save(to defaults:UserDefaults = appPreferences) {
        defaults.set(["starts":starts,"sRGB":colors.map{[$0.redComponent,$0.greenComponent,$0.blueComponent]}] as [String:Any],forKey:Self.key)
    }
}

struct ProofHighlightAnalysis {
    let shifts:[Float]
    /// Nil means this profile could not supply a gamut check. A successful all-zero map is meaningful.
    let outside:[UInt8]?
    var outsideShare:Double? {
        guard let outside,!outside.isEmpty else{return nil}
        return Double(outside.reduce(0){$0+Int($1)})/Double(outside.count)
    }
    func shares(bands:ProofBands,mode:ProofHighlightMode)->[Double] {
        var counts=Array(repeating:0,count:ProofBands.names.count)
        for pixel in shifts.indices {
            if mode != .allShifts && outside?[pixel] != 1 {continue}
            if let band=bands.band(for:shifts[pixel]){counts[band]+=1}
        }
        return counts.map{Double($0)/Double(max(1,shifts.count))}
    }
    /// The paint is in display space, over an already-rendered RGBX proof. Changes to a band never enter ColorSync.
    func composite(over base:CGImage,bands:ProofBands,mode:ProofHighlightMode,from first:Int,only:Int?,flat:NSColor?)throws->CGImage {
        let w=base.width,h=base.height
        guard shifts.count==w*h,mode == .allShifts || outside?.count==shifts.count else{throw WorkError("The highlight map does not match this proof.")}
        let colors=flat != nil || mode == .allFlags ? [flat ?? .magenta]:bands.colors
        return try ProofPixels.tintImage(over:base,colors:colors){pixel in
            if mode != .allShifts && outside?[pixel] != 1 {return nil}
            if mode == .allFlags {return (0,0.65)}
            guard let band=bands.band(for:shifts[pixel]),only.map({$0==band}) ?? (band>=first) else{return nil}
            if flat != nil {return (0,0.65)}
            let lower=bands.starts[band],width=band<3 ? bands.starts[band+1]-lower:max(1,lower-bands.starts[2])
            let fraction=min(1,(Double(shifts[pixel])-lower)/width)
            return (band,Float(0.22+0.12*(Double(band)+fraction)))
        }
    }
}

extension ProofPixels {
    static func tintImage(over base:CGImage,colors:[NSColor],paint:(Int)->(Int,Float)?)throws->CGImage {
        let w=base.width,h=base.height
        guard base.bitsPerPixel==32,base.bitsPerComponent==8,base.bytesPerRow==w*4,
              let imageSpace=base.colorSpace,let space=NSColorSpace(cgColorSpace:imageSpace),
              let data=base.dataProvider?.data,(data as Data).count>=w*h*4 else{throw WorkError("Cannot read the display proof.")}
        let palette=colors.compactMap{$0.usingColorSpace(space)}.map{color in
            [color.redComponent,color.greenComponent,color.blueComponent].map{Float(min(1,max(0,$0))*255)}
        }
        guard palette.count==colors.count else{throw WorkError("The highlight colors could not be converted to this display.")}
        var bytes=Data(data as Data)
        bytes.withUnsafeMutableBytes{(buffer:UnsafeMutableRawBufferPointer) in
            let rgb=buffer.bindMemory(to:UInt8.self)
            for pixel in 0..<w*h {
                guard let (band,strength)=paint(pixel) else{continue}
                let offset=pixel*4,color=palette[band]
                for channel in 0..<3 {
                    rgb[offset+channel]=UInt8((Float(rgb[offset+channel])*(1-strength)+color[channel]*strength).rounded())
                }
            }
        }
        guard let provider=CGDataProvider(data:bytes as CFData),
              let image=CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:base.bytesPerRow,space:imageSpace,bitmapInfo:base.bitmapInfo,provider:provider,decode:nil,shouldInterpolate:base.shouldInterpolate,intent:base.renderingIntent)
        else{throw WorkError("Cannot draw the highlights.")}
        return image
    }
}
