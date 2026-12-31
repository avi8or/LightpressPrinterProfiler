import AppKit

enum InstrumentDriver {
    // Specific names must precede their prefixes, such as i1Pro3 before i1Pro
    static let families:[(String,[String])]=[
        ("dtp20",["dtp20","xritepulse"]),("dtp22",["dtp22","digitalswatchbook"]),("dtp41",["dtp41"]),("dtp51",["dtp51"]),
        ("ss",["spectroscan","spectrolino"]),("i1pro3",["i1pro3","es3000","es6000"]),("i1pro",["i1pro","eyeonepro","eyeonemonitor","es1000","es2000"]),
        ("munki",["colormunkiphoto","colormunkidesign","i1studio","colorcheckerstudio"]),("smcube",["swatchmate","palettecube"]),
        ("specbos",["specbos","spectraval"]),("kleink10",["kleink10","kleinkeinstrumentsk10"]),("ex1",["imageengineeringex1"]),
        ("dtp92",["dtp92","dtp94","monacooptixxr"]),("i1d3",["i1displaypro","i1displaystudio","colormunkidisplay","colorcheckerdisplay","displayprohl","displaysl","displayplushl"]),
        ("i1disp",["eyeonedisplay","i1display","colormunkismile","monacooptix"]),("huey",["huey"]),
        ("spydX2",["spyderx2","spyderpro2024","spyder2024"]),("spydX",["spyderx"]),("spyd2",["spyder1","spyder2","spyder3","spyder4","spyder5"]),
        ("hcfr",["hcfr"]),("colorhug",["colorhug"])
    ]
    static func family(_ text:String)->String? {
        let key=text.lowercased().filter{$0.isLetter || $0.isNumber}
        return families.first{$0.1.contains(where:key.contains)}?.0 ?? (key.contains("colormunki") ? "munki":nil)
    }
}
struct InstrumentReport {
    private(set) var model:String?,driver:String?,calibrated:Date?,tail=""
    init(model:String?=nil) {
        self.model=model;driver=model.flatMap(InstrumentDriver.family)
    }
    var latest:String {
        tail.suffix(400).split(separator:"\n").last{!$0.allSatisfy(\.isWhitespace)}.map{$0.trimmingCharacters(in:.whitespaces)} ?? ""
    }
    mutating func append(_ words:String,at date:Date) {
        // A chunk can end after “i1 Pro” just before the identifying “3”
        let prior=tail.components(separatedBy:"\n").last ?? ""
        let next=prior+words
        if driver==nil {
            for line in next.components(separatedBy:"\n").dropLast() {
                if let known=InstrumentDriver.family(line) {
                    model=line.trimmingCharacters(in:.whitespaces);driver=known;break
                }
            }
        }
        for message in ["calibration complete","calibration successful"] {
            if (String(prior.suffix(message.count-1))+words).localizedCaseInsensitiveContains(message) {calibrated=date;break}
        }
        tail=String((tail+words).suffix(4000))
    }
}

struct InstrumentConsoleLog {
    static let displayLimit=32_768
    let transcript=ConsoleTranscript()
    private(set) var report=InstrumentReport()
    private var breaks=ConsoleLineBreaks()

    mutating func begin(tool:String,model:String?)->String {
        report=InstrumentReport(model:model)
        breaks=ConsoleLineBreaks()
        guard transcript.count>0 else{return ""}
        let separator="\n\n"+tool+"\n"
        transcript.append(separator)
        return separator
    }
    mutating func append(_ input:String,at date:Date)->String {
        transcript.append(input)
        let words=breaks.normalize(input)
        guard !words.isEmpty else{return ""}
        // Display timestamps would interfere with driver and prompt recognition
        let stamp="["+date.formatted(date:.omitted,time:.standard)+"] "
        var history=words.replacingOccurrences(of:"\n",with:"\n"+stamp,options:.literal)
        if report.tail.isEmpty || report.tail.hasSuffix("\n") {history=stamp+history}
        if words.hasSuffix("\n") {history.removeLast(stamp.count)}
        report.append(words,at:date)
        return history
    }
    static func trim(_ buffer:NSMutableAttributedString) {
        let excess=buffer.length-displayLimit
        guard excess>0 else{return}
        let range=(buffer.string as NSString).rangeOfComposedCharacterSequences(for:NSRange(location:0,length:excess))
        buffer.deleteCharacters(in:range)
    }
}

