import AppKit

final class ProofHighlightInspector {
    private let defaults:UserDefaults
    private(set) var configurations=[ProofOverlayMetric:ProofBandConfiguration]()
    private(set) var metric=ProofOverlayMetric.shift
    private var active:ProofOverlayMetric {metric == .flags ? .shift:metric}
    var shift:ProofBandConfiguration {configurations[.shift]!}
    var configuration:ProofBandConfiguration {configurations[active]!}
    private(set) var editingSide=0
    var bands:ProofBands {palette(for:editingSide)}
    var linked:Bool {configuration.linked}
    var includeTail:Bool {configuration.includeTail}
    var advancedOpen=false
    private var dragging:(side:Int,palette:ProofBands)?
    fileprivate var dragSide:Int? {dragging?.side}
    fileprivate var only=[Int:Int]()
    fileprivate var preview:(side:Int,index:Int)?
    private var tintEdit:(metric:ProofOverlayMetric,result:ProofBandConfiguration)?,tintPause:DispatchWorkItem?
    private var checksAvailable=false
    private weak var livePanel:HighlightPanel?
    var failedMaps=Set<Int>() {
        didSet {if failedMaps != oldValue {livePanel?.update()}}
    }
    var committed:((Bool)->Void)?
    private var usePreferences=true

