import AppKit

extension ProofPair {
    private func inputs(in work:OpenWork)throws->[(file:WorkFile,url:URL,digest:String)] {
        guard image != a.file,image != b.file,a.file != b.file || a.digest==b.digest else{
            throw WorkError("The saved proof lists different files under the same ID. Choose the artwork and profiles again.")
        }
        var expected=[image:imageDigest,a.file:a.digest];expected[b.file]=b.digest
        return try expected.map{id,digest in
            guard let file=work.record.files.first(where:{$0.id==id}) else{throw WorkError("“\(work.record.name)” has no record for the \(id==image ? "original artwork":id==a.file ? "Proof A profile":"Proof B profile"). Reopen the comparison with the original files.")}
            return (file,try work.url(file),digest)
        }
    }
    func protectInputs(_ work:OpenWork,in scratch:URL)throws {
        var verified=Set<URL>()
        for item in try inputs(in:work) {
            var kept=ProofScopeArchive.Asset(item.url,item.digest)
            try kept.keep(in:scratch,verified:&verified)
        }
    }
    func recoveringInputs(_ work:OpenWork,in scratch:URL)throws->OpenWork {
        var result=work
        for item in try inputs(in:work) where (try? OpenWork.stream(item.url).digest) != item.digest {
            let original=try ProofScopeArchive.Asset(item.url,item.digest).url(in:scratch)
            guard (try? OpenWork.stream(original).digest)==item.digest else{throw WorkError("Restore the original “"+item.file.name+"” before saving the print comparison.")}
            result.linkSlots[item.file.id]=nil;result.urls[item.file.id]=original
        }
        return result
    }
}

extension OpenWork {
    func proofInputs(_ pair:ProofPair)throws->(original:OriginalProofImage,profiles:[WorkICC]) {
        guard pair.image != pair.a.file,pair.image != pair.b.file,pair.a.file != pair.b.file || pair.a.digest==pair.b.digest else{throw WorkError("The saved proof lists different files under the same ID. Choose the artwork and profiles again.")}
        let problem=WorkError("The original artwork or printer profile for “\(record.name)” is missing or changed. Reopen the proof with the original files.")
        guard let item=record.files.first(where:{$0.id==pair.image}) else{throw problem}
        let image=try url(item),original=try OriginalProofImage(image)
        guard try OpenWork.stream(image).digest==pair.imageDigest,original.profileDigest==pair.sourceProfileDigest else{
            throw WorkError("“\(item.name)” or its source profile has changed. Reopen the original tagged artwork before reusing this proof.")
        }
        let profiles=try [pair.a,pair.b].map{side -> WorkICC in
            guard let file=record.files.first(where:{$0.id==side.file}) else{throw problem}
            let printer=try WorkICC(data:Data(contentsOf:url(file)),fallbackName:file.name)
            guard printer.digest==side.digest else{throw problem}
            return printer
        }
        return (original,profiles)
    }
}

