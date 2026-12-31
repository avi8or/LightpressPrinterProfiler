import AppKit
import ColorSync
import ImageIO
import CoreImage
import CryptoKit

func step(_ profile: ColorSyncProfile,_ tag:Unmanaged<CFString>,_ intent:Unmanaged<CFString>,_ bpc:Bool=false)->[String:Any] {
    [kColorSyncProfile.takeUnretainedValue() as String:profile,
     kColorSyncTransformTag.takeUnretainedValue() as String:tag.takeUnretainedValue(),
     kColorSyncRenderingIntent.takeUnretainedValue() as String:intent.takeUnretainedValue(),
     kColorSyncBlackPointCompensation.takeUnretainedValue() as String:bpc]
}

struct WorkICC {
    let profile: ColorSyncProfile
    let digest:String, name:String, purpose:String, space:String, version:String,pcs:String
    let training:Data?,mediaWhite:Lab?
    let tags:[(signature:String,size:Int)]
    var channels:Int { ["RGB ":3,"CMY ":3,"CMYK":4,"GRAY":1][space] ?? 0 }
    static func neutral(space:String,step:Float)->[Float] {
        switch space {
        case "RGB ":return [step,step,step]
        case "CMY ":return [1-step,1-step,1-step]
        case "CMYK":return [0,0,0,1-step]
        case "GRAY":return [step]
        default:return []
        }
    }
    init(_ url:URL)throws {
        try self.init(data:Data(contentsOf:url,options:.mappedIfSafe),fallbackName:url.lastPathComponent)
    }
    init(data:Data,fallbackName:String)throws {
        func sig(_ offset:Int)->String {String(decoding:data[offset..<offset+4],as:UTF8.self)}
        guard data.count>=132 else{throw WorkError("“\(fallbackName)” contains only \(data.count) bytes. The ICC header and tag count need 132 bytes. Copy the complete profile again.")}
        guard sig(36)=="acsp" else{throw WorkError("“\(fallbackName)” has no ICC signature. Choose an ICC profile or export it again from the original app.")}
        guard let p=ColorSyncProfileCreate(data as CFData,nil)?.takeRetainedValue() else{
            throw WorkError("ColorSync couldn’t open “\(fallbackName)”. Check the profile in ColorSync Utility or export it again.")
        }
        digest=SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
        profile=p
        name=ColorSyncProfileCopyDescriptionString(p)?.takeRetainedValue() as String? ?? fallbackName
        space=sig(16)
        pcs=sig(20)
        purpose=["prtr":"Printer output","mntr":"Display / RGB reference","scnr":"Input","abst":"Abstract","link":"Device link","spac":"Color space","nmcl":"Named colors"][sig(12)] ?? sig(12)
        version="\(data[8]).\(data[9]>>4)"
        func word(_ i:Int)->Int { data[i..<i+4].reduce(0){$0*256+Int($1)} }
        var embedded:Range<Int>?,white:Lab?,listed=[(signature:String,size:Int)]()
        let count=word(128)
        guard count <= (data.count-132)/12 else {throw WorkError("“\(fallbackName)” declares \(count) ICC tags, but the file is too short to list them. Copy the complete profile again.")}
        for i in 0..<count {
            let t=132+i*12
            let offset=word(t+4), size=word(t+8)
            listed.append((sig(t),size))
            if sig(t)=="wtpt",size>=20,offset+20<=data.count,sig(offset)=="XYZ " {
                let xyz=(0..<3).map{Double(Int32(truncatingIfNeeded:word(offset+8+$0*4)))/65536}
                if xyz[1]>0 {white=labFromXYZ(xyz[0],xyz[1],xyz[2])}
            }
            guard sig(t)=="targ" else {continue}
            if size>8,offset+size<=data.count,sig(offset)=="text" {embedded=offset+8..<offset+size}
        }
        // A damaged tag table can repeat a large tag many times, so copy only the one in use
        training=embedded.map{range in
            var end=range.upperBound
            while end>range.lowerBound,data[end-1]==0 {end -= 1}
            return data.subdata(in:range.lowerBound..<end)
        }
        mediaWhite=white;tags=listed
    }
    func predict(_ values:[Float], absolute:Bool=false)throws->[Lab] {
        let usesLab=pcs=="Lab "
        let destination=usesLab ? kColorSyncGenericLabProfile:kColorSyncGenericXYZProfile
        guard channels>0,values.count.isMultiple(of:channels),!values.isEmpty,values.allSatisfy(\.isFinite),
              let target=ColorSyncProfileCreateWithName(destination!.takeUnretainedValue())?.takeRetainedValue() else {throw WorkError("Lightpress can’t convert device values to Lab for “\(name)”. Check that the readings match the profile’s channel count.")}
        let intent=absolute ? kColorSyncRenderingIntentAbsolute:kColorSyncRenderingIntentRelative
        let steps=[step(profile,kColorSyncTransformDeviceToPCS,intent!),step(target,kColorSyncTransformPCSToDevice,intent!)]
        guard let transform=ColorSyncTransformCreate(steps as CFArray,nil)?.takeRetainedValue() else {throw WorkError("ColorSync couldn’t create a Lab transform for “\(name)”. Check the ICC profile in ColorSync Utility or choose another printer profile.")}
        let n=values.count/channels
        var out=[Float](repeating:.nan,count:n*3)
        guard ColorSyncTransformConvert(transform,n,1,&out,kColorSync32BitFloat,0,n*12,values,kColorSync32BitFloat,0,values.count*4,nil),
              out.allSatisfy(\.isFinite) else {throw WorkError("ColorSync couldn’t predict Lab values with “\(name)”. Check the device values and the profile in ColorSync Utility.")}
        // Native Lab and XYZ converted to generic Lab can differ by half a unit on each chromatic axis
        return stride(from:0,to:out.count,by:3).map { i in
            let x=Double(out[i]),y=Double(out[i+1]),z=Double(out[i+2])
            return usesLab ? Lab(l:x*100,a:y*255-128,b:z*255-128):labFromXYZ(x,y,z)
        }
    }
}