    init(defaults:UserDefaults = appPreferences){
        self.defaults=defaults
        restore(nil)
    }
    func restore(_ saved:ProofOverlaySettings?) {
        usePreferences=saved?.configurations==nil
        for key in [ProofOverlayMetric.shift,.difference,.roundTrip] {
            var value=ProofBandConfiguration(key,defaults:defaults)
            if let entry=saved?.configurations?[key],entry.valid(for:key) {
                value=entry
            }else if let saved,saved.configurations==nil,
                     key == .shift || key == saved.metric || saved.thresholds[key] != ProofOverlaySettings().thresholds[key] {
                value.migrate(saved,metric:key)
            }
            configurations[key]=value
        }
        activate(saved?.metric ?? .shift)
    }
    func activate(_ next:ProofOverlayMetric) {
        resetIsolation()
        livePanel=nil;metric=next;editingSide=0
    }
    func palette(for index:Int)->ProofBands {
        let stored=index==0 ? configuration.a:configuration.b
        guard let dragging else{return stored}
        if index==dragging.side {return dragging.palette}
        return linked ? stored.takingStarts(from:dragging.palette,linkedEdit:true):stored
    }
    func first(at side:Int)->Int {
        let first=configuration.first[side],stored=side==0 ? configuration.a:configuration.b
        let starts=palette(for:side).starts
        if starts.count==stored.starts.count {return first}
        return starts.firstIndex(of:stored.starts[first]) ?? min(first,starts.count-1)
    }
    func cutoff(for index:Int)->Double {palette(for:index).starts[first(at:index)]}
    func shiftCutoff(for index:Int)->Double {
        if metric == .shift {return cutoff(for:index)}
        return (index==0 ? shift.a:shift.b).starts[shift.first[index]]
    }
    fileprivate func previewBands(_ edited:ProofBands?,side:Int){
        dragging=edited.map{(side,$0)}
    }
    fileprivate func edit(_ index:Int){
        guard editingSide != index else{return}
        preview=nil
        editingSide=index
    }
    func cancelPreview(){
        livePanel?.cancelHover()
        dragging=nil;preview=nil
    }
    func resetIsolation(){
        cancelPreview()
        only.removeAll()
    }
    func prepareForDisplay(sides:[Int]){
        guard !sides.contains(editingSide) else{return}
        resetIsolation()
        editingSide=sides.first ?? 0
    }
    @discardableResult func clearIsolation()->Bool {
        let active = !only.isEmpty || preview != nil
        guard active else{return false}
        resetIsolation()
        livePanel?.bandsChanged()
        return true
    }
    fileprivate func setFirst(_ index:Int,undo:UndoManager?){
        guard bands.starts.indices.contains(index) else{return}
        var next=configuration
        if linked {next.first=[index,index]} else {next.first[editingSide]=index}
        if next==configuration {
            if only.removeValue(forKey:editingSide) != nil {livePanel?.bandsChanged()}
            return
        }
        replace(next,undo:undo,action:"Change Band Cutoff")
    }
    private func replace(_ next:ProofBandConfiguration,for key:ProofOverlayMetric?=nil,undo:UndoManager?,action:String){
        let key=key ?? active
        guard let previous=configurations[key],previous != next else{return}
        undo?.registerUndo(withTarget:self){[weak undo] inspector in
            inspector.replace(previous,for:key,undo:undo,action:action)
        }
        undo?.setActionName(action)
        configurations[key]=next
        if usePreferences {next.save(key,to:defaults)}
        if key==active {
            if previous.sharedSource != next.sharedSource || previous.mode != next.mode {only.removeAll()}
            if previous.a.starts != next.a.starts || previous.first[0] != next.first[0] {only[0]=nil}
            if previous.b.starts != next.b.starts || previous.first[1] != next.first[1] {only[1]=nil}
            dragging=nil;preview=nil
            if previous.sharedSource==next.sharedSource {livePanel?.bandsChanged()}
        }
        committed?(previous.sharedSource != next.sharedSource && key==active)
    }
    func setLink(_ value:Bool,undo:UndoManager?) {
        var next=configuration
        next.linked=value
        if value {next.b=next.b.takingStarts(from:next.a);next.first[1]=next.first[0]}
        replace(next,undo:undo,action:value ? "Link Band Thresholds":"Unlink Band Thresholds")
    }
    func setDisplay(_ next:ProofBandConfiguration,undo:UndoManager?) {
        replace(next,undo:undo,action:"Change Band Display")
    }
    /// The color panel reports every color of a drag, so changes that follow closely share the first one's undo
    func setTint(_ tint:ProofTint,undo:UndoManager?) {
        var next=configuration;next.tint=tint
        guard next != configuration else{return}
        let continuing=tintEdit.map{$0.metric==active && $0.result==configuration} ?? false
        replace(next,undo:continuing ? nil:undo,action:"Change Band Display")
        tintEdit=(active,next);tintPause?.cancel()
        let pause=DispatchWorkItem{[weak self] in self?.tintEdit=nil}
        tintPause=pause;DispatchQueue.main.asyncAfter(deadline:.now()+1,execute:pause)
    }
    func setBands(_ edited:ProofBands,side:Int,undo:UndoManager?,first:Int?=nil) {
        var next=configuration
        if side==0 {
            next.a=edited
            if linked {next.b=next.b.takingStarts(from:edited,linkedEdit:true)}
        } else {
            next.b=edited
            if linked {next.a=next.a.takingStarts(from:edited,linkedEdit:true)}
        }
        for i in 0...1 {
            let prior=(i==0 ? configuration.a:configuration.b).starts
            let starts=(i==0 ? next.a:next.b).starts
            if let first,(linked || i==side),starts.indices.contains(first) {next.first[i]=first}
            else if starts.count != prior.count {
                next.first[i]=starts.firstIndex(of:prior[configuration.first[i]]) ?? min(next.first[i],starts.count-1)
            }
        }
        replace(next,undo:undo,action:"Edit Color Bands")
    }
    /// Use one gamut filter for all visible maps so the coverage figures stay comparable
    func setAvailableChecks(_ checks:[Bool]){
        checksAvailable = !checks.isEmpty && checks.allSatisfy{$0}
    }
    var effectiveMode:ProofHighlightMode {checksAvailable && metric == .shift ? configuration.mode:.allShifts}
    func isolation(at side:Int)->Int? {
        guard let index=preview?.side==side ? preview?.index:only[side],
              palette(for:side).starts.indices.contains(index) else{return nil}
        return index
    }
    func shown(_ analysis:ProofHighlightAnalysis,side:Int)->Double {
        if effectiveMode == .allFlags {return analysis.outsideShare ?? 0}
        let shares=analysis.shares(bands:palette(for:side),mode:effectiveMode,inclusive:configuration.inclusive)
        if let only=isolation(at:side) {return shares[only]}
        return shares.dropLast(includeTail ? 0:1).dropFirst(first(at:side)).reduce(0,+)
    }
    func composite(_ analysis:ProofHighlightAnalysis,over base:CGImage,side:Int=0)throws->CGImage {
        let scope=effectiveMode,style=scope == .allFlags ? ProofBandTreatment.flat:configuration.treatment
        return try analysis.composite(over:base,bands:palette(for:side),mode:scope,from:first(at:side),
                                       only:isolation(at:side),flat:style == .flat || style == .outline ? configuration.tint.color:nil,
                                       includeTail:includeTail,treatment:style,inclusive:configuration.inclusive)
    }
    func bandDescription(_ value:Float,side:Int=0)->String {
        let palette=palette(for:side)
        let i=palette.boundaries(inclusive:configuration.inclusive).lastIndex{Double(value)>=$0}
        let name=i.map{palette.name(at:$0)} ?? "Below first band"
        return name+" · "+value.formatted(.number.precision(.fractionLength(2)))+" "+metric.unit
    }
    struct Side {
        let name:String,analysis:ProofHighlightAnalysis?,status:String?
        var side:Int=0
        var destination:String?
    }
    func refresh(_ panel:NSView,with sides:[Side])->Bool {
        guard let livePanel,livePanel===panel,metric == .shift,livePanel.sides.map(\.side)==sides.map(\.side) else{return false}
        setAvailableChecks(sides.map{$0.analysis?.outside != nil})
        livePanel.sides=sides
        return true
    }
    func panel(sides:[Side],controls:ProofOverlayControls?=nil,changed:@escaping ()->Void)->NSView{
        setAvailableChecks(sides.map{$0.analysis?.outside != nil})
        prepareForDisplay(sides:sides.map(\.side))
        cancelPreview()
        let panel=HighlightPanel(settings:self,sides:sides,controls:controls,changed:changed)
        livePanel=panel;return panel
    }
}

