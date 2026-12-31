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

/// Use pixels from the top left of the upright original
struct ProofCrop:Codable,Equatable {
    let x:Int,y:Int,width:Int,height:Int
    func fits(_ w:Int,_ h:Int)->Bool {
        x>=0 && y>=0 && x<=w && y<=h && width>0 && height>0 && width<=w-x && height<=h-y
    }
    func contains(_ point:ProofPoint)->Bool {
        point.x>=x && point.y>=y && point.x-x<width && point.y-y<height
    }
    func contains(_ mark:ProofMark)->Bool {contains(mark.from) && contains(mark.to)}
    /// Map normalized crop coordinates to pixels, clamping each axis to the nearest edge
    func point(at place:NSPoint)->ProofPoint {
        ProofPoint(x:x+max(0,min(width-1,Int(floor(place.x*CGFloat(width))))),y:y+max(0,min(height-1,Int(floor(place.y*CGFloat(height))))))
    }
}
/// Before rounding and exclusions, lines include both endpoints and areas use a `count` × `count` grid of cell centers
struct ProofMark:Codable,Equatable {
    enum Kind:String,Codable,CaseIterable {
        case line="Line",area="Area"
        var counts:ClosedRange<Int> {self == .line ? 2...100_000:2...316}
        var usual:Int {self == .line ? 8:3}
    }
    let kind:Kind
    var from:ProofPoint,to:ProofPoint,count:Int
    /// Trailing positions omitted by legacy drawings
    var omitted:Int?
    /// Exclusion indices follow the drawing when it moves
    var excluded:Set<Int>?
    // Earlier versions rounded line offsets, so retain the original samples and exclusion indices
    var absoluteRounding:Bool?=true
    func validate(in area:ProofCrop)throws {
        guard kind.counts.contains(count),area.contains(from),area.contains(to) else{throw WorkError("A saved drawing has invalid endpoints or sample count.")}
        let maximum=kind == .line ? count:count*count
        guard (0...maximum).contains(omitted ?? 0),excluded?.allSatisfy({(0..<maximum).contains($0)}) != false else{
            throw WorkError("A saved drawing excludes samples outside the drawing.")
        }
    }
    mutating func translate(dx:Int,dy:Int,in area:ProofCrop) {
        guard area.contains(from),area.contains(to) else{return}
        let x=max(area.x-min(from.x,to.x),min(dx,area.x+area.width-1-max(from.x,to.x)))
        let y=max(area.y-min(from.y,to.y),min(dy,area.y+area.height-1-max(from.y,to.y)))
        from=ProofPoint(x:from.x+x,y:from.y+y);to=ProofPoint(x:to.x+x,y:to.y+y)
    }
    var points:[ProofPoint] {
        let visible=places.dropLast(max(0,omitted ?? 0))
        guard let excluded else{return Array(visible)}
        return visible.enumerated().compactMap{excluded.contains($0.offset) ? nil:$0.element}
    }
    mutating func remove(_ point:ProofPoint) {
        if let index=places.firstIndex(of:point){excluded=excluded ?? [];excluded?.insert(index)}
    }
    private var rejected:[ProofPoint] {
        guard omitted != nil || excluded != nil else{return []}
        let grid=places,end=max(0,grid.count-(omitted ?? 0))
        return grid.enumerated().compactMap{index,pixel in
            index>=end || excluded?.contains(index)==true ? pixel:nil
        }
    }
    func resampled(count:Int,from:ProofPoint?=nil,to:ProofPoint?=nil)->ProofMark {
        var next=self
        next.from=from ?? self.from;next.to=to ?? self.to
        guard count != self.count else{return next}
        next.count=count;next.omitted=nil;next.excluded=nil
        let rejected=Set(self.rejected)
        if !rejected.isEmpty {
            let indices=next.places.enumerated().compactMap{rejected.contains($0.element) ? $0.offset:nil}
            if !indices.isEmpty {next.excluded=Set(indices)}
        }
        return next
    }
    func unrepresentedExclusions(on next:ProofMark)->[ProofPoint] {
        guard count != next.count,omitted != nil || excluded != nil else{return []}
        let kept=Set(next.rejected)
        return rejected.filter{!kept.contains($0)}
    }
    private var places:[ProofPoint] {
        guard kind.counts.contains(count),[from.x,from.y,to.x,to.y].allSatisfy({(0...Int(Int32.max)).contains($0)}) else{return []}
        let dx=to.x-from.x,dy=to.y-from.y
        var result=[ProofPoint](),seen=Set<ProofPoint>()
        func add(_ x:Int,_ y:Int){let point=ProofPoint(x:x,y:y);if seen.insert(point).inserted {result.append(point)}}
        switch kind {
        case .line:
            let steps=count-1
            for step in 0..<count {
                if absoluteRounding==true {
                    add(((steps-step)*from.x+step*to.x+steps/2)/steps,((steps-step)*from.y+step*to.y+steps/2)/steps)
                }else{
                    let along=Double(step)/Double(steps)
                    add(from.x+Int((Double(dx)*along).rounded()),from.y+Int((Double(dy)*along).rounded()))
                }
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
    var printCalibration:PrintCalibration?
    var measurement:ProofTestSheet.ProfileMeasurement?
    var paperWhitePreview:PaperWhiteEdit?
}

extension PrintCalibration {
    static func effective(_ recorded:PrintCalibration?,for printer:WorkICC)->PrintCalibration? {
        // ArgyllCMS applycal stores the original transforms under ARxx signatures
        let tags=Set(printer.tags.map(\.signature))
        let backups=["AR10":"A2B0","AR20":"A2B1","AR30":"A2B2","AR40":"B2A0","AR50":"B2A1","AR60":"B2A2",
                     "AR70":"rTRC","AR71":"gTRC","AR72":"bTRC","AR80":"kTRC"]
        if backups.contains(where:{tags.contains($0.key) && tags.contains($0.value)}) {return .appliedToProfile}
        if let recorded {return recorded == .appliedToProfile ? .unknown:recorded}
        // A CAL block in targ survives both -K and -I and cannot establish where the curve belongs
        if let training=printer.training,String(decoding:training,as:UTF8.self).split(whereSeparator:\.isNewline).contains(where:{
            $0.split(whereSeparator:\.isWhitespace).first=="CAL"
        }) {return .unknown}
        return nil
    }
    var instruction:String {
        switch self {
        case .afterConversion(_,let hash):
            return "Lightpress applies the target’s -K calibration once after ICC conversion (SHA-256 \(hash)). Leave this curve off in the printer and RIP."
        case .printer(let hash):
            return "The target used -I (embed only). Use the same printer or RIP calibration as the target (SHA-256 \(hash)). Lightpress leaves the curve to that stage."
        case .appliedToProfile:
            return "This profile contains ArgyllCMS applycal transforms. Do not apply the same calibration again."
        case .unknown:
            return "The ICC contains calibration data, but the application stage is unknown. Verify the original print condition. For a -K chart, apply the same curve once after ICC conversion. For -I, use the same external calibration as the target. Lightpress cannot prepare device files until this is known."
        }
    }
}
struct ProofOptions:Codable,Equatable {
    var compensation:Bool,simulatePaper:Bool
}
struct ProofPair:Codable {
    enum PrintPath:String,Codable,CaseIterable {
        case managed="Tagged artwork in external application"
        case controlled="Controlled device TIFFs through characterization bypass"
        case direct="Lightpress direct DeviceRGB PDF"
        var title:String {
            switch self {
            case .managed:return "Tagged artwork in a print app"
            case .controlled:return "Device TIFFs with color correction off"
            case .direct:return "Print directly from Lightpress"
            }
        }
    }
    struct PrintUse:Codable,Equatable {
        struct Receipt:Codable,Equatable {
            let destination:String,date:Date,artwork:String,profile:String,crop:ProofCrop,calibration:PrintCalibration?
            var label:String {destination+" · "+date.formatted(date:.abbreviated,time:.standard)}
        }
        let path:PrintPath?,cmm:String?,bpc:Bool?,intent:ProofIntent?
        var receipt:Receipt?
        var method:String {[path?.title,cmm,intent?.rawValue,receipt?.label].compactMap{$0}.filter{!$0.isEmpty}.joined(separator:" · ")}
        var summary:String {[method,bpc.map{"BPC "+($0 ? "on":"off")}].compactMap{$0}.filter{!$0.isEmpty}.joined(separator:" · ")}
    }
    // Only the operator can confirm which submission or export became the physical print
    struct OutputHistory:Codable {
        enum Revision:Codable,Equatable {
            case occurrence(UUID?,UUID)
            case file(Data)
        }
        private struct Pending:Codable {
            var revision:Revision
            let print:PrintUse
        }
        private var pending:[Int:[Pending]]?
        private var sides:[Int:[PrintUse]]?
        mutating func remember(_ outputs:[Int:PrintUse],for revisions:[Revision?]) {
            if pending==nil {pending=[:]}
            for (index,output) in outputs {
                guard revisions.indices.contains(index),let revision=revisions[index] else{continue}
                let others=(pending?[index] ?? []).filter{$0.print.path != output.path}
                pending?[index]=[Pending(revision:revision,print:output)]+others
            }
        }
        // Resolve pane-only records against the archive before the operator can switch profiles
        mutating func resolveLegacy(using profiles:[CatalogProfile?]) {
            guard let sides else{return}
            self.sides=nil
            let revisions=profiles.map{$0?.proofRevision}
            for (index,records) in sides where profiles.indices.contains(index) {
                guard let profile=profiles[index] else{continue}
                for record in records where record.receipt?.profile==profile.digest && record.receipt?.calibration==profile.printCalibration {
                    remember([index:record],for:revisions)
                }
            }
        }
        mutating func rebind(_ replacement:(UUID?,UUID,String)->Revision?) {
            guard let entries=pending else{return}
            for (side,records) in entries {
                for (i,record) in records.enumerated() {
                    guard case let .occurrence(owner,occurrence)=record.revision,let receipt=record.print.receipt,
                          let revision=replacement(owner,occurrence,receipt.profile) else{continue}
                    pending?[side]?[i].revision=revision
                }
            }
        }
        mutating func swapSides() {
            let a=pending?[0],b=pending?[1];pending?[0]=b;pending?[1]=a
        }
        func choices(for pair:ProofPair,side:Int,revision:Revision)->[PrintUse] {
            let pane=side==0 ? pair.a:pair.b
            return (pending?[side] ?? []).compactMap { entry in
                guard entry.revision==revision,let receipt=entry.print.receipt,
                      receipt.artwork==pair.imageDigest,receipt.crop==pair.crop,
                      receipt.profile==pane.digest,receipt.calibration==pane.printCalibration else{return nil}
                return entry.print
            }
        }
    }
    func convertedPrint(_ path:PrintPath,side:Int,destination:String)->PrintUse {
        let pane=side==0 ? a:b
        return PrintUse(path:path,cmm:"Apple ColorSync",bpc:options(forSide:side).compensation,intent:pane.intent,
                        receipt:.init(destination:destination,date:Date(),artwork:imageDigest,profile:pane.digest,crop:crop,calibration:pane.printCalibration))
    }
    let image:UUID,imageDigest:String,sourceTag:String,sourceProfileDigest:String
    var crop:ProofCrop,a:ProofSide,b:ProofSide
    var compensation:Bool,simulatePaper:Bool
    var bOptions:ProofOptions?
    var cmm="Apple ColorSync"
    var printPreset="",viewingLight="",observation=""
    var printPresetForB:String?
    var printPath:PrintPath?,printCMM:String?,printBPC:Bool?,printBPCForB:Bool?
    private(set) var confirmedA:PrintUse?,confirmedB:PrintUse?
    var relativePreserved=false
    var points:[ProofPoint]=[]
    var marks:[ProofMark]?
    var details: [ProofDetailPin]?
    var overlay: ProofOverlaySettings?
    static let sampleLimit=100_000
    static let sampleLimitMessage="This proof already has 100,000 samples. Remove a sample first."
    /// Sample predictions use the first occurrence of each pixel, with pins before drawings
    var samples:[ProofPoint] {Self.orderedSamples(pins:points,marks:marks ?? [])}
    static func orderedSamples(pins:[ProofPoint],marks:[ProofMark],limit:Int = .max)->[ProofPoint] {
        var seen=Set<ProofPoint>(),points=[ProofPoint]()
        for point in pins where seen.insert(point).inserted {
            points.append(point);if points.count>=limit{return points}
        }
        for mark in marks {
            for point in mark.points where seen.insert(point).inserted {
                points.append(point);if points.count>=limit{return points}
            }
        }
        return points
    }
    static func sampleProblem(pins:[ProofPoint],marks:[ProofMark],previousPins:[ProofPoint],previousMarks:[ProofMark])->String? {
        let count=orderedSamples(pins:pins,marks:marks,limit:sampleLimit+1).count
        guard count>sampleLimit else{return nil}
        let before=orderedSamples(pins:previousPins,marks:previousMarks,limit:sampleLimit+1).count
        if before==sampleLimit {return sampleLimitMessage}
        // Older workspaces may already exceed the limit. Allow repairs in more than one step.
        if before>sampleLimit {
            let actual=orderedSamples(pins:previousPins,marks:previousMarks).count
            if orderedSamples(pins:pins,marks:marks,limit:actual).count<actual {return nil}
        }
        return "This edit exceeds 100,000 distinct samples. Reduce the count or remove a drawing."
    }
    mutating func remove(_ sample:ProofPoint) {
        points.removeAll{$0==sample}
        marks=marks?.compactMap{mark in
            var cut=mark;cut.remove(sample)
            return cut.points.isEmpty ? nil:cut
        }
        if marks?.isEmpty==true {marks=nil}
    }
    /// Changing the crop invalidates recorded prints and removes drawings or details that extend outside it
    mutating func recrop(_ area:ProofCrop) {
        guard area != crop else{return}
        clearPrints();crop=area;points=points.filter(area.contains)
        details = details?.filter { ProofDetailPin.valid([$0], in: area) }
        marks=marks?.filter(area.contains)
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
    func recordedPrint(forSide index:Int)->PrintUse {
        if let confirmed=index==0 ? confirmedA:confirmedB {return confirmed}
        // In older comparisons, only shared preview options imply a shared print BPC setting
        let bpc=index==0 ? printBPC:printBPCForB ?? (bOptions==nil ? printBPC:nil)
        return PrintUse(path:printPath,cmm:printCMM,bpc:bpc,intent:printPath==nil ? nil:(index==0 ? a.intent:b.intent))
    }
    func recordedPrintBPC(forSide index:Int)->Bool? {recordedPrint(forSide:index).bpc}
    var mirrored:ProofPair {
        var other=self
        other.a=b;other.b=a
        other.confirmedA=confirmedB;other.confirmedB=confirmedA
        if let printPresetForB {other.printPreset=printPresetForB;other.printPresetForB=printPreset}
        if bOptions != nil || printBPCForB != nil {
            let first=aOptions,second=options(forSide:1),printedA=printBPC,printedB=confirmedB==nil ? recordedPrintBPC(forSide:1):nil
            other.aOptions=second;other.bOptions=first;other.printBPC=printedB;other.printBPCForB=printedA
        }
        return other
    }
    var isolatesIntent:Bool {
        a.digest==b.digest && a.intent != b.intent && compensation==options(forSide:1).compensation
    }
    mutating func clearPrints() {
        confirmedA=nil;confirmedB=nil
        a.printID="";b.printID="";observation="";relativePreserved=false;printPath=nil;printCMM=nil;printBPC=nil;printBPCForB=nil
    }
    mutating func restorePrints(from prior:ProofPair?) {
        clearPrints();printPreset="";printPresetForB=nil;viewingLight=""
        guard let prior,imageDigest==prior.imageDigest,a.digest==prior.a.digest,b.digest==prior.b.digest,
              ProfileBrowser.sameExperiment(self,prior) else{return}
        a.printID=prior.a.printID;b.printID=prior.b.printID;observation=prior.observation
        relativePreserved=prior.relativePreserved;printPath=prior.printPath;printCMM=prior.printCMM
        confirmedA=prior.confirmedA;confirmedB=prior.confirmedB
        printPreset=prior.printPreset;printPresetForB=prior.printPresetForB;viewingLight=prior.viewingLight
        printBPC=prior.printBPC;printBPCForB=confirmedB==nil ? prior.recordedPrintBPC(forSide:1):nil
    }
    var comparisonLimit:String? {
        let first=recordedPrint(forSide:0),second=recordedPrint(forSide:1)
        guard first.path != nil,second.path != nil else{return nil}
        if first.path != second.path {return "Different print methods can affect the result. This comparison cannot isolate rendering intent."}
        if first.cmm != second.cmm || first.bpc != second.bpc {return "Different CMM or BPC settings prevent an intent-only comparison."}
        if first.intent != a.intent || second.intent != b.intent || first.bpc != compensation || second.bpc != options(forSide:1).compensation {
            return "The recorded print settings differ from the previews or are incomplete. Check both prints before comparing intents."
        }
        return nil
    }
    var observedRecovery:Bool {
        let first=recordedPrint(forSide:0),second=recordedPrint(forSide:1)
        return isolatesIntent && relativePreserved && first.path != nil && second.path != nil && comparisonLimit==nil &&
        [a.printID,b.printID,viewingLight,printPreset,observation,first.cmm ?? ""].allSatisfy{!$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty} &&
        a.printID.trimmingCharacters(in:.whitespacesAndNewlines) != b.printID.trimmingCharacters(in:.whitespacesAndNewlines)
    }
    mutating func recordPrinting(_ first:PrintUse,_ second:PrintUse,note:String,preserved:Bool) {
        printPath=nil;printCMM=nil;printBPC=nil;printBPCForB=nil
        confirmedA=first;confirmedB=second
        observation=note
        relativePreserved=isolatesIntent && preserved
    }
}

struct UntaggedProofRGB:LocalizedError {
    var errorDescription:String? {"This RGB file has no verified color profile. You can sample the original channel values. To print a proof, open an image with an embedded profile."}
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
        sourceName=assignedSRGB ? "sRGB assigned for preview":taggedProfile.name
        if data==decoded as Data {self.image=image;self.space=space}
        else {
            guard let embedded=CGColorSpace(iccData:data as CFData),embedded.model==space.model,
                  let tagged=image.copy(colorSpace:embedded) else{throw refused}
            self.image=tagged;self.space=embedded
        }
        guard taggedProfile.channels==space.numberOfComponents else{throw refused}
        orientation=metadata[kCGImagePropertyOrientation as String] as? Int ?? 1
        guard (1...8).contains(orientation) else{throw WorkError("“\(url.lastPathComponent)” has orientation \(orientation), outside the supported range of 1–8. Re-export it with the rotation applied.")}
        width=orientation>=5 ? image.height:image.width;height=orientation>=5 ? image.width:image.height
    }
    /// Map an upright pixel to the stored raster using its dimensions before EXIF rotation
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
    func rawRect(_ area:ProofCrop)->CGRect {
        let p=rawPoint(area.x,area.y),q=rawPoint(area.x+area.width-1,area.y+area.height-1)
        return CGRect(x:min(p.x,q.x),y:min(p.y,q.y),width:abs(p.x-q.x)+1,height:abs(p.y-q.y)+1)
    }
    /// Return upright samples in source channels with transparency composited on white
    func values(_ area:ProofCrop)throws->[Float] {
        guard area.fits(width,height) else{throw WorkError("The crop falls outside the \(width) × \(height) original. Adjust the crop or reopen the original artwork.")}
        let rect=rawRect(area),x0=Int(rect.minX),y0=Int(rect.minY),w=Int(rect.width),h=Int(rect.height),n=channels
        guard let part=image.cropping(to:rect) else{throw WorkError("Couldn’t read the \(w) × \(h) crop. Reopen the original artwork and select the crop again.")}
        // White is zero ink in CMYK and one in gray and RGB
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
    /// Absolute colors belong to a print. A working space's white is the viewer's adapted white, so its neutrals stay neutral
    func sourceLabs(_ values:[Float])throws->[Lab] {
        try taggedProfile.predict(values,absolute:taggedProfile.purpose=="Printer output")
    }
}

struct ProofDeviceTransform {
    let transform:ColorSyncTransform,channels:Int
    init(source:WorkICC,printer:WorkICC,intent:ProofIntent,bpc:Bool)throws {
        guard printer.space=="RGB " else{throw WorkError("Choose an RGB printer profile to calculate printer RGB values.")}
        let steps=[step(source.profile,kColorSyncTransformDeviceToPCS,intent.colorSync,bpc),step(printer.profile,kColorSyncTransformPCSToDevice,intent.colorSync,bpc)]
        guard let t=ColorSyncTransformCreate(steps as CFArray,nil)?.takeRetainedValue() else{throw WorkError("ColorSync can’t convert from “\(source.name)” to “\(printer.name)”. Check both profiles or try another rendering intent.")}
        transform=t;channels=source.channels
    }
    private func convert(_ source:[Float])throws->[Float] {
        guard channels>0,!source.isEmpty,source.count.isMultiple(of:channels),source.allSatisfy(\.isFinite) else{throw WorkError("Choose at least one valid sample.")}
        let pixels=source.count/channels
        var values=[Float](repeating:.nan,count:pixels*3)
        guard ColorSyncTransformConvert(transform,pixels,1,&values,kColorSync32BitFloat,0,values.count*4,source,kColorSync32BitFloat,0,source.count*4,nil),
              values.allSatisfy(\.isFinite) else{throw WorkError("ColorSync couldn’t convert \(pixels) source pixels to printer RGB. Check the source and printer profiles or try another rendering intent.")}
        return values
    }
    func recipes(_ source:[Float],calibration:PrintCalibration?=nil)throws->[UInt16] {
        if calibration == .unknown {throw WorkError(PrintCalibration.unknown.instruction)}
        let curve=calibration?.curve
        return try convert(source).enumerated().map{i,value in
            let code=min(1,max(0,Double(value)))
            return UInt16(((curve?.apply(code,channel:i%3) ?? code)*65535).rounded())
        }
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
