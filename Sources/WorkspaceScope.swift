import AppKit

func printConditionSummary(_ values:[String:String])->String {
    let printer=["printerMake","printerModel"].compactMap{values[$0]}.joined(separator:" ")
    return [printer,values["paperName"],values["qualitySetting"]].compactMap{$0}.filter{!$0.isEmpty}.joined(separator:" · ")
}

// NSPopUpButton always draws one line. Keep its native tracking, menu and keyboard behavior
// when the current selection needs a second line.
class WrappingPopUpButton:NSPopUpButton {
    private let name=NSTextField(wrappingLabelWithString:"")
    private var wrapped:NSStackView?
    private var titleWidth:CGFloat=0
    func showFullTitle(wrappedTitle:String?=nil) {
        let title=pullsDown ? itemArray.first?.title ?? "":titleOfSelectedItem ?? ""
        name.font=font
        // Give long filenames a break point without changing the menu or the file itself.
        name.stringValue=(wrappedTitle ?? title).replacingOccurrences(of:"_",with:"_\u{200B}")
        titleWidth=ceil((title as NSString).size(withAttributes:[.font:font ?? NSFont.systemFont(ofSize:13)]).width)
        if wrapped==nil {
            name.setContentCompressionResistancePriority(.init(1),for:.horizontal)
            name.setContentCompressionResistancePriority(.required,for:.vertical)
            let symbol=NSImageView(image:NSImage(systemSymbolName:pullsDown ? "chevron.down":"chevron.up.chevron.down",accessibilityDescription:nil)!)
            symbol.contentTintColor = .secondaryLabelColor
            let display=workStack([name,symbol])
            display.setAccessibilityElement(false)
            display.translatesAutoresizingMaskIntoConstraints=false
            addSubview(display)
            let fit=heightAnchor.constraint(greaterThanOrEqualTo:display.heightAnchor,constant:4)
            fit.priority = .init(999)
            NSLayoutConstraint.activate([display.leadingAnchor.constraint(equalTo:leadingAnchor,constant:4),
                display.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-4),
                display.centerYAnchor.constraint(equalTo:centerYAnchor),fit])
            wrapped=display
        }
        invalidateIntrinsicContentSize();needsLayout=true
    }
    override var intrinsicContentSize:NSSize {
        var size=super.intrinsicContentSize
        if wrapped != nil {size.width=titleWidth+(pullsDown ? 48:42)}
        return size
    }
    override func layout(){
        super.layout()
        guard let wrapped else{return}
        let fits=bounds.width>=intrinsicContentSize.width-1
        if wrapped.isHidden != fits {wrapped.isHidden=fits;needsDisplay=true}
    }
    override func draw(_ dirtyRect:NSRect){
        if wrapped?.isHidden != false {super.draw(dirtyRect)}
    }
    override func hitTest(_ point:NSPoint)->NSView? {super.hitTest(point)==nil ? nil:self}
}

final class ProjectPicker:WrappingPopUpButton,NSMenuDelegate {
    private let populate:(NSMenu)->Void

    init(populate:@escaping (NSMenu)->Void) {
        self.populate=populate
        super.init(frame:.zero,pullsDown:true)
        isBordered=false
        cell?.lineBreakMode = .byTruncatingMiddle
        addItem(withTitle:"Project")
        menu?.autoenablesItems=false
        menu?.delegate=self
    }
    required init?(coder:NSCoder){fatalError("Programmatic view")}

    func show(project:String?,condition:String,pending:Bool,failure:String?){
        let title:String,icon:String,notice:String
        if let failure {
            title="Not saved · "+(project ?? "Current Work");icon="exclamationmark.triangle.fill"
            notice="Not saved. "+failure+" Choose Retry Save from this menu."
        }else{
            title=project ?? "Project"
            icon=pending ? "clock.arrow.circlepath":(project==nil ? "folder":"folder.fill")
            notice=pending ? "Waiting to save":""
        }
        itemArray.first?.title=title
        itemArray.first?.image=NSImage(systemSymbolName:icon,accessibilityDescription:nil)
        synchronizeTitleAndSelectedItem()
        showFullTitle()
        let summary=[project.map{"Project · "+$0} ?? "No project open",condition==project ? "":condition,notice].filter{!$0.isEmpty}.joined(separator:" · ")
        toolTip=summary
        setAccessibilityLabel("Project")
        setAccessibilityValue(project.map{"Active · "+$0} ?? summary)
        setAccessibilityHelp(summary)
    }
    func menuNeedsUpdate(_ menu:NSMenu){
        while menu.items.count>1 {menu.removeItem(at:menu.items.count-1)}
        populate(menu)
    }
}
