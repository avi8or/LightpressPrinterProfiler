import AppKit
import ColorSync
import ImageIO

enum ProofIntent:String,Codable,CaseIterable {
    case perceptual = "Perceptual"
    case relative = "Relative colorimetric"
    var perceptual:Bool { self == .perceptual }
    var colorSync:Unmanaged<CFString> { perceptual ? kColorSyncRenderingIntentPerceptual : kColorSyncRenderingIntentRelative }
}

struct ProofPoint:Codable,Hashable { let x:Int,y:Int }

/// Pixel coordinates always refer to the upright original, from the top left.
struct ProofCrop:Codable,Equatable {
    let x:Int,y:Int,width:Int,height:Int
    func fits(_ w:Int,_ h:Int)->Bool {
        x>=0 && y>=0 && x<=w && y<=h && width>0 && height>0 && width<=w-x && height<=h-y
    }
    func contains(_ point:ProofPoint)->Bool {
        point.x>=x && point.y>=y && point.x-x<width && point.y-y<height
    }
    /// The pixel at a place in this part of the image, each axis from 0 to 1. A place outside is taken at the nearest edge.
    func point(at place:NSPoint)->ProofPoint {
        ProofPoint(x:x+max(0,min(width-1,Int(floor(place.x*CGFloat(width))))),y:y+max(0,min(height-1,Int(floor(place.y*CGFloat(height))))))
    }
}
/// A line or a rectangle marked on the original, reduced to pixels. A line gives `count` places evenly spaced from
/// one end to the other, both ends included; an area gives the centres of a `count` × `count` grid of equal cells.
struct ProofMark:Codable,Equatable {
    enum Kind:String,Codable,CaseIterable {
        case line="Line",area="Area"
        var counts:ClosedRange<Int> {self == .line ? 2...100_000:2...316}
        var usual:Int {self == .line ? 8:3}
    }
    let kind:Kind
    var from:ProofPoint,to:ProofPoint,count:Int
    /// How many of its last places have been taken out. Places are counted from the mark's start, so one that is
    /// removed takes those after it with it. Optional so that marks recorded before this still load.
    var omitted:Int?
    // Positions are relative to the drawing, so an exclusion follows a translated line or area.
    var excluded:Set<Int>?
    /// In order along the line, or row by row from the top left; a pixel reached twice is listed once.
    var points:[ProofPoint] {
        let visible=places.dropLast(max(0,omitted ?? 0))
        guard let excluded else{return Array(visible)}
        return visible.enumerated().compactMap{excluded.contains($0.offset) ? nil:$0.element}
    }
    mutating func remove(_ point:ProofPoint) {
        if let index=places.firstIndex(of:point){excluded=excluded ?? [];excluded?.insert(index)}
    }
    private var places:[ProofPoint] {
        let dx=to.x-from.x,dy=to.y-from.y
        guard kind.counts.contains(count) else{return []}
        var result=[ProofPoint](),seen=Set<ProofPoint>()
        func add(_ x:Int,_ y:Int){let point=ProofPoint(x:x,y:y);if seen.insert(point).inserted {result.append(point)}}
        switch kind {
        case .line:
            for step in 0..<count {
                let along=Double(step)/Double(max(1,count-1))
                add(from.x+Int((Double(dx)*along).rounded()),from.y+Int((Double(dy)*along).rounded()))
            }
        case .area:
            let left=min(from.x,to.x),top=min(from.y,to.y),width=abs(dx)+1,height=abs(dy)+1
            for row in 0..<count {for column in 0..<count {add(left+(2*column+1)*width/(2*count),top+(2*row+1)*height/(2*count))}}
        }
        return result
    }
}

