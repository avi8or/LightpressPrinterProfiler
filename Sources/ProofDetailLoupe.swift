import AppKit
import ColorSync

struct ProofDetailNative {
    struct View {
        let title: String
        let condition: ProofDetailFrame.Condition?
    }
    let source: ProofDetails.Source
    let crop: ProofCrop
    let views: [View]
    let screen: NSColorSpace

    // Center a bounded tile to keep one backing pixel per source pixel on large originals
    var tile: ProofCrop {
        let w = min(crop.width, 1024), h = min(crop.height, 512)
        return ProofCrop(x: crop.x + (crop.width - w) / 2, y: crop.y + (crop.height - h) / 2, width: w, height: h)
    }

    func render(progress: Progress = Progress(totalUnitCount: 1)) throws -> [ProofDetailTile] {
        guard !progress.isCancelled else { throw CancellationError() }
        let flags: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .fileResourceIdentifierKey]
        var url = source.url
        url.removeAllCachedResourceValues()
        let initial = try url.resourceValues(forKeys: flags)
        let changed = WorkError("The artwork changed. Reopen it to inspect source pixels.")
        guard try OpenWork.stream(url, progress: progress).digest == source.digest else { throw changed }
        guard !progress.isCancelled else { throw CancellationError() }
        let original = try OriginalProofImage(source.url, assumeSRGB: source.assignedSRGB)
        guard crop.fits(original.width, original.height) else { throw changed }
        let samples = try original.values(tile)
        let w = tile.width, h = tile.height
        guard !progress.isCancelled else { throw CancellationError() }
        // The file can change between hashing and decoding, so fetch fresh metadata afterward
        url.removeAllCachedResourceValues()
        let current = try url.resourceValues(forKeys: flags)
        guard current.fileSize == initial.fileSize,
              current.contentModificationDate == initial.contentModificationDate,
              (current.fileResourceIdentifier as? NSObject) == (initial.fileResourceIdentifier as? NSObject)
        else { throw changed }
        return try views.map { view in
            guard !progress.isCancelled else { throw CancellationError() }
            let condition = view.condition
            let transform = try ProofDisplayTransform(source: original.source, printer: condition?.profile,
                                                       perceptual: condition?.perceptual ?? false, bpc: condition?.bpc ?? false,
                                                       paper: condition?.paper ?? false, in: screen)
            let image = try transform.image(width: w, height: h, input: samples, depth: kColorSync32BitFloat,
                                            alpha: 0, rowBytes: w * original.channels * 4)
            return ProofDetailTile(title: view.title, image: image)
        }
    }
}

final class ProofDetailPicture: NSView {
    let image: CGImage
    let native: Bool
    init(_ tile: ProofDetailTile, native: Bool) {
        image = tile.image
        self.native = native
        super.init(frame: .zero)
        // A 1:1 tile can be wider than its pane and would draw over the neighboring rendering
        clipsToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(tile.title + (native ? " at one device pixel per source pixel" : " preview"))
    }
    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    static func rect(for size: CGSize, in backing: CGRect, native: Bool) -> CGRect {
        let scale = native ? 1 : min(backing.width / size.width, backing.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: (backing.midX - w / 2).rounded(), y: (backing.midY - h / 2).rounded(), width: w, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        WorkspacePalette.proofSurround.setFill()
        bounds.fill()
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let size = CGSize(width: image.width, height: image.height)
        let rect = Self.rect(for: size, in: convertToBacking(bounds), native: native)
        context.interpolationQuality = native ? .none : .high
        context.draw(image, in: convertFromBacking(rect))
    }
}

final class ProofDetailLoupe: NSWindowController, NSWindowDelegate {
    var onClose: () -> Void = {}
    private let picker = NSSegmentedControl(labels: ["Preview", "1:1"], trackingMode: .selectOne, target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: "")
    private let strip = workStack([])
    private let queue = OperationQueue()
    private var preview = [ProofDetailTile]()
    private var request: ProofDetailNative?
    private var task: Progress?
    private var last: Identity?
    private struct Identity: Equatable {
        let url: URL, digest: String, assigned: Bool, crop: ProofCrop
        let names: [String], choices: [ProofPreviewCache.Choice?], paper: [Bool]
        let space: NSColorSpace, scale: CGFloat
    }

