import AppKit

enum SupplementalChartDialog {
    private static let instruments=ChartReaderSettings.instruments

    static func checkCalibration(_ tables:[WorkTable],preset:TargetPreset?=nil,commands:[[String]]=[],chartName:String?=nil)throws {
        let flags=commands.filter{line in
            (line.first as NSString?)?.lastPathComponent=="printtarg" && (chartName == nil || line.last==chartName)
        }.flatMap{$0.dropFirst()}
        guard (preset?.menus["cal"] ?? 0)==0,!tables.contains(where:{$0.kind=="CAL"}),
              !flags.contains(where:{$0.hasPrefix("-K") || $0.hasPrefix("-I")}) else{
            throw WorkError("This chart uses external channel calibration. Make the new chart with the same verified calibration file and the same setting (apply and embed, or embed only). Print it with the original settings, then import the chart and its readings.")
        }
    }
    private static func checkedTable(_ design:ImportedTargetDesign,uncalibrated:Bool=true)throws->WorkTable {
        let tables=try WorkTable.read(design.url)
        guard let chart=tables.first,design.file.digest.map({$0==chart.sourceDigest}) ?? true else{throw WorkError("The chart doesn’t match the saved copy.")}
        guard uncalibrated else{return chart}
        let preset=try design.companions.first(where:{$0.0.name=="preset.json"}).map{try readRecord(TargetPreset.self,at:$0.1)}
        let commands=try design.companions.first(where:{$0.0.name=="commands.json"}).map{try readRecord([[String]].self,at:$0.1)} ?? []
        try checkCalibration(tables,preset:preset,commands:commands,chartName:design.url.deletingPathExtension().lastPathComponent)
        return chart
    }
    // Imported readings alone can carry checks used for refinement
    private static func reviewedColors(_ packages:[(URL,WorkRecord)],watching files:inout ComparisonFiles,job:TaskJournal?)throws->[[Double]] {
        var values=[[Double]](),seen=[String:[ColumnMap]]()
        for (folder,record) in packages {
            if job?.cancellation?.isCancelled==true {throw CancellationError()}
            let manifest=folder.appendingPathComponent("work.json")
            files.watch(manifest)
            let current=try WorkRecord.read(at:manifest)
            guard current.project==record.project,current.checks==record.checks,current.files==record.files else{
                throw WorkError("The saved check “"+record.name+"” changed. Reopen the project before making a new chart.")
            }
            var used=[SavedCheck]()
            for check in record.checks ?? [] where check.mapping.device.count==3 {
                if job?.cancellation?.isCancelled==true {throw CancellationError()}
                guard !used.contains(where:{$0.readings==check.readings && $0.table==check.table && $0.mapping==check.mapping}),
                      record.isSavedValidation(check:check,in:folder) else{continue}
                used.append(check)
                guard let file=record.files.first(where:{$0.id==check.readings}),let digest=file.digest else{
                    throw WorkError("Restore the measurements for “"+record.name+"” before choosing new printer values.")
                }
                job?.phase("Checking earlier measurements · "+file.name)
                let slot=OpenWork.ownedMember(file,folder),url=LinkedAsset.resolved(slot)
                files.watch(slot)
                if url != slot {files.watch(url)}
                guard let tables=try? WorkTable.read(url),tables.indices.contains(check.table),
                      tables[check.table].sourceDigest==digest else{
                    throw WorkError("Locate the original “"+file.name+"” in Manage Files to check which printer values were already measured.")
                }
                let table=tables[check.table]
                guard !table.simulated,!table.explicitlyEmissive,(check.mapping.printerSpace(in:table) ?? "RGB")=="RGB" else{continue}
                let key=digest+"/\(check.table)"
                if seen[key]?.contains(check.mapping)==true {continue}
                seen[key,default:[]].append(check.mapping)
                let rgb=try check.mapping.samples(table).map(\.rgb)
                values += PriorDeviceRecipes(rgb,precision:PatchPrecision()).occupied
            }
        }
        return values
    }
    static func history(earlier:[ImportedTargetDesign],associated:[ImportedTargetDesign],requireNovelty:Bool,job:TaskJournal?=nil)throws->[[Double]] {
        if !requireNovelty {
            for chart in associated {_=try checkedTable(chart)}
            return []
        }
        var seen=Set<UUID>(),occupied=[[Double]]()
        let sources=(associated+earlier).filter{seen.insert($0.file.id).inserted},own=Set(associated.map(\.file.id))
        for (index,design) in sources.enumerated() {
            if job?.cancellation?.isCancelled==true {throw CancellationError()}
            job?.phase("Checking earlier chart \(index+1) of \(sources.count)")
            let fitted=own.contains(design.file.id)
            // A chart for another ink set cannot repeat this profile's RGB recipes
            if !fitted,try checkedTable(design,uncalibrated:false).indices(rgbFields)==nil {continue}
            occupied+=try priorRecipes(design,uncalibrated:fitted).occupied
        }
        return occupied
    }
    /// Every limit the profile's own charts were generated with
    static func inkLimits(associated:[ImportedTargetDesign],fit:WorkTable?,projects:[URL]=[])throws->[PatchInkLimit] {
        func generated(_ table:WorkTable)->String? {
            table.metadata["TOTAL_INK_LIMIT"].flatMap{Double($0.trimmingCharacters(in:.whitespaces)).map(PatchRecipes.inkLimits.contains)==true ? $0:nil}
        }
        // Readings carry the limit of a chart that is no longer in the project
        guard !associated.isEmpty else{return try [fit.flatMap(generated).flatMap{try PatchInkLimit(PatchRecipes(),generatedLimit:$0)}].compactMap{$0}}
        return try associated.compactMap{design in
            guard let table=try WorkTable.read(design.url).first else{return nil}
            let preset=try design.companions.first(where:{$0.0.name=="preset.json"}).map{try readRecord(TargetPreset.self,at:$0.1)}
            let recipes=preset?.recipes ?? PatchRecipes(),limits=[generated(table),recipes.values["l"]].compactMap{$0.flatMap{Double($0.trimmingCharacters(in:.whitespaces))}}
            // Without a real limit, a missing calibration or device model has no effect on the new chart
            guard limits.contains(where:{$0<300}) else{return nil}
            do {return try PatchInkLimit(preset?.recipes(storedIn:projects) ?? recipes,generatedLimit:generated(table))}
            catch {throw WorkError("The ink limit of “\(design.file.name)” can’t be applied to a new chart. "+failureDetail(error)+" Restore the file that chart was generated with, then try again.")}
        }
    }
    static func priorRecipes(_ design:ImportedTargetDesign,uncalibrated:Bool=true)throws->PriorDeviceRecipes {
        let chart=try checkedTable(design,uncalibrated:uncalibrated)
        guard let rgb=chart.indices(rgbFields) else{throw WorkError("The reference needs RGB patch values.")}
        var work=OpenWork(record:WorkRecord(name:design.file.name,files:[design.file]),urls:[design.file.id:design.url])
        for (file,url) in design.companions where work.urls[file.id]==nil{work.record.files.append(file);work.urls[file.id]=url}
        var companions=design.companions.map{$0.0}
        for url in design.pages where !work.urls.values.contains(url){companions.append(work.add(url))}
        work.depend(design.file,on:companions)
        if design.requiresRoles{work.record.requiredRoleTargets=[design.file.id]}
        let precision=try work.patchPlan(design.file,table:chart,target:design.file).precision
        let nominal=try chart.rows.map{row->[Double] in
            guard let values=chart.values(row,rgb),values.allSatisfy({(0...100).contains($0)}) else{throw WorkError("Invalid printer RGB values in "+design.file.name)}
            return values.map{$0/100}
        }
        return PriorDeviceRecipes(nominal,precision:precision)
    }

