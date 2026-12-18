import Foundation

enum ArgyllCalibrationPrompt {
    // instappsup.c splits the light trap and adapter alternatives across two lines
    static func join(_ prior:String,_ line:String)->String {
        if line.hasPrefix("and distant from ") || line.hasPrefix("or place on the calibration reference") {return prior+" "+line}
        return line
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
            let supportsPolarisation=polarised ?? name.localizedCaseInsensitiveContains("plus")
            filters=["M0","M1","M2"]+(supportsPolarisation ? ["M3"]:[])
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

    var supportsReverse:Bool {family=="i1pro" || family=="i1pro3" || family=="munki"}
    var defaultCondition:String {conditions.contains("M1") ? "M1":ChartAcquisition.native}
    func spotCondition(_ requested:String,manual:String?,polarised:Bool?)->String {
        for choice in [requested,manual].compactMap({$0}) where conditions.contains(choice) && (choice != "M3" || polarised != false) {
            return choice
        }
        return defaultCondition
    }
}
