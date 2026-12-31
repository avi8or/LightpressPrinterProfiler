import AppKit
import Combine

enum ProofOverlayMetric:String,CaseIterable,Codable {
    case flags="Out-of-gamut pixels",shift="Predicted color shift",difference="Difference between A and B",roundTrip="Transform round-trip error"
    // Saved comparisons encode the raw metric names
    var title:String { self == .flags ? "Gamut Analysis" : rawValue }
    var unit:String {self == .shift ? "ΔE00":"ΔE*ab"}
    var thresholdRange:ClosedRange<Double> {0...(self == .shift ? 100:400)}
    var detail:String {switch self {
    case .flags:return "Colors flagged by the printer profile’s gamut check."
    case .shift:return "Original artwork and predicted print, relative to paper white."
    case .difference:return "Matching pixels of A and B, each relative to its paper white."
    case .roundTrip:return "Relative colorimetric conversion through the profile and back."
    }}
}
enum ProofOverlaySide:String,CaseIterable,Codable {case a="A",b="B",either="Either side",both="Both sides"}
struct ProofOverlaySettings:Codable {
    var metric=ProofOverlayMetric.shift,side=ProofOverlaySide.a
    var thresholds:[ProofOverlayMetric:Double]=[.shift:5,.difference:2,.roundTrip:3]
    var graded=true,customBands=true
    var eachProof:Bool?=true
    var unlinkedB:Double?
    var configurations:[ProofOverlayMetric:ProofBandConfiguration]?
}

struct ProofBandConfiguration:Codable,Equatable {
    var a:ProofBands,b:ProofBands
    var first=[2,2],linked=true,includeTail=true
    var inclusive:Bool
    var sharedSource:ProofOverlaySide?
    var mode=ProofHighlightMode.allShifts
    var treatment=ProofBandTreatment.magnitude
    var tint=ProofTint(.magenta)

    init(_ metric:ProofOverlayMetric,defaults:UserDefaults) {
        a=ProofBands.defaults(for:metric);b=a
        inclusive=metric == .shift
        if metric == .shift {
            a=ProofBands.load(from:defaults)
            b=defaults.object(forKey:"ProofHighlightBandsB")==nil ? a:ProofBands.load(from:defaults,key:"ProofHighlightBandsB")
            linked = !defaults.bool(forKey:"ProofHighlightBandsUnlinked")
            if linked {b=b.takingStarts(from:a)}
            includeTail = !defaults.bool(forKey:"ProofHighlightHideTail")
            if let saved=(defaults.object(forKey:"ProofHighlightMode") as? Int).flatMap(ProofHighlightMode.init) {mode=saved}
            if let saved=(defaults.object(forKey:"ProofHighlightTreatment") as? Int).flatMap(ProofBandTreatment.init) {treatment=saved}
            if let data=defaults.data(forKey:"ProofHighlightTint"),let saved=try? JSONDecoder().decode(ProofTint.self,from:data),saved.valid {tint=saved}
            if let saved=defaults.array(forKey:"ProofHighlightFirstBands") as? [Int],saved.count==2 {first=saved}
            first[0]=max(0,min(first[0],a.starts.count-1))
            first[1]=linked ? first[0]:max(0,min(first[1],b.starts.count-1))
        }else if let data=defaults.data(forKey:metric.rawValue+" bands"),
                 let saved=try? JSONDecoder().decode(Self.self,from:data),saved.valid(for:metric) {
            self=saved
        }
    }
    func valid(for metric:ProofOverlayMetric)->Bool {
        first.count==2 && a.starts.indices.contains(first[0]) && b.starts.indices.contains(first[1]) &&
        (!linked || (a.starts==b.starts && first[0]==first[1])) && tint.valid &&
        (metric == .shift || (linked && !inclusive && sharedSource==nil && mode == .allShifts))
    }
    func save(_ metric:ProofOverlayMetric,to defaults:UserDefaults) {
        if metric == .shift {
            a.save(to:defaults);b.save(to:defaults,key:"ProofHighlightBandsB")
            defaults.set(first,forKey:"ProofHighlightFirstBands")
            defaults.set(!linked,forKey:"ProofHighlightBandsUnlinked")
            defaults.set(!includeTail,forKey:"ProofHighlightHideTail")
            defaults.set(mode.rawValue,forKey:"ProofHighlightMode");defaults.set(treatment.rawValue,forKey:"ProofHighlightTreatment")
            if let data=try? JSONEncoder().encode(tint) {defaults.set(data,forKey:"ProofHighlightTint")}
        }else if let data=try? JSONEncoder().encode(self) {
            defaults.set(data,forKey:metric.rawValue+" bands")
        }
    }
    mutating func migrate(_ settings:ProofOverlaySettings,metric:ProofOverlayMetric) {
        if metric == .shift && settings.customBands {
            // This format never saved a treatment or tint, and reopened with these
            mode=settings.eachProof==true ? .allShifts:.outsideGamut;treatment = .magnitude;tint=ProofTint(.magenta)
            return
        }
        let cutoff=settings.thresholds[metric].flatMap{metric.thresholdRange.contains($0) ? $0:nil} ?? ProofOverlaySettings().thresholds[metric]!
        var second=cutoff
        if metric == .shift {
            inclusive=settings.eachProof == true
            if !inclusive {sharedSource=settings.side == .b ? .b:.a}
            if inclusive,let unlinked=settings.unlinkedB,metric.thresholdRange.contains(unlinked) {
                linked=false;second=unlinked
            }else{linked=true}
            // Proofs saved before these choices were remembered keep the look they were saved with
            mode = .allShifts;treatment = .magnitude;tint=ProofTint(.magenta)
        }
        a=a.inserting(cutoff)
        b=linked ? b.takingStarts(from:a):b.inserting(second)
        first=[a.starts.firstIndex(of:cutoff)!,b.starts.firstIndex(of:second)!]
        includeTail=true
    }
}

