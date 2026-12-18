import SwiftUI

struct ReadingSessionHistory:View {
    let attempts:[AcquisitionAttempt]
    let checkpoints:[UUID:URL]

    var body:some View {
        DisclosureGroup("Session history (\(attempts.count))") {
            VStack(alignment:.leading,spacing:6) {
                ForEach(attempts,id:\.id){attempt in
                    HStack(spacing:10) {
                        VStack(alignment:.leading) {
                            Text(attempt.date.formatted(date:.abbreviated,time:.standard))
                            Text("\(attempt.outcome.rawValue.capitalized) · \(attempt.observations) of \(attempt.expected) \(attempt.expected==1 ? "patch":"patches") · \(attempt.mode)")
                                .foregroundStyle(.secondary)
                        }
                        if let id=attempt.rawFile,let url=checkpoints[id] {
                            Button("Show saved scan in Finder"){NSWorkspace.shared.activateFileViewerSelecting([url])}
                                .buttonStyle(.link)
                        }
                    }
                    .accessibilityElement(children:.contain)
                }
            }
            .frame(maxWidth:.infinity,alignment:.leading)
        }
        .frame(maxWidth:.infinity,alignment:.leading)
    }
    static func host(_ attempts:[AcquisitionAttempt],packages:[(URL,WorkRecord)])->NSView {
        let ids=Set(attempts.compactMap(\.rawFile));var files=[UUID:URL]()
        for (folder,record) in packages {
            for file in record.files where ids.contains(file.id) && files[file.id]==nil {files[file.id]=OpenWork.member(file,folder)}
        }
        return NSHostingView(rootView:Self(attempts:attempts,checkpoints:files))
    }
}
