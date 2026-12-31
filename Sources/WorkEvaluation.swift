import AppKit

private extension WorkTable {
    func requireJoinSource()throws {
        guard !simulated else{throw WorkError(SimulatedInstrument.unmeasured+" Choose recorded measurements for the join.")}
        // A chart supplies device values. Its white point describes estimates that requireJoinedSources keeps out of a check.
        if ["CTI1","CTI2"].contains(kind) {return}
        do{try require(.standard)}catch{
            throw WorkError("Join requires reflective D50 readings with a 2° observer. Check the original measurements directly to use another basis.")
        }
    }
}

extension OpenWork {
    static func savedValidation(in folder:URL,project:UUID,check:SavedCheck,job:TaskJournal?=nil)throws->OpenWork {
        var work=try package(folder,journal:job,progress:job?.cancellation)
        let record=work.record
        guard record.project==project,let checks=record.checks,checks.contains(check),
              record.isSavedValidation(check:check,in:folder) else{
            throw WorkError("This saved check changed. Reopen the project and select the check again.")
        }
        if let problem=work.problems.first {throw WorkError(problem+" in Manage Files before reopening this check.")}
        // History lists separate entries for a comparison saved in A/B order on one table
        let same=checks.filter{$0.readings==check.readings && $0.table==check.table && $0.mapping==check.mapping}
        let sides=same.count==2 && same[0].profile != same[1].profile ? same:[check]
        guard record.files.contains(where:{$0.id==check.readings && $0.isTable}),
              sides.allSatisfy({side in record.files.contains{$0.id==side.profile && $0.isProfile}}) else{
            throw WorkError("Restore the original measurements and profiles in Manage Files before opening this check.")
        }
        work.record.checks=sides
        work.record.a=sides[0].profile;work.record.b=sides.count==2 ? sides[1].profile:nil
        work.record.selected=check.profile;work.record.evidence=check.readings;work.record.evidenceTable=check.table
        work.record.mappings[check.readings.uuidString+"/\(check.table)"]=check.mapping
        work.record.mode="Check"
        return work
    }
    // Joined.csv lacks CGATS metadata, so even legacy joins need their source tables checked against the receipt
    func requireJoinedSources(_ evidence:WorkFile,measured:[Int]?=nil)throws {
        guard evidence.ext=="csv" else{return}
        struct Receipt:Decodable {let derived:UUID,left:UUID,right:UUID,leftTable:Int,rightTable:Int}
        var active=Set<UUID>()
        func inspect(_ file:WorkFile,_ columns:[Int]?)throws {
            guard file.ext=="csv",let ids=record.files.first(where:{$0.id==file.id})?.dependencies,!ids.isEmpty else{return}
            let problem=WorkError("Restore the original join record and its source tables before checking "+file.name+".")
            guard active.insert(file.id).inserted else{throw problem}
            defer{active.remove(file.id)}
            let sources=record.files.filter{ids.contains($0.id)}
            guard let recipe=sources.first(where:{$0.name=="Join.json"}) else{throw problem}
            let receipt=try url(recipe),join:Receipt
            do {join=try readRecord(Receipt.self,at:receipt)}
            catch {throw WorkError("Couldn’t verify the source tables for “"+file.name+"”. "+failureDetail(error))}
            guard join.derived==file.id else{throw WorkError("Join.json belongs to a different table. "+problem.message)}
            var first=0
            for (id,index) in [(join.left,join.leftTable),(join.right,join.rightTable)] {
                guard let source=sources.first(where:{$0.id==id}),source.isTable else{throw problem}
                let tables=try WorkTable.read(url(source))
                guard tables.indices.contains(index) else{throw WorkError("The saved table index \(index) is outside “\(source.name)”. "+problem.message)}
                guard source.digest.map({$0==tables[index].sourceDigest}) ?? true else{throw WorkError("“"+source.name+"” has changed since the join. "+problem.message)}
                let table=tables[index],end=first+table.fields.count
                try table.requireJoinSource()
                let part=columns?.filter{(first..<end).contains($0)}.map{$0-first}
                if let part,!part.isEmpty,part.count != columns?.count {throw WorkError("Choose all measured color columns from the same source table.")}
                if part?.isEmpty==false,["CTI1","CTI2"].contains(table.kind) {
                    throw WorkError("“\(source.name)” is a chart with estimated colors. Choose the measured Lab or XYZ columns from the other table.")
                }
                try inspect(source,part)
                first=end
            }
            if let columns,!columns.allSatisfy((0..<first).contains) {throw problem}
        }
        try inspect(evidence,measured)
    }
}

