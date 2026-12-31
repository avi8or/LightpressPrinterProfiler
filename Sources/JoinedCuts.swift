import AppKit

struct JoinedCutBundle {
    let names:[String],targets:[String:String],manifestSHA256:String,inventorySHA256:String
    private let inventoryID:UUID
    static func names(in design:ImportedTargetDesign)throws->[String]{
        guard let item=design.companions.first(where:{$0.0.name=="patch-roles.csv"}) else{return []}
        guard let table=try WorkTable.read(item.1).first,let i=table.fields.firstIndex(of:"chart") else{throw WorkError("Couldn’t find the chart column in “\(item.1.path)”. Restore patch-roles.csv from the complete target set.")}
        var seen=Set<String>()
        return table.rows.map{$0[i]}.filter{seen.insert($0).inserted}
    }
    init(_ design:ImportedTargetDesign)throws {
        names=try Self.names(in:design)
        guard names.count>1,let manifest=design.companions.first(where:{$0.0.name=="patch-roles.csv"}),
              let inventory=design.companions.first(where:{$0.0.name=="SHA256SUMS"}) else{throw WorkError("Restore the full set of cuts, including the original patch-roles.csv and SHA256SUMS files.")}
        inventoryID=inventory.0.id
        manifestSHA256=try OpenWork.stream(manifest.1).digest;inventorySHA256=try OpenWork.stream(inventory.1).digest
        guard manifest.0.digest==manifestSHA256,inventory.0.digest==inventorySHA256 else{
            throw WorkError("The patch roles or target inventory changed. Restore the original chart set.")
        }
        let hashes=try ChartAssets.manifestHashes(inventory.1)
        guard hashes["patch-roles.csv"]==manifestSHA256 else{throw WorkError("The patch roles don’t match the original set of cuts. Restore patch-roles.csv and SHA256SUMS from the same target folder.")}
        var targets=[String:String]()
        for name in names {
            guard !name.isEmpty,name==(name as NSString).lastPathComponent,let digest=hashes[name+".ti2"] else{throw WorkError("Couldn’t verify the inventory entry for cut “"+name+"”. Restore SHA256SUMS from the complete set.")}
            targets[name]=digest
        }
        self.targets=targets
    }
    func sources(for name:String,in designs:[ImportedTargetDesign])throws->[ImportedTargetDesign] {
        let matches=designs.filter{design in
            design.file.name==name+".ti2" && design.file.digest==targets[name] &&
            design.companions.contains{$0.0.name=="SHA256SUMS" && $0.0.digest==inventorySHA256} &&
            design.companions.contains{$0.0.name=="patch-roles.csv" && $0.0.digest==manifestSHA256}
        }
        guard !matches.isEmpty else{throw WorkError("Restore "+name+".ti2 with the original patch roles and inventory for these cuts.")}
        // Generated cuts share an inventory ID, but separately imported siblings may share only its checksum
        let sameInventory=matches.filter{$0.companions.contains{$0.0.id==inventoryID}}
        return sameInventory.isEmpty ? matches:sameInventory
    }
}

struct JoinedCutReceipt:Codable {
    struct Member:Codable {
        let name:String,chart:UUID,chartSHA256:String,raw:UUID,rawSHA256:String,printJobID:UUID?
        let sampleIDs:[String],roles:[ChartPatchRole]
        var subset:MeasuredSubset?
    }
    let inputSHA256:String,manifestSHA256:String,inventorySHA256:String,precision:PatchPrecision
    let conditionSHA256:String?,condition:[String:String]?,physicalConditionID:String?,conditionEvidence:String,mode:String
    let members:[Member],manifest:UUID,document:UUID

    // A refit can use reserved patches while still excluding the operator’s omissions.
    func roles(for file:UUID,digest:String,in fitted:[ChartPatchRole])->[ChartPatchRole]? {
        var start=0
        for member in members {
            let end=start+member.roles.count
            if member.raw==file,member.rawSHA256==digest,end<=fitted.count {return Array(fitted[start..<end])}
            start=end
        }
        return nil
    }
}