struct ProofSide:Codable,Equatable {
    let file:UUID,digest:String
    var intent:ProofIntent,printID=""
}
struct ProofOptions:Codable,Equatable {
    var compensation:Bool,simulatePaper:Bool
}
struct ProofPair:Codable {
    enum PrintPath:String,Codable,CaseIterable {
        case managed="Tagged artwork in external application"
        case controlled="Controlled device TIFFs through characterization bypass"
    }
    let image:UUID,imageDigest:String,sourceTag:String,sourceProfileDigest:String
    var crop:ProofCrop,a:ProofSide,b:ProofSide
    var compensation:Bool,simulatePaper:Bool
    var bOptions:ProofOptions?
    var cmm="Apple ColorSync"
    var printPreset="",viewingLight="",observation=""
    var printPresetForB:String?
    var printPath:PrintPath?,printCMM:String?,printBPC:Bool?,printBPCForB:Bool?
    var relativePreserved=false
    var points:[ProofPoint]=[]
    // Optional so that pairs recorded before marks existed still load.
    var marks:[ProofMark]?
    /// Every pixel Inspect Transition reads: the pins, then each mark's pixels that are not already listed.
    var samples:[ProofPoint] {Self.orderedSamples(pins:points,marks:marks ?? [])}
    static func orderedSamples(pins:[ProofPoint],marks:[ProofMark])->[ProofPoint] {
        var seen=Set<ProofPoint>(),points=pins.filter{seen.insert($0).inserted}
        for mark in marks {points.append(contentsOf:mark.points.filter{seen.insert($0).inserted})}
        return points
    }
    /// Exclude just this pixel, including where several drawings overlap.
    mutating func remove(_ sample:ProofPoint) {
        points.removeAll{$0==sample}
        marks=marks?.compactMap{mark in
            var cut=mark;cut.remove(sample)
            return cut.points.isEmpty ? nil:cut
        }
        if marks?.isEmpty==true {marks=nil}
    }
    /// Proofs another part of the original. Prints recorded for the old part are cleared, and so is every pin
    /// outside the new one and every mark with an end outside it.
    mutating func recrop(_ area:ProofCrop) {
        guard area != crop else{return}
        clearPrints();crop=area;points=points.filter(area.contains)
        marks=marks?.filter{area.contains($0.from) && area.contains($0.to)}
        if marks?.isEmpty==true {marks=nil}
    }
    var presentation=ProofPresentation()
    var aOptions:ProofOptions {
        get{ProofOptions(compensation:compensation,simulatePaper:simulatePaper)}
        set{compensation=newValue.compensation;simulatePaper=newValue.simulatePaper}
    }
    func options(forSide index:Int)->ProofOptions {
        index==0 ? aOptions:(bOptions ?? aOptions)
    }
    func recordedPrintBPC(forSide index:Int)->Bool? {
        if index==0{return printBPC}
        // Earlier pairs recorded one shared print BPC. Independent sides need their own observation.
        return printBPCForB ?? (bOptions==nil ? printBPC:nil)
    }
    /// The same experiment with its two sides exchanged, each keeping its own settings and print.
    var mirrored:ProofPair {
        var other=self
        other.a=b;other.b=a
        if let printPresetForB {other.printPreset=printPresetForB;other.printPresetForB=printPreset}
        // A pair with one shared set of settings stays that way; it has nothing of its own per side to exchange.
        if bOptions != nil || printBPCForB != nil {
            let first=aOptions,second=options(forSide:1),printedA=printBPC,printedB=recordedPrintBPC(forSide:1)
            other.aOptions=second;other.bOptions=first;other.printBPC=printedB;other.printBPCForB=printedA
        }
        return other
    }
    var isolatesIntent:Bool {
        a.digest==b.digest && a.intent != b.intent && compensation==options(forSide:1).compensation
    }
    // Constructing a changed experiment clears physical observations that belonged to its predecessor.
    mutating func clearPrints() {
        a.printID="";b.printID="";observation="";relativePreserved=false;printPath=nil;printCMM=nil;printBPC=nil;printBPCForB=nil
    }
    var observedRecovery:Bool {
        isolatesIntent && relativePreserved && printPath != nil &&
        printBPC==compensation && recordedPrintBPC(forSide:1)==options(forSide:1).compensation &&
        [a.printID,b.printID,viewingLight,printPreset,observation,printCMM ?? ""].allSatisfy{!$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty} &&
        a.printID.trimmingCharacters(in:.whitespacesAndNewlines) != b.printID.trimmingCharacters(in:.whitespacesAndNewlines)
    }
}

