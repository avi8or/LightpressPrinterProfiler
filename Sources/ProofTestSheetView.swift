import SwiftUI

extension WorkInspector {
    func previewTestSheets(side:Int,details:[(name:String,crop:ProofCrop)],in host:NSWindow)throws {
        guard let pair=work.record.proofPair,!details.isEmpty else{throw WorkError("Pin a detail in Inspect to preview a test sheet.")}
        let job=try proofHandoff(pair,selectedSide:side)
        let printer=try WorkICC(job.profiles[0])
        guard printer.digest==(side==0 ? pair.a:pair.b).digest else{throw WorkError("The printer profile changed. Reopen this proof.")}
        guard printer.purpose=="Printer output" else{throw WorkError("Choose a printer output profile to create a test sheet.")}
        guard printer.space=="RGB " else{
            let alert=NSAlert()
            alert.messageText="Test sheets require an RGB printer profile"
            alert.informativeText="Export the artwork and profile to print in another app. The package includes the crop and conversion settings."
            alert.addButton(withTitle:"Export Print Package…");alert.addButton(withTitle:"Cancel")
            alert.beginSheetModal(for:host){[weak self] answer in
                if answer == .alertFirstButtonReturn {self?.exportProofHandoff(side:side,in:host)}
            }
            return
        }
        withFileOperation(in:host,title:"Preparing test sheet preview…",work:{
            guard try OpenWork.stream(job.image).digest==pair.imageDigest else{throw WorkError("The artwork changed. Reopen it before making a sheet.")}
            return try ProofPixels(job.image,crop:pair.crop).originalImage()
        }){result in
            do {
                let source=try result.get()
                let size=host.contentLayoutRect.size
                let window=NSWindow(contentRect:NSRect(x:0,y:0,width:min(870,size.width),height:min(690,size.height)),styleMask:[.titled,.resizable],backing:.buffered,defer:false)
                window.title="Test sheets · Proof "+(side==0 ? "A":"B")
                let view=ProofTestSheetView(job:job,profile:printer.name,source:source,details:details,close:{host.endSheet(window)}){plan,condition in
                    let panel=NSSavePanel()
                    panel.title="Export Test Sheet Draft"
                    panel.prompt="Export"
                    panel.message="Export a draft without sending a print job.\n\nThe folder includes the full original image, the selected ICC profile, 16-bit printer RGB PDFs, a sheet record and a readings template."
                    panel.nameFieldStringValue="Test sheets "+plan.side
                    panel.canCreateDirectories=true
                    panel.beginSheetModal(for:window){answer in
                        guard answer == .OK,let output=panel.url else{return}
                        do{try TargetDestination.validateName(output.lastPathComponent)}
                        catch{failureAlert(error,operation:"Choose another name for the test sheet draft",at:output).beginSheetModal(for:window);return}
                        withFileOperation(in:window,title:"Exporting draft sheets…",work:{try plan.write(to:output,condition:condition)}){result in
                            switch result{
                            case .success:
                                host.endSheet(window);BundlePublication.reveal(output,in:host)
                            case .failure(let error as PendingPublication):
                                error.present(in:window){url in host.endSheet(window);BundlePublication.reveal(url,in:host)}
                            case .failure(let error):
                                failureAlert(error,operation:"Couldn’t export the test sheet draft",at:output).beginSheetModal(for:window)
                            }
                        }
                    }
                }
                window.contentViewController=NSHostingController(rootView:view)
                host.beginSheet(window){_ in window.orderOut(nil);window.contentViewController=nil}
            }catch{failureAlert(error,operation:"Couldn’t preview the test sheet",at:job.image).beginSheetModal(for:host)}
        }
    }
}

extension ProofTestSheet {
    static func dimension(_ text:String,locale:Locale = .current)->Double? {
        let format=FloatingPointFormatStyle<Double>.number.locale(locale).grouping(.never)
        guard let value=text.trimmingCharacters(in:.whitespaces).wholeMatch(of:format)?.output,value.isFinite else{return nil}
        return value
    }
}

