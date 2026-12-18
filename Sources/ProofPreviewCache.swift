import AppKit
import ColorSync

/// Use a new cache for each artwork crop. Gamut flags depend on the profile and shifts also depend on intent and BPC.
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
    private var sourceReader: ProofLabTransform?
    private var printReader: (choice: Choice, transform: ProofLabTransform)?
    private var measurements = [Choice: Result<ProofHighlightAnalysis, Error>]()
    private var pending = [Choice: BlockOperation]()
    private var retainedChoices = Set<Choice>()
    private let queue: OperationQueue
    // Only the serial measurement queue may touch sourceLab and profiles
    private var sourceLab: [Float]?
    private var profiles = [(digest: String, flags: [UInt8]?)]()

    init(queue: OperationQueue) { self.queue = queue }

    func clean(side: Int, source: ProofPixels, icc: WorkICC, choice: Choice, paper: Bool, screen: NSColorSpace) throws -> CGImage {
        guard choice.profile==icc.digest else{throw WorkError("The printer profile differs from the reviewed preview. Reopen the proof.")}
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
        guard choice.profile == icc.digest else { throw WorkError("The profile changed. Reopen the proof before sampling.") }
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
                guard choice.profile == icc.digest else { throw WorkError("The profile changed. Reopen the proof before measuring shifts.") }
                let original = try self.sourceLab ?? source.lab()
                self.sourceLab = original
                let printed = try source.lab(printedBy: icc, perceptual: choice.perceptual, bpc: choice.compensation)
                if task.isCancelled { throw CancellationError() }
                let shifts = ProofPixels.predictedShifts(original: original, printed: printed)
                if task.isCancelled { throw CancellationError() }
                guard shifts.count == source.width * source.height, shifts.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
                    throw WorkError("The profile returned invalid predicted shifts.")
                }
                if !self.profiles.contains(where: { $0.digest == icc.digest }) {
                    self.profiles.append((icc.digest, source.gamutFlags(for: icc)))
                    if self.profiles.count > 2 { self.profiles.removeFirst() }
                }
                if task.isCancelled { throw CancellationError() }
                return ProofHighlightAnalysis(shifts: shifts, outside: self.profiles.first { $0.digest == icc.digest }?.flags)
            }
            DispatchQueue.main.async { [weak self] in
                // A cancelled request can finish after a new one starts for the same choice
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
