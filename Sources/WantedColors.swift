import AppKit

/// Wanted Lab values assume D50 and the 2° observer
struct WantedColor:Codable,Equatable {
    let name:String,lab:Lab
    var condition:String?
    var suppliedByArtist:Bool?
    init(name:String,lab:Lab,condition:String?=nil,suppliedByArtist:Bool?=nil) {self.name=name;self.lab=lab;self.condition=condition;self.suppliedByArtist=suppliedByArtist}
    static let referenceRequired="Use Lab values for D50 and the 2° observer. Convert values from another reference before entering them here."
    var compatible:Bool {
        // This condition names the instrument's filter, while a reading's Lab stays D50
        if suppliedByArtist != true,condition==SpotOptions.d65Filter {return true}
        let incompatible=#"\bD\s*(?!50\b)\d{2,3}\b|\b10\s*(°|deg|degree)|\billuminant\s+(A|B|C|E|F\d+)\b"#
        return condition?.range(of:incompatible,options:[.regularExpression,.caseInsensitive])==nil
    }
    init(name:String,l:String,a:String,b:String,condition:String?=nil)throws {
        func number(_ text:String,_ axis:String,_ range:ClosedRange<Double>)throws->Double {
            // Lab values here are too small for a thousands separator, so accept a decimal comma
            let typed=text.trimmingCharacters(in:.whitespaces).replacingOccurrences(of:"−",with:"-")
            let plain=typed.filter{$0==","}.count==1 && !typed.contains(".") ? typed.replacingOccurrences(of:",",with:"."):typed
            guard let value=Double(plain),range.contains(value) else{
                throw WorkError(String(format:"Enter %@ %@ value from %g to %g.",axis=="b*" ? "a":"an",axis,range.lowerBound,range.upperBound))
            }
            return value
        }
        self.init(name:name,lab:Lab(l:try number(l,"L*",0...100),a:try number(a,"a*",-150...150),b:try number(b,"b*",-150...150)),condition:condition)
        guard compatible else{throw WorkError(Self.referenceRequired)}
    }
}

struct WantedColors {
    private(set) var all:[WantedColor]
    private let defaults:UserDefaults
    private static let key="spotRead.wantedColours.v1"
    private var original:NSObject?
    private(set) var recoveryPrompt:String?
    init(defaults:UserDefaults) {
        self.defaults=defaults
        all=[]
        guard let object=defaults.object(forKey:Self.key) else{return}
        original=object as? NSObject
        let rows=(object as? Data).flatMap{try? JSONSerialization.jsonObject(with:$0) as? [Any]}
        var names=Set<String>(),firstProblem:String?
        for (index,row) in (rows ?? []).enumerated() {
            do {
                guard JSONSerialization.isValidJSONObject(row) else{throw WorkError("This entry isn’t a saved color.")}
                let color=try JSONDecoder().decode(WantedColor.self,from:JSONSerialization.data(withJSONObject:row))
                guard color.compatible else{throw WorkError(WantedColor.referenceRequired)}
                guard !color.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{throw WorkError("The color name is empty.")}
                guard names.insert(color.name).inserted else{throw WorkError("The name duplicates an earlier color.")}
                all.append(color)
            }catch{
                guard firstProblem==nil else{continue}
                let name=((row as? [String:Any])?["name"] as? String).map{" “"+String($0.prefix(60))+"”"} ?? ""
                firstProblem="Entry \(index+1)"+name+" · "+failureDetail(error)
            }
        }
        if rows?.count != all.count {
            let detail=firstProblem ?? "The saved wanted colors list is unreadable or in an unsupported format."
            let kept=rows.map{"\nLightpress can keep \(all.count) of \($0.count) entries."} ?? "\nRecovery will start an empty list."
            recoveryPrompt=detail+kept+" Recovery saves a backup of the original list. Cancel to leave the stored list untouched."
        }
    }
    mutating func recover()throws {
        guard recoveryPrompt != nil else{return}
        guard let saved=defaults.object(forKey:Self.key) as? NSObject,saved==original else{throw WorkError("The saved colors changed. Reopen Spot Read before recovering the list.")}
        let data=try JSONEncoder().encode(all)
        defaults.set(saved,forKey:Self.key+".backup."+UUID().uuidString)
        defaults.set(data,forKey:Self.key)
        original=data as NSData;recoveryPrompt=nil
    }
    // The comparison menu and file RGB entries use the name as the color ID
    private func kept(_ name:String,replacing old:String?=nil)throws->String {
        let name=name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty else{throw WorkError("Give the color a name.")}
        guard name==old || !all.contains(where:{$0.name==name}) else{throw WorkError("There is already a wanted color named “\(name)”.")}
        return name
    }
    private mutating func store(_ colors:[WantedColor])throws {
        if let recoveryPrompt {throw WorkError(recoveryPrompt)}
        guard colors.allSatisfy(\.compatible) else{throw WorkError(WantedColor.referenceRequired)}
        let saved=defaults.object(forKey:Self.key) as? NSObject
        guard saved==original else{throw WorkError("The wanted colors changed. Reopen Spot Read before editing this list.")}
        let data=try JSONEncoder().encode(colors)
        defaults.set(data,forKey:Self.key);original=data as NSData;all=colors
    }
    @discardableResult mutating func add(_ color:WantedColor)throws->WantedColor {
        let made=WantedColor(name:try kept(color.name),lab:color.lab,condition:color.condition,suppliedByArtist:color.suppliedByArtist)
        try store(all+[made]);return made
    }
    @discardableResult mutating func replace(_ old:String,with color:WantedColor)throws->WantedColor {
        let made=WantedColor(name:try kept(color.name,replacing:old),lab:color.lab,condition:color.condition,suppliedByArtist:color.suppliedByArtist)
        try store(all.map{$0.name==old ? made:$0});return made
    }
    mutating func delete(_ name:String)throws {try store(all.filter{$0.name != name})}
}