private struct TestSheetDimension:NSViewRepresentable {
    let name:String
    @Binding var inches:String
    func makeNSView(context:Context)->PairedDimensionField {
        let inch=LiveTextField(string:inches),mm=LiveTextField()
        inch.setAccessibilityLabel(name+" in inches");mm.setAccessibilityLabel(name+" in millimeters")
        inch.alignment = .right;mm.alignment = .right
        func converted(_ raw:String,multiplier:Double,digits:Int=5)->String {
            guard let value=ProofTestSheet.dimension(raw) else{return ""}
            return (value*multiplier).formatted(.number.grouping(.never).precision(.fractionLength(0...digits)))
        }
        mm.stringValue=converted(inches,multiplier:25.4)
        inch.changed={[weak mm] raw in
            inches=raw;mm?.stringValue=converted(raw,multiplier:25.4)
        }
        mm.changed={[weak inch] raw in
            inches=converted(raw,multiplier:1/25.4,digits:15)
            inch?.stringValue=converted(raw,multiplier:1/25.4)
        }
        return PairedDimensionField(mm:mm,inches:inch)
    }
    // Preserve the typed dimension across focus changes because the companion field is rounded
    func updateNSView(_ view:PairedDimensionField,context:Context){}
}

private struct ProofTestSheetView:View {
    typealias Condition=ProofTestSheet.Condition
    let job:ProofHandoff,profile:String,source:CGImage,details:[(name:String,crop:ProofCrop)]
    let close:()->Void,export:(ProofTestSheet,Condition)->Void
    private final class Editor:ObservableObject {
        @Published var omitted=Set<Int>()
        @Published var width:String
        @Published var margin=0.5.formatted()
        @Published var format=0
        @Published var landscape=false
        @Published var page=0
        @Published var condition:Condition
        init(_ job:ProofHandoff){
            let preset=job.selectedSide==1 ? job.pair.printPresetForB ?? job.pair.printPreset:job.pair.printPreset
            condition=Condition(preset:preset)
            width=max(0.1,Double(job.pair.crop.width)/300).formatted(.number.grouping(.never).precision(.fractionLength(0...3)))
        }
    }
    @StateObject private var editor:Editor
    private static let formats:[(String,CGSize)]=[
        ("Letter",CGSize(width:612,height:792)),("A4",CGSize(width:210*72.0/25.4,height:297*72.0/25.4)),
        ("11 × 17 in",CGSize(width:792,height:1224)),("13 × 19 in",CGSize(width:936,height:1368)),
        ("17 × 22 in",CGSize(width:1224,height:1584))
    ]
    init(job:ProofHandoff,profile:String,source:CGImage,details:[(name:String,crop:ProofCrop)],
         close:@escaping()->Void,export:@escaping(ProofTestSheet,Condition)->Void){
        self.job=job;self.profile=profile;self.source=source;self.details=details
        self.close=close;self.export=export
        _editor=StateObject(wrappedValue:Editor(job))
    }
    private var plan:Result<ProofTestSheet,Error>{
        Result {
            guard let w=ProofTestSheet.dimension(editor.width),let m=ProofTestSheet.dimension(editor.margin) else{
                throw WorkError("Enter a decimal number in the inches or millimeters field. Leave out units and fractions.")
            }
            let portrait=Self.formats[editor.format].1
            let size=editor.landscape ? CGSize(width:portrait.height,height:portrait.width):portrait
            let selected=details.indices.filter{!editor.omitted.contains($0)}.map{details[$0]}
            return try ProofTestSheet(job:job,details:selected,widthInches:w,paperPoints:size,marginInches:m)
        }
    }

