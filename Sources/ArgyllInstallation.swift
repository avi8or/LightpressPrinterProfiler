import AppKit
import MachO

enum ArgyllFailure {
    static func start(_ task:Process)throws {
        do {try task.run()}
        catch {
            let tool=task.executableURL
            throw WorkError("Couldn’t start "+(tool?.lastPathComponent ?? "the ArgyllCMS tool")+". "+failureDetail(error,at:tool)+"\n"+ArgyllInstallation.help)
        }
    }
    static func diagnostic(_ output:String)->String? {
        var reason:String?
        for line in output.split(whereSeparator:\.isNewline) {
            // printtarg can put the real reason after its entire option list.
            if let marker=line.range(of:"Diagnostic:") {
                let text=line[marker.upperBound...].trimmingCharacters(in:.whitespaces)
                if !text.isEmpty {return String(line)}
            }
            if reason==nil,line.localizedCaseInsensitiveContains("Error -") || line.localizedCaseInsensitiveContains("Error:") {
                reason=String(line)
            }
        }
        return reason
    }
    static func message(_ task:Process,output:String)->String {
        let tool=task.executableURL?.lastPathComponent ?? "tool"
        let stop=task.terminationReason == .uncaughtSignal ? "stopped by signal":"exited with status"
        let action:String
        switch tool {
        case "printtarg":action="Check the paper size, margins and patch spacing in Target Layout."
        case "targen":action="Review the patch count and generator settings in Patch Design."
        case "spec2cie":action="Check the spectral readings, illuminant and observer."
        case "xicclu":action="Choose a readable RGB printer profile and try the lookup again."
        case "colprof":action="Check the measurement file and Build Profile settings."
        case "average":action="Review the repeated patches or build without averaging."
        case "tiffgamut","extracticc":action="Choose a TIFF or JPEG with an embedded RGB profile."
        default:action="Review the command output in the Task Log."
        }
        let detail=diagnostic(output).map{"\n"+String($0.prefix(600))+"\n"} ?? " "
        return "ArgyllCMS \(tool) \(stop) \(task.terminationStatus)."+detail+action
    }
}

struct ArgyllInstallation {
    static let tools=["targen","printtarg","chartread","spotread","colprof","spec2cie","average","xicclu","extracticc","tiffgamut"]
    static let preference="argyllcms.bin"
    static let credit="Lightpress Studios built Lightpress Printer Profiler as an independent Mac interface to Graeme Gill’s ArgyllCMS. His tools generate printable targets, drive measuring instruments and build ICC profiles."
    static let download=URL(string:"https://www.argyllcms.com/downloadmac.html")!
    static let license="GNU Affero General Public License, version 3 only (AGPL-3.0-only)"
    static let help="Choose Help > Set Up ArgyllCMS… to download the tools or find an existing installation."

