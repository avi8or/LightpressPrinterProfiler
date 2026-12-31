import AppKit

struct PatchSampleDraft {
    private let source:PatchSource,entries:[NativeProofSample]
    private var excluded=[ProofPoint]()
    private(set) var current:PatchSource,samples:[NativeProofSample],selected:ProofPoint?
    private(set) var change=""
    var canUndo:Bool {!excluded.isEmpty}
    init(source:PatchSource,samples:[NativeProofSample]) {
        self.source=source;self.entries=samples;current=source;self.samples=samples
    }
    mutating func exclude(_ point:ProofPoint) {
        guard let index=samples.firstIndex(where:{$0.point==point}) else{return}
        let drawings=current.image?.drawings
        let pins=drawings?.pins.filter{$0==point}.count ?? 0
        let marks=drawings?.marks.filter{$0.points.contains(point)}.count ?? 0
        excluded.append(point);update()
        selected=samples.isEmpty ? nil:samples[min(index,samples.count-1)].point
        let parts=[pins==0 ? nil:"\(pins) \(pins==1 ? "pin":"pins")",marks==0 ? nil:"\(marks) \(marks==1 ? "drawing":"drawings")"].compactMap{$0}
        let scope=parts.isEmpty ? "automatic samples":parts.joined(separator:" and ")
        change="Removed (\(point.x), \(point.y)) from \(scope) · \(current.rows.count) remaining"
    }
    mutating func undo() {
        guard let point=excluded.popLast() else{return}
        update();selected=point;change="Restored (\(point.x), \(point.y)) · \(current.rows.count) remaining"
    }
    private mutating func update() {
        let removed=Set(excluded)
        samples=entries.filter{!removed.contains($0.point)}
        current=source
        guard !removed.isEmpty else{return}
        current.rows.removeAll{row in row.point.map(removed.contains) ?? false}
        current.image=source.image?.excluding(removed,count:current.rows.count)
    }
}

/// Targets retain the accepted device values and fingerprints without the source image or its path
struct PatchImageInfo:Codable,Equatable {
    enum Mode:String,Codable {
        case printer="Printer RGB",original="Original RGB",converted="Convert to sRGB"
    }
    struct Printer:Codable,Equatable {
        let name:String,digest:String,side:String?
        var intent:ProofIntent,bpc:Bool
        var independent:Self {Self(name:name,digest:digest,side:nil,intent:intent,bpc:bpc)}
    }
    struct Drawings:Codable,Equatable {
        var crop:ProofCrop,pins:[ProofPoint],marks:[ProofMark]
        var excluded=[ProofPoint]()
        var manual:[ProofPoint] {ProofPair.orderedSamples(pins:pins,marks:marks)}
        mutating func exclude(_ points:Set<ProofPoint>) {
            pins.removeAll{points.contains($0)}
            for i in marks.indices {
                var original=marks[i];original.excluded=nil
                let positions=original.points
                let indices=positions.indices.filter{points.contains(positions[$0])}
                if !indices.isEmpty {marks[i].excluded=(marks[i].excluded ?? []).union(indices)}
            }
            marks.removeAll{$0.points.isEmpty}
            excluded.append(contentsOf:points.subtracting(excluded).sorted{($0.y,$0.x)<($1.y,$1.x)})
        }
        func protectedCount(in old:[PatchSourceRow],visible:Set<ProofPoint>?=nil)->Int {
            var remaining=visible ?? Set(manual)
            let prior=remaining
            var count=0
            for row in old {
                guard let point=row.point else{count+=1;continue}
                if prior.contains(point){remaining.remove(point);count+=1}
            }
            return count+remaining.count
        }
        func valid(in bounds:ProofCrop)->Bool {
            guard crop.fits(bounds.width,bounds.height),pins.allSatisfy(bounds.contains),
                  excluded.allSatisfy(bounds.contains) else{return false}
            return marks.allSatisfy{bounds.contains($0.from) && bounds.contains($0.to) && $0.kind.counts.contains($0.count)}
        }
    }
    let imageDigest:String,profileName:String,profileDigest:String,bits:Int
    let mode:Mode,printer:Printer?,assignedSRGB:Bool
    let bounds:ProofCrop?,drawings:Drawings?,requested:Int
    var automatic:Bool?
    var modeLabel:String {mode == .converted ? "Converted sRGB":mode.rawValue}
    func excluding(_ points:Set<ProofPoint>,count:Int)->Self {
        var next=drawings
        next?.exclude(points)
        return Self(imageDigest:imageDigest,profileName:profileName,profileDigest:profileDigest,bits:bits,mode:mode,
                    printer:printer,assignedSRGB:assignedSRGB,bounds:bounds,drawings:next,requested:count,automatic:automatic)
    }
    func valid(rows:[PatchSourceRow])->Bool {
        guard !imageDigest.isEmpty,!profileName.isEmpty,(1...64).contains(bits),
              (1...100_000).contains(requested),!rows.isEmpty,rows.count<=requested,
              (mode == .printer)==(printer != nil) else{return false}
        if let printer {
            guard !printer.digest.isEmpty,!printer.name.isEmpty,!profileDigest.isEmpty,
                  printer.side==nil || printer.side=="A" || printer.side=="B" else{return false}
        }
        guard let bounds,let drawings else{return bounds==nil && drawings==nil && mode != .printer}
        guard bounds.x==0,bounds.y==0,!profileDigest.isEmpty,drawings.valid(in:bounds) else{return false}
        return rows.allSatisfy{row in
            guard let point=row.point else{return row.alpha==nil}
            return bounds.contains(point) && (row.alpha.map{$0>0 && $0<=1} ?? false)
        }
    }
}

