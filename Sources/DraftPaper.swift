import Foundation

enum LayoutNumber {
    static func canonical(_ raw:String,locale:Locale = .current)->String? {
        let text=raw.trimmingCharacters(in:.whitespaces)
        let value=locale.decimalSeparator=="," ? text.replacingOccurrences(of:",",with:"."):text
        guard !value.isEmpty,value.utf8.allSatisfy({$0==46 || (48...57).contains($0)}),
              value.filter({$0=="."}).count<=1,Double(value)?.isFinite==true else{return nil}
        return value
    }

    static func millimeters(_ raw:String,locale:Locale = .current)->String? {
        guard let text=canonical(raw,locale:locale),
              let inches=Decimal(string:text,locale:Locale(identifier:"en_US_POSIX")) else{return nil}
        let result=NSDecimalNumber(decimal:inches*Decimal(254)/10).stringValue
        return Double(result)?.isFinite==true ? result:nil
    }
}

extension ImportedTargetDesign {
    fileprivate func verifiedLayout()throws->TargetPreset? {
        guard let preset=try recordedPreset() else{return nil}
        guard try OpenWork.stream(url).digest==file.digest else{throw WorkError("The selected measurement reference has changed.")}
        return preset
    }

    func verifiedPaper()throws->DraftPaper? {
        try verifiedLayout().flatMap(DraftPaper.init)
    }

    func stockSummary(_ table:WorkTable)->String {
        do {
            if let paper=try verifiedPaper() {return "Stock · "+paper.description}
        }catch{return "Saved paper could not be verified"}
        if let size=table.metadata["PAPER_SIZE"] {return "Chart area · "+size.replacingOccurrences(of:"x",with:" × ")+" mm · stock unknown"}
        return "Stock size unknown"
    }
}

final class ChartPaperCache {
    private struct Member:Equatable {
        let url:URL,digest:String?,stamp:LinkedAsset.Stamp?
    }
    private let queue=DispatchQueue(label:"Lightpress chart paper",qos:.userInitiated)
    private var verified=[UUID:([Member],DraftPaper.Selection)]()

    func read(_ design:ImportedTargetDesign,then:@escaping (DraftPaper.Selection)->Void) {
        queue.async { [self] in
            let id=design.file.id
            let files=[(design.file,design.url)]+design.companions.filter{["preset.json","SHA256SUMS"].contains($0.0.name)}
            func snapshot()->[Member] {files.map{Member(url:$1,digest:$0.digest,stamp:LinkedAsset.Stamp($1))}}
            let before=snapshot()
            if let (prior,value)=verified[id],before==prior {then(value);return}
            let result=DraftPaper.Selection(design)
            if result.paper != nil,before.allSatisfy({$0.stamp != nil}),before==snapshot() {verified[id]=(before,result)}
            else{verified[id]=nil}
            then(result)
        }
    }
}

struct DraftPaper:Equatable {
    enum Feed:String {case sheets,roll}
    struct Size:Equatable {
        let width:String,length:String
        init?(_ w:String?,_ h:String?) {
            guard let w,let h,let width=LayoutNumber.canonical(w),let length=LayoutNumber.canonical(h),
                  let x=Double(width),let y=Double(length),(30...2500).contains(x),(30...3000).contains(y) else{return nil}
            self.width=width;self.length=length
        }
        var description:String {
            dimensionValue(Double(width)!)+" × "+dimensionValue(Double(length)!)+" mm"
        }
        func matches(_ index:Int)->Bool {
            guard SheetSizePresets.sizes.indices.contains(index) else{return false}
            let size=SheetSizePresets.sizes[index]
            return Double(width)==size.width && Double(length)==size.height
        }
    }