    typealias Design=(WorkICC,PriorDeviceRecipes,[[Double]],TargetEncoding,([Double])->Bool,String?,Progress)throws->SupplementalTarget
    struct Refinement {
        let additions:[RefineRegion:Int],repeats:Int,checks:Int
        var count:Int {additions.values.reduce(0,+)+repeats+checks}
        var range:ClosedRange<Int> {
            let protected=checks+repeats
            return (protected+additions.count)...(protected+min(SupplementalTarget.regionalAdditionsLimit,500*additions.count))
        }
        func distribution(_ total:Int)->[RefineRegion:Int] {
            var result=additions
            // Keep every requested region represented, with the original proportions where possible.
            let regions=RefineRegion.allCases.filter{additions[$0] != nil}
            let grow=total>count
            for _ in 0..<abs(total-count) {
                let available=regions.filter{grow ? result[$0]!<500:result[$0]!>1}
                guard let next=available.min(by:{a,b in
                    let x=result[a]!*additions[b]!,y=result[b]!*additions[a]!
                    return grow ? x<y:x>y
                }) else{break}
                result[next]! += grow ? 1:-1
            }
            return result
        }
        func design(_ total:Int)->Design {
            {icc,fit,printed,encoding,accepts,fitSHA,progress in
                guard range.contains(total) else{throw WorkError("Review the regional counts before making this chart.")}
                return try .regional(counts:distribution(total),controls:repeats,checks:checks,fit:fit.occupied,avoiding:printed,
                    fitControls:fit.controls,encoding:encoding,seed:Int.random(in:0..<1<<24),profileSHA256:icc.digest,
                    fitSHA256:fitSHA,accepts:accepts){values in
                        if progress.isCancelled {throw CancellationError()}
                        return try icc.predict(values.flatMap{$0}.map(Float.init))
                    }
            }
        }
    }

    struct PaperChoices {
        let sheet:PatchSheetCapacity,count:Int,range:ClosedRange<Int>,group:String,cutMM:Double?,limit:Int?
        var smaller:Int? {
            guard let previous=sheet.savingOnePage(from:count) else{return nil}
            let candidate=min(previous,limit ?? previous)
            return range.contains(candidate) ? candidate:nil
        }
        var larger:Int? {
            let available=limit ?? sheet.slots(on:sheet.pages(for:count))
            let candidate=min(available,range.upperBound)
            return candidate>count ? candidate:nil
        }
        func use(_ total:Int)->String {
            let n=sheet.pages(for:total)
            return PatchPaper(pages:n,rollMM:cutMM.map{Double(n)*$0}).description()
        }
        var minimumNote:String {
            let n=range.lowerBound
            if n==1 {return "The required patch needs \(use(n))."}
            return "These \(n.formatted()) required \(group) need \(use(n))."
        }
        var blocker:String? {
            guard let limit,count>limit else{return nil}
            return smaller==nil ? minimumNote:"Only \(limit.formatted()) \(patchLabel(limit)) fit. Reduce the count or increase the allowance."
        }
    }

