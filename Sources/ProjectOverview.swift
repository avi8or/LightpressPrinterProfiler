import AppKit

struct ProjectOverviewFacts {
    struct Event {let date:Date?,what:String,detail:String}
    enum MonitoringCheck:Equatable {
        case pending,fitReviewed,independent(Date?,verified:Bool?=nil,notice:String?=nil)

        mutating func include(_ check:SavedCheck,saved date:Date?) {
            guard check.count>0 else{return}
            // Legacy checks may have only a relationship label
            let independent=check.populations?.contains{$0.count>0 && $0.population.isFreshCheck}
                ?? [PatchPopulation.fresh.label,PatchPopulation.familiar.label].contains(check.relationshipLabel)
            if independent {
                if case .independent(let previous?,_,_)=self,previous >= (date ?? .distantPast) {return}
                self = .independent(date,verified:check.origin.map{$0.verifiedAcquisition==true},notice:check.measurementNotice)
            }else if self == .pending,check.relationshipLabel==PatchPopulation.fit.label {
                self = .fitReviewed
            }
        }
        var isIndependent:Bool {if case .independent=self {return true};return false}
        var label:String? {
            guard case .independent(_,let verified,_)=self else{return nil}
            guard let verified else{return "Print records unverified"}
            return verified ? "Independent check · matched print records":"Independent check · operator reported"
        }
        var detail:String {
            switch self {
            case .pending:return "Check this revision against a separate print run. Keep the print settings and measurement conditions the same."
            case .fitReviewed:return "You’ve checked the readings used to build this revision. For an independent check, use a separate print run under the same conditions."
            case .independent(_,let verified,let notice):
                let source:String
                switch verified {
                case true?:source="The saved print records confirm a separate print run with matching settings."
                case false?:source="Lightpress couldn’t verify the print settings the operator reported."
                case nil:source="The saved check doesn’t include print records to verify the settings."
                }
                return source+(notice.map{" "+$0} ?? "")
            }
        }
    }
    /// A nil stage opens profile import, and optional steps never contribute to required progress
    struct Stage:Equatable {
        let title:String,about:String,done:Bool,optional:Bool,fact:String?,stage:Int?
        var word:String {
            if optional {return done ? "Optional · done":"Optional"}
            if done {return fact.map{"Done · "+$0} ?? "Done"}
            return fact.map{"Partly done · "+$0} ?? "Not done"
        }
    }
    var title:String,goal:ProjectGoal,completed:Bool
    var standing:[(String,String)]
    var stages:[Stage]
    var events:[Event]
    /// Rows follow revision order and use each ICC’s embedded measurements when available
    var revisions=[[String]]()
    static let revisionColumns=["Profile","Added","Patches fitted","Fit median ΔE00","Fit worst ΔE00"]
    var monitoringCheck:MonitoringCheck = .pending

    static func setup(_ record:[String:String])->(complete:Bool,partial:String?,summary:String) {
        let keys=["printerModel","paperName","baseMedium","qualitySetting","colorBypass"]
        let missing=PrintJobSnapshot.fields.filter{keys.contains($0.0) && !PrintJobSnapshot.known(record[$0.0])}.map(\.1)
        let values=["printerMake","printerModel","paperManufacturer","paperName","baseMedium","qualitySetting","colorBypass"]
            .compactMap{record[$0]}.filter{PrintJobSnapshot.known($0)}
        let partial=missing.isEmpty || !record.values.contains(where:{PrintJobSnapshot.known($0)}) ? nil:"Missing "+missing.joined(separator:", ")
        let summary=(values+[partial].compactMap{$0}).joined(separator:" · ")
        return (missing.isEmpty,partial,summary.isEmpty ? "Not recorded":summary)
    }

