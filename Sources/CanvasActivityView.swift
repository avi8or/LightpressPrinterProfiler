import AppKit

/// Covers the preview being replaced. Its settings and navigation keep their normal mouse and keyboard behavior.
final class CanvasActivityView:NSView {
    private let indicator=NSProgressIndicator(),still=NSImageView(),caption=NSTextField(wrappingLabelWithString:"")
    private let row=NSStackView()
    private var announcement:DispatchWorkItem?

    init() {
        super.init(frame:.zero)
        isHidden=true
        indicator.style = .spinning;indicator.controlSize = .large;indicator.isIndeterminate=true
        still.image=NSImage(systemSymbolName:"hourglass",accessibilityDescription:nil)
        still.symbolConfiguration=NSImage.SymbolConfiguration(pointSize:23,weight:.medium)
        still.contentTintColor = .labelColor
        let icon=NSView()
        for view in [indicator,still] as [NSView] {
            icon.addSubview(view);view.translatesAutoresizingMaskIntoConstraints=false
            NSLayoutConstraint.activate([view.centerXAnchor.constraint(equalTo:icon.centerXAnchor),view.centerYAnchor.constraint(equalTo:icon.centerYAnchor)])
        }
        NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant:32),icon.heightAnchor.constraint(equalToConstant:32)])
        caption.font = .systemFont(ofSize:15,weight:.semibold);caption.textColor = .labelColor
        caption.preferredMaxLayoutWidth=300
        row.orientation = .horizontal;row.alignment = .centerY;row.spacing=12
        row.addArrangedSubview(icon);row.addArrangedSubview(caption)
        addSubview(row);row.translatesAutoresizingMaskIntoConstraints=false
        let fits=row.widthAnchor.constraint(lessThanOrEqualTo:widthAnchor,constant:-48);fits.priority = .defaultHigh
        NSLayoutConstraint.activate([row.centerXAnchor.constraint(equalTo:centerXAnchor),row.centerYAnchor.constraint(equalTo:centerYAnchor),fits])
        setAccessibilityElement(true);setAccessibilityRole(.progressIndicator);setAccessibilityChildren([])
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(updateIndicator),
            name:NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,object:nil)
    }
    required init?(coder:NSCoder){fatalError()}
    deinit {NSWorkspace.shared.notificationCenter.removeObserver(self)}

    func install(over host:NSView) {
        host.addSubview(self);translatesAutoresizingMaskIntoConstraints=false
        NSLayoutConstraint.activate([leadingAnchor.constraint(equalTo:host.leadingAnchor),trailingAnchor.constraint(equalTo:host.trailingAnchor),
                                     topAnchor.constraint(equalTo:host.topAnchor),bottomAnchor.constraint(equalTo:host.bottomAnchor)])
    }
    func show(_ message:String?) {
        guard isHidden != (message==nil) || (message != nil && caption.stringValue != message) else{return}
        announcement?.cancel()
        isHidden=message==nil
        if let message {
            caption.stringValue=message;setAccessibilityLabel(message);needsLayout=true
            let announce=DispatchWorkItem {[weak self] in
                guard let self,let window,window.isKeyWindow,!isHiddenOrHasHiddenAncestor else{return}
                NSAccessibility.post(element:window,notification:.announcementRequested,
                                     userInfo:[.announcement:message,.priority:NSAccessibilityPriorityLevel.low.rawValue])
            }
            announcement=announce;DispatchQueue.main.asyncAfter(deadline:.now()+0.7,execute:announce)
        }
        updateIndicator()
    }
    @objc private func updateIndicator() {
        let reduceMotion=NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        indicator.isHidden=reduceMotion;still.isHidden = !reduceMotion
        if window != nil && !isHidden && !reduceMotion {indicator.startAnimation(nil)}else{indicator.stopAnimation(nil)}
        needsDisplay=true
    }
    override func viewDidMoveToWindow(){super.viewDidMoveToWindow();updateIndicator()}
    override func viewDidChangeEffectiveAppearance(){super.viewDidChangeEffectiveAppearance();needsDisplay=true}
    override func hitTest(_ point:NSPoint)->NSView? {nil}
    override func draw(_ dirtyRect:NSRect) {
        let light=WorkspacePalette.isLight(effectiveAppearance)
        let surface=light ? NSColor.white:NSColor(srgbRed:0.15,green:0.15,blue:0.15,alpha:1)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            WorkspacePalette.paperSurround.setFill()
        }else{
            (light ? NSColor.white:NSColor.black).withAlphaComponent(0.50).setFill()
        }
        dirtyRect.fill()
        let panel=NSBezierPath(roundedRect:row.frame.insetBy(dx:-18,dy:-13),xRadius:10,yRadius:10)
        surface.setFill();panel.fill()
        NSColor.labelColor.withAlphaComponent(0.65).setStroke()
        panel.lineWidth=NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 2:1
        panel.stroke()
    }
}
