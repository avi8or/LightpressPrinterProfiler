import AppKit
import ColorSync
import SwiftUI

struct ProofSampleTargetDraft {
    let name:String,sourceProfileName:String,sourceProfileDigest:String,rgb:[[Double]]
    let imageDigest:String,bitsPerComponent:Int
    let points:[ProofPoint],alpha:[Double],conversion:String?
}

enum ProofDrawing:Hashable {
    case pin(Int),mark(Int)

    func afterCrop(_ area:ProofCrop,pins:[ProofPoint],marks:[ProofMark])->ProofDrawing? {
        switch self {
        case .pin(let index) where pins.indices.contains(index) && area.contains(pins[index]):
            return .pin(pins.prefix(index).filter(area.contains).count)
        case .mark(let index) where marks.indices.contains(index) && area.contains(marks[index]):
            return .mark(marks.prefix(index).filter(area.contains).count)
        default:return nil
        }
    }

    func following(pins:[ProofPoint],marks:[ProofMark],in pair:ProofPair)->ProofDrawing? {
        switch self {
        case .pin(let i) where pins.indices.contains(i):
            return pair.points.firstIndex(of:pins[i]).map(ProofDrawing.pin)
        case .mark(let i) where marks.indices.contains(i):
            let prior=marks[i],next=pair.marks ?? []
            if let same=next.firstIndex(of:prior){return .mark(same)}
            // A shared pixel can be removed from several lines without deleting the lines.
            let matches=next.indices.filter{index in
                let m=next[index]
                return m.kind==prior.kind && m.from==prior.from && m.to==prior.to && m.count==prior.count
            }
            return matches.count==1 ? .mark(matches[0]):nil
        default:return nil
        }
    }

    func removing(_ item:ProofDrawing)->ProofDrawing? {
        if item==self{return nil}
        switch (self,item) {
        case (.pin(let i),.pin(let j)) where i>j:return .pin(i-1)
        case (.mark(let i),.mark(let j)) where i>j:return .mark(i-1)
        default:return self
        }
    }
}

extension ProofMark {
    var requested:Int {kind == .line ? count:count*count}
    var spacing:String {
        let w=Double(abs(to.x-from.x)),h=Double(abs(to.y-from.y))
        func number(_ value:Double)->String {
            value>0 && value<0.1 ? "<0.1":value.formatted(.number.precision(.fractionLength(1)))
        }
        if kind == .area {return number((w+1)/Double(count))+" × "+number((h+1)/Double(count))+" px"}
        return number(hypot(w,h)/Double(count-1))+" px"
    }
    var descriptionForSampling:String {"\(requested) requested · \(spacing) spacing"}
}

struct NativeProofSample:Identifiable {
    let point:ProofPoint,channels:[Float],alpha:Float,color:NSColor?
    var id:ProofPoint {point}
    var onWhite:[Float] {
        guard alpha<1 else{return channels}
        let paper:Float=channels.count==4 ? 0:1
        return channels.map{$0*alpha+(1-alpha)*paper}
    }
    var text:String {channels.map{String(format:"%.5g",$0)}.joined(separator:"  ")+(alpha<1 ? String(format:"  · α %.3g",alpha):"")}
}

