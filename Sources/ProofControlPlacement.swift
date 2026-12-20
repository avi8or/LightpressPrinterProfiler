import SwiftUI

enum ProofControlPlacement:String,CaseIterable {
    case above="Above artwork",inspector="In inspector"
    static let key="ProofProfileControls"
    static var current:Self {appPreferences.string(forKey:key).flatMap(Self.init(rawValue:)) ?? .above}
}

final class ProofPlacementDraft:ObservableObject {
    @Published var selection=ProofControlPlacement.current
    func view(width:CGFloat,in window:NSWindow)->NSView {
        NSHostingView(rootView:ProofPlacementSettings(draft:self){[weak window] in window?.close()}.frame(width:width))
    }
    func cancel(){selection=ProofControlPlacement.current}
    func save(){
        guard selection != ProofControlPlacement.current else{return}
        appPreferences.set(selection.rawValue,forKey:ProofControlPlacement.key)
        NotificationCenter.default.post(name:.init(ProofControlPlacement.key),object:nil)
    }
}

struct ProofPlacementSettings:View {
    @ObservedObject var draft:ProofPlacementDraft
    let close:()->Void

    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            choices
            Divider()
            HStack {
                Spacer()
                Button("Cancel"){draft.cancel();close()}.keyboardShortcut(.cancelAction)
                Button("Save"){draft.save();close()}.keyboardShortcut(.defaultAction)
            }
        }.padding(20)
    }

    @ViewBuilder private var choices:some View {
        Text("Profile controls").font(.headline).accessibilityAddTraits(.isHeader)
        Text("Choose where to show the profile, rendering intent, black point compensation and paper controls.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        HStack(alignment: .top, spacing: 20) {
            ForEach(ProofControlPlacement.allCases, id: \.self) { choice in
                let selected = draft.selection == choice
                let detail = choice == .above ? "See the settings above each proof while you compare results." :
                    "Use the Profiles tab to leave more room for the artwork."
                Button { draft.selection = choice } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        ProofPlacementPreview(position: choice)
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(
                                selected ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: selected ? 2 : 1))
                        Label(choice.rawValue, systemImage: selected ? "checkmark.circle.fill" : "circle")
                            .font(.body.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Color.accentColor : Color.primary)
                        Text(detail).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(choice.rawValue).accessibilityHint(detail)
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

}

private struct ProofPlacementPreview: View {
    let position: ProofControlPlacement

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if position == .above { controls }
                Image(systemName: "photo.on.rectangle")
                    .font(.largeTitle).foregroundStyle(.white.opacity(0.8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(white: 0.24))
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                if position == .inspector {
                    controls
                } else {
                    Image(systemName: "chart.xyaxis.line").font(.title2)
                        .foregroundStyle(Color.secondary).padding([.leading, .top], 8)
                }
                ForEach([52, 38, 46], id: \.self) { width in
                    Capsule().fill(.tertiary).frame(width: CGFloat(width), height: 3).padding(.leading, 8)
                }
                Spacer(minLength: 0)
            }.frame(width: 76, alignment: .leading)
        }
        .frame(height: 142)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label("Profile A", systemImage: "a.square.fill").font(.system(size: 9, weight: .semibold))
            HStack(spacing: 3) {
                Image(systemName: "circle.inset.filled")
                Capsule().frame(width: 18, height: 3)
                Image(systemName: "circle")
                Capsule().frame(width: 18, height: 3)
            }.font(.system(size: 7))
        }
        .foregroundStyle(Color.accentColor).padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.14))
    }
}
