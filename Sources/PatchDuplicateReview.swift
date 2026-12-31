import AppKit

struct PatchDuplicatePreview {
    let paper:String,apply:()->Void
}

final class PatchDuplicateReview:NSObject {
    typealias Prepare=(TargetPreset,TaskJournal,@escaping(Result<PatchDuplicatePreview,Error>)->Void)->Void
    private let panel=NSPanel(contentRect:.zero,styleMask:[.titled,.resizable],backing:.buffered,defer:false)
    private let summary=NSTextField(wrappingLabelWithString:"Matching output codes…")
    private let status=NSTextField(wrappingLabelWithString:"")
    private let spinner=NSProgressIndicator(),slot=NSView()
    private let encoded=NSButton(checkboxWithTitle:"Include matches caused only by output encoding",target:nil,action:nil)
    private let intentional=NSButton(checkboxWithTitle:"Include intentional endpoint and targen repeats",target:nil,action:nil)
    private let action=NSPopUpButton()
    private lazy var all=WorkButton("Select All Eligible"){[weak self] in self?.selectAll(keeping:[])}
    private lazy var keep=WorkButton("Keep Selected, Mark Others"){[weak self] in
        guard let self else{return}
        self.selectAll(keeping:self.selection)
    }
    private lazy var clear=WorkButton("Clear"){[weak self] in self?.grid?.table.deselectAll(nil)}
    private lazy var cancel=WorkButton("Cancel"){[weak self] in self?.close(.cancel)}
    private lazy var log=WorkButton("Task Log…"){[weak self] in TaskConsole.shared.show(self?.journal)}
    private lazy var choices=workStack([all,keep,clear,NSView(),log])
    private lazy var preview=WorkButton("Check Layout"){[weak self] in self?.prepareSelection()}
    private lazy var apply=WorkButton("Apply"){[weak self] in self?.close(.OK)}
    private let prepare:Prepare
    private var grid:WorkGrid?,plan:PatchDuplicatePlan?,result:PatchDuplicatePreview?
    private var progress=Progress(totalUnitCount:1),slots=[Int]()
    private weak var journal:TaskJournal?
    private var waiting=true,protectedOnly=false
    private var selection:Set<Int> {
        guard let table=grid?.table else{return []}
        return Set(table.selectedRowIndexes.map{slots[table.sourceRow($0)]})
    }
    private var allMatches:Bool {encoded.state == .on}

    static func present(in window:NSWindow,layout:PreparedPatchLayout,prepare:@escaping Prepare) {
        PatchDuplicateReview(prepare).open(in:window,layout:layout)
    }

