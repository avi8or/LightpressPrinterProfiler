import AppKit
import ImageIO

func verifyPatchImageSampling(in folder:URL)throws {
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    let url=folder.appendingPathComponent("Photograph.tif")
    let pixels:[UInt16]=[0,0,0,0,26000,26000,26000,65535,26004,26004,26004,65535,0,32768,0,32768,65535,0,0,65535]
    let info=CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue).union(.byteOrder16Little)
    guard let space=CGColorSpace(name:CGColorSpace.sRGB),
          let provider=CGDataProvider(data:pixels.withUnsafeBytes{Data($0)} as CFData),
          let image=CGImage(width:5,height:1,bitsPerComponent:16,bitsPerPixel:64,bytesPerRow:40,space:space,bitmapInfo:info,
                            provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent),
          let file=CGImageDestinationCreateWithURL(url as CFURL,"public.tiff" as CFString,1,nil) else{throw WorkError("Cannot prepare the draft sampler fixture.")}
    CGImageDestinationAddImage(file,image,nil)
    guard CGImageDestinationFinalize(file) else{throw WorkError("Cannot write the draft sampler fixture.")}
    let input=try PatchImageInput(url,expected:nil)
    let points=(0...3).map{ProofPoint(x:$0,y:0)}
    let region=ProofCrop(x:0,y:0,width:4,height:1)
    let drawings=PatchImageInfo.Drawings(crop:region,pins:points,marks:[])
    func sample(_ drawing:PatchImageInfo.Drawings,_ count:Int,editing:PatchSource?=nil,printer:PatchImageInfo.Printer?=nil,
                profile:WorkICC?=nil,cancel:Bool=false)throws->PatchSource {
        try input.samples(name:"Photograph",editing:editing,drawings:drawing,requested:count,mode:printer==nil ? .original:.printer,
            assignSRGB:false,printer:printer,profile:profile,cancelled:{cancel}).0
    }
    let original=try sample(drawings,4)
    let native=try input.original.nativeSamples(points).filter{$0.alpha>0}
    guard original.valid,original.rows.count==3,original.rows.map(\.rgb)==native.map({$0.channels.map(Double.init)}),
          original.rows[0].preview==original.rows[1].preview,original.rows[0].rgb != original.rows[1].rgb,
          original.rows[2].alpha==Double(native[2].alpha),native[2].alpha<1,
          try JSONDecoder().decode(PatchSource.self,from:JSONEncoder().encode(original))==original else{
        throw WorkError("The draft sampler lost source precision, alpha, coordinates or saved metadata.")
    }
    let cropped=PatchImageInfo.Drawings(crop:region,pins:[points[2]],marks:[])
    let transparent=PatchImageInfo.Drawings(crop:region,pins:[points[0]],marks:[])
    let empty=PatchImageInfo.Drawings(crop:.init(x:0,y:0,width:1,height:1),pins:[points[0]],marks:[])
    let visible=try sample(transparent,1)
    guard visible.rows.count==1,visible.rows[0].point != points[0],(try? sample(empty,1))==nil else{
        throw WorkError("A transparent point consumed the only automatic sample or produced a visible row.")
    }
    let auto=try sample(cropped,100)
    let resized=try sample(cropped,1,editing:auto)
    guard auto.rows.count==3,auto.rows.allSatisfy({$0.point.map(region.contains)==true}),
          resized.rows==[auto.rows[0]],resized.id==auto.id,resized.rows[0].point==points[2] else{
        throw WorkError("Auto ignored the crop or lost the manual sample when the count changed.")
    }
    var legacy=PatchRecipes()
    let chosen=original.rows[0],manual=PatchRecipes.SampleSource.Row(rgb:[0,1,0],point:nil,alpha:nil)
    let picked=PatchRecipes.SampleSource.Row(rgb:chosen.rgb,point:chosen.point,alpha:chosen.alpha)
    legacy.sampled = .init(imageDigest:input.digest,profileName:input.original.sourceName,profileDigest:input.original.profileDigest,
                           bits:16,conversion:nil,rows:[picked,manual,picked])
    legacy.colors=[chosen.preview,[0,255,0],chosen.preview]
    let previous=legacy.additions[0],duplicates=PatchImageInfo.Drawings(crop:region,pins:[points[1]],marks:[])
    let extended=try sample(duplicates,4,editing:previous)
    guard extended.valid,extended.rows.prefix(3).elementsEqual(previous.rows),extended.rows.count==4,
          (try? sample(duplicates,2,editing:previous))==nil else{throw WorkError("An image edit dropped a legacy row or changed its ID.")}
    try verifyRGBGenerator(in:folder)
    _=try runLayoutTool(argyllTool("colprof"),in:folder,arguments:["-ql","RGB model"])
    let output=try WorkICC(folder.appendingPathComponent("RGB model.icc"))
    try verifyGeneratorOptions(in:folder,profile:folder.appendingPathComponent("RGB model.icc"))
    try verifyWantedSafety(in:folder,profile:folder.appendingPathComponent("RGB model.icc"))
    let settings=PatchImageInfo.Printer(name:output.name,digest:output.digest,side:"B",intent:.relative,bpc:true)
    let printer=try sample(drawings,4,printer:settings,profile:output)
    var separate=settings.independent;separate.intent = .perceptual
    let independent=try sample(drawings,4,editing:printer,printer:separate,profile:output)
    guard separate.side==nil,independent.image?.printer?.intent == .perceptual,settings.side=="B",
          independent.rows.map(\.id)==printer.rows.map(\.id),independent.image?.printer?.digest==settings.digest else{
        throw WorkError("Reusing a Proof ICC independently lost its identities or retained the original rendering intent.")
    }
    let transform=try ProofDeviceTransform(source:input.original.taggedProfile,printer:output,intent:settings.intent,bpc:settings.bpc)
    let values=try input.original.values(.init(x:1,y:0,width:3,height:1))
    guard printer.valid,printer.image?.printer==settings,
          printer.rows.flatMap(\.rgb)==(try transform.recipes(values)).map({Double($0)/65535}) else{
        throw WorkError("The draft printer values differ from Proof.")
    }
    let changed=PatchImageInfo.Printer(name:settings.name,digest:"changed",side:"B",intent:.relative,bpc:true)
    guard (try? sample(drawings,4,printer:settings))==nil,(try? sample(drawings,4,printer:changed,profile:output))==nil else{
        throw WorkError("Printer RGB accepted a missing or changed profile.")
    }
    let second=folder.appendingPathComponent("Another scan").appendingPathComponent(url.lastPathComponent)
    try FileManager.default.createDirectory(at:second.deletingLastPathComponent(),withIntermediateDirectories:true)
    try ProofPixels.reference(at:second)
    guard (try? PatchImageInput(second,expected:input.digest))==nil else{throw WorkError("A different image with the same name was accepted.")}
    do {_=try sample(drawings,4,cancel:true);throw WorkError("Sampling ignored cancellation.")}catch is CancellationError {}
    try verifyDraftExclusion()
    try verifyAcceptedSamples(in:folder)
    try verifyFloatSamples(in:folder)
    try verifySamplerDragging(in:folder)
    try verifySampledCalibration(profile:folder.appendingPathComponent("RGB model.icc"))
    print("Verified draft Original RGB, independent Proof profiles, transparency, Auto, stable IDs, draft exclusion and Undo, cancellation and missing inputs.")
}