final class ProofOverlayControls:ObservableObject {
    let objectWillChange=ObservableObjectPublisher()
    let bands:ProofHighlightInspector
    private(set) var metric=ProofOverlayMetric.shift
    private(set) var side=ProofOverlaySide.a
    var result=""
    var available=false
    weak var undoManager:UndoManager?
    var changed:()->Void={}
    init(defaults:UserDefaults = appPreferences){bands=ProofHighlightInspector(defaults:defaults)}
    var inclusive:Bool {bands.shift.inclusive}
    var threshold:Double {bands.cutoff(for:0)}
    func shiftCutoff(for index:Int)->Double {bands.shiftCutoff(for:index)}
    func qualifyingCount(_ distribution:ProofShiftDistribution,side index:Int)->Int {
        let boundary=shiftCutoff(for:index)
        return distribution.count(atOrAbove:inclusive ? boundary:Double(Float(boundary).nextUp))
    }
    static func share(_ fraction:Double)->String {
        if fraction>0 && fraction<0.001 {return "<0.1%"}
        return fraction.formatted(.percent.precision(.fractionLength(1)))
    }
    var settings:ProofOverlaySettings {
        get{
            let shift=bands.shift
            var saved=ProofOverlaySettings(metric:metric,side:side)
            for (key,value) in bands.configurations {saved.thresholds[key]=value.a.starts[value.first[0]]}
            saved.eachProof=shift.sharedSource==nil
            saved.unlinkedB=shift.linked ? nil:shift.b.starts[shift.first[1]]
            saved.configurations=bands.configurations
            return saved
        }
        set{restore(newValue)}
    }
    /// Without saved settings, a proof starts with the last style used
    func restore(_ saved:ProofOverlaySettings?) {
        undoManager?.removeAllActions(withTarget:bands)
        metric=saved?.metric ?? .shift;side=saved?.side ?? .a
        bands.restore(saved)
        available=false;result=""
        objectWillChange.send()
    }
    func shareShift(_ source:ProofOverlaySide?){
        var config=bands.shift;config.sharedSource=source
        // Leaving a legacy shared mask migrates it to inclusive thresholds for each proof
        if source==nil {config.inclusive=true}
        bands.setDisplay(config,undo:undoManager)
    }
    func choose(_ next:ProofOverlayMetric,source:ProofOverlaySide?=nil){
        metric=next
        if let source {side=source}
        if metric != .flags,side == .either || side == .both {side = .a}
        bands.activate(next)
        objectWillChange.send()
        changed()
    }
}