extension OriginalProofImage {
    private struct NativeTile {
        let bounds:ProofCrop
        let sample:(_ point:ProofPoint,_ stored:ProofPoint)throws->NativeProofSample
    }
    private func storedPoint(_ point:ProofPoint)->ProofPoint {
        let p=Self.raw(point.x,point.y,orientation:orientation,width:image.width,height:image.height)
        return ProofPoint(x:p.x,y:p.y)
    }
    private func nativeTile(at origin:ProofPoint,edge:Int)throws->NativeTile {
        let n=channels
        let hasAlpha=[.premultipliedLast,.premultipliedFirst,.first,.last,.alphaOnly].contains(image.alphaInfo)
        let separateAlpha=hasAlpha && n==1
        let alphaSlot=(hasAlpha && !separateAlpha) || n==3,stride=n+(alphaSlot ? 1:0)
        let alphaInfo:CGImageAlphaInfo=alphaSlot ? .premultipliedLast:.none
        let info=CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue | alphaInfo.rawValue
        let w=min(edge,image.width-origin.x),h=min(edge,image.height-origin.y),rect=CGRect(x:origin.x,y:origin.y,width:w,height:h)
        guard let part=image.cropping(to:rect) else{throw WorkError("Couldn’t read a \(w) × \(h) pixel region from the source. Reopen the original artwork and select the sample again.")}
        func draw(over background:Float)throws->[Float] {
            var values=[Float](repeating:background,count:w*h*stride)
            try values.withUnsafeMutableBytes{buffer in
                guard let ctx=CGContext(data:buffer.baseAddress,width:w,height:h,bitsPerComponent:32,bytesPerRow:w*stride*4,space:space,bitmapInfo:info) else{
                    throw WorkError("Convert the image to a supported channel and transparency format before sampling.")
                }
                ctx.setBlendMode(separateAlpha ? .normal:.copy);ctx.interpolationQuality = .none;ctx.draw(part,in:CGRect(x:0,y:0,width:w,height:h))
            }
            return values
        }
        // Quartz float gray lacks an alpha slot, so the difference over white and black gives 1 − α
        let values=try draw(over:0),white=try separateAlpha ? draw(over:1):nil
        return NativeTile(bounds:ProofCrop(x:origin.x,y:origin.y,width:w,height:h)){[values,space] point,p in
            let offset=((p.y-origin.y)*w+p.x-origin.x)*stride
            let a=white.map{max(0,min(1,1-($0[offset]-values[offset])))} ?? (alphaSlot ? values[offset+n]:1)
            let components=values[offset..<offset+n].map{a>0 ? $0/a:0}
            guard a.isFinite,components.allSatisfy(\.isFinite) else{throw WorkError("A color channel in the image contains an invalid number.")}
            let color=CGColor(colorSpace:space,components:components.map(CGFloat.init)+[CGFloat(a)]).flatMap{NSColor(cgColor:$0)}
            return NativeProofSample(point:point,channels:components,alpha:a,color:color)
        }
    }
    /// Center the cached tile on a miss to avoid repeated decodes near a boundary while dragging
    func pointReader()->(ProofPoint)->NativeProofSample? {
        var tile:NativeTile?
        let edge=512
        return {point in
            guard full.contains(point) else{return nil}
            let p=storedPoint(point)
            if tile?.bounds.contains(p) != true {
                let x=max(0,min(p.x-edge/2,image.width-edge)),y=max(0,min(p.y-edge/2,image.height-edge))
                tile=try? nativeTile(at:ProofPoint(x:x,y:y),edge:edge)
            }
            return try? tile?.sample(point,p)
        }
    }
    /// Returns source channels and alpha in request order, unpremultiplying visible colors and zeroing transparent ones
    func nativeSamples(_ points:[ProofPoint],tileEdge edge:Int=64,cancelled:()->Bool={false})throws->[NativeProofSample] {
        guard points.allSatisfy(full.contains) else{throw WorkError("A sample falls outside the original image.")}
        var tiles=[ProofPoint:[(Int,ProofPoint)]]()
        for (index,point) in points.enumerated(){
            let raw=storedPoint(point)
            tiles[ProofPoint(x:raw.x/edge*edge,y:raw.y/edge*edge),default:[]].append((index,raw))
        }
        var entries=[NativeProofSample?](repeating:nil,count:points.count)
        for (origin,pixels) in tiles {
            if cancelled(){throw CancellationError()}
            let tile=try nativeTile(at:origin,edge:edge)
            for (index,p) in pixels {
                entries[index]=try tile.sample(points[index],p)
            }
        }
        return entries.compactMap{$0}
    }
    func targetRGB(_ samples:[NativeProofSample],convertToSRGB:Bool)throws->[[Double]] {
        guard !samples.isEmpty,samples.allSatisfy({$0.channels.count==channels && $0.channels.allSatisfy(\.isFinite)}) else{throw WorkError("Choose valid source pixels for the target.")}
        if channels==3{return samples.map{$0.channels.map(Double.init)}}
        guard convertToSRGB,let data=CGColorSpace(name:CGColorSpace.sRGB)?.copyICCData() else{throw WorkError("Choose an RGB conversion for these source colors.")}
        let output=try WorkICC(data:data as Data,fallbackName:"sRGB"),intent=kColorSyncRenderingIntentRelative!
        guard let transform=ColorSyncTransformCreate([step(source,kColorSyncTransformDeviceToPCS,intent),step(output.profile,kColorSyncTransformPCSToDevice,intent)] as CFArray,nil)?.takeRetainedValue() else{
            throw WorkError("ColorSync couldn’t create an sRGB transform from “\(sourceName)”. Check the embedded ICC profile or open an RGB copy.")
        }
        let input=samples.flatMap(\.channels)
        var rgb=[Float](repeating:.nan,count:samples.count*3)
        guard ColorSyncTransformConvert(transform,samples.count,1,&rgb,kColorSync32BitFloat,0,rgb.count*4,input,kColorSync32BitFloat,0,input.count*4,nil),
              rgb.allSatisfy(\.isFinite) else{throw WorkError("ColorSync couldn’t convert \(samples.count) samples from “\(sourceName)” to sRGB. Check the embedded profile or sample an RGB copy.")}
        return samples.indices.map{i in rgb[i*3..<i*3+3].map{Double(max(0,min(1,$0)))}}
    }
}

