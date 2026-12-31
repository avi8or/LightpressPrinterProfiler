import AppKit

func verifyProofTransitionSegments() throws {
    func check(_ result: Bool, _ reason: String) throws {
        if !result { throw WorkError("Proof transition: " + reason) }
    }
    func at(_ x: Int) -> ProofPoint { ProofPoint(x: x, y: 10) }
    func sample(_ x: Int) -> TransitionSample {
        let artwork = Lab(l: Double(40 + x * 4), a: 12, b: 6)
        let ink = Lab(l: 38, a: 10, b: 6)
        return TransitionSample(point: at(x), source: [Float(x) / 10], artwork: artwork,
                                recipes: [[0.3, 0.2, 0.1], [Double(x) / 10, 0.1, 0.2]],
                                predictions: [ink, artwork])
    }
    let line = ProofMark(kind: .line, from: at(0), to: at(6), count: 7, omitted: 1, excluded: [2])
    let area = ProofMark(kind: .area, from: at(0), to: at(6), count: 3)
    let other = ProofMark(kind: .line, from: at(6), to: at(2), count: 5)
    let samples = [2, 4, 3, 0, 1, 5, 6].map(sample)
    func series(_ drawing: ProofDrawing) -> ProofTransitionSeries? {
        ProofTransitionSeries(marks: [area, line, other], selection: drawing, samples: samples)
    }
    try check(series(.pin(0)) == nil && series(.mark(0)) == nil, "points and area rows stay disconnected")
    guard let selected = series(.mark(1)), let first = selected.segments.first else {
        throw WorkError("Missing selected transition line.")
    }
    try check(selected.segments.map(\.position) == [0, 3, 4], "omit the tail and break at a gap")
    try check(first.fromRow == 3 && first.toRow == 4 && first.from == at(0) && first.to == at(1),
              "map back to precisely the two source rows")
    try check(first.original > 0 && first.a == 0 && first.b == first.original && first.sameA && !first.sameB,
              "compare neighboring samples in the original and both predictions independently")
    let evidence = TransitionEvidence(samples, side: 0, support: [], lineSegments: selected.segments)
    try check(evidence.rows[0][6] == "—" && evidence.rows[2][7] == "—" && evidence.rows[4][7] == "0.000",
              "measured rows belong to actual segments, including a valid zero difference")
    let disconnected = TransitionEvidence(samples, side: 1, support: [], lineSegments: [])
    try check(disconnected.rows.allSatisfy { $0[6] == "—" && $0[7] == "—" },
              "no neighboring values for an unordered ledger")
    try check(series(.mark(2))?.segments.map(\.from) == [6, 5, 4, 3].map(at), "honor line direction and selection")
    let repeated = ProofMark(kind: .line, from: at(0), to: at(1), count: 9)
    let short = ProofTransitionSeries(marks: [repeated], selection: nil, samples: samples)
    try check(short?.repeated == 7 && short?.segments.count == 1, "count repeated positions once")
    let gap = ProofMark(kind: .line, from: at(0), to: at(2), count: 3, excluded: [1])
    try check(ProofTransitionSeries(marks: [gap], selection: nil, samples: samples)?.segments.isEmpty == true,
              "two isolated endpoints do not form a segment")
}

func verifyProofTransitionSelection(in ledger: WorkGrid) throws {
    guard let content = ledger.window?.contentView,
          let table = descendants(content, NSTableView.self).first(where: { $0.identifier?.rawValue == "proofTransitionSegments" }),
          table.numberOfRows == 3, table.tableColumns.map(\.title) == ["Segment", "Original", "A", "B"],
          table.selectedRow == 0, ledger.table.selectedRowIndexes == IndexSet([1, 2]) else {
        throw WorkError("Transition table must start on the first line segment, skipping the separate pin.")
    }
    try verifyCenteredTableLabels(table, row: 0, columns: table.tableColumns.map { $0.identifier.rawValue })
    table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
    guard ledger.table.selectedRowIndexes == IndexSet([3, 4]) else {
        throw WorkError("The last segment must select precisely its two endpoint rows.")
    }
}
