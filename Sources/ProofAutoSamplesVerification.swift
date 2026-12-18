import AppKit
import ImageIO

func verifyAutomaticProofPoints(in folder:URL)throws {
    // The first 32 columns become the top rows after EXIF rotation
    let url=folder.appendingPathComponent("Automatic points.tif"),w=577,h=32
    var pixels=[UInt16]()
    for y in 0..<h {for x in 0..<w {
        let gray:UInt16=x<16 ? 26000:x<32 ? 26004:UInt16((x-32)%32*2100)
        if x<4 {pixels += [0,0,0,0]}
        else if x==20 && y==5 {pixels += [65535,0,0,65535]}
        else if x==w-1 {pixels += [0,32768,0,32768]}
        else {pixels += [gray,gray,gray,65535]}
    }}
    let info=CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue).union(.byteOrder16Little)
    guard let space=CGColorSpace(name:CGColorSpace.sRGB),
          let provider=CGDataProvider(data:pixels.withUnsafeBytes{Data($0)} as CFData),
          let image=CGImage(width:w,height:h,bitsPerComponent:16,bitsPerPixel:64,bytesPerRow:w*8,
                            space:space,bitmapInfo:info,provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent),
          let file=CGImageDestinationCreateWithURL(url as CFURL,"public.tiff" as CFString,1,nil) else{
        throw WorkError("Cannot create the automatic point fixture.")
    }
    CGImageDestinationAddImage(file,image,[kCGImagePropertyOrientation:6] as CFDictionary)
    guard CGImageDestinationFinalize(file) else{throw WorkError("Cannot save the automatic point fixture.")}
    let source=try OriginalProofImage(url),top=ProofCrop(x:0,y:0,width:h,height:32)
    let read=source.pointReader(),red=ProofPoint(x:h-1-5,y:20)
    let drag=[red,.init(x:red.x+1,y:red.y),.init(x:0,y:0),.init(x:h-1,y:w-1),.init(x:1,y:w-2),red]
    for pixel in try source.nativeSamples(drag) {
        guard let preview=read(pixel.point),preview.point==pixel.point,preview.channels==pixel.channels,
              preview.alpha==pixel.alpha,preview.color != nil else{
            throw WorkError("The drag preview changed a source color or alpha across a tile boundary.")
        }
    }
    guard read(ProofPoint(x:h,y:0))==nil else{throw WorkError("A drag outside the image returned a color.")}
    let all=try source.automaticPoints(in:top,excluding:[],count:24)
    let first=try source.automaticPoints(in:top,excluding:[],count:2)
    guard all.count==3,all.allSatisfy({top.contains($0) && $0.y>=4}),first==Array(all.prefix(2)),
          first.contains(red),
          try source.automaticPoints(in:top,excluding:all,count:4).isEmpty else{
        throw WorkError("Auto lost the small red subject or source precision, or repeated a covered color.")
    }
    let ramp=ProofCrop(x:4,y:32,width:8,height:32)
    let points=try source.automaticPoints(in:ramp,excluding:[],count:12)
    guard points.count==12,Set(points.map(\.y)).count==12,points.allSatisfy(ramp.contains),
          try source.automaticPoints(in:ramp,excluding:[],count:12)==points else{
        throw WorkError("Auto did not choose twelve distinct, repeatable tones in the cropped ramp.")
    }
    do{
        _=try source.automaticPoints(in:top,excluding:[],count:1,cancelled:{true})
        throw WorkError("Auto ignored cancellation.")
    }catch is CancellationError {}
    print("Verified drag previews across tiles and automatic sampling of rotated artwork, transparency, a rare color, 16-bit tones, exclusions and cancellation.")
}
