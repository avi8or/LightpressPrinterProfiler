import Foundation

/// Follow the line’s original positions because the shared sample list deduplicates pixels across drawings
struct ProofTransitionSeries {
    struct Segment {
        let position: Int
        let fromRow: Int
        let toRow: Int
        let from: ProofPoint
        let to: ProofPoint
        let original: Double
        let a: Double
        let b: Double
        let sameA: Bool
        let sameB: Bool

        var range: String { "\(position + 1)–\(position + 2)" }

        var caption: String {
            var text = "Pixels (\(from.x), \(from.y)) and (\(to.x), \(to.y))"
            if sameA || sameB {
                text += "   ·   Same device RGB on " + (sameA && sameB ? "A and B" : sameA ? "A" : "B")
            }
            return text
        }
    }

    let lineIndex: Int
    let positionCount: Int
    let repeated: Int
    let segments: [Segment]

    init?(marks: [ProofMark], selection: ProofDrawing?, samples: [TransitionSample]) {
        let index: Int
        switch selection {
        case .mark(let i): index = i
        case .pin: return nil
        case nil:
            guard let first = marks.firstIndex(where: { $0.kind == .line }) else { return nil }
            index = first
        }
        guard marks.indices.contains(index), marks[index].kind == .line else { return nil }
        lineIndex = index
        var line = marks[index]
        let exclusions = line.excluded ?? []
        let removed = max(0, line.omitted ?? 0)
        line.excluded = nil
        line.omitted = nil
        // Exclusions index distinct pixel positions after rounding collapses repeats
        let positions = line.points
        repeated = max(0, line.count - positions.count)
        let visible = positions.dropLast(removed)
        positionCount = visible.count
        let rows = Dictionary(uniqueKeysWithValues: samples.enumerated().map { ($0.element.point, $0.offset) })
        var result = [Segment]()
        for position in visible.indices.dropFirst() {
            guard !exclusions.contains(position - 1), !exclusions.contains(position),
                  let left = rows[visible[position - 1]], let right = rows[visible[position]] else { continue }
            let start = samples[left], end = samples[right]
            result.append(Segment(
                position: position - 1, fromRow: left, toRow: right, from: start.point, to: end.point,
                original: workDE00(start.artwork, end.artwork),
                a: workDE00(start.predictions[0], end.predictions[0]),
                b: workDE00(start.predictions[1], end.predictions[1]),
                sameA: start.recipes[0] == end.recipes[0], sameB: start.recipes[1] == end.recipes[1]
            ))
        }
        segments = result
    }
}