struct ProofDrawingItem:Identifiable {
    let id:ProofDrawing,title:String,count:Int?,kind:ProofMark.Kind?
}
final class ProofSamplePanelModel:ObservableObject {
    @Published var drawings=[ProofDrawingItem]()
    @Published var selection:ProofDrawing?
    @Published var entries=[NativeProofSample]()
    @Published var allEntries=[NativeProofSample]()
    @Published var geometry=""
    @Published var selectedPixel:ProofPoint?
    @Published var colorPage=0
    @Published var caption=""
    @Published var canMake=false
    @Published var reviewingGrid=false
    var targetCount:Int {allEntries.lazy.filter{$0.alpha>0}.count}
    var targetScope:String {
        guard !allEntries.isEmpty else{return "Target uses all drawings"}
        let n=targetCount
        return "Target uses all drawings · "+(n==1 ? "1 patch":"\(n) patches")
    }
    var transparencyNote:String {
        let n=allEntries.count-targetCount
        return n==0 ? "":n==1 ? "Target skips 1 fully transparent pixel.":"Target skips \(n) fully transparent pixels."
    }
    @Published var typed=""
    @Published var error=""
    var choose:(ProofDrawing)->Void={_ in},changeCount:(Int)->Void={_ in},remove:()->Void={},exclude:(ProofPoint)->Void={_ in},make:()->Void={}
    var add:()->Void={},edit:()->Void={},deselect:()->Void={},clear:()->Void={},review:()->Void={}
    var current:ProofDrawingItem? {drawings.first{$0.id==selection}}

