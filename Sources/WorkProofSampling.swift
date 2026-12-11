import AppKit
import ColorSync
import SwiftUI

struct ProofSampleTargetDraft {
    let name:String,sourceProfileName:String,sourceProfileDigest:String,rgb:[[Double]]
    let imageDigest:String,bitsPerComponent:Int
    let points:[ProofPoint],alpha:[Double],conversion:String?
}

enum ProofDrawing:Hashable {case pin(Int),mark(Int)}

struct NativeProofSample:Identifiable {
    let point:ProofPoint,channels:[Float],alpha:Float,color:NSColor?
    var id:ProofPoint {point}
    var text:String {channels.map{String(format:"%.5g",$0)}.joined(separator:"  ")+(alpha<1 ? String(format:"  · α %.3g",alpha):"")}
}

extension OriginalProofImage {
    /// Decode requested pixels in bounded tiles. ColorSync proof/display transforms never enter this path.
    func nativeSamples(_ points:[ProofPoint],cancelled:()->Bool={false})throws->[NativeProofSample] {
        guard points.allSatisfy(full.contains) else{throw WorkError("A sample falls outside the original image.")}
        let edge=64,n=channels
        let hasAlpha=[.premultipliedLast,.premultipliedFirst,.first,.last,.alphaOnly].contains(image.alphaInfo)
        let alphaSlot=hasAlpha || n==3,stride=n+(alphaSlot ? 1:0)
        let alphaInfo:CGImageAlphaInfo=alphaSlot ? .premultipliedLast:.none
        let info=CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue | alphaInfo.rawValue
        var tiles=[ProofPoint:[(Int,ProofPoint)]]()
        for (index,point) in points.enumerated(){
            let raw=Self.raw(point.x,point.y,orientation:orientation,width:image.width,height:image.height)
            tiles[ProofPoint(x:raw.x/edge*edge,y:raw.y/edge*edge),default:[]].append((index,ProofPoint(x:raw.x,y:raw.y)))
        }
        var entries=[NativeProofSample?](repeating:nil,count:points.count)
        for (origin,pixels) in tiles {
            if cancelled(){throw CancellationError()}
            let w=min(edge,image.width-origin.x),h=min(edge,image.height-origin.y),rect=CGRect(x:origin.x,y:origin.y,width:w,height:h)
            guard let part=image.cropping(to:rect) else{throw WorkError("Cannot read the selected source pixels.")}
            var values=[Float](repeating:0,count:w*h*stride)
            try values.withUnsafeMutableBytes{buffer in
                guard let ctx=CGContext(data:buffer.baseAddress,width:w,height:h,bitsPerComponent:32,bytesPerRow:w*stride*4,space:space,bitmapInfo:info) else{
                    throw WorkError("This source channel and alpha format cannot be sampled without conversion.")
                }
                ctx.setBlendMode(.copy);ctx.interpolationQuality = .none;ctx.draw(part,in:CGRect(x:0,y:0,width:w,height:h))
            }
            for (index,p) in pixels {
                let offset=((p.y-origin.y)*w+p.x-origin.x)*stride,a=alphaSlot ? values[offset+n]:1
                let components=values[offset..<offset+n].map{a>0 ? $0/a:0}
                guard a.isFinite,components.allSatisfy(\.isFinite) else{throw WorkError("The source has a nonfinite channel value.")}
                let color=CGColor(colorSpace:space,components:components.map(CGFloat.init)+[CGFloat(a)]).flatMap{NSColor(cgColor:$0)}
                entries[index]=NativeProofSample(point:points[index],channels:components,alpha:a,color:color)
            }
        }
        return entries.compactMap{$0}
    }
    func targetRGB(_ samples:[NativeProofSample],convertToSRGB:Bool)throws->[[Double]] {
        if channels==3{return samples.map{$0.channels.map(Double.init)}}
        guard convertToSRGB,let data=CGColorSpace(name:CGColorSpace.sRGB)?.copyICCData() else{throw WorkError("Choose an RGB conversion for these source colors.")}
        let output=try WorkICC(data:data as Data,fallbackName:"sRGB"),intent=kColorSyncRenderingIntentRelative!
        guard let transform=ColorSyncTransformCreate([step(source,kColorSyncTransformDeviceToPCS,intent),step(output.profile,kColorSyncTransformPCSToDevice,intent)] as CFArray,nil)?.takeRetainedValue() else{
            throw WorkError("Cannot convert the source to sRGB.")
        }
        let input=samples.flatMap(\.channels)
        var rgb=[Float](repeating:0,count:samples.count*3)
        guard ColorSyncTransformConvert(transform,samples.count,1,&rgb,kColorSync32BitFloat,0,rgb.count*4,input,kColorSync32BitFloat,0,input.count*4,nil) else{throw WorkError("Source-to-sRGB conversion failed.")}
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
    @Published var selectedPixel:ProofPoint?
    @Published var colorPage=0
    @Published var caption=""
    @Published var canMake=false
    @Published var typed=""
    @Published var error=""
    var choose:(ProofDrawing)->Void={_ in},changeCount:(Int)->Void={_ in},remove:()->Void={},exclude:(ProofPoint)->Void={_ in},make:()->Void={}
    var current:ProofDrawingItem? {drawings.first{$0.id==selection}}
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
        HStack(spacing:7){
            Picker("Drawing",selection:Binding(get:{model.selection},set:{if let id=$0 {model.choose(id)}})){
                ForEach(model.drawings){d in Text(d.title).tag(Optional(d.id))}
            }.labelsHidden().accessibilityLabel("Selected drawing")
            if let kind=model.current?.kind {
                Text(kind == .line ? "Samples":"Per side")
                TextField("Count",text:$model.typed).frame(width:52).focused($editing).onSubmit{commit()}
                    .accessibilityLabel(kind == .line ? "Samples on selected line":"Samples per side of selected area")
            }
            Button{model.remove()} label:{Image(systemName:"trash")}.help("Delete drawing").accessibilityLabel("Delete drawing")
        }
    }
    private var target:some View {
        Button("Create Target from Samples"){commit();if model.error.isEmpty{model.make()}}
            .buttonStyle(.borderedProminent).disabled(!model.canMake)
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
                    }.buttonStyle(.plain).accessibilityLabel("Source channels "+entry.text).help(entry.text)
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
            HStack(spacing:5){Text(entry.text).monospacedDigit().textSelection(.enabled)
                Button{model.exclude(pixel)} label:{Image(systemName:"minus.circle")}.buttonStyle(.borderless).help("Remove this sample").accessibilityLabel("Remove this sample")}
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:5){
            if !model.drawings.isEmpty {
                ViewThatFits(in:.horizontal){
                    HStack{selection;Spacer();target}
                    VStack(alignment:.leading){selection;target}
                }
                if !model.error.isEmpty{Text(model.error).font(.caption).foregroundStyle(.red)}
                if !model.entries.isEmpty{swatches}
                ViewThatFits(in:.horizontal){
                    HStack{channel;Text(model.caption).foregroundStyle(.secondary)}.fixedSize(horizontal:true,vertical:false)
                    VStack(alignment:.leading){channel;Text(model.caption).foregroundStyle(.secondary)}
                }.font(.caption)
            }else{
                ViewThatFits(in:.horizontal){
                    HStack{Text("Draw on the image to sample its original colors.").foregroundStyle(.secondary);Spacer();target}
                    VStack(alignment:.leading){Text("Draw on the image to sample its original colors.");target}
                }
            }
        }.font(.callout).controlSize(.small).frame(maxWidth:.infinity,alignment:.leading)
        .onAppear{if !editing{sync()}}.onChange(of:model.selection){model.colorPage=0;sync()}.onChange(of:model.current?.count){sync()}
        .onChange(of:editing){if !editing {commit()}}
    }
}
struct ProofHighlightTargetButton:View {
    @ObservedObject var model:ProofSamplePanelModel
    var body:some View {
        Button("Create Target from Samples"){model.make()}.controlSize(.small).disabled(!model.canMake)
    }
}
private final class ProofHelpVisibility:ObservableObject {@Published var showing=false}
struct ProofSettingHelp:View {
    let title:String,detail:String
    @StateObject private var visibility=ProofHelpVisibility()
    var body:some View {
        Button{visibility.showing.toggle()} label:{Image(systemName:"info.circle")}.buttonStyle(.borderless)
            .accessibilityLabel("About "+title).help("About "+title)
            .popover(isPresented:$visibility.showing){VStack(alignment:.leading,spacing:6){Text(title).font(.headline);Text(detail)}.frame(width:235).padding()}
    }
}