    static func repeatIssue(requested:Int,limits:[Int],depth:Int)->String? {
        let limit=limits[depth]
        guard requested>limit else{return nil}
        let reason="This \(depth==0 ? 16:8)-bit TIFF can reproduce \(limit) \(limit==1 ? "repeat patch":"repeat patches"). You requested \(requested)."
        if depth==1,limits[0]>limit {
            return reason+" A 16-bit TIFF allows \(limits[0])."
        }
        return reason+" Reduce the repeat count or use another profile."
    }
    enum Plan {
        case verification(Int,Int),refinement(Design),wanted([WantedChartRow]),strip(SupplementalTarget)
    }
    struct Inputs {
        let original:OpenWork,files:ComparisonFiles,profileID:UUID,profile:WorkICC,profileURL:URL
        let fit:PriorDeviceRecipes,fitHash:String?,fitURL:URL?,printed:[[Double]]
        let previews:[[WantedChartRow]],repeatLimits:[Int],inkLimits:[PatchInkLimit]

        private func accepts(_ rgb:[Double])->Bool {inkLimits.allSatisfy{$0.accepts(rgb)}}
        func matches(_ current:OpenWork)->Bool {
            let a=original.record,b=current.record
            let first=a.candidateFits?[profileID.uuidString],second=b.candidateFits?[profileID.uuidString]
            guard first?.chart==second?.chart,first?.source==second?.source,first?.precision==second?.precision else{return false}
            return a.project==b.project && a.a==b.a && a.b==b.b && a.files==b.files && a.targets==b.targets &&
                a.buildInputs==b.buildInputs && a.requiredRoleTargets==b.requiredRoleTargets &&
                original.urls==current.urls && original.linkSlots==current.linkSlots
        }
        func requireCurrent(_ progress:Progress?)throws {
            if progress?.isCancelled==true {throw CancellationError()}
            guard files.current,try OpenWork.stream(profileURL,progress:progress).digest==profile.digest else{
                throw WorkError("The profile, a chart or earlier measurements changed. Start the chart again.")
            }
            if let fitURL,let fitHash,try OpenWork.stream(fitURL,progress:progress).digest != fitHash {
                throw WorkError("The profile’s measurements changed. Start the chart again.")
            }
        }
        func make(_ plan:Plan,encoding:TargetEncoding,progress:Progress=Progress(totalUnitCount:0))throws->SupplementalTarget {
            try requireCurrent(progress)
            let target:SupplementalTarget
            switch plan {
            case .wanted(let rows):target=WantedChart.target(rows,encoding:encoding,profileSHA256:profile.digest)
            case .refinement(let design):target=try design(profile,fit,printed,encoding,accepts,fitHash,progress)
            case .strip(let strip):target=strip
            case .verification(let count,let controls):
                target=try .verification(newCount:count,controls:controls,fit:fit.occupied,avoiding:printed,
                    fitControls:fit.controls,encoding:encoding,seed:Int.random(in:0..<1<<24),
                    profileSHA256:profile.digest,fitSHA256:fitHash,accepts:accepts,progress:progress)
            }
            try requireCurrent(progress)
            return target
        }
    }

    static func inputs(_ original:OpenWork,profile:WorkFile,preset:TargetPreset?=nil,earlier:[ImportedTargetDesign]=[],
                       checks:[(URL,WorkRecord)]=[],projects:[URL]=[],local:Bool=false,wanted:[WantedChartRow]?=nil,job:TaskJournal?=nil)throws->Inputs {
        if job?.cancellation?.isCancelled==true {throw CancellationError()}
        var work=original
        func file(_ id:UUID?)->WorkFile? {work.record.files.first{$0.id==id}}
        let profileURL=try work.url(profile)
        let icc=try WorkICC(data:Data(contentsOf:profileURL),fallbackName:profile.name)
        // A newly opened ICC has no recorded digest. Check every lookup against the bytes used for layout.
        if let wanted,wanted.isEmpty || wanted.contains(where:{$0.source?.digest != icc.digest}) {
            throw WorkError(WantedChart.changedProfile)
        }
        if wanted?.first?.source?.accepted != true {try icc.requireRGBChart()}
        guard let current=file(profile.id),current.digest.map({$0==icc.digest}) ?? true else{
            throw WorkError("The profile changed. Open it again before generating a chart.")
        }
        let input=file(work.record.buildInputs[profile.id.uuidString])
        let fitURL=try input.map(work.url)
        let fitTables:[WorkTable]
        if let fitURL {fitTables=try WorkTable.read(fitURL)}
        else if let embedded=icc.training{fitTables=(try? WorkTable.read(embedded)) ?? []}
        else{fitTables=[]}
        let novelty = !local && wanted==nil
        try checkCalibration(fitTables)
        var nominal=[[Double]](),fitHash:String?
        if let table=fitTables.first,table.metadata["DEVICE_CLASS"]=="OUTPUT",let mapping=ColumnMap.standard(table),mapping.device.count==3{
            nominal=try mapping.samples(table).map(\.rgb);fitHash=table.sourceDigest
        }else if input != nil{throw WorkError("Couldn’t read the measurements used to build this profile.")}
        let provenance=work.record.candidateFits?[profile.id.uuidString]
        let fit=PriorDeviceRecipes(nominal,precision:provenance?.precision ?? PatchPrecision())
        if let calibration=provenance?.precision.printCalibration,calibration != .appliedToProfile {
            throw WorkError("This profile needs the original print calibration. Generate and measure the supplemental chart with that same calibration, then import the readings.")
        }
        var charts=[ImportedTargetDesign]()
        let rawID=provenance?.source ?? input?.id
        let joined=rawID.flatMap{work.record.joinedCuts?[$0.uuidString]}
        let assigned=rawID.flatMap{work.record.targets[$0.uuidString]}.flatMap(UUID.init(uuidString:))
        let associated=Set(([provenance?.chart,assigned]+(joined?.members.map{Optional($0.chart)} ?? [])).compactMap{$0})
        for id in associated {
            guard let chart=file(id) else{throw WorkError("Restore the original chart to check its print calibration.")}
            try work.bindChartArtifacts(chart)
            let current=file(id) ?? chart
            let companions=try (current.dependencies ?? []).compactMap(file).map{($0,try work.url($0))}
            charts.append(ImportedTargetDesign(file:current,url:try work.url(current),pages:companions.filter{$0.0.isPage}.map{$0.1},companions:companions,
                requiresRoles:(work.record.requiredRoleTargets ?? []).contains(id)))
        }
        // The open layout says nothing about a profile whose own chart is known
        if novelty,provenance==nil,charts.isEmpty {try checkCalibration([],preset:preset)}
        guard input?.digest.map({$0==fitHash}) ?? true else{throw WorkError("The measurements changed. Reopen the profile before generating a chart.")}
        let sources=charts+(novelty ? earlier:[])
        let paths=sources.flatMap{[$0.url]+$0.companions.filter{!$0.0.isPage}.map{$0.1}}
        let included=Set([profile.id,input?.id].compactMap{$0})
        work.record.files.removeAll{!included.contains($0.id)}
        var files=ComparisonFiles(work,including:paths)
        let reviewed=novelty ? try reviewedColors(checks,watching:&files,job:job):[]
        let printed=try history(earlier:earlier,associated:charts,requireNovelty:novelty,job:job)+reviewed
        let limits=novelty ? ["-T","-t"].map{flag in
            let encoding=TargetEncoding(flags:[flag])
            return min(1000,Set(fit.controls.compactMap(encoding.reproducible).map(encoding.key)).count)
        }:[0,0]
        let previews=try wanted.map{rows in try ["-T","-t"].map{try WantedChart.delivered(rows,encoding:TargetEncoding(flags:[$0]),profile:icc)}} ?? []
        let prepared=Inputs(original:original,files:files,profileID:profile.id,profile:icc,profileURL:profileURL,fit:fit,fitHash:fitHash,
                            fitURL:fitURL,printed:printed,previews:previews,repeatLimits:limits,
                            inkLimits:novelty ? try inkLimits(associated:charts,fit:fitTables.first,projects:projects):[])
        try prepared.requireCurrent(job?.cancellation)
        return prepared
    }

