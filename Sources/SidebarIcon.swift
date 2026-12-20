import AppKit

final class SidebarHeadingRow:NSTableRowView {
    // The pane supplies the backdrop. A group fill can leave an opaque strip above Projects.
    override func drawBackground(in dirtyRect:NSRect) {}
}

final class SidebarRow:NSTableRowView {
    // Preserve gray selection while the sidebar has keyboard focus
    override var isEmphasized:Bool {
        get{false}
        set{super.isEmphasized=false}
    }
    override var isSelected:Bool {
        didSet{
            if numberOfColumns>0 {(view(atColumn:0) as? SidebarCell)?.updateIcon()}
        }
    }
}

final class SidebarCell:NSTableCellView {
    override func viewDidMoveToSuperview(){
        super.viewDidMoveToSuperview()
        updateIcon()
    }
    func updateIcon(){
        guard let row=superview as? SidebarRow else{return}
        (imageView as? SidebarIcon)?.selected=row.isSelected
    }
}

final class SidebarIcon:NSImageView {
    private static var images=[String:NSImage]()
    private let artwork:String?,fallback:String

    init(artwork:String?,fallback:String) {
        self.artwork=artwork;self.fallback=fallback
        super.init(frame:.zero)
        setAccessibilityElement(false)
        imageScaling = .scaleProportionallyUpOrDown
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(refresh),
            name:NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,object:nil)
        refresh()
    }
    required init?(coder:NSCoder){fatalError()}
    override func viewDidChangeEffectiveAppearance(){
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }
    var selected=false {didSet{if oldValue != selected {refresh()}}}
    @objc private func refresh(){
        let template = !selected || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        contentTintColor=template ? .labelColor:nil
        let dark=effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua
        let variant=template ? "Monochrome":dark ? "Color-Dark":"Color"
        if let artwork {
            let key=variant+"/"+artwork
            if let icon=Self.images[key] {image=icon;return}
            if let url=Bundle.main.url(forResource:artwork,withExtension:"svg",subdirectory:"Sidebar/"+variant),
               let icon=NSImage(contentsOf:url),icon.isValid {
                icon.isTemplate=template
                Self.images[key]=icon;image=icon;return
            }
        }
        image=NSImage(systemSymbolName:fallback,accessibilityDescription:nil)
    }
}
