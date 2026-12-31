import SwiftUI

final class ProofSampleFrames: ObservableObject {
    @Published private(set) var frames = [ProofDetailFrame]()
    private(set) var messages = [String:String]()
    private(set) var failure: String?
    func update(_ load: () throws -> [ProofDetailFrame], sides: [Int], status: (Int) -> String?) {
        messages.removeAll()
        do {
            let current = try load()
            for (side, frame) in zip(sides, current.dropFirst()) { messages[frame.title] = status(side) }
            failure = nil
            frames = current
        } catch {
            failure = failureDetail(error)
            frames = []
        }
    }
}

struct ProofSampleReview: View {
    private typealias ViewState<Value> = SwiftUI.State<Value>
    @ObservedObject var model: ProofSamplePanelModel
    let area: ProofCrop?
    @ObservedObject var preview: ProofSampleFrames
    let undo: UndoManager?
    let close: (Bool) -> Void
    var draft: PatchSource?
    @ViewState private var section = "Samples"

    private func swatches(_ samples: [NativeProofSample], index: Int) -> some View {
        let first = index / 48 * 48, end = min(first + 48, samples.count)
        return VStack(spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 4), count: 8), spacing: 4) {
                ForEach(first..<end, id: \.self) { i in
                    let sample = samples[i]
                    Button { model.selectedPixel = sample.point } label: {
                        Color(nsColor: sample.color ?? .clear)
                            .frame(width: 30, height: 30)
                            .overlay {
                                if index == i {
                                    Rectangle().strokeBorder(.black, lineWidth: 4)
                                    Rectangle().strokeBorder(.white, lineWidth: 2)
                                }
                            }
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).actionCursor().help(sample.text)
                        .accessibilityLabel("Sample \(i+1), source channels \(sample.text)")
                        .accessibilityAddTraits(i == index ? .isSelected : [])
                        .contextMenu { Button("Exclude pixel from all drawings") { model.exclude(sample.point) } }
                }
            }.frame(width: 268, height: 200, alignment: .topLeading).padding(6)
                .background(section == "Samples" ? Color(nsColor: .controlBackgroundColor) : .white)
            HStack {
                Button("Previous page", systemImage: "chevron.left") { model.selectedPixel = samples[first-48].point }.disabled(first == 0)
                Text("\(first+1)–\(end) of \(samples.count)").monospacedDigit()
                Button("Next page", systemImage: "chevron.right") { model.selectedPixel = samples[end].point }.disabled(end == samples.count)
            }.labelStyle(.iconOnly)
        }
    }

    // The swatch uses a preview pixel, while target recipes come from the full-resolution artwork
    @ViewBuilder private func previews(_ point: ProofPoint) -> some View {
        if let area, area.contains(point), preview.frames.count > 1 {
            ForEach(preview.frames.dropFirst(), id: \.title) { frame in
                let image = frame.image
                let x = Int((Double(point.x - area.x) + 0.5) * Double(image.width) / Double(area.width))
                let y = Int((Double(point.y - area.y) + 0.5) * Double(image.height) / Double(area.height))
                HStack {
                    if let color = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) {
                        Image(decorative: color, scale: 1).resizable().frame(width: 28, height: 28)
                    }
                    VStack(alignment: .leading) {
                        Text(frame.title)
                        if let shifts = frame.analysis?.shifts, shifts.indices.contains(y * image.width + x) {
                            Text("\(shifts[y * image.width + x], specifier: "%.2f") ΔE00").monospacedDigit()
                        } else { Text(preview.messages[frame.title] ?? "Shift unavailable").foregroundStyle(.secondary) }
                    }
                }
            }
        } else { Text(preview.failure ?? "Proof preview unavailable").foregroundStyle(.secondary) }
    }

    private func details(_ sample: NativeProofSample) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("X \(sample.point.x)    Y \(sample.point.y)").monospacedDigit().foregroundStyle(.secondary)
            if let draft, let info = draft.image, let row = draft.rows.first(where: { $0.point == sample.point }) {
                Text(info.profileName).font(.headline)
                Text(info.comparison(sample, row)).monospacedDigit().textSelection(.enabled)
                if let printer = info.printer {
                    Text(printer.summary)
                }
                Text("Next, review paper use before adding these patches. Your Proof drawings stay as they are.")
                    .foregroundStyle(.secondary)
            } else if section == "Samples" {
                Text("Source channels").font(.headline).accessibilityAddTraits(.isHeader)
                Text(sample.channels.map { String($0) }.joined(separator: "  ") + (sample.alpha < 1 ? "  · α \(sample.alpha)" : ""))
                    .monospacedDigit().textSelection(.enabled)
                Divider()
                Text("Predicted shift · preview").font(.headline).accessibilityAddTraits(.isHeader)
                previews(sample.point)
            } else {
                Text("Diagnostic target").font(.headline).accessibilityAddTraits(.isHeader)
                Text("This opens a separate draft. Its readings stay out of the profile fit.")
                Text("Patch order").font(.headline).accessibilityAddTraits(.isHeader)
                Text("One patch per pixel. Points come first, then lines and areas in drawing order. Fully transparent pixels are skipped.")
                Text(sample.channels.count == 3 ? "The target uses the original RGB values." : "Lightpress will ask to convert these colors to sRGB.")
            }
            Button("Exclude pixel", role: .destructive) { model.exclude(sample.point) }
                .buttonStyle(.borderless).help("Remove this pixel from all drawings")
        }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        let samples = section == "Samples" ? model.allEntries : model.allEntries.filter { $0.alpha > 0 }
        let index = samples.firstIndex { $0.point == model.selectedPixel } ?? 0
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if let draft, let info = draft.image {
                    Text("Image samples").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Text("\(info.requested) requested · \(draft.rows.count) usable").monospacedDigit().foregroundStyle(.secondary)
                } else {
                    PageTabs(sections: ["Samples", "Target preview"], section: $section)
                }
                Spacer()
                Text(samples.count == 1 ? "1 source pixel" : "\(samples.count) source pixels").font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
            Divider()
            if samples.isEmpty {
                Text(model.drawings.isEmpty ? "No samples remain." : model.caption)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    HStack(alignment: .top, spacing: 16) {
                        swatches(samples, index: index)
                        details(samples[index])
                    }.padding(.horizontal, 4)
                    if draft == nil && section == "Target preview" {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("**New profile**  Generate Target → Patch Design → Add Source → Image Samples")
                            Text("**Measured profile**  Refine → Patches from an Image")
                        }
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                    }
                }
            }
            Divider()
            HStack {
                if let draft {
                    Spacer()
                    Button("Edit samples…") { close(false) }.keyboardShortcut(.cancelAction)
                    Button(draft.rows.count == 1 ? "Use 1 sample…" : "Use \(draft.rows.count) samples…") { close(true) }
                        .buttonStyle(.borderedProminent).disabled(!model.canMake).keyboardShortcut(.defaultAction)
                } else {
                    Button("Undo") { undo?.undo() }.disabled(undo?.undoActionName != "Remove Sample").keyboardShortcut("z")
                    Button("Redo") { undo?.redo() }.disabled(undo?.redoActionName != "Remove Sample").keyboardShortcut("z", modifiers: [.command, .shift])
                    Spacer()
                    Button("Close") { close(false) }.keyboardShortcut(.cancelAction)
                    Button("Create Target from Samples") { close(true) }.buttonStyle(.borderedProminent).disabled(!model.canMake).keyboardShortcut(.defaultAction)
                }
            }
        }.padding(.horizontal, 20).padding(.vertical, 12)
    }
}
