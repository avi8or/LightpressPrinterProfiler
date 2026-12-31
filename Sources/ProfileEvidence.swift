import Foundation

/// A navigation save alone leaves the current measurement comparison valid
struct ProfileEvidence:Equatable {
    let project:UUID
    let condition:[String:String]
    let selected:String?,chartID:UUID?,reference:ProfileProject.GeneratedReference?
    let readings:[String:String]?,assignments:[String:String]?,tools:[Int:ProfileProject.ToolInputs]?
    let confirmedPrints:[String:UUID]?,jobs:[PrintJobSnapshot]?
    let chart:ProjectChart?,companions:[WorkFile]?,extra:[WorkFile]?
    let folders:[URL],revisions:[ProjectRevision]
    let baseline:ProjectRevision?,refining:String?
    private(set) var records:[URL:LinkedAsset.Stamp]
    init(_ p:ProfileProject,baseline:ProjectRevision?=nil,refining:String?=nil,packages:[URL]=[],owner:URL?=nil){
        let files=packages.map{$0.appendingPathComponent("work.json")}+[owner].compactMap{$0}
        records=Dictionary(uniqueKeysWithValues:files.compactMap{file in LinkedAsset.Stamp(file).map{(file,$0)}})
        project=p.id;condition=p.condition;selected=p.activeTarget;chartID=p.activeChartID;reference=p.activeGeneratedReference
        readings=p.measurementSelection;assignments=p.readingTargets;tools=p.toolInputs
        confirmedPrints=p.confirmedPrints;jobs=p.printJobs
        chart=p.chart;companions=p.chartCompanions;extra=p.extraReadings
        folders=p.targets;revisions=p.revisions
        self.baseline=baseline;self.refining=refining
    }

    // Registration refreshes Profiles before the saving inspector receives its dated result
    mutating func includeSavedCheck(_ saved:LibraryRegistration){
        guard saved.work.record.checked != nil,saved.work.record.project==project else{return}
        let url=saved.folder.appendingPathComponent("work.json")
        if records[url]==nil {records[url]=saved.manifest}
    }
}

/// Restoring a missing file changes the evidence, so keep unavailable paths in the comparison
struct ComparisonFiles {
    private struct File {
        let url:URL,stamp:LinkedAsset.Stamp?
    }
    private var files:[File]
    init(_ work:OpenWork,including extra:[URL]=[]) {
        var urls=Set(extra)
        for file in work.record.files where !file.isPage {
            if let slot=work.linkSlots[file.id]{urls.insert(slot)}
            if let url=try? work.url(file){urls.insert(url)}
        }
        files=urls.map{File(url:$0,stamp:LinkedAsset.Stamp($0))}
    }
    mutating func watch(_ url:URL) {files.append(File(url:url,stamp:LinkedAsset.Stamp(url)))}
    var current:Bool {files.allSatisfy{LinkedAsset.Stamp($0.url)==$0.stamp}}
}
