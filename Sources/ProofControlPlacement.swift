import SwiftUI

enum ProofControlPlacement:String,CaseIterable {
    case above="Above artwork",inspector="In inspector"
    static let key="ProofProfileControls"
    static var current:Self {appPreferences.string(forKey:key).flatMap(Self.init(rawValue:)) ?? .above}
}

final class ProofPlacementDraft:NSObject,ObservableObject,NSWindowDelegate {
    @Published private var saved=ProofControlPlacement.current
    @Published var selection=ProofControlPlacement.current {
        didSet {onChange?(hasChanges)}
    }
    var hasChanges:Bool {selection != saved}
    var onChange:((Bool)->Void)?
    func view(width:CGFloat,in window:NSWindow)->NSView {
        window.delegate=self
        return NSHostingView(rootView:ProofPlacementSettings(draft:self).frame(width:width))
    }
    func cancel(){saved=ProofControlPlacement.current;selection=saved}
    func save(){
        guard hasChanges else{return}
        appPreferences.set(selection.rawValue,forKey:ProofControlPlacement.key)
        saved=selection;onChange?(false)
        NotificationCenter.default.post(name:.init(ProofControlPlacement.key),object:nil)
    }
    func windowShouldClose(_ sender:NSWindow)->Bool {
        approveClose(in:sender){[weak sender] in sender?.performClose(nil)}
    }
    func approveClose(in window:NSWindow,then resume:@escaping()->Void)->Bool {
        guard hasChanges else{return true}
        guard window.attachedSheet==nil else{return false}
        let alert=NSAlert()
        alert.messageText="Save the new profile placement?"
        alert.informativeText="You chose “"+selection.rawValue+"” in Proof. Other settings have already taken effect."
        alert.addButton(withTitle:"Save Placement")
        alert.addButton(withTitle:"Discard Placement").hasDestructiveAction=true
        alert.addButton(withTitle:"Cancel").keyEquivalent="\u{1b}"
        alert.beginSheetModal(for:window){[weak self] answer in
            guard let self else{return}
            switch answer {
            case .alertFirstButtonReturn:self.save()
            case .alertSecondButtonReturn:self.cancel()
            default:return
            }
            DispatchQueue.main.async{resume()}
        }
        return false
    }
}

struct ProofPlacementSettings:View {
    @ObservedObject var draft:ProofPlacementDraft

    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            choices
            Divider()
            Text("Only profile placement needs saving. Other settings apply as you change them.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {
                if draft.hasChanges {Text("Unsaved").font(.callout.weight(.medium))}
                Spacer()
                Button("Revert Placement"){draft.cancel()}
                Button("Save Placement"){draft.save()}.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }.disabled(!draft.hasChanges)
        }.padding(20)
    }

    @ViewBuilder private var choices:some View {
        Text("Profile controls").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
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
