import AppKit

final class GenerateWorkspace:NSView {
    enum Tab:String,CaseIterable {
        case layout="Target Layout",design="Patch Design",output="Output",saved="Saved Targets"
    }

    init(tab:Tab,content:NSView,actions:[NSButton],hasTargets:Bool,settings:NSButton?=nil,choose:@escaping(Tab)->Void) {
        super.init(frame:.zero)
        let tabs=PageNavigation(labels:Tab.allCases.map(\.rawValue),trackingMode:.selectOne,target:nil,action:nil)
        tabs.setAccessibilityLabel("Generate Target page")
        tabs.selectedSegment=Tab.allCases.firstIndex(of:tab)!
        tabs.setEnabled(hasTargets,forSegment:Tab.allCases.firstIndex(of:.saved)!)
        tabs.target=self;tabs.action=#selector(changePage(_:))
        onChange=choose
        let line=NSBox();line.boxType = .separator
        content.removeFromSuperview()
        for view in [tabs,line,content] {view.translatesAutoresizingMaskIntoConstraints=false;addSubview(view)}
        NSLayoutConstraint.activate([
            tabs.leadingAnchor.constraint(equalTo:leadingAnchor,constant:20),tabs.topAnchor.constraint(equalTo:topAnchor),
            tabs.trailingAnchor.constraint(lessThanOrEqualTo:trailingAnchor,constant:-12),
            line.topAnchor.constraint(equalTo:tabs.bottomAnchor),line.leadingAnchor.constraint(equalTo:leadingAnchor),line.trailingAnchor.constraint(equalTo:trailingAnchor),
            content.topAnchor.constraint(equalTo:line.bottomAnchor,constant:settings==nil ? 8:0),content.leadingAnchor.constraint(equalTo:leadingAnchor),
            content.trailingAnchor.constraint(equalTo:trailingAnchor)])
        if let settings {
            settings.removeFromSuperview()
            settings.translatesAutoresizingMaskIntoConstraints=false;addSubview(settings)
            NSLayoutConstraint.activate([settings.centerYAnchor.constraint(equalTo:tabs.centerYAnchor),
                settings.leadingAnchor.constraint(greaterThanOrEqualTo:tabs.trailingAnchor,constant:8),
                settings.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-16)])
        }
        if actions.isEmpty {content.bottomAnchor.constraint(equalTo:bottomAnchor).isActive=true}
        else {
            let footer=workStack(actions)
            footer.translatesAutoresizingMaskIntoConstraints=false;addSubview(footer)
            NSLayoutConstraint.activate([footer.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-20),
                footer.topAnchor.constraint(equalTo:content.bottomAnchor,constant:10),footer.bottomAnchor.constraint(equalTo:bottomAnchor,constant:-12)])
        }
    }
    private var onChange:((Tab)->Void)?
    @objc private func changePage(_ sender:PageNavigation) {onChange?(Tab.allCases[sender.selectedSegment])}
    required init?(coder:NSCoder){fatalError()}

    static func draftViewport(_ proof:NSView)->NSScrollView {
        let scroll=NSScrollView(),document=WorkFlippedView()
        scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true;scroll.drawsBackground=false;scroll.documentView=document
        scroll.verticalScrollElasticity = .automatic
        document.translatesAutoresizingMaskIntoConstraints=false;proof.translatesAutoresizingMaskIntoConstraints=false;document.addSubview(proof)
        let clip=scroll.contentView
        let fill=document.heightAnchor.constraint(equalTo:clip.heightAnchor);fill.priority = .defaultLow
        NSLayoutConstraint.activate([document.leadingAnchor.constraint(equalTo:clip.leadingAnchor),document.topAnchor.constraint(equalTo:clip.topAnchor),
            document.widthAnchor.constraint(equalTo:clip.widthAnchor),document.heightAnchor.constraint(greaterThanOrEqualTo:clip.heightAnchor),
            fill,proof.leadingAnchor.constraint(equalTo:document.leadingAnchor,constant:20),
            proof.trailingAnchor.constraint(equalTo:document.trailingAnchor,constant:-20),proof.topAnchor.constraint(equalTo:document.topAnchor,constant:8),
            document.bottomAnchor.constraint(greaterThanOrEqualTo:proof.bottomAnchor,constant:6)])
        (proof as? GenerationProofView)?.fitPreview(to:clip,verticalInsets:14)
        return scroll
    }
}