struct ReadingsCheck {
    struct Line {
        let context:String,headline:Bool,metrics:String?
        var text:String {context + (metrics.map{" · "+$0} ?? "")}
        init(text:String,headline:Bool,metrics:String?=nil) {
            self.context=text;self.headline=headline;self.metrics=metrics
        }
    }
    let evidence:WorkFile,index:Int,source:String
    let lines:[[Line]],notes:[String]
    let fields:[String],rows:[[String]],swatches:[SwatchColumn]
    var matchesSavedCheck=false
}

private struct CheckCoverage {
    var fields=[String](),notes=[String]()
    private var columns=[[Int:String]]()
    func labels(_ row:Int)->[String]{columns.map{$0[row] ?? "—"}}

    init(recipes:[[Double]],evidence:[PatchEvidence],rows:[[Int:ProfileCheck.Row]],common:Bool) {
        guard evidence.contains(where:{$0.populations.contains{[.fresh,.holdout,.familiar,.familiarHoldout].contains($0)}}) else{return}
        if !common {notes.append("Measurements or encoding differ. Check A and B separately.")}
        let selections=common ? [Array(evidence.indices)]:evidence.indices.map{[$0]}
        for sides in selections {
            let side=sides[0],precision=evidence[side].precision
            let title=sides.count>1 ? "Outside both fits":(common ? "Outside fit":(side==0 ? "A":"B")+" · Outside fit")
            var faces=0,edges=0,axis=0,neutrals=Array(repeating:0,count:evidence.count),labels=[Int:String]()
            // The original row matches samples across independently sorted profile errors
            for i in recipes.indices where sides.allSatisfy({j in
                let group=evidence[j].populations[i]
                return (group == .fresh || group == .holdout) && evidence[j].recipeSeen[i]==false
            }) {
                let rgb=recipes[i].map(precision.delivered),ends=rgb.filter{$0==0 || $0==1}.count
                var parts=[ends==0 ? "Interior":ends==1 ? "Face":"Edge or corner"]
                if ends==1 {faces+=1}
                if ends>=2 {edges+=1}
                if rgb[0]==rgb[1],rgb[1]==rgb[2] {axis+=1;parts.append("equal RGB")}
                for j in sides {
                    if let lab=rows[j][i]?.predicted,hypot(lab.a,lab.b)<5 {
                        neutrals[j]+=1
                        parts.append((j==0 ? "A":"B")+" C*ab < 5")
                    }
                }
                labels[i]=parts.joined(separator:" · ")
            }
            if labels.isEmpty {
                notes.append(title+" · No unseen RGB checks. Use new printer values on a separate print.")
                continue
            }
            let counts=sides.map{($0==0 ? "A ":"B ")+String(neutrals[$0])}.joined(separator:", ")
            notes.append("\(title) · \(labels.count) checked · \(faces) on faces, \(edges) on edges or corners, \(axis) with equal RGB · Predicted C*ab < 5 · "+counts)
            fields.append(title);columns.append(labels)
        }
    }
}

