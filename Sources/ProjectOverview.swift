import AppKit

/// What a project's overview shows. Gathered by the workspace, which knows where a project keeps its files.
struct ProjectOverviewFacts {
    struct Event {let date:Date?,what:String,detail:String}
    enum MonitoringCheck:Equatable {
        case pending,fitReviewed,independent(Date?)

        mutating func include(_ check:SavedCheck,saved date:Date?) {
            guard check.count>0 else{return}
            // Older packages may have only the single population's relationship label.
            let independent=check.populations?.contains{$0.count>0 && $0.population.isFreshCheck}
                ?? [PatchPopulation.fresh.label,PatchPopulation.familiar.label].contains(check.relationshipLabel)
            if independent {
                if case .independent(let previous?)=self,previous >= (date ?? .distantPast) {return}
                self = .independent(date)
            }else if self == .pending,check.relationshipLabel==PatchPopulation.fit.label {
                self = .fitReviewed
            }
        }
        var isIndependent:Bool {if case .independent=self {return true};return false}
        var detail:String {
            switch self {
            case .pending:return "An independent check compares this revision with readings from a separate print run under the same print and measurement conditions."
            case .fitReviewed:return "Build fit reviewed. This revision is still awaiting an independent check on a separate print run under the same conditions."
            case .independent:return "This revision has an independent check from a separate print run under the same print and measurement conditions."
            }
        }
    }
    /// One row of the project's steps. An optional step is one a profile of this goal does not need: it is never
    /// marked unfinished. `fact` qualifies the mark, such as how much of a chart is read. `stage` is nil for adding
    /// the profile the project is about.
    struct Stage:Equatable {
        let title:String,about:String,done:Bool,optional:Bool,fact:String?,stage:Int?
        /// The mark's words, for its tooltip and VoiceOver.
        var word:String {
            if optional {return done ? "Optional · done":"Optional"}
            if done {return fact.map{"Done · "+$0} ?? "Done"}
            return fact.map{"Partly done · "+$0} ?? "Not done"
        }
    }
    var title:String,goal:ProjectGoal,completed:Bool
    /// Label and value pairs: the print condition, the current profile, the readings and the latest check.
    var standing:[(String,String)]
    var stages:[Stage]
    var events:[Event]
    /// One row for each profile revision, oldest first: its name, when it was added, how many patches its fit
    /// used, and the fit's median and worst ΔE00, each where the profile stores the measurements to know it.
    var revisions=[[String]]()
    static let revisionColumns=["Revision","Added","Patches fitted","Fit median ΔE00","Fit worst ΔE00"]
    var monitoringCheck:MonitoringCheck = .pending

    /// The steps a project of this kind goes through, in order, each marked with whether the project holds what the
    /// step makes. The list states facts only: which step to take, and whether to take one, is the user's decision.
    /// `readChart` is about characterization charts read by an instrument: whether one is read in full, and else how
    /// much of one is. Imported readings can exist without a recorded print job.
    static func stages(goal:ProjectGoal,names:[(title:String,about:String)],condition:Bool,target:Bool,printed:Bool,readChart:(complete:Bool,detail:String?),
                       hasSavedCheck:Bool,refined:Bool,revisions:Int,monitoring:MonitoringCheck = .pending)->[Stage] {
        let read=readChart.complete || (goal == .monitor && monitoring.isIndependent)
        let part=read ? nil:readChart.detail
        let print:(Bool,String?)=printed ? (true,"Print recorded"):(false,nil)
        // Design patches makes nothing the project keeps apart from the target, so it is never marked done.
        let validated=goal == .monitor ? monitoring.isIndependent:hasSavedCheck
        let state:[(done:Bool,fact:String?)]=[(condition,nil),(false,nil),(target,nil),print,(read,part),(revisions>0,nil),(validated,nil),(refined,nil),(false,nil),(false,nil),(target,nil)]
        let path:Set<Int>=goal == .create ? [0,2,generateStage,4,5]:goal == .improve ? [4,7]:[4,6]
        func step(_ index:Int)->Stage {
            let about=goal == .monitor && index==6 ? monitoring.detail:names[index].about
            return Stage(title:names[index].title,about:about,done:state[index].done,optional:!path.contains(index),fact:state[index].fact,stage:index)
        }
        let profile=Stage(title:"Add the profile",about:"The selected ICC profile becomes the project’s first revision.",done:revisions>0,optional:false,fact:nil,stage:nil)
        switch goal {
        case .create:return guidedStages.map(step)
        case .improve:return [profile]+[4,6,7].map(step)
        case .monitor:return [profile]+[3,4,6].map(step)
        }
    }
    /// The heading over the steps: how many of the steps a profile needs are done, or what the project has made
    /// once they all are.
    var caption:String {
        if completed {return "Steps · project marked completed"}
        let path=stages.filter{!$0.optional},done=path.filter(\.done).count
        guard done==path.count else{return "Steps · \(done) of \(path.count) toward "+(goal == .create ? "a profile":goal == .improve ? "an improved profile":"a check")}
        switch goal {
        case .create:return "Steps · profile built"
        case .improve:return "Steps · improved profile built"
        case .monitor:
            if case .independent(let date?)=monitoringCheck {return "Steps · independent check saved "+date.formatted(date:.abbreviated,time:.omitted)}
            return "Steps · independent check saved"
        }
    }
}

