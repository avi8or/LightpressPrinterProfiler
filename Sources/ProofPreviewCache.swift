import AppKit
import ColorSync

extension WorkICC {
    func paperPreview(_ edit: PaperWhiteEdit?) throws -> WorkICC {
        guard let edit else { return self }
        let bytes = try correctingPaperWhite(edit.lab, name: name + " · Preview")
        return try WorkICC(data: bytes, fallbackName: name)
    }
}

/// Use a new cache for each artwork crop. Gamut flags depend on the profile and shifts also depend on intent and BPC.
final class ProofPreviewCache {
    struct Choice: Hashable {
        var profile: String
        var perceptual: Bool
        var compensation: Bool
    }
    private struct DisplayProof {
        let choice: Choice, paper: Bool, white: Lab?, screen: NSColorSpace, image: CGImage
    }
    struct Failure: Error, Equatable {
        let reason: String, canDisablePaper: Bool
    }
    private var failed = [Int: (choice: Choice, paper: Bool, white: Lab?, screen: NSColorSpace, issue: Failure)]()
    private var displays = [Int: DisplayProof]()
    private var previews = [Int: (source: String, white: Lab, icc: WorkICC)]()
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

    // Only display transforms (including the native detail loupe) see the temporary ICC.
    func displayProfile(side: Int, icc: WorkICC, edit: PaperWhiteEdit?) throws -> WorkICC {
        guard let edit else { return icc }
        if let cached = previews[side], cached.source == icc.digest, cached.white == edit.lab { return cached.icc }
        let preview = try icc.paperPreview(edit)
        previews[side] = (icc.digest, edit.lab, preview)
        return preview
    }

    func clean(side: Int, source: ProofPixels, icc: WorkICC, choice: Choice, paper: Bool, screen: NSColorSpace, preview: PaperWhiteEdit? = nil) throws -> CGImage {
        guard choice.profile==icc.digest else{throw WorkError("The printer profile differs from the reviewed preview. Reopen the proof.")}
        let edit = paper ? preview : nil
        if let cached = displays[side], cached.choice == choice, cached.paper == paper, cached.white == edit?.lab, cached.screen == screen {
            return cached.image
        }
        let display = try displayProfile(side: side, icc: icc, edit: edit)
        let image = try source.render(display, perceptual: choice.perceptual, bpc: choice.compensation, paper: paper, in: screen)
        displays[side] = DisplayProof(choice: choice, paper: paper, white: edit?.lab, screen: screen, image: image)
        return image
    }

    /// Probe the same transform without paper simulation, but leave display and settings to the operator.
    func preview(side: Int, source: ProofPixels, icc: WorkICC, choice: Choice, paper: Bool, screen: NSColorSpace,
                 edit: PaperWhiteEdit?) -> Result<CGImage, Failure> {
        let white = paper ? edit?.lab : nil
        if let prior = failed[side], prior.choice == choice, prior.paper == paper, prior.white == white,
           prior.screen == screen, choice.profile == icc.digest { return .failure(prior.issue) }
        failed[side] = nil
        do {
            return .success(try clean(side: side, source: source, icc: icc, choice: choice, paper: paper, screen: screen, preview: edit))
        } catch {
            let supported = paper && (try? clean(side: side, source: source, icc: icc, choice: choice, paper: false, screen: screen)) != nil
            let reason = !supported && icc.purpose == "Input" && choice.profile == icc.digest
                ? "This input profile describes a camera or scanner. Choose a profile for your printer and paper."
                : failureDetail(error)
            let issue = Failure(reason: reason, canDisablePaper: supported)
            if choice.profile == icc.digest { failed[side] = (choice, paper, white, screen, issue) }
            return .failure(issue)
        }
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
