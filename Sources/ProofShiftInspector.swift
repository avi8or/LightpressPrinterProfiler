import SwiftUI

final class ProofShiftHost: NSHostingView<ProofShiftInspector> {
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if newSize.width > 0, newSize.width != rootView.contentWidth {
            rootView.contentWidth = newSize.width
        }
    }
}

/// Full-crop statistics retain logical A and B order regardless of pane order or band isolation
struct ProofShiftInspector: View {
    @ObservedObject var model: ProofOverlayControls
    let visible: [Int]
    let analysis: (Int) -> ProofHighlightAnalysis?
    let status: (Int) -> String?
    let showingHighlights: Bool
    private var metric:ProofOverlayMetric {showingHighlights ? model.metric:.shift}
    private var sides:[Int] {
        if metric == .shift {
            if let source=model.bands.shift.sharedSource,showingHighlights {return [source == .b ? 1:0]}
            return visible
        }
        return [metric == .difference || model.side != .b ? 0:1]
    }
    var contentWidth: CGFloat?
    @Environment(\.colorScheme) private var scheme

    private func tint(_ index: Int) -> Color {
        if scheme == .dark {
            return index == 0 ? Color(red:0.49,green:0.76,blue:1) : Color(red:1,green:0.76,blue:0.51)
        }
        return index == 0 ? Color(red:0.02,green:0.34,blue:0.70) : Color(red:0.58,green:0.29,blue:0.04)
    }
    private func name(_ index: Int) -> String {
        if metric == .difference {return "A–B"}
        if metric == .flags {return model.side.rawValue}
        return index == 0 ? "A":"B"
    }
    private func cutoff(_ index:Int)->Double {metric == .shift ? model.shiftCutoff(for:index):model.threshold}
    private var series: [ProofShiftTrace] {
        sides.compactMap { i in
            guard let data = analysis(i)?.distribution, data.total>0 else {return nil}
            return ProofShiftTrace(side:i, data:data, cutoff:model.shiftCutoff(for:i), tint:tint(i))
        }
    }
    private var comparison:String {metric == .shift && model.inclusive ? "≥ ":"> "}

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(metric == .shift ? "Predicted shift":metric.title).font(.system(size:15,weight:.semibold)).fixedSize(horizontal:false,vertical:true)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if metric != .flags {Text(metric.unit).foregroundStyle(.secondary)}
            }
            Text(metric.detail)
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if metric == .shift,!series.isEmpty {
                HStack(spacing:16) {
                    ForEach(series) { trace in
                        HStack(spacing:5) {
                            Path { p in p.move(to:.init(x:0,y:4)); p.addLine(to:.init(x:20,y:4)) }
                                .stroke(trace.tint, style:trace.style)
                                .frame(width:20,height:8).accessibilityHidden(true)
                            Text(name(trace.side)).fontWeight(.semibold)
                        }
                    }
                }
                ProofShiftHistogram(traces:series).frame(height:74)
                HStack(spacing:0) {
                    ForEach([0,5,10,15],id:\.self) { n in
                        if n != 0 {Spacer()}
                        Text(n == 15 ? "15+":String(n))
                    }
                }.font(.caption).foregroundStyle(.secondary)
            }
            ForEach(sides,id:\.self) { i in
                if let message=status(i) {
                    Text(name(i)+" · "+message).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal:false,vertical:true)
                } else if analysis(i)?.distribution.total == 0 {
                    Text(name(i)+" · No preview pixels").foregroundStyle(.secondary)
                }
            }
            if !series.isEmpty {
                Divider()
                statistics
            }

        }
        .controlSize(.small)
        .frame(width:contentWidth,alignment:.leading)
        .fixedSize(horizontal:false,vertical:true)
    }

    @ViewBuilder private var statistics: some View {
        Grid(alignment:.trailing,horizontalSpacing:8,verticalSpacing:6) {
            GridRow {
                Text("Full crop").gridColumnAlignment(.leading)
                ForEach(sides,id:\.self){i in Text(name(i)).foregroundStyle(tint(i))}
            }.fontWeight(.semibold)
            if metric != .flags {
                GridRow {
                    Text("Median")
                    ForEach(sides,id:\.self){i in formatted(analysis(i)?.distribution.median)}
                }
                GridRow {
                    Text("95th pct.")
                    ForEach(sides,id:\.self){i in formatted(analysis(i)?.distribution.percentile95)}
                }
                GridRow {
                    Text("Cutoff")
                    ForEach(sides,id:\.self){i in
                        Text(comparison+cutoff(i).formatted(.number.precision(.fractionLength(0...3))))
                            .help(cutoff(i).formatted())
                            .accessibilityLabel(name(i)+" cutoff "+comparison+cutoff(i).formatted()+" "+metric.unit)
                    }
                }
            }
            GridRow {
                Text(metric == .flags ? "Flagged":"Qualifying")
                ForEach(sides,id:\.self){i in
                    if let data=analysis(i)?.distribution,data.total>0 {
                        let count=metric == .shift ? model.qualifyingCount(data,side:i):data.count(atOrAbove:metric == .flags ? 1:Double(Float(model.threshold).nextUp))
                        let pixels="\(count.formatted()) of \(data.total.formatted()) \(data.total == 1 ? "preview pixel":"preview pixels") across the full crop"
                        Text(ProofOverlayControls.share(Double(count)/Double(data.total)))
                            .help(pixels)
                            .accessibilityLabel(name(i)+", "+pixels)
                    } else {Text("—")}
                }
            }.fontWeight(.medium)
        }.font(.callout).monospacedDigit().frame(maxWidth:.infinity,alignment:.leading)
        if metric == .shift,series.contains(where:{$0.data.overflow>0}) {
            let counts=series.map{name($0.side)+" "+$0.data.overflow.formatted()}.joined(separator:" · ")
            Text("≥ 15 ΔE00 · "+counts+" px").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                .help("Pixel counts in the last histogram bin")
                .fixedSize(horizontal:false,vertical:true)
        }
    }
    private func formatted(_ value:Double?)->Text {
        Text(value?.formatted(.number.precision(.fractionLength(1))) ?? "—")
    }
}