/// A project's first page: what it is for, its steps and which are done, where it stands, and everything done so far.
final class ProjectOverviewPage:NSObject {
    let view=NSScrollView()
    private let goals=NSPopUpButton()
    private let goalChanged:(ProjectGoal)->Void
    private var arrangeSections:(()->Void)?

    init(_ facts:ProjectOverviewFacts,goalChanged:@escaping (ProjectGoal)->Void,open:@escaping (ProjectOverviewFacts.Stage)->Void){
        self.goalChanged=goalChanged
        super.init()
        func caption(_ text:String)->NSTextField {let field=label(text,12,.medium);field.textColor = .secondaryLabelColor;return field}
        let title=label(facts.title,22,.semibold);title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        for goal in ProjectGoal.allCases {goals.addItem(withTitle:goal.title)}
        goals.selectItem(at:ProjectGoal.allCases.firstIndex(of:facts.goal) ?? 0)
        goals.target=self;goals.action=#selector(chooseGoal);goals.setAccessibilityLabel("Project goal")
        let goalRow=NSStackView(views:[caption("Goal"),goals]);goalRow.spacing=8

        // The steps for this goal, in order. Each row opens its tool and says what the step is for; none is singled out.
        let steps=NSStackView();steps.orientation = .vertical;steps.alignment = .leading;steps.spacing=9
        steps.setAccessibilityRole(.list);steps.setAccessibilityLabel("Project steps")
        for stage in facts.stages {
            let state=stage.word
            let symbol=stage.optional ? (stage.done ? "checkmark.circle":"circle.dashed"):stage.done ? "checkmark.circle.fill":stage.fact != nil ? "circle.bottomhalf.filled":"circle"
            let mark=NSImageView(image:NSImage(systemSymbolName:symbol,accessibilityDescription:state)!)
            mark.contentTintColor=stage.done ? .systemGreen:stage.optional ? .tertiaryLabelColor:.secondaryLabelColor;mark.toolTip=state
            mark.setContentHuggingPriority(.required,for:.horizontal)
            let link=WorkButton(stage.title){open(stage)}
            link.isBordered=false;link.contentTintColor = .linkColor;link.font = .systemFont(ofSize:13,weight:.medium)
            link.setAccessibilityLabel(stage.title+", "+state);link.toolTip=stage.about
            let about=NSTextField(wrappingLabelWithString:stage.about);about.font = .systemFont(ofSize:11);about.textColor = .secondaryLabelColor
            about.preferredMaxLayoutWidth=296;about.widthAnchor.constraint(lessThanOrEqualToConstant:296).isActive=true
            let words=NSStackView(views:[link,about]);words.orientation = .vertical;words.alignment = .leading;words.spacing=0
            let row=NSStackView(views:[mark,words]);row.alignment = .top;row.spacing=8
            steps.addArrangedSubview(row);row.widthAnchor.constraint(equalTo:steps.widthAnchor).isActive=true
        }
        // What the dashed mark means, and nothing about whether to take the step.
        let footnote=NSTextField(wrappingLabelWithString:"◌ marks an optional step for this project goal.")
        footnote.font = .systemFont(ofSize:11);footnote.preferredMaxLayoutWidth=330;footnote.textColor = .secondaryLabelColor;footnote.isHidden = !facts.stages.contains(where:\.optional)
        let left=NSStackView(views:[caption(facts.caption),steps,footnote])
        left.orientation = .vertical;left.alignment = .leading;left.spacing=8

        let statusRows=facts.standing.map{name,value in
            let text=NSTextField(wrappingLabelWithString:value);text.font = .systemFont(ofSize:13);text.isSelectable=true
            text.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            return [caption(name),text]
        }
        let standing=NSGridView(views:statusRows)
        standing.rowSpacing=6;standing.columnSpacing=12
        if let labelWidth=statusRows.map({$0[0].fittingSize.width}).max() {
            standing.column(at:0).width=ceil(labelWidth)
            standing.column(at:0).xPlacement = .leading
            standing.column(at:1).xPlacement = .fill
        }
        let history=WorkGrid(["When","What","Details"],facts.events.map{event in
            [event.date.map{$0.formatted(date:.abbreviated,time:.shortened)} ?? "Not recorded",event.what,event.detail]
        },title:"Project history")
        let empty=label("Nothing recorded yet.",13);empty.textColor = .secondaryLabelColor
        empty.isHidden = !facts.events.isEmpty;history.isHidden=facts.events.isEmpty
        // The revisions' own figures, side by side. Nothing is said of which is nearer its measurements.
        let revisions=WorkGrid(ProjectOverviewFacts.revisionColumns,facts.revisions,title:"Profile revisions")
        let revisionsCaption=caption("Revisions")
        history.fillWidth();revisions.fillWidth()
        revisions.isHidden=facts.revisions.isEmpty;revisionsCaption.isHidden=facts.revisions.isEmpty
        let right=NSStackView(views:[caption("Where it stands"),standing,revisionsCaption,revisions,caption("History"),empty,history])
        right.orientation = .vertical;right.alignment = .leading;right.spacing=8;right.setCustomSpacing(16,after:standing);right.setCustomSpacing(16,after:revisions)

        let columns=NSView()
        for section in [left,right] {section.translatesAutoresizingMaskIntoConstraints=false;columns.addSubview(section)}
        let body=NSStackView(views:[title,goalRow,columns])
        body.orientation = .vertical;body.alignment = .leading;body.spacing=14;body.setCustomSpacing(4,after:title)
        let document=WorkFlippedView(),clip=view.contentView
        view.hasVerticalScroller=true;view.autohidesScrollers=true;view.drawsBackground=false;view.documentView=document
        document.translatesAutoresizingMaskIntoConstraints=false;body.translatesAutoresizingMaskIntoConstraints=false;document.addSubview(body)
        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo:clip.topAnchor),document.leadingAnchor.constraint(equalTo:clip.leadingAnchor),document.widthAnchor.constraint(equalTo:clip.widthAnchor),
            body.leadingAnchor.constraint(equalTo:document.leadingAnchor,constant:20),body.trailingAnchor.constraint(equalTo:document.trailingAnchor,constant:-20),
            body.topAnchor.constraint(equalTo:document.topAnchor,constant:4),body.bottomAnchor.constraint(equalTo:document.bottomAnchor,constant:-12),
            columns.widthAnchor.constraint(equalTo:body.widthAnchor),left.leadingAnchor.constraint(equalTo:columns.leadingAnchor),
            left.widthAnchor.constraint(equalToConstant:330),steps.widthAnchor.constraint(equalTo:left.widthAnchor),
            right.trailingAnchor.constraint(equalTo:columns.trailingAnchor),right.topAnchor.constraint(equalTo:columns.topAnchor),
            history.widthAnchor.constraint(equalTo:right.widthAnchor),revisions.widthAnchor.constraint(equalTo:right.widthAnchor),
            history.heightAnchor.constraint(equalToConstant:history.preferredViewport(maxRows:8).height),
            revisions.heightAnchor.constraint(equalToConstant:revisions.preferredViewport(maxRows:4).height),standing.widthAnchor.constraint(equalTo:right.widthAnchor),
            title.widthAnchor.constraint(lessThanOrEqualTo:body.widthAnchor)])
        let wide=[left.topAnchor.constraint(equalTo:columns.topAnchor),right.leadingAnchor.constraint(equalTo:left.trailingAnchor,constant:28),
                  columns.bottomAnchor.constraint(greaterThanOrEqualTo:left.bottomAnchor),columns.bottomAnchor.constraint(greaterThanOrEqualTo:right.bottomAnchor)]
        let narrow=[right.leadingAnchor.constraint(equalTo:columns.leadingAnchor),left.topAnchor.constraint(equalTo:right.bottomAnchor,constant:24),
                    columns.bottomAnchor.constraint(equalTo:left.bottomAnchor)]
        arrangeSections={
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
    @objc private func reflow(){arrangeSections?()}
    @objc private func chooseGoal(){goalChanged(ProjectGoal.allCases[goals.indexOfSelectedItem])}
}