    static func latestCheck(spots:[SpotCheck],readings:[(date:Date?,detail:String)])->String {
        let spot=spots.max{($0.date,$0.id.uuidString)<($1.date,$1.id.uuidString)}
        let reading=readings.max{($0.date ?? .distantPast,$0.detail)<($1.date ?? .distantPast,$1.detail)}
        if let spot,spot.date >= (reading?.date ?? .distantPast) {
            return String(format:"Spot check, %@ · average %.1f ΔE00 · largest %.1f",spot.date.formatted(date:.abbreviated,time:.omitted),spot.mean,spot.largest)
        }
        guard let reading else{return "Not yet checked"}
        let when=reading.date.map{", "+$0.formatted(date:.abbreviated,time:.omitted)} ?? " · date not recorded"
        return "Readings check"+when+" · "+reading.detail
    }

    static func hasBuild(in project:ProfileProject,packages:[(URL,WorkRecord)])->Bool {
        project.revisions.contains{revision in
            guard let package=revision.keptWork,let profile=revision.occurrence else{return false}
            return packages.contains{folder,record in
                let key=profile.uuidString
                guard record.project==project.id,folder.deletingPathExtension().lastPathComponent==package.uuidString,
                      record.fileSources?[key]?.path.isEmpty != false,record.files.contains(where:{$0.id==profile && $0.isProfile}) else{return false}
                return record.candidateFits?[key] != nil || record.buildInputs[key] != nil
            }
        }
    }

    /// Imported measurements can complete the reading step without a recorded print
    static func stages(goal:ProjectGoal,names:[(title:String,about:String)],condition:Bool,target:Bool,printed:Bool,readChart:(complete:Bool,detail:String?),
                       hasSavedCheck:Bool,refined:Bool,revisions:Int,built:Bool=false,monitoring:MonitoringCheck = .pending,setupDetail:String?=nil)->[Stage] {
        let read=readChart.complete || (goal == .monitor && monitoring.isIndependent)
        let part=read ? nil:readChart.detail
        let print:(Bool,String?)=printed ? (true,"Print recorded"):(false,nil)
        let validated=goal == .monitor ? monitoring.isIndependent:hasSavedCheck
        let state:[(done:Bool,fact:String?)]=[(condition,setupDetail),(false,nil),(target,nil),print,(read,part),(built,nil),(validated,nil),(refined,nil),(false,nil),(false,nil),(target,nil)]
        let path:Set<Int>=goal == .create ? [0,2,4,5]:goal == .improve ? [4,7]:[4,6]
        func step(_ index:Int)->Stage {
            let about=goal == .monitor && index==6 ? monitoring.detail:names[index].about
            let fact=goal == .monitor && index==6 ? monitoring.label:state[index].fact
            return Stage(title:index==2 ? "Generate Target":names[index].title,about:about,done:state[index].done,optional:!path.contains(index),fact:fact,stage:index)
        }
        let profile=Stage(title:"Add the profile",about:"Choose an ICC profile. Use Make Current in Project Actions to select the revision to track.",done:revisions>0,optional:false,fact:nil,stage:nil)
        switch goal {
        case .create:return workflowSteps.map(step)
        case .improve:return [profile]+[4,6,7].map(step)
        case .monitor:return [profile]+[3,4,6].map(step)
        }
    }
    var next:Stage? {stages.first{!$0.optional && !$0.done}}
    var progress:String {
        let path=stages.filter{!$0.optional}
        return "\(path.filter(\.done).count) of \(path.count) required steps"
    }
    var caption:String {
        if completed {return "Steps · project complete"}
        if next != nil {return "Steps · "+progress}
        switch goal {
        case .create:return "Steps · profile built"
        case .improve:return "Steps · revised profile built"
        case .monitor:
            if case .independent(let date,_,_)=monitoringCheck,let label=monitoringCheck.label {
                return label+(date.map{" · "+$0.formatted(date:.abbreviated,time:.omitted)} ?? "")
            }
            return "Steps · "+progress
        }
    }
}

