import AppKit

struct PatchRecipes:Codable,Equatable {
    var colors=[[Int]](),values=[String:String](),spread="",keepDuplicates=false
    struct SampleSource:Codable,Equatable {
        struct Row:Codable,Equatable {
            var rgb:[Double],point:ProofPoint?,alpha:Double?
        }
        var imageDigest:String,profileName:String,profileDigest:String,bits:Int,conversion:String?,rows:[Row]
    }
    var sampled:SampleSource?
    var savedChart:SavedChartRecipes?
    var completeSource:Bool {sampled != nil || savedChart != nil}
    var exportColors:[[Double]] {savedChart?.rows.map(\.normalized) ?? sampled?.rows.map(\.rgb) ?? colors.map{$0.map{Double($0)/255}}}
    var validSampleSource:Bool {
        if let savedChart {return sampled==nil && savedChart.valid && savedChart.rows.map(\.preview)==colors}
        guard let sampled else{return true}
        return sampled.rows.count==colors.count && zip(sampled.rows,colors).allSatisfy { row,color in
            row.rgb.count==3 && row.rgb.allSatisfy{$0.isFinite && (0...1).contains($0)} &&
            row.rgb.map{Int(($0*255).rounded())}==color && (row.alpha.map{(0...1).contains($0)} ?? true)
        }
    }
    mutating func replaceDeviceColors(_ updated:[[Int]],deleting index:Int?) {
        if var source=sampled {
            if let index,source.rows.indices.contains(index) {source.rows.remove(at:index)}
            source.rows=updated.enumerated().map { i,color in
                if source.rows.indices.contains(i),source.rows[i].rgb.map({Int(($0*255).rounded())})==color {return source.rows[i]}
                return SampleSource.Row(rgb:color.map{Double($0)/255},point:nil,alpha:nil)
            }
            sampled=source
        }
        colors=updated
    }
    var fileIdentities:[String:ExternalInputIdentity]?
    mutating func mapFiles(_ map:(String)throws->String) rethrows {
        for key in ["c","C"] {if let path=values[key],!path.isEmpty{values[key]=try map(path)}}
    }
    static func validateFile(_ url:URL,key:String)throws {
        if key=="c" {
            guard try WorkICC(url).space=="RGB " else{throw WorkError("Choose an RGB ICC profile for “Preconditioning profile”.")}
        }else if try WorkTable.read(url,indexOnly:true).first?.kind != "CAL" {
            throw WorkError("Choose an ArgyllCMS calibration curve (.cal).")
        }
    }
    mutating func keepSelectedInputs(in folder:URL)throws {
        var paths=values,copies=[URL]()
        do {
            for key in ["c","C"] {
                guard let path=values[key],let identity=fileIdentities?[key] else{continue}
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
    static let weights=[("N","Neutral emphasis"),("V","Dark emphasis"),("p","Device power"),("l","Ink limit (%)"),("T","Spacer ink limit (%)"),("a","Distribution angle"),("A","Perceptual adaptation"),("F","Lab sphere (L,a,b,r)")]
    func arguments(build:Int,gray:Int,verifyInputs:Bool=true)throws->[String] {
        let base=ArgyllSpread.arguments(build:build,graySteps:gray)
        var args=base.filter{item in !["e","B"].contains{key in values[key]?.isEmpty==false && item.hasPrefix("-"+key)}}
        for (key,_) in Self.counts+Self.weights where values[key]?.isEmpty==false {
            let text=values[key]!
            if Self.counts.contains(where:{$0.0==key}) {
                guard let count=Int(text),(0...100000).contains(count) else{throw WorkError("Enter a whole patch count for -"+key)}
                let limit=key=="m" ? 47:key=="b" ? 38:key=="M" ? 131:100000
                guard count<=limit else{throw WorkError("This step count exceeds the 100,000-patch design limit.")}
            }else if key=="F" {
                let fields=text.split(separator:",",omittingEmptySubsequences:false)
                let parts=fields.compactMap{Double($0.trimmingCharacters(in:.whitespaces))}
                guard fields.count==4,parts.count==4,parts.allSatisfy(\.isFinite),parts[3]>0 else{throw WorkError("Enter four numbers for “Lab sphere (L,a,b,r)”, with a positive radius.")}
            }else{guard let number=Double(text),number.isFinite else{throw WorkError("Enter a numeric value for -"+key)}}
            args.append("-"+key+text)
        }
        for key in ["c","C"] {if let file=values[key],!file.isEmpty {
            let url=URL(fileURLWithPath:file)
            guard FileManager.default.fileExists(atPath:url.path) else{throw WorkError("Could not find “"+url.lastPathComponent+"”. Use “Locate…” in “Patch recipes”.")}
            if verifyInputs {
                if let identity=fileIdentities?[key] {try identity.verify(url)}
                else {try Self.validateFile(url,key:key)}
            }
            args += ["-"+key,file]
        }}
        if !spread.isEmpty {args.append("-"+spread)}
        if keepDuplicates{args.append("-U")}
        for key in ["G","w","W"] where values[key]=="1" {args.append("-"+key)}
        return args
    }
    func minimumBuild(gray:Int,build:Int)throws->Int {
        let fm=FileManager.default,folder=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:folder,withIntermediateDirectories:false)
        defer{try? fm.removeItem(at:folder)}
        let minimum=min(2,max(1,build))
        var args=try arguments(build:max(minimum,gray),gray:gray).filter{!$0.hasPrefix("-f") && !["-G","-w","-W"].contains($0)}
        args += ["-f"+String(minimum),"Fixed"]
        _=try runLayoutTool(argyllTool("targen"),in:folder,arguments:args)
        guard let table=try WorkTable.read(folder.appendingPathComponent("Fixed.ti1"),indexOnly:true).first,!table.rows.isEmpty else{throw WorkError("Argyll returned no printable colors for these settings.")}
        return table.rows.count
    }
    static func edit(_ mix:Self,gray:Int,in window:NSWindow,apply:@escaping(Self,Int)->Void) {
        let sheet=NSPanel(contentRect:.zero,styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        sheet.title="Patch recipes"
        let ok=WorkButton("Apply"){[weak sheet] in if let sheet{sheet.sheetParent?.endSheet(sheet,returnCode:.OK)}}
        let cancel=WorkButton("Cancel"){[weak sheet] in if let sheet{sheet.sheetParent?.endSheet(sheet,returnCode:.cancel)}}
        ok.keyEquivalent="\r";cancel.keyEquivalent="\u{1b}"
        let chooser=NSPopUpButton()
        let methods=[("","Optimized full spread"),("t","Incremental far point"),("r","Device random"),("R","Perceptual random"),("q","Device quasi-random"),("Q","Perceptual quasi-random"),("i","Device body-centered"),("I","Perceptual body-centered")]
        chooser.addItems(withTitles:methods.map(\.1));chooser.selectItem(at:methods.firstIndex{$0.0==mix.spread} ?? 0)
        var fields=[String:LiveTextField](),rows=[[NSView]](),files=mix
        var refreshGate:(()->Void)?
        let grayField=LiveTextField(string:String(gray))
        grayField.setAccessibilityLabel("Equal RGB gray steps");chooser.setAccessibilityLabel("Spread method")
        rows.append([label("Equal RGB gray steps"),grayField]);rows.append([label("Spread method"),chooser])
        for (key,title) in counts+weights+[("c","Preconditioning profile"),("C","Calibration file")] {
            let field=LiveTextField(string:mix.values[key] ?? "");field.placeholderString="Argyll default";fields[key]=field
            if ["c","C"].contains(key) {
                let row=ExternalInputRow(path:field.stringValue,identity:mix.fileIdentities?[key],title:title,extensions:key=="c" ? ["icc","icm"]:["cal"],validate:{try Self.validateFile($0,key:key)},changed:{url,identity in
                    field.stringValue=url.path;files.fileIdentities=(files.fileIdentities ?? [:]).merging([key:identity]){_,new in new}
                    refreshGate?();return url
                },cleared:{
                    field.stringValue="";files.fileIdentities?[key]=nil;refreshGate?()
                })
                rows.append([label(title),row])
            }else{field.setAccessibilityLabel(title);rows.append([label(title),field])}
        }
        let duplicates=NSButton(checkboxWithTitle:"Keep duplicate generated patches",target:nil,action:nil);duplicates.state=mix.keepDuplicates ? .on:.off
        let toggles=[("G","Higher-quality optimized points"),("w","Write Lab diagnostic plot"),("W","Write device RGB diagnostic plot")].map{key,title in
            let button=NSButton(checkboxWithTitle:title,target:nil,action:nil);button.state=mix.values[key]=="1" ? .on:.off
            return (key,button)
        }
        rows += toggles.map{[NSGridCell.emptyContentView,$0.1]}
        rows.append([NSGridCell.emptyContentView,duplicates])
        let grid=NSGridView(views:rows);grid.column(at:0).xPlacement = .trailing;grid.column(at:1).width=280
        let form=workStack([grid,NSView()],vertical:true)
        form.edgeInsets = .init(top:4,left:4,bottom:4,right:4);form.spacing=0
        let scroll=inspectorStageViewport(form)
        func value()->Self{var m=files;if m.fileIdentities?.isEmpty==true {m.fileIdentities=nil};m.values=fields.mapValues(\.stringValue).filter{!$0.value.isEmpty};for (key,button) in toggles where button.state == .on {m.values[key]="1"};m.keepDuplicates=duplicates.state == .on;m.spread=methods[chooser.indexOfSelectedItem].0;return m}
        let gated=formGate(scroll,confirm:ok,watching:Array(fields.values)+[grayField]){
            guard let g=Int(grayField.stringValue),(0...100000).contains(g),g != 1 else{return "Choose zero or at least two gray steps."}
            do{_=try value().arguments(build:48,gray:g,verifyInputs:false);return nil}catch{return error.localizedDescription}
        }
        refreshGate=gated.refresh
        let explanation=NSTextField(wrappingLabelWithString:"Apply keeps a project copy of each selected file. Use Locate… to reconnect an original file or Choose… to select a replacement.")
        let footer=workStack([NSView(),cancel,ok])
        let body=workStack([inspectorHeading(sheet.title),explanation,gated.view,footer],vertical:true)
        body.edgeInsets = .init(top:16,left:16,bottom:16,right:16)
        sheet.contentView=body
        for view in [explanation,gated.view,footer] {view.widthAnchor.constraint(equalTo:body.widthAnchor,constant:-32).isActive=true}
        let width=ceil(form.fittingSize.width)+32+NSScroller.scrollerWidth(for:.regular,scrollerStyle:.legacy)
        sheet.contentMinSize=NSSize(width:width,height:280)
        sheet.fitOpeningContent(NSSize(width:width,height:form.fittingSize.height+150),relativeTo:window)
        sheet.initialFirstResponder=grayField;sheet.defaultButtonCell=ok.cell as? NSButtonCell
        window.beginSheet(sheet){result in refreshGate=nil;if result == .OK {apply(value(),grayField.integerValue)}}
    }
}