extension WorkInspector {
    func chosenReadings()throws->(file:WorkFile,table:WorkTable,index:Int)? {
        guard let evidence=file(work.record.evidence) else{return nil}
        let idx=work.record.evidenceTable,tables=try tableList(evidence)
        guard tables.indices.contains(idx) else{throw WorkError("The selected table is missing. Choose the readings again.")}
        return (evidence,tables[idx],idx)
    }
    /// Returns nil when the selected table still needs a column mapping
    static func readingsCheck(_ work:OpenWork,files:[WorkFile],profiles:[WorkICC],readings:(file:WorkFile,table:WorkTable,index:Int),association:(WorkFile,WorkTable,ChartMatch)?,job:TaskJournal?=nil)throws->ReadingsCheck? {
        if job?.cancellation?.isCancelled==true {throw CancellationError()}
        guard !files.isEmpty,files.count==profiles.count else{throw WorkError("Choose the printer profiles to check against these readings.")}
        let (evidence,t,idx)=readings
        if let issue=t.ambiguousColorColumns {throw issue}
        guard !t.explicitlyEmissive else{throw WorkError("Choose reflective printer measurements. Display, camera and scanner readings cannot check a printer profile.")}
        guard let map=work.record.mappings[evidence.id.uuidString+"/\(idx)"] ?? ColumnMap.standard(t) else{return nil}
        job?.phase("Checking patch sources and print conditions")
        let classifications=try zip(files,profiles).map{ f,p in try work.patchEvidence(profile:f,icc:p,evidence:evidence,table:t,index:idx,mapping:map,job:job)}
        let measured=try files.map{try work.measured(evidence,table:t,index:idx,mapping:map,for:$0,job:job)}
        job?.phase("Comparing \(t.rows.count) measured patches")
        let checks=try profiles.indices.map{i in
            if job?.cancellation?.isCancelled==true {throw CancellationError()}
            return try ProfileCheck(profiles[i],table:measured[i].table,mapping:measured[i].mapping,precision:classifications[i].precision,basis:measured[i].basis,includeRepeats:true,cancellation:job?.cancellation)
        }
        var saved=work.record.checks ?? []
        var matches=saved.count==files.count && evidence.digest != nil && evidence.digest==t.sourceDigest && !t.simulated
        var lines:[[ReadingsCheck.Line]]=t.simulated ? [[.init(text:SimulatedInstrument.unmeasured+" You can’t save this check.",headline:true)]]:[]
        for (i,c) in checks.enumerated(){
            let title=i==0 ? "A":"B",groups=classifications[i]
            let result=try SavedCheck.result(in:work.record,profile:files[i],evidence:evidence,index:idx,mapping:map,measured:measured[i],groups:groups,check:c)
            if matches,files[i].digest==profiles[i].digest,result.inputSHA256 != nil,let entry=saved.firstIndex(of:result) {
                saved.remove(at:entry)
            }else{matches=false}
            var own=[ReadingsCheck.Line]()
            own.append(.init(text:title+" · "+measured[i].table.measurementSourceLabel(measured[i].mapping),headline:false))
            if let issue=groups.controlIssue{own.append(.init(text:issue,headline:false))}
            if let notice=groups.measurementNotice{own.append(.init(text:title+" · "+notice,headline:false))}
            for s in result.populations ?? [] {
                let percentile=s.displayPercentile95.map{String(format:" · 95th-percentile ΔE00 %.3f",$0)} ?? ""
                let summary="Median \(String(format:"%.3f",s.median)) ΔE00\(percentile) · Worst \(String(format:"%.3f",s.maximum))"
                own.append(.init(text:"\(title) · \(measured[i].basis.label) · \(t.simulated ? "Simulated · ":"")\(s.population.label) · \(s.count) \(s.count==1 ? "patch":"patches")",headline:true,metrics:summary))
                if let variation=s.maxControlVariation{own.append(.init(text:"Largest difference between control impressions · \(String(format:"%.3f",variation)) ΔE00",headline:false))}
            }
            if groups.populations.contains(.mismatch){own.append(.init(text:"\(title) · The print conditions differ. These readings don’t count toward this revision’s accuracy check.",headline:false))}
            if groups.populations.allSatisfy({$0 == .fit}){own.append(.init(text:"For an independent check, measure a separate print run under the same conditions.",headline:false))}
            if let origin=groups.origin,!origin.reference.isEmpty{own.append(.init(text:"\(title) · \(origin.reference)",headline:false))}
            lines.append(own)
        }
        let byIndex=checks.map{Dictionary(uniqueKeysWithValues:$0.rows.map{($0.index,$0)})}
        let precisions=classifications.map(\.precision),sharedPrecision=precisions.allSatisfy{$0==precisions[0]}
        let displayedPrecisions=sharedPrecision ? [precisions[0]]:precisions
        let valueFields=displayedPrecisions.enumerated().map{side,precision in
            (sharedPrecision ? "":side==0 ? "A · ":"B · ")+(precision==PatchPrecision() ? "Recorded printer values (0–1)":precision.calibration==nil ? "Delivered printer values (0–1)":"Profile inputs before calibration (0–1)")
        }
        let recipes=try map.samples(t).map(\.rgb)
        // FWA can use different fitting whites under the same illuminant, and each profile sorts by its own errors
        let shared=measured.indices.dropFirst().allSatisfy{i in
            measured[i].basis==measured[0].basis && measured[i].table.basis==measured[0].table.basis &&
            measured[i].mapping==measured[0].mapping && checks[0].rows.allSatisfy{byIndex[i][$0.index]?.measured==$0.measured}
        }
        let measuredFields=shared ? ["Measured Lab · "+measured[0].basis.label]:files.indices.map{($0==0 ? "A":"B")+" · measured Lab · "+measured[$0].basis.label}
        let sharedRepeats=shared && sharedPrecision
        let coverage = !t.simulated && map.printerSpace(in:t)=="RGB" && map.device.count==3
            ? CheckCoverage(recipes:recipes,evidence:classifications,rows:byIndex,common:sharedRepeats):nil
        let repeatFields=sharedRepeats ? ["Within-file repeat ΔE00"]:files.indices.map{($0==0 ? "A":"B")+" · Within-file repeat ΔE00 · "+measured[$0].basis.label}
        let controlFields=files.indices.map{($0==0 ? "A":"B")+" · Max control ΔE00 · "+measured[$0].basis.label}
        var fields=["Patch","Chart position"]+valueFields+files.indices.map{$0==0 ? "A · ΔE00":"B · ΔE00"}+measuredFields+files.indices.map{$0==0 ? "A · predicted Lab":"B · predicted Lab"}+files.indices.map{$0==0 ? "A · evidence":"B · evidence"}+repeatFields+controlFields
        if let coverage {fields+=coverage.fields}
        let loc=t.fields.firstIndex(of:"SAMPLE_LOC"),id=t.fields.firstIndex(of:"SAMPLE_ID")
        let assoc=association
        let display=try checks[0].rows.map{ r->[String] in
            if job?.cancellation?.isCancelled==true {throw CancellationError()}
            let chartLoc=assoc.flatMap{(_,chart,m) in m.slots[r.index].flatMap{j in chart.fields.firstIndex(of:"SAMPLE_LOC").map{chart.rows[j][$0]}}}
            let nums=byIndex.indices.map{classifications[$0].populations[r.index] == .mismatch ? "—":String(format:"%.3f",byIndex[$0][r.index]!.error)},labs=byIndex.map{$0[r.index]!.predicted.label}
            let measuredLabs=shared ? [r.measured.label]:byIndex.map{$0[r.index]!.measured.label}
            let evidenceLabels=classifications.map{ c in
                (t.simulated ? "Simulated · ":"")+c.detail(for:r.index)
            }
            let variation=classifications.map{$0.controlVariation[r.index]}
            let rgb=displayedPrecisions.map{precision in recipes[r.index].map{String(format:"%.7f",precision.delivered($0))}.joined(separator:"  ")}
            let repeats=sharedRepeats ? [r.variation]:byIndex.map{$0[r.index]?.variation}
            let spreads=(repeats+variation).map{$0.map{String(format:"%.3f",$0)} ?? "—"}
            let identity=[id.map{t.rows[r.index][$0]} ?? String(r.index+1),chartLoc ?? loc.map{t.rows[r.index][$0]} ?? "Unknown"]
            return identity+rgb+nums+measuredLabs+labs+evidenceLabels+spreads+(coverage?.labels(r.index) ?? [])
        }
        let firstLab=2+valueFields.count+files.count
        let notes:[String]=displayedPrecisions.enumerated().compactMap{side,precision in
            let prefix=sharedPrecision ? "":side==0 ? "A · ":"B · "
            var messages=[String]()
            if precision.dithered==true {messages.append("Dithered 8-bit TIFF · effective 16-bit patch average")}
            if precision.calibration != nil {messages.append("Repeats use printed codes after calibration. Predictions use the original profile inputs.")}
            return messages.isEmpty ? nil:prefix+messages.joined(separator:" · ")
        }
        return ReadingsCheck(evidence:evidence,index:idx,source:"\(evidence.path) · table \(idx+1) · ColorSync · absolute colorimetric",lines:lines,
                             notes:notes+(coverage?.notes ?? []),fields:fields,rows:display,swatches:(firstLab..<(firstLab+measuredFields.count+files.count)).map{SwatchColumn(.lab(.d50),[$0])},matchesSavedCheck:matches)
    }
    struct CheckDestination:Equatable {
        let folder:URL,project:UUID?,name:String,owner:String?
        var description:String {name=="Project History" ? (owner.map{name+" for “"+$0+"”"} ?? name):name}
        func title(saved:Bool)->String {
            saved ? "Save New Check to "+name+"…":"Save Check to "+name
        }
    }
    func checkDestination(owner:ProfileProject?)->CheckDestination {
        var record=work.record
        // ProjectFolders uses the date to route checks to Validation even before their first save.
        record.checked=record.checked ?? Date()
        guard let id=record.project,let folder=projectLibrary?(id,record),folder.standardizedFileURL != library.standardizedFileURL else{
            return CheckDestination(folder:library,project:nil,name:"Library",owner:nil)
        }
        let project=owner?.id==id ? owner:nil
        let title=project?.title ?? record.projectName
        let current=project?.unfiled ?? (title=="Current Work")
        return CheckDestination(folder:folder,project:id,name:current ? "Current Work":"Project History",owner:current ? "Current Work":title)
    }
    func saveCheck(to destination:CheckDestination)throws {
        let saved=try checkPackage()
        let actual=saved.record.project.flatMap{projectLibrary?($0,saved.record)} ?? library
        guard actual.standardizedFileURL==destination.folder.standardizedFileURL else{
            throw WorkError("The check destination changed. Reopen the results and choose Save Check again.")
        }
        try FileManager.default.createDirectory(at:destination.folder,withIntermediateDirectories:true)
        save(to:destination.folder.appendingPathComponent(UUID().uuidString+".lightpresswork"),source:saved,ownership:.link,check:destination)
    }
    func checkPackage()throws->OpenWork {
        guard let evidence=file(work.record.evidence) else{throw WorkError("Choose measured patches.")}
        if try chosenReadings()?.table.simulated==true {throw WorkError(SimulatedInstrument.unmeasured+" You can’t save this check.")}
        try work.requireJoinedSources(evidence,measured:work.record.mappings[evidence.id.uuidString+"/\(work.record.evidenceTable)"]?.measured)
        var saved=work.selection(Set([work.record.a,work.record.b].compactMap{$0}+[evidence.id]),includeComparison:true)
        saved.record.name="Check · "+evidence.name;saved.record.checked=Date()
        return saved
    }
    func mapDialog(_ file:WorkFile,_ t:WorkTable,index:Int,then:(()->Void)?=nil){
        let a=NSAlert();a.messageText="Interpret columns";let confirm=a.addButton(withTitle:"Use mapping");a.addButton(withTitle:"Cancel")
        a.informativeText=file.name+" · Table "+String(index+1)
        let key=file.id.uuidString+"/\(index)",old=work.record.mappings[key]
        let picker=MeasurementColumnPicker(t.fields,saved:old)
        let gated=formGate(picker.view,confirm:confirm,watching:[]){
            guard let map=picker.mapping else{return picker.prompt}
            do{_=try map.samples(t);return nil}catch{return failureDetail(error)}
        }
        picker.refresh=gated.refresh
        a.fitAccessory(gated.view,relativeTo:window,preferredWidth:384)
        a.beginSheetModal(for:window){[weak self] res in guard res == .alertFirstButtonReturn,let self,let map=picker.mapping,(try? map.samples(t)) != nil else{return}
            self.work.record.mappings[key]=map
            if let then {then()}else{self.render()}
        }
    }
    func joinDialog(_ left:WorkFile,_ t:WorkTable,index:Int){
        do{try t.requireJoinSource();try work.requireJoinedSources(left)}catch{self.error(error);return}
        selectFile("Join by patch ID",importTitle:"Import data table",candidates:work.record.files.filter{$0.isTable && $0.id != left.id},ext:["csv","tsv","ti1","ti2","ti3","cgats"],detail:"Choose a file to join with “"+left.name+"”."){[weak self] right in
            guard let self else{return}
            do {
                let tables=try self.tableList(right)
                self.pick("Right table · "+right.name,tables.enumerated().map{"\($0.offset+1) · \($0.element.kind) · \($0.element.rows.count) \($0.element.rows.count==1 ? "row":"rows")"},detail:"Choose the table with matching patch IDs."){j in
                    let u=tables[j]
                    do{try u.requireJoinSource();try self.work.requireJoinedSources(right)}catch{self.error(error);return}
                    let a=PatchJoin.Source(file:left,table:t,index:index),b=PatchJoin.Source(file:right,table:u,index:j)
                    self.pickJoinColumns(a,b)
                }
            }catch{self.error(error)}
        }
    }