extension WorkInspector {
    func configureProofPair(sameProfile:Bool,imageURL url:URL)throws {
        guard let a=file(work.record.a) else{throw WorkError("Select the printer ICC for proof A.")}
        let b=sameProfile ? a:(file(work.record.b) ?? a)
        let source=try OriginalProofImage(url),digest=try OpenWork.stream(url).digest
        let prior=work.record.proofPair.flatMap{$0.a.file==a.id && $0.b.file==b.id ? $0:nil}
        func side(_ file:WorkFile,_ prior:ProofSide?)throws->ProofSide {
            let icc=try profile(file)
            guard file.digest.map({$0==icc.digest}) ?? true,prior.map({$0.digest==icc.digest}) ?? true else{throw WorkError("The printer ICC differs from this revision. Reopen it as a new profile.")}
            let fit=work.record.candidateFits?[file.id.uuidString]
            let calibration=file.paperCalibration ?? fit?.precision.printCalibration ?? prior?.printCalibration
            let measurement=ProofTestSheet.ProfileMeasurement(mode:file.paperWhiteEdit?.condition ?? fit?.measurementMode,basis:work.record.recordedBasis(of:file),prior:prior?.measurement)
            return ProofSide(file:file.id,digest:icc.digest,intent:prior?.intent ?? .perceptual,printCalibration:PrintCalibration.effective(calibration,for:icc),measurement:measurement)
        }
        let sideA=try side(a,prior?.a),sideB=try side(b,prior?.b)
        guard try OpenWork.stream(work.url(a)).digest==sideA.digest, try (a.id==b.id || OpenWork.stream(work.url(b)).digest==sideB.digest) else{throw WorkError("A printer profile has changed. Reopen it to start a new comparison.")}
        if let prior,prior.imageDigest==digest,prior.sourceProfileDigest==source.profileDigest,prior.a.digest==sideA.digest,prior.b.digest==sideB.digest,let item=file(prior.image) {
            if (try? OpenWork.stream(work.url(item)).digest) != digest {
                if let slot=work.linkSlots[item.id] {try LinkedAsset.reconnect(slot,to:url,expectedDigest:digest)}
                work.urls[item.id]=url
            }
            return
        }
        guard !physicalProofEdited else{throw WorkError("The artwork or profiles changed. Save the original print comparison or discard its observations before starting a new proof.")}
        let known=work.record.files.first{work.urls[$0.id]?.standardizedFileURL==url.standardizedFileURL && ($0.digest==nil || $0.digest==digest)}
        let item=known ?? work.add(url)
        var next=ProofPair(image:item.id,imageDigest:digest,sourceTag:source.sourceName,sourceProfileDigest:source.profileDigest,crop:source.full,a:sideA,b:sideB,compensation:prior?.compensation ?? work.record.compensation,simulatePaper:prior?.simulatePaper ?? work.record.paper)
        next.bOptions=prior?.bOptions
        next.presentation=prior?.presentation ?? ProofPresentation()
        work.record.image=item.id;work.record.b=b.id;work.record.proofPair=next
        bindDigest(digest,to:item.id)
    }
    @objc func saveProof(){saveProof(then:{})}
    func saveProof(then:@escaping()->Void){
        guard let pair=work.record.proofPair else{return}
        let source=work,directory=scratch
        withFileOperation(in:window,title:"Checking the artwork and printer profiles…",work:{
            let restored=try pair.recoveringInputs(source,in:directory)
            _=try restored.proofInputs(pair)
            return restored
        }){[weak self] result in
            guard let self else{return}
            do{
                self.work=try result.get()
                let selected=Set([pair.image,pair.a.file,pair.b.file])
                self.keepDialog(required:selected,includeComparison:true){[weak self] in self?.physicalProofEdited=false;then()}
            }catch is FileOperationCancelled {}catch{self.error(error,operation:"Couldn’t prepare the proof comparison for saving")}
        }
    }
    func recordPrintedResults(_ outputs:[[ProofPair.PrintUse]],isCurrent:@escaping()->Bool) {
        guard let pair=work.record.proofPair else{return}
        let source=work,directory=scratch
        withFileOperation(in:window,title:"Keeping the original artwork and profiles for this comparison…",work:{
            try pair.protectInputs(source,in:directory)
        }){[weak self] result in
            guard isCurrent() else{return}
            do{try result.get();self?.editPhysicalProof(outputs,isCurrent:isCurrent)}catch is FileOperationCancelled {}catch{self?.error(error,operation:"Couldn’t keep the inputs for the printed proof")}
        }
    }
    @objc func editProofCrop(){
        guard var pair=work.record.proofPair,let f=file(pair.image) else{return}
        do{
            let original=try OriginalProofImage(work.url(f)),c=pair.crop
            let fields=[c.x,c.y,c.width,c.height].map{LiveTextField(string:String($0))}
            let alert=NSAlert();alert.messageText="Crop the proof";alert.informativeText="Measure in pixels from the top left of the upright image (\(original.width) × \(original.height)). The original stays unchanged.\n\nA new crop clears print IDs, print method, CMM, BPC and observations. It removes drawings and pinned details that extend outside the crop."
            let labels=["Left","Top","Width","Height"]
            for (name,field) in zip(labels,fields) {
                field.setAccessibilityLabel(name);field.alignment = .right
                field.font = .monospacedDigitSystemFont(ofSize:NSFont.systemFontSize,weight:.regular)
                field.widthAnchor.constraint(greaterThanOrEqualToConstant:88).isActive=true
            }
            let grid=NSGridView(views:[[label(labels[0]),fields[0],label(labels[1]),fields[1]],
                                       [label(labels[2]),fields[2],label(labels[3]),fields[3]]])
            grid.rowSpacing=10;grid.columnSpacing=10;grid.rowAlignment = .firstBaseline
            for index in [1,3]{grid.column(at:index).xPlacement = .fill}
            fields[0].widthAnchor.constraint(equalTo:fields[1].widthAnchor).isActive=true
            let confirm=alert.addButton(withTitle:"Use Crop");alert.addButton(withTitle:"Cancel")
            func entered()->ProofCrop? {
                let values=fields.compactMap{Int($0.stringValue)}
                return values.count==4 ? ProofCrop(x:values[0],y:values[1],width:values[2],height:values[3]):nil
            }
            let gated=formGate(grid,confirm:confirm,watching:fields){
                guard let crop=entered() else{return "Enter whole pixel coordinates."}
                return crop.fits(original.width,original.height) ? nil:"Keep the crop within the original image."
            }
            alert.fitAccessory(gated.view,relativeTo:window,preferredWidth:380)
            alert.window.initialFirstResponder=fields[0]
            alert.beginSheetModal(for:window){[weak self] result in
                guard result == .alertFirstButtonReturn,let self else{return}
                guard let crop=entered(),crop.fits(original.width,original.height) else{return}
                pair.recrop(crop);self.work.record.proofPair=pair;self.go("Proof")
            }
        }catch{self.error(error,operation:"Couldn’t edit the crop for “"+f.name+"”")}
    }
    func editPhysicalProof(_ outputs:[[ProofPair.PrintUse]]=[[],[]],isCurrent:@escaping()->Bool={true}){
        guard var pair=work.record.proofPair else{return}
        let fields=[pair.printPreset,pair.a.printID,pair.b.printID,pair.viewingLight,pair.observation].map{FormTextField(string:$0)}
        let shared=pair.a.digest==pair.b.digest
        let labels=[shared ? "Shared printer and media preset":"A · printer and media preset","A · print ID","B · print ID","Viewing light","Print observation"]
        let presetB=FormTextField(string:pair.printPresetForB ?? pair.printPreset)
        for (name,field) in zip(labels,fields) {field.setAccessibilityLabel(name)}
        var settings=[[NSView]](),starts=[Int]()
        func method(_ side:Int)->()->ProofPair.PrintUse {
            let name=side==0 ? "A":"B",prior=pair.recordedPrint(forSide:side)
            var receipts=outputs[side].filter{$0 != prior}
            if prior.receipt != nil {receipts.insert(prior,at:0)}
            let picker=LivePopUpButton(),cmm=FormTextField(string:prior.path == .managed ? prior.cmm ?? "":"")
            picker.setAccessibilityLabel("Print method for "+name)
            picker.addItem(withTitle:"Not recorded")
            for item in receipts {
                let route=item.path == .direct ? "Submitted":"Exported TIFF"
                let title=(item==prior ? "Recorded · ":"")+route+" · "+(item.receipt?.label ?? "")
                picker.menu?.addItem(withTitle:title,action:nil,keyEquivalent:"").toolTip=item.summary
            }
            let paths=ProofPair.PrintPath.allCases,offset=receipts.count+1
            picker.addItems(withTitles:paths.map{"Enter settings · "+$0.title})
            picker.selectItem(at:prior.receipt != nil ? 1:prior.path.flatMap{paths.firstIndex(of:$0)}.map{$0+offset} ?? 0)
            picker.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            cmm.placeholderString="External CMM";cmm.setAccessibilityLabel("External CMM for "+name)
            cmm.widthAnchor.constraint(greaterThanOrEqualToConstant:122).isActive=true
            let intent=NSPopUpButton(),bpc=NSPopUpButton(),intents=ProofIntent.allCases
            intent.addItems(withTitles:["Intent"]+intents.map(\.rawValue));intent.setAccessibilityLabel("Print intent for "+name)
            bpc.addItems(withTitles:["BPC","BPC on","BPC off"]);bpc.setAccessibilityLabel("External BPC for "+name)
            let controls=workStack([cmm,intent,bpc])
            var external=cmm.stringValue,rendering=prior.receipt==nil ? prior.intent:nil,black=prior.receipt==nil ? prior.bpc:nil
            cmm.isEnabled=false;intent.isEnabled=false
            picker.changed={[weak picker] in
                guard let picker else{return}
                if cmm.isEnabled {external=cmm.stringValue}
                if intent.isEnabled {
                    rendering=intent.indexOfSelectedItem>0 ? intents[intent.indexOfSelectedItem-1]:nil
                    black=bpc.indexOfSelectedItem>0 ? bpc.indexOfSelectedItem==1:nil
                }
                let index=picker.indexOfSelectedItem,manual=index>=offset
                let source=index>0 && index<offset ? receipts[index-1]:nil
                cmm.isEnabled=manual && paths[index-offset] == .managed
                cmm.stringValue=manual ? (cmm.isEnabled ? external:"Apple ColorSync"):(source?.cmm ?? "")
                intent.isEnabled=manual;bpc.isEnabled=manual
                intent.selectItem(at:(manual ? rendering:source?.intent).flatMap{intents.firstIndex(of:$0)}.map{$0+1} ?? 0)
                bpc.selectItem(at:(manual ? black:source?.bpc).map{$0 ? 1:2} ?? 0)
                picker.toolTip=source?.summary ?? picker.titleOfSelectedItem
            }
            picker.changed?()
            let preview=side==0 ? pair.a:pair.b
            let bpcState=pair.options(forSide:side).compensation ? "on":"off"
            let summary=label("Preview · "+preview.intent.rawValue+" · BPC "+bpcState,12)
            summary.textColor = .secondaryLabelColor
            starts.append(settings.count)
            settings.append([inspectorHeading("Proof "+name),summary])
            settings.append([label("Print method"),picker])
            settings.append([label("Print settings"),controls])
            settings.append([label("Print ID"),fields[side+1]])
            if !shared {settings.append([label(name+" · printer and media preset"),side==0 ? fields[0]:presetB])}
            return {
                let index=picker.indexOfSelectedItem
                if index<1 {return prior.path==nil ? prior:.init(path:nil,cmm:nil,bpc:nil,intent:nil)}
                if index<offset {return receipts[index-1]}
                let path=paths[index-offset],rendering=intent.indexOfSelectedItem,black=bpc.indexOfSelectedItem
                return .init(path:path,cmm:path == .managed ? cmm.stringValue:"Apple ColorSync",bpc:black==0 ? nil:black==1,
                             intent:rendering>0 ? intents[rendering-1]:nil)
            }
        }
        presetB.setAccessibilityLabel("B · printer and media preset")
        let first=method(0),second=method(1)
        starts.append(settings.count)
        settings.append([inspectorHeading("Print comparison"),NSGridCell.emptyContentView])
        if shared {settings.append([label(labels[0]),fields[0]])}
        settings.append([label(labels[3]),fields[3]])
        settings.append([label(labels[4]),fields[4]])
        let recovery=NSButton(checkboxWithTitle:"Relative colorimetric preserved the detail on paper",target:nil,action:nil)
        recovery.state=pair.relativePreserved ? .on:.off
        if pair.isolatesIntent {settings.append([label("Intent comparison"),recovery])}
        let grid=NSGridView(views:settings)
        grid.rowSpacing=6;grid.columnSpacing=14;grid.rowAlignment = .firstBaseline
        grid.column(at:0).width=208
        grid.column(at:0).xPlacement = .leading;grid.column(at:1).xPlacement = .fill
        for index in starts.dropFirst() {grid.row(at:index).topPadding=12}
        let alert=NSAlert();alert.messageText="Record Printed Results"
        alert.informativeText="Choose the submitted job or exported device TIFF for each print. For other prints, enter the rendering intent, black point compensation (BPC) and color management module (CMM). To compare rendering intents, both prints must use the same method."
        alert.addButton(withTitle:"Apply");alert.addButton(withTitle:"Cancel")
        alert.fitAccessory(grid,relativeTo:window,preferredWidth:648)
        alert.beginSheetModal(for:window){[weak self] result in
            guard result == .alertFirstButtonReturn,let self,isCurrent() else{return}
            pair.printPreset=fields[0].stringValue;pair.a.printID=fields[1].stringValue;pair.b.printID=fields[2].stringValue
            pair.printPresetForB=shared ? nil:presetB.stringValue
            pair.viewingLight=fields[3].stringValue
            pair.recordPrinting(first(),second(),note:fields[4].stringValue,preserved:recovery.state == .on)
            self.physicalProofEdited=true;self.work.record.proofPair=pair;self.go("Proof")
        }
    }
    func exportProofHandoff(side selectedSide:Int?=nil,in host:NSWindow,completed:@escaping(String,[Int:ProofPair.PrintUse])->Void={_,_ in}){
        guard let pair=work.record.proofPair else{return}
        let job:ProofHandoff
        do{job=try proofHandoff(pair,selectedSide:selectedSide)}
        catch{failureAlert(error,operation:"Couldn’t prepare the proof package").beginSheetModal(for:host);return}
        let naming=OutputNameContext(values:nameContext())
        let panel=NSSavePanel();panel.title=selectedSide == nil ? "Export Print Package":"Export Selected Proof Package";panel.nameFieldStringValue=naming.suggestion(.proof)+(selectedSide.map{$0==0 ? " A":" B"} ?? "");panel.canCreateDirectories=true
        let rgb=(try? job.profiles.enumerated().allSatisfy{index,url in
            let side=(selectedSide ?? index)==0 ? pair.a:pair.b,profile=try WorkICC(url)
            return profile.space=="RGB " && PrintCalibration.effective(side.printCalibration,for:profile) != .unknown
        })==true
        let subject=selectedSide.map{$0==0 ? "Proof A":"Proof B"} ?? "Proofs A and B"
        panel.prompt="Export"
        panel.message=subject+(rgb ? " · 16-bit printer RGB TIFF included":"")+"\n\n"+job.disclosure
        outputNamePreview?(.proof,naming)
        panel.beginSheetModal(for:host){[weak self] result in
            self?.outputNamePreview?(.proof,nil)
            guard result == .OK,let self,let output=panel.url else{return}
            do{
                try TargetDestination.validateName(output.lastPathComponent)
                let message=subject+" · Print package saved to "+output.path
                withFileOperation(in:host,title:"Preparing proof files for printing…",work:{try job.write(to:output)}){result in
                    switch result{
                    case .success(let outputs):
                        self.status.stringValue=message;self.render();self.add(finderButton(output));completed(message,outputs)
                        if TargetDestination.isCloud(output){BundlePublication.reveal(output,in:host)}
                    case .failure(let error as PendingPublication):
                        self.status.stringValue="";self.render()
                        error.present(in:host){folder in
                            completed(message,rgb ? job.deviceOutputs(in:folder):[:])
                            BundlePublication.reveal(folder,in:host)
                        }
                    case .failure(let error):failureAlert(error,operation:"Couldn’t export the proof package",at:output).beginSheetModal(for:host)
                    }
                }
            }catch{failureAlert(error,operation:"Choose another name for the proof package",at:output).beginSheetModal(for:host)}
        }
    }
    func proofHandoff(_ pair:ProofPair,selectedSide:Int?)throws->ProofHandoff {
        let indices=selectedSide.map{[$0]} ?? [0,1]
        guard let image=file(pair.image),indices.allSatisfy({(0...1).contains($0)}) else{throw WorkError("Select the proof to print.")}
        let profiles=try indices.map{index -> URL in
            guard let item=file(index==0 ? pair.a.file:pair.b.file) else{throw WorkError("Proof \(index==0 ? "A":"B") has no printer profile. Reopen the proof with its original ICC file.")}
            return try work.url(item)
        }
        return ProofHandoff(pair:pair,image:try work.url(image),profiles:profiles,selectedSide:selectedSide)
    }
    func printProof(side:Int,in host:NSWindow,submitted:@escaping(String,[Int:ProofPair.PrintUse])->Void){
        guard let pair=work.record.proofPair else{return}
        do{
            let job=try proofHandoff(pair,selectedSide:side)
            try ProofPrinting.show(job,in:host,submitted:submitted){[weak self] in self?.exportProofHandoff(side:side,in:host,completed:submitted)}
        }catch{failureAlert(error,operation:"Couldn’t print Proof "+(side==0 ? "A":"B")).beginSheetModal(for:host)}
    }
}
