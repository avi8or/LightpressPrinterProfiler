import SwiftUI
import UniformTypeIdentifiers

struct PatchImageProof {
    struct Output:Equatable {
        var printer:PatchImageInfo.Printer
        let url:URL?
        var title:String {(printer.side.map{"Proof "+$0+" · "} ?? "")+printer.name}
    }
    let url:URL?,digest:String?,crop:ProofCrop?,pins:[ProofPoint],marks:[ProofMark]
    let outputs:[Output],printSide:String
}

/// Editing a sampling copy leaves the active Proof drawings and settings intact
final class PatchImageSampler:ObservableObject {
    static func present(in window:NSWindow,browser:ProfileBrowser,editing:PatchSource?,apply:@escaping(PatchSource)->Void) {
        let model=open(in:window,proof:browser.patchImageProof,editing:editing,apply:apply)
        if let url=model.proof.url,model.proof.digest==editing?.image?.imageDigest,editing != nil {
            model.load(url,fromProof:true)
        }else if model.proof.url==nil || editing != nil {model.chooseImage()}
    }
    fileprivate static func open(in window:NSWindow,proof:PatchImageProof,editing:PatchSource?,apply:@escaping(PatchSource)->Void)->PatchImageSampler {
        let sheet=NSWindow(contentRect:.zero,styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        let model=PatchImageSampler(sheet:sheet,proof:proof,editing:editing)
        sheet.title="Image Samples"
        sheet.contentViewController=NSHostingController(rootView:PatchImageEditor(model:model))
        sheet.contentMinSize=NSSize(width:656,height:412)
        sheet.fitOpeningContent(.init(width:960,height:660),relativeTo:window)
        window.beginSheet(sheet){answer in
            model.cancelJobs();sheet.contentViewController=nil
            if answer == .OK,let source=model.result {apply(source)}
        }
        return model
    }

    private weak var sheet:NSWindow?
    private let queue=OperationQueue(),editing:PatchSource?
    fileprivate let proof:PatchImageProof
    private var progress:Progress?,pending:BlockOperation?
    @Published fileprivate var input:PatchImageInput?
    @Published fileprivate var drawings=PatchImageInfo.Drawings(crop:.init(x:0,y:0,width:1,height:1),pins:[],marks:[]) {didSet{
        if reviewing {return}
        if auto {refresh()}else{requested=String(protected)}
    }}
    @Published fileprivate var auto=true {didSet{requested=String(auto ? max(100,protected):protected)}}
    @Published fileprivate var name=""
    @Published fileprivate var requested="" {didSet{if !reviewing {refresh()}}}
    @Published fileprivate var mode:PatchImageInfo.Mode? {didSet{refresh()}}
    @Published fileprivate var assigned=false {didSet{refresh()}}
    @Published fileprivate var output:PatchImageProof.Output? {didSet{refresh()}}
    @Published fileprivate var tool=ProofTool.point
    @Published fileprivate var cropping=false
    @Published fileprivate var selection:ProofDrawing? {didSet{selectSample()}}
    @Published fileprivate var status=""
    @Published fileprivate var loading=false
    @Published fileprivate var reviewing=false {didSet{
        if reviewing,let result {draft=PatchSampleDraft(source:result,samples:review.allEntries)}
        else{draft=nil;if result?.rows.isEmpty==true {result=nil}}
    }}
    @Published fileprivate var draft:PatchSampleDraft?
    @Published fileprivate var result:PatchSource?
    fileprivate let review=ProofSamplePanelModel()
    @Published fileprivate var automatic=[ProofPoint]()
    fileprivate var protected:Int {drawings.protectedCount(in:editing?.rows ?? [])}
    fileprivate var originalName:String? {editing?.name}
    fileprivate var sourceName:String {name.trimmingCharacters(in:.whitespacesAndNewlines)}
    fileprivate var canUseProof:Bool {editing==nil && proof.url != nil && proof.digest != nil}

    private init(sheet:NSWindow,proof:PatchImageProof,editing:PatchSource?) {
        self.sheet=sheet;self.proof=proof;self.editing=editing
        queue.maxConcurrentOperationCount=1;queue.qualityOfService = .userInitiated
        review.exclude={[weak self] pixel in self?.exclude(pixel)}
    }
    private func cancelJobs(){
        progress?.cancel();pending?.cancel();pending=nil
    }
    private func perform<T>(_ label:String,at url:URL?=nil,delay:Double=0,work:@escaping(Progress)throws->T,then:@escaping(T)->Void){
        cancelJobs()
        let task=BlockOperation(),token=Progress(totalUnitCount:-1)
        progress=token;pending=task;status=label
        task.addExecutionBlock{[weak self] in
            let outcome=Result{try work(token)}
            DispatchQueue.main.async{[weak self] in
                guard let self,self.progress===token,!token.isCancelled else{return}
                self.loading=false
                do{then(try outcome.get())}catch{self.status=failureDetail(error,at:url);self.result=nil;self.reviewing=false}
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+delay){[weak self] in
            if !task.isCancelled {self?.queue.addOperation(task)}
        }
    }
    fileprivate func chooseImage(){
        guard let sheet else{return}
        let panel=NSOpenPanel();panel.allowedContentTypes=[.image]
        panel.message=editing.map{"Locate the original image for “"+$0.name+"”."} ?? "Choose an image to sample."
        panel.beginSheetModal(for:sheet){[weak self] response in
            if response == .OK,let url=panel.url {self?.load(url,fromProof:false)}
        }
    }
    fileprivate func load(_ url:URL,fromProof:Bool){
        let expected=editing?.image?.imageDigest ?? (fromProof ? proof.digest:nil)
        loading=true;input=nil;result=nil;selection=nil;automatic=[]
        perform("Reading image…",at:url,work:{try PatchImageInput(url,expected:expected,progress:$0)}){[weak self] loaded in
            guard let self else{return}
            let saved=self.editing?.image,original=loaded.original
            self.name=self.editing?.name ?? url.lastPathComponent
            self.drawings=saved?.drawings ?? .init(crop:fromProof && saved==nil ? self.proof.crop ?? original.full:original.full,
                pins:self.editing?.rows.compactMap(\.point) ?? (fromProof ? self.proof.pins:[]),marks:fromProof && saved==nil ? self.proof.marks:[])
            let n=self.protected
            self.auto=saved?.automatic ?? saved.map{$0.requested>n} ?? (n==0)
            self.requested=String(saved?.requested ?? (n==0 ? 100:n))
            if let printer=saved?.printer {
                self.output = .init(printer:printer,url:self.proof.outputs.first{$0.printer.digest==printer.digest}?.url)
            }else{self.output=self.proof.outputs.first{$0.printer.side==self.proof.printSide}}
            self.mode=saved?.mode ?? (self.output==nil ? nil:.printer)
            self.assigned=saved?.assignedSRGB ?? false
            self.input=loaded;self.refresh()
        }
    }
    fileprivate func choosePrinter(){
        guard let sheet else{return}
        let panel=NSOpenPanel();panel.allowedContentTypes=["icc","icm"].compactMap{UTType(filenameExtension:$0)}
        panel.beginSheetModal(for:sheet){[weak self] answer in
            guard let self,answer == .OK,let url=panel.url else{return}
            do {
                let icc=try WorkICC(url)
                guard icc.purpose=="Printer output",icc.space=="RGB " else{throw WorkError("Choose an RGB printer output profile.")}
                let kept=self.editing?.image?.printer
                let printer=kept?.digest==icc.digest ? kept!:PatchImageInfo.Printer(name:icc.name,digest:icc.digest,side:nil,intent:.relative,bpc:false)
                self.output = .init(printer:printer,url:url);self.mode = .printer
            }catch{failureAlert(error,operation:"Couldn’t use this printer profile",at:url).beginSheetModal(for:sheet)}
        }
    }
    private func refresh(){
        guard let input else{return}
        cancelJobs();result=nil;automatic=[];review.canMake=false
        guard let mode else{status="Choose which RGB values to use.";return}
        guard let count=Int(requested),(1...100_000).contains(count) else{status="Request 1–100,000 samples.";return}
        let geometry=drawings,printer=output,prior=editing,assign=assigned,fill=auto
        if mode == .printer {
            guard printer?.url != nil else{status="Locate the printer ICC or choose another conversion.";return}
            if input.original.assignedSRGB && !assign {status="Confirm sRGB before converting this untagged image.";return}
        }
        perform("Sampling original pixels…",delay:0.18,work:{token in
            let profile=try mode == .printer ? printer?.url.map{try WorkICC($0)}:nil
            return try input.samples(name:input.url.lastPathComponent,editing:prior,drawings:geometry,requested:count,
                mode:mode,assignSRGB:assign,printer:printer?.printer,profile:profile,auto:fill,cancelled:{token.isCancelled})
        }){[weak self] result in
            guard let self else{return}
            let (source,samples)=result,manual=Set(geometry.manual)
            self.automatic=samples.map(\.point).filter{!manual.contains($0)}
            self.review.allEntries=samples
            if !samples.contains(where:{$0.point==self.review.selectedPixel}) {self.review.selectedPixel=samples.first?.point}
            self.selectSample();self.review.canMake=true
            self.status="\(count) requested · \(source.rows.count) usable · \(self.automatic.count) automatic"
            self.result=source
        }
    }
    fileprivate func finish(_ use:Bool){
        guard use,let input else{result=nil;if let sheet {sheet.sheetParent?.endSheet(sheet,returnCode:.cancel)};return}
        guard !loading,var source=result,source.valid,!sourceName.isEmpty else{return}
        loading=true;reviewing=false;source.name=sourceName
        let output=output
        perform("Checking originals…",work:{token in
            guard try OpenWork.stream(input.url,progress:token).digest==input.digest else{throw WorkError("The image changed. Choose the original again.")}
            if let printer=source.image?.printer {
                guard let url=output?.url,try OpenWork.stream(url,progress:token).digest==printer.digest else{throw WorkError("The printer ICC changed. Locate the original again.")}
            }
        }){[weak self] _ in
            guard let self,let sheet=self.sheet else{return}
            self.result=source;sheet.sheetParent?.endSheet(sheet,returnCode:.OK)
        }
    }
    fileprivate func add(from:ProofPoint,to:ProofPoint){
        if cropping {
            drawings.crop = .init(x:min(from.x,to.x),y:min(from.y,to.y),width:abs(from.x-to.x)+1,height:abs(from.y-to.y)+1)
            cropping=false;selection=nil
        }else if let kind=tool.markKind {
            selection = .mark(drawings.marks.count)
            drawings.marks.append(.init(kind:kind,from:from,to:to,count:kind.usual))
        }
    }
    fileprivate func pin(_ point:ProofPoint){
        guard !drawings.pins.contains(point) else{return}
        selection = .pin(drawings.pins.count);drawings.pins.append(point)
    }
    fileprivate func coordinates(_ item:ProofDrawing?){
        guard let sheet,let input else{return}
        let editor=ProofCoordinateEditor(area:input.original.full,pins:drawings.pins,marks:drawings.marks,item:item,
                                         tool:tool,counts:ProofMark.Kind.allCases.map(\.usual))
        editor.begin(in:sheet){[weak self] pins,marks,drawing in
            self?.selection=drawing;self?.drawings.pins=pins;self?.drawings.marks=marks
        }
    }
    fileprivate func remove(){
        guard let item=selection else{return}
        selection=nil
        switch item {
        case .pin(let i):drawings.pins.remove(at:i)
        case .mark(let i):drawings.marks.remove(at:i)
        }
    }
    fileprivate func cropToSelection(){
        guard case .mark(let i)=selection else{return}
        let mark=drawings.marks[i]
        cropping=true;remove();add(from:mark.from,to:mark.to)
    }
    private func selectSample() {
        let points:Set<ProofPoint>
        switch selection {
        case .pin(let i) where drawings.pins.indices.contains(i):points=[drawings.pins[i]]
        case .mark(let i) where drawings.marks.indices.contains(i):points=Set(drawings.marks[i].points)
        default:return
        }
        review.selectedPixel=review.allEntries.first{points.contains($0.point)}?.point
    }
    private func exclude(_ point:ProofPoint) {draft?.exclude(point);showDraft()}
    fileprivate func undoExclusion() {draft?.undo();showDraft()}
    private func showDraft(){
        guard reviewing,let draft,let image=draft.current.image,let next=image.drawings else{return}
        selection=nil;drawings=next;requested=String(image.requested)
        let manual=Set(next.manual)
        automatic=draft.samples.map(\.point).filter{!manual.contains($0)}
        review.allEntries=draft.samples;review.selectedPixel=draft.selected
        result=draft.current;review.canMake=draft.current.valid;status=draft.change
    }
}

extension PatchImageInfo.Printer {
    var summary:String {
        (side.map{"Proof "+$0+" · "} ?? "")+name+" · "+intent.rawValue+" · Black point compensation "+(bpc ? "on":"off")
    }
}

extension PatchImageInfo {
    func comparison(at point:ProofPoint,samples:[NativeProofSample],rows:[PatchSourceRow])->String? {
        guard let sample=samples.first(where:{$0.point==point}),let row=rows.first(where:{$0.point==point}) else{return nil}
        return "X \(point.x)    Y \(point.y)\n"+comparison(sample,row)
    }
    func comparison(_ sample:NativeProofSample,_ row:PatchSourceRow)->String {
        func values(_ rgb:[Double],_ bits:Int)->String {
            guard (1...16).contains(bits) else{return rgb.map{String(format:"%.7g",$0)}.joined(separator:"  ")}
            return rgb.map{String(Int(($0*Double((1<<bits)-1)).rounded()))}.joined(separator:"  ")
        }
        let output=mode == .printer ? 16:mode == .converted ? 32:bits
        let alpha=sample.alpha<1 ? String(format:" · α %.1f%%",sample.alpha*100):""
        return "Source (\(bits)-bit)  "+values(sample.channels.map(Double.init),bits)+alpha+"\n"+modeLabel+" (\(output)-bit)  "+values(row.rgb,output)
    }
}

private struct PatchImageEditor:View {
    @ObservedObject var model:PatchImageSampler
    private var chooser:some View {
        HStack {
            if let input=model.input {
                Text(input.url.lastPathComponent).font(.title2.bold()).lineLimit(1).truncationMode(.middle).help(input.url.path)
                Spacer()
            }
            Button(model.originalName==nil ? "Choose Image…":"Locate Original…"){model.chooseImage()}
            if model.canUseProof,let url=model.proof.url {
                Button("Use Proof Image"){model.load(url,fromProof:true)}
                    .help("Copy the crop and all drawings from "+url.lastPathComponent)
            }
        }.disabled(model.loading)
    }
    private func settings(_ image:OriginalProofImage)->some View {
        VStack(alignment:.leading,spacing:8){
            Text("Patch values").font(.headline).accessibilityAddTraits(.isHeader)
            Picker("Patch values",selection:$model.mode){
                Text("Printer RGB").tag(PatchImageInfo.Mode.printer).disabled(model.output?.url==nil)
                Text("Original RGB").tag(PatchImageInfo.Mode.original).disabled(image.channels != 3)
                if image.channels != 3 {Text("Convert to sRGB").tag(PatchImageInfo.Mode.converted)}
            }.pickerStyle(.radioGroup).labelsHidden()
            if image.channels != 3 {
                Text("This image has no original RGB values. Convert to sRGB uses relative colorimetric intent with black point compensation off.")
            }
            if model.mode == .original {
                Text("Keep the file’s RGB numbers. The same numbers can look different in another color space.")
            }
            if image.assignedSRGB {
                Toggle("Assign sRGB for conversion",isOn:$model.assigned)
            }
            if model.output?.url==nil {
                Text("Printer RGB needs an RGB printer ICC for this printer and paper.")
            }
            if let output=model.output {
                Text(output.printer.summary).textSelection(.enabled)
                if output.printer.side==nil {
                    Picker("Intent",selection:Binding(get:{output.printer.intent},set:{model.output?.printer.intent=$0})){
                        ForEach(ProofIntent.allCases,id:\.self){Text($0.rawValue)}
                    }
                    Toggle("Black point compensation",isOn:Binding(get:{output.printer.bpc},set:{model.output?.printer.bpc=$0}))
                }else if output.url != nil {
                    Button("Use ICC Independently"){model.output?.printer=output.printer.independent}
                        .help("Change intent and compensation here without changing the Proof settings.")
                }
            }
            HStack {
                ForEach(model.proof.outputs.indices,id:\.self){i in
                    let item=model.proof.outputs[i]
                    Button("Proof "+(item.printer.side ?? "")){model.output=item;model.mode = .printer}.help(item.title)
                }
                Button("Choose ICC…"){model.choosePrinter()}
            }
            if model.mode == .printer {
                Text("Use Printer RGB to sample this photo for the selected printer and paper. Print the target with color correction off so the profile applies only once.")
            }
        }
    }
    private func drawings(_ image:OriginalProofImage)->some View {
        let region=model.drawings.crop
        return VStack(alignment:.leading,spacing:8){
            HStack {
                Toggle("Auto",isOn:$model.auto)
                Spacer()
                Text("Requested")
                TextField("Total samples",text:$model.requested).multilineTextAlignment(.trailing).monospacedDigit()
                    .frame(width:64).disabled(!model.auto)
            }
            Text("Auto fills the crop after keeping visible manual samples. Fully transparent points are skipped.")
            Text("X \(region.x)   Y \(region.y)   ·   \(region.width) × \(region.height) px").monospacedDigit()
            Button("Use full image"){model.drawings.crop=image.full}.disabled(region==image.full)
            Divider()
            Picker("Drawing",selection:$model.selection){
                Text("None").tag(nil as ProofDrawing?)
                ForEach(model.drawings.pins.indices,id:\.self){i in Text("Point \(i+1)").tag(ProofDrawing.pin(i))}
                ForEach(model.drawings.marks.indices,id:\.self){i in Text(model.drawings.marks[i].kind.rawValue+" \(i+1)").tag(ProofDrawing.mark(i))}
            }
            if case .mark(let i)=model.selection,model.drawings.marks.indices.contains(i) {
                let mark=model.drawings.marks[i]
                Text(mark.descriptionForSampling).monospacedDigit()
                if mark.kind == .area {Button("Replace area with crop"){model.cropToSelection()}}
            }
            HStack {
                Button("Edit coordinates…"){model.coordinates(model.selection)}.disabled(model.selection==nil)
                Button("Remove"){model.remove()}.disabled(model.selection==nil)
            }
            Button("Add drawing by coordinates…"){model.coordinates(nil)}
        }
    }
    private func editor(_ input:PatchImageInput)->some View {
        let image=input.original
        return HStack(spacing:16){
            VStack(alignment:.leading,spacing:8){
                HStack {
                    Toggle("Crop",isOn:$model.cropping).toggleStyle(.button)
                    ForEach([ProofTool.point,.line,.area],id:\.self){tool in
                        Toggle(tool.rawValue,isOn:Binding(get:{!model.cropping && model.tool==tool},
                            set:{_ in model.cropping=false;model.tool=tool})).toggleStyle(.button)
                    }
                }
                Text(model.cropping ? "Drag a rectangle to limit automatic samples.":model.tool.instruction).font(.callout).foregroundStyle(.secondary)
                PatchImageCanvas(model:model,input:input).id(input.digest).aspectRatio(CGFloat(image.width)/CGFloat(image.height),contentMode:.fit)
                    .frame(maxWidth:.infinity,maxHeight:.infinity).background(Color(nsColor:.controlBackgroundColor))
                Text("\(image.width) × \(image.height) px · \(image.sourceName)").font(.callout).foregroundStyle(.secondary).lineLimit(2).help(image.sourceName)
            }
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:12){
                    LabeledContent("Source name"){TextField("Name",text:$model.name)}
                    drawings(image)
                    Divider()
                    settings(image)
                    if let result=model.result {PatchSampleComparison(review:model.review,source:result)}
                }.font(.callout).controlSize(.small).padding(4)
            }.frame(width:276)
        }.disabled(model.loading)
    }
    var body:some View {
        if model.reviewing,let source=model.result {
            VStack {
                if let draft=model.draft,!draft.change.isEmpty {
                    HStack {
                        Text(draft.change).monospacedDigit()
                        Spacer()
                        Button("Undo Exclusion"){model.undoExclusion()}.keyboardShortcut("z").disabled(!draft.canUndo)
                    }.padding(.horizontal,20).padding(.top,12)
                }
                ProofSampleReview(model:model.review,area:nil,preview:.init(),undo:nil,close:{accept in
                    if accept {model.finish(true)}else{model.reviewing=false}
                },draft:source)
            }
        }else{
            VStack(spacing:12){
                if model.input==nil {
                    Spacer()
                    if let name=model.originalName {Text("Locate the original to resample “"+name+"”.")}
                    else if model.canUseProof,let url=model.proof.url {
                        Text(url.lastPathComponent).font(.title2).lineLimit(1).truncationMode(.middle)
                        Text("Use the Proof crop and \(model.proof.pins.count+model.proof.marks.count) drawings, or choose another image.")
                    }
                }
                chooser
                if let input=model.input {editor(input)}else{Spacer()}
                Divider()
                HStack {
                    Text(model.input != nil && model.sourceName.isEmpty ? "Name this source.":model.status)
                        .font(.callout).monospacedDigit().frame(maxWidth:.infinity,alignment:.leading)
                    Button("Cancel"){model.finish(false)}.keyboardShortcut(.cancelAction)
                    Button("Review samples…"){model.reviewing=true}
                        .disabled(model.loading || model.result==nil || model.sourceName.isEmpty).keyboardShortcut(.defaultAction)
                }
            }.padding(20)
        }
    }
}