    private static func perform<Value>(_ title:String,ready:String,in w:WorkInspector,
                                       current:@escaping()->Bool,work:@escaping(TaskJournal,Progress)throws->Value,
                                       then:@escaping(Value)throws->Void) {
        let progress=Progress(totalUnitCount:0)
        let job=TaskConsole.shared.begin(title,cancellation:progress)
        withFileOperation(in:w.window,title:title,cancellation:progress,journal:job,work:{try work(job,progress)}){result in
            guard current() else{job.finish("Chart inputs changed. Start the chart again.",canceled:true);return}
            guard !progress.isCancelled else{job.finish("Chart preparation canceled",canceled:true);return}
            do {try then(result.get());job.finish(ready)}
            catch is CancellationError {job.finish("Chart preparation canceled",canceled:true)}
            catch {job.finishFileError(error);w.error(error)}
        }
    }

    static func present(inspector w:WorkInspector,profile:WorkFile,selected:[[Double]]?,preset:TargetPreset?,projectName:String?=nil,projectFolder:URL?=nil,projects:[URL]=[],condition:[String:String],
                        current:@escaping()->Bool,earlier:@escaping(TaskJournal)throws->(charts:[ImportedTargetDesign],checks:[(URL,WorkRecord)]) = {_ in ([],[])},
                        refinement:Refinement?=nil,wanted:(summary:String,rows:[WantedChartRow])?=nil,write:@escaping(TargetExport,URL)->Void) {
        let snapshot=w.work
        perform("Checking printer profile and charts…",ready:"Chart inputs checked",in:w,current:current,work:{job,_ in
            let history=try earlier(job)
            job.phase("Checking printer profile and measurements")
            return try inputs(snapshot,profile:profile,preset:preset,earlier:history.charts,checks:history.checks,projects:projects,local:selected != nil,wanted:wanted?.rows,job:job)
        }){inputs in
            guard inputs.matches(w.work) else{throw WorkError("The selected chart or profile changed. Start the chart again.")}
            show(inspector:w,inputs:inputs,selected:selected,preset:preset,projectName:projectName,projectFolder:projectFolder,
                 condition:condition,current:{current() && inputs.matches(w.work)},refinement:refinement,wanted:wanted,write:write)
        }
    }