    private(set) var feed:Feed?
    private(set) var sheet=Size("297","420")!,roll=Size("609.6","515")!
    private(set) var stock=0
    private var unassigned:Size?
    private static let key="paper.v1."
    static var unconfirmed:Self {
        var paper=Self()
        paper.feed=nil
        return paper
    }
    var missingSize:Bool {feed==nil && unassigned==nil}
    static let instructions="Choose Sheets or Roll in Media and confirm the paper dimensions."
    var current:Size {unassigned ?? (feed == .roll ? roll:sheet)}
    var index:Int {feed == .roll ? 1:(feed == .sheets ? 0:2)}
    var description:String {
        if missingSize {return "Paper size unavailable"}
        let size=current.description
        if feed == .roll {return "Roll · "+size+" · "+dimensionValue(Double(current.width)!/25.4)+" in wide"}
        if feed == .sheets {return (current.matches(stock) ? SheetSizePresets.sizes[stock].name:"Custom sheet")+" · "+size}
        return "Unconfirmed feed · "+size
    }

    init(){feed = .sheets}
    init?(_ settings:TargetPreset) {
        let fields=settings.fields,menus=settings.menus
        let prefix=Self.key
        let priorSheet=Size(fields[prefix+"sheetWidth"],fields[prefix+"sheetLength"])
        let priorRoll=Size(fields[prefix+"rollWidth"],fields[prefix+"rollLength"])
        sheet=priorSheet ?? sheet
        roll=priorRoll ?? roll
        if let saved=fields[prefix+"feed"] {feed=Feed(rawValue:saved)}
        else if menus["feed"]==0 {feed = .sheets}
        else if menus["feed"]==1 {feed = .roll}
        let previous=feed == .sheets ? priorSheet:(feed == .roll ? priorRoll:nil)
        guard let size=Size(fields["width"],fields["height"]) ?? previous else{return nil}
        let stored=fields[prefix+"sheetName"].flatMap{SheetSizePresets.titles.firstIndex(of:$0)}
        let requested=stored ?? menus["stock"] ?? SheetSizePresets.customIndex
        switch feed {
        case .sheets:sheet=size
        case .roll:roll=size
        case nil:unassigned=size
        }
        stock=sheet.matches(requested) ? requested:SheetSizePresets.customIndex
    }

    struct Selection {
        let paper:DraftPaper?,detail:String
        var title:String {paper?.description ?? "Stock unavailable"}
        init(_ selected:ImportedTargetDesign) {
            self.init(selected,Result{try selected.verifiedLayout()})
        }
        fileprivate init(_ selected:ImportedTargetDesign,_ result:Result<TargetPreset?,Error>) {
            do {
                paper=try result.get().flatMap(DraftPaper.init)
                if let paper {detail="Selected target · "+selected.file.name+" · "+paper.description}
                else{detail="No stock size recorded for "+selected.file.name+"."}
            }catch{
                paper=nil
                detail="Couldn’t verify paper for "+selected.file.name+". Use New Layout from This Target to locate its files."
            }
        }
    }

    struct Note {
        var draft=""
        var selected:Selection?
        var text:String {[draft,selected?.detail ?? ""].filter{!$0.isEmpty}.joined(separator:"\n")}
    }

    struct Opening {
        var paper:DraftPaper,note:Note
        fileprivate var layout:TargetPreset?
        fileprivate var keepEdits=false

        func apply(to draft:inout TargetPreset) {
            if let layout {
                // A new plan can reuse verified placement without inheriting the sender’s sources, color precision or curve
                var fields=["margin","seed","x","y","dpi"]
                var menus=["cuts","direction","order","labels","format","marginMode","compression"]
                let reader=draft.menus["instrument"]
                if !keepEdits || reader==nil || reader==layout.menus["instrument"] {
                    fields+=["span","scale","gapScale"]
                    if !keepEdits || draft.fields["scale"]==nil {fields+=["length","across"]}
                    menus+=["instrument","condition","guide","clip","packing","recognition","gap"]
                }
                for key in fields where !keepEdits || draft.fields[key]==nil {
                    if let value=layout.fields[key] {draft.fields[key]=value}
                }
                for key in menus where !keepEdits || draft.menus[key]==nil {
                    if let value=layout.menus[key] {draft.menus[key]=value}
                }
                if !keepEdits {
                    draft.rulerSpan=layout.rulerSpan
                    draft.manualSpan=layout.manualSpan
                    draft.menus["basis"]=0
                }
            }
            ChartReaderSettings.completePatchSize(in:&draft)
            paper.apply(to:&draft)
        }
    }