    private func pickJoinColumns(_ a:PatchJoin.Source,_ b:PatchJoin.Source,left:Int=0,right:Int=0){
        let sheet=NSAlert()
        sheet.messageText="Choose ID columns"
        sheet.addButton(withTitle:"Preview Join");sheet.addButton(withTitle:"Cancel")
        func picker(_ source:PatchJoin.Source,_ selected:Int,_ side:String)->NSPopUpButton {
            let p=NSPopUpButton()
            p.addItems(withTitles:source.table.fields.indices.map{source.columnTitle($0)})
            p.selectItem(at:selected);p.lineBreakMode = .byTruncatingMiddle
            p.setAccessibilityLabel(side+" ID column · "+source.title)
            p.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            return p
        }
        let x=picker(a,left,"Left"),y=picker(b,right,"Right")
        let grid=NSGridView(views:[[label("Left · "+a.title,13,.semibold)],[x],[label("Right · "+b.title,13,.semibold)],[y]])
        grid.rowSpacing=5;grid.row(at:2).topPadding=11;grid.column(at:0).xPlacement = .fill
        sheet.fitAccessory(grid,relativeTo:window,preferredWidth:340)
        sheet.beginSheetModal(for:window){[weak self] response in
            guard response == .alertFirstButtonReturn else{return}
            self?.previewJoin(a,b,x:x.indexOfSelectedItem,y:y.indexOfSelectedItem)
        }
    }

