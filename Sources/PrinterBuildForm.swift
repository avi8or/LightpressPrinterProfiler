import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension WorkInspector {
    var printerBuildPage:PrinterBuildForm? {(buildSetup as? NSHostingView<PrinterBuildForm>)?.rootView}
    var activeBuildForm:PrinterBuildForm? {work.record.mode=="Build setup" ? printerBuildPage:nil}
}

struct PrinterBuildDraft {
    var name:String,medium="",handling="keep",basis:ProfileBasis
    var recipe=PrinterBuildRecipe(),reference:URL?
}

final class PrinterBuildEditor:ObservableObject {
    @Published var draft:PrinterBuildDraft {didSet{footer?.update()}}
    @Published var advanced=false
    @Published var filter=""
    @Published var showCommand=false
    @Published var showHelp=false
    @Published var usage="" {didSet{footer?.update()}}
    @Published var usageError="" {didSet{footer?.update()}}
    @Published var issue=""
    @Published var reveal:String?
    weak var footer:PrinterBuildFooter?
    weak var host:NSView?
    init(_ draft:PrinterBuildDraft){self.draft=draft}
}

final class PrinterBuildFooter:NSStackView {
    let reason=NSTextField(wrappingLabelWithString:"")
    let show,cancel,submit:WorkButton
    private let form:PrinterBuildForm
    init(_ form:PrinterBuildForm){
        self.form=form
        show=WorkButton("Show field"){
            guard let field=form.problem?.field else{return}
            if BuildOption.all.contains(where:{$0.id==field}) {
                form.editor.filter="";form.editor.advanced=true
            }
            form.editor.reveal=field
        }
        cancel=WorkButton("Cancel",form.cancel)
        submit=WorkButton("Build profile"){
            guard form.canBuild else{return}
            form.build(form.editor.draft,form.editor.usage)
        }
        super.init(frame:.zero)
        orientation = .vertical;alignment = .leading;spacing=6
        cancel.keyEquivalent="\u{1b}";submit.keyEquivalent="\r"
        reason.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        reason.setContentCompressionResistancePriority(.required,for:.vertical)
        reason.setAccessibilityLabel("Build status")
        let spacer=NSView()
        spacer.setContentHuggingPriority(.init(1),for:.horizontal)
        let actions=workStack([show,spacer,cancel,submit]);actions.detachesHiddenViews=true
        for child in [reason,actions] as [NSView] {
            addArrangedSubview(child);child.widthAnchor.constraint(equalTo:widthAnchor).isActive=true
        }
        form.editor.footer=self
        update()
    }
    required init?(coder:NSCoder){fatalError()}
    func update(){
        let problem=form.problem
        reason.stringValue=problem?.message ?? ""
        reason.isHidden=problem==nil
        show.isHidden=problem?.field==nil
        submit.isEnabled=problem==nil
        submit.toolTip=problem?.message
        submit.setAccessibilityHelp(problem?.message)
    }
}

// SwiftUI focus cannot reveal offscreen rows in the enclosing AppKit scroll view
private struct BuildField:ViewModifier {
    let id:String
    @ObservedObject var editor:PrinterBuildEditor
    @FocusState private var focused:Bool
    func body(content:Content)->some View {
        content.focused($focused).background {
            if editor.reveal==id {
                GeometryReader {proxy in
                    Color.clear.onAppear {
                        let frame=proxy.frame(in:.named("buildForm"))
                        DispatchQueue.main.async {
                            guard let host=editor.host,editor.reveal==id else{return}
                            host.window?.layoutIfNeeded()
                            host.scrollToVisible(frame.insetBy(dx:0,dy:-24))
                            focused=true;editor.reveal=nil
                        }
                    }
                }
            }
        }
    }
}