enum InstrumentStatus:String {
    case closed="Disconnected", starting="Preparing", busy="Measuring", ready="Ready"
    case calibration="Calibration required", calibrated="Calibrated", received="Reading received"
    case input="Awaiting input", problem="Error", communication="Connection issue"
    private var appearance:(String,NSColor) {
        switch self {
        case .closed:return ("circle",.secondaryLabelColor)
        case .starting:return ("clock",.systemOrange)
        case .busy:return ("waveform",.controlAccentColor)
        case .ready,.calibrated,.received:return ("checkmark.circle.fill",.systemGreen)
        case .calibration,.input:return ("clock.fill",.systemOrange)
        case .problem,.communication:return ("exclamationmark.triangle.fill",.systemRed)
        }
    }
    var image:NSImage? {
        NSImage(systemSymbolName:appearance.0,accessibilityDescription:nil)?.withSymbolConfiguration(.init(paletteColors:[appearance.1]))
    }
}

private final class ConsoleFooter:NSView {
    private let leading:NSView,readout:NSTextField,pop:NSButton,status:NSButton
    private let divider=NSBox()
    init(leading:NSView,readout:NSTextField,pop:NSButton,status:NSButton) {
        self.leading=leading;self.readout=readout;self.pop=pop;self.status=status
        super.init(frame:.zero)
        divider.boxType = .separator
        for item in [leading,readout,pop,divider,status] {addSubview(item)}
    }
    required init?(coder:NSCoder){fatalError()}
    override var isFlipped:Bool{true}
    private var stacked:Bool {
        bounds.width < 40+leading.fittingSize.width+pop.fittingSize.width+status.fittingSize.width+100
    }
    private var rowHeight:CGFloat {max(leading.fittingSize.height,readout.intrinsicContentSize.height,pop.fittingSize.height,status.fittingSize.height)}
    override var intrinsicContentSize:NSSize {
        NSSize(width:NSView.noIntrinsicMetric,height:18+rowHeight*(stacked ? 2:1)+(stacked ? 4:0))
    }
    override func setFrameSize(_ size:NSSize) {
        let wasStacked=stacked
        super.setFrameSize(size)
        if stacked != wasStacked {invalidateIntrinsicContentSize()}
    }
    func statusChanged(){invalidateIntrinsicContentSize();needsLayout=true}
    override func layout() {
        super.layout()
        let inset:CGFloat=20,gap:CGFloat=8,available=max(0,bounds.width-2*inset),height=rowHeight
        func place(_ view:NSView,x:CGFloat,width:CGFloat,y:CGFloat=9) {
            let h=view.fittingSize.height
            view.frame=NSRect(x:x,y:y+(height-h)/2,width:max(0,width),height:h)
        }
        let statusWidth=min(status.fittingSize.width,available),statusX=bounds.width-inset-statusWidth
        let popWidth=pop.fittingSize.width,popX=(stacked ? bounds.width-inset:statusX-2*gap-1)-popWidth
        let leadingWidth=leading.fittingSize.width,readoutX=inset+leadingWidth+gap
        place(leading,x:inset,width:leadingWidth)
        place(readout,x:readoutX,width:popX-gap-readoutX)
        place(pop,x:popX,width:popWidth)
        place(status,x:statusX,width:statusWidth,y:stacked ? 9+height+4:9)
        divider.isHidden=stacked
        divider.frame=NSRect(x:statusX-gap-1,y:9+(height-14)/2,width:1,height:14)
    }
}

final class InstrumentConsole:NSObject,NSWindowDelegate {
    let host=NSView(),text=NSTextView(),line=label("",11),entry=FormTextField()
    private let body=NSStackView(),chevron=NSButton(),popOut=NSButton(),windowTitle:String,subtitle:String
    private let device=NSButton()
    private lazy var sessionFooter=footer(line,pop:popOut,status:device,leading:chevron)
    var bar:NSView {sessionFooter}
    private weak var workspaceFooter:ConsoleFooter?
    private var deviceDetail="",lastResponse:Date?
    private weak var remoteDevice:NSButton?,remotePop:NSButton?
    private weak var remoteReadout:NSTextField?
    var lastResponseDate:Date? {lastResponse}
    var returnToSession:(()->Void)?
    private let statusPopover=NSPopover()
    private var toolDescription="",output=InstrumentConsoleLog(),captureMode:String?
    private var report:InstrumentReport {output.report}
    var reportedDriver:String? {report.driver}
    private(set) var sessionReader="instrument"
    func beginning(tool:String,model:String?,simulated:Bool,mode:String?=nil,usage:String?=nil) {
        captureMode=mode
        sessionReader=InstrumentDiscovery.sessionLabel(model:model,simulated:simulated)
        let separator=output.begin(tool:tool,model:model)
        display(separator,color:.secondaryLabelColor)
        updateReadout("");deviceDetail="";lastResponse=nil
        if simulated {toolDescription=tool+" · 3.5.0 simulator"}
        else {
            let line=usage?.components(separatedBy:.newlines).first{$0.contains("Version ")}
            toolDescription=line ?? tool
        }
    }

