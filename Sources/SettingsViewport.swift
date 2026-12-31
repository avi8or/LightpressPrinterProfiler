import AppKit

enum SettingsViewport {
    static func heading(_ text:String)->NSTextField {
        let title=inspectorHeading(text)
        title.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title2).pointSize,weight:.semibold)
        return title
    }
    static func divider()->NSBox {
        let rule=NSBox()
        rule.boxType = .separator
        return rule
    }
    static func scrolling(_ form:NSView?=nil)->NSScrollView {
        let scroll=NSScrollView()
        scroll.drawsBackground=false;scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true
        if let form {setDocument(form,in:scroll)}
        return scroll
    }
    static func setDocument(_ form:NSView,in scroll:NSScrollView) {
        let document=WorkFlippedView()
        scroll.documentView=document;document.addSubview(form)
        document.translatesAutoresizingMaskIntoConstraints=false
        form.translatesAutoresizingMaskIntoConstraints=false
        let clip=scroll.contentView
        NSLayoutConstraint.activate([
            document.leadingAnchor.constraint(equalTo:clip.leadingAnchor),document.topAnchor.constraint(equalTo:clip.topAnchor),
            document.widthAnchor.constraint(equalTo:clip.widthAnchor),
            form.leadingAnchor.constraint(equalTo:document.leadingAnchor),form.trailingAnchor.constraint(equalTo:document.trailingAnchor),
            form.topAnchor.constraint(equalTo:document.topAnchor),form.bottomAnchor.constraint(equalTo:document.bottomAnchor)])
    }
    static func fit(_ frame:NSRect,top:CGFloat,inside visible:NSRect)->NSRect {
        var result=frame
        result.size.height=min(frame.height,visible.height)
        result.origin.y=max(visible.minY,min(visible.maxY-result.height,top-result.height))
        return result
    }
}
