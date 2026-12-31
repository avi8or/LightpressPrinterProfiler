import AppKit

/// Detail pins preserve upright artwork regions independently of target sample points
struct ProofDetailPin: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    let crop: ProofCrop

    static func valid(_ pins: [Self], in area: ProofCrop) -> Bool {
        Set(pins.map(\.id)).count == pins.count && pins.allSatisfy {
            !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.name.count <= 80 &&
            area.encloses($0.crop)
        }
    }
}

private extension ProofCrop {
    func encloses(_ other: ProofCrop) -> Bool {
        guard x >= 0, y >= 0, other.x >= x, other.y >= y else { return false }
        return ProofCrop(x: other.x - x, y: other.y - y, width: other.width, height: other.height).fits(width, height)
    }
}

/// Map one upright source region to the shared preview grid for every proof pane
struct ProofDetailRegion {
    let area: ProofCrop
    let width: Int, height: Int

    func crop(at point: NSPoint) -> ProofCrop {
        let scale = min(1, CGFloat(width) / 1000, CGFloat(height) / 500)
        let w = max(1, Int((360 * scale * CGFloat(area.width) / CGFloat(width)).rounded()))
        let h = max(1, Int((158 * scale * CGFloat(area.height) / CGFloat(height)).rounded()))
        let center = area.point(at: point)
        return ProofCrop(x: min(area.x + area.width - w, max(area.x, center.x - w / 2)),
                         y: min(area.y + area.height - h, max(area.y, center.y - h / 2)),
                         width: w, height: h)
    }

    func normalized(_ crop: ProofCrop) -> CGRect? {
        guard area.encloses(crop) else { return nil }
        return CGRect(x: CGFloat(crop.x - area.x) / CGFloat(area.width),
                      y: CGFloat(crop.y - area.y) / CGFloat(area.height),
                      width: CGFloat(crop.width) / CGFloat(area.width),
                      height: CGFloat(crop.height) / CGFloat(area.height))
    }

    func preview(for crop: ProofCrop) -> CGRect? {
        guard let rect = normalized(crop) else { return nil }
        let w = CGFloat(width), h = CGFloat(height)
        let size = CGSize(width: max(1, (rect.width * w).rounded()), height: max(1, (rect.height * h).rounded()))
        return CGRect(x: min(w - size.width, (rect.minX * w).rounded()),
                      y: min(h - size.height, (rect.minY * h).rounded()), width: size.width, height: size.height)
    }

    func move(_ crop: ProofCrop, dx: Int, dy: Int) -> ProofCrop {
        let x = crop.x + dx * max(1, area.width / width), y = crop.y + dy * max(1, area.height / height)
        return ProofCrop(x: min(area.x + area.width - crop.width, max(area.x, x)),
                         y: min(area.y + area.height - crop.height, max(area.y, y)),
                         width: crop.width, height: crop.height)
    }
}

struct ProofDetailFrame {
    struct Condition {
        let profile: WorkICC
        let perceptual: Bool, bpc: Bool, paper: Bool
    }
    let title: String, image: CGImage
    var analysis: ProofHighlightAnalysis? = nil
    var cutoff: Double = 5
    var condition: Condition? = nil
    var inclusive = true

    func detail(in rect: CGRect) throws -> ProofDetailTile {
        guard CGRect(x: 0, y: 0, width: image.width, height: image.height).contains(rect),
              let part = image.cropping(to: rect) else { throw WorkError("The detail falls outside this preview.") }
        var share: Double?
        if let shifts = analysis?.shifts, shifts.count == image.width * image.height {
            var count = 0
            for y in Int(rect.minY)..<Int(rect.maxY) {
                let start = y * image.width + Int(rect.minX)
                for shift in shifts[start..<(start + Int(rect.width))] {
                    if inclusive ? Double(shift) >= cutoff : shift > Float(cutoff) { count += 1 }
                }
            }
            share = Double(count) / (rect.width * rect.height)
        }
        return ProofDetailTile(title: title, image: part, share: share, cutoff: cutoff, inclusive: inclusive)
    }
}

struct ProofDetailTile {
    let title: String, image: CGImage
    var share: Double? = nil
    var cutoff: Double = 5
    var inclusive = true
}

/// Keep the selected source region fixed when the display, intent or pane layout changes
final class ProofDetails {
    typealias Source = (url: URL, digest: String, assignedSRGB: Bool)
    var source: () -> Source? = { nil }
    var activeSide: () -> Int = { 0 }
    var canPrepareTestSheet: () -> Bool = { false }
    var frames: () throws -> [ProofDetailFrame] = { [] }
    var pinsChanged: () -> Void = {}
    var onInspect: () -> Void = {}
    var onReturn: () -> Void = {}
    private(set) var pins = [ProofDetailPin]()
    private(set) var selection: ProofCrop?
    private(set) var selectedID: UUID?
    private weak var stage: ProofStage?
    private var region: ProofDetailRegion?
    private var session = UUID()
    private var loupe: ProofDetailLoupe?
    private var inspector: ProofDetailInspector?
    var panel: NSView {
        if let inspector { return inspector.view }
        let prepared = ProofDetailInspector(owner: self)
        inspector = prepared
        refresh()
        return prepared.view
    }
    var inspecting = false {
        didSet {
            guard oldValue != inspecting else { return }
            if !inspecting { selection = nil; selectedID = nil; closeLoupe() }
            refresh()
        }
    }

    func restore(_ saved: [ProofDetailPin]) {
        session = UUID()
        detach()
        pins = saved
        refresh()
    }