    let directory:URL?
    let missing:[String]
    var complete:Bool {missing.isEmpty}
    #if arch(arm64)
    private static let nativeCPU=CPU_TYPE_ARM64,otherCPU=CPU_TYPE_X86_64,otherArch="x86_64"
    #else
    private static let nativeCPU=CPU_TYPE_X86_64,otherCPU=CPU_TYPE_ARM64,otherArch="arm64"
    #endif
    // Under Rosetta the app’s architecture can differ from the host’s
    private static let canRunOtherCPU:Bool = {
        let probe=Process()
        probe.executableURL=URL(fileURLWithPath:"/usr/bin/arch")
        probe.arguments=["-"+otherArch,"/usr/bin/true"]
        probe.standardError=FileHandle.nullDevice
        do{try probe.run();probe.waitUntilExit();return probe.terminationStatus==0}catch{return false}
    }()
    private static func canRun(_ file:URL)->Bool {
        var isDirectory:ObjCBool=false
        let fm=FileManager.default
        guard fm.fileExists(atPath:file.path,isDirectory:&isDirectory),!isDirectory.boolValue,fm.isExecutableFile(atPath:file.path) else{return false}
        if let architectures=CFBundleCopyExecutableArchitecturesForURL(file as CFURL) as? [Int32] {
            return architectures.contains(nativeCPU) || (architectures.contains(otherCPU) && canRunOtherCPU)
        }
        // A script wrapper can be executable even when CFBundle reports no architectures
        guard let handle=try? FileHandle(forReadingFrom:file) else{return false}
        defer{try? handle.close()}
        return (try? handle.read(upToCount:2))==Data("#!".utf8)
    }
    private init(_ folder:URL?) {
        directory=folder
        if let folder {
            missing=Self.tools.filter{!Self.canRun(folder.appendingPathComponent($0))}
        }else{missing=Self.tools}
    }
    // Shared bin directories can contain unrelated tools named average
    var recognized:Bool {["colprof","printtarg","targen","chartread","spotread","xicclu"].contains{!missing.contains($0)}}
    func executable(_ name:String)throws->URL {
        guard let directory,recognized,!missing.contains(name),Self.canRun(directory.appendingPathComponent(name)) else {
            let location=directory.map{" in “"+$0.path+"”"} ?? ""
            throw WorkError("No usable ArgyllCMS tool named “"+name+"”"+location+". "+Self.help)
        }
        return directory.appendingPathComponent(name)
    }
    static func selected(_ folder:URL)->Self {
        let nested=Self(folder.appendingPathComponent("bin",isDirectory:true))
        return nested.recognized ? nested:Self(folder)
    }
    static func useFolder(_ chosen:URL)throws {
        let found=selected(chosen)
        guard found.recognized,let folder=found.directory else {
            throw WorkError("Choose the extracted ArgyllCMS folder or its bin folder. If colprof and printtarg are already there, check that you downloaded the macOS archive for this Mac’s processor.")
        }
        appPreferences.set(folder.path,forKey:preference)
    }
    static func find(in candidates:[URL])->Self {
        var best=Self(nil),seen=Set<String>()
        for folder in candidates where seen.insert(folder.standardizedFileURL.path).inserted {
            let installed=Self(folder)
            if installed.complete{return installed}
            if installed.recognized,installed.missing.count<best.missing.count{best=installed}
        }
        return best
    }
    static func releaseFolders(in applications:URL)->[URL] {
        let entries=(try? FileManager.default.contentsOfDirectory(at:applications,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)) ?? []
        return entries.filter{$0.lastPathComponent.lowercased().hasPrefix("argyll")}.sorted{
            $0.lastPathComponent.compare($1.lastPathComponent,options:[.numeric,.caseInsensitive]) == .orderedDescending
        }.map{$0.appendingPathComponent("bin",isDirectory:true)}
    }
    static func current(automaticSearch:()->Self = automatic)->Self {
        if let chosen=appPreferences.string(forKey:preference),chosen.hasPrefix("/") {
            let selected=Self(URL(fileURLWithPath:chosen,isDirectory:true))
            if selected.recognized{return selected}
        }
        return automaticSearch()
    }
    private static func automatic()->Self {
        let fm=FileManager.default
        let brew=["/opt/homebrew/opt/argyll-cms/bin","/usr/local/opt/argyll-cms/bin","/opt/homebrew/bin","/usr/local/bin"].map{URL(fileURLWithPath:$0,isDirectory:true)}
        let known=find(in:brew)
        if known.complete{return known}
        let applications=fm.urls(for:.applicationDirectory,in:[.localDomainMask,.userDomainMask])
        let inherited=(ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator:":").filter{$0.hasPrefix("/")}.map{URL(fileURLWithPath:String($0),isDirectory:true)}
        return find(in:applications.flatMap(releaseFolders)+inherited+[known.directory].compactMap{$0})
    }
}

final class ArgyllSetupPane {
    private let state=SettingsViewport.heading("")
    private let indicator=NSImageView()
    private let location=NSTextField(wrappingLabelWithString:"")
    private let instructions=workStack([],vertical:true)
    private lazy var disclosure=WorkButton("Installation instructions"){[weak self] in
        guard let self else{return}
        self.showInstructions(self.instructions.isHidden)
    }
    private lazy var chooseFolder=WorkButton("Choose Folder…"){[weak self] in self?.choose()}
    private lazy var automatic=WorkButton("Use Automatic Search"){[weak self] in
        appPreferences.removeObject(forKey:ArgyllInstallation.preference);self?.refresh();self?.onChange?()
    }
    private weak var host:NSView?
    var onChange:(()->Void)?,heightChanged:((CGFloat)->Void)?