final class WantedColorForm {
    let sheet=NSWindow(contentRect:.zero,styleMask:[.titled],backing:.buffered,defer:true)
    let name=FormTextField(string:""),values=["L*","a*","b*"].map{axis in let field=FormTextField(string:"");field.setAccessibilityLabel(axis);return field}
    let supplied=FormTextField(string:"")
    private let reference=NSPopUpButton(),measured=NSTextField(wrappingLabelWithString:"")
    let problem=NSTextField(wrappingLabelWithString:"")
    private(set) lazy var useLatest=WorkButton("Use Reading"){[weak self] in
        guard let self,let latest=self.latest else{return}
        for (field,value) in zip(self.values,[latest.lab.l,latest.lab.a,latest.lab.b]) {field.stringValue=String(format:"%.4f",value)}
        self.read=(self.values.compactMap{Double($0.stringValue)},latest.condition);self.supplied.stringValue=""
        self.reference.selectItem(at:0);self.updateCondition()
    }
    private(set) lazy var delete=WorkButton("Delete"){[weak self] in self?.askDelete()}
    private(set) var deleting:NSAlert?
    private(set) lazy var cancel=WorkButton("Cancel"){[weak self] in self?.close()}
    private(set) lazy var done=WorkButton(""){[weak self] in
        self?.attempt{
            guard let self else{return}
            guard self.reference.indexOfSelectedItem==0 else{throw WorkError(WantedColor.referenceRequired)}
            let typed=self.values.map(\.stringValue)
            let declaration=self.supplied.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
            var color=try WantedColor(name:self.name.stringValue,l:typed[0],a:typed[1],b:typed[2],condition:declaration.isEmpty ? nil:declaration)
            if declaration.isEmpty {color.condition=Self.measuredCondition(for:color.lab,read:self.read)}
            color.suppliedByArtist=declaration.isEmpty ? nil:true
            try self.submit(color)
        }
    }
    private let latest:(lab:Lab,condition:String)?,submit:(WantedColor)throws->Void,remove:(()throws->Void)?
    private var read:(values:[Double],condition:String)?
    static func measuredCondition(for lab:Lab,read:(values:[Double],condition:String)?)->String? {
        read.flatMap{$0.values==[lab.l,lab.a,lab.b] ? $0.condition:nil}
    }
    private func updateCondition() {
        measured.stringValue=read.map{"Measured · "+$0.condition+"\nChanging Lab values or entering an artist’s condition clears this measurement condition."} ?? "M0, M1, M2 and M3 describe measurement conditions. They do not change the Lab reference."
        if let form=sheet.contentView {sheet.setContentSize(form.fittingSize)}
    }
    private let kept:String
    init(editing:WantedColor?=nil,latest:(lab:Lab,condition:String)?,submit:@escaping(WantedColor)throws->Void,remove:(()throws->Void)?=nil) {
        self.latest=latest;self.submit=submit;self.remove=remove;kept=editing?.name ?? ""
        let heading=inspectorHeading(editing.map{"Edit “\($0.name)”"} ?? "Add a wanted color")
        heading.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title2).pointSize,weight:.semibold)
        heading.cell?.wraps=true;heading.lineBreakMode = .byWordWrapping
        name.stringValue=editing?.name ?? "";name.placeholderString="Required";name.setAccessibilityLabel("Name")
        // A rename must preserve the original Lab values for sample matching
        if let lab=editing?.lab {for (field,value) in zip(values,[lab.l,lab.a,lab.b]) {field.stringValue="\(value)"}}
        supplied.placeholderString="Optional";supplied.setAccessibilityLabel("Condition supplied by artist")
        if let condition=editing?.condition {
            if editing?.suppliedByArtist==true {supplied.stringValue=condition}else{read=(values.compactMap{Double($0.stringValue)},condition)}
        }
        func row(_ title:String,_ field:NSTextField,_ width:CGFloat)->NSStackView {
            field.widthAnchor.constraint(equalToConstant:width).isActive=true
            return workStack([label(title,13),field])
        }
        useLatest.isEnabled=latest != nil;useLatest.toolTip="Use the selected color reading or, if none is selected, the latest sample. Averages use only included readings."
        let figures=workStack(zip(["L*","a*","b*"],values).map{row($0,$1,84)}+[useLatest]);figures.spacing=12
        reference.addItems(withTitles:["D50 · 2° observer","Other or unknown"])
        reference.setAccessibilityLabel("Lab reference");measured.preferredMaxLayoutWidth=430;measured.font = .preferredFont(forTextStyle:.callout)
        measured.textColor = .secondaryLabelColor
        problem.textColor = .systemRed;problem.isHidden=true;problem.setAccessibilityLabel("Problem with this entry")
        done.title=editing==nil ? "Add":"Save";done.keyEquivalent="\r";cancel.keyEquivalent="\u{1b}"
        done.bezelColor = .controlAccentColor
        delete.hasDestructiveAction=true;delete.isHidden=editing==nil
        let spacer=NSView();spacer.setContentHuggingPriority(.init(1),for:.horizontal)
        let nameRow=workStack([label("Name",13),name])
        name.setContentHuggingPriority(.defaultLow,for:.horizontal)
        let condition=workStack([label("Condition supplied by artist",13),supplied])
        supplied.setContentHuggingPriority(.defaultLow,for:.horizontal)
        let buttons=workStack([delete,spacer,cancel,done]),form=workStack([heading,nameRow,workStack([label("Lab reference",13),reference]),figures,condition,measured,problem,buttons],vertical:true)
        buttons.detachesHiddenViews=true
        form.detachesHiddenViews=true;form.spacing=8;form.edgeInsets = .init(top:18,left:20,bottom:16,right:20)
        for row in [heading,nameRow,figures,measured] as [NSView] {form.setCustomSpacing(16,after:row)}
        for wide in [heading,nameRow,condition,measured,problem,buttons] as [NSView] {wide.widthAnchor.constraint(equalTo:figures.widthAnchor).isActive=true}
        figures.widthAnchor.constraint(equalTo:form.widthAnchor,constant:-40).isActive=true
        sheet.isReleasedWhenClosed=false;sheet.contentView=form;sheet.initialFirstResponder=name;sheet.setContentSize(form.fittingSize)
        updateCondition()
    }
    private func askDelete() {
        let alert=NSAlert();alert.messageText="Delete “\(kept)”?"
        alert.informativeText="You’ll still see the readings you compared with this color."
        alert.addButton(withTitle:"Cancel");alert.addButton(withTitle:"Delete").hasDestructiveAction=true
        deleting=alert
        alert.beginSheetModal(for:sheet){[weak self] answer in
            self?.deleting=nil
            if answer == .alertSecondButtonReturn {self?.attempt{try self?.remove?()}}
        }
    }
    private func attempt(_ change:()throws->Void) {
        do{try change();close()}
        catch{
            problem.stringValue=failureDetail(error);problem.isHidden=false
            if let form=sheet.contentView {sheet.setContentSize(form.fittingSize)}
        }
    }
    func close() {sheet.sheetParent?.endSheet(sheet)}
}