struct UntaggedProofRGB:LocalizedError {
    var errorDescription:String? {"This RGB file has no declared source color space. Its channel values can be sampled. Printing a reproducible proof requires a tagged source."}
}
struct OriginalProofImage {
    let image:CGImage,taggedProfile:WorkICC,space:CGColorSpace
    let orientation:Int,width:Int,height:Int,sourceName:String,assignedSRGB:Bool
    var source:ColorSyncProfile{taggedProfile.profile}
    var profileDigest:String{taggedProfile.digest}
    var channels:Int{taggedProfile.channels}
    var full:ProofCrop{ProofCrop(x:0,y:0,width:width,height:height)}
    init(_ url:URL,assumeSRGB:Bool=false)throws {
        let refused=WorkError("Choose an image with a declared RGB, gray or CMYK color space. For JPEG, embed its source ICC profile.")
        guard let reader=CGImageSourceCreateWithURL(url as CFURL,nil),
              let metadata=CGImageSourceCopyPropertiesAtIndex(reader,CGImageSourceGetPrimaryImageIndex(reader),nil) as? [String:Any],
              let image=CGImageSourceCreateImageAtIndex(reader,CGImageSourceGetPrimaryImageIndex(reader),[kCGImageSourceShouldCache:false] as CFDictionary),
              let tagged=image.colorSpace,let space=tagged.model == .indexed ? tagged.baseColorSpace:tagged,
              [.rgb,.monochrome,.cmyk].contains(space.model),let decoded=space.copyICCData() else {throw refused}
        let declared=try ProofSourceColor.profile(in:url,reader:reader,decoded:decoded as Data,metadata:metadata)
        let data:Data
        if let declared{data=declared;assignedSRGB=false}
        else{
            guard space.model == .rgb else{throw refused}
            guard assumeSRGB,let assigned=CGColorSpace(name:CGColorSpace.sRGB)?.copyICCData() else{throw UntaggedProofRGB()}
            data=assigned as Data;assignedSRGB=true
        }
        taggedProfile=try WorkICC(data:data,fallbackName:metadata[kCGImagePropertyProfileName as String] as? String ?? "RGB")
        sourceName=assignedSRGB ? "Untagged RGB · sRGB assigned for preview":taggedProfile.name
        if data==decoded as Data {self.image=image;self.space=space}
        else {
            guard let embedded=CGColorSpace(iccData:data as CFData),embedded.model==space.model,
                  let tagged=image.copy(colorSpace:embedded) else{throw refused}
            self.image=tagged;self.space=embedded
        }
        guard taggedProfile.channels==space.numberOfComponents else{throw refused}
        orientation=metadata[kCGImagePropertyOrientation as String] as? Int ?? 1
        guard (1...8).contains(orientation) else{throw WorkError("Unknown image orientation.")}
        width=orientation>=5 ? image.height:image.width;height=orientation>=5 ? image.width:image.height
    }
    /// Where upright pixel (x, y) lies in a stored raster of `width` × `height` that carries this EXIF orientation.
    static func raw(_ x:Int,_ y:Int,orientation:Int,width:Int,height:Int)->(x:Int,y:Int) {
        let w=width-1,h=height-1
        switch orientation {
        case 2:return(w-x,y)
        case 3:return(w-x,h-y)
        case 4:return(x,h-y)
        case 5:return(y,x)
        case 6:return(y,h-x)
        case 7:return(w-y,h-x)
        case 8:return(w-y,x)
        default:return(x,y)
        }
    }
    private func rawPoint(_ x:Int,_ y:Int)->(x:Int,y:Int) {Self.raw(x,y,orientation:orientation,width:image.width,height:image.height)}
    /// The stored pixels an upright crop covers.
    func rawRect(_ area:ProofCrop)->CGRect {
        let p=rawPoint(area.x,area.y),q=rawPoint(area.x+area.width-1,area.y+area.height-1)
        return CGRect(x:min(p.x,q.x),y:min(p.y,q.y),width:abs(p.x-q.x)+1,height:abs(p.y-q.y)+1)
    }
    /// Read only the requested region in the original's own channels, preserving source-space precision and
    /// compositing transparency on white.
    func values(_ area:ProofCrop)throws->[Float] {
        guard area.fits(width,height) else{throw WorkError("The crop falls outside the tagged original.")}
        let rect=rawRect(area),x0=Int(rect.minX),y0=Int(rect.minY),w=Int(rect.width),h=Int(rect.height),n=channels
        guard let part=image.cropping(to:rect) else{throw WorkError("Cannot read the selected source pixels.")}
        // RGB is decoded with an alpha slot, as transparency needs; gray and CMYK contexts take none.
        let stride=n==3 ? 4:n,info=CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue | (n==3 ? CGImageAlphaInfo.premultipliedLast:CGImageAlphaInfo.none).rawValue
        var decoded=[Float](repeating:n==4 ? 0:1,count:w*h*stride)
        try decoded.withUnsafeMutableBytes{buffer in
            guard let ctx=CGContext(data:buffer.baseAddress,width:w,height:h,bitsPerComponent:32,bytesPerRow:w*stride*4,space:space,bitmapInfo:info) else {
                throw WorkError("The source profile does not support floating-point decoding.")
            }
            ctx.interpolationQuality = .none;ctx.draw(part,in:CGRect(x:0,y:0,width:w,height:h))
        }
        var result=[Float]();result.reserveCapacity(area.width*area.height*n)
        for y in area.y..<area.y+area.height { for x in area.x..<area.x+area.width {
            let p=rawPoint(x,y),i=((p.y-y0)*w+p.x-x0)*stride
            result.append(contentsOf:decoded[i..<i+n])
        }}
        guard result.allSatisfy(\.isFinite) else{throw WorkError("The original contains a nonfinite color component.")}
        return result
    }
    func relativeLab(at point:ProofPoint,through transform:ColorSyncTransform)throws->Lab {
        let sample=try values(ProofCrop(x:point.x,y:point.y,width:1,height:1))
        var out=[Float](repeating:0,count:3)
        guard ColorSyncTransformConvert(transform,1,1,&out,kColorSync32BitFloat,0,12,sample,kColorSync32BitFloat,0,sample.count*4,nil) else{throw WorkError("Cannot measure the source pixel.")}
        return ProofPixels.labValue(out,0)
    }
    func sourceLabs(_ values:[Float])throws->[Lab] {
        try taggedProfile.predict(values,absolute:true)
    }
}