final class ProjectOverviewPage:NSObject {
    let view=NSScrollView()
    let actions=NSPopUpButton(frame:.zero,pullsDown:true)
    private let goalChanged:(ProjectGoal)->Void
    private var arrangeSections:(()->Void)?
    private let body=NSStackView(),columns=NSView()
    private var inventory:ProjectInventory?
    private weak var revisionGrid:WorkGrid?
    private weak var historyGrid:WorkGrid?
    private let events:[ProjectOverviewFacts.Event]
    func revealCheck(_ date:Date){
        guard let grid=historyGrid else{return}
        view.window?.layoutIfNeeded()
        grid.scrollToVisible(grid.bounds)
        if let source=events.firstIndex(where:{$0.what=="Readings check" && $0.date==date}) {
            grid.table.selectSourceRow(source)
            grid.window?.makeFirstResponder(grid.table)
        }
    }
    func showRevisionFit(_ fields:[String],at index:Int){
        guard let grid=revisionGrid,grid.rows.indices.contains(index) else{return}
        grid.updateValues(Array(grid.rows[index].prefix(2))+fields,at:index)
        reflow()
    }

    init(_ facts:ProjectOverviewFacts,goalChanged:@escaping (ProjectGoal)->Void,open:@escaping (ProjectOverviewFacts.Stage)->Void){
        self.goalChanged=goalChanged
        events=facts.events
        super.init()
        func caption(_ text:String)->NSTextField {let field=label(text,12,.medium);field.textColor = .secondaryLabelColor;return field}
        func sectionTitle(_ text:String)->NSTextField {
            let field=inspectorHeading(text);field.font = .systemFont(ofSize:15,weight:.semibold);return field
        }
        let title=inspectorHeading(facts.title);title.lineBreakMode = .byTruncatingMiddle;title.toolTip=facts.title
        title.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title1).pointSize,weight:.semibold)
        title.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        actions.addItem(withTitle:"Project Actions");actions.setAccessibilityLabel("Project Actions")
        let header=workStack([title,NSView(),actions])
        let goals=workStack([],vertical:true)
        goals.setAccessibilityRole(.radioGroup);goals.setAccessibilityLabel("Project goal")
        for (index,goal) in ProjectGoal.allCases.enumerated() {
            let choice=NSButton(radioButtonWithTitle:goal.title,target:self,action:#selector(chooseGoal(_:)))
            choice.tag=index;choice.state=facts.goal==goal ? .on:.off
            goals.addArrangedSubview(choice)
        }
        let goalRow=workStack([sectionTitle("Goal"),goals],vertical:true)
        goalRow.spacing=10

        let steps=NSStackView();steps.orientation = .vertical;steps.alignment = .leading;steps.spacing=12
        steps.setAccessibilityRole(.list);steps.setAccessibilityLabel("Project steps")
        for stage in facts.stages {
            let next=stage==facts.next
            let state=next ? "Next step · "+stage.word:stage.word
            let symbol=stage.done ? "checkmark.circle.fill":next ? "circle.inset.filled":stage.fact != nil ? "circle.bottomhalf.filled":"circle"
            let mark=NSImageView(image:NSImage(systemSymbolName:symbol,accessibilityDescription:state)!)
            mark.contentTintColor=stage.done ? .systemGreen:next ? .controlAccentColor:.secondaryLabelColor;mark.toolTip=state
            mark.setContentHuggingPriority(.required,for:.horizontal)
            let link=WorkButton(stage.title){open(stage)}
            if next {
                if stage.stage==nil {link.title+="…"}
                link.bezelColor = .controlAccentColor;link.keyEquivalent="\r"
            }else{
                link.isBordered=false;link.contentTintColor = .linkColor
            }
            link.setAccessibilityLabel(stage.title+", "+state);link.toolTip=stage.about
            let command=workStack([link])
            if next {command.addArrangedSubview(caption("Next step"))}
            else if stage.optional {command.addArrangedSubview(caption("Optional"))}
            let about=NSTextField(wrappingLabelWithString:stage.about);about.font = .preferredFont(forTextStyle:.callout);about.textColor = .secondaryLabelColor
            about.preferredMaxLayoutWidth=296;about.widthAnchor.constraint(lessThanOrEqualToConstant:296).isActive=true
            let words=NSStackView(views:[command,about]);words.orientation = .vertical;words.alignment = .leading;words.spacing=3
            let row=NSStackView(views:[mark,words]);row.alignment = .top;row.spacing=8
            steps.addArrangedSubview(row);row.widthAnchor.constraint(equalTo:steps.widthAnchor).isActive=true
        }
        let progress=sectionTitle(facts.caption)
        progress.maximumNumberOfLines=0;progress.lineBreakMode = .byWordWrapping;progress.preferredMaxLayoutWidth=330
        let left=NSStackView(views:[goalRow,progress])
        left.orientation = .vertical;left.alignment = .leading;left.spacing=8
        left.setCustomSpacing(20,after:goalRow)
        if facts.completed || facts.next==nil {left.addArrangedSubview(caption(facts.progress))}
        left.addArrangedSubview(steps)

        let statusRows=facts.standing.map{name,value in
            let text=NSTextField(wrappingLabelWithString:value);text.font = .systemFont(ofSize:13);text.isSelectable=true
            text.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            return [caption(name=="Readings" ? "Chart readings":name),text]
        }
        let standing=NSGridView(views:statusRows)
        standing.rowSpacing=9;standing.columnSpacing=12
        if let labelWidth=statusRows.map({$0[0].fittingSize.width}).max() {
            standing.column(at:0).width=ceil(labelWidth)
            standing.column(at:0).xPlacement = .leading
            standing.column(at:1).xPlacement = .fill
        }
        let history=WorkGrid(["When","What","Details"],facts.events.map{event in
            [event.date.map{$0.formatted(date:.abbreviated,time:.shortened)} ?? "Not recorded",event.what,event.detail]
        },title:"Project history")
        historyGrid=history
        let empty=label("Nothing recorded yet.",13);empty.textColor = .secondaryLabelColor
        empty.isHidden = !facts.events.isEmpty;history.isHidden=facts.events.isEmpty
        // Each revision may have different fit readings, so these figures cannot rank the profiles
        let revisions=WorkGrid(ProjectOverviewFacts.revisionColumns,facts.revisions,title:"Profile revisions",measureAll:true)
        revisionGrid=revisions
        revisions.valueLineBreakMode = .byTruncatingMiddle
        let revisionsCaption=sectionTitle("Profiles and revisions")
        for (grid,index) in [(history,"0"),(revisions,"1")] {
            if let date=grid.table.tableColumn(withIdentifier:.init(index)) {date.minWidth=date.width}
        }
        if let profile=revisions.table.tableColumn(withIdentifier:.init("0")) {
            profile.minWidth=min(profile.width,176)
        }
        history.fillWidth();revisions.fillWidth()
        revisions.isHidden=facts.revisions.isEmpty;revisionsCaption.isHidden=facts.revisions.isEmpty
        let right=NSStackView(views:[sectionTitle("Where it stands"),standing,revisionsCaption,revisions,sectionTitle("History"),empty,history])
        right.orientation = .vertical;right.alignment = .leading;right.spacing=10;right.setCustomSpacing(20,after:standing);right.setCustomSpacing(20,after:revisions)

        for section in [left,right] {section.translatesAutoresizingMaskIntoConstraints=false;columns.addSubview(section)}
        body.orientation = .vertical;body.alignment = .leading;body.spacing=16
        body.addArrangedSubview(header);body.addArrangedSubview(columns)
        let document=WorkFlippedView(),clip=view.contentView
        view.hasVerticalScroller=true;view.autohidesScrollers=true;view.drawsBackground=false;view.documentView=document
        document.translatesAutoresizingMaskIntoConstraints=false;body.translatesAutoresizingMaskIntoConstraints=false;document.addSubview(body)
        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo:clip.topAnchor),document.leadingAnchor.constraint(equalTo:clip.leadingAnchor),document.widthAnchor.constraint(equalTo:clip.widthAnchor),
            body.leadingAnchor.constraint(equalTo:document.leadingAnchor,constant:20),body.trailingAnchor.constraint(equalTo:document.trailingAnchor,constant:-20),
            body.topAnchor.constraint(equalTo:document.topAnchor,constant:4),body.bottomAnchor.constraint(equalTo:document.bottomAnchor,constant:-12),
            columns.widthAnchor.constraint(equalTo:body.widthAnchor),left.leadingAnchor.constraint(equalTo:columns.leadingAnchor),
            left.widthAnchor.constraint(equalToConstant:330),steps.widthAnchor.constraint(equalTo:left.widthAnchor),
            right.trailingAnchor.constraint(equalTo:columns.trailingAnchor),left.topAnchor.constraint(equalTo:columns.topAnchor),
            history.widthAnchor.constraint(equalTo:right.widthAnchor),revisions.widthAnchor.constraint(equalTo:right.widthAnchor),
            history.heightAnchor.constraint(equalToConstant:history.preferredViewport(maxRows:8).height),
            revisions.heightAnchor.constraint(equalToConstant:revisions.preferredViewport(maxRows:4).height),standing.widthAnchor.constraint(equalTo:right.widthAnchor),
            header.widthAnchor.constraint(equalTo:body.widthAnchor)])
        let wide=[right.topAnchor.constraint(equalTo:columns.topAnchor),right.leadingAnchor.constraint(equalTo:left.trailingAnchor,constant:28),
                  columns.bottomAnchor.constraint(greaterThanOrEqualTo:left.bottomAnchor),columns.bottomAnchor.constraint(greaterThanOrEqualTo:right.bottomAnchor)]
        let narrow=[right.leadingAnchor.constraint(equalTo:columns.leadingAnchor),right.topAnchor.constraint(equalTo:left.bottomAnchor,constant:24),
                    columns.bottomAnchor.constraint(equalTo:right.bottomAnchor)]
        arrangeSections={
            // Each table scrolls independently. Long filenames shouldn’t move the whole status column below the workflow.
            let compact=clip.bounds.width<760
            let requested=compact ? narrow:wide
            guard !requested[0].isActive else{return}
            NSLayoutConstraint.deactivate(compact ? wide:narrow)
            NSLayoutConstraint.activate(requested)
        }
        clip.postsFrameChangedNotifications=true
        NotificationCenter.default.addObserver(self,selector:#selector(reflow),name:NSView.frameDidChangeNotification,object:clip)
        reflow()
    }
    func installInventory(_ rows:[ProjectInventoryItem],open:@escaping (String)->Void,reuse:@escaping (String)->Void,
                          confirm:@escaping (String)->Void = {_ in},external:@escaping (String)->Void = {_ in},
                          emptyAction:((ProjectInventoryItem.Kind)->NSButton?)?=nil) {
        let browser=ProjectInventory(rows,open:open,reuse:reuse,confirm:confirm,external:external)
        browser.emptyAction=emptyAction
        inventory=browser
        body.insertArrangedSubview(browser.navigation,at:1)
        browser.present={[weak self] section in
            guard let self else{return}
            let page=section ?? columns
            if let old=body.arrangedSubviews.last,old !== page {
                old.removeFromSuperview()
                body.addArrangedSubview(page)
                page.widthAnchor.constraint(equalTo:body.widthAnchor).isActive=true
                view.contentView.scroll(to:.zero)
                view.reflectScrolledClipView(view.contentView)
            }
        }
        reflow()
    }

    func showItem(_ id:String) {inventory?.showItem(id)}
    @objc private func reflow(){
        arrangeSections?()
        inventory?.sizeNavigation(to:view.contentView.bounds.width-40)
    }
    @objc private func chooseGoal(_ sender:NSButton){goalChanged(ProjectGoal.allCases[sender.tag])}
}
