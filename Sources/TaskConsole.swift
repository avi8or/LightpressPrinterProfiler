import AppKit

/// The transcript is read-only because instrument prompts belong to the active session
final class TaskConsole {
    static let shared=TaskConsole()
    private var history=TaskHistory()
    private weak var footer:TaskFooter?
    private var viewer:TaskViewer?
    private var timer:Timer?
    private init(){}

    func begin(_ name:String,kind:TaskJournal.Kind = .action,cancellation:Progress?=nil)->TaskJournal {
        let job=TaskJournal(name,kind:kind,cancellation:cancellation)
        history.add(job)
        update()
        if timer==nil {
            let polling=Timer(timeInterval:0.12,repeats:true){[weak self] _ in self?.update()}
            RunLoop.main.add(polling,forMode:.common)
            timer=polling
        }
        return job
    }
    func makeBar()->NSView {
        let bar=TaskFooter()
        footer=bar
        update()
        return bar
    }
    func show(_ job:TaskJournal?=nil){
        if viewer==nil {viewer=TaskViewer()}
        viewer?.pinned=job
        viewer?.update(history)
        viewer?.window.makeKeyAndOrderFront(nil)
    }
    // Recording a save as another task can evict the selected transcript
    static func saveLog(_ source:TaskJournal,to url:URL,in host:AnyObject,completion:@escaping(Result<Void,Error>)->Void) {
        let release=FileOperationActivity.begin(in:host)
        DispatchQueue.global(qos:.userInitiated).async {
            let result=Result{try source.saveLog(to:url)}
            DispatchQueue.main.async {
                release()
                completion(result)
            }
        }
    }
    fileprivate func update() {
        let busy=history.jobs.contains{$0.view().active}
        if !busy {
            timer?.invalidate();timer=nil
            history.trim()
        }
        footer?.display(history.current)
        if let viewer,viewer.window.isVisible {viewer.update(history)}
    }
}

private final class TaskFooter:NSView {
    private let spinner=NSProgressIndicator()
    private let warning=NSImageView()
    private let status=NSTextField(labelWithString:"")
    private let line=NSTextField(labelWithString:"")
    private var displayed:TaskJournal?
    private let cancel=NSButton(title:"Cancel",target:nil,action:nil)

    init(){
        super.init(frame:.zero)
        spinner.style = .spinning;spinner.controlSize = .small;spinner.isDisplayedWhenStopped=false
        spinner.setContentCompressionResistancePriority(.required,for:.horizontal)
        spinner.setAccessibilityLabel("Task in progress")
        status.font = .systemFont(ofSize:12,weight:.medium)
        status.setAccessibilityRole(.staticText)
        line.font = .monospacedSystemFont(ofSize:11,weight:.regular);line.textColor = .secondaryLabelColor
        for item in [status,line] {item.lineBreakMode = .byTruncatingTail;item.maximumNumberOfLines=1}
        status.setContentCompressionResistancePriority(.init(260),for:.horizontal)
        line.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        line.setContentHuggingPriority(.defaultLow,for:.horizontal)
        cancel.target=self;cancel.action=#selector(stop)
        let open=WorkButton("Task Log…"){TaskConsole.shared.show()}
        open.toolTip="View live output and recent tasks"
        for button in [open,cancel] as [NSButton] {button.controlSize = .small;button.setContentCompressionResistancePriority(.required,for:.horizontal)}
        warning.image=NSImage(systemSymbolName:"exclamationmark.triangle.fill",accessibilityDescription:"Task failed")
        warning.contentTintColor = .systemOrange
        warning.setContentCompressionResistancePriority(.required,for:.horizontal)
        let row=workStack([spinner,warning,status,line,NSView(),cancel,open])
        row.detachesHiddenViews=true;row.translatesAutoresizingMaskIntoConstraints=false
        row.setHuggingPriority(.required,for:.vertical)
        let rule=NSBox();rule.boxType = .separator;rule.translatesAutoresizingMaskIntoConstraints=false
        addSubview(rule);addSubview(row)
        NSLayoutConstraint.activate([rule.topAnchor.constraint(equalTo:topAnchor),rule.leadingAnchor.constraint(equalTo:leadingAnchor),rule.trailingAnchor.constraint(equalTo:trailingAnchor),
            row.topAnchor.constraint(equalTo:topAnchor,constant:8),row.bottomAnchor.constraint(equalTo:bottomAnchor,constant:-8),
            row.leadingAnchor.constraint(equalTo:leadingAnchor,constant:14),row.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-12),
            status.widthAnchor.constraint(lessThanOrEqualTo:widthAnchor,multiplier:0.56)])
    }
    required init?(coder:NSCoder){fatalError()}
    @objc private func stop() {
        displayed?.cancellation?.requestFileCancellation()
        display(displayed)
    }
    func display(_ job:TaskJournal?) {
        displayed=job
        let view=job?.view(),active=view?.active==true
        let stopping=active && job?.cancellation?.isCancelled==true
        if active {spinner.startAnimation(nil)}else{spinner.stopAnimation(nil)}
        spinner.isHidden = !active
        cancel.isHidden = !active || job?.cancellation?.isCancellable != true
        cancel.isEnabled = !stopping
        let title=stopping ? "Canceling…":view?.phase ?? "Ready"
        warning.isHidden = view?.state != .failed
        status.textColor=job==nil ? .secondaryLabelColor:.labelColor
        if title != status.stringValue {
            status.stringValue=title;status.toolTip=title
            NSAccessibility.post(element:status,notification:.valueChanged)
        }
        let text=view?.line ?? ""
        let elapsed=Int(max(0,job.map{-$0.start.timeIntervalSinceNow} ?? 0))
        let prefix=active ? String(format:"%d:%02d",elapsed/60,elapsed%60):""
        line.stringValue=[prefix,text==title ? "":text].filter{!$0.isEmpty}.joined(separator:" · ")
        line.toolTip=text
    }
}

