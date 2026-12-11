import AppKit

enum SupplementalChartDialog {
    private static let instruments=[("3p","i1Pro 3 Plus"),("i1","i1Pro"),("CM","ColorMunki"),("SS","SpectroScan"),("20","DTP20"),("22","DTP22"),("41","DTP41"),("51","DTP51")]
    private struct PaperLayout:Equatable {
        let width,height,margin:Double
        let instrument:String
        let sixteenBit:Bool

        func capacity()throws->Int {
            try TargetExport.supplementalSheetCapacity(width:width,height:height,margin:margin,instrument:instrument,sixteenBit:sixteenBit)
        }
    }

    static func checkCalibration(_ tables:[WorkTable],preset:TargetPreset?=nil,commands:[[String]]=[],chartName:String?=nil)throws {
        let flags=commands.filter{line in
            (line.first as NSString?)?.lastPathComponent=="printtarg" && (chartName == nil || line.last==chartName)
        }.flatMap{$0.dropFirst()}
        guard (preset?.menus["cal"] ?? 0)==0,!tables.contains(where:{$0.kind=="CAL"}),
              !flags.contains(where:{$0.hasPrefix("-K") || $0.hasPrefix("-I")}) else{
            throw WorkError("This condition uses external channel calibration. Prepare the supplemental target with the original verified calibration file and its apply/embed or embed-only mode. Print through the recorded path and import that target and its readings.")
        }
    }
    static func priorRecipes(_ design:ImportedTargetDesign)throws->PriorDeviceRecipes {
        let tables=try WorkTable.read(design.url)
        guard let chart=tables.first,design.file.digest.map({$0==chart.sourceDigest}) ?? true,let rgb=chart.indices(rgbFields) else{throw WorkError("A registered RGB target differs from its saved record.")}
        var work=OpenWork(record:WorkRecord(name:design.file.name,files:[design.file]),urls:[design.file.id:design.url])
        for (file,url) in design.companions where work.urls[file.id]==nil{work.record.files.append(file);work.urls[file.id]=url}
        var companions=design.companions.map{$0.0}
        for url in design.pages where !work.urls.values.contains(url){companions.append(work.add(url))}
        work.depend(design.file,on:companions)
        if design.requiresRoles{work.record.requiredRoleTargets=[design.file.id]}
        let preset=try design.companions.first(where:{$0.0.name=="preset.json"}).map{try JSONDecoder().decode(TargetPreset.self,from:Data(contentsOf:$0.1))}
        let commands=try design.companions.first(where:{$0.0.name=="commands.json"}).map{try JSONDecoder().decode([[String]].self,from:Data(contentsOf:$0.1))} ?? []
        try checkCalibration(tables,preset:preset,commands:commands,chartName:design.url.deletingPathExtension().lastPathComponent)
        let precision=try work.patchPlan(design.file,table:chart,target:design.file).precision
        let nominal=try chart.rows.map{row->[Double] in
            guard let values=chart.values(row,rgb),values.allSatisfy({(0...100).contains($0)}) else{throw WorkError("Invalid printer RGB values in "+design.file.name)}
            return values.map{$0/100}
        }
        return PriorDeviceRecipes(nominal,precision:precision)
    }

    /// What a chart's recipes are chosen from: the fit's recipes, everything printed since, the raster's precision,
    /// and the hashes that tie the chart to its profile and fit.
    typealias Design=(_ fit:PriorDeviceRecipes,_ printed:[[Double]],_ encoding:TargetEncoding,_ profileSHA256:String,_ fitSHA256:String?)throws->SupplementalTarget

