import AppKit

final class ProofOptionsButton:NSButton {
    private let makeContent:()->NSView
    private let panel=NSPopover()
    private static weak var active:ProofOptionsButton?
    var onOpen:(()->Void)?
    var openContent:NSView? {panel.isShown ? panel.contentViewController?.view:nil}
    init(title:String,label:String,content:@escaping()->NSView){
        makeContent=content
        super.init(frame:.zero)
        self.title=title;setAccessibilityLabel(label);toolTip=label
        isBordered=false;controlSize = .small;font = .systemFont(ofSize:11)
        image=NSImage(systemSymbolName:"chevron.down",accessibilityDescription:nil)
        imagePosition = .imageTrailing;imageScaling = .scaleProportionallyDown
        target=self;action=#selector(showOptions)
    }
    required init?(coder:NSCoder){fatalError("Programmatic view")}
    @objc private func showOptions(){
        if panel.isShown {panel.performClose(nil);return}
        Self.active?.dismiss();Self.active=self;onOpen?()
        let controller=NSViewController();controller.view=makeContent()
        panel.behavior = .transient;panel.animates=false;panel.contentViewController=controller
        panel.contentSize=controller.view.fittingSize;panel.show(relativeTo:bounds,of:self,preferredEdge:.minY)
    }
    func dismiss(){if panel.isShown{panel.performClose(nil)}}
    override func viewWillMove(toWindow newWindow:NSWindow?){
        if newWindow==nil{dismiss()};super.viewWillMove(toWindow:newWindow)
    }
}