    private func previewJoin(_ a:PatchJoin.Source,_ b:PatchJoin.Source,x:Int,y:Int){
        let join=PatchJoin(a.table,b.table,x:x,y:y)
        let sheet=NSAlert();sheet.messageText="Preview join"
        sheet.informativeText=join.summary+"\n\nLeft · "+a.title+" › "+a.columnTitle(x)+"\nRight · "+b.title+" › "+b.columnTitle(y)
        let grid=WorkGrid(["ID","Left rows","Right rows","Result","Left sample","Right sample"],join.preview,title:"Join preview")
        sheet.addButton(withTitle:"Keep Matched Rows").isEnabled = !join.matches.isEmpty
        sheet.addButton(withTitle:"Cancel");sheet.addButton(withTitle:"Change Columns…")
        sheet.fitAccessory(grid,relativeTo:window)
        sheet.beginSheetModal(for:window){[weak self] response in
            guard let self else{return}
            if response == .alertThirdButtonReturn {self.pickJoinColumns(a,b,left:x,right:y);return}
            guard response == .alertFirstButtonReturn,!join.matches.isEmpty else{return}
            do {
                let folder=self.scratch.appendingPathComponent(UUID().uuidString);try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
                let url=folder.appendingPathComponent("Joined.csv"),rows=[a.table.fields+b.table.fields]+join.matches
                let csv=rows.map{$0.map{"\""+$0.replacingOccurrences(of:"\"",with:"\"\"")+"\""}.joined(separator:",")}.joined(separator:"\n")
                try csv.write(to:url,atomically:true,encoding:.utf8)
                let f=self.include(url),receipt=folder.appendingPathComponent("Join.json")
                let recipe:[String:Any]=["derived":f.id.uuidString,"left":a.file.id.uuidString,"right":b.file.id.uuidString,"leftTable":a.index,"rightTable":b.index,"leftColumn":x,"rightColumn":y,"match":"unique IDs only"]
                try JSONSerialization.data(withJSONObject:recipe,options:.prettyPrinted).write(to:receipt);let origin=self.include(receipt);self.work.depend(f,on:[a.file,b.file,origin]);self.choose(f)
            }catch{self.error(error)}
        }
    }
}

