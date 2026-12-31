import AppKit

enum FileNameKind:String,CaseIterable {
    case target="Target", reading="Chart reading", spot="Spot readings", spectrum="Spectrum", profile="ICC profile", comparison="Comparison", proof="Proof"
    var artifact:String {switch self {case .reading:return "Read";case .spot:return "Spot";case .profile:return "Profile";default:return rawValue}}
    var pattern:[String] {
        switch self {
        case .profile:return ["{Model}","_","{Paper}","_","{Media}","_","{Quality}","_v","{Revision}"]
        case .reading,.spot:return ["{Model}","_","{Paper}","_","{Print}","_","{Condition}","_","{Artifact}","-","{Sequence}"]
        default:return ["{Model}","_","{Paper}","_","{Media}","_","{Artifact}","-","{Sequence}"]
        }
    }
    var key:String {"outputPattern."+rawValue}
    var parts:[String] {appPreferences.stringArray(forKey:key) ?? pattern}
    static let variableGroups=[
        ("Project and printer",["Project","Printer make","Model","Unit"]),
        ("Paper and ink",["Paper","Side","Media","Quality","Ink"]),
        ("Job and readings",["Print","Target","Patches","Condition","Instrument","Artifact"]),
        ("Date and numbering",["Date","Time","Sequence","Revision"])
    ]
    static let variables=variableGroups.flatMap{$0.1}
    static func variable(_ part:String)->String? {
        guard part.first=="{",part.last=="}" else{return nil}
        let key=String(part.dropFirst().dropLast())
        return variables.contains(key) ? key:nil
    }
    static func context(_ condition:[String:String],project:String?=nil)->[String:String] {
        let keys=["Printer make":"printerMake","Model":"printerModel","Unit":"printerUnit","Paper":"paperName","Side":"paperSide","Media":"baseMedium","Quality":"qualitySetting","Ink":"inkSet"]
        var values=keys.compactMapValues{condition[$0]};values["Project"]=project;return values
    }
    func name(_ values:[String:String]=[:],sequence:Int=1,pattern:[String]?=nil,at now:Date=Date())->String {
        var fields=values
        let format=DateFormatter();format.locale=Locale(identifier:"en_US_POSIX");format.dateFormat="yyyy-MM-dd"
        fields["Date"]=format.string(from:now);format.dateFormat="HH-mm-ss";fields["Time"]=format.string(from:now)
        fields["Sequence"]=String(format:"%02d",sequence);fields["Revision"]=values["Revision"] ?? fields["Sequence"];fields["Artifact"]=artifact
        let joins=CharacterSet(charactersIn:"-._ ")
        var runs=[""]
        for part in pattern ?? parts {
            if let key=Self.variable(part) {
                let value=fields[key]?.split(whereSeparator:\.isWhitespace).joined(separator:"-") ?? ""
                if value.isEmpty {runs.append("")} else {runs[runs.count-1]+=value}
            }else{runs[runs.count-1]+=part}
        }
        // Merge adjacent separators only across missing variables
        var result=""
        for run in runs {
            if let last=result.unicodeScalars.last,joins.contains(last) {
                result+=String(run.unicodeScalars.drop(while:joins.contains))
            }else{result+=run}
        }
        result=result.components(separatedBy:CharacterSet(charactersIn:"/:").union(.controlCharacters)).joined(separator:"-")
        result=result.trimmingCharacters(in:joins)
        while result.utf8.count>175 {result.removeLast()}
        return result.isEmpty ? artifact:result
    }
    func suggested(_ values:[String:String],in folder:URL?,ext:String="",starting:Int=1,reserved:Set<String>=[],pattern:[String]?=nil,at now:Date=Date())->String {
        let taken=Set(reserved.map{$0.lowercased()})
        var n=starting,stem=name(values,sequence:n,pattern:pattern,at:now)
        var tried=Set<String>()
        while taken.contains(stem.lowercased()) || folder.map({FileManager.default.fileExists(atPath:$0.appendingPathComponent(stem+ext).path)})==true {
            tried.insert(stem.lowercased());n+=1;stem=name(values,sequence:n,pattern:pattern,at:now)
            // A fixed or truncated pattern can hide the sequence number
            if tried.contains(stem.lowercased()) {
                let ending="-"+String(n)
                while stem.utf8.count+ending.utf8.count>180 {stem.removeLast()}
                stem+=ending
            }
        }
        return stem
    }
}

