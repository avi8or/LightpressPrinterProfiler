import AppKit

struct PatchRecipes:Codable,Equatable {
    private var legacyColors:[[Int]]?
    var values=[String:String](),spread="",keepDuplicates=false
    // Omit "colors" so older readers reject mixed drafts instead of losing their sources
    var sources:PatchSources? {didSet{if sources != nil {legacyColors=nil}}}
    private enum CodingKeys:String,CodingKey {
        case legacyColors="colors",values,spread,keepDuplicates,sampled,savedChart,fileIdentities,sources
    }
    init(colors:[[Int]]=[],values:[String:String]=[:],spread:String="",keepDuplicates:Bool=false) {
        legacyColors=colors;self.values=values;self.spread=spread;self.keepDuplicates=keepDuplicates
    }
    init(from decoder:Decoder)throws {
        let data=try decoder.container(keyedBy:CodingKeys.self)
        values=try data.decode([String:String].self,forKey:.values)
        spread=try data.decode(String.self,forKey:.spread)
        keepDuplicates=try data.decode(Bool.self,forKey:.keepDuplicates)
        fileIdentities=try data.decodeIfPresent([String:ExternalInputIdentity].self,forKey:.fileIdentities)
        if data.contains(.sources) {
            let list=try data.decode(PatchSources.self,forKey:.sources)
            guard !data.contains(.legacyColors),!data.contains(.sampled),!data.contains(.savedChart),list.valid else{
                throw WorkError("This draft contains damaged or unsupported patch sources. Open the original draft or use a newer version of Lightpress.")
            }
            sources=list
        }else{
            legacyColors=try data.decode([[Int]].self,forKey:.legacyColors)
            sampled=try data.decodeIfPresent(SampleSource.self,forKey:.sampled)
            savedChart=try data.decodeIfPresent(SavedChartRecipes.self,forKey:.savedChart)
        }
    }
    var colors:[[Int]] {
        get {legacyColors ?? sources?.items.flatMap{$0.rows.map(\.preview)} ?? []}
        set {sources=nil;legacyColors=newValue}
    }
    var addedCount:Int {legacyColors?.count ?? sources?.count ?? 0}
    struct SampleSource:Codable,Equatable {
        struct Row:Codable,Equatable {
            var rgb:[Double],point:ProofPoint?,alpha:Double?
        }
        var imageDigest:String,profileName:String,profileDigest:String,bits:Int,conversion:String?,rows:[Row]
    }
    var sampled:SampleSource?
    var savedChart:SavedChartRecipes?
    var completeSource:Bool {sampled != nil || savedChart != nil || sources?.permitsExactFill==true}
    func diagnosticsOnly(generated:Int,validation:Int,repeats:Int)->Bool {
        // Pixels isolated in a Proof target are diagnostic, but the same samples in a larger design can become fitting data
        sources?.diagnostic==true || (sampled != nil && generated==0 && validation==0 && repeats==0)
    }

