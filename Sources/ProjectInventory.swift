import AppKit

struct ProjectInventoryItem {
    enum Kind:String,CaseIterable {
        case target="Targets",print="Prints",measurement="Measurements",profile="Profiles",validation="Validation",spot="Spot Read"

        var emptyTitle:String {
            switch self {
            case .target:return "No targets yet"
            case .print:return "No recorded prints"
            case .measurement:return "No chart readings yet"
            case .profile:return "No profiles yet"
            case .validation:return "No validation checks yet"
            case .spot:return "No spot checks yet"
            }
        }

        var empty:String {
            switch self {
            case .target:return "Generate a target or import a TI2 file."
            case .print:return "Use Record print to save the settings for a printed target."
            case .measurement:return "Read a chart in Measure & review or import a TI3 file."
            case .profile:return "Build a profile or import an ICC revision."
            case .validation:return "Validate a profile, then save the check in Readings."
            case .spot:return "Use Spot Read to save a check to this project."
            }
        }
    }
    let id:String,kind:Kind,title:String,detail:String
    var origin:String = "Unknown"
    var fields:[(String,String)] = []
    var links:[(String,String)] = []
    var openTitle:String?
    var location:URL?
    var reusable=false,confirmable=false
}

/// Browsing related items leaves the active tool and its inputs unchanged
final class ProjectInventory:NSObject {
    private typealias Kind=ProjectInventoryItem.Kind
    private let sections=PageNavigation(frame:.zero),picker=NSPopUpButton()
    let navigation=NSStackView()
    var present:((NSView?)->Void)?
    var emptyAction:((ProjectInventoryItem.Kind)->NSButton?)?
    private let itemsByID:[String:ProjectInventoryItem],groups:[Kind:[ProjectInventoryItem]]
    private let open:(String)->Void,reuse:(String)->Void,confirm:(String)->Void,external:(String)->Void
    private var selected=[Kind:String]()
    private var availability:FileAvailabilityObservation?

    init(_ rows:[ProjectInventoryItem],open:@escaping (String)->Void,reuse:@escaping (String)->Void,
         confirm:@escaping (String)->Void,external:@escaping (String)->Void) {
        itemsByID=Dictionary(rows.map{($0.id,$0)},uniquingKeysWith:{first,_ in first})
        groups=Dictionary(grouping:rows,by:\.kind)
        self.open=open;self.reuse=reuse;self.confirm=confirm;self.external=external
        super.init()
        let titles=["Overview"]+Kind.allCases.map{"\($0.rawValue) (\(groups[$0]?.count ?? 0))"}
        sections.segmentCount=titles.count;sections.trackingMode = .selectOne
        for (index,title) in titles.enumerated(){sections.setLabel(title,forSegment:index)}
        sections.selectedSegment=0;picker.addItems(withTitles:titles)
        for control in [sections,picker] as [NSControl] {
            control.setAccessibilityLabel("Project section")
            control.target=self;control.action=#selector(choose(_:))
            navigation.addArrangedSubview(control)
        }
    }

    func sizeNavigation(to width:CGFloat) {
        let compact=width<sections.intrinsicContentSize.width
        sections.isHidden=compact;picker.isHidden = !compact
    }

    @objc private func choose(_ sender:NSControl) {
        let index=sender===picker ? picker.indexOfSelectedItem:sections.selectedSegment
        if index>0 {display(Kind.allCases[index-1])}
        else {sections.selectedSegment=0;picker.selectItem(at:0);present?(nil)}
    }

    func showItem(_ id:String) {
        guard let row=itemsByID[id] else{external(id);return}
        selected[row.kind]=id
        display(row.kind,focusSelection:true)
    }

    private func display(_ kind:Kind,focusSelection:Bool=false) {
        guard let index=Kind.allCases.firstIndex(of:kind) else{return}
        sections.selectedSegment=index+1;picker.selectItem(at:index+1)
        guard let items=groups[kind],!items.isEmpty else {
            let title=inspectorHeading(kind.emptyTitle),hint=NSTextField(wrappingLabelWithString:kind.empty)
            title.font = .systemFont(ofSize:15,weight:.semibold);hint.textColor = .secondaryLabelColor
            let group=workStack([title,hint],vertical:true);group.spacing=5
            group.edgeInsets = .init(top:12,left:0,bottom:12,right:0)
            if let action=emptyAction?(kind) {
                action.bezelColor = .controlAccentColor
                group.addArrangedSubview(action);group.setCustomSpacing(14,after:hint)
            }
            present?(group);return
        }
        let details=workStack([],vertical:true)
        let grid=WorkGrid(["Name","Details","Origin"],items.map{[$0.title,$0.detail,$0.origin]},title:"Project "+kind.rawValue)
        grid.table.allowsEmptySelection=false
        grid.valueLineBreakMode = .byTruncatingMiddle
        grid.fillWidth()
        let page=workStack([grid,details],vertical:true);page.spacing=20
        NSLayoutConstraint.activate([
            grid.widthAnchor.constraint(equalTo:page.widthAnchor),
            grid.heightAnchor.constraint(equalToConstant:grid.preferredViewport(maxRows:7).height),
            details.widthAnchor.constraint(equalTo:page.widthAnchor)
        ])
        present?(page)
        grid.selectionChanged={[weak self,weak grid,weak details] in
            guard let self,let grid,let details else{return}
            let i=grid.table.selectedSourceRow
            guard items.indices.contains(i) else{return}
            selected[kind]=items[i].id
            inspect(items[i],in:details)
        }
        grid.table.selectSourceRow(items.firstIndex{$0.id==selected[kind]} ?? 0)
        if details.arrangedSubviews.isEmpty {grid.selectionChanged?()}
        if focusSelection,let window=grid.window,window.isKeyWindow {window.makeFirstResponder(grid.table)}
    }