struct OutputNameContext {
    var values:[String:String]
    var folder:URL?=nil,ext="",starting=1,reserved:Set<String>=[]
    func unavailable(_ key:String)->Bool {
        if ["Date","Time","Sequence","Artifact"].contains(key) || key=="Revision" && values[key]==nil {return false}
        return values[key]?.contains(where:{!$0.isWhitespace}) != true
    }
    func missing(in parts:[String])->[String] {
        var seen=Set<String>()
        return parts.compactMap(FileNameKind.variable).filter{seen.insert($0).inserted && unavailable($0)}
    }
    func suggestion(_ kind:FileNameKind,pattern:[String]?=nil,at date:Date=Date())->String {
        kind.suggested(values,in:folder,ext:ext,starting:starting,reserved:reserved,pattern:pattern,at:date)
    }
}

private final class VariableButton:NSButton,NSDraggingSource {
    var insert:((String)->Void)?
    convenience init(_ key:String) {
        self.init(title:key,target:nil,action:nil);target=self;action=#selector(add);bezelStyle = .rounded;controlSize = .small
        setAccessibilityLabel("Insert "+key)
    }
    func updateHelp(missing:Bool) {
        toolTip="Click or drag to add “"+title+"” to the filename pattern."+(missing ? " No value for this preview.":"")
        setAccessibilityHelp(toolTip)
    }
    @objc private func add(){insert?("{"+title+"}")}
    override func mouseDown(with event:NSEvent) {
        guard let next=window?.nextEvent(matching:[.leftMouseDragged,.leftMouseUp],until:.distantFuture,inMode:.eventTracking,dequeue:false),next.type == .leftMouseDragged else{super.mouseDown(with:event);return}
        let item=NSPasteboardItem();item.setString("{"+title+"}",forType:.string)
        let drag=NSDraggingItem(pasteboardWriter:item)
        let image=imageForDrag()
        drag.setDraggingFrame(bounds,contents:image)
        beginDraggingSession(with:[drag],event:event,source:self)
    }
    private func imageForDrag()->NSImage {
        let image=NSImage(size:bounds.size,flipped:isFlipped){rect in self.draw(rect);return true}
        return image
    }
    func draggingSession(_ session:NSDraggingSession,sourceOperationMaskFor context:NSDraggingContext)->NSDragOperation{.copy}
}