private func verifyAcceptedSamples(in folder:URL)throws {
    let url=folder.appendingPathComponent("Accepted.tif")
    try ProofPixels.reference(at:url)
    let input=try PatchImageInput(url,expected:nil),full=input.original.full
    func sample(_ drawings:PatchImageInfo.Drawings,_ count:Int,editing:PatchSource?=nil,auto:Bool=true)throws->(PatchSource,[NativeProofSample]) {
        try input.samples(name:"Accepted",editing:editing,drawings:drawings,requested:count,mode:.original,assignSRGB:false,printer:nil,profile:nil,auto:auto,cancelled:{false})
    }
    let pin=ProofPoint(x:7,y:5),first=try sample(.init(crop:full,pins:[pin],marks:[]),100)
    var draft=PatchSampleDraft(source:first.0,samples:first.1)
    draft.exclude(first.1[40].point)
    let accepted=draft.current,drawings=accepted.image!.drawings!
    let reopened=try sample(drawings,99,editing:accepted)
    guard accepted.rows.count==99,reopened.0.rows==accepted.rows,reopened.0.image==accepted.image,reopened.1.map(\.point)==accepted.rows.compactMap(\.point) else{
        throw WorkError("Reopening a source after excluding one sample replaced \(accepted.rows.filter{!reopened.0.rows.contains($0)}.count) of its 99 patches.")
    }
    var smaller=drawings;smaller.crop = .init(x:0,y:0,width:full.width/2,height:full.height)
    let cropped=try sample(smaller,99,editing:accepted),fewer=try sample(drawings,50,editing:accepted)
    guard cropped.0.rows.filter({$0.point != pin}).allSatisfy({$0.point.map(smaller.crop.contains)==true}),cropped.0.rows.count==99,fewer.0.rows.count==50 else{
        throw WorkError("A new crop or sample count kept the earlier automatic samples.")
    }
}