struct GamutSamples {
    let digest:String
    let grid:[Lab], ramp:[Lab], side:Int, channels:Int
    init(_ icc:WorkICC,absolute:Bool=false)throws {
        digest=icc.digest
        channels=icc.channels;side=channels==4 ? 8:17
        guard channels>0 else {throw WorkError("No sampled gamut for \(icc.space).")}
        var values:[Float]=[]
        for index in 0..<Int(pow(Double(side),Double(channels))) {
            var digits=index
            for _ in 0..<channels {values.append(Float(digits%side)/Float(side-1));digits/=side}
        }
        grid=try icc.predict(values,absolute:absolute)
        let neutral=(0...32).flatMap{WorkICC.neutral(space:icc.space,step:Float($0)/32)}
        ramp=try icc.predict(neutral,absolute:absolute)
    }
    func slice(_ l:Double)->[NSPoint] {
        slices(startingAt:l,count:1)[0]
    }
    // Intersect each grid edge only with the L* slices it crosses to avoid rescanning the grid
    func slices(startingAt first:Double,count:Int)->[[NSPoint]] {
        var points=[[NSPoint]](repeating:[],count:count),jump=1
        for _ in 0..<channels {
            for i in grid.indices where (i/jump)%side<side-1 {
                let p=grid[i],q=grid[i+jump]
                let low=min(p.l,q.l),high=max(p.l,q.l)
                guard low<=first+Double(count-1),high>=first,high-low>1e-8 else{continue}
                let start=Int(ceil(max(0,low-first)))
                let end=Int(min(Double(count-1),high-first))
                guard start<=end else{continue}
                for index in start...end {
                    let f=(first+Double(index)-p.l)/(q.l-p.l)
                    points[index].append(NSPoint(x:p.a+f*(q.a-p.a),y:p.b+f*(q.b-p.b)))
                }
            }
            jump*=side
        }
        return points.map(Self.outline)
    }
    private static func outline(_ pts:[NSPoint])->[NSPoint] {
        let sorted=pts.sorted{$0.x==$1.x ? $0.y<$1.y : $0.x<$1.x}.reduce(into:[NSPoint]()){ if $0.last != $1 {$0.append($1)} }
        guard sorted.count>2 else{return sorted}
        func half(_ points:[NSPoint])->[NSPoint] {
            var h:[NSPoint]=[]
            for p in points {
                while h.count>=2 {
                    let a=h[h.count-2],b=h[h.count-1]
                    if (b.x-a.x)*(p.y-a.y)-(b.y-a.y)*(p.x-a.x)>0 {break}
                    h.removeLast()
                }
                h.append(p)
            }
            return Array(h.dropLast())
        }
        return half(sorted)+half(sorted.reversed())
    }
}