private struct PatchSampleComparison:View {
    @ObservedObject var review:ProofSamplePanelModel
    let source:PatchSource
    var body:some View {
        if let point=review.selectedPixel,let comparison=source.image?.comparison(at:point,samples:review.allEntries,rows:source.rows) {
            Text(comparison).monospacedDigit().textSelection(.enabled)
        }
    }
}

private struct PatchImageCanvas:NSViewRepresentable {
    @ObservedObject var model:PatchImageSampler
    let input:PatchImageInput
    func makeNSView(context:Context)->ProofImageView {
        let view=ProofImageView(frame:.zero),image=input.original
        view.image=NSImage(cgImage:input.preview,size:.zero)
        view.setAccessibilityLabel("Original image. Add drawings by coordinates or drag on the image.")
        view.onSample={p in let point=image.full.point(at:p);model.pin(point)}
        view.onMark={a,b in model.add(from:image.full.point(at:a),to:image.full.point(at:b))}
        view.onSelect={item in
            if case .pin(let i)=item,!model.drawings.pins.indices.contains(i) {
                let index=i-model.drawings.pins.count
                if model.automatic.indices.contains(index){model.review.selectedPixel=model.automatic[index]}
                model.selection=nil
            }else{model.selection=item}
        }
        view.onDelete={model.remove()}
        view.onEscape={model.cropping=false;model.selection=nil}
        func move(_ item:ProofDrawing,_ handle:ProofImageView.Handle,_ dx:Int,_ dy:Int) {
            func shift(_ p:ProofPoint,_ x:ProofImageView.Handle,_ y:ProofImageView.Handle)->ProofPoint {
                ProofPoint(x:max(0,min(image.width-1,p.x+(handle == .body || handle.contains(x) ? dx:0))),
                           y:max(0,min(image.height-1,p.y+(handle == .body || handle.contains(y) ? dy:0))))
            }
            switch item {
            case .pin(let i) where model.drawings.pins.indices.contains(i):
                let p=shift(model.drawings.pins[i],.fromX,.fromY)
                if !model.drawings.pins.contains(p){model.drawings.pins[i]=p}
            case .mark(let i) where model.drawings.marks.indices.contains(i):
                var mark=model.drawings.marks[i]
                if handle == .body {mark.translate(dx:dx,dy:dy,in:image.full)}
                else {mark.from=shift(mark.from,.fromX,.fromY);mark.to=shift(mark.to,.toX,.toY)}
                guard !mark.points.isEmpty else{return}
                model.drawings.marks[i]=mark
            default:break
            }
        }
        view.onEdit={item,handle,a,b in
            let p=image.full.point(at:a),q=image.full.point(at:b)
            if case .pin(let i)=item,!model.drawings.pins.indices.contains(i){model.pin(q)}
            else{move(item,handle,q.x-p.x,q.y-p.y)}
        }
        view.onNudge={dx,dy in if let selected=model.selection{move(selected,.body,dx,dy)}}
        return view
    }
    func sizeThatFits(_ proposal:ProposedViewSize,nsView:ProofImageView,context:Context)->CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
    func updateNSView(_ view:ProofImageView,context:Context){
        let w=CGFloat(input.original.width),h=CGFloat(input.original.height),drawing=model.drawings,crop=drawing.crop
        func relative(_ p:ProofPoint)->NSPoint {NSPoint(x:(CGFloat(p.x)+0.5)/w,y:(CGFloat(p.y)+0.5)/h)}
        view.tool=model.cropping ? .area:model.tool;view.selection=model.selection
        view.pins=(drawing.pins+model.automatic).map(relative)
        view.marks=drawing.marks.map{($0.kind,relative($0.from),relative($0.to),$0.points.map(relative))}
        view.detailRect=crop==input.original.full ? nil:CGRect(x:CGFloat(crop.x)/w,y:CGFloat(crop.y)/h,width:CGFloat(crop.width)/w,height:CGFloat(crop.height)/h)
    }
}

