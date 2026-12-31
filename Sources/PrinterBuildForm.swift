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
    var profileGroupID:UUID?
}

enum ProfileDefaults {
    static var useProjectPrinter:Bool {
        get {appPreferences.object(forKey:"profile.useProjectPrinter") as? Bool ?? true}
        set {appPreferences.set(newValue,forKey:"profile.useProjectPrinter")}
    }
    static var copyright:String {
        get {appPreferences.string(forKey:"profile.copyright") ?? ""}
        set {appPreferences.set(newValue,forKey:"profile.copyright")}
    }
    static func metadata(for condition:[String:String])->[String:String] {
        var tags=["C":copyright]
        if useProjectPrinter {
            tags["A"]=condition["printerMake"]
            tags["M"]=condition["printerModel"]
        }
        return tags.mapValues{$0.trimmingCharacters(in:.whitespacesAndNewlines)}.filter{!$0.value.isEmpty}
    }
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
    func showOptions(_ expanded:Bool){
        let viewport=host?.enclosingScrollView?.contentView
        let origin=viewport?.bounds.origin
        let motion=NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil:Animation.easeOut(duration:0.16)
        withAnimation(motion){advanced=expanded}
        // Inserting the text fields can scroll the enclosing AppKit view to the first editor.
        // Only the footer’s Show field command should move the reader to an option.
        guard expanded,let viewport,let origin else{return}
        DispatchQueue.main.async { [weak self,weak viewport] in
            guard let self,let viewport,advanced,reveal==nil else{return}
            host?.window?.layoutIfNeeded()
            if viewport.bounds.origin != origin {viewport.scroll(to:origin)}
        }
    }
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
        orientation = .horizontal;alignment = .centerY;spacing=8
        cancel.keyEquivalent="\u{1b}";submit.keyEquivalent="\r"
        show.bezelColor = .controlAccentColor;submit.bezelColor = .controlAccentColor
        reason.font = .preferredFont(forTextStyle:.callout)
        reason.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        reason.setContentCompressionResistancePriority(.required,for:.vertical)
        reason.setAccessibilityLabel("Build status")
        let spacer=NSView()
        spacer.setContentHuggingPriority(.init(1),for:.horizontal)
        for button in [show,cancel,submit] {button.setContentCompressionResistancePriority(.required,for:.horizontal)}
        for child in [reason,show,spacer,cancel,submit] as [NSView] {addArrangedSubview(child)}
        form.editor.footer=self
        update()
    }
    required init?(coder:NSCoder){fatalError()}
    func update(){
        let problem=form.problem
        reason.stringValue=problem?.message ?? ""
        reason.isHidden=problem==nil
        show.isHidden=problem?.field==nil
        submit.title=form.refitNotice==nil ? "Build profile":"Build with Reserved Patches"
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

private struct BuildInfo:NSViewRepresentable {
    let title,advice:String
    func makeNSView(context:Context)->ColorChoiceInfoButton {ColorChoiceInfoButton(title,advice)}
    func updateNSView(_ view:ColorChoiceInfoButton,context:Context){}
    func sizeThatFits(_ proposal:ProposedViewSize,nsView:ColorChoiceInfoButton,context:Context)->CGSize? {CGSize(width:24,height:24)}
}

private extension View {
    func buildTextField()->some View {
        textFieldStyle(.roundedBorder).font(.body).frame(minHeight:24)
    }
    func buildHelp(_ title:String,_ advice:String,_ detail:String)->some View {
        HStack(spacing:6){
            self.frame(maxWidth:.infinity,alignment:.leading)
            BuildInfo(title:title,advice:advice+"\n\n"+detail).frame(width:24,height:24)
        }
    }
}

extension BuildOption {
    func matches(_ search:String)->Bool {
        let term=search.trimmingCharacters(in:.whitespacesAndNewlines)
        if term.hasPrefix("-") {return flag.hasPrefix(term)}
        return term.isEmpty || title.localizedCaseInsensitiveContains(term) || flag.localizedCaseInsensitiveContains(term)
    }
    var guidance:(summary:String,detail:String) {
        switch id {
        case "A":
            return ("Enter the printer maker if you want other people to identify the device from the ICC file. Leave this blank to omit the manufacturer tag.",
                    "Printing software can show this name when you inspect a profile. If your studio has a Canon and an Epson, the maker helps you tell their profiles apart even after you rename the files. Edit the value here for this profile or change the default in Settings → Profiles.")
        case "M":
            return ("Enter the printer model if you share profiles for several printers. Use the profile name to distinguish paper and print settings.",
                    "Two printers from the same maker can lay down different amounts of ink. Enter the model on the printer that produced the chart, such as PRO-6600. Changing this label won’t adapt the profile to a different printer.")
        case "C":
            return ("Enter the notice you want to distribute with the profile. Leave this blank for ArgyllCMS’s standard notice.",
                    "A client can see this notice when they inspect the file. For example, “© 2026 Example Studio” appears as “(C) 2026 Example Studio” in the ICC text. Set your usual notice in Settings → Profiles and edit it here for one job.")
        case "Zt":
            return ("Turn this on for a transparency that you view by shining light through it. Leave it off for a print you view by reflected light.",
                    "Light passes through a backlit film but bounces off a sheet of paper. This label tells other software which kind of material you measured. A glossy photograph still reflects light, so leave this off even if the surface shines.")
        case "Zn":
            return ("Turn this on only to identify a negative in the ICC header. It leaves the measured colors unchanged.",
                    "On a negative, light parts of the original look dark. A lab might need that fact recorded when it handles both negatives and slides. For a normal paper print, leave this off, even if the artwork itself shows an inverted image.")
        case "Zb":
            return ("Turn this on to identify black-and-white media in the ICC header. It won’t convert a color profile to grayscale.",
                    "A black-and-white photo printed on ordinary color photo paper still uses a color printing process. Leave this off in that case. Select it only if you need the file to describe the material itself as monochrome.")
        case "Zi":
            return ("Choose the intent you want applications to suggest. For photos, start with Perceptual. The application can override this choice. Use Gamut mapping to change which tables the profile contains.",
                    "An intent tells the printing app how to handle colors the printer can’t reproduce. Perceptual tries to keep nearby colors distinct. Relative colorimetric tries to preserve colors the printer can match. Set the one people should see first when their app honors the profile’s suggestion.")
        case "b":
            return ("Leave this at Argyll default for printing. The inverse table converts colors to printer values. A lower setting saves time if you only need the forward table to design another chart.",
                    "The profile works in two directions. It can predict what a particular ink mix will look like, or find an ink mix for the color you want. Printing uses that second direction. A finer table can help with smooth gradients, but it takes longer to build and makes the file larger.")
        case "ni":
            return ("Keep the curves for normal printing. They help the profile follow each channel’s response. Omit them only to test how the lookup table performs on its own.",
                    "A change from 10% to 20% in one channel may affect the print more than a change from 80% to 90%. These curves describe that uneven response before the profile combines all the channels. If you’re investigating a kink in a gray ramp, compare two builds with only this setting changed.")
        case "np":
            return ("Keep these curves so ArgyllCMS can vary the spacing of the lookup table’s sample points. Omit them to test a uniform grid.",
                    "A profile stores a limited number of sample points and estimates the colors between them. These curves let it put more points where small changes matter most. A uniform grid is useful as a comparison if a smooth gradient shows a sudden band of color.")
        case "no":
            return ("Keep these curves for normal printing. Omit them only to test the lookup table without the curves that adjust its Lab or XYZ output.",
                    "The profile connection space (PCS) is the common color language that lets different profiles work together. These curves fine-tune the numbers the printer profile reports in that language. If you’re tracing an unexpected color shift, compare predictions for the same patches with and without the curves.")
        case "nc":
            return ("Keep the measurements in the profile if you’ll need to recover them later. To share a smaller ICC file, omit them and keep the original TI3 with the project.",
                    "The profile can carry a copy of the measurements and calibration used to build it. That copy helps if you later lose the chart data. If you only need to send a small file for printing, leave the data out and save the originals separately. Some ArgyllCMS tools need them to work out ink limits.")
        case "R":
            return ("Leave this off unless an application rejects the profile because of its XYZ values. Restricting those values can reduce accuracy.",
                    "XYZ is one way to write a color as three numbers. A fitted profile can contain a number outside the range an older app expects. If that app refuses the profile, build a second copy with this on and check its colors before using it.")
        case "V":
            return ("Increase this if your chart has many dark patches and the profile misses shadow detail. The table then devotes fewer points to lighter colors. Check both shadows and highlights.",
                    "Think of a dark jacket where the folds disappear into one flat patch. A higher value gives the profile more room to describe small differences near black. Try 1.5 on a chart with plenty of shadow patches and compare the jacket and a pale sky in the same test print.")
        case "r":
            return ("Leave this blank unless you’ve estimated how much the printer and instrument vary. Higher values smooth noisy measurements but can hide real changes in color.",
                    "Two readings of the same patch rarely match exactly. If they vary a lot, fitting every small difference can put bumps into a smooth gradient. Use repeated measurements to estimate the variation. A color difference such as ΔE 2 is a different scale, so don’t enter 2 on that basis.")
        case "k":
            return ("Use Black generation to target a specific amount of black ink. Try Black ramp to build up black from highlights to shadows. Clear Black locus first.",
                    "A CMYK printer can make gray with a mix of cyan, magenta and yellow, with black ink, or with both. K means black. If black dots stand out in a pale gray sky, try a ramp that introduces black gradually and compare the grain in the two prints.")
        case "K":
            return ("Choose Black locus to vary black ink with the amount each color allows. This can smooth transitions in dark, saturated colors. Clear Black generation first.",
                    "Some colors allow a lot of black ink while others allow very little. This control picks a position in each color’s usable range. For example, Half black aims for the middle of that range. A color that allows 0–40% black would get about 20%.")
        case "l":
            return ("Leave this blank to use the chart’s ink limit. If heavy ink coverage caused pooling or slow drying, enter a lower total that you’ve tested on this paper. Lower limits can reduce the range of colors.",
                    "Add the percentages of cyan, magenta, yellow and black at one spot. For example, 80% cyan, 70% magenta, 60% yellow and 50% black add up to 260%. That’s why this number can exceed 100%. The right limit depends on what your paper and ink can handle.")
        case "L":
            return ("Set a limit only if black ink fills in shadow detail. Use the highest percentage that kept the test pattern open. This limit applies to black ink alone.",
                    "A total ink limit can still allow too much black in a single area. If a test strip shows distinct steps up to 90% black and all darker steps look the same, try 90 as a starting point. Check that your deepest black is still dark enough.")
        case "f":
            return (ColorChoiceHelp.fwa+" With M0 or M1 spectra from a supported instrument, choose “Use viewing illuminant” to model the light selected under Measurements. Choose M0, M1 or M2 to simulate that measurement condition.",
                    "Some papers contain brighteners that absorb ultraviolet light and give off blue light. The same white border may look bright outdoors and cream under a gallery lamp. Compensation can account for that difference when the readings include a spectrum, a record of how much light the paper returns at each wavelength.")
        case "fSpectrum":
            return ("Use a .sp file to simulate a particular light’s effect on optical brighteners. The spectrum needs to include UV. Set “Fluorescent whitener compensation” to “Argyll default” before choosing the file.",
                    "Two lamps that look equally white can contain different amounts of ultraviolet light. That difference can change the tint of brightened paper. If a gallery has measured its lamps, use that file to model the paper in the gallery. A color temperature alone can’t describe the ultraviolet content.")
        case "nP":
            return ("Leave this off for most photos. Turn it on if your workflow reads the image with the source profile’s colorimetric table and prints with the printer profile’s perceptual table.",
                    "A gamut is the range of colors a profile describes. Some source profiles bring vivid reds closer together when you choose Perceptual. If your printing app sends the original reds instead, ArgyllCMS needs to plan for that wider range or you may lose detail in a red flower. Most sRGB profiles describe the same colors either way.")
        case "nS":
            return ("Leave this off for most graphics. Turn it on if your workflow reads the image with the source profile’s colorimetric table and prints with the printer profile’s saturation table.",
                    "A source profile can make colors more vivid for a graphic. For example, its saturation setting might turn a muted blue into a brighter blue. If your printing app starts with the original blue, use this option so ArgyllCMS plans for that color. Leave it off if your app uses Saturation for both profiles.")
        case "nI":
            return ("Try this if an application’s black point compensation distorts shadows with perceptual or saturation intent. Leave it off if you’ll use this profile as the source for another gamut mapping.",
                    "Some apps expect the profile to undo its print adjustments when they ask what a printed color looks like. If shadows block up in Lightroom with black point compensation on, compare a second build with this option on. Keep the original if you’ll use it to describe the printer’s actual color range later.")
        case "t":
            return ("Start with Perceptual for photos. Try Preserve luminance if a test print changes brightness too much. Compare prints of the same image before you switch.",
                    "A bright flower may contain several reds that the paper can’t reproduce. A perceptual conversion can move those reds closer together while keeping detail in the petals. This setting changes how the profile makes that tradeoff when you select Perceptual in the print dialog.")
        case "T":
            return ("Use Saturation for graphics where vivid colors matter most. Try Enhanced saturation for a stronger effect. An override creates a separate saturation table.",
                    "In a bar chart, a strong difference between the red and orange bars may matter more than matching either shade exactly. This setting changes how the profile handles those colors when you print with Saturation. Test a graphic with neighboring colors so you can see if they remain distinct.")
        case "c":
            return ("Match the conditions in which you judge the original. For example, use Monitor in typical surroundings (mt) for an image you edit on a monitor in a normally lit room.",
                    "Your eyes adjust to the light around a picture. A photo on a bright screen can look different with the room lights off. Pick the closest description of where you judge the original so ArgyllCMS can account for that effect when it fits colors to the print.")
        case "d":
            return ("Choose Practical print viewing (pp) for everyday viewing or Critical print evaluation (pc) for a proofing booth. This guides gamut mapping. Viewing illuminant sets the light for calculating colors from spectra.",
                    "A print in a bright proofing booth can look quite different when you hang it in a dim hallway. This choice describes where people will look at the finished print, including its surroundings. Choose the closest preset. A gallery print and a press proof may need different settings.")
        case "g":
            return ("For a profile tailored to one image, choose its .gam file from tiffgamut. Match the source profile, color space and viewing conditions. Leave this blank for a general-purpose profile.",
                    "A photo of a misty hillside may use only a small part of the colors its file format allows. Fitting just the colors in that photo can preserve subtle differences that a much wider range would squeeze together. Keep this profile separate from the one you use for other images.")
        case "pa":
            return ("Choose an abstract ICC profile to apply the same color adjustment after gamut mapping in every output table. Clear any individual table profiles first.",
                    "An abstract profile describes a color edit, such as warming neutral grays. Use one here only if you want that edit built into every way of printing with this ICC file. A normal printer profile describes a device and isn’t a substitute for an abstract profile.")
        case "pc":
            return ("Use an abstract ICC profile to adjust only the colorimetric table. Clear the all-tables profile first.",
                    "An abstract profile is a saved color edit. Use this slot if a proofing process calls for a specific correction when you print with a colorimetric intent. Leave it empty when you want to check how closely the printer matches the measured colors without an extra edit.")
        case "pp":
            return ("Use an abstract ICC profile to adjust only the perceptual table. Clear the all-tables profile first.",
                    "An abstract profile is a saved color edit. For example, a studio might use one to warm portraits printed with Perceptual while keeping its colorimetric proofs neutral. Anyone who uses this profile for perceptual prints will get that edit.")
        case "ps":
            return ("Use an abstract ICC profile to adjust only the saturation table. Clear the all-tables profile first.",
                    "An abstract profile is a saved color edit. If a graphics workflow needs an extra boost to blues, this slot applies that edit when printing with Saturation. Use a separate saturation table so photo prints can keep their own appearance.")
        case "Y":
            return ("Choose the .cal file from the print run if the readings lack the correct calibration curves. ArgyllCMS uses these curves to calculate ink limits in the printer’s final channel values.",
                    "Calibration curves describe how the printer changes each channel on the way to the paper. For example, a requested 80% black may reach the printer at a different level. Use the curves in effect when you printed this chart. Curves from a later calibration can give misleading ink limits.")
        case "P":
            return ("Turn this on to examine 3D plots of how colors move during gamut mapping. Leave it off for routine builds.",
                    "The diagrams show where colors outside the printer’s range end up. If two vivid blues look alike on paper, the plots can help you see whether the profile moved them to nearly the same place. They add files to the build and leave the printed colors unchanged.")
        case "H":
            return ("Leave this blank to keep the measurement data in the ICC target tag. Override it only if a workflow requires specific text. Other ArgyllCMS tools may then lose the data they need to calculate ink limits.",
                    "A tag is a named piece of information inside an ICC file. A print service might ask for a job identifier in the tag called “targ”. Changing it replaces the data in that tag only. Other tags can still hold copies of the measurements. To leave the measurements out, use Omit embedded training data.")
        default:return ("","")
        }
    }
}

struct PrinterBuildForm:View {
    let input:String,channels:PrinterChannels,spectral:Bool,rememberBasis:Bool,plan:PatchPlan,unique:Int,destination:String
    let fwaRestriction:String?,averageRestriction:String?
    let groups:[ProjectProfileGroup],suggestedName:(Int)->String
    let cancel:()->Void,build:(PrinterBuildDraft,String)->Void
    @ObservedObject var editor:PrinterBuildEditor
    @FocusState private var filtering:Bool
    init(input:String,channels:PrinterChannels,spectral:Bool,rememberBasis:Bool,plan:PatchPlan,unique:Int,averageRestriction:String?,fwaRestriction:String?,destination:String,draft:PrinterBuildDraft,groups:[ProjectProfileGroup],suggestedName:@escaping(Int)->String,cancel:@escaping()->Void,build:@escaping(PrinterBuildDraft,String)->Void){
        self.rememberBasis=rememberBasis
        self.groups=groups;self.suggestedName=suggestedName
        self.fwaRestriction=fwaRestriction;self.averageRestriction=averageRestriction
        self.input=input;self.channels=channels;self.spectral=spectral;self.plan=plan;self.unique=unique;self.destination=destination;self.cancel=cancel;self.build=build
        editor=PrinterBuildEditor(draft)
    }
    var selectedGroup:ProjectProfileGroup? {groups.first{$0.id==editor.draft.profileGroupID}}
    func selectProfile(_ id:UUID?) {
        let automatic=editor.draft.name==suggestedName(selectedGroup?.next ?? 1)
        editor.draft.profileGroupID=id
        if automatic {editor.draft.name=suggestedName(selectedGroup?.next ?? 1)}
    }
    private var installed:Set<String>{PrinterBuildRecipe.inventory(editor.usage)}
    private var referenceName:String? {
        guard editor.draft.recipe.usesReference else{return nil}
        if editor.draft.recipe.source=="Custom ICC",editor.draft.reference==nil{return nil}
        return editor.draft.recipe.source=="Adobe RGB (1998)" ? "AdobeRGB1998.icc":"mapping-source.icc"
    }
    private var finalName:String {editor.draft.name+(editor.draft.handling=="all" ? " · with reserved patches":editor.draft.handling=="average" ? " · averaged repeats":"")}
    var flags:Result<[String],Error>{
        Result{
            if editor.draft.recipe.usesFWA,let fwaRestriction {throw PrinterBuildProblem("f",fwaRestriction)}
            if !editor.usage.isEmpty{try editor.draft.recipe.checkInstalled(editor.usage,spectral:spectral,withImage:false)}
            return try editor.draft.recipe.options(matte:editor.draft.medium=="Matte",name:finalName,reference:referenceName,imageFlags:[],basis:editor.draft.basis,spectral:spectral,channels:channels)
        }
    }
    private func choose(_ extensions:[String],_ selected:@escaping(URL)throws->Void){
        let picker=NSOpenPanel();picker.canChooseDirectories=false;picker.allowedContentTypes=extensions.compactMap{UTType(filenameExtension:$0)}
        picker.message="Choose a file for this profile build"+(extensions.isEmpty ? ".":" ("+extensions.joined(separator:", ")+").")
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
        VStack(alignment:.leading,spacing:4){
            if editor.filter.isEmpty,let heading=[
                "A":"Profile details","b":"Lookup tables and fitting","k":"Black generation and ink limits",
                "f":"Fluorescent whitening","nP":"Gamut mapping","g":"Gamut and abstract profiles","Y":"Calibration and output"
            ][option.id] {
                Text(heading).font(.headline).padding(.top,12).padding(.bottom,4).accessibilityAddTraits(.isHeader)
            }
            HStack {
                Text(option.flag).font(.system(.callout,design:.monospaced)).foregroundStyle(.secondary).frame(width:30,alignment:.leading)
                switch option.control {
                case .toggle:Toggle(option.title,isOn:Binding(get:{binding.wrappedValue=="on"},set:{binding.wrappedValue=$0 ? "on":""}))
                case .choice(let choices):
                    Picker(option.title,selection:binding){Text("Argyll default").tag("");ForEach(choices,id:\.self){Text(option.choiceTitle($0)).tag($0)}}
                        .modifier(BuildField(id:option.id,editor:editor))
                case .text:
                    TextField(option.title,text:binding,prompt:Text("Argyll default")).buildTextField()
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
                case .number(let range):TextField(option.title,text:binding,prompt:Text("\(range.lowerBound.formatted())–\(range.upperBound.formatted())")).buildTextField()
                    .monospacedDigit().multilineTextAlignment(.trailing)
                    .modifier(BuildField(id:option.id,editor:editor))
                case .file(let ext):
                    Text(option.title);Spacer()
                    let file=editor.draft.recipe.assets[option.id]?.standardizedFileURL
                    let filename=file?.lastPathComponent ?? "Choose file…"
                    VStack(alignment:.trailing,spacing:3){
                        Button(filename){choose(ext){editor.draft.recipe.assets[option.id]=$0}}
                            .lineLimit(1).truncationMode(.middle).help(file?.path ?? filename).accessibilityLabel(option.title+" · "+filename)
                            .accessibilityValue(file?.path ?? "")
                            .modifier(BuildField(id:option.id,editor:editor))
                        if let file {
                            Text(file.deletingLastPathComponent().lastPathComponent).font(.callout).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).help(file.path)
                        }
                    }
                    if file != nil {
                        Button("Clear"){editor.draft.recipe.assets[option.id]=nil}.accessibilityLabel("Clear "+option.title)
                    }
                }
            }.disabled(inactive != nil || (reason != nil || unavailable) && binding.wrappedValue.isEmpty && editor.draft.recipe.assets[option.id]==nil)
                .buildHelp(option.title,option.guidance.summary,option.guidance.detail)
            Group {
                if let reason{Text(reason)}
                else if unavailable{Text("This version of ArgyllCMS doesn’t support this option.")}
                else if option.id=="k" || option.id=="K" {
                    Text("For a custom curve, enter p, then white level, start, end and black level (each 0–1), followed by shape (0–2).")
                }else if option.id=="c" || option.id=="d" {
                    Text("Add parameters after the preset code, as in pp a:50 b:20.")
                }
            }.font(.callout).foregroundStyle(.secondary).padding(.leading,38)
        }.padding(.vertical,2)
    }
    var counts:String {
        if editor.draft.handling=="all"{return "\(plan.availableCount) fit · 0 held out · 0 controls"}
        return "\(plan.fitCount) fit · \(plan.holdoutCount) held out · \(plan.controlCount) "+(plan.controlCount==1 ? "control":"controls")
    }
    var coverage:String {
        let used=editor.draft.handling=="all" ? plan.availableCount:plan.fitCount
        var parts=["\(used.formatted()) of \(plan.targetCount.formatted()) patches in the fit"]
        if plan.targetCount>plan.roles.count {parts.append("\((plan.targetCount-plan.roles.count).formatted()) unread")}
        if plan.availableCount<plan.roles.count {parts.append("\(plan.omittedRows.count.formatted()) omitted")}
        return parts.joined(separator:" · ")
    }
    var refitNotice:String? {
        guard editor.draft.handling=="all",plan.fitCount>0,!plan.roles.contains(.diagnostic) else{return nil}
        var parts=[String]()
        if plan.holdoutCount>0 {parts.append("\(plan.holdoutCount) held-out "+(plan.holdoutCount==1 ? "patch":"patches"))}
        if plan.controlCount>0 {parts.append("\(plan.controlCount) "+(plan.controlCount==1 ? "control":"controls"))}
        guard !parts.isEmpty else{return nil}
        return "This build will use "+parts.joined(separator:" and ")+". Use a fresh chart for an independent check."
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
                    Text(input).fixedSize(horizontal:false,vertical:true).help(input)
                    Text("· "+channels.rawValue+" printer · "+String(plan.roles.count)+(plan.roles.count==1 ? " measured patch":" measured patches")).monospacedDigit().layoutPriority(1)
                }.font(.callout).foregroundStyle(.secondary)
                Text(coverage).font(.headline).monospacedDigit().fixedSize(horizontal:false,vertical:true)
            }.padding(.horizontal,20)
            Form {
                Section("Name and destination"){
                    Picker("Save as",selection:Binding(get:{editor.draft.profileGroupID},set:selectProfile)) {
                        Text("New Profile · r1").tag(nil as UUID?)
                        if !groups.isEmpty {
                            Section("Revise Existing Profile") {
                                ForEach(groups,id:\.id){group in Text(group.revisionChoice).tag(Optional(group.id))}
                            }
                        }
                    }.buildHelp("Save as","Choose New Profile to keep an alternative or select a profile to add a revision. In Profiles, choose Make Current to decide which revision appears in Overview.",
                                 "Say you want to compare two ways of printing bright colors. Save each as a new profile so you can test them side by side. If you reprint the chart and want to update an existing profile, select its name. You can still go back to the earlier revision.")
                    TextField("Profile name",text:$editor.draft.name).buildTextField()
                        .modifier(BuildField(id:"name",editor:editor))
                        .buildHelp("Profile name","Include the printer, paper and print setting so you can find the profile in a print dialog. For example, “P900 · Cotton Rag · Fine”. Profile names inside an ICC use plain letters, so other apps show “·” as “-”.",
                                   "The print dialog often lists the name inside the profile. Renaming the file in Finder may leave that name unchanged. Add a version number if you plan to compare two builds from the same sheet.")
                    LabeledContent("Save to",value:destination).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true).help(destination)
                        .buildHelp("Save to","Check where Lightpress will keep the profile. To use it in other Mac apps, open Profiles and choose “Install for My Mac”.",
                                   "A project keeps the profile with the measurements that produced it. If you’re testing two versions, keep both here and install the one you choose after comparing prints. You can return to the other build later.")
                }
                Section("Quality and color mapping"){
                    Picker("Quality",selection:$editor.draft.recipe.quality){Text("Low").tag("l");Text("Medium").tag("m");Text("High").tag("h");Text("Ultra (experimental)").tag("u")}
                        .buildHelp("Quality","Start with Medium for a test print. Try High for a finer lookup table and check whether the print improves. Low builds faster. Reserve Ultra for experiments.",
                                   "A lookup table is a list of colors and the printer values that produce them. The software estimates colors between entries. A finer table leaves smaller gaps. It can take longer to build and won’t repair a misread row, so check the readings first.")
                    LabeledContent("Profile connection space"){
                        Picker("Profile connection space",selection:$editor.draft.recipe.model){Text("Lab LUT").tag("l");Text("XYZ LUT").tag("x")}
                            .pickerStyle(.radioGroup).horizontalRadioGroupLayout().labelsHidden()
                    }.buildHelp("Profile connection space","Use Lab LUT for most printer profiles, especially if your chart has gaps or uneven coverage. Try XYZ LUT if your workflow requires XYZ. Check the result with an independent chart.",
                                "Every profile needs a common way to describe colors so an app can translate between devices. Lab and XYZ are two sets of coordinates for the same colors. A lookup table (LUT) connects those coordinates to printer values. This choice leaves the image file in its original color space.")
                    LabeledContent("Paper surface"){
                        Picker("Paper surface",selection:$editor.draft.medium){Text("Not selected").tag("");Text("Matte").tag("Matte");Text("Glossy / non-matte").tag("Glossy")}
                            .pickerStyle(.radioGroup).horizontalRadioGroupLayout().labelsHidden()
                            .modifier(BuildField(id:"medium",editor:editor))
                    }.buildHelp("Paper surface","Choose Matte for a flat finish or Glossy / non-matte for glossy, satin or luster paper. This records the finish in the ICC header. It leaves the printer driver’s media setting unchanged.",
                                "The header is the part of the file that describes what you profiled. It helps someone identify which print to use. For example, choose Matte for an uncoated cotton paper and use the same media setting in the driver that you used for the chart.")
                    Picker("Gamut mapping",selection:$editor.draft.recipe.mapping){Text("Perceptual table").tag("-s");Text("Perceptual and saturation tables").tag("-S");Text("None").tag("")}
                        .buildHelp("Gamut mapping","Start with Perceptual table for photos to fit colors into the printer’s range. Add a separate saturation table for vivid graphics. Choose None if you only need colorimetric printing.",
                                   "A gamut is the range of colors a device can reproduce. A monitor might show five distinct bright greens where the paper can only show three. Perceptual mapping shifts nearby colors too, which can keep the leaves in a photo from becoming a single flat green.")
                    if editor.draft.recipe.mapping != "" {
                        if editor.draft.recipe.mapping=="-s",editor.draft.recipe.separateSaturation {
                            Text("The expansion or saturation override creates a separate saturation table. Clear both to share the perceptual table.").font(.caption).foregroundStyle(.secondary)
                        }
                        Picker("Mapping source",selection:$editor.draft.recipe.source){ForEach(["Adobe RGB (1998)","sRGB","Custom ICC","Percentage"],id:\.self){Text($0).tag($0)}}
                            .buildHelp("Mapping source","Match the color space of your images. For example, choose sRGB for a collection of sRGB photos. A much wider source gamut can make the print look dull. Use Percentage only to test a specific compression.",
                                       "The same three RGB numbers can describe different colors in different spaces. This choice tells ArgyllCMS which range of colors needs to fit on paper. Check the profile attached to your pictures in your editor. The printer’s paper profile belongs on the output side.")
                        if editor.draft.recipe.source=="Custom ICC" {
                            Button(editor.draft.reference?.lastPathComponent ?? "Choose source ICC…"){choose(["icc","icm"]){editor.draft.reference=$0}}
                                .lineLimit(1).truncationMode(.middle).help(editor.draft.reference?.path ?? "Choose source ICC…")
                                .modifier(BuildField(id:"reference",editor:editor))
                                .buildHelp("Source ICC","Choose the profile that describes your original images. If you edit photos in a custom RGB space, use its ICC file here.",
                                           "An ICC file tells the software what the numbers in an image mean. If a client sends photos in a studio color space, ask for its matching ICC file. Using a profile for a different device could change how much of the image’s color range gets squeezed into the print.")
                        }
                        if editor.draft.recipe.source=="Percentage" {
                            TextField("Mapping percentage",text:$editor.draft.recipe.percent).buildTextField()
                                .monospacedDigit().multilineTextAlignment(.trailing)
                                .modifier(BuildField(id:"percent",editor:editor))
                                .buildHelp("Mapping percentage","Estimate how far the source colors extend beyond the printer’s range. For example, 10 asks ArgyllCMS to fit colors up to 10% beyond that range. Use a source ICC if you have one.",
                                           "This number stands in for a source profile. It describes extra room to allow for colors the paper can’t reproduce. A large estimate can pull colors inward even when they would print well. Try it only when you have a specific range to test.")
                            if editor.draft.recipe.mapping=="-s" {
                                TextField("Optional expansion percentage",text:$editor.draft.recipe.expansion,prompt:Text("Argyll default")).buildTextField()
                                    .monospacedDigit().multilineTextAlignment(.trailing)
                                    .modifier(BuildField(id:"expansion",editor:editor))
                                    .buildHelp("Optional expansion percentage","Leave this blank to share the perceptual mapping unless you’ve overridden the saturation intent. Enter a percentage to expand colors for a separate saturation table.",
                                               "Suppose a poster uses muted colors and the printer can produce brighter ones. Expansion lets the saturation table spread those colors farther apart. Use a test print to check that the change helps the graphics without making similar shades hard to tell apart.")
                            }
                        }else if editor.draft.recipe.mapping=="-S" {
                            TextField("ICC compression (%)",text:value("sourceCompression"),prompt:Text("Use ICC gamut")).buildTextField()
                                .monospacedDigit().multilineTextAlignment(.trailing)
                                .modifier(BuildField(id:"sourceCompression",editor:editor))
                                .buildHelp("ICC compression (%)","Leave this blank to map the full ICC gamut. If you enter a percentage, it controls compression and expansion. The source profile still sets the luminance range.",
                                           "This lets you keep the source profile’s black and white levels while experimenting with how much to squeeze or stretch the colors in between. For example, you could compare two builds if a very wide source profile makes a set of photos look dull.")
                        }
                    }
                }
                Section("Measurements"){
                    LabeledContent("Patch roles",value:counts).monospacedDigit().foregroundStyle(.secondary)
                        .buildHelp("Patch roles","Check how many measurements will shape the profile. Held-out patches test its predictions. Repeated controls help you spot variation in the print or readings.",
                                   "The profile learns from the patches marked for fitting. A patch kept out of that process gives you a fairer test of a color the profile hasn’t seen. A control repeats the same ink mix so you can check whether different parts of the sheet agree.")
                    Picker("Fit inputs",selection:$editor.draft.handling){
                        Text("Keep each fitting observation, including repeats").tag("keep")
                        if unique>0,unique<plan.fitCount,channels == .rgb,averageRestriction==nil {Text("Average repeats · \(unique) distinct printer \(unique==1 ? "value":"values")").tag("average")}
                        if plan.fitCount>0,plan.fitCount<plan.availableCount,!plan.roles.contains(.diagnostic){Text("Include held-out patches and controls · \(plan.availableCount.formatted()) patches").tag("all")}
                    }.buildHelp("Fit inputs","Keep repeats to give frequently measured colors more weight. Average repeats to give each distinct printer value one observation. Including held-out patches and controls keeps your omissions. Use a fresh chart to check that profile.",
                                "If you print the same gray five times and a blue once, keeping all readings gives that gray five chances to influence the result. Averaging gives each ink mix one vote. If the five grays disagree visibly, inspect the print or reread those rows before averaging.")
                    if let refitNotice {Label(refitNotice,systemImage:"exclamationmark.triangle").fixedSize(horizontal:false,vertical:true)}
                    if channels == .rgb,let averageRestriction {Text(averageRestriction).font(.caption).foregroundStyle(.secondary)}
                    if spectral {
                        Picker("Viewing illuminant",selection:Binding(get:{editor.draft.basis.light == nil ? editor.draft.basis.illuminant:"custom"},set:{editor.draft.basis.illuminant=$0;editor.draft.basis.light=nil})){
                            ForEach(["D50","D65","D50M2","A","C","F5","F8","F10"],id:\.self){Text($0).tag($0)}
                            if editor.draft.basis.light != nil {Text(editor.draft.basis.illuminant).tag("custom")}
                        }.buildHelp("Viewing illuminant",ColorChoiceHelp.illuminant,
                                    "An illuminant describes the light falling on the print. A spectrum records how much light the paper reflects at different wavelengths. Together they let the software estimate how the print looks under a particular light. D50 represents a standard daylight used to judge prints.")
                        Button("Choose measured illuminant…"){choose(["sp"]){url in editor.draft.basis.light=try Data(contentsOf:url);editor.draft.basis.illuminant=url.lastPathComponent}}
                            .buildHelp("Measured illuminant",ColorChoiceHelp.illuminantFile,
                                       "A measured spectrum records how much light a lamp produces at each wavelength. Two lamps can look equally white to you yet make the same ink look different. Use the file for the actual viewing light. If you don’t have one, choose a standard light such as D50.")
                        Picker("Observer",selection:Binding(get:{editor.draft.basis.observerFile == nil ? editor.draft.basis.observer:"custom"},set:{editor.draft.basis.observer=$0;editor.draft.basis.observerFile=nil})){
                            ForEach(["1931_2","1964_10","2015_2","2015_10","1955_2","1978_2","shaw"],id:\.self){Text($0).tag($0)}
                            if editor.draft.basis.observerFile != nil {Text(editor.draft.basis.observer).tag("custom")}
                        }.buildHelp("Observer",ColorChoiceHelp.observer,
                                    "A standard observer is a mathematical description of how people see color. The angle describes how much of your view the sample fills. Use 1931_2 for a standard small patch. If a lab sends values for a 10° observer, match its exact observer before comparing numbers.")
                        Button("Choose observer file…"){choose(["cmf"]){url in editor.draft.basis.observerFile=try Data(contentsOf:url);editor.draft.basis.observer=url.lastPathComponent}}
                            .buildHelp("Observer file",ColorChoiceHelp.observerFile,
                                       "These functions tell the software how to turn light at each wavelength into three color values. A research lab may supply its own set to match a particular test. For everyday prints, the built-in observer already supplies those functions.")
                        if rememberBasis {
                            Text("After this build, the next spectral profile in this project will default to \(editor.draft.basis.illuminant) and \(editor.draft.basis.observerLabel).")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        }
                        if editor.draft.basis != .standard {Text("Use this profile with profiles and checks that share its illuminant and observer. Standard ICC profiles use D50 and the 1931 2° observer.").foregroundStyle(.secondary)}
                    }else{
                        Text("To change the illuminant or observer, use spectral readings.").foregroundStyle(.secondary)
                            .buildHelp("Illuminant and observer",ColorChoiceHelp.illuminant+"\n\n"+ColorChoiceHelp.observer,
                                       "The illuminant describes the viewing light. The observer describes how the eye responds to it. These readings already contain calculated colors, so changing either one would require the original measurements at each wavelength. Use a spectral reading if you need to calculate colors under another light.")
                    }
                }
                DisclosureGroup(isExpanded:Binding(get:{editor.advanced},set:editor.showOptions)){
                    TextField("Find an option",text:$editor.filter,prompt:Text("Label or flag")).buildTextField()
                        .focused($filtering)
                        .onChange(of:filtering){_,active in editor.footer?.submit.keyEquivalent=active ? "":"\r"}
                        .onSubmit{filtering=false}
                    let options=BuildOption.all.filter{$0.matches(editor.filter)}
                    if options.isEmpty {
                        HStack {
                            Text("No options match this search.").font(.body)
                            Button("Clear Search"){editor.filter="";filtering=true}.buttonStyle(.borderless)
                        }
                    }else{ForEach(options){optionRow($0)}}
                    Text("The profile name sets −D and −O. Quality uses −q, connection space −a, mapping −s or −S, paper surface −Z, and spectral basis −i and −o. Verbose output (−v) records progress. Input white scaling (−u) and display black override (−B) require an input or display profile.").font(.callout).foregroundStyle(.secondary).padding(.top,12)
                    let unknown=installed.subtracting(PrinterBuildRecipe.namedFlags).sorted()
                    if !unknown.isEmpty {Text("Additional flags in this installation: "+unknown.joined(separator:", "))}
                    DisclosureGroup("Installed colprof help",isExpanded:$editor.showHelp){Text(editor.usage).font(.system(.callout,design:.monospaced)).textSelection(.enabled)}
                        .padding(.top,12)
                } label:{
                    Text("All Argyll options").frame(maxWidth:.infinity,alignment:.leading)
                        .contentShape(Rectangle()).onTapGesture{editor.showOptions(!editor.advanced)}
                }
            }.formStyle(.grouped).scrollContentBackground(.hidden).scrollDisabled(true).fixedSize(horizontal:false,vertical:true)
            if case .success(let argv)=flags {
                DisclosureGroup("Command preview",isExpanded:$editor.showCommand){Text((["colprof"]+argv).map{$0.contains(" ") ? "“"+$0+"”":$0}.joined(separator:" ")).font(.system(.callout,design:.monospaced)).textSelection(.enabled).padding(.top,6)}
                    .padding(.horizontal,20)
            }
            if !editor.issue.isEmpty {Text(editor.issue).foregroundStyle(.red).padding(.horizontal,20)}
        }.frame(maxWidth:744,alignment:.leading).frame(maxWidth:.infinity).padding(4).coordinateSpace(name:"buildForm")
        .task{
            do{editor.usage=try await Task.detached{try InstrumentPort.usage(of:"colprof")}.value;editor.usageError=""}catch{editor.usageError=failureDetail(error)}
        }
    }
}
