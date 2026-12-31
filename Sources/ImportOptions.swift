import AppKit

struct ProjectInputFiles {
    let target:URL?,readings:URL?,profile:URL?
    init?(_ urls:[URL]){
        var target:URL?,readings:URL?,profile:URL?
        guard !urls.isEmpty else{return nil}
        for url in urls {
            guard !url.hasDirectoryPath else{return nil}
            switch url.pathExtension.lowercased(){
            case "ti2" where target==nil:target=url
            case "ti3" where readings==nil:readings=url
            case "icc","icm":
                guard profile==nil else{return nil}
                profile=url
            default:return nil
            }
        }
        self.target=target;self.readings=readings;self.profile=profile
    }
    var opensForInspection:Bool {
        guard let profile else{return false}
        // Read only the device class here because panel selection changes run on the main thread
        guard let file=try? FileHandle(forReadingFrom:profile) else{return true}
        defer{try? file.close()}
        guard let header=try? file.read(upToCount:16),header.count==16 else{return true}
        return !header.suffix(4).elementsEqual("prtr".utf8)
    }
}

extension NSOpenPanel {
    func showFileOption(_ option:NSButton,explanation:String) {
        let detail=NSTextField(wrappingLabelWithString:explanation)
        detail.font = .preferredFont(forTextStyle:.callout);detail.textColor = .secondaryLabelColor
        detail.preferredMaxLayoutWidth=412
        let form=workStack([option,detail],vertical:true)
        form.spacing=4;form.edgeInsets = .init(top:10,left:16,bottom:10,right:16)
        form.frame.size=form.fittingSize
        accessoryView=form;isAccessoryViewDisclosed=true
    }
}

final class ImportOptionsView:NSView,NSOpenSavePanelDelegate {
    enum Destination:Equatable {
        case currentWork,newProject,project(UUID)
    }
    private let places=NSPopUpButton()
    private var choices=[Destination]()
    private weak var panel:NSOpenPanel?
    private var workspace:WorkspaceLocations?
    private var inspectionOnly:(([URL])->Bool)?
    var destination:Destination? {
        choices.indices.contains(places.indexOfSelectedItem) ? choices[places.indexOfSelectedItem]:nil
    }
    let picker=NSButton(checkboxWithTitle:"Copy files into project folder",target:nil,action:nil)
    let explanation=NSTextField(wrappingLabelWithString:"")
    var ownershipChanged:(()->Void)?
    var ownership:ImportOwnership {
        get {picker.state == .on ? .copy:.link}
        set {picker.state=newValue == .copy ? .on:.off;explain()}
    }

    override init(frame:NSRect) {
        super.init(frame:frame)
        picker.target=self;picker.action=#selector(explain)
        let row=NSStackView(views:[picker])
        row.alignment = .centerY;row.spacing=6
        row.translatesAutoresizingMaskIntoConstraints=false
        addSubview(row)
        explanation.font = .preferredFont(forTextStyle:.callout)
        explanation.textColor = .secondaryLabelColor
        explanation.translatesAutoresizingMaskIntoConstraints=false
        addSubview(explanation)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo:leadingAnchor),row.topAnchor.constraint(equalTo:topAnchor),
            explanation.topAnchor.constraint(equalTo:row.bottomAnchor,constant:4),
            explanation.leadingAnchor.constraint(equalTo:leadingAnchor,constant:20),
            explanation.trailingAnchor.constraint(equalTo:trailingAnchor)
        ])
        explain()
    }
    required init?(coder:NSCoder){fatalError("init(coder:) has not been implemented")}
    override var intrinsicContentSize:NSSize {NSSize(width:360,height:panel==nil ? 58:86)}

    func install(on panel:NSOpenPanel,locations:[(Destination,String)],selected:Destination,workspace:WorkspaceLocations?=nil,
                 inspectionOnly:(([URL])->Bool)?=nil) {
        self.panel=panel;self.inspectionOnly=inspectionOnly;self.workspace=workspace
        for (place,name) in locations {
            places.menu?.addItem(withTitle:name,action:nil,keyEquivalent:"").toolTip=name
            choices.append(place)
        }
        places.selectItem(at:choices.firstIndex(of:selected) ?? 0)
        places.cell?.lineBreakMode = .byTruncatingMiddle
        places.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        places.widthAnchor.constraint(equalToConstant:236).isActive=true
        places.setAccessibilityLabel("Import into")
        places.target=self;places.action=#selector(changeDestination)
        let row=NSStackView(views:[inspectorHeading("Import into"),places])
        let accessory=NSStackView(views:[row,self])
        accessory.orientation = .vertical;accessory.alignment = .leading;accessory.spacing=12
        accessory.edgeInsets = .init(top:6,left:12,bottom:0,right:12)
        accessory.frame.size=accessory.fittingSize
        panel.accessoryView=accessory;panel.delegate=self;panel.isAccessoryViewDisclosed=true
        changeDestination()
    }
    @objc private func changeDestination(){
        guard choices.indices.contains(places.indexOfSelectedItem) else{return}
        places.toolTip=places.titleOfSelectedItem
        panelSelectionDidChange(panel)
    }
    func panelSelectionDidChange(_ sender:Any?) {
        guard let panel=sender as? NSOpenPanel else{return}
        let inspecting=inspectionOnly?(panel.urls)==true
        places.isEnabled = !inspecting;picker.isEnabled = !inspecting
        explain()
    }
    func panel(_ sender:Any,didChangeToDirectoryURL url:URL?) {
        panelSelectionDidChange(sender)
    }
    static func projectDescription(for urls:[URL],workspace:WorkspaceLocations?)->String? {
        guard urls.count==1,let url=urls.first,url.isFileURL else{return nil}
        let root=workspace?.root.path ?? "your working directory"
        if ProjectFolderExport.isExport(url) {return "Review a project copy in "+root+". The backup stays in place."}
        guard ProjectFolderExport.isNative(url) else{return nil}
        let incoming=url.resolvingSymlinksInPath().path
        let registered=workspace?.registered.contains{workspace?.directory($0).resolvingSymlinksInPath().path==incoming}==true
        let note=registered ? "You can also reopen the registered folder.":"The original stays in place."
        return "Review a copy in "+root+". Keep linked files available for copying. "+note
    }
    @objc private func explain() {
        if let project=Self.projectDescription(for:panel?.urls ?? [],workspace:workspace) {
            explanation.stringValue=project
        }else if !places.isEnabled && !choices.isEmpty {
            explanation.stringValue="Review these files first. Choose Add Files to Library to select a destination."
        }else if ownership == .copy {
            explanation.stringValue="Lightpress saves a separate copy. The original files stay where they are."
        }else{
            explanation.stringValue="Lightpress links to the originals. Keep their drive connected when you use them."
        }
        explanation.toolTip=explanation.stringValue
        picker.setAccessibilityHelp(explanation.stringValue)
        ownershipChanged?()
    }
}
