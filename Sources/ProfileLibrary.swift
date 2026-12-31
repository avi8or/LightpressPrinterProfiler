import AppKit
import CryptoKit
import SwiftUI

struct CatalogProfile:Equatable {
    enum Source:Int {case project,imported,colorSync}
    var url:URL
    let name:String,source:Source
    var origin:String
    let purpose:String,space:String,version:String
    /// Empty means the ICC digest is unknown. Equal digests can represent distinct revisions.
    var digest=""
    /// Reading comparisons use the standard default. A nil basis leaves the profile’s original measurement conditions unknown.
    var basis:ProfileBasis?
    var occurrence:UUID?
    var installedAt:URL?
    var built=false
    var fileIssue:String?,linkSlot:URL?
    var projectID:UUID?
    var readingName:String?
    var printCalibration:PrintCalibration?
    var paperWhiteEdit:PaperWhiteEdit?
    var measurementMode:String?
    struct SavedProof:Hashable,Encodable {
        let occurrence:UUID?,projectID:UUID?,basis:Data,calibration:Data,measurementMode:String?
        var originalFile:Data?
    }
    var savedProof:SavedProof?
    var canImportRevision:Bool {purpose=="Printer output" && fileIssue==nil && !digest.isEmpty}
    var proofRevision:ProofPair.OutputHistory.Revision {
        if let id=savedProof?.occurrence ?? occurrence {return .occurrence(savedProof?.projectID ?? projectID,id)}
        // The archive needs a stable file identity without disclosing the original path
        return .file(savedProof?.originalFile ?? Data(SHA256.hash(data:Data(url.standardizedFileURL.path.utf8))))
    }
    func verifiedICC()throws->WorkICC {
        if let fileIssue {throw WorkError(fileIssue)}
        let icc=try WorkICC(data:Data(contentsOf:url),fallbackName:url.lastPathComponent)
        guard !digest.isEmpty,digest==icc.digest else{
            throw WorkError(name+" changed on disk. Reopen the profile and review the updated preview before printing or saving.")
        }
        return icc
    }
    func matchesProof(_ item:CatalogProfile)->Bool {
        guard item.fileIssue==nil,item.digest==digest,item.basis==basis,item.printCalibration==printCalibration,item.measurementMode==measurementMode else{return false}
        if identity==item.identity {return true}
        guard let savedProof,let occurrence=savedProof.occurrence else{return false}
        return item.occurrence==occurrence && item.projectID==savedProof.projectID
    }
    var facts:String {purpose+" · "+space.trimmingCharacters(in:.whitespaces)+" · ICC "+version}
}