struct ProofDeviceTransform {
    let transform:ColorSyncTransform,channels:Int
    init(source:WorkICC,printer:WorkICC,intent:ProofIntent,bpc:Bool)throws {
        guard printer.space=="RGB " else{throw WorkError("The controlled device-RGB path requires an RGB printer profile.")}
        let steps=[step(source.profile,kColorSyncTransformDeviceToPCS,intent.colorSync,bpc),step(printer.profile,kColorSyncTransformPCSToDevice,intent.colorSync,bpc)]
        guard let t=ColorSyncTransformCreate(steps as CFArray,nil)?.takeRetainedValue() else{throw WorkError("ColorSync cannot construct this source-to-device transform.")}
        transform=t;channels=source.channels
    }
    private func convert(_ source:[Float])throws->[Float] {
        guard channels>0,!source.isEmpty,source.count.isMultiple(of:channels) else{throw WorkError("Choose at least one sample.")}
        let pixels=source.count/channels
        var values=[Float](repeating:0,count:pixels*3)
        guard ColorSyncTransformConvert(transform,pixels,1,&values,kColorSync32BitFloat,0,values.count*4,source,kColorSync32BitFloat,0,source.count*4,nil),
              values.allSatisfy(\.isFinite) else{throw WorkError("ColorSync could not evaluate the original samples.")}
        return values
    }
    func recipes(_ source:[Float])throws->[UInt16] {
        try convert(source).map{UInt16((min(1,max(0,Double($0)))*65535).rounded())}
    }
}

enum ProofNeighborhood {
    static func neighbors(of recipes:[[Double]])->[[Double]] {
        let normalized=recipes.filter{$0.count==3 && $0.allSatisfy(\.isFinite)}.map{$0.map{(min(1,max(0,$0))*65535).rounded()/65535}}
        var seen=Set(normalized),result=[[Double]]()
        for rgb in normalized {
            for channel in 0..<3 { for delta in [-1.0/64,1.0/64] {
                var neighbor=rgb
                neighbor[channel]=(min(1,max(0,rgb[channel]+delta))*65535).rounded()/65535
                if seen.insert(neighbor).inserted{result.append(neighbor)}
            }}
        }
        return result
    }
}