    func reconcilePixel(reviewingAll:Bool=false) {
        let available=reviewingAll ? allEntries:entries
        guard let selectedPixel,available.contains(where:{$0.point==selectedPixel}) else{
            self.selectedPixel=entries.first?.point ?? available.first?.point
            colorPage=0
            return
        }
    }
}
struct ProofSamplePanel:View {
    @ObservedObject var model:ProofSamplePanelModel
    @FocusState private var editing:Bool
    private func sync(){model.typed=model.current?.count.map(String.init) ?? "";model.error=""}
    private func commit(){
        guard let item=model.current,let kind=item.kind else{return}
        guard let n=Int(model.typed.trimmingCharacters(in:.whitespaces)),kind.counts.contains(n) else{
            model.error="Enter \(kind.counts.lowerBound)–\(kind.counts.upperBound). The target supports up to 100,000 patches.";return
        }
        model.error="";if n != item.count {model.changeCount(n)}
    }
    private var selection:some View {
        VStack(alignment:.leading,spacing:8){
            HStack {
                Picker("Drawing",selection:Binding(get:{model.selection},set:{if let id=$0 {model.choose(id)}else{model.deselect()}})){
                    Text("All drawings").tag(nil as ProofDrawing?)
                    ForEach(model.drawings){d in Text(d.title).tag(Optional(d.id))}
                }.labelsHidden().accessibilityLabel("Selected drawing")
                Button{model.remove()} label:{Image(systemName:"trash")}.help("Delete drawing").accessibilityLabel("Delete drawing")
                    .disabled(model.selection==nil)
            }
            if let kind=model.current?.kind {
                HStack {
                    Text(kind == .line ? "Samples":"Per side")
                    Spacer()
                    TextField("Count",text:$model.typed).frame(width:62).multilineTextAlignment(.trailing)
                        .monospacedDigit().focused($editing).onSubmit{commit()}.onExitCommand{sync();editing=false}
                        .accessibilityLabel(kind == .line ? "Samples on selected line":"Samples per side of selected area")
                }
                Text(model.geometry).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            if model.selection != nil {
                HStack {
                    Button("Edit coordinates…"){model.edit()}
                    Button("Deselect"){model.deselect()}.buttonStyle(.borderless)
                }
            }
        }
    }
    private var target:some View {
        VStack(alignment:.leading,spacing:8) {
            Text(model.targetScope).font(.callout.weight(.semibold)).fixedSize(horizontal:false,vertical:true)
            if model.allEntries.isEmpty {
                Text(model.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }else if !model.transparencyNote.isEmpty {
                Text(model.transparencyNote).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Button("Review samples and target…"){model.review()}
            Button("Create Target"){commit();if model.error.isEmpty && !model.reviewingGrid {model.make()}}
                .help(model.targetScope).accessibilityHint(model.targetScope)
                .buttonStyle(.borderedProminent).disabled(!model.canMake)
        }.disabled(model.reviewingGrid).padding(.top,4)
    }
    private var swatches:some View {
        GeometryReader { geometry in
            let count=model.entries.count
            let columns=max(1,Int((geometry.size.width-54)/24))
            let lastPage=max(0,(count-1)/columns),page=min(model.colorPage,lastPage)
            let start=page*columns,end=min(count,start+columns)
            HStack(spacing:4){
                ForEach(model.entries[start..<end]){entry in
                    Button{model.selectedPixel=entry.point} label:{
                        RoundedRectangle(cornerRadius:3).fill(Color(nsColor:entry.color ?? .clear))
                            .overlay{RoundedRectangle(cornerRadius:3).strokeBorder(model.selectedPixel==entry.point ? Color.accentColor:.secondary,lineWidth:model.selectedPixel==entry.point ? 2:0.7)}
                            .frame(width:20,height:20)
                    }.buttonStyle(.plain).actionCursor().accessibilityLabel("Source channels "+entry.text).help(entry.text)
                        .accessibilityAddTraits(model.selectedPixel==entry.point ? .isSelected:[])
                        .contextMenu{Button("Exclude pixel from all drawings"){model.exclude(entry.point)}}
                }
                if lastPage>0 {
                    Button{model.colorPage=page-1} label:{Image(systemName:"chevron.left")}.disabled(page==0).accessibilityLabel("Previous sample colors")
                    Button{model.colorPage=page+1} label:{Image(systemName:"chevron.right")}.disabled(page==lastPage).accessibilityLabel("Next sample colors")
                }
            }.buttonStyle(.borderless).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
        }.frame(height:24)
    }
    @ViewBuilder private var channel:some View {
        if let pixel=model.selectedPixel,let entry=model.entries.first(where:{$0.point==pixel}){
            HStack(spacing:5){
                VStack(alignment:.leading,spacing:3){
                    Text("X \(pixel.x)    Y \(pixel.y)").foregroundStyle(.secondary)
                    Text(entry.text).textSelection(.enabled)
                }.monospacedDigit()
                Button{model.exclude(pixel)} label:{Image(systemName:"minus.circle")}.buttonStyle(.borderless)
                    .help("Exclude pixel from all drawings").accessibilityLabel("Exclude pixel from all drawings")
            }
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:8){
            Text("Drawings").font(.system(size:15,weight:.semibold)).accessibilityAddTraits(.isHeader)
            if !model.drawings.isEmpty {
                selection
                if !model.error.isEmpty{Text(model.error).font(.caption).foregroundStyle(.red)}
                if !model.entries.isEmpty{swatches}
                channel
                if !model.allEntries.isEmpty {Text(model.caption).font(.caption).foregroundStyle(.secondary)}
            }else{
                Text("Draw on the image to sample its original colors.").foregroundStyle(.secondary)
            }
            Button("Add drawing by coordinates…"){model.add()}
            if !model.drawings.isEmpty {
                Button("Clear All Drawings",role:.destructive){model.clear()}.buttonStyle(.borderless)
                Divider()
                target
            }
        }.font(.callout).controlSize(.small).frame(maxWidth:.infinity,alignment:.leading).fixedSize(horizontal:false,vertical:true)
        .onAppear{if !editing{sync()}}.onChange(of:model.selection){model.colorPage=0;sync()}.onChange(of:model.current?.count){sync()}
        .onChange(of:editing){if !editing {commit()}}
    }
}