extension PatchImageInfo {
    init(legacy:PatchRecipes.SampleSource) {
        self.init(imageDigest:legacy.imageDigest,profileName:legacy.profileName,profileDigest:legacy.profileDigest,bits:legacy.bits,
                  mode:legacy.conversion==nil ? .original:.converted,printer:nil,assignedSRGB:false,
                  bounds:nil,drawings:nil,requested:legacy.rows.count)
    }
}

struct PatchImageInput {
    let url:URL,digest:String,original:OriginalProofImage,preview:CGImage
    init(_ url:URL,expected:String?,progress:Progress?=nil)throws {
        self.url=url
        digest=try OpenWork.stream(url,progress:progress).digest
        if let expected,digest != expected {throw WorkError("This image differs from the one sampled. Locate the original or add the new file as another source.")}
        let pixels=try ProofPixels(url,assumeSRGB:true)
        original=pixels.artwork
        preview=try pixels.originalImage()
    }
    func samples(name:String,editing source:PatchSource?,drawings:PatchImageInfo.Drawings,requested:Int,
                 mode:PatchImageInfo.Mode,assignSRGB:Bool,printer:PatchImageInfo.Printer?,profile:WorkICC?,
                 auto:Bool=true,cancelled:()->Bool)throws->(PatchSource,[NativeProofSample]) {
        if cancelled(){throw CancellationError()}
        guard drawings.valid(in:original.full) else{throw WorkError("The crop or drawings fall outside the original image.")}
        guard !original.assignedSRGB || mode == .original || assignSRGB else{throw WorkError("Confirm the sRGB assignment before converting untagged values.")}
        if let saved=source?.image {
            guard digest==saved.imageDigest,saved.profileDigest.isEmpty || original.profileDigest==saved.profileDigest else{
                throw WorkError("Locate the original image with its original source profile.")
            }
        }
        let manual=drawings.manual,old=source?.rows ?? []
        let pinned=try original.nativeSamples(manual,tileEdge:512,cancelled:cancelled).filter{$0.alpha>0}
        let protected=drawings.protectedCount(in:old,visible:Set(pinned.map(\.point)))
        guard requested>=protected else{throw WorkError("Keep at least \(protected) patches or remove a drawing first.")}
        guard (1...100_000).contains(requested) else{throw WorkError("Request 1–100,000 samples.")}
        // A traversal for a reduced count lands on other pixels, so unchanged settings keep the accepted points
        let automatic:[ProofPoint]
        if let saved=source?.image,saved.drawings==drawings,saved.requested==requested,saved.mode==mode,(saved.automatic ?? auto)==auto,mode != .printer || saved.printer==printer {
            var placed=Set(manual)
            automatic=old.compactMap(\.point).filter{placed.insert($0).inserted}
        }else{
            automatic=try original.automaticPoints(in:drawings.crop,excluding:manual+drawings.excluded,count:auto ? requested-protected:0,
                                                   compositeOnWhite:mode == .printer,cancelled:cancelled)
        }
        let samples=try pinned+original.nativeSamples(automatic,tileEdge:512,cancelled:cancelled).filter{$0.alpha>0}
        guard !samples.isEmpty else{throw WorkError("No visible samples. Move the crop or add a point on the image.")}
        if cancelled(){throw CancellationError()}
        let rgb:[[Double]]
        switch mode {
        case .original,.converted:
            guard (original.channels==3)==(mode == .original) else{throw WorkError("Use Original RGB for RGB images or convert gray and CMYK to sRGB.")}
            rgb=try original.targetRGB(samples,convertToSRGB:mode == .converted)
        case .printer:
            guard let printer,let profile,profile.digest==printer.digest,profile.purpose=="Printer output" else{
                throw WorkError("Choose the original RGB printer ICC or select another profile to recalculate the patches.")
            }
            let transform=try ProofDeviceTransform(source:original.taggedProfile,printer:profile,intent:printer.intent,bpc:printer.bpc)
            // Match Proof by compositing on source white before the printer transform
            var values=[Float]()
            for sample in samples {
                if cancelled(){throw CancellationError()}
                values += sample.onWhite
            }
            let recipes=try transform.recipes(values)
            rgb=samples.indices.map{i in recipes[i*3..<i*3+3].map{Double($0)/65535}}
        }
        guard rgb.allSatisfy({$0.count==3 && $0.allSatisfy{(0...1).contains($0)}}) else{throw WorkError("These samples exceed the target’s RGB range.")}
        let lookup=Dictionary(uniqueKeysWithValues:samples.indices.map{(samples[$0].point,$0)})
        var remaining=Set(lookup.keys)
        func row(_ i:Int,id:String=UUID().uuidString)->PatchSourceRow {
            PatchSourceRow(id:id,rgb:rgb[i],point:samples[i].point,alpha:Double(samples[i].alpha))
        }
        // A legacy row without a point can be a hand edit between sampled pixels
        let sameConversion=source?.image?.mode==mode && (mode != .printer || source?.image?.printer==printer)
        var rows=old.compactMap{prior->PatchSourceRow? in
            guard let point=prior.point else{return prior}
            guard let index=lookup[point] else{return nil}
            remaining.remove(point)
            if sameConversion,prior.alpha != nil {return prior}
            return row(index,id:prior.id)
        }
        for i in samples.indices where remaining.contains(samples[i].point){rows.append(row(i))}
        let info=PatchImageInfo(imageDigest:digest,profileName:original.sourceName,profileDigest:original.profileDigest,
            bits:original.image.bitmapInfo.contains(.floatComponents) ? 32:original.image.bitsPerComponent,mode:mode,printer:mode == .printer ? printer:nil,
            assignedSRGB:original.assignedSRGB && assignSRGB,bounds:original.full,drawings:drawings,requested:requested,automatic:auto)
        let result=PatchSource(id:source?.id ?? UUID().uuidString,name:name,kind:.image,rows:rows,image:info)
        return (result,rows.compactMap{$0.point.flatMap{lookup[$0]}.map{samples[$0]}})
    }
}
