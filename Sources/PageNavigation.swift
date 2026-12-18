import AppKit

// Native segments retain keyboard tracking and accessibility when drawing custom labels
final class PageNavigation:NSSegmentedControl {
    var inspector=false {
        didSet { segmentDistribution=inspector ? .fillEqually:.fillProportionally;invalidateIntrinsicContentSize();needsDisplay=true }
    }

    override init(frame:NSRect) {
        super.init(frame:frame)
        segmentStyle = .automatic
        font = .preferredFont(forTextStyle:.body)
    }
    required init?(coder:NSCoder){fatalError("Programmatic control")}

    private func widthOfLabel(_ i:Int)->CGFloat {
        let text=(label(forSegment:i) ?? "") as NSString
        return ceil(text.size(withAttributes:[.font:NSFont.systemFont(ofSize:font?.pointSize ?? 13,weight:.semibold)]).width)+18
    }
    override var intrinsicContentSize:NSSize {
        let widths=(0..<segmentCount).map(widthOfLabel)
        return NSSize(width:inspector ? (widths.max() ?? 0)*CGFloat(segmentCount):widths.reduce(0,+),
                      height:max(inspector ? 42:28,(font?.pointSize ?? 13)+12))
    }
    override func draw(_ dirtyRect:NSRect) {
        let widths=(0..<segmentCount).map{inspector ? CGFloat(1):widthOfLabel($0)}
        let total=widths.reduce(0,+)
        guard total>0 else{return}
        var x:CGFloat=0
        for (i,width) in widths.enumerated() {
            let end=x+bounds.width*width/total
            let rect=NSRect(x:x.rounded()+1,y:0,width:end.rounded()-x.rounded()-2,height:bounds.height)
            let selected=isSelected(forSegment:i)
            if selected {
                if inspector {
                    NSColor.controlAccentColor.setFill()
                    NSRect(x:rect.minX,y:isFlipped ? rect.maxY-2:rect.minY,width:rect.width,height:2).fill()
                } else {
                    NSColor.controlAccentColor.withAlphaComponent(0.13).setFill()
                    NSBezierPath(roundedRect:rect,xRadius:6,yRadius:6).fill()
                }
            }
            let color:NSColor = !isEnabled || !isEnabled(forSegment:i) ? .disabledControlTextColor :
                inspector ? (selected ? .labelColor:.secondaryLabelColor) : (selected ? .controlAccentColor:.labelColor)
            let title=NSAttributedString(string:label(forSegment:i) ?? "",attributes:[
                .foregroundColor:color,.font:NSFont.systemFont(ofSize:font?.pointSize ?? 13,weight:selected ? .semibold:.regular)])
            let size=title.size()
            title.draw(at:NSPoint(x:floor(rect.midX-size.width/2),y:floor(rect.midY-size.height/2)))
            x=end
        }
    }
}

extension NSSplitViewItem {
    func toggleFromEdge() {
        guard viewController.view.window?.isVisible==true,verificationPreferences==nil,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {isCollapsed.toggle();return}
        NSAnimationContext.runAnimationGroup { context in
            context.duration=0.2
            context.timingFunction=CAMediaTimingFunction(name:.easeInEaseOut)
            animator().isCollapsed = !isCollapsed
        }
    }
}

import SwiftUI

struct PageTabs: View {
    let sections: [String]
    @Binding var section: String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(sections.indices, id: \.self) { i in
                let selected = section == sections[i]
                Button { section = sections[i] } label: {
                    Text(sections[i])
                    .font(.body.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.accentColor : Color.primary)
                    .padding(.horizontal, 8).frame(height: 28)
                    .background(selected ? Color.accentColor.opacity(0.13) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.fixedSize()
    }
}