    /// Refinement and wanted-color charts supply their recipes before this sheet asks for the print layout.
    static func present(inspector w:WorkInspector,profile:WorkFile,selected:[[Double]]?,preset:TargetPreset?,projectID:UUID?=nil,projectName:String?=nil,projectFolder:URL?=nil,condition:[String:String],
                        earlier:[ImportedTargetDesign],refinement:(summary:String,design:Design)?=nil,wanted:(summary:String,design:Design)?=nil,saved:@escaping(URL,@escaping(Bool)->Void)->Void)throws {
        let settled=refinement ?? wanted
        let profileHash=try OpenWork.stream(w.work.url(profile)).digest
        let input=w.file(w.work.record.buildInputs[profile.id.uuidString])
        let fitTables:[WorkTable]
        if let input{fitTables=try WorkTable.read(w.work.url(input))}
        else if let embedded=try w.profile(profile).training{fitTables=(try? WorkTable.read(embedded)) ?? []}
        else{fitTables=[]}
        try checkCalibration(fitTables,preset:preset)
        var nominal=[[Double]](),fitHash:String?
        if let table=fitTables.first,table.metadata["DEVICE_CLASS"]=="OUTPUT",let mapping=ColumnMap.standard(table),mapping.device.count==3{
            nominal=try mapping.samples(table).map(\.rgb);fitHash=table.sourceDigest
        }else if input != nil{throw WorkError("The candidate fit input is unreadable.")}
        let provenance=w.work.record.candidateFits?[profile.id.uuidString]
        let fit=PriorDeviceRecipes(nominal,precision:provenance?.precision ?? PatchPrecision())
        var previouslyPrinted=[[Double]]()
        var charts=earlier
        let rawID=provenance?.source ?? input?.id
        let joined=rawID.flatMap{w.work.record.joinedCuts?[$0.uuidString]}
        let assigned=rawID.flatMap{w.work.record.targets[$0.uuidString]}.flatMap(UUID.init(uuidString:))
        let associated=Set(([provenance?.chart,assigned]+(joined?.members.map{Optional($0.chart)} ?? [])).compactMap{$0})
        for id in associated {
            guard let chart=w.file(id),!charts.contains(where:{$0.file.digest != nil && $0.file.digest==chart.digest}) else{continue}
            try w.work.bindChartArtifacts(chart)
            let current=w.file(id) ?? chart
            let companions=try (current.dependencies ?? []).compactMap(w.file).map{($0,try w.work.url($0))}
            charts.append(ImportedTargetDesign(file:current,url:try w.work.url(current),pages:companions.filter{$0.0.isPage}.map{$0.1},companions:companions,
                requiresRoles:(w.work.record.requiredRoleTargets ?? []).contains(id)))
        }
        for design in charts {previouslyPrinted += try priorRecipes(design).occupied}
        let a=NSAlert(),device=LivePopUpButton(),depth=LivePopUpButton(),stock=LivePopUpButton(),purpose=NSPopUpButton()
        let countsAsked=settled==nil && selected==nil
        a.messageText=refinement != nil ? "New refinement chart":wanted != nil ? "New chart from wanted colors":selected==nil ? "Generate a separate verification chart":"Generate a local patch strip"
        a.informativeText=settled?.summary ?? (selected==nil
            ? (nominal.isEmpty ? "This chart tests a fresh print. The original measurements are unavailable, so some test patches may overlap with the original chart.":"This chart checks the profile on a separate print.")
            : "The strip contains the selected printer RGB values and nearby values for printing with color correction bypassed. “Diagnostic strip” compares readings with the profile’s predictions and leaves them out of the build. “Local characterization” adds repeat patches from the original chart. In a project, the new chart appears in “Record print” and “Measure & review”. “Refine” can combine characterization readings with the original measurements.")
        device.addItems(withTitles:instruments.map{$0.1})
        device.setAccessibilityLabel("Instrument")
        if let i=preset?.menus["instrument"],instruments.indices.contains(i){device.selectItem(at:i)}
        depth.addItems(withTitles:["16-bit TIFF","8-bit TIFF"]);depth.selectItem(at:selected==nil && preset?.menus["format"]==1 ? 1:0)
        depth.setAccessibilityLabel("Raster")
        func dimension(_ name:String,_ key:String,_ fallback:String)->(view:PairedDimensionField,mm:LiveTextField,inches:LiveTextField) {
            let mm=LiveTextField(string:preset?.fields[key] ?? fallback)
            let inches=LiveTextField(string:PairedDimensionField.inText(fromMillimeters:mm.stringValue))
            mm.setAccessibilityLabel(name+" in millimeters");inches.setAccessibilityLabel(name+" in inches")
            let pair=PairedDimensionField(mm:mm,inches:inches)
            pair.widthAnchor.constraint(greaterThanOrEqualToConstant:180).isActive=true
            return (pair,mm,inches)
        }
        let width=dimension("Paper width","width","210"),height=dimension("Paper length","height","297"),margin=dimension("Margins","margin","6")
        stock.addItems(withTitles:SheetSizePresets.titles);stock.setAccessibilityLabel("Paper size")
        let stockIndex=SheetSizePresets.sizes.firstIndex{Double(width.mm.stringValue)==$0.width && Double(height.mm.stringValue)==$0.height}
        stock.selectItem(at:stockIndex ?? SheetSizePresets.customIndex)
        let dpi=LiveTextField(string:preset?.fields["dpi"] ?? "100");dpi.setAccessibilityLabel("Resolution (dpi)")
        let repeatLimits=countsAsked ? ["-T","-t"].map{flag in
            let encoding=TargetEncoding(flags:[flag])
            return min(1000,Set(fit.controls.compactMap(encoding.reproducible).map(encoding.key)).count)
        }:[0,0]
        let newCount=LiveTextField(string:"12"),controls=LiveTextField(string:String(min(3,repeatLimits[depth.indexOfSelectedItem])))
        newCount.setAccessibilityLabel("Test patches");controls.setAccessibilityLabel("Repeat patches")
        purpose.addItems(withTitles:["Diagnostic strip","Local characterization"])
        var rows:[[NSView]]=[[label("Instrument"),device],[label("Paper size"),stock],[label("Paper width"),width.view],
                             [label("Paper length"),height.view],[label("Margins"),margin.view]]
        if countsAsked {
            rows += [[label("Test patches"),workStack([newCount,verificationPatchInfo(repeatPatch:false)])],
                     [label("Repeat patches"),workStack([controls,verificationPatchInfo(repeatPatch:true)])]]
        }else if settled==nil,let selected {
            rows += [[label("Purpose"),purpose],[label("Selected positions"),label(String(selected.count))]]
        }
        let estimate=NSTextField(labelWithString:" ");estimate.setAccessibilityLabel("Sheet estimate")
        estimate.font = .monospacedDigitSystemFont(ofSize:NSFont.smallSystemFontSize,weight:.regular)
        if countsAsked {rows.append([label("Sheet estimate"),estimate])}
        rows += [[label("Raster"),depth],[label("Resolution (dpi)"),dpi]]
        let grid=NSGridView(views:rows);grid.column(at:0).xPlacement = .trailing
        let confirm=a.addButton(withTitle:refinement==nil ? "Make Chart…":"Make Chart");a.addButton(withTitle:"Cancel")
        // The margin and dpi bounds are the ones printtarg 3.5.0 accepts, as Target layout's form states them.
        func sheetSize()throws->(width:Double,height:Double,margin:Double,dpi:Int) {
            func number(_ field:NSTextField)->Double? {Double(field.stringValue.trimmingCharacters(in:.whitespaces)).flatMap{$0.isFinite ? $0:nil}}
            guard let widthMM=number(width.mm),let heightMM=number(height.mm) else{throw WorkError("Paper width and length must be numbers.")}
            guard let m=number(margin.mm),(0...50).contains(m) else{throw WorkError("Margins are 0 to 50 mm.")}
            guard let resolution=Int(dpi.stringValue.trimmingCharacters(in:.whitespaces)),(2...9600).contains(resolution) else{throw WorkError("Resolution is a whole number from 2 to 9,600 dpi.")}
            guard min(widthMM,heightMM)>2*m+20 else{throw WorkError("Each side must be over \((2*m+20).formatted()) mm: twice the margin plus 20 mm.")}
            return (widthMM,heightMM,m,resolution)
        }
        func counts()->(new:Int,controls:Int)? {
            guard let n=Int(newCount.stringValue.trimmingCharacters(in:.whitespaces)),let c=Int(controls.stringValue.trimmingCharacters(in:.whitespaces)) else{return nil}
            return (n,c)
        }
        var requested:PaperLayout?,capacity:Result<Int,Error>?,pending:DispatchWorkItem?
        let gated=formGate(grid,confirm:confirm,watching:[]){
            do {_=try sheetSize()}catch{return error.localizedDescription}
            guard countsAsked else{return nil}
            guard let (n,c)=counts(),(1...10000).contains(n),(0...1000).contains(c) else{return "Test patches are 1 to 10,000. Repeat patches are 0 to 1,000."}
            let limit=repeatLimits[depth.indexOfSelectedItem]
            guard c<=limit else{return limit==0 ? "No repeat patches are available at this TIFF bit depth.":"Up to \(limit) repeat patches are available at this TIFF bit depth."}
            guard let capacity else{return ""}
            do {_=try capacity.get();return nil}catch{return error.localizedDescription}
        }
        func refresh(){
            if countsAsked,let capacity=try? capacity?.get() {
                let count=counts().flatMap{(1...10000).contains($0.new) && (0...1000).contains($0.controls) ? $0.new+$0.controls:nil}
                let pages=count.map{($0+capacity-1)/capacity}
                let fit="\(capacity.formatted()) patches per sheet"
                estimate.stringValue=pages.map{fit+" · \($0.formatted()) "+($0==1 ? "sheet needed":"sheets needed")} ?? fit
            }else{
                estimate.stringValue=requested != nil && capacity==nil ? "Checking sheet capacity…":"—"
            }
            gated.refresh()
        }
        func updateLayout(){
            let paper=countsAsked ? (try? sheetSize()).map{
                PaperLayout(width:$0.width,height:$0.height,margin:$0.margin,instrument:instruments[device.indexOfSelectedItem].0,sixteenBit:depth.indexOfSelectedItem==0)
            }:nil
            if requested != paper {
                requested=paper;capacity=nil;pending?.cancel()
                if let paper {
                    let job=DispatchWorkItem{
                        let result=Result{try paper.capacity()}
                        DispatchQueue.main.async {
                            guard requested==paper else{return}
                            capacity=result;refresh()
                        }
                    }
                    pending=job
                    DispatchQueue.global(qos:.userInitiated).asyncAfter(deadline:.now()+0.15,execute:job)
                }
            }
            refresh()
        }
        for pair in [width,height,margin] {
            func changedSize(){
                if pair.mm === width.mm || pair.mm === height.mm {stock.selectItem(at:SheetSizePresets.customIndex)}
                updateLayout()
            }
            pair.mm.changed={raw in
                pair.inches.stringValue=PairedDimensionField.inText(fromMillimeters:raw.trimmingCharacters(in:.whitespaces))
                changedSize()
            }
            pair.inches.changed={raw in
                pair.mm.stringValue=PairedDimensionField.mmText(fromInches:raw.trimmingCharacters(in:.whitespaces))
                changedSize()
            }
        }
        stock.changed={
            let i=stock.indexOfSelectedItem
            guard SheetSizePresets.sizes.indices.contains(i) else{return}
            let size=SheetSizePresets.sizes[i]
            for (pair,value) in [(width,size.width),(height,size.height)] {
                pair.mm.stringValue=String(value)
                pair.inches.stringValue=PairedDimensionField.inText(fromMillimeters:pair.mm.stringValue)
            }
            updateLayout()
        }
        device.changed=updateLayout;depth.changed=updateLayout
        dpi.changed={_ in updateLayout()}
        newCount.changed={_ in refresh()};controls.changed={_ in refresh()}
        updateLayout()
        a.fitAccessory(gated.view,relativeTo:w.window,preferredWidth:460)
        a.beginSheetModal(for:w.window){response in
            pending?.cancel();requested=nil
            for field in [width.mm,width.inches,height.mm,height.inches,margin.mm,margin.inches,dpi,newCount,controls] {field.changed=nil}
            for menu in [device,depth,stock] {menu.changed=nil}
            guard response == .alertFirstButtonReturn,let size=try? sheetSize() else{return}
            do {
                let widthMM=size.width,heightMM=size.height,m=size.margin,resolution=size.dpi
                let flags=["-i"+instruments[device.indexOfSelectedItem].0,(depth.indexOfSelectedItem==0 ? "-T":"-t")+String(resolution),"-M"+String(m)]
                let encoding=TargetEncoding(flags:flags),target:SupplementalTarget
                if let settled {
                    target=try settled.design(fit,previouslyPrinted,encoding,profileHash,fitHash)
                }else if let selected {
                    target=try .local(selected:selected,neighbors:ProofNeighborhood.neighbors(of:selected),
                        training:purpose.indexOfSelectedItem==1,fitControls:fit.controls,encoding:encoding,profileSHA256:profileHash,fitSHA256:fitHash)
                }else{
                    guard let (n,c)=counts() else{return}
                    target=try .verification(newCount:n,controls:c,fit:fit.occupied,avoiding:previouslyPrinted,fitControls:fit.controls,encoding:encoding,
                        seed:Int.random(in:0..<1<<24),profileSHA256:profileHash,fitSHA256:fitHash)
                }
                let n=target.patches.count
                let savedPreset=TargetPreset(fields:["width":String(widthMM),"height":String(heightMM),"dpi":String(resolution),"margin":String(m)],
                    menus:["instrument":device.indexOfSelectedItem,"format":depth.indexOfSelectedItem,"stock":stock.indexOfSelectedItem],rulerSpan:0,manualSpan:0,calibration:nil,
                    plannerTotal:n,validation:0,repeats:0,boundary:0)
                let perSheet=try capacity?.get() ?? n
                let job=TargetExport(printCondition:condition,preset:savedPreset,total:n,capacity:perSheet,pages:(n+perSheet-1)/perSheet,width:widthMM,fullLength:heightMM,
                    finalLength:heightMM,scanSpan:heightMM,across:false,argyll:false,flags:flags,supplemental:target)
                let rounded=target.purpose == .diagnostic && encoding.outputLevels==255
                let summary="\(n) printable impressions and their measurement reference."+(rounded
                    ? "\n\n8-bit rounds sampled printer RGB to printable steps. Use Readings to compare the measured colors with the profile’s predictions for those printed RGB values.":"")
                TargetDestination.choose(in:w.window,projectFolder:projectFolder,projectName:projectName,kind:target.description,summary:summary,suggestedName:FileNameKind.target.suggested(FileNameKind.context(condition,project:projectName).merging(["Patches":String(n),"Target":target.description]){_,new in new},in:projectFolder)){folder in
                    withFileOperation(in:w.window,title:"Generating “"+folder.lastPathComponent+"”",work:{try job.write(to:folder,chartName:folder.lastPathComponent,projectID:projectID)}) {result in
                            func attach(_ url:URL){saved(url){if $0 {BundlePublication.reveal(url,in:w.window)}}}
                            switch result{case .success:attach(folder)
                            case .failure(let error as PendingPublication):error.present(in:w.window,completion:attach)
                            case .failure(let error):w.error(error)}
                    }
                }
            }catch{w.error(error)}
        }
    }
}