    var validSampleSource:Bool {
        if let sources {return legacyColors==nil && sampled==nil && savedChart==nil && sources.valid}
        if let savedChart {return sampled==nil && savedChart.valid && savedChart.rows.map(\.preview)==colors}
        guard let sampled else{return true}
        return sampled.rows.count==colors.count && zip(sampled.rows,colors).allSatisfy { row,color in
            row.rgb.count==3 && row.rgb.allSatisfy{$0.isFinite && (0...1).contains($0)} &&
            row.rgb.map{Int(($0*255).rounded())}==color && (row.alpha.map{(0...1).contains($0)} ?? true)
        }
    }
    var fileIdentities:[String:ExternalInputIdentity]?
    // Argyll’s literal "none" disables a default and must survive path relocation
    private func filePath(_ key:String)->String? {
        guard let path=values[key],!path.isEmpty,path != "none" else{return nil}
        return path
    }
    mutating func mapFiles(_ map:(String)throws->String) rethrows {
        for key in ["c","C"] {if let path=filePath(key){values[key]=try map(path)}}
    }
    static func validateFile(_ url:URL,key:String)throws {
        if key=="c",url.pathExtension.lowercased()=="mpp" {
            guard let model=try WorkTable.read(url).first,model.kind=="MPP",model.metadata["DEVICE_CLASS"]=="OUTPUT",
                  model.metadata["COLOR_REP"]=="iRGB",model.fields.first=="PARAMETER",!model.rows.isEmpty else{
                throw WorkError("Choose a print RGB (iRGB) model printer profile for preconditioning.")
            }
        }else if key=="c" {
            guard try WorkICC(url).space=="RGB " else{throw WorkError("Choose an RGB ICC or print RGB MPP profile for preconditioning.")}
        }else{
            guard let table=try WorkTable.read(url).first,table.metadata["DEVICE_CLASS"]=="OUTPUT",
                  table.metadata["COLOR_REP"]=="iRGB" else{throw WorkError("Choose an iRGB output calibration curve (.cal).")}
            _=try RGBPrintCalibration(table:table)
        }
    }
    mutating func keepSelectedInputs(in folder:URL)throws {
        var paths=values,copies=[URL]()
        do {
            for key in ["c","C"] {
                guard let path=filePath(key),let identity=fileIdentities?[key] else{continue}
                let source=URL(fileURLWithPath:path)
                let copy=try ProjectFolderExport.keepCurve(source,in:folder,identity:identity)
                if copy.standardizedFileURL != source.resolvingSymlinksInPath().standardizedFileURL {copies.append(copy)}
                paths[key]=copy.path
            }
            values=paths
        }catch{
            for copy in copies {try? FileManager.default.removeItem(at:copy.deletingLastPathComponent())}
            throw error
        }
    }
    static let counts=[("e","White patches"),("B","Black patches"),("s","Single-channel steps"),("n","Profile-derived neutral steps"),("m","Cube steps"),("M","Cube surface steps"),("b","Body-centered cube steps")]
    static let inkLimits=0.05...300.0
    static let weights=[("N","Neutral emphasis"),("V","Dark emphasis"),("p","Device power"),("l","Ink limit (%)"),("T","Spacer ink limit (%)"),("a","Distribution angle"),("A","Perceptual adaptation"),("F","Lab sphere (L,a,b,r)")]
    func rawFixedCount(gray:Int,build:Int)throws->Int {
        guard (0...100_000).contains(gray),gray != 1 else{throw WorkError("Choose zero or 2–100,000 gray steps.")}
        let ends=ArgyllSpread.ends(build:build)
        var total=gray,fullCube=false
        for (key,title) in Self.counts {
            let text=values[key] ?? ""
            if text.isEmpty {
                if key=="e" {total+=ends.white}
                if key=="B" {total+=ends.black}
                continue
            }
            let maxInput=key=="m" ? 47:key=="b" ? 38:key=="M" ? 131:100_000
            guard let n=Int(text),(0...maxInput).contains(n) else{
                throw WorkError("“\(title)” accepts whole numbers up to \(maxInput.formatted()). Check the total before filtering.")
            }
            if n==0 {continue}
            guard n>=2 || key=="e" || key=="B" else{throw WorkError("Choose zero or at least two steps for “\(title)”.")}
            switch key {
            case "s":total+=3*n
            case "m":fullCube=true;total+=n*n*n
            case "M":
                guard !fullCube else{throw WorkError("Choose one cube grid. The surface setting would replace the full cube.")}
                total+=n*n*n-(n-2)*(n-2)*(n-2)
            case "b":total+=n*n*n+(n-1)*(n-1)*(n-1)
            default:total+=n
            }
        }
        return total
    }
    func arguments(build:Int,gray:Int,verifyInputs:Bool=true)throws->[String] {
        let raw=try rawFixedCount(gray:gray,build:build)
        if values["c"]=="none" {
            guard values["F"]?.isEmpty != false else{throw WorkError("A Lab sphere needs a device model. Choose Argyll default or a printer profile.")}
            guard filePath("C")==nil else{throw WorkError("targen skips ink-limit calibration when the device model is None. Choose Argyll default or a printer profile.")}
        }
        if raw>100_000,keepDuplicates,values["F"]?.isEmpty != false,values["l"].flatMap(Double.init).map({$0>=300}) ?? true {
            throw WorkError("\(raw.formatted()) fixed samples before filtering exceed the 100,000-patch limit. Allow space for other sources, checks and repeats.")
        }
        guard let level=Int32(values["v"] ?? "1"),level>=0 else{throw WorkError("For the targen log level, enter a whole number starting at 0.")}
        let base=ArgyllSpread.arguments(build:build,graySteps:gray,verbosity:level)
        var args=base.filter{item in !["e","B"].contains{key in values[key]?.isEmpty==false && item.hasPrefix("-"+key)}}
        for (key,title) in Self.counts+Self.weights where values[key]?.isEmpty==false {
            var text=values[key]!
            if Self.counts.contains(where:{$0.0==key}) {
                if (key=="m" || key=="M"),Int(text)==0 {continue}
            }else if key=="F" {
                let fields=text.split(separator:",",omittingEmptySubsequences:false).map{$0.trimmingCharacters(in:.whitespaces)}
                let parts=fields.compactMap(Double.init)
                guard fields.count==4,parts.count==4,parts.allSatisfy(\.isFinite),parts[3]>0 else{throw WorkError("Enter four numbers for “Lab sphere (L,a,b,r)”, with a positive radius.")}
                text=parts.map{value in
                    let number=String(value)
                    return number.hasSuffix(".0") ? String(number.dropLast(2)):number
                }.joined(separator:",")
            }else{
                guard let number=Double(text),number.isFinite else{throw WorkError("Enter a number for “"+title+"”.")}
                switch key {
                case "p" where number<=0:throw WorkError("Device power must be greater than zero.")
                case "l","T":
                    guard Self.inkLimits.contains(number) else{
                        let fallback=key=="T" ? "use the patch ink limit":"use Argyll’s default"
                        throw WorkError("Enter 0.05–300% for “\(title)” or leave it blank to \(fallback). Argyll ignores zero and records limits below 0.05% as 0.0%.")
                    }
                case "A" where !(0...1).contains(number):throw WorkError("Perceptual adaptation ranges from 0 to 1.")
                case "N" where !(0...10).contains(number):throw WorkError("Neutral emphasis ranges from 0 to 10. Argyll recommends 0 to 1.")
                case "V" where !(1...4).contains(number):throw WorkError("Dark emphasis ranges from 1 to 4.")
                case "a" where !(0...0.5).contains(number):throw WorkError("The grid angle ranges from 0 to 0.5.")
                default:break
                }
            }
            args.append("-"+key+text)
        }
        for key in ["c","C"] {
            if values[key]=="none" {args += ["-"+key,"none"];continue}
            guard let file=filePath(key) else{continue}
            let url=URL(fileURLWithPath:file)
            guard FileManager.default.fileExists(atPath:url.path) else{throw WorkError("Could not find “"+url.lastPathComponent+"”. Use “Locate…” in “Patch recipes”.")}
            if verifyInputs {
                if let identity=fileIdentities?[key] {try identity.verify(url)}
                if key=="C" || fileIdentities?[key]==nil {try Self.validateFile(url,key:key)}
            }
            args += ["-"+key,file]
        }
        if !spread.isEmpty {args.append("-"+spread)}
        if keepDuplicates{args.append("-U")}
        for key in ["G","w","W"] where values[key]=="1" {args.append("-"+key)}
        return args
    }
    func minimumBuild(gray:Int,build:Int,job:TaskJournal?=nil)throws->Int {
        if job?.cancellation?.isCancelled==true {throw CancellationError()}
        let fm=FileManager.default,folder=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:folder,withIntermediateDirectories:false)
        defer{try? fm.removeItem(at:folder)}
        let minimum=min(2,max(1,build))
        // A minimal -f request estimates the rows consumed by targen’s fixed patches
        var args=try arguments(build:max(minimum,gray),gray:gray).filter{!$0.hasPrefix("-f") && !["-G","-w","-W"].contains($0)}
        args += ["-f"+String(minimum),"Fixed"]
        _=try runLayoutTool(argyllTool("targen"),in:folder,arguments:args,progress:job?.cancellation,transcript:job?.append)
        guard let table=try WorkTable.read(folder.appendingPathComponent("Fixed.ti1"),indexOnly:true).first,!table.rows.isEmpty else{throw WorkError("Argyll returned no printable colors for these settings.")}
        return table.rows.count
    }
    static func edit(_ mix:Self,gray:Int,in window:NSWindow,apply:@escaping(Self,Int)->Void) {
        let sheet=NSPanel(contentRect:.zero,styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        sheet.title="Patch recipes"
        let ok=WorkButton("Apply"){[weak sheet] in if let sheet{sheet.sheetParent?.endSheet(sheet,returnCode:.OK)}}
        let cancel=WorkButton("Cancel"){[weak sheet] in if let sheet{sheet.sheetParent?.endSheet(sheet,returnCode:.cancel)}}
        ok.keyEquivalent="\r";cancel.keyEquivalent="\u{1b}"
        ok.bezelColor = .controlAccentColor
        let chooser=NSPopUpButton()
        let methods=[("","Optimized full spread"),("t","Incremental far point"),("r","Device random"),("R","Perceptual random"),("q","Device quasi-random"),("Q","Perceptual quasi-random"),("i","Device body-centered"),("I","Perceptual body-centered")]
        chooser.addItems(withTitles:methods.map(\.1));chooser.selectItem(at:methods.firstIndex{$0.0==mix.spread} ?? 0)
        var fields=[String:LiveTextField](),rows=[[NSView]](),files=mix,headings=[Int]()
        func section(_ title:String) {
            let heading=inspectorHeading(title)
            heading.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title3).pointSize,weight:.semibold)
            headings.append(rows.count);rows.append([heading,NSGridCell.emptyContentView])
        }
        var refreshGate:(()->Void)?
        let grayField=LiveTextField(string:String(gray))
        let cube=LivePopUpButton(),surface=(Int(mix.values["M"] ?? "") ?? 0)>0
        cube.addItems(withTitles:["Full cube","Surface only"]);cube.selectItem(at:surface ? 1:0)
        cube.setAccessibilityLabel("Cube sampling");cube.changed={refreshGate?()}
        let estimate=NSTextField(wrappingLabelWithString:"")
        estimate.preferredMaxLayoutWidth=280;estimate.font = .systemFont(ofSize:12)
        estimate.textColor = .secondaryLabelColor
        grayField.setAccessibilityLabel("Equal RGB gray steps");chooser.setAccessibilityLabel("Spread method")
        section("Patch distribution")
        rows.append([label("Equal RGB gray steps"),grayField]);rows.append([label("Spread method"),chooser])
        for (key,title) in counts+weights where key != "M" {
            if key=="N" {
                rows.append([label("Fixed samples"),estimate])
                section("Weights and ink limits")
            }
            let value=mix.values[key=="m" && surface ? "M":key]
            let field=LiveTextField(string:value ?? "");field.placeholderString="Argyll default";fields[key]=field
            if key=="T" {field.placeholderString="Same as patch ink limit"}
            field.setAccessibilityLabel(title)
            if key=="m" {rows.append([label(title),workStack([cube,field])])}
            else{rows.append([label(title),field])}
        }
        section("Reference files")
        let explanation=NSTextField(wrappingLabelWithString:"Apply copies the selected files into this project. Locate finds the original file. Choose replaces it.")
        explanation.preferredMaxLayoutWidth=280;explanation.font = .preferredFont(forTextStyle:.callout);explanation.textColor = .secondaryLabelColor
        rows.append([NSGridCell.emptyContentView,explanation])
        for (key,title) in [("c","Preconditioning profile"),("C","Ink-limit calibration")] {
            let mode=LivePopUpButton(),profile=key=="c"
            let chooseTitle=profile ? "Choose ICC or MPP…":"Choose CAL file…"
            mode.addItems(withTitles:[profile ? "Argyll default":"Use embedded if available","None",chooseTitle])
            mode.setAccessibilityLabel(title)
            mode.toolTip=profile ? "None disables the default device model (-c none).":"None ignores embedded calibration when estimating ink limits (-C none). Set output calibration in Output → Files."
            weak var input:NSGridRow?
            func update(_ mode:LivePopUpButton) {
                let hasFile=files.filePath(key) != nil
                mode.lastItem?.title=hasFile ? (profile ? "Selected profile":"Selected curve"):chooseTitle
                mode.selectItem(at:hasFile ? 2:files.values[key]=="none" ? 1:0)
                input?.isHidden = !hasFile
                refreshGate?()
            }
            let row=ExternalInputRow(path:mix.filePath(key) ?? "",identity:mix.fileIdentities?[key],title:title,extensions:profile ? ["icc","icm","mpp"]:["cal"],validate:{try Self.validateFile($0,key:key)},changed:{url,identity in
                files.values[key]=url.path;files.fileIdentities=(files.fileIdentities ?? [:]).merging([key:identity]){_,new in new}
                update(mode);return url
            },cleared:{
                files.values[key]=nil;files.fileIdentities?[key]=nil;update(mode)
            })
            row.setAccessibilityLabel(title+" file")
            let stack=NSGridView(views:[[mode],[row]])
            stack.rowSpacing=3;stack.xPlacement = .fill;input=stack.row(at:1)
            mode.changed={[weak mode,weak row] in
                guard let mode else{return}
                if mode.indexOfSelectedItem==2 {update(mode);row?.chooseReplacement();return}
                files.values[key]=mode.indexOfSelectedItem==1 ? "none":nil
                files.fileIdentities?[key]=nil;row?.update(path:"",identity:nil);update(mode)
            }
            update(mode);rows.append([label(title),stack])
        }
        section("Generation and diagnostics")
        let level=LiveTextField(string:mix.values["v"] ?? "1")
        level.setAccessibilityLabel("targen log level");level.placeholderString="1";fields["v"]=level
        level.widthAnchor.constraint(equalToConstant:55).isActive=true
        rows.append([label("targen log level"),workStack([level,label("0 off · 1 normal · 2+ detailed",12)])])
        let duplicates=WorkButton("Keep duplicate generated patches"){refreshGate?()}
        duplicates.setButtonType(.switch);duplicates.state=mix.keepDuplicates ? .on:.off
        let toggles=[("G","Higher-quality optimized points"),("w","Write Lab diagnostic plot"),("W","Write device RGB diagnostic plot")].map{key,title in
            let button=NSButton(checkboxWithTitle:title,target:nil,action:nil);button.state=mix.values[key]=="1" ? .on:.off
            return (key,button)
        }
        rows += toggles.map{[NSGridCell.emptyContentView,$0.1]}
        rows.append([NSGridCell.emptyContentView,duplicates])
        for field in Array(fields.values)+[grayField] {
            field.alignment = .right;field.font = .monospacedDigitSystemFont(ofSize:13,weight:.regular)
        }
        let grid=NSGridView(views:rows);grid.column(at:0).xPlacement = .leading;grid.column(at:1).width=280;grid.column(at:1).xPlacement = .fill
        grid.rowSpacing=8;grid.columnSpacing=12
        for index in rows.indices {
            if headings.contains(index) {
                grid.mergeCells(inHorizontalRange:NSRange(location:0,length:2),verticalRange:NSRange(location:index,length:1))
                if index>0 {grid.row(at:index).topPadding=12}
            }else if let field=rows[index][0] as? NSTextField {field.textColor = .secondaryLabelColor}
        }
        let form=workStack([grid,NSView()],vertical:true)
        form.edgeInsets = .init(top:4,left:4,bottom:4,right:4);form.spacing=0
        let scroll=inspectorStageViewport(form)
        func value()->Self {
            var m=files
            if m.fileIdentities?.isEmpty==true {m.fileIdentities=nil}
            for (key,field) in fields {m.values[key]=field.stringValue.isEmpty ? nil:field.stringValue}
            m.values["M"]=nil
            if cube.indexOfSelectedItem==1 {m.values["M"]=m.values.removeValue(forKey:"m")}
            if m.values["v"]=="1" {m.values["v"]=nil}
            for (key,button) in toggles {m.values[key]=button.state == .on ? "1":nil}
            m.keepDuplicates=duplicates.state == .on;m.spread=methods[chooser.indexOfSelectedItem].0;return m
        }
        let gated=formGate(scroll,confirm:ok,watching:Array(fields.values)+[grayField]){
            estimate.stringValue="—"
            guard let g=Int(grayField.stringValue),(0...100000).contains(g),g != 1 else{return "Choose zero or at least two gray steps."}
            if let raw=try? value().rawFixedCount(gray:g,build:48) {
                estimate.stringValue="\(raw.formatted()) before filtering. The 100,000 total includes sources and reserves."
            }
            do{_=try value().arguments(build:48,gray:g,verifyInputs:false);return nil}catch{return error.localizedDescription}
        }
        refreshGate=gated.refresh
        let title=inspectorHeading(sheet.title)
        title.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title2).pointSize,weight:.semibold)
        let footer=workStack([NSView(),cancel,ok])
        let body=workStack([title,gated.view,footer],vertical:true)
        body.edgeInsets = .init(top:16,left:16,bottom:16,right:16)
        sheet.contentView=body
        for view in [gated.view,footer] {view.widthAnchor.constraint(equalTo:body.widthAnchor,constant:-32).isActive=true}
        let width=ceil(form.fittingSize.width)+32+NSScroller.scrollerWidth(for:.regular,scrollerStyle:.legacy)
        sheet.contentMinSize=NSSize(width:width,height:280)
        sheet.fitOpeningContent(NSSize(width:width,height:form.fittingSize.height+150),relativeTo:window)
        sheet.initialFirstResponder=grayField;sheet.defaultButtonCell=ok.cell as? NSButtonCell
        window.beginSheet(sheet){result in refreshGate=nil;if result == .OK {apply(value(),grayField.integerValue)}}
    }
}
