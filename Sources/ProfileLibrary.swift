import AppKit

/// One ICC profile the app can show, wherever its file lives.
struct CatalogProfile:Equatable {
    enum Source:Int {case project,imported,colorSync}
    let url:URL,name:String,source:Source,origin:String
    let purpose:String,space:String,version:String
    /// The file's contents, hashed; empty when not known. Two entries with the same digest are the same profile.
    var digest=""
    /// The light and observer retained for this occurrence. A missing receipt uses the standard comparison basis.
    var basis:ProfileBasis?
    var occurrence:UUID?
    var facts:String {purpose+" · "+space.trimmingCharacters(in:.whitespaces)+" · ICC "+version}
}

enum ProfileCatalog {
    /// macOS keeps installed profiles in these three places; the last is the signed-in user's own folder.
    static var colorSyncFolders:[(label:String,url:URL)] {
        [("System",URL(fileURLWithPath:"/System/Library/ColorSync/Profiles")),
         ("All users",URL(fileURLWithPath:"/Library/ColorSync/Profiles")),
         ("This user",FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/ColorSync/Profiles"))]
    }
    /// Nil for a file that is not a readable ICC profile, so one bad file cannot empty the list.
    static func entry(_ url:URL,source:CatalogProfile.Source,origin:String,name:String?=nil,basis:ProfileBasis?=nil,occurrence:UUID?=nil)->CatalogProfile? {
        guard let icc=try? WorkICC(url) else{return nil}
        return CatalogProfile(url:url,name:name ?? icc.name,source:source,origin:origin,purpose:icc.purpose,space:icc.space,version:icc.version,digest:icc.digest,basis:basis,occurrence:occurrence)
    }
    static func scan(_ folders:[(label:String,url:URL)])->[CatalogProfile] {
        var found=[CatalogProfile]()
        for folder in folders {
            guard let files=FileManager.default.enumerator(at:folder.url,includingPropertiesForKeys:nil,options:[.skipsHiddenFiles]) else{continue}
            for case let url as URL in files where ["icc","icm"].contains(url.pathExtension.lowercased()) {
                if let profile=entry(url,source:.colorSync,origin:folder.label){found.append(profile)}
            }
        }
        return ordered(found)
    }
    /// One row per distinct profile: the same file installed in two folders, or imported and installed, is listed
    /// once, under whichever copy comes first. Every project revision keeps its own row, since its file says which
    /// project it belongs to; an import or installed copy of a revision is still folded under the project's row.
    static func distinct(_ profiles:[CatalogProfile])->[CatalogProfile] {
        var seen=Set<String>(),occurrences=Set<UUID>()
        return profiles.filter{entry in
            let firstDigest=entry.digest.isEmpty || seen.insert(entry.digest).inserted
            if let id=entry.occurrence {return occurrences.insert(id).inserted || entry.source == .project}
            return firstDigest || entry.source == .project
        }
    }
    static func matching(_ profiles:[CatalogProfile],_ search:String)->[CatalogProfile] {
        let words=search.split(separator:" ")
        guard !words.isEmpty else{return profiles}
        return profiles.filter{profile in
            let text=profile.name+" "+ProfileBrowser.sourceLabel(profile)+" "+profile.facts
            return words.allSatisfy{text.localizedCaseInsensitiveContains($0)}
        }
    }
    /// Project profiles first, then imports, then installed ones; by name within each.
    static func ordered(_ profiles:[CatalogProfile])->[CatalogProfile] {
        profiles.sorted{$0.source.rawValue != $1.source.rawValue ? $0.source.rawValue<$1.source.rawValue:$0.name.localizedStandardCompare($1.name) == .orderedAscending}
    }
}

/// The measurements a profile was built from, when it carries them: how many patches, read on what, and how closely the profile follows them.
struct ProfileMeasurements {
    let patches:Int,instrument:String?,header:[(String,String)]
    let fit:(median:Double,p95:Double,worst:Double)?
    /// The light and observer the fit is taken under, and why there is no fit when the measurements cannot be taken under them.
    let basis:ProfileBasis,fitIssue:String?
    /// Nil when there are no readable measurements.
    init?(_ icc:WorkICC,training:Data?,basis:ProfileBasis = .standard){
        guard let training,let table=(try? WorkTable.read(training))?.first,!table.rows.isEmpty else{return nil}
        patches=table.rows.count
        instrument=table.metadata["TARGET_INSTRUMENT"]
        header=["DESCRIPTOR","ORIGINATOR","CREATED","DEVICE_CLASS","COLOR_REP","TARGET_INSTRUMENT","INSTRUMENT_TYPE_SPECTRAL"].compactMap{key in table.metadata[key].map{(key,$0)}}
        self.basis=basis
        let measured:WorkTable?
        do{measured=try table.under(basis,bytes:training);fitIssue=nil}catch{measured=nil;fitIssue=error.localizedDescription}
        if let measured,let map=ColumnMap.standard(measured),let check=try? ProfileCheck(icc,table:measured,mapping:map,basis:basis),let worst=check.rows.first?.error {
            fit=(check.median,check.p95,worst)
        }else{fit=nil}
    }
    var patchLine:String {patches.formatted(.number.grouping(.automatic))+(patches==1 ? " patch":" patches")+(instrument.map{"\n"+$0} ?? "")}
    var fitLine:String {fit.map{String(format:"median %.1f\n95%% %.1f\nworst %.1f\n",$0.median,$0.p95,$0.worst)+basis.label} ?? fitIssue ?? "–"}
}

/// The Profiles page: a list of every profile beside an Inspect pane for whichever are selected.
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
    /// The inspect pane, and the list it chooses from; the workspace puts the list in a leading pane of its own so it can be hidden.
    let view=NSView(),list=NSView(),table=RowActionTable()
    /// Called when the selection changes, so the workspace can redraw its inspector pane.
    var selectionChanged:(()->Void)?
    var revealHighlightInspector:(()->Void)?
    /// The rows listed, after the search; `everything` is the whole catalogue, which the Proof panes choose from.
    private(set) var profiles=[CatalogProfile]()
    private(set) var everything=[CatalogProfile]()
    let search=FormSearchField()
    private var installed=[CatalogProfile](),local=[CatalogProfile](),scanning=false
    private var gamuts=[URL:GamutSamples]()
    private let subjects=NSStackView(),mode=NSSegmentedControl(labels:ViewMode.allCases.map(\.title),trackingMode:.selectOne,target:nil,action:nil)
    private lazy var gamutPair:GamutProfileBar={
        let pair=GamutProfileBar()
        for picker in [pair.first,pair.second] {picker.target=self;picker.action=#selector(chooseGamutProfile(_:));picker.autoenablesItems=false}
        return pair
    }()
    private lazy var header=ProfileBrowserHeader(subjects:subjects,mode:mode,pair:gamutPair)
    private var selectionOrder=[URL](),selectingCatalogRows=false
    private var grayRampExpanded=false
    private let canvas=NSView(),activity=CanvasActivityView(),result=NSTextField(labelWithString:"")
    private var plot:WorkPlot?
    private var lightness=50.0
    private var meshes=[URL:GamutMesh](),looks=[URL:SolidLook]()
    /// Color spaces a gamut can be judged against, from the profiles macOS installs.
    /// "This display" has no file: it is whichever screen the window is on.
    static let references=[("This display",""),("sRGB","sRGB Profile.icc"),("Adobe RGB (1998)","AdobeRGB1998.icc"),("Display P3","Display P3.icc"),("ProPhoto RGB","ROMM RGB.icc")]
    private var reference:Int?
    private static let referenceGrey=NSColor(white:0.75,alpha:1)
    /// A reference space starts as a pale cage, so it frames the profiles without hiding them.
    private var referenceLook=SolidLook(style:.wireframe,opacity:0.5,paint:.single(ProfileBrowser.referenceGrey))
    private enum DrawingSubject:Equatable {case profile(URL),reference}
    private var drawingSubject:DrawingSubject?,drawnProfiles=[CatalogProfile]()
    private lazy var appearanceBar:GamutAppearanceBar={
        let bar=GamutAppearanceBar()
        bar.reference.addItems(withTitles:["None"]+Self.references.map(\.0))
        bar.subject.target=self;bar.subject.action=#selector(chooseDrawingSubject)
        bar.reference.target=self;bar.reference.action=#selector(chooseReference(_:))
        bar.style.target=self;bar.style.action=#selector(chooseStyle(_:))
        bar.paint.target=self;bar.paint.action=#selector(choosePaint(_:))
        bar.tint.target=self;bar.tint.action=#selector(chooseTint(_:))
        bar.opacity.target=self;bar.opacity.action=#selector(chooseOpacity(_:))
        return bar
    }()
    private lazy var solidStage=GamutStage(plot:solid.view,bar:appearanceBar)
    private var outlineCache=[URL:[[NSPoint]]]()
    private(set) lazy var solid=GamutSolid()
    private var currentView:ViewMode {ViewMode(rawValue:mode.selectedSegment) ?? .gamut}
    private var proofing:Bool {currentView == .proof}
    private var proofImage:URL?
    private let measurementQueue:OperationQueue = {
        let queue=OperationQueue();queue.maxConcurrentOperationCount=1;queue.qualityOfService = .userInitiated
        return queue
    }()
    private lazy var previewCache=ProofPreviewCache(queue:measurementQueue)
    private var proofPixels:ProofPixels? {
        didSet {
            measurementQueue.cancelAllOperations()
            previewCache=ProofPreviewCache(queue:measurementQueue)
        }
    }
    /// The inspection ID prevents an older file hash from replacing the current image.
    private var imageDigest:String?,imageInspection=UUID()
    /// One pane of the Proof view: a profile and how the image is rendered through it.
    private struct ProofSide {
        var profile:CatalogProfile?
        var perceptual:Bool
        // The same starting switches a file's own proof uses.
        var compensation=false,paper=true
    }
    private var sides=[ProofSide(perceptual:false),ProofSide(perceptual:true)]
    private var adopted=[URL]()
    private var presentation=ProofPresentation()
    private enum ProofView:Int,CaseIterable {
        case original,proof,highlights
        static let labels=["Original","Print proof","Highlights"]
    }
    private var proofView=ProofView.proof,peeking=false
    private var resumeComparison:Bool {presentation.resumesComparison ?? false}
    private weak var viewPicker:NSSegmentedControl?
    private weak var sidePicker:NSSegmentedControl?
    private var pointer:(point:NSPoint,side:Int)?
    var showingHighlights:Bool { proofView == .highlights }
    var highlightSide:Int { presentation.selectedSide==1 ? 1:0 }
    private var orderedSides:[Int] {presentation.swapped ? [1,0]:[0,1]}
    var visibleProofSides:[Int] {
        presentation.layout == .single || (showingHighlights && presentation.layout == .overlay) ? [highlightSide]:orderedSides
    }
    private var stage:ProofStage?
    /// One zoom control under each pane. While the panes are locked together every control shows the same figure.
    private var zoomControls=[(slider:NSSlider,percent:NSTextField)]()
    /// What the proofed image measures through the two panes' profiles.
    struct ProofFigures {
        /// Every pixel in CIELAB as the image holds it and as each pane prints it, in ColorSync's scaling.
        var original:[Float],prints:[[Float]]
        /// Per pane, ΔE*ab between the original pixel and its colorimetric round trip.
        var distances:[[Float]]
        /// ΔE*ab between the two panes' prints, across the image.
        var mean:Double,most:Double,largest:Double
        /// Per pane, the fraction of pixels whose round-trip error exceeds the threshold.
        func outside(_ tolerance:Float)->[Double] {distances.map{Double($0.filter{$0>tolerance}.count)/Double(max(1,$0.count))}}
        static func percentile95(_ sorted:[Float])->Double {
            guard !sorted.isEmpty else{return 0}
            return Double(sorted[Int(ceil(0.95*Double(sorted.count)))-1])
        }
        /// One pixel as CIELAB from a result of `ProofPixels.lab`. ColorSync's generic Lab puts neutral at one half,
        /// which is 127.5 on this scale, not 128.
        static func lab(_ values:[Float],_ pixel:Int)->Lab {ProofPixels.labValue(values,pixel)}
    }
    /// The advanced transform-error overlay uses this ΔE*ab threshold.
    private(set) var gamutTolerance:Float=3
    private var gradedWarning=false
    /// The pointer's color under the proof: a fixed line, so nothing moves as it fills and empties.
    private let readout=NSTextField(labelWithString:ProfileBrowser.readoutHint(.pan))
    private var proofSize=(width:0,height:0)
    static func readoutHint(_ tool:ProofTool)->String {
        "The readout shows the color under the pointer. "+tool.instruction
    }
    static func readoutLine(image:Lab,a:Lab,b:Lab)->String {
        "Image  "+compact(image)+"   ·   A  "+compact(a)+"   ·   B  "+compact(b)+String(format:"   ·   A–B  %.1f ΔE*ab",((a.l-b.l)*(a.l-b.l)+(a.a-b.a)*(a.a-b.a)+(a.b-b.b)*(a.b-b.b)).squareRoot())
    }
    /// Shows the color at a point of the picture, each axis from 0 to 1, or the hint when the pointer has left it.
    func point(at place:NSPoint?,side:Int?=nil){
        let index=side ?? highlightSide
        pointer=place.map{($0,index)}
        if showingHighlights,!peeking,place != nil,let status=highlightStatus(at:index) {
            readout.stringValue=status;readout.textColor = .secondaryLabelColor;return
        }
        if showingHighlights,!peeking,let place,let map=highlightMap(at:index),proofSize.width>0 {
            let x=min(proofSize.width-1,max(0,Int(place.x*Double(proofSize.width))))
            let y=min(proofSize.height-1,max(0,Int(place.y*Double(proofSize.height))))
            let pixel=y*proofSize.width+x
            if map.shifts.indices.contains(pixel) {
                let gamut=map.outside.map{$0[pixel] == 0 ? "Inside profile gamut":"Outside profile gamut"} ?? "Gamut check unavailable"
                let prefix=presentation.layout == .single ? "Preview":"Preview "+(index==0 ? "A":"B")
                readout.stringValue=prefix+"   ·   "+highlightControls.bandDescription(map.shifts[pixel])+"   ·   "+gamut
                readout.textColor = .secondaryLabelColor;return
            }
        }
        guard let place,proofSize.width>0 else{readout.stringValue=Self.readoutHint(proofTool);readout.textColor = .tertiaryLabelColor;return}
        let x=min(proofSize.width-1,max(0,Int(place.x*Double(proofSize.width)))),y=min(proofSize.height-1,max(0,Int(place.y*Double(proofSize.height))))
        let pixel=y*proofSize.width+x
        if presentation.layout == .single {
            if let key=choice(for:index),let profile=sides[index].profile,let output=icc(profile),
               let sample=try? previewCache.sample(pixel,source:pixels(),icc:output,choice:key) {
                readout.stringValue="Image  "+Self.compact(sample.original)+"   ·   Print preview  "+Self.compact(sample.print)
            }else{readout.stringValue="Preview sample unavailable"}
        }else if let figures=proofFigures(){
            readout.stringValue=Self.readoutLine(image:ProofFigures.lab(figures.original,pixel),a:ProofFigures.lab(figures.prints[0],pixel),b:ProofFigures.lab(figures.prints[1],pixel))
        }else{readout.stringValue="Preview sample unavailable"}
        readout.textColor = .secondaryLabelColor
    }
    private var figuresCache:(key:String,value:ProofFigures)?
    private var gamutWarning=false,warningColor=NSColor.magenta
    let highlightControls=ProofHighlightInspector()
    /// Proof commands for the window toolbar; each is enabled only while it applies.
    /// Shown only in the Proof view, on the canvas.
    private(set) lazy var chooseImage=WorkButton("Choose Image…"){[weak self] in self?.pickImage()}
    private(set) lazy var swapSides=WorkButton("Swap A and B"){[weak self] in
        guard let self else{return}
        self.swapProofSides();self.redraw();self.selectionChanged?()
    }
    private func swapProofSides(){
        if let session,session.key==sessionKey,let pair=session.keeper.work.record.proofPair {
            let turned=aligned(pair).mirrored
            session.keeper.work.record.proofPair=turned
            session.keeper.work.record.a=turned.a.file;session.keeper.work.record.b=turned.b.file
        }
        sides.swapAt(0,1)
        presentation.selectedSide=1-highlightSide
        // Each profile takes its own zoom and position with it.
        if var framing=presentation.framing {swap(&framing.a,&framing.b);framing.lastB.toggle();presentation.framing=framing}
    }
    /// A/B order belongs to the comparison even when the catalog lists its subjects in another order.
    var selected:[CatalogProfile] {
        let rows=table.selectedRowIndexes.filter{profiles.indices.contains($0)}.map{profiles[$0]}
        let order=Dictionary(selectionOrder.enumerated().map{($0.element,$0.offset)},uniquingKeysWith:min)
        return rows.sorted{(order[$0.url] ?? Int.max)<(order[$1.url] ?? Int.max)}
    }

    override init(){
        super.init()
        for event in [NSWindow.didChangeScreenNotification,NSWindow.didChangeBackingPropertiesNotification] {
            NotificationCenter.default.addObserver(self,selector:#selector(displayEnvironmentChanged(_:)),name:event,object:nil)
        }
        // One column, with each profile's source under its name: the pane is too narrow for two columns of full names.
        table.addTableColumn(NSTableColumn(identifier:.init("name")));table.headerView=nil
        table.allowsMultipleSelection=true;table.rowHeight=40;table.usesAutomaticRowHeights=true
        table.delegate=self;table.dataSource=self
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.setAccessibilityLabel("Profiles")
        table.actionsForRow={[weak self] row in
            guard let self,self.profiles.indices.contains(row) else{return []}
            let url=self.profiles[row].url
            let urls=self.table.selectedRowIndexes.contains(row) ? self.selected.map(\.url):[url]
            return [RowCommand(urls.count>1 ? "Compare Gamuts":"Inspect Gamut"){[weak self] in _=self?.inspect(urls,view:.gamut)},
                    RowCommand("Show in Finder"){NSWorkspace.shared.activateFileViewerSelecting(urls)}]
        }
        table.backgroundColor=WorkspacePalette.light(WorkspacePalette.pane,otherwise:table.backgroundColor)
        WorkspacePalette.shadePane(list)
        let rows=NSScrollView();rows.documentView=table;rows.hasVerticalScroller=true;rows.autohidesScrollers=true;rows.drawsBackground=false
        // The list lives in a pane the user can resize, so its columns are refitted whenever its width changes.
        rows.contentView.postsFrameChangedNotifications=true
        NotificationCenter.default.addObserver(forName:NSView.frameDidChangeNotification,object:rows.contentView,queue:.main){[weak self] _ in MainActor.assumeIsolated{self?.table.sizeToFit()}}
        // An image saved over in another app is read again on coming back, before anything shows or measures the old one.
        NotificationCenter.default.addObserver(forName:NSApplication.didBecomeActiveNotification,object:nil,queue:.main){[weak self] _ in MainActor.assumeIsolated{self?.reloadChangedImage()}}
        search.placeholderString="Search profiles";search.target=self;search.action=#selector(filter);search.sendsSearchStringImmediately=true
        search.setAccessibilityLabel("Search profiles")
        for child in [search,rows] as [NSView] {child.translatesAutoresizingMaskIntoConstraints=false;list.addSubview(child)}
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo:list.safeAreaLayoutGuide.topAnchor,constant:10),search.leadingAnchor.constraint(equalTo:list.leadingAnchor,constant:12),search.trailingAnchor.constraint(equalTo:list.trailingAnchor,constant:-12),
            rows.topAnchor.constraint(equalTo:search.bottomAnchor,constant:8),rows.leadingAnchor.constraint(equalTo:list.leadingAnchor),
            rows.trailingAnchor.constraint(equalTo:list.trailingAnchor),rows.bottomAnchor.constraint(equalTo:list.bottomAnchor)])
        mode.selectedSegment=ViewMode.gamut.rawValue;mode.target=self;mode.action=#selector(switchView);mode.setAccessibilityLabel("Inspect view")
        subjects.orientation = .horizontal;subjects.spacing=14
        let bar=header
        result.textColor = .secondaryLabelColor;result.lineBreakMode = .byTruncatingTail
        // A long line must shorten itself, not push the pane and the window wider.
        result.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let divider=NSBox();divider.boxType = .separator
        let pane=view
        for child in [bar,canvas,divider,result] as [NSView] {child.translatesAutoresizingMaskIntoConstraints=false;pane.addSubview(child)}
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo:pane.safeAreaLayoutGuide.topAnchor,constant:12),bar.leadingAnchor.constraint(equalTo:pane.leadingAnchor,constant:16),bar.trailingAnchor.constraint(equalTo:pane.trailingAnchor,constant:-16),
            canvas.topAnchor.constraint(equalTo:bar.bottomAnchor,constant:10),canvas.leadingAnchor.constraint(equalTo:pane.leadingAnchor),canvas.trailingAnchor.constraint(equalTo:pane.trailingAnchor),
            divider.topAnchor.constraint(equalTo:canvas.bottomAnchor),divider.leadingAnchor.constraint(equalTo:pane.leadingAnchor),divider.trailingAnchor.constraint(equalTo:pane.trailingAnchor),
            result.topAnchor.constraint(equalTo:divider.bottomAnchor,constant:8),result.leadingAnchor.constraint(equalTo:pane.leadingAnchor,constant:16),
            result.trailingAnchor.constraint(lessThanOrEqualTo:pane.trailingAnchor,constant:-16),result.bottomAnchor.constraint(equalTo:pane.bottomAnchor,constant:-10)])
        activity.install(over:canvas)
        redraw()
    }
    func forgetFiles(_ urls:Set<URL>){
        for url in urls {gamuts[url]=nil;meshes[url]=nil;outlineCache[url]=nil;iccs[url]=nil;measured[url]=nil;looks[url]=nil}
        for i in sides.indices where sides[i].profile.map({urls.contains($0.url.standardizedFileURL)})==true {sides[i].profile=nil}
        func affected(_ keeper:WorkInspector?)->Bool {
            keeper?.work.urls.values.contains{urls.contains($0.standardizedFileURL)}==true
        }
        if affected(checker?.keeper) {checker?.keeper.finish();checker=nil;readingsShown=nil}
        if affected(session?.keeper) {session?.keeper.finish();session=nil}
        if let proofImage,urls.contains(proofImage.standardizedFileURL){resetProofImage()}
    }
    /// Shows the app's own profiles at once and reads the installed folders again on every call, so a profile
    /// installed or removed outside the app is listed or dropped; the list is redrawn only when the folders changed.
    func show(_ own:[CatalogProfile],folders:[(label:String,url:URL)]=ProfileCatalog.colorSyncFolders){
        let startScan = !scanning && !folders.isEmpty
        if startScan {scanning=true}
        local=own;merge();reloadChangedImage()
        // With no folders there is nothing to scan, and so no second listing to redraw for.
        guard startScan else{return}
        DispatchQueue.global(qos:.userInitiated).async {[weak self] in
            let found=ProfileCatalog.scan(folders)
            DispatchQueue.main.async {[weak self] in
                guard let self else{return}
                scanning=false
                guard found != installed else{redraw();return}
                installed=found;merge()
            }
        }
    }
    /// Selects these profiles and shows them in one of the Inspect views; false if none of them is in the list.
    /// Any search is cleared first, so a profile it was hiding can be found.
    @discardableResult func inspect(_ urls:[URL],view:ViewMode)->Bool {
        if let window=self.view.window,Set(urls.map(\.standardizedFileURL)) != Set(selected.map{$0.url.standardizedFileURL}),
           !approveDiscard(in:window,then:{[weak self] in self?.inspect(urls,view:view)}) {return false}
        search.stringValue="";appliedSearch="";merge()
        // Each address selects its own row; only a file with no row of its own is found by its contents, at the
        // first row holding them. One file can be spelled two ways, so addresses are compared in their standard form.
        let orderedRows=urls.map(\.standardizedFileURL).compactMap{url in profiles.firstIndex{$0.url.standardizedFileURL==url}
            ?? (local+installed).first{$0.url.standardizedFileURL==url && !$0.digest.isEmpty}.flatMap{copy in let matches=profiles.indices.filter{profiles[$0].digest==copy.digest};return matches.count==1 ? matches[0]:nil}}
        let rows=IndexSet(orderedRows)
        selectionOrder=orderedRows.map{profiles[$0].url};selectingCatalogRows=true
        table.selectRowIndexes(rows,byExtendingSelection:false);selectingCatalogRows=false
        if let first=rows.first {table.scrollRowToVisible(first)}
        mode.selectedSegment=view.rawValue
        adoptSelection();redraw();reloadChangedImage();selectionChanged?()
        return !rows.isEmpty
    }
    // A search that hides a selected profile drops it from the selection, so the panes and the inspector follow.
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
        let previous=selected,kept=Set(previous.map(\.url))
        let next=ProfileCatalog.distinct(ProfileCatalog.ordered(local)+installed)
        let digests=Dictionary(next.map{($0.url,$0.digest)},uniquingKeysWith:{first,_ in first})
        for old in everything where digests[old.url] != old.digest {
            gamuts[old.url]=nil;meshes[old.url]=nil;outlineCache[old.url]=nil;iccs[old.url]=nil;measured[old.url]=nil
        }
        everything=next
        // Each pane takes the entry now listed at its address, so its menu selects it and its contents are current.
        for index in sides.indices {sides[index].profile=sides[index].profile.map{held in everything.first{$0.url==held.url} ?? held}}
        profiles=ProfileCatalog.matching(everything,search.stringValue)
        selectingCatalogRows=true
        table.reloadData()
        table.selectRowIndexes(IndexSet(profiles.indices.filter{kept.contains(profiles[$0].url)}),byExtendingSelection:false)
        selectingCatalogRows=false;adoptSelection();redraw()
        if previous != selected {selectionChanged?()}
    }
    func numberOfRows(in tableView:NSTableView)->Int {profiles.count}
    func tableView(_ tableView:NSTableView,selectionIndexesForProposedSelection proposed:IndexSet)->IndexSet{
        if selectingCatalogRows {return proposed}
        guard proposed != tableView.selectedRowIndexes,let window=view.window else{return proposed}
        let urls=proposed.compactMap{profiles.indices.contains($0) ? profiles[$0].url:nil}
        guard approveDiscard(in:window,then:{[weak self] in
            guard let self else{return}
            self.table.selectRowIndexes(IndexSet(self.profiles.indices.filter{urls.contains(self.profiles[$0].url)}),byExtendingSelection:false)
        }) else{return tableView.selectedRowIndexes}
        return proposed
    }
    func tableView(_ tableView:NSTableView,viewFor column:NSTableColumn?,row:Int)->NSView? {
        let profile=profiles[row]
        let id=NSUserInterfaceItemIdentifier("profile"),cell=(tableView.makeView(withIdentifier:id,owner:nil) as? NSTableCellView) ?? {
            let cell=NSTableCellView(),name=NSTextField(wrappingLabelWithString:""),source=NSTextField(labelWithString:"")
            name.font = .preferredFont(forTextStyle:.body)
            source.font = .preferredFont(forTextStyle:.footnote);source.textColor = .secondaryLabelColor;source.lineBreakMode = .byTruncatingTail
            let lines=workStack([name,source],vertical:true);lines.spacing=1;lines.translatesAutoresizingMaskIntoConstraints=false
            for line in [name,source] {line.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)}
            cell.identifier=id;cell.textField=name;cell.addSubview(lines)
            NSLayoutConstraint.activate([lines.leadingAnchor.constraint(equalTo:cell.leadingAnchor,constant:4),lines.trailingAnchor.constraint(equalTo:cell.trailingAnchor,constant:-4),
                name.widthAnchor.constraint(equalTo:lines.widthAnchor),source.widthAnchor.constraint(equalTo:lines.widthAnchor),
                lines.topAnchor.constraint(equalTo:cell.topAnchor,constant:4),lines.bottomAnchor.constraint(equalTo:cell.bottomAnchor,constant:-4)])
            return cell
        }()
        cell.textField?.stringValue=profile.name
        ((cell.subviews.first as? NSStackView)?.arrangedSubviews.last as? NSTextField)?.stringValue=Self.sourceLabel(profile)
        cell.toolTip=profile.name+"\n"+profile.facts+"\n"+profile.url.path
        return cell
    }
    static func sourceLabel(_ profile:CatalogProfile)->String {
        switch profile.source {
        case .project:return profile.origin
        case .imported:return "Imported"
        case .colorSync:return "ColorSync · "+profile.origin
        }
    }
    func tableViewSelectionDidChange(_ notification:Notification){
        guard !selectingCatalogRows else{return}
        adoptSelection();redraw();selectionChanged?()
    }

    private func gamut(_ profile:CatalogProfile)->GamutSamples? {
        if let known=gamuts[profile.url]{return known}
        guard let icc=try? WorkICC(profile.url),let samples=try? GamutSamples(icc) else{return nil}
        gamuts[profile.url]=samples;return samples
    }
    private func mesh(_ profile:CatalogProfile,_ samples:GamutSamples)->GamutMesh? {
        if let known=meshes[profile.url]{return known}
        let built=GamutMesh(samples);meshes[profile.url]=built;return built
    }
    var displayColorSpace:(NSWindow?)->NSColorSpace = {($0?.screen ?? NSScreen.main)?.colorSpace ?? .sRGB}
    var screenSpace:NSColorSpace {displayColorSpace(view.window)}
    /// The reference space's samples, with the key its outlines and solid are cached under.
    private func referenceSamples()->(key:URL,samples:GamutSamples)? {
        guard let reference else{return nil}
        let file=Self.references[reference].1
        if file.isEmpty {
            guard let data=screenSpace.iccProfileData,let icc=try? WorkICC(data:data,fallbackName:"Display") else{return nil}
            // Keyed by the profile's contents, so moving to another screen measures that screen.
            let key=URL(fileURLWithPath:"/display/"+icc.digest)
            if gamuts[key]==nil {gamuts[key]=try? GamutSamples(icc)}
            return gamuts[key].map{(key,$0)}
        }
        let key=URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/"+file)
        if gamuts[key]==nil {gamuts[key]=(try? WorkICC(key)).flatMap{try? GamutSamples($0)}}
        return gamuts[key].map{(key,$0)}
    }
    private func referenceMesh()->GamutMesh? {
        guard let found=referenceSamples() else{return nil}
        if let known=meshes[found.key]{return known}
        let built=GamutMesh(found.samples);meshes[found.key]=built;return built
    }
    private func outlines(_ key:URL,_ samples:GamutSamples)->[[NSPoint]] {
        if let known=outlineCache[key]{return known}
        let built=GamutCoverage.outlines(samples);outlineCache[key]=built;return built
    }
    /// A gamut's size, and against the reference space how much of that space it covers and how much of it lies outside.
    private func coverage(_ profile:CatalogProfile)->(volume:Double,covered:Double?,outside:Double?)? {
        guard let samples=gamut(profile) else{return nil}
        let own=outlines(profile.url,samples),volume=GamutCoverage.volume(own)
        guard let found=referenceSamples(),volume>0 else{return (volume,nil,nil)}
        let frame=outlines(found.key,found.samples),whole=GamutCoverage.volume(frame),shared=GamutCoverage.shared(own,frame)
        return (volume,whole>0 ? shared/whole:nil,1-shared/volume)
    }
    private var referenceName:String? {reference.map{Self.references[$0].0}}
    /// The line under the canvas for the 3D view, with the key to the difference colors while they are in use.
    private func solidLine(_ chosen:[CatalogProfile])->String {
        var line=Self.summary(chosen)
        if solid.count==0 {return line+" · No 3D volume to draw"}
        let difference=drawnProfiles.filter{looks[$0.url]?.paint == .difference}
        let key="Orange falls short · Blue exceeds"
        if let referenceName,solid.count>drawnProfiles.count {
            if !difference.isEmpty {return key+" · Compared with "+referenceName}
            line+=" · Reference: "+referenceName
        }else if comparesPair,let first=difference.first {
            if difference.count==2 {return key+" · Each profile against the other"}
            return key+(first.url==drawnProfiles[0].url ? " · A against B":" · B against A")
        }
        return line+" · Drag to orbit"
    }
    @objc private func switchView(){redraw();selectionChanged?();reloadChangedImage()}
    @objc private func redraw(){
        let chosen=selected
        var pending:String?
        defer{header.invalidateIntrinsicContentSize();header.needsLayout=true;activity.show(pending)}
        header.showsPair=currentView == .solid
        if currentView == .solid {updateGamutPair(chosen)}
        for old in subjects.arrangedSubviews {subjects.removeArrangedSubview(old);old.removeFromSuperview()}
        for child in canvas.subviews where child !== activity {
            if let stage=child as? GamutStage {
                if currentView == .solid && !chosen.isEmpty {continue}
                stage.bar.tint.deactivate()
            }
            child.removeFromSuperview()
        }
        plot=nil;stage=nil;zoomControls=[];readingsShown=nil;mode.isEnabled = !chosen.isEmpty
        if proofing,!chosen.isEmpty {
            do{place(try proof(),filling:true)}
            catch{stage=nil;place(Self.message(error.localizedDescription),filling:false);result.stringValue=Self.summary(chosen)}
            return
        }
        if currentView == .readings,!chosen.isEmpty {
            let checked=Array(chosen.prefix(2))
            for (index,profile) in checked.enumerated() {
                let name=NSTextField(labelWithString:(index==0 ? "A · ":"B · ")+profile.name);name.lineBreakMode = .byTruncatingMiddle
                name.toolTip=name.stringValue
                name.setContentCompressionResistancePriority(.defaultLow,for:.horizontal);subjects.addArrangedSubview(name)
            }
            // Only the names share out the bar's width; the menu and its explanation keep their own size.
            evenNames();subjects.addArrangedSubview(readingsMenu);subjects.addArrangedSubview(profilesInfo(.readings))
            let shown=readings(checked,pending:&pending)
            if let content=shown.view {place(content,filling:shown.fills)}
            result.stringValue=shown.line+(chosen.count>2 ? " · Checking the first two of \(chosen.count) selected":"")
            return
        }
        let drawable=chosen.compactMap{profile in gamut(profile).map{(profile,$0)}}
        let solids=currentView == .solid ? drawable.compactMap{item in mesh(item.0,item.1).map{(item.0,$0,item.1)}}:[]
        let legend=currentView == .solid ? []:drawable.map(\.0)
        for (index,profile) in legend.enumerated() {
            let dot=NSImageView(image:NSImage(systemSymbolName:"circle.fill",accessibilityDescription:nil) ?? NSImage())
            dot.contentTintColor=WorkPlot.color(index);dot.symbolConfiguration = .init(pointSize:8,weight:.regular)
            let name=NSTextField(labelWithString:legend.count==1 ? profile.name:WorkPlot.letter(index)+" · "+profile.name);name.lineBreakMode = .byTruncatingTail;name.toolTip=name.stringValue
            name.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            let chip=NSStackView(views:[dot,name]);chip.spacing=5;subjects.addArrangedSubview(chip)
        }
        let content:NSView
        if chosen.isEmpty,profiles.isEmpty,scanning {
            pending="Looking for installed profiles…";result.stringValue="";return
        }else if drawable.isEmpty {
            let empty=profiles.isEmpty ? (search.stringValue.isEmpty ? "No profiles found. Import an ICC profile to inspect it.":"No profiles match your search."):"Select a profile to inspect it. Select several to compare them."
            content=Self.message(chosen.isEmpty ? empty:"This profile has no gamut the app can draw.")
        }else if currentView == .solid {
            do{
                // The reference space is one more solid, after the profiles'.
                let frame=referenceMesh().map{[$0]} ?? []
                drawnProfiles=solids.map(\.0)
                let slots=drawnProfiles.map{profile in chosen.firstIndex{$0.url==profile.url} ?? 0}
                let appearances=zip(drawnProfiles,slots).map{look(for:$0.url,at:$1)}
                // Compute surface distances only for a profile currently drawn in Difference.
                let distances:[[Double]?]=solids.indices.map{index in
                    guard appearances[index].paint == .difference else{return nil}
                    let item=solids[index],edge:[[NSPoint]]
                    if let target=referenceSamples(),!frame.isEmpty {edge=outlines(target.key,target.samples)}
                    else if comparesPair {let peer=solids[1-index];edge=outlines(peer.0.url,peer.2)}
                    else{return nil}
                    return GamutCoverage.difference(item.1.points,of:outlines(item.0.url,item.2),against:edge)
                }
                try solid.show(solids.map(\.1)+frame,colors:slots.map(WorkPlot.color)+frame.map{_ in Self.referenceGrey},
                               looks:appearances+frame.map{_ in referenceLook},screen:screenSpace,excess:distances)
                configureDrawingSubjects(referenceDrawn:!frame.isEmpty)
                content=solidStage
            }catch{content=Self.message(error.localizedDescription)}
        }else{
            let drawing=WorkPlot(drawable.map(\.1),names:drawable.map(\.0.name),l:lightness)
            plot=drawing;content=drawing
        }
        if !(content is GamutStage),let previous=canvas.subviews.first(where:{$0 is GamutStage}) {
            appearanceBar.tint.deactivate();previous.removeFromSuperview()
        }
        evenNames()
        if content.superview !== canvas {place(content,filling:!drawable.isEmpty)}
        if currentView == .gamut {
            let skipped=chosen.filter{profile in !legend.contains{$0.url==profile.url}}
            let shown=Self.summary(legend)
            result.stringValue=[shown,skipped.isEmpty ? "":"No drawable gamut: "+skipped.map(\.name).joined(separator:", ")].filter{!$0.isEmpty}.joined(separator:" · ")
        }else{result.stringValue=content is GamutStage ? solidLine(chosen):Self.summary(chosen)}
    }
    /// When the subject bar is short of room, every name gives up the same share instead of the first one vanishing.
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
    /// A drawing fills the canvas; a message sits in its middle.
    private func place(_ content:NSView,filling:Bool){
        content.translatesAutoresizingMaskIntoConstraints=false;canvas.addSubview(content,positioned:.below,relativeTo:activity)
        if filling {
            NSLayoutConstraint.activate([content.topAnchor.constraint(equalTo:canvas.topAnchor),content.bottomAnchor.constraint(equalTo:canvas.bottomAnchor),
                content.leadingAnchor.constraint(equalTo:canvas.leadingAnchor),content.trailingAnchor.constraint(equalTo:canvas.trailingAnchor)])
        }else{
            NSLayoutConstraint.activate([content.centerXAnchor.constraint(equalTo:canvas.centerXAnchor),content.centerYAnchor.constraint(equalTo:canvas.centerYAnchor)])
        }
    }

    private static let referenceImage=FileManager.default.temporaryDirectory.appendingPathComponent("Lightpress Printer Profiler Reference ramps.tif")
    private func pixels()throws->ProofPixels {
        if let proofPixels{return proofPixels}
        if proofImage==nil,!FileManager.default.fileExists(atPath:Self.referenceImage.path){try ProofPixels.reference(at:Self.referenceImage)}
        let loaded=try ProofPixels(proofImage ?? Self.referenceImage,crop:crop);proofPixels=loaded;return loaded
    }
    private func reloadChangedImage(){
        guard proofing,let image=proofImage else{return}
        let inspection=UUID();imageInspection=inspection
        DispatchQueue.global(qos:.utility).async { [weak self] in
            let digest=try? OpenWork.stream(image).digest
            DispatchQueue.main.async {
                guard let self,self.imageInspection==inspection,self.proofImage==image,let digest else{return}
                self.refreshArtwork(digest)
            }
        }
    }
    private func refreshArtwork(_ digest:String){
        guard imageDigest != digest else{return}
        let whole=wholeCache?.area,wasKnown=imageDigest != nil
        let resized=whole.map{(try? OriginalProofImage(imageURL))?.full != $0} ?? false
        imageDigest=digest;figuresCache=nil;wholeCache=nil;proofPixels=nil
        if resized {crop=nil;pins=[];marks=[];presentation.framing=nil}
        if proofing {
            redraw();selectionChanged?()
            if wasKnown || resized {result.stringValue=imageURL.lastPathComponent+" changed on disk. The proof shows it as it is now."+(resized ? " Its size changed, so the crop, pins and marks were cleared.":"")}
        }
    }
    // MARK: Readings
    /// Makes the keeper of a readings check for these profiles; the workspace supplies it, since a project's
    /// revision is checked with what the project knows about its readings.
    var readingsSession:(([CatalogProfile])throws->WorkInspector)?
    /// Names what a check of these profiles starts from, such as a project's chosen readings; a check made under
    /// another basis is set aside and made again.
    var readingsBasis:(([CatalogProfile])->String)?
    private var checker:(profiles:[CatalogProfile],measurements:String,keeper:WorkInspector)?
    private var lookup:(id:UUID,result:Result<ReadingsCheck?,Error>?)?
    var checkingReadings:Bool {lookup != nil && lookup?.result==nil}
    static let readingsCommands=["Choose Readings…","Interpret Columns…","Record Source for A…","Record Source for B…","Save Check to Library…"]
    private(set) lazy var readingsMenu:NSPopUpButton={
        let menu=NSPopUpButton(frame:.zero,pullsDown:true);menu.addItem(withTitle:"Readings");menu.autoenablesItems=false
        for (index,title) in Self.readingsCommands.enumerated() {
            let item=menu.menu?.addItem(withTitle:title,action:#selector(runReadingsCommand(_:)),keyEquivalent:"");item?.target=self;item?.tag=index
        }
        menu.controlSize = .small;menu.font = .systemFont(ofSize:NSFont.smallSystemFontSize);menu.setAccessibilityLabel("Readings commands")
        return menu
    }()
    private var handedChecker:WorkInspector?
    /// Checks these profiles against the readings a record already holds, keeping what the record knows about them.
    /// False if none of the profiles is listed.
    @discardableResult func check(_ urls:[URL],with keeper:WorkInspector)->Bool {
        handedChecker=keeper;defer{handedChecker=nil}
        return inspect(urls,view:.readings)
    }
    private func readingsKeeper(_ chosen:[CatalogProfile])throws->WorkInspector {
        let measurements=readingsBasis?(chosen) ?? ""
        if handedChecker==nil,let checker,checker.profiles==chosen,checker.measurements==measurements {return checker.keeper}
        guard let make=readingsSession else{throw WorkError("Readings cannot be checked here.")}
        let made=try handedChecker ?? make(chosen)
        lookup=nil
        made.changed={[weak self,weak made] in
            guard let self,let made,self.checker?.keeper===made else{return}
            self.lookup=nil;if self.currentView == .readings {self.redraw();self.selectionChanged?()}
        }
        checker?.keeper.finish();checker=(chosen,measurements,made);return made
    }
    /// The check now on show, for the inspector and the commands.
    private(set) var readingsShown:(keeper:WorkInspector,files:[WorkFile],check:ReadingsCheck?)?
    private var readingsStatus="No readings chosen."
    /// The Readings view: each profile's accuracy against the chosen readings, then every patch, worst first.
    private func readings(_ chosen:[CatalogProfile],pending:inout String?)->(view:NSView?,fills:Bool,line:String) {
        readingsShown=nil;readingsStatus="No readings chosen."
        func offer(_ commands:Set<Int>){for item in readingsMenu.itemArray.dropFirst() {item.isEnabled=commands.contains(item.tag)}}
        offer([0])
        func prompt(_ text:String)->(NSView,Bool,String) {
            let choose=WorkButton("Choose Readings…"){[weak self] in self?.chooseReadings()}
            let stack=workStack([Self.message(text),choose],vertical:true);stack.alignment = .centerX;stack.spacing=12
            return (stack,false,Self.summary(chosen))
        }
        do{
            let keeper=try readingsKeeper(chosen),record=keeper.work.record
            // A handed-over record may hold its profiles at other addresses and in the other order, so each is matched by its contents.
            let known=[keeper.file(record.a),keeper.file(record.b)].compactMap{$0}
            let files=chosen.compactMap{entry -> WorkFile? in
                if let occurrence=entry.occurrence,let identified=known.first(where:{$0.id==occurrence}) {return identified}
                if let exact=known.first(where:{(try? keeper.work.url($0).standardizedFileURL)==entry.url.standardizedFileURL}) {return exact}
                let matches=known.filter{(try? keeper.profile($0).digest)==entry.digest}
                return matches.count==1 ? matches[0]:nil
            }
            guard files.count==chosen.count else{throw WorkError("These profiles could not be opened for a check.")}
            guard let readings=try keeper.chosenReadings() else{return prompt("Choose the readings to check "+(chosen.count==1 ? "this profile":"these profiles")+" against.")}
            readingsShown=(keeper,files,nil)
            if lookup==nil {
                let id=UUID(),snapshot=keeper.work,iccs=try files.map(keeper.profile),association=keeper.match(readings.file,readings.table)
                lookup=(id,nil)
                DispatchQueue.global(qos:.userInitiated).async {[weak self] in
                    let result=Result{try WorkInspector.readingsCheck(snapshot,files:files,profiles:iccs,readings:readings,association:association)}
                    DispatchQueue.main.async {
                        guard let self,self.lookup?.id==id else{return}
                        self.lookup=(id,result);if self.currentView == .readings {self.redraw();self.selectionChanged?()}
                    }
                }
            }
            guard let ready=lookup?.result else{
                readingsStatus="Calculating the comparison…"
                pending="Checking “"+readings.file.name+"” against "+(chosen.count==1 ? "the selected profile…":"the selected profiles…")
                return (nil,false,Self.summary(chosen))
            }
            let check=try ready.get()
            readingsShown=(keeper,files,check)
            guard let check else{
                readingsStatus="Interpret the device and measurement columns to calculate this comparison."
                offer([0,1])
                let interpret=WorkButton("Interpret Columns…"){[weak self] in self?.runReadings(1)}
                let stack=workStack([Self.message(readings.file.name+" has no standard columns. Say which hold the device values and the measurements."),interpret],vertical:true)
                stack.alignment = .centerX;stack.spacing=12
                return (stack,false,readings.file.name)
            }
            // Readings in a standard layout need no interpreting; any others can be interpreted again.
            // A check against a stand-in's readings is not kept, so it cannot be saved.
            offer(Set([0,2]+(readings.table.simulated ? []:[4])+(files.count>1 ? [3]:[])+(ColumnMap.standard(readings.table)==nil ? [1]:[])))
            let figures=NSStackView(views:(check.lines.joined()+check.notes.map{ReadingsCheck.Line(text:$0,headline:false)}).map{line in
                let text=NSTextField(wrappingLabelWithString:line.text);text.isSelectable=true
                text.font = .preferredFont(forTextStyle:line.headline ? .body:.footnote);text.textColor=line.headline ? .labelColor:.secondaryLabelColor
                return text
            })
            figures.orientation = .vertical;figures.alignment = .leading;figures.spacing=4;figures.edgeInsets = .init(top:4,left:16,bottom:10,right:16)
            // The selected patch is spelled out under the canvas, where a narrow column cannot cut it short.
            let grid=WorkGrid(check.fields,check.rows,title:"Patch measurements",swatches:check.swatches){[weak self] row in
                guard check.rows.indices.contains(row) else{return}
                self?.result.stringValue=zip(check.fields,check.rows[row]).filter{!$0.0.contains("printer values") && !$0.0.contains("evidence")}.map{$0+"  "+$1}.joined(separator:"   ·   ")
            }
            let whole=NSStackView(views:[figures,grid]);whole.orientation = .vertical;whole.alignment = .leading;whole.spacing=0
            for part in [figures,grid] as [NSView] {part.widthAnchor.constraint(equalTo:whole.widthAnchor).isActive=true}
            figures.setContentHuggingPriority(.required,for:.vertical)
            return (whole,true,check.source)
        }catch{readingsStatus=error.localizedDescription;return (Self.message(readingsStatus),false,Self.summary(chosen))}
    }
    private func chooseReadings(){runReadings(0)}
    @objc private func runReadingsCommand(_ sender:NSMenuItem){runReadings(sender.tag)}
    private func runReadings(_ command:Int){
        do{
            let keeper=try readingsKeeper(Array(selected.prefix(2)))
            switch command {
            case 0:keeper.chooseReadings()
            case 1:if let readings=try keeper.chosenReadings() {keeper.mapDialog(readings.file,readings.table,index:readings.index)}
            case 2,3:
                if let shown=readingsShown,let check=shown.check,shown.files.indices.contains(command-2) {keeper.identifyEvidence(for:shown.files[command-2],reading:check.evidence,index:check.index)}
            default:try keeper.saveCheck()
            }
        }catch{if let window=view.window {NSAlert(error:error).beginSheetModal(for:window)}}
    }
    // MARK: The proof as a record
    /// Makes the keeper of a proof's record for these ICC files; the workspace supplies it. The keeper owns what a
    /// proof needs beyond a picture: its crop sheet, transition inspection, print record, export and saving.
    var proofSession:(([URL])throws->WorkInspector)?
    private var session:(key:String,keeper:WorkInspector)?
    /// Part of the original to proof, or nil for all of it, and the colors pinned in it, in the original's pixels.
    private(set) var crop:ProofCrop?,pins=[ProofPoint]()
    private(set) var marks=[ProofMark]()
    private var proofTool=ProofTool.pan
    private lazy var proofTools:NSSegmentedControl={
        let tools=NSSegmentedControl(labels:ProofTool.allCases.map(\.rawValue),trackingMode:.selectOne,target:self,action:#selector(chooseProofTool(_:)))
        tools.selectedSegment=0;tools.controlSize = .small;tools.font = .systemFont(ofSize:NSFont.smallSystemFontSize);tools.setAccessibilityLabel("Proof tool")
        tools.toolTip="“Pan” moves the view. “Point” pins the color of one pixel. “Line” and “Area” sample across the marked region. “Add Line or Rectangle…” accepts pixel coordinates."
        return tools
    }()
    /// How many places each kind of mark is sampled at; only the chosen kind's count is shown.
    private lazy var markCounts:[CountField]=ProofMark.Kind.allCases.map{kind in
        let name=kind == .line ? "Samples along a line":"Samples per side of an area"
        let count=CountField(kind.usual,min:kind.counts.lowerBound,max:kind.counts.upperBound,label:name)
        let caption=label(kind == .line ? "Samples":"Per side",11,.regular);caption.textColor = .secondaryLabelColor
        for case let control as NSControl in count.arrangedSubviews {control.controlSize = .small;control.font = .systemFont(ofSize:NSFont.smallSystemFontSize)}
        count.insertArrangedSubview(caption,at:0);count.toolTip=name;count.isHidden=true
        return count
    }
    @objc private func chooseProofTool(_ sender:NSSegmentedControl){
        let tools=ProofTool.allCases
        guard tools.indices.contains(sender.selectedSegment) else{return}
        proofTool=tools[sender.selectedSegment]
        for (kind,count) in zip(ProofMark.Kind.allCases,markCounts) {count.isHidden=kind != proofTool.markKind}
        header.invalidateIntrinsicContentSize();header.needsLayout=true
        if readout.textColor == .tertiaryLabelColor {readout.stringValue=Self.readoutHint(proofTool)}
        showPins()
    }
    private var imageURL:URL {proofImage ?? Self.referenceImage}
    private var sessionKey:String? {
        guard sides.count==2,let a=sides[0].profile,let b=sides[1].profile else{return nil}
        // The same two profiles in either order are the same record, so swapping the panes keeps it; a file rewritten in place starts another.
        return ([a.url.path+" "+a.digest,b.url.path+" "+b.digest].sorted()+[imageURL.path]).joined(separator:"|")
    }
    /// The record's pair with its sides in the panes' order: mirrored only when pane A holds the contents of the record's B.
    private func aligned(_ pair:ProofPair)->ProofPair {
        guard sides.count==2,let first=sides[0].profile else{return pair}
        func settings(_ candidate:ProofPair)->Bool {
            candidate.a.intent.perceptual==sides[0].perceptual && candidate.b.intent.perceptual==sides[1].perceptual &&
            candidate.compensation==sides[0].compensation && candidate.options(forSide:1).compensation==sides[1].compensation
        }
        if pair.a.digest != pair.b.digest {return pair.b.digest==first.digest ? pair.mirrored:pair}
        return !settings(pair) && settings(pair.mirrored) ? pair.mirrored:pair
    }
    /// The whole upright original, which pins and crops are measured in.
    private func original()->ProofCrop? {
        if let wholeCache,wholeCache.url==imageURL {return wholeCache.area}
        _=try? pixels()
        guard let area=(try? OriginalProofImage(imageURL))?.full else{return nil}
        wholeCache=(imageURL,area);return area
    }
    private var wholeCache:(url:URL,area:ProofCrop)?
    /// Shows a proof a record already holds: its profiles in the panes with their settings, its image, crop, pins
    /// and layout, and the record kept for the print commands.
    func proof(_ keeper:WorkInspector)throws {
        if session?.keeper !== keeper,let window=view.window,!approveDiscard(in:window,then:{[weak self] in
            do{try self?.proof(keeper)}catch{NSAlert(error:error).beginSheetModal(for:window)}
        }){return}
        guard let pair=keeper.work.record.proofPair,let a=keeper.file(pair.a.file),let b=keeper.file(pair.b.file),let image=keeper.file(pair.image) else{throw WorkError("This record holds no proof pair.")}
        let files=try [a,b].map{try keeper.work.url($0).standardizedFileURL},picture=try keeper.work.url(image)
        inspect(files,view:.proof)
        // A profile listed under another copy of the same file is found by its contents.
        let found=zip(files,[pair.a.digest,pair.b.digest]).map{file,digest in everything.first{$0.url.standardizedFileURL==file} ?? everything.first{$0.digest==digest}}
        guard let first=found[0],let second=found[1] else{throw WorkError("The proof's profiles are not listed.")}
        sides=[ProofSide(profile:first,perceptual:pair.a.intent.perceptual,compensation:pair.aOptions.compensation,paper:pair.aOptions.simulatePaper),
               ProofSide(profile:second,perceptual:pair.b.intent.perceptual,compensation:pair.options(forSide:1).compensation,paper:pair.options(forSide:1).simulatePaper)]
        imageInspection=UUID();imageDigest=pair.imageDigest;proofImage=picture;proofPixels=nil;figuresCache=nil;wholeCache=nil
        crop=pair.crop==original() ? nil:pair.crop;proofPixels=nil
        pins=pair.points;marks=pair.marks ?? [];presentation=pair.presentation
        peeking=false;proofView = .proof;gamutWarning=false
        if let key=sessionKey {
            keeper.changed={[weak self,weak keeper] in if let keeper {self?.follow(keeper)}}
            if session?.keeper !== keeper {session?.keeper.finish()}
            session=(key,keeper)
        }
        redraw();selectionChanged?()
    }
    /// The record with this page's panes, image, crop and pins put into it, ready for one of its commands.
    func keeper()throws->WorkInspector {
        if proofImage != nil {imageInspection=UUID();refreshArtwork(try OpenWork.stream(imageURL).digest)}
        guard let make=proofSession,let key=sessionKey,let a=sides[0].profile,let b=sides[1].profile else{throw WorkError("Choose a profile for each pane.")}
        _=try pixels()
        let same=a.url==b.url
        if session?.key != key {
            let made=try make(same ? [a.url]:[a.url,b.url])
            // A record made for one profile names no side yet and opens on its file page; one handed over already does both.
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
        guard let pair=keeper.work.record.proofPair else{throw WorkError("Choose a proof pair.")}
        imageDigest=pair.imageDigest
        var next=pair
        next.a.intent=sides[0].perceptual ? .perceptual:.relative;next.b.intent=sides[1].perceptual ? .perceptual:.relative
        next.aOptions=ProofOptions(compensation:sides[0].compensation,simulatePaper:sides[0].paper)
        // B gets settings of its own only once they differ from A's, so a pair that shares them is recorded as sharing.
        let second=ProofOptions(compensation:sides[1].compensation,simulatePaper:sides[1].paper)
        if pair.bOptions != nil || second != next.aOptions {next.bOptions=second}
        if let crop {next.crop=crop} else if let whole=original() {next.crop=whole}
        next.points=pins;next.marks=marks.isEmpty ? nil:marks;next.presentation=presentation
        // Prints recorded for other settings belonged to a different experiment.
        if !Self.sameExperiment(next,pair) {next.clearPrints()}
        keeper.work.record.proofPair=next
        return keeper
    }
    static func sameExperiment(_ a:ProofPair,_ b:ProofPair)->Bool {
        a.a.intent==b.a.intent && a.b.intent==b.b.intent && a.compensation==b.compensation && a.options(forSide:1).compensation==b.options(forSide:1).compensation && a.crop==b.crop
    }
    /// Takes back what a command changed in the record: the crop, the pins, and through `recorded` the print record.
    private func follow(_ keeper:WorkInspector){
        guard session?.keeper===keeper,let pair=keeper.work.record.proofPair else{return}
        let cropped=pair.crop==original() ? nil:pair.crop
        if cropped != crop {crop=cropped;proofPixels=nil;figuresCache=nil;presentation.framing=nil}
        pins=pair.points;marks=pair.marks ?? []
        redraw();selectionChanged?()
        if !keeper.status.stringValue.isEmpty {result.stringValue=keeper.status.stringValue}
    }
    /// The record as last kept, while it still describes what the panes show.
    var recorded:ProofPair? {
        guard let session,session.key==sessionKey,let kept=session.keeper.work.record.proofPair,kept.imageDigest==imageDigest,sides.count==2 else{return nil}
        let pair=aligned(kept)
        var now=pair
        now.a.intent=sides[0].perceptual ? .perceptual:.relative;now.b.intent=sides[1].perceptual ? .perceptual:.relative
        now.compensation=sides[0].compensation;now.bOptions=ProofOptions(compensation:sides[1].compensation,simulatePaper:sides[1].paper)
        if let crop {now.crop=crop} else if let whole=original() {now.crop=whole}
        return Self.sameExperiment(now,pair) ? pair:nil
    }
    /// Pins the color at a point of the picture, each axis from 0 to 1.
    func pin(at place:NSPoint){
        guard let area=crop ?? original() else{return}
        let point=area.point(at:place)
        guard !pins.contains(point) else{return}
        pins.append(point);showPins();selectionChanged?()
    }
    /// Where each pin falls in the picture, each axis from 0 to 1.
    private func pinPlaces()->[NSPoint] {
        guard let area=crop ?? original() else{return []}
        return pins.filter(area.contains).map{NSPoint(x:(CGFloat($0.x-area.x)+0.5)/CGFloat(area.width),y:(CGFloat($0.y-area.y)+0.5)/CGFloat(area.height))}
    }
    /// Marks a line or an area between two places of the picture, each axis from 0 to 1, sampled at the chosen count.
    func mark(from start:NSPoint,to end:NSPoint){
        guard let kind=proofTool.markKind,let index=ProofMark.Kind.allCases.firstIndex(of:kind),let area=crop ?? original() else{return}
        let mark=ProofMark(kind:kind,from:area.point(at:start),to:area.point(at:end),count:markCounts[index].value)
        guard !marks.contains(mark) else{return}
        marks.append(mark);showPins();selectionChanged?()
    }
    /// Removes one mark, by its place in the inspector's list.
    func removeMark(at index:Int){
        guard marks.indices.contains(index) else{return}
        var next=marks;next.remove(at:index);replaceMarks(pins: pins,marks:next)
    }
    private func replaceMarks(pins nextPins:[ProofPoint],marks nextMarks:[ProofMark]){
        let priorPins=pins,priorMarks=marks,key=sessionKey,digest=imageDigest
        view.window?.undoManager?.registerUndo(withTarget:self){s in
            guard s.sessionKey==key,s.imageDigest==digest else{return}
            s.replaceMarks(pins:priorPins,marks:priorMarks)
        }
        view.window?.undoManager?.setActionName("Remove Proof Marks")
        pins=nextPins;marks=nextMarks;showPins();selectionChanged?()
    }
    func approveDiscard(in window:NSWindow,then:@escaping()->Void)->Bool {
        guard let keeper=session?.keeper,keeper.physicalProofEdited else{return true}
        guard window.attachedSheet==nil else{return false}
        let alert=NSAlert();alert.messageText="Save the physical print comparison?"
        alert.informativeText="Save the print IDs, presets and observations with the current proof pair."
        alert.addButton(withTitle:"Save Pair…");alert.addButton(withTitle:"Cancel");alert.addButton(withTitle:"Discard").hasDestructiveAction=true
        alert.beginSheetModal(for:window){response in
            if response == .alertFirstButtonReturn {keeper.saveProof(then:then)}
            if response == .alertThirdButtonReturn {keeper.physicalProofEdited=false;then()}
        }
        return false
    }
    @objc private func removeMark(_ sender:NSMenuItem){removeMark(at:sender.tag)}
    private func showPins(){
        let places=pinPlaces(),area=crop ?? original()
        func place(_ point:ProofPoint)->NSPoint {
            area.map{NSPoint(x:(CGFloat(point.x-$0.x)+0.5)/CGFloat($0.width),y:(CGFloat(point.y-$0.y)+0.5)/CGFloat($0.height))} ?? .zero
        }
        let drawn=marks.map{(kind:$0.kind,from:place($0.from),to:place($0.to),samples:$0.points.map(place))}
        for image in stage?.images ?? [] {
            image.pins=places;image.marks=drawn;image.tool=proofTool
            image.toolTip=proofTool.instruction
        }
    }
    static let proofCommands=["Use Reference Ramps","Remove Pins and Marks","Crop Image…","Inspect Transition…","Record Print Comparison…","Export for Printing…","Save Pair to Library…","Add Line or Rectangle…","Print…","Export Selected Proof…"]
    static let printCommand=8
    /// The Proof view's commands, kept out of the scrolling inspector and beside the image they act on.
    private(set) lazy var proofMenu:NSPopUpButton={
        let menu=NSPopUpButton(frame:.zero,pullsDown:true);menu.addItem(withTitle:"Proof")
        for (index,title) in Self.proofCommands.enumerated() {
            if index==2 {menu.menu?.addItem(.separator())}
            let item=menu.menu?.addItem(withTitle:title,action:#selector(runProofCommand(_:)),keyEquivalent:"");item?.target=self;item?.tag=index
        }
        menu.controlSize = .small;menu.font = .systemFont(ofSize:NSFont.smallSystemFontSize);menu.setAccessibilityLabel("Proof commands")
        return menu
    }()
    /// Whether a proof command can run now; the pull-down and the menu bar both ask.
    var proofCommandsActive:()->Bool={true}
    var proofWindowIsKey:(NSWindow)->Bool={ $0.isKeyWindow }
    func canRun(proofCommand index:Int)->Bool {
        guard proofCommandsActive(),proofing,sessionKey != nil,!view.isHiddenOrHasHiddenAncestor,let window=view.window,proofWindowIsKey(window),window.attachedSheet==nil else{return false}
        if index==9 && presentation.layout == .single {return false}
        return index==0 ? proofImage != nil:index==1 ? !pins.isEmpty || !marks.isEmpty:proofSession != nil
    }
    @objc func validateMenuItem(_ item:NSMenuItem)->Bool {item.action != #selector(runProofCommand(_:)) || canRun(proofCommand:item.tag)}
    @objc func runProofCommand(_ sender:NSMenuItem){
        guard canRun(proofCommand:sender.tag) else{return}
        switch sender.tag {
        case 0:
            guard let window=view.window,approveDiscard(in:window,then:{[weak self] in self?.runProofCommand(sender)}) else{return}
            resetProofImage();redraw();selectionChanged?()
        case 1:replaceMarks(pins:[],marks:[])
        case 7:enterProofMark()
        default:
            do{
                let keeper=try keeper()
                switch sender.tag {
                case 2:
                    if let window=view.window,approveDiscard(in:window,then:{keeper.editProofCrop()}) {keeper.editProofCrop()}
                case 3:keeper.inspectTransition()
                case 4:keeper.editPhysicalProof()
                case 5:
                    if presentation.layout == .single,let window=view.window {keeper.exportProofHandoff(side:highlightSide,in:window)}
                    else if let window=view.window {keeper.exportProofHandoff(in:window)}
                case Self.printCommand:
                    if let window=view.window {
                        keeper.printProof(side:highlightSide,in:window){[weak self] message in self?.result.stringValue=message}
                    }
                case 9:
                    if let window=view.window {keeper.exportProofHandoff(side:highlightSide,in:window)}
                default:keeper.saveProof()
                }
            }catch{if let window=view.window {NSAlert(error:error).beginSheetModal(for:window)}}
        }
    }
    private func enterProofMark(){
        guard let area=crop ?? original(),let window=view.window else{return}
        let sheet=NSAlert();sheet.messageText="Add a proof mark"
        let ok=sheet.addButton(withTitle:"Add Mark");sheet.addButton(withTitle:"Cancel")
        let kinds=LivePopUpButton();kinds.addItems(withTitles:["Line","Rectangle"])
        let values=[area.x,area.y,area.x+area.width-1,area.y+area.height-1].map{LiveTextField(string:String($0))}
        let count=LiveTextField(string:String(ProofMark.Kind.line.usual))
        let names=["Start X","Start Y","End X","End Y","Sample count"]
        let rows=[[label("Shape"),kinds] as [NSView]]+zip(names,values+[count]).map{name,field in field.setAccessibilityLabel(name);return [label(name),field]}
        func mark()->ProofMark? {
            let coordinates=values.compactMap{Int($0.stringValue)},kind:ProofMark.Kind=kinds.indexOfSelectedItem==0 ? .line:.area
            guard coordinates.count==4,let n=Int(count.stringValue),kind.counts.contains(n) else{return nil}
            let from=ProofPoint(x:coordinates[0],y:coordinates[1]),to=ProofPoint(x:coordinates[2],y:coordinates[3])
            return area.contains(from) && area.contains(to) ? ProofMark(kind:kind,from:from,to:to,count:n):nil
        }
        let gated=formGate(NSGridView(views:rows),confirm:ok,watching:values+[count]){
            if let mark=mark(){return self.marks.contains(mark) ? "This mark already appears on the proof.":nil}
            let kind:ProofMark.Kind=kinds.indexOfSelectedItem==0 ? .line:.area
            return "Use X \(area.x)–\(area.x+area.width-1), Y \(area.y)–\(area.y+area.height-1), and \(kind.counts.lowerBound)–\(kind.counts.upperBound) samples"+(kind == .area ? " per side.":".")
        }
        kinds.changed={count.stringValue=String(kinds.indexOfSelectedItem==0 ? ProofMark.Kind.line.usual:ProofMark.Kind.area.usual);gated.refresh()}
        sheet.fitAccessory(gated.view,relativeTo:window,preferredWidth:320)
        sheet.beginSheetModal(for:window){choice in
            kinds.changed=nil
            guard choice == .alertFirstButtonReturn,let mark=mark(),!self.marks.contains(mark) else{return}
            self.marks.append(mark);self.showPins();self.selectionChanged?()
        }
    }
    private func resetProofImage(){
        imageDigest=nil;imageInspection=UUID();proofImage=nil;proofPixels=nil;figuresCache=nil;wholeCache=nil
        crop=nil;pins=[];marks=[];presentation.framing=nil
    }
    private static func readArtwork(_ url:URL,previous:String?)throws->(digest:String,pixels:ProofPixels)? {
        let digest=try OpenWork.stream(url).digest
        guard digest != previous else{return nil}
        return (digest,try ProofPixels(url))
    }
    private func currentDigest(for url:URL)->String? {url.standardizedFileURL==imageURL.standardizedFileURL ? imageDigest:nil}
    private func applyArtwork(_ url:URL,_ loaded:(digest:String,pixels:ProofPixels)?) {
        guard let loaded else{return}
        if let window=view.window,!approveDiscard(in:window,then:{[weak self] in self?.openArtwork(url,in:window)}){return}
        imageInspection=UUID();imageDigest=loaded.digest;proofImage=url;proofPixels=loaded.pixels
        figuresCache=nil;wholeCache=nil;crop=nil;pins=[];marks=[];presentation.framing=nil
        redraw();selectionChanged?()
    }
    func setProofImage(_ url:URL)throws {
        applyArtwork(url,try Self.readArtwork(url,previous:currentDigest(for:url)))
    }
    private func pickImage(){
        guard let window=view.window else{return}
        let panel=NSOpenPanel();panel.title="Choose an image to proof";panel.prompt="Choose"
        panel.allowedContentTypes=[.tiff,.jpeg,.png,.heic]
        panel.beginSheetModal(for:window){[weak self] response in
            guard response == .OK,let url=panel.url else{return}
            self?.openArtwork(url,in:window)
        }
    }
    func openArtwork(_ url:URL,in window:NSWindow){
        let previous=currentDigest(for:url)
        withFileOperation(in:window,title:"Opening “"+url.lastPathComponent+"” for proofing…",work:{try Self.readArtwork(url,previous:previous)}){[weak self] reply in
            do{self?.applyArtwork(url,try reply.get())}catch{NSAlert(error:error).beginSheetModal(for:window)}
        }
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
        case .failure(let error)?:return error.localizedDescription
        case nil:return "Calculating color differences…"
        }
    }
    private func prepareHighlights(_ source:ProofPixels){
        let cache=previewCache
        cache.keep(Set(sides.indices.compactMap{choice(for:$0)}))
        for index in visibleProofSides {
            guard let profile=sides[index].profile,let output=icc(profile),let key=choice(for:index) else{continue}
            cache.measure(source,through:output,choice:key){[weak self,weak cache] in
                guard let self,cache === self.previewCache,self.proofing,self.showingHighlights else{return}
                self.refreshProofHighlights();self.selectionChanged?()
            }
        }
    }
    func refreshProofHighlights(){
        guard let stage else{return}
        do{try displayImages(on:stage,source:pixels())}
        catch{result.stringValue=error.localizedDescription}
        if let pointer {point(at:pointer.point,side:pointer.side)}
    }
    private func displayImages(on drawn:ProofStage,source:ProofPixels)throws {
        let space=screenSpace,original=peeking || proofView == .original
        let isolated=showingHighlights && presentation.layout == .overlay
        let scoped=visibleProofSides
        if showingHighlights && !original {
            prepareHighlights(source)
            highlightControls.setAvailableChecks(scoped.map{highlightMap(at:$0)?.outside != nil})
        }
        var images=[NSImage]()
        for index in scoped {
            let side=sides[index]
            guard let profile=side.profile,let output=icc(profile),let key=choice(for:index) else{throw WorkError("Choose a profile for this proof.")}
            let image:CGImage
            if original {
                image=try previewCache.artwork(source,in:space)
            }else{
                let clean=try previewCache.clean(side:index,source:source,icc:output,choice:key,paper:side.paper,screen:space)
                if showingHighlights,let map=highlightMap(at:index) {
                    image=highlightControls.composite(map,over:clean) ?? clean
                }else if !showingHighlights,gamutWarning,let distance=proofFigures()?.distances[index] {
                    image=try ProofPixels.warningImage(over:clean,distance:distance,threshold:gamutTolerance,graded:gradedWarning,color:warningColor)
                }else{image=clean}
            }
            images.append(NSImage(cgImage:image,size:.zero))
        }
        for (place,pane) in drawn.images.enumerated() where images.indices.contains(place) {
            let index=scoped[place],side=sides[index]
            pane.image=images[place]
            let title=original ? "Original":showingHighlights ? "Highlights":"Print proof"
            pane.setAccessibilityLabel(title+", "+(side.profile?.name ?? "")+", "+(side.perceptual ? ProofIntent.perceptual:ProofIntent.relative).rawValue)
            pane.setAccessibilityHelp("Hold Space to view the original. Press Return to inspect the center of the visible image.")
        }
        let base=drawn.images[0]
        base.presentation=presentation
        base.overlayImage = !original && !isolated && images.count==2 && presentation.layout != .pair ? images[1]:nil
        base.updateDivider();base.needsDisplay=true
    }
    @objc private func displayEnvironmentChanged(_ note:Notification){
        guard let window=note.object as? NSWindow,view.window === window else{return}
        if currentView == .solid {redraw();selectionChanged?()}
        else if stage != nil {refreshProofHighlights()}
    }
    func selectHighlightView(){setProofView(.highlights)}
    func selectCleanProof(){
        if proofView != .proof {setProofView(.proof,clearLegacy:false)}
        else {refreshProofHighlights()}
    }
    private func setProofView(_ next:ProofView,clearLegacy:Bool=true){
        proofView=next;peeking=false
        if clearLegacy {gamutWarning=false}
        redraw();selectionChanged?()
        if next == .highlights {revealHighlightInspector?()}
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
    @objc private func chooseActiveSide(_ sender:NSSegmentedControl){
        presentation.selectedSide=sender.selectedSegment
        refreshProofHighlights();selectionChanged?()
    }
    @objc private func compareIntents(){
        let index=highlightSide
        if resumeComparison {
            presentation.layout = .pair;redraw();selectionChanged?()
        }else{
            changePrintSetup {
                self.sides[1-index]=self.sides[index]
                self.sides[1-index].perceptual.toggle()
                self.presentation.layout = .pair
            }
        }
    }
    /// The image as each pane's profile would print it, with that pane's own choices above it.
    private func proof()throws->NSView {
        let source=try pixels()
        proofSize=(source.width,source.height)
        let state=presentation
        let drawn=ProofStage(count:state.layout == .single ? 1:2,aspect:CGFloat(source.width)/CGFloat(source.height),zoom:1,presentation:state)
        try displayImages(on:drawn,source:source)
        let base=drawn.images[0]
        base.onSplit={[weak self,weak base] position in
            self?.presentation.split=position;base?.presentation.split=position;base?.updateDivider();base?.needsDisplay=true
        }
        drawn.onFrameChange={[weak self,weak drawn] in
            guard let self,let drawn else{return}
            self.presentation.framing=drawn.framing
            for (place,control) in self.zoomControls.enumerated() {control.slider.doubleValue=Double(drawn.zoom(at:place))*100;control.percent.stringValue=Self.percent(drawn.zoom(at:place))}
        }
        drawn.onSideFocus={[weak self] side in
            self?.presentation.selectedSide=side
            self?.sidePicker?.selectedSegment=side
        }
        for (place,image) in drawn.images.enumerated() {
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
            image.onSample={[weak self] in self?.pin(at:$0)}
            image.onMark={[weak self] in self?.mark(from:$0,to:$1)}
        }
        readout.font = .monospacedDigitSystemFont(ofSize:NSFont.smallSystemFontSize,weight:.regular);readout.alignment = .center
        readout.lineBreakMode = .byTruncatingTail;readout.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        readout.setAccessibilityLabel("Color under the pointer");point(at:nil)
        stage=drawn;showPins()
        // The subject bar names what is being proofed; the panes' own choices sit in a card above each pane.
        let image=NSTextField(labelWithString:proofImage?.lastPathComponent ?? "Reference ramps");image.lineBreakMode = .byTruncatingMiddle
        image.toolTip=image.stringValue;image.setAccessibilityLabel("Artwork · "+image.stringValue)
        // Both commands act on this view alone, so they sit by what they change: the image by its name, the
        // swap with the panes' arrangement.
        for command in [chooseImage,swapSides] {command.controlSize = .small;command.font = .systemFont(ofSize:NSFont.smallSystemFontSize)}
        subjects.addArrangedSubview(chooseImage);subjects.addArrangedSubview(proofMenu)
        for control in [proofTools]+markCounts {subjects.addArrangedSubview(control)}
        let single=state.layout == .single
        let cards=NSStackView(views:(single ? [highlightSide]:orderedSides).map(sideCard));cards.distribution = .fillEqually;cards.spacing=8;cards.alignment = .top
        let layout=NSSegmentedControl(labels:ProofLayout.allCases.map(\.title),trackingMode:.selectOne,target:self,action:#selector(chooseLayout(_:)))
        layout.selectedSegment=state.layout.rawValue;layout.controlSize = .small;layout.setAccessibilityLabel("Proof layout")
        // One explanation covers the panes' settings and how the panes are laid out.
        let views=NSSegmentedControl(labels:ProofView.labels,trackingMode:.selectOne,target:self,action:#selector(chooseProofView(_:)))
        views.selectedSegment=proofView.rawValue;views.controlSize = .small;views.setAccessibilityLabel("Proof view")
        views.toolTip="Choose Original, Print proof or Highlights. With the image focused, hold Space for the original."
        viewPicker=views
        let compare=NSButton(title:resumeComparison ? "Return to comparison":"Compare intents",target:self,action:#selector(compareIntents))
        compare.controlSize = .small;compare.bezelStyle = .rounded
        let whole=NSView(),arrangement=workStack(single ? [views,compare,profilesInfo(.panes)]:[layout,swapSides,profilesInfo(.panes)])
        let viewRow=workStack(single ? []:[views])
        if !single {
            let side=NSSegmentedControl(labels:["A","B"],trackingMode:.selectOne,target:self,action:#selector(chooseActiveSide(_:)))
            side.selectedSegment=highlightSide;side.controlSize = .small;side.setAccessibilityLabel("Selected proof for inspection and printing")
            sidePicker=side
            viewRow.addArrangedSubview(label("Selected proof",11));viewRow.addArrangedSubview(side)
        }
        let controls=single ? arrangement:workStack([viewRow,arrangement],vertical:true)
        if state.layout == .overlay && proofView == .proof {
            let opacity=WorkSlider(value:state.opacity,min:0,max:1){[weak self,weak base] value in
                self?.presentation.opacity=value;base?.presentation.opacity=value;base?.needsDisplay=true
            }
            opacity.controlSize = .small;opacity.setAccessibilityLabel("Opacity of B");opacity.widthAnchor.constraint(equalToConstant:120).isActive=true
            let caption=label("Opacity of B",11,.regular);caption.textColor = .secondaryLabelColor
            arrangement.addArrangedSubview(caption);arrangement.addArrangedSubview(opacity)
        }
        // A pair has a zoom control under each pane; the layouts that draw one picture have one.
        let zooms=NSStackView(views:(state.layout == .pair ? orderedSides.map{$0==0 ? "A":"B"}:[nil]).enumerated().map{place,letter in zoomControl(drawn,place,letter)})
        zooms.spacing=16
        readout.removeFromSuperview()
        let moving=profilesInfo(.navigation)
        for child in [cards,controls,drawn,zooms,readout,moving,image] as [NSView] {child.translatesAutoresizingMaskIntoConstraints=false;whole.addSubview(child)}
        if state.layout == .pair {
            // Locked, the panes zoom and pan as one; unlocked, each keeps its own.
            let lock=NSButton(image:NSImage(systemSymbolName:"lock.open",accessibilityDescription:nil) ?? NSImage(),target:self,action:#selector(lockPanes(_:)))
            lock.setButtonType(.toggle);lock.alternateImage=NSImage(systemSymbolName:"lock.fill",accessibilityDescription:nil);lock.controlSize = .small;lock.bezelStyle = .accessoryBarAction
            lock.state=drawn.framing.linked ? .on:.off;lock.setAccessibilityLabel("Lock zoom and pan together")
            lock.toolTip="“Lock zoom and pan together” keeps both panes on the same part of the image. With it off, each pane has its own view."
            // The lock is a member of the row, so the stack's spacing always separates it from both zoom controls.
            let cells=zooms.arrangedSubviews
            zooms.insertArrangedSubview(lock,at:1);cells[0].widthAnchor.constraint(equalTo:cells[1].widthAnchor).isActive=true
        }
        NSLayoutConstraint.activate([
            cards.topAnchor.constraint(equalTo:whole.topAnchor),cards.leadingAnchor.constraint(equalTo:whole.leadingAnchor,constant:12),cards.trailingAnchor.constraint(equalTo:whole.trailingAnchor,constant:-12),
            controls.topAnchor.constraint(equalTo:cards.bottomAnchor,constant:8),controls.centerXAnchor.constraint(equalTo:whole.centerXAnchor),
            drawn.topAnchor.constraint(equalTo:controls.bottomAnchor,constant:8),drawn.leadingAnchor.constraint(equalTo:whole.leadingAnchor),
            drawn.trailingAnchor.constraint(equalTo:whole.trailingAnchor),
            zooms.topAnchor.constraint(equalTo:drawn.bottomAnchor,constant:6),readout.topAnchor.constraint(equalTo:zooms.bottomAnchor,constant:6),
            image.topAnchor.constraint(equalTo:readout.bottomAnchor,constant:2),image.bottomAnchor.constraint(equalTo:whole.bottomAnchor,constant:-4),image.leadingAnchor.constraint(equalTo:whole.leadingAnchor,constant:12),image.trailingAnchor.constraint(equalTo:whole.trailingAnchor,constant:-12),readout.leadingAnchor.constraint(equalTo:whole.leadingAnchor,constant:40),
            readout.trailingAnchor.constraint(equalTo:whole.trailingAnchor,constant:-40),
            moving.trailingAnchor.constraint(equalTo:whole.trailingAnchor,constant:-12),moving.centerYAnchor.constraint(equalTo:readout.centerYAnchor),
            zooms.leadingAnchor.constraint(equalTo:whole.leadingAnchor,constant:12),zooms.trailingAnchor.constraint(equalTo:whole.trailingAnchor,constant:-12)])
        var line="Image profile: "+source.sourceName
        if session?.keeper.physicalProofEdited==true {line+=" · Unsaved print comparison"}
        if selected.count>2{line+=" · Started from the first two of \(selected.count) selected"}
        result.stringValue=line
        return whole
    }
    @objc private func lockPanes(_ sender:NSButton){stage?.setLinked(sender.state == .on)}
    /// Measured once for each image and pair of pane settings; nil when a profile cannot be measured.
    func proofFigures()->ProofFigures? {
        guard let source=try? pixels(),sides.allSatisfy({$0.profile != nil}) else{return nil}
        let key=([proofImage?.path ?? "",crop.map{"\($0.x) \($0.y) \($0.width) \($0.height)"} ?? ""]+sides.map{"\($0.profile!.url.path) \($0.profile!.digest) \($0.perceptual) \($0.compensation)"}).joined(separator:"|")
        if let figuresCache,figuresCache.key==key {return figuresCache.value}
        guard let original=try? source.lab() else{return nil}
        var distances=[[Float]](),prints=[[Float]]()
        for side in sides {
            guard let icc=try? WorkICC(side.profile!.url),let nearest=try? source.lab(printedBy:icc),
                  let print=try? source.lab(printedBy:icc,perceptual:side.perceptual,bpc:side.compensation) else{return nil}
            distances.append(ProofPixels.difference(original,nearest));prints.append(print)
        }
        let apart=ProofPixels.difference(prints[0],prints[1]).sorted()
        let value=ProofFigures(original:original,prints:prints,distances:distances,
                               mean:Double(apart.reduce(0,+))/Double(max(1,apart.count)),most:ProofFigures.percentile95(apart),largest:Double(apart.last ?? 0))
        figuresCache=(key,value);return value
    }
    @objc private func toggleGamutWarning(_ sender:NSButton){
        gamutWarning=sender.state == .on
        if gamutWarning {selectCleanProof()}else{refreshProofHighlights()}
    }
    @objc private func chooseWarningStyle(_ sender:NSSegmentedControl){gradedWarning=sender.selectedSegment==1;if gamutWarning{refreshProofHighlights()}}
    @objc private func chooseTolerance(_ sender:NSSlider){gamutTolerance=Float(sender.doubleValue.rounded());if gamutWarning{refreshProofHighlights()};selectionChanged?()}
    @objc private func chooseWarningColor(_ sender:NSColorWell){warningColor=sender.color;if gamutWarning{refreshProofHighlights()}}
    private static func percent(_ zoom:CGFloat)->String {"\(Int((zoom*100).rounded()))%"}
    private func zoomControl(_ stage:ProofStage,_ place:Int,_ letter:String?)->NSView {
        let slider=WorkSlider(value:Double(stage.zoom(at:place))*100,min:25,max:400){[weak stage] percent in
            guard let stage else{return}
            stage.zoom(by:CGFloat(percent)/100/stage.zoom(at:place),at:place)
        }
        slider.controlSize = .small;slider.setAccessibilityLabel(letter.map{"Zoom for "+$0} ?? "Zoom")
        // The slider gives up width first, so a narrow pane never pushes the controls into the lock between them.
        let wide=slider.widthAnchor.constraint(equalToConstant:140);wide.priority = .defaultLow
        NSLayoutConstraint.activate([wide,slider.widthAnchor.constraint(greaterThanOrEqualToConstant:60)])
        let caption=label("Zoom",11,.regular),percent=label(Self.percent(stage.zoom(at:place)),11,.regular)
        caption.textColor = .secondaryLabelColor;percent.textColor = .secondaryLabelColor
        percent.font = .monospacedDigitSystemFont(ofSize:11,weight:.regular);percent.widthAnchor.constraint(equalToConstant:38).isActive=true
        zoomControls.append((slider,percent))
        let row=workStack([caption,slider,percent]),cell=NSView()
        row.translatesAutoresizingMaskIntoConstraints=false;cell.addSubview(row)
        NSLayoutConstraint.activate([row.centerXAnchor.constraint(equalTo:cell.centerXAnchor),row.topAnchor.constraint(equalTo:cell.topAnchor),row.bottomAnchor.constraint(equalTo:cell.bottomAnchor),
            row.leadingAnchor.constraint(greaterThanOrEqualTo:cell.leadingAnchor),row.trailingAnchor.constraint(lessThanOrEqualTo:cell.trailingAnchor)])
        return cell
    }
    private func addProfileChoices(to picker:NSPopUpButton) {
        // Added as menu items because a pop-up button given titles drops any it already has, and profiles share names.
        let byName=Dictionary(grouping:everything,by:\.name)
        for (index,entry) in everything.enumerated() {
            var title=entry.name
            if let duplicates=byName[entry.name],duplicates.count>1 {
                let source=Self.sourceLabel(entry);title+=" · "+source
                if duplicates.filter({Self.sourceLabel($0)==source}).count>1 {title+=" · "+String(index+1)}
            }
            let item=NSMenuItem(title:title,action:nil,keyEquivalent:"");item.toolTip=Self.sourceLabel(entry)+"\n"+entry.url.path
            item.representedObject=entry.url;picker.menu?.addItem(item)
        }
    }
    private func updateGamutPair(_ chosen:[CatalogProfile]){
        for (slot,picker) in [gamutPair.first,gamutPair.second].enumerated() {
            picker.removeAllItems()
            if slot==1 || chosen.isEmpty {picker.addItem(withTitle:slot==1 ? "None":"Choose profile…")}
            addProfileChoices(to:picker)
            let entry=chosen.indices.contains(slot) ? chosen[slot]:nil
            if let entry {picker.select(picker.itemArray.first{($0.representedObject as? URL)==entry.url})}
            else{picker.selectItem(at:0)}
            picker.toolTip=entry.map{$0.name+"\n"+$0.url.path} ?? (slot==1 ? "Choose a second ICC profile to compare.":"Choose an ICC profile.")
            picker.isEnabled = !everything.isEmpty && (slot==0 || !chosen.isEmpty)
            if slot==1,chosen.count==1 {
                picker.itemArray.first{($0.representedObject as? URL)==chosen[0].url}?.isEnabled=false
            }
        }
        gamutPair.fitSelectedNames()
    }
    @objc private func chooseGamutProfile(_ sender:NSPopUpButton){
        let slot=sender===gamutPair.first ? 0:1
        let url=sender.selectedItem?.representedObject as? URL
        var order=selected.map(\.url)
        if let url {
            if let previous=order.firstIndex(of:url),order.indices.contains(slot) {order.swapAt(slot,previous)}
            else if order.indices.contains(slot) {order[slot]=url}
            else{order.append(url)}
        }else if slot==1,order.indices.contains(slot){order.remove(at:slot)}
        else{return}
        let apply:()->Void={ [weak self] in self?.setGamutSelection(order,reveal:url) }
        if Set(order) != Set(selected.map(\.url)),let window=view.window,!approveDiscard(in:window,then:apply) {
            updateGamutPair(selected);return
        }
        apply()
    }
    private func setGamutSelection(_ urls:[URL],reveal:URL?){
        selectionOrder=urls;selectingCatalogRows=true
        if let reveal {
            if drawingSubject != .profile(reveal){appearanceBar.tint.deactivate()}
            drawingSubject = .profile(reveal)
        }
        if !urls.allSatisfy({url in profiles.contains{$0.url==url}}) {
            search.stringValue="";appliedSearch="";profiles=everything;table.reloadData()
        }
        let rows=IndexSet(profiles.indices.filter{urls.contains(profiles[$0].url)})
        table.selectRowIndexes(rows,byExtendingSelection:false)
        if let reveal,let row=profiles.firstIndex(where:{$0.url==reveal}) {table.scrollRowToVisible(row)}
        selectingCatalogRows=false
        adoptSelection();redraw();selectionChanged?()
    }
    /// One pane's choices on a card directly above it: which profile, which rendering intent, and the two proof switches.
    private func sideCard(_ index:Int)->NSView {
        let side=sides[index],letter=index==0 ? "A":"B",single=presentation.layout == .single
        let profile=NSPopUpButton(frame:.zero,pullsDown:false)
        addProfileChoices(to:profile)
        profile.selectItem(at:side.profile.flatMap{everything.firstIndex(of:$0)} ?? -1)
        profile.cell?.lineBreakMode = .byTruncatingMiddle;profile.toolTip=profile.titleOfSelectedItem
        profile.tag=index;profile.target=self;profile.action=#selector(chooseSideProfile(_:));profile.setAccessibilityLabel("Profile for "+letter)
        profile.setContentCompressionResistancePriority(.defaultLow,for:.horizontal);profile.setContentHuggingPriority(.init(1),for:.horizontal)
        let badge=label(letter,13,.bold);badge.textColor = .secondaryLabelColor
        let intent=NSSegmentedControl(labels:[single ? "Relative colorimetric":"Relative","Perceptual"],trackingMode:.selectOne,target:self,action:#selector(chooseSideIntent(_:)))
        intent.selectedSegment=side.perceptual ? 1:0;intent.tag=index;intent.segmentDistribution = .fillEqually
        intent.setAccessibilityLabel("Rendering intent for "+letter);intent.toolTip="“Relative” maps the source white to the paper white. “Perceptual” uses the profile’s mapping to fit colors into the printable gamut."
        let compensation=NSButton(checkboxWithTitle:single ? "Black point compensation":"Black point",target:self,action:#selector(toggleSideCompensation(_:)))
        compensation.state=side.compensation ? .on:.off;compensation.tag=index
        compensation.toolTip="Black-point compensation maps the source black to the printer’s black, which can preserve differences in deep shadows.";compensation.setAccessibilityLabel("Black-point compensation for "+letter)
        let paper=NSButton(checkboxWithTitle:"Simulate Paper",target:self,action:#selector(toggleSidePaper(_:)))
        paper.state=side.paper ? .on:.off;paper.tag=index
        paper.toolTip="Shows the paper white predicted by this profile in the preview.";paper.setAccessibilityLabel("Simulate paper for "+letter)
        for box in [compensation,paper] {box.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)}
        let profileRow=workStack(presentation.layout == .single ? [profile]:[badge,profile])
        let rows=workStack([profileRow,intent,workStack([compensation,paper])],vertical:true)
        rows.alignment = .leading;rows.spacing=8
        for row in rows.arrangedSubviews.prefix(single ? 1:2) {row.widthAnchor.constraint(equalTo:rows.widthAnchor).isActive=true}
        // The box only paints the card; a box sized by its content view does not take part in layout, so the rows
        // are pinned to a plain view over it.
        let fill=NSBox();fill.boxType = .custom;fill.cornerRadius=8;fill.borderWidth=0;fill.fillColor = .quaternarySystemFill
        let card=NSView()
        for child in [fill,rows] as [NSView] {child.translatesAutoresizingMaskIntoConstraints=false;card.addSubview(child)}
        NSLayoutConstraint.activate([
            fill.topAnchor.constraint(equalTo:card.topAnchor),fill.bottomAnchor.constraint(equalTo:card.bottomAnchor),
            fill.leadingAnchor.constraint(equalTo:card.leadingAnchor),fill.trailingAnchor.constraint(equalTo:card.trailingAnchor),
            rows.topAnchor.constraint(equalTo:card.topAnchor,constant:10),rows.bottomAnchor.constraint(equalTo:card.bottomAnchor,constant:-10),
            rows.leadingAnchor.constraint(equalTo:card.leadingAnchor,constant:10),rows.trailingAnchor.constraint(equalTo:card.trailingAnchor,constant:-10)])
        return card
    }
    /// The list's selection is where the panes start: its first profile in A and its second in B. With one selected,
    /// both panes take it and differ by rendering intent. Each pane can then be changed on its own.
    private func adoptSelection(){
        let chosen=selected
        selectionOrder=chosen.map(\.url)
        guard selectionOrder != adopted else{return}
        let previous=adopted;adopted=selectionOrder
        if previous.prefix(2)==adopted.prefix(2) {return}
        if Set(previous)==Set(adopted) && Set(previous.prefix(2))==Set(adopted.prefix(2)) {
            if previous.first != adopted.first && sides.compactMap({$0.profile?.url})==Array(previous.prefix(2)) {swapProofSides()}
            return
        }
        sides[0].profile=chosen.first;sides[1].profile=chosen.count>1 ? chosen[1]:chosen.first
        if !chosen.isEmpty {
            presentation=ProofPresentation();presentation.layout=chosen.count==1 ? .single:.pair
            sides[0].perceptual=false;sides[1].perceptual=true
            proofView = .proof;peeking=false;gamutWarning=false
        }
    }
    @objc private func chooseSideProfile(_ sender:NSPopUpButton){
        guard everything.indices.contains(sender.indexOfSelectedItem) else{return}
        // A profile with no print transform would replace the whole canvas, this menu included, with an error; the pane keeps its profile instead.
        let chosen=everything[sender.indexOfSelectedItem],side=sides[sender.tag]
        do{_=try pixels().render(try WorkICC(chosen.url),perceptual:side.perceptual,bpc:side.compensation,paper:side.paper)}catch{
            sender.selectItem(at:side.profile.flatMap{everything.firstIndex(of:$0)} ?? -1)
            if let window=view.window {
                let alert=NSAlert();alert.messageText=chosen.name+" cannot be shown in a proof pane";alert.informativeText=error.localizedDescription
                alert.beginSheetModal(for:window)
            }
            return
        }
        changePrintSetup {self.sides[sender.tag].profile=chosen}
    }
    // Intent and black point change what is printed, so the inspector's figures are redrawn too.
    private func changePrintSetup(_ change:@escaping()->Void){
        let apply={change();self.redraw();self.selectionChanged?()}
        if let window=view.window,!approveDiscard(in:window,then:apply){redraw();return}
        apply()
    }
    @objc private func chooseSideIntent(_ sender:NSSegmentedControl){let value=sender.selectedSegment==1;changePrintSetup{self.sides[sender.tag].perceptual=value}}
    @objc private func toggleSideCompensation(_ sender:NSButton){let value=sender.state == .on;changePrintSetup{self.sides[sender.tag].compensation=value}}
    @objc private func toggleSidePaper(_ sender:NSButton){sides[sender.tag].paper=sender.state == .on;redraw()}
    /// The line under the canvas: one profile's facts, or how many are being compared.
    static func summary(_ chosen:[CatalogProfile])->String {
        switch chosen.count {
        case 0:return ""
        case 1:return chosen[0].facts+" · "+sourceLabel(chosen[0])
        default:return "\(chosen.count) profiles · "+chosen.map(\.name).joined(separator:" · ")
        }
    }

    private var iccs=[URL:WorkICC?](),measured=[URL:ProfileMeasurements?]()
    private func icc(_ profile:CatalogProfile)->WorkICC? {
        if let known=iccs[profile.url]{return known}
        let read=try? WorkICC(profile.url);iccs[profile.url]=read;return read
    }
    private func measurements(_ profile:CatalogProfile)->ProfileMeasurements? {
        if let known=measured[profile.url],known?.basis==(profile.basis ?? .standard){return known}
        let read=icc(profile).flatMap{ProfileMeasurements($0,training:$0.training,basis:profile.basis ?? .standard)};measured[profile.url]=read;return read
    }
    static func subjectHeading(_ title:String)->NSTextField {
        let heading=NSTextField(wrappingLabelWithString:title)
        heading.font = .preferredFont(forTextStyle:.headline);heading.toolTip=title
        heading.setAccessibilityRole(NSAccessibility.Role(rawValue:"AXHeading"))
        heading.setContentCompressionResistancePriority(.defaultLow,for:.horizontal);return heading
    }
    /// A heading with the one button that explains the group under it.
    static func explained(_ heading:NSTextField,_ topic:ProfilesHelp)->NSStackView {
        let row=workStack([heading,profilesInfo(topic)]);row.alignment = .top;row.spacing=5;return row
    }
    static func footnote(_ text:String)->NSTextField {
        let note=NSTextField(wrappingLabelWithString:text)
        note.font = .preferredFont(forTextStyle:.footnote);note.textColor=WorkspacePalette.paneCaption;return note
    }
    static let endsNote="Paper white and Device black are the device’s two ends through the profile, absolute colorimetric, D50: RGB at 100 % and at 0 %, or for CMYK no ink and black ink alone."
    /// Paper white and the darkest neutral as colors in their own right. Measured relative to the paper, white
    /// would read 100 0 0 for every profile, which says nothing about the paper.
    static func ends(_ icc:WorkICC)->(white:Lab,black:Lab)? {
        let count=icc.channels
        let device:[Float]=count==4 ? [0,0,0,0,0,0,0,1]:Array(repeating:1,count:count)+Array(repeating:0,count:count)
        guard count>0,let found=try? icc.predict(device,absolute:true),found.count==2 else{return nil}
        return (found[0],found[1])
    }
    /// A color for a narrow column: one decimal, single spaces, and no "-0.0" for a value that rounds to zero.
    static func compact(_ lab:Lab)->String {
        [lab.l,lab.a,lab.b].map{value in let rounded=(value*10).rounded()/10;return String(format:"%.1f",rounded==0 ? 0:rounded)}.joined(separator:"  ")
    }
    static func sharedLine(shared:Double,a:Double,b:Double)->String {
        func percent(_ whole:Double)->String {whole>0 ? "\(Int((shared/whole*100).rounded()))%":"–"}
        return percent(a)+" of A\n"+percent(b)+" of B"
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
        // Every value is measured below. AppKit's tail truncation cuts short text in a tightly fitted column.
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
        // The inspector supplies vertical scrolling. The table only scrolls across profiles when it runs out of width.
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
    /// The inspector describes the profiles being looked at, top to bottom: the current view's options, what each
    /// profile is, then how they differ. In Proof those profiles are the panes; elsewhere they are the selection in order.
    func inspect(_ pane:ContextInspector,files:Bool){
        let inspected=currentView == .readings ? Array(selected.prefix(2)):selected
        let represented=currentView == .gamut && !files ? inspected.filter{gamut($0) != nil}:inspected
        let subjects:[(place:Int,letter:String,profile:CatalogProfile)] = proofing
            ? visibleProofSides.compactMap{place in sides[place].profile.map{(place,place==0 ? "A":"B",$0)}}
            : represented.enumerated().map{($0,WorkPlot.letter($0),$1)}
        guard !subjects.isEmpty else{pane.add(Self.footnote(inspected.isEmpty ? "Choose a profile in the list.":"The selected profiles have no drawable gamut."),full:true);return}
        func profileTitle(_ letter:String,_ profile:CatalogProfile)->String {
            proofing && presentation.layout == .single ? profile.name:letter+" · "+profile.name
        }
        if files {
            if proofing,let proofImage {pane.add(finderButton(proofImage,title:"Show Proof Image in Finder"))}
            for subject in subjects {
                let profile=subject.profile,read=icc(profile)
                pane.add(Self.subjectHeading(profileTitle(subject.letter,profile)),full:true)
                var rows=[("File",profile.url.path),("Kind",profile.purpose),("Color space",profile.space.trimmingCharacters(in:.whitespaces)),
                          ("ICC version",profile.version),("Source",Self.sourceLabel(profile))]
                if !profile.digest.isEmpty {rows.append(("SHA-256",profile.digest))}
                if let read {rows.append(("Tags",read.tags.map{$0.signature+"  "+$0.size.formatted(.number.grouping(.automatic))+" bytes"}.joined(separator:"\n")))}
                pane.add(InspectorFigures(rows),full:true)
                pane.add(finderButton(profile.url,title:"Show ICC in Finder"))
                if let found=measurements(profile),!found.header.isEmpty {
                    pane.add(Self.footnote("Measurements stored in the profile"),full:true)
                    pane.add(InspectorFigures(found.header.map{($0.0.replacingOccurrences(of:"_",with:" ").capitalized,$0.1)}),full:true)
                }
            }
            return
        }
        let proofed=proofing && (subjects.count>1 || highlightControls.advancedOpen) ? proofFigures():nil
        if proofing {
            if showingHighlights {
                let entries=subjects.map{subject in
                    ProofHighlightInspector.Side(name:presentation.layout == .single ? "Preview":subject.letter,
                        analysis:highlightMap(at:subject.place),status:highlightStatus(at:subject.place))
                }
                pane.add(highlightControls.panel(sides:entries){[weak self] in self?.refreshProofHighlights()},full:true)
            }else{
                pane.add(WorkButton("Show Highlights"){[weak self] in self?.selectHighlightView()})
            }
            let advanced=WorkButton("Advanced"){[weak self,weak pane] in
                guard let self else{return}
                self.highlightControls.advancedOpen.toggle();pane?.refresh()
            }
            advanced.setButtonType(.toggle);advanced.isBordered=false;advanced.imagePosition = .imageLeading
            advanced.image=NSImage(systemSymbolName:"chevron.right",accessibilityDescription:nil)
            advanced.alternateImage=NSImage(systemSymbolName:"chevron.down",accessibilityDescription:nil)
            advanced.state=highlightControls.advancedOpen ? .on:.off
            advanced.setAccessibilityLabel("Advanced");advanced.setAccessibilityExpanded(highlightControls.advancedOpen)
            pane.add(advanced)
            if highlightControls.advancedOpen {
                let warning=NSButton(checkboxWithTitle:"Show transform error",target:self,action:#selector(toggleGamutWarning(_:)))
                warning.state=gamutWarning ? .on:.off
                let well=NSColorWell();well.color=warningColor;well.target=self;well.action=#selector(chooseWarningColor(_:));well.setAccessibilityLabel("Transform error color")
                well.widthAnchor.constraint(equalToConstant:44).isActive=true;well.heightAnchor.constraint(equalToConstant:24).isActive=true
                let style=NSSegmentedControl(labels:["Flat","Graded"],trackingMode:.selectOne,target:self,action:#selector(chooseWarningStyle(_:)))
                style.selectedSegment=gradedWarning ? 1:0;style.setAccessibilityLabel("Warning style")
                style.toolTip="“Flat” marks every sample above the threshold with the same color. With “Graded”, the color grows stronger as the round-trip error increases."
                let tolerance=NSSlider(value:Double(gamutTolerance),minValue:1,maxValue:10,target:self,action:#selector(chooseTolerance(_:)))
                tolerance.numberOfTickMarks=10;tolerance.allowsTickMarkValuesOnly=true;tolerance.isContinuous=false;tolerance.setAccessibilityLabel("Transform error threshold")
                let caption=NSTextField(labelWithString:"Threshold");caption.font = .preferredFont(forTextStyle:.footnote);caption.textColor=WorkspacePalette.paneCaption
                pane.add(Self.explained(inspectorHeading("Transform error"),.gamutWarning));pane.add(workStack([warning,well]));pane.add(style)
                let threshold=workStack([caption,tolerance]);pane.add(threshold,full:true)
                pane.add(Self.footnote("Marks each pixel whose color, sent to the profile colorimetrically and back, returns more than \(Int(gamutTolerance)) ΔE*ab from where it started."),full:true)
            }
            if proofSize.width>0,let whole=crop ?? original() {
                let reduced=whole.width==proofSize.width && whole.height==proofSize.height ? "":", reduced from \(whole.width) × \(whole.height)"
                pane.add(Self.footnote("The pointer readout and whole-image estimates use the preview: \(proofSize.width) × \(proofSize.height) pixels at 8 bits a channel"+reduced+". Pointer and pin Lab readings are paper-relative. Each pin’s “Original” uses the full-resolution source pixel. “Inspect Transition…” also uses source pixels."),full:true)
            }
            if let crop {
                pane.add(inspectorHeading("Crop"))
                pane.add(InspectorFigures([("From","\(crop.x), \(crop.y)"),("Size","\(crop.width) × \(crop.height) pixels")]),full:true)
            }
            let places=pinPlaces()
            if !places.isEmpty,let source=try? OriginalProofImage(imageURL),let area=crop ?? original(),let read=proofFigures(),let sourceTransform=try? pixels().labTransform(),proofSize.width>0,read.prints.count==2 {
                pane.add(inspectorHeading("Pins"))
                pane.add(InspectorFigures(places.enumerated().map{index,place in
                    let pixel=min(proofSize.height-1,Int(place.y*Double(proofSize.height)))*proofSize.width+min(proofSize.width-1,Int(place.x*Double(proofSize.width)))
                    let lab=try? source.relativeLab(at:area.point(at:place),through:sourceTransform)
                    let previews=subjects.map{subject in
                        let title=presentation.layout == .single ? "Preview":"Preview "+subject.letter
                        var line=title+"  "+Self.compact(ProofFigures.lab(read.prints[subject.place],pixel))
                        if showingHighlights,let map=highlightMap(at:subject.place),map.shifts.indices.contains(pixel) {
                            let flag=map.outside.map{$0[pixel]==1 ? "Outside profile gamut":"Inside profile gamut"} ?? "Gamut check unavailable"
                            line+="\n"+highlightControls.bandDescription(map.shifts[pixel])+" · "+flag
                        }
                        return line
                    }
                    return (String(index+1),(["Original  "+(lab.map(Self.compact) ?? "Unavailable")]+previews).joined(separator:"\n"))
                }),full:true)
            }
            if !marks.isEmpty {
                pane.add(inspectorHeading("Marks"))
                let list=InspectorFigures(marks.enumerated().map{index,mark in
                    let count=mark.points.count
                    return (mark.kind.rawValue+" \(index+1)","\(count) "+(count==1 ? "sample":"samples"))
                })
                // Each row removes its own mark from its context menu; the inspector scrolls, so it holds no button.
                for (index,mark) in marks.enumerated() {
                    let menu=NSMenu(),item=menu.addItem(withTitle:"Remove "+mark.kind.rawValue+" \(index+1)",action:#selector(removeMark(_:)),keyEquivalent:"")
                    item.target=self;item.tag=index
                    for field in list.fields(in:index) {
                        // A selectable label answers a Control-click with the text menu, so these are not selectable.
                        field.menu=menu;field.toolTip="The row’s shortcut menu includes “"+item.title+"”.";field.isSelectable=false
                    }
                }
                pane.add(list,full:true)
            }
            if let pair=recorded,![pair.a.printID,pair.b.printID,pair.observation,pair.viewingLight].allSatisfy(\.isEmpty) {
                pane.add(inspectorHeading("Print record"))
                pane.add(InspectorFigures([("Print A",pair.a.printID),("Print B",pair.b.printID),("Printed by",pair.printPath?.rawValue ?? ""),("Viewing light",pair.viewingLight),("Observation",pair.observation)].map{($0.0,$0.1.isEmpty ? "–":$0.1)}),full:true)
            }
        }else if currentView == .readings {
            pane.add(inspectorHeading("Readings"))
            if let check=readingsShown?.check {
                pane.add(InspectorFigures([("File",check.evidence.name),("Table",String(check.index+1)),("Patches",check.rows.count.formatted(.number.grouping(.automatic)))]),full:true)
                pane.add(Self.footnote("Compared through ColorSync, absolute colorimetric, under the light and observer each profile was built for, as each figure names."),full:true)
            }else{
                if let keeper=readingsShown?.keeper,let file=keeper.file(keeper.work.record.evidence) {
                    pane.add(InspectorFigures([("File",file.name),("Table",String(keeper.work.record.evidenceTable+1))]),full:true)
                }
                pane.add(Self.footnote(readingsStatus),full:true)
            }
        }else if currentView == .gamut {
            let slider=NSSlider(value:lightness,minValue:5,maxValue:95,target:self,action:#selector(adjust(_:)))
            slider.setAccessibilityLabel("Lightness slice")
            pane.add(Self.explained(inspectorHeading("Lightness slice"),.slice));pane.add(slider,full:true)
        }else if let referenceName {
            let covers=subjects.compactMap{subject in coverage(subject.profile).flatMap{found in
                found.covered.flatMap{covered in found.outside.map{(subject.letter,"covers \(Int((covered*100).rounded()))% · \(Int(($0*100).rounded()))% outside")}}}}
            if !covers.isEmpty {
                pane.add(Self.subjectHeading("Coverage of "+referenceName),full:true)
                pane.add(InspectorFigures(covers),full:true)
            }
        }
        func share(_ part:Double)->String {part>0 && part<0.001 ? "under 0.1%":String(format:"%.1f%%",part*100)}
        var fitted=false
        for subject in subjects {
            let profile=subject.profile,ends=icc(profile).flatMap(Self.ends),found=measurements(profile)
            fitted=fitted || found?.fit != nil
            // The first block carries the explanation of the figures every block shares.
            let heading=Self.subjectHeading(profileTitle(subject.letter,profile))
            if subject.place==subjects[0].place {pane.add(Self.explained(heading,.figures),full:true)}
            else {pane.add(heading,full:true)}
            // Every block has the same rows in the same order, with a dash where a profile has nothing to say.
            var rows=[("Paper white",(ends?.white).map(Self.compact) ?? "–"),("Device black",(ends?.black).map(Self.compact) ?? "–"),
                      ("Gamut volume",coverage(profile).map{$0.volume.rounded().formatted(.number.grouping(.automatic))+"\ncubic L*a*b* units"} ?? "–"),
                      ("Measurements",found?.patchLine ?? "None stored"),("Fit ΔE00",found?.fitLine ?? "–")]
            if highlightControls.advancedOpen,let proofed {rows.append(("Transform error",share(proofed.outside(gamutTolerance)[subject.place])+" above \(Int(gamutTolerance)) ΔE*ab\n\(proofSize.width) × \(proofSize.height) preview pixels"))}
            pane.add(InspectorFigures(rows),full:true)
        }
        pane.add(Self.footnote(Self.endsNote),full:true)
        if fitted {pane.add(Self.footnote("Fit compares a profile with the measurements it was built from. It is not a test of print accuracy."),full:true)}
        if subjects.count==2 {
            var rows=[(String,String)]()
            if let a=gamut(subjects[0].profile),let b=gamut(subjects[1].profile) {
                let first=outlines(subjects[0].profile.url,a),second=outlines(subjects[1].profile.url,b)
                rows.append(("Shared gamut",Self.sharedLine(shared:GamutCoverage.shared(first,second),a:GamutCoverage.volume(first),b:GamutCoverage.volume(second))))
            }
            if let proofed {rows.append(("Paper-relative ΔE*ab",String(format:"average %.1f\n95%% within %.1f\nlargest %.1f",proofed.mean,proofed.most,proofed.largest)+"\n\(proofSize.width) × \(proofSize.height) preview pixels"))}
            if !rows.isEmpty {pane.add(Self.explained(inspectorHeading("A against B"),.against));pane.add(InspectorFigures(rows),full:true)}
            if proofed != nil {pane.add(Self.footnote("Each proof uses its own paper white for this comparison. “Simulate Paper” changes how the proof looks on screen."),full:true)}
        }
        let ramps=subjects.compactMap{subject in gamut(subject.profile).map{(letter:subject.letter,name:subject.profile.name,ramp:$0.ramp)}}
        if !ramps.isEmpty {
            pane.add(Self.explained(inspectorHeading("Neutral axis"),.neutralAxis))
            pane.add(NeutralAxisView(ramps.map{(name:$0.letter,ramp:$0.ramp)}),full:true)
            pane.add(grayRampValues(ramps),full:true)
        }
    }
    @objc private func chooseLayout(_ sender:NSSegmentedControl){
        guard let layout=ProofLayout(rawValue:sender.selectedSegment) else{return}
        if layout == .single {presentation.resumesComparison=true}
        // The framing is kept, so a detail zoomed into side by side is still there to compare in Split or Overlay.
        presentation.layout=layout;redraw();selectionChanged?()
    }
    @objc private func adjust(_ slider:NSSlider){lightness=slider.doubleValue;plot?.lightness=lightness}
    private func configureDrawingSubjects(referenceDrawn:Bool){
        let bar=appearanceBar
        bar.reference.selectItem(at:(reference ?? -1)+1)
        bar.reference.toolTip=bar.reference.titleOfSelectedItem
        bar.subject.removeAllItems()
        let chosen=selected
        for profile in drawnProfiles {
            let index=chosen.firstIndex{$0.url==profile.url} ?? 0
            let letter=WorkPlot.letter(index)
            bar.subject.menu?.addItem(withTitle:letter+" · "+profile.name,action:nil,keyEquivalent:"")
        }
        if referenceDrawn,let referenceName {bar.subject.addItem(withTitle:"Reference · "+referenceName)}
        let index:Int
        switch drawingSubject {
        case .profile(let url):index=drawnProfiles.firstIndex{$0.url==url} ?? 0
        case .reference where referenceDrawn:index=drawnProfiles.count
        default:index=0
        }
        if bar.subject.numberOfItems==0 {bar.subject.addItem(withTitle:"No 3D volume")}
        bar.subject.selectItem(at:index)
        bar.subject.isEnabled=bar.subject.numberOfItems>1
        chooseDrawingSubject()
    }
    @objc private func chooseDrawingSubject(){
        let bar=appearanceBar,index=bar.subject.indexOfSelectedItem
        let profile=drawnProfiles.indices.contains(index) ? drawnProfiles[index]:nil
        let next=profile.map{DrawingSubject.profile($0.url)} ?? (index>=0 && index<solid.count ? .reference:nil)
        if next != drawingSubject {bar.tint.deactivate()}
        drawingSubject=next
        bar.subject.toolTip=bar.subject.titleOfSelectedItem
        for control in [bar.style,bar.paint,bar.tint,bar.opacity] as [NSControl] {control.isEnabled=next != nil}
        guard let name=profile?.name ?? referenceName,next != nil else{
            bar.style.selectedSegment = -1;bar.paint.select(nil)
            bar.style.setAccessibilityLabel("Drawing style");bar.paint.setAccessibilityLabel("Color")
            bar.tint.setAccessibilityLabel("Single color");bar.opacity.setAccessibilityLabel("Opacity")
            return
        }
        let slot=profile.flatMap{p in selected.firstIndex{$0.url==p.url}} ?? 0
        let look=profile.map{self.look(for:$0.url,at:slot)} ?? referenceLook
        bar.style.setAccessibilityLabel("Drawing style for "+name);bar.paint.setAccessibilityLabel("Color for "+name)
        bar.tint.setAccessibilityLabel("Single color for "+name);bar.opacity.setAccessibilityLabel("Opacity of "+name)
        bar.style.selectedSegment=look.style.rawValue
        let other=profile != nil && comparesPair ? drawnProfiles[1-index].name:nil
        let comparison=solid.count>drawnProfiles.count && profile != nil ? referenceName:other
        let canCompare=comparison != nil
        bar.paint.item(at:2)?.isEnabled=canCompare
        bar.paint.toolTip=comparison.map{"Difference compares this gamut with "+$0+". Orange falls short and blue extends farther."} ?? "Choose a second profile or a reference to compare gamut boundaries."
        bar.paint.item(at:2)?.toolTip=bar.paint.toolTip
        var color=profile == nil ? Self.referenceGrey:WorkPlot.color(slot)
        switch look.paint {
        case .own:bar.paint.selectItem(at:0)
        case .single(let tint):color=tint;bar.paint.selectItem(at:1)
        case .difference:bar.paint.selectItem(at:canCompare ? 2:0)
        }
        bar.tint.color=color
        bar.updateOpacity(look.opacity)
    }
    private func look(for url:URL,at index:Int)->SolidLook {
        looks[url] ?? (index==0 ? SolidLook():SolidLook(style:.wireframe,paint:.single(WorkPlot.color(index))))
    }
    private var comparesPair:Bool {reference==nil && drawnProfiles.count==2 && selected.count==2}
    private func restyle(_ change:(inout SolidLook)->Void){
        let index=appearanceBar.subject.indexOfSelectedItem
        switch drawingSubject {
        case .profile(let url):
            guard let slot=selected.firstIndex(where:{$0.url==url}) else{return}
            var updated=look(for:url,at:slot)
            change(&updated);looks[url]=updated;solid.apply(updated,color:WorkPlot.color(slot),to:index)
        case .reference:
            change(&referenceLook);solid.apply(referenceLook,color:Self.referenceGrey,to:index)
        case nil:break
        }
    }
    @objc private func chooseStyle(_ sender:NSSegmentedControl){restyle{$0.style=SolidLook.Style(rawValue:sender.selectedSegment) ?? .both}}
    @objc private func chooseOpacity(_ sender:NSSlider){
        restyle{$0.opacity=sender.doubleValue};appearanceBar.updateOpacity(sender.doubleValue)
    }
    @objc private func choosePaint(_ sender:NSPopUpButton){
        let paint:SolidLook.Paint
        switch sender.indexOfSelectedItem {
        case 0:paint = .own
        case 1:paint = .single(appearanceBar.tint.color)
        case 2 where sender.selectedItem?.isEnabled==true:paint = .difference
        default:return
        }
        restyle{$0.paint=paint}
        if paint == .difference {redraw();return}
        result.stringValue=solidLine(selected)
    }
    /// Picking a color is itself the choice to draw in one color.
    @objc private func chooseTint(_ sender:NSColorWell){
        appearanceBar.paint.selectItem(at:1)
        restyle{$0.paint = .single(sender.color)}
        result.stringValue=solidLine(selected)
    }
    @objc private func chooseReference(_ sender:NSPopUpButton){reference=sender.indexOfSelectedItem>0 ? sender.indexOfSelectedItem-1:nil;redraw();selectionChanged?()}
}

private final class InspectorFigures:NSStackView {
    private struct Row {
        let stack:NSStackView,caption:NSTextField,value:NSTextField
        let captionWidth:CGFloat,valueWidth:CGFloat
        let inlineWidth:NSLayoutConstraint,stackedWidths:[NSLayoutConstraint]
    }
    private var rows=[Row]()
    private let columnGap:CGFloat=10

    init(_ figures:[(String,String)]) {
        super.init(frame:.zero)
        orientation = .vertical;alignment = .leading;spacing=6
        for (name,text) in figures {
            let caption=NSTextField(wrappingLabelWithString:name),value=NSTextField(wrappingLabelWithString:text)
            caption.font = .preferredFont(forTextStyle:.footnote);caption.textColor=WorkspacePalette.paneCaption
            value.font = .monospacedDigitSystemFont(ofSize:NSFont.preferredFont(forTextStyle:.body).pointSize,weight:.regular)
            value.isSelectable=true;value.setAccessibilityLabel(name+": "+text)
            for field in [caption,value] {field.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)}
            let row=workStack([caption,value],vertical:true);row.spacing=2;row.distribution = .fill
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
    func fields(in row:Int)->[NSTextField] {[rows[row].caption,rows[row].value]}

    override func setFrameSize(_ size:NSSize) {
        let oldWidth=bounds.width
        super.setFrameSize(size)
        guard oldWidth != size.width,size.width>0 else{return}
        // A long metadata key should not take space away from the shorter rows' values.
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
                row.stack.orientation = .vertical;row.stack.alignment = .leading;row.stack.spacing=2
                NSLayoutConstraint.activate(row.stackedWidths)
            }
        }
    }
}

/// Reserve the palette's measured height so orbiting and zooming always have an unobstructed viewport.
private final class GamutStage:NSView {
    let plot:NSView,bar:GamutAppearanceBar
    init(plot:NSView,bar:GamutAppearanceBar){
        self.plot=plot;self.bar=bar
        super.init(frame:.zero)
        addSubview(plot);addSubview(bar)
    }
    required init?(coder:NSCoder){fatalError()}
    override func layout(){
        super.layout()
        let inset:CGFloat=8
        let width=min(bar.preferredWidth,max(0,bounds.width-2*inset))
        let height=bar.height(for:width)
        bar.frame=NSRect(x:floor((bounds.width-width)/2),y:inset,width:width,height:height)
        let base=bar.frame.maxY+inset
        plot.frame=NSRect(x:0,y:base,width:bounds.width,height:max(0,bounds.height-base))
    }
}