    func workspaceBar()->NSView {
        let remote=NSButton(),pop=NSButton(),readout=NSTextField(labelWithString:line.stringValue)
        let terminal=NSImageView(image:NSImage(systemSymbolName:"terminal",accessibilityDescription:nil)!)
        terminal.contentTintColor = .secondaryLabelColor;terminal.setAccessibilityElement(false)
        terminal.symbolConfiguration = .init(pointSize:13,weight:.regular)
        remote.title=device.title;remote.image=device.image;remote.toolTip=device.title
        remote.setAccessibilityLabel(device.accessibilityLabel())
        remoteDevice=remote;remotePop=pop;remoteReadout=readout
        let footer=footer(readout,pop:pop,status:remote,leading:terminal)
        readout.toolTip=line.toolTip
        workspaceFooter=footer;return footer
    }
    private func footer(_ readout:NSTextField,pop:NSButton,status:NSButton,leading:NSView)->ConsoleFooter {
        readout.font = .monospacedSystemFont(ofSize:11,weight:.regular);readout.textColor = .secondaryLabelColor
        readout.placeholderString="No instrument output";readout.lineBreakMode = .byTruncatingTail
        readout.setAccessibilityLabel("Latest console line")
        configurePop(pop)
        status.target=self;status.action=#selector(showDevice(_:));status.imagePosition = .imageLeading
        status.cell?.lineBreakMode = .byTruncatingTail
        status.setAccessibilityHelp("Show the instrument’s latest report")
        for button in [pop,status] {
            button.bezelStyle = .accessoryBarAction;button.controlSize = .small
            button.showsBorderOnlyWhileMouseInside=true;button.font = .systemFont(ofSize:12)
        }
        return ConsoleFooter(leading:leading,readout:readout,pop:pop,status:status)
    }
    private func configurePop(_ button:NSButton) {
        let docked=window==nil
        button.title="";button.imagePosition = .imageOnly
        button.image=NSImage(systemSymbolName:docked ? "arrow.up.right.square":"rectangle.compress.vertical",accessibilityDescription:nil)
        button.toolTip=docked ? "Pop out console":"Dock console"
        button.setAccessibilityLabel(button.toolTip);button.target=self;button.action=#selector(togglePopOut)
    }
    private func updateReadout(_ value:String) {
        line.stringValue=value;line.toolTip=value.isEmpty ? nil:value
        remoteReadout?.stringValue=value;remoteReadout?.toolTip=line.toolTip
    }
    private lazy var submit=WorkButton("Send"){[weak self] in self?.sendEntry()}
    private lazy var save=WorkButton("Save Full Log…"){[weak self] in self?.saveLog()}
    private(set) var window:NSWindow?
    private(set) var isOpen=false
    var send:((String)->Void)?