struct PatchJoin {
    struct Source {
        let file:WorkFile,table:WorkTable,index:Int
        var title:String {file.name+" · Table \(index+1)"}
        func columnTitle(_ i:Int)->String {
            let example=table.rows.lazy.map{$0[i].trimmingCharacters(in:.whitespacesAndNewlines)}.first{!$0.isEmpty}
            return "\(i+1) · "+table.fields[i]+(example.map{" · e.g. "+String($0.prefix(48))} ?? " · empty")
        }
    }
    let matches:[[String]],preview:[[String]],summary:String
    init(_ left:WorkTable,_ right:WorkTable,x:Int,y:Int){
        func key(_ id:String)->String {id.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? "":id}
        let a=Dictionary(grouping:left.rows,by:{key($0[x])}),b=Dictionary(grouping:right.rows,by:{key($0[y])})
        var accepted=Set<String>(),issues=[[String]](),paired=[[String]]()
        var duplicates=(0,0),unmatched=(0,0)
        func sample(_ row:[String]?,except:Int)->String {
            guard let row else{return "—"}
            return row.indices.filter{$0 != except}.prefix(4).map{String(row[$0].prefix(32))}.joined(separator:" · ")
        }
        for id in Set(a.keys).union(b.keys).sorted() {
            let l=a[id] ?? [],r=b[id] ?? []
            let state:String
            if id.isEmpty {state="Blank ID"}
            else if l.count>1 || r.count>1 {state="Duplicate";duplicates.0+=l.count;duplicates.1+=r.count}
            else if l.isEmpty || r.isEmpty {state="Unmatched";unmatched.0+=l.count;unmatched.1+=r.count}
            else {state="Match";accepted.insert(id)}
            let row=[id,String(l.count),String(r.count),state,sample(l.first,except:x),sample(r.first,except:y)]
            if state=="Match" {paired.append(row)}else{issues.append(row)}
        }
        matches=left.rows.compactMap{row in
            guard accepted.contains(row[x]),let other=b[row[x]]?.first else{return nil}
            return row+other
        }
        preview=issues+paired
        summary="\(matches.count) unique \(matches.count==1 ? "match":"matches"). Rows excluded on the left and right\n"
            + "Blank IDs \(a[""]?.count ?? 0) / \(b[""]?.count ?? 0) · Duplicate IDs \(duplicates.0) / \(duplicates.1) · Unmatched IDs \(unmatched.0) / \(unmatched.1)"
    }
}