private func verifyFloatSamples(in folder:URL)throws {
    let url=folder.appendingPathComponent("Half float.exr")
    // Half-float bits of 0.1234, 0.25, 0.5, 1, 0.75, 0.5, 0.25 and 1, because Float16 doesn’t exist on Intel Macs
    let pixels:[UInt16]=[0x2fe6,0x3400,0x3800,0x3c00,0x3a00,0x3800,0x3400,0x3c00]
    let info=CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue).union([.byteOrder16Little,.floatComponents])
    guard let space=CGColorSpace(name:CGColorSpace.extendedLinearSRGB),let provider=CGDataProvider(data:pixels.withUnsafeBytes{Data($0)} as CFData),
          let image=CGImage(width:2,height:1,bitsPerComponent:16,bitsPerPixel:64,bytesPerRow:16,space:space,bitmapInfo:info,provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent),
          let file=CGImageDestinationCreateWithURL(url as CFURL,"com.ilm.openexr-image" as CFString,1,nil) else{throw WorkError("Cannot prepare the OpenEXR fixture.")}
    CGImageDestinationAddImage(file,image,nil)
    guard CGImageDestinationFinalize(file) else{throw WorkError("Cannot write the OpenEXR fixture.")}
    let input=try PatchImageInput(url,expected:nil),point=ProofPoint(x:0,y:0)
    guard input.original.image.bitsPerComponent==16,input.original.image.bitmapInfo.contains(.floatComponents) else{throw WorkError("The OpenEXR fixture did not decode as half float.")}
    let (source,samples)=try input.samples(name:"Half float",editing:nil,drawings:.init(crop:input.original.full,pins:[point],marks:[]),requested:1,
        mode:.original,assignSRGB:false,printer:nil,profile:nil,cancelled:{false})
    let text=source.image?.comparison(at:point,samples:samples,rows:source.rows) ?? "",stored=String(format:"%.7g",Double(samples[0].channels[0]))
    guard source.valid,abs(samples[0].channels[0]-0.1234)<0.001,text.contains("Source (32-bit)  "+stored) else{
        throw WorkError("A half-float sample stored as 0.1234 was shown as “\(text)”.")
    }
}

private func verifyDraftExclusion()throws {
    let bounds=ProofCrop(x:0,y:0,width:100,height:1),points=(0..<100).map{ProofPoint(x:$0,y:0)}
    let mark=ProofMark(kind:.line,from:points[0],to:points[99],count:100)
    let drawings=PatchImageInfo.Drawings(crop:bounds,pins:[points[96]],marks:[mark,mark])
    let info=PatchImageInfo(imageDigest:"test",profileName:"RGB",profileDigest:"rgb",bits:8,mode:.original,printer:nil,
                           assignedSRGB:false,bounds:bounds,drawings:drawings,requested:100)
    let entries=points.map{NativeProofSample(point:$0,channels:[Float($0.x)/255,0,1],alpha:1,color:nil)}
    let rows=entries.map{PatchSourceRow(rgb:$0.channels.map(Double.init),point:$0.point,alpha:1)}
    let source=PatchSource(name:"Two lines",kind:.image,rows:rows,image:info)
    var draft=PatchSampleDraft(source:source,samples:entries)
    draft.exclude(points[96])
    guard draft.samples.count==99,draft.selected==points[97],draft.current.valid,draft.current.image?.drawings?.pins==[],
          draft.current.image?.drawings?.marks.allSatisfy({!$0.points.contains(points[96])})==true,
          draft.change.contains("1 pin and 2 drawings") else{throw WorkError("A late-page exclusion lost the position or left part of the overlapping drawings.")}
    draft.undo()
    guard draft.selected==points[96],draft.current==source,draft.samples.map(\.point)==points,
          info.comparison(at:points[97],samples:entries,rows:rows)?.contains("X 97")==true,
          info.comparison(at:points[0],samples:entries,rows:rows) != info.comparison(at:points[1],samples:entries,rows:rows) else{
        throw WorkError("Draft undo or the visible pixel comparison lost the selected sample.")
    }
}
