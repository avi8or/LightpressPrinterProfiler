import AppKit

/// One revision covers a whole export folder. Its index survives relocation and distinguishes duplicate TI2 files.
struct TargetGroup:Codable,Equatable {
    let id:UUID
    let name:String
    var revisions:[Int:Int]
    var next:Int

    init(_ name:String,index:Int) {
        id=UUID();self.name=name;revisions=[index:1];next=2
    }
    static func unusedName(_ name:String,in groups:[Self])->String {
        var title=name,n=1
        while groups.contains(where:{$0.name.localizedCaseInsensitiveCompare(title) == .orderedSame}) {
            n+=1;title=name+" "+String(n)
        }
        return title
    }
}

extension ProfileProject {
    // Legacy groups remain temporary until an explicit grouping or revision choice
    var availableTargetGroups:[TargetGroup] {
        var groups=targetGroups ?? []
        let known=Set(groups.flatMap{$0.revisions.keys})
        for i in targets.indices where !known.contains(i) {
            groups.append(TargetGroup(TargetGroup.unusedName(targets[i].lastPathComponent,in:groups),index:i))
        }
        return groups.sorted{($0.revisions.keys.max() ?? -1)>($1.revisions.keys.max() ?? -1)}
    }
    mutating func groupTarget(_ index:Int,with destination:UUID?,name:String) {
        var groups=targetGroups ?? []
        let old=groups.firstIndex{$0.revisions[index] != nil}
        if let old {groups[old].revisions[index]=nil}
        groups.removeAll{$0.revisions.isEmpty}
        let id:UUID
        if let destination,let i=groups.firstIndex(where:{$0.id==destination}) {
            groups[i].revisions[index]=groups[i].next
            groups[i].next+=1
            id=destination
        }else{
            let group=TargetGroup(TargetGroup.unusedName(name,in:groups),index:index)
            groups.append(group);id=group.id
        }
        if let revisingTarget,!groups.contains(where:{$0.id==revisingTarget}) {self.revisingTarget=id}
        targetGroups=groups
    }
    mutating func removeTargetFolders(_ removed:Set<URL>) {
        let keep=targets.indices.filter{!removed.contains(targets[$0].standardizedFileURL)}
        guard keep.count != targets.count else{return}
        let positions=Dictionary(uniqueKeysWithValues:keep.enumerated().map{($1,$0)})
        func remap(_ ref:GeneratedReference?)->GeneratedReference? {
            guard var ref,let index=positions[ref.folderIndex] else{return nil}
            ref.folderIndex=index
            return ref
        }
        let origins=targets.indices.map(generatedSlot(at:))
        func removedID(_ ref:GeneratedReference?,_ digest:String?)->UUID? {
            guard let ref,let digest,origins.indices.contains(ref.folderIndex),positions[ref.folderIndex]==nil else{return nil}
            return origins[ref.folderIndex].occurrence(ref.filename,digest:digest)
        }
        if let id=removedID(activeGeneratedReference,activeTarget){activeChartID=id}
        activeGeneratedReference=remap(activeGeneratedReference)
        if var inputs=toolInputs {
            for (stage,choice) in inputs {
                if let id=removedID(choice.generatedReference,choice.chart){inputs[stage]?.chartID=id}
                inputs[stage]?.generatedReference=remap(choice.generatedReference)
            }
            toolInputs=inputs
        }
        generatedSlots=GeneratedSlots(keep.map{origins[$0]})
        targets=keep.map{targets[$0]}
        if var groups=targetGroups {
            for i in groups.indices {
                var revisions=[Int:Int]()
                for (index,n) in groups[i].revisions {
                    if let remaining=positions[index] {revisions[remaining]=n}
                }
                groups[i].revisions=revisions
            }
            groups.removeAll{$0.revisions.isEmpty}
            if !groups.contains(where:{$0.id==revisingTarget}) {revisingTarget=nil}
            targetGroups=groups.isEmpty ? nil:groups
        }
    }
    mutating func carryTargetGroups(from source:ProfileProject,offset:Int) {
        if !source.targets.isEmpty {
            let prior=(0..<offset).map(generatedSlot(at:))
            generatedSlots=GeneratedSlots(prior+source.targets.indices.map(source.generatedSlot(at:)))
        }
        guard let incoming=source.targetGroups else{return}
        var groups=targetGroups ?? []
        for group in incoming {
            guard let index=group.revisions.keys.first else{continue}
            var copy=TargetGroup(TargetGroup.unusedName(group.name,in:groups),index:offset+index)
            copy.revisions=Dictionary(uniqueKeysWithValues:group.revisions.map{(offset+$0.key,$0.value)})
            copy.next=group.next;groups.append(copy)
        }
        targetGroups=groups
    }
}