    var body:some View {
        let result=plan,layout=try? result.get()
        VStack(alignment:.leading,spacing:0) {
            VStack(alignment:.leading,spacing:4){
                let side=job.selectedSide ?? 0
                Text("Proof \(side==0 ? "A":"B") · \(profile)").font(.title2.weight(.semibold)).lineLimit(1)
                    .truncationMode(.middle).help(profile).accessibilityAddTraits(.isHeader)
                Text("\((side==0 ? job.pair.a:job.pair.b).intent.rawValue) · BPC \(job.pair.options(forSide:side).compensation ? "on":"off") · Device RGB, 16-bit")
                    .foregroundStyle(.secondary)
            }.padding(16)
            Divider()
            HStack(spacing:0) {
                VStack(spacing:14) {
                    switch result{
                    case .success(let sheet): preview(sheet)
                    case .failure(let error):
                        Text(failureDetail(error)).multilineTextAlignment(.center).padding()
                    }
                }.padding(16).frame(maxWidth:.infinity,maxHeight:.infinity).background(Color(nsColor:WorkspacePalette.paperSurround))
                Divider()
                ScrollView {
                    VStack(alignment:.leading,spacing:16){
                        sizing(layout)
                        Divider()
                        VStack(alignment:.leading,spacing:8){
                            Text("Pinned details").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                            ForEach(details.indices,id:\.self){i in
                                Toggle(isOn:Binding(get:{!editor.omitted.contains(i)},set:{if $0 {editor.omitted.remove(i)}else{editor.omitted.insert(i)}})){
                                    HStack{
                                        Text(details[i].name).lineLimit(1).help(details[i].name)
                                        Spacer()
                                        if let layout {
                                            let crop=details[i].crop
                                            Text(String(format:"%.2f × %.2f in",Double(crop.width)/layout.resolution,Double(crop.height)/layout.resolution))
                                                .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                                        }
                                    }
                                }
                            }
                        }
                        Divider()
                        conditions
                    }.padding(16)
                }.frame(width:332)
            }
            Divider()
            HStack(spacing:12) {
                Text(editor.condition.complete
                    ? "Experimental draft. Check the size and color of the printed sheet."
                    : "Enter the five print settings to export this experimental draft.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                Spacer()
                Button("Cancel",action:close).keyboardShortcut(.cancelAction)
                Button("Export Draft…"){if let layout {export(layout,editor.condition)}}
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(layout==nil || !editor.condition.complete)
            }.padding(16)
        }.frame(minWidth:660,minHeight:440)
    }

    private func sizing(_ layout:ProofTestSheet?)->some View {
        VStack(alignment:.leading,spacing:8) {
            Text("Final artwork size").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Grid(alignment:.leading,horizontalSpacing:10,verticalSpacing:8) {
                GridRow {
                    Text("Width")
                    TestSheetDimension(name:"Final artwork width",inches:$editor.width).frame(width:212,height:24)
                }
                GridRow {
                    Text("Sheet")
                    HStack {
                        Picker("Sheet",selection:$editor.format){
                            ForEach(Self.formats.indices,id:\.self){i in Text(Self.formats[i].0).tag(i)}
                        }.labelsHidden()
                        Toggle("Landscape",isOn:$editor.landscape)
                    }.frame(width:212)
                }
                GridRow {
                    Text("Margin")
                    TestSheetDimension(name:"Margin on all edges",inches:$editor.margin).frame(width:212,height:24)
                }
            }
            if let layout {
                Text(String(format:"Height %.2f in · %.1f mm · %.1f ppi",layout.height,layout.height*25.4,layout.resolution))
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }
    private var conditions:some View{
        VStack(alignment:.leading,spacing:8) {
            Text("Print condition").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text("Export each proof as a separate draft.").font(.callout).foregroundStyle(.secondary)
            Grid(alignment:.leading){
                GridRow{Text("Printer");TextField("Printer name",text:$editor.condition.printer)}
                GridRow{Text("Paper");TextField("Paper stock",text:$editor.condition.stock)}
                GridRow{Text("Media");TextField("Driver preset",text:$editor.condition.preset)}
                GridRow{Text("Quality");TextField("Quality setting",text:$editor.condition.quality)}
                GridRow{Text("Calibration");TextField("Date, ID or none",text:$editor.condition.calibration).accessibilityLabel("Calibration date, ID or none")}
            }
            let profile=(job.selectedSide==1 ? job.pair.b:job.pair.a).measurement
            Divider().padding(.vertical,8)
            Text("Profile chart measurements").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            VStack(alignment:.leading,spacing:8){
                if let basis=profile?.basis {
                    Text("Basis · "+basis)
                    if profile?.standard != true {Text("This basis differs from D50 1931 2°. Prediction errors will be unavailable.")}
                }else{
                    Toggle("I verified D50 and the 1931 2° observer",isOn:Binding(get:{editor.condition.profileD50Confirmed==true},set:{editor.condition.profileD50Confirmed=$0}))
                }
                if let mode=profile?.mode {Text("Mode · "+mode)}
                else{
                    Picker("Optical mode",selection:$editor.condition.profileMode){
                        Text("Unknown").tag(nil as String?)
                        ForEach(ProofTestSheetReview.Measurement.modes,id:\.self){Text($0).tag(Optional($0))}
                    }
                }
                Picker("Backing",selection:$editor.condition.profileBacking){
                    Text("Unknown").tag(nil as String?)
                    ForEach(ProofTestSheetReview.Measurement.backings,id:\.self){Text($0.capitalized).tag(Optional($0))}
                }
                Text("Only confirm the conditions used to measure the original profiling chart. Unknown values leave prediction errors unavailable.").foregroundStyle(.secondary)
            }.font(.callout)
        }
    }
    private func preview(_ sheet:ProofTestSheet)->some View{
        let index=min(editor.page,sheet.pages.count-1),items=sheet.pages[index]
        let region=ProofDetailRegion(area:job.pair.crop,width:source.width,height:source.height)
        return VStack(spacing:12){
            Canvas{context,size in
                let scale=min(size.width/sheet.paper.width,size.height/sheet.paper.height)
                context.translateBy(x:(size.width-sheet.paper.width*scale)/2,y:(size.height-sheet.paper.height*scale)/2)
                context.scaleBy(x:scale,y:scale)
                let page=CGRect(origin:.zero,size:sheet.paper)
                context.fill(Path(page),with:.color(.white))
                context.stroke(Path(page.insetBy(dx:sheet.margin,dy:sheet.margin)),with:.color(.gray),style:StrokeStyle(lineWidth:1,dash:[5,5]))
                func top(_ rect:CGRect)->CGRect {CGRect(x:rect.minX,y:sheet.paper.height-rect.maxY,width:rect.width,height:rect.height)}
                let heading=Text("Proof \(sheet.side)  ·  Draft \(index+1)  ·  \(sheet.profile.intent.rawValue)").font(.system(size:12)).foregroundColor(.black)
                context.draw(heading,at:CGPoint(x:sheet.margin+3,y:sheet.margin+13),anchor:.leading)
                for detail in items {
                    if let preview=region.preview(for:detail.crop),let crop=source.cropping(to:preview){
                        context.draw(Image(decorative:crop,scale:1),in:top(detail.frame))
                    }
                    for patch in detail.checks {
                        context.stroke(Path(top(patch)),with:.color(.gray),lineWidth:1)
                    }
                    let label=Text("\(sheet.side)\(detail.number)").font(.system(size:12)).foregroundColor(.black)
                    context.draw(label,at:CGPoint(x:detail.checks[1].maxX+6,y:top(detail.checks[1]).midY),anchor:.leading)
                }
            }
            .accessibilityLabel("Sheet \(index+1) of \(sheet.pages.count), "+items.map(\.name).joined(separator:", "))
            HStack {
                Button{editor.page=max(0,index-1)}label:{Image(systemName:"chevron.left")}.disabled(index==0).accessibilityLabel("Previous sheet")
                Text("Sheet \(index+1) of \(sheet.pages.count)").monospacedDigit()
                Button{editor.page=index+1}label:{Image(systemName:"chevron.right")}.disabled(index+1==sheet.pages.count).accessibilityLabel("Next sheet")
            }
            Text(String(format:"%.2f × %.2f in · %.1f × %.1f mm",sheet.paper.width/72,sheet.paper.height/72,sheet.paper.width*25.4/72,sheet.paper.height*25.4/72))
                .font(.callout).monospacedDigit()
            Text("The preview shows the original artwork for placement. Both 10 mm squares repeat the detail’s center pixel.")
                .multilineTextAlignment(.center).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
    }
}
