import AppKit

func printConditionSummary(_ values:[String:String])->String {
    let printer=["printerMake","printerModel"].compactMap{values[$0]}.joined(separator:" ")
    return [printer,values["paperName"],values["qualitySetting"]].compactMap{$0}.filter{!$0.isEmpty}.joined(separator:" · ")
}

final class ProjectPicker:NSPopUpButton,NSMenuDelegate {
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

    override var intrinsicContentSize:NSSize {
        var size=super.intrinsicContentSize
        size.width=min(200,size.width)
        return size
    }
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
        invalidateIntrinsicContentSize()
        let summary=[project.map{"Project · "+$0} ?? "No project open",condition==project ? "":condition,notice].filter{!$0.isEmpty}.joined(separator:" · ")
        toolTip=summary
        setAccessibilityLabel("Project")
        setAccessibilityValue(summary)
    }
    func menuNeedsUpdate(_ menu:NSMenu){
        while menu.items.count>1 {menu.removeItem(at:menu.items.count-1)}
        populate(menu)
    }
}