enum ProfileCatalog {
    static var colorSyncFolders:[(label:String,url:URL)] {
        [("System",URL(fileURLWithPath:"/System/Library/ColorSync/Profiles")),
         ("All users",URL(fileURLWithPath:"/Library/ColorSync/Profiles")),
         ("This user",FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/ColorSync/Profiles"))]
    }
    static func entry(_ url:URL,source:CatalogProfile.Source,origin:String,name:String?=nil,basis:ProfileBasis?=nil,occurrence:UUID?=nil,
                      unreadable:((URL,Error)->Void)?=nil)->CatalogProfile? {
        let icc:WorkICC
        do{icc=try WorkICC(url)}catch{unreadable?(url,error);return nil}
        return CatalogProfile(url:url,name:name ?? icc.name,source:source,origin:origin,purpose:icc.purpose,space:icc.space,version:icc.version,digest:icc.digest,basis:basis,occurrence:occurrence)
    }
    static func scan(_ folders:[(label:String,url:URL)],options:FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles],journal:TaskJournal?=nil,
                     unreadable:((URL,Error)->Void)?=nil)->[CatalogProfile] {
        var found=[CatalogProfile]()
        var checked=0
        for folder in folders {
            guard let files=FileManager.default.enumerator(at:folder.url,includingPropertiesForKeys:nil,options:options,errorHandler:{url,error in
                unreadable?(url,error);return true
            }) else{unreadable?(folder.url,WorkError("Couldn’t list this folder. Check that you can open it in Finder."));continue}
            for case let url as URL in files {
                if journal?.cancellation?.isCancelled==true {return []}
                guard ["icc","icm"].contains(url.pathExtension.lowercased()) else{continue}
                checked+=1
                journal?.phase("Checking ICC profile \(checked) in “"+folder.label+"”")
                if let profile=entry(url,source:.colorSync,origin:folder.label,unreadable:unreadable){found.append(profile)}
            }
        }
        return ordered(found)
    }
    /// Keeps project revisions and distinct occurrence IDs even when their ICC bytes match.
    /// An explicitly opened path must remain selectable beside a project copy.
    static func distinct(_ profiles:[CatalogProfile])->[CatalogProfile] {
        var seen=Set<String>(),identities=Set<CatalogProfile.Identity>()
        return profiles.filter{entry in
            let firstDigest=entry.fileIssue != nil || entry.digest.isEmpty || seen.insert(entry.digest).inserted
            if entry.occurrence != nil || entry.savedProof != nil || entry.source == .imported {
                return identities.insert(entry.identity).inserted
            }
            return firstDigest || entry.source == .project
        }
    }
    static func matching(_ profiles:[CatalogProfile],_ search:String)->[CatalogProfile] {
        let words=search.split(separator:" ")
        guard !words.isEmpty else{return profiles}
        return profiles.filter{profile in
            let text=[profile.name,ProfileBrowser.sourceLabel(profile),profile.facts,profile.url.lastPathComponent,profile.readingName ?? ""].joined(separator:" ")
            return words.allSatisfy{text.localizedCaseInsensitiveContains($0)}
        }
    }
    static func ordered(_ profiles:[CatalogProfile])->[CatalogProfile] {
        profiles.sorted{$0.source.rawValue != $1.source.rawValue ? $0.source.rawValue<$1.source.rawValue:$0.name.localizedStandardCompare($1.name) == .orderedAscending}
    }
}

struct ProfileMeasurements {
    let patches:Int,instrument:String?,mode:String?,paper:Lab?
    let fit:(median:Double,p95:Double,worst:Double)?
    /// `fitIssue` covers conversion failures only, so `fit` and `fitIssue` can both be nil
    let basis:ProfileBasis,fitIssue:String?
    static func header(_ data:Data)->[(String,String)] {
        guard let fields=data.range(of:Data("BEGIN_DATA_FORMAT".utf8)) else{return []}
        let header=data.prefix(upTo:fields.lowerBound)
        guard let text=String(data:header,encoding:.utf8) ?? String(data:header,encoding:.isoLatin1) else{return []}
        var values=[String:String]()
        for line in text.split(whereSeparator:\.endsRow) {
            guard let words=try? WorkTable.words(line),words.count>1 else{continue}
            values[words[0]]=words.dropFirst().joined(separator:" ")
        }
        return ["DESCRIPTOR","ORIGINATOR","CREATED","DEVICE_CLASS","COLOR_REP","TARGET_INSTRUMENT","INSTRUMENT_TYPE_SPECTRAL"].compactMap{key in values[key].map{(key,$0)}}
    }
    init?(_ icc:WorkICC,training:Data?,basis:ProfileBasis = .standard,mode recorded:String?=nil,job:TaskJournal?=nil){
        guard let training,let table=(try? WorkTable.read(training))?.first,!table.rows.isEmpty else{return nil}
        patches=table.rows.count
        instrument=table.metadata["TARGET_INSTRUMENT"]
        mode=ChartAcquisition.declaredMode(table) ?? recorded
        self.basis=basis
        // Camera and display characterization data can describe an ICC without being a printer check.
        if icc.purpose != "Printer output",table.explicitlyEmissive {
            fit=nil;paper=nil;fitIssue=nil
            return
        }
        let measured:WorkTable?
        do{measured=try table.under(basis,bytes:training,mode:recorded,job:job);fitIssue=nil}catch{measured=nil;fitIssue=failureDetail(error)}
        if let measured,let map=ColumnMap.standard(measured),let check=try? ProfileCheck(icc,table:measured,mapping:map,basis:basis),let worst=check.rows.first?.error {
            fit=(check.median,check.p95,worst)
            let channels=PrinterChannels(rawValue:icc.space.trimmingCharacters(in:.whitespaces))
            let blank=((try? map.samples(measured)) ?? []).filter{channels?.isDeviceWhite($0.rgb)==true}.map(\.lab),n=Double(blank.count)
            paper=blank.isEmpty ? nil:Lab(l:blank.map(\.l).reduce(0,+)/n,a:blank.map(\.a).reduce(0,+)/n,b:blank.map(\.b).reduce(0,+)/n)
        }else{fit=nil;paper=nil}
    }
    var patchLine:String {patches.formatted(.number.grouping(.automatic))+(patches==1 ? " patch":" patches")+(instrument.map{"\n"+$0} ?? "")}
    var fitLine:String {
        guard let fit else{return fitIssue ?? "–"}
        let percentile=patches<RefineEvidence.percentileFloor ? "":String(format:"95%% %.1f\n",fit.p95)
        return String(format:"median %.1f\n",fit.median)+percentile+String(format:"worst %.1f\n",fit.worst)+basis.label
    }
}

extension ProofPresentation {
    var intentCommand:String {"Compare intents using "+(selectedSide==1 ? "B’s":"A’s")+" profile on both sides"}
}

final class ProfileBrowser:NSObject,NSTableViewDataSource,NSTableViewDelegate {
    enum ViewMode:Int,CaseIterable {
        case gamut,solid,proof,readings
        var title:String {
            switch self {
            case .gamut:return "Gamut"
            case .solid:return "3D"
            case .proof:return "Proof"
            case .readings:return "Readings"
            }
        }
    }
    let view=NSView(),list=NSView(),table=RowActionTable()
    private lazy var rowActions=WorkButton("Actions…"){[weak self] in self?.showSelectedActions()}
    let libraryMenu=NSPopUpButton(frame:.zero,pullsDown:true)
    var comparisonWorkspaceActive=false
    private var previousComparison:(scope:UUID?,profiles:[CatalogProfile.Identity],mode:ViewMode)?
    /// Refreshes the workspace inspector after selection or proof state changes
    var selectionChanged:(()->Void)?
    var fileCommands:((CatalogProfile)->[NSMenuItem])?
    var libraryCommands:(()->[NSMenuItem])? {
        didSet {
            libraryMenu.removeAllItems()
            libraryMenu.isHidden=libraryCommands==nil
            guard let libraryCommands else{return}
            libraryMenu.addItem(withTitle:"Library")
            for item in libraryCommands(){libraryMenu.menu?.addItem(item)}
        }
    }
    var editPaperWhite:((CatalogProfile,PaperWhiteEdit?,@escaping (PaperWhiteEdit?)->Void)->Void)?
    /// Search filters the catalog rows while proof menus use the full list in everything
    private(set) var profiles=[CatalogProfile]()
    private(set) var everything=[CatalogProfile]() {
        didSet {choiceTitles=Self.profileChoices(everything)}
    }
    private var choiceTitles=[CatalogProfile.Identity:String]()
    let search=FormSearchField()
    private(set) var installed=[CatalogProfile]()
    private var local=[CatalogProfile](),scanning=false
    private var rescanFolders:[(label:String,url:URL)]?
    private var gamuts=[String:GamutSamples]()
    private let subjects=NSStackView(),mode=PageNavigation(labels:ViewMode.allCases.map(\.title),trackingMode:.selectOne,target:nil,action:nil)
    private lazy var gamutPair:GamutProfileBar={
        let pair=GamutProfileBar()
        pair.lightness.target=self;pair.lightness.action = #selector(adjust(_:))
        for picker in [pair.first,pair.second] {picker.target=self;picker.action=#selector(chooseGamutProfile(_:));picker.autoenablesItems=false}
        return pair
    }()
    private lazy var header=ProfileBrowserHeader(subjects:subjects,mode:mode,pair:gamutPair)
    private var selectionOrder=[CatalogProfile.Identity](),selectingCatalogRows=false
    private var grayRampExpanded=false
    private var estimatesGamut=false
    private let canvas=NSView(),activity=CanvasActivityView(),result=NSTextField(labelWithString:"")
    private let statusBar=NSView()
    func reportLibraryImport(_ summary:String) {statusMessage=summary}
    private lazy var paperNotice:NSStackView=workStack([paperMessage,WorkButton("Show Profile"){[weak self] in
        guard let self,let id=savedPaperProfile else{return}
        guard let entry=everything.first(where:{$0.identity==id}) else{
            paperMessage.stringValue="Profile unavailable. Refresh Profiles to check its location.";return
        }
        if inspect([entry],view:.gamut) {paperNotice.isHidden=true}
    },WorkButton("Dismiss"){[weak self] in self?.paperNotice.isHidden=true}])
    private let paperMessage=label("",13)
    private var savedPaperProfile:CatalogProfile.Identity?
    func reportPaperProfile(_ summary:String,profile:CatalogProfile) {
        savedPaperProfile=profile.identity
        paperMessage.stringValue=summary;paperMessage.toolTip=summary;paperNotice.isHidden=false
    }
    private var statusMessage="" {didSet {updateStatus()}}
    private var paintError:String? {didSet {if oldValue != paintError {updateStatus()}}}
    private func updateStatus(){
        let text=[paintError,statusMessage].compactMap{$0}.filter{!$0.isEmpty}.joined(separator:" · ")
        result.stringValue=text;result.toolTip=text
        statusBar.isHidden=text.isEmpty
    }
    private var plot:WorkPlot?
    private var lightness=50.0
    private var meshes=[String:GamutMesh](),looks=[CatalogProfile.Identity:SolidLook]()
    /// An empty filename uses the color space of the window’s current display
    static let references=[("This display",""),("sRGB","sRGB Profile.icc"),("Adobe RGB (1998)","AdobeRGB1998.icc"),("Display P3","Display P3.icc"),("ProPhoto RGB","ROMM RGB.icc")]
    private var reference:Int?
    private static let referenceGrey=NSColor(white:0.75,alpha:1)
    private static let referenceDefault=SolidLook(style:.wireframe,opacity:0.5,paint:.single(referenceGrey))
    private var referenceLook=ProfileBrowser.referenceDefault
    private var copiedLook:SolidLook?,drawnProfiles=[CatalogProfile]()
    private lazy var appearanceBar:GamutAppearanceBar={
        let bar=GamutAppearanceBar()
        bar.reference.addItems(withTitles:["None"]+Self.references.map(\.0))
        bar.reference.target=self;bar.reference.action=#selector(chooseReference(_:))
        return bar
    }()
    private lazy var solidStage=GamutStage(plot:solid.view,bar:appearanceBar){[weak self] in
        guard let self else{return}
        for row in appearanceBar.editors {row.show()}
    }
    private var outlineCache=[String:[[NSPoint]]]()
    private(set) lazy var solid=GamutSolid()
    private var currentView:ViewMode {ViewMode(rawValue:mode.selectedSegment) ?? .gamut}
    private var proofing:Bool {currentView == .proof}
    let proofInspector = ProofWorkspaceInspector()
    let navigation = ProofNavigation()
    let details = ProofDetails()
    private weak var inspectButton: NSButton?
    private weak var printButton: NSButton?
    private weak var compareIntentItem:NSMenuItem?
    private weak var proofToolRow: ProofToolRow?
    private weak var sampleCount:ProofSampleCount?
    private var cleanPeek = false
    private var proofImage:URL?
    private var assignedSRGB=false
    private let measurementQueue:OperationQueue = {
        let queue=OperationQueue();queue.maxConcurrentOperationCount=1;queue.qualityOfService = .userInitiated
        return queue
    }()
    private lazy var previewCache=ProofPreviewCache(queue:measurementQueue)
    private var proofPixels:ProofPixels? {
        didSet {
            if let artwork=proofPixels?.artwork,let imageDigest,artworkExtent?.digest != imageDigest {artworkExtent=(imageDigest,Extent(artwork))}
            stopAutoPoints()
            highlightControls.resetIsolation()
            overlayCache = nil
            measurementQueue.cancelAllOperations()
            pendingFigures=nil;figuresCache=nil
            previewCache=ProofPreviewCache(queue:measurementQueue)
        }
    }
    // A later inspection can request the same image URL before an earlier hash finishes
    private var imageDigest:String?,imageInspection=UUID()
    private struct Extent:Equatable {
        let full:ProofCrop,orientation:Int
        init(_ image:OriginalProofImage){full=image.full;orientation=image.orientation}
    }
    // A file can change before its pixels are decoded again, so remember the size that the crop and drawings refer to
    private var artworkExtent:(digest:String,size:Extent)?
    private var reviewArtwork=false
    struct ProofSide:Equatable {
        var profile:CatalogProfile? {
            didSet {
                if paperWhitePreview != nil,(oldValue?.digest != profile?.digest || oldValue?.proofRevision != profile?.proofRevision) {paperWhitePreview=nil}
                if oldValue?.identity != profile?.identity || oldValue?.digest != profile?.digest {previewIssue=nil}
            }
        }
        var perceptual:Bool
        var compensation=false,paper=true
        var paperWhitePreview:PaperWhiteEdit?
        var previewIssue:ProofPreviewCache.Failure?
    }
    private var sides=[ProofSide(perceptual:true),ProofSide(perceptual:true)]
    private var adopted=[CatalogProfile.Identity]()
    private var presentation=ProofPresentation()
    private enum ProofView:Int,CaseIterable {
        case original,proof,highlights
        static let labels=["Original","Print proof","Color Analysis"]
    }
    private var proofView=ProofView.proof,peeking=false
    private var resumeComparison:Bool {presentation.resumesComparison ?? false}
    private weak var viewPicker:NSSegmentedControl?
    private var sideFocusButtons=[ProofOutputButton]()
    private weak var proofHeaders:NSStackView?
    private weak var outputLabel:NSTextField?
    private var proofButtons=[NSButton]()
    private weak var sampleSpacing:NSTextField?
    private weak var deleteSample:NSButton?
    private weak var reviewButton:NSButton?
    private var inspectorObservation:NSKeyValueObservation?
    private weak var proofPane:ContextInspector?
    private var inInspector:Bool {
        guard let proofPane else{return false}
        return ProofControlPlacement.current == .inspector && !proofPane.item.isCollapsed
    }
    private var shelfHeight:NSLayoutConstraint?
    private weak var bandToggle:NSButton?
    private weak var zoomPicker:NSPopUpButton?
    private var pointer:(point:NSPoint,side:Int)?
    var showingHighlights:Bool { proofView == .highlights }
    var highlightSide:Int { presentation.selectedSide==1 ? 1:0 }
    var patchImageProof:PatchImageProof {
        let outputs=sides.enumerated().compactMap{index,side->PatchImageProof.Output? in
            guard let profile=side.profile,profile.space=="RGB ",profile.purpose=="Printer output",!profile.digest.isEmpty else{return nil}
            let printer=PatchImageInfo.Printer(name:profile.name,digest:profile.digest,side:index==0 ? "A":"B",
                                               intent:side.perceptual ? .perceptual:.relative,bpc:side.compensation)
            return .init(printer:printer,url:profile.url,calibration:icc(profile).map{PrintCalibration.effective(profile.printCalibration,for:$0)} ?? profile.printCalibration)
        }
        return PatchImageProof(url:proofImage,digest:imageDigest,crop:crop,pins:pins,marks:marks,
                               outputs:outputs,printSide:highlightSide==0 ? "A":"B")
    }
    private var orderedSides:[Int] {presentation.swapped ? [1,0]:[0,1]}
    var visibleProofSides:[Int] {
        presentation.layout == .single || (showingHighlights && presentation.layout == .overlay) ? [highlightSide]:orderedSides
    }
    private var stage:ProofStage?
    struct ProofFigures {
        /// Flattened ColorSync Lab triples in preview pixel order
        var original:[Float],prints:[[Float]]
        /// Per-pixel ΔE*ab for each pane’s colorimetric round trip
        var distances:[[Float]]
        /// Mean, 95th percentile and maximum ΔE*ab between the panes’ print predictions
        var mean:Double,most:Double,largest:Double
        func outside(_ tolerance:Float)->[Double] {distances.map{Double($0.filter{$0>tolerance}.count)/Double(max(1,$0.count))}}
        static func percentile95(_ sorted:[Float])->Double {
            guard !sorted.isEmpty else{return 0}
            return Double(sorted[Int(ceil(0.95*Double(sorted.count)))-1])
        }
        static func measure(_ source:ProofPixels,printers:[WorkICC],choices:[ProofPreviewCache.Choice],cancelled:()->Bool={false})throws->ProofFigures {
            guard printers.count==2,printers.map(\.digest)==choices.map(\.profile) else{throw WorkError("Refresh the proof profiles before measuring.")}
            let original=try source.lab()
            var distances=[[Float]](),prints=[[Float]]()
            for (icc,choice) in zip(printers,choices) {
                if cancelled(){throw CancellationError()}
                // The round-trip figure always uses relative colorimetry regardless of print intent
                let nearest=try source.lab(printedBy:icc)
                if cancelled(){throw CancellationError()}
                let print=try source.lab(printedBy:icc,perceptual:choice.perceptual,bpc:choice.compensation)
                distances.append(try ProofPixels.difference(original,nearest));prints.append(print)
            }
            if cancelled(){throw CancellationError()}
            let apart=try ProofPixels.difference(prints[0],prints[1]).sorted()
            return ProofFigures(original:original,prints:prints,distances:distances,
                                mean:apart.reduce(0.0){$0+Double($1)}/Double(max(1,apart.count)),most:percentile95(apart),largest:Double(apart.last ?? 0))
        }
        static func lab(_ values:[Float],_ pixel:Int)->Lab {ProofPixels.labValue(values,pixel)}
    }
    /// Round-trip tolerance in ΔE*ab for the inspector’s transform-error count
    let gamutTolerance:Float=3
    // Reserve the readout line so pointer movement cannot resize the proof
    private let readout=NSTextField(labelWithString:ProfileBrowser.readoutHint(.pan))
    private var proofSize=(width:0,height:0)
    static func readoutHint(_ tool:ProofTool)->String {
        tool == .point ? tool.instruction:"Point to a pixel to see its preview color. "+tool.instruction
    }
    static func readoutLine(image:Lab,a:Lab,b:Lab)->String {
        "Image  "+compact(image)+"   ·   A  "+compact(a)+"   ·   B  "+compact(b)+String(format:"   ·   A–B  %.1f ΔE*ab",((a.l-b.l)*(a.l-b.l)+(a.a-b.a)*(a.a-b.a)+(a.b-b.b)*(a.b-b.b)).squareRoot())
    }
    /// Coordinates are normalized to the preview. Pass nil to restore the tool hint.
    func point(at place:NSPoint?,side:Int?=nil){
        let index=side ?? highlightSide
        pointer=place.map{($0,index)}
        if showingHighlights,!peeking,!cleanPeek,let place,proofSize.width>0 {
            let x=min(proofSize.width-1,max(0,Int(place.x*Double(proofSize.width))))
            let y=min(proofSize.height-1,max(0,Int(place.y*Double(proofSize.height))))
            let pixel=y*proofSize.width+x,metric=overlayControls.metric,slot=analysisSlot(index)
            if let map=analysisMap(slot),map.shifts.indices.contains(pixel) {
                let name=metric == .difference ? "A–B":metric == .shift ? (slot==0 ? "A":"B"):overlayControls.side.rawValue
                let value=metric == .flags ? (map.shifts[pixel]>0 ? "Outside profile gamut":"Inside profile gamut"):highlightControls.bandDescription(map.shifts[pixel],side:slot)
                var text=name+" · "+metric.title+" · "+value
                if metric == .shift {text+=" · "+(map.outside.map{$0[pixel]==0 ? "Inside profile gamut":"Outside profile gamut"} ?? "Gamut check unavailable")}
                readout.stringValue=text
            }else{readout.stringValue=overlayControls.result}
            readout.textColor = .secondaryLabelColor;return
        }
        guard let place,proofSize.width>0 else{readout.stringValue=details.inspecting ? "Click a detail or move it with the arrow keys." : Self.readoutHint(proofTool);readout.textColor = .tertiaryLabelColor;return}
        let x=min(proofSize.width-1,max(0,Int(place.x*Double(proofSize.width)))),y=min(proofSize.height-1,max(0,Int(place.y*Double(proofSize.height))))
        let pixel=y*proofSize.width+x
        if presentation.layout == .single {
            if let key=choice(for:index),let profile=sides[index].profile,let output=icc(profile),
               let sample=try? previewCache.sample(pixel,source:pixels(),icc:output,choice:key) {
                readout.stringValue="Image  "+Self.compact(sample.original)+"   ·   Print preview  "+Self.compact(sample.print)
            }else{readout.stringValue="Preview sample unavailable"}
        }else if let figures=availableFigures(){
            readout.stringValue=Self.readoutLine(image:ProofFigures.lab(figures.original,pixel),a:ProofFigures.lab(figures.prints[0],pixel),b:ProofFigures.lab(figures.prints[1],pixel))
        }else{readout.stringValue="Preview sample unavailable"}
        readout.textColor = .secondaryLabelColor
    }
    private var figuresCache:(key:[ProofPreviewCache.Choice],result:Result<ProofFigures,Error>)?
    private var pendingFigures:(key:[ProofPreviewCache.Choice],task:BlockOperation)?
    var waitingForFigures:Bool {pendingFigures != nil}
    private var figuresStatus:String? {
        let key=sides.indices.compactMap(choice)
        if pendingFigures?.key==key {return "Calculating proof differences…"}
        if let figuresCache,figuresCache.key==key,case .failure(let error)=figuresCache.result {return failureDetail(error)}
        return nil
    }
    var highlightControls:ProofHighlightInspector {overlayControls.bands}
    let overlayControls=ProofOverlayControls()
    private weak var customBandContainer:NSStackView?
    private struct OverlayKey:Equatable {
        let source:ObjectIdentifier,choices:[ProofPreviewCache.Choice?],metric:ProofOverlayMetric,side:ProofOverlaySide
    }
    private var overlayCache:(key:OverlayKey,map:ProofHighlightAnalysis)?
    private func swapProofPair(){
        swapProofSides()
        if let a=sides[0].profile,let b=sides[1].profile {syncComparisonSelection(a,b)}
        redraw();selectionChanged?();saveProofWorkspace();announceOutput()
    }
    private func swapProofSides(){
        proofOutputs.swapSides()
        artworkState?.outputs.swapSides();rampState?.outputs.swapSides()
        if let session,session.key==sessionKey,let pair=session.keeper.work.record.proofPair {
            let turned=aligned(pair).mirrored
            session.keeper.work.record.proofPair=turned
            session.keeper.priorPrintedResults=session.keeper.priorPrintedResults?.mirrored
            session.keeper.work.record.a=turned.a.file;session.keeper.work.record.b=turned.b.file
        }
        sides.swapAt(0,1)
        presentation.selectedSide=1-highlightSide
        if var framing=presentation.framing {swap(&framing.a,&framing.b);framing.lastB.toggle();presentation.framing=framing}
    }
    var selected:[CatalogProfile] {
        let rows=table.selectedRowIndexes.filter{profiles.indices.contains($0)}.map{profiles[$0]}
        let order=Dictionary(selectionOrder.enumerated().map{($0.element,$0.offset)},uniquingKeysWith:min)
        return rows.sorted{(order[$0.identity] ?? Int.max)<(order[$1.identity] ?? Int.max)}
    }

    override init(){
        super.init()
        NotificationCenter.default.addObserver(self,selector:#selector(placementChanged),name:.init(ProofControlPlacement.key),object:nil)
        for event in [NSWindow.didChangeScreenNotification,NSWindow.didChangeBackingPropertiesNotification] {
            NotificationCenter.default.addObserver(self,selector:#selector(displayEnvironmentChanged(_:)),name:event,object:nil)
        }
        table.addTableColumn(NSTableColumn(identifier:.init("name")));table.headerView=nil
        table.allowsMultipleSelection=true;table.rowHeight=40;table.usesAutomaticRowHeights=true
        table.delegate=self;table.dataSource=self
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.setAccessibilityLabel("Profiles")
        table.actionsForRow={[weak self] row in
            guard let self,self.profiles.indices.contains(row) else{return []}
            var item=self.profiles[row]
            if let issue=self.gamutIssue(item) {
                item.fileIssue=issue
                return self.fileCommands?(item) ?? []
            }
            let choices=self.table.selectedRowIndexes.contains(row) ? self.selected.filter{self.icc($0) != nil}:[item]
            let urls=choices.map(\.url)
            var commands:[NSMenuItem]=[RowCommand(urls.count>1 ? "Compare Gamuts":"Inspect Gamut"){[weak self] in _=self?.inspect(choices,view:.gamut)}]
            if urls.count<=2,self.profiles[row].purpose=="Printer output" {
                commands.append(RowCommand(urls.count==1 ? "Soft Proof":"Compare Proofs"){[weak self] in _=self?.inspect(choices,view:.proof)})
            }
            commands.append(RowCommand("Show in Finder"){NSWorkspace.shared.activateFileViewerSelecting(urls)})
            if urls.count==1 {commands += self.fileCommands?(self.profiles[row]) ?? []}
            return commands
        }
        table.backgroundColor=WorkspacePalette.light(WorkspacePalette.pane,otherwise:table.backgroundColor)
        WorkspacePalette.shadePane(list)
        let rows=NSScrollView();rows.documentView=table;rows.hasVerticalScroller=true;rows.autohidesScrollers=true;rows.drawsBackground=false
        rows.contentView.postsFrameChangedNotifications=true
        NotificationCenter.default.addObserver(forName:NSView.frameDidChangeNotification,object:rows.contentView,queue:.main){[weak self] _ in MainActor.assumeIsolated{self?.table.sizeToFit()}}
        NotificationCenter.default.addObserver(forName:NSApplication.didBecomeActiveNotification,object:nil,queue:.main){[weak self] _ in MainActor.assumeIsolated{self?.reloadChangedImage()}}
        search.placeholderString="Search profiles";search.target=self;search.action=#selector(filter);search.sendsSearchStringImmediately=true
        search.setAccessibilityLabel("Search profiles")
        rowActions.isEnabled=false
        rowActions.setAccessibilityLabel("Actions for selected profiles")
        libraryMenu.isHidden=true;libraryMenu.controlSize = .small
        libraryMenu.widthAnchor.constraint(equalToConstant:84).isActive=true
        libraryMenu.setAccessibilityLabel("Profile library")
        let actions=workStack([rowActions,libraryMenu]);actions.detachesHiddenViews=true
        for child in [search,rows,actions] as [NSView] {child.translatesAutoresizingMaskIntoConstraints=false;list.addSubview(child)}
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo:list.safeAreaLayoutGuide.topAnchor,constant:10),search.leadingAnchor.constraint(equalTo:list.leadingAnchor,constant:12),search.trailingAnchor.constraint(equalTo:list.trailingAnchor,constant:-12),
            rows.topAnchor.constraint(equalTo:search.bottomAnchor,constant:8),rows.leadingAnchor.constraint(equalTo:list.leadingAnchor),
            rows.trailingAnchor.constraint(equalTo:list.trailingAnchor),rows.bottomAnchor.constraint(equalTo:actions.topAnchor,constant:-6),
            actions.leadingAnchor.constraint(equalTo:search.leadingAnchor),actions.trailingAnchor.constraint(lessThanOrEqualTo:search.trailingAnchor),
            actions.bottomAnchor.constraint(equalTo:list.bottomAnchor,constant:-8)])
        mode.selectedSegment=ViewMode.gamut.rawValue;mode.target=self;mode.action=#selector(switchView);mode.setAccessibilityLabel("Inspect view")
        subjects.orientation = .horizontal;subjects.spacing=14
        let bar=header
        result.textColor = .secondaryLabelColor;result.lineBreakMode = .byTruncatingTail
        result.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let divider=NSBox();divider.boxType = .separator
        let pane=view
        paperMessage.lineBreakMode = .byTruncatingMiddle
        paperMessage.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        paperNotice.isHidden=true;paperNotice.edgeInsets = .init(top:0,left:16,bottom:8,right:16)
        let footer=NSStackView(views:[statusBar,paperNotice]);footer.orientation = .vertical;footer.alignment = .width
        for child in [bar,canvas,footer] as [NSView] {child.translatesAutoresizingMaskIntoConstraints=false;pane.addSubview(child)}
        for child in [divider,result] as [NSView] {child.translatesAutoresizingMaskIntoConstraints=false;statusBar.addSubview(child)}
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo:pane.safeAreaLayoutGuide.topAnchor,constant:10),bar.leadingAnchor.constraint(equalTo:pane.leadingAnchor,constant:16),bar.trailingAnchor.constraint(equalTo:pane.trailingAnchor,constant:-16),
            canvas.topAnchor.constraint(equalTo:bar.bottomAnchor,constant:8),canvas.leadingAnchor.constraint(equalTo:pane.leadingAnchor),canvas.trailingAnchor.constraint(equalTo:pane.trailingAnchor),
            footer.topAnchor.constraint(equalTo:canvas.bottomAnchor),footer.bottomAnchor.constraint(equalTo:pane.bottomAnchor),
            footer.leadingAnchor.constraint(equalTo:pane.leadingAnchor),footer.trailingAnchor.constraint(equalTo:pane.trailingAnchor),
            divider.topAnchor.constraint(equalTo:statusBar.topAnchor),divider.leadingAnchor.constraint(equalTo:statusBar.leadingAnchor),divider.trailingAnchor.constraint(equalTo:statusBar.trailingAnchor),
            result.topAnchor.constraint(equalTo:divider.bottomAnchor,constant:8),result.leadingAnchor.constraint(equalTo:statusBar.leadingAnchor,constant:16),
            result.trailingAnchor.constraint(lessThanOrEqualTo:statusBar.trailingAnchor,constant:-16),result.bottomAnchor.constraint(equalTo:statusBar.bottomAnchor,constant:-10)])
        activity.install(over:canvas)
        redraw()
    }
    private func showSelectedActions(){
        guard let items=table.actionsForRow?(table.selectedRow),!items.isEmpty else{return}
        let menu=NSMenu();menu.items=items
        menu.popUp(positioning:nil,at:NSPoint(x:0,y:rowActions.bounds.maxY),in:rowActions)
    }
    func openComparison(preferred:[URL],scope:UUID?,occurrences:[UUID]=[]){
        let previous=previousComparison.flatMap{$0.scope==scope ? $0:nil}
        let prior=previous?.profiles.compactMap{id in everything.first{$0.identity==id}} ?? []
        let preferredProfiles=preferred.enumerated().compactMap{index,url -> CatalogProfile? in
            let id=occurrences.indices.contains(index) ? occurrences[index]:nil
            return ProfileCatalog.matchingIndex(in:everything,url:url,occurrence:id,project:scope).map{everything[$0]}
        }
        let candidates=[prior,preferredProfiles,selected]
        let choices=candidates.first(where:{!$0.isEmpty}) ?? Array(everything.filter{$0.purpose=="Printer output" && $0.fileIssue==nil}.prefix(1))
        let missing=choices.contains{$0.fileIssue != nil}
        let start:ViewMode=missing && previous?.mode != .solid ? .gamut:previous?.mode ?? .gamut
        guard inspect(Array(choices.prefix(2)),view:start,restoringComparison:true) else{return}
        if start == .proof,let a=selected.first {showProofComparison(a,selected.dropFirst().first ?? a)}
    }
    func leaveComparison(scope:UUID?){
        previousComparison=(scope,selected.map(\.identity),currentView)
        comparisonWorkspaceActive=false
    }
    func syncComparisonSelection(_ a:CatalogProfile,_ b:CatalogProfile){
        guard comparisonWorkspaceActive else{return}
        let order=a.identity==b.identity ? [a.identity]:[a.identity,b.identity]
        if !order.allSatisfy({id in profiles.contains{$0.identity==id}}) {
            appliedSearch="";search.stringValue="";profiles=everything;table.reloadData()
        }
        selectingCatalogRows=true
        table.selectRowIndexes(IndexSet(profiles.indices.filter{order.contains(profiles[$0].identity)}),byExtendingSelection:false)
        selectingCatalogRows=false;selectionOrder=order;adopted=order
    }
    func forgetFiles(_ urls:Set<URL>){
        for profile in everything where urls.contains(profile.url.standardizedFileURL) {
            iccs[profile.url]=nil;looks[profile.identity]=nil
        }
        for i in sides.indices where sides[i].profile.map({urls.contains($0.url.standardizedFileURL)})==true {sides[i].profile=nil}
        func affected(_ keeper:WorkInspector?)->Bool {
            keeper?.work.urls.values.contains{urls.contains($0.standardizedFileURL)}==true
        }
        if affected(checker?.keeper) {lookup=nil;checker?.keeper.finish();checker=nil;readingsShown=nil}
        if affected(session?.keeper) {session?.keeper.finish();session=nil}
        if let url=artworkState?.url,urls.contains(url.standardizedFileURL) {artworkState?.session?.keeper.finish();artworkState=nil}
        if let proofImage,urls.contains(proofImage.standardizedFileURL){resetProofImage()}
    }
    func relocateFiles(in project:ProfileProject,from old:URL,to folder:URL) {
        let moved=WorkspaceLocations.fileRelocation(from:old,to:folder)
        let revisions=Set(project.revisions.map{$0.occurrence ?? $0.id})
        func updated(_ profile:CatalogProfile)->CatalogProfile {
            var copy=profile
            copy.url=moved(profile.url)
            copy.linkSlot=profile.linkSlot.map(moved)
            if profile.source == .project,profile.projectID==project.id,let id=profile.occurrence,revisions.contains(id),
               let revision=project.revisions.first(where:{($0.occurrence ?? $0.id)==id}) {
                copy.origin=project.title+" · "+project.profileLabel(revision)+(project.currentProfile?.id==revision.id ? " · Current":"")
            }
            return copy
        }
        // Project moves also affect the proof record held by an inactive Profiles page
        proofWriter.relocate(project.id,from:old,to:folder)
        if proofWorkspace==ProofWorkspace(project.id,old) {proofWorkspace=ProofWorkspace(project.id,folder)}
        archivedProofProfiles=archivedProofProfiles.map(updated)
        if let prior=previousComparison {previousComparison?.profiles=prior.profiles.map{$0.relocating(moved)}}
        var relocated=Set<ObjectIdentifier>()
        func update(_ state:SourceState?,_ pair:[ProofSide])->SourceState? {
            guard var state else{return nil}
            let current=state.session?.key==Self.key(for:pair,image:state.url)
            if let keeper=state.session?.keeper,relocated.insert(ObjectIdentifier(keeper)).inserted {
                keeper.relocateFiles(from:old,to:folder)
            }
            state.url=state.url.map(moved)
            if current,let key=Self.key(for:pair.map({side in var s=side;s.profile=s.profile.map(updated);return s}),image:state.url) {
                state.session?.key=key
            }
            return state
        }
        if let held=update(currentSource(),sides) {session=held.session}
        artworkState=update(artworkState,sides);rampState=update(rampState,sides)
        func relocatedProof(_ draft:ScopedProof)->ScopedProof {
            var next=draft
            next.source=update(draft.source,draft.sides) ?? draft.source
            next.copies=draft.copies.map(updated)
            next.artwork=update(draft.artwork,draft.sides);next.ramps=update(draft.ramps,draft.sides)
            for index in next.sides.indices {next.sides[index].profile=next.sides[index].profile.map(updated)}
            next.profileOrder=draft.profileOrder.map{$0.relocating(moved)}
            return next
        }
        scopeDrafts=scopeDrafts.mapValues(relocatedProof)
        for item in proofHistory.compactMap(\.entry) {item.proof=relocatedProof(item.proof)}
        if checker?.keeper.relocateFiles(from:old,to:folder)==true {lookup=nil}
        if let held=checker {checker=(held.profiles.map(updated),held.measurements,ComparisonFiles(held.keeper.work),held.keeper)}
        for profile in everything where moved(profile.url) != profile.url {
            iccs[profile.url]=nil
        }
        looks=Dictionary(looks.map{($0.key.relocating(moved),$0.value)},uniquingKeysWith:{first,_ in first})
        local=local.map(updated);everything=everything.map(updated);profiles=profiles.map(updated)
        selectionOrder=selectionOrder.map{$0.relocating(moved)};adopted=adopted.map{$0.relocating(moved)}
        for index in sides.indices {sides[index].profile=sides[index].profile.map(updated)}
        if let image=proofImage,moved(image) != image {imageInspection=UUID();proofImage=moved(image)}
    }
    func updateInstallation(at file:URL,with checked:CatalogProfile?) {
        installed.removeAll{$0.url.path==file.path}
        if let checked {installed.append(checked)}
        else {local.removeAll{$0.url.path==file.path}}
        // An in-flight scan may predate the installation change
        show(local)
    }
    /// Publishes local rows immediately and queues an installed scan when folders are supplied
    func show(_ own:[CatalogProfile],folders:[(label:String,url:URL)]=ProfileCatalog.colorSyncFolders){
        let startScan = !scanning && !folders.isEmpty
        if startScan {scanning=true}
        else if scanning,!folders.isEmpty {rescanFolders=folders}
        local=own;merge();reloadChangedImage()
        if startScan {scanInstalled(folders)}
    }
    private func scanInstalled(_ folders:[(label:String,url:URL)]){
        DispatchQueue.global(qos:.userInitiated).async {[weak self] in
            let found=ProfileCatalog.scan(folders)
            DispatchQueue.main.async {[weak self] in
                guard let self else{return}
                if let queued=rescanFolders {rescanFolders=nil;scanInstalled(queued);return}
                scanning=false
                if found != installed {installed=found;merge()}
                else if profiles.isEmpty {redraw()}
            }
        }
    }
    @discardableResult func inspect(_ urls:[URL],view:ViewMode,occurrences:[UUID]=[],project:UUID?=nil)->Bool {
        let entries=urls.enumerated().compactMap{index,url -> CatalogProfile? in
            let occurrence=occurrences.indices.contains(index) ? occurrences[index]:nil
            return ProfileCatalog.matchingIndex(in:everything,url:url,occurrence:occurrence,project:project).map{everything[$0]}
        }
        return inspect(entries.count==urls.count ? entries:[],view:view)
    }
    /// A pending Save Pair decision returns false and retries selection when the sheet closes
    @discardableResult func inspect(_ entries:[CatalogProfile],view:ViewMode,restoringComparison:Bool=false)->Bool {
        guard !entries.isEmpty,entries.allSatisfy({entry in everything.contains{$0.identity==entry.identity}}) else{return false}
        if let window=self.view.window,entries.map(\.identity) != selected.map(\.identity),
           !approveDiscard(in:window,then:{[weak self] in self?.inspect(entries,view:view,restoringComparison:restoringComparison)}) {return false}
        selectingCatalogRows=true
        if !search.stringValue.isEmpty || !appliedSearch.isEmpty {
            search.stringValue="";appliedSearch="";profiles=everything;table.reloadData()
        }
        let orderedRows=entries.compactMap{entry in profiles.firstIndex{$0.identity==entry.identity}}
        let rows=IndexSet(orderedRows)
        selectionOrder=orderedRows.map{profiles[$0].identity}
        table.selectRowIndexes(rows,byExtendingSelection:false);selectingCatalogRows=false
        if let first=rows.first {table.scrollRowToVisible(first)}
        mode.selectedSegment=view.rawValue
        adoptSelection();redraw();reloadChangedImage();selectionChanged?()
        if !restoringComparison {saveDisplayedProof()}
        return !rows.isEmpty && orderedRows.count==entries.count
    }
    private var appliedSearch=""
    @objc private func filter(){
        let text=search.stringValue
        let remaining=ProfileCatalog.matching(everything,text)
        if selected.contains(where:{!remaining.contains($0)}),let window=view.window,
           !approveDiscard(in:window,then:{[weak self] in self?.search.stringValue=text;self?.filter()}){
            search.stringValue=appliedSearch;return
        }
        appliedSearch=text;merge();adoptSelection();redraw();selectionChanged?()
    }
    private func merge(){
        let previous=selected
        let installations=Dictionary(installed.map{($0.digest,$0.url)},uniquingKeysWith:{first,_ in first})
        let current=ProfileCatalog.ordered(local)+installed
        let archived=archivedProofProfiles.filter{copy in
            copy.savedProof != nil && (current.filter(copy.matchesProof).count != 1 || sides.contains{$0.profile?.identity==copy.identity})
        }
        let next=ProfileCatalog.distinct(current+archived).map{entry in
            var row=entry;row.installedAt=installations[row.digest];return row
        }
        let digests=Set(next.map(\.digest)),paths=Set(next.map(\.url))
        for old in everything {
            if !paths.contains(old.url) {iccs[old.url]=nil}
            if !digests.contains(old.digest) {
                gamuts[old.digest]=nil;meshes[old.digest]=nil;outlineCache[old.digest]=nil
            }
        }
        everything=next
        var restored=[CatalogProfile.Identity:CatalogProfile.Identity]()
        for index in sides.indices {
            guard let held=sides[index].profile else{continue}
            let live=everything.first{$0.identity==held.identity}
            if let live,held.matchesProof(live) {sides[index].profile=live;continue}
            if let copy=archived.first(where:{$0.matchesProof(held)}) {
                sides[index].profile=copy;restored[held.identity]=copy.identity
            }else if session?.keeper.physicalProofEdited != true {sides[index].profile=live ?? held}
        }
        let kept=Set(previous.map{restored[$0.identity] ?? $0.identity})
        selectionOrder=selectionOrder.map{restored[$0] ?? $0};adopted=adopted.map{restored[$0] ?? $0}
        profiles=ProfileCatalog.matching(everything,search.stringValue)
        selectingCatalogRows=true
        table.reloadData()
        table.selectRowIndexes(IndexSet(profiles.indices.filter{kept.contains(profiles[$0].identity)}),byExtendingSelection:false)
        selectingCatalogRows=false
        if !restoringProof {
            if session?.keeper.physicalProofEdited != true {adoptSelection()}
            redraw()
        }
        if previous != selected {selectionChanged?()}
    }
    func numberOfRows(in tableView:NSTableView)->Int {profiles.count}
    func tableView(_ tableView:NSTableView,selectionIndexesForProposedSelection proposed:IndexSet)->IndexSet{
        if selectingCatalogRows {return proposed}
        guard proposed != tableView.selectedRowIndexes,let window=view.window else{return proposed}
        let ids=proposed.compactMap{profiles.indices.contains($0) ? profiles[$0].identity:nil}
        guard approveDiscard(in:window,then:{[weak self] in
            guard let self else{return}
            self.table.selectRowIndexes(IndexSet(self.profiles.indices.filter{ids.contains(self.profiles[$0].identity)}),byExtendingSelection:false)
        }) else{return tableView.selectedRowIndexes}
        return proposed
    }
    func tableView(_ tableView:NSTableView,viewFor column:NSTableColumn?,row:Int)->NSView? {
        let profile=profiles[row]
        let id=NSUserInterfaceItemIdentifier("profile"),cell=(tableView.makeView(withIdentifier:id,owner:nil) as? NSTableCellView) ?? {
            let cell=NSTableCellView(),name=NSTextField(wrappingLabelWithString:""),source=NSTextField(labelWithString:"")
            name.font = .preferredFont(forTextStyle:.body)
            source.font = .preferredFont(forTextStyle:.caption1);source.textColor = .secondaryLabelColor;source.lineBreakMode = .byTruncatingTail
            let lines=workStack([name,source],vertical:true);lines.spacing=3;lines.translatesAutoresizingMaskIntoConstraints=false
            for line in [name,source] {line.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)}
            cell.identifier=id;cell.textField=name;cell.addSubview(lines)
            NSLayoutConstraint.activate([lines.leadingAnchor.constraint(equalTo:cell.leadingAnchor,constant:4),lines.trailingAnchor.constraint(equalTo:cell.trailingAnchor,constant:-4),
                name.widthAnchor.constraint(equalTo:lines.widthAnchor),source.widthAnchor.constraint(equalTo:lines.widthAnchor),
                lines.topAnchor.constraint(equalTo:cell.topAnchor,constant:6),lines.bottomAnchor.constraint(equalTo:cell.bottomAnchor,constant:-6)])
            return cell
        }()
        cell.textField?.stringValue=profile.name
        let detail=profile.fileIssue != nil ? " · File unavailable":profile.source != .colorSync && profile.installedAt != nil ? " · Installed":""
        ((cell.subviews.first as? NSStackView)?.arrangedSubviews.last as? NSTextField)?.stringValue=Self.sourceLabel(profile)+detail
        cell.toolTip=profile.name+"\n"+profile.facts+"\n"+profile.url.path
        return cell
    }
    static func sourceLabel(_ profile:CatalogProfile)->String {
        switch profile.source {
        case .project:return (profile.built ? "Built · ":"")+profile.origin+(profile.linkSlot==nil ? " · Project copy":" · Linked original")
        case .imported:
            if profile.origin=="Opened from a file" || profile.origin=="Saved proof" {return profile.origin}
            let place=profile.projectID==nil ? "App library":profile.origin
            return (profile.built ? "Built · ":"")+place+(profile.linkSlot==nil ? " · Copy":" · Linked original")
        case .colorSync:return "ColorSync · "+profile.origin
        }
    }
    func tableViewSelectionDidChange(_ notification:Notification){
        guard !selectingCatalogRows else{return}
        adoptSelection();redraw();selectionChanged?();saveDisplayedProof()
    }

    private func gamut(_ profile:CatalogProfile)->GamutSamples? {
        // Verify each occurrence before reusing another link's geometry.
        guard let output=icc(profile) else{return nil}
        return samples(for:output)
    }
    private func gamutIssue(_ profile:CatalogProfile)->String? {
        if let issue=profile.fileIssue {return issue}
        guard icc(profile)==nil else{return nil}
        return LinkedAsset.Stamp(profile.url)==nil
            ? "This profile is unavailable. Refresh Profiles or locate the original."
            : "This profile changed. Refresh Profiles or locate the original."
    }
    private func samples(for icc:WorkICC)->GamutSamples? {
        if let known=gamuts[icc.digest] {return known}
        let samples=try? GamutSamples(icc);gamuts[icc.digest]=samples;return samples
    }
    private func mesh(_ samples:GamutSamples)->GamutMesh? {
        if let known=meshes[samples.digest]{return known}
        let built=GamutMesh(samples);meshes[samples.digest]=built;return built
    }
    var displayColorSpace:(NSWindow?)->NSColorSpace = {($0?.screen ?? NSScreen.main)?.colorSpace ?? .sRGB}
    var screenSpace:NSColorSpace {displayColorSpace(view.window)}
    private func referenceSamples()->GamutSamples? {
        guard let reference else{return nil}
        let file=Self.references[reference].1
        if file.isEmpty {
            guard let data=screenSpace.iccProfileData,let icc=try? WorkICC(data:data,fallbackName:"Display") else{return nil}
            return samples(for:icc)
        }
        let url=URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/"+file)
        guard let reference=try? WorkICC(url) else{return nil}
        return samples(for:reference)
    }
    private func referenceMesh()->GamutMesh? {
        referenceSamples().flatMap(mesh)
    }
    private func outlines(_ samples:GamutSamples)->[[NSPoint]] {
        if let known=outlineCache[samples.digest]{return known}
        let built=GamutCoverage.outlines(samples);outlineCache[samples.digest]=built;return built
    }
    /// Coverage uses the reference volume. Outside uses the profile’s own volume.
    private func coverage(_ profile:CatalogProfile)->(volume:Double,covered:Double?,outside:Double?)? {
        guard let samples=gamut(profile) else{return nil}
        let own=outlines(samples),volume=GamutCoverage.volume(own)
        guard let found=referenceSamples(),volume>0 else{return (volume,nil,nil)}
        let frame=outlines(found),whole=GamutCoverage.volume(frame),shared=GamutCoverage.shared(own,frame)
        return (volume,whole>0 ? shared/whole:nil,1-shared/volume)
    }
    private var referenceName:String? {reference.map{Self.references[$0].0}}
    private func solidLine(_ chosen:[CatalogProfile])->String {
        var line=Self.summary(chosen)
        if solid.count==0 {return line+" · No 3D volume to draw"}
        let difference=drawnProfiles.filter{looks[$0.identity]?.paint == .difference && looks[$0.identity]?.hidden != true}
        let key="Orange falls short · Blue exceeds"
        if let referenceName,solid.count>drawnProfiles.count {
            if !difference.isEmpty {return key+" · Compared with "+referenceName}
            line+=" · Reference: "+referenceName
        }else if comparesPair,let first=difference.first {
            if difference.count==2 {return key+" · Each profile against the other"}
            return key+(first.identity==drawnProfiles[0].identity ? " · A against B":" · B against A")
        }
        return line+" · Drag to orbit"
    }
    @objc private func switchView(){
        if comparisonWorkspaceActive,proofing,let a=selected.first {
            showProofComparison(a,selected.dropFirst().first ?? a)
        }else{redraw();selectionChanged?()}
        reloadChangedImage();saveDisplayedProof()
    }
    @objc private func redraw(){
        let chosen=selected
        var pending:String?
        peeking = false
        cleanPeek = false
        defer {
            if stage == nil {
                paintError=nil
                stopAutoPoints()
                details.detach()
                proofInspector.leave()
                navigation.restore()
            }
            header.invalidateIntrinsicContentSize();header.needsLayout=true;activity.show(pending)
        }
        header.showsSubjectTools=comparisonWorkspaceActive && currentView == .readings
        let showingGamut=currentView == .gamut || currentView == .solid
        header.showsPair=currentView == .solid || (currentView == .gamut && (1...2).contains(chosen.count)) || (comparisonWorkspaceActive && !proofing)
        gamutPair.showStatus("")
        gamutPair.setLightness(nil)
        if header.showsPair {updateGamutPair(chosen)}
        rowActions.isEnabled = !chosen.isEmpty
        let previewing=proofing ? visibleProofSides.compactMap{sides[$0].profile}:chosen
        var problem:(profile:CatalogProfile,message:String)?
        for profile in previewing {
            let issue=proofing || previewing.count==1 ? gamutIssue(profile):profile.fileIssue
            if let issue {problem=(profile,issue);break}
        }
        let otherSideAvailable=proofing && problem != nil && sides.compactMap(\.profile).contains{$0.identity != problem?.profile.identity && icc($0) != nil}
        let blocked=problem != nil && !otherSideAvailable && (!showingGamut || chosen.count==1)
        for old in subjects.arrangedSubviews {subjects.removeArrangedSubview(old);old.removeFromSuperview()}
        for child in canvas.subviews where child !== activity {
            if let stage=child as? GamutStage {
                if currentView == .solid && !chosen.isEmpty && !blocked {continue}
                stage.bar.deactivate()
            }
            child.removeFromSuperview()
        }
        plot=nil;stage=nil;sideFocusButtons=[];proofButtons=[];shelfHeight=nil;readingsShown=nil;mode.isEnabled = !chosen.isEmpty
        if proofing,let scopeIssue,let proofWorkspace {
            let recovery=ProofWorkspaceRecovery.view(for:scopeIssue,workspace:proofWorkspace) { [weak self] in
                guard let self,self.proofWorkspace==proofWorkspace else{return}
                self.setProofScope(proofWorkspace,reload:true)
            }
            place(recovery,filling:false)
            statusMessage="Saved proof unavailable"
            return
        }
        mode.setEnabled(problem==nil || otherSideAvailable,forSegment:ViewMode.proof.rawValue)
        mode.setEnabled(problem==nil,forSegment:ViewMode.readings.rawValue)
        if blocked,let (profile,message)=problem {
            mode.isEnabled=false
            let title=inspectorHeading("Profile unavailable")
            title.font = .systemFont(ofSize:17,weight:.semibold)
            let details=profileIssueDetails(message)
            details.widthAnchor.constraint(equalToConstant:320).isActive=true
            let group=workStack([title,details],vertical:true)
            group.alignment = .centerX;group.spacing=8
            if proofing,comparisonWorkspaceActive || profile.linkSlot != nil {
                group.addArrangedSubview(previewRecovery(for:highlightSide,issue:.init(reason:message,canDisablePaper:false)))
            }
            place(group,filling:false);statusMessage=profile.name;return
        }
        if proofing,!chosen.isEmpty {
            do{place(try proof(),filling:true)}
            catch{stage=nil;place(Self.message(failureDetail(error)),filling:false);statusMessage=Self.summary(chosen)}
            return
        }
        if currentView == .readings,!chosen.isEmpty {
            let checked=Array(chosen.prefix(2))
            for (index,profile) in checked.enumerated() where !comparisonWorkspaceActive {
                let name=NSTextField(labelWithString:(index==0 ? "A · ":"B · ")+profile.name);name.lineBreakMode = .byTruncatingMiddle
                name.toolTip=name.stringValue
                name.setContentCompressionResistancePriority(.defaultLow,for:.horizontal);subjects.addArrangedSubview(name)
            }
            // Add the menu after equalizing names so it keeps its intrinsic width
            evenNames();subjects.addArrangedSubview(readingsMenu);subjects.addArrangedSubview(profilesInfo(.readings))
            let shown=readings(checked,pending:&pending)
            if let content=shown.view {place(content,filling:shown.fills)}
            statusMessage=shown.line+(chosen.count>2 ? " · Checking the first two of \(chosen.count) selected":"")
            return
        }
        let drawable=chosen.compactMap{profile in gamut(profile).map{(profile,$0)}}
        let issues=chosen.enumerated().compactMap{index,profile in
            gamutIssue(profile).map{WorkPlot.letter(index)+" · "+$0}
        }
        let solids=currentView == .solid ? drawable.compactMap{item in mesh(item.1).map{(item.0,$0,item.1)}}:[]
        let legend=currentView == .solid ? []:drawable.map(\.0)
        let slotted=drawable.map{item in chosen.firstIndex{$0.identity==item.0.identity} ?? 0}
        let plotted=currentView == .solid ? solids.map(\.0):legend
        if showingGamut {showGamutStatus(plotted)}
        if currentView == .gamut,header.showsPair,!plotted.isEmpty,plotted.count==chosen.count {
            gamutPair.setLightness(lightness)
        }
        for (index,profile) in legend.enumerated() where !header.showsPair {
            let dot=NSImageView(image:NSImage(systemSymbolName:"circle.fill",accessibilityDescription:nil) ?? NSImage())
            dot.contentTintColor=WorkPlot.color(slotted[index]);dot.symbolConfiguration = .init(pointSize:8,weight:.regular)
            let name=NSTextField(labelWithString:legend.count==1 ? profile.name:WorkPlot.letter(slotted[index])+" · "+profile.name);name.lineBreakMode = .byTruncatingTail;name.toolTip=name.stringValue
            name.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            let chip=NSStackView(views:[dot,name]);chip.spacing=5;subjects.addArrangedSubview(chip)
        }
        let content:NSView
        if chosen.isEmpty,profiles.isEmpty,scanning {
            pending="Finding installed profiles…";statusMessage="";return
        }else if chosen.isEmpty {
            let searching=profiles.isEmpty && !search.stringValue.isEmpty
            let title=inspectorHeading(profiles.isEmpty ? (searching ? "No matching profiles":"No profiles found"):"Select a profile")
            title.font = .systemFont(ofSize:17,weight:.semibold)
            let detail=profiles.isEmpty ? (searching ? "Try another name, source or color space.":"Import an ICC profile to inspect its gamut."):"Choose one profile to inspect it, or select several to compare them."
            let group=workStack([title,Self.message(detail)],vertical:true)
            group.alignment = .centerX;group.spacing=6
            if searching {
                group.addArrangedSubview(WorkButton("Clear Search"){[weak self] in self?.search.stringValue="";self?.filter()})
            }else if profiles.isEmpty,let add=libraryCommands?().first,let action=add.action {
                let button=WorkButton(add.title){NSApp.sendAction(action,to:add.target,from:add)}
                button.bezelColor = .controlAccentColor;group.addArrangedSubview(button)
            }
            content=group
        }else if plotted.isEmpty {
            let issue=issues.first ?? (currentView == .solid ? "Open Gamut to view a lightness slice. This profile has no 3D view.":"Lightpress can’t draw the gamut for this profile.")
            content=Self.message(issue)
        }else if currentView == .solid {
            do{
                let frame=referenceMesh().map{[$0]} ?? []
                drawnProfiles=solids.map(\.0)
                let slots=drawnProfiles.map{profile in chosen.firstIndex{$0.identity==profile.identity} ?? 0}
                let appearances=zip(drawnProfiles,slots).map{look(for:$0,at:$1)}
                let distances:[[Double]?]=solids.indices.map{index in
                    guard appearances[index].paint == .difference else{return nil}
                    let item=solids[index],edge:[[NSPoint]]
                    if let target=referenceSamples(),!frame.isEmpty {edge=outlines(target)}
                    else if comparesPair {edge=outlines(solids[1-index].2)}
                    else{return nil}
                    return GamutCoverage.difference(item.1.points,of:outlines(item.2),against:edge)
                }
                try solid.show(solids.map(\.1)+frame,colors:slots.map(WorkPlot.color)+frame.map{_ in Self.referenceGrey},
                               looks:appearances+frame.map{_ in referenceLook},screen:screenSpace,excess:distances)
                configureAppearances(slots:slots,referenceDrawn:!frame.isEmpty)
                content=solidStage
            }catch{content=Self.message(failureDetail(error))}
        }else{
            let drawing=WorkPlot(drawable.map(\.1),names:drawable.map(\.0.name),l:lightness)
            drawing.slots=slotted;plot=drawing;content=drawing
        }
        if !(content is GamutStage),let previous=canvas.subviews.first(where:{$0 is GamutStage}) {
            appearanceBar.deactivate();previous.removeFromSuperview()
        }
        evenNames()
        if content.superview !== canvas {place(content,filling:!plotted.isEmpty)}
        if !issues.isEmpty {
            statusMessage=issues.joined(separator:" · ")
        }else if currentView == .gamut {
            let skipped=chosen.filter{profile in !legend.contains{$0.identity==profile.identity}}
            let shown=Self.summary(legend)
            statusMessage=[shown,skipped.isEmpty ? "":"No drawable gamut: "+skipped.map(\.name).joined(separator:", ")].filter{!$0.isEmpty}.joined(separator:" · ")
        }else{statusMessage=content is GamutStage ? solidLine(chosen):Self.summary(chosen)}
    }
    private func evenNames(){
        let names=subjects.arrangedSubviews
        for other in names.dropFirst() {
            let equal=other.widthAnchor.constraint(equalTo:names[0].widthAnchor);equal.priority = .init(251);equal.isActive=true
        }
    }
    private static func message(_ text:String)->NSView {
        let label=NSTextField(wrappingLabelWithString:text);label.textColor = .secondaryLabelColor;label.alignment = .center
        label.widthAnchor.constraint(lessThanOrEqualToConstant:320).isActive=true
        return label
    }
    private func place(_ content:NSView,filling:Bool){
        content.translatesAutoresizingMaskIntoConstraints=false;canvas.addSubview(content,positioned:.below,relativeTo:activity)
        if filling {
            NSLayoutConstraint.activate([content.topAnchor.constraint(equalTo:canvas.topAnchor),content.bottomAnchor.constraint(equalTo:canvas.bottomAnchor),
                content.leadingAnchor.constraint(equalTo:canvas.leadingAnchor),content.trailingAnchor.constraint(equalTo:canvas.trailingAnchor)])
        }else{
            NSLayoutConstraint.activate([content.centerXAnchor.constraint(equalTo:canvas.centerXAnchor),content.centerYAnchor.constraint(equalTo:canvas.centerYAnchor)])
        }
    }

    /// Checks that delete this file use their own, because every running copy of the app shares this one
    static var referenceImage=FileManager.default.temporaryDirectory.appendingPathComponent("Lightpress Printer Profiler Reference ramps.tif")
    private func pixels()throws->ProofPixels {
        // Printing and saving read the file itself, and macOS can clear it from the temporary folder at any time
        if proofImage==nil,!FileManager.default.fileExists(atPath:Self.referenceImage.path){try ProofPixels.reference(at:Self.referenceImage)}
        if let proofPixels{return proofPixels}
        let loaded=try ProofPixels(imageURL,crop:crop,assumeSRGB:assignedSRGB)
        if imageDigest==nil {imageDigest=try OpenWork.stream(imageURL).digest}
        proofPixels=loaded;return loaded
    }
    private func reloadChangedImage(){
        guard proofing,let image=proofImage else{return}
        let inspection=UUID(),previous=imageDigest;imageInspection=inspection
        DispatchQueue.global(qos:.utility).async { [weak self] in
            let loaded=Result{try Self.readArtwork(image,previous:previous)}
            DispatchQueue.main.async {
                guard let self,self.imageInspection==inspection,self.proofImage==image,self.imageDigest==previous else{return}
                do {
                    if let change=try loaded.get() {self.refreshArtwork(change)}
                    else if self.sampleReadFailed {self.syncSamples()}
                }catch is UntaggedProofRGB {
                    self.statusMessage="The updated artwork has no verified profile. Open it to assign sRGB for preview."
                    if let window=self.view.window,window.attachedSheet==nil {self.offerAssignment(image,in:window)}
                }catch{
                    self.statusMessage="Couldn’t refresh “"+image.lastPathComponent+"”. "+failureDetail(error,at:image)+Self.missingArtworkHint(image)
                }
            }
        }
    }
    private func refreshArtwork(_ change:(digest:String,pixels:ProofPixels)){
        guard imageDigest != change.digest else{return}
        if let keeper=session?.keeper,keeper.physicalProofEdited {
            statusMessage="The artwork changed on disk. Resolve the original print comparison before reviewing the new image."
            if let window=view.window { _=resolveComparisons([keeper],in:window,then:{[weak self] in self?.reloadChangedImage()}) }
            return
        }
        let new=change.pixels.artwork,resized=artworkExtent?.digest != imageDigest || artworkExtent?.size != Extent(new)
        let updated:ProofPixels
        do {
            if !resized,let crop {
                updated=try ProofPixels(imageURL,crop:crop,assumeSRGB:change.pixels.assignedSRGB)
                guard try OpenWork.stream(imageURL).digest==change.digest else{throw WorkError("The artwork changed during the refresh. Open it again.")}
            }else{updated=change.pixels}
        }catch{statusMessage="Couldn’t update the proof crop. "+failureDetail(error,at:imageURL);return}
        session?.keeper.finish();session=nil
        proofOutputs = .init()
        imageInspection=UUID();imageDigest=change.digest;assignedSRGB=updated.assignedSRGB
        figuresCache=nil;wholeCache=(imageURL,new.full);proofPixels=updated;reviewArtwork=true
        details.restore([]);pendingTarget=nil;sampleWork?.cancel();loadedSamples=nil;sampleRequest=nil
        if resized {crop=nil;pins=[];marks=[];selectedDrawing=nil;presentation.framing=nil}
        if proofing {
            redraw();selectionChanged?()
            statusMessage=imageURL.lastPathComponent+" changed on disk. The updated proof starts without pinned details or a print record."+(resized ? " The new size reset the crop and cleared the drawings.":"")+" Review the artwork and crop before printing."
        }
        saveProofWorkspace()
    }
    // MARK: Readings
    /// Reuse project readings only when all selected revisions resolve to one project with measurements
    var readingsSession:(([CatalogProfile])throws->WorkInspector)?
    var readingProject:((UUID)->ProfileProject?)?
    var showCheckHistory:((UUID,Date)->Void)?
    /// Cache key for the project’s measurement selection
    var readingsBasis:(([CatalogProfile])->ProfileEvidence?)?
    private var checker:(profiles:[CatalogProfile],measurements:ProfileEvidence?,files:ComparisonFiles,keeper:WorkInspector)?
    private var lookup:(job:TaskJournal,result:Result<ReadingsCheck?,Error>?)? {
        didSet {
            if let oldValue,oldValue.result==nil,oldValue.job !== lookup?.job {
                oldValue.job.cancellation?.requestFileCancellation()
            }
        }
    }
    var checkingReadings:Bool {lookup != nil && lookup?.result==nil}
    static let readingsCommands=["Choose Readings…","Interpret Columns…","Record Source for A…","Record Source for B…","Save Check"]
    private(set) lazy var readingsMenu:NSPopUpButton={
        let menu=NSPopUpButton(frame:.zero,pullsDown:true);menu.addItem(withTitle:"Readings");menu.autoenablesItems=false
        for (index,title) in Self.readingsCommands.enumerated() {
            let item=menu.menu?.addItem(withTitle:title,action:#selector(runReadingsCommand(_:)),keyEquivalent:"");item?.target=self;item?.tag=index
        }
        menu.controlSize = .small;menu.font = .systemFont(ofSize:NSFont.smallSystemFontSize);menu.setAccessibilityLabel("Readings commands")
        return menu
    }()
    private var handedChecker:WorkInspector?
    /// The supplied record is available only during synchronous selection
    @discardableResult func check(_ urls:[URL],with keeper:WorkInspector)->Bool {
        if let window=view.window,!editedComparisons.isEmpty {
            guard window.attachedSheet==nil else{return false}
            _=approveDiscard(in:window){[weak self] in
                guard let self,!self.check(urls,with:keeper) else{return}
                let detail=WorkError("Check that the original profiles are available, then reopen the check from History.\n"+urls.map(\.path).joined(separator:"\n"))
                failureAlert(detail,operation:"Couldn’t open the saved check “"+keeper.work.record.name+"”").beginSheetModal(for:window)
            }
            return true
        }
        handedChecker=keeper;defer{handedChecker=nil}
        let occurrences=[keeper.work.record.a,keeper.work.record.b].compactMap{$0}
        return inspect(urls,view:.readings,occurrences:occurrences,project:keeper.work.record.project)
    }
    private func readingsKeeper(_ chosen:[CatalogProfile])throws->WorkInspector {
        let measurements=readingsBasis?(chosen)
        if handedChecker==nil,var cached=checker {
            if let saved=cached.keeper.registeringCheck,cached.profiles.count==chosen.count {
                cached.measurements?.includeSavedCheck(saved)
                // Duplicate project names use the modification date in their catalog labels
                for i in chosen.indices where chosen[i].source == .project && chosen[i].projectID==saved.work.record.project {
                    cached.profiles[i].origin=chosen[i].origin
                }
            }
            // Installing a profile or renaming its project leaves its readings valid
            if cached.profiles.count==chosen.count,zip(cached.profiles,chosen).allSatisfy({$0==$1 || $0.matchesProof($1)}),
               cached.measurements==measurements,cached.files.current {
                cached.profiles=chosen;checker=cached
                return cached.keeper
            }
        }
        lookup=nil;readingsShown=nil
        if checker?.keeper !== handedChecker {checker?.keeper.finish()}
        checker=nil
        guard let make=readingsSession else{throw WorkError("Readings cannot be checked here.")}
        let made=try handedChecker ?? make(chosen)
        made.changed={[weak self,weak made] in
            guard let self,let made,self.checker?.keeper===made else{return}
            self.checker?.files=ComparisonFiles(made.work)
            self.lookup=nil;if self.currentView == .readings {self.redraw();self.selectionChanged?()}
        }
        checker=(chosen,measurements,ComparisonFiles(made.work),made);return made
    }
    private(set) var readingsShown:(keeper:WorkInspector,files:[WorkFile],check:ReadingsCheck?)?
    private var checkDestination:WorkInspector.CheckDestination?
    private var readingsStatus="No readings chosen."
    private func readings(_ chosen:[CatalogProfile],pending:inout String?)->(view:NSView?,fills:Bool,line:String) {
        readingsShown=nil;readingsStatus="No readings chosen."
        checkDestination=nil;readingsMenu.itemArray.first{$0.tag==4}?.title=Self.readingsCommands[4]
        func offer(_ commands:Set<Int>){for item in readingsMenu.itemArray.dropFirst() {item.isEnabled=commands.contains(item.tag)}}
        offer([0])
        func prompt(_ text:String)->(NSView,Bool,String) {
            let choose=WorkButton("Choose Readings…"){[weak self] in self?.chooseReadings()}
            let stack=workStack([Self.message(text),choose],vertical:true);stack.alignment = .centerX;stack.spacing=12
            return (stack,false,Self.summary(chosen))
        }
        do{
            let keeper=try readingsKeeper(chosen),record=keeper.work.record
            // Prefer occurrence IDs because a saved check can reorder profiles or move their files
            let known=[keeper.file(record.a),keeper.file(record.b)].compactMap{$0}
            let files=try chosen.map{entry -> WorkFile in
                let problem=WorkError("Couldn’t match “"+entry.name+"” to a unique profile in this check. Reopen it with the original ICC file.\n"+entry.url.path)
                if let occurrence=entry.occurrence {
                    guard let file=known.first(where:{$0.id==occurrence}) else{throw problem}
                    return file
                }
                let exact=known.filter{(try? keeper.work.url($0).standardizedFileURL)==entry.url.standardizedFileURL}
                if !exact.isEmpty {guard exact.count==1 else{throw problem};return exact[0]}
                let matches=known.filter{(try? keeper.profile($0).digest)==entry.digest}
                guard matches.count==1 else{throw problem}
                return matches[0]
            }
            guard let readings=try keeper.chosenReadings() else{return prompt("Choose readings to compare with "+(chosen.count==1 ? "this profile.":"these profiles."))}
            readingsShown=(keeper,files,nil)
            if lookup==nil {
                let snapshot=keeper.work,iccs=try files.map(keeper.profile),association=keeper.match(readings.file,readings.table)
                let job=TaskConsole.shared.begin("Checking "+readings.file.name,cancellation:Progress(totalUnitCount:0))
                lookup=(job,nil)
                DispatchQueue.global(qos:.userInitiated).async {[weak self] in
                    let result=Result{try WorkInspector.readingsCheck(snapshot,files:files,profiles:iccs,readings:readings,association:association,job:job)}
                    DispatchQueue.main.async {
                        guard let self,self.lookup?.job===job,let checker=self.checker else{job.finish("Comparison replaced",canceled:true);return}
                        if job.cancellation?.isCancelled==true {
                            self.lookup=(job,.failure(CancellationError()))
                            job.finish("Comparison canceled",canceled:true)
                        }else if checker.files.current,checker.measurements==self.readingsBasis?(chosen) {
                            self.lookup=(job,result)
                            switch result {
                            case .success(let check):job.finish(check==nil ? "Choose the measurement columns":"Profile comparison ready")
                            case .failure(let error):job.finishFileError(error)
                            }
                        }else{job.finish("Inputs changed",canceled:true);self.lookup=nil}
                        if self.currentView == .readings {self.redraw();self.selectionChanged?()}
                    }
                }
            }
            guard let ready=lookup?.result else{
                readingsStatus="Calculating the comparison…"
                pending="Checking “"+readings.file.name+"” against "+(chosen.count==1 ? "the selected profile…":"the selected profiles…")
                return (nil,false,Self.summary(chosen))
            }
            if case .failure(let error)=ready,error is CancellationError {
                readingsStatus="Comparison canceled."
                let retry=WorkButton("Retry"){[weak self] in self?.lookup=nil;self?.redraw();self?.selectionChanged?()}
                let stack=workStack([Self.message(readingsStatus),retry],vertical:true)
                stack.alignment = .centerX
                return (stack,false,Self.summary(chosen))
            }
            let check=try ready.get()
            readingsShown=(keeper,files,check)
            guard let check else{
                readingsStatus="Identify the device and measurement columns to compare readings."
                offer([0,1])
                let interpret=WorkButton("Interpret Columns…"){[weak self] in self?.runReadings(1)}
                let stack=workStack([Self.message(readings.file.name+" uses unfamiliar column names. Choose the columns with device values and measurements."),interpret],vertical:true)
                stack.alignment = .centerX;stack.spacing=12
                return (stack,false,readings.file.name)
            }
            offer(Set([0,2]+(readings.table.simulated ? []:[4])+(files.count>1 ? [3]:[])+(ColumnMap.standard(readings.table)==nil ? [1]:[])))
            let figures=NSStackView()
            figures.orientation = .vertical;figures.alignment = .leading;figures.spacing=4
            figures.edgeInsets = .init(top:8,left:16,bottom:12,right:16)
            let owner=record.project.flatMap{readingProject?($0)}
            let destination=keeper.checkDestination(owner:owner)
            let set=owner?.readingNames?[readings.file.id.uuidString] ?? WorkRecord.readingsTitle(readings.file,among:[record])
            let profile=record.mode=="Check" ? record.name:files.map(\.name).joined(separator:" + ")
            let identity=NSTextField(labelWithString:"Measurements from "+set)
            identity.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title3).pointSize,weight:.semibold)
            identity.setAccessibilityRole(NSAccessibility.Role(rawValue:"AXHeading"))
            identity.lineBreakMode = .byTruncatingMiddle
            identity.toolTip=(destination.owner.map{$0+" · "} ?? "")+profile+"\n"+readings.file.name
            identity.setAccessibilityHelp(identity.toolTip)
            identity.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            figures.addArrangedSubview(identity)
            for line in check.lines.joined()+check.notes.map({ReadingsCheck.Line(text:$0,headline:false)}) {
                let text=NSTextField(wrappingLabelWithString:line.context);text.isSelectable=true
                text.font = .preferredFont(forTextStyle:.callout)
                text.textColor=line.headline ? .labelColor:.secondaryLabelColor
                figures.addArrangedSubview(text)
                if let summary=line.metrics {
                    let metrics=NSTextField(wrappingLabelWithString:summary)
                    metrics.font = .monospacedDigitSystemFont(ofSize:NSFont.preferredFont(forTextStyle:.body).pointSize,weight:.semibold)
                    metrics.isSelectable=true
                    figures.addArrangedSubview(metrics)
                }
            }
            if !readings.table.simulated {
                let date=check.matchesSavedCheck ? keeper.lastSavedCheck ?? record.checked:nil
                checkDestination=destination
                let title=destination.title(saved:date != nil)
                readingsMenu.itemArray.first{$0.tag==4}?.title=title
                let current=record.checked != nil || keeper.lastSavedCheck != nil ? "Recalculated · Save Check to keep this result":"Not saved to "+destination.name
                let status=NSTextField(wrappingLabelWithString:date.map{"Saved to "+destination.name+" · "+$0.formatted(date:.abbreviated,time:.shortened)} ?? current)
                status.font = .preferredFont(forTextStyle:.callout);status.textColor = .secondaryLabelColor
                status.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
                let row=workStack([status])
                if let date,let owner,destination.project==owner.id,owner.unfiled != true,let showCheckHistory {
                    let id=owner.id
                    let history=WorkButton("Show in History"){showCheckHistory(id,date)}
                    history.toolTip="Find this check in the history for “"+owner.title+"”."
                    row.addArrangedSubview(history)
                }
                let save=WorkButton(title){[weak self] in self?.runReadings(4)}
                save.toolTip="Save these results and their source as a dated check in "+destination.description+".\n"+destination.folder.path
                if date==nil {save.bezelColor = .controlAccentColor}
                row.addArrangedSubview(save)
                if let last=figures.arrangedSubviews.last {figures.setCustomSpacing(8,after:last)}
                figures.addArrangedSubview(row)
            }
            for view in figures.arrangedSubviews {view.widthAnchor.constraint(lessThanOrEqualTo:figures.widthAnchor,constant:-32).isActive=true}
            let grid=WorkGrid(check.fields,check.rows,title:"Patch measurements",swatches:check.swatches){[weak self] row in
                guard check.rows.indices.contains(row) else{return}
                self?.statusMessage=zip(check.fields,check.rows[row]).filter{!$0.0.contains("printer values") && !$0.0.contains("evidence")}.map{$0+"  "+$1}.joined(separator:"   ·   ")
            }
            let whole=NSStackView(views:[figures,grid]);whole.orientation = .vertical;whole.alignment = .leading;whole.spacing=0
            for part in [figures,grid] as [NSView] {part.widthAnchor.constraint(equalTo:whole.widthAnchor).isActive=true}
            figures.setContentHuggingPriority(.required,for:.vertical)
            return (whole,true,check.source)
        }catch{readingsStatus=failureDetail(error);return (Self.message(readingsStatus),false,Self.summary(chosen))}
    }
    private func chooseReadings(){runReadings(0)}
    @objc private func runReadingsCommand(_ sender:NSMenuItem){runReadings(sender.tag)}
    private func runReadings(_ command:Int){
        do{
            let shown=readingsShown
            let keeper=try readingsKeeper(Array(selected.prefix(2)))
            if command>=2,shown?.keeper !== keeper {
                redraw();throw WorkError("The print or its files changed. Review the updated results before recording a source or saving the check.")
            }
            switch command {
            case 0:keeper.chooseReadings()
            case 1:if let readings=try keeper.chosenReadings() {keeper.mapDialog(readings.file,readings.table,index:readings.index)}
            case 2,3:
                if let shown=readingsShown,let check=shown.check,shown.files.indices.contains(command-2) {keeper.identifyEvidence(for:shown.files[command-2],side:command-2,reading:check.evidence,index:check.index)}
            default:
                guard let check=shown?.check,let destination=checkDestination,
                      keeper.checkDestination(owner:keeper.work.record.project.flatMap{readingProject?($0)})==destination else{
                    redraw();throw WorkError("Review the current check and its destination before saving.")
                }
                if check.matchesSavedCheck,keeper.lastSavedCheck != nil || keeper.work.record.checked != nil,let window=view.window {
                    let question=NSAlert()
                    question.messageText="Save a new check to "+destination.description+"?"
                    question.informativeText="This adds a dated copy. The earlier check stays in place.\n"+destination.folder.path
                    question.addButton(withTitle:"Save New Check");question.addButton(withTitle:"Cancel")
                    question.beginSheetModal(for:window){[weak self,weak keeper] answer in
                        guard answer == .alertFirstButtonReturn,let self,let keeper,self.readingsShown?.keeper===keeper,self.checkDestination==destination else{return}
                        do{try keeper.saveCheck(to:destination)}
                        catch{failureAlert(error,operation:"Couldn’t save a new check to "+destination.name).beginSheetModal(for:window)}
                    }
                }else{try keeper.saveCheck(to:destination)}
            }
        }catch{if let window=view.window {failureAlert(error,operation:"Couldn’t complete “"+Self.readingsCommands[command]+"”").beginSheetModal(for:window)}}
    }
    // MARK: The proof as a record
    /// Supplies the hidden record that owns a proof’s printing and saving commands
    var proofSession:(([CatalogProfile])throws->WorkInspector)?
    private var session:(key:String,keeper:WorkInspector)?
    private var outputKeeper:WorkInspector?
    /// Crop and pins use upright source pixels. A nil crop means the whole image.
    private(set) var crop:ProofCrop?,pins=[ProofPoint]()
    private(set) var marks=[ProofMark]()
    var workProofDirectory:(()throws->ProofWorkspace)?
    var proofPackageFolders:(()->[URL])?
    var createTargetFromSamples:((ProofSampleTargetDraft)->Void)?
    private var selectedDrawing:ProofDrawing?
    let sampleModel=ProofSamplePanelModel()
    private struct SampleRequest:Equatable {let url:URL,digest:String?,points:[ProofPoint],assignedSRGB:Bool}
    private var sampleRequest:SampleRequest?,sampleWork:BlockOperation?,sampleReadFailed=false
    private let sampleQueue:OperationQueue={
        let queue=OperationQueue();queue.maxConcurrentOperationCount=1;queue.qualityOfService = .userInitiated;return queue
    }()
    private var loadedSamples:(image:OriginalProofImage,digest:String,values:[NativeProofSample])?
    private struct SourceState {
        var url:URL?
        let digest:String?,crop:ProofCrop?,pins:[ProofPoint],marks:[ProofMark],selection:ProofDrawing?,framing:ProofFraming?
        var session:(key:String,keeper:WorkInspector)?
        let assignedSRGB:Bool
        let details:[ProofDetailPin]
        var needsReview=false
        var outputs=ProofPair.OutputHistory()
        var extent:(digest:String,size:Extent)?
    }
    private var proofOutputs=ProofPair.OutputHistory()
    private var artworkState:SourceState?,rampState:SourceState?
    private struct ScopedProof {
        var source:SourceState,artwork:SourceState?,ramps:SourceState?,sides:[ProofSide],profileOrder:[CatalogProfile.Identity]
        let presentation:ProofPresentation,view:ProofView,tool:ProofTool,overlay:ProofOverlaySettings?
        var copies=[CatalogProfile]()
    }
    private final class HistoryEntry {
        var proof:ScopedProof
        init(_ proof:ScopedProof) {self.proof=proof}
    }
    // Only the window’s UndoManager retains each snapshot, including on the redo stack.
    private struct HistoryReference {weak var entry:HistoryEntry?}
    private var proofHistory=[HistoryReference]()
    private var proofWorkspace:ProofWorkspace?
    // Current Work keeps its UUID when filed as a named project
    private var scopeID:UUID? {proofWorkspace?.id}
    private var scopeDrafts=[UUID?:ScopedProof](),archivedProofProfiles=[CatalogProfile]()
    private var scopeIssue:Error?
    private var restoringProof=false
    func archivedProfiles(for scope:UUID?)->[CatalogProfile] {scope==scopeID ? archivedProofProfiles:[]}
    private let proofWriter=ProofScopeWriter()
    private var pendingTarget:SampleRequest?
    private func currentSource()->SourceState {
        SourceState(url:proofImage,digest:imageDigest,crop:crop,pins:pins,marks:marks,selection:selectedDrawing,framing:presentation.framing,session:session,assignedSRGB:assignedSRGB,details:details.pins,needsReview:reviewArtwork,outputs:proofOutputs,extent:artworkExtent)
    }
    private func restoreSource(_ saved:SourceState?){
        proofOutputs=saved?.outputs ?? .init()
        details.restore(saved?.details ?? [])
        proofImage=saved?.url;imageDigest=saved?.digest;crop=saved?.crop;pins=saved?.pins ?? [];marks=saved?.marks ?? []
        selectedDrawing=saved?.selection;presentation.framing=saved?.framing;session=saved?.session
        reviewArtwork=saved?.needsReview ?? false;artworkExtent=saved?.extent
        imageInspection=UUID();proofPixels=nil;figuresCache=nil;wholeCache=nil
        pendingTarget=nil;sampleRequest=nil;sampleWork?.cancel();loadedSamples=nil;assignedSRGB=saved?.assignedSRGB ?? false
    }
    func prepareProofExport(in workspace:ProofWorkspace)->()throws->Void {proofWriter.prepareFlush(workspace)}
    func hasProofWork(in workspace:ProofWorkspace)->Bool {proofWriter.hasWork(in:workspace)}
    func flushProofWrites()throws {try proofWriter.flush(nil)}
    var liveProofFiles:Set<String> {
        var digests=Set(selected.map(\.digest))
        func include(_ sources:[SourceState?],_ panes:[ProofSide]){
            digests.formUnion(panes.compactMap{$0.profile?.digest})
            for source in sources {
                if let digest=source?.digest {digests.insert(digest)}
                guard let keeper=source?.session?.keeper else{continue}
                for pair in [keeper.work.record.proofPair,keeper.priorPrintedResults].compactMap({$0}) {
                    digests.formUnion([pair.imageDigest,pair.a.digest,pair.b.digest])
                }
            }
        }
        include([currentSource(),artworkState,rampState],sides)
        for draft in scopeDrafts.values {include([draft.source,draft.artwork,draft.ramps],draft.sides)}
        for item in proofHistory.compactMap(\.entry) {
            let prior=item.proof
            include([prior.source,prior.artwork,prior.ramps],prior.sides)
        }
        digests.formUnion([sampleRequest?.digest,pendingTarget?.digest].compactMap{$0})
        return digests
    }
    private func reviewProofStorage(removing reviewed:ProofStorage?=nil){
        guard let host=view.window,host.attachedSheet==nil,let proofWorkspace,scopeIssue==nil,
              reviewed==nil || reviewed?.project==proofWorkspace.folder else{return}
        let action=proofWriter.prepareStorage(proofWorkspace,packages:proofPackageFolders?() ?? [],live:liveProofFiles,removing:reviewed)
        let title=reviewed==nil ? "Checking saved proof files…":"Rechecking unused copies and moving them to the Trash…"
        withFileOperation(in:host,title:title,work:action){[weak self] result in
            guard let self,self.proofWorkspace==proofWorkspace else{return}
            do {
                let storage=try result.get()
                func size(_ bytes:Int64)->String {ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file)}
                if reviewed != nil {
                    let moved=Set(storage.unused.map{$0.url.standardizedFileURL})
                    self.archivedProofProfiles.removeAll{moved.contains($0.url.standardizedFileURL)}
                    self.merge()
                    self.statusMessage="Moved unused proof copies to the Trash · "+size(storage.unusedBytes)
                    return
                }
                let alert=NSAlert()
                alert.messageText="Proof storage · "+size(storage.bytes)
                if storage.unused.isEmpty {
                    alert.informativeText="There are no verified unused copies to remove. Lightpress keeps active artwork, profiles, saved comparison files and recovery copies."
                    alert.beginSheetModal(for:host);return
                }
                alert.informativeText="Move all \(storage.unused.count) unused project copies (\(size(storage.unusedBytes))) to the Trash? Lightpress keeps originals outside this project, active drafts, saved comparisons and recovery copies."
                let rows=storage.unused.map{[$0.url.lastPathComponent,size($0.stamp.size),$0.url.deletingLastPathComponent().lastPathComponent]}
                let grid=WorkGrid(["Unused copy","Size","SHA-256"],rows,title:"Unused proof copies",numericColumns:[])
                let digest=grid.table.tableColumns[2],font=NSFont.monospacedSystemFont(ofSize:NSFont.smallSystemFontSize,weight:.regular)
                (digest.dataCell as? NSCell)?.font=font
                digest.width=ceil((String(repeating:"0",count:64) as NSString).size(withAttributes:[.font:font]).width)+16
                alert.addButton(withTitle:"Cancel")
                alert.addButton(withTitle:"Move to Trash").hasDestructiveAction=true
                alert.fitAccessory(grid,relativeTo:host,preferredWidth:480)
                alert.beginSheetModal(for:host){[weak self] answer in
                    if answer == .alertSecondButtonReturn {self?.reviewProofStorage(removing:storage)}
                }
            }catch{
                let operation=reviewed==nil ? "Couldn’t check saved proof files":"Couldn’t finish removing unused proof copies"
                failureAlert(error,operation:operation,at:proofWorkspace.folder).beginSheetModal(for:host)
            }
        }
    }
    private func saveDisplayedProof(){
        // Empty selections and failed previews must leave the last usable proof on disk.
        if proofing,stage != nil {saveProofWorkspace()}
    }
    private func saveProofWorkspace(){
        guard !restoringProof,scopeIssue==nil,!sides.contains(where:{$0.previewIssue != nil || $0.profile?.fileIssue != nil}) else{return}
        func source(_ s:SourceState)->ProofScopeArchive.Source {
            var pin:Int?,mark:Int?
            if case .pin(let i)=s.selection{pin=i};if case .mark(let i)=s.selection{mark=i}
            return .init(asset:s.url.map{.init($0,s.digest)},crop:s.crop,pins:s.pins,marks:s.marks,selectedPin:pin,selectedMark:mark,assignedSRGB:s.assignedSRGB,framing:s.framing,details:s.details.isEmpty ? nil : s.details,needsReview:s.needsReview ? true:nil,outputs:s.outputs)
        }
        let stored=sides.map{side in ProofScopeArchive.Side(asset:side.profile.map{.init($0.url,$0.digest)},intent:side.perceptual ? .perceptual:.relative,
            bpc:side.compensation,paper:side.paper,occurrence:side.profile?.savedProof?.occurrence ?? side.profile?.occurrence,
            projectID:side.profile?.savedProof?.projectID ?? side.profile?.projectID,basis:side.profile?.basis,printCalibration:side.profile?.printCalibration,measurementMode:side.profile?.measurementMode,
            originalFile:side.profile.flatMap{if case .file(let key)=$0.proofRevision {return key};return nil},
            paperWhitePreview:side.paperWhitePreview,paperWhiteEdit:side.profile?.paperWhiteEdit)}
        let archive=ProofScopeArchive(version:1,source:source(currentSource()),artwork:artworkState.map(source),ramps:rampState.map(source),
                                     sides:stored,presentation:presentation,view:proofView.rawValue,tool:proofTool.rawValue,overlay:overlayControls.settings)
        if proofWorkspace==nil,archive.hasWork,let workProofDirectory {
            do{proofWorkspace=try workProofDirectory()}catch{statusMessage="Couldn’t create the proof workspace. "+failureDetail(error);return}
        }
        guard let proofWorkspace,archive.hasWork || hasProofWork(in:proofWorkspace) else{return}
        proofWriter.schedule(archive,in:proofWorkspace)
    }
    private func readProofWorkspace(_ project:URL,prepared:ProofScopeArchive?)throws->ScopedProof? {
        guard let archive=try prepared ?? ProofScopeArchive.open(project) else{return nil}
        let folder=ProofScopeArchive.folder(project)
        let destinations=try archive.sides.map{stored->ProofSide in
            var profile:CatalogProfile?
            if let asset=stored.asset {
                let copy=try stored.verifiedCopy(asset,in:folder)
                let exact=(local+installed).filter(copy.matchesProof)
                profile=exact.count==1 && (try? exact[0].verifiedICC()) != nil ? exact[0]:copy
                if !archivedProofProfiles.contains(where:{$0.identity==copy.identity}) {archivedProofProfiles.append(copy)}
            }
            return ProofSide(profile:profile,perceptual:stored.intent.perceptual,compensation:stored.bpc,paper:stored.paper,paperWhitePreview:stored.paperWhitePreview)
        }
        func read(_ s:ProofScopeArchive.Source)throws->SourceState {
            let url=try s.asset?.url(in:folder)
            if let url,!FileManager.default.fileExists(atPath:url.path){throw WorkError("Missing archived proof artwork: "+url.lastPathComponent)}
            let selection=s.selectedPin.map(ProofDrawing.pin) ?? s.selectedMark.map(ProofDrawing.mark)
            var history=s.outputs ?? .init()
            history.resolveLegacy(using:destinations.map(\.profile))
            return SourceState(url:url,digest:s.asset?.digest,crop:s.crop,pins:s.pins,marks:s.marks,selection:selection,framing:s.framing,session:nil,assignedSRGB:s.assignedSRGB,details:s.details ?? [],needsReview:s.needsReview ?? false,outputs:history)
        }
        var seen=Set<CatalogProfile.Identity>()
        let order=destinations.compactMap{$0.profile?.identity}.filter{seen.insert($0).inserted}
        return try ScopedProof(source:read(archive.source),artwork:archive.artwork.map(read),ramps:archive.ramps.map(read),sides:destinations,profileOrder:order,presentation:archive.presentation,
                               view:ProofView(rawValue:archive.view) ?? .proof,tool:ProofTool(rawValue:archive.tool) ?? .pan,overlay:archive.overlay)
    }
    func prepareProofRecovery(_ id:UUID)throws -> (Bool)->Void {
        try proofWriter.requireSavedBeforeRestore(id)
        let active=proofWorkspace?.id==id ? proofWorkspace:nil
        if active != nil {setProofScope(nil)}
        return { [self] registered in
            if registered {forgetProofScope(id,resuming:nil)}
            else if let active,proofWorkspace==nil {setProofScope(active)}
        }
    }
    func forgetProofScope(_ id:UUID,resuming workspace:ProofWorkspace?){
        if scopeID==id {
            session?.keeper.finish()
            setProofScope(workspace,reload:true)
        }
        scopeDrafts[id]=nil
        if previousComparison?.scope==id {previousComparison=nil}
    }
    private var editedComparisons:[(UUID?,WorkInspector)] {
        var all=[(UUID?,WorkInspector)](),seen=Set<ObjectIdentifier>()
        func add(_ id:UUID?,_ sources:[SourceState?]) {
            for state in sources {
                guard let keeper=state?.session?.keeper,keeper.physicalProofEdited,
                      seen.insert(ObjectIdentifier(keeper)).inserted else{continue}
                all.append((id,keeper))
            }
        }
        add(scopeID,[currentSource(),artworkState,rampState])
        for (id,draft) in scopeDrafts {add(id,[draft.source,draft.artwork,draft.ramps])}
        return all
    }
    func requireRemovableFiles(_ urls:Set<URL>)throws {
        for (_,keeper) in editedComparisons {
            guard let pair=keeper.work.record.proofPair else{continue}
            for id in [pair.image,pair.a.file,pair.b.file] {
                if [keeper.work.linkSlots[id],keeper.work.urls[id]].compactMap({$0}).contains(where:{urls.contains($0.standardizedFileURL)}) {
                    throw WorkError("Save or discard the printed results for “"+keeper.work.record.name+"” before removing these files.")
                }
            }
        }
    }
    func approveScopeRemoval(_ id:UUID?,in window:NSWindow,then:@escaping()->Void)->Bool {
        resolveComparisons(editedComparisons.filter{$0.0==id}.map{$0.1},in:window,then:then)
    }
    func approveScopeChange(to id:UUID?,in window:NSWindow,then:@escaping()->Void)->Bool {
        scopeID==id || approveDiscard(in:window,then:then)
    }
    func needsSavedProof(_ id:UUID)->Bool {scopeID != id && scopeDrafts[id]==nil}
    func setProofScope(_ workspace:ProofWorkspace?,reload:Bool=false,prepared:ProofWorkspace.Prepared?=nil){
        guard reload || proofWorkspace != workspace else{return}
        let id=workspace?.id
        restoringProof=true;defer{restoringProof=false}
        if scopeIssue==nil,proofWorkspace != nil || proofImage != nil || !pins.isEmpty || !marks.isEmpty {
            updateDraftComparison()
            scopeDrafts[scopeID]=currentProof()
        }
        let needsReload=reload || (scopeID==id && workspace != proofWorkspace)
        proofWorkspace=workspace;archivedProofProfiles=[];scopeIssue=nil
        let draft=scopeDrafts.removeValue(forKey:id)
        var saved=needsReload && draft?.source.session?.keeper.physicalProofEdited != true ? nil:draft
        if let workspace,saved==nil {
            do{
                if FileManager.default.fileExists(atPath:ProofScopeArchive.folder(workspace.folder).path) {try workspace.verify()}
                let checked=prepared?.current(in:workspace)==true ? prepared?.archive:nil
                saved=try readProofWorkspace(workspace.folder,prepared:checked)
            }
            catch{scopeIssue=error;saved=nil;scopeDrafts[id]=nil;archivedProofProfiles=[]}
        }
        if let saved,archivedProofProfiles.isEmpty {archivedProofProfiles=saved.copies}
        show(saved)
        if let scopeIssue{statusMessage=failureDetail(scopeIssue,at:workspace?.folder)}
        proofWriter.failed={[weak self] workspace,error in
            if self?.proofWorkspace==workspace{self?.statusMessage="Couldn’t save the proof workspace. "+failureDetail(error,at:workspace.folder)}
        }
    }
    private func currentProof()->ScopedProof {
        ScopedProof(source:currentSource(),artwork:artworkState,ramps:rampState,sides:sides,profileOrder:adopted,presentation:presentation,view:proofView,tool:proofTool,overlay:overlayControls.settings,copies:archivedProofProfiles)
    }
    private func show(_ saved:ScopedProof?){
        artworkState=saved?.artwork;rampState=saved?.ramps;presentation=saved?.presentation ?? ProofPresentation()
        overlayControls.restore(saved?.overlay)
        proofView=saved?.view ?? .proof;proofTool=saved?.tool ?? .pan;peeking=false
        sides=saved?.sides ?? [ProofSide(perceptual:true),ProofSide(perceptual:true)]
        adopted=saved?.profileOrder ?? []
        restoreSource(saved?.source)
        merge()
        if saved != nil {mode.selectedSegment=ViewMode.proof.rawValue}
        // The first viewport change in a blank workspace must not save the previous project’s pair
        let rows=IndexSet(profiles.indices.filter{adopted.contains(profiles[$0].identity)})
        selectingCatalogRows=true;table.selectRowIndexes(rows,byExtendingSelection:false);selectingCatalogRows=false
        selectionOrder=adopted
        updateMarkCounts()
        redraw();selectionChanged?();reloadChangedImage()
    }
    /// Autosave overwrites the replaced proof, so Undo holds the only copy
    private func registerProofUndo(_ replaced:ScopedProof){
        guard replaced.source.url != nil || replaced.source.crop != nil || !replaced.source.pins.isEmpty || !replaced.source.marks.isEmpty || !replaced.source.details.isEmpty else{return}
        // Closing the old comparison ended its session
        var prior=replaced
        prior.source.session=nil;prior.artwork?.session=nil;prior.ramps?.session=nil
        guard let manager=view.window?.undoManager,manager.isUndoRegistrationEnabled else{return}
        let scope=scopeID,entry=HistoryEntry(prior)
        proofHistory.removeAll{$0.entry==nil}
        proofHistory.append(.init(entry:entry))
        manager.registerUndo(withTarget:self){s in
            if s.scopeID==scope {s.restoreProof(entry.proof)}
        }
        manager.setActionName("Open Comparison")
    }
    private func restoreProof(_ prior:ScopedProof){
        if let window=view.window,!approveDiscard(in:window,then:{[weak self] in self?.restoreProof(prior)}) {return}
        let replaced=currentProof(),ended=session
        restoringProof=true;show(prior);restoringProof=false
        ended?.keeper.finish()
        registerProofUndo(replaced);saveProofWorkspace()
    }
    private var proofTool=ProofTool.pan
    private func toolButton(_ name:String,_ symbol:String,_ action:@escaping()->Void)->NSButton {
        let button=WorkButton(name,action)
        button.bezelStyle = .accessoryBarAction;button.controlSize = .small
        button.showsBorderOnlyWhileMouseInside=true
        button.image=NSImage(systemSymbolName:symbol,accessibilityDescription:nil)
        button.imagePosition = .imageOnly;button.toolTip=name;button.setAccessibilityLabel(name)
        return button
    }
    private lazy var markCounts:[CountField]=ProofMark.Kind.allCases.map{kind in
        let name=kind == .line ? "Samples along a line":"Samples per side of an area"
        let count=CountField(kind.usual,min:kind.counts.lowerBound,max:kind.counts.upperBound,label:name)
        // A partial count can fall below the minimum while the user types, and clearing the field must not resample the drawing
        for case let field as LiveTextField in count.arrangedSubviews {field.formatter=nil}
        count.blank=nil
        let caption=label(kind == .line ? "Samples":"Per side",11,.regular);caption.textColor = .secondaryLabelColor
        for case let control as NSControl in count.arrangedSubviews {control.controlSize = .small;control.font = .systemFont(ofSize:NSFont.smallSystemFontSize)}
        count.changed={[weak self] value in
            guard let self else{return}
            if self.sampleModel.current?.kind==kind {self.changeDrawingCount(value)}
            self.updateMarkCounts()
        }
        count.insertArrangedSubview(caption,at:0);count.toolTip=name;count.isHidden=true
        return count
    }
    private func selectTool(_ button:NSButton,_ active:Bool) {
        button.state=active ? .on:.off;button.setAccessibilitySelected(active)
        button.contentTintColor=active ? .controlAccentColor:nil
        button.font = .systemFont(ofSize:NSFont.smallSystemFontSize,weight:active ? .semibold:.regular)
        button.showsBorderOnlyWhileMouseInside = !active
        button.bezelColor=active ? .controlAccentColor:nil
    }
    private func updateMarkCounts(){
        let current=sampleModel.current
        var detail=""
        for (kind,count) in zip(ProofMark.Kind.allCases,markCounts) {
            count.isHidden=details.inspecting || proofTool.markKind != kind
            if !count.isHidden {
                if current?.kind==kind,case .mark(let i)=selectedDrawing,marks.indices.contains(i) {
                    let mark=marks[i]
                    if count.value != mark.count {count.value=mark.count}
                    detail="\(mark.requested) samples · "+mark.spacing
                }else if kind == .area {detail="\(count.value*count.value) samples"}
            }
        }
        for button in proofButtons {
            let active = !details.inspecting && button.tag==ProofTool.allCases.firstIndex(of:proofTool)
            selectTool(button,active)
        }
        if let inspectButton {selectTool(inspectButton,details.inspecting)}
        deleteSample?.isEnabled=selectedDrawing != nil
        reviewButton?.isEnabled = !pins.isEmpty || !marks.isEmpty
        sampleSpacing?.stringValue=detail
        sampleCount?.invalidateIntrinsicContentSize();sampleCount?.needsLayout=true
        proofToolRow?.needsLayout=true
    }
    private func chooseProofTool(_ tool:ProofTool){
        if details.inspecting {endInspection()}
        proofTool=tool
        updateMarkCounts()
        if readout.textColor == .tertiaryLabelColor {readout.stringValue=Self.readoutHint(proofTool)}
        showPins();saveProofWorkspace()
    }
    private var imageURL:URL {proofImage ?? Self.referenceImage}
    private var sessionKey:String? {Self.key(for:sides,image:proofImage)}
    private static func key(for sides:[ProofSide],image:URL?)->String? {
        guard sides.count==2,let a=sides[0].profile,let b=sides[1].profile else{return nil}
        // Keep the session across pane swaps and recheck artwork contents in keeper()
        return ([a,b].map{String(describing:$0.identity)+" "+$0.digest}.sorted()+[(image ?? referenceImage).path]).joined(separator:"|")
    }
    /// Matches the panes by profile digest, then by revision when the digests agree, then by intent and BPC
    private func aligned(_ pair:ProofPair)->ProofPair {
        guard sides.count==2,let first=sides[0].profile else{return pair}
        func settings(_ candidate:ProofPair)->Bool {
            candidate.a.intent.perceptual==sides[0].perceptual && candidate.b.intent.perceptual==sides[1].perceptual &&
            candidate.compensation==sides[0].compensation && candidate.options(forSide:1).compensation==sides[1].compensation
        }
        if pair.a.digest != pair.b.digest {return pair.b.digest==first.digest ? pair.mirrored:pair}
        if pair.a.file != pair.b.file,let id=first.savedProof?.occurrence ?? first.occurrence,[pair.a.file,pair.b.file].contains(id) {
            return pair.b.file==id ? pair.mirrored:pair
        }
        return !settings(pair) && settings(pair.mirrored) ? pair.mirrored:pair
    }
    /// Full extent in upright source pixels, before cropping
    private func original()->ProofCrop? {
        if let wholeCache,wholeCache.url==imageURL {return wholeCache.area}
        guard let area=try? pixels().artwork.full else{return nil}
        wholeCache=(imageURL,area);return area
    }
    private var wholeCache:(url:URL,area:ProofCrop)?
    /// Restores a comparison and retains its record for later print commands
    func proof(_ keeper:WorkInspector)throws {
        if session?.keeper !== keeper,let window=view.window,!approveDiscard(in:window,then:{[weak self] in
            do{try self?.proof(keeper)}catch{failureAlert(error,operation:"Couldn’t open the saved proof “"+keeper.work.record.name+"”").beginSheetModal(for:window)}
        }){return}
        guard let pair=keeper.work.record.proofPair,let a=keeper.file(pair.a.file),let b=keeper.file(pair.b.file),let image=keeper.file(pair.image) else{throw WorkError("Choose a saved comparison that includes both proofs.")}
        let files=try [a,b].map{try keeper.work.url($0).standardizedFileURL},picture=try keeper.work.url(image)
        try pair.validateGeometry(at:picture)
        let found=files.indices.compactMap{i -> CatalogProfile? in
            let digest=[pair.a.digest,pair.b.digest][i]
            let item=[a,b][i]
            guard let row=ProfileCatalog.matchingIndex(in:everything,url:files[i],occurrence:item.id,project:keeper.work.record.project),
                  everything[row].digest==digest,everything[row].fileIssue==nil,
                  (everything[row].basis ?? .standard)==keeper.work.basis(of:item) else{return nil}
            return everything[row]
        }
        let replaced=currentProof()
        guard found.count==2,inspect(found,view:.proof,restoringComparison:true) else{throw WorkError("Choose the original profiles for this proof. Its saved pair is missing or ambiguous.")}
        let first=found[0],second=found[1]
        sides=[ProofSide(profile:first,perceptual:pair.a.intent.perceptual,compensation:pair.aOptions.compensation,paper:pair.aOptions.simulatePaper,paperWhitePreview:pair.a.paperWhitePreview),
               ProofSide(profile:second,perceptual:pair.b.intent.perceptual,compensation:pair.options(forSide:1).compensation,paper:pair.options(forSide:1).simulatePaper,paperWhitePreview:pair.b.paperWhitePreview)]
        if imageDigest != pair.imageDigest {proofOutputs = .init()}
        imageInspection=UUID();imageDigest=pair.imageDigest;proofImage=picture;proofPixels=nil;figuresCache=nil;wholeCache=nil
        artworkState=nil;rampState=nil;selectedDrawing=nil;assignedSRGB=false;reviewArtwork=false
        crop=pair.crop==original() ? nil:pair.crop;proofPixels=nil
        pins=pair.points;marks=pair.marks ?? [];presentation=pair.presentation
        details.restore(pair.details ?? [])
        overlayControls.restore(pair.overlay)
        peeking=false;proofView = .proof
        if let key=sessionKey {
            keeper.changed={[weak self,weak keeper] in if let keeper {self?.follow(keeper)}}
            if session?.keeper !== keeper {session?.keeper.finish()}
            session=(key,keeper)
        }
        redraw();selectionChanged?()
        registerProofUndo(replaced)
    }
    func keeper()throws->WorkInspector {
        try checkArtwork()
        guard let make=proofSession,let key=sessionKey,let a=sides[0].profile,let b=sides[1].profile else{throw WorkError("Choose a profile for each pane.")}
        let same=a.identity==b.identity
        try checkProfiles(same ? [a]:[a,b])
        if session?.key != key {
            guard session?.keeper.physicalProofEdited != true else{throw WorkError("Save or discard the previous print comparison before changing profiles.")}
            let made=try make(same ? [a]:[a,b])
            // Opening a single loose profile leaves its proof side unset
            if same,made.work.record.a==nil {made.work.record.a=made.work.record.files.first(where:\.isProfile)?.id;made.work.record.mode="Proof"}
            made.changed={[weak self,weak made] in if let made {self?.follow(made)}}
            session?.keeper.finish();session=(key,made)
        }
        let keeper=session!.keeper
        if let kept=keeper.work.record.proofPair {
            let turned=aligned(kept)
            if turned.a.file != kept.a.file {keeper.work.record.a=turned.a.file;keeper.work.record.b=turned.b.file}
            keeper.work.record.proofPair=turned
        }
        try keeper.configureProofPair(sameProfile:same,imageURL:imageURL)
        guard let pair=keeper.work.record.proofPair,pair.a.digest==a.digest,pair.b.digest==b.digest,
              pair.imageDigest==imageDigest else{throw WorkError("The files differ from the preview. Reopen the proof and review it before printing.")}
        imageDigest=pair.imageDigest
        let next=snapshot(pair)
        guard !keeper.physicalProofEdited || Self.sameExperiment(next,pair) else{throw WorkError("Save or discard the previous print comparison before changing its settings.")}
        keeper.work.record.proofPair=next
        return keeper
    }
    private func checkArtwork()throws {
        _=try pixels()
        imageInspection=UUID()
        if let change=try Self.readArtwork(imageURL,previous:imageDigest) {
            refreshArtwork(change)
            guard imageDigest==change.digest else{throw WorkError("Resolve the previous print comparison before using this artwork.")}
        }
        guard !assignedSRGB else{throw UntaggedProofRGB()}
    }
    private func checkProfiles(_ profiles:[CatalogProfile])throws {
        for profile in profiles {
            guard icc(profile)?.digest==profile.digest,(try? OpenWork.stream(profile.url).digest)==profile.digest else{
                throw WorkError(profile.name+" has changed or is missing. Reopen the original printer profile and review the proof before using it.")
            }
        }
    }
    private func selectedOutput()throws->WorkInspector {
        guard let make=proofSession,let chosen=sides[highlightSide].profile else{throw WorkError("Choose a printer profile.")}
        if sides[0].profile?.identity==sides[1].profile?.identity {return try keeper()}
        try checkArtwork();try checkProfiles([chosen])
        let made=try make([chosen])
        if made.work.record.a==nil {made.work.record.a=made.work.record.files.first(where:\.isProfile)?.id}
        try made.configureProofPair(sameProfile:true,imageURL:imageURL)
        guard let pair=made.work.record.proofPair,pair.a.digest==chosen.digest,pair.imageDigest==imageDigest else{
            throw WorkError("The selected printer profile or artwork changed. Reopen the proof and review it before printing.")
        }
        var next=snapshot(pair)
        if let kept=recorded {
            next.a.printID=kept.a.printID;next.b.printID=kept.b.printID
            next.viewingLight=kept.viewingLight;next.printPreset=kept.printPreset;next.printPresetForB=kept.printPresetForB
        }
        made.work.record.proofPair=next
        outputKeeper=made
        return made
    }
    private func snapshot(_ pair:ProofPair)->ProofPair {
        var next=pair
        if let stage=sides[0].profile?.printCalibration {next.a.printCalibration=stage}
        if let stage=sides[1].profile?.printCalibration {next.b.printCalibration=stage}
        if let a=sides[0].profile {next.a.measurement = .init(mode:a.measurementMode,basis:a.basis,prior:pair.a.measurement)}
        if let b=sides[1].profile {next.b.measurement = .init(mode:b.measurementMode,basis:b.basis,prior:pair.b.measurement)}
        next.a.intent=sides[0].perceptual ? .perceptual:.relative;next.b.intent=sides[1].perceptual ? .perceptual:.relative
        next.a.paperWhitePreview=sides[0].paperWhitePreview;next.b.paperWhitePreview=sides[1].paperWhitePreview
        next.aOptions=ProofOptions(compensation:sides[0].compensation,simulatePaper:sides[0].paper)
        // Keep B’s print BPC independent once it has its own options, even when both previews agree
        let second=ProofOptions(compensation:sides[1].compensation,simulatePaper:sides[1].paper)
        if pair.bOptions != nil || second != next.aOptions {
            if pair.confirmedB==nil {next.printBPCForB=pair.recordedPrintBPC(forSide:1)}
            next.bOptions=second
        }
        if let crop {next.crop=crop} else if let whole=original() {next.crop=whole}
        next.points=pins;next.marks=marks.isEmpty ? nil:marks;next.presentation=presentation
        next.details = details.pins.isEmpty ? nil : details.pins
        next.overlay = overlayControls.settings
        // A new print recipe invalidates observations of the previous prints
        if !Self.sameExperiment(next,pair) {next.clearPrints()}
        return next
    }
    private func updateDraftComparison() {
        guard let session,session.keeper.physicalProofEdited,session.key==sessionKey,
              let pair=session.keeper.work.record.proofPair,imageDigest==pair.imageDigest else{return}
        let next=snapshot(pair)
        if Self.sameExperiment(next,pair) {session.keeper.work.record.proofPair=next}
    }
    static func sameExperiment(_ a:ProofPair,_ b:ProofPair)->Bool {
        a.a.intent==b.a.intent && a.b.intent==b.b.intent && a.compensation==b.compensation && a.options(forSide:1).compensation==b.options(forSide:1).compensation && a.crop==b.crop
    }
    private func follow(_ keeper:WorkInspector){
        guard session?.keeper===keeper,let pair=keeper.work.record.proofPair else{return}
        let cropped=pair.crop==original() ? nil:pair.crop
        if cropped != crop {
            selectedDrawing=selectedDrawing?.afterCrop(pair.crop,pins:pins,marks:marks)
            details.restore(pair.details ?? [])
            crop=cropped;proofPixels=nil;figuresCache=nil;presentation.framing=nil
        }else if pins != pair.points || marks != pair.marks ?? [] {
            selectedDrawing=selectedDrawing?.following(pins:pins,marks:marks,in:pair)
        }
        pins=pair.points;marks=pair.marks ?? []
        redraw();selectionChanged?();saveProofWorkspace()
        if !keeper.status.stringValue.isEmpty {statusMessage=keeper.status.stringValue}
    }
    /// Returns the stored pair when cached image and profile identities, crop, intent and BPC agree
    var recorded:ProofPair? {
        guard let session,session.key==sessionKey,let kept=session.keeper.work.record.proofPair,kept.imageDigest==imageDigest,sides.count==2 else{return nil}
        let pair=aligned(kept)
        var now=pair
        now.a.intent=sides[0].perceptual ? .perceptual:.relative;now.b.intent=sides[1].perceptual ? .perceptual:.relative
        now.compensation=sides[0].compensation;now.bOptions=ProofOptions(compensation:sides[1].compensation,simulatePaper:sides[1].paper)
        if let crop {now.crop=crop} else if let whole=original() {now.crop=whole}
        return Self.sameExperiment(now,pair) ? pair:nil
    }
    private(set) weak var autoPointButton:NSButton?
    private var autoPointWork:BlockOperation?
    private func stopAutoPoints(){
        guard let task=autoPointWork else{return}
        task.cancel();autoPointWork=nil
        autoPointButton?.isEnabled=true
        activity.show(nil)
    }
    private func addAutoPoints(_ requested:Int) {
        guard autoPointWork==nil,let request=sampleRequest,let original=proofPixels?.artwork,proofing else{return}
        let area=crop ?? original.full,limit=min(requested,ProofPair.sampleLimit-request.points.count)
        guard limit>0 else{statusMessage="Remove some samples before adding more. A target can hold up to 100,000 patches.";return}
        if let canvas=stage?.images.first,!(view.window?.firstResponder is ProofImageView) {view.window?.makeFirstResponder(canvas)}
        let task=BlockOperation()
        autoPointWork=task;autoPointButton?.isEnabled=false
        DispatchQueue.main.asyncAfter(deadline:.now()+0.2){[weak self,weak task] in
            guard let self,let task,self.autoPointWork===task else{return}
            self.activity.show("Finding sample points… Press Escape to cancel.")
        }
        task.addExecutionBlock{[weak self,weak task] in
            guard let task,!task.isCancelled else{return}
            let result=Result {()throws->[ProofPoint] in
                if let digest=request.digest,try OpenWork.stream(request.url).digest != digest {
                    throw WorkError("The source file changed. Reopen it to sample this version.")
                }
                return try original.automaticPoints(in:area,excluding:request.points,count:limit,cancelled:{task.isCancelled})
            }
            DispatchQueue.main.async{[weak self] in
                guard let self,self.autoPointWork===task else{return}
                self.stopAutoPoints()
                guard self.proofing,self.sampleRequest==request,self.stage?.window != nil else{return}
                do {
                    let added=try result.get()
                    guard !added.isEmpty else{self.statusMessage="Auto found no new colors to sample.";return}
                    self.chooseProofTool(.pan)
                    self.replaceMarks(pins:self.pins+added,marks:self.marks,selection:nil,action:"Add Auto Points")
                }catch{self.statusMessage="Couldn’t add sample points. "+failureDetail(error,at:request.url)}
            }
        }
        sampleQueue.addOperation(task)
    }

    /// Adds a sample at a normalized position in the visible crop
    func pin(at place:NSPoint){
        guard let area=crop ?? original() else{return}
        let point=area.point(at:place)
        guard !pins.contains(point) else{return}
        replaceMarks(pins:pins+[point],marks:marks,selection:.pin(pins.count),action:"Add Sample")
    }
    private func pinPlaces()->[NSPoint] {
        guard let area=crop ?? original() else{return []}
        return pins.filter(area.contains).map{NSPoint(x:(CGFloat($0.x-area.x)+0.5)/CGFloat(area.width),y:(CGFloat($0.y-area.y)+0.5)/CGFloat(area.height))}
    }
    /// Endpoints are normalized to the visible crop
    func mark(from start:NSPoint,to end:NSPoint){
        guard let kind=proofTool.markKind,let index=ProofMark.Kind.allCases.firstIndex(of:kind),let area=crop ?? original() else{return}
        let mark=ProofMark(kind:kind,from:area.point(at:start),to:area.point(at:end),count:markCounts[index].value)
        guard !marks.contains(mark) else{return}
        replaceMarks(pins:pins,marks:marks+[mark],selection:.mark(marks.count),action:"Draw "+kind.rawValue)
    }
    func removeMark(at index:Int){
        guard marks.indices.contains(index) else{return}
        var next=marks;next.remove(at:index)
        replaceMarks(pins:pins,marks:next,selection:selectedDrawing?.removing(.mark(index)),action:"Delete "+marks[index].kind.rawValue)
    }
    private func replaceMarks(pins nextPins:[ProofPoint],marks nextMarks:[ProofMark],selection:ProofDrawing?,action:String){
        guard nextPins != pins || nextMarks != marks else{return}
        if let problem=ProofPair.sampleProblem(pins:nextPins,marks:nextMarks,previousPins:pins,previousMarks:marks) {
            statusMessage=problem;sampleModel.error=problem
            showPins();updateMarkCounts()
            return
        }
        applyMarks(pins:nextPins,marks:nextMarks,selection:selection,action:action)
    }
    private func applyMarks(pins nextPins:[ProofPoint],marks nextMarks:[ProofMark],selection:ProofDrawing?,action:String){
        let priorPins=pins,priorMarks=marks,priorSelection=selectedDrawing,key=sessionKey,digest=imageDigest,scope=scopeID,area=crop
        if statusMessage==sampleModel.error {statusMessage=""}
        sampleModel.error=""
        view.window?.undoManager?.registerUndo(withTarget:self){s in
            guard s.scopeID==scope,s.sessionKey==key,s.imageDigest==digest,s.crop==area,s.pins==nextPins,s.marks==nextMarks else{return}
            // Restoring an oversized legacy grid is safe. syncSamples still blocks loading its pixels.
            s.applyMarks(pins:priorPins,marks:priorMarks,selection:priorSelection,action:action)
        }
        view.window?.undoManager?.setActionName(action)
        pins=nextPins;marks=nextMarks;selectedDrawing=selection;showPins();syncSamples();selectionChanged?();saveProofWorkspace()
    }
    func approveDiscard(in window:NSWindow,then:@escaping()->Void)->Bool {
        resolveComparisons(editedComparisons.map{$0.1},in:window,then:then)
    }
    private func resolveComparisons(_ keepers:[WorkInspector],in window:NSWindow,then:@escaping()->Void)->Bool {
        guard let keeper=keepers.first(where:{$0.physicalProofEdited}) else{return true}
        guard window.attachedSheet==nil else{return false}
        let alert=NSAlert();alert.messageText="Save the print comparison?"
        let title=keeper.work.record.project.flatMap{id in keeper.projects().first{$0.0==id}?.2} ?? keeper.work.record.projectName
        let owner=title.map{$0+" · "} ?? ""
        alert.informativeText=owner+keeper.work.record.name+"\n\nDiscarding these changes removes your unsaved print IDs, presets and observations."
        alert.addButton(withTitle:"Save Pair…");alert.addButton(withTitle:"Cancel");alert.addButton(withTitle:"Discard").hasDestructiveAction=true
        alert.beginSheetModal(for:window){[weak self] response in
            guard let self else{return}
            func finish() {
                if self.resolveComparisons(keepers,in:window,then:then) {then()}
            }
            if response == .alertFirstButtonReturn {
                if keeper===self.session?.keeper {self.updateDraftComparison()}
                keeper.saveProof(then:finish)
            }
            if response == .alertThirdButtonReturn {
                keeper.work.record.proofPair?.restorePrints(from:keeper.priorPrintedResults)
                keeper.physicalProofEdited=false;self.selectionChanged?()
                // Closing the workspace or asking about the next proof needs the sheet to be gone.
                DispatchQueue.main.async{finish()}
            }
        }
        return false
    }
    private func showPins(){
        let places=pinPlaces(),area=crop ?? original()
        func place(_ point:ProofPoint)->NSPoint {
            area.map{NSPoint(x:(CGFloat(point.x-$0.x)+0.5)/CGFloat($0.width),y:(CGFloat(point.y-$0.y)+0.5)/CGFloat($0.height))} ?? .zero
        }
        let drawn=marks.map{mark in
            let all=mark.points,step=max(1,(all.count+511)/512)
            return (kind:mark.kind,from:place(mark.from),to:place(mark.to),samples:stride(from:0,to:all.count,by:step).map{place(all[$0])})
        }
        for image in stage?.images ?? [] {
            image.pins=places;image.marks=drawn;image.tool=proofTool;image.selection=selectedDrawing
            image.toolTip=proofTool.instruction
        }
    }
    private func selectDrawing(_ drawing:ProofDrawing?) {
        guard selectedDrawing != drawing else{return}
        selectedDrawing=drawing;showPins();syncSamples();saveProofWorkspace()
        if proofInspector.tab == .selection { selectionChanged?() }
    }
    private func deleteDrawing(_ drawing:ProofDrawing?=nil){
        switch drawing ?? selectedDrawing {
        case .pin(let index) where pins.indices.contains(index):
            var next=pins;next.remove(at:index)
            replaceMarks(pins:next,marks:marks,selection:selectedDrawing?.removing(.pin(index)),action:"Delete Point")
        case .mark(let index) where marks.indices.contains(index):
            removeMark(at:index)
        default:break
        }
    }
    private func changeDrawingCount(_ n:Int){
        guard !sampleModel.reviewingGrid,case .mark(let index)=selectedDrawing,marks.indices.contains(index),marks[index].kind.counts.contains(n),marks[index].count != n else{return}
        var next=marks;next[index]=marks[index].resampled(count:n)
        guard !next[index].points.isEmpty else{
            sampleModel.error="Every pixel on this grid is excluded. Choose a different count."
            sampleModel.typed=String(marks[index].count);return
        }
        applyDrawingEdit(pins:pins,marks:next,selection:.mark(index),action:"Change Sample Count")
    }
    private func applyDrawingEdit(pins nextPins:[ProofPoint],marks nextMarks:[ProofMark],selection:ProofDrawing,action:String){
        let apply={ [weak self] in
            guard let self else{return}
            self.replaceMarks(pins:nextPins,marks:nextMarks,selection:selection,action:action)
            if case .mark(let index)=selection,self.marks==nextMarks,
               let kind=ProofMark.Kind.allCases.firstIndex(of:nextMarks[index].kind){
                self.markCounts[kind].value=nextMarks[index].count
            }
        }
        guard case .mark(let index)=selection,marks.indices.contains(index) else{apply();return}
        let before=marks[index],after=nextMarks[index],lost=before.unrepresentedExclusions(on:after)
        guard !lost.isEmpty else{apply();return}
        sampleModel.typed=String(before.count);updateMarkCounts()
        guard let window=view.window,!sampleModel.reviewingGrid else{return}
        pendingTarget=nil;sampleModel.reviewingGrid=true
        let previousMarks=marks,previousPins=pins,scope=scopeID,key=sessionKey,digest=imageDigest,area=crop
        ProofGridReview.present(in:window,before:before,after:after,missing:lost){[weak self] approved in
            guard let self else{return}
            self.sampleModel.reviewingGrid=false
            guard approved,self.scopeID==scope,self.sessionKey==key,self.imageDigest==digest,self.crop==area,
                  self.marks==previousMarks,self.pins==previousPins else{return}
            apply()
        }
    }
    private func excludePixel(_ p:ProofPoint){
        var kept=marks,selection=selectedDrawing
        for i in kept.indices.reversed(){
            kept[i].remove(p)
            if kept[i].points.isEmpty {kept.remove(at:i);selection=selection?.removing(.mark(i))}
        }
        if let i=pins.firstIndex(of:p){selection=selection?.removing(.pin(i))}
        if sampleModel.selectedPixel==p {
            // Move to the neighbor so a second click cannot remove an unrelated sample
            func neighbor(_ entries:[NativeProofSample])->ProofPoint? {
                let target=entries.filter{$0.alpha>0},list=target.contains{$0.point==p} ? target:entries
                guard list.count>1,let i=list.firstIndex(where:{$0.point==p}) else{return nil}
                return list[i+1<list.count ? i+1:i-1].point
            }
            sampleModel.selectedPixel=neighbor(sampleModel.entries) ?? neighbor(sampleModel.allEntries)
        }
        replaceMarks(pins:pins.filter{$0 != p},marks:kept,selection:selection,action:"Remove Sample")
    }
    private func editDrawing(_ item:ProofDrawing,handle:ProofImageView.Handle,dx:Int,dy:Int){
        guard let area=crop ?? original() else{return}
        func move(_ p:ProofPoint,_ x:Int,_ y:Int)->ProofPoint {
            ProofPoint(x:min(area.x+area.width-1,max(area.x,p.x+x)),y:min(area.y+area.height-1,max(area.y,p.y+y)))
        }
        switch item {
        case .pin(let i) where pins.indices.contains(i):
            var next=pins;next[i]=move(next[i],dx,dy)
            guard next != pins,Set(next).count==next.count else{return}
            replaceMarks(pins:next,marks:marks,selection:item,action:"Move Point")
        case .mark(let i) where marks.indices.contains(i):
            var next=marks;let m=marks[i]
            if handle == .body{
                next[i].translate(dx:dx,dy:dy,in:area)
            }else{
                next[i].from=move(m.from,handle.contains(.fromX) ? dx:0,handle.contains(.fromY) ? dy:0)
                next[i].to=move(m.to,handle.contains(.toX) ? dx:0,handle.contains(.toY) ? dy:0)
            }
            guard !next[i].points.isEmpty else{
                statusMessage="This edit leaves no visible samples. Extend the drawing or change its sample count."
                showPins();return
            }
            replaceMarks(pins:pins,marks:next,selection:item,action:"Edit "+m.kind.rawValue)
        default:break
        }
    }
    private func syncSamples() {
        updateShelfHeight()
        let pointItems=pins.indices.map{ProofDrawingItem(id:.pin($0),title:"Point "+String($0+1),count:nil,kind:nil)}
        let markItems=marks.enumerated().map{ProofDrawingItem(id:.mark($0.offset),title:$0.element.kind.rawValue+" "+String($0.offset+1),count:$0.element.count,kind:$0.element.kind)}
        let items=pointItems+markItems
        if !items.contains(where:{$0.id==selectedDrawing}){selectedDrawing=nil}
        sampleModel.drawings=items;sampleModel.selection=selectedDrawing;updateMarkCounts()
        sampleModel.choose={[weak self] in self?.selectDrawing($0)};sampleModel.remove={[weak self] in self?.deleteDrawing()}
        sampleModel.changeCount={[weak self] in self?.changeDrawingCount($0)};sampleModel.exclude={[weak self] in self?.excludePixel($0)}
        sampleModel.make={[weak self] in
            guard let self,!self.sampleModel.reviewingGrid else{return}
            self.makeSampleTarget()
        }
        sampleModel.deselect={[weak self] in self?.selectDrawing(nil)}
        sampleModel.add={[weak self] in self?.enterProofMark()}
        sampleModel.edit={[weak self] in self?.enterProofMark(self?.selectedDrawing)}
        sampleModel.review={[weak self] in self?.reviewSamples()}
        sampleModel.clear={[weak self] in self?.clearDrawings()}
        if case .mark(let i)=selectedDrawing {sampleModel.geometry=marks[i].descriptionForSampling}
        else {sampleModel.geometry=""}
        let request=SampleRequest(url:imageURL,digest:imageDigest,points:ProofPair.orderedSamples(pins:pins,marks:marks,limit:ProofPair.sampleLimit+1),assignedSRGB:assignedSRGB)
        if sampleRequest==request,!sampleReadFailed {if loadedSamples != nil {displaySamples()};return}
        stopAutoPoints()
        // A waiting Create Target belongs to the drawings it was clicked for
        pendingTarget=nil;sampleReadFailed=false
        sampleRequest=request;sampleWork?.cancel();loadedSamples=nil;sampleModel.entries=[];sampleModel.allEntries=[];sampleModel.canMake=false
        guard !request.points.isEmpty else{sampleModel.selectedPixel=nil;sampleModel.caption="";return}
        guard request.points.count<=ProofPair.sampleLimit else{sampleModel.caption="Reduce the number of samples to fit the 100,000-patch limit.";return}
        sampleModel.caption="Reading source pixels…"
        let task=BlockOperation();sampleWork=task
        task.addExecutionBlock{[weak self,weak task] in
            guard let task,!task.isCancelled else{return}
            let result=Result{()throws->(OriginalProofImage,String,[NativeProofSample]) in
                let digest=try OpenWork.stream(request.url).digest
                if let expected=request.digest,digest != expected{throw WorkError("The source file changed. Reopen it to sample this version.")}
                let source=try OriginalProofImage(request.url,assumeSRGB:request.assignedSRGB)
                return (source,digest,try source.nativeSamples(request.points,cancelled:{task.isCancelled}))
            }
            DispatchQueue.main.async{[weak self] in
                guard let self,!task.isCancelled,self.sampleRequest==request else{return}
                switch result {case .success(let loaded):self.loadedSamples=loaded;self.displaySamples()
                    if self.pendingTarget==request {self.pendingTarget=nil;self.makeSampleTarget()}
                case .failure(let error):
                    self.sampleReadFailed=true;self.pendingTarget=nil
                    self.sampleModel.caption=failureDetail(error,at:request.url)}
            }
        }
        sampleQueue.addOperation(task)
    }
    private func displaySamples(){
        guard let data=loadedSamples else{return}
        var selected=[ProofPoint]()
        switch selectedDrawing {
        case .pin(let i) where pins.indices.contains(i):selected=[pins[i]]
        case .mark(let i) where marks.indices.contains(i):selected=marks[i].points
        default:selected=data.values.map(\.point)
        }
        let byPoint=Dictionary(uniqueKeysWithValues:data.values.map{($0.point,$0)})
        sampleModel.allEntries=data.values
        sampleModel.entries=selected.compactMap{byPoint[$0]}
        sampleModel.reconcilePixel(reviewingAll:reviewFrames != nil)
        let n=sampleModel.entries.count,transparent=data.values.filter{$0.alpha==0}.count
        let model=[1:"Gray",3:"RGB",4:"CMYK"][data.image.channels] ?? "Channels"
        let selection=selectedDrawing==nil ? "All drawings":"Selection"
        sampleModel.caption=selection+" · "+(n==1 ? "1 source pixel":"\(n) distinct source pixels")+" · \(model) · \(data.image.image.bitsPerComponent)-bit · "+data.image.sourceName
        sampleModel.canMake=createTargetFromSamples != nil && data.values.count>transparent
    }
    private func makeSampleTarget(){
        if loadedSamples==nil{pendingTarget=sampleRequest;return}
        guard let data=loadedSamples,let request=sampleRequest,let window=view.window,let create=createTargetFromSamples else{return}
        let values=data.values.filter{$0.alpha>0}
        func deliver(_ convert:Bool){
            guard self.sampleRequest==request else{return}
            do{
                let rgb=try data.image.targetRGB(values,convertToSRGB:convert)
                guard !rgb.isEmpty,rgb.allSatisfy({$0.count==3 && $0.allSatisfy{(0...1).contains($0)}}) else{throw WorkError("These source values exceed the target’s RGB range.")}
                create(ProofSampleTargetDraft(name:request.url.deletingPathExtension().lastPathComponent,sourceProfileName:data.image.sourceName,
                    sourceProfileDigest:data.image.assignedSRGB ? "":data.image.profileDigest,rgb:rgb,imageDigest:data.digest,bitsPerComponent:data.image.image.bitsPerComponent,
                    points:values.map(\.point),alpha:values.map{Double($0.alpha)},conversion:convert ? "Source to sRGB · relative colorimetric, BPC off":nil))
            }catch{failureAlert(error,operation:"Couldn’t create a target from these samples",at:request.url).beginSheetModal(for:window)}
        }
        if data.image.channels==3 {deliver(false);return}
        let alert=NSAlert();alert.messageText="Convert these source samples to sRGB?"
        alert.informativeText="The target needs RGB values. Lightpress will convert the samples from "+data.image.sourceName+" to sRGB using relative colorimetric intent with black point compensation off."
        alert.addButton(withTitle:"Convert and Create Target");alert.addButton(withTitle:"Cancel")
        alert.beginSheetModal(for:window){if $0 == .alertFirstButtonReturn {deliver(true)}}
    }
    static let proofCommands=["Switch Artwork / Reference Ramps","Clear All Drawings","Crop Image…","Inspect Sample Predictions…","Record Printed Results…","Export Print Package…","Save Comparison…","Add drawing by coordinates…","Print…","Export Selected Proof Package…","Preview Test Sheets…"]
    static let printCommand=8
    private enum TestSheetStep:String {
        case artwork="Choose artwork for a test sheet…"
        case profile="Choose an RGB printer profile"
        case pin="Inspect and pin a detail for a test sheet…"
        case preview="Preview Test Sheets…"
    }
    private var testSheetStep:TestSheetStep {
        if proofImage==nil || assignedSRGB {return .artwork}
        if outputProblem(highlightSide,direct:true) != nil {return .profile}
        return details.pins.isEmpty ? .pin:.preview
    }
    private func chooseTestSheetProfile(){
        guard let stage else{return}
        let index=highlightSide
        let menu=NSMenu(title:TestSheetStep.profile.rawValue)
        menu.addItem(.sectionHeader(title:menu.title+" for "+(index==0 ? "A":"B")))
        if let issue=outputProblem(index,direct:true){menu.addItem(.sectionHeader(title:issue.label))}
        for profile in everything where profile.purpose=="Printer output" && profile.space=="RGB " && profile.fileIssue==nil && !profile.digest.isEmpty {
            let item=RowCommand(profileChoice(profile)){[weak self] in
                guard let self,self.everything.contains(profile) else{return}
                _=self.selectProfile(profile,for:index)
            }
            item.toolTip=profile.url.path;menu.addItem(item)
        }
        if let add=libraryCommands?().first {menu.addItem(.separator());menu.addItem(add)}
        if sides[index].profile?.space != "RGB ",outputProblem(index,direct:false)==nil {
            menu.addItem(.separator())
            let export=menu.addItem(withTitle:"Export Print Package…",action:#selector(runProofCommand(_:)),keyEquivalent:"")
            export.target=self;export.tag=presentation.layout == .single ? 5:9
        }
        menu.popUp(positioning:nil,at:NSPoint(x:stage.bounds.midX,y:stage.bounds.maxY),in:stage)
    }
    private static func missingArtworkHint(_ artwork:URL?)->String {
        guard let artwork,!FileManager.default.fileExists(atPath:artwork.path) else{return ""}
        return "\nChoose Image and open the original “"+artwork.lastPathComponent+"” or an identical copy."
    }
    static func proofFailureTitle(_ command:Int,side:Int)->String {
        let proof=side==0 ? "Proof A":"Proof B"
        switch command {
        case 2:return "Couldn’t crop the artwork"
        case 3:return "Couldn’t inspect sample predictions"
        case 4:return "Couldn’t record printed results"
        case 5:return "Couldn’t export the print package"
        case 6:return "Couldn’t save the comparison"
        case printCommand:return "Couldn’t prepare "+proof+" for printing"
        case 9:return "Couldn’t export the package for "+proof
        case 10:return "Couldn’t preview test sheets for "+proof
        default:return "Couldn’t update "+proof
        }
    }
    private(set) lazy var proofMenu:NSPopUpButton={
        let menu=menuButton("Proof Actions",symbol:"ellipsis.circle",label:"Proof commands")
        for index in [8,5,9,10,6,4,2,7,1,3] {
            let title=Self.proofCommands[index]
            if [6,2,3].contains(index) {menu.menu?.addItem(.separator())}
            let item=menu.menu?.addItem(withTitle:title,action:#selector(runProofCommand(_:)),keyEquivalent:"");item?.target=self;item?.tag=index
        }
        menu.controlSize = .small;menu.font = .systemFont(ofSize:NSFont.smallSystemFontSize);menu.setAccessibilityLabel("Proof commands")
        return menu
    }()
    var proofCommandsActive:()->Bool={true}
    var proofWindowIsKey:(NSWindow)->Bool={ $0.isKeyWindow }
    private func outputProblem(_ index:Int,direct:Bool)->(label:String,help:String)? {
        guard let profile=sides[index].profile else{return ("Select a printer profile","Select a printer output profile.")}
        if let issue=profile.fileIssue {return ("Profile unavailable for printing",issue)}
        if let issue=sides[index].previewIssue {return ("Resolve the preview before printing",issue.reason)}
        if assignedSRGB {return ("Embed the artwork profile before printing","Preview only. Embed the source profile in the artwork before printing.")}
        if profile.purpose != "Printer output" {return ("Choose a printer output profile","Preview only. Choose a printer output profile to print or export.")}
        if direct && profile.space != "RGB " {return ("Export a print package for this profile","Direct printing requires an RGB printer profile. Export a print package for this profile.")}
        if direct,let printer=icc(profile),PrintCalibration.effective(profile.printCalibration,for:printer) == .unknown {
            return ("Verify the target calibration before printing",PrintCalibration.unknown.instruction)
        }
        return nil
    }
    func canRun(proofCommand index:Int)->Bool {
        guard scopeIssue==nil,proofCommandsActive(),proofing,mode.isEnabled,sessionKey != nil,!view.isHiddenOrHasHiddenAncestor,let window=view.window,proofWindowIsKey(window),window.attachedSheet==nil else{return false}
        if index==10 {return proofSession != nil}
        if assignedSRGB && [2,3,4,5,6,8,9].contains(index){return false}
        if [4,6].contains(index),sides.contains(where:{$0.previewIssue != nil}) {return false}
        if index==9 && presentation.layout == .single {return false}
        if [5,8,9].contains(index) {
            let outputs=index==5 && presentation.layout != .single ? [0,1]:[highlightSide]
            if outputs.contains(where:{outputProblem($0,direct:index==8) != nil}) {return false}
        }
        return index==0 ? (proofImage != nil || artworkState != nil):index==1 ? !pins.isEmpty || !marks.isEmpty:index==7 || proofSession != nil
    }
    @objc func validateMenuItem(_ item:NSMenuItem)->Bool {
        guard item.action == #selector(runProofCommand(_:)) else{return true}
        let enabled=canRun(proofCommand:item.tag)
        if item.tag==10 {
            item.title=enabled ? testSheetStep.rawValue:Self.proofCommands[10]
            item.toolTip=enabled ? "Test sheets require tagged artwork, an RGB printer profile and a pinned detail.":nil
        }
        return enabled
    }
    @objc func runProofCommand(_ sender:NSMenuItem){
        guard canRun(proofCommand:sender.tag) else{return}
        let output=highlightSide,artwork=proofImage
        if sender.tag==10 {
            switch testSheetStep {
            case .artwork:pickImage();return
            case .profile:chooseTestSheetProfile();return
            case .pin:
                if details.selection==nil {details.inspectCenter()} else{proofInspector.show(.selection)}
                return
            case .preview:break
            }
        }
        switch sender.tag {
        case 0:
            guard let window=view.window,approveDiscard(in:window,then:{[weak self] in self?.runProofCommand(sender)}) else{return}
            switchProofSource()
        case 1:clearDrawings()
        case 7:enterProofMark()
        default:
            do{
                let single=[8,9,10].contains(sender.tag) || (sender.tag==5 && presentation.layout == .single)
                let keeper=try single ? selectedOutput():self.keeper()
                let scope=scopeID,key=sessionKey,digest=imageDigest,area=crop,order=sides.map{$0.profile?.identity}
                let current={ [weak self] in
                    guard let self else{return false}
                    return self.scopeID==scope && self.sessionKey==key && self.imageDigest==digest &&
                        self.crop==area && self.sides.map{$0.profile?.identity}==order
                }
                if reviewArtwork,[4,5,6,8,9,10].contains(sender.tag),let window=view.window {
                    let alert=NSAlert();alert.messageText="Review the updated artwork before continuing"
                    let geometry=(area ?? original()).map{"Crop from the top left · X \($0.x), Y \($0.y), \($0.width) × \($0.height) pixels"} ?? "Full artwork"
                    alert.informativeText=imageURL.lastPathComponent+" changed on disk. Check the image, crop and sample positions.\n\n"+geometry
                    alert.addButton(withTitle:"Return to Proof");alert.addButton(withTitle:"Use Updated Artwork")
                    alert.beginSheetModal(for:window){[weak self] answer in
                        guard answer == .alertSecondButtonReturn else{return}
                        // AppKit can still report the review sheet attached during its completion
                        DispatchQueue.main.async{[weak self] in
                            guard let self,current(),self.view.window===window,self.canRun(proofCommand:sender.tag) else{return}
                            self.reviewArtwork=false;self.saveProofWorkspace();self.runProofCommand(sender)
                        }
                    }
                    return
                }
                let revisions=sides.map{$0.profile?.proofRevision}
                func completed(_ message:String,_ outputs:[Int:ProofPair.PrintUse]){
                    guard current() else{return}
                    self.statusMessage=message
                    if !outputs.isEmpty {
                        self.proofOutputs.remember(outputs,for:revisions)
                        self.saveProofWorkspace()
                    }
                }
                switch sender.tag {
                case 2:
                    if let window=view.window,approveDiscard(in:window,then:{keeper.editProofCrop()}) {keeper.editProofCrop()}
                case 3:keeper.inspectTransition(side:highlightSide,selection:selectedDrawing)
                case 10:
                    if let window=view.window,output==highlightSide,testSheetStep == .preview {
                        try keeper.previewTestSheets(side: output, details: details.pins.map { (name: $0.name, crop: $0.crop) }, in: window)
                    }
                case 4:
                    guard let pair=keeper.work.record.proofPair else{return}
                    let receipts=revisions.enumerated().map{side,revision in
                        revision.map{proofOutputs.choices(for:pair,side:side,revision:$0)} ?? []
                    }
                    keeper.recordPrintedResults(receipts){[weak self,weak keeper] in current() && self?.session?.keeper===keeper}
                case 5,9:
                    if let window=view.window {keeper.exportProofHandoff(side:single ? highlightSide:nil,in:window,completed:completed)}
                case Self.printCommand:
                    if let window=view.window {
                        keeper.printProof(side:highlightSide,in:window,submitted:completed)
                    }
                default:keeper.saveProof()
                }
            }catch is UntaggedProofRGB {
                if let window=view.window,window.attachedSheet==nil {offerAssignment(imageURL,in:window)}
            }catch{
                let operation=Self.proofFailureTitle(sender.tag,side:output),hint=Self.missingArtworkHint(artwork)
                if let window=view.window,window.attachedSheet==nil {
                    let alert=failureAlert(error,operation:operation)
                    if !hint.isEmpty {alert.informativeText=(alert.informativeText+hint).trimmingCharacters(in:.newlines)}
                    alert.beginSheetModal(for:window)
                }else{statusMessage=operation+". "+failureDetail(error)+hint}
            }
        }
    }
    private func clearDrawings(){
        replaceMarks(pins:[],marks:[],selection:nil,action:"Clear All Drawings")
    }
    private func enterProofMark(_ drawing:ProofDrawing?=nil){
        guard let area=crop ?? original(),let window=view.window,window.attachedSheet==nil else{return}
        // The sheet replaces the pins it opened with, which would drop points that arrive behind it
        stopAutoPoints()
        let editor=ProofCoordinateEditor(area:area,pins:pins,marks:marks,item:drawing,tool:proofTool,counts:markCounts.map(\.value))
        editor.begin(in:window){[weak self] points,lines,selection in
            self?.applyDrawingEdit(pins:points,marks:lines,selection:selection,action:drawing==nil ? "Add Drawing":"Edit Drawing")
        }
    }
    private weak var reviewFrames:ProofSampleFrames?
    private func updateReview(){
        reviewFrames?.update(detailFrames,sides:presentation.layout == .single ? [highlightSide]:[0,1],status:highlightStatus(at:))
    }
    private func reviewSamples(){
        guard let window=view.window,window.attachedSheet==nil,!sampleModel.drawings.isEmpty else{return}
        sampleModel.reconcilePixel()
        let sheet=NSWindow(contentRect:.init(x:0,y:0,width:590,height:416),styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        sheet.title="Review samples and target"
        sheet.contentMinSize = .init(width:550,height:390)
        let frames=ProofSampleFrames()
        reviewFrames=frames
        if let source=try? pixels(){prepareHighlights(source)}
        updateReview()
        let review=ProofSampleReview(model:sampleModel,area:crop ?? original(),preview:frames,undo:window.undoManager){[weak window,weak sheet] make in
            if let sheet {window?.endSheet(sheet,returnCode:make ? .OK:.cancel)}
        }
        sheet.contentViewController=NSHostingController(rootView:review)
        window.beginSheet(sheet){[weak self] answer in
            sheet.contentViewController=nil
            self?.reviewFrames=nil
            self?.sampleModel.reconcilePixel()
            if answer == .OK {self?.makeSampleTarget()}
        }
    }
    private func drawingMenu(_ target:ProofDrawing?,detail:Bool,place:Int,image:ProofImageView,point:NSPoint)->NSMenu{
        let menu=NSMenu()
        func add(_ title:String,_ command:@escaping(ProfileBrowser)->Void){
            menu.addItem(RowCommand(title){[weak self] in if let self{command(self)}})
        }
        if let target,let item=sampleModel.drawings.first(where:{$0.id==target}){
            menu.addItem(.sectionHeader(title:item.title))
            let name=item.kind?.rawValue.lowercased() ?? "point"
            if target==selectedDrawing {add("Deselect "+name){$0.selectDrawing(nil)}}
            else {add("Select "+name){$0.selectDrawing(target)}}
            add("Edit "+name+(item.kind==nil ? " coordinates…":" coordinates and samples…")){$0.enterProofMark(target)}
            add("Review samples and target…"){$0.selectDrawing(target);$0.reviewSamples()}
            add("Delete "+name){$0.deleteDrawing(target)}
        }else if detail {
            if details.selectedID != nil {add("Unpin Detail"){$0.details.remove()}}
            else {add("Pin Detail"){$0.details.pin()}}
            add("Return to Image"){$0.endInspection()}
        }else{
            add("Add drawing by coordinates…"){$0.enterProofMark()}
            if !sampleModel.drawings.isEmpty {
                add("Review samples and target…"){$0.reviewSamples()}
                add("Clear All Drawings"){$0.clearDrawings()}
            }
        }
        if let undo=view.window?.undoManager,undo.canUndo || undo.canRedo {
            menu.addItem(.separator())
            if undo.canUndo {add(undo.undoMenuItemTitle){$0.view.window?.undoManager?.undo()}}
            if undo.canRedo {add(undo.redoMenuItemTitle){$0.view.window?.undoManager?.redo()}}
        }
        menu.addItem(.separator())
        add("Fit artwork"){browser in
            if let stage=browser.stage{stage.zoom(by:1/stage.zoom(at:place),at:place)}
        }
        if presentation.layout != .single {
            let outputs:[Int]
            if presentation.layout == .overlay {outputs=orderedSides}
            else if presentation.layout == .split,image.overlayImage != nil {
                let rect=image.visibleImageRect
                outputs=[orderedSides[point.x<rect.minX+rect.width*presentation.split ? 0:1]]
            }else{outputs=[orderedSides[place]]}
            for side in outputs {
                let letter=side==0 ? "A":"B"
                add("Show only "+letter+" and select for printing"){$0.showOnly(side)}
                add("Select "+letter+" for printing"){$0.selectProofSide(side)}
            }
            add("Swap positions"){$0.swapPositions()}
        }
        return menu
    }
    private func resetProofImage(){
        proofOutputs = .init()
        details.restore([])
        imageDigest=nil;imageInspection=UUID();proofImage=nil;proofPixels=nil;figuresCache=nil;wholeCache=nil;reviewArtwork=false
        crop=nil;pins=[];marks=[];presentation.framing=nil;selectedDrawing=nil;artworkState=nil;rampState=nil;assignedSRGB=false
    }
    @objc private func switchProofSource(){
        let saved=currentSource()
        let other:SourceState?
        if proofImage != nil{artworkState=saved;other=rampState;rampState=nil}
        else{guard let artworkState else{return};rampState=saved;other=artworkState;self.artworkState=nil}
        restoreSource(other)
        redraw();selectionChanged?();reloadChangedImage();saveProofWorkspace()
    }
    private static func readArtwork(_ url:URL,previous:String?,assumeSRGB:Bool=false)throws->(digest:String,pixels:ProofPixels)? {
        let digest=try OpenWork.stream(url).digest
        guard digest != previous else{return nil}
        let pixels=try ProofPixels(url,assumeSRGB:assumeSRGB)
        guard try OpenWork.stream(url).digest==digest else{throw WorkError("The artwork changed while Lightpress was opening it. Open it again.")}
        return (digest,pixels)
    }
    private func currentDigest(for url:URL)->String? {url.standardizedFileURL==imageURL.standardizedFileURL ? imageDigest:nil}
    private func applyArtwork(_ url:URL,_ loaded:(digest:String,pixels:ProofPixels)?) {
        guard let loaded else{return}
        // A reopened project shows its own copy of the artwork, so compare contents instead of paths
        if let current=proofImage,loaded.digest==imageDigest {
            if !FileManager.default.fileExists(atPath:current.path) {
                let attached=session?.key==sessionKey
                imageInspection=UUID();proofImage=url
                if attached,let key=sessionKey {session?.key=key}
                redraw();selectionChanged?();saveProofWorkspace()
            }
            return
        }
        if let window=view.window,!approveDiscard(in:window,then:{[weak self] in self?.openArtwork(url,in:window,assumeSRGB:loaded.pixels.assignedSRGB)}){return}
        // The reference ramps hold this artwork's crop, drawings and details for its return
        if proofImage==nil,let held=artworkState,held.digest==loaded.digest || held.url?.standardizedFileURL==url.standardizedFileURL {
            if held.url.map({FileManager.default.fileExists(atPath:$0.path)}) != true {artworkState?.url=url}
            switchProofSource();refreshArtwork(loaded);return
        }
        if proofImage?.standardizedFileURL==url.standardizedFileURL {refreshArtwork(loaded);return}
        session?.keeper.finish();session=nil;reviewArtwork=false
        details.restore([])
        proofOutputs = .init()
        imageInspection=UUID();imageDigest=loaded.digest;proofImage=url;proofPixels=loaded.pixels
        assignedSRGB=loaded.pixels.assignedSRGB
        figuresCache=nil;wholeCache=nil;crop=nil;pins=[];marks=[];presentation.framing=nil;selectedDrawing=nil;artworkState=nil;rampState=nil
        redraw();selectionChanged?();saveProofWorkspace()
    }
    func setProofImage(_ url:URL)throws {
        applyArtwork(url,try Self.readArtwork(url,previous:currentDigest(for:url)))
    }
    private func pickImage(){
        guard let window=view.window else{return}
        let panel=NSOpenPanel();panel.title="Choose an image to proof";panel.prompt="Choose"
        panel.message="Choose a TIFF, JPEG, PNG, or HEIC image to proof."
        panel.allowedContentTypes=[.tiff,.jpeg,.png,.heic]
        panel.beginSheetModal(for:window){[weak self] response in
            guard response == .OK,let url=panel.url else{return}
            self?.openArtwork(url,in:window)
        }
    }
    func openArtwork(_ url:URL,in window:NSWindow,assumeSRGB:Bool=false){
        let previous=currentDigest(for:url)
        withFileOperation(in:window,title:"Opening “"+url.lastPathComponent+"” for proofing…",work:{try Self.readArtwork(url,previous:previous,assumeSRGB:assumeSRGB)}){[weak self] reply in
            do{self?.applyArtwork(url,try reply.get())}
            catch is UntaggedProofRGB {self?.offerAssignment(url,in:window)}
            catch{failureAlert(error,operation:"Couldn’t open the artwork for proofing",at:url).beginSheetModal(for:window)}
        }
    }
    private func offerAssignment(_ url:URL,in window:NSWindow) {
        let alert=NSAlert();alert.messageText="Use sRGB for this preview?"
        alert.informativeText="This RGB image has no verifiable source profile. Samples keep their original channel values. To save a comparison or export a print package, open an image with an embedded profile."
        alert.addButton(withTitle:"Use sRGB for Preview");alert.addButton(withTitle:"Cancel")
        alert.beginSheetModal(for:window){[weak self] in if $0 == .alertFirstButtonReturn{self?.openArtwork(url,in:window,assumeSRGB:true)}}
    }
    private func choice(for index:Int)->ProofPreviewCache.Choice? {
        let side=sides[index]
        guard let profile=side.profile,let output=icc(profile) else{return nil}
        return .init(profile:output.digest,perceptual:side.perceptual,compensation:side.compensation)
    }
    func highlightMap(at side:Int)->ProofHighlightAnalysis? {
        guard let key=choice(for:side),case let .success(value)?=previewCache.result(for:key) else{return nil}
        return value
    }
    func highlightStatus(at side:Int)->String? {
        guard let key=choice(for:side) else{return "The selected profile is unavailable."}
        switch previewCache.result(for:key) {
        case .success?:return nil
        case .failure(let error)?:return failureDetail(error)
        case nil:return "Calculating color differences…"
        }
    }
    private func configureInspection(_ drawn: ProofStage, source: ProofPixels) {
        overlayControls.undoManager = view.window?.undoManager
        highlightControls.committed = { [weak self] sourceChanged in
            guard let self else{return}
            if sourceChanged,self.showingHighlights {
                self.refreshProofHighlights();self.refreshCustomBands();self.overlayControls.objectWillChange.send()
            }
            if !self.showingHighlights {self.overlayControls.objectWillChange.send();self.details.refresh()}
            self.saveProofWorkspace()
        }
        overlayControls.changed = { [weak self] in
            guard let self,self.proofing else{return}
            if self.showingHighlights {
                self.refreshProofHighlights()
                self.refreshCustomBands()
                self.updateShelfHeight()
            }else{self.details.refresh()}
            self.saveProofWorkspace()
        }
        details.activeSide = { [weak self] in self?.highlightSide ?? 0 }
        details.canPrepareTestSheet = { [weak self] in
            guard let self else{return false}
            return self.proofImage != nil && !self.assignedSRGB && self.outputProblem(self.highlightSide,direct:true)==nil
        }
        details.source = { [weak self] in
            guard let self, let digest=self.imageDigest else {return nil}
            return (self.imageURL, digest, self.assignedSRGB)
        }
        details.frames = { [weak self] in try self?.detailFrames() ?? [] }
        details.pinsChanged = { [weak self] in self?.saveProofWorkspace() }
        details.onReturn = { [weak self] in self?.endInspection() }
        details.onInspect = { [weak self] in
            guard let self else { return }
            self.updateMarkCounts()
            self.prepareInspection()
            if !self.proofInspector.selectionVisible {
                self.proofInspector.show(.selection)
            }
        }
        if let area = crop ?? original() {
            details.attach(drawn, area: area, width: source.width, height: source.height)
        }
    }

    private func prepareInspection() {
        if let source=proofPixels { prepareHighlights(source) }
    }

    private func endInspection() {
        details.inspecting = false
        updateMarkCounts()
        proofInspector.show(.image)
        point(at:nil)
    }

    private func detailFrames() throws -> [ProofDetailFrame] {
        let source = try pixels(), screen = screenSpace
        var frames = [ProofDetailFrame(title:"Original", image:try previewCache.artwork(source, in:screen))]
        for index in (presentation.layout == .single ? [highlightSide] : [0,1]) {
            let side = sides[index]
            guard let profile=side.profile, let output=icc(profile), let key=choice(for:index) else {
                throw WorkError("Choose a profile to compare this detail.")
            }
            let image = try previewCache.clean(side:index, source:source, icc:output, choice:key, paper:side.paper, screen:screen, preview:side.paperWhitePreview)
            let display = try previewCache.displayProfile(side:index, icc:output, edit:side.paper ? side.paperWhitePreview:nil)
            let label = (index == 0 ? "A" : "B") + (side.perceptual ? " · Perceptual" : " · Relative")
            frames.append(.init(title:label, image:image, analysis:highlightMap(at:index),
                                cutoff:overlayControls.shiftCutoff(for:index),
                                condition:.init(profile:display, perceptual:side.perceptual, bpc:side.compensation, paper:side.paper),
                                inclusive:overlayControls.inclusive))
        }
        return frames
    }

    private func prepareHighlights(_ source:ProofPixels){
        let cache=previewCache
        cache.keep(Set(sides.indices.compactMap{choice(for:$0)}))
        for index in sides.indices {
            guard let profile=sides[index].profile,let output=icc(profile),let key=choice(for:index) else{continue}
            cache.measure(source,through:output,choice:key){[weak self,weak cache] in
                guard let self,cache === self.previewCache,self.proofing,self.stage != nil else{return}
                self.updateReview()
                if self.showingHighlights && (self.overlayControls.metric == .shift || self.overlayControls.metric == .flags) {
                    self.refreshProofHighlights()
                    self.refreshCustomBands(analysisOnly:true)
                } else {
                    self.details.refresh()
                }
                if self.proofInspector.tab == .image { self.overlayControls.objectWillChange.send() }
            }
        }
    }
    private func analysisSlot(_ index:Int)->Int {
        if overlayControls.metric == .shift {
            return highlightControls.shift.sharedSource.map{$0 == .b ? 1:0} ?? index
        }
        return overlayControls.metric == .difference || overlayControls.side != .b ? 0:1
    }
    func analysisMap(_ index:Int)->ProofHighlightAnalysis? {
        if overlayControls.metric == .shift {return highlightMap(at:index)}
        let metric=overlayControls.metric,side=overlayControls.side,one=side == .b ? 1:0
        let key=OverlayKey(source:ObjectIdentifier(previewCache),choices:sides.indices.map{choice(for:$0)},metric:metric,side:side)
        if let cached=overlayCache,cached.key==key{return cached.map}
        let values:[Float]?
        switch metric {
        case .flags:
            let indices=(side == .either || side == .both) ? [0,1]:[one]
            var masks=[[UInt8]]()
            for i in indices {
                guard let map=highlightMap(at:i),let mask=map.outside else{
                    overlayControls.available=false
                    overlayControls.result=highlightStatus(at:i) ?? "Profile "+(i==0 ? "A":"B")+" has no usable gamut check."
                    return nil
                }
                masks.append(mask)
            }
            if masks.count==1 {values=masks[0].map(Float.init)}
            else {values=zip(masks[0],masks[1]).map{Float(side == .either ? max($0,$1):min($0,$1))}}
        case .shift:return highlightMap(at:index)
        case .roundTrip:values=availableFigures()?.distances[one]
        case .difference:
            if let figure=availableFigures(){values=try? ProofPixels.difference(figure.prints[0],figure.prints[1])}else{values=nil}
        }
        guard let values,!values.isEmpty else{
            overlayControls.available=false;overlayControls.result=figuresStatus ?? "No compatible predictions available."
            return nil
        }
        let map=ProofHighlightAnalysis(shifts:values,outside:nil)
        overlayCache=(key,map);return map
    }
    func refreshProofHighlights(){
        guard let stage else{return}
        do{try displayImages(on:stage,source:pixels())}
        catch{
            for image in stage.images {image.image=nil;image.overlayImage=nil;image.needsDisplay=true}
            paintError=failureDetail(error)
        }
        if let pointer {point(at:pointer.point,side:pointer.side)}
    }
    private func preview(_ index:Int,source:ProofPixels,in space:NSColorSpace)->Result<CGImage,ProofPreviewCache.Failure>{
        let side=sides[index]
        guard let profile=side.profile,let output=icc(profile),let key=choice(for:index) else {
            let message=side.profile.flatMap(gamutIssue) ?? "Choose a profile for this proof."
            return .failure(.init(reason:message,canDisablePaper:false))
        }
        return previewCache.preview(side:index,source:source,icc:output,choice:key,paper:side.paper,screen:space,edit:side.paperWhitePreview)
    }
    private func previewRecovery(for index:Int,issue:ProofPreviewCache.Failure)->NSView {
        let letter=index==0 ? "A":"B"
        if issue.canDisablePaper {
            let button=WorkButton("Show without paper simulation"){[weak self] in self?.setPaper(false,at:index)}
            button.setAccessibilityLabel(button.title+" for "+letter)
            return button
        }
        if let profile=sides[index].profile,profile.linkSlot != nil,
           let locate=fileCommands?(profile).first(where:{$0.title=="Locate Original…"}),let action=locate.action {
            return WorkButton(locate.title){NSApp.sendAction(action,to:locate.target,from:locate)}
        }
        let picker=NSPopUpButton(frame:.zero,pullsDown:true)
        picker.addItem(withTitle:"Choose Profile…")
        picker.autoenablesItems=false;picker.tag=index;picker.target=self;picker.action = #selector(chooseSideProfile(_:))
        picker.setAccessibilityLabel("Choose profile for "+letter)
        var printers=[NSMenuItem](),previews=[NSMenuItem](),unavailable=[NSMenuItem]()
        for entry in everything {
            let item=profileMenuItem(entry)
            if entry.identity==sides[index].profile?.identity || entry.fileIssue != nil || entry.digest.isEmpty || entry.purpose=="Named colors" {
                item.isEnabled=false
                unavailable.append(item)
            }else if entry.purpose=="Printer output" {printers.append(item)}
            else {previews.append(item)}
        }
        if printers.isEmpty && previews.isEmpty {
            let hint=NSTextField(wrappingLabelWithString:"Open Profiles and choose Add Profiles to Library…")
            hint.alignment = .center
            return hint
        }
        for (heading,items) in [("Printer profiles",printers),("Preview only",previews),("Unavailable for this proof",unavailable)] where !items.isEmpty {
            picker.menu?.addItem(.sectionHeader(title:heading))
            for item in items {picker.menu?.addItem(item)}
        }
        picker.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        picker.cell?.lineBreakMode = .byTruncatingMiddle
        return picker
    }
    private func displayImages(on drawn:ProofStage,source:ProofPixels)throws {
        let space=screenSpace,original=peeking || proofView == .original
        let isolated=showingHighlights && presentation.layout == .overlay
        let scoped=visibleProofSides
        let highlighting = showingHighlights && !original && !cleanPeek
        let metric=overlayControls.metric
        let slots=analysisSlots
        if highlighting {
            highlightControls.prepareForDisplay(sides:slots)
            prepareHighlights(source)
            let analyses=slots.map{analysisMap($0)}
            highlightControls.setAvailableChecks(analyses.map{$0?.outside != nil})
            overlayControls.available=analyses.allSatisfy{$0 != nil}
            if metric == .flags,let mask=analyses.first ?? nil {
                let count=mask.distribution.count(atOrAbove:1)
                overlayControls.result="Flagged on "+overlayControls.side.rawValue+" · "+ProofOverlayControls.share(Double(count)/Double(max(1,mask.shifts.count)))+" · "+count.formatted()+(count==1 ? " pixel":" pixels")
            }else if metric != .flags,overlayControls.available || metric == .shift {
                overlayControls.result=slots.sorted().map{slot in
                    let name=metric == .difference ? "A–B":slot==0 ? "A":"B"
                    guard let map=analysisMap(slot) else{return name+" · "+(highlightStatus(at:slot) ?? "No preview pixels")}
                    let share=ProofOverlayControls.share(highlightControls.shown(map,side:slot))
                    return name+" · "+share+" · "+metric.unit
                }.joined(separator:"   ")
            }
        }
        var images=[Int:NSImage](),tinted=Set<Int>(),paintErrors=[String](),previewErrors=[String](),failedMaps=Set<Int>()
        for index in scoped {
            let image:CGImage
            let rendered=preview(index,source:source,in:space)
            if case .failure(let issue)=rendered {
                sides[index].previewIssue=issue
                let letter=index==0 ? "A":"B"
                if original {
                    paintErrors.append(letter+" · Choose Print proof to resolve the preview. "+issue.reason)
                }else{
                    previewErrors.append(letter+" · "+issue.reason)
                    failedMaps.insert(analysisSlot(index))
                    continue
                }
            }else{sides[index].previewIssue=nil}
            if original {
                image=try previewCache.artwork(source,in:space)
            }else{
                guard case .success(let clean)=rendered else{continue}
                let slot=analysisSlot(index)
                if highlighting,let map=analysisMap(slot) {
                    do{
                        if metric == .flags {
                            image=try ProofPixels.warningImage(over:clean,distance:map.shifts,threshold:0.5,color:.systemPink)
                        }else{
                            image=try highlightControls.composite(map,over:clean,side:slot)
                        }
                        tinted.insert(index)
                    }catch{
                        image=clean
                        failedMaps.insert(slot)
                        paintErrors.append((index==0 ? "A":"B")+" shows a clean proof. "+failureDetail(error))
                    }
                }else{image=clean}
            }
            images[index]=NSImage(cgImage:image,size:.zero)
        }
        paintError=paintErrors.isEmpty ? nil:paintErrors.joined(separator:" ")
        if !paintErrors.isEmpty || !previewErrors.isEmpty {
            overlayControls.available=false;overlayControls.result=(paintErrors+previewErrors).joined(separator:" ")
        }
        if highlighting {highlightControls.failedMaps=failedMaps}
        let compositeFailure=drawn.paired || original ? nil:scoped.first{sides[$0].previewIssue != nil}
        for (place,pane) in drawn.images.enumerated() {
            pane.image=nil;pane.overlayImage=nil
            guard scoped.indices.contains(place) else{continue}
            let index=scoped[place],side=sides[index]
            let candidate=compositeFailure ?? index
            let issue=original ? nil:sides[candidate].previewIssue
            if drawn.paired || place==0 {
                drawn.replaceCanvas(at:place,side:candidate,name:sides[candidate].profile?.name ?? "this proof",issue:issue) {
                    previewRecovery(for:candidate,issue:$0)
                }
            }
            if let issue {
                pane.setAccessibilityLabel(issue.reason);pane.setAccessibilityHelp(nil)
                continue
            }
            pane.image=images[index]
            let title=ProofView.labels[(original ? ProofView.original : tinted.contains(index) ? .highlights : .proof).rawValue]
            let state=highlighting && !tinted.contains(index) ? " · "+overlayControls.result:""
            pane.setAccessibilityLabel(title+", "+(side.profile?.name ?? "")+", "+(side.perceptual ? ProofIntent.perceptual:ProofIntent.relative).rawValue+state)
            pane.setAccessibilityHelp("Hold Space to view the original. Press Return to inspect the center of the visible image.")
        }
        let base=drawn.images[0]
        base.presentation=presentation
        base.overlayImage = !original && !isolated && images.count==2 && presentation.layout != .pair ? images[scoped[1]]:nil
        base.updateDivider();base.needsDisplay=true
        if drawn === stage { details.refresh();updateProofFocus() }
    }
    @objc private func displayEnvironmentChanged(_ note:Notification){
        guard let window=note.object as? NSWindow,view.window === window else{return}
        if currentView == .solid {redraw();selectionChanged?()}
        else if stage != nil {refreshProofHighlights()}
    }
    private func setProofView(_ next:ProofView){
        proofView=next;peeking=false
        redraw();selectionChanged?()
        saveProofWorkspace()
    }
    @objc private func chooseProofView(_ sender:NSSegmentedControl){
        guard let next=ProofView(rawValue:sender.selectedSegment) else{return}
        setProofView(next)
        if let picker=viewPicker {view.window?.makeFirstResponder(picker)}
    }
    private func peekOriginal(_ held:Bool){
        guard held != peeking,proofView != .original else{return}
        peeking=held;viewPicker?.selectedSegment=(held ? ProofView.original:proofView).rawValue
        refreshProofHighlights()
    }
    static func intentComparison(_ sides:[ProofSide],in view:ProofPresentation)->(sides:[ProofSide],view:ProofPresentation) {
        let source=view.selectedSide==1 ? 1:0
        var next=sides,presentation=view
        next[1-source]=sides[source]
        next[1-source].perceptual.toggle()
        presentation.layout = .pair
        presentation.swapped=false
        return (next,presentation)
    }
    private func compareIntents() {
        let next=Self.intentComparison(sides,in:presentation),destination=1-highlightSide
        let other=next.sides[destination]
        guard let profile=other.profile,canPreview(profile,with:other,at:destination) else{return}
        changePrintSetup {
            self.sides=next.sides
            self.presentation=next.view
            self.syncComparisonSelection(profile,profile)
        }
    }
    func paperProfileMenu()->NSMenu {
        let index = 1-highlightSide
        let title="Choose paper profile for "+(index==0 ? "A":"B")
        let menu=NSMenu(title:title)
        menu.addItem(.sectionHeader(title:title))
        for profile in everything where profile.purpose == "Printer output" && profile.fileIssue == nil {
            let action = RowCommand(profileChoice(profile)) { [weak self] in
                guard let self, self.everything.contains(profile),
                      self.canPreview(profile, with:self.sides[1-index],at:index) else { return }
                self.changePrintSetup {
                    self.sides[index] = self.sides[1-index]
                    self.sides[index].profile = profile
                    self.presentation.layout = .pair
                    self.presentation.swapped = false
                    if let a = self.sides[0].profile, let b = self.sides[1].profile { self.syncComparisonSelection(a,b) }
                }
            }
            action.representedObject=profile.identity
            action.toolTip=action.title+"\n"+profile.url.path
            action.setAccessibilityLabel(action.title)
            menu.addItem(action)
        }
        return menu
    }
    private func comparePapers() {
        guard let stage else {return}
        paperProfileMenu().popUp(positioning:nil, at:NSPoint(x:stage.bounds.midX,y:stage.bounds.maxY), in:stage)
    }
    private func matchedComparison(){
        let index=highlightSide
        if resumeComparison {
            let prior = presentation.previousComparisonLayout ?? .pair
            setLayout(prior == .single ? .pair : prior)
        }else{
            changePrintSetup {
                self.sides[1-index]=self.sides[index]
                self.presentation.layout = .pair
            }
        }
    }
    func showProofComparison(_ a:CatalogProfile,_ b:CatalogProfile){
        let entering=presentation.layout == .single
        if entering {
            if a.identity==b.identity {sides[1]=sides[0]}
            presentation.layout = .pair
        }
        sides[0].profile=a;sides[1].profile=b;mode.selectedSegment=ViewMode.proof.rawValue
        syncComparisonSelection(a,b);redraw();selectionChanged?()
    }
    private var analysisSlots:[Int] {
        if overlayControls.metric == .shift,highlightControls.shift.sharedSource==nil {return visibleProofSides}
        return [analysisSlot(0)]
    }
    private func refreshCustomBands(analysisOnly:Bool=false){
        guard let stack=customBandContainer else{return}
        let entries=analysisSlots.map{i in
            let map=analysisMap(i),name=overlayControls.metric == .difference ? "A–B":i==0 ? "A":"B"
            let message=overlayControls.metric == .shift ? highlightStatus(at:i):map==nil ? overlayControls.result:nil
            let shared=overlayControls.metric != .shift || highlightControls.shift.sharedSource != nil
            let destination=visibleProofSides.count>1 ? "both":highlightSide==0 ? "A":"B"
            return ProofHighlightInspector.Side(name:name,analysis:map,status:message,side:i,destination:shared ? destination:nil)
        }
        // Detaching the ruler would discard its popover, draft settings and undo manager
        if analysisOnly,let panel=stack.arrangedSubviews.first,highlightControls.refresh(panel,with:entries){return}
        for child in stack.arrangedSubviews{child.removeFromSuperview()}
        let panel=highlightControls.panel(sides:entries,controls:overlayControls){[weak self] in
            guard let self else{return}
            self.refreshProofHighlights()
            self.overlayControls.objectWillChange.send()
        }
        stack.addArrangedSubview(panel);panel.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive=true
    }
    private func proofControlShelf()->NSView {
        let scroll=NSScrollView(),document=WorkFlippedView(),content=NSStackView()
        scroll.documentView=document;scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true;scroll.drawsBackground=false
        scroll.setAccessibilityLabel(showingHighlights ? "Color analysis controls":"Source sample controls")
        content.orientation = .vertical;content.alignment = .leading;content.spacing=5
        document.translatesAutoresizingMaskIntoConstraints=false;content.translatesAutoresizingMaskIntoConstraints=false
        document.addSubview(content);customBandContainer=nil
        func append(_ view:NSView){view.removeFromSuperview();content.addArrangedSubview(view);view.widthAnchor.constraint(equalTo:content.widthAnchor).isActive=true}
        if showingHighlights {
            let bands=NSStackView();bands.orientation = .vertical;bands.alignment = .leading
            append(bands);customBandContainer=bands;refreshCustomBands()

        }
        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo:scroll.contentView.topAnchor),document.leadingAnchor.constraint(equalTo:scroll.contentView.leadingAnchor),document.widthAnchor.constraint(equalTo:scroll.contentView.widthAnchor),
            content.leadingAnchor.constraint(equalTo:document.leadingAnchor,constant:12),content.trailingAnchor.constraint(equalTo:document.trailingAnchor,constant:-12),
            content.topAnchor.constraint(equalTo:document.topAnchor,constant:5),content.bottomAnchor.constraint(equalTo:document.bottomAnchor,constant:-5)])
        scroll.wantsLayer=true;scroll.layer?.cornerRadius=6
        shelfHeight=scroll.heightAnchor.constraint(equalToConstant:0);shelfHeight?.isActive=true;updateShelfHeight()
        return scroll
    }
    private var noProofToInspect:Bool {
        guard proofView != .original else{return false}
        let failures=visibleProofSides.filter{sides[$0].previewIssue != nil}
        return presentation.layout == .pair ? failures.count==visibleProofSides.count : !failures.isEmpty
    }
    @objc private func toggleBandSettings(){updateShelfHeight()}
    private func updateShelfHeight(){
        let expanded=bandToggle?.state == .on
        let collapsed=noProofToInspect && !expanded
        if let button=bandToggle,!button.isHidden {
            let title=(expanded ? "Hide ":"Show ")+(overlayControls.metric == .flags ? "Analysis Settings":"Band Settings")
            if button.title != title {button.title=title}
        }
        let height:CGFloat=showingHighlights && !collapsed ? (overlayControls.metric == .flags ? 60:148):0
        if let scroll=shelfHeight?.firstItem as? NSScrollView,scroll.isHidden != (height==0) {scroll.isHidden=height==0}
        if shelfHeight?.constant==height {return}
        stage?.analysisHeight=height
        shelfHeight?.constant=height
    }
    private func proof()throws->NSView {
        let source=try pixels()
        proofSize=(source.width,source.height)
        let state=presentation
        let drawn=ProofStage(count:state.layout == .single ? 1:2,aspect:CGFloat(source.width)/CGFloat(source.height),zoom:1,presentation:state)
        highlightControls.cancelPreview()
        try displayImages(on:drawn,source:source)
        let base=drawn.images[0]
        base.onSplit={[weak self,weak base] position in
            self?.presentation.split=position;base?.presentation.split=position;base?.updateDivider();base?.needsDisplay=true;self?.saveProofWorkspace()
        }
        drawn.onFrameChange={[weak self,weak drawn] in
            guard let self,let drawn else{return}
            self.presentation.framing=drawn.framing;self.saveProofWorkspace()
            self.updateProofFocus()
        }
        let sample=source.artwork.pointReader(),sampleArea=crop ?? source.artwork.full
        for (place,image) in drawn.images.enumerated() {
            image.onMenu={[weak self,weak image] drawing,detail,point in
                guard let self,let image else{return nil}
                return self.drawingMenu(drawing,detail:detail,place:place,image:image,point:point)
            }
            let read: (NSPoint?)->Void = {[weak self,weak image] point in
                guard let self,let image else{return}
                var index=self.highlightSide
                if self.presentation.layout == .pair {index=self.orderedSides[place]}
                if self.presentation.layout == .split,let point,image.overlayImage != nil {
                    let rect=image.visibleImageRect
                    index=self.orderedSides[point.x*image.bounds.width < rect.minX+rect.width*self.presentation.split ? 0:1]
                }
                self.point(at:point,side:index)
            }
            image.onHover=read
            image.onInspectCenter={[weak self] point in read(point);if let field=self?.readout {NSAccessibility.post(element:field,notification:.valueChanged)}}
            image.onPeekOriginal={[weak self] in self?.peekOriginal($0)}
            image.onCleanPeek = { [weak self] held in
                guard let self, self.showingHighlights, self.cleanPeek != held else { return }
                self.cleanPeek = held
                self.refreshProofHighlights()
            }
            image.onEscape = { [weak self] in
                guard let self else { return }
                if self.autoPointWork != nil {self.stopAutoPoints();return}
                if self.highlightControls.clearIsolation() {return}
                if self.details.inspecting { self.endInspection() }
                else {self.selectDrawing(nil)}
            }
            image.sampleBits=source.artwork.image.bitsPerComponent
            image.pointPreview={sample(sampleArea.point(at:$0))}
            image.onSample={[weak self] in self?.pin(at:$0)}
            image.onMark={[weak self] in self?.mark(from:$0,to:$1)}
            image.onSelect={[weak self] in self?.selectDrawing($0)}
            image.onDelete={[weak self] in self?.deleteDrawing()}
            image.onNudge={[weak self] x,y in
                guard let self,let item=self.selectedDrawing else{return};self.editDrawing(item,handle:.body,dx:x,dy:y)
            }
            image.onEdit={[weak self] item,handle,start,end in
                guard let self,let area=self.crop ?? self.original() else{return}
                if case .pin(let index)=item,self.pins.indices.contains(index) {
                    let destination=area.point(at:end),pin=self.pins[index]
                    self.editDrawing(item,handle:handle,dx:destination.x-pin.x,dy:destination.y-pin.y)
                } else {
                    self.editDrawing(item,handle:handle,dx:Int(((end.x-start.x)*CGFloat(area.width)).rounded()),dy:Int(((end.y-start.y)*CGFloat(area.height)).rounded()))
                }
            }
        }
        readout.font = .monospacedDigitSystemFont(ofSize:NSFont.smallSystemFontSize,weight:.regular);readout.alignment = .center
        readout.lineBreakMode = .byTruncatingTail;readout.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        readout.setAccessibilityLabel("Color under the pointer");point(at:nil)
        stage=drawn;showPins();syncSamples()
        configureInspection(drawn, source: source)
        let whole=NSView(),single=state.layout == .single
        let artwork=menuButton(proofImage?.lastPathComponent ?? "Reference ramps",symbol:"photo",label:"Proof artwork")
        artwork.menu?.addItem(RowCommand("Choose Image…"){[weak self] in self?.pickImage()})
        if proofImage != nil || artworkState != nil {
            artwork.menu?.addItem(RowCommand(proofImage==nil ? "Return to artwork":"View reference ramps"){[weak self] in
                let item=NSMenuItem();item.tag=0;self?.runProofCommand(item)
            })
        }
        proofMenu.menu?.item(withTag:6)?.title=single ? "Save Proof…":Self.proofCommands[6]
        proofMenu.menu?.item(withTag:9)?.isHidden=single
        artwork.cell?.lineBreakMode = .byTruncatingMiddle
        artwork.toolTip = proofImage?.lastPathComponent ?? "Reference ramps"
        let print = WorkButton("Print…") { [weak self] in
            let item=NSMenuItem();item.tag=Self.printCommand
            self?.runProofCommand(item)
        }
        print.controlSize = .small
        print.image=NSImage(systemSymbolName:"printer",accessibilityDescription:nil)
        print.imagePosition = .imageLeading
        print.isEnabled = proofSession != nil && !assignedSRGB
        printButton = print
        let thumb=NSImageView()
        if let artwork=try? previewCache.artwork(source,in:screenSpace) {thumb.image=NSImage(cgImage:artwork,size:.zero)}
        thumb.imageScaling = .scaleProportionallyUpOrDown
        thumb.widthAnchor.constraint(equalToConstant:44).isActive=true;thumb.heightAnchor.constraint(equalToConstant:36).isActive=true
        thumb.setAccessibilityElement(false)
        let size=crop ?? original()
        let sourceLabel=assignedSRGB ? source.sourceName:"Image profile: "+source.sourceName
        let info=label("\(size?.width ?? source.width) × \(size?.height ?? source.height) px · "+sourceLabel,11)
        info.textColor = .secondaryLabelColor;info.lineBreakMode = .byTruncatingMiddle
        info.toolTip=assignedSRGB ? "No verified source profile. "+info.stringValue:info.stringValue
        info.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        header.artwork=artwork
        artwork.font = .systemFont(ofSize:header.bounds.width>=760 ? 17:14,weight:.semibold);artwork.item(at:0)?.image=nil
        let title=workStack([artwork,info],vertical:true);title.spacing=1
        title.widthAnchor.constraint(lessThanOrEqualToConstant:345).isActive=true
        for field in [artwork,info] as [NSView]{field.widthAnchor.constraint(lessThanOrEqualTo:title.widthAnchor).isActive=true}
        let choose=WorkButton("Choose Image…"){[weak self] in self?.pickImage()}
        choose.controlSize = .small
        proofMenu.item(at:0)?.title="";proofMenu.toolTip="Proof Actions"
        subjects.spacing=8
        for control in [thumb,title,choose,proofMenu] as [NSView] {subjects.addArrangedSubview(control)}
        ProofSurround.current.apply(to:drawn)
        let headers=NSStackView();headers.distribution = .fillEqually;headers.spacing=8
        proofHeaders=headers;placeProfileControls()
        let views=NSSegmentedControl(labels:ProofView.labels,trackingMode:.selectOne,target:self,action:#selector(chooseProofView(_:)))
        views.selectedSegment=proofView.rawValue;views.controlSize = .small;views.setAccessibilityLabel("Proof view")
        views.toolTip="Hold Space on the proof to see the original.";viewPicker=views
        let inspect=toolButton("Inspect","viewfinder"){[weak self] in
            guard let self else{return}
            if self.details.inspecting { self.endInspection() } else { self.details.inspectCenter() }
        }
        inspect.setButtonType(.toggle);inspect.setAccessibilityLabel("Inspect detail")
        inspect.toolTip="Click a detail or press Return to inspect the center. Pin Detail adds it to a test sheet."
        inspect.setAccessibilityHelp(inspect.toolTip)
        inspectButton=inspect
        for (i,tool) in ProofTool.allCases.enumerated() {
            let button=toolButton(tool == .pan ? "Pan":tool.rawValue,["hand.raised","smallcircle.filled.circle","line.diagonal","rectangle.dashed"][i]){[weak self] in self?.chooseProofTool(tool)}
            button.tag=i;button.setButtonType(.toggle);button.toolTip=tool.instruction
            proofButtons.append(button)
        }
        let auto=toolButton("Auto","wand.and.stars"){[weak self] in self?.addAutoPoints(24)}
        auto.font = .systemFont(ofSize:NSFont.smallSystemFontSize)
        auto.toolTip="Add up to 24 points from distinct colors in the image or crop. Control-click to choose how many."
        auto.setAccessibilityHelp(auto.toolTip)
        let amounts=NSMenu()
        for n in [12,24,48,96] {
            amounts.addItem(RowCommand("Add up to \(n) points"){[weak self] in self?.addAutoPoints(n)})
        }
        auto.menu=amounts;auto.isEnabled=autoPointWork==nil;autoPointButton=auto
        var choices=proofButtons;choices.insert(inspect,at:1);choices.append(auto)
        let layouts:[NSButton]=[ProofLayout.single,.pair,.split,.overlay].map{layout in
            let icon=["rectangle.split.2x1","rectangle.lefthalf.filled","square.on.square","rectangle"][layout.rawValue]
            let button=toolButton(layout == .single ? "Single":layout.title,icon){[weak self] in self?.setLayout(layout)}
            button.setButtonType(.toggle);selectTool(button,state.layout==layout)
            return button
        }
        let undo=ProofHistoryButton(redo:false){[weak self] in self?.view.window?.undoManager?.undo()}
        let redo=ProofHistoryButton(redo:true){[weak self] in self?.view.window?.undoManager?.redo()}
        let add=toolButton("Add drawing by coordinates…","plus"){[weak self] in self?.enterProofMark()}
        let trash=toolButton("Delete drawing","trash"){[weak self] in self?.deleteDrawing()}
        let review=toolButton("Review samples and target…","tablecells"){[weak self] in self?.reviewSamples()}
        deleteSample=trash;reviewButton=review
        let spacing=label("",11);sampleSpacing=spacing
        let counts=ProofSampleCount();sampleCount=counts
        for count in markCounts {count.removeFromSuperview();counts.addSubview(count)}
        func divider()->NSBox {
            let rule=NSBox();rule.boxType = .separator
            rule.widthAnchor.constraint(equalToConstant:1).isActive=true
            rule.heightAnchor.constraint(equalToConstant:16).isActive=true
            return rule
        }
        var actions:[NSView]=choices
        actions.insert(divider(),at:2)
        actions += [counts,divider(),add,trash,review,divider(),undo,redo]
        let menu=layoutMenu()
        menu.widthAnchor.constraint(equalToConstant:32).isActive=true;menu.toolTip="Comparison options and canvas background"
        let tools=ProofToolRow(preview:views,layouts:layouts,menu:menu,tools:actions,toolButtons:choices,zoom:zoomMenu(),spacing:spacing,secondary:opacityRow())
        proofToolRow=tools;updateMarkCounts()
        let bar=proofControlShelf(),moving=profilesInfo(.navigation)
        readout.removeFromSuperview();readout.alignment = .left
        let focus = WorkButton("") { [weak self] in
            guard let self else {return}
            self.navigation.toggle()
            self.redraw()
        }
        let focused = navigation.focused
        focus.image = NSImage(systemSymbolName:focused ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", accessibilityDescription:nil)
        focus.isBordered=false;focus.controlSize = .small
        focus.toolTip = focused ? "Restore navigation" : "Focus on proof"
        focus.setAccessibilityLabel(focus.toolTip)
        focus.isHidden = navigation.items == nil
        let output=label("",12,.semibold);output.lineBreakMode = .byTruncatingMiddle
        output.setContentCompressionResistancePriority(.init(260),for:.horizontal)
        outputLabel=output
        let bands=NSButton(title:"Show Band Settings",target:self,action:#selector(toggleBandSettings))
        bands.setButtonType(.toggle)
        bands.controlSize = .small;bandToggle=bands
        let foot=workStack([bands,readout,moving,focus,NSView(),output,print])
        foot.detachesHiddenViews=true
        let footerRule=NSBox();footerRule.boxType = .separator
        for child in [headers,tools,bar,drawn,footerRule,foot] as [NSView]{child.translatesAutoresizingMaskIntoConstraints=false;whole.addSubview(child)}
        for row in [tools,foot] {
            row.leadingAnchor.constraint(equalTo:whole.leadingAnchor,constant:12).isActive=true
            row.trailingAnchor.constraint(equalTo:whole.trailingAnchor,constant:-12).isActive=true
        }
        NSLayoutConstraint.activate([
            tools.topAnchor.constraint(equalTo:whole.topAnchor,constant:2),headers.topAnchor.constraint(equalTo:tools.bottomAnchor,constant:2),
            headers.leadingAnchor.constraint(equalTo:whole.leadingAnchor),headers.trailingAnchor.constraint(equalTo:whole.trailingAnchor),
            bar.topAnchor.constraint(equalTo:drawn.bottomAnchor,constant:2),bar.leadingAnchor.constraint(equalTo:whole.leadingAnchor),bar.trailingAnchor.constraint(equalTo:whole.trailingAnchor),
            drawn.topAnchor.constraint(equalTo:headers.bottomAnchor),drawn.leadingAnchor.constraint(equalTo:whole.leadingAnchor),drawn.trailingAnchor.constraint(equalTo:whole.trailingAnchor),
            footerRule.leadingAnchor.constraint(equalTo:whole.leadingAnchor),footerRule.trailingAnchor.constraint(equalTo:whole.trailingAnchor),
            footerRule.topAnchor.constraint(equalTo:bar.bottomAnchor),footerRule.heightAnchor.constraint(equalToConstant:1),
            foot.topAnchor.constraint(equalTo:footerRule.bottomAnchor,constant:3),foot.bottomAnchor.constraint(equalTo:whole.bottomAnchor,constant:-3)])
        updateProofFocus()
        var notices=[String]()
        if session?.keeper.physicalProofEdited==true {notices.append("Unsaved print comparison")}
        if reviewArtwork {notices.append("Review the changed artwork and crop before printing.")}
        if selected.count>2 {notices.append("Using the first two of \(selected.count) selected")}
        statusMessage=notices.joined(separator:" · ")
        return whole
    }
    func availableFigures()->ProofFigures? {
        guard let source=try? pixels() else{return nil}
        let key=sides.indices.compactMap(choice),printers=sides.compactMap{$0.profile.flatMap(icc)}
        guard key.count==2,printers.count==2 else{return nil}
        if let figuresCache,figuresCache.key==key {return try? figuresCache.result.get()}
        if pendingFigures?.key==key {return nil}
        pendingFigures?.task.cancel()
        let task=BlockOperation()
        task.addExecutionBlock{[weak self,weak task] in
            guard let task,!task.isCancelled else{return}
            let result=Result{try ProofFigures.measure(source,printers:printers,choices:key,cancelled:{task.isCancelled})}
            DispatchQueue.main.async{[weak self] in
                guard let self,self.pendingFigures?.task===task else{return}
                self.pendingFigures=nil
                guard self.sides.indices.compactMap(self.choice)==key else{return}
                self.figuresCache=(key,result)
                guard self.proofing else{return}
                self.refreshProofHighlights();self.selectionChanged?()
            }
        }
        pendingFigures=(key,task)
        measurementQueue.addOperation(task)
        return nil
    }
    private static func percent(_ zoom:CGFloat)->String {"\(Int((zoom*100).rounded()))%"}
    private func menuButton(_ title:String,symbol:String,label:String)->NSPopUpButton {
        let button=NSPopUpButton(frame:.zero,pullsDown:true);button.addItem(withTitle:title)
        button.isBordered=false;button.controlSize = .small;button.font = .systemFont(ofSize:12)
        button.item(at:0)?.image=NSImage(systemSymbolName:symbol,accessibilityDescription:nil)
        button.setAccessibilityLabel(label);button.toolTip=label
        button.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        return button
    }
    private func swapPositions(){
        presentation.swapped.toggle()
        redraw();selectionChanged?();saveProofWorkspace()
    }
    private func opacityRow()->NSView? {
        guard presentation.layout == .overlay,proofView == .proof else{return nil}
        let name=orderedSides[1] == 1 ? "Opacity of B":"Opacity of A"
        let value=label(Self.percent(presentation.opacity),12)
        let slider=WorkSlider(value:presentation.opacity,min:0,max:1){[weak self,weak value] next in
            guard let self else{return}
            self.presentation.opacity=next;value?.stringValue=Self.percent(next)
            self.stage?.images.first?.presentation.opacity=next;self.stage?.images.first?.needsDisplay=true
            self.saveProofWorkspace()
        }
        slider.widthAnchor.constraint(equalToConstant:130).isActive=true
        slider.setAccessibilityLabel(name)
        return workStack([label(name,12),slider,value])
    }
    private func layoutMenu()->NSPopUpButton {
        let button=menuButton("",symbol:"ellipsis",label:"Proof layout")
        guard let menu=button.menu else{return button}
        func item(_ name:String,checked:Bool?=nil,_ execute:@escaping()->Void){
            let item=RowCommand(name,execute);if let checked{item.state=checked ? .on:.off};menu.addItem(item)
        }
        for layout in ProofLayout.allCases {item(layout.title,checked:layout==presentation.layout){[weak self] in self?.setLayout(layout)}}
        menu.addItem(.separator())
        let intents=RowCommand(presentation.intentCommand){[weak self] in self?.compareIntents()}
        intents.toolTip="Replace the other side’s profile, black point compensation and paper simulation with the selected side’s settings, then switch its intent."
        menu.addItem(intents);compareIntentItem=intents
        item("Compare papers…"){[weak self] in self?.comparePapers()}
        if presentation.layout == .single {
            if resumeComparison { item("Return to comparison"){[weak self] in self?.matchedComparison()} }
            if !resumeComparison { item("Compare A and B"){[weak self] in self?.matchedComparison()} }
        }else{
            menu.addItem(.separator())
            for side in [0,1] {
                item("Show only "+(side==0 ? "A":"B")+" and select for printing"){[weak self] in self?.showOnly(side)}
            }
            item("Swap positions"){[weak self] in self?.swapPositions()}
            item("Swap A and B"){[weak self] in self?.swapProofPair()}
            item("Match B settings to A"){[weak self] in
                guard let self else{return}
                self.changePrintSetup{self.sides[1].perceptual=self.sides[0].perceptual;self.sides[1].compensation=self.sides[0].compensation;self.sides[1].paper=self.sides[0].paper}
            }
        }
        if presentation.layout == .pair {
            item("Lock zoom and pan together",checked:stage?.framing.linked==true){[weak self,weak menu] in
                guard let self,let stage=self.stage else{return};stage.setLinked(!stage.framing.linked)
                menu?.item(withTitle:"Lock zoom and pan together")?.state=stage.framing.linked ? .on:.off
            }
        }
        let surround = NSMenuItem(title:"Canvas background", action:nil, keyEquivalent:"")
        let grays = NSMenu()
        for gray in ProofSurround.allCases {
            let entry = RowCommand(gray.name) { [weak self,weak grays] in
                guard let stage = self?.stage else { return }
                gray.apply(to:stage, save:true)
                for choice in grays?.items ?? [] { choice.state = choice.title == gray.name ? .on : .off }
            }
            entry.state = ProofSurround.current == gray ? .on : .off
            grays.addItem(entry)
        }
        surround.submenu=grays; menu.addItem(.separator());menu.addItem(surround)
        item("Show proof files"){ [weak self] in self?.proofInspector.show(.profiles,files:true) }
        if proofWorkspace != nil,scopeIssue==nil {item("Review Proof Storage…"){[weak self] in self?.reviewProofStorage()}}
        return button
    }
    private func zoomMenu()->NSPopUpButton {
        let picker=menuButton("Fit",symbol:"magnifyingglass",label:"Proof zoom")
        let values:[(String,CGFloat?)]=[("Zoom In",nil),("Zoom Out",nil),("Fit",1),("0.5× Fit",0.5),("1.5× Fit",1.5),("2× Fit",2),("4× Fit",4)]
        for (name,value) in values {picker.menu?.addItem(RowCommand(name){[weak self] in
            guard let self,let stage=self.stage else{return}
            let place=self.activeZoomPlace
            stage.zoom(by:value.map{$0/stage.zoom(at:place)} ?? (name=="Zoom In" ? 1.25:0.8),at:place)
        })}
        zoomPicker=picker;return picker
    }
    private var activeZoomPlace:Int {presentation.layout == .pair ? orderedSides.firstIndex(of:highlightSide) ?? 0:0}
    private func updateProofFocus(){
        let unavailable=noProofToInspect
        readout.isHidden=unavailable
        bandToggle?.isHidden = !showingHighlights || !unavailable
        updateShelfHeight()
        compareIntentItem?.title=presentation.intentCommand
        let printTitle = "Print " + (highlightSide == 0 ? "A…" : "B…")
        printButton?.title=printTitle
        printButton?.setAccessibilityLabel(printTitle)
        let prefix=highlightSide == 0 ? "Output A · ":"Output B · "
        let condition=prefix+(sides[highlightSide].profile.map(profileChoice) ?? "No profile")+" · "+sideSummary(highlightSide)
        let issue=outputProblem(highlightSide,direct:true)
        let hint=[condition,issue?.help,sides[highlightSide].profile?.printCalibration?.instruction].compactMap{$0}.joined(separator:"\n")
        outputLabel?.stringValue=issue.map{prefix+$0.label} ?? condition
        outputLabel?.toolTip=hint;outputLabel?.setAccessibilityHelp(hint)
        printButton?.isEnabled=proofSession != nil && issue==nil
        printButton?.bezelColor=printButton?.isEnabled==true ? .controlAccentColor:nil
        printButton?.toolTip=hint;printButton?.setAccessibilityHelp(hint)
        for button in sideFocusButtons {
            button.updateOutput(button.tag==highlightSide)
        }
        if let stage {
            let zoom=stage.zoom(at:activeZoomPlace)
            zoomPicker?.item(at:0)?.title=abs(zoom-1)<0.001 ? "Fit":Double(zoom).formatted(.number.precision(.fractionLength(0...2)))+"× Fit"
        }
    }
    @objc private func focusProofSide(_ button:NSButton){
        selectProofSide(button.tag)
    }
    private func showOnly(_ index:Int) {
        presentation.selectedSide=index
        setLayout(.single);announceOutput()
    }
    private func announceOutput() {
        guard let window=view.window else{return}
        let availability=outputProblem(highlightSide,direct:true)?.label ?? "Selected for printing"
        let message="Proof "+(highlightSide==0 ? "A":"B")+" · "+(sides[highlightSide].profile.map(profileChoice) ?? "")+". "+availability
        NSAccessibility.post(element:window,notification:.announcementRequested,userInfo:[.announcement:message,.priority:NSAccessibilityPriorityLevel.medium.rawValue])
    }
    private func selectProofSide(_ index:Int){
        guard presentation.selectedSide != index else{return}
        presentation.selectedSide=index;updateProofFocus();announceOutput()
        if showingHighlights && presentation.layout == .overlay{refreshCustomBands();refreshProofHighlights()}
        selectionChanged?();saveProofWorkspace()
    }
    private static func profileChoices(_ profiles:[CatalogProfile])->[CatalogProfile.Identity:String] {
        let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
        var titles=[CatalogProfile.Identity:String]()
        // Identical ICCs may belong to different revisions. Keep their names stable as the catalog reorders.
        for matches in Dictionary(grouping:profiles,by:\.name).values where matches.count>1 {
            let keys=Set(matches.map(\.identity))
            let codes=Dictionary(uniqueKeysWithValues:keys.map{key in
                let data=(try? encoder.encode(key)) ?? Data()
                return (key,SHA256.hash(data:data).map{String(format:"%02X",$0)}.joined())
            })
            var length=6
            while length<64 && Set(codes.values.map{$0.prefix(length)}).count<keys.count {length+=2}
            for profile in matches {
                let code=String((codes[profile.identity] ?? "").prefix(length))
                titles[profile.identity]=profile.name+" · "+sourceLabel(profile)+" · "+code
            }
        }
        return titles
    }
    private func profileChoice(_ profile:CatalogProfile)->String {choiceTitles[profile.identity] ?? profile.name}
    private func profileMenuItem(_ entry:CatalogProfile)->NSMenuItem {
        let item=NSMenuItem(title:profileChoice(entry),action:nil,keyEquivalent:"")
        item.toolTip=item.title+"\n"+entry.url.path
        item.setAccessibilityLabel(item.title)
        item.representedObject=entry.identity
        return item
    }
    private func updateGamutPair(_ chosen:[CatalogProfile]){
        for (slot,picker) in [gamutPair.first,gamutPair.second].enumerated() {
            picker.removeAllItems()
            if slot==1 || chosen.isEmpty {
                let second=currentView == .readings ? "Same as Profile A":chosen.count>1 ? "Remove second profile":"Choose second profile…"
                picker.addItem(withTitle:slot==1 ? second:"Choose profile…")
            }
            for entry in everything {picker.menu?.addItem(profileMenuItem(entry))}
            let entry=chosen.indices.contains(slot) ? chosen[slot]:nil
            if let entry {picker.select(picker.itemArray.first{($0.representedObject as? CatalogProfile.Identity)==entry.identity})}
            else{picker.selectItem(at:0)}
            picker.toolTip=entry.map{$0.name+"\n"+$0.url.path} ?? (slot==1 ? "Choose a second ICC profile to compare.":"Choose an ICC profile.")
            picker.isEnabled = !everything.isEmpty && (slot==0 || !chosen.isEmpty)
            if slot==1,chosen.count==1,currentView != .readings {
                picker.itemArray.first{($0.representedObject as? CatalogProfile.Identity)==chosen[0].identity}?.isEnabled=false
            }
        }
        gamutPair.fitSelectedNames()
    }
    @objc private func chooseGamutProfile(_ sender:NSPopUpButton){
        let slot=sender===gamutPair.first ? 0:1
        let url=sender.selectedItem?.representedObject as? CatalogProfile.Identity
        var order=selected.map(\.identity)
        if comparisonWorkspaceActive {
            if slot==0,let url {order=[url]+order.dropFirst().prefix(1).filter{$0 != url}}
            else if let first=order.first {order=[first]+[url].compactMap{$0}.filter{$0 != first}}
        }else if let url {
            if let previous=order.firstIndex(of:url),order.indices.contains(slot) {order.swapAt(slot,previous)}
            else if order.indices.contains(slot) {order[slot]=url}
            else{order.append(url)}
        }else if slot==1,order.indices.contains(slot){order.remove(at:slot)}
        else{return}
        let apply:()->Void={ [weak self] in self?.setGamutSelection(order,reveal:url) }
        if Set(order) != Set(selected.map(\.identity)),let window=view.window,!approveDiscard(in:window,then:apply) {
            updateGamutPair(selected);return
        }
        apply()
    }
    private func setGamutSelection(_ urls:[CatalogProfile.Identity],reveal:CatalogProfile.Identity?){
        selectionOrder=urls;selectingCatalogRows=true
        if !urls.allSatisfy({url in profiles.contains{$0.identity==url}}) {
            search.stringValue="";appliedSearch="";profiles=everything;table.reloadData()
        }
        let rows=IndexSet(profiles.indices.filter{urls.contains(profiles[$0].identity)})
        table.selectRowIndexes(rows,byExtendingSelection:false)
        if let reveal,let row=profiles.firstIndex(where:{$0.identity==reveal}) {table.scrollRowToVisible(row)}
        selectingCatalogRows=false
        adoptSelection();redraw();selectionChanged?()
        if currentView == .solid,let reveal,let i=drawnProfiles.firstIndex(where:{$0.identity==reveal}){
            appearanceBar.reveal(i)
        }
    }
    @objc private func placementChanged(){
        guard proofing,stage != nil else{return}
        placeProfileControls()
        if proofInspector.tab == .profiles {proofPane?.refresh()}
    }
    private func placeProfileControls(){
        guard let headers=proofHeaders else{return}
        headers.arrangedSubviews.forEach{$0.removeFromSuperview()}
        sideFocusButtons=[]
        for i in presentation.layout == .single ? [highlightSide]:orderedSides {
            headers.addArrangedSubview(sideCard(i,summary:inInspector))
        }
        updateProofFocus()
    }
    private func sideCard(_ index:Int,summary:Bool=false,inspector:Bool=false)->NSView {
        let letter=index==0 ? "A":"B",side=sides[index]
        let profile=NSPopUpButton(frame:.zero,pullsDown:false)
        profile.autoenablesItems=false
        for entry in everything {
            let choice=profileMenuItem(entry)
            choice.isEnabled=entry.fileIssue==nil && !entry.digest.isEmpty
            if let issue=entry.fileIssue {choice.toolTip=issue}
            else if entry.purpose=="Named colors" {choice.title+=" · No proof preview"}
            else if entry.purpose=="Input" {choice.title+=" · Input profile"}
            else if entry.purpose != "Printer output" {choice.title+=" · Preview only"}
            choice.setAccessibilityLabel(choice.title)
            profile.menu?.addItem(choice)
        }
        profile.selectItem(at:side.profile.flatMap{everything.firstIndex(of:$0)} ?? -1)
        profile.controlSize = inspector ? .small:.regular
        profile.font = .systemFont(ofSize:inspector ? 12:13,weight:.semibold)
        profile.cell?.lineBreakMode = .byTruncatingMiddle;profile.toolTip=profile.titleOfSelectedItem
        profile.tag=index;profile.target=self;profile.action=#selector(chooseSideProfile(_:));profile.setAccessibilityLabel("Profile for "+letter)
        profile.setContentCompressionResistancePriority(.defaultLow,for:.horizontal);profile.setContentHuggingPriority(.init(1),for:.horizontal)
        let badge=ProofOutputButton(title:letter,target:self,action:#selector(focusProofSide(_:)))
        badge.tag=index;badge.isBordered=false;badge.font = .systemFont(ofSize:13,weight:.bold)
        badge.widthAnchor.constraint(equalToConstant:46).isActive=true
        badge.heightAnchor.constraint(equalToConstant:24).isActive=true;badge.setAccessibilityLabel("Focus proof "+letter)
        badge.toolTip="Select proof "+letter+" for inspection, zoom and print"
        badge.setAccessibilityHelp(badge.toolTip)
        if !inspector {sideFocusButtons.append(badge)}
        let row=workStack([])
        if !inspector {row.addArrangedSubview(badge)}
        if summary {
            row.edgeInsets=NSEdgeInsets(top:4,left:8,bottom:4,right:8)
            let text=WorkButton(side.profile.map(profileChoice) ?? "Choose profile…"){[weak self] in self?.proofInspector.show(.profiles)}
            text.bezelStyle = .accessoryBarAction;text.isBordered=false
            text.cell?.lineBreakMode = .byTruncatingMiddle
            text.toolTip=text.title+" · "+sideSummary(index)+" · Edit in Profiles"
            text.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            text.setContentHuggingPriority(.defaultLow,for:.horizontal)
            row.addArrangedSubview(text)
            row.addArrangedSubview(label(side.perceptual ? "Perceptual":"Relative",11))
            return row
        }
        row.addArrangedSubview(profile)
        return sideOptions(index,heading:row,inspector:inspector)
    }
    private func sideSummary(_ index:Int)->String {
        let side=sides[index]
        return (side.perceptual ? "Perceptual":"Relative")+" · BPC "+(side.compensation ? "on":"off")
    }
    private func sideOptions(_ index:Int,heading:NSStackView,inspector:Bool)->NSView {
        let side=sides[index],letter=index==0 ? "A":"B"
        let intent=ProofIntentChoice(letter:letter)
        intent.selectedSegment=side.perceptual ? 1:0;intent.tag=index
        intent.target=self;intent.action=#selector(chooseSideIntent(_:))
        let compensation=NSButton(checkboxWithTitle:inspector ? "Black point compensation":"BPC",target:self,action:#selector(toggleSideCompensation(_:)))
        compensation.state=side.compensation ? .on:.off;compensation.tag=index
        compensation.setAccessibilityLabel("Black-point compensation for "+letter)
        compensation.toolTip="Black point compensation maps the darkest source tone to the darkest tone the printer can reproduce."
        let paper=NSButton(checkboxWithTitle:"Simulate Paper",target:self,action:#selector(toggleSidePaper(_:)))
        paper.state=side.paper ? .on:.off;paper.tag=index;paper.setAccessibilityLabel("Simulate paper for "+letter)
        paper.toolTip="Preview only. Simulate the profile’s predicted paper color using absolute colorimetric intent. Printing uses the intent and black point compensation selected here."
        paper.setAccessibilityHelp(paper.toolTip)
        for control in [compensation,paper]{control.controlSize = .small}
        let help=profilesInfo(.panes)
        let white=side.profile.flatMap{paperWhite($0,preview:side.paperWhitePreview)}.map{value in
            let button=WorkButton("Edit Paper White…"){[weak self] in self?.editWhite(for:index)}
            button.controlSize = .small;button.isBordered=false;button.isEnabled=editPaperWhite != nil
            button.image=NSImage(systemSymbolName:"pencil.circle",accessibilityDescription:nil);button.imagePosition = .imageOnly
            button.setAccessibilityLabel("Edit paper white for "+letter)
            button.toolTip="Edit Paper White… Preview a color for "+letter+" or save a corrected profile."
            let row=workStack([value.line(for:letter),button]);row.spacing=4
            return row
        }
        if inspector {
            let controls=workStack([heading,workStack([intent,help]),compensation,paper]+[white].compactMap{$0},vertical:true)
            heading.widthAnchor.constraint(equalTo:controls.widthAnchor).isActive=true
            return controls
        }
        heading.addArrangedSubview(help)
        return ProofSideCard(heading:heading,intent:intent,compensation:compensation,paper:paper,white:white)
    }
    private func editWhite(for index:Int){
        guard let profile=sides[index].profile else{return}
        editPaperWhite?(profile,sides[index].paperWhitePreview){[weak self] edit in
            guard let self,let current=self.sides[index].profile,profile.matchesProof(current) else{return}
            if let edit {
                do {
                    let output=try current.verifiedICC()
                    _=try self.previewCache.displayProfile(side:index,icc:output,edit:edit)
                }catch{
                    self.statusMessage="Couldn’t preview paper white. "+failureDetail(error)
                    return
                }
            }
            self.updateSideOptions({
                self.sides[index].paperWhitePreview=edit
                if edit != nil {self.sides[index].paper=true}
            },printSettings:false)
        }
    }
    // Compare keeps pane settings when replacing the profiles in an existing pair
    private func adoptSelection(){
        let chosen=selected
        selectionOrder=chosen.map(\.identity)
        guard selectionOrder != adopted else{return}
        let previous=adopted;adopted=selectionOrder
        if previous.prefix(2)==adopted.prefix(2) {return}
        if Set(previous)==Set(adopted) && Set(previous.prefix(2))==Set(adopted.prefix(2)) {
            if previous.first != adopted.first && sides.compactMap({$0.profile?.identity})==Array(previous.prefix(2)) {swapProofSides()}
            return
        }
        if comparisonWorkspaceActive,let a=chosen.first {
            if presentation.layout == .single {
                if chosen.count==1 {sides[1]=sides[0]}
                presentation.layout = .pair
            }
            sides[0].profile=a;sides[1].profile=chosen.dropFirst().first ?? a
            return
        }
        sides[0].profile=chosen.first;sides[1].profile=chosen.count>1 ? chosen[1]:chosen.first
        if !chosen.isEmpty {
            presentation=ProofPresentation();presentation.layout=chosen.count==1 && !comparisonWorkspaceActive ? .single:.pair
            for i in sides.indices {sides[i].perceptual=true;sides[i].compensation=false;sides[i].paper=true}
            proofView = .proof;peeking=false
        }
    }
    private func canPreview(_ chosen:CatalogProfile, with side:ProofSide,at index:Int)->Bool {
        // A printer output profile can lack a usable transform for this intent
        do {
            let checked=try chosen.verifiedICC()
            let key=ProofPreviewCache.Choice(profile:checked.digest,perceptual:side.perceptual,compensation:side.compensation)
            let rendered=previewCache.preview(side:index,source:try pixels(),icc:checked,choice:key,paper:side.paper,screen:screenSpace,edit:nil)
            if case .failure(let issue)=rendered,!issue.canDisablePaper {throw WorkError(issue.reason)}
            return true
        } catch {
            if let window=view.window {
                failureAlert(error,operation:"Couldn’t preview “"+chosen.name+"”",at:chosen.url).beginSheetModal(for:window)
            } else {statusMessage=failureDetail(error,at:chosen.url)}
            return false
        }
    }
    @objc private func chooseSideProfile(_ sender:NSPopUpButton){
        guard let id=sender.selectedItem?.representedObject as? CatalogProfile.Identity,let chosen=everything.first(where:{$0.identity==id}) else{return}
        if !selectProfile(chosen,for:sender.tag),!sender.pullsDown {
            sender.selectItem(at:sides[sender.tag].profile.flatMap{everything.firstIndex(of:$0)} ?? -1)
        }
    }
    private func selectProfile(_ chosen:CatalogProfile,for index:Int)->Bool {
        guard canPreview(chosen,with:sides[index],at:index) else{return false}
        changePrintSetup {
            self.sides[index].profile=chosen
            if let a=self.sides[0].profile,let b=self.sides[1].profile{self.syncComparisonSelection(a,b)}
        }
        return true
    }
    // Changing a printer profile can invalidate unsaved print observations
    private func changePrintSetup(_ change:@escaping()->Void){
        let apply={change();self.redraw();self.selectionChanged?();self.saveProofWorkspace()}
        if let window=view.window,!approveDiscard(in:window,then:apply){redraw();return}
        apply()
    }
    private func updateSideOptions(_ change:@escaping()->Void,printSettings:Bool=true){
        let apply={change();self.placeProfileControls()
            self.refreshCustomBands();self.refreshProofHighlights();self.selectionChanged?();self.saveProofWorkspace()}
        if printSettings,let window=view.window,!approveDiscard(in:window,then:apply){redraw();return}
        apply()
    }
    @objc private func chooseSideIntent(_ sender:ProofIntentChoice){let value=sender.selectedSegment==1;updateSideOptions{self.sides[sender.tag].perceptual=value}}
    @objc private func toggleSideCompensation(_ sender:NSButton){let value=sender.state == .on;updateSideOptions{self.sides[sender.tag].compensation=value}}
    private func setPaper(_ value:Bool,at index:Int){
        let source:ProofPixels
        do{source=try pixels()}catch{
            statusMessage="Couldn’t update paper simulation. "+failureDetail(error)+Self.missingArtworkHint(proofImage)
            placeProfileControls()
            return
        }
        let prior=sides[index].paper
        sides[index].paper=value
        if case .failure(let issue)=preview(index,source:source,in:screenSpace) {
            sides[index].previewIssue=issue
            if !value {sides[index].paper=prior}
        }else {sides[index].previewIssue=nil}
        placeProfileControls();refreshCustomBands();refreshProofHighlights();selectionChanged?();saveProofWorkspace()
    }
    @objc private func toggleSidePaper(_ sender:NSButton){setPaper(sender.state == .on,at:sender.tag)}
    static func summary(_ chosen:[CatalogProfile])->String {
        switch chosen.count {
        case 0:return ""
        case 1:return chosen[0].facts+" · "+sourceLabel(chosen[0])
        default:return "\(chosen.count) profiles · "+chosen.map(\.name).joined(separator:" · ")
        }
    }

    private var iccs=[URL:(stamp:LinkedAsset.Stamp,output:WorkICC)]()
    private struct FitKey:Hashable {
        let digest:String,basis:ProfileBasis,mode:String?
        init(_ profile:CatalogProfile){
            digest=profile.digest;basis=profile.basis ?? .standard
            // A paper correction has its own measurement mode. The original chart still needs its own illuminant for FWA.
            mode=profile.paperWhiteEdit==nil ? profile.measurementMode:nil
        }
    }
    private var measured=[FitKey:ProfileMeasurements?](),loadingFits=Set<FitKey>()
    private let fitQueue=DispatchQueue(label:"lightpress.profile.fit",qos:.userInitiated)
    private func icc(_ profile:CatalogProfile)->WorkICC? {
        guard profile.fileIssue==nil,let stamp=LinkedAsset.Stamp(profile.url) else{return nil}
        if let known=iccs[profile.url],known.stamp==stamp,known.output.digest==profile.digest {return known.output}
        guard let read=try? profile.verifiedICC(),LinkedAsset.Stamp(profile.url)==stamp else{return nil}
        iccs[profile.url]=(stamp,read);return read
    }
    private func measurements(_ profile:CatalogProfile)->ProfileMeasurements? {
        let key=FitKey(profile)
        if let cached=measured[key] {return cached}
        guard let printer=icc(profile),let training=printer.training,loadingFits.insert(key).inserted else{return nil}
        let job=TaskConsole.shared.begin("Checking stored measurements · "+profile.name,kind:.background)
        fitQueue.async{[weak self] in
            let value=ProfileMeasurements(printer,training:training,basis:key.basis,mode:key.mode,job:job)
            DispatchQueue.main.async{[weak self] in
                if let issue=value?.fitIssue {job.finish(issue,failed:true)}
                else{job.finish(value?.fit==nil ? "No compatible stored fit":"Stored fit ready")}
                guard let self else{return}
                self.loadingFits.remove(key)
                let active=self.proofing ? self.visibleProofSides.compactMap{self.sides[$0].profile}:self.selected
                guard active.contains(where:{$0.fileIssue==nil && FitKey($0)==key}) else{return}
                self.measured[key] = .some(value)
                if self.proofing {self.placeProfileControls()}
                self.selectionChanged?()
            }
        }
        return nil
    }
    private func paperWhite(_ profile:CatalogProfile,preview:PaperWhiteEdit?=nil)->PaperWhite? {
        guard profile.purpose=="Printer output" else{return nil}
        return icc(profile).flatMap{PaperWhite($0,mode:profile.measurementMode,basis:profile.basis,stored:measurements(profile),correction:profile.paperWhiteEdit,preview:preview)}
    }
    static func subjectHeading(_ title:String)->NSTextField {
        let heading=NSTextField(wrappingLabelWithString:title)
        heading.font = .preferredFont(forTextStyle:.headline);heading.toolTip=title
        heading.setAccessibilityRole(NSAccessibility.Role(rawValue:"AXHeading"))
        heading.setContentCompressionResistancePriority(.defaultLow,for:.horizontal);return heading
    }
    static func explained(_ heading:NSTextField,_ topic:ProfilesHelp)->NSStackView {
        let row=workStack([heading,profilesInfo(topic)]);row.alignment = .top;row.spacing=5;return row
    }
    static func footnote(_ text:String)->NSTextField {
        let note=NSTextField(wrappingLabelWithString:text)
        note.font = .preferredFont(forTextStyle:.footnote);note.textColor=WorkspacePalette.paneCaption;return note
    }
    static let endsNote="The profile predicts paper white and device black in absolute D50 Lab. RGB runs from 0% for black to 100% for white. CMY runs from full ink to no ink. CMYK uses 100% K alone for black and no ink for white."
    /// Absolute predictions preserve paper color. CMYK device black uses K alone.
    static func ends(_ icc:WorkICC)->(white:Lab,black:Lab)? {
        let device=WorkICC.neutral(space:icc.space,step:1)+WorkICC.neutral(space:icc.space,step:0)
        guard !device.isEmpty,let found=try? icc.predict(device,absolute:true),found.count==2 else{return nil}
        return (found[0],found[1])
    }
    static func compact(_ lab:Lab)->String {
        [lab.l,lab.a,lab.b].map{value in let rounded=(value*10).rounded()/10;return String(format:"%.1f",rounded==0 ? 0:rounded)}.joined(separator:"  ")
    }
    static func sharedLine(shared:Double,a:Double,b:Double,first:String="A",second:String="B")->String {
        func percent(_ whole:Double)->String {whole>0 ? "\(Int((shared/whole*100).rounded()))%":"–"}
        return percent(a)+" of "+first+"\n"+percent(b)+" of "+second
    }
    private func grayRampValues(_ ramps:[(letter:String,name:String,ramp:[Lab])])->NSView {
        func compactNumber(_ value:Double)->String {
            let rounded=(value*10).rounded()/10
            if rounded==0 {return "0"}
            return String(format:rounded.rounded()==rounded ? "%.0f":"%.1f",rounded)
        }
        let rows=(0...32).map{step in
            [compactNumber(Double(step)*100/32)+"%"]+ramps.map{
                let lab=$0.ramp[step]
                return [lab.l,lab.a,lab.b].map(compactNumber).joined(separator:" ")
            }
        }
        let grid=WorkGrid(["Step"]+ramps.map(\.letter),rows,title:"Gray ramp values",
            swatches:ramps.indices.map{SwatchColumn(.lab(.d50),[$0+1])})
        grid.hasVerticalScroller=false
        grid.scrollerStyle = .overlay
        grid.table.style = .plain
        grid.table.intercellSpacing.width=0
        // Tail truncation can hide short values even in columns sized to fit
        grid.valueLineBreakMode = .byClipping
        let font=NSFont.monospacedDigitSystemFont(ofSize:NSFont.smallSystemFontSize,weight:.regular)
        func fit(_ column:NSTableColumn,_ field:Int){
            (column.dataCell as? NSCell)?.font=font
            let widest=rows.map{($0[field] as NSString).size(withAttributes:[.font:font]).width}.max() ?? 0
            column.minWidth=ceil(widest)+4;column.width=column.minWidth
        }
        let steps=grid.table.tableColumns[0]
        steps.headerToolTip="Black to white input step"
        fit(steps,0)
        for (index,ramp) in ramps.enumerated() {
            let swatch=grid.table.tableColumn(withIdentifier:.init("swatch-\(index+1)"))!
            swatch.title="";swatch.minWidth=16;swatch.maxWidth=16;swatch.width=16
            swatch.headerToolTip=ramp.name+" · swatch"
            let lab=grid.table.tableColumn(withIdentifier:.init(String(index+1)))!
            lab.headerToolTip=ramp.name+" · L*, a*, b*"
            fit(lab,index+1)
        }
        // The inspector scrolls vertically, so reserve the full table height
        grid.heightAnchor.constraint(equalToConstant:grid.preferredViewport().height).isActive=true
        let note=Self.footnote("Predicted L*a*b* relative to paper white (D50).")
        let values=workStack([note,grid],vertical:true),section=workStack([],vertical:true)
        for child in [note,grid] {child.widthAnchor.constraint(equalTo:values.widthAnchor).isActive=true}
        func showValues(in section:NSStackView){
            section.addArrangedSubview(values)
            values.widthAnchor.constraint(equalTo:section.widthAnchor).isActive=true
        }
        let toggle=WorkButton("Gray ramp values"){[weak self,weak section] in
            guard let self,let section else{return}
            self.grayRampExpanded.toggle()
            if self.grayRampExpanded {showValues(in:section)}else{values.removeFromSuperview()}
        }
        toggle.setButtonType(.toggle);toggle.isBordered=false
        toggle.image=NSImage(systemSymbolName:"chevron.right",accessibilityDescription:nil)
        toggle.alternateImage=NSImage(systemSymbolName:"chevron.down",accessibilityDescription:nil)
        toggle.imagePosition = .imageLeading
        toggle.state=grayRampExpanded ? .on:.off
        section.addArrangedSubview(toggle)
        if grayRampExpanded {showValues(in:section)}
        return section
    }
    /// Proof reports the visible sides. Other views follow the catalog selection.
    func inspect(_ pane:ContextInspector,files:Bool){
        // A blocked proof can still identify the expected file, but has no current measurements.
        var files = files || (proofing && !mode.isEnabled)
        if proofing, stage != nil {
            if proofPane !== pane {
                proofPane=pane
                inspectorObservation=pane.item.observe(\.isCollapsed,options:[.new]){[weak self] _,_ in
                    guard let self,self.proofing else{return}
                    self.placeProfileControls()
                }
                placeProfileControls()
            }
            proofInspector.attach(pane, artwork:proofImage)
            overlayControls.undoManager = view.window?.undoManager
            if files { pane.tabs.selectedSegment = ProofWorkspaceInspector.Tab.profiles.rawValue }
            switch proofInspector.tab {
            case .image:
                prepareInspection()
                proofInspector.image(pane,browser:self)
            case .selection:
                prepareInspection()
                let controls=NSHostingView(rootView:ProofSamplePanel(model:sampleModel))
                controls.sizingOptions=[.intrinsicContentSize]
                controls.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
                let separator=NSBox();separator.boxType = .separator
                if !details.inspecting {pane.add(controls,full:true);pane.add(separator,full:true)}
                let line: Bool
                if case .mark(let i)=selectedDrawing, marks.indices.contains(i) {line=marks[i].kind == .line}
                else {line=false}
                proofInspector.selection(pane,details:details,hasLine:line && !assignedSRGB && proofSession != nil) { [weak self] in
                    let item=NSMenuItem(); item.tag=3
                    self?.runProofCommand(item)
                }
                if details.inspecting {pane.add(separator,full:true);pane.add(controls,full:true)}
                return
            case .profiles:
                files=proofInspector.profiles(pane,files:files)
                if !files && inInspector {
                    for index in presentation.layout == .single ? [highlightSide]:orderedSides {
                        let name=inspectorHeading(index==0 ? "Profile A":"Profile B")
                        name.textColor=index==0 ? .systemBlue:.systemOrange
                        pane.add(name);pane.add(sideCard(index,inspector:true),full:true)
                    }
                }
            case nil: break
            }
        }
        let inspected=currentView == .readings ? Array(selected.prefix(2)):selected
        let subjects:[(place:Int,letter:String,profile:CatalogProfile)] = proofing
            ? visibleProofSides.compactMap{place in sides[place].profile.map{(place,place==0 ? "A":"B",$0)}}
            : inspected.enumerated().compactMap{slot,profile in
                if !files && (gamutIssue(profile) != nil || (currentView == .gamut && gamut(profile)==nil)) {return nil}
                return (slot,WorkPlot.letter(slot),profile)
            }
        guard !subjects.isEmpty else{
            let hint=profiles.isEmpty ? "No profiles to inspect.":"Choose a profile in the list."
            pane.add(Self.footnote(inspected.isEmpty ? hint:"The selected profiles have no drawable gamut."),full:true);return
        }
        let sameFile=proofing && subjects.count==2 && subjects[0].profile.identity==subjects[1].profile.identity
        let sameRendering=sides[0].perceptual==sides[1].perceptual && sides[0].paper==sides[1].paper && sides[0].compensation==sides[1].compensation
        let sameWhite=sides[0].paperWhitePreview==sides[1].paperWhitePreview
        let shareFigures=sameFile && (files || (sameWhite && (!highlightControls.advancedOpen || sameRendering)))
        let figureSubjects=shareFigures ? [(place:subjects[0].place,letter:"A & B",profile:subjects[0].profile)]:subjects
        func profileTitle(_ letter:String,_ profile:CatalogProfile)->String {
            proofing && presentation.layout == .single ? profile.name:letter+" · "+profile.name
        }
        if files {
            if proofing,let proofImage {pane.add(finderButton(proofImage,title:"Show Proof Image in Finder"))}
            for subject in figureSubjects {
                let profile=subject.profile,read=icc(profile)
                pane.add(Self.subjectHeading(profileTitle(subject.letter,profile)),full:true)
                var rows=[("File",profile.url.path),("Kind",profile.purpose),("Color space",profile.space.trimmingCharacters(in:.whitespaces)),
                          ("ICC version",profile.version),("Source",Self.sourceLabel(profile))]
                if !profile.digest.isEmpty {rows.append(("SHA-256",profile.digest))}
                pane.add(InspectorFigures(rows),full:true)
                if let issue=gamutIssue(profile) {pane.add(Self.footnote(issue),full:true);continue}
                pane.add(finderButton(profile.url,title:"Show ICC in Finder"))
                if let header=read?.training.map(ProfileMeasurements.header),!header.isEmpty {
                    pane.add(inspectorHeading("Stored measurements"))
                    pane.add(InspectorFigures(header.map{($0.0.replacingOccurrences(of:"_",with:" ").capitalized,$0.1)}),full:true)
                }
                if let read,!read.tags.isEmpty {
                    pane.add(inspectorHeading("ICC tags"))
                    let tags=read.tags.map{$0.signature+"  "+$0.size.formatted(.number.grouping(.automatic))+" bytes"}
                    let listing=NSTextField(wrappingLabelWithString:tags.joined(separator:"\n"))
                    listing.font = .monospacedDigitSystemFont(ofSize:12,weight:.regular)
                    listing.isSelectable=true
                    pane.add(listing,full:true)
                }
            }
            return
        }
        let imageTab=proofing && proofInspector.tab == .image
        let proofed=proofing && !imageTab && (subjects.count>1 || highlightControls.advancedOpen) ? availableFigures():nil
        if proofing {
            if proofed==nil,!imageTab,let figuresStatus {pane.add(Self.footnote(figuresStatus),full:true)}
            if proofSize.width>0,let whole=crop ?? original() {
                let reduced=whole.width==proofSize.width && whole.height==proofSize.height ? "":", reduced from \(whole.width) × \(whole.height)"
                pane.add(Self.footnote("Preview analysis uses \(proofSize.width) × \(proofSize.height) pixels at 8 bits per channel"+reduced+". Target samples use the original file at its native precision."),full:true)
            }
            if let crop {
                pane.add(inspectorHeading("Crop"))
                pane.add(InspectorFigures([("From","\(crop.x), \(crop.y)"),("Size","\(crop.width) × \(crop.height) pixels")]),full:true)
            }
            if let pair=recorded,![pair.a.printID,pair.b.printID,pair.observation,pair.viewingLight,pair.recordedPrint(forSide:0).summary,pair.recordedPrint(forSide:1).summary].allSatisfy(\.isEmpty) {
                pane.add(inspectorHeading("Print record"))
                pane.add(InspectorFigures([("Print A",pair.a.printID),("Method A",pair.recordedPrint(forSide:0).summary),("Print B",pair.b.printID),("Method B",pair.recordedPrint(forSide:1).summary),("Viewing light",pair.viewingLight),("Observation",pair.observation)].map{($0.0,$0.1.isEmpty ? "–":$0.1)}),full:true)
                if let limit=pair.comparisonLimit {pane.add(Self.footnote(limit),full:true)}
            }
            if imageTab { return }
        }else if currentView == .readings {
            pane.add(inspectorHeading("Readings"))
            if let check=readingsShown?.check {
                pane.add(InspectorFigures([("File",check.evidence.name),("Table",String(check.index+1)),("Patches",check.rows.count.formatted(.number.grouping(.automatic)))]),full:true)
                pane.add(Self.footnote("ColorSync compares readings using absolute colorimetric intent. Each result lists the illuminant and observer for that profile."),full:true)
            }else{
                if let keeper=readingsShown?.keeper,let file=keeper.file(keeper.work.record.evidence) {
                    pane.add(InspectorFigures([("File",file.name),("Table",String(keeper.work.record.evidenceTable+1))]),full:true)
                }
                pane.add(Self.footnote(readingsStatus),full:true)
            }
        }else if currentView == .gamut {
            if !header.showsPair || gamutPair.lightness.isHidden {
                let slider=NSSlider(value:lightness,minValue:5,maxValue:95,target:self,action:#selector(adjust(_:)))
                slider.setAccessibilityLabel("Lightness slice")
                pane.add(Self.explained(inspectorHeading("Lightness slice"),.slice));pane.add(slider,full:true)
            }
        }else if let referenceName {
            let covers=subjects.compactMap{subject in coverage(subject.profile).flatMap{found in
                found.covered.flatMap{covered in found.outside.map{(subject.letter,"covers \(Int((covered*100).rounded()))% · \(Int(($0*100).rounded()))% outside")}}}}
            if !covers.isEmpty {
                pane.add(Self.subjectHeading("Coverage of "+referenceName),full:true)
                pane.add(InspectorFigures(covers),full:true)
            }
        }
        func share(_ part:Double)->String {part>0 && part<0.001 ? "under 0.1%":String(format:"%.1f%%",part*100)}
        let estimates=WorkButton("Estimate gamut volume"){[weak self,weak pane] in
            self?.estimatesGamut.toggle()
            pane?.refresh()
        }
        estimates.setButtonType(.switch);estimates.state=estimatesGamut ? .on:.off
        estimates.toolTip="Estimate each profile’s volume and the overlap between two profiles."
        estimates.setAccessibilityHelp(estimates.toolTip)
        pane.add(estimates)
        if estimatesGamut {
            pane.add(Self.footnote("Convex outlines can overestimate the printable gamut. Use measured checks to judge accuracy."),full:true)
        }
        if (estimatesGamut || (currentView == .solid && referenceName != nil)),figureSubjects.contains(where:{$0.profile.space=="CMYK"}) {
            pane.add(Self.footnote("CMYK gamut volume and overlap estimate the full forward table, up to 400% total ink and 100% black. Press ink limits may reduce printable coverage."),full:true)
        }
        var fitted=false
        for subject in figureSubjects {
            let profile=subject.profile,ends=icc(profile).flatMap(Self.ends),found=measurements(profile)
            fitted=fitted || found?.fit != nil
            let heading=Self.subjectHeading(profileTitle(subject.letter,profile))
            if subject.place==subjects[0].place {pane.add(Self.explained(heading,.figures),full:true)}
            else {pane.add(heading,full:true)}
            let loading=loadingFits.contains(FitKey(profile))
            let white=paperWhite(profile,preview:proofing ? sides[subject.place].paperWhitePreview:nil)
            let color=white?.lab ?? ends?.white
            var rows=[("Paper white",color.map(Self.compact) ?? "–"),("Device black",(ends?.black).map(Self.compact) ?? "–")]
            if let white {rows.insert(("Reading mode",white.condition ?? (loading ? "Reading profile…":"Not recorded")),at:1)}
            if let attribution=white?.attribution {rows.insert(("White source",attribution),at:1)}
            if estimatesGamut {
                let volume=coverage(profile).map{$0.volume.rounded().formatted(.number.grouping(.automatic))+"\ncubic L*a*b* units"}
                rows.append(("Gamut volume",volume ?? "–"))
            }
            rows.append(("Measurements",found?.patchLine ?? (loading ? "Reading profile…":"None stored")))
            rows.append(("Fit ΔE00",found?.fitLine ?? (loading ? "Calculating…":"–")))
            if highlightControls.advancedOpen,let proofed {rows.append(("Transform error",share(proofed.outside(gamutTolerance)[subject.place])+" above \(Int(gamutTolerance)) ΔE*ab\n\(proofSize.width) × \(proofSize.height) preview pixels"))}
            pane.add(InspectorFigures(rows,swatches:color.flatMap(PaperWhite.swatch).map{["Paper white":$0]} ?? [:]),full:true)
            if let issue=white?.issue {pane.add(Self.footnote(issue),full:true)}
        }
        pane.add(Self.footnote(Self.endsNote),full:true)
        if fitted {pane.add(Self.footnote("Fit compares the profile with the readings used to build it. Check print accuracy with independent readings."),full:true)}
        if subjects.count==2 {
            var rows=[(String,String)]()
            if estimatesGamut,!sameFile,let a=gamut(subjects[0].profile),let b=gamut(subjects[1].profile) {
                let first=outlines(a),second=outlines(b)
                rows.append(("Shared gamut",Self.sharedLine(shared:GamutCoverage.shared(first,second),a:GamutCoverage.volume(first),b:GamutCoverage.volume(second),first:subjects[0].letter,second:subjects[1].letter)))
            }
            let a=paperWhite(subjects[0].profile,preview:proofing ? sides[subjects[0].place].paperWhitePreview:nil)
            let b=paperWhite(subjects[1].profile,preview:proofing ? sides[subjects[1].place].paperWhitePreview:nil)
            if !sameFile || !sameWhite,let difference=PaperWhite.difference(a,b) {rows.append(("Paper white difference",String(format:"%.1f ΔE00",difference)))}
            if let proofed {rows.append(("Paper-relative ΔE*ab",String(format:"average %.1f\n95%% within %.1f\nlargest %.1f",proofed.mean,proofed.most,proofed.largest)+"\n\(proofSize.width) × \(proofSize.height) preview pixels"))}
            if !rows.isEmpty {pane.add(Self.explained(inspectorHeading(subjects[0].letter+" against "+subjects[1].letter),.against));pane.add(InspectorFigures(rows),full:true)}
            if let note=PaperWhite.modeNote((subjects[0].letter,a),(subjects[1].letter,b)) {pane.add(Self.footnote(note),full:true)}
            if proofed != nil {pane.add(Self.footnote("Each proof uses its own paper white. “Simulate Paper” changes only the screen preview."),full:true)}
        }
        let ramps=figureSubjects.compactMap{subject in gamut(subject.profile).map{(slot:subject.place,letter:subject.letter,name:subject.profile.name,ramp:$0.ramp)}}
        if !ramps.isEmpty {
            pane.add(Self.explained(inspectorHeading("Neutral axis"),.neutralAxis))
            pane.add(NeutralAxisView(ramps.map{.init(slot:$0.slot,name:$0.letter,ramp:$0.ramp)}),full:true)
            pane.add(grayRampValues(ramps.map{($0.letter,$0.name,$0.ramp)}),full:true)
        }
    }
    private func setLayout(_ layout:ProofLayout){
        if layout == .single, presentation.layout != .single {
            presentation.previousComparisonLayout = presentation.layout
            presentation.resumesComparison=true
        }
        presentation.layout=layout;redraw();selectionChanged?();saveProofWorkspace()
    }
    @objc private func adjust(_ slider:NSSlider){
        // Labels show whole L* values, so draw the slice they name
        lightness=slider.doubleValue.rounded();plot?.lightness=lightness
        if slider===gamutPair.lightness {gamutPair.setLightness(lightness)}
    }
    private func showGamutStatus(_ plotted:[CatalogProfile]) {
        let chosen=selected
        guard header.showsPair,!chosen.isEmpty else{return}
        if let slot=chosen.firstIndex(where:{!plotted.contains($0)}) {
            let profile=chosen[slot]
            let issue=gamutIssue(profile)
            let warning=issue ?? "No drawable gamut for "+profile.name
            let action=profile.linkSlot==nil ? nil:fileCommands?(profile).first{$0.title=="Locate Original…"}
            let text="Profile "+WorkPlot.letter(slot)+(issue==nil ? " has no drawable gamut":" unavailable")
            gamutPair.showStatus(text,warning:warning,action:action)
        }else {
            let count=currentView == .solid ? plotted.filter{looks[$0.identity]?.hidden != true}.count:plotted.count
            let title=["All profiles hidden","Viewing one gamut","Comparing two gamuts"]
            gamutPair.showStatus(count<title.count ? title[count]:"Comparing \(count) gamuts")
        }
    }
    private func configureAppearances(slots:[Int],referenceDrawn:Bool){
        let bar=appearanceBar
        bar.reference.selectItem(at:(reference ?? -1)+1)
        bar.reference.toolTip=bar.reference.titleOfSelectedItem
        let editors=(0..<solid.count).map{index -> GamutAppearanceEditor in
            let profile=drawnProfiles.indices.contains(index) ? drawnProfiles[index]:nil
            let slot=slots.indices.contains(index) ? slots[index]:0
            let title=profile==nil ? "Reference":"Profile "+WorkPlot.letter(slot)
            let color=profile==nil ? Self.referenceGrey:WorkPlot.color(slot)
            let initial=profile==nil ? Self.referenceDefault:Self.defaultLook(slot)
            let current=profile.map{look(for:$0,at:slot)} ?? referenceLook
            let comparison=profile==nil ? nil:referenceDrawn ? referenceName:comparesPair ? drawnProfiles[1-index].name:nil
            let row=GamutAppearanceEditor(subject:title,name:profile?.name ?? referenceName ?? "",look:current,
                                           defaultColor:color,comparison:comparison)
            row.changed={[weak self] look in
                guard let self else{return}
                let previous=profile.map{self.look(for:$0,at:slot)} ?? self.referenceLook
                if let profile {self.looks[profile.identity]=look}else{self.referenceLook=look}
                if look.paint == .difference && previous.paint != .difference {self.redraw();return}
                self.solid.apply(look,color:color,to:index)
                if previous.paint != look.paint || previous.hidden != look.hidden {
                    self.statusMessage=self.solidLine(self.selected)
                }
                if previous.hidden != look.hidden {self.showGamutStatus(self.drawnProfiles);self.updateVisibility()}
            }
            row.commands={[weak self,weak row] in
                guard let self,let row else{return []}
                var items:[NSMenuItem]=[
                    RowCommand("Reset appearance"){row.setLook(initial)},
                    RowCommand("Copy appearance"){[weak self] in self?.copiedLook=row.look}
                ]
                if let copied=self.copiedLook {items.append(RowCommand("Paste appearance"){row.setLook(copied)})}
                if profile != nil,self.drawnProfiles.count==2 {
                    let other=self.appearanceBar.editors[1-index]
                    items.append(RowCommand("Match "+other.subject){row.setLook(other.look)})
                }
                if profile != nil,slot==1 {
                    items.append(.separator())
                    items.append(RowCommand("Remove second profile"){[weak self] in
                        guard let self else{return}
                        self.gamutPair.second.selectItem(at:0);self.chooseGamutProfile(self.gamutPair.second)
                    })
                }
                return items
            }
            return row
        }
        bar.show(editors)
        updateVisibility()
    }
    private func updateVisibility(){
        solidStage.showAll.isHidden=drawnProfiles.contains{looks[$0.identity]?.hidden != true}
    }
    private static func defaultLook(_ index:Int)->SolidLook {
        index==0 ? SolidLook():SolidLook(style:.wireframe,paint:.single(WorkPlot.color(index)))
    }
    private func look(for profile:CatalogProfile,at index:Int)->SolidLook {looks[profile.identity] ?? Self.defaultLook(index)}
    private var comparesPair:Bool {reference==nil && drawnProfiles.count==2 && selected.count==2}
    @objc private func chooseReference(_ sender:NSPopUpButton){
        reference=sender.indexOfSelectedItem>0 ? sender.indexOfSelectedItem-1:nil
        redraw();selectionChanged?()
        if reference != nil {appearanceBar.reveal(drawnProfiles.count)}
    }
}

private final class InspectorFigures:NSStackView {
    private struct Row {
        let stack:NSStackView,caption:NSTextField,value:NSTextField
        let captionWidth:CGFloat,valueWidth:CGFloat
        let inlineWidth:NSLayoutConstraint,stackedWidths:[NSLayoutConstraint]
    }
    private var rows=[Row]()
    private let columnGap:CGFloat=10

    init(_ figures:[(String,String)],swatches:[String:NSImage]=[:]) {
        super.init(frame:.zero)
        orientation = .vertical;alignment = .leading;spacing=8
        for (name,text) in figures {
            let caption=NSTextField(wrappingLabelWithString:name),value=NSTextField(wrappingLabelWithString:text)
            caption.font = .preferredFont(forTextStyle:.callout);caption.textColor = .secondaryLabelColor
            value.font = .monospacedDigitSystemFont(ofSize:NSFont.preferredFont(forTextStyle:.body).pointSize,weight:.regular)
            if let swatch=swatches[name] {
                let chip=NSTextAttachment();chip.image=swatch;chip.bounds=NSRect(x:0,y:-1,width:swatch.size.width,height:swatch.size.height)
                let filled=NSMutableAttributedString(string:text+"  ",attributes:[.font:value.font!,.foregroundColor:NSColor.labelColor])
                filled.append(NSAttributedString(attachment:chip))
                // A plain field drops the swatch when its text is selected
                value.allowsEditingTextAttributes=true;value.attributedStringValue=filled
            }
            value.isSelectable=true;value.setAccessibilityLabel(name+": "+text)
            for field in [caption,value] {field.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)}
            let row=workStack([caption,value],vertical:true);row.spacing=3;row.distribution = .fill
            addArrangedSubview(row);row.widthAnchor.constraint(equalTo:widthAnchor).isActive=true
            let stacked=[caption.widthAnchor.constraint(equalTo:row.widthAnchor),value.widthAnchor.constraint(equalTo:row.widthAnchor)]
            let inline=caption.widthAnchor.constraint(equalToConstant:0)
            rows.append(Row(stack:row,caption:caption,value:value,
                            captionWidth:ceil(caption.cell!.cellSize.width),valueWidth:ceil(value.cell!.cellSize.width),
                            inlineWidth:inline,stackedWidths:stacked))
            NSLayoutConstraint.activate(stacked)
        }
    }
    required init?(coder:NSCoder){fatalError()}

    override func setFrameSize(_ size:NSSize) {
        let oldWidth=bounds.width
        super.setFrameSize(size)
        guard oldWidth != size.width,size.width>0 else{return}
        // Stack long captions so shorter rows retain room for values
        let captionWidth=rows.map(\.captionWidth).filter{$0<=size.width/3}.max() ?? 0
        for row in rows {
            let inline=row.captionWidth<=captionWidth && captionWidth+columnGap+row.valueWidth<=size.width
            row.inlineWidth.constant=captionWidth
            guard inline != row.inlineWidth.isActive else{continue}
            if inline {
                NSLayoutConstraint.deactivate(row.stackedWidths)
                row.stack.orientation = .horizontal;row.stack.alignment = .firstBaseline;row.stack.spacing=columnGap
                row.inlineWidth.isActive=true
            }else{
                row.inlineWidth.isActive=false
                row.stack.orientation = .vertical;row.stack.alignment = .leading;row.stack.spacing=3
                NSLayoutConstraint.activate(row.stackedWidths)
            }
        }
    }
}

private final class GamutStage:NSView {
    let plot:NSView,bar:GamutAppearanceBar,showAll:WorkButton
    init(plot:NSView,bar:GamutAppearanceBar,restore:@escaping ()->Void){
        self.plot=plot;self.bar=bar;showAll=WorkButton("Show profiles",restore)
        super.init(frame:.zero)
        addSubview(plot);addSubview(bar);addSubview(showAll)
    }
    required init?(coder:NSCoder){fatalError()}
    override func layout(){
        super.layout()
        let side=bounds.width>=640
        let parts=bounds.divided(atDistance:side ? 308:min(bounds.height*0.6,216),from:side ? .maxXEdge:.minYEdge)
        bar.frame=parts.slice;plot.frame=parts.remainder
        let size=showAll.fittingSize
        showAll.frame=NSRect(x:plot.frame.midX-size.width/2,y:plot.frame.midY-size.height/2,width:size.width,height:size.height)
    }
}