    static func opening(_ project:ProfileProject,selected:ImportedTargetDesign?)->Opening {
        var note=Note()
        var verified:TargetPreset?
        if let selected {
            let result=Result{try selected.verifiedLayout()}
            note.selected=Selection(selected,result)
            verified=try? result.get()
        }
        if let existing=project.layout.flatMap(Self.init) {
            note.draft="Editable draft · "+existing.description
            if existing.feed==nil {note.draft+=" · "+instructions}
            if project.layout?.menus["instrument"]==nil,verified?.menus["instrument"] != nil,
               let recorded=note.selected?.paper,existing.feed != nil,existing.feed==recorded.feed,
               Double(existing.current.width)==Double(recorded.current.width),Double(existing.current.length)==Double(recorded.current.length) {
                return Opening(paper:existing,note:note,layout:verified,keepEdits:true)
            }
            return Opening(paper:existing,note:note)
        }
        if let recorded=note.selected?.paper,let selected {
            note.draft="Draft layout from "+selected.file.name
            if (verified?.menus["cal"] ?? 0)>0 {
                note.draft+=" · Use New Layout from This Target to restore its patches and calibration."
            }
            if recorded.feed==nil {note.draft+=" · "+instructions}
            return Opening(paper:recorded,note:note,layout:verified,keepEdits:project.layout != nil)
        }
        let previous=project.previousTargetDrafts?.isEmpty==false
        guard project.layout != nil || selected != nil || previous || !project.targets.isEmpty || project.chart != nil || project.activeTarget != nil else {
            return Opening(paper:Self(),note:note)
        }
        note.draft="The saved paper size is unavailable."
        if previous {note.draft+=" See Presets → Project drafts."}
        note.draft+=" "+instructions
        return Opening(paper:.unconfirmed,note:note)
    }

    mutating func remember(width:String,length:String,stock:Int) {
        guard let size=Size(width,length) else{return}
        switch feed {
        case .roll:roll=size
        case .sheets:sheet=size;self.stock=size.matches(stock) ? stock:SheetSizePresets.customIndex
        case nil:unassigned=size
        }
    }
    mutating func select(_ newFeed:Feed) {
        feed=newFeed
        if let size=unassigned {
            unassigned=nil
            remember(width:size.width,length:size.length,stock:SheetSizePresets.customIndex)
        }
    }
    func store(fields:inout [String:String],menus:inout [String:Int],restoreSize:Bool=true) {
        // Recipe edits copy these fields and menus, including each feed’s saved dimensions
        let prefix=Self.key
        fields[prefix+"feed"]=feed?.rawValue ?? "unknown"
        fields[prefix+"sheetName"]=SheetSizePresets.titles[stock]
        fields[prefix+"sheetWidth"]=sheet.width;fields[prefix+"sheetLength"]=sheet.length
        fields[prefix+"rollWidth"]=roll.width;fields[prefix+"rollLength"]=roll.length
        if restoreSize {
            fields["width"]=missingSize ? "":current.width
            fields["height"]=missingSize ? "":current.length
        }
        menus["feed"]=index;menus["stock"]=feed == .sheets ? stock:SheetSizePresets.customIndex
        if feed==nil || ((menus["basis"] ?? 0) != 0 && menus["basis"] != index+1) {menus["basis"]=0}
    }
    func apply(to preset:inout TargetPreset) {
        store(fields:&preset.fields,menus:&preset.menus)
    }
}
