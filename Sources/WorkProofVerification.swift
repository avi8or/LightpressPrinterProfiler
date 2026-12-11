import AppKit
import ColorSync
import ImageIO

private func checkProof(_ condition:Bool,_ description:String)throws {
    guard condition else{throw WorkError("Proof verification failed · "+description)}
}

func verifyProofHighlightInspector()throws {
    let suite=FileManager.default.temporaryDirectory.appendingPathComponent("Proof highlight inspector "+UUID().uuidString).path
    guard let defaults=UserDefaults(suiteName:suite) else{throw WorkError("Cannot create disposable highlight preferences.")}
    defer{defaults.removePersistentDomain(forName:suite)}
    let settings=ProofHighlightInspector(defaults:defaults),shifts:[Float]=[0.5,1,2.5,5,10,12]
    func panel(_ flags:[UInt8]?)->NSView {
        settings.panel(sides:[.init(name:"Preview",analysis:.init(shifts:shifts,outside:flags),status:nil)]){}
    }
    let view=panel([1,0,1,0,1,1])
    guard let scope=descendants(view,NSPopUpButton.self).first,
          let slider=descendants(view,NSSlider.self).first,
          let medium=descendants(view,NSButton.self).first(where:{$0.title=="Medium"}) else{throw WorkError("Missing highlight inspector control.")}
    func highlighted(_ fraction:Double)->Bool{
        let percent=fraction.formatted(.percent.precision(.fractionLength(0...1)))
        return descendants(view,NSTextField.self).contains{$0.stringValue.contains(percent+" of the preview highlighted.")}
    }
    try checkProof(scope.indexOfSelectedItem==ProofHighlightMode.outsideGamut.rawValue && slider.integerValue==2 && highlighted(2.0/6),"Large and above uses the full crop as its denominator")
    medium.performClick(nil)
    try checkProof(medium.state == .on && highlighted(1.0/6),"a band below the cutoff can be isolated")
    medium.performClick(nil)
    try checkProof(medium.state == .off && highlighted(2.0/6),"leaving isolation restores the previous threshold")
    slider.integerValue=1;_=slider.sendAction(slider.action,to:slider.target)
    try checkProof(highlighted(3.0/6),"moving the slider includes Medium")
    scope.selectItem(at:ProofHighlightMode.allFlags.rawValue);_=scope.sendAction(scope.action,to:scope.target)
    try checkProof(!slider.isEnabled && !medium.isEnabled,"all flags has no shift cutoff")
    let missing=panel(nil),zero=panel([0,0,0,0,0,0])
    try checkProof(descendants(missing,NSPopUpButton.self).first?.indexOfSelectedItem==ProofHighlightMode.allShifts.rawValue && descendants(missing,NSTextField.self).contains{$0.stringValue.contains("no usable gamut check")},"missing gamut data selects All predicted shifts and explains why")
    try checkProof(descendants(zero,NSPopUpButton.self).first?.indexOfSelectedItem==ProofHighlightMode.allFlags.rawValue && descendants(zero,NSTextField.self).contains{$0.stringValue.hasSuffix("outside the profile gamut.")},"zero flags remains an available gamut check")
}
private func writeProofFixture(_ url:URL,orientation:Int=1,spaceName:CFString=CGColorSpace.sRGB,
                               pixels:[UInt16]=[26800,12000,4000, 26804,12000,4000, 64000,0,5000, 65535,0,5000,
                                                1000,2000,3000, 10000,40000,50000, 5000,54000,36000, 0,6500,60000])throws {
    let data=pixels.withUnsafeBytes{Data($0)}
    let flags=CGBitmapInfo(rawValue:CGImageAlphaInfo.none.rawValue).union(.byteOrder16Little)
    guard let cs=CGColorSpace(name:spaceName),let provider=CGDataProvider(data:data as CFData),
          let image=CGImage(width:4,height:2,bitsPerComponent:16,bitsPerPixel:16*cs.numberOfComponents,bytesPerRow:8*cs.numberOfComponents,space:cs,bitmapInfo:flags,provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent),
          let dest=CGImageDestinationCreateWithURL(url as CFURL,"public.tiff" as CFString,1,nil) else{throw WorkError("Cannot construct the high-depth proof fixture.")}
    CGImageDestinationAddImage(dest,image,[kCGImagePropertyOrientation:orientation] as CFDictionary)
    try checkProof(CGImageDestinationFinalize(dest),"tagged source written")
}

/// A saved proof holds one profile with a rendering intent per side; this opens that state without a saved file.
private func openIntentPair(_ owner:WorkInspector)throws {
    try owner.configureProofPair(sameProfile:true)
    try checkProof(owner.work.record.proofPair != nil,"one profile opens as a pair with an intent per side")
}

/// Runs one of the proof's commands as its pull-down does.
private func runProofCommand(_ title:String,on page:ProofPageFixture)throws {
    try focusVerificationWindow(page.window)
    guard let index=ProfileBrowser.proofCommands.firstIndex(of:title),page.browser.canRun(proofCommand:index) else{throw WorkError("The proof cannot run "+title)}
    let item=NSMenuItem();item.tag=index
    page.browser.runProofCommand(item)
}