    func attach(_ stage: ProofStage, area: ProofCrop, width: Int, height: Int) {
        guard area.width > 0, area.height > 0, width > 0, height > 0 else { detach(); return }
        pins.removeAll { !area.encloses($0.crop) }
        if let prior = region, prior.area != area {
            session = UUID()
            if let selection, !area.encloses(selection) { self.selection = nil; selectedID = nil; closeLoupe() }
        }
        self.stage = stage
        region = ProofDetailRegion(area: area, width: width, height: height)
        for image in stage.images {
            image.onDetail = { [weak self] in self?.inspect(at: $0) }
            image.onDetailMove = { [weak self, weak image] dx, dy in
                guard let self, let region else { return }
                guard let selection else { inspectCenter(); return }
                let moved = region.move(selection, dx: dx, dy: dy)
                if moved != selection { select(moved) }
                if let image, let rect = image.detailRect {
                    image.scrollToVisible(NSRect(x: rect.midX * image.bounds.width,
                                                 y: rect.midY * image.bounds.height, width: 1, height: 1))
                }
            }
        }
        refresh()
    }

    func detach() {
        inspecting = false
        closeLoupe()
        for image in stage?.images ?? [] {
            image.onDetail = nil
            image.onDetailMove = nil
        }
        stage = nil
        region = nil
    }

    func inspect(at point: NSPoint) {
        guard let region, point.x.isFinite, point.y.isFinite else { return }
        let clamped = NSPoint(x: max(0, min(1, point.x)), y: max(0, min(1, point.y)))
        select(region.crop(at: clamped))
    }

    func inspectCenter() {
        guard let stage else { return }
        // Selecting a header changes the active proof without updating the last panned viewport
        let side = activeSide()
        let index = stage.paired ? (stage.images.indices.first { stage.side(at: $0) == side } ?? 0) : 0
        let image = stage.images[index], rect = image.visibleImageRect
        image.window?.makeFirstResponder(image)
        if rect.isEmpty { inspect(at: NSPoint(x: 0.5, y: 0.5)); return }
        inspect(at: NSPoint(x: rect.midX / image.bounds.width, y: rect.midY / image.bounds.height))
    }

    private func select(_ crop: ProofCrop, id: UUID? = nil) {
        guard region?.area.encloses(crop) == true else { return }
        selection = crop
        selectedID = id ?? pins.first(where: { $0.crop == crop })?.id
        if inspecting { refresh() } else { inspecting = true }
        onInspect()
    }

    func refresh() {
        let rect = selection.flatMap { region?.normalized($0) }
        for image in stage?.images ?? [] {
            image.inspecting = inspecting
            image.detailRect = rect
            image.toolTip = inspecting ? "Click to inspect a detail. Use the arrow keys to move it." : image.tool.instruction
        }
        inspector?.present(pins: pins, selected: selectedID, active: selection != nil)
        guard inspector != nil || loupe != nil, let selection, let region, let area = region.preview(for: selection) else { return }
        do {
            let inputs = try frames()
            guard !inputs.isEmpty, inputs.allSatisfy({ $0.image.width == region.width && $0.image.height == region.height })
            else { throw WorkError("The proof is updating. Select a detail when it finishes.") }
            let tiles = try inputs.map { try $0.detail(in: area) }
            inspector?.present(tiles: tiles)
            loupe?.update(tiles: tiles, crop: selection, source: source(), frames: inputs)
        } catch {
            inspector?.message(failureDetail(error))
            closeLoupe()
        }
    }

    func pin() {
        guard let selection else { return }
        if let existing = pins.first(where: { $0.crop == selection }) { choose(existing); return }
        var index = pins.count + 1
        while pins.contains(where: { $0.name == "Detail \(index)" }) { index += 1 }
        let pin = ProofDetailPin(name: "Detail \(index)", crop: selection)
        replace(pins + [pin], selected: pin.id, action: "Pin Detail")
    }

    func choose(_ pin: ProofDetailPin) { select(pin.crop, id: pin.id) }

    func step(_ amount: Int) {
        guard !pins.isEmpty else { return }
        let start = pins.firstIndex { $0.id == selectedID } ?? (amount > 0 ? -1 : 0)
        choose(pins[(start + amount + pins.count) % pins.count])
    }

    func rename(_ value: String) {
        let name = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        guard !name.isEmpty, let i = pins.firstIndex(where: { $0.id == selectedID }), pins[i].name != name else { return }
        var edited = pins
        edited[i].name = name
        replace(edited, selected: selectedID, action: "Rename Detail")
    }

    func remove() {
        guard let selectedID else { return }
        replace(pins.filter { $0.id != selectedID }, selected: nil, action: "Unpin Detail")
    }

    private func replace(_ edited: [ProofDetailPin], selected: UUID?, action: String) {
        let prior = pins, oldID = selectedID, token = session
        let undo = stage?.window?.undoManager
        undo?.registerUndo(withTarget: self) { target in
            // Undo from a different artwork or crop must leave the current pins alone
            guard target.session == token else { return }
            target.replace(prior, selected: oldID, action: action)
        }
        undo?.setActionName(action)
        pins = edited
        selectedID = selection.flatMap { current in pins.first { $0.id == selected && $0.crop == current }?.id }
        refresh()
        pinsChanged()
    }

    func showLoupe() {
        guard selection != nil else { return }
        if loupe == nil {
            loupe = ProofDetailLoupe(owner: stage?.window)
            loupe?.onClose = { [weak self] in self?.loupe = nil }
        }
        loupe?.showWindow(nil)
        refresh()
    }

    private func closeLoupe() {
        loupe?.close()
        loupe = nil
    }
}