private final class HighlightPanel:NSStackView {
    private let settings:ProofHighlightInspector,changed:()->Void
    var sides:[ProofHighlightInspector.Side] {didSet{update()}}
    private weak var controls:ProofOverlayControls?
    private let link=NSButton(),options=NSButton(),status=NSTextField(wrappingLabelWithString:"")
    private let popover=NSPopover()
    private var tracks=[(ruler:ProofShiftRuler,shown:NSTextField,range:NSTextField,edit:NSButton,colors:NSButton,clear:NSButton)]()
    private var hoverWork:DispatchWorkItem?,pendingDrag:DispatchWorkItem?
    private var clicks:Any?
    private let styles=ProofBandTreatment.allCases.map{NSButton(radioButtonWithTitle:$0.title,target:nil,action:nil)}
    private let well=NSColorWell(),tail=NSButton(checkboxWithTitle:"Include upper band",target:nil,action:nil)
    private let scopes=ProofHighlightMode.allCases.map{NSButton(radioButtonWithTitle:$0.title,target:nil,action:nil)}

    init(settings:ProofHighlightInspector,sides:[ProofHighlightInspector.Side],controls:ProofOverlayControls?,changed:@escaping ()->Void){
        self.settings=settings;self.sides=sides;self.controls=controls;self.changed=changed
        super.init(frame:.zero)
        orientation = .vertical;alignment = .leading;spacing=4;detachesHiddenViews=false
        let metric=settings.metric
        let row=workStack([])
        if let controls {
            let caption=NSTextField(labelWithString:"Analysis")
            caption.font = .systemFont(ofSize:12,weight:.medium)
            caption.textColor = .secondaryLabelColor
            row.addArrangedSubview(caption)
            let analysis=LivePopUpButton()
            analysis.addItems(withTitles:ProofOverlayMetric.allCases.map(\.title))
            analysis.selectItem(withTitle:metric.title)
            analysis.setAccessibilityLabel("Overlay analysis")
            analysis.toolTip=metric.detail
            analysis.controlSize = .small
            analysis.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            analysis.changed={[weak controls,weak analysis] in
                if let i=analysis?.indexOfSelectedItem,i>=0 {controls?.choose(ProofOverlayMetric.allCases[i])}
            }
            row.addArrangedSubview(analysis)
            if metric == .roundTrip {
                let source=NSSegmentedControl(labels:["A","B"],trackingMode:.selectOne,target:self,action:#selector(changeSource(_:)))
                source.selectedSegment=controls.side == .b ? 1:0
                source.controlSize = .small;source.setAccessibilityLabel("Overlay profile")
                row.addArrangedSubview(NSTextField(labelWithString:"Source"))
                row.addArrangedSubview(source)
            } else if metric == .flags {
                let choices=ProofOverlaySide.allCases
                let source=LivePopUpButton()
                source.addItems(withTitles:choices.map{"Source · "+$0.rawValue})
                source.selectItem(at:choices.firstIndex(of:controls.side) ?? 0)
                source.controlSize = .small;source.setAccessibilityLabel("Overlay profile")
                source.changed={[weak controls,weak source] in
                    if let i=source?.indexOfSelectedItem,i>=0 {controls?.choose(metric,source:choices[i])}
                }
                row.addArrangedSubview(source)
            }
        }
        if metric == .shift {
            link.controlSize = .small;link.bezelStyle = .rounded;link.target=self;link.action=#selector(toggleLink)
            row.addArrangedSubview(link)
        }
        row.addArrangedSubview(spacer())
        if metric != .flags {
            options.controlSize = .small;options.bezelStyle = .rounded;options.target=self;options.action=#selector(displaySettings)
            options.image=NSImage(systemSymbolName:"slider.horizontal.3",accessibilityDescription:nil)
            options.title="Band display";options.imagePosition = .imageLeading;options.isBordered=false
            options.toolTip="Band display and keyboard controls";options.setAccessibilityLabel("Band display")
            row.addArrangedSubview(options)
        }
        full(row)
        status.font = .preferredFont(forTextStyle:.callout)
        status.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        full(status)
        if metric == .flags {update();return}
        let pair=workStack([]);pair.distribution = .fillEqually;pair.spacing=14
        full(pair)
        for entry in sides {
            let slot=entry.side
            let ruler=ProofShiftRuler(side:slot)
            ruler.unit=metric.unit;ruler.outputName=entry.name
            ruler.defaultBands = .defaults(for:metric)
            ruler.onClear={[weak self] in self?.clearSelection()}
            ruler.onIsolate={[weak self] index in
                guard let self else{return}
                settings.edit(slot);self.cancelHover();settings.preview=nil
                settings.only[slot]=settings.only[slot]==index ? nil:index
                self.bandsChanged()
            }
            ruler.onPreview={[weak self] in self?.preview($0,side:slot)}
            ruler.onSelectCutoff={[weak self] index in
                settings.edit(slot);settings.setFirst(index,undo:self?.window?.undoManager)
            }
            ruler.onDrag={[weak self] in self?.previewDrag($0,side:slot)}
            ruler.onEdit={[weak self] edited in
                settings.edit(slot);settings.setBands(edited,side:slot,undo:self?.window?.undoManager)
            }
            ruler.onApply={[weak self] edited,first in
                settings.edit(slot);settings.setBands(edited,side:slot,undo:self?.window?.undoManager ?? self?.controls?.undoManager,first:first)
            }
            let edit=WorkButton("Edit "+ruler.titleForEditor+"…"){[weak ruler] in ruler?.editBands()}
            edit.setAccessibilityLabel(edit.title);edit.toolTip=edit.title
            let shown=NSTextField(labelWithString:""),range=NSTextField(labelWithString:"")
            shown.font = .monospacedDigitSystemFont(ofSize:12,weight:.semibold)
            range.font = .monospacedDigitSystemFont(ofSize:11,weight:.regular);range.textColor = .secondaryLabelColor
            for field in [shown,range] {field.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)}
            weak var anchor:NSButton?
            let colors=WorkButton("Colors…"){[weak ruler] in if let anchor {ruler?.editColors(anchor)}}
            anchor=colors
            colors.setAccessibilityLabel("Colors for "+entry.name)
            let clear=WorkButton("Clear"){[weak self] in
                settings.only[slot]=nil;self?.bandsChanged()
            }
            clear.setAccessibilityLabel("Clear band isolation on "+entry.name)
            edit.controlSize = .small
            for button in [colors,clear] {
                button.isBordered=false;button.controlSize = .small;button.font = .preferredFont(forTextStyle:.callout)
                button.contentTintColor = .linkColor
            }
            let upper=workStack([shown,spacer(),colors,edit]);upper.spacing=8
            let lower=workStack([range,spacer(),clear]);lower.spacing=2
            let column=workStack([upper,ruler,lower],vertical:true);column.spacing=1
            for view in [upper,ruler,lower] as [NSView] {view.widthAnchor.constraint(equalTo:column.widthAnchor).isActive=true}
            pair.addArrangedSubview(column)
            tracks.append((ruler,shown,range,edit,colors,clear))
        }
        well.widthAnchor.constraint(equalToConstant:36).isActive=true
        update()
    }
    required init?(coder:NSCoder){fatalError()}
    override func setFrameSize(_ newSize:NSSize) {
        super.setFrameSize(newSize)
        for track in tracks {
            let title=newSize.width<CGFloat(tracks.count)*295 ? "Edit…":"Edit "+track.ruler.titleForEditor+"…"
            if track.edit.title != title {track.edit.title=title}
        }
    }
    @objc private func changeSource(_ sender:NSSegmentedControl){
        controls?.choose(.roundTrip,source:sender.selectedSegment==0 ? .a:.b)
    }
    private func spacer()->NSView {
        let space=NSView();space.setContentHuggingPriority(.init(1),for:.horizontal);return space
    }
    private func full(_ view:NSView){
        addArrangedSubview(view);view.widthAnchor.constraint(equalTo:widthAnchor).isActive=true
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let clicks {NSEvent.removeMonitor(clicks);self.clicks=nil}
        guard window != nil,!tracks.isEmpty else{return}
        clicks=NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown]){[weak self] event in
            guard let self,let window=self.window,event.window===window,
                  !self.tracks.contains(where:{ track in
                      guard let column=track.ruler.superview else{return false}
                      return column.bounds.contains(column.convert(event.locationInWindow,from:nil))
                  })
            else{return event}
            self.clearSelection()
            return event
        }
    }
    deinit {if let clicks {NSEvent.removeMonitor(clicks)}}
    private func clearSelection(){
        if window?.firstResponder is ProofShiftRuler {window?.makeFirstResponder(nil)}
        _=settings.clearIsolation()
    }
    fileprivate func update(){
        let config=settings.configuration,metric=settings.metric
        if metric == .flags {
            status.stringValue=settings.failedMaps.isEmpty ? controls?.result ?? "":"Gamut overlay incomplete"
            return
        }
        link.title=settings.linked ? "Dividers linked":"Use A dividers for both"
        link.image=settings.linked ? NSImage(systemSymbolName:"link",accessibilityDescription:nil):nil
        link.imagePosition = .imageLeading
        let linking="Copy A’s dividers and cutoff to B. If the band count changes, keep B’s tints at shared boundaries and interpolate the rest. Undo restores B."
        link.toolTip=settings.linked ? "Unlink the A and B dividers. Colors are always separate.":linking
        link.setAccessibilityHelp(link.toolTip)
        let flagsOnly=settings.effectiveMode == .allFlags
        link.isHidden=sides.count<2 || flagsOnly
        var messages=[String]()
        if config.treatment == .predicted && !flagsOnly {messages.append("Opacity shades the background outside the selected print colors.")}
        let missing=sides.filter{!settings.failedMaps.contains($0.side) && $0.analysis != nil && $0.analysis?.outside==nil}
        if metric == .shift {
            if !missing.isEmpty {messages.append(missing.map(\.name).joined(separator:" and ")+" · No usable gamut check. The filter uses all predicted shifts.")}
            else if settings.effectiveMode == .outsideGamut {messages.append("Only pixels outside the gamut")}
            if let shared=config.sharedSource {messages.append("Using "+shared.rawValue+"’s shift map for both proofs")}
        }
        for (entry,track) in zip(sides,tracks) {
            let ruler=track.ruler,slot=entry.side,palette=settings.palette(for:slot)
            if settings.dragSide != slot {ruler.bands=palette}
            ruler.first=settings.first(at:slot);ruler.includeTail=settings.includeTail
            ruler.linked=settings.linked;ruler.isolated=settings.isolation(at:slot)
            ruler.otherBands=metric == .shift ? settings.palette(for:1-slot):nil
            let destination=entry.destination ?? entry.name
            if settings.failedMaps.contains(slot) {
                let notice=destination=="both" ? "Overlay incomplete":destination+" · No overlay"
                track.shown.stringValue=notice
                track.shown.setAccessibilityLabel(notice)
            }else{
                let prefix="Shown on "+destination
                let amount=entry.analysis.map{ProofOverlayControls.share(settings.shown($0,side:slot))} ?? "—"
                track.shown.stringValue=prefix+"   "+amount
                track.shown.setAccessibilityLabel(prefix+" "+amount)
            }
            if !settings.failedMaps.contains(slot),let message=entry.status {messages.append(entry.name+" · "+message)}
            ruler.isHidden=flagsOnly;track.edit.isHidden=flagsOnly;track.colors.isHidden=flagsOnly
            track.clear.isHidden=flagsOnly || settings.only[slot]==nil
            if flagsOnly {
                track.range.stringValue="All flagged pixels"
                track.range.toolTip=nil
                continue
            }
            let first=ruler.isolated ?? ruler.first
            let lower=palette.starts[first].formatted()
            let high=first+1<palette.starts.count ? palette.starts[first+1].formatted():nil
            let label:String
            let start=(config.inclusive ? "≥":">")+lower
            if let i=ruler.isolated {
                label="Only "+palette.name(at:i)+" · "+start+(high.map{(config.inclusive ? ", <":", ≤")+$0} ?? "")
            }else{
                label=start
            }
            track.range.stringValue=label+" "+metric.unit+(!config.includeTail && ruler.isolated==nil ? " · Upper band hidden":"")
            track.range.toolTip=track.range.stringValue
        }
        status.stringValue=messages.joined(separator:" · ");status.isHidden=messages.isEmpty
        tail.state=config.includeTail ? .on:.off
        tail.isEnabled = !flagsOnly
        for (i,button) in styles.enumerated() {
            button.state=i==(flagsOnly ? ProofBandTreatment.flat:config.treatment).rawValue ? .on:.off
            button.isEnabled = !flagsOnly
        }
        well.color=config.tint.color;well.isHidden = !flagsOnly && config.treatment != .flat && config.treatment != .outline
        for (i,button) in scopes.enumerated() {
            button.state=i==settings.effectiveMode.rawValue ? .on:.off
            button.isEnabled=i==ProofHighlightMode.allShifts.rawValue || sides.allSatisfy{$0.analysis?.outside != nil}
        }
    }
    @objc private func displaySettings(){
        if popover.isShown {popover.performClose(nil);return}
        let form=workStack([],vertical:true);form.spacing=8
        tail.target=self;tail.action=#selector(toggleTail)
        if settings.metric == .shift {
            form.addArrangedSubview(inspectorHeading("Color analysis scope"))
            for (i,button) in scopes.enumerated() {
                button.tag=i;button.target=self;button.action=#selector(chooseScope(_:))
                button.isEnabled=i==ProofHighlightMode.allShifts.rawValue || sides.allSatisfy{$0.analysis?.outside != nil}
            }
            let group=workStack(scopes,vertical:true);group.spacing=4
            form.addArrangedSubview(group)
            let source=NSSegmentedControl(labels:["Each proof","A on both","B on both"],trackingMode:.selectOne,target:self,action:#selector(changeShiftSource(_:)))
            source.setAccessibilityLabel("Shift mask source")
            source.selectedSegment=settings.configuration.sharedSource.map{$0 == .b ? 2:1} ?? 0
            form.addArrangedSubview(source)
            let rule=NSBox();rule.boxType = .separator
            form.addArrangedSubview(rule)
            rule.widthAnchor.constraint(equalTo:form.widthAnchor).isActive=true
        }
        form.addArrangedSubview(inspectorHeading("Overlay style"))
        for (i,button) in styles.enumerated() {
            button.tag=i;button.target=self;button.action=#selector(chooseStyle(_:));button.controlSize = .small
        }
        well.target=self;well.action=#selector(chooseColor);well.setAccessibilityLabel("Flat overlay color")
        form.addArrangedSubview(workStack(styles+[well]))
        form.addArrangedSubview(tail)
        let help=NSTextField(wrappingLabelWithString:"Click a band to isolate it. Click outside to show all bands. Right-click or press E to edit.\n\nSelect a divider with ↑ ↓ and move it with ← →. Press Space to set the cutoff.")
        help.font = .preferredFont(forTextStyle:.callout);help.textColor = .secondaryLabelColor
        help.preferredMaxLayoutWidth=334
        form.addArrangedSubview(help)
        let controller=NSViewController(),host=NSView()
        form.translatesAutoresizingMaskIntoConstraints=false
        host.addSubview(form)
        NSLayoutConstraint.activate([
            form.leadingAnchor.constraint(equalTo:host.leadingAnchor,constant:14),
            form.trailingAnchor.constraint(equalTo:host.trailingAnchor,constant:-14),
            form.topAnchor.constraint(equalTo:host.topAnchor,constant:14),
            form.bottomAnchor.constraint(equalTo:host.bottomAnchor,constant:-14),
            form.widthAnchor.constraint(greaterThanOrEqualToConstant:334),
            help.widthAnchor.constraint(equalTo:form.widthAnchor)])
        host.frame.size=host.fittingSize
        controller.view=host
        popover.contentViewController=controller;popover.behavior = .semitransient
        popover.contentSize=host.frame.size
        popover.show(relativeTo:options.bounds,of:options,preferredEdge:.maxY)
    }
    @objc private func toggleLink(){settings.setLink(!settings.linked,undo:window?.undoManager)}
    @objc private func toggleTail(){var next=settings.configuration;next.includeTail.toggle();settings.setDisplay(next,undo:window?.undoManager)}
    @objc private func changeShiftSource(_ sender:NSSegmentedControl){
        let i=sender.selectedSegment
        popover.performClose(nil)
        controls?.shareShift(i==0 ? nil:i==1 ? .a:.b)
    }
    @objc private func chooseScope(_ sender:NSButton){
        guard let mode=ProofHighlightMode(rawValue:sender.tag) else{return}
        var next=settings.configuration;next.mode=mode;settings.setDisplay(next,undo:window?.undoManager)
    }
    @objc private func chooseStyle(_ sender:NSButton){
        guard let treatment=ProofBandTreatment(rawValue:sender.tag) else{return}
        var next=settings.configuration;next.treatment=treatment;settings.setDisplay(next,undo:window?.undoManager)
    }
    @objc private func chooseColor(){
        guard let color=well.color.usingColorSpace(.sRGB) else{return}
        settings.setTint(ProofTint(color),undo:window?.undoManager)
    }
    private func previewDrag(_ edited:ProofBands?,side:Int) {
        if edited != nil,settings.dragSide==nil {settings.edit(side)}
        settings.previewBands(edited,side:side)
        guard pendingDrag==nil else{return}
        let task=DispatchWorkItem{[weak self] in
            guard let self else{return}
            self.pendingDrag=nil;self.update();self.changed()
        }
        pendingDrag=task
        DispatchQueue.main.asyncAfter(deadline:.now()+0.025,execute:task)
    }
    private func preview(_ index:Int?,side:Int){
        hoverWork?.cancel()
        if index==nil {
            if settings.preview?.side==side {settings.preview=nil;update();changed()}
            return
        }
        guard settings.only[side]==nil else{return}
        let work=DispatchWorkItem{[weak self] in
            guard let self,self.window != nil,let index,self.settings.palette(for:side).starts.indices.contains(index) else{return}
            self.settings.preview=(side,index);self.update();self.changed()
        }
        hoverWork=work
        DispatchQueue.main.asyncAfter(deadline:.now()+0.18,execute:work)
    }
    fileprivate func cancelHover(){
        hoverWork?.cancel();hoverWork=nil
        pendingDrag?.cancel();pendingDrag=nil
    }
    fileprivate func bandsChanged(){cancelHover();update();changed()}
}
