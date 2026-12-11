import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension WorkInspector {
    var printerBuildPage:PrinterBuildForm? {(buildSetup as? NSHostingView<PrinterBuildForm>)?.rootView}
}

struct PrinterBuildDraft {
    var name:String,medium="",handling="keep",basis:ProfileBasis
    var recipe=PrinterBuildRecipe(),reference:URL?
}

final class PrinterBuildEditor:ObservableObject {
    @Published var draft:PrinterBuildDraft
    @Published var advanced=false
    @Published var filter=""
    @Published var usage=""
    @Published var issue=""
    init(_ draft:PrinterBuildDraft){self.draft=draft}
}

struct PrinterBuildForm:View {
    let input:String,channels:PrinterChannels,spectral:Bool,plan:PatchPlan,unique:Int,destination:String
    let cancel:()->Void,build:(PrinterBuildDraft,String)->Void
    @ObservedObject var editor:PrinterBuildEditor
    init(input:String,channels:PrinterChannels,spectral:Bool,plan:PatchPlan,unique:Int,destination:String,draft:PrinterBuildDraft,cancel:@escaping()->Void,build:@escaping(PrinterBuildDraft,String)->Void){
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
            if !editor.usage.isEmpty{try editor.draft.recipe.checkInstalled(editor.usage,spectral:spectral,withImage:false)}
            return try editor.draft.recipe.options(matte:editor.draft.medium=="Matte",name:finalName,reference:referenceName,imageFlags:[],basis:editor.draft.basis,spectral:spectral,channels:channels)
        }
    }
    private func choose(_ extensions:[String],_ selected:@escaping(URL)throws->Void){
        let picker=NSOpenPanel();picker.canChooseDirectories=false;picker.allowedContentTypes=extensions.compactMap{UTType(filenameExtension:$0)}
        picker.begin{response in if response == .OK,let url=picker.url {do{try selected(url);editor.issue=""}catch{editor.issue=error.localizedDescription}}}
    }
    private func value(_ option:BuildOption)->Binding<String>{
        Binding(get:{editor.draft.recipe.values[option.id] ?? ""},set:{editor.draft.recipe.values[option.id]=$0.isEmpty ? nil:$0})
    }
    @ViewBuilder private func optionRow(_ option:BuildOption)->some View {
        let binding=value(option),reason=option.restriction(channels:channels,spectral:spectral)
        let unavailable = !installed.contains(option.flag)
        VStack(alignment:.leading,spacing:3){
            HStack {
                Text(option.flag).font(.system(.caption,design:.monospaced)).frame(width:30,alignment:.leading)
                switch option.control {
                case .toggle:Toggle(option.title,isOn:Binding(get:{binding.wrappedValue=="on"},set:{binding.wrappedValue=$0 ? "on":""}))
                case .choice(let choices):
                    Picker(option.title,selection:binding){Text("Argyll default").tag("");ForEach(choices,id:\.self){Text($0).tag($0)}}
                case .text:TextField(option.title,text:binding,prompt:Text("Argyll default"))
                case .number(let range):TextField(option.title,text:binding,prompt:Text("\(range.lowerBound.formatted())–\(range.upperBound.formatted())"))
                case .file(let ext):
                    Text(option.title);Spacer()
                    Button(editor.draft.recipe.assets[option.id]?.lastPathComponent ?? "Choose file…"){choose(ext){editor.draft.recipe.assets[option.id]=$0}}
                    if editor.draft.recipe.assets[option.id] != nil {Button("Clear"){editor.draft.recipe.assets[option.id]=nil}}
                }
            }.disabled(reason != nil || unavailable)
            if let reason{Text(reason).font(.caption).foregroundStyle(.secondary)}
            else if unavailable{Text("Unavailable in this Argyll installation.").font(.caption).foregroundStyle(.secondary)}
        }
    }
    var counts:String {
        if editor.draft.handling=="all"{return "\(plan.roles.count) fit · 0 held out · 0 controls"}
        return "\(plan.fitCount) fit · \(plan.holdoutCount) held out · \(plan.controlCount) "+(plan.controlCount==1 ? "control":"controls")
    }
    var canBuild:Bool{!editor.draft.medium.isEmpty && (try? flags.get()) != nil && !installed.isEmpty}
    var body:some View {
        VStack(alignment:.leading,spacing:16){
            Text("Build profile").font(.title).bold()
            Text(input+" · "+channels.rawValue+" printer · "+String(plan.roles.count)+" measured patches")
            Form {
                Section("Profile"){
                    TextField("Profile name",text:$editor.draft.name)
                    LabeledContent("Save to",value:destination)
                    Picker("Quality",selection:$editor.draft.recipe.quality){Text("Low").tag("l");Text("Medium").tag("m");Text("High").tag("h");Text("Ultra (experimental)").tag("u")}
                    Picker("Profile connection space",selection:$editor.draft.recipe.model){Text("Lab LUT").tag("l");Text("XYZ LUT").tag("x")}
                    Picker("Paper surface",selection:$editor.draft.medium){Text("Choose paper surface").tag("");Text("Matte").tag("Matte");Text("Glossy / non-matte").tag("Glossy")}
                    Text("Paper surface is recorded in the ICC header.").font(.caption).foregroundStyle(.secondary)
                    Picker("Gamut mapping",selection:$editor.draft.recipe.mapping){Text("Perceptual table").tag("-s");Text("Perceptual and saturation tables").tag("-S");Text("None").tag("")}
                    if editor.draft.recipe.mapping != "" {
                        Picker("Mapping source",selection:$editor.draft.recipe.source){ForEach(["Adobe RGB (1998)","sRGB","Custom ICC","Percentage"],id:\.self){Text($0).tag($0)}}
                        if editor.draft.recipe.source=="Custom ICC" {Button(editor.draft.reference?.lastPathComponent ?? "Choose source ICC…"){choose(["icc","icm"]){editor.draft.reference=$0}}}
                        if editor.draft.recipe.source=="Percentage" {
                            TextField("Mapping percentage",text:$editor.draft.recipe.percent)
                            if editor.draft.recipe.mapping=="-s"{TextField("Optional expansion percentage",text:$editor.draft.recipe.expansion,prompt:Text("Argyll default"))}
                        }
                    }
                }
                Section("Measurements"){
                    LabeledContent("Patch roles",value:counts)
                    Picker("Fit inputs",selection:$editor.draft.handling){
                        Text("Keep every fitting observation").tag("keep")
                        if unique<plan.fitCount,channels == .rgb {Text("Average repeats · \(unique) distinct printer values").tag("average")}
                        if plan.fitCount<plan.roles.count,!plan.roles.contains(.diagnostic){Text("Refit all \(plan.roles.count) observations").tag("all")}
                    }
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
                        if editor.draft.basis != .standard {Text("This profile uses a different color reference from a standard D50, 2° ICC. Compare it with measurements under the same viewing conditions.").foregroundStyle(.secondary)}
                    }else{Text("Illuminant and observer are fixed by these colorimetric readings.").foregroundStyle(.secondary)}
                }
                DisclosureGroup("All Argyll options",isExpanded:$editor.advanced){
                    TextField("Find an option",text:$editor.filter,prompt:Text("Label or flag"))
                    ForEach(BuildOption.all.filter{editor.filter.isEmpty || ($0.title+" "+$0.flag).localizedCaseInsensitiveContains(editor.filter)}){optionRow($0)}
                    Text("The profile name sets −D and −O. Quality uses −q, connection space −a, mapping −s or −S, paper surface −Z, and spectral basis −i and −o. Verbose output (−v) records progress. Input white scaling (−u) and display black override (−B) require an input or display profile.").font(.caption)
                    let unknown=installed.subtracting(PrinterBuildRecipe.namedFlags).sorted()
                    if !unknown.isEmpty {Text("Additional flags in this installation: "+unknown.joined(separator:", "))}
                    DisclosureGroup("Installed colprof help"){Text(editor.usage).font(.system(.caption,design:.monospaced)).textSelection(.enabled)}
                }
            }.formStyle(.grouped).scrollDisabled(true).fixedSize(horizontal:false,vertical:true)
            switch flags {
            case .success(let argv):
                DisclosureGroup("Command preview"){Text((["colprof"]+argv).map{$0.contains(" ") ? "“"+$0+"”":$0}.joined(separator:" ")).font(.system(.caption,design:.monospaced)).textSelection(.enabled)}
            case .failure(let error):Text(error.localizedDescription).foregroundStyle(.red)
            }
            if !editor.issue.isEmpty {Text(editor.issue).foregroundStyle(.red)}
            HStack{Button("Cancel",action:cancel);Button("Build profile"){build(editor.draft,editor.usage)}.buttonStyle(.borderedProminent).disabled(!canBuild)}
        }.frame(maxWidth:.infinity,alignment:.leading).padding(4)
        .task{
            do{editor.usage=try await Task.detached{try InstrumentPort.usage(of:"colprof")}.value}catch{editor.issue=error.localizedDescription}
        }
    }
}