struct ProfileCheck {
    struct Row {
        let index:Int, measured:Lab, predicted:Lab, error:Double, variation:Double?
    }
    let rows:[Row],median:Double,p95:Double
    init(_ icc:WorkICC, table:WorkTable, mapping:ColumnMap,precision:PatchPrecision=PatchPrecision(),basis:ProfileBasis = .standard,includeRepeats:Bool=false,cancellation:Progress?=nil)throws {
        if cancellation?.isCancelled==true {throw CancellationError()}
        try table.require(basis)
        let model=mapping.printerSpace(in:table)
        guard icc.channels==mapping.device.count,model==nil || model==icc.space.trimmingCharacters(in:.whitespaces) else {throw WorkError("The profile and readings use different color channels. Choose readings that match the profile.")}
        let samples=try mapping.samples(table)
        guard !samples.isEmpty else {throw WorkError("This table has no patch readings to compare with “\(icc.name)”. Choose a populated measurement table.")}
        let devices=samples.map{$0.rgb.map(precision.delivered)}
        let prediction=try icc.predict(devices.flatMap{$0.map(Float.init)},absolute:true)
        if cancellation?.isCancelled==true {throw CancellationError()}
        let repeats=includeRepeats ? try RepeatDifference.variations(samples,precision:precision,cancelled:{cancellation?.isCancelled==true}):nil
        rows=try samples.indices.map { i -> Row in
            let delta=workDE00(samples[i].lab,prediction[i])
            guard delta.isFinite else{throw ColumnMap.invalidColor(row:i)}
            return Row(index:i,measured:samples[i].lab,predicted:prediction[i],error:delta,variation:repeats?[i])
        }.sorted{ $0.error==$1.error ? $0.index<$1.index : $0.error>$1.error }
        let errors=rows.reversed().map(\.error)
        median=(errors[(errors.count-1)/2]+errors[errors.count/2])/2
        p95=errors[Int(ceil(0.95*Double(errors.count)))-1]
    }
}

struct ProofLabTransform {
    let transform:ColorSyncTransform
    let nativeLab:Bool
    func normalize(_ triples:inout [Float])throws {
        guard triples.count.isMultiple(of:3),triples.allSatisfy(\.isFinite) else{throw WorkError("ColorSync returned invalid proof colors. Check the source and profile.")}
        guard nativeLab else{return}
        // ColorSync centers native Lab PCS at 128/255 and XYZ converted to generic Lab at 0.5
        let offset:Float=0.5/255
        for i in stride(from:0,to:triples.count,by:3){triples[i+1]-=offset;triples[i+2]-=offset}
    }
}