    func makeView(width:CGFloat)->NSView {
        let contentWidth=width-40
        func paragraph(_ text:String)->NSTextField {
            let field=NSTextField(wrappingLabelWithString:text)
            field.preferredMaxLayoutWidth=contentWidth
            return field
        }
        let intro=paragraph(ArgyllInstallation.credit)
        let steps=["Download the ARM 64-bit macOS archive for Apple silicon or the AMD 64-bit archive for Intel.",
                   "Double-click the archive in Finder. Move the extracted folder to Applications or another permanent location.",
                   "Click “Check Again”. If tools are missing, click “Choose Folder…” and select the extracted folder or its bin folder."]
        indicator.symbolConfiguration = .init(pointSize:16,weight:.medium)
        let summary=workStack([indicator,state])
        state.preferredMaxLayoutWidth=contentWidth;location.preferredMaxLayoutWidth=contentWidth
        location.isSelectable=true;location.lineBreakMode = .byCharWrapping
        let buttons=workStack([chooseFolder,WorkButton("Check Again"){[weak self] in self?.refresh();self?.onChange?()},automatic])
        let download=WorkButton("Download ArgyllCMS…"){NSWorkspace.shared.open(ArgyllInstallation.download)}
        disclosure.isBordered=false;disclosure.imagePosition = .imageLeading;disclosure.font = .preferredFont(forTextStyle:.headline)
        for (i,text) in steps.enumerated(){
            let number=label(String(i+1)+".",13,.semibold),step=paragraph(text)
            number.textColor = .secondaryLabelColor
            number.widthAnchor.constraint(equalToConstant:16).isActive=true
            step.widthAnchor.constraint(equalToConstant:contentWidth-24).isActive=true
            let row=workStack([number,step]);row.alignment = .firstBaseline
            instructions.addArrangedSubview(row)
        }
        instructions.addArrangedSubview(download)
        intro.font = .preferredFont(forTextStyle:.callout);intro.textColor = .secondaryLabelColor
        let rule=SettingsViewport.divider()
        let body=NSStackView(views:[summary,location,buttons,rule,disclosure,instructions,intro])
        body.orientation = .vertical;body.alignment = .leading;body.spacing=10
        body.setCustomSpacing(16,after:buttons);body.setCustomSpacing(16,after:instructions)
        let host=NSView();host.addSubview(body);body.translatesAutoresizingMaskIntoConstraints=false
        self.host=host
        NSLayoutConstraint.activate([body.topAnchor.constraint(equalTo:host.topAnchor,constant:20),
            body.bottomAnchor.constraint(equalTo:host.bottomAnchor,constant:-20),body.leadingAnchor.constraint(equalTo:host.leadingAnchor,constant:20),
            body.trailingAnchor.constraint(equalTo:host.trailingAnchor,constant:-20)])
        for field in [intro as NSView,rule,location]{field.widthAnchor.constraint(equalTo:body.widthAnchor).isActive=true}
        let size=host.widthAnchor.constraint(equalToConstant:width)
        size.priority = .init(999);size.isActive=true
        refresh()
        return host
    }
    func refresh(){
        let result=ArgyllInstallation.current()
        indicator.image=NSImage(systemSymbolName:result.complete ? "checkmark.circle.fill":"exclamationmark.triangle.fill",accessibilityDescription:nil)
        indicator.contentTintColor=result.complete ? .systemGreen:.systemOrange
        state.stringValue=result.complete ? "All \(ArgyllInstallation.tools.count) ArgyllCMS tools found":(result.recognized ? "Incomplete ArgyllCMS installation":"ArgyllCMS tools not found")
        var details=[String]()
        let saved=appPreferences.string(forKey:ArgyllInstallation.preference)
        if let saved,saved != result.directory?.path{details.append("No usable ArgyllCMS tools in "+saved)}
        if let directory=result.directory{details.append("Using "+directory.path)}
        if result.recognized && !result.complete{details.append("Missing or incompatible tools: "+result.missing.joined(separator:", "))}
        if !result.recognized{details.append("Choose an existing installation or follow the download steps below.")}
        location.stringValue=details.joined(separator:"\n")
        automatic.isHidden=saved==nil;automatic.isEnabled=saved != nil
        chooseFolder.bezelColor=result.complete ? nil:.controlAccentColor
        showInstructions(!result.complete)
    }
    private func showInstructions(_ expanded:Bool) {
        instructions.isHidden = !expanded
        disclosure.image=NSImage(systemSymbolName:expanded ? "chevron.down":"chevron.right",accessibilityDescription:nil)
        disclosure.setAccessibilityValue(expanded ? "Expanded":"Collapsed")
        host?.window?.recalculateKeyViewLoop()
        if let host {host.layoutSubtreeIfNeeded();heightChanged?(ceil(host.fittingSize.height))}
    }
    private func choose(){
        guard let window=state.window else{return}
        let panel=NSOpenPanel();panel.canChooseFiles=false;panel.canChooseDirectories=true;panel.allowsMultipleSelection=false
        panel.prompt="Use Folder";panel.message="Choose the extracted ArgyllCMS folder or the bin folder that contains its tools."
        panel.beginSheetModal(for:window){[weak self] response in
            guard response == .OK,let chosen=panel.url else{return}
            do{try ArgyllInstallation.useFolder(chosen);self?.refresh();self?.onChange?()}
            catch{failureAlert(error,operation:"Couldn’t use the selected ArgyllCMS folder",at:chosen).beginSheetModal(for:window)}
        }
    }
}