final class FileNameSettings:NSStackView,NSTokenFieldDelegate {
    private let picker=NSPopUpButton(),field=FormTokenField(),sample=NSTextField(wrappingLabelWithString:"")
    private let missing=NSTextField(wrappingLabelWithString:""),groups=workStack([],vertical:true)
    private var controls=[(String,[VariableButton])]()
    private let guidance=NSTextField(wrappingLabelWithString:"Click a variable or drag it into the pattern. Type other words and separators directly.")
    private lazy var fieldHeight=field.heightAnchor.constraint(equalToConstant:field.intrinsicContentSize.height)
    private var patternWidth:CGFloat
    var heightChanged:((CGFloat)->Void)?
    private var kind:FileNameKind = .target
    private let context:(FileNameKind)->OutputNameContext?
    private var activeContext:OutputNameContext?
    private var previewParts=[String]()
    init(width:CGFloat,context:@escaping(FileNameKind)->OutputNameContext?={_ in nil}) {
        self.context=context;patternWidth=width-40
        super.init(frame:.zero)
        orientation = .vertical;alignment = .leading;spacing=10;edgeInsets=NSEdgeInsets(top:18,left:20,bottom:18,right:20)
        picker.addItems(withTitles:FileNameKind.allCases.map(\.rawValue));picker.target=self;picker.action=#selector(switchKind)
        field.delegate=self;field.target=self;field.action=#selector(commit);field.tokenizingCharacterSet=CharacterSet(charactersIn:"\n\t")
        field.setAccessibilityLabel("Filename pattern");field.usesSingleLineMode=false
        field.cell?.wraps=true;field.cell?.isScrollable=false;field.lineBreakMode = .byWordWrapping
        sample.font = .monospacedSystemFont(ofSize:12,weight:.regular);sample.lineBreakMode = .byCharWrapping
        guidance.font = .systemFont(ofSize:12);guidance.textColor = .secondaryLabelColor
        let reset=WorkButton("Restore Default"){[weak self] in guard let self else{return};appPreferences.removeObject(forKey:kind.key);load()}
        reset.isBordered=false;reset.keyEquivalent="";reset.contentTintColor = .secondaryLabelColor
        let row=workStack([label("File type"),picker,NSView(),reset])
        addArrangedSubview(SettingsViewport.heading("File name pattern"))
        addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo:widthAnchor,constant:-40).isActive=true
        picker.setContentHuggingPriority(.required,for:.horizontal)
        missing.font = .preferredFont(forTextStyle:.callout)
        addArrangedSubview(field);addArrangedSubview(sample);addArrangedSubview(missing)
        let rule=SettingsViewport.divider()
        addArrangedSubview(rule)
        rule.widthAnchor.constraint(equalTo:widthAnchor,constant:-40).isActive=true
        let variables=inspectorHeading("Insert a variable")
        addArrangedSubview(variables);setCustomSpacing(3,after:variables)
        addArrangedSubview(guidance);setCustomSpacing(14,after:guidance)
        for item in [field as NSTextField,sample,guidance,missing] {
            item.widthAnchor.constraint(equalTo:widthAnchor,constant:-40).isActive=true
        }
        fieldHeight.isActive=true
        for (title,keys) in FileNameKind.variableGroups {
            let buttons=keys.map{key in let b=VariableButton(key);b.insert={[weak self] part in self?.insert(part)};return b}
            controls.append((title,buttons))
        }
        groups.spacing=12;addArrangedSubview(groups);wrapButtons()
        load()
    }
    required init?(coder:NSCoder){fatalError()}
    override var isFlipped:Bool {true}
    override func layout(){
        super.layout()
        let width=field.bounds.width
        if width>0 && width != patternWidth {patternWidth=width;wrapButtons();sizeToPattern()}
    }
    private func wrapButtons() {
        groups.arrangedSubviews.forEach{$0.removeFromSuperview()}
        for (title,buttons) in controls {
            let heading=NSTextField(labelWithString:title)
            heading.font = .preferredFont(forTextStyle:.headline)
            let block=workStack([heading],vertical:true);block.spacing=4
            var line=[NSView](),used:CGFloat=0
            for button in buttons {
                let width=ceil(button.fittingSize.width)
                if !line.isEmpty,used+width>patternWidth {
                    block.addArrangedSubview(workStack(line));line=[];used=0
                }
                line.append(button);used+=width+8
            }
            block.addArrangedSubview(workStack(line));groups.addArrangedSubview(block)
        }
    }
    private func sizeToPattern(){
        sample.preferredMaxLayoutWidth=patternWidth;guidance.preferredMaxLayoutWidth=patternWidth;missing.preferredMaxLayoutWidth=patternWidth
        let box=NSRect(x:0,y:0,width:patternWidth,height:.greatestFiniteMagnitude)
        var height=field.cell?.cellSize(forBounds:box).height ?? field.intrinsicContentSize.height
        if let editor=field.currentEditor() as? NSTextView,let manager=editor.layoutManager,let container=editor.textContainer {
            manager.ensureLayout(for:container)
            // Uncommitted text can wrap differently from its token
            let line=manager.defaultLineHeight(for:field.font ?? .systemFont(ofSize:13))
            height=max(height,manager.usedRect(for:container).height + field.intrinsicContentSize.height-line)
        }
        fieldHeight.constant=ceil(max(field.intrinsicContentSize.height,height))
        heightChanged?(ceil(fittingSize.height))
    }
    @objc private func switchKind(){kind=FileNameKind.allCases[picker.indexOfSelectedItem];load()}
    private func load(){field.objectValue=kind.parts;activeContext=context(kind);preview(kind.parts)}
    func refreshPreview(for kinds:Set<FileNameKind>?=nil){
        guard kinds?.contains(kind) != false,window?.isVisible != false else{return}
        activeContext=context(kind);preview(previewParts)
    }
    private func preview(_ parts:[String]){
        previewParts=parts
        defer{sizeToPattern()}
        for (_,buttons) in controls {
            for button in buttons {button.updateHelp(missing:activeContext?.unavailable(button.title)==true)}
        }
        let absent=activeContext?.missing(in:parts) ?? []
        missing.isHidden=absent.isEmpty
        missing.stringValue=absent.isEmpty ? "":"Missing from this name · "+absent.joined(separator:", ")+"\nAdd these details to the project or print record to include them."
        if let context=activeContext {
            sample.stringValue="Preview · "+context.suggestion(kind,pattern:parts);sample.toolTip=sample.stringValue;return
        }
        var example=FileNameKind.context(["printerModel":"PRO-6600","printerMake":"Canon","paperName":"Cotton Rag","baseMedium":"Fine Art","qualitySetting":"High"],project:"Studio")
        for key in FileNameKind.variables where example[key]==nil {example[key]=key}
        example["Print"]="Run-02";example["Condition"]="M1";example["Patches"]="96";example["Revision"]="02"
        sample.stringValue="Example · "+kind.name(example,pattern:parts);sample.toolTip=sample.stringValue
    }
    private func insert(_ value:String) {
        if let editor=field.currentEditor() as? NSTextView {editor.insertText(value+"\t",replacementRange:editor.selectedRange());window?.makeFirstResponder(nil)}
        else{field.objectValue=((field.objectValue as? [String]) ?? [])+[value]}
        commit()
    }
    private func parts(_ strings:[String])->[String] {
        return strings.flatMap {string -> [String] in
            var result=[String](),literal="",rest=string[...]
            while !rest.isEmpty {
                if rest.hasPrefix("{"),let end=rest.firstIndex(of:"}"),FileNameKind.variable(String(rest[...end])) != nil {
                    if !literal.isEmpty {result.append(literal);literal=""}
                    result.append(String(rest[...end]));rest=rest[rest.index(after:end)...]
                }else{literal.append(rest.removeFirst())}
            }
            if !literal.isEmpty {result.append(literal)}
            return result
        }
    }
    @objc private func commit(){let parts=parts(field.objectValue as? [String] ?? []);field.objectValue=parts;appPreferences.set(parts,forKey:kind.key);preview(parts)}
    func controlTextDidEndEditing(_ obj:Notification){commit()}
    func controlTextDidChange(_ obj:Notification){
        guard let storage=(field.currentEditor() as? NSTextView)?.textStorage else{
            preview(parts(field.objectValue as? [String] ?? []));return
        }
        var strings=[String]()
        storage.enumerateAttribute(.attachment,in:NSRange(location:0,length:storage.length)){value,range,_ in
            if let cell=(value as? NSTextAttachment)?.attachmentCell as? NSCell,let part=cell.representedObject as? String {strings.append(part)}
            else {strings.append((storage.string as NSString).substring(with:range))}
        }
        preview(parts(strings))
    }
    func tokenField(_ tokenField:NSTokenField,styleForRepresentedObject object:Any)->NSTokenField.TokenStyle{(object as? String).flatMap(FileNameKind.variable)==nil ? .none:.rounded}
    func tokenField(_ tokenField:NSTokenField,displayStringForRepresentedObject object:Any)->String?{
        guard let part=object as? String else{return nil};return FileNameKind.variable(part) ?? part
    }
    func tokenField(_ tokenField:NSTokenField,editingStringForRepresentedObject object:Any)->String?{object as? String}
    func tokenField(_ tokenField:NSTokenField,readFrom pboard:NSPasteboard)->[Any]?{pboard.string(forType:.string).map{parts([$0])}}
    func tokenField(_ tokenField:NSTokenField,writeRepresentedObjects objects:[Any],to pboard:NSPasteboard)->Bool{
        pboard.setString(objects.compactMap{$0 as? String}.joined(),forType:.string)
    }
}