extension OpenWork {
    func joinedCutSource(for reading:WorkFile)->(WorkFile,JoinedCutReceipt)? {
        guard record.roundMerges?[reading.id.uuidString]==nil,let receipts=record.joinedCuts else{return nil}
        let occurrence=record.files.first{$0.id==reading.id} ?? reading
        if let receipt=receipts[occurrence.id.uuidString]{return (occurrence,receipt)}
        for id in occurrence.dependencies ?? [] {
            if let parent=record.files.first(where:{$0.id==id}),let receipt=receipts[id.uuidString] {return (parent,receipt)}
        }
        return nil
    }
    func joinedCutPlan(_ reading:WorkFile,table:WorkTable)throws->PatchPlan? {
        guard let (source,receipt)=joinedCutSource(for:reading) else{return nil}
        let original=source.id==reading.id ? table:try WorkTable.read(url(source)).first
        guard let original,original.sourceDigest==receipt.inputSHA256,original.fields==table.fields,
              let id=table.fields.firstIndex(of:"SAMPLE_ID") else{throw WorkError("“\(reading.name)” doesn’t match the joined record. Restore the original joined TI3 or join the readings again.")}
        let roles=receipt.members.flatMap(\.roles)
        guard roles.count==original.rows.count else{throw WorkError("The joined record lists \(roles.count) patch roles for \(original.rows.count) rows. Restore the original TI3 or join the cuts again.")}
        var used=Set<Int>()
        let selected=try table.rows.map{row->ChartPatchRole in
            guard let number=Int(row[id]),number>0,number<=roles.count,used.insert(number).inserted,
                  original.rows[number-1]==row else{throw WorkError("Sample “\(row[id])” in “\(reading.name)” doesn’t match a unique original row. Rejoin the original cut measurements.")}
            return roles[number-1]
        }
        var plan=PatchPlan(roles:selected,readingsSHA256:table.sourceDigest,chartSHA256:receipt.inventorySHA256,manifestSHA256:receipt.manifestSHA256,conditionSHA256:receipt.conditionSHA256,condition:receipt.condition,precision:receipt.precision,measurementMode:receipt.mode)
        plan.files=record.files.filter{[receipt.manifest,receipt.document].contains($0.id)}
        plan.subsets=receipt.members.compactMap(\.subset)
        return plan
    }
}

