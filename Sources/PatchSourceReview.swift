import AppKit

struct PatchPaper {
    let pages:Int,rollMM:Double?
    func description(comparedTo current:Self?=nil)->String {
        var text=pages.formatted()+(rollMM==nil ? (pages==1 ? " sheet":" sheets"):(pages==1 ? " cut":" cuts"))
        if let rollMM {text+=String(format:" · %.2f ft",rollMM/304.8)}
        guard let current else{return text}
        let diff=pages-current.pages
        if let rollMM,let previous=current.rollMM {
            let delta=rollMM-previous
            if diff != 0 {text+=String(format:" · %+d",diff)+(abs(diff)==1 ? " cut":" cuts")}
            if abs(delta)>0.000001 {return text+String(format:" · %+.2f ft",delta/304.8)}
        }else if diff != 0 {return text+String(format:" (%+d)",diff)}
        return text+" · No extra paper"
    }
}

struct PatchBasisChange {
    let message:String,increasesAllowance:Bool
}

extension PreparedPatchLayout {
    func changeCounts(from previous:PreparedPatchLayout)->(generated:Int,checks:Int,repeats:Int) {
        func changed(_ old:[[Double]],_ current:[[Double]])->Int {
            var frequencies=Dictionary(grouping:old,by:{$0}).mapValues(\.count)
            var matches=0
            for color in current where frequencies[color,default:0]>0 {
                frequencies[color,default:0]-=1;matches+=1
            }
            return max(old.count,current.count)-matches
        }
        let generated=changed(previous.generatedRows.map(\.rgb),generatedRows.map(\.rgb))
        let checks=changed(previous.outputRows.filter{$0.purpose == .holdout}.map(\.rgb),outputRows.filter{$0.purpose == .holdout}.map(\.rgb))
        let previousIDs=previous.outputRows.filter{$0.role.hasPrefix("repeat of ")}.map(\.id)
        let ids=Set(outputRows.filter{$0.role.hasPrefix("repeat of ")}.map(\.id))
        let moved=max(previousIDs.count,ids.count)-ids.intersection(previousIDs).count
        return (generated,checks,moved)
    }
    func changes(from previous:PreparedPatchLayout)->String {
        let change=changeCounts(from:previous)
        return "\nChanges · \(change.generated) generated colors, \(change.checks) checks, \(change.repeats) repeat assignments"
    }
}