    private static func show(inspector w:WorkInspector,inputs:Inputs,selected:[[Double]]?,preset:TargetPreset?,projectName:String?,projectFolder:URL?,condition:[String:String],
                             current:@escaping()->Bool,refinement:Refinement?,wanted:(summary:String,rows:[WantedChartRow])?,write:@escaping(TargetExport,URL)->Void) {
        let settled=refinement == nil ? wanted?.summary:"New RGB values exclude earlier charts and saved checks. Use a separate print to judge the revised profile."
        let fit=inputs.fit,fitHash=inputs.fitHash,profileHash=inputs.profile.digest
        let a=NSAlert(),device=LivePopUpButton(),depth=LivePopUpButton(),stock=LivePopUpButton(),purpose=LivePopUpButton(),feed=LivePopUpButton()
        let countsAsked=settled==nil && selected==nil
        a.messageText=refinement != nil ? "New refinement chart":wanted != nil ? "New chart from wanted colors":selected==nil ? "Generate a separate verification chart":"Generate a local patch strip"
        a.informativeText=settled ?? (selected==nil
            ? (fit.occupied.isEmpty ? "Measure a new print to check the profile. Some patches may repeat colors from the original chart because its readings are missing.":"This short, independent print check reports prediction errors. Saving a check does not certify a tolerance.")
            : "Print with color correction off. “Diagnostic strip” checks the profile’s predictions. “Local characterization” adds repeat patches so you can combine readings in Refine.")
        device.addItems(withTitles:instruments.map{$0.1})
        device.setAccessibilityLabel("Instrument")
        device.item(at:ChartReaderSettings.savedI1)?.isHidden=preset?.menus["instrument"] != ChartReaderSettings.savedI1
        if let i=preset?.menus["instrument"],instruments.indices.contains(i){device.selectItem(at:i)}
        depth.addItems(withTitles:["16-bit TIFF","8-bit TIFF"]);depth.selectItem(at:selected==nil && preset?.menus["format"]==1 ? 1:0)
        depth.setAccessibilityLabel("TIFF bit depth")
        func dimension(_ name:String,_ key:String,_ fallback:String)->(view:PairedDimensionField,mm:LiveTextField,inches:LiveTextField) {
            let mm=LiveTextField(string:preset?.fields[key] ?? fallback)
            let inches=LiveTextField(string:PairedDimensionField.inText(fromMillimeters:mm.stringValue))
            mm.setAccessibilityLabel(name+" in millimeters");inches.setAccessibilityLabel(name+" in inches")
            let pair=PairedDimensionField(mm:mm,inches:inches)
            pair.widthAnchor.constraint(greaterThanOrEqualToConstant:180).isActive=true
            return (pair,mm,inches)
        }
        let width=dimension("Paper width","width","210"),height=dimension("Paper length","height","297"),margin=dimension("Margins","margin","6")
        feed.addItems(withTitles:["Sheets","Roll · equal cuts"])
        feed.setAccessibilityLabel("Media feed")
        if let media=preset.flatMap(DraftPaper.init) {
            if media.feed==nil {feed.addItem(withTitle:"Choose feed…")}
            feed.selectItem(at:media.index)
        }
        stock.addItems(withTitles:SheetSizePresets.titles);stock.setAccessibilityLabel("Paper size")
        let stockIndex=SheetSizePresets.sizes.firstIndex{Double(width.mm.stringValue)==$0.width && Double(height.mm.stringValue)==$0.height}
        stock.selectItem(at:stockIndex ?? SheetSizePresets.customIndex)
        let dpi=LiveTextField(string:preset?.fields["dpi"] ?? "100");dpi.setAccessibilityLabel("Resolution (dpi)")
        let repeatLimits=inputs.repeatLimits
        let newCount=LiveTextField(string:"12"),controls=LiveTextField(string:String(min(3,repeatLimits[depth.indexOfSelectedItem])))
        newCount.setAccessibilityLabel("Test patches");controls.setAccessibilityLabel("Repeat patches")
        purpose.addItems(withTitles:["Diagnostic strip","Local characterization"])
        var rows=[[NSView]](),headings=[Int]()
        func section(_ title:String) {
            let heading=label(title,NSFont.preferredFont(forTextStyle:.title3).pointSize,.semibold)
            heading.setAccessibilityRole(NSAccessibility.Role(rawValue:"AXHeading"))
            headings.append(rows.count);rows.append([heading,NSGridCell.emptyContentView])
        }
        section("Instrument and paper")
        rows += [[label("Instrument"),device],[label("Media feed"),feed],[label("Paper size"),stock],[label("Paper width"),width.view],
                             [label("Sheet / cut length"),height.view],[label("Margins"),margin.view]]
        section("Patch layout")
        if countsAsked {
            rows += [[label("Test patches"),workStack([newCount,verificationPatchInfo(repeatPatch:false)])],
                     [label("Repeat patches"),workStack([controls,verificationPatchInfo(repeatPatch:true)])]]
        }else if settled==nil,let selected {
            rows += [[label("Purpose"),purpose],[label("Selected positions"),label(String(selected.count))]]
        }
        let allowance=LiveTextField(string:""),unit=label("sheets")
        allowance.placeholderString="No limit"
        allowance.widthAnchor.constraint(equalToConstant:100).isActive=true
        var savedLimits=[Int:String]()
        var lastFeed=feed.indexOfSelectedItem
        let choice=LivePopUpButton()
        choice.addItems(withTitles:["Keep count","Use fewer sheets","Fill remaining space"])
        choice.menu?.autoenablesItems=false
        choice.setAccessibilityLabel("Paper use options")
        var applyChange:(()->Void)?
        let apply=WorkButton("Apply"){applyChange?()}
        apply.setAccessibilityLabel("Apply paper use change")
        let estimate=NSTextField(wrappingLabelWithString:" ");estimate.setAccessibilityLabel("Paper use estimate")
        estimate.font = .monospacedDigitSystemFont(ofSize:NSFont.preferredFont(forTextStyle:.callout).pointSize,weight:.medium)
        estimate.heightAnchor.constraint(greaterThanOrEqualToConstant:60).isActive=true
        let detail=NSTextField(wrappingLabelWithString:" ")
        detail.textColor = .secondaryLabelColor
        detail.font = .preferredFont(forTextStyle:.callout)
        let fieldWidth=min(wanted==nil ? 350:490,max(260,w.window.contentLayoutRect.width-180))
        for text in [estimate,detail] {
            text.preferredMaxLayoutWidth=fieldWidth
            text.widthAnchor.constraint(equalToConstant:fieldWidth).isActive=true
        }
        rows += [[label("Paper allowance"),workStack([allowance,unit])],[label("Paper use"),workStack([choice,apply])],
                 [NSGridCell.emptyContentView,estimate],[label("Reader setup"),detail]]
        let regions=NSTextField(wrappingLabelWithString:"")
        if refinement != nil {
            regions.preferredMaxLayoutWidth=fieldWidth
            regions.widthAnchor.constraint(equalToConstant:fieldWidth).isActive=true
            regions.font = .preferredFont(forTextStyle:.callout)
            rows += [[label("Regional counts"),regions]]
        }
        var retryCheck:(()->Void)?
        let retry=WorkButton("Check Again"){retryCheck?()}
        retry.isHidden=true
        weak var lastCheck:TaskJournal?
        rows += [[NSGridCell.emptyContentView,workStack([WorkButton("Task Log…"){TaskConsole.shared.show(lastCheck)},retry,NSView()])]]
        section("TIFF output")
        rows += [[label("TIFF bit depth"),workStack([depth,tiffDepthInfo()])],[label("Resolution (dpi)"),dpi]]
        let preview=NSView(),collision=NSTextField(wrappingLabelWithString:"")
        let previews=inputs.previews
        if wanted != nil {
            preview.heightAnchor.constraint(equalToConstant:130).isActive=true
            preview.widthAnchor.constraint(equalToConstant:fieldWidth).isActive=true
            rows += [[label("Printed colors"),preview],[NSGridCell.emptyContentView,collision]]
        }
        func updatePrediction() {
            guard !previews.isEmpty else{return}
            let shown=previews[depth.indexOfSelectedItem],levels=depth.indexOfSelectedItem==0 ? 65535.0:255.0
            let cells=shown.map{row in
                [row.color.name,row.rgb.map{String(Int(($0*levels).rounded()))}.joined(separator:" "),
                 String(format:"%.2f %.2f %.2f",row.printable.l,row.printable.a,row.printable.b),String(format:"%.2f",row.difference)]
            }
            let colors=WorkGrid(["Aim","TIFF RGB","Predicted Lab","ΔE00"],cells,title:"Predictions after TIFF encoding")
            preview.subviews.forEach{$0.removeFromSuperview()}
            colors.translatesAutoresizingMaskIntoConstraints=false;preview.addSubview(colors)
            NSLayoutConstraint.activate([colors.leadingAnchor.constraint(equalTo:preview.leadingAnchor),colors.trailingAnchor.constraint(equalTo:preview.trailingAnchor),
                                         colors.topAnchor.constraint(equalTo:preview.topAnchor),colors.bottomAnchor.constraint(equalTo:preview.bottomAnchor)])
            let count=shown.count-Set(shown.map(\.rgb)).count
            collision.stringValue=count==0 ? "All TIFF codes are distinct.":"\(count) repeated TIFF \(count==1 ? "code":"codes"). Each named aim is retained."
            collision.textColor=count==0 ? .secondaryLabelColor:.systemOrange
        }
        updatePrediction()
        let grid=NSGridView(views:rows);grid.column(at:0).xPlacement = .trailing
        grid.columnSpacing=12
        for index in headings {
            let row=grid.row(at:index)
            row.topPadding=index==0 ? 4:12
            row.mergeCells(in:NSRange(location:0,length:2))
            grid.cell(atColumnIndex:0,rowIndex:index).xPlacement = .leading
        }
        let confirm=a.addButton(withTitle:refinement==nil ? "Make Chart…":"Make Chart");a.addButton(withTitle:"Cancel")
        func sheetSize()throws->(paper:SupplementalSheet,dpi:Int) {
            func number(_ field:NSTextField)->Double? {LayoutNumber.canonical(field.stringValue).flatMap(Double.init)}
            guard let widthMM=number(width.mm),let heightMM=number(height.mm) else{throw WorkError("Enter numbers for the paper width and length.")}
            guard let m=number(margin.mm),(0...50).contains(m) else{throw WorkError("Margins are 0 to 50 mm.")}
            guard let resolution=Int(dpi.stringValue.trimmingCharacters(in:.whitespaces)),(2...9600).contains(resolution) else{throw WorkError("Resolution is a whole number from 2 to 9,600 dpi.")}
            guard (0...1).contains(feed.indexOfSelectedItem) else{throw WorkError("Choose Sheets or Roll for this paper.")}
            let paper=try SupplementalSheet(width:widthMM,length:heightMM,margin:m,instrument:device.indexOfSelectedItem,
                sixteenBit:depth.indexOfSelectedItem==0,preset:preset,feed:feed.indexOfSelectedItem==1 ? .roll:.sheets)
            try PatchSheetCapacity.validateResolution(flags:paper.flags(dpi:resolution))
            return (paper,resolution)
        }
        func counts()->(new:Int,controls:Int)? {
            guard let n=Int(newCount.stringValue.trimmingCharacters(in:.whitespaces)),let c=Int(controls.stringValue.trimmingCharacters(in:.whitespaces)) else{return nil}
            return (n,c)
        }
        func localStrip()throws->SupplementalTarget {
            guard let selected else{throw WorkError("Select a transition to print.")}
            let encoding=TargetEncoding(flags:[depth.indexOfSelectedItem==0 ? "-T":"-t"])
            return try .local(selected:selected,neighbors:ProofNeighborhood.neighbors(of:selected),
                training:purpose.indexOfSelectedItem==1,fitControls:fit.controls,encoding:encoding,profileSHA256:profileHash,fitSHA256:fitHash)
        }
        var strip:Result<SupplementalTarget,Error>?
        var adjustedCount:Int?
        func updateStrip(){
            if selected != nil {strip=Result{try localStrip()}}
        }
        updateStrip()
        var requested:SupplementalSheet?,capacity:Result<PatchSheetCapacity,Error>?,pending:DispatchWorkItem?,check:TaskJournal?
        var options:PaperChoices?,optionIssue:String?
        func paperChoices(_ sheet:PatchSheetCapacity,_ paper:SupplementalSheet)throws->PaperChoices {
            let raw=allowance.stringValue.trimmingCharacters(in:.whitespaces)
            let limit:Int?
            if raw.isEmpty {limit=nil}
            else if paper.roll {
                guard let feet=LayoutNumber.canonical(raw).flatMap(Double.init),(0.001...100000).contains(feet) else{
                    throw WorkError("Enter a roll length from 0.001 to 100,000 ft or leave it blank.")
                }
                limit=sheet.allowance(sheets:nil,rollMM:feet*304.8,length:paper.length)
            }else{
                guard let sheets=Int(raw),(1...100_000).contains(sheets) else{
                    throw WorkError("Enter 1 to 100,000 whole sheets or leave the allowance blank.")
                }
                limit=sheet.allowance(sheets:sheets,rollMM:nil,length:paper.length)
            }
            let n:Int,range:ClosedRange<Int>,group:String
            if let wanted {
                n=wanted.rows.count;range=n...n;group="wanted colors"
            }else if let refinement {
                n=adjustedCount ?? refinement.count;range=refinement.range
                group="patches (regions, repeats and checks)"
            }else if let strip,let selected {
                let target=try strip.get(),encoding=TargetEncoding(flags:[paper.sixteenBit ? "-T":"-t"])
                let required=Set(selected.map(encoding.key)).count+target.patches.filter{$0.role=="control"}.count
                n=adjustedCount ?? target.patches.count;range=required...target.patches.count
                group="selected colors and repeats"
            }else{
                guard let (tests,repeats)=counts(),(1...10000).contains(tests),(0...1000).contains(repeats) else{
                    throw WorkError("Enter 1–10,000 test patches and 0–1,000 repeat patches.")
                }
                n=tests+repeats;range=(1+repeats)...(10_000+repeats)
                group="patches (one test plus \(repeats) \(repeats==1 ? "repeat":"repeats"))"
            }
            return PaperChoices(sheet:sheet,count:n,range:range,group:group,cutMM:paper.roll ? paper.length:nil,limit:limit)
        }
        func stopCheck() {
            pending?.cancel();pending=nil
            check?.cancellation?.requestFileCancellation();check=nil
        }
        let gated=formGate(grid,confirm:confirm,watching:[]){
            do {_=try sheetSize()}catch{return failureDetail(error)}
            if let refinement,let issue=repeatIssue(requested:refinement.repeats,limits:repeatLimits,depth:depth.indexOfSelectedItem) {return issue}
            guard let capacity else{return ""}
            do {_=try capacity.get();_=try strip?.get()}catch{return failureDetail(error)}
            if countsAsked,let c=counts()?.controls,let issue=repeatIssue(requested:c,limits:repeatLimits,depth:depth.indexOfSelectedItem) {return issue}
            if let optionIssue {return optionIssue}
            guard let options else{return ""}
            if choice.indexOfSelectedItem != 0 {return "Choose Apply to use this count or select Keep count."}
            return options.blocker
        }
        func refresh(){
            detail.stringValue=requested?.detail ?? "—"
            options=nil;optionIssue=nil;apply.isEnabled=false;choice.isEnabled=false
            let roll=feed.indexOfSelectedItem==1
            unit.stringValue=roll ? "ft":"sheets"
            allowance.setAccessibilityLabel(roll ? "Roll allowance in feet":"Sheet allowance")
            choice.item(at:1)?.title=roll ? "Shorten roll":"Use fewer sheets"
            if let paper=requested,let capacity=try? capacity?.get() {
                do {
                    let plan=try paperChoices(capacity,paper)
                    options=plan
                    choice.isEnabled=true
                    choice.item(at:1)?.isEnabled=plan.smaller != nil
                    choice.item(at:2)?.isEnabled=plan.larger != nil
                    let candidate=choice.indexOfSelectedItem==1 ? plan.smaller:choice.indexOfSelectedItem==2 ? plan.larger:nil
                    if candidate==nil {choice.selectItem(at:0)}
                    apply.isEnabled=candidate != nil
                    let count=plan.count
                    var lines=[paper.estimate(capacity,count:nil),"\(count.formatted()) \(patchLabel(count)) · "+plan.use(count)]
                    if let candidate {
                        lines.append("After Apply · \(candidate.formatted()) \(patchLabel(candidate)) · "+plan.use(candidate))
                        if countsAsked,let c=counts()?.controls {lines.append("\((candidate-c).formatted()) test · \(c) repeats unchanged")}
                    }else if plan.smaller==nil,capacity.pages(for:count)>1,plan.blocker==nil {
                        lines.append(plan.minimumNote)
                    }else if let limit=plan.limit {lines.append("\(limit.formatted()) slots available")}
                    estimate.stringValue=lines.joined(separator:"\n")
                    if let refinement {
                        let from=refinement.distribution(count),to=refinement.distribution(candidate ?? count)
                        let changes=RefineRegion.allCases.compactMap{key->String? in
                            guard let n=from[key],let m=to[key] else{return nil}
                            return key.rawValue+" \(n)"+(n==m ? "":" → \(m)")
                        }
                        regions.stringValue=changes.joined(separator:" · ")+"\n\(refinement.repeats) repeats · \(refinement.checks) held out"
                    }
                    if let warning=ChartReaderSettings.spacerAdvice(instrument:paper.instrument,gap:paper.gap,total:candidate ?? count,inputOrder:false) {
                        detail.stringValue+="\n"+warning
                    }
                }catch{
                    optionIssue=failureDetail(error);estimate.stringValue=paper.estimate(capacity,count:nil)
                }
            }else{
                estimate.stringValue=requested != nil && capacity==nil ? "Checking capacity…":"—"
            }
            gated.refresh()
        }
        applyChange={
            guard let options,let proposed=choice.indexOfSelectedItem==1 ? options.smaller:options.larger else{return}
            if countsAsked,let c=counts()?.controls {newCount.stringValue=String(proposed-c)}
            else {adjustedCount=proposed}
            choice.selectItem(at:0);refresh()
            NSAccessibility.post(element:estimate,notification:.valueChanged)
        }
        func updateLayout(){
            choice.selectItem(at:0)
            stock.isEnabled=feed.indexOfSelectedItem==0
            let paper=try? sheetSize().paper
            if requested != paper {
                stopCheck()
                requested=paper;capacity=nil;retry.isHidden=true
                if let paper {
                    let start=DispatchWorkItem{
                        pending=nil
                        let progress=Progress(totalUnitCount:0)
                        let job=TaskConsole.shared.begin("Checking supplemental chart capacity",kind:.background,cancellation:progress)
                        check=job;lastCheck=job
                        DispatchQueue.global(qos:.userInitiated).async {
                            let result=Result{try paper.capacity(journal:job)}
                            DispatchQueue.main.async {
                                guard check===job else{job.finish("Capacity check replaced",canceled:true);return}
                                check=nil
                                guard current() else{
                                    job.finish("Chart inputs changed",canceled:true)
                                    capacity = .failure(WorkError("The project changed. Close this sheet and start the chart again."))
                                    refresh();return
                                }
                                if progress.isCancelled {
                                    job.finish("Capacity check canceled",canceled:true)
                                    capacity = .failure(WorkError("Capacity check canceled. Choose Check Again."))
                                    retry.isHidden=false
                                }else{
                                    capacity=result
                                    switch result {
                                    case .success(let limit):job.finish("Capacity checked · "+paper.estimate(limit,count:nil))
                                    case .failure(let error):job.finishFileError(error);retry.isHidden=false
                                    }
                                }
                                refresh()
                            }
                        }
                    }
                    pending=start
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.15,execute:start)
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
        device.changed=updateLayout;depth.changed={if selected != nil {adjustedCount=nil};updatePrediction();updateStrip();updateLayout()}
        purpose.changed={adjustedCount=nil;choice.selectItem(at:0);updateStrip();refresh()}
        feed.changed={
            savedLimits[lastFeed]=allowance.stringValue
            lastFeed=feed.indexOfSelectedItem
            allowance.stringValue=savedLimits[lastFeed] ?? ""
            updateLayout()
        }
        dpi.changed={_ in updateLayout()}
        choice.changed=refresh
        for field in [allowance,newCount,controls] {field.changed={_ in choice.selectItem(at:0);refresh()}}
        retryCheck={requested=nil;updateLayout()}
        updateLayout()
        a.fitAccessory(gated.view,relativeTo:w.window,preferredWidth:460)
        a.beginSheetModal(for:w.window){response in
            stopCheck();requested=nil;retryCheck=nil;applyChange=nil
            for field in [width.mm,width.inches,height.mm,height.inches,margin.mm,margin.inches,dpi,newCount,controls,allowance] {field.changed=nil}
            for menu in [device,depth,stock,purpose,feed,choice] {menu.changed=nil}
            guard response == .alertFirstButtonReturn,confirm.isEnabled,let size=try? sheetSize(),let options,options.blocker==nil else{return}
            do {
                let flags=size.paper.flags(dpi:size.dpi)
                let encoding=TargetEncoding(flags:flags),plan:Plan
                if wanted != nil {
                    plan = .wanted(previews[depth.indexOfSelectedItem])
                }else if let refinement {
                    plan = .refinement(refinement.design(options.count))
                }else if let strip,let selected {
                    plan = .strip(try strip.get().localStrip(count:options.count,selected:selected,encoding:encoding))
                }else{
                    guard let (n,c)=counts() else{return}
                    plan = .verification(n,c)
                }
                guard current(),let perSheet=try capacity?.get() else{throw WorkError("The chart inputs changed. Check the paper estimate and try again.")}
                let paperIndex=stock.indexOfSelectedItem
                perform("Preparing chart patches…",ready:"Chart design ready",in:w,current:current,work:{_,progress in
                    try inputs.make(plan,encoding:encoding,progress:progress)
                }){target in
                    let n=target.patches.count
                    guard n==options.count else{throw WorkError("The generated patch count changed. Check the paper estimate and try again.")}
                    let job=size.paper.export(target,dpi:size.dpi,stock:paperIndex,condition:condition,capacity:perSheet)
                    let rounded=target.purpose == .diagnostic && encoding.outputLevels==255
                    let summary="\(n) \(n==1 ? "patch":"patches") and a measurement reference file."+(rounded
                        ? "\n\nAn 8-bit TIFF rounds printer RGB values to the nearest available step. In Readings, compare the measurements with the profile’s predictions for those rounded values.":"")
                    TargetDestination.choose(in:w.window,projectFolder:projectFolder,projectName:projectName,kind:target.description,summary:summary,suggestedName:FileNameKind.target.suggested(FileNameKind.context(condition,project:projectName).merging(["Patches":String(n),"Target":target.description]){_,new in new},in:projectFolder)){folder in
                        guard current() else{return}
                        perform("Rechecking chart inputs…",ready:"Chart inputs verified",in:w,current:current,work:{_,progress in
                            try inputs.requireCurrent(progress)
                        }){write(job,folder)}
                    }
                }
            }catch{w.error(error)}
        }
    }
}
