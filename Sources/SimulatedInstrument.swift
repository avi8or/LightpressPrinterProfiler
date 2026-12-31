import AppKit

struct SimulatedInstrument:Equatable {
    enum Reads:String {case strip,patch,xy}
    let id:String,name:String
    let reads:Reads
    /// Fixed-filter readers still support the instrument default
    let conditions:[String]
    let spectral:Bool
    let calibration:String,banner:[String]

    /// TI3 ORIGINATOR shared with mock-chartread.sh
    static let originator="Lightpress Printer Profiler scripted instrument"
    static let unmeasured="These readings came from a simulated instrument."
    static let refusal=unmeasured+" Building a profile requires physical measurements."
    /// The flag describes the saved readings
    static func mismatch(_ simulated:Bool)->String {
        simulated ? "To continue this reading, select a simulated instrument in Settings.":"To continue this reading, turn off simulation in Settings and connect a physical instrument."
    }

    static let all:[SimulatedInstrument]={
        guard let file=Bundle.main.url(forResource:"mock-instruments",withExtension:"tsv"),let text=try? String(contentsOf:file,encoding:.utf8) else{return []}
        return text.split(separator:"\n").filter{!$0.hasPrefix("#")}.compactMap{line in
            let cells=line.split(separator:"\t",omittingEmptySubsequences:false).map(String.init)
            guard cells.count>=6,let reads=Reads(rawValue:cells[2]) else{return nil}
            let filters=ChartAcquisition.modes.filter{cells[3].contains($0.1.last!)}.map(\.0)
            let conditions=filters+[ChartAcquisition.native]
            return SimulatedInstrument(id:cells[0],name:cells[1],reads:reads,conditions:conditions,spectral:cells[4]=="yes",calibration:cells[5],
                                       banner:cells.count>6 ? cells[6].split(separator:"|").map(String.init):[])
        }
    }()
    /// Missing mock executables must fail before the caller can select a real reader
    func program(_ tool:String)throws->URL {
        guard let url=Bundle.main.url(forResource:"mock-"+tool,withExtension:"sh") else{throw WorkError("The simulated instrument is missing from the app.")}
        return url
    }
    var environment:[String:String] {["LIGHTPRESS_MOCK_INSTRUMENT":id]}
    var notice:String {Self.notice(name)}
    static func notice(_ name:String)->String {"Simulated instrument: \(name). Readings are marked as simulated. Profiles and saved checks require real measurements."}
}

extension WorkTable {
    var simulationSource:String? {
        switch metadata["ORIGINATOR"] {
        case SimulatedInstrument.originator: return "simulated instrument"
        case "Argyll fakeread": return "Argyll fakeread"
        default: return nil
        }
    }
    var simulated:Bool {simulationSource != nil}
}

final class SimulationNotice:NSView {
    private let words=NSTextField(wrappingLabelWithString:"")
    private var collapsed:NSLayoutConstraint!
    var text:String? {didSet {words.stringValue=text ?? "";isHidden=text==nil;collapsed.isActive=text==nil}}

    init(_ text:String?=nil) {
        super.init(frame:.zero)
        words.font = .systemFont(ofSize:12,weight:.semibold);words.maximumNumberOfLines=2
        words.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        words.translatesAutoresizingMaskIntoConstraints=false;addSubview(words)
        collapsed=heightAnchor.constraint(equalToConstant:0)
        // Let the zero-height constraint win when the banner is hidden
        let top=words.topAnchor.constraint(equalTo:topAnchor,constant:6),bottom=words.bottomAnchor.constraint(equalTo:bottomAnchor,constant:-6)
        top.priority = .defaultHigh;bottom.priority = .defaultHigh
        NSLayoutConstraint.activate([top,bottom,words.leadingAnchor.constraint(equalTo:leadingAnchor,constant:20),words.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-20)])
        setAccessibilityElement(true);setAccessibilityRole(.staticText);setAccessibilityLabel("Simulated instrument notice")
        defer{self.text=text}
    }
    required init?(coder:NSCoder) {fatalError("init(coder:) is not used")}
    override func accessibilityValue()->Any? {text}
    override func draw(_ dirtyRect:NSRect) {
        NSColor.systemOrange.withAlphaComponent(0.22).setFill();bounds.fill()
    }
}