    init(owner: NSWindow?) {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 996, height: 330),
                            styleMask: [.titled, .resizable, .closable, .utilityWindow], backing: .buffered, defer: false)
        super.init(window: panel)
        if let owner {
            NotificationCenter.default.addObserver(self, selector: #selector(ownerWillClose(_:)),
                                                   name: NSWindow.willCloseNotification, object: owner)
        }
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        panel.isReleasedWhenClosed = false
        panel.title = "Detail Loupe"
        panel.isFloatingPanel = true
        panel.contentMinSize = NSSize(width: 420, height: 210)
        panel.center()
        picker.target = self
        picker.action = #selector(refresh)
        picker.selectedSegment = 0
        picker.setAccessibilityLabel("Detail magnification")
        status.font = .preferredFont(forTextStyle: .callout)
        status.textColor = .secondaryLabelColor
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let header = workStack([picker, status])
        strip.distribution = .fillEqually
        guard let content = panel.contentView else { return }
        for row in [header, strip] {
            row.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(row)
            row.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14).isActive = true
            row.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14).isActive = true
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            strip.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            strip.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14)
        ])
        panel.delegate = self
    }
    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    @objc private func ownerWillClose(_ notification: Notification) { close() }

    func windowWillClose(_ notification: Notification) {
        cancel()
        onClose()
    }
    func windowDidChangeScreen(_ notification: Notification) { refresh() }
    func windowDidChangeBackingProperties(_ notification: Notification) { refresh() }

    func update(tiles: [ProofDetailTile], crop: ProofCrop, source: ProofDetails.Source?, frames: [ProofDetailFrame]) {
        preview = tiles
        request = nil
        if let source, !source.digest.isEmpty, frames.dropFirst().allSatisfy({ $0.condition != nil }) {
            request = ProofDetailNative(source: source, crop: crop, views: frames.map {
                .init(title: $0.title, condition: $0.condition)
            }, screen: window?.screen?.colorSpace ?? .sRGB)
        }
        picker.setEnabled(request != nil, forSegment: 1)
        if request == nil { picker.selectedSegment = 0 }
        refresh()
    }

    private func cancel() {
        task?.cancel()
        task = nil
        last = nil
    }

    @objc private func refresh() {
        guard picker.selectedSegment == 1, let request else {
            cancel()
            present(preview, native: false)
            status.stringValue = request == nil ? "Preview only. Reopen the source to inspect original pixels." : "Fitted preview"
            return
        }
        let space = window?.screen?.colorSpace ?? .sRGB
        let native = ProofDetailNative(source: request.source, crop: request.crop, views: request.views, screen: space)
        let identity = Identity(url: native.source.url, digest: native.source.digest, assigned: native.source.assignedSRGB,
                                crop: native.crop, names: native.views.map(\.title), choices: native.views.map {
            $0.condition.map { .init(profile: $0.profile.digest, perceptual: $0.perceptual, compensation: $0.bpc) }
        }, paper: native.views.map { $0.condition?.paper ?? false }, space: space, scale: window?.backingScaleFactor ?? 1)
        guard identity != last else { return }
        cancel()
        last = identity
        status.stringValue = "Updating from the original…"
        present([], native: true)
        let progress = Progress(totalUnitCount: 1)
        task = progress
        queue.addOperation { [weak self] in
            guard !progress.isCancelled else { return }
            let result = Result { try native.render(progress: progress) }
            DispatchQueue.main.async { [weak self] in
                guard let self, task === progress, !progress.isCancelled else { return }
                task = nil
                switch result {
                case .success(let tiles):
                    present(tiles, native: true)
                    status.stringValue = "One source pixel per display pixel · Centered in each pane"
                case .failure(let error):
                    picker.selectedSegment = 0
                    last = nil
                    present(preview, native: false)
                    status.stringValue = "Showing preview. " + failureDetail(error)
                }
            }
        }
    }

    private func present(_ tiles: [ProofDetailTile], native: Bool) {
        for column in strip.arrangedSubviews { column.removeFromSuperview() }
        for tile in tiles {
            let label = inspectorHeading(tile.title)
            label.toolTip = tile.title
            label.lineBreakMode = .byTruncatingMiddle
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let image = ProofDetailPicture(tile, native: native)
            let column = workStack([label, image], vertical: true)
            column.spacing = 5
            strip.addArrangedSubview(column)
            column.heightAnchor.constraint(equalTo: strip.heightAnchor).isActive = true
            label.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            image.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
    }
}