struct JoinedCuts {
    static func selectedIndex(_ choices:[ProjectMeasurements.Input],selection:ProjectMeasurements.Input?)->Int? {
        choices.firstIndex{$0.file.id==selection?.file.id}
    }
    static func problem(_ cuts:[ProjectMeasurements],mode:String?,reference:String)->String? {
        let missingReference=reference.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        var known:String?,settings=[[String:String]](),labels=[String]()
        for (index,data) in cuts.enumerated() {
            let name="Cut \(index+1)"
            guard let input=data.selection else{return "Choose a reading for "+name+"."}
            let source=data.sources[input.file.id.uuidString],print=source?.print
            var record=WorkRecord(name:name,files:[input.file])
            record.acquisitionAttempts=data.sessions.history[input.file.id]
            if let source {record.fileSources=[input.file.id.uuidString:source]}
            do {
                if let value=try WorkRecord.checkedMode(of:input.file,table:input.table,among:[record]) {
                    if known != nil && known != value {return name+" was measured in "+value+". Choose readings with the same measurement condition."}
                    if let mode,mode != value {return name+" was measured in "+value+". Choose "+value+" or use the recorded condition."}
                    known=value
                }else if mode==nil {
                    return name+" has no recorded condition. Choose the measurement condition"+(missingReference ? " and enter a job reference.":".")
                }else if missingReference {
                    return name+" has no recorded condition. Enter a job reference."
                }
                if let print {
                    settings.append(print.condition);labels.append(name)
                    try CompatibleRound.checkConditions(settings)
                    try CompatibleRound.checkCalibration(settings,labels:labels)
                }
            }catch{return name+" · "+failureDetail(error)}
            if missingReference,print?.conditionID==nil {return name+" has incomplete print settings. Enter a job reference."}
        }
        return nil
    }
    typealias Retry=(Int?,Error)->Void
    static func choose(_ cuts:[ProjectMeasurements],bundle:JoinedCutBundle,window:NSWindow,selections:[String:ProfilePatchSelection]=[:],
                       accept:@escaping([ProjectMeasurements],String?,String,@escaping Retry)->Void)throws {
        guard cuts.count==bundle.names.count else{throw WorkError("Choose readings for every cut in this target.")}
        let choices=try zip(bundle.names,cuts).map{name,data->[ProjectMeasurements.Input] in
            let eligible=data.sets.filter{data.isFitSource($0) && (data.isComplete($0) || data.measuredSubset($0) != nil)}
            guard !eligible.isEmpty else{throw WorkError("Choose a reading for “"+name+"” in Measure & review or import matching readings for this cut.")}
            return eligible
        }
        var pickers=[LivePopUpButton](),rows=[[NSView]]()
        for i in cuts.indices {
            let picker=LivePopUpButton()
            for input in choices[i] {
                let id=input.file.id
                let label=cuts[i].sources[id.uuidString]?.print.map{$0.name+" · "+$0.printed.formatted(date:.abbreviated,time:.shortened)} ?? input.file.name
                let coverage=cuts[i].isComplete(input) ? "":"Partial · \(input.table.rows.count) read · "
                let omitted=selections[id.uuidString]?.omitted.count ?? 0
                let title=coverage+(omitted>0 ? "\(omitted) omitted · ":"")+label+" · "+String(id.uuidString.prefix(8))
                picker.menu?.addItem(withTitle:title,action:nil,keyEquivalent:"").toolTip=input.url.path
            }
            if let current=selectedIndex(choices[i],selection:cuts[i].selection){picker.selectItem(at:current)}
            else if choices[i].count>1{picker.insertItem(withTitle:"Choose a reading…",at:0);picker.selectItem(at:0)}
            let cut=NSTextField(labelWithString:bundle.names[i]);cut.lineBreakMode = .byTruncatingMiddle;cut.toolTip=bundle.names[i]
            cut.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            picker.lineBreakMode = .byTruncatingMiddle;picker.setAccessibilityLabel(bundle.names[i]+" readings")
            pickers.append(picker);rows.append([cut,picker])
        }
        let mode=LivePopUpButton();mode.addItems(withTitles:["Use recorded condition"]+ChartAcquisition.modes.map(\.0))
        let ticket=LiveTextField();ticket.placeholderString="Job ID or setup record"
        ticket.setAccessibilityLabel("Job reference");mode.setAccessibilityLabel("Measurement condition")
        rows += [[NSTextField(labelWithString:"Job reference"),ticket],[NSTextField(labelWithString:"Measurement condition"),mode]]
        let grid=NSGridView(views:rows);grid.column(at:0).xPlacement = .trailing
        grid.columnSpacing=12;grid.rowSpacing=8
        grid.row(at:pickers.count).topPadding=10
        grid.column(at:1).xPlacement = .fill
        let a=NSAlert();a.messageText="Join all cuts"
        let instruction="Choose one reading per cut. Use the same printer, media, quality and measurement condition with color correction off for every cut."
        let confirm=a.addButton(withTitle:"Prepare build");a.addButton(withTitle:"Cancel")
        func selection()->[ProjectMeasurements] {
            var selected=cuts
            for i in selected.indices {
                let index=pickers[i].indexOfSelectedItem-(pickers[i].numberOfItems-choices[i].count)
                selected[i].selection=choices[i].indices.contains(index) ? choices[i][index]:nil
            }
            return selected
        }
        func condition()->String? {mode.indexOfSelectedItem==0 ? nil:mode.titleOfSelectedItem}
        let gated=formGate(grid,confirm:confirm,watching:[ticket]){
            problem(selection(),mode:condition(),reference:ticket.stringValue)
        }
        mode.changed=gated.refresh
        for picker in pickers {picker.changed=gated.refresh}
        a.informativeText=instruction
        a.fitAccessory(gated.view,relativeTo:window,preferredWidth:460)
        func present(_ failure:String?=nil,focus:Int?=nil) {
            a.informativeText=failure ?? instruction
            if let focus,pickers.indices.contains(focus) {
                let picker=pickers[focus]
                if picker.numberOfItems==choices[focus].count {picker.insertItem(withTitle:"Choose a reading…",at:0)}
                picker.selectItem(at:0);a.window.initialFirstResponder=picker
            }
            gated.refresh()
            a.beginSheetModal(for:window){response in
                guard response == .alertFirstButtonReturn else{return}
                let selected=selection(),mode=condition(),reference=ticket.stringValue
                if let issue=problem(selected,mode:mode,reference:reference) {present(issue);return}
                let omissions=selected.indices.compactMap{i -> String? in
                    guard let input=selected[i].selection,let subset=selected[i].measuredSubset(input),
                          selections[input.file.id.uuidString]?.finished != true else{return nil}
                    return bundle.names[i]+" · "+subset.summary
                }
                func prepare(){
                    accept(selected,mode,reference){index,error in
                        DispatchQueue.main.async{present(failureDetail(error),focus:index)}
                    }
                }
                guard !omissions.isEmpty else{prepare();return}
                let warning=NSAlert()
                warning.messageText="Join these cuts without the unread patches?"
                warning.informativeText=omissions.joined(separator:"\n")+"\n\nMissing colors can reduce profile accuracy. You can still continue each reading in Measure & review."
                warning.addButton(withTitle:"Cancel")
                warning.addButton(withTitle:"Use Measured Patches")
                warning.beginSheetModal(for:window){answer in
                    if answer == .alertSecondButtonReturn {prepare()}else{present()}
                }
            }
            if let focus,pickers.indices.contains(focus) {a.window.makeFirstResponder(pickers[focus])}
        }
        present()
    }
    struct Cut {
        let name:String,work:OpenWork,target:WorkFile,raw:WorkFile
        var subset:MeasuredSubset?=nil
        var selection:ProfilePatchSelection?
    }
    /// The receipt maps each local row ID back to its cut and original SAMPLE_ID
    static func assemble(_ cuts:[Cut],bundle:JoinedCutBundle,mode requestedMode:String?,evidence:String,folder:URL,checking:(Int?)->Void={_ in})throws->(OpenWork,WorkFile) {
        let fm=FileManager.default
        guard cuts.map(\.name)==bundle.names,let first=cuts.first else{throw WorkError("Choose a reading for every cut in this target.")}
        var result=OpenWork(record:WorkRecord(name:"Joined characterization cuts",project:first.work.record.project))
        var captured=[JoinedCutReceipt.Member](),lines=[String](),allModes=Set<String>(),confirmed=[PrintJobSnapshot]()
        var settings=[(label:String,values:[String:String])]()
        var base:WorkTable?,calibration=[WorkTable](),precision:PatchPrecision?,conditionSHA:String?,condition:[String:String]?,manifest:WorkFile?
        var rawHashes=Set<String>(),dependencies=[WorkFile]()
        let fields=["COLOR_REP","TARGET_INSTRUMENT","SPECTRAL_BANDS","SPECTRAL_START_NM","SPECTRAL_END_NM","SPECTRAL_NORM","NORMALIZED_TO_Y_100","INSTRUMENT_TYPE_SPECTRAL","DEVCALSTD","INSTRUMENT_FILTER","MEASUREMENT_SOURCE"]
        var missingPhysical=false,missingMode=false
        for (index,cut) in cuts.enumerated() {
            checking(index)
            let work=cut.work,rawURL=try work.url(cut.raw)
            let tables=try WorkTable.read(rawURL)
            guard let raw=tables.first,let hash=raw.sourceDigest,rawHashes.insert(hash).inserted,
                  cut.raw.digest.map({$0==hash}) ?? true,
                  let target=try WorkTable.read(work.url(cut.target),indexOnly:true).first,let chartHash=target.sourceDigest,
                  bundle.targets[cut.name]==chartHash,
                  let id=raw.fields.firstIndex(of:"SAMPLE_ID"),Set(raw.fields).count==raw.fields.count else{throw WorkError("Couldn’t verify “"+cut.raw.name+"” for “"+cut.name+"”. Choose a different reading for each cut, with the original TI2 and unique sample IDs.")}
            try ProjectChart.check(raw,against:target)
            if let subset=cut.subset {
                guard subset==MeasuredSubset(reading:cut.raw,table:raw,target:cut.target,chart:target) else{
                    throw WorkError("The readings or missing patches changed for “"+cut.name+"”. Select the cut again and review the unread patches.")
                }
            }else if raw.rows.count != target.rows.count {
                throw WorkError("“"+cut.name+"” has unread patches. Continue the reading in Measure & review or confirm the omissions before joining.")
            }
            // Reusing the first TI3 header could hide a simulated reading on another cut
            try work.record.requireBuildInput(cut.raw,table:raw,subset:cut.subset)
            let spectral=raw.fields.indices.filter{raw.fields[$0].hasPrefix("SPEC_")}
            guard raw.metadata["SPECTRAL_BANDS"].map({Int($0)==spectral.count}) ?? true,
                  raw.rows.allSatisfy({raw.values($0,spectral) != nil}) else{throw WorkError("Invalid spectral readings for "+cut.name+". Check SPECTRAL_BANDS and the spectral columns in “"+cut.raw.name+"”.")}
            let plan=try work.patchPlan(cut.raw,table:raw,target:cut.target).applying(cut.selection)
            guard plan.manifestSHA256==bundle.manifestSHA256,let sum=plan.files.first(where:{$0.name=="SHA256SUMS"}),
                  try OpenWork.stream(work.url(sum)).digest==bundle.inventorySHA256,
                  let roles=plan.files.first(where:{$0.name=="patch-roles.csv"}) else{throw WorkError("“"+cut.name+"” belongs to another target set. Choose cuts from the same generated target folder.")}
            if let p=precision,plan.precision != p{throw WorkError("Printed RGB precision differs between cuts. Use readings from the same printed target set.")}
            precision=plan.precision
            guard let basis=raw.comparisonBasis,base.map({$0.comparisonBasis==basis}) ?? true else{
                throw WorkError(cut.name+" has a different or unavailable illuminant, observer or reference white. Choose cuts measured under the same conditions.")
            }
            if let parent=base {
                guard Set(parent.fields)==Set(raw.fields),fields.allSatisfy({parent.metadata[$0]==raw.metadata[$0]}),
                      calibration.count==tables.count-1,
                      zip(calibration,tables.dropFirst()).allSatisfy({a,b in a.kind==b.kind && a.fields==b.fields && a.rows==b.rows && a.metadata.filter{$0.key != "CREATED"}==b.metadata.filter{$0.key != "CREATED"}})
                else{throw WorkError("The instrument, measured fields, spectral sampling or calibration tables differ between cuts. Choose a reading for “\(cut.name)” with the same settings as “\(first.name)”.")}
            }else{base=raw;calibration=Array(tables.dropFirst());conditionSHA=plan.conditionSHA256;condition=plan.condition;manifest=roles}
            guard plan.conditionSHA256==conditionSHA else{throw WorkError("The planned print conditions differ between cuts.")}
            let attempt=work.record.acquisition(for:cut.raw)
            if let attempt,attempt.outcome != (cut.subset==nil ? .complete:.partial) || attempt.targetSHA256 != chartHash || attempt.rawSHA256 != hash {
                throw WorkError("The reading record for “"+cut.name+"” doesn’t match its measurements. Select the original readings and patch reference.")
            }
            let source=work.record.fileSources?[cut.raw.id.uuidString]
            let acquired=work.record.printJobs?.first{$0.id==attempt?.printJobID}
            if let id=attempt?.printJobID,let identified=source?.print,id != identified.id{
                throw WorkError("The identified print and the reading record disagree for "+cut.name+". Check which print was measured before joining.")
            }
            let job=acquired ?? source?.print
            if let job {
                guard job.targetSHA256==chartHash else{throw WorkError("The print record for “\(cut.name)” belongs to another cut. Select the reading from this printed cut.")}
                settings.append(("Cut “"+cut.name+"”",job.condition))
                if let identified=source?.print,identified.condition != job.condition {
                    settings.append(("Identified print for “"+cut.name+"”",identified.condition))
                }
                confirmed.append(job)
                if result.record.printJobs?.contains(where:{$0.id==job.id}) != true {
                    result.record.printJobs=(result.record.printJobs ?? [])+[job]
                }
            }
            if let source {
                if result.record.fileSources==nil {result.record.fileSources=[:]}
                result.record.fileSources?[cut.raw.id.uuidString]=source
            }
            if job?.conditionID==nil {missingPhysical=true}
            if let mode=try work.record.buildMode(for:cut.raw,table:raw) {allModes.insert(mode)}else{missingMode=true}
            let permutation=base!.fields.map{raw.fields.firstIndex(of:$0)!},commonID=base!.fields.firstIndex(of:"SAMPLE_ID")!,loc=base!.fields.firstIndex(of:"SAMPLE_LOC")
            for row in raw.rows {
                var out=permutation.map{row[$0]};out[commonID]=String(lines.count+1)
                if let loc {out[loc]=cut.name+"-"+out[loc]}
                lines.append(base!.cgatsRow(out))
            }
            captured.append(.init(name:cut.name,chart:cut.target.id,chartSHA256:chartHash,raw:cut.raw.id,rawSHA256:hash,printJobID:job?.id,sampleIDs:raw.rows.map{$0[id]},roles:plan.roles,subset:cut.subset))
            let kept=work.selection(Set([cut.target.id,cut.raw.id]+plan.files.map(\.id)),includeComparison:false)
            for f in kept.record.files where result.urls[f.id]==nil{result.record.files.append(f);result.urls[f.id]=try kept.url(f)}
            dependencies += [cut.target,cut.raw]+plan.files
            result.record.targets[cut.raw.id.uuidString]=cut.target.id.uuidString
            for attempt in kept.record.acquisitionAttempts ?? [] where result.record.acquisitionAttempts?.contains(where:{$0.id==attempt.id}) != true {
                result.record.acquisitionAttempts=(result.record.acquisitionAttempts ?? [])+[attempt]
            }
            for j in kept.record.printJobs ?? [] where result.record.printJobs?.contains(where:{$0.id==j.id}) != true{result.record.printJobs=(result.record.printJobs ?? [])+[j]}
        }
        checking(nil)
        if let condition {settings.append(("Recorded print condition",condition))}
        try CompatibleRound.checkConditions(settings.map(\.values))
        try CompatibleRound.checkCalibration(settings.map(\.values),labels:settings.map(\.label))
        if let requestedMode{allModes.insert(requestedMode)}
        let note=evidence.trimmingCharacters(in:.whitespacesAndNewlines)
        guard allModes.count==1,let mode=allModes.first,ChartAcquisition.modes.contains(where:{$0.0==mode}),
              (!missingMode || requestedMode==mode),(!(missingMode || missingPhysical) || !note.isEmpty)
        else{throw WorkError("Choose the same measurement condition for every cut. Enter a job reference for any missing settings.")}
        try fm.createDirectory(at:folder,withIntermediateDirectories:false)
        do {
            let orig=try Data(contentsOf:first.work.url(first.raw)),encoding:String.Encoding=String(data:orig,encoding:.utf8)==nil ? .isoLatin1:.utf8
            var document=String(data:orig,encoding:encoding)!.split(omittingEmptySubsequences:false,whereSeparator:\.endsRow).map(String.init)
            guard let start=document.firstIndex(where:{$0.trimmingCharacters(in:.whitespaces)=="BEGIN_DATA"}),
                  let end=document[(start+1)...].firstIndex(where:{$0.trimmingCharacters(in:.whitespaces)=="END_DATA"}),
                  let count=document[..<start].lastIndex(where:{$0.split(whereSeparator:\.isWhitespace).first=="NUMBER_OF_SETS"}) else{throw WorkError("“\(first.raw.name)” has an incomplete TI3 data section. Restore the original measurements for “\(first.name)” before joining.")}
            document[count]="NUMBER_OF_SETS "+String(lines.count);document.replaceSubrange((start+1)..<end,with:lines)
            let combined=folder.appendingPathComponent("joined-cuts.ti3"),log=folder.appendingPathComponent("joined-cuts.json")
            try document.joined(separator:"\n").write(to:combined,atomically:false,encoding:encoding)
            guard let verified=try WorkTable.read(combined).first,verified.rows.count==lines.count,let sha=verified.sourceDigest,let manifest,let precision else{throw WorkError("Lightpress couldn’t verify the combined readings. Check the selected TI3 for each cut and try again.")}
            let file=result.add(combined),receipt=result.add(log)
            let report=JoinedCutReceipt(inputSHA256:sha,manifestSHA256:bundle.manifestSHA256,inventorySHA256:bundle.inventorySHA256,precision:precision,conditionSHA256:conditionSHA,condition:condition,physicalConditionID:missingPhysical ? nil:confirmed.first?.conditionID,conditionEvidence:note,mode:mode,members:captured,manifest:manifest.id,document:receipt.id)
            let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys,.prettyPrinted];try encoder.encode(report).write(to:log,options:.withoutOverwriting)
            var seen=Set<UUID>();result.depend(file,on:([receipt]+dependencies).filter{seen.insert($0.id).inserted})
            result.record.joinedCuts=[file.id.uuidString:report];result.record.targets[file.id.uuidString]="none"
            result.record.selected=file.id;result.record.mode="File";return (result,file)
        }catch{try? fm.removeItem(at:folder);throw error}
    }
}