final class MeasurementColumnPicker {
    private let fields:[String],device:[LivePopUpButton],measured:[LivePopUpButton]
    private let axes=[label("First"),label("Second"),label("Third")]
    let units=LivePopUpButton(),kind=LivePopUpButton(),view:NSStackView
    private var manual:Bool
    var refresh:(()->Void)?

    init(_ fields:[String],saved:ColumnMap?) {
        self.fields=fields
        manual=saved != nil
        func column()->LivePopUpButton {
            let control=LivePopUpButton()
            control.addItem(withTitle:"Choose column")
            control.addItems(withTitles:fields.enumerated().map{"\($0.offset+1) · \($0.element)"})
            control.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            return control
        }
        device=(0..<3).map{_ in column()}
        measured=(0..<3).map{_ in column()}
        units.addItems(withTitles:["Choose RGB range","0–1","0–100","0–255"])
        units.selectItem(at:saved.flatMap{[1.0,100,255].firstIndex(of:$0.maximum)}.map{$0+1} ?? 0)
        units.setAccessibilityLabel("Device RGB range")
        kind.addItems(withTitles:["Choose measured values","D50 Lab · L* a* b*","D50 XYZ · Y white = 100"])
        kind.selectItem(at:saved.map{$0.xyz ? 2:1} ?? 0)
        kind.setAccessibilityLabel("Measured units")
        let deviceLabels=["Red","Green","Blue"].map{label($0)}
        let rgb=NSGridView(views:[[label("RGB range"),units]]+zip(deviceLabels,device).map{[$0.0,$0.1]})
        let values=NSGridView(views:[[label("Units"),kind]]+zip(axes,measured).map{[$0.0,$0.1]})
        for grid in [rgb,values] {
            grid.rowSpacing=8;grid.columnSpacing=12
            grid.column(at:0).xPlacement = .trailing
            grid.column(at:0).width=ceil(label("Y (white = 100)").fittingSize.width)+4
            grid.column(at:1).xPlacement = .fill
        }
        let first=workStack([inspectorHeading("Device RGB"),rgb],vertical:true)
        let second=workStack([inspectorHeading("Measured values"),values],vertical:true)
        view=workStack([first,second],vertical:true)
        view.spacing=20
        for item in [first,second,rgb,values] {item.widthAnchor.constraint(equalTo:view.widthAnchor).isActive=true}
        for (i,control) in device.enumerated() {
            let names=["device_"+["R","G","B"][i],rgbFields[i]]
            let matches=fields.indices.filter{names.contains(fields[$0])}
            let choice=saved.flatMap{$0.device.indices.contains(i) ? $0.device[i]:nil} ?? (matches.count==1 ? matches[0]:nil)
            if let choice,fields.indices.contains(choice) {control.selectItem(at:choice+1)}
            control.setAccessibilityLabel("Device "+deviceLabels[i].stringValue.lowercased()+" column")
            control.changed={[weak self] in self?.refresh?()}
        }
        for (i,control) in measured.enumerated() {
            if let saved,saved.measured.indices.contains(i),fields.indices.contains(saved.measured[i]) {
                control.selectItem(at:saved.measured[i]+1)
            }
            control.changed={[weak self] in self?.manual=true;self?.refresh?()}
        }
        units.changed={[weak self] in self?.refresh?()}
        kind.changed={[weak self] in self?.changeUnits();self?.refresh?()}
        updateAxes()
    }