struct ProofPixels {
    /// Use the original for native samples because preview scaling and alpha compositing can change pixel values
    let artwork:OriginalProofImage
    let width:Int,height:Int,bytes:[UInt8],source:ColorSyncProfile
    let sourceName:String,channels:Int,assignedSRGB:Bool
    init(_ url:URL,crop:ProofCrop?=nil,assumeSRGB:Bool=false)throws {
        let original=try OriginalProofImage(url,assumeSRGB:assumeSRGB),n=original.channels,stride=n==3 ? 4:n
        artwork=original
        source=original.source;sourceName=original.sourceName;channels=n;assignedSRGB=original.assignedSRGB
        let info=(n==3 ? CGImageAlphaInfo.noneSkipLast:CGImageAlphaInfo.none).rawValue,white:UInt8=n==4 ? 0:255
        func decode(_ image:CGImage,width w:Int,height h:Int)throws->[UInt8] {
            var pixels=[UInt8](repeating:white,count:w*h*stride)
            try pixels.withUnsafeMutableBytes { buf in
                guard let ctx=CGContext(data:buf.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*stride,space:original.space,bitmapInfo:info) else {throw WorkError("Couldn’t decode “\(url.lastPathComponent)” for preview. Export a TIFF copy with the original color profile embedded.")}
                ctx.interpolationQuality = .high;ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
            }
            return pixels
        }
        // ImageIO can return an sRGB thumbnail for CMYK artwork, introducing an RGB round trip.
        // It also applies a PNG's gAMA to the thumbnail, while an assigned sRGB source keeps the stored values
        var thumbnail:CGImage?
        if crop==nil {
            guard let src=CGImageSourceCreateWithURL(url as CFURL,nil),
                  let made=CGImageSourceCreateThumbnailAtIndex(src,CGImageSourceGetPrimaryImageIndex(src),[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:1600] as CFDictionary) else{throw WorkError("Couldn’t build a preview of “\(url.lastPathComponent)”. Try a complete copy or export a TIFF with the original profile embedded.")}
            thumbnail=made
        }
        if let thumbnail,!original.assignedSRGB,thumbnail.colorSpace?.model==original.space.model {
            width=thumbnail.width;height=thumbnail.height
            bytes=try decode(thumbnail,width:width,height:height)
        }else{
            let crop=crop ?? original.full
            guard crop.fits(original.width,original.height),let part=original.image.cropping(to:original.rawRect(crop)) else{throw WorkError("The proof crop doesn’t fit “\(url.lastPathComponent)” (\(original.width) × \(original.height) pixels). Reopen the original artwork or adjust the crop.")}
            // Preserve gray and CMYK channels by scaling in stored orientation before rotation
            let scale=min(1,1600/CGFloat(max(crop.width,crop.height)))
            let w=Int(ceil(CGFloat(part.width)*scale)),h=Int(ceil(CGFloat(part.height)*scale))
            let stored=try decode(part,width:w,height:h)
            width=original.orientation>=5 ? h:w;height=original.orientation>=5 ? w:h
            var upright=[UInt8](repeating:white,count:width*height*stride)
            for y in 0..<height { for x in 0..<width {
                let p=OriginalProofImage.raw(x,y,orientation:original.orientation,width:w,height:h),from=(p.y*w+p.x)*stride,to=(y*width+x)*stride
                upright[to..<to+stride]=stored[from..<from+stride]
            }}
            bytes=upright
        }
    }
    static let referenceSize=(width:512,height:256)
    static func reference(at url:URL)throws {
        let w=referenceSize.width,h=referenceSize.height,space=CGColorSpace(name:CGColorSpace.sRGB)!
        var bytes=[UInt8](repeating:255,count:w*h*4)
        let colors:[[Double]]=[[1,1,1],[1,0,0],[1,1,0],[0,1,0],[0,1,1],[0,0,1],[1,0,1],[1,0.73,0.58]]
        for y in 0..<h { for x in 0..<w {
            let v=Double(x)/Double(w-1),c=colors[y*colors.count/h]
            for k in 0..<3 {bytes[(y*w+x)*4+k]=UInt8(255*v*c[k])}
        }}
        guard let cg=CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:w*4,space:space,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),provider:CGDataProvider(data:Data(bytes) as CFData)!,decode:nil,shouldInterpolate:true,intent:.defaultIntent),
              let dst=CGImageDestinationCreateWithURL(url as CFURL,"public.tiff" as CFString,1,nil) else {throw WorkError("Couldn’t create the reference ramp TIFF. Check free space and folder access, or open your own artwork.\n\(url.path)")}
        CGImageDestinationAddImage(dst,cg,nil)
        guard CGImageDestinationFinalize(dst) else {throw WorkError("Couldn’t finish writing the tagged reference ramps. Check free space and reopen the proof.\n\(url.path)")}
    }
    private var sourceLayout:(alpha:UInt32,rowBytes:Int) {
        channels==3 ? (kColorSyncAlphaNoneSkipLast.rawValue,width*4):(kColorSyncAlphaNone.rawValue,width*channels)
    }
    func labTransform(printedBy icc:WorkICC?=nil,perceptual:Bool=false,bpc:Bool=false)throws->ProofLabTransform {
        let intent=perceptual ? kColorSyncRenderingIntentPerceptual:kColorSyncRenderingIntentRelative,measure=kColorSyncRenderingIntentRelative
        guard let target=ColorSyncProfileCreateWithName(kColorSyncGenericLabProfile.takeUnretainedValue())?.takeRetainedValue() else {throw WorkError("ColorSync couldn’t load the system Lab profile for proof analysis. Verify the system profiles in ColorSync Utility.")}
        var chain=[step(source,kColorSyncTransformDeviceToPCS,icc==nil ? measure!:intent!,bpc)]
        if let icc {chain += [step(icc.profile,kColorSyncTransformPCSToDevice,intent!,bpc),step(icc.profile,kColorSyncTransformDeviceToPCS,measure!)]}
        chain.append(step(target,kColorSyncTransformPCSToDevice,measure!))
        guard let t=ColorSyncTransformCreate(chain as CFArray,nil)?.takeRetainedValue() else {throw WorkError("This profile doesn’t support the selected proof settings.")}
        return ProofLabTransform(transform:t,nativeLab:(icc ?? artwork.taggedProfile).pcs=="Lab ")
    }
    func lab(at pixel:Int,through transform:ProofLabTransform)throws->Lab {
        let stride=sourceLayout.rowBytes/width
        guard (0..<width*height).contains(pixel) else{throw WorkError("That point is outside the preview.")}
        var out=[Float](repeating:.nan,count:3)
        let converted=bytes.withUnsafeBytes { input in
            ColorSyncTransformConvert(transform.transform,1,1,&out,kColorSync32BitFloat,0,12,input.baseAddress!.advanced(by:pixel*stride),kColorSync8BitInteger,sourceLayout.alpha,stride,nil)
        }
        guard converted else{throw WorkError("ColorSync couldn’t calculate Lab at preview pixel (\(pixel%width), \(pixel/width)). Check the source profile and proof settings.")}
        try transform.normalize(&out)
        return Self.labValue(out,0)
    }
    /// Interleaved triples use L*/100 and chromatic axes centered at 0.5
    func lab(printedBy icc:WorkICC?=nil,perceptual:Bool=false,bpc:Bool=false)throws->[Float] {
        let t=try labTransform(printedBy:icc,perceptual:perceptual,bpc:bpc)
        var out=[Float](repeating:.nan,count:width*height*3)
        guard ColorSyncTransformConvert(t.transform,width,height,&out,kColorSync32BitFloat,0,width*12,bytes,kColorSync8BitInteger,sourceLayout.alpha,sourceLayout.rowBytes,nil) else {throw WorkError("ColorSync couldn’t calculate Lab values for “\(icc?.name ?? sourceName)”. Check the profiles and try another rendering intent.")}
        try t.normalize(&out)
        return out
    }
    /// Returns per-pixel ΔE*ab for two buffers from `lab`
    static func difference(_ a:[Float],_ b:[Float])throws->[Float] {
        guard a.count==b.count,a.count.isMultiple(of:3) else{throw WorkError("The proof maps have different pixel counts.")}
        return try stride(from:0,to:a.count,by:3).map{i in
            let l=(a[i]-b[i])*100,u=(a[i+1]-b[i+1])*255,v=(a[i+2]-b[i+2])*255
            let distance=(l*l+u*u+v*v).squareRoot()
            guard distance.isFinite else{throw WorkError("ColorSync returned an invalid proof difference. Check both profiles.")}
            return distance
        }
    }
    static func labValue(_ values:[Float],_ pixel:Int)->Lab {
        Lab(l:Double(values[pixel*3])*100,a:Double(values[pixel*3+1])*255-127.5,b:Double(values[pixel*3+2])*255-127.5)
    }
    static func predictedShifts(original:[Float],printed:[Float])->[Float] {
        precondition(original.count==printed.count && original.count.isMultiple(of:3))
        return (0..<original.count/3).map{i in
            Float(workDE00(labValue(original,i),labValue(printed,i)))
        }
    }
    // Read gamt as floats because 8-bit rounding can hide small positive out-of-gamut flags
    func gamutFlags(for icc:WorkICC)->[UInt8]? {
        guard icc.tags.contains(where:{$0.signature=="gamt"}) else{return nil}
        let intent=kColorSyncRenderingIntentRelative!
        let steps=[step(source,kColorSyncTransformDeviceToPCS,intent),step(icc.profile,kColorSyncTransformGamutCheck,intent)]
        guard let transform=ColorSyncTransformCreate(steps as CFArray,nil)?.takeRetainedValue() else{return nil}
        var output=[Float](repeating:.nan,count:width*height)
        guard ColorSyncTransformConvert(transform,width,height,&output,kColorSync32BitFloat,0,width*4,bytes,kColorSync8BitInteger,sourceLayout.alpha,sourceLayout.rowBytes,nil),
              output.allSatisfy({$0.isFinite && $0>=0}) else{return nil}
        return output.map{$0>0 ? 1:0}
    }
    static func warningImage(over base:CGImage,distance:[Float],threshold:Float,color:NSColor)throws->CGImage {
        guard distance.count==base.width*base.height else{throw WorkError("The transform-error map does not match this proof.")}
        return try tintImage(over:base,colors:[color]){pixel in distance[pixel]>threshold ? (0,1):nil}
    }
    /// Supply the display space for wide-gamut output
    func render(_ icc:WorkICC,perceptual:Bool,bpc:Bool,paper:Bool,in screen:NSColorSpace = .sRGB)throws->CGImage {
        let transform=try ProofDisplayTransform(source:source,printer:icc,perceptual:perceptual,bpc:bpc,paper:paper,in:screen)
        return try displayImage(transform)
    }
    func originalImage(in screen:NSColorSpace = .sRGB)throws->CGImage {
        try displayImage(ProofDisplayTransform(source:source,in:screen))
    }
    private func displayImage(_ transform:ProofDisplayTransform)throws->CGImage {
        try transform.image(width:width,height:height,input:bytes,depth:kColorSync8BitInteger,alpha:sourceLayout.alpha,rowBytes:sourceLayout.rowBytes)
    }
}

