import AppKit

extension WorkInspector {
    func verifyProofInputs(_ pair:ProofPair)throws {
        guard pair.image != pair.a.file,pair.image != pair.b.file,pair.a.file != pair.b.file || pair.a.digest==pair.b.digest else{throw WorkError("The saved proof contains conflicting file identities.")}
        var expected=[pair.image:pair.imageDigest,pair.a.file:pair.a.digest];expected[pair.b.file]=pair.b.digest
        for (id,digest) in expected {
            guard let f=file(id),try OpenWork.stream(work.url(f)).digest==digest else{throw WorkError("The tagged image or printer ICC changed since this proof was recorded.")}
        }
        guard let item=file(pair.image),try OriginalProofImage(work.url(item)).profileDigest==pair.sourceProfileDigest else{
            throw WorkError("Reopen the artwork with its declared source color space before reusing this proof.")
        }
    }
    func referenceProofURL()throws->URL {
        let url=scratch.appendingPathComponent("Reference ramps.tif")
        if !FileManager.default.fileExists(atPath:url.path){try ProofPixels.reference(at:url)}
        return url
    }
    func configureProofPair(sameProfile:Bool,imageURL:URL?=nil)throws {
        guard let a=file(work.record.a) else{throw WorkError("Select the printer ICC for proof A.")}
        let b=sameProfile ? a:(file(work.record.b) ?? a)
        let url:URL
        if let imageURL {url=imageURL}
        else if let id=work.record.image {
            guard let image=file(id) else{throw WorkError("The selected proof image is missing. Choose the tagged original.")}
            url=try work.url(image)
        }else{url=try referenceProofURL()}
        let source=try OriginalProofImage(url),digest=try OpenWork.stream(url).digest
        let prior=work.record.proofPair.flatMap{$0.a.file==a.id && $0.b.file==b.id ? $0:nil}
        let sideA=ProofSide(file:a.id,digest:try profile(a).digest,intent:prior?.a.intent ?? .perceptual)
        let sideB=ProofSide(file:b.id,digest:try profile(b).digest,intent:prior?.b.intent ?? .perceptual)
        guard try OpenWork.stream(work.url(a)).digest==sideA.digest, try (a.id==b.id || OpenWork.stream(work.url(b)).digest==sideB.digest) else{throw WorkError("An ICC changed after inspection. Reopen it to start a new pair.")}
        if let prior,prior.imageDigest==digest,prior.sourceProfileDigest==source.profileDigest,prior.a.digest==sideA.digest,prior.b.digest==sideB.digest,let item=file(prior.image) {
            if (try? OpenWork.stream(work.url(item)).digest) != digest {
                if let slot=work.linkSlots[item.id] {try LinkedAsset.reconnect(slot,to:url,expectedDigest:digest)}
                work.urls[item.id]=url
            }
            return
        }
        let known=work.record.files.first{work.urls[$0.id]?.standardizedFileURL==url.standardizedFileURL && ($0.digest==nil || $0.digest==digest)}
        let item=known ?? work.add(url)
        var next=ProofPair(image:item.id,imageDigest:digest,sourceTag:source.sourceName,sourceProfileDigest:source.profileDigest,crop:source.full,a:sideA,b:sideB,compensation:prior?.compensation ?? work.record.compensation,simulatePaper:prior?.simulatePaper ?? work.record.paper)
        next.bOptions=prior?.bOptions
        next.presentation=prior?.presentation ?? ProofPresentation()
        work.record.image=item.id;work.record.b=b.id;work.record.proofPair=next
        bindDigest(digest,to:item.id)
    }
    func setProofImage(_ url:URL)throws {
        if let pair=work.record.proofPair {
            try configureProofPair(sameProfile:pair.a.file==pair.b.file,imageURL:url)
        }else{
            _=try ProofPixels(url)
            work.record.image=include(url).id
        }
    }
    @objc func saveProof(){saveProof(then:{})}
    func saveProof(then:@escaping()->Void){
        guard let pair=work.record.proofPair else{return}
        do{try verifyProofInputs(pair)}catch{self.error(error);return}
        let selected=Set([pair.image,pair.a.file,pair.b.file])
        keepDialog(required:selected,includeComparison:true){[weak self] in self?.physicalProofEdited=false;then()}
    }
    @objc func editProofCrop(){
        guard var pair=work.record.proofPair,let f=file(pair.image) else{return}
        do{
            let original=try OriginalProofImage(work.url(f)),c=pair.crop
            let fields=[c.x,c.y,c.width,c.height].map{LiveTextField(string:String($0))}
            let alert=NSAlert();alert.messageText="Crop the tagged original";alert.informativeText="Upright image \(original.width) × \(original.height) pixels. The origin is the top-left pixel."
            let grid=NSGridView(views:zip(["Left","Top","Width","Height"],fields).map{name,field in field.setAccessibilityLabel(name);return [label(name),field]})
            let confirm=alert.addButton(withTitle:"Use crop");alert.addButton(withTitle:"Cancel")
            func entered()->ProofCrop? {
                let values=fields.compactMap{Int($0.stringValue)}
                return values.count==4 ? ProofCrop(x:values[0],y:values[1],width:values[2],height:values[3]):nil
            }
            let gated=formGate(grid,confirm:confirm,watching:fields){
                guard let crop=entered() else{return "Enter whole pixel coordinates."}
                return crop.fits(original.width,original.height) ? nil:"Keep the crop within the original image."
            }
            alert.fitAccessory(gated.view,relativeTo:window,preferredWidth:320)
            alert.beginSheetModal(for:window){[weak self] result in
                guard result == .alertFirstButtonReturn,let self else{return}
                guard let crop=entered(),crop.fits(original.width,original.height) else{return}
                pair.recrop(crop);self.work.record.proofPair=pair;self.go("Proof")
            }
        }catch{self.error(error)}
    }
    @objc func editPhysicalProof(){
        guard var pair=work.record.proofPair else{return}
        let fields=[pair.printPreset,pair.a.printID,pair.b.printID,pair.viewingLight,pair.observation].map{FormTextField(string:$0)}
        let shared=pair.a.digest==pair.b.digest
        let labels=[shared ? "Shared printer / media preset":"A · printer / media preset","A · physical print ID","B · physical print ID","Viewing light","Print observation"]
        let presetB=FormTextField(string:pair.printPresetForB ?? pair.printPreset)
        fields[4].setAccessibilityLabel("Print observation")
        let path=NSPopUpButton(),actualCMM=FormTextField(string:pair.printCMM ?? "")
        path.addItems(withTitles:["Choose the actual print path"]+ProofPair.PrintPath.allCases.map(\.rawValue))
        path.selectItem(at:pair.printPath.flatMap{ProofPair.PrintPath.allCases.firstIndex(of:$0)}.map{$0+1} ?? 0)
        actualCMM.placeholderString="CMM used for both external prints"
        func bpcPicker(_ value:Bool?,_ title:String)->NSPopUpButton {
            let picker=NSPopUpButton()
            picker.addItems(withTitles:["Choose external BPC","On","Off"])
            picker.selectItem(at:value.map{$0 ? 1:2} ?? 0);picker.setAccessibilityLabel(title)
            return picker
        }
        func selectedBPC(_ control:NSPopUpButton)->Bool? {
            control.indexOfSelectedItem==0 ? nil:control.indexOfSelectedItem==1
        }
        let separate=pair.bOptions != nil || (pair.printBPCForB != nil && pair.printBPCForB != pair.printBPC)
        let actualA=bpcPicker(pair.printBPC,separate ? "External BPC for A":"External BPC for both prints")
        let actualB=bpcPicker(pair.recordedPrintBPC(forSide:1),"External BPC for B")
        var settings:[[NSView]]=[[label("Shared print path"),path],[label("External CMM"),actualCMM],[label(separate ? "External BPC for A":"External BPC"),actualA]]
        if separate {settings.append([label("External BPC for B"),actualB])}
        if !shared {presetB.setAccessibilityLabel("B · printer / media preset");settings.append([label("B · printer / media preset"),presetB])}
        let grid=NSGridView(views:settings+zip(labels,fields).map{[label($0),$1]})
        let alert=NSAlert();alert.messageText=shared ? "Record the matched prints":"Record the two prints";alert.informativeText="Preview A uses “\(pair.a.intent.rawValue)” with black-point compensation \(pair.compensation ? "on":"off"). Preview B uses “\(pair.b.intent.rawValue)” with it \(pair.options(forSide:1).compensation ? "on":"off"). \(shared ? "“Shared printer / media preset” records one preset for both prints.":"The record has a separate printer and media preset field for each print.") The record also keeps the viewing conditions and observations from the prints."
        alert.addButton(withTitle:"Apply");alert.addButton(withTitle:"Cancel")
        alert.fitAccessory(grid,relativeTo:window,preferredWidth:520)
        alert.beginSheetModal(for:window){[weak self] result in
            guard result == .alertFirstButtonReturn,let self else{return}
            pair.printPreset=fields[0].stringValue;pair.a.printID=fields[1].stringValue;pair.b.printID=fields[2].stringValue
            pair.printPresetForB=shared ? nil:presetB.stringValue
            pair.printPath=path.indexOfSelectedItem>0 ? ProofPair.PrintPath.allCases[path.indexOfSelectedItem-1]:nil
            pair.printCMM=pair.printPath == .controlled ? pair.cmm:actualCMM.stringValue
            pair.printBPC=pair.printPath == .controlled ? pair.compensation:selectedBPC(actualA)
            pair.printBPCForB=separate ? (pair.printPath == .controlled ? pair.options(forSide:1).compensation:selectedBPC(actualB)):nil
            pair.viewingLight=fields[3].stringValue;let note=fields[4].stringValue
            pair.relativePreserved = pair.relativePreserved && pair.observation==note
            pair.observation=note;pair.relativePreserved=pair.observedRecovery
            self.physicalProofEdited=true;self.work.record.proofPair=pair;self.go("Proof")
        }
    }
    @objc func exportProofHandoff(){exportProofHandoff(in:window)}
    func exportProofHandoff(in host:NSWindow){exportProofHandoff(selectedSide:nil,in:host)}
    func exportProofHandoff(side:Int,in host:NSWindow){exportProofHandoff(selectedSide:side,in:host)}
    private func exportProofHandoff(selectedSide:Int?,in host:NSWindow){
        guard let pair=work.record.proofPair else{return}
        let job:ProofHandoff
        do{job=try proofHandoff(pair,selectedSide:selectedSide)}
        catch{NSAlert(error:error).beginSheetModal(for:host);return}
        let naming=OutputNameContext(values:nameContext())
        let panel=NSSavePanel();panel.title="Export Print Package";panel.nameFieldStringValue=naming.suggestion(.proof)+(selectedSide.map{$0==0 ? " A":" B"} ?? "");panel.canCreateDirectories=true
        let rgb=(try? job.profiles.allSatisfy{try WorkICC($0).space=="RGB "})==true
        panel.message="Includes the tagged artwork, "+(job.profiles.count==1 ? "printer ICC":"printer ICCs")+", crop, print settings and instructions."+(rgb ? " Also includes converted 16-bit device TIFFs.":"")
        outputNamePreview?(.proof,naming)
        panel.beginSheetModal(for:host){[weak self] result in
            self?.outputNamePreview?(.proof,nil)
            guard result == .OK,let self,let output=panel.url else{return}
            do{
                try TargetDestination.validateName(output.lastPathComponent)
                withFileOperation(in:host,title:"Preparing proof files for printing…",work:{try job.write(to:output)}){result in
                    switch result{
                    case .success:self.status.stringValue="Print handoff saved to "+output.path;self.render();self.add(finderButton(output));if TargetDestination.isCloud(output){BundlePublication.reveal(output,in:host)}
                    case .failure(let error as PendingPublication):self.status.stringValue="";self.render();error.present(in:host){BundlePublication.reveal($0,in:host)}
                    case .failure(let error):NSAlert(error:error).beginSheetModal(for:host)
                    }
                }
            }catch{NSAlert(error:error).beginSheetModal(for:host)}
        }
    }
    private func proofHandoff(_ pair:ProofPair,selectedSide:Int?)throws->ProofHandoff {
        let indices=selectedSide.map{[$0]} ?? [0,1]
        guard let image=file(pair.image),indices.allSatisfy({(0...1).contains($0)}) else{throw WorkError("Select the proof to print.")}
        let profiles=try indices.map{index -> URL in
            guard let item=file(index==0 ? pair.a.file:pair.b.file) else{throw WorkError("The selected printer profile is missing.")}
            return try work.url(item)
        }
        return ProofHandoff(pair:pair,image:try work.url(image),profiles:profiles,selectedSide:selectedSide)
    }
    func printProof(side:Int,in host:NSWindow,submitted:@escaping(String)->Void={_ in}){
        guard let pair=work.record.proofPair else{return}
        do{
            let job=try proofHandoff(pair,selectedSide:side)
            try ProofPrinting.show(job,in:host,submitted:submitted){[weak self] in self?.exportProofHandoff(side:side,in:host)}
        }catch{NSAlert(error:error).beginSheetModal(for:host)}
    }
}