private struct ProofShiftTrace:Identifiable {
    var id:Int {side}
    let side:Int, data:ProofShiftDistribution, cutoff:Double, tint:Color
    var style:StrokeStyle {StrokeStyle(lineWidth:1.75,lineJoin:.round,dash:side == 0 ? [] : [5,3])}
}

private struct ProofShiftHistogram:View {
    let traces:[ProofShiftTrace]
    var body:some View {
        Canvas { c, size in
            let peak=CGFloat(max(1,traces.compactMap{$0.data.bins.max()}.max() ?? 0))
            let height=size.height-2
            for i in 0...3 {
                let x=CGFloat(i)*size.width/3
                var grid=Path()
                grid.move(to:.init(x:x,y:0));grid.addLine(to:.init(x:x,y:height))
                c.stroke(grid,with:.color(.secondary.opacity(0.22)),lineWidth:1)
            }
            for trace in traces {
                let x=min(1,trace.cutoff/Double(ProofShiftDistribution.limit))*size.width
                c.fill(Path(CGRect(x:x,y:0,width:size.width-x,height:height)),with:.color(trace.tint.opacity(0.06)))
                var line=Path()
                for (i,count) in trace.data.bins.enumerated() {
                    let point=CGPoint(x:CGFloat(i)*size.width/CGFloat(trace.data.bins.count-1),
                                      y:1+height*(1-CGFloat(count)/peak))
                    if i==0 {line.move(to:point)} else {line.addLine(to:point)}
                }
                c.stroke(line,with:.color(trace.tint),style:trace.style)
                var rule=Path()
                rule.move(to:.init(x:x,y:0));rule.addLine(to:.init(x:x,y:size.height))
                c.stroke(rule,with:.color(trace.tint.opacity(0.85)),style:trace.style)
            }
        }
        .accessibilityElement(children:.ignore)
        .accessibilityLabel("Predicted shift distribution, equal pixel count scale. Last bin includes all pixels at or above 15 ΔE00.")
    }
}