func verifyPatchImageEditor(in root:URL,window:NSWindow)throws {
    let url=root.appendingPathComponent("Sample ramps.tif")
    try ProofPixels.reference(at:url)
    let empty=PatchImageProof(url:nil,digest:nil,crop:nil,pins:[],marks:[],outputs:[],printSide:"A")
    var applied=false
    let model=PatchImageSampler.open(in:window,proof:empty,editing:nil){_ in applied=true}
    guard let sheet=window.attachedSheet,let body=sheet.contentView else{throw WorkError("Image Samples did not open.")}
    defer{if window.attachedSheet===sheet {window.endSheet(sheet,returnCode:.cancel)}}
    func wait(_ reason:String,_ ready:()->Bool)throws {
        let limit=Date().addingTimeInterval(15)
        while !ready(),Date()<limit {RunLoop.current.run(until:Date().addingTimeInterval(0.04))}
        guard ready() else{throw WorkError(reason+" · "+model.status)}
    }
    model.load(url,fromProof:false)
    try wait("Opening the draft image"){!model.loading && !descendants(body,ProofImageView.self).isEmpty}
    guard let canvas=descendants(body,ProofImageView.self).first,!model.canUseProof,model.output==nil else{
        throw WorkError("The sampler needs to open without a Proof image or printer ICC.")
    }
    model.mode = .original
    model.cropping=true
    canvas.onMark?(.init(x:0.12,y:0.1),.init(x:0.88,y:0.9))
    canvas.onSample?(.init(x:0.3,y:0.2))
    model.tool = .line;canvas.onMark?(.init(x:0.24,y:0.4),.init(x:0.78,y:0.4))
    model.tool = .area;canvas.onMark?(.init(x:0.46,y:0.56),.init(x:0.65,y:0.76))
    model.requested="200";model.requested="32"
    try wait("Sampling the draft"){model.result != nil && canvas.marks.count==2 && canvas.pins.count>1}
    guard let result=model.result,result.valid,result.rows.count==32,model.review.allEntries.count==32,
          model.automatic.count==14,model.automatic.allSatisfy(model.drawings.crop.contains),
          canvas.detailRect != nil,canvas.visibleRect.width>0,canvas.visibleRect.height>0 else{
        throw WorkError("The draft sampler lost a drawing or accepted a stale count.")
    }
    try captureWindow(sheet,to:root.appendingPathComponent("Image Samples.png"))
    model.reviewing=true
    try wait("Opening sample review"){descendants(body,ProofImageView.self).isEmpty}
    try captureWindow(sheet,to:root.appendingPathComponent("Review samples.png"))
    let original=model.result,removed=model.review.allEntries[0].point
    model.review.exclude(removed)
    guard model.reviewing,model.review.selectedPixel != removed,model.result?.rows.count==(original?.rows.count ?? 0)-1 else{throw WorkError("Excluding a sample lost the draft review.")}
    model.undoExclusion()
    guard model.result==original,model.review.selectedPixel==removed else{throw WorkError("Undo lost the sample or its original drawing.")}
    model.finish(false)
    try wait("Canceling Image Samples"){window.attachedSheet==nil && sheet.contentViewController==nil}
    guard !applied,model.result==nil else{throw WorkError("Cancel applied the draft image.")}
    print("Verified image sampling without Proof, a crop, Point, Line, Area, Auto, rapid count changes, review and cancellation.")
}
