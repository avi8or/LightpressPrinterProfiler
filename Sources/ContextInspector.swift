import AppKit

final class ContextInspector:NSViewController {
    static let toolbarID=NSToolbarItem.Identifier("context-inspector")
    let tabs=PageNavigation(labels:["Summary","Files"],trackingMode:.selectOne,target:nil,action:nil)
    private let content=NSStackView(),scroll=NSScrollView()
    var tabTitles: [String] { (0..<tabs.segmentCount).map { tabs.label(forSegment: $0) ?? "" } }
    func selectSection(_ index: Int) {
        guard (0..<tabs.segmentCount).contains(index) else { return }
        tabs.selectedSegment = index
        scroll.contentView.scroll(to: .zero)
        refresh()
    }
    func setTabs(_ titles:[String]){
        guard !titles.isEmpty, titles != tabTitles else{return}
        tabs.segmentCount = titles.count
        tabs.invalidateIntrinsicContentSize()
        for (index,title) in titles.enumerated() {tabs.setLabel(title,forSegment:index);tabs.setWidth(0,forSegment:index)}
        tabs.selectedSegment=0
    }
    func show(files:Bool){
        if files && tabs.segmentCount > 2 {
            tabs.selectedSegment=tabs.segmentCount-1
            refreshContent(files:true)
        } else { selectSection(files ? 1 : 0) }
    }
    var populate:((ContextInspector,Bool)->Void)?
    lazy var item:NSSplitViewItem={
        let item=NSSplitViewItem(inspectorWithViewController:self)
        item.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        item.minimumThickness=236;item.maximumThickness=480
        item.preferredThicknessFraction=0.28;item.canCollapse=true;item.isCollapsed=true
        return item
    }()
    override func loadView(){
        let panel=NSVisualEffectView()
        panel.material = .sidebar;panel.blendingMode = .withinWindow
        view=panel
        WorkspacePalette.shadePane(panel)
        tabs.inspector=true;tabs.selectedSegment=0;tabs.target=self;tabs.action=#selector(sectionChanged)
        tabs.setAccessibilityLabel("Inspector section")
        let document=WorkFlippedView()
        scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true;scroll.drawsBackground=false
        scroll.documentView=document
        content.orientation = .vertical;content.alignment = .leading;content.spacing=12
        for v in [scroll,document,tabs,content]{v.translatesAutoresizingMaskIntoConstraints=false}
        panel.addSubview(tabs);panel.addSubview(scroll);document.addSubview(content)
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo:panel.safeAreaLayoutGuide.topAnchor,constant:0),tabs.leadingAnchor.constraint(equalTo:panel.leadingAnchor,constant:9),tabs.trailingAnchor.constraint(equalTo:panel.trailingAnchor,constant:-9),
            scroll.topAnchor.constraint(equalTo:tabs.bottomAnchor,constant:6),scroll.bottomAnchor.constraint(equalTo:panel.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo:panel.leadingAnchor),scroll.trailingAnchor.constraint(equalTo:panel.trailingAnchor),
            document.topAnchor.constraint(equalTo:scroll.contentView.topAnchor),document.leadingAnchor.constraint(equalTo:scroll.contentView.leadingAnchor),document.widthAnchor.constraint(equalTo:scroll.contentView.widthAnchor),
            content.topAnchor.constraint(equalTo:document.topAnchor,constant:6),content.bottomAnchor.constraint(equalTo:document.bottomAnchor,constant:-16),
            content.leadingAnchor.constraint(equalTo:document.leadingAnchor,constant:16),content.trailingAnchor.constraint(equalTo:document.trailingAnchor,constant:-16)])
    }
    func toolbarItem()->NSToolbarItem{
        let button=NSToolbarItem(itemIdentifier:Self.toolbarID)
        button.label="Inspector";button.toolTip="Show or hide the inspector"
        button.image=NSImage(systemSymbolName:"sidebar.right",accessibilityDescription:button.label)
        button.target=self;button.action=#selector(togglePane)
        return button
    }
    var willOpen:(()->Void)?
    @objc func togglePane(){
        if item.isCollapsed {willOpen?()}
        item.toggleFromEdge()
        if !item.isCollapsed {refresh()}
    }
    @objc private func sectionChanged(){selectSection(tabs.selectedSegment)}
    @objc func refresh(){refreshContent(files:tabs.segmentCount == 2 && tabs.selectedSegment == 1)}
    private func refreshContent(files:Bool){
        for child in content.arrangedSubviews{child.removeFromSuperview()}
        populate?(self,files)
    }
    func add(_ child:NSView,full:Bool=false){
        content.addArrangedSubview(child)
        if full{child.widthAnchor.constraint(equalTo:content.widthAnchor).isActive=true}
    }
    func field(_ title:String,_ value:String){
        let caption=inspectorHeading(title)
        caption.font = .preferredFont(forTextStyle:.callout)
        caption.textColor = .secondaryLabelColor
        let text=NSTextField(wrappingLabelWithString:value)
        text.isSelectable=true;text.font = .preferredFont(forTextStyle:.body)
        let field=workStack([caption,text],vertical:true);field.spacing=3
        add(field,full:true);text.widthAnchor.constraint(equalTo:field.widthAnchor).isActive=true
    }
}