struct ProofDisplayTransform {
    private let transform:ColorSyncTransform
    private let space:CGColorSpace

    init(source:ColorSyncProfile,printer:WorkICC?=nil,perceptual:Bool=false,bpc:Bool=false,paper:Bool=false,in screen:NSColorSpace)throws {
        let intent=(perceptual ? kColorSyncRenderingIntentPerceptual:kColorSyncRenderingIntentRelative)!
        let relative=kColorSyncRenderingIntentRelative!,absolute=kColorSyncRenderingIntentAbsolute!
        var chain=[step(source,kColorSyncTransformDeviceToPCS,intent,bpc)]
        if let printer {
            chain.append(step(printer.profile,kColorSyncTransformPCSToDevice,intent,bpc))
            chain.append(step(printer.profile,kColorSyncTransformDeviceToPCS,paper ? absolute:relative))
            if paper {
                // An absolute display step would cancel the paper color against the display’s own white, so pass the measured color through Lab
                guard let lab=ColorSyncProfileCreateWithName(kColorSyncGenericLabProfile.takeUnretainedValue())?.takeRetainedValue() else {throw WorkError("ColorSync couldn’t load the system Lab profile for Simulate Paper. Verify the system profiles in ColorSync Utility, then reopen the proof.")}
                chain.append(step(lab,kColorSyncTransformPCSToDevice,absolute))
                chain.append(step(lab,kColorSyncTransformDeviceToPCS,relative))
            }
        }
        let rgb=screen.colorSpaceModel == .rgb && screen.cgColorSpace?.copyICCData() != nil ? screen:NSColorSpace.sRGB
        guard let space=rgb.cgColorSpace,let data=space.copyICCData(),let display=ColorSyncProfileCreate(data,nil)?.takeRetainedValue()
        else {throw WorkError("ColorSync couldn’t read the display profile. Check it in System Settings → Displays, then reopen the proof.")}
        chain.append(step(display,kColorSyncTransformPCSToDevice,relative))
        guard let t=ColorSyncTransformCreate(chain as CFArray,nil)?.takeRetainedValue() else {throw WorkError("This profile doesn’t support the selected proof settings.")}
        self.space=space;transform=t
    }

    func image(width:Int,height:Int,input:UnsafeRawPointer,depth:ColorSyncDataDepth,alpha:UInt32,rowBytes:Int)throws->CGImage {
        var result=[UInt8](repeating:255,count:width*height*4)
        guard ColorSyncTransformConvert(transform,width,height,&result,kColorSync8BitInteger,kColorSyncAlphaNoneSkipLast.rawValue,width*4,input,depth,alpha,rowBytes,nil)
        else {throw WorkError("ColorSync couldn’t render the proof for this display. Check the display profile and try another rendering intent.")}
        guard let image=CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:width*4,space:space,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),provider:CGDataProvider(data:Data(result) as CFData)!,decode:nil,shouldInterpolate:true,intent:.defaultIntent) else {throw WorkError("Couldn’t create the \(width) × \(height) proof image. Close unused documents and reopen the proof.")}
        return image
    }
}
