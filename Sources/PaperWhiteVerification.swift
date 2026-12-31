import AppKit
import ColorSync

private func checkPaper(_ condition:Bool,_ description:String)throws {
    guard condition else{throw WorkError("Paper white verification failed · "+description)}
}

/// Returns a copy of an ICC file with tags replaced, added or, for nil, removed
private func retagged(_ icc:Data,_ changes:[String:Data?])->Data {
    func word(_ i:Int)->Int {icc[i..<i+4].reduce(0){$0*256+Int($1)}}
    func bytes(_ value:Int)->Data {withUnsafeBytes(of:UInt32(value).bigEndian){Data($0)}}
    var tags=(0..<word(128)).map{i->(String,Data) in
        let t=132+i*12,offset=word(t+4)
        return (String(decoding:icc[t..<t+4],as:UTF8.self),icc.subdata(in:offset..<offset+word(t+8)))
    }.filter{changes[$0.0]==nil}
    for (name,body) in changes.sorted(by:{$0.key<$1.key}) {if let body {tags.append((name,body))}}
    var table=bytes(tags.count),body=Data()
    let start=132+tags.count*12
    for (name,data) in tags {
        table += Data(name.utf8)+bytes(start+body.count)+bytes(data.count)
        body += data+Data(count:(4-data.count%4)%4)
    }
    var header=icc.subdata(in:0..<128)
    header.replaceSubrange(0..<4,with:bytes(start+body.count));header.replaceSubrange(84..<100,with:Data(count:16))
    return header+table+body
}

func verifyV4Proof(_ fixture:URL?,pixels:ProofPixels,in folder:URL)throws {
    let profile:WorkICC
    if let fixture {
        profile=try WorkICC(fixture)
    }else{
        // ColorSync can reject paper simulation for gray output. Use the synthetic RGB chart for the positive case.
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let (rgb,_)=try warmPaperICC(folder)
        var data=retagged(try Data(contentsOf:rgb),["targ":nil])
        data[8]=4
        let bytes=try WorkICC(data:data,fallbackName:"").correctingPaperWhite(Lab(l:96.4,a:0.8,b:3.2),name:"Verification paper")
        let url=folder.appendingPathComponent("Verification paper.icc")
        try bytes.write(to:url)
        profile=try WorkICC(url)
    }
    try checkPaper(profile.version.hasPrefix("4.") && profile.purpose=="Printer output" && ColorSyncProfileVerify(profile.profile,nil,nil),
                   "expected a valid v4 printer output profile")
    try checkPaper(try GamutSamples(profile).ramp.count==33,"expected 33 v4 ramp samples")
    let proof=try pixels.render(profile,perceptual:true,bpc:false,paper:true)
    try checkPaper(proof.width==pixels.width && proof.height==pixels.height,"paper simulation changed the v4 proof dimensions")
    print("Verified v4 printer ramp and perceptual proof with paper simulation.")
}