    private func inspect(_ row:ProjectInventoryItem,in details:NSStackView) {
        availability=nil
        for child in details.arrangedSubviews {child.removeFromSuperview()}
        let heading=inspectorHeading(row.title)
        heading.font = .systemFont(ofSize:15,weight:.semibold)
        heading.lineBreakMode = .byTruncatingMiddle;heading.toolTip=row.title
        heading.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        details.addArrangedSubview(heading)
        heading.widthAnchor.constraint(lessThanOrEqualTo:details.widthAnchor).isActive=true

        func button(_ name:String,_ action:@escaping (String)->Void)->NSButton {
            let button=WorkButton(name){action(row.id)}
            button.setAccessibilityLabel(name+" · "+row.title)
            return button
        }
        var actions=[NSView]()
        if let title=row.openTitle {
            let primary=button(title,open)
            primary.bezelColor = .controlAccentColor
            actions.append(primary)
        }
        if row.reusable {actions.append(button("Use in Another Project…",reuse))}
        if !actions.isEmpty {
            let row=workStack(actions)
            details.addArrangedSubview(row);details.setCustomSpacing(16,after:row)
        }

        func text(_ value:String)->NSTextField {
            let field=NSTextField(wrappingLabelWithString:value)
            field.isSelectable=true;field.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            return field
        }
        func field(_ name:String,_ view:NSView)->[NSView] {
            let key=text(name);key.textColor = .secondaryLabelColor;key.isSelectable=false
            key.font = .systemFont(ofSize:12,weight:.medium)
            return [key,view]
        }
        let origin=text(row.origin)
        let source:NSView=row.confirmable ? workStack([origin,button("Identify Print…",confirm)]):origin
        var info=[field("Origin",source)]
        if !row.detail.isEmpty {info.append(field("Details",text(row.detail)))}
        if let slot=row.location {
            let status=LinkedAsset.availability(at:slot,deferHash:true)
            if status.state == .checking {
                availability=FileAvailabilityObservation{[weak self,weak details] in
                    guard let self,let details,self.selected[row.kind]==row.id else{return}
                    self.inspect(row,in:details)
                }
            }
            let uses=LinkedAsset.projects(using:slot)
            let path=text(status.location.path)
            if status.isUnavailable {info.append(field("Location",path))}
            else {
                let finder=finderButton(slot,compactFor:"file")
                finder.focusRingType = .exterior
                finder.setContentCompressionResistancePriority(.required,for:.horizontal)
                info.append(field("Location",workStack([path,finder])))
            }
            if status.isLinked || status.isUnavailable {info.append(field("Availability",text(status.title)))}
            if !uses.isEmpty {info.append(field("Projects",text(uses.joined(separator:", "))))}
        }
        info+=row.fields.compactMap{key,value in
            if key=="Reference",value==row.location?.path {return nil}
            return field(key,text(value))
        }
        func addGrid(_ fields:[[NSView]]) {
            let grid=NSGridView(views:fields)
            grid.rowSpacing=8;grid.columnSpacing=12;grid.rowAlignment = .firstBaseline
            grid.column(at:0).width=132;grid.column(at:0).xPlacement = .fill
            grid.column(at:1).xPlacement = .fill
            details.addArrangedSubview(grid)
            grid.widthAnchor.constraint(equalTo:details.widthAnchor).isActive=true
        }
        addGrid(info)
        guard !row.links.isEmpty else{return}
        if let last=details.arrangedSubviews.last {details.setCustomSpacing(20,after:last)}
        details.addArrangedSubview(inspectorHeading("Related items"))
        addGrid(row.links.map{relation,id in
            let target=itemsByID[id]
            let link=WorkButton(target?.title ?? relation){[weak self] in self?.showItem(id)}
            link.isBordered=false;link.alignment = .left;link.contentTintColor = .linkColor
            link.cell?.lineBreakMode = .byTruncatingMiddle
            link.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            let caption=target.map{relation+" · "+$0.title+" · "+$0.detail} ?? relation
            link.toolTip=caption;link.setAccessibilityLabel(caption)
            return field(target==nil ? "Project":relation,link)
        })
    }
}
