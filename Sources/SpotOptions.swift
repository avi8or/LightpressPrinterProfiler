import AppKit

enum ColorChoiceHelp {
    static let illuminant="Use D50 for standard print work. If the job specifies another viewing light, such as D65, choose it here. ArgyllCMS uses this light to calculate color values from spectra. The instrument’s light stays the same."
    static let observer="Keep the CIE 1931 2° observer (1931_2) for standard print work. Use another observer when the reference specifies one. Two observers can give different Lab values for the same spectrum."
    static let illuminantFile="Use a .sp file if you have the spectrum of the light where people will view the print. For example, a gallery may supply the spectrum of its lamps."
    static let observerFile="Choose a .cmf file only if the job specifies custom color matching functions. Use the same file when you check the result."
    static let fwa="Optical brighteners can make paper look bluer under light with more UV. Use compensation to estimate how that paper responds to a different light. Paper without brighteners needs no compensation."
}

final class ColorChoiceInfoButton:NSButton {
    private let heading:String,advice:String
    private let panel=NSPopover()
    var helpIsVisible:Bool {panel.isShown}
    init(_ title:String,_ advice:String){
        heading=title;self.advice=advice
        super.init(frame:.zero)
        self.title="";image=NSImage(systemSymbolName:"info.circle",accessibilityDescription:nil)
        isBordered=false;imagePosition = .imageOnly;contentTintColor = .secondaryLabelColor
        toolTip="About "+title;setAccessibilityLabel("About "+title);setAccessibilityHelp(advice)
        target=self;action=#selector(openHelp)
    }
    required init?(coder:NSCoder){fatalError("Programmatic control")}
    @objc func openHelp(){
        if panel.isShown {panel.close();return}
        let width:CGFloat=advice.contains("\n\n") ? 360:310
        let name=NSTextField(wrappingLabelWithString:heading)
        name.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title3).pointSize,weight:.semibold)
        name.setAccessibilityRole(NSAccessibility.Role(rawValue:"AXHeading"))
        let content=workStack([name],vertical:true);content.spacing=10
        name.widthAnchor.constraint(equalToConstant:width).isActive=true
        for (index,text) in advice.components(separatedBy:"\n\n").enumerated() {
            let body=NSTextField(wrappingLabelWithString:text)
            body.font = .preferredFont(forTextStyle:.body)
            body.textColor = index==0 ? .labelColor:.secondaryLabelColor
            body.preferredMaxLayoutWidth=width;body.widthAnchor.constraint(equalToConstant:width).isActive=true
            body.isSelectable=true;content.addArrangedSubview(body)
        }
        panel.setPaddedContent(content,width:width,on:window?.screen)
        panel.behavior = .transient;panel.show(relativeTo:bounds,of:self,preferredEdge:.maxX)
    }
}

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
        let flag:String,title:String,group:Int,choices:[String],isFile:Bool,output:Bool,advice:String
        init(_ flag:String,_ title:String,_ group:Int,_ choices:[String]=[],file:Bool=false,output:Bool=false,advice:String,detail:String) {
            self.flag=flag;self.title=title;self.group=group;self.choices=choices;isFile=file;self.output=output
            self.advice=advice+"\n\n"+detail
        }
    }
    static let groups=["Capture","Color","Results","Timing","Service"]
    static let capture=["Reflection","Transmission","Emission","Display white relative","Display white normalized","Projector","Projector white relative","Projector white normalized","Ambient","Ambient flash","Paper-white relative"]
    static let flags=["","-t","-e","-ew","-eb","-p","-pw","-pb","-a","-f","-rw"]
    static let options:[Option]=[
        Option("mode","Measurement mode",0,capture,
               advice:"Choose Reflection to compare a printed patch with its chart. Use Transmission for film, Emission for a screen, Projector for a telephoto reading, and Ambient for room light or flash.\n\nFor a relative or normalized mode, measure white first. Relative adapts colors to that white. Normalized scales brightness only.",
               detail:"Think about where the light comes from. Ink on paper reflects light back to the reader. A screen makes its own light. If you switch from a print to a monitor, change modes before you compare the two whites."),
        Option("-y","Display type",0,
               advice:"Leave this blank for prints. For a display, enter the code that spotread lists for your instrument and screen technology. The code can change the reader’s calibration and how it handles flicker.",
               detail:"Different screens make white with different mixtures of light. A colorimeter needs to know which screen it’s looking at. For example, a setting for an older LCD can give a misleading white reading on an OLED screen."),
        Option("-c","Port override",0,
               advice:"Leave this blank to use the selected reader. If spotread opens the wrong one, enter its number from the current port list. Reconnecting a reader can change its number.",
               detail:"A port number tells ArgyllCMS which connection to open. If you have a print reader and a monitor reader plugged in at once, check the names beside the numbers before you override the selection."),
        Option("-i","Illuminant",1,["Default","A","C","D50","D50M2","D65","F5","F8","F10"],
               advice:ColorChoiceHelp.illuminant+"\n\nDefault uses D50. "+ColorChoiceHelp.illuminantFile,
               detail:"A spectrum records how much light a patch reflects at each wavelength. A lamp and daylight supply different amounts of each wavelength. That’s why the same gray ink can look warmer under a lamp. Match the light specified for the colors you’re comparing."),
        Option("-I","FWA simulated illuminant",1,["Default","M0","M1","M2","A","C","D50","D50M2","D65","F5","F8","F10"],
               advice:ColorChoiceHelp.fwa+"\n\nDefault follows Illuminant. To simulate M0, M1, or M2, choose it here and leave Illuminant at Default. To apply compensation, use “Store Paper White…” on unprinted stock, then “Read With Compensation…” on the patch.",
               detail:"Some papers contain dyes that turn ultraviolet light into visible blue light. The reader needs the bare paper as a starting point so it can estimate how much of that glow comes through the ink. Use the same paper you printed on."),
        Option("-Q","Observer",1,["Default","1931_2","1964_10","2015_2","2015_10","1955_2","1978_2","shaw"],
               advice:ColorChoiceHelp.observer+"\n\nSpot Read uses 1931_2 by default. Clear any custom observer file to use this menu.",
               detail:"An observer is a model of how people see color. The angle describes how much of your vision the sample fills. If a reference lists 10°, comparing it with a 2° reading could make a good print look like a mismatch."),
        Option("observerFile","Custom observer (.cmf)",1,file:true,
               advice:ColorChoiceHelp.observerFile+" This file overrides the Observer menu. Clear it to compare patches with the standard 2° observer.",
               detail:"These functions describe how much each wavelength contributes to the color people see. A lab may supply its own set for a particular study. For everyday printing, the built-in observers cover the usual standards."),
        Option("-w","Use illuminant for Lab white",1,["Off","On"],
               advice:"Leave this off for standard D50 Lab. Turn it on if the reference uses the selected illuminant as its white point. For example, a D65 Lab reference calls for D65 under Illuminant and this setting on.",
               detail:"Lab describes colors relative to a reference white. If two reports use different whites, their numbers can disagree even when both readers saw the same light. Check the white point in the other report before comparing."),
        Option("filter","Physical filter override",1,["Use M condition","D65"],
               advice:"Keep “Use M condition” for normal print measurements, including M3 with a polarizer. Choose D65 only when a Spectrolino or SpectroScan has the physical D65 filter fitted.",
               detail:"A physical filter changes the light that reaches the sensor. This setting tells the reader which filter is actually in place. To estimate how a print looks under daylight without changing hardware, use Illuminant."),
        Option("-A","XRGA calibration",1,["Default","N","A","X","G"],
               advice:"Keep Default unless you need to match a reference made with a specific calibration standard. Choose A for XRGA, X for XRDI, G for GMDI, or N to force the instrument’s native calibration.",
               detail:"Instruments from different generations can report slightly different values for the same patch. If an older reference specifies XRDI, for example, matching that standard helps you judge how much the print itself changed."),
        Option("-X","Colorimeter correction",1,file:true,
               advice:"For display measurements, use a .ccmx matrix matched to your colorimeter and display, or a .ccss sample for your display technology if the reader supports it. Leave this blank for print measurements.",
               detail:"A colorimeter measures light through a few filters. It can misjudge a display with a very different light source from the one used to calibrate it. A correction for a different monitor can make the result worse."),
        Option("-E","Emission filter spectrum",1,file:true,
               advice:"If an adapter or filter sits between the screen or room light and the reader, choose its transmission spectrum (.sp) to compensate for the light it absorbs. Leave this blank when nothing covers the reader.",
               detail:"For example, a tinted cover can absorb more blue light than red. The file tells ArgyllCMS how much light the cover lets through at each wavelength so it can estimate the original light."),
        Option("-R","Reference spectrum",1,file:true,
               advice:"To check repeatability against a saved spectrum, choose its .sp file. ArgyllCMS reports differences in the console. To compare with an estimated patch color, leave this blank and use “Compare with” in Spot Read.",
               detail:"A spectrum records the light at many wavelengths. Save one from a print you approved, then read the same patch on a reprint under the same conditions. The comparison can help you spot a change in the paper or ink."),
        Option("coordinates","Reported coordinates",2,["Lab","Yxy","LCh","Yuv"],
               advice:"Use Lab for print comparisons. Choose LCh to see changes in lightness, chroma, and hue separately. Choose Yxy or Yuv to match a report that lists luminance and chromaticity.",
               detail:"Changing these coordinates gives you another way to describe the same color. If a red sample looks duller than the reference, compare C in LCh. A smaller C means the red is less vivid."),
        Option("-S","Plot spectrum",2,["Off","On"],
               advice:"Turn this on to see which wavelengths a patch reflects. Two inks can have similar Lab values under one light and different spectra. Leave it off to avoid opening a graph for each reading.",
               detail:"Read the graph from shorter wavelengths on the left to longer ones on the right. A high point means more light there. Comparing curves can help explain why two grays match by a window and look different under a lamp."),
        Option("-V","Reference statistics",2,["Off","On"],
               advice:"To check how consistently the reader measures one spot, read it and choose “Set instrument reference”. Read it several more times and check the average and standard deviation in the console. Setting a new reference restarts the statistics.",
               detail:"The average describes the typical result. The standard deviation tells you how much the readings scatter. If the scatter is as large as the difference between two prints, measure again before adjusting the printer."),
        Option("-T","Color temperature and rendering",2,["Mode default","Show","Hide"],
               advice:"Choose Show to compare light sources such as two viewing booths. A spectral reader can also report how the lights render colors. Mode default shows these results for ambient light and hides them for prints.",
               detail:"Color temperature tells you whether white light looks warm or cool. Two lamps can have the same temperature and make red ink look different. The rendering results help explain that difference."),
        Option("-d","Density",2,["Off","On"],
               advice:"Turn this on when a press check calls for ink density. Use the same density standard as the reference, such as Status T. For a Lab color comparison, leave this off.",
               detail:"Density tells you how much light an ink absorbs. A press operator might use a solid cyan patch to check whether today’s ink coverage matches yesterday’s. Density alone can’t tell you whether the hue matches."),
        Option("-H","High spectral resolution",3,["Off","On"],
               advice:"Use the standard resolution for routine print checks. Turn this on to examine narrow peaks, such as those in an LED lamp’s spectrum. Keep the resolution the same when comparing spectra.",
               detail:"A spectrum samples light in small wavelength steps. Higher resolution can separate features that blend together at the usual spacing. It won’t add detail to a printed image."),
        Option("-N","Suppress automatic calibration",3,["Off","On"],
               advice:"Leave this off for the first connection. If you reconnect soon after calibrating the same instrument, turn it on to reuse a valid calibration. The reader can still ask you to calibrate again.",
               detail:"Calibration gives the instrument a known starting point. If the reader has cooled down, moved to another room or been idle for a while, let it calibrate before you compare small color differences."),
        Option("refresh","Display refresh",3,["Automatic","Refresh","Non-refresh"],
               advice:"Keep Automatic to follow the display type. If readings vary with flicker, try Refresh to synchronize the reader with the display. Choose Non-refresh for steady light.",
               detail:"A display can pulse even when it looks steady. A short reading might catch a bright moment one time and a dark moment the next. Measuring over complete cycles can make the readings more consistent."),
        Option("rate","Override refresh (Hz)",3,
               advice:"Leave this blank if the reader detects the refresh rate. If detection fails and you know the rate, enter it in hertz. For a 60 Hz display, enter 60.",
               detail:"Hertz counts cycles per second. Check the display’s current setting. A monitor sold as 120 Hz might be running at 60 Hz, and using the wrong number can make readings less consistent."),
        Option("averaging","Instrument averaging",3,["Default","a","aa","aaa"],
               advice:"If readings vary while the instrument stays still, try “a” for internal averaging. Higher levels can take longer. To sample different parts of a textured patch, use “Readings per sample” in Spot Read.",
               detail:"Averaging combines several measurements to reduce random variation. Try it on a dark patch that gives slightly different numbers each time. It won’t correct a reader that’s sitting halfway over the next patch."),
        Option("integration","Non-adaptive integration",3,["Off","On"],
               advice:"Leave this off to let the reader spend more time on dark colors. Try a fixed measuring time for faster display checks when some loss of accuracy near black is acceptable.",
               detail:"Integration time is how long the sensor collects light. Near black, there’s very little light to collect. Let the reader take longer if you’re checking whether two dark grays are distinguishable."),
        Option("-W","Serial flow control",4,["Default","n","h","x"],
               advice:"Keep Default for USB. If a serial connection stalls, match the cable and device settings. Use h for hardware handshaking, x for XON/XOFF, or n for no flow control.",
               detail:"This tells a serial device how to ask the computer to pause while it catches up. An older reader may wait indefinitely if it expects a signal the cable can’t carry. Check the reader’s manual for the required method."),
        Option("-D","Diagnostic level",4,
               advice:"Leave this blank for routine readings. If the instrument won’t connect, start with 1 and check the console. Increase the level up to 9 if support needs more detail.",
               detail:"A diagnostic log shows what the software and instrument say to each other. It can help distinguish a missing reader from one that connects but fails to calibrate. A higher level adds messages without changing the measurement."),
        Option("-O","One calibration or reading, then exit",4,["Off","On"],
               advice:"Leave this off to measure several patches. Turn it on for a single operation. If the instrument needs calibration, spotread exits after calibrating and you’ll need to reconnect to take a reading.",
               detail:"Use this to check one thing, such as whether a newly connected reader can calibrate. If you’re comparing several colors, keeping the connection open saves you from restarting after every patch."),
        Option("oneSpectrum","One-shot spectrum (.sp)",4,file:true,output:true,
               advice:"Choose a new .sp file to save one spectral reading for later use as a reference. For several patches, leave this blank and use “Save last spectrum…” after each reading you want to keep.",
               detail:"Use this for a single reference, such as the white of a new paper. A spectrum keeps the wavelength data you’d lose by writing down only the three Lab numbers. Choosing a file here also ends the session after one operation."),
        Option("service","Instrument service",4,["Off","Lamp test","Lamp remediation"],
               advice:"Leave this off during normal use. If repeated readings drift on a lamp-based i1Pro, run Lamp test first. Use Lamp remediation only for excessive drift. Frequent use shortens lamp life. Allow 2 to 5 minutes for cooling afterward.",
               detail:"The lamp lights each patch. If its brightness changes while you measure, the same patch can give different readings. Test the lamp before deciding whether it needs treatment. A stable lamp needs no treatment."),
        Option("tile","Write white tile",4,file:true,output:true,
               advice:"Choose a new .sp file to save the reader’s stored white tile spectrum for a calibration check. For brightener compensation, use “Store Paper White…” on unprinted stock in Spot Read.",
               detail:"The white tile is the known surface the instrument uses to calibrate itself. A technician can compare its stored values with the calibration record. Your paper can have a different tint, so measure it separately."),
        Option("sensitivity","Write sensitivity files",4,file:true,output:true,
               advice:"Use this when diagnosing a colorimeter or checking its calibration. Choose a new .cmf file for the raw sensor curves. The companion file with the “xyz” prefix contains the calibrated curves.",
               detail:"The curves show which wavelengths each sensor responds to most strongly. A technician might request both files to investigate why a display reader disagrees with a reference instrument."),
        Option("log","Write readings log",4,file:true,output:true,
               advice:"Choose a new file for a tab-separated record of each reading from this connection. To reopen your readings and sample groups in Lightpress, use “Save Session…” in Spot Read.",
               detail:"Choose a log when you want to put the numbers into a spreadsheet. Each tab separates one column from the next. For example, you can compare a series of readings taken as a print dries.")
    ]
    var values=[String:String](),identities=[String:ExternalInputIdentity]()
    var mode:Int {Self.capture.firstIndex(of:values["mode"] ?? "") ?? 0}
    var reflective:Bool {mode==0 || mode==10}
    var usesMCondition:Bool {reflective && values["filter"]==nil}
    static let d65Filter="D65 filter"
    func measurementCondition(_ requested:String)->String {
        if !reflective {return Self.capture[mode]}
        return usesMCondition ? requested:Self.d65Filter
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
        if key=="-E",!(2...9).contains(mode){return "Requires an emission, projector or ambient mode."}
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
    func command(condition:String,context:Context,problem:((String)->Void)?=nil)throws->[String] {
        func invalid(_ key:String,_ message:String)->WorkError {problem?(key);return WorkError(message)}
        if let level=values["-D"],(!level.utf8.allSatisfy({(48...57).contains($0)}) || Int32(level)==nil){throw invalid("-D","Enter a nonnegative whole number for the diagnostic level.")}
        if let override=values["-c"] {
            guard override.utf8.allSatisfy({(48...57).contains($0)}),let number=Int(override),(1...40).contains(number) else{throw invalid("-c","Enter an instrument port from 1 to 40.")}
            if let ports=context.help?.ports,!ports.isEmpty,number>ports.count{throw invalid("-c","Choose a port listed by spotread.")}
        }
        if let rate=values["rate"] {
            guard let value=Double(rate),value.isFinite,(5...150).contains(value) else{throw invalid("rate","Enter a refresh rate between 5 and 150 Hz.")}
        }
        if let display=values["-y"],display.range(of:#"^_?[A-Za-z0-9]$"#,options:.regularExpression)==nil{throw invalid("-y","Enter one display type code listed by spotread.")}
        do {_=try SpotOutputs(values)}
        catch {
            var outputs=[String:String]()
            for item in Self.options where item.output && values[item.flag] != nil {
                outputs[item.flag]=values[item.flag]
                if (try? SpotOutputs(outputs))==nil {problem?(item.flag);break}
            }
            throw error
        }
        for option in Self.options where values[option.flag] != nil {
            if !option.choices.isEmpty,let value=values[option.flag],!option.choices.contains(value),!(["-i","-I"].contains(option.flag) && value.hasPrefix("/")) {throw invalid(option.flag,"Choose a listed option for “"+option.title+"”.")}
            if let reason=unavailable(option,in:context){throw invalid(option.flag,"“"+option.title+"” — "+reason)}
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
                if condition=="M3" {throw WorkError(InstrumentCapabilities.m3Unavailable)}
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
    static func edit(_ original:Self,in window:NSWindow,running:Bool,condition:String,context:Context,
                     preferredCondition:String?=nil,manual:String?=nil,apply:@escaping(Self)->Void){
        let size=NSSize(width:min(680,window.contentLayoutRect.width-32),height:min(592,window.contentLayoutRect.height-32))
        let sheet=NSPanel(contentRect:NSRect(origin:.zero,size:size),styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        sheet.title="Spot Read session options";sheet.contentMinSize=NSSize(width:min(520,size.width),height:min(360,size.height))
        let heading=inspectorHeading("Spot Read session options")
        heading.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title2).pointSize,weight:.semibold)
        let status=context.help==nil ? "spotread didn’t list its supported options.":running ? "Reconnect to apply changes.":"Changes apply when you connect."
        let advice="For print checks, use Reflection, D50 and the 2° observer. "+status
        let summary=NSTextField(wrappingLabelWithString:advice)
        summary.textColor = .secondaryLabelColor
        let ok=WorkButton("Apply"){[weak sheet] in if let sheet {sheet.sheetParent?.endSheet(sheet,returnCode:.OK)}}
        let cancel=WorkButton("Cancel"){[weak sheet] in if let sheet {sheet.sheetParent?.endSheet(sheet,returnCode:.cancel)}}
        ok.keyEquivalent="\r";cancel.keyEquivalent="\u{1b}"
        ok.bezelColor = .controlAccentColor
        let tabs=NSTabView(),preview=NSTextField(wrappingLabelWithString:""),command=NSScrollView()
        tabs.tabViewType = .noTabsNoBorder
        let pages=PageNavigation(labels:groups,trackingMode:.selectOne,target:tabs,action:#selector(NSTabView.selectSpotPage(_:)))
        pages.selectedSegment=0;pages.setAccessibilityLabel("Session options page")
        let symptom=NSTextField(wrappingLabelWithString:"")
        symptom.font = .preferredFont(forTextStyle:.body)
        symptom.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let warningIcon=NSImageView(image:NSImage(systemSymbolName:"exclamationmark.triangle.fill",accessibilityDescription:"Warning")!)
        warningIcon.contentTintColor = .systemOrange
        let warningText=workStack([inspectorHeading("Can’t apply session options"),symptom],vertical:true)
        warningText.spacing=3
        symptom.widthAnchor.constraint(equalTo:warningText.widthAnchor).isActive=true
        let warning=workStack([warningIcon,warningText]);warning.alignment = .top
        var show=[String:()->Void](),conflict:String?,expanded=false
        let showSetting=WorkButton("Show Setting"){if let conflict {show[conflict]?()}}
        weak var disclosure:NSButton?
        let showCommand=WorkButton("Show Command"){[weak command] in
            expanded.toggle()
            command?.isHidden = !expanded
            disclosure?.title=expanded ? "Hide Command":"Show Command"
        }
        disclosure=showCommand
        showCommand.isBordered=false;showCommand.contentTintColor = .linkColor
        var draft=original,refreshRows=[()->Void]()
        func update(){
            refreshRows.forEach{$0()}
            conflict=nil
            let port=draft.values["-c"]
            let pending=port==original.values["-c"] ? condition:
                context.capabilities(override:port).spotCondition(preferredCondition ?? condition,manual:manual,polarised:nil)
            summary.stringValue=advice
            do{
                let args=try draft.command(condition:pending,context:context,problem:{conflict=$0})
                if draft.usesMCondition,pending != condition {
                    summary.stringValue="The selected reader will use “"+pending+"”. "+status
                }
                preview.stringValue=(["spotread"]+args).map{$0.contains(" ") ? "“"+$0+"”":$0}.joined(separator:" ");ok.isEnabled=true
            }catch{
                preview.stringValue="";ok.isEnabled=false
                if let item=options.first(where:{$0.flag==conflict}) {
                    let whereTo=item.title+" in "+groups[item.group]
                    if item.choices==["Off","On"] {symptom.stringValue="Turn off "+whereTo+" to use this instrument."}
                    else if item.isFile || draft.values[item.flag]?.hasPrefix("/")==true {symptom.stringValue="Clear "+whereTo+" or choose a compatible file."}
                    else if let first=item.choices.first {symptom.stringValue="Choose “"+first+"” for "+whereTo+"."}
                    else {symptom.stringValue=whereTo+". "+failureDetail(error)}
                }else{symptom.stringValue=failureDetail(error)}
                symptom.toolTip=failureDetail(error)
                ok.setAccessibilityHelp(symptom.stringValue)
            }
            if ok.isEnabled {ok.setAccessibilityHelp(nil)}
            warning.isHidden=ok.isEnabled;showSetting.isHidden=conflict==nil
            showCommand.isHidden = !ok.isEnabled;command.isHidden = !ok.isEnabled || !expanded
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
                            let panel=NSSavePanel();panel.message="Choose where to save the Spot Read output."
                            panel.beginSheetModal(for:sheet){response in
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
                let note=NSTextField(wrappingLabelWithString:"");note.font = .preferredFont(forTextStyle:.callout);note.textColor = .secondaryLabelColor
                let container=workStack([control,note],vertical:true);container.detachesHiddenViews=true;container.spacing=4
                control.widthAnchor.constraint(equalTo:container.widthAnchor).isActive=true
                note.widthAnchor.constraint(equalTo:container.widthAnchor).isActive=true
                control.setAccessibilityLabel(item.title)
                show[key]={[weak control,weak sheet,weak pages,weak tabs] in
                    guard let control,let sheet else{return}
                    pages?.selectedSegment=g;tabs?.selectTabViewItem(at:g);sheet.layoutIfNeeded()
                    control.scrollToVisible(control.bounds)
                    let children=descendants(control,NSControl.self).filter{$0.isEnabled && !$0.isHiddenOrHasHiddenAncestor}
                    let focus=(control as? NSControl) ?? children.first{($0 as? NSButton)?.title=="Clear"} ?? children.first{$0.acceptsFirstResponder}
                    if let focus {sheet.makeFirstResponder(focus);focus.scrollToVisible(focus.bounds)}
                }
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
                let info=ColorChoiceInfoButton(item.title,item.advice)
                let label=workStack([name,info]);label.alignment = .top;label.distribution = .fill;label.spacing=6
                NSLayoutConstraint.activate([info.widthAnchor.constraint(equalToConstant:22),info.heightAnchor.constraint(equalToConstant:22)])
                rows.append([label,container])
            }
            let grid=NSGridView(views:rows);grid.column(at:0).xPlacement = .fill;grid.column(at:0).width=labelWidth
            grid.column(at:1).xPlacement = .fill
            grid.rowSpacing=16;grid.columnSpacing=14;grid.yPlacement = .top
            for row in rows {row[1].widthAnchor.constraint(equalTo:grid.widthAnchor,constant:-(labelWidth+grid.columnSpacing)).isActive=true}
            let scroll=NSScrollView(),document=WorkFlippedView()
            scroll.drawsBackground=false;scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true
            scroll.documentView=document;document.translatesAutoresizingMaskIntoConstraints=false
            document.addSubview(grid);grid.translatesAutoresizingMaskIntoConstraints=false
            NSLayoutConstraint.activate([document.leadingAnchor.constraint(equalTo:scroll.contentView.leadingAnchor),
                document.topAnchor.constraint(equalTo:scroll.contentView.topAnchor),document.widthAnchor.constraint(equalTo:scroll.contentView.widthAnchor),
                grid.leadingAnchor.constraint(equalTo:document.leadingAnchor),grid.trailingAnchor.constraint(equalTo:document.trailingAnchor,constant:-8),
                grid.topAnchor.constraint(equalTo:document.topAnchor,constant:16),grid.bottomAnchor.constraint(equalTo:document.bottomAnchor,constant:-16)])
            let item=NSTabViewItem(identifier:title);item.label=title;item.view=scroll;tabs.addTabViewItem(item)
        }
        preview.font = .monospacedSystemFont(ofSize:11,weight:.regular);preview.isSelectable=true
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
        let extra=workStack([warning,command],vertical:true)
        extra.detachesHiddenViews=true
        for row in [warning,command] as [NSView] {row.widthAnchor.constraint(equalTo:extra.widthAnchor).isActive=true}
        let root=NSView(),buttons=workStack([showCommand,showSetting,NSView(),cancel,ok]);sheet.contentView=root
        let divider=NSBox();divider.boxType = .separator
        buttons.detachesHiddenViews=true
        for child in [heading,summary,pages,divider,tabs,extra,buttons] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints=false;root.addSubview(child)
        }
        for child in [heading,summary,divider,tabs,extra,buttons] as [NSView] {
            child.leadingAnchor.constraint(equalTo:root.leadingAnchor,constant:20).isActive=true
            child.trailingAnchor.constraint(equalTo:root.trailingAnchor,constant:-20).isActive=true
        }
        preview.setContentCompressionResistancePriority(.required,for:.vertical)
        NSLayoutConstraint.activate([heading.topAnchor.constraint(equalTo:root.topAnchor,constant:16),
            summary.topAnchor.constraint(equalTo:heading.bottomAnchor,constant:4),pages.topAnchor.constraint(equalTo:summary.bottomAnchor,constant:12),
            pages.leadingAnchor.constraint(equalTo:heading.leadingAnchor),pages.trailingAnchor.constraint(lessThanOrEqualTo:heading.trailingAnchor),
            divider.topAnchor.constraint(equalTo:pages.bottomAnchor,constant:10),tabs.topAnchor.constraint(equalTo:divider.bottomAnchor),
            extra.topAnchor.constraint(equalTo:tabs.bottomAnchor,constant:12),buttons.topAnchor.constraint(equalTo:extra.bottomAnchor,constant:14),
            buttons.bottomAnchor.constraint(equalTo:root.bottomAnchor,constant:-16)])
        update()
        window.beginSheet(sheet){answer in show.removeAll();if answer == .OK {apply(draft)}}
    }
}