func verifyPaperWhiteReadout(printer:URL,in folder:URL)throws {
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    let original=try Data(contentsOf:printer),base=try WorkICC(printer)
    func file(_ name:String,_ changes:[String:Data?])throws->(url:URL,icc:WorkICC) {
        let url=folder.appendingPathComponent(name+".icc")
        try retagged(original,changes).write(to:url)
        return (url,try WorkICC(url))
    }
    func white(_ x:Double,_ y:Double,_ z:Double)->Data {
        Data("XYZ ".utf8)+Data(count:4)+[x,y,z].map{v in withUnsafeBytes(of:Int32((v*65536).rounded()).bigEndian){Data($0)}}.reduce(Data(),+)
    }
    guard let paper=PaperWhite(base,mode:"M1",basis:nil,stored:nil),let lab=paper.lab,let tag=base.mediaWhite else{throw WorkError("The printer fixture has no paper white.")}
    try checkPaper(lab.distance(tag)<0.5 && paper.condition=="M1" && paper.issue==nil,"the prediction \(lab) follows the profile’s white tag \(tag) · \(paper.issue ?? "no warning")")
    var simulated=ProfileBasis.standard;simulated.fwa="M2"
    try checkPaper(PaperWhite(base,mode:"M1",basis:simulated,stored:nil)?.condition=="M1 · FWA M2","whitener compensation is named beside the measured mode")
    let display=try WorkICC(URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/sRGB Profile.icc"))
    try checkPaper(PaperWhite(display,mode:nil,basis:nil,stored:nil)==nil,"a display profile has no paper white")
    let input=Data("CTI3\nDEVICE_CLASS \"INPUT\"\nNUMBER_OF_FIELDS 7\nBEGIN_DATA_FORMAT\nSAMPLE_ID RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 1\nBEGIN_DATA\n1 0 0 0 2 0 0\nEND_DATA\n".utf8)
    let source=ProfileMeasurements(display,training:input)
    try checkPaper(source?.patches==1 && source?.fit==nil && source?.fitIssue==nil && source?.paper==nil,
                   "non-printer characterization keeps its metadata without a spurious printer check")
    try checkPaper(ProfileMeasurements(base,training:input)?.fitIssue != nil,"a printer profile accepted input measurements")

    let missing=try file("Missing",["wtpt":Data?.none]).icc,plain=try file("Plain",["wtpt":white(iccD50XYZ.x,1,iccD50XYZ.z)]).icc
    let missingIssue=PaperWhite(missing,mode:nil,basis:nil,stored:nil),plainIssue=PaperWhite(plain,mode:nil,basis:nil,stored:nil)
    try checkPaper(missing.mediaWhite==nil && missingIssue?.issue?.contains("no readable paper white")==true && missingIssue?.condition==nil,"a missing white tag is reported")
    try checkPaper(plainIssue?.issue?.contains("plain D50")==true && (plainIssue?.lab).map{$0.distance(Lab(l:100,a:0,b:0))<0.5}==true,"a D50 placeholder is reported and shows no paper color · \(String(describing:plainIssue?.lab))")

    let measured=Lab(l:96.4,a:0.8,b:3.2)
    try verifyPaperProfileCopies(at:printer,white:measured,in:folder)
    for (i,source) in [base,missing,plain].enumerated() {
        let name="Measured paper · \(i)"
        let bytes=try source.correctingPaperWhite(measured,name:name)
        let copy=try WorkICC(data:bytes,fallbackName:"Unnamed")
        try checkPaper(copy.name==name && copy.digest != source.digest && copy.training==source.training,"the correction lost the profile name, identity or readings")
        try checkPaper(copy.mediaWhite.map{workDE00($0,measured)<0.01}==true && ProfileBrowser.ends(copy).map{workDE00($0.white,measured)<0.5}==true,"the written white disagrees with the predicted white")
        for tag in source.tags where !["wtpt","desc","dscm"].contains(tag.signature) {
            let key=tag.signature as CFString
            let before=ColorSyncProfileCopyTag(source.profile,key)?.takeRetainedValue() as Data?
            let after=ColorSyncProfileCopyTag(copy.profile,key)?.takeRetainedValue() as Data?
            try checkPaper(before != nil && before==after,"the paper correction changed "+tag.signature)
        }
    }
    try checkPaper((try? display.correctingPaperWhite(measured,name:"Display"))==nil,"accepted a display profile as paper")
    try checkPaper((try? base.correctingPaperWhite(Lab(l:0,a:0,b:0),name:"Black"))==nil,"accepted a zero white")
    try checkPaper((try? WorkICC.paperWhiteTag(Lab(l:95,a:.nan,b:0)))==nil,"accepted a non-finite value")
    try checkPaper((try? Data(contentsOf:printer))==original && base.mediaWhite==tag,"the original ICC changed")
    for version:UInt8 in [2,4] {
        var raw=retagged(original,["targ":nil,"wtpt":nil])
        raw[8]=version;raw.replaceSubrange(84..<100,with:Data(repeating:5,count:16))
        let stripped=try WorkICC(data:raw,fallbackName:"No chart")
        let bytes=try stripped.correctingPaperWhite(measured,name:"紙 · Paper")
        let saved=try WorkICC(data:bytes,fallbackName:"")
        let hasID=bytes[84..<100].contains{$0 != 0}
        try checkPaper(saved.name=="紙 · Paper" && saved.training==nil && hasID==(version==4) && bytes[84..<100] != raw[84..<100] &&
                       ColorSyncProfileVerify(saved.profile,nil,nil),"ICC v\(version) name, ID or validity failed without chart data")
    }
    for signature in ["D2B3","B2D3"] {
        let separate=try file(signature,[signature:Data("mpet".utf8)+Data(count:12)]).icc
        try checkPaper((try? separate.correctingPaperWhite(measured,name:"Separate"))==nil,"accepted an explicit "+signature+" absolute transform")
    }
    let edit=PaperWhiteEdit(lab:measured,condition:"M2",source:"Spot Read")
    try verifyPreviewWhite(base,edit:edit,at:folder.appendingPathComponent("White.tif"))

    func readings(_ paper:Lab,mode:String)->Data {
        Data("CTI3\n\nDESCRIPTOR \"Check\"\nMEASUREMENT_CONDITION \"\(mode)\"\nNUMBER_OF_FIELDS 7\nBEGIN_DATA_FORMAT\nSAMPLE_ID RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 3\nBEGIN_DATA\n1 100 100 100 \(paper.l+0.2) \(paper.a) \(paper.b)\n2 100 100 100 \(paper.l-0.2) \(paper.a) \(paper.b)\n3 0 0 0 10 0 0\nEND_DATA\n".utf8)
    }
    let matching=ProfileMeasurements(base,training:readings(lab,mode:"M2")),other=ProfileMeasurements(base,training:readings(Lab(l:lab.l,a:lab.a,b:lab.b-8),mode:"M2"))
    try checkPaper((matching?.paper).map{$0.distance(lab)<0.001}==true,"stored blank patches are averaged without the black patch")
    let quiet=PaperWhite(base,mode:nil,basis:nil,stored:matching),differs=PaperWhite(base,mode:"M1",basis:nil,stored:other)
    try checkPaper(quiet?.condition=="M2" && quiet?.issue==nil,"stored readings supply an unrecorded mode")
    try checkPaper(differs?.condition=="M1" && differs?.issue?.contains("differ from its paper white by")==true,"stored blank paper that disagrees is reported")
    let stated=PaperWhiteEdit(lab:lab,condition:nil,source:"Entered Lab")
    let corrected=PaperWhite(base,mode:"M1",basis:simulated,stored:other,correction:stated)
    try checkPaper(corrected?.condition==nil && corrected?.attribution=="Corrected profile · Entered Lab" && corrected?.issue?.contains("original blank-paper readings")==true,
                   "a correction inherited the stored readings’ mode or lost the difference from the chart")

    // The largest stored difference without a warning and the next representable one above it
    func gap(_ l:Double)->Double {workDE00(lab,Lab(l:l,a:lab.a,b:lab.b))}
    var far=lab.l-10,near=lab.l
    while near-far>near.ulp {let middle=far+(near-far)/2;if gap(middle)>2 {far=middle}else{near=middle}}
    for (l,warns) in [(near,false),(far,true)] {
        let text="CTI3\n\nMEASUREMENT_CONDITION \"M2\"\nNUMBER_OF_FIELDS 7\nBEGIN_DATA_FORMAT\nSAMPLE_ID RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 2\nBEGIN_DATA\n1 100 100 100 \(l) \(lab.a) \(lab.b)\n2 0 0 0 10 0 0\nEND_DATA\n"
        let stored=ProfileMeasurements(base,training:Data(text.utf8))
        try checkPaper(stored?.paper==Lab(l:l,a:lab.a,b:lab.b) && abs(gap(l)-2)<1e-12 && (PaperWhite(base,mode:nil,basis:nil,stored:stored)?.issue != nil)==warns,
                       "stored blank paper \(gap(l)) ΔE00 away should \(warns ? "":"not ")warn · \(String(describing:stored?.paper))")
    }

    // Lightpress records a whitener-compensated build’s M condition even when its TI3 does not declare one
    let wavelengths=Array(stride(from:380,through:730,by:10))
    func spectrum(_ base:Double,_ glow:Double)->String {wavelengths.map{String(format:"%.4f",base+glow*exp(-pow((Double($0)-440)/24,2))-glow/3*exp(-(Double($0)-380)/15))}.joined(separator:" ")}
    let spectral=folder.appendingPathComponent("Unlabeled spectra.ti3")
    try Data("CTI3\n\nDEVICE_CLASS \"OUTPUT\"\nCOLOR_REP \"iRGB_XYZ\"\nTARGET_INSTRUMENT \"X-Rite i1 Pro 3\"\nSPECTRAL_BANDS \"36\"\nSPECTRAL_START_NM \"380\"\nSPECTRAL_END_NM \"730\"\nNUMBER_OF_FIELDS 43\nBEGIN_DATA_FORMAT\nSAMPLE_ID RGB_R RGB_G RGB_B XYZ_X XYZ_Y XYZ_Z \(wavelengths.map{"SPEC_\($0)"}.joined(separator:" "))\nEND_DATA_FORMAT\nNUMBER_OF_SETS 2\nBEGIN_DATA\n1 100 100 100 85 88 80 \(spectrum(88,18))\n2 0 0 0 2 2 2 \(spectrum(2,0))\nEND_DATA\n".utf8).write(to:spectral)
    func converted(_ name:String,_ flags:[String])throws->Lab {
        _=try runLayoutTool(argyllTool("spec2cie"),in:folder,arguments:flags+["-i","D50","-o","1931_2",spectral.lastPathComponent,name])
        let table=try WorkTable.read(folder.appendingPathComponent(name))[0]
        return try ColumnMap.standard(table)!.samples(table)[0].lab
    }
    let compensated=try converted("Compensated.ti3",["-fM2"]),uncompensated=try converted("Uncompensated.ti3",[])
    try checkPaper(workDE00(compensated,uncompensated)>2,"the whitener fixture separates the two conditions · \(compensated) and \(uncompensated)")
    func whiteTag(_ lab:Lab)->Data {
        func inverse(_ f:Double)->Double {f>6.0/29 ? f*f*f:(116*f-16)*27/24389}
        let y=(lab.l+16)/116
        return white(iccD50XYZ.x*inverse(y+lab.a/500),inverse(y),iccD50XYZ.z*inverse(y-lab.b/200))
    }
    let training=try Data(contentsOf:spectral),stored=Data("text".utf8)+Data(count:4)+training+Data(count:1)
    let agreeing=try file("Compensated",["wtpt":whiteTag(compensated),"targ":stored]),opposing=try file("Uncompensated",["wtpt":whiteTag(uncompensated),"targ":stored])
    for mode in ["M0","M1"] {
        let fit=ProfileMeasurements(agreeing.icc,training:agreeing.icc.training,basis:simulated,mode:mode)
        try checkPaper(fit?.paper.map{workDE00($0,compensated)<0.001}==true && fit?.mode==mode && fit?.fitIssue==nil,"stored blank paper is compensated under the recorded \(mode) · \(fit?.fitIssue ?? String(describing:fit?.paper))")
        let same=PaperWhite(agreeing.icc,mode:nil,basis:simulated,stored:fit),other=PaperWhite(opposing.icc,mode:mode,basis:simulated,stored:fit)
        try checkPaper(same?.condition==mode+" · FWA M2" && same?.issue==nil,"a compensated paper white agrees with its readings · \(String(describing:same))")
        try checkPaper(other?.condition==mode+" · FWA M2" && other?.issue?.contains(String(format:"by %.1f ΔE00",workDE00(other!.lab!,compensated)))==true,"a compensated paper white is compared with compensated readings · \(String(describing:other))")
    }
    let unconfirmed=ProfileMeasurements(agreeing.icc,training:agreeing.icc.training,basis:simulated)
    try checkPaper(unconfirmed?.paper==nil && unconfirmed?.mode==nil && unconfirmed?.fitIssue?.contains("Confirm an M0 or M1")==true,"readings without a recorded condition are not compensated")

    let warm=try file("Warm",["wtpt":white(0.80,0.84,0.60),"targ":Data("text".utf8)+Data(count:4)+readings(lab,mode:"M2")+Data(count:1)])
    let window=NSWindow(contentRect:NSRect(x:0,y:0,width:1400,height:800),styleMask:[.titled],backing:.buffered,defer:true)
    window.isReleasedWhenClosed=false
    let browser=ProfileBrowser();window.contentView=browser.view
    var calls=[(String,PaperWhiteEdit?)]()
    browser.editPaperWhite={profile,prior,apply in
        calls.append((profile.digest,prior))
        apply(prior==nil ? edit:nil)
    }
    guard var a=ProfileCatalog.entry(printer,source:.imported,origin:"Verification"),let b=ProfileCatalog.entry(warm.url,source:.imported,origin:"Verification") else{throw WorkError("Cannot open the paper white fixtures.")}
    a.measurementMode="M1"
    browser.show([a,b],folders:[])
    try checkPaper(browser.inspect([a,b],view:.proof),"both papers open in Proof")
    guard let second=PaperWhite(warm.icc,mode:"M2",basis:nil,stored:ProfileMeasurements(warm.icc,training:warm.icc.training)),let secondLab=second.lab else{throw WorkError("The second paper has no white.")}
    let expected=[ProfileBrowser.compact(lab)+" · M1",ProfileBrowser.compact(secondLab)+" · M2"]
    func lines()->[String] {descendants(browser.view,NSTextField.self).filter{$0.accessibilityLabel()?.hasPrefix("Paper white for ")==true}.map(\.stringValue)}
    let deadline=Date().addingTimeInterval(10)
    while lines() != expected,Date()<deadline {RunLoop.main.run(until:Date().addingTimeInterval(0.02))}
    try checkPaper(lines()==expected,"each proof shows its paper and mode, with the stored mode arriving later · \(lines()), expected \(expected)")
    for width in [1400.0,820] {
        window.setContentSize(NSSize(width:width,height:800));browser.view.layoutSubtreeIfNeeded()
        let clipped=descendants(browser.view,NSTextField.self).filter{$0.accessibilityLabel()?.hasPrefix("Paper white for ")==true && $0.frame.width<$0.intrinsicContentSize.width-1}
        try checkPaper(clipped.isEmpty,"the paper white fits beside Simulate Paper at \(Int(width)) points · \(clipped.map(\.frame))")
    }
    func marks()->Int {descendants(browser.view,NSImageView.self).filter{$0.image?.accessibilityDescription=="Paper white warning for B"}.count}
    try checkPaper(second.issue != nil && marks()==1,"a disagreeing paper white is marked beside Simulate Paper")
    for letter in ["A","B"] {
        guard let box=descendants(browser.view,NSButton.self).first(where:{$0.accessibilityLabel()=="Simulate paper for "+letter}) else{throw WorkError("No paper switch for "+letter)}
        if box.state == .on {box.performClick(nil)}
    }
    try checkPaper(lines()==expected,"the paper stays visible with Simulate Paper off")

    let pane=ContextInspector();_=pane.view
    pane.populate={[weak browser] pane,files in browser?.inspect(pane,files:files)}
    func texts()->[String] {descendants(pane.view,NSTextField.self).map(\.stringValue)}
    let difference=String(format:"%.1f ΔE00",workDE00(lab,secondLab)),note="A uses M1 and B uses M2."
    func checkPane(_ view:String)throws {
        let found=texts()
        try checkPaper(found.filter{$0=="Paper white"}.count==2 && found.contains("Paper white difference") && found.contains(difference) &&
                       found.contains("M1") && found.contains("M2") && found.contains{$0.hasPrefix(note)} && found.contains{$0==second.issue},
                       view+" reports both papers, their \(difference) difference and their modes · \(found)")
    }
    pane.refresh();pane.selectSection(ProofWorkspaceInspector.Tab.profiles.rawValue)
    try checkPane("Proof")
    func editFirst()throws {
        guard let button=descendants(browser.view,NSButton.self).first(where:{$0.accessibilityLabel()=="Edit paper white for A"}) else{throw WorkError("Missing Edit Paper White for A")}
        button.performClick(nil)
    }
    try editFirst()
    let enabled=descendants(browser.view,NSButton.self).first(where:{$0.accessibilityLabel()=="Simulate paper for A"})?.state == .on
    try checkPaper(calls.count==1 && calls[0].0==a.digest && calls[0].1==nil && enabled &&
                   lines()==["Preview · "+ProfileBrowser.compact(measured)+" · M2",expected[1]],"preview selects A, enables paper simulation and keeps B · \(lines())")
    pane.refresh()
    try checkPaper(texts().contains("Preview only · Spot Read"),"the inspector identifies a preview")
    try editFirst()
    try checkPaper(calls.last?.1==edit && lines()==expected,"editing again restores the profile white")
    var changing=ProfileBrowser.ProofSide(profile:a,perceptual:true,paperWhitePreview:edit)
    changing.profile=b
    try checkPaper(changing.paperWhitePreview==nil,"replacing a profile kept the previous paper preview")
    browser.comparisonWorkspaceActive=true
    try checkPaper(browser.inspect([a,b],view:.gamut),"both papers open in Compare")
    pane.selectSection(0)
    try checkPane("Compare")
    try checkPaper(browser.inspect([a],view:.gamut),"one paper opens in Profiles")
    pane.selectSection(0)
    try checkPaper(texts().contains("Reading mode") && texts().contains("M1") && !texts().contains("Paper white difference"),"one profile has a mode and no difference")
    guard var fluorescent=ProfileCatalog.entry(opposing.url,source:.imported,origin:"Verification") else{throw WorkError("Cannot open the compensated profile.")}
    fluorescent.basis=simulated;fluorescent.measurementMode="M1"
    browser.show([a,fluorescent],folders:[])
    _=browser.inspect([a,fluorescent],view:.proof)
    let fluorescentLimit=Date().addingTimeInterval(10)
    while marks() != 1 || lines().last?.hasSuffix(" · M1 · FWA M2") != true,Date()<fluorescentLimit {RunLoop.main.run(until:Date().addingTimeInterval(0.02))}
    try checkPaper(marks()==1 && lines().last?.hasSuffix(" · M1 · FWA M2")==true,"Proof compares a compensated profile with its stored paper · \(lines()) · \(marks()) marks")
    // An embedded reading mode survives removal of wtpt. This fixture has neither value.
    let unrecorded=try file("Unknown",["wtpt":nil,"targ":nil])
    guard let unknown=ProfileCatalog.entry(unrecorded.url,source:.imported,origin:"Verification") else{throw WorkError("Cannot open the profile without a white.")}
    browser.show([a,unknown],folders:[])
    _=browser.inspect([a,unknown],view:.proof)
    RunLoop.main.run(until:Date().addingTimeInterval(0.2))
    try checkPaper(lines()==[expected[0],"–"] && marks()==1,"a profile without a paper white keeps its warning beside Simulate Paper · \(lines()) · \(marks()) marks")
}

private func verifyPaperProfileCopies(at printer:URL,white:Lab,in folder:URL)throws {
    let fm=FileManager.default,root=folder.appendingPathComponent("Copies")
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    let source=root.appendingPathComponent("Printer.icc"),output=root.appendingPathComponent("Measured.icc")
    try retagged(Data(contentsOf:printer),["targ":nil]).write(to:source)
    guard var entry=ProfileCatalog.entry(source,source:.imported,origin:"Test") else{throw WorkError("Missing printer ICC.")}
    let edit=PaperWhiteEdit(lab:white,condition:"M1",source:"Spot Read")
    entry.printCalibration = .printer(sha256:String(repeating:"1",count:64))
    entry.basis = .standard
    let request=PaperProfileCopy(profile:entry,edit:edit,name:"Measured")
    func progress()->Progress {Progress(totalUnitCount:1)}
    try request.export(to:output,progress:progress())
    let exported=try WorkICC(output)
    try checkPaper(exported.name==request.name && exported.training==nil,"export needed original readings")
    try checkPaper((try? request.export(to:source,progress:progress()))==nil && (try? request.export(to:output,progress:progress()))==nil,"overwrote an existing ICC")
    let library=try request.retain(in:root,project:nil,group:nil,progress:progress())
    let reopened=try OpenWork.package(library.package.url)
    guard let file=reopened.record.files.first else{throw WorkError("Empty library profile.")}
    try checkPaper(file.digest==exported.digest && file.paperWhiteEdit==edit && file.paperCalibration==entry.printCalibration && reopened.record.recordedBasis(of:file)==entry.basis,"library copy lost its profile or calibration")
    let project=UUID(),group=UUID()
    let owned=try request.retain(in:root,project:project,group:group,progress:progress())
    let revisions=try owned.saved.revisions()
    try checkPaper(revisions.count==1 && revisions[0].paperWhiteEdit==edit && revisions[0].paperCalibration==entry.printCalibration && owned.saved.work.record.profilePlacement?.groupID==group,"project registration lost its edit, destination or calibration")
    do {try owned.register{_ in throw FileOperationCancelled()}}catch is FileOperationCancelled {}
    let canceled=progress();canceled.cancel()
    let before=try fm.contentsOfDirectory(atPath:root.path).sorted()
    try checkPaper(!fm.fileExists(atPath:owned.package.url.path) && (try? request.retain(in:root,project:project,group:nil,progress:canceled))==nil,"incomplete registration or cancellation left a profile")
    _=try entry.verifiedICC()
    try Data("changed".utf8).write(to:source)
    try checkPaper((try? request.retain(in:root,project:nil,group:nil,progress:progress()))==nil,"accepted a changed source")
    try checkPaper((try fm.contentsOfDirectory(atPath:root.path)).sorted()==before,"a failed save left temporary files")
}

private func verifyPreviewWhite(_ profile:WorkICC,edit:PaperWhiteEdit,at url:URL)throws {
    try writeProofFixture(url,pixels:Array(repeating:65535,count:24))
    let source=try ProofPixels(url),cache=ProofPreviewCache(queue:OperationQueue())
    let key=ProofPreviewCache.Choice(profile:profile.digest,perceptual:false,compensation:false)
    func pixels(_ edit:PaperWhiteEdit?,paper:Bool=true)throws->Data {
        let image=try cache.clean(side:0,source:source,icc:profile,choice:key,paper:paper,screen:.sRGB,preview:edit)
        return image.dataProvider!.data! as Data
    }
    let original=try pixels(nil),preview=try pixels(edit)
    let changed=try profile.paperPreview(edit)
    let direct=try source.render(changed,perceptual:false,bpc:false,paper:true,in:.sRGB)
    try checkPaper(preview != original && preview==direct.dataProvider!.data! as Data,"the canvas preview should match the corrected profile")
    let reset=try pixels(nil),off=try pixels(nil,paper:false),disabled=try pixels(edit,paper:false)
    try checkPaper(reset==original && off==disabled,"resetting or disabling paper simulation kept a cached adjustment")
}