private final class TaskViewer:NSObject {
    let window=NSPanel(contentRect:NSRect(x:0,y:0,width:740,height:430),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:true)
    private let picker=NSPopUpButton()
    private let status=NSTextField(wrappingLabelWithString:"")
    private let text=NSTextView()
    private let scroll=NSScrollView()
    private let stateIcon=NSImageView()
    private let empty=NSStackView()
    private let form=NSStackView()
    private let follow=WorkButton("Follow Current"){TaskConsole.shared.show()}
    private var tasks=[TaskJournal]()
    private var displayed:TaskJournal?,revision:Int?
    private var displayEnd=0
    private var saving=false
    var pinned:TaskJournal?
    private lazy var cancel=WorkButton("Cancel Task"){[weak self] in self?.displayed?.cancellation?.requestFileCancellation()}
    private lazy var save=WorkButton("Save Full Log…"){[weak self] in self?.saveLog()}

    override init(){
        super.init()
        window.title="Task Log";window.isReleasedWhenClosed=false;window.minSize=NSSize(width:460,height:250)
        window.worksWhenModal=true
        picker.target=self;picker.action=#selector(selected);picker.setAccessibilityLabel("Recent tasks")
        picker.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        picker.cell?.lineBreakMode = .byTruncatingTail
        status.font = .preferredFont(forTextStyle:.headline)
        status.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        stateIcon.setContentCompressionResistancePriority(.required,for:.horizontal)
        text.isEditable=false;text.isSelectable=true;text.isRichText=false
        text.font = .monospacedSystemFont(ofSize:12,weight:.regular)
        text.textContainerInset=NSSize(width:6,height:8);text.setAccessibilityLabel("Task output")
        text.isVerticallyResizable=true;text.isHorizontallyResizable=false
        text.autoresizingMask = [.width]
        text.textContainer?.containerSize=NSSize(width:0,height:CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView=true
        scroll.hasVerticalScroller=true;scroll.borderType = .bezelBorder;scroll.documentView=text
        follow.toolTip="Show the current task and follow new tasks as they start"
        let message=workStack([stateIcon,status])
        message.alignment = .firstBaseline
        let actions=workStack([cancel,NSView(),follow,save]);actions.detachesHiddenViews=true
        form.orientation = .vertical;form.alignment = .leading;form.spacing=10
        form.edgeInsets = .init(top:16,left:16,bottom:14,right:16)
        for view in [picker as NSView,message,scroll,actions] {
            form.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo:form.widthAnchor,constant:-32).isActive=true
        }
        scroll.setContentHuggingPriority(.defaultLow,for:.vertical)
        let icon=NSImageView()
        icon.image=NSImage(systemSymbolName:"list.bullet.rectangle",accessibilityDescription:nil)
        icon.symbolConfiguration = .init(pointSize:30,weight:.regular);icon.contentTintColor = .secondaryLabelColor
        let title=inspectorHeading("No tasks yet");title.font = .systemFont(ofSize:17,weight:.semibold)
        let detail=label("When you start a task, its progress and output appear here.")
        detail.textColor = .secondaryLabelColor
        empty.orientation = .vertical;empty.alignment = .centerX;empty.spacing=8
        for view in [icon as NSView,title,detail] {empty.addArrangedSubview(view)}
        let host=NSView()
        for view in [form,empty] {view.translatesAutoresizingMaskIntoConstraints=false;host.addSubview(view)}
        NSLayoutConstraint.activate([form.topAnchor.constraint(equalTo:host.topAnchor),form.bottomAnchor.constraint(equalTo:host.bottomAnchor),
            form.leadingAnchor.constraint(equalTo:host.leadingAnchor),form.trailingAnchor.constraint(equalTo:host.trailingAnchor),
            empty.centerXAnchor.constraint(equalTo:host.centerXAnchor),empty.centerYAnchor.constraint(equalTo:host.centerYAnchor)])
        window.contentView=host;window.center()
    }
    @objc private func selected(){
        guard tasks.indices.contains(picker.indexOfSelectedItem) else{return}
        let selection=tasks[picker.indexOfSelectedItem]
        pinned=selection;display(selection)
    }
    func update(_ history:TaskHistory){
        let next=history.selected(pinned),choices=history.choices(including:pinned)
        if pinned !== next {pinned=nil}
        if tasks.map(ObjectIdentifier.init) != choices.map(ObjectIdentifier.init) {
            tasks=choices;picker.removeAllItems()
            for job in tasks {
                let item=NSMenuItem(title:job.name+" · "+job.start.formatted(date:.omitted,time:.standard),action:nil,keyEquivalent:"")
                picker.menu?.addItem(item)
            }
        }
        empty.isHidden=next != nil;form.isHidden=next==nil
        guard let next else{save.isEnabled=false;return}
        if let i=tasks.firstIndex(where:{$0===next}) {picker.selectItem(at:i)}
        display(next)
    }
    private func display(_ job:TaskJournal) {
        let view=job.view()
        follow.isHidden=pinned==nil
        picker.toolTip=picker.titleOfSelectedItem
        cancel.isHidden = !view.active || job.cancellation?.isCancellable != true
        cancel.isEnabled = job.cancellation?.isCancelled != true
        save.isEnabled = !saving && view.bytes>0 && !view.incomplete
        let switching=displayed !== job
        guard switching || revision != view.revision,let storage=text.textStorage else{return}
        let edit=view.edit(after:switching ? nil:displayEnd,storedLength:storage.length)
        displayed=job;revision=view.revision;displayEnd=view.displayEnd
        let symbol:(String,String,NSColor)
        switch view.state {
        case .active:symbol=("clock","In progress",.controlAccentColor)
        case .finished:symbol=("checkmark.circle.fill","Finished",.systemGreen)
        case .canceled:symbol=("minus.circle","Canceled",.secondaryLabelColor)
        case .failed:symbol=("exclamationmark.triangle.fill","Failed",.systemOrange)
        }
        stateIcon.image=NSImage(systemSymbolName:symbol.0,accessibilityDescription:symbol.1)
        stateIcon.contentTintColor=symbol.2
        let truncated=view.displayEnd>view.tail.utf16.count
        let note=view.incomplete ? " · The full log couldn’t be retained. Copy recent output here.":(truncated ? " · Showing recent output. Save for the full log.":"")
        status.stringValue=String(view.phase.prefix(while:{$0 != "\n"}).prefix(160))+note
        status.toolTip=view.phase+note
        guard edit.removed>0 || !edit.appended.isEmpty else{return}
        let visible=scroll.documentVisibleRect,follow=switching || visible.maxY>=text.bounds.maxY-8
        // Wrapped lines make newline counts unreliable for preserving the scroll position
        let first=follow || edit.removed==0 ? NSNotFound:text.characterIndexForInsertion(at:NSPoint(x:text.textContainerOrigin.x,y:visible.minY))
        let top=first>=edit.removed && first<storage.length ? lineOrigin(first):nil
        let ranges=edit.apply(to:storage,selection:text.selectedRanges.map(\.rangeValue),attributes:text.typingAttributes)
        if ranges != text.selectedRanges.map(\.rangeValue) {text.selectedRanges=ranges.map{NSValue(range:$0)}}
        if follow {window.layoutIfNeeded();text.scrollRangeToVisible(NSRange(location:storage.length,length:0))}
        else if let top,let moved=lineOrigin(first-edit.removed) {
            text.scroll(NSPoint(x:visible.minX,y:max(0,visible.minY+moved-top)))
        }else if edit.removed>0 {text.scroll(.zero)}
    }
    private func lineOrigin(_ character:Int)->CGFloat? {
        guard let layout=text.layoutManager else{return nil}
        let glyph=layout.glyphIndexForCharacter(at:character)
        return layout.lineFragmentRect(forGlyphAt:glyph,effectiveRange:nil).minY
    }
    private func saveLog(){
        guard !saving,let displayed else{return}
        let following=pinned==nil
        pinned=displayed
        let panel=NSSavePanel()
        panel.nameFieldStringValue="Lightpress task.log"
        panel.message="The log can include local file paths. Review it before sharing."
        panel.beginSheetModal(for:window){[weak self] answer in
            guard let self else{return}
            if following,self.pinned===displayed {self.pinned=nil;TaskConsole.shared.update()}
            guard answer == .OK,let url=panel.url else{return}
            self.saving=true;self.save.title="Saving…";self.save.isEnabled=false
            TaskConsole.saveLog(displayed,to:url,in:self.window){result in
                self.saving=false;self.save.title="Save Full Log…"
                if let current=self.displayed {self.display(current)}
                if case .failure(let error)=result {
                    if !self.window.isVisible {TaskConsole.shared.show(displayed)}
                    failureAlert(error,operation:"Couldn’t save the log for “"+displayed.name+"”",at:url).beginSheetModal(for:self.window)
                }
            }
        }
    }
}