struct PrinterBuildForm:View {
    let input:String,channels:PrinterChannels,spectral:Bool,plan:PatchPlan,unique:Int,destination:String
    let fwaRestriction:String?,averageRestriction:String?
    let cancel:()->Void,build:(PrinterBuildDraft,String)->Void
    @ObservedObject var editor:PrinterBuildEditor
    @FocusState private var filtering:Bool
    init(input:String,channels:PrinterChannels,spectral:Bool,plan:PatchPlan,unique:Int,averageRestriction:String?,fwaRestriction:String?,destination:String,draft:PrinterBuildDraft,cancel:@escaping()->Void,build:@escaping(PrinterBuildDraft,String)->Void){
        self.fwaRestriction=fwaRestriction;self.averageRestriction=averageRestriction
        self.input=input;self.channels=channels;self.spectral=spectral;self.plan=plan;self.unique=unique;self.destination=destination;self.cancel=cancel;self.build=build
        editor=PrinterBuildEditor(draft)
    }
    private var installed:Set<String>{PrinterBuildRecipe.inventory(editor.usage)}
    private var referenceName:String? {
        guard editor.draft.recipe.usesReference else{return nil}
        if editor.draft.recipe.source=="Custom ICC",editor.draft.reference==nil{return nil}
        return editor.draft.recipe.source=="Adobe RGB (1998)" ? "AdobeRGB1998.icc":"mapping-source.icc"
    }
    private var finalName:String {editor.draft.name+(editor.draft.handling=="all" ? " · all-row refit":editor.draft.handling=="average" ? " · averaged repeats":"")}
    var flags:Result<[String],Error>{
        Result{
            if editor.draft.recipe.usesFWA,let fwaRestriction {throw PrinterBuildProblem("f",fwaRestriction)}
            if !editor.usage.isEmpty{try editor.draft.recipe.checkInstalled(editor.usage,spectral:spectral,withImage:false)}
            return try editor.draft.recipe.options(matte:editor.draft.medium=="Matte",name:finalName,reference:referenceName,imageFlags:[],basis:editor.draft.basis,spectral:spectral,channels:channels)
        }
    }
    private func choose(_ extensions:[String],_ selected:@escaping(URL)throws->Void){
        let picker=NSOpenPanel();picker.canChooseDirectories=false;picker.allowedContentTypes=extensions.compactMap{UTType(filenameExtension:$0)}
        picker.begin{response in if response == .OK,let url=picker.url {do{try selected(url);editor.issue=""}catch{editor.issue=failureDetail(error,at:url)}}}
    }
    private func value(_ key:String)->Binding<String>{
        Binding(get:{editor.draft.recipe.values[key] ?? ""},set:{editor.draft.recipe.values[key]=$0.isEmpty ? nil:$0})
    }
    @ViewBuilder private func optionRow(_ option:BuildOption)->some View {
        let binding=value(option.id)
        let inactive=editor.draft.recipe.mappingRestriction(option.id)
        let reason=inactive ?? option.restriction(channels:channels,spectral:spectral) ?? (["f","fSpectrum"].contains(option.id) ? fwaRestriction:nil)
        let unavailable = !installed.contains(option.flag)
        VStack(alignment:.leading,spacing:3){
            HStack {
                Text(option.flag).font(.system(.caption,design:.monospaced)).frame(width:30,alignment:.leading)
                switch option.control {
                case .toggle:Toggle(option.title,isOn:Binding(get:{binding.wrappedValue=="on"},set:{binding.wrappedValue=$0 ? "on":""}))
                case .choice(let choices):
                    Picker(option.title,selection:binding){Text("Argyll default").tag("");ForEach(choices,id:\.self){Text(option.choiceTitle($0)).tag($0)}}
                        .modifier(BuildField(id:option.id,editor:editor))
                case .text:
                    TextField(option.title,text:binding,prompt:Text("Argyll default"))
                        .modifier(BuildField(id:option.id,editor:editor))
                    if !option.presets.isEmpty {
                        Menu("Presets"){
                            ForEach(option.presets,id:\.0){preset in
                                Button(preset.1+" ("+preset.0+")"){binding.wrappedValue=option.applyingPreset(preset.0,to:binding.wrappedValue)}
                            }
                            Divider()
                            Button("Argyll default"){binding.wrappedValue=""}
                        }.fixedSize().accessibilityLabel(option.title+" presets")
                    }
                case .number(let range):TextField(option.title,text:binding,prompt:Text("\(range.lowerBound.formatted())–\(range.upperBound.formatted())"))
                    .monospacedDigit().multilineTextAlignment(.trailing)
                    .modifier(BuildField(id:option.id,editor:editor))
                case .file(let ext):
                    Text(option.title);Spacer()
                    let filename=editor.draft.recipe.assets[option.id]?.lastPathComponent ?? "Choose file…"
                    Button(filename){choose(ext){editor.draft.recipe.assets[option.id]=$0}}
                        .lineLimit(1).truncationMode(.middle).help(filename).accessibilityLabel(option.title+" · "+filename)
                        .modifier(BuildField(id:option.id,editor:editor))
                    if editor.draft.recipe.assets[option.id] != nil {
                        Button("Clear"){editor.draft.recipe.assets[option.id]=nil}.accessibilityLabel("Clear "+option.title)
                    }
                }
            }.disabled(inactive != nil || (reason != nil || unavailable) && binding.wrappedValue.isEmpty && editor.draft.recipe.assets[option.id]==nil)
            if let reason{Text(reason).font(.caption).foregroundStyle(.secondary)}
            else if unavailable{Text("This version of ArgyllCMS doesn’t support this option.").font(.caption).foregroundStyle(.secondary)}
            else if option.id=="k" || option.id=="K" {
                Text("For a custom curve, enter p, then white level, start, end and black level (each 0–1), followed by shape (0–2).").font(.caption).foregroundStyle(.secondary)
            }else if option.id=="c" || option.id=="d" {
                Text("Add parameters after the preset code, as in pp a:50 b:20.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    var counts:String {
        if editor.draft.handling=="all"{return "\(plan.roles.count) fit · 0 held out · 0 controls"}
        return "\(plan.fitCount) fit · \(plan.holdoutCount) held out · \(plan.controlCount) "+(plan.controlCount==1 ? "control":"controls")
    }
    var problem:PrinterBuildProblem? {
        if !editor.usageError.isEmpty{return PrinterBuildProblem(nil,editor.usageError)}
        if editor.usage.isEmpty{return PrinterBuildProblem(nil,"Checking which options colprof supports…")}
        if editor.draft.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty{return PrinterBuildProblem("name","Enter a profile name.")}
        if editor.draft.medium.isEmpty{return PrinterBuildProblem("medium","Choose a paper surface before building the profile.")}
        if case .failure(let error)=flags {return error as? PrinterBuildProblem ?? PrinterBuildProblem(nil,failureDetail(error))}
        return nil
    }
    var canBuild:Bool{problem==nil}
    var body:some View {
        VStack(alignment:.leading,spacing:16){
            VStack(alignment:.leading,spacing:4) {
                Text("Build profile").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                HStack {
                    Text(input).lineLimit(1).truncationMode(.middle).help(input)
                    Text("· "+channels.rawValue+" printer · "+String(plan.roles.count)+(plan.roles.count==1 ? " measured patch":" measured patches")).monospacedDigit().layoutPriority(1)
                }.font(.callout).foregroundStyle(.secondary)
            }
            Form {
                Section("Profile"){
                    TextField("Profile name",text:$editor.draft.name)
                        .modifier(BuildField(id:"name",editor:editor))
                    LabeledContent("Save to",value:destination).lineLimit(1).truncationMode(.middle).help(destination)
                    Picker("Quality",selection:$editor.draft.recipe.quality){Text("Low").tag("l");Text("Medium").tag("m");Text("High").tag("h");Text("Ultra (experimental)").tag("u")}
                    LabeledContent("Profile connection space"){
                        Picker("Profile connection space",selection:$editor.draft.recipe.model){Text("Lab LUT").tag("l");Text("XYZ LUT").tag("x")}
                            .pickerStyle(.radioGroup).horizontalRadioGroupLayout().labelsHidden()
                    }
                    LabeledContent("Paper surface"){
                        Picker("Paper surface",selection:$editor.draft.medium){Text("Not selected").tag("");Text("Matte").tag("Matte");Text("Glossy / non-matte").tag("Glossy")}
                            .pickerStyle(.radioGroup).horizontalRadioGroupLayout().labelsHidden()
                            .modifier(BuildField(id:"medium",editor:editor))
                    }
                    Text("Lightpress records the paper surface in the ICC header.").font(.caption).foregroundStyle(.secondary)
                    Picker("Gamut mapping",selection:$editor.draft.recipe.mapping){Text("Perceptual table").tag("-s");Text("Perceptual and saturation tables").tag("-S");Text("None").tag("")}
                    if editor.draft.recipe.mapping != "" {
                        if editor.draft.recipe.mapping=="-s",editor.draft.recipe.separateSaturation {
                            Text("The expansion or saturation override creates a separate saturation table. Clear both to share the perceptual table.").font(.caption).foregroundStyle(.secondary)
                        }
                        Picker("Mapping source",selection:$editor.draft.recipe.source){ForEach(["Adobe RGB (1998)","sRGB","Custom ICC","Percentage"],id:\.self){Text($0).tag($0)}}
                        if editor.draft.recipe.source=="Custom ICC" {
                            Button(editor.draft.reference?.lastPathComponent ?? "Choose source ICC…"){choose(["icc","icm"]){editor.draft.reference=$0}}
                                .lineLimit(1).truncationMode(.middle).help(editor.draft.reference?.path ?? "Choose source ICC…")
                                .modifier(BuildField(id:"reference",editor:editor))
                        }
                        if editor.draft.recipe.source=="Percentage" {
                            TextField("Mapping percentage",text:$editor.draft.recipe.percent)
                                .monospacedDigit().multilineTextAlignment(.trailing)
                                .modifier(BuildField(id:"percent",editor:editor))
                            if editor.draft.recipe.mapping=="-s" {
                                TextField("Optional expansion percentage",text:$editor.draft.recipe.expansion,prompt:Text("Argyll default"))
                                    .monospacedDigit().multilineTextAlignment(.trailing)
                                    .modifier(BuildField(id:"expansion",editor:editor))
                            }
                        }else if editor.draft.recipe.mapping=="-S" {
                            TextField("ICC compression (%)",text:value("sourceCompression"),prompt:Text("Use ICC gamut"))
                                .monospacedDigit().multilineTextAlignment(.trailing)
                                .modifier(BuildField(id:"sourceCompression",editor:editor))
                            Text("Leave this blank to map the full ICC gamut. If you enter a percentage, it controls compression and expansion. The profile still sets the luminance range.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("Measurements"){
                    LabeledContent("Patch roles",value:counts).monospacedDigit()
                    Picker("Fit inputs",selection:$editor.draft.handling){
                        Text("Keep each fitting observation, including repeats").tag("keep")
                        if unique>0,unique<plan.fitCount,channels == .rgb,averageRestriction==nil {Text("Average repeats · \(unique) distinct printer \(unique==1 ? "value":"values")").tag("average")}
                        if plan.fitCount<plan.roles.count,!plan.roles.contains(.diagnostic){Text("Refit all \(plan.roles.count) \(plan.roles.count==1 ? "observation":"observations")").tag("all")}
                    }
                    if channels == .rgb,let averageRestriction {Text(averageRestriction).font(.caption).foregroundStyle(.secondary)}
                    if spectral {
                        Picker("Viewing illuminant",selection:Binding(get:{editor.draft.basis.light == nil ? editor.draft.basis.illuminant:"custom"},set:{editor.draft.basis.illuminant=$0;editor.draft.basis.light=nil})){
                            ForEach(["D50","D65","D50M2","A","C","F5","F8","F10"],id:\.self){Text($0).tag($0)}
                            if editor.draft.basis.light != nil {Text(editor.draft.basis.illuminant).tag("custom")}
                        }
                        Button("Choose measured illuminant…"){choose(["sp"]){url in editor.draft.basis.light=try Data(contentsOf:url);editor.draft.basis.illuminant=url.lastPathComponent}}
                        Picker("Observer",selection:Binding(get:{editor.draft.basis.observerFile == nil ? editor.draft.basis.observer:"custom"},set:{editor.draft.basis.observer=$0;editor.draft.basis.observerFile=nil})){
                            ForEach(["1931_2","1964_10","2015_2","2015_10","1955_2","1978_2","shaw"],id:\.self){Text($0).tag($0)}
                            if editor.draft.basis.observerFile != nil {Text(editor.draft.basis.observer).tag("custom")}
                        }
                        Button("Choose observer file…"){choose(["cmf"]){url in editor.draft.basis.observerFile=try Data(contentsOf:url);editor.draft.basis.observer=url.lastPathComponent}}
                        if editor.draft.basis != .standard {Text("This profile uses a different color reference from the D50, 2° standard. Check it with readings under the same conditions.").foregroundStyle(.secondary)}
                    }else{Text("To change the illuminant or observer, use spectral readings.").foregroundStyle(.secondary)}
                }
                DisclosureGroup("All Argyll options",isExpanded:$editor.advanced){
                    TextField("Find an option",text:$editor.filter,prompt:Text("Label or flag"))
                        .focused($filtering)
                        .onChange(of:filtering){_,active in editor.footer?.submit.keyEquivalent=active ? "":"\r"}
                        .onSubmit{filtering=false}
                    ForEach(BuildOption.all.filter{editor.filter.isEmpty || ($0.title+" "+$0.flag).localizedCaseInsensitiveContains(editor.filter)}){optionRow($0)}
                    Text("The profile name sets −D and −O. Quality uses −q, connection space −a, mapping −s or −S, paper surface −Z, and spectral basis −i and −o. Verbose output (−v) records progress. Input white scaling (−u) and display black override (−B) require an input or display profile.").font(.caption)
                    let unknown=installed.subtracting(PrinterBuildRecipe.namedFlags).sorted()
                    if !unknown.isEmpty {Text("Additional flags in this installation: "+unknown.joined(separator:", "))}
                    DisclosureGroup("Installed colprof help",isExpanded:$editor.showHelp){Text(editor.usage).font(.system(.caption,design:.monospaced)).textSelection(.enabled)}
                }
            }.formStyle(.grouped).scrollDisabled(true).fixedSize(horizontal:false,vertical:true)
            if case .success(let argv)=flags {
                DisclosureGroup("Command preview",isExpanded:$editor.showCommand){Text((["colprof"]+argv).map{$0.contains(" ") ? "“"+$0+"”":$0}.joined(separator:" ")).font(.system(.caption,design:.monospaced)).textSelection(.enabled)}
            }
            if !editor.issue.isEmpty {Text(editor.issue).foregroundStyle(.red)}
        }.frame(maxWidth:.infinity,alignment:.leading).padding(4).coordinateSpace(name:"buildForm")
        .task{
            do{editor.usage=try await Task.detached{try InstrumentPort.usage(of:"colprof")}.value;editor.usageError=""}catch{editor.usageError=failureDetail(error)}
        }
    }
}
