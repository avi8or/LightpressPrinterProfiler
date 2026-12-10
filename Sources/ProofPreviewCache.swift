import AppKit
import ColorSync

/// A cache lives for one decoded artwork crop. Display changes affect the bitmap, while
/// gamut membership depends only on the profile and predicted shifts also depend on intent and BPC.
final class ProofPreviewCache {
    struct Choice: Hashable {
        var profile: String
        var perceptual: Bool
        var compensation: Bool
    }
    private struct DisplayProof {
        let choice: Choice, paper: Bool, screen: NSColorSpace, image: CGImage
    }
    private var displays = [Int: DisplayProof]()
    private var original: (space: NSColorSpace, image: CGImage)?
    private var sourceReader: ColorSyncTransform?
    private var printReader: (choice: Choice, transform: ColorSyncTransform)?
    private var measurements = [Choice: Result<ProofHighlightAnalysis, Error>]()
    private var pending = [Choice: BlockOperation]()
    private var retainedChoices = Set<Choice>()
    private let queue: OperationQueue
    // These two caches are owned by the serial measurement queue.
    private var sourceLab: [Float]?
    private var profiles = [(digest: String, flags: [UInt8]?)]()

    init(queue: OperationQueue) { self.queue = queue }

    func clean(side: Int, source: ProofPixels, icc: WorkICC, choice: Choice, paper: Bool, screen: NSColorSpace) throws -> CGImage {
        if let cached = displays[side], cached.choice == choice, cached.paper == paper, cached.screen == screen {
            return cached.image
        }
        let image = try source.render(icc, perceptual: choice.perceptual, bpc: choice.compensation, paper: paper, in: screen)
        displays[side] = DisplayProof(choice: choice, paper: paper, screen: screen, image: image)
        return image
    }

    func artwork(_ source: ProofPixels, in space: NSColorSpace) throws -> CGImage {
        if let original, original.space == space { return original.image }
        let image = try source.originalImage(in: space)
        original = (space, image)
        return image
    }

    func sample(_ pixel: Int, source: ProofPixels, icc: WorkICC, choice: Choice) throws -> (original: Lab, print: Lab) {
        let reader = try sourceReader ?? source.labTransform()
        sourceReader = reader
        if printReader?.choice != choice {
            printReader = (choice, try source.labTransform(printedBy: icc, perceptual: choice.perceptual, bpc: choice.compensation))
        }
        return try (source.lab(at: pixel, through: reader), source.lab(at: pixel, through: printReader!.transform))
    }

    func keep(_ choices: Set<Choice>) {
        retainedChoices = choices
        measurements = measurements.filter { choices.contains($0.key) }
        for key in Array(pending.keys) where !choices.contains(key) {
            pending.removeValue(forKey: key)?.cancel()
        }
    }

    func result(for choice: Choice) -> Result<ProofHighlightAnalysis, Error>? { measurements[choice] }

    func measure(_ source: ProofPixels, through icc: WorkICC, choice: Choice, ready: @escaping () -> Void) {
        guard pending[choice] == nil, measurements[choice] == nil else { return }
        let task = BlockOperation()
        task.addExecutionBlock { [weak self, weak task] in
            guard let self, let task, !task.isCancelled else { return }
            let result = Result<ProofHighlightAnalysis, Error> {
                let original = try self.sourceLab ?? source.lab()
                self.sourceLab = original
                let printed = try source.lab(printedBy: icc, perceptual: choice.perceptual, bpc: choice.compensation)
                if task.isCancelled { throw CancellationError() }
                let shifts = ProofPixels.predictedShifts(original: original, printed: printed)
                if task.isCancelled { throw CancellationError() }
                if !self.profiles.contains(where: { $0.digest == icc.digest }) {
                    self.profiles.append((icc.digest, source.gamutFlags(for: icc)))
                    if self.profiles.count > 2 { self.profiles.removeFirst() }
                }
                return ProofHighlightAnalysis(shifts: shifts, outside: self.profiles.first { $0.digest == icc.digest }?.flags)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, pending[choice] === task, retainedChoices.contains(choice) else { return }
                pending[choice] = nil
                measurements[choice] = result
                ready()
            }
        }
        pending[choice] = task
        queue.addOperation(task)
    }
}