final class PatchSourceReview:NSObject {
    weak var journal:TaskJournal?
    private let panel=NSPanel(contentRect:.zero,styleMask:[.titled],backing:.buffered,defer:false)
    private let current=label("",13,.medium),status=label("Checking paper use…",12)
    private let confirm=NSButton(),allowance=NSButton()
    private var choices=[NSButton](),details=[NSTextField](),changes=[Int:PatchBasisChange]()
    private var available=IndexSet()
    private var selected:Int?
    private var confirmed:Int?
    private var summary="",diagnosticCount:Int?
    private let width:CGFloat=604
    var onClose:((Bool)->Void)?
    static func manualDiagnostic(_ items:[PatchSource],from preset:TargetPreset)->TargetPreset? {
        guard !items.isEmpty,items.allSatisfy({$0.kind == .custom}) else{return nil}
        let list=PatchSources(items:items,generated:[],diagnostic:true)
        let mix=PatchRecipes().replacingSources(list)
        var fields=preset.fields,menus=preset.menus
        fields["total"]=String(list.count);menus["autoReserve"]=0;menus["basis"]=0;menus["source"]=1
        return TargetPreset(fields:fields,menus:menus,rulerSpan:preset.rulerSpan,manualSpan:preset.manualSpan,
                            calibration:preset.calibration,plannerTotal:list.count,validation:0,repeats:0,boundary:0,gray:0,
                            recipes:mix,calibrationIdentity:preset.calibrationIdentity)
    }
    static func options(delta:Int,total:Int,diagnostic:Int?=nil)->[String] {
        let count=abs(delta).formatted(),limit=total.formatted()
        let patches=abs(delta)==1 ? "patch":"patches"
        let sweep=diagnostic.map{["Manual diagnostic · \($0.formatted()) device values only, excluded from fitting"]} ?? []
        if delta>0 {
            return ["Add \(count) \(patches)","Replace \(count) generated \(patches) and keep the total at \(limit)"]+sweep
        }
        if delta<0 {
            return ["Remove \(count) \(patches) and rebalance reserves","Regenerate and keep the total at \(limit)"]+sweep
        }
        return ["Keep the generated colors","Recalculate the generated colors"]+sweep
    }
    func open(in window:NSWindow,title:String,action:String,options:[String],diagnosticCount:Int?,edit:(()->Void)?,roleWarnings:[String]=[],apply:@escaping(Int)->Void) {
        panel.title=action
        self.diagnosticCount=diagnosticCount
        let name=inspectorHeading(title)
        name.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title2).pointSize,weight:.semibold)
        current.textColor = .secondaryLabelColor
        name.lineBreakMode = .byTruncatingMiddle;name.toolTip=title
        var views:[NSView]=[name,current]
        for text in roleWarnings {
            let warning=NSTextField(wrappingLabelWithString:text)
            warning.preferredMaxLayoutWidth=width;warning.font = .preferredFont(forTextStyle:.callout)
            views.append(warning)
        }
        for (i,text) in options.enumerated() {
            let choice=NSButton(radioButtonWithTitle:text,target:self,action:#selector(choose(_:)))
            choice.tag=i;choice.state = .off;choice.isEnabled=false
            choice.font = .systemFont(ofSize:13,weight:.medium)
            let detail=NSTextField(wrappingLabelWithString:"")
            detail.preferredMaxLayoutWidth=width-20;detail.font = .monospacedDigitSystemFont(ofSize:12,weight:.regular)
            choices.append(choice);details.append(detail)
            // AppKit groups radio buttons that share a superview and action
            let inset=workStack([detail]);inset.edgeInsets.left=20
            detail.widthAnchor.constraint(equalToConstant:width-20).isActive=true
            views += [choice,inset]
        }
        status.textColor = .secondaryLabelColor;status.cell?.wraps=true;status.maximumNumberOfLines=3
        allowance.title="Change allowance…";allowance.bezelStyle = .rounded;allowance.target=self
        allowance.action=#selector(changeBasis)
        confirm.bezelStyle = .rounded;confirm.title=action;confirm.target=self;confirm.action=#selector(accept)
        confirm.isEnabled=false;confirm.keyEquivalent="\r";confirm.bezelColor = .controlAccentColor
        let dismiss=WorkButton("Cancel"){[weak self] in self?.close(.cancel)}
        dismiss.keyEquivalent="\u{1b}"
        let log=WorkButton("Task Log…"){[weak self] in TaskConsole.shared.show(self?.journal)}
        log.isBordered=false;log.contentTintColor = .linkColor
        var actions:[NSView]=[log,allowance,NSView()]
        if edit != nil {actions.append(WorkButton("Edit Source…"){[weak self] in self?.close(.continue)})}
        let bar=workStack(actions+[dismiss,confirm])
        bar.detachesHiddenViews=true;allowance.isHidden=true
        let divider=NSBox();divider.boxType = .separator
        views += [status,divider,bar]
        let form=workStack(views,vertical:true);form.spacing=16;form.edgeInsets = .init(top:16,left:20,bottom:16,right:20)
        form.setCustomSpacing(4,after:name);form.setCustomSpacing(10,after:status);form.setCustomSpacing(12,after:divider)
        for choice in choices {form.setCustomSpacing(4,after:choice)}
        for view in views {view.widthAnchor.constraint(equalToConstant:width).isActive=true}
        panel.contentView=form;panel.setContentSize(form.fittingSize);panel.defaultButtonCell=confirm.cell as? NSButtonCell
        window.beginSheet(panel){[self] result in
            onClose?(result == .OK);onClose=nil
            if result == .OK,let selected {apply(selected)}
            if result == .continue {edit?()}
        }
    }
    func display(current text:String,message:String) {
        current.stringValue=text;summary=message;status.stringValue=message
        panel.setContentSize(panel.contentView!.fittingSize)
    }
    func display(_ index:Int,budget:PatchBudget,paper:String,duplicates:Int,delta:(generated:Int,checks:Int,repeats:Int)?,change:PatchBasisChange?) {
        let diagnostic=budget.diagnostics==budget.total
        var outcome="\(budget.total.formatted()) total · "+paper
        if diagnostic {outcome+=" · Excluded from profile building"}
        else if let delta {outcome+=" · \(delta.generated.formatted()) generated "+(delta.generated==1 ? "color":"colors")+" changed"}
        let checks=budget.validation+budget.fixedChecks,controls=budget.repeats+budget.fixedControls
        var reserves="\(checks.formatted()) validation checks · \(controls.formatted()) repeats"
        if let delta {
            reserves+=" · \(delta.checks.formatted()) "+(delta.checks==1 ? "check":"checks")+" changed"
            reserves+=" · \(delta.repeats.formatted()) repeat "+(delta.repeats==1 ? "assignment":"assignments")+" changed"
        }
        var counts="\(budget.generated.formatted()) generated · \(budget.addedBuild.formatted()) from sources"
        if budget.diagnostics>0 {counts+=" · \(budget.fitting.formatted()) build · \(budget.diagnostics.formatted()) diagnostic"}
        counts+=" · \(duplicates.formatted()) duplicate RGB "+(duplicates==1 ? "value":"values")
        let detail=NSMutableAttributedString(string:outcome,attributes:[.font:NSFont.monospacedDigitSystemFont(ofSize:13,weight:.semibold)])
        detail.append(NSAttributedString(string:"\n"+reserves,attributes:[.font:NSFont.monospacedDigitSystemFont(ofSize:12,weight:.regular),.foregroundColor:NSColor.secondaryLabelColor]))
        detail.append(NSAttributedString(string:"\n"+counts,attributes:[.font:NSFont.preferredFont(forTextStyle:.callout),.foregroundColor:NSColor.secondaryLabelColor]))
        if let change {detail.append(NSAttributedString(string:"\n"+change.message,attributes:[.font:NSFont.systemFont(ofSize:12,weight:.medium)]))}
        display(index,text:detail.string,valid:true,change:change,detail:detail)
    }
    func display(_ index:Int,text:String,valid:Bool,change:PatchBasisChange?=nil,detail:NSAttributedString?=nil) {
        let field=details[index]
        if let detail {field.attributedStringValue=detail}
        else{field.stringValue=text;field.textColor = .secondaryLabelColor}
        if valid {available.insert(index)}
        choices[index].setAccessibilityHelp(text)
        // The last index signals completion because reviewSources delivers failures in order too
        if index==choices.count-1 {
            for i in available {choices[i].isEnabled=true}
        }
        changes[index]=change
        panel.setContentSize(panel.contentView!.fittingSize)
        NSAccessibility.post(element:field,notification:.valueChanged)
    }
    @objc private func choose(_ button:NSButton) {
        selected=button.tag
        for choice in choices {choice.state=choice===button ? .on:.off}
        if let count=diagnosticCount,button.tag==2 {
            confirm.title="Use Diagnostic Only"
            status.stringValue=count==1 ? "Only the custom patch will print. This draft can’t build a profile.":
                "Only the \(count.formatted()) custom patches will print. This draft can’t build a profile."
        }else{confirm.title=panel.title;status.stringValue=summary}
        allowance.isHidden=changes[button.tag]==nil || confirmed==button.tag
        allowance.title=changes[button.tag]?.increasesAllowance==true ? "Change allowance…":"Change basis…"
        confirm.isEnabled=allowance.isHidden
        allowance.bezelColor = .controlAccentColor
        if !allowance.isHidden {
            status.stringValue=changes[button.tag]?.increasesAllowance==true ? "Confirm the new paper allowance to continue.":"Confirm the new patch count to continue."
        }
        panel.setContentSize(panel.contentView!.fittingSize)
        NSAccessibility.post(element:status,notification:.valueChanged)
    }
    @objc private func changeBasis(){
        guard let selected,let change=changes[selected] else{return}
        let alert=NSAlert();alert.messageText="Use this patch count?";alert.informativeText=change.message
        alert.addButton(withTitle:"Use Patch Count");alert.addButton(withTitle:"Cancel")
        alert.beginSheetModal(for:panel){[weak self] response in
            guard let self,response == .alertFirstButtonReturn else{return}
            confirmed=selected;self.choose(choices[selected])
        }
    }
    @objc private func accept(){if confirm.isEnabled {close(.OK)}}
    private func close(_ response:NSApplication.ModalResponse){panel.sheetParent?.endSheet(panel,returnCode:response)}
}
