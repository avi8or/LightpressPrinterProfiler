import AppKit

private extension NSTabView {
    @objc func selectSpotPage(_ sender:PageNavigation) {
        selectTabViewItem(at:sender.selectedSegment)
    }
}

final class SpotChoices:NSStackView {
    var changed:(()->Void)?
    private(set) var selection:Int
    init(_ name:String,_ choices:[String],selected:Int,vertical:Bool=false) {
        selection=selected
        super.init(frame:.zero)
        orientation=vertical ? .vertical:.horizontal
        alignment=vertical ? .leading:.centerY;spacing=8
        setAccessibilityRole(.radioGroup);setAccessibilityLabel(name)
        for (index,title) in choices.enumerated() {
            let choice=NSButton(radioButtonWithTitle:title,target:self,action:#selector(choose(_:)))
            choice.state=index==selected ? .on:.off;choice.tag=index
            addArrangedSubview(choice)
        }
    }
    required init?(coder:NSCoder){fatalError()}
    @objc private func choose(_ sender:NSButton){selection=sender.tag;changed?()}
}

struct SpotOptions:Equatable {
    struct Option {
        let flag:String,title:String,group:Int,choices:[String],isFile:Bool,output:Bool
        init(_ flag:String,_ title:String,_ group:Int,_ choices:[String]=[],file:Bool=false,output:Bool=false) {
            self.flag=flag;self.title=title;self.group=group;self.choices=choices;isFile=file;self.output=output
        }
    }
    static let groups=["Capture","Color","Results","Timing","Service"]
    static let capture=["Reflection","Transmission","Emission","Display white relative","Display white normalized","Projector","Projector white relative","Projector white normalized","Ambient","Ambient flash","Paper-white relative"]
    static let flags=["","-t","-e","-ew","-eb","-p","-pw","-pb","-a","-f","-rw"]
    static let options:[Option]=[
        Option("mode","Measurement mode",0,capture),Option("-y","Display type",0),Option("-c","Port override",0),
        Option("-i","Illuminant",1,["Default","A","C","D50","D50M2","D65","F5","F8","F10"]),Option("-I","FWA simulated illuminant",1,["Default","M0","M1","M2","A","C","D50","D50M2","D65","F5","F8","F10"]),Option("-Q","Observer",1,["Default","1931_2","1964_10","2015_2","2015_10","1955_2","1978_2","shaw"]),Option("observerFile","Custom observer (.cmf)",1,file:true),
        Option("-w","Use illuminant for Lab white",1,["Off","On"]),Option("filter","Physical filter override",1,["Use M condition","D65"]),Option("-A","XRGA calibration",1,["Default","N","A","X","G"]),
        Option("-X","Colorimeter correction",1,file:true),Option("-E","Emission filter spectrum",1,file:true),Option("-R","Reference spectrum",1,file:true),
        Option("coordinates","Reported coordinates",2,["Lab","Yxy","LCh","Yuv"]),
        Option("-S","Plot spectrum",2,["Off","On"]),Option("-V","Reference statistics",2,["Off","On"]),Option("-T","Color temperature and rendering",2,["Mode default","Show","Hide"]),Option("-d","Density",2,["Off","On"]),
        Option("-H","High spectral resolution",3,["Off","On"]),Option("-N","Suppress automatic calibration",3,["Off","On"]),Option("refresh","Display refresh",3,["Automatic","Refresh","Non-refresh"]),Option("rate","Override refresh (Hz)",3),Option("averaging","Instrument averaging",3,["Default","a","aa","aaa"]),Option("integration","Non-adaptive integration",3,["Off","On"]),
        Option("-W","Serial flow control",4,["Default","n","h","x"]),Option("-D","Diagnostic level",4),Option("-O","One calibration or reading, then exit",4,["Off","On"]),Option("oneSpectrum","One-shot spectrum (.sp)",4,file:true,output:true),Option("service","Instrument service",4,["Off","Lamp test","Lamp remediation"]),Option("tile","Write white tile",4,file:true,output:true),Option("sensitivity","Write sensitivity files",4,file:true,output:true),Option("log","Write readings log",4,file:true,output:true)]
    var values=[String:String](),identities=[String:ExternalInputIdentity]()
    var mode:Int {Self.capture.firstIndex(of:values["mode"] ?? "") ?? 0}
    var reflective:Bool {mode==0 || mode==10}
    var usesMCondition:Bool {reflective && values["filter"]==nil}
    func measurementCondition(_ requested:String)->String {
        if !reflective {return Self.capture[mode]}
        return usesMCondition ? requested:"D65 filter"
    }
    var basis:String {
        let light=identities["-i"]?.sha256 ?? values["-i"] ?? "D50",observer=identities["observerFile"]?.sha256 ?? values["observerFile"] ?? values["-Q"] ?? "1931_2"
        return [Self.capture[mode],light,observer,values["-w"]=="On" ? light:"D50"].joined(separator:" / ")
    }
    var corrections:String? {
        let standard=values["-A"].flatMap{["A":"XRGA","G":"GMDI","X":"XRDI","N":"Native calibration"][$0]}
        let items=[standard,identities["-E"].map{"Emission filter SHA-256 "+$0.sha256},identities["-X"].map{"Colorimeter correction SHA-256 "+$0.sha256}].compactMap{$0}
        return items.isEmpty ? nil:items.joined(separator:" · ")
    }
    var fwaIlluminant:String {
        // Without -I, xsp2cie uses the observer illuminant as its target
        let key=values["-I"]==nil ? "-i":"-I"
        return identities[key].map{"Spectrum SHA-256 "+$0.sha256} ?? values[key] ?? "D50"
    }
    var relative:Bool {[3,4,6,7,10].contains(mode)}
    var oneShot:Bool {values["-O"]=="On" || values["oneSpectrum"] != nil}
    private var ambient:Bool {mode==8 || mode==9}
    var rendering:Bool {values["-T"].map{$0=="Show"} ?? ambient}
    private var coordinateFlag:String? {["Yxy":"-x","LCh":"-h","Yuv":"-u"][values["coordinates"] ?? ""]}
    var arguments:[String] {
        var args=[String]()
        for item in Self.options {
            guard let value=values[item.flag],!value.isEmpty,value != item.choices.first else{continue}
            switch item.flag {
            case "mode":args.append(Self.flags[mode])
            case "-Q":if values["observerFile"]==nil{args += ["-Q",value]}
            case "observerFile":args += ["-Q",value]
            case "coordinates":if let coordinateFlag{args.append(coordinateFlag)}
            case "-T":if rendering != ambient{args.append("-T")}
            case "-O","oneSpectrum":break
            case "filter":args.append("-F6")
            case "refresh":args += ["-Y",value=="Refresh" ? "r":"n"]
            case "rate":args += ["-Y","R:"+value]
            case "averaging":args += ["-Y",value]
            case "integration":args += ["-Y","A"]
            case "service":args += ["-Y",value=="Lamp test" ? "l":"L"]
            case "tile","sensitivity":args += ["-Y",(item.flag=="tile" ? "W:":"S:")+SpotOutputs.staged[item.flag]!]
            case "log":break
            default:args += value=="On" ? [item.flag]:[item.flag,value]
            }
        }
        if values["log"] != nil {args.append(SpotOutputs.staged["log"]!)}
        return args
    }
    struct Context {
        var help:InstrumentPort.Help?,port:String?,highResolution:Bool?,polarised:Bool?,evidencePort:String?
        var simulation:SimulatedInstrument?
        func capabilities(override:String?)->InstrumentCapabilities {
            InstrumentCapabilities(device:device(override:override),simulation:simulation,polarised:matchesEvidence(override:override) ? polarised:nil)
        }
        func device(override:String?)->String? {
            if let override,let number=Int(override),let ports=help?.ports{return number>0 && number<=ports.count ? ports[number-1]:nil}
            return port ?? help?.ports.first
        }
        // Match capability reports by port label because reconnecting can change port numbers
        func matchesEvidence(override:String?)->Bool {return help==nil || evidencePort != nil && evidencePort==device(override:override)}
    }
    private func advertised(_ flag:String,by help:InstrumentPort.Help?)->Bool {
        guard let help,!flag.isEmpty else{return true}
        return help.text.components(separatedBy:.newlines).contains{line in
            line.split(whereSeparator:\.isWhitespace).first.map{String($0)==flag} ?? false
        }
    }
    func unavailable(_ item:Option,in context:Context)->String? {
        let key=item.flag
        if ["refresh","service"].contains(key),values[key]==nil {
            for choice in item.choices.dropFirst(){
                var option=self;option.values[key]=choice
                if option.unavailable(item,in:context)==nil{return nil}
            }
        }
        if ["refresh","rate"].contains(key),!(2...7).contains(mode){return "Requires an emission or projector mode."}
        if key=="-E",!(2...7).contains(mode){return "Requires an emission or projector mode."}
        if key=="filter",!reflective{return "Requires a reflective measurement mode."}
        let capability=context.capabilities(override:values["-c"])
        if key=="filter",capability.family != "ss" {return "The D65 filter requires a Spectrolino or SpectroScan."}
        if key=="-w",coordinateFlag=="-x" || coordinateFlag=="-u" {return "Choose Lab or LCh to change its reference white. Lightpress derives D50 Lab from XYZ for Yxy and Yuv."}
        if ["-i","-I","-w"].contains(key),(2...9).contains(mode) {return "Applies only to reflected or transmitted light."}
        if capability.spectral==false {
            if ["-i","-I","-H","-S","oneSpectrum","tile"].contains(key){return "Requires a reader with spectral measurements."}
            if ["-Q","observerFile"].contains(key),capability.family != "i1d3" {return "A custom observer requires spectral measurements or CCSS support."}
        }
        if key=="-H",context.matchesEvidence(override:values["-c"]),context.highResolution==false{return "This instrument doesn’t support high resolution."}
        let aliases=["coordinates":coordinateFlag ?? "","observerFile":"-Q","oneSpectrum":"-O","filter":"-F","refresh":"-Y","rate":"-Y","averaging":"-Y","integration":"-Y","service":"-Y","tile":"-Y","sensitivity":"-Y","mode":Self.flags[mode],"log":""]
        let flag=aliases[key] ?? key
        if !advertised(flag,by:context.help){return "This version of spotread doesn’t list “"+flag+"”."}
        if flag=="-Y",let help=context.help {
            let option:String
            switch key {
            case "refresh":option=values[key]=="Non-refresh" ? "n":"r"
            case "rate":option="R:"
            case "integration":option="A"
            case "averaging":option="a"
            case "service":option=values[key]=="Lamp test" ? "l":"L"
            case "tile":option="W:"
            default:option="S:"
            }
            let available=help.text.components(separatedBy:.newlines).contains{line in
                let words=line.split(whereSeparator:\.isWhitespace)
                return words.count>1 && words[0]=="-Y" && words[1].split(separator:"|").contains{value in option.hasSuffix(":") ? value.hasPrefix(option):value==option}
            }
            if !available{return "This version of spotread doesn’t list “-Y "+option+"”."}
        }
        return nil
    }
    func command(condition:String,context:Context)throws->[String] {
        if let level=values["-D"],(!level.utf8.allSatisfy({(48...57).contains($0)}) || Int32(level)==nil){throw WorkError("Enter a nonnegative whole number for the diagnostic level.")}
        if let override=values["-c"] {
            guard override.utf8.allSatisfy({(48...57).contains($0)}),let number=Int(override),(1...40).contains(number) else{throw WorkError("Enter an instrument port from 1 to 40.")}
            if let ports=context.help?.ports,!ports.isEmpty,number>ports.count{throw WorkError("Choose a port listed by spotread.")}
        }
        if let rate=values["rate"] {
            guard let value=Double(rate),value.isFinite,(5...150).contains(value) else{throw WorkError("Enter a refresh rate between 5 and 150 Hz.")}
        }
        if let display=values["-y"],display.range(of:#"^_?[A-Za-z0-9]$"#,options:.regularExpression)==nil{throw WorkError("Enter one display type code listed by spotread.")}
        _=try SpotOutputs(values)
        for option in Self.options where values[option.flag] != nil {
            if !option.choices.isEmpty,let value=values[option.flag],!option.choices.contains(value),!(["-i","-I"].contains(option.flag) && value.hasPrefix("/")) {throw WorkError("Choose a listed option for “"+option.title+"”.")}
            if let reason=unavailable(option,in:context){throw WorkError("“"+option.title+"” — "+reason)}
        }
        let port=try values["-c"]==nil ? context.help?.resolvedPort(context.port).number:nil
        let capability=context.capabilities(override:values["-c"])
        // Keep -v before the log name because a bare -O consumes the next positional argument
        var args=oneShot ? ["-O"]:[]
        if values["oneSpectrum"] != nil{args.append(SpotOutputs.staged["oneSpectrum"]!)}
        args.append("-v")
        if let port {args+=["-c",String(port)]}
        if capability.spectral==true && values["-S"]==nil {args.append("-s")}
        if usesMCondition,condition != ChartAcquisition.native {
            guard capability.conditions.contains(condition),let filter=ChartAcquisition.modes.first(where:{$0.0==condition})?.1 else{
                throw WorkError("This reader cannot select \(condition). Choose “Instrument default” or another reader.")
            }
            if !advertised("-F",by:context.help){throw WorkError("This version of spotread doesn’t list the “-F” option for this measurement condition.")}
            args.append(filter)
        }
        return args+arguments
    }
    static func fileTypes(_ key:String)->[String] {
        switch key {case "observerFile":return ["cmf"];case "-X":return ["ccmx","ccss"];default:return ["sp"]}
    }
    static func validateFile(_ url:URL,key:String)throws {
        let types=fileTypes(key)
        guard types.contains(url.pathExtension.lowercased()),let table=try WorkTable.read(url).first,!table.rows.isEmpty else{throw WorkError("Choose a readable "+types.joined(separator:" or ")+" file.")}
        let signatures=key=="observerFile" ? ["CMF"]:key=="-X" ? ["CCMX","CCSS"]:["SPECT"]
        guard signatures.contains(table.kind.uppercased()) else{throw WorkError("The file does not contain "+signatures.joined(separator:" or ")+" data.")}
        let columns:[Int]
        if table.kind.uppercased()=="CCMX" {
            guard table.rows.count==3,let matrix=table.indices(["XYZ_X","XYZ_Y","XYZ_Z"]) else{throw WorkError("A colorimeter correction matrix needs three XYZ rows.")}
            columns=matrix
        }else{
            columns=table.fields.indices.filter{table.fields[$0].hasPrefix("SPEC_")}
            guard columns.count>=2,table.kind.uppercased() != "CMF" || table.rows.count==3 else{throw WorkError("Choose a file with wavelength samples for this input. A custom observer needs three sensitivity curves.")}
        }
        for (index,row) in table.rows.enumerated() {
            if let column=columns.first(where:{Double(row[$0])?.isFinite != true}) {
                throw WorkError("“\(url.lastPathComponent)” needs a finite number in row \(index+1), column \(table.fields[column]). Check the measurement or select the original file.")
            }
        }
    }
    func validateInputs()throws{
        _=try SpotOutputs(values)
        for option in Self.options where !option.output {
            guard let path=values[option.flag],option.isFile || (["-i","-I"].contains(option.flag) && !option.choices.contains(path)) else{continue}
            let url=URL(fileURLWithPath:path)
            do{try Self.validateFile(url,key:option.flag);try identities[option.flag]?.verify(url)}
            catch{throw WorkError("Check “"+option.title+"” in “Session Options…”. "+failureDetail(error,at:url))}
        }
    }
    static func edit(_ original:Self,in window:NSWindow,running:Bool,condition:String,context:Context,apply:@escaping(Self)->Void){
        let size=NSSize(width:min(660,window.contentLayoutRect.width-32),height:min(540,window.contentLayoutRect.height-32))
        let sheet=NSPanel(contentRect:NSRect(origin:.zero,size:size),styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        sheet.title="Spot Read session options";sheet.contentMinSize=NSSize(width:min(520,size.width),height:min(360,size.height))
        let heading=inspectorHeading("Spot Read session options")
        let summary=NSTextField(wrappingLabelWithString:context.help==nil ? "spotread didn’t list its supported options.":running ? "Changes apply the next time you connect.":"These settings apply when you connect.")
        summary.textColor = .secondaryLabelColor
        let ok=WorkButton("Apply"){[weak sheet] in if let sheet {sheet.sheetParent?.endSheet(sheet,returnCode:.OK)}}
        let cancel=WorkButton("Cancel"){[weak sheet] in if let sheet {sheet.sheetParent?.endSheet(sheet,returnCode:.cancel)}}
        ok.keyEquivalent="\r";cancel.keyEquivalent="\u{1b}"
        let tabs=NSTabView(),preview=NSTextField(wrappingLabelWithString:""),command=NSScrollView()
        tabs.tabViewType = .noTabsNoBorder
        let pages=PageNavigation(labels:groups,trackingMode:.selectOne,target:tabs,action:#selector(NSTabView.selectSpotPage(_:)))
        pages.selectedSegment=0;pages.setAccessibilityLabel("Session options page")
        var draft=original,refreshRows=[()->Void]()
        func update(){
            refreshRows.forEach{$0()}
            do{
                let args=try draft.command(condition:condition,context:context)
                preview.stringValue=(["spotread"]+args).map{$0.contains(" ") ? "“"+$0+"”":$0}.joined(separator:" ");ok.isEnabled=true
            }catch{preview.stringValue=failureDetail(error);ok.isEnabled=false}
            preview.toolTip=preview.stringValue
            command.contentView.scroll(to:.zero)
        }
        let labelWidth:CGFloat=170
        for (g,title) in groups.enumerated(){
            var rows=[[NSView]]()
            for item in options where item.group==g {
                let key=item.flag,control:NSView
                if ["-i","-I"].contains(key) {
                    let popup=LivePopUpButton(),custom="Spectrum file"
                    popup.addItems(withTitles:item.choices+[custom]);popup.item(withTitle:custom)?.isEnabled=false;popup.autoenablesItems=false
                    let value=draft.values[key] ?? item.choices[0],file=item.choices.contains(value) ? "":value
                    popup.selectItem(withTitle:file.isEmpty ? value:custom);popup.setAccessibilityLabel(item.title)
                    let input=ExternalInputRow(path:file,identity:draft.identities[key],title:item.title+" spectrum",extensions:["sp"],validate:{try validateFile($0,key:key)},changed:{url,identity in
                        draft.values[key]=url.path;draft.identities[key]=identity;popup.selectItem(withTitle:custom);update();return url
                    },cleared:{draft.values[key]=nil;draft.identities[key]=nil;popup.selectItem(at:0);update()})
                    popup.changed={[weak popup,weak input] in
                        let choice=popup?.titleOfSelectedItem
                        draft.values[key]=choice==item.choices[0] ? nil:choice;draft.identities[key]=nil;input?.update(path:"",identity:nil);update()
                    }
                    let fields=workStack([popup,input],vertical:true)
                    NSLayoutConstraint.activate([popup.widthAnchor.constraint(equalTo:fields.widthAnchor),input.widthAnchor.constraint(equalTo:fields.widthAnchor)])
                    control=fields
                }else if item.choices==["Off","On"] {
                    let toggle=WorkButton("Enabled"){
                        draft.values[key]=draft.values[key]=="On" ? nil:"On";update()
                    }
                    toggle.setButtonType(.switch);toggle.isBordered=false
                    toggle.state=draft.values[key]=="On" ? .on:.off
                    control=toggle
                }else if (2...3).contains(item.choices.count) {
                    let group=SpotChoices(item.title,item.choices,selected:item.choices.firstIndex(of:draft.values[key] ?? "") ?? 0,vertical:true)
                    group.changed={[weak group] in
                        guard let index=group?.selection else{return}
                        draft.values[key]=index==0 ? nil:item.choices[index];update()
                    }
                    control=group
                }else if !item.choices.isEmpty {
                    let picker=LivePopUpButton();picker.addItems(withTitles:item.choices);picker.selectItem(withTitle:draft.values[key] ?? item.choices[0])
                    picker.changed={[weak picker] in let v=picker?.titleOfSelectedItem;draft.values[key]=v==item.choices[0] ? nil:v;update()}
                    if key=="mode" || key=="service" {
                        picker.autoenablesItems=false
                        refreshRows.append{[weak picker] in
                            for choice in item.choices.dropFirst(){
                                var candidate=draft;candidate.values[key]=choice
                                let reason=candidate.unavailable(item,in:context),entry=picker?.item(withTitle:choice)
                                entry?.isEnabled=reason==nil;entry?.toolTip=reason
                            }
                        }
                    }
                    control=picker
                }else if item.isFile && !item.output {
                    control=ExternalInputRow(path:draft.values[key] ?? "",identity:draft.identities[key],title:item.title,extensions:fileTypes(key),validate:{try validateFile($0,key:key)},changed:{url,identity in
                        draft.values[key]=url.path;draft.identities[key]=identity;update();return url
                    },cleared:{draft.values[key]=nil;draft.identities[key]=nil;update()})
                }else{
                    let field=LiveTextField(string:draft.values[key] ?? "");field.placeholderString=item.output ? "Choose an output file":"Argyll default"
                    field.changed={text in let value=text.trimmingCharacters(in:.whitespacesAndNewlines);draft.values[key]=value.isEmpty ? nil:value;update()}
                    if item.output {
                        let reveal=WorkButton("Show in Finder"){if let path=draft.values[key]{NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:path)])}}
                        let choose=WorkButton("Choose…"){[weak field] in
                            guard let sheet=field?.window else{return}
                            let panel=NSSavePanel();panel.beginSheetModal(for:sheet){response in
                                if response == .OK,let url=panel.url{field?.stringValue=url.path;draft.values[key]=url.path;update()}
                            }
                        }
                        refreshRows.append{[weak reveal] in reveal?.isHidden=draft.values[key].map{!FileManager.default.fileExists(atPath:$0)} ?? true}
                        let buttons=workStack([choose,reveal]);buttons.detachesHiddenViews=true
                        let fields=workStack([field,buttons],vertical:true)
                        field.widthAnchor.constraint(equalTo:fields.widthAnchor).isActive=true
                        control=fields
                    }else{control=field}
                }
                let note=NSTextField(wrappingLabelWithString:"");note.font = .preferredFont(forTextStyle:.caption1);note.textColor = .secondaryLabelColor
                let container=workStack([control,note],vertical:true);container.detachesHiddenViews=true
                control.widthAnchor.constraint(equalTo:container.widthAnchor).isActive=true
                note.widthAnchor.constraint(equalTo:container.widthAnchor).isActive=true
                control.setAccessibilityLabel(item.title)
                refreshRows.append{[weak control,weak note] in
                    let reason=draft.unavailable(item,in:context)
                    let deviceSpecific=["-H","-y","-X","-N","refresh","rate","averaging","integration","service","tile","sensitivity"]
                    let verified=key=="-H" && context.matchesEvidence(override:draft.values["-c"]) && context.highResolution != nil
                    var unknown=deviceSpecific.contains(key) && !verified ? "This instrument may not support “"+item.title+"”.":""
                    if key=="-T" {unknown="For this mode, the report is "+(draft.rendering ? "on.":"off.")}
                    if key=="oneSpectrum" {unknown="Choosing a file also enables one shot. If calibration ends the session, no spectrum is recorded."}
                    if item.output {unknown+=" Choose a new file for each connection. Files are saved when the instrument disconnects."}
                    if key=="sensitivity",let path=draft.values[key] {unknown+=" The companion file is xyz"+(path as NSString).lastPathComponent+"."}
                    note?.stringValue=reason ?? unknown;note?.isHidden=reason==nil && unknown.isEmpty
                    control?.setAccessibilityHelp(reason ?? unknown)
                    let enabled=reason==nil || draft.values[key] != nil || key=="mode"
                    if let group=control as? SpotChoices {
                        for button in group.arrangedSubviews.compactMap({$0 as? NSButton}) {
                            var candidate=draft;candidate.values[key]=button.tag==0 ? nil:item.choices[button.tag]
                            let problem=button.tag==0 ? nil:candidate.unavailable(item,in:context)
                            button.isEnabled=enabled && problem==nil
                            button.toolTip=problem;button.setAccessibilityHelp(problem ?? reason ?? unknown)
                        }
                    }else if let control=control as? NSControl{control.isEnabled=enabled}
                    else if let control{descendants(control,NSControl.self).forEach{$0.isEnabled=enabled}}
                }
                let name=NSTextField(wrappingLabelWithString:item.title)
                name.font = .systemFont(ofSize:NSFont.systemFontSize)
                name.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
                rows.append([name,container])
            }
            let grid=NSGridView(views:rows);grid.column(at:0).xPlacement = .fill;grid.column(at:0).width=labelWidth
            grid.column(at:1).xPlacement = .fill
            grid.rowSpacing=12;grid.columnSpacing=14;grid.yPlacement = .top
            for row in rows {row[1].widthAnchor.constraint(equalTo:grid.widthAnchor,constant:-(labelWidth+grid.columnSpacing)).isActive=true}
            let scroll=NSScrollView(),document=WorkFlippedView()
            scroll.drawsBackground=false;scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true
            scroll.documentView=document;document.translatesAutoresizingMaskIntoConstraints=false
            document.addSubview(grid);grid.translatesAutoresizingMaskIntoConstraints=false
            NSLayoutConstraint.activate([document.leadingAnchor.constraint(equalTo:scroll.contentView.leadingAnchor),
                document.topAnchor.constraint(equalTo:scroll.contentView.topAnchor),document.widthAnchor.constraint(equalTo:scroll.contentView.widthAnchor),
                grid.leadingAnchor.constraint(equalTo:document.leadingAnchor,constant:16),grid.trailingAnchor.constraint(equalTo:document.trailingAnchor,constant:-16),
                grid.topAnchor.constraint(equalTo:document.topAnchor,constant:16),grid.bottomAnchor.constraint(equalTo:document.bottomAnchor,constant:-16)])
            let item=NSTabViewItem(identifier:title);item.label=title;item.view=scroll;tabs.addTabViewItem(item)
        }
        update();preview.font = .monospacedSystemFont(ofSize:11,weight:.regular);preview.isSelectable=true
        preview.setAccessibilityLabel("Command or connection issue")
        command.drawsBackground=false;command.hasVerticalScroller=true;command.autohidesScrollers=true
        let document=WorkFlippedView()
        command.documentView=document;document.addSubview(preview)
        document.translatesAutoresizingMaskIntoConstraints=false;preview.translatesAutoresizingMaskIntoConstraints=false
        let fitCommand=command.heightAnchor.constraint(equalTo:preview.heightAnchor)
        fitCommand.priority = .defaultHigh
        NSLayoutConstraint.activate([document.topAnchor.constraint(equalTo:command.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo:command.contentView.leadingAnchor),document.widthAnchor.constraint(equalTo:command.contentView.widthAnchor),
            preview.topAnchor.constraint(equalTo:document.topAnchor),preview.bottomAnchor.constraint(equalTo:document.bottomAnchor),
            preview.leadingAnchor.constraint(equalTo:document.leadingAnchor),preview.trailingAnchor.constraint(equalTo:document.trailingAnchor),
            command.heightAnchor.constraint(lessThanOrEqualToConstant:64),fitCommand])
        let root=NSView(),buttons=workStack([cancel,ok]);sheet.contentView=root
        for child in [heading,summary,pages,tabs,command,buttons] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints=false;root.addSubview(child)
        }
        for child in [heading,summary,tabs,command] as [NSView] {
            child.leadingAnchor.constraint(equalTo:root.leadingAnchor,constant:20).isActive=true
            child.trailingAnchor.constraint(equalTo:root.trailingAnchor,constant:-20).isActive=true
        }
        preview.setContentCompressionResistancePriority(.required,for:.vertical)
        NSLayoutConstraint.activate([heading.topAnchor.constraint(equalTo:root.topAnchor,constant:16),
            summary.topAnchor.constraint(equalTo:heading.bottomAnchor,constant:4),pages.topAnchor.constraint(equalTo:summary.bottomAnchor,constant:12),
            pages.leadingAnchor.constraint(equalTo:heading.leadingAnchor),pages.trailingAnchor.constraint(lessThanOrEqualTo:heading.trailingAnchor),
            tabs.topAnchor.constraint(equalTo:pages.bottomAnchor,constant:8),
            command.topAnchor.constraint(equalTo:tabs.bottomAnchor,constant:12),buttons.topAnchor.constraint(equalTo:command.bottomAnchor,constant:14),
            buttons.trailingAnchor.constraint(equalTo:command.trailingAnchor),buttons.bottomAnchor.constraint(equalTo:root.bottomAnchor,constant:-16)])
        window.beginSheet(sheet){answer in if answer == .OK {apply(draft)}}
    }
}
