import SwiftUI
import AppKit

struct WorkspaceScopeRow:View {
    let project:String?
    let open:()->Void
    let leave:()->Void
    var body:some View {
        VStack(alignment:.leading,spacing:3) {
            Button(action:open) {
                Label(project ?? "Standalone",systemImage:project == nil ? "wrench.and.screwdriver":"folder")
                    .lineLimit(1).truncationMode(.tail)
            }.buttonStyle(.plain).help(project ?? "Use tools outside a project")
            Button(project == nil ? "Open project…":"Leave project",action:project == nil ? open:leave)
                .buttonStyle(.link).font(.caption)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(.leading,4)
    }
    static func hosted(project:String?,open:@escaping ()->Void,leave:@escaping ()->Void)->NSView {
        NSHostingView(rootView:Self(project:project,open:open,leave:leave))
    }
}