private func verifyPaintedProofs(_ images:[NSImage],pair:ProofPair,pixels:ProofPixels,profile:WorkICC,screen:NSColorSpace)throws {
    func bytes(_ image:CGImage)throws->Data {
        let w=image.width,h=image.height
        var bytes=Data(repeating:255,count:w*h*4)
        try bytes.withUnsafeMutableBytes{buffer in
            guard let context=CGContext(data:buffer.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else{throw WorkError("Cannot read the displayed proof.")}
            context.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        }
        return bytes
    }
    try checkProof(images.count==2,"both proof sides are painted")
    for (place,image) in images.enumerated(){
        let index=pair.presentation.swapped ? 1-place:place,side=index==0 ? pair.a:pair.b
        let options=pair.options(forSide:index)
        guard let shown=image.cgImage(forProposedRect:nil,context:nil,hints:nil) else{throw WorkError("Missing displayed proof representation.")}
        let reference=try pixels.render(profile,perceptual:side.intent.perceptual,bpc:options.compensation,paper:options.simulatePaper,in:screen)
        try checkProof(shown.colorSpace==reference.colorSpace,"each visible side is tagged with the display's space \(reference.colorSpace?.name.map{$0 as String} ?? "none"), not \(shown.colorSpace?.name.map{$0 as String} ?? "none")")
        try checkProof(try bytes(shown)==bytes(reference),"each visible side matches its own ColorSync intent, BPC and paper settings")
    }
}

private func verifyDeviceHandoff(_ pair:ProofPair,source:URL,printer:URL,to folder:URL)throws {
    let original=try OriginalProofImage(source),profile=try WorkICC(printer)
    let analysis=try TransitionAnalysis(source:original,pair:pair,profiles:[profile,profile])
    try ProofHandoff(pair:pair,image:source,profiles:[printer,printer]).write(to:folder)
    let width=pair.crop.width,height=pair.crop.height,count=width*height*3,stride=width*3*MemoryLayout<Float>.size
    let input=try original.values(pair.crop),inputStride=width*original.channels*MemoryLayout<Float>.size
    for (i,side) in [pair.a,pair.b].enumerated(){
        let name=i==0 ? "A":"B",url=folder.appendingPathComponent("Device "+name+".tif")
        let bytes=try Data(contentsOf:url)
        guard let reader=CGImageSourceCreateWithURL(url as CFURL,nil),let image=CGImageSourceCreateImageAtIndex(reader,0,nil) else{throw WorkError("Device TIFF cannot be read.")}
        try checkProof(image.bitsPerComponent==16 && image.width==width && image.height==height,"readable sixteen-bit \(name) crop")
        let tail=Array(bytes.suffix(count*2))
        let delivered=(0..<count).map{UInt16(tail[2*$0])+UInt16(tail[2*$0+1])*256}
        let sampled=analysis.samples.flatMap{$0.recipes[i]}.map{UInt16(($0*65535).rounded())}
        try checkProof(delivered==sampled,"device file \(name) exactly matches the diagnostics' sampled recipes")
        let bpc=pair.options(forSide:i).compensation
        let chain=[step(original.source,kColorSyncTransformDeviceToPCS,side.intent.colorSync,bpc),step(profile.profile,kColorSyncTransformPCSToDevice,side.intent.colorSync,bpc)]
        guard let cmm=ColorSyncTransformCreate(chain as CFArray,nil)?.takeRetainedValue() else{throw WorkError("Missing reference source-to-device conversion.")}
        var output=[Float](repeating:0,count:count)
        try checkProof(ColorSyncTransformConvert(cmm,width,height,&output,kColorSync32BitFloat,0,stride,input,kColorSync32BitFloat,0,inputStride,nil),"reference CMM executed")
        for channel in output.indices {
            try checkProof(abs(Double(delivered[channel])-min(1,max(0,Double(output[channel])))*65535)<=0.501,"quantized \(name) device channel matches the reference for its BPC and intent")
        }
        try verifySelectedProofOutput(pair:pair,side:i,source:source,printer:printer,delivered:delivered,controlledTIFF:bytes,in:folder)
    }
}

private func verifyProofJPEGs(in folder:URL)throws {
    // Identical 2 × 1 JFIF raster, with and without the ICC APP2 segment.
    let stripped=Data(base64Encoded:"/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAMCAgICAgMCAgIDAwMDBAYEBAQEBAgGBgUGCQgKCgkICQkKDA8MCgsOCwkJDRENDg8QEBEQCgwSExIQEw8QEBD/2wBDAQMDAwQDBAgEBAgQCwkLEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBD/wAARCAABAAIDAREAAhEBAxEB/8QAFAABAAAAAAAAAAAAAAAAAAAACP/EABQQAQAAAAAAAAAAAAAAAAAAAAD/xAAVAQEBAAAAAAAAAAAAAAAAAAAHCf/EABQRAQAAAAAAAAAAAAAAAAAAAAD/2gAMAwEAAhEDEQA/ADoDFU3/2Q==")!
    let url=folder.appendingPathComponent("Source identity.jpg")
    try stripped.write(to:url)
    try checkProof((try? OriginalProofImage(url))==nil,"a JPEG without an ICC is refused even when ImageIO names a default source profile")
    let profile=try Data(contentsOf:URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/sRGB Profile.icc"))
    let size=profile.count+16
    let segment=Data([0xff,0xe2,UInt8(size>>8),UInt8(size&255)])+Data("ICC_PROFILE\0".utf8)+Data([1,1])+profile
    try (stripped.prefix(2)+segment+stripped.dropFirst(2)).write(to:url)
    try checkProof(try OriginalProofImage(url).profileDigest==WorkICC(data:profile,fallbackName:"sRGB").digest,"the tagged JPEG uses its embedded ICC bytes")
}

private func verifyWantedRecipes(_ rows:[WantedChartRow],printer:URL)throws {
    // xicclu's numeric-only output avoids depending on the UI's verbose lookup parser or on a particular profile's clipping.
    let tool=Process(),input=Pipe(),output=Pipe()
    tool.executableURL=try argyllTool("xicclu");tool.arguments=["-v0","-fb","-ia","-pl",printer.path]
    tool.standardInput=input;tool.standardOutput=output;tool.standardError=FileHandle.nullDevice
    try tool.run()
    try input.fileHandleForWriting.write(contentsOf:Data(rows.map{String(format:"%.6f %.6f %.6f", $0.color.lab.l,$0.color.lab.a,$0.color.lab.b)}.joined(separator:"\n").appending("\n").utf8))
    try input.fileHandleForWriting.close()
    let recipes=String(decoding:output.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self).split(whereSeparator:\.isNewline).map{$0.split(whereSeparator:\.isWhitespace).compactMap{Double($0)}}
    tool.waitUntilExit()
    try checkProof(tool.terminationStatus==0 && recipes==rows.map(\.rgb),"each wanted color uses the absolute RGB recipe reported by Argyll")
}

/// Run inside the native verification app using an RGB printer ICC and a disposable Library.
func verifyProofWorkflow(printer:URL,in folder:URL)throws {
    try verifyPrintRouteSelection()
    let fm=FileManager.default,root=folder.appendingPathComponent("Matched proofs "+UUID().uuidString)
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    try verifyProofJPEGs(in:root)
    let source=root.appendingPathComponent("High bit transition.tif");try writeProofFixture(source)
    let rotated=root.appendingPathComponent("Rotated Display P3.tif");try writeProofFixture(rotated,orientation:6,spaceName:CGColorSpace.displayP3)
    let original=try OriginalProofImage(source),rotation=try OriginalProofImage(rotated)
    let pixels=try original.values(original.full)
    try checkProof(original.image.bitsPerComponent>=16 && abs(Double(pixels[0])*65535-26800)<1 && abs(Double(pixels[3])*65535-26804)<1,"two original scarlets survive decoding")
    let native=try original.nativeSamples([.init(x:0,y:0),.init(x:1,y:0)])
    try checkProof(abs(Double(native[0].channels[0])*65535-26800)<1 && abs(Double(native[1].channels[0])*65535-26804)<1,"source target values preserve distinctions below one 8-bit code value")
    let preview=try ProofPixels(source)
    try checkProof(Array(preview.bytes[0...2])==Array(preview.bytes[4...6]),"the close original samples collapse in the eight-bit preview")
    try checkProof(rotation.width==2 && rotation.height==4,"oriented source dimensions")
    let rotatedPixel=try rotation.values(ProofCrop(x:0,y:0,width:1,height:1))
    let orientedSamples=try rotation.nativeSamples([.init(x:0,y:0)])
    try checkProof(abs(Double(orientedSamples[0].channels[0])*65535-1000)<1,"native sampling uses the upright source point in the embedded color space")
    try checkProof(abs(Double(rotatedPixel[0])*65535-1000)<1,"upright orientation maps the sample to the correct raw pixel")
    let pr=try WorkICC(printer)
    var work=try OpenWork.open([printer,source])
    let profile=work.record.files.first(where:\.isProfile)!,image=work.record.files.first(where:{$0.name==source.lastPathComponent})!
    work.record.name=pr.name;work.record.a=profile.id;work.record.image=image.id;work.record.mode="Proof";work.record.perceptual=true
    let library=root.appendingPathComponent("Library")
    let owner=try WorkInspector(work:work,library:library,projects:{[]},didKeep:{_,_,_ in})
    owner.window.setContentSize(NSSize(width:1180,height:750))
    owner.window.makeKeyAndOrderFront(nil);defer{owner.window.close()}
    try openIntentPair(owner)
    guard var pair=owner.work.record.proofPair else{throw WorkError("The proof did not open as a pair.")}
    try verifyManagedProofExport(pair,source:source,in:root)
    try checkProof(pair.a.file==profile.id && pair.b.file==profile.id && pair.a.intent == .perceptual && pair.b.intent == .perceptual,"new proof uses matched perceptual intents")
    pair.b.intent = .relative
    try checkProof(pair.image==image.id && pair.sourceProfileDigest==original.profileDigest && pair.crop==original.full,"the pair uses the selected tagged original")
    pair.crop=ProofCrop(x:0,y:0,width:3,height:1);pair.points=[ProofPoint(x:0,y:0),ProofPoint(x:1,y:0),ProofPoint(x:2,y:0)]
    pair.a.printID="Fixture P";pair.b.printID="Fixture R";pair.printPreset="Fixture preset";pair.viewingLight="Fixture D50";pair.observation="Fixture: the relative print kept the scarlet transition.";pair.relativePreserved=true
    pair.printPath = .controlled;pair.printCMM=pair.cmm;pair.printBPC=pair.compensation
    owner.work.record.proofPair=pair
    let page=try ProofPageFixture(owner);defer{page.close()}
    try verifyPaintedProofs(page.images.compactMap(\.image),pair:pair,pixels:ProofPixels(source,crop:pair.crop),profile:pr,screen:page.browser.screenSpace)
    try checkProof(page.browser.crop==pair.crop && page.browser.pins==pair.points && page.images.allSatisfy{$0.pins.count==3},"the page takes the record's crop and pinned samples")
    try verifyProofGesture(page,keeper:owner)
    let fields=descendants(page.browser.view,NSTextField.self).map(\.stringValue)
    try checkProof(fields.contains{$0.contains("Image profile: "+pair.sourceTag)} && page.browser.selected.map(\.name)==[pr.name],"the shared printer ICC and embedded source profile are identified")
    for (letter,side) in [("A",pair.a),("B",pair.b)]{
        try checkProof(try page.control(NSSegmentedControl.self,"Rendering intent for "+letter).selectedSegment==(side.intent.perceptual ? 1:0),"the visible intent selector identifies side "+letter)
    }
    try checkProof(page.images[0].accessibilityLabel()?.contains("Perceptual")==true && page.images[1].accessibilityLabel()?.contains("Relative colorimetric")==true,"accessible side names match their painted intents")
    page.settings.refresh()
    let notes=descendants(page.settings.view,NSTextField.self).map(\.stringValue)
    try checkProof(notes.contains("Print record") && notes.contains("Fixture P") && notes.contains("Fixture D50") && page.browser.sampleModel.drawings.count==3,"the inspector shows the record's prints, viewing light and samples")
    try page.press("Swap A and B")
    guard let turned=try page.browser.keeper().work.record.proofPair else{throw WorkError("Swapping dropped the pair.")}
    try checkProof(turned.a.printID=="Fixture R" && turned.a.intent == .relative && turned.b.printID=="Fixture P" && turned.observation==pair.observation && page.images[0].accessibilityLabel()?.contains("Relative colorimetric")==true,"swapping keeps each print with its own intent and the observation with the pair")
    for mode in [ProofLayout.split,.overlay] {
        try page.choose(mode)
        try checkProof(page.images[0].overlayImage != nil && page.images[0].accessibilityLabel()?.contains("Relative colorimetric")==true,"both renderings are drawn together in "+mode.title)
    }
    try page.choose(.pair)
    try page.press("Swap A and B")
    guard let back=try page.browser.keeper().work.record.proofPair else{throw WorkError("Swapping back dropped the pair.")}
    try checkProof(back.a==pair.a && back.b==pair.b && back.observedRecovery,"swapping back restores the record as it was")
    let package=root.appendingPathComponent("Pair.lightpresswork"),stage=root.appendingPathComponent(".copy")
    let kept=owner.work.selection([],includeComparison:true)
    try kept.keep(to:package,staging:stage,progress:Progress())
    let reopened=try OpenWork.package(package)
    guard let saved=reopened.record.proofPair else{throw WorkError("Library lost the matched proof.")}
    try checkProof(saved.crop==pair.crop && saved.a==pair.a && saved.b==pair.b && saved.observedRecovery && saved.points==pair.points && saved.imageDigest==pair.imageDigest,"reopened proof identity, settings, crop and observations")
    do {
        let held=try WorkInspector(work:reopened,library:library,projects:{[]},didKeep:{_,_,_ in},window:owner.window)
        let browser=ProfileBrowser(),from=package.resolvingSymlinksInPath(),to=root.appendingPathComponent("Renamed pair.lightpresswork").resolvingSymlinksInPath()
        let oldProfile=try held.work.url(profile)
        guard let entry=ProfileCatalog.entry(oldProfile,source:.imported,origin:"Proof") else{throw WorkError("Cannot open the kept profile.")}
        browser.show([entry],folders:[])
        browser.proofSession={_ in throw WorkError("A folder rename replaced the existing proof session.")}
        try browser.proof(held)
        try fm.moveItem(at:from,to:to)
        browser.relocateFiles(in:ProfileProject(id:UUID()),from:from,to:to)
        browser.show(browser.everything,folders:[])
        let selected=try held.work.url(profile)
        try checkProof(selected != oldProfile && browser.selected.map(\.url)==[selected] && (try browser.keeper())===held && browser.recorded?.observedRecovery==true,"a renamed folder preserves the proof's selected ICC, image and recorded print observations")
    }
    var requested:UUID?,resume:(()->Void)?
    owner.onChooseProjectEvidence={revision,redraw in requested=revision.id;resume=redraw}
    let wrong=root.appendingPathComponent("Other print condition.ti3")
    try "CTI3\nNUMBER_OF_FIELDS 7\nBEGIN_DATA_FORMAT\nSAMPLE_ID RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 1\nBEGIN_DATA\n1 100 0 0 50 60 40\nEND_DATA\n".write(to:wrong,atomically:true,encoding:.utf8)
    owner.work.record.evidence=owner.include(wrong).id
    owner.freshProofRows={_,_,_,_,_,_ in throw WorkError("A different print condition.")}
    owner.inspectTransition()
    guard let evidencePanel=owner.window.attachedSheet,let content=evidencePanel.contentView,
          let choose=descendants(content,WorkButton.self).first(where:{$0.title=="Open saved check…"}) else{throw WorkError("The saved check action is missing from the transition inspector.")}
    try checkProof(descendants(content,ProofSlice.self).first?.measured.isEmpty==true && descendants(content,NSTextField.self).contains(where:{$0.stringValue=="A different print condition."}),"an incompatible sheet contributes no apparent measured support")
    choose.performClick(nil)
    try checkProof(requested==profile.id && resume != nil,"the transition requests checks for its chosen ICC revision")
    resume?()
    try checkProof(owner.work.record.proofPair?.crop==pair.crop && owner.work.record.proofPair?.points==pair.points,"redrawing a loaded check preserves the selected transition")
    if let panel=owner.window.attachedSheet{owner.window.endSheet(panel)}
    let old=owner.work.selection([profile.id],includeComparison:false)
    try checkProof(old.record.proofPair==nil && old.record.image==nil,"a plain file selection cannot carry a stale pair")
    var legacy=work.record;legacy.b=profile.id;legacy.perceptual=true
    let restoredLegacy=try JSONDecoder().decode(WorkRecord.self,from:JSONEncoder().encode(legacy))
    try checkProof(restoredLegacy.proofPair==nil && restoredLegacy.perceptual,"old records retain their shared rendering intent")
    let handoff=root.appendingPathComponent("External print job")
    try verifyDeviceHandoff(pair,source:source,printer:printer,to:handoff)
    // Gray and CMYK originals are read in their own channels, previewed in them, sampled and handed off like RGB.
    let gray=root.appendingPathComponent("Tagged gray.tif"),cmyk=root.appendingPathComponent("Tagged CMYK.tif")
    let white=root.appendingPathComponent("CMYK zero ink.tif")
    try writeProofFixture(white,spaceName:CGColorSpace.genericCMYK,pixels:Array(repeating:0,count:32))
    let full=try OriginalProofImage(white),view=try ProofPixels(white),readWhite=try view.labTransform()
    let pin=try full.relativeLab(at:ProofPoint(x:0,y:0),through:readWhite),hover=try view.lab(at:0,through:readWhite)
    try checkProof(pin.distance(hover)<0.01 && (try full.sourceLabs([0,0,0,0])[0]).distance(hover)>5,"the uniform CMYK source pin agrees with the paper-relative pointer and keeps the absolute source available for physical diagnostics")
    let grayValues:[UInt16]=[0,8000,16000,24000,32768,40000,52000,65535],cmykValues=(0..<32).map{UInt16($0*2000+($0%4)*500)}
    try writeProofFixture(gray,spaceName:CGColorSpace.genericGrayGamma2_2,pixels:grayValues)
    try writeProofFixture(cmyk,spaceName:CGColorSpace.genericCMYK,pixels:cmykValues)
    for (url,values,n,model) in [(gray,grayValues,1,"gray"),(cmyk,cmykValues,4,"CMYK")] {
        let tagged=try OriginalProofImage(url),read=try tagged.values(tagged.full)
        try checkProof(tagged.channels==n,"a \(model) original has \(n) channels, not \(tagged.channels)")
        try checkProof(read.count==values.count && zip(read,values).allSatisfy{abs(Double($0)-Double($1)/65535)<=1.0/65535},"a \(model) original reads back its own 16-bit values: \(read)")
        let shown=try ProofPixels(url)
        try checkProof(shown.channels==n,"the \(model) preview has \(n) channels, not \(shown.channels)")
        try checkProof(shown.bytes.count==8*n,"the \(model) preview holds \(8*n) bytes, not \(shown.bytes.count)")
        try checkProof(zip(shown.bytes,values).allSatisfy{abs(Double($0)-Double($1)/65535*255)<=1},"each \(model) preview byte is within 1 of the original's value: \(shown.bytes)")
        var sampled=ProofPair(image:pair.image,imageDigest:try OpenWork.stream(url).digest,sourceTag:tagged.sourceName,sourceProfileDigest:tagged.profileDigest,crop:tagged.full,a:pair.a,b:pair.b,compensation:pair.compensation,simulatePaper:pair.simulatePaper)
        sampled.points=[ProofPoint(x:0,y:0),ProofPoint(x:3,y:1)]
        let samples=try TransitionAnalysis(source:tagged,pair:sampled,profiles:[pr,pr]).samples
        try checkProof(samples.count==2 && samples.allSatisfy{$0.source.count==n},"Inspect Transition gives each \(model) sample \(n) source values: \(samples.map(\.source))")
        // The handoff check compares every pixel of the crop with a sample, so every pixel is pinned for it.
        sampled.points=(0..<8).map{ProofPoint(x:$0%4,y:$0/4)}
        let folder=root.appendingPathComponent("External \(model) print job")
        try verifyDeviceHandoff(sampled,source:url,printer:printer,to:folder)
        try checkProof(try OpenWork.stream(folder.appendingPathComponent("Source/"+url.lastPathComponent)).digest==sampled.imageDigest,"the \(model) handoff copies the original under Source/ byte for byte")
    }
    // A crop is drawn upright in the original's own channels, for CMYK as for RGB.
    let turnedCMYK=root.appendingPathComponent("Rotated CMYK.tif")
    try writeProofFixture(turnedCMYK,orientation:6,spaceName:CGColorSpace.genericCMYK,pixels:cmykValues)
    for url in [turnedCMYK,rotated] {
        let tagged=try OriginalProofImage(url),read=try tagged.values(tagged.full),crop=try ProofPixels(url,crop:tagged.full)
        let n=tagged.channels,stride=n==3 ? 4:n
        try checkProof(crop.width==2 && crop.height==4,"the cropped preview of \(url.lastPathComponent) is 2 × 4, not \(crop.width) × \(crop.height)")
        try checkProof((0..<8).allSatisfy{p in (0..<n).allSatisfy{abs(Double(crop.bytes[p*stride+$0])-Double(read[p*n+$0])*255)<=1}},"each upright pixel of the cropped preview of \(url.lastPathComponent) is within 1 of the original: \(crop.bytes)")
        var selected=ProofPair(image:pair.image,imageDigest:try OpenWork.stream(url).digest,sourceTag:tagged.sourceName,sourceProfileDigest:tagged.profileDigest,crop:ProofCrop(x:0,y:1,width:2,height:2),a:pair.a,b:pair.b,compensation:pair.compensation,simulatePaper:true)
        selected.presentation.swapped=true
        selected.points=[ProofPoint(x:0,y:1),ProofPoint(x:1,y:1),ProofPoint(x:0,y:2),ProofPoint(x:1,y:2)]
        try verifyDeviceHandoff(selected,source:url,printer:printer,to:root.appendingPathComponent("Upright "+url.lastPathComponent))
    }
    try verifyTransitionEvidence()
    try verifyProofMarks()
    func at(_ x:Int,_ y:Int)->ProofPoint {ProofPoint(x:x,y:y)}
    var marked=pair;marked.crop=original.full;marked.points=[at(0,0)]
    marked.marks=[ProofMark(kind:.line,from:at(0,1),to:at(3,1),count:4),ProofMark(kind:.line,from:at(0,0),to:at(3,1),count:2)]
    try checkProof(try TransitionAnalysis(source:original,pair:marked,profiles:[pr,pr]).samples.map(\.point)==[at(0,0),at(0,1),at(1,1),at(2,1),at(3,1)],"Inspect Transition reads a pin and then each marked pixel once")
    marked.points=[];marked.marks=[ProofMark(kind:.area,from:at(0,0),to:at(3,1),count:2)]
    try checkProof(try TransitionAnalysis(source:original,pair:marked,profiles:[pr,pr]).samples.map(\.point)==[at(1,0),at(3,0),at(1,1),at(3,1)],"one area alone gives Inspect Transition its samples")
    // Pins and marks are listed by one rule, once for each pixel: on an image of one color, every pixel prints
    // as one recipe, and each pinned or marked pixel is still listed.
    let plain=root.appendingPathComponent("One color.tif");try writeProofFixture(plain,pixels:(0..<8).flatMap{_ in [30000,20000,10000] as [UInt16]})
    marked.points=[at(0,0),at(1,0)];marked.marks=[ProofMark(kind:.line,from:at(0,1),to:at(3,1),count:4)]
    let flat=try TransitionAnalysis(source:OriginalProofImage(plain),pair:marked,profiles:[pr,pr]).samples
    try checkProof(flat.map(\.point)==[at(0,0),at(1,0),at(0,1),at(1,1),at(2,1),at(3,1)] && Set(flat.map(\.recipes)).count==1,"a marked pixel is listed once, as a pinned one is, though every one prints as the same recipe: \(flat.map(\.point))")
    // Remove last sample takes out the last one listed, whatever made it: here a line's last place, then a pin.
    let before=owner.work.record.proofPair
    func undo()throws->NSButton {
        owner.inspectTransition()
        guard let content=owner.window.attachedSheet?.contentView,let button=descendants(content,NSButton.self).first(where:{$0.title=="Remove last sample"}),
              !descendants(content,NSButton.self).contains(where:{$0.title=="Remove last pixel"}) else{throw WorkError("Proof verification failed · Inspect Transition offers Remove last sample")}
        let scrolled=descendants(content,NSButton.self).filter{$0.enclosingScrollView != nil}.map(\.title)
        try checkProof(scrolled.isEmpty && Set(["Add pixel","Remove last sample","Choose measurements…","Inspect side B","Done"]).isSubset(of:Set(descendants(content,NSButton.self).map(\.title))),"Inspect Transition keeps every command out of the part that scrolls: \(scrolled)")
        return button
    }
    func rows()->Int {owner.window.attachedSheet?.contentView.flatMap{descendants($0,WorkGrid.self).first}?.rows.count ?? -1}
    marked.points=[at(0,0)];marked.marks=[ProofMark(kind:.line,from:at(0,1),to:at(3,1),count:4)]
    owner.work.record.proofPair=marked
    var followed=0;let follow=owner.changed;owner.changed={followed+=1}
    var remove=try undo()
    try checkProof(remove.isEnabled && rows()==5,"a pin and a line of four give five samples to remove from: \(rows())")
    guard let samplesGrid=owner.window.attachedSheet?.contentView.flatMap({descendants($0,WorkGrid.self).first}) else{throw WorkError("Proof verification failed · Inspect Transition shows its samples table")}
    let unsorted=samplesGrid.table.tableColumns.filter{$0.sortDescriptorPrototype != nil}.map(\.title)
    try checkProof(unsorted.isEmpty,"no Inspect Transition column sorts the rows out of sample order: \(unsorted)")
    func chip(_ column:Int)throws->NSView {
        let slot=samplesGrid.table.column(withIdentifier:.init("swatch-"+String(column)))
        guard slot>=0 else{throw WorkError("Proof verification failed · Inspect Transition has a swatch for column \(column)")}
        guard let cell=samplesGrid.table.view(atColumn:slot,row:0,makeIfNecessary:true) as? SwatchCell else{throw WorkError("Proof verification failed · Inspect Transition's swatch for column \(column) draws a swatch cell")}
        return cell.chip
    }
    try checkProof(!(try chip(2)).isHidden,"row 0 shows a swatch beside Predicted Lab")
    try checkProof(!(try chip(8)).isHidden,"row 0 shows a swatch beside the source values, from their Lab")
    try checkProof(samplesGrid.rows[0][3]=="—","row 0 has no independent measured Lab without measurements, not \(samplesGrid.rows[0][3])")
    try checkProof((try chip(3)).isHidden,"row 0's measured Lab swatch stays empty while its cell is —")
    remove.performClick(nil)
    try checkProof(owner.work.record.proofPair?.marks?[0].points==[at(0,1),at(1,1),at(2,1)] && owner.work.record.proofPair?.points==[at(0,0)] && rows()==4 && followed==1,"Remove last sample takes a line's last place, leaves the pin, and tells the page: \(rows())")
    owner.work.record.proofPair?.marks=nil
    if let panel=owner.window.attachedSheet {owner.window.endSheet(panel)}
    remove=try undo();remove.performClick(nil)
    try checkProof(owner.work.record.proofPair?.points.isEmpty==true && rows()==0 && owner.window.attachedSheet?.contentView.flatMap{descendants($0,NSButton.self).first{$0.title=="Remove last sample"}}?.isEnabled==false,"with one pin left it removes the pin, and then has nothing to remove")
    if let panel=owner.window.attachedSheet {owner.window.endSheet(panel)}
    owner.changed=follow;owner.work.record.proofPair=before
    // A chart from marks, end to end: the marked pixels' printer recipes become a diagnostic strip whose TI2 holds each of them.
    marked.points=[];marked.marks=[ProofMark(kind:.line,from:at(0,1),to:at(3,1),count:4),ProofMark(kind:.area,from:at(0,0),to:at(3,1),count:2)]
    let chosen=try TransitionAnalysis(source:original,pair:marked,profiles:[pr,pr]).samples.map{$0.recipes[0]}
    let stripFlags=["-i3p","-T45","-M6"],stripEncoding=TargetEncoding(flags:stripFlags)
    let strip=try SupplementalTarget.local(selected:chosen,neighbors:ProofNeighborhood.neighbors(of:chosen),training:false,fitControls:[],encoding:stripEncoding,profileSHA256:pr.digest,fitSHA256:nil)
    let stripFolder=root.appendingPathComponent("Strip from marks"),count=strip.patches.count
    let stripPreset=TargetPreset(fields:["dpi":"45"],menus:["instrument":0,"format":0],rulerSpan:0,manualSpan:0,calibration:nil,plannerTotal:count,validation:0,repeats:0,boundary:0)
    try TargetExport(printCondition:["printerModel":"Test printer"],preset:stripPreset,total:count,capacity:count,pages:1,width:210,fullLength:297,finalLength:297,scanSpan:297,across:false,argyll:false,flags:stripFlags,supplemental:strip).write(to:stripFolder)
    guard let design=try ChartAssets.designs(in:stripFolder,project:UUID(),index:0).first,let chart=try WorkTable.read(design.url,indexOnly:true).first,let columns=chart.indices(rgbFields) else{throw WorkError("Proof verification failed · the strip made from marks has a chart")}
    let printed=Set(chart.rows.compactMap{chart.values($0,columns).map{stripEncoding.key($0.map{$0/100})}})
    try checkProof(chosen.count>=4 && strip.purpose == .diagnostic && chart.rows.count==count && chosen.allSatisfy{printed.contains(stripEncoding.key($0))} && strip.patches.filter{$0.role=="control"}.count==Set(chosen.map(stripEncoding.key)).count,
                   "a diagnostic strip designed from marks alone prints every marked recipe, each once more as a control: \(chosen.count) recipes, \(count) patches, \(chart.rows.count) rows")
    let recipe:[Float]=[0.4,0.5,0.6],known=try pr.predict(recipe,absolute:true)[0]
    let wanted=[WantedColor(name:"In",lab:known),WantedColor(name:"Out",lab:Lab(l:50,a:120,b:-120))]
    let through=try WantedChart.rows(wanted,profile:printer)
    try checkProof(through.map(\.color)==wanted,"wanted colors retain their order")
    try verifyWantedRecipes(through,printer:printer)
    let predicted=try pr.predict(through.flatMap(\.rgb).map(Float.init),absolute:true)
    try checkProof(through.map(\.printable)==predicted && through.allSatisfy{$0.difference==workDE00($0.color.lab,$0.printable)},"the predicted Lab and ΔE00 use the lookup's actual printer values")
    try checkProof((try? WantedChart.rows([WantedColor(name:"In",lab:known)],profile:source))==nil,"a file that is not a profile gives no chart")
    // A file value through this profile. The color one file value prints as is found again as a value that prints
    // within a small difference of it; the nearest printable color to one beyond the gamut is found as near as
    // an independent, finer grid of file values finds it, or nearer; and the intent changes what a value prints as.
    let file=try FilePrint(space:CGColorSpace.sRGB,printer:pr,intent:.relative,bpc:true),start=[0.3,0.6,0.4]
    let reached=try file.printed([start])[0],edge=through[1].printable
    let sought=try file.nearest(to:[reached,edge])
    let finer=try file.printed((0..<2197).map{i in [i%13,i/13%13,i/169].map{(Double($0)+0.37)/13}}).map{$0.distance(edge)}.min()!
    try checkProof(sought.count==2 && sought[0].printed.distance(reached)<0.3 && sought[0].printed==(try file.printed([sought[0].rgb])[0]) && sought[1].printed.distance(edge)<=finer+0.05
                   && sought.allSatisfy{$0.rgb.count==3 && $0.rgb.allSatisfy((0...1).contains)},
                   "the file value found for a color prints nearest it: \(sought[0].printed.distance(reached)) from a color a file value prints, \(sought[1].printed.distance(edge)) from the gamut's edge against \(finer) on a finer grid")
    let vivid=[[1.0,0.0,0.0]],other=try FilePrint(space:CGColorSpace.sRGB,printer:pr,intent:.perceptual,bpc:true).printed(vivid)[0]
    try checkProof(workDE00(try file.printed(vivid)[0],other)>0.5 && workDE00(try FilePrint(space:CGColorSpace.adobeRGB1998,printer:pr,intent:.relative,bpc:true).printed([start])[0],reached)>1,
                   "the rendering intent and the working space each change what a file value prints as")
    var external=pair;external.printPath = .managed;external.printCMM=nil;external.printBPC=nil
    try checkProof(!external.observedRecovery,"unconfirmed external CMM and BPC keep the physical comparison open")
    external.printCMM="Fixture external CMM";external.printBPC=external.compensation
    try checkProof(external.observedRecovery,"explicitly matched external settings are recorded")
    try verifyTaggedImageChanges(owner,source:source,rotated:rotated,gray:gray,invalid:handoff.appendingPathComponent("Device A.tif"),printer:printer,output:folder)
    owner.work.urls[image.id]=rotated
    try checkProof((try? owner.verifyProofInputs(pair))==nil,"a changed loose image cannot reuse saved observations")
    owner.work.urls[image.id]=source;owner.work.urls[profile.id]=source
    try checkProof((try? owner.verifyProofInputs(pair))==nil,"a cached printer profile cannot mask changed ICC bytes")
    print("Verified matched intent pixels, saved proof crop and observation, 16-bit RGB handoff, oriented source samples, and exact-recipe coverage and repeat variation.")
}

private func verifyTaggedImageChanges(_ owner:WorkInspector,source:URL,rotated:URL,gray:URL,invalid:URL,printer:URL,output:URL)throws {
    let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
    let before=try encoder.encode(owner.work.record),urls=owner.work.urls
    try owner.setProofImage(source)
    try checkProof(try encoder.encode(owner.work.record)==before && owner.work.urls==urls,"choosing the same artwork preserves the crop, samples, observations and files")
    try checkProof((try? owner.setProofImage(invalid))==nil,"the untagged device TIFF is rejected as artwork")
    try checkProof(try encoder.encode(owner.work.record)==before && owner.work.urls==urls,"a rejected image leaves the complete proof and its files intact")

    guard let previous=owner.work.record.proofPair else{throw WorkError("Missing intent pair before replacing the artwork.")}
    try owner.setProofImage(rotated)
    guard let replacement=owner.work.record.proofPair else{throw WorkError("Replacing the artwork dropped the intent comparison.")}
    let upright=try OriginalProofImage(rotated)
    try checkProof(replacement.image != previous.image && replacement.image==owner.work.record.image && replacement.crop==upright.full && replacement.sourceProfileDigest==upright.profileDigest && replacement.sourceProfileDigest != previous.sourceProfileDigest,"replacement uses the upright Display P3 image and its embedded ICC in place of sRGB")
    try checkProof(replacement.a.file==previous.a.file && replacement.b.file==previous.b.file && replacement.presentation.swapped==previous.presentation.swapped,"replacing artwork preserves the selected printer and side positions")
    try checkProof(replacement.points.isEmpty && replacement.a.printID.isEmpty && replacement.b.printID.isEmpty && replacement.observation.isEmpty,"the new image starts with its own samples and observations")

    let page=try ProofPageFixture(owner)
    for (letter,segment) in [("A",0),("B",1)] {
        let intent=try page.control(NSSegmentedControl.self,"Rendering intent for "+letter)
        intent.selectedSegment=segment;_=intent.sendAction(intent.action,to:intent.target)
    }
    for letter in ["A","B"] {
        let compensation=try page.control(NSButton.self,"Black-point compensation for "+letter);if compensation.state == .off {compensation.performClick(nil)}
        let paper=try page.control(NSButton.self,"Simulate paper for "+letter);if paper.state == .on {paper.performClick(nil)}
    }
    try checkProof(try page.menuItem("Proof artwork","Choose Image…").isEnabled,"the proof artwork menu offers a choice of image")
    page.browser.openArtwork(gray,in:page.window)
    guard let progress=page.window.attachedSheet,let body=progress.contentView else{throw WorkError("Opening proof artwork omitted its progress sheet.")}
    try checkProof(descendants(body,NSProgressIndicator.self).contains{!$0.isHiddenOrHasHiddenAncestor} && descendants(body,NSTextField.self).contains{$0.stringValue.contains(gray.lastPathComponent)},"the progress sheet names the artwork while the tagged pixels are read")
    let artworkDeadline=Date().addingTimeInterval(8)
    while page.window.attachedSheet === progress,Date()<artworkDeadline {RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
    try checkProof(page.window.attachedSheet==nil,"the artwork progress sheet closed after the pixels were read")
    page.browser.pin(at:NSPoint(x:0.6,y:0.75))
    try checkProof(page.browser.pins==[ProofPoint(x:2,y:1)],"the gray image is pinned at (2,1): \(page.browser.pins)")
    let grayKeeper=try page.browser.keeper()
    guard let grayPair=grayKeeper.work.record.proofPair else{throw WorkError("Proof verification failed · the gray image makes a proof pair")}
    page.browser.openArtwork(invalid,in:page.window)
    let loading=page.window.attachedSheet,errorDeadline=Date().addingTimeInterval(8)
    while (page.window.attachedSheet==nil || page.window.attachedSheet===loading),Date()<errorDeadline {RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
    guard let failure=page.window.attachedSheet,failure !== loading else{throw WorkError("An invalid proof image did not replace progress with an error.")}
    try checkProof(page.browser.pins==grayPair.points,"an unreadable proof image preserves the existing proof and its pin")
    page.window.endSheet(failure)
    try checkProof(grayPair.sourceTag==(try OriginalProofImage(gray)).sourceName,"the gray pair names the gray image's profile, not \(grayPair.sourceTag)")
    try checkProof(grayPair.crop==ProofCrop(x:0,y:0,width:4,height:2),"the gray pair's crop is 0,0,4,2, not \(grayPair.crop)")
    try checkProof(grayPair.points==[ProofPoint(x:2,y:1)],"the gray pair records the pin at (2,1): \(grayPair.points)")
    grayKeeper.inspectTransition()
    guard let graySheet=grayKeeper.window.attachedSheet,let grayGrid=graySheet.contentView.flatMap({descendants($0,WorkGrid.self).first}) else{throw WorkError("Proof verification failed · Inspect Transition opens for the gray image")}
    let grayColumns=grayGrid.table.tableColumns.map(\.title),grayCell=grayGrid.rows.first.map{$0.count>8 ? $0[8]:""}
    let graySlot=grayGrid.table.column(withIdentifier:.init("swatch-8"))
    let graySwatch=graySlot<0 ? nil:grayGrid.table.view(atColumn:graySlot,row:0,makeIfNecessary:true) as? SwatchCell
    grayKeeper.window.endSheet(graySheet)
    try checkProof(grayColumns.contains("Source gray"),"Inspect Transition heads the gray image's values Source gray: \(grayColumns)")
    try checkProof(!grayColumns.contains("Source RGB"),"Inspect Transition has no Source RGB column for a gray image: \(grayColumns)")
    try checkProof(graySlot>=0,"Inspect Transition has a swatch beside Source gray")
    try checkProof(graySwatch?.chip.isHidden==false,"the gray pin's source swatch shows the color its profile gives it")
    try checkProof(grayCell==String(format:"%.6f",52000.0/65535),"the gray pin's source value is 52000/65535, not \(grayCell ?? "no row")")
    try verifyPaintedProofs(page.images.compactMap(\.image),pair:grayPair,pixels:ProofPixels(gray),profile:WorkICC(printer),screen:page.browser.screenSpace)
    try page.browser.setProofImage(source)
    guard let adjusted=try page.browser.keeper().work.record.proofPair else{throw WorkError("The adjusted proof lost its intent pair.")}
    let saved=source.deletingLastPathComponent().appendingPathComponent("Saved over artwork.tif")
    try? FileManager.default.removeItem(at:saved);try FileManager.default.copyItem(at:source,to:saved)
    func saveOver(hours:Double,pixels:[UInt16]?=nil)throws {
        if let pixels {try writeProofFixture(saved,orientation:6,spaceName:CGColorSpace.displayP3,pixels:pixels)} else {try writeProofFixture(saved,orientation:6,spaceName:CGColorSpace.displayP3)}
        try FileManager.default.setAttributes([.modificationDate:Date().addingTimeInterval(hours*3600)],ofItemAtPath:saved.path)
    }
    func line()->String {descendants(page.browser.view,NSTextField.self).map(\.stringValue).first{$0.contains("changed on disk")} ?? ""}
    try page.browser.setProofImage(saved);page.browser.pin(at:NSPoint(x:0.9,y:0.75))
    try checkProof(page.browser.pins==[ProofPoint(x:3,y:1)],"a pin in the chosen copy lands at (3,1)")
    try saveOver(hours:1)
    guard let reread=try page.browser.keeper().work.record.proofPair else{throw WorkError("The image saved over lost its intent pair.")}
    try checkProof(reread.crop==ProofCrop(x:0,y:0,width:2,height:4),"a command after the image is saved over at 2 × 4 records its whole crop 0,0,2,4, not the old 0,0,4,2")
    try checkProof(reread.points.isEmpty,"the image saved over at another size records no pins")
    try checkProof(page.browser.pins.isEmpty,"the image saved over at another size clears the page's pins")
    try checkProof(page.images.count==2,"the image saved over still shows two panes")
    try checkProof(page.images.allSatisfy{$0.image?.size==NSSize(width:2,height:4)},"each pane shows the image saved over at 2 × 4")
    try checkProof(line().contains("Its size changed, so the crop, pins and marks were cleared."),"the result line says the size change cleared the crop, pins and marks")
    guard let shownBefore=page.browser.proofFigures()?.original else{throw WorkError("The image saved over has no figures.")}
    let heldKeeper=try page.browser.keeper()
    heldKeeper.work.record.proofPair?.a.printID="Matte sheet A";heldKeeper.work.record.proofPair?.b.printID="Matte sheet B"
    heldKeeper.work.record.proofPair?.viewingLight="D50 booth";heldKeeper.work.record.proofPair?.observation="Shadow steps on sheet B"
    try checkProof(page.browser.recorded?.a.printID=="Matte sheet A","the original pair shows its recorded sheets")
    let retained=saved.deletingLastPathComponent().appendingPathComponent("Recorded artwork pair.lightpresswork")
    try heldKeeper.work.selection([],includeComparison:true).keep(to:retained,staging:saved.deletingLastPathComponent().appendingPathComponent(".recorded-artwork"),progress:Progress())
    let heldAttributes=try FileManager.default.attributesOfItem(atPath:saved.path)
    try saveOver(hours:2,pixels:(0..<24).map{UInt16($0*2700)})
    if let date=heldAttributes[.modificationDate] {try FileManager.default.setAttributes([.modificationDate:date],ofItemAtPath:saved.path)}
    let replacedAttributes=try FileManager.default.attributesOfItem(atPath:saved.path)
    try checkProof(heldAttributes[.size] as? NSNumber == replacedAttributes[.size] as? NSNumber,"same-size artwork fixture")
    NotificationCenter.default.post(name:NSApplication.didBecomeActiveNotification,object:NSApp)
    let deadline=Date().addingTimeInterval(5)
    while page.browser.proofFigures()?.original==shownBefore && Date()<deadline {RunLoop.current.run(until:Date().addingTimeInterval(0.02))}
    try checkProof(page.browser.proofFigures()?.original != shownBefore,"returning to the app reads the image saved over again at the same size")
    try checkProof(!line().isEmpty,"returning to the app says the image changed on disk")
    try checkProof(page.browser.recorded==nil,"new pixels must never show the prior physical record")
    let refreshed=try page.browser.keeper().work.record.proofPair
    try checkProof(refreshed?.a.printID=="" && refreshed?.b.printID=="" && refreshed?.viewingLight=="" && refreshed?.observation=="","new artwork clears both IDs, viewing light and observation")
    let archived=try OpenWork.package(retained)
    try checkProof(archived.record.proofPair?.a.printID=="Matte sheet A" && archived.record.proofPair?.observation=="Shadow steps on sheet B","the saved pair still owns its original print evidence")
    try checkProof(!line().contains("Its size changed"),"an image saved over at the same size keeps its crop and pins")
    try page.browser.setProofImage(source);_=try page.browser.keeper()
    page.close()
    try checkProof(adjusted.a.intent == .relative && adjusted.b.intent == .perceptual && adjusted.compensation && !adjusted.simulatePaper && adjusted.options(forSide:1)==adjusted.aOptions,"new artwork keeps both operator-selected intents and shared settings")
    try checkProof(owner.work.record.perceptual,"changing paired intents preserves the original shared Perceptual intent")

    let gradient=source.deletingLastPathComponent().appendingPathComponent("Tagged color ramps.tif")
    try ProofPixels.reference(at:gradient)
    var fresh=try OpenWork.open([printer])
    fresh.record.a=fresh.record.files.first?.id;fresh.record.name=owner.work.record.name;fresh.record.mode="Proof"
    let preview=try WorkInspector(work:fresh,library:owner.library,projects:{[]},didKeep:{_,_,_ in})
    try preview.configureProofPair(sameProfile:true,imageURL:gradient)
    guard let shown=preview.work.record.proofPair,let artwork=preview.file(shown.image) else{throw WorkError("The explicit image did not open in the proof pair.")}
    try checkProof(try preview.work.url(artwork)==gradient && preview.work.record.files.count==2 && shown.a.file==shown.b.file && shown.a.intent == .perceptual && shown.b.intent == .perceptual,"the chosen image opens directly with one printer ICC and matching intents")
    defer{preview.window.close()}
    let shownPage=try ProofPageFixture(preview)
    try captureWindow(shownPage.window,to:output.appendingPathComponent("Tagged image intent comparison.png"))
    shownPage.close()
    try verifyProofNavigation(preview,output:output)
    try verifyIndependentProofSettings(preview,artwork:gradient,printer:printer,output:output)
    print("Verified tagged artwork selection, image replacement and intent labels.")
}

private func verifyIndependentProofSettings(_ owner:WorkInspector,artwork:URL,printer:URL,output:URL)throws {
    guard var initial=owner.work.record.proofPair else{throw WorkError("Missing intent pair for the BPC comparison.")}
    let profile=try WorkICC(printer),root=artwork.deletingLastPathComponent()
    try checkProof(initial.bOptions==nil,"an intent comparison starts with one shared set of proof settings")
    initial.crop=ProofCrop(x:4,y:2,width:initial.crop.width-8,height:initial.crop.height-4)
    initial.points=[ProofPoint(x:initial.crop.x,y:initial.crop.y)]
    var differing=initial
    differing.a.intent = .relative;differing.b.intent = .relative;differing.compensation=true
    differing.bOptions=ProofOptions(compensation:false,simulatePaper:initial.simulatePaper)
    owner.work.record.proofPair=differing
    let page=try ProofPageFixture(owner);defer{page.close()}
    guard let bpcPair=owner.work.record.proofPair else{throw WorkError("The proof lost its pair.")}
    let on=ProofOptions(compensation:true,simulatePaper:initial.simulatePaper),off=ProofOptions(compensation:false,simulatePaper:initial.simulatePaper)
    try checkProof(bpcPair.image==initial.image && bpcPair.crop==initial.crop && bpcPair.points==initial.points && bpcPair.a.file==initial.a.file && bpcPair.b.file==initial.a.file,"the pair keeps the tagged crop, samples and ICC")
    try checkProof(bpcPair.a.intent == .relative && bpcPair.b.intent == .relative && bpcPair.aOptions==on && bpcPair.bOptions==off,"only BPC differs between the sides")
    let pixels=try ProofPixels(artwork,crop:bpcPair.crop)
    /// The panes' pictures against the record as it stands once the page's settings are put into it.
    @discardableResult func checkPictures(_ shown:ProofPageFixture)throws->ProofPair {
        guard let pair=try shown.browser.keeper().work.record.proofPair else{throw WorkError("Missing pair on the proof canvas.")}
        try verifyPaintedProofs(shown.images.compactMap(\.image),pair:pair,pixels:pixels,profile:profile,screen:shown.browser.screenSpace)
        return pair
    }
    func box(_ name:String)throws->NSButton {try page.control(NSButton.self,name)}
    func click(_ name:String)throws {try box(name).performClick(nil);page.window.layoutIfNeeded()}
    try checkPictures(page)
    try checkProof(try box("Black-point compensation for A").state == .on && box("Black-point compensation for B").state == .off && box("Simulate paper for A").state==box("Simulate paper for B").state,"the side controls show the one differing setting")
    try captureWindow(page.window,to:output.appendingPathComponent("Black-point compensation comparison.png"))
    try verifyBPCPrintRecord(owner,page:page,pair:bpcPair,artwork:artwork,printer:printer,root:root)

    try click("Black-point compensation for A");try click("Simulate paper for A")
    let aChanged=ProofOptions(compensation:false,simulatePaper:!on.simulatePaper)
    var now=try checkPictures(page)
    try checkProof(now.aOptions==aChanged && now.bOptions==off,"A's checkboxes edit only A")
    guard let paperOnly=page.browser.proofFigures() else{throw WorkError("The proofs have no paper-relative comparison.")}
    try checkProof(paperOnly.mean==0 && paperOnly.largest==0,"paper simulation alone preserves the paper-relative color difference")
    try click("Black-point compensation for A");try click("Simulate paper for A")
    try click("Black-point compensation for B")
    now=try checkPictures(page)
    try checkProof(now.aOptions==on && now.bOptions==on,"B's compensation control edits B independently")
    try click("Black-point compensation for B");try click("Simulate paper for B")
    let independent=ProofOptions(compensation:false,simulatePaper:!off.simulatePaper)
    now=try checkPictures(page)
    try checkProof(now.aOptions==on && now.bOptions==independent,"paper simulation can change on B while A keeps its setting")
    try page.press("Swap A and B")
    now=try checkPictures(page)
    try checkProof(now.aOptions==independent && now.bOptions==on,"swapping the panes exchanges their settings in the record")
    let package=root.appendingPathComponent("Independent BPC.lightpresswork")
    try owner.work.selection([],includeComparison:true).keep(to:package,staging:root.appendingPathComponent(".bpc-copy"),progress:Progress())
    let reopened=try OpenWork.package(package)
    guard let saved=reopened.record.proofPair else{throw WorkError("Library lost the independent proof settings.")}
    try checkProof(saved.aOptions==independent && saved.bOptions==on && saved.crop==bpcPair.crop,"saved proof reopens with both option sets as the panes had them")
    let restored=try WorkInspector(work:reopened,library:owner.library,projects:{[]},didKeep:{_,_,_ in})
    defer{restored.window.close()}
    let restoredPage=try ProofPageFixture(restored);defer{restoredPage.close()}
    try checkPictures(restoredPage)
    try checkProof(try restoredPage.control(NSButton.self,"Black-point compensation for A").state == .off && restoredPage.control(NSButton.self,"Black-point compensation for B").state == .on,"reopened proof controls show each pane's own settings")
    print("Verified per-side BPC and paper controls, reopened pixels, matched recipes and print attribution.")
}

private func verifyBPCPrintRecord(_ owner:WorkInspector,page:ProofPageFixture,pair:ProofPair,artwork:URL,printer:URL,root:URL)throws {
    owner.window.makeKeyAndOrderFront(nil)
    try runProofCommand("Record Printed Results…",on:page)
    guard let sheet=owner.window.attachedSheet,let view=sheet.contentView,
          let observation=descendants(view,NSTextField.self).first(where:{$0.accessibilityLabel()=="Print observation"}),
          let cancel=descendants(view,NSButton.self).first(where:{$0.title=="Cancel"})
    else{throw WorkError("Missing native physical comparison sheet.")}
    let actual=descendants(view,NSPopUpButton.self).compactMap{$0.accessibilityLabel()}
    try checkProof(actual.contains("External BPC for A") && actual.contains("External BPC for B") && observation.isEditable,"the sheet requests actual BPC per print and disables an intent-only conclusion")
    try checkProof(descendants(view,NSTextField.self).contains{$0.stringValue=="Shared printer / media preset"},"a one-profile pair's print record offers one shared printer / media preset")
    cancel.performClick(nil)

    var job=pair
    job.crop=ProofCrop(x:pair.crop.x,y:pair.crop.y,width:16,height:1)
    job.points=(0..<job.crop.width).map{ProofPoint(x:job.crop.x+$0,y:job.crop.y)}
    job.printPath = .managed;job.printCMM="Fixture CMM";job.printBPC=false;job.printBPCForB=true
    let folder=root.appendingPathComponent("BPC handoff")
    try verifyDeviceHandoff(job,source:artwork,printer:printer,to:folder)
    struct Receipt:Decodable {let pair:ProofPair}
    let receipt=try JSONDecoder().decode(Receipt.self,from:Data(contentsOf:folder.appendingPathComponent("Proof pair.json"))).pair
    let text=try String(contentsOf:folder.appendingPathComponent("Print instructions.txt"),encoding:.utf8)
    try checkProof(receipt.aOptions==job.aOptions && receipt.bOptions==job.bOptions && receipt.recordedPrintBPC(forSide:0)==false && receipt.recordedPrintBPC(forSide:1)==true,"handoff JSON distinguishes each planned BPC from its recorded physical setting")
    for line in ["A · Profile A.icc · Relative colorimetric · BPC on","B · Profile B.icc · Relative colorimetric · BPC off","A recorded print BPC: off","B recorded print BPC: on","Paper simulation for the screen previews only · A on · B on"]{
        try checkProof(text.contains(line),"handoff instructions include "+line)
    }
    let sameMedia="physical media, direction, quality and CMM for both prints"
    try checkProof(text.contains(sameMedia),"a one-profile handoff asks for one physical media, direction, quality and CMM")
    let display=URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/sRGB Profile.icc")
    var mixedClass=job;mixedClass.b=ProofSide(file:job.b.file,digest:try WorkICC(display).digest,intent:job.b.intent)
    let refused=folder.deletingLastPathComponent().appendingPathComponent("Display profile handoff")
    try checkProof((try? ProofHandoff(pair:mixedClass,image:artwork,profiles:[printer,display]).write(to:refused))==nil && !FileManager.default.fileExists(atPath:refused.path),"a display profile cannot publish a printer handoff, including one side of a pair")
    let generic=URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/Generic CMYK Profile.icc")
    var twoProfiles=job;twoProfiles.b=ProofSide(file:job.b.file,digest:try WorkICC(generic).digest,intent:job.b.intent,printID:job.b.printID)
    twoProfiles.printPreset="Coated A";twoProfiles.printPresetForB="Matte B"
    try checkProof(twoProfiles.mirrored.printPreset=="Matte B" && twoProfiles.mirrored.printPresetForB=="Coated A","mirroring preserves the physical preset of each print")
    let twoFolder=root.appendingPathComponent("Two-profile handoff")
    try ProofHandoff(pair:twoProfiles,image:artwork,profiles:[printer,generic]).write(to:twoFolder)
    let twoText=try String(contentsOf:twoFolder.appendingPathComponent("Print instructions.txt"),encoding:.utf8)
    try checkProof(twoText.contains("its profile was made for"),"a two-profile handoff prints each side on the media its profile was made for")
    try checkProof(!twoText.contains(sameMedia),"a two-profile handoff no longer asks for one physical media for both prints")
    let kept=owner.work.record.proofPair
    owner.work.record.proofPair=twoProfiles
    defer{owner.work.record.proofPair=kept}
    owner.editPhysicalProof()
    guard let twoSheet=owner.window.attachedSheet,let twoView=twoSheet.contentView,
          let twoCancel=descendants(twoView,NSButton.self).first(where:{$0.title=="Cancel"})
    else{throw WorkError("Missing print record sheet for a two-profile pair.")}
    let twoLabels=descendants(twoView,NSTextField.self).map(\.stringValue)
    try checkProof(["A · printer / media preset","B · printer / media preset","Coated A","Matte B"].allSatisfy(twoLabels.contains),"a two-profile print record reopens each side’s actual preset")
    try checkProof(!twoLabels.contains("Shared printer / media preset"),"a two-profile pair's print record does not offer a shared printer / media preset")
    try checkProof(twoLabels.contains("Record the two prints"),"a two-profile pair's print record is titled Record the two prints")
    twoCancel.performClick(nil)
    var screenOnly=job;screenOnly.bOptions?.simulatePaper.toggle()
    let alternate=root.appendingPathComponent("Paper simulation handoff")
    try verifyDeviceHandoff(screenOnly,source:artwork,printer:printer,to:alternate)
    for name in ["Device A.tif","Device B.tif"]{
        try checkProof(try Data(contentsOf:folder.appendingPathComponent(name))==Data(contentsOf:alternate.appendingPathComponent(name)),"paper simulation changes the preview and preserves "+name)
    }
    var old=try JSONSerialization.jsonObject(with:JSONEncoder().encode(job)) as! [String:Any]
    old.removeValue(forKey:"bOptions");old.removeValue(forKey:"printBPCForB")
    let legacy=try JSONDecoder().decode(ProofPair.self,from:JSONSerialization.data(withJSONObject:old))
    try checkProof(legacy.bOptions==nil && legacy.options(forSide:1)==legacy.aOptions && legacy.recordedPrintBPC(forSide:1)==legacy.printBPC,"old pair records reopen with shared preview and actual print settings")

    var mixed=job;mixed.a.intent = .perceptual
    mixed.printBPC=true;mixed.printBPCForB=false;mixed.relativePreserved=true
    mixed.a.printID="Fixture A";mixed.b.printID="Fixture B";mixed.printPreset="Fixture preset";mixed.viewingLight="Fixture D50";mixed.observation="Fixture print difference"
    try checkProof(!mixed.observedRecovery,"different BPC settings cannot isolate rendering intent even with two fully identified physical prints")
    mixed.bOptions=ProofOptions(compensation:true,simulatePaper:false);mixed.printBPCForB=true
    try checkProof(mixed.observedRecovery,"equal BPC restores the intent-only physical comparison even with different paper simulations")
}

private func verifyTransitionEvidence()throws {
    let a=[1.0,0,0],b=[0.9,0,0],prediction=Lab(l:50,a:60,b:40)
    let samples=[a,b].enumerated().map{i,rgb in TransitionSample(point:ProofPoint(x:i,y:0),source:rgb.map(Float.init),artwork:Lab(l:50,a:Double(i*12+48),b:40),recipes:[rgb,rgb],predictions:[prediction,prediction])}
    let first=TransitionSupport(rgb:a,lab:prediction,fresh:true,controlVariation:nil,impression:"D1")
    var repeated=TransitionSupport(rgb:a,lab:Lab(l:51,a:60,b:40),fresh:true,controlVariation:nil,impression:"D1")
    let sameSpot=TransitionEvidence(samples,side:0,support:[first,repeated])
    try checkProof(sameSpot.summary.hasPrefix("1 of 2") && sameSpot.rows[0][5]=="—" && sameSpot.rows[1][4]=="—","independent coverage, unmeasured recipes and duplicate impression IDs")
    repeated.impression="D2"
    let separate=TransitionEvidence(samples,side:0,support:[first,repeated])
    let delta=String(format:"%.3f",workDE00(first.lab,repeated.lab))
    try checkProof(separate.rows[0][4]=="0.000–"+delta && separate.rows[0][5]==delta && separate.rows[1][6] != "0.000" && separate.rows[1][7]=="0.000","prediction error, repeat variation and neighboring artwork and output differences")
}

/// Where line and area marks are sampled, and how their samples join the pinned ones.
func verifyProofMarks()throws {
    func at(_ x:Int,_ y:Int)->ProofPoint {ProofPoint(x:x,y:y)}
    let line=ProofMark(kind:.line,from:at(0,0),to:at(9,3),count:4)
    try checkProof(line.points==[at(0,0),at(3,1),at(6,2),at(9,3)],"a line is sampled at evenly spaced places with both ends included")
    try checkProof(ProofMark(kind:.line,from:at(9,3),to:at(0,0),count:4).points==line.points.reversed(),"a line drawn the other way gives the same places in the other order")
    try checkProof(ProofMark(kind:.area,from:at(18,9),to:at(10,4),count:3).points==[5,7,9].flatMap{y in [11,14,17].map{at($0,y)}},"an area is sampled at the centers of a grid of equal cells, row by row")
    try checkProof(ProofMark(kind:.line,from:at(0,0),to:at(1,0),count:5).points==[at(0,0),at(1,0)] && ProofMark(kind:.area,from:at(0,0),to:at(1,1),count:3).points==[at(0,0),at(1,0),at(0,1),at(1,1)],"a mark lists a pixel it reaches twice once")
    let part=ProofCrop(x:10,y:20,width:100,height:50)
    try checkProof(part.point(at:NSPoint(x:-0.5,y:2))==at(10,69) && part.point(at:NSPoint(x:1,y:-3))==at(109,20) && part.point(at:NSPoint(x:0.5,y:0.5))==at(60,45),"a place outside the image is taken at its nearest edge")
    let side=ProofSide(file:UUID(),digest:"",intent:.relative)
    var pair=ProofPair(image:UUID(),imageDigest:"",sourceTag:"",sourceProfileDigest:"",crop:ProofCrop(x:0,y:0,width:20,height:10),a:side,b:side,compensation:false,simulatePaper:false)
    pair.points=[at(3,1),at(5,5)];pair.marks=[line,ProofMark(kind:.line,from:at(5,5),to:at(6,2),count:2)]
    try checkProof(pair.samples==[at(3,1),at(5,5),at(0,0),at(6,2),at(9,3)],"the samples are the pins, then each marked pixel not already among them")
    var cut=pair;cut.remove(at(5,5))
    try checkProof(cut.points==[at(3,1)] && cut.marks?.count==2 && cut.samples==[at(3,1),at(0,0),at(6,2),at(9,3)],"removing a shared sample leaves other positions of its drawing intact")
    cut.remove(at(6,2))
    try checkProof(cut.marks?[0].points==[at(0,0),at(3,1),at(9,3)] && cut.samples==[at(3,1),at(0,0),at(9,3)],"deleting the middle pixel preserves the end of the line")
    try checkProof(try JSONDecoder().decode(ProofPair.self,from:JSONEncoder().encode(cut)).samples==cut.samples,"a mark cut short is recorded as cut")
    cut.remove(at(0,0));cut.remove(at(3,1));cut.remove(at(9,3))
    try checkProof(cut.marks==nil && cut.points.isEmpty && cut.samples.isEmpty,"with its last place removed a mark is gone, and a pair with none records none")
    // Cropping with marks present keeps what lies wholly inside the new part.
    var cropped=pair;cropped.a.printID="P";cropped.recrop(ProofCrop(x:0,y:0,width:10,height:4))
    try checkProof(cropped.points==[at(3,1)] && cropped.marks==[line] && cropped.a.printID.isEmpty,"a crop keeps the pins and marks inside it, drops those with an end outside, and clears the prints: \(cropped.marks ?? [])")
    cropped.recrop(ProofCrop(x:0,y:0,width:5,height:4))
    try checkProof(cropped.marks==nil && cropped.points==[at(3,1)],"a crop that leaves no mark whole records none")
    var same=pair;same.a.printID="P";same.recrop(pair.crop)
    try checkProof(same.a.printID=="P" && same.marks==pair.marks,"the same crop again changes nothing")
    var old=try JSONSerialization.jsonObject(with:JSONEncoder().encode(pair)) as! [String:Any]
    try checkProof(try JSONDecoder().decode(ProofPair.self,from:JSONEncoder().encode(pair)).marks==pair.marks && old.removeValue(forKey:"marks") != nil,"a pair is recorded with its marks")
    let legacy=try JSONDecoder().decode(ProofPair.self,from:JSONSerialization.data(withJSONObject:old))
    try checkProof(legacy.marks==nil && legacy.samples==pair.points,"a pair recorded before marks existed reopens with its pins")
}
/// The marking gesture itself, as mouse events on a pane of a page in a window, whose proof is cropped to three
/// pixels in a row, with marks drawn directly on the image and the menu available for clearing them.
func verifyProofGesture(_ page:ProofPageFixture,keeper:WorkInspector)throws {
    func at(_ x:Int,_ y:Int)->ProofPoint {ProofPoint(x:x,y:y)}
    let browser=page.browser,pinned=browser.pins
    let tools=try page.control(NSPopUpButton.self,"Proof tool"),steps=try page.control(NSStepper.self,"Samples along a line")
    func choose(_ tool:ProofTool){
        tools.selectItem(withTitle:tool.rawValue)
        _=tools.sendAction(tools.action,to:tools.target)
    }
    guard let clear=browser.proofMenu.menu?.items.first(where:{$0.title=="Remove Pins and Marks"}) else{throw WorkError("Proof verification failed · the page offers Remove Pins and Marks")}
    try focusVerificationWindow(page.window)
    try checkProof(browser.canRun(proofCommand:clear.tag),"the key proof window supplies its clear command")
    browser.runProofCommand(clear)
    try checkProof(browser.pins.isEmpty && browser.marks.isEmpty,"the clear command removes the fixture's original pins before gestures")
    page.window.layoutIfNeeded()
    let pane=page.images[0]
    try checkProof(pane.bounds.width>0 && pane.bounds.height>0 && pane.window != nil && browser.crop==ProofCrop(x:0,y:0,width:3,height:1),"the pane is laid out to take the mouse: \(pane.bounds)")
    func mouse(_ type:NSEvent.EventType,_ x:CGFloat,_ y:CGFloat,in pane:ProofImageView)->NSEvent {
        NSEvent.mouseEvent(with:type,location:pane.convert(NSPoint(x:x*pane.bounds.width,y:y*pane.bounds.height),to:nil),modifierFlags:[],timestamp:0,
                           windowNumber:pane.window!.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
    }
    func click(_ x:CGFloat,in pane:ProofImageView) {
        pane.mouseDown(with:mouse(.leftMouseDown,x,0.5,in:pane))
        pane.mouseUp(with:mouse(.leftMouseUp,x,0.5,in:pane))
    }
    func drag(in pane:ProofImageView) {
        pane.mouseDown(with:mouse(.leftMouseDown,0.1,0.5,in:pane))
        pane.mouseDragged(with:mouse(.leftMouseDragged,0.5,0.9,in:pane))
        pane.mouseUp(with:mouse(.leftMouseUp,0.9,0.5,in:pane))
    }
    choose(.pan);click(0.1,in:pane);drag(in:pane)
    try checkProof(browser.marks.isEmpty && browser.pins.isEmpty,"plain clicks and drags in Pan create no marks")
    choose(.line);steps.integerValue=3;_=steps.sendAction(steps.action,to:steps.target)
    click(0.1,in:pane)
    try checkProof(browser.marks.isEmpty && browser.pins.isEmpty,"a click with Line selected creates no mark")
    drag(in:pane)
    try checkProof(browser.marks==[ProofMark(kind:.line,from:at(0,0),to:at(2,0),count:3)] && browser.pins.isEmpty && page.images.allSatisfy{$0.marks.count==1},"dragging with Line selected draws from mouse-down to mouse-up: \(browser.marks)")
    choose(.area);drag(in:page.images[1])
    try checkProof(browser.marks.count==2 && browser.marks[1].kind == .area && browser.marks[1].from==at(0,0) && browser.marks[1].to==at(2,0) && page.images.allSatisfy{$0.marks.count==2},"dragging with Area selected on B marks both panes: \(browser.marks)")
    choose(.point);drag(in:pane)
    try checkProof(browser.pins.isEmpty,"dragging with Point selected creates no pin")
    click(0.1,in:pane)
    try checkProof(browser.marks.count==2 && browser.pins==[at(0,0)],"clicking with Point selected pins the pixel under it: \(browser.pins)")
    try page.choose(.split)
    let split=page.images[0],visible=split.visibleImageRect
    let location=split.convert(NSPoint(x:visible.midX,y:visible.midY),to:nil)
    guard let content=page.window.contentView,let host=content.superview else{throw WorkError("Missing proof window")}
    try checkProof(content.hitTest(host.convert(location,from:nil))===split,"the canvas receives points drawn over the split divider")
    click(0.5,in:split)
    try checkProof(browser.pins==[at(0,0),at(1,0)],"Point works over the split divider")
    try page.choose(.overlay)
    click(0.9,in:page.images[0])
    try checkProof(browser.pins==[at(0,0),at(1,0),at(2,0)],"Point works in Overlay")
    try checkProof(page.window.attachedSheet==nil && !browser.proofMenu.itemTitles.contains("Edit Marks…"),"drawing needs no coordinate sheet")
    if let file=keeper.file(keeper.work.record.proofPair?.image),let url=try? keeper.work.url(file) {
        let before=browser.marks,pins=browser.pins
        try browser.setProofImage(url)
        try checkProof(browser.marks==before && browser.pins==pins,"selecting the identical image preserves its marks and pins")
    }
    try focusVerificationWindow(keeper.window)
    try checkProof(!browser.canRun(proofCommand:1),"an earlier proof cannot remove marks while another window is key")
    try focusVerificationWindow(page.window)
    try runProofCommand("Add Line or Rectangle…",on:page)
    guard let entry=page.window.attachedSheet,let body=entry.contentView,
          let shape=descendants(body,LivePopUpButton.self).first(where:{$0.itemTitles==["Line","Rectangle"]}),shape.changed != nil,
          let start=descendants(body,LiveTextField.self).first(where:{$0.accessibilityLabel()=="Start X"}),
          let add=descendants(body,NSButton.self).first(where:{$0.title=="Add Mark"}) else{throw WorkError("Missing keyboard mark entry.")}
    try checkProof(!browser.canRun(proofCommand:1),"a sheet prevents underlying proof commands")
    start.stringValue="500";start.changed?("500")
    try checkProof(!add.isEnabled && descendants(body,NSTextField.self).contains{$0.stringValue.contains("Use X 0–2")},"an invalid coordinate retains the value and explains the crop bounds")
    start.stringValue="1";start.changed?("1")
    let count=browser.marks.count
    page.window.endSheet(entry,returnCode:.alertFirstButtonReturn)
    let limit=Date().addingTimeInterval(3)
    while browser.marks.count==count,Date()<limit {RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
    try checkProof(shape.changed==nil,"the closed sheet released its shape-change callback")
    try checkProof(browser.marks.last?.from==at(1,0) && browser.marks.count==count+1,"a line can be created from pixel coordinates")
    guard let undo=page.window.undoManager else{throw WorkError("The proof window has no Undo manager.")}
    // The fixture sends the earlier menu commands in one event. Start a new undo history for this removal.
    undo.removeAllActions()
    let previous=browser.marks
    browser.removeMark(at:previous.count-1)
    try checkProof(undo.canUndo && browser.marks.count==previous.count-1,"removing one mark registers Undo on its proof window")
    undo.undo()
    try checkProof(browser.marks==previous,"Undo restores the removed mark on the same proof (expected \(previous.count), got \(browser.marks.count))")
    choose(.pan);try page.choose(.pair)
    // The record was not asked for meanwhile, so showing it again puts the page back as it was.
    try browser.proof(keeper)
    try checkProof(browser.pins==pinned && browser.marks.isEmpty,"the page shows the record's pins again")
}
/// Marks made on the Proof view, which must show the reference ramps whole, 512 × 256, with a keeper to record them.
func verifyProofMarks(on browser:ProfileBrowser,inspector:ContextInspector)throws {
    func at(_ x:Int,_ y:Int)->ProofPoint {ProofPoint(x:x,y:y)}
    func control<T:NSView>(_ type:T.Type,_ name:String)throws->T {
        guard let found=descendants(browser.view,type).first(where:{$0.accessibilityLabel()==name}) else{throw WorkError("The proof has no control named "+name+".")}
        return found
    }
    let kinds=try control(NSPopUpButton.self,"Proof tool"),steps=try control(NSStepper.self,"Samples along a line"),perSide=try control(NSStepper.self,"Samples per side of an area")
    func choose(_ tool:ProofTool){kinds.selectItem(withTitle:tool.rawValue);_=kinds.sendAction(kinds.action,to:kinds.target)}
    func images()->[ProofImageView] {descendants(browser.view,ProofImageView.self)}
    func removePins()throws {
        guard let item=browser.proofMenu.menu?.items.first(where:{$0.title=="Remove Pins and Marks"}),browser.canRun(proofCommand:item.tag) else{throw WorkError("Proof verification failed · Remove Pins and Marks is offered while anything is marked")}
        browser.runProofCommand(item)
    }
    try checkProof(kinds.itemTitles==["Select","Point","Line","Area"] && kinds.indexOfSelectedItem==0 && kinds.isDescendant(of:browser.view) && !kinds.isHiddenOrHasHiddenAncestor && steps.isHiddenOrHasHiddenAncestor && perSide.isHiddenOrHasHiddenAncestor,"the proof toolbar starts in Select with no sample count shown")
    choose(.point)
    browser.pin(at:NSPoint(x:0.5,y:0.5));browser.mark(from:.zero,to:NSPoint(x:1,y:1))
    try checkProof(browser.pins==[at(256,128)] && browser.marks.isEmpty,"with Point chosen a drag marks nothing")
    choose(.line)
    try checkProof(!steps.isHiddenOrHasHiddenAncestor && perSide.isHiddenOrHasHiddenAncestor && steps.integerValue==ProofMark.Kind.line.usual && steps.minValue==2 && steps.maxValue==100_000 && images().allSatisfy{$0.tool == .line && $0.onMark != nil},"choosing Line shows its count within its limits and sets both panes to mark lines")
    steps.integerValue=5;_=steps.sendAction(steps.action,to:steps.target)
    browser.mark(from:NSPoint(x:-0.5,y:0.25),to:NSPoint(x:2,y:0.25))
    let line=ProofMark(kind:.line,from:at(0,64),to:at(511,64),count:5)
    try checkProof(browser.marks==[line] && line.points.map(\.x)==[0,128,256,383,511],"a line dragged past both edges ends at the edges and has the count set for it")
    try checkProof(images().count==2 && images().allSatisfy{$0.marks.count==1 && $0.marks[0].kind == .line && $0.marks[0].samples.count==5 && $0.marks[0].from==NSPoint(x:0.5/512,y:64.5/256) && $0.pins.count==1},"both panes draw the line and its samples beside the pin")
    choose(.area)
    try checkProof(steps.isHiddenOrHasHiddenAncestor && !perSide.isHiddenOrHasHiddenAncestor && perSide.integerValue==ProofMark.Kind.area.usual && perSide.minValue==2 && perSide.maxValue==316,"choosing Area shows its own count")
    for _ in 0..<2 {browser.mark(from:NSPoint(x:0.25,y:0.25),to:NSPoint(x:0.75,y:0.75))}
    let area=ProofMark(kind:.area,from:at(128,64),to:at(384,192),count:3)
    try checkProof(browser.marks==[line,area] && area.points.count==9 && area.points.contains(at(256,128)) && images().allSatisfy{$0.marks.count==2 && $0.marks[1].samples.count==9},"an area is marked once however often it is dragged, and drawn in both panes")
    guard let kept=try browser.keeper().work.record.proofPair else{throw WorkError("Proof verification failed · the marks have a record")}
    try checkProof(kept.points==[at(256,128)] && kept.marks==[line,area] && kept.samples.count==14 && kept.samples.first==at(256,128) && Set(kept.samples.map{[$0.x,$0.y]}).count==14,"Inspect Transition's record takes the pin and both marks, and the pixel the area shares with the pin once")
    inspector.refresh();browser.inspect(inspector,files:false)
    do {
        inspector.refresh();browser.inspect(inspector,files:false)
        try checkProof(browser.sampleModel.drawings.map(\.title)==["Point 1","Line 1","Area 2"],"Sample inspector identifies each drawing")
    }
    browser.sampleModel.choose(.mark(0))
    try checkProof(browser.sampleModel.current?.title=="Line 1","The selected drawing is shared between canvas and inspector")
    browser.sampleModel.remove()
    try checkProof(browser.marks==[area] && browser.pins==[at(256,128)] && images().allSatisfy{$0.marks.count==1 && $0.marks[0].kind == .area},"removing one mark leaves the pin and other mark")
    try removePins()
    try checkProof(browser.pins.isEmpty && browser.marks.isEmpty && !browser.canRun(proofCommand:1) && images().allSatisfy{$0.pins.isEmpty && $0.marks.isEmpty},"Remove Pins and Marks clears the pins and every mark, in both panes")
    choose(.line);browser.mark(from:NSPoint(x:0,y:0.5),to:NSPoint(x:1,y:0.5))
    try checkProof(browser.canRun(proofCommand:1) && (try browser.keeper().work.record.proofPair?.samples.count)==5,"one line alone gives Inspect Transition more than one sample")
    try removePins();choose(.pan)
    try checkProof(try browser.keeper().work.record.proofPair?.marks==nil && images().allSatisfy{$0.tool == .pan},"a proof with no marks records none")
}