    init(windowTitle:String,subtitle:String="") {
        self.windowTitle=windowTitle;self.subtitle=subtitle
        super.init()
        text.isEditable=false;text.isRichText=false
        text.font = .monospacedSystemFont(ofSize:NSFont.preferredFont(forTextStyle:.callout).pointSize,weight:.regular)
        text.textContainerInset=NSSize(width:9,height:8);text.setAccessibilityLabel("Instrument console")
        let log=NSScrollView();log.documentView=text;log.hasVerticalScroller=true;log.autohidesScrollers=true;log.borderType = .bezelBorder
        text.autoresizingMask=[.width];text.isVerticallyResizable=true
        entry.placeholderString="Type a command or answer";entry.setAccessibilityLabel("Instrument response")
        entry.target=self;entry.action=#selector(sendEntry);entry.setContentHuggingPriority(.defaultLow,for:.horizontal)
        save.isEnabled=false
        save.toolTip="The console shows recent output. Save the full output from this console, including earlier connections."
        let answer=workStack([entry,submit,save])
        body.orientation = .vertical;body.alignment = .leading;body.spacing=8;body.edgeInsets = .init(top:12,left:20,bottom:12,right:20)
        body.addArrangedSubview(log);body.addArrangedSubview(answer)
        NSLayoutConstraint.activate([log.widthAnchor.constraint(equalTo:body.widthAnchor,constant:-40),answer.widthAnchor.constraint(equalTo:log.widthAnchor),
            log.heightAnchor.constraint(greaterThanOrEqualToConstant:96)])
        chevron.bezelStyle = .accessoryBarAction;chevron.isBordered=false;chevron.imagePosition = .imageLeading
        chevron.title="Console";chevron.font = .systemFont(ofSize:12,weight:.semibold);chevron.target=self;chevron.action=#selector(toggle)
        chevron.setContentHuggingPriority(.required,for:.horizontal)
        show(false);showStatus(.closed)
    }
    private var lastStatus:(InstrumentStatus,String,Bool)=(.closed,"",false)
    var liveStatus:InstrumentStatus {lastStatus.0}
    var workspaceStatus:String? {didSet{if oldValue != workspaceStatus{showStatus(lastStatus.0,detail:lastStatus.1,simulated:lastStatus.2)}}}
    func showStatus(_ state:InstrumentStatus,detail:String="",simulated:Bool=false){
        lastStatus=(state,detail,simulated)
        device.title=workspaceStatus ?? ((simulated ? "Simulated · ":"")+state.rawValue)
        device.image=state.image;remoteDevice?.image=device.image;remoteDevice?.title=device.title
        deviceDetail=detail;device.toolTip=detail.isEmpty ? device.title:detail
        device.setAccessibilityLabel("Instrument status, "+device.title);remoteDevice?.setAccessibilityLabel("Instrument status, "+device.title);remoteDevice?.toolTip=device.title
        if state == .closed {updateReadout("")}
        sessionFooter.statusChanged();workspaceFooter?.statusChanged()
        entry.isEnabled=state != .closed;submit.isEnabled=entry.isEnabled
    }
    @objc private func showDevice(_ sender:NSButton){
        if statusPopover.isShown {statusPopover.close();return}
        let width:CGFloat=340
        let heading=inspectorHeading(device.title)
        heading.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title2).pointSize,weight:.semibold)
        let body=workStack([heading],vertical:true);body.spacing=5
        func line(_ text:String,console:Bool=false) {
            let field=NSTextField(wrappingLabelWithString:text)
            field.isSelectable=true;field.preferredMaxLayoutWidth=width
            field.widthAnchor.constraint(equalToConstant:width).isActive=true
            if console {field.font = .monospacedSystemFont(ofSize:12,weight:.regular)}
            body.addArrangedSubview(field)
        }
        let model=report.model?.split(whereSeparator:\.isWhitespace).joined(separator:" ") ?? ""
        let info=[model,captureMode ?? "",toolDescription,report.driver.map{"Argyll driver · "+$0} ?? ""].filter{!$0.isEmpty}
        let details=deviceDetail.components(separatedBy:"\n").filter{!$0.isEmpty && $0 != model && $0.replacingOccurrences(of:" · ",with:": ") != model}
        if !info.isEmpty {line(info.joined(separator:"\n"))}
        if let date=report.calibrated {line("Calibration reported "+date.formatted(date:.omitted,time:.standard))}
        if !details.isEmpty {
            body.setCustomSpacing(16,after:body.arrangedSubviews.last!)
            body.addArrangedSubview(inspectorHeading("Instrument details"))
            line(details.joined(separator:"\n"))
        }
        if let date=lastResponse {
            body.setCustomSpacing(16,after:body.arrangedSubviews.last!)
            body.addArrangedSubview(inspectorHeading("Last response · "+date.formatted(date:.abbreviated,time:.standard)))
            line(lastWords,console:true)
        }
        if body.arrangedSubviews.count==1 {line("No instrument report yet.")}
        if let go=returnToSession {body.addArrangedSubview(WorkButton("Open instrument session"){[weak self] in self?.statusPopover.close();go()})}
        statusPopover.setPaddedContent(body,width:width,on:sender.window?.screen)
        statusPopover.behavior = .transient;statusPopover.show(relativeTo:sender.bounds,of:sender,preferredEdge:.maxY)
    }
    func append(_ words:String) {
        let now=Date(),history=output.append(words,at:now)
        display(history,color:.textColor)
        lastResponse=now
        updateReadout(report.latest)
    }
    private func display(_ history:String,color:NSColor) {
        if output.transcript.incomplete {
            save.isEnabled=false;save.title="Full Log Unavailable"
            save.toolTip="Couldn’t keep the full log. Check available disk space."
        }else{save.isEnabled=output.transcript.count>0}
        guard !history.isEmpty,let buffer=text.textStorage else{return}
        buffer.beginEditing()
        buffer.append(NSAttributedString(string:history,attributes:[.font:text.font!,.foregroundColor:color]))
        InstrumentConsoleLog.trim(buffer)
        buffer.endEditing()
        text.scrollToEndOfDocument(nil)
    }
    private func saveLog(){
        guard let host=text.window else{return}
        let panel=NSSavePanel(),log=output.transcript
        panel.nameFieldStringValue=windowTitle+".log"
        panel.message="This log includes earlier connections and may contain file paths. Review it before sharing."
        panel.beginSheetModal(for:host){answer in
            guard answer == .OK,let url=panel.url else{return}
            withFileOperation(in:host,title:"Saving instrument log…",work:{try log.write(to:url)}){result in
                if case .failure(let error)=result {failureAlert(error,operation:"Couldn’t save the instrument log",at:url).beginSheetModal(for:host)}
            }
        }
    }

    var lastWords:String {report.tail.split(separator:"\n").filter{!$0.allSatisfy(\.isWhitespace)}.suffix(4).joined(separator:"\n")}
    @objc private func sendEntry(){send?(entry.stringValue);entry.stringValue=""}
    func show(_ open:Bool) {
        isOpen=open
        let docked=window==nil
        chevron.image=NSImage(systemSymbolName:open && docked ? "chevron.down":"chevron.up",accessibilityDescription:nil)
        chevron.setAccessibilityLabel(open && docked ? "Hide console":"Show console")
        host.subviews.forEach{$0.removeFromSuperview()}
        host.constraints.forEach{host.removeConstraint($0)}
        if open && docked {
            body.translatesAutoresizingMaskIntoConstraints=false;host.addSubview(body)
            NSLayoutConstraint.activate([body.topAnchor.constraint(equalTo:host.topAnchor),body.bottomAnchor.constraint(equalTo:host.bottomAnchor),
                body.leadingAnchor.constraint(equalTo:host.leadingAnchor),body.trailingAnchor.constraint(equalTo:host.trailingAnchor),
                host.heightAnchor.constraint(lessThanOrEqualToConstant:170)])
            let tall=host.heightAnchor.constraint(equalToConstant:170);tall.priority = .init(490);tall.isActive=true
        }else{host.heightAnchor.constraint(equalToConstant:0).isActive=true}
        configurePop(popOut)
        if let remotePop {configurePop(remotePop)}
    }
    @objc func toggle() {
        if let window {window.makeKeyAndOrderFront(nil);return}
        show(!isOpen)
    }
    @objc func togglePopOut() {
        if let window {window.close();return}
        let made=NSWindow(contentRect:.init(x:0,y:0,width:700,height:420),styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
        made.title=windowTitle;made.subtitle=subtitle;made.isReleasedWhenClosed=false;made.contentMinSize=NSSize(width:420,height:220);made.delegate=self
        window=made;show(false)
        body.removeFromSuperview();body.translatesAutoresizingMaskIntoConstraints=true
        body.frame=made.contentView!.bounds;body.autoresizingMask=[.width,.height]
        made.contentView!.addSubview(body);made.initialFirstResponder=entry
        made.fitOpeningContent(NSSize(width:700,height:420));made.makeKeyAndOrderFront(nil)
        text.scrollToEndOfDocument(nil)
    }
    func windowWillClose(_ notification:Notification) {
        body.removeFromSuperview();window=nil;show(true)
        DispatchQueue.main.async{[weak self] in self?.text.scrollToEndOfDocument(nil)}
    }
    func close() {if let window {window.delegate=nil;self.window=nil;window.close()}}
}