    private var xyz:Bool {kind.indexOfSelectedItem==2}
    private func updateAxes(){
        let titles=kind.indexOfSelectedItem==0 ? ["First","Second","Third"]:xyz ? ["X","Y (white = 100)","Z"]:["L*","a*","b*"]
        for i in measured.indices {
            axes[i].stringValue=titles[i]
            measured[i].setAccessibilityLabel(titles[i]+" measurement column")
            measured[i].isEnabled=kind.indexOfSelectedItem>0
        }
    }
    private func changeUnits(){
        updateAxes()
        let suggestions=ColumnMap.suggestedColumns(fields,names:xyz ? xyzFields:labFields)
        for (i,control) in measured.enumerated() {
            let guess=kind.indexOfSelectedItem==0 ? 0:(suggestions[i] ?? -1)+1
            control.selectItem(at:manual && control.indexOfSelectedItem != guess ? 0:guess)
        }
        if let window=view.window,kind.indexOfSelectedItem>0 {
            let message=axes.map(\.stringValue).joined(separator:", ")+". "+prompt
            NSAccessibility.post(element:window,notification:.announcementRequested,userInfo:[.announcement:message,.priority:NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }
    var prompt:String {
        guard kind.indexOfSelectedItem>0,measured.contains(where:{$0.indexOfSelectedItem<=0}) else{return ""}
        return "Confirm the measurement columns for "+(xyz ? "D50 XYZ.":"D50 Lab.")
    }
    var mapping:ColumnMap? {
        guard units.indexOfSelectedItem>0,kind.indexOfSelectedItem>0,(device+measured).allSatisfy({$0.indexOfSelectedItem>0}) else{return nil}
        return ColumnMap(device:device.map{$0.indexOfSelectedItem-1},measured:measured.map{$0.indexOfSelectedItem-1},xyz:xyz,maximum:[1,100,255][units.indexOfSelectedItem-1])
    }
}

final class WorkSlider:NSSlider {
    let change:(Double)->Void
    init(value:Double,min:Double,max:Double,change:@escaping(Double)->Void){
        self.change=change;super.init(frame:.zero);minValue=min;maxValue=max;doubleValue=value;isContinuous=true;target=self;action=#selector(move)
    }
    @objc private func move(){change(doubleValue)}
    required init?(coder:NSCoder){fatalError()}
}
final class LinkedProofScroll:NSScrollView {
    var onPan:(()->Void)?,onFocus:(()->Void)?,onZoom:((CGFloat)->Void)?
    private var lastOrigin:NSPoint?
    override func reflectScrolledClipView(_ c:NSClipView){
        super.reflectScrolledClipView(c)
        (documentView as? ProofImageView)?.updateDivider()
        if lastOrigin != c.bounds.origin{lastOrigin=c.bounds.origin;onPan?()}
    }
    override func magnify(with event:NSEvent){if let onZoom{onZoom(1+event.magnification)}else{super.magnify(with:event)}}
    override func scrollWheel(with event:NSEvent){onFocus?();super.scrollWheel(with:event)}
    func move(to origin:NSPoint){
        let clip=contentView
        clip.scroll(to:clip.constrainBoundsRect(NSRect(origin:origin,size:clip.bounds.size)).origin)
        reflectScrolledClipView(clip)
    }
}