    private init(_ prepare:@escaping Prepare) {
        self.prepare=prepare
        super.init()
    }
    private func open(in window:NSWindow,layout:PreparedPatchLayout) {
        panel.title="Review Duplicates"
        let heading=inspectorHeading(panel.title)
        heading.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title2).pointSize,weight:.semibold)
        summary.font = .systemFont(ofSize:13,weight:.medium)
        let encoding=layout.encoding
        let basis=encoding.outputLevels==1_000_000 ? "PostScript values before rasterization":encoding.dithered ? "Dithered TIFF area averages":"TIFF codes"
        let help=NSTextField(wrappingLabelWithString:"Check the Removal column before selecting rows. Removing a build patch gives that color less weight in the profile. Matches use predicted "+basis+(encoding.curve==nil ? ".":" after calibration."))
        help.preferredMaxLayoutWidth=760;help.textColor = .secondaryLabelColor;help.font = .preferredFont(forTextStyle:.callout)
        for button in [log,clear] {button.isBordered=false;button.contentTintColor = .linkColor}
        cancel.keyEquivalent="\u{1b}";apply.keyEquivalent="\r"
        encoded.target=self;encoded.action=#selector(changed)
        intentional.target=self;intentional.action=#selector(changed)
        action.addItems(withTitles:["Reduce total","Keep total with new unique colors"])
        action.setAccessibilityLabel("After removing selected occurrences")
        action.target=self;action.action=#selector(changed)
        spinner.style = .spinning;spinner.controlSize = .small;spinner.isDisplayedWhenStopped=false
        spinner.setAccessibilityLabel("Preparing patch review")
        status.preferredMaxLayoutWidth=740
        let detail=workStack([spinner,status]);detail.detachesHiddenViews=true
        status.setContentHuggingPriority(.defaultLow,for:.horizontal)
        let footer=workStack([action,NSView(),cancel,preview,apply])
        footer.detachesHiddenViews=true
        let divider=NSBox();divider.boxType = .separator
        let form=workStack([heading,summary,help,slot,choices,encoded,intentional,divider,detail,footer],vertical:true)
        form.detachesHiddenViews=true;form.setCustomSpacing(4,after:heading);form.setCustomSpacing(4,after:summary)
        form.setCustomSpacing(12,after:help);form.setCustomSpacing(12,after:choices);form.setCustomSpacing(12,after:intentional)
        form.setCustomSpacing(12,after:divider)
        form.edgeInsets = .init(top:16,left:16,bottom:16,right:16)
        for row in [summary,help,slot,choices,divider,detail,footer] as [NSView] {
            row.widthAnchor.constraint(equalTo:form.widthAnchor,constant:-32).isActive=true
        }
        slot.heightAnchor.constraint(greaterThanOrEqualToConstant:132).isActive=true
        panel.contentView=form;panel.contentMinSize=NSSize(width:660,height:470)
        panel.fitOpeningContent(NSSize(width:1240,height:630),relativeTo:window)
        window.beginSheet(panel){[self] answer in
            progress.cancel()
            if answer == .OK {result?.apply()}
        }
        busy(true)
        let task=progress
        DispatchQueue.global(qos:.userInitiated).async{[weak self] in
            let result=Result{()->(PatchDuplicatePlan,[Int],[[String]]) in
                let plan=try PatchDuplicatePlan(layout)
                var slots=[Int](),values=[[String]]()
                for (index,group) in plan.groups.enumerated() {
                    if task.isCancelled {throw CancellationError()}
                    let exact=Dictionary(grouping:group.slots,by:{plan.rows[$0].rgb})
                    for slot in group.slots {
                        let row=plan.rows[slot]
                        let nominal=(row.tokens ?? row.rgb.map{String(format:"%.12g",$0*100)}).joined(separator:"  ")
                        let delivered=plan.encoding.delivered(row.emittedRGB).map{String(Int(($0*Double(plan.encoding.outputLevels)).rounded()))}.joined(separator:"  ")
                        let match=group.encodedOnly ? (exact[row.rgb]?.count==1 ? "Encoded":"Exact + encoded"):"Exact"
                        var source=plan.names[slot]
                        if let p=row.point {
                            source+=" · (\(p.x), \(p.y))"
                            if let alpha=row.alpha,alpha<1 {source+=String(format:" · %.2f%% opacity",alpha*100)}
                        }
                        else if let id=row.originalID,row.purpose == .fit {source+=" · ID "+id}
                        if let name=row.name,!name.isEmpty {source+=" · "+name}
                        let rule=plan.protected[slot] ?? "Editable"
                        slots.append(slot)
                        values.append([String(index+1),String(slot+1),rule,source,row.role,match,nominal,delivered])
                    }
                }
                return (plan,slots,values)
            }
            DispatchQueue.main.async{[weak self] in
                guard let self,!task.isCancelled else{return}
                switch result {
                case .success(let value):self.display(value.0,slots:value.1,rows:value.2)
                case .failure(let error):self.showMessage(failureDetail(error))
                }
            }
        }
    }

    private func showMessage(_ message:String) {
        spinner.stopAnimation(nil)
        cancel.title="Close"
        let text=NSTextField(wrappingLabelWithString:message)
        text.preferredMaxLayoutWidth=428
        let footer=workStack([NSView(),cancel])
        let heading=inspectorHeading(panel.title)
        heading.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title2).pointSize,weight:.semibold)
        let form=workStack([heading,text,footer],vertical:true)
        text.textColor = .secondaryLabelColor
        form.setCustomSpacing(4,after:heading);form.setCustomSpacing(16,after:text)
        form.edgeInsets = .init(top:16,left:16,bottom:16,right:16)
        for row in [text,footer] as [NSView] {row.widthAnchor.constraint(equalTo:form.widthAnchor,constant:-32).isActive=true}
        panel.contentView=form
        panel.contentMinSize=NSSize(width:460,height:144)
        panel.fitOpeningContent(panel.contentMinSize,relativeTo:panel.sheetParent)
    }

    private func display(_ plan:PatchDuplicatePlan,slots:[Int],rows:[[String]]) {
        if plan.groups.isEmpty {
            showMessage("No duplicate patches. Checked \(plan.rows.count.formatted()) \(patchLabel(plan.rows.count)) at the current output precision.")
            return
        }
        self.plan=plan;self.slots=slots
        protectedOnly=plan.intentional.isEmpty && slots.allSatisfy{plan.protected[$0] != nil}
        if protectedOnly {
            for control in [choices,encoded,intentional,action,preview,apply] as [NSView] {control.isHidden=true}
            cancel.title="Close"
        }
        let fields=["Group","Sample","Removal","Source","Role","Match","RGB (%)","Code (0–\(plan.encoding.outputLevels))"]
        let grid=WorkGrid(fields,rows,title:"Repeated device codes",measureAll:rows.count<=1000)
        grid.table.headerView=PatchColumnHeader(frame:grid.table.headerView?.frame ?? .zero)
        self.grid=grid;grid.translatesAutoresizingMaskIntoConstraints=false;slot.addSubview(grid)
        NSLayoutConstraint.activate([grid.leadingAnchor.constraint(equalTo:slot.leadingAnchor),grid.trailingAnchor.constraint(equalTo:slot.trailingAnchor),
                                     grid.topAnchor.constraint(equalTo:slot.topAnchor),grid.bottomAnchor.constraint(equalTo:slot.bottomAnchor)])
        grid.table.allowsMultipleSelection=true
        grid.selectionChanged={[weak self] in self?.changed()}
        busy(false)
        changed()
    }

    private func selectAll(keeping:Set<Int>) {
        guard let plan,let table=grid?.table else{return}
        let picked=plan.suggested(includeEncoded:allMatches,includeIntentional:intentional.state == .on,keeping:keeping)
        let indices=IndexSet(slots.indices.filter{picked.contains(slots[table.sourceRow($0)])})
        table.selectRowIndexes(indices,byExtendingSelection:false)
        changed()
        revealSelection()
    }

    private func revealSelection(afterCheck:Bool=false) {
        guard let grid,let first=grid.table.selectedRowIndexes.first,let last=grid.table.selectedRowIndexes.last else{return}
        // Both the initial grid and the multiline result change the space below the pinned header.
        panel.layoutIfNeeded()
        let table=grid.table,inset=grid.contentView.contentInsets.top
        let visible=table.visibleRect.divided(atDistance:inset,from:.minYEdge).remainder
        let marked=table.rect(ofRow:first).union(table.rect(ofRow:last))
        if afterCheck {
            guard marked.height<=visible.height,marked.intersects(visible),
                  marked.minY<visible.minY || marked.maxY>visible.maxY else{return}
        }
        let start=marked.minY-max(0,(visible.height-marked.height)/2)
        table.scroll(NSPoint(x:visible.minX,y:start-inset))
    }

    private func busy(_ value:Bool) {
        waiting=value;grid?.table.isEnabled = !value
        spinner.isHidden = !value
        if value {spinner.startAnimation(nil)}else{spinner.stopAnimation(nil)}
        for item in [all,clear,keep,encoded,intentional,action,preview,apply] as [NSControl] {item.isEnabled = !value}
        if !value {apply.isEnabled=result != nil}
    }
    @objc private func changed() {
        guard !waiting,let plan else{return}
        result=nil;apply.isEnabled=false
        preview.bezelColor = .controlAccentColor;apply.bezelColor=nil
        let removing=selection,n=removing.count,old=plan.rows.count
        clear.isEnabled=n>0;preview.isEnabled=false
        clear.contentTintColor=clear.isEnabled ? .linkColor:.disabledControlTextColor
        let include=intentional.state == .on
        let number=plan.suggested(includeEncoded:allMatches,includeIntentional:include).count
        let locked=slots.filter{plan.protected[$0] != nil && (!include || !plan.intentional.contains($0))}.count
        intentional.isEnabled = !plan.intentional.isEmpty
        encoded.isEnabled = !protectedOnly && plan.groups.contains(where:\.encodedOnly)
        all.isEnabled=number>0
        keep.isEnabled=n>0 && number>0
        action.isEnabled=n>0 && number>0
        let groups=plan.groups.count
        summary.stringValue="\(groups.formatted()) repeated output \(groups==1 ? "code":"codes") · \(number.formatted()) eligible \(number==1 ? "extra":"extras") · \(locked.formatted()) protected \(locked==1 ? "row":"rows")"
        action.item(at:0)?.title=action.isEnabled ? "Reduce total to \((old-n).formatted())":"Reduce total"
        action.item(at:1)?.title=action.isEnabled ? "Keep \(old.formatted()) with \(n.formatted()) new \(n==1 ? "color":"colors")":"Keep total with new unique colors"
        if protectedOnly {
            status.stringValue="All repeated patches are protected. Fixed patches, controls and their originals stay in the design."
            return
        }
        if number==0 {
            status.stringValue="No extras are eligible with these settings. Review the options above to include more matches."
            return
        }
        do{
            try plan.check(removing,includeEncoded:allMatches,includeIntentional:include,refill:action.indexOfSelectedItem==1)
            let left=number-n
            status.stringValue="Remove \(n.formatted()) · \(left.formatted()) eligible \(left==1 ? "extra remains":"extras remain"). Existing checks and repeat assignments stay fixed."
            preview.isEnabled=true
        }catch{status.stringValue=failureDetail(error)}
    }
    private func prepareSelection() {
        guard let plan,!waiting else{return}
        let removed=selection,refill=action.indexOfSelectedItem==1,include=allMatches,task=Progress(totalUnitCount:0)
        progress=task
        let job=TaskConsole.shared.begin(refill ? "Replacing duplicate patches":"Checking patch removal",cancellation:task)
        journal=job
        let deliberate=intentional.state == .on
        result=nil;busy(true)
        status.stringValue=refill ? "Finding unique replacements and checking the new layout…":"Checking the new layout…"
        DispatchQueue.global(qos:.userInitiated).async{[weak self] in
            let proposal=Result{try plan.proposal(removing:removed,includeEncoded:include,includeIntentional:deliberate,refill:refill,progress:task,job:job)}
            DispatchQueue.main.async{[weak self] in
                guard let self,self.progress===task else{job.finish("Review closed",canceled:true);return}
                let deliver:(Result<PatchDuplicatePreview,Error>)->Void={ [weak self] preview in
                    guard let self,self.progress===task else{job.finish("Review closed",canceled:true);return}
                    self.busy(false)
                    self.changed()
                    guard !task.isCancelled,self.selection==removed,self.allMatches==include,
                          (self.intentional.state == .on)==deliberate,(self.action.indexOfSelectedItem==1)==refill else{
                        job.finish("Layout check canceled",canceled:true)
                        self.status.stringValue="Check canceled. No patches changed."
                        return
                    }
                    switch preview {
                    case .success(let next):
                        self.result=next;self.apply.isEnabled=true
                        self.preview.bezelColor=nil;self.apply.bezelColor = .controlAccentColor
                        let count=removed.count.formatted(),total=plan.rows.count-(refill ? 0:removed.count)
                        let replacement=refill ? " · \(count) unique \(removed.count==1 ? "replacement":"replacements")":""
                        self.status.stringValue="Remove \(count)\(replacement) · \(total.formatted()) patches\n"+next.paper
                        job.finish("Layout checked · \(total.formatted()) patches"+replacement)
                    case .failure(let error):
                        job.finish(failureDetail(error),failed:true)
                        self.status.stringValue=failureDetail(error)
                    }
                    self.revealSelection(afterCheck:true)
                }
                switch proposal {
                case .success(let next):
                    if task.isCancelled {deliver(.failure(CancellationError()));return}
                    job.phase("Checking layout for \(next.plannerTotal.formatted()) patches")
                    self.prepare(next,job,deliver)
                case .failure(let error):deliver(.failure(error))
                }
            }
        }
    }
    private func close(_ answer:NSApplication.ModalResponse) {
        progress.cancel()
        panel.sheetParent?.endSheet(panel,returnCode:answer)
    }
}
