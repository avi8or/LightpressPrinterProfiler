import Foundation

enum ArgyllCalibrationPrompt {
    // instappsup.c splits the light trap and adapter alternatives across two lines
    static func join(_ prior:String,_ line:String)->String {
        if line.hasPrefix("and distant from ") || line.hasPrefix("or place on the calibration reference") {return prior+" "+line}
        return line
    }
    static func adapter(_ detail:String)->(title:String,advice:String)? {
        if detail.localizedCaseInsensitiveContains("polarization filter should be fitted") {
            return ("Fit the M3 polarizer","Attach the polarizer, place the reader on its white tile and calibrate before reading.")
        }
        if detail.localizedCaseInsensitiveContains("standard adapter should be fitted") || detail.localizedCaseInsensitiveContains("standard surface measurement adapter should be fitted") {
            return ("Fit the standard adapter","Remove the polarizer for M0, M1 or M2. Fit the standard adapter and calibrate on the white tile.")
        }
        return nil
    }
}

struct InstrumentCapabilities {
    let family:String?
    let spectral:Bool?
    let conditions:[String]

    init(device:String?,simulation:SimulatedInstrument?=nil,polarised:Bool?=nil) {
        let name=simulation?.name ?? device ?? ""
        let family=InstrumentDriver.family(name)
        self.family=family
        // Even -Fn invokes the filter setter, available only in ArgyllCMS 3.5.0’s i1pro3 and ss drivers
        let filters:[String]
        switch family {
        case "i1pro3":
            // Argyll lists both apertures as “X-Rite i1 Pro 3” until it opens the device.
            let offerM3=polarised ?? name.lowercased().filter{$0.isLetter || $0.isNumber}.contains("i1pro3")
            filters=["M0","M1","M2"]+(offerM3 ? ["M3"]:[])
        case "ss":filters=["M0","M2","M3"]
        default:filters=[]
        }
        conditions=[ChartAcquisition.native]+filters.filter{simulation?.conditions.contains($0) ?? true}
        if let simulation {spectral=simulation.spectral}
        else {
            switch family {
            case "dtp20","dtp22","dtp41","ss","i1pro","i1pro3","munki","specbos","ex1":spectral=true
            case "dtp51","smcube","kleink10","dtp92","i1d3","i1disp","huey","spydX2","spydX","spyd2","hcfr","colorhug":spectral=false
            default:spectral=nil
            }
        }
    }

    /// A plain serial port does not name its reader, so a SpectroScan is recognized from the earlier readings or the chart
    init(device:String?,simulation:SimulatedInstrument?,chart:WorkTable?,prior:WorkTable?) {
        let recorded=(prior ?? chart)?.metadata["TARGET_INSTRUMENT"]
        let unnamed=device.map{$0.hasPrefix("/dev/") && InstrumentDriver.family($0)==nil} ?? false
        // Other families stay unconfirmed, since an i1Pro 3 chart would otherwise default an unrelated reader to M1
        let known=unnamed && recorded.flatMap(InstrumentDriver.family)=="ss"
        self.init(device:known ? recorded:device,simulation:simulation)
    }

    var supportsReverse:Bool {family=="i1pro" || family=="i1pro3" || family=="munki"}
    var defaultCondition:String {conditions.contains("M1") ? "M1":ChartAcquisition.native}
    var previewCondition:String? {family==nil ? nil:defaultCondition}
    static let m3Unavailable="This reader cannot use M3. Check the reader in Settings › Measuring. For the i1Pro 3 family, M3 requires the Plus model and its polarizer."
    static func rejectedM3(_ mode:String,output:String)->Bool {
        mode=="M3" && output.localizedCaseInsensitiveContains("setting requested filter not supported by instrument")
    }
    static func reportsUVCut(_ table:WorkTable)->Bool {table.metadata["INSTRUMENT_FILTER"]?.uppercased()=="UVCUT"}
    /// An i1Pro built with a UV-cut filter always measures M2 but refuses -Fu
    func hasBuiltInFilter(for mode:String,continuing prior:WorkTable?)->Bool {
        mode=="M2" && family=="i1pro" && prior.map(Self.reportsUVCut)==true
    }
    func spotCondition(_ requested:String,manual:String?,polarised:Bool?)->String {
        for choice in [requested,manual].compactMap({$0}) where conditions.contains(choice) && (choice != "M3" || polarised != false) {
            return choice
        }
        return defaultCondition
    }
}