final class TargetGroupingChoice:NSStackView {
    private let fresh=NSButton(radioButtonWithTitle:"New target",target:nil,action:nil)
    private let revision=NSButton(radioButtonWithTitle:"Revision",target:nil,action:nil)
    private let picker=LivePopUpButton()
    private let inline:Bool
    let groups:[TargetGroup]
    var changed:((TargetGroup?)->Void)?
    var destination:TargetGroup? {
        guard revision.state == .on,groups.indices.contains(picker.indexOfSelectedItem) else{return nil}
        return groups[picker.indexOfSelectedItem]
    }
    init(groups:[TargetGroup],selected:UUID?,inline:Bool=false) {
        self.groups=groups
        self.inline=inline
        super.init(frame:.zero)
        orientation = .vertical;alignment = .leading;spacing=8
        let index=groups.firstIndex{$0.id==selected}
        revision.isEnabled = !groups.isEmpty
        revision.state=index==nil ? .off:.on;fresh.state=index==nil ? .on:.off
        for radio in [fresh,revision] {radio.target=self;radio.action=#selector(change)}
        let modes=workStack([fresh,revision])
        modes.setAccessibilityRole(.radioGroup);modes.setAccessibilityLabel("Target grouping")
        addArrangedSubview(modes)
        if groups.isEmpty {
            revision.toolTip="Save a target before creating a revision."
        }else{
            picker.addItems(withTitles:groups.map{"\($0.name) · revision \($0.next)"})
            picker.selectItem(at:index ?? 0);picker.setAccessibilityLabel("Revision of")
            picker.cell?.lineBreakMode = .byTruncatingMiddle
            picker.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            picker.changed={[weak self] in self?.change()}
            let title=label("Revision of")
            title.widthAnchor.constraint(equalToConstant:ceil(label("Target name").intrinsicContentSize.width)).isActive=true
            let row=workStack([title,picker])
            addArrangedSubview(row);row.widthAnchor.constraint(equalTo:widthAnchor).isActive=true
            picker.trailingAnchor.constraint(equalTo:row.trailingAnchor).isActive=true
            picker.setContentHuggingPriority(.defaultLow,for:.horizontal)
        }
        change()
    }
    required init?(coder:NSCoder){fatalError()}
    @objc private func change() {
        picker.isEnabled=destination != nil
        // Keep space for the revision picker when the sheet opens in New target mode
        if inline {picker.superview?.isHidden=destination==nil}
        picker.toolTip=picker.titleOfSelectedItem
        changed?(destination)
    }

    static func regroup(_ folder:URL,current:TargetGroup,others:[TargetGroup],in window:NSWindow,apply:@escaping(UUID?,String)->Void) {
        let alert=NSAlert()
        alert.messageText="Change target grouping"
        alert.informativeText="Only “"+folder.lastPathComponent+"” moves. Its files, print records and measurements stay the same."
        let confirm=alert.addButton(withTitle:"Save Grouping")
        alert.addButton(withTitle:"Cancel").keyEquivalent="\u{1b}"
        let picker=TargetGroupingChoice(groups:others,selected:current.revisions.count==1 ? others.first?.id:nil)
        let name=LiveTextField(string:TargetGroup.unusedName(folder.lastPathComponent,in:others+[current]))
        name.setAccessibilityLabel("New target name")
        let row=workStack([label("Target name"),name]),form=workStack([picker,row],vertical:true)
        form.spacing=12
        for view in [picker,row] {view.widthAnchor.constraint(equalTo:form.widthAnchor).isActive=true}
        let title={name.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)}
        let gate=formGate(form,confirm:confirm,watching:[name]){
            guard picker.destination==nil else{return nil}
            do{try TargetDestination.validateName(title())}catch{return error.localizedDescription}
            let used=current.revisions.count>1 ? others+[current]:others
            return TargetGroup.unusedName(title(),in:used)==title() ? nil:"This target name is already in use."
        }
        picker.changed={destination in name.isEnabled=destination==nil;gate.refresh()}
        name.isEnabled=picker.destination==nil
        alert.fitAccessory(gate.view,relativeTo:window,preferredWidth:380)
        alert.beginSheetModal(for:window){answer in
            if answer == .alertFirstButtonReturn {apply(picker.destination?.id,title())}
        }
    }
}
