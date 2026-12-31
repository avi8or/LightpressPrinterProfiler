import AppKit
import ImageIO
import zlib

private func requireProof(_ test:Bool,_ message:String)throws {
    guard test else{throw WorkError("Proof verification failed. "+message)}
}

func verifyProofSafety(in folder:URL)throws {
    let root=folder.appendingPathComponent("Proof checks "+UUID().uuidString)
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
    try verifyProofArchives(in:root)
    try verifyDrawingGeometry(in:root)
    try verifyProofJPEGs(in:root)
    try verifyTransitionEvidence()
    try verifyProofTransitionSegments()
    try verifyProofDrawingLimits()
    try verifyProofMarks()
    try verifyAutomaticProofPoints(in:root)
    try verifyProofReadings()
    try verifySourceLabs(in:root)
    try verifyRepeatedTrainingTags()
    try verifyPrintRouteSelection()
    let schemes=try JSONEncoder().encode([BandScheme.builtIn[0],BandScheme(name:"Empty",colors:[])])
    let mixed=BandScheme.read(schemes)
    try requireProof(mixed.items.count==1 && mixed.issue?.contains("Empty")==true &&
                     BandScheme.read(Data("{}".utf8)).issue != nil && BandScheme.read(nil).issue==nil,
                     "The proof scheme editor treated unreadable settings as a new library or hid a valid scheme.")
    for (width,paper) in [(1063,CGSize(width:612,height:792)),(1050,CGSize(width:210*72.0/25.4,height:297*72.0/25.4))] {
        let bounds=CGRect(origin:.zero,size:paper)
        for position in ProofPrintPlacement.allCases {
            let page=try ProofPrintPage(paper:paper,printable:bounds,crop:.init(x:0,y:0,width:width,height:640),scale:1,placement:position)
            try requireProof(bounds.contains(page.image) && page.image.width==paper.width,"A 100% borderless image was clipped or rejected.")
        }
    }
    let decimal=Locale(identifier:"de_DE")
    try requireProof(ProofTestSheet.dimension("12,75",locale:decimal)==12.75 && ProofTestSheet.dimension("0,12500002",locale:decimal)==0.12500002,"Valid localized dimensions lost precision.")
    for invalid in ["1/2","10 mm","2in","3,4,5","NaN",""] {
        try requireProof(ProofTestSheet.dimension(invalid,locale:decimal)==nil,"A partial dimension was accepted.")
    }
    try verifyPNGDeclarations(in:root)
    try verifyProofCalibration(in:root)
    try verifyAssignedSampling(in:root)
}

func verifyProofDrawingLimits() throws {
    let points=[5,40,80].map{ProofPoint(x:$0,y:0)}
    let marks=points.map{ProofMark(kind:.line,from:$0,to:.init(x:$0.x+5,y:9),count:10)}
    for (left,expected) in [(1,1),(20,0),(60,-1)] {
        let crop=ProofCrop(x:left,y:0,width:100-left,height:10)
        let pin=ProofDrawing.pin(1).afterCrop(crop,pins:points,marks:marks)
        let line=ProofDrawing.mark(1).afterCrop(crop,pins:points,marks:marks)
        try requireProof(pin==(expected<0 ? nil:.pin(expected)) && line==(expected<0 ? nil:.mark(expected)),
                         "Cropping at \(left) moved selection to another drawing.")
    }
    let model=ProofSamplePanelModel()
    model.allEntries=points.map{NativeProofSample(point:$0,channels:[0,0,0],alpha:1,color:nil)}
    model.entries=[model.allEntries[1]]
    model.selectedPixel=points[0];model.reconcilePixel()
    try requireProof(model.selectedPixel==points[1],"Review started on a pixel outside the selected drawing.")
    model.entries=[model.allEntries[0],model.allEntries[1]];model.reconcilePixel()
    try requireProof(model.selectedPixel==points[1],"A shared sample was lost when choosing the new drawing.")
    model.selectedPixel=points[2];model.reconcilePixel(reviewingAll:true)
    try requireProof(model.selectedPixel==points[2],"The all-drawings review could not keep its own pixel.")
    try requireProof(model.targetScope=="Target uses all drawings · 3 patches","Target scope followed a local selection.")
    model.allEntries=[model.allEntries[0],.init(point:points[2],channels:[0,0,0],alpha:0,color:nil)]
    try requireProof(model.targetScope=="Target uses all drawings · 1 patch" && model.transparencyNote.contains("1 fully transparent pixel"),
                     "Target scope lost the transparency adjustment or its singular form.")
    let middle=ProofPoint(x:4,y:0)
    var line=ProofMark(kind:.line,from:.init(x:0,y:0),to:.init(x:8,y:0),count:3)
    line.remove(middle)
    let five=line.resampled(count:5),four=line.resampled(count:4)
    try requireProof(five.points.map(\.x)==[0,2,6,8] && line.unrepresentedExclusions(on:five).isEmpty &&
                     line.unrepresentedExclusions(on:four)==[middle],"A resampled line moved an exclusion or skipped review.")
    line.omitted=1
    try requireProof(line.resampled(count:5).points.map(\.x)==[0,2,6],"A legacy omitted endpoint returned after resampling.")
    let plain=ProofMark(kind:.area,from:.init(x:0,y:0),to:.init(x:8,y:8),count:3)
    var area=plain;area.remove(.init(x:4,y:4))
    try requireProof(area.resampled(count:5).points.count==24 && !area.resampled(count:5).points.contains(.init(x:4,y:4)),
                     "Area resampling did not preserve the excluded source coordinate.")
    let areas=[ProofMark(kind:.area,from:.init(x:0,y:0),to:.init(x:315,y:315),count:316),
               ProofMark(kind:.area,from:.init(x:316,y:0),to:.init(x:335,y:19),count:12)]
    let extra=ProofPoint(x:340,y:0),other=ProofPoint(x:341,y:0)
    try requireProof(ProofPair.orderedSamples(pins:[],marks:areas).count==ProofPair.sampleLimit,"The two-area boundary fixture must yield exactly 100,000 pixels.")
    func problem(_ pins:[ProofPoint],marks:[ProofMark]?=nil,previous:[ProofPoint]=[])->String? {
        ProofPair.sampleProblem(pins:pins,marks:marks ?? areas,previousPins:previous,previousMarks:areas)
    }
    try requireProof(problem([points[0]])==nil && problem([extra])==ProofPair.sampleLimitMessage,"A repeated point counts once. A distinct point must not cross the limit.")
    var reduced=areas;reduced[0].remove(points[0])
    try requireProof(problem([extra],marks:reduced)==nil,"Removing a sample did not make room for a new one.")
    var increased=areas;increased[1].count=13
    try requireProof(problem([],marks:increased) != nil,"An area count change exceeded the combined sample limit.")
    try requireProof(problem([extra],previous:[extra,other])==nil && problem([extra,other],previous:[extra]) != nil,
                     "A legacy oversized proof must allow reductions only.")
    print("Verified cropped drawing selection, target scope, exclusion remapping, pixel membership and the 100,000-sample boundary.")
}

/// Compare artwork colors with the published transfer curves and the CMYK profile's own media white
private func verifySourceLabs(in root:URL)throws {
    func srgb(_ v:Double)->Double {v<=0.04045 ? v/12.92:pow((v+0.055)/1.055,2.4)}
    let codes:[UInt16]=[0,4096,16384,32896,43690,50000,60000,65535]
    // Apple's Generic Gray Gamma 2.2 profile stores the sRGB curve
    let spaces:[(CFString,(Double)->Double)]=[
        (CGColorSpace.sRGB,srgb),(CGColorSpace.displayP3,srgb),(CGColorSpace.genericGrayGamma2_2,srgb),
        (CGColorSpace.adobeRGB1998,{pow($0,563.0/256)})]
    for (name,linear) in spaces {
        let url=root.appendingPathComponent("Neutrals \(name).tif"),n=CGColorSpace(name:name)!.numberOfComponents
        try writeProofFixture(url,spaceName:name,pixels:codes.flatMap{Array(repeating:$0,count:n)})
        let original=try OriginalProofImage(url),labs=try original.sourceLabs(original.values(original.full))
        for (code,lab) in zip(codes,labs) {
            let y=linear(Double(code)/65535),expected=labFromRelativeXYZ(y,y,y)
            try requireProof(abs(lab.a)<0.25 && abs(lab.b)<0.25 && abs(lab.l-expected.l)<0.35,
                             "A neutral \(name) pixel at \(code) reads \(lab) instead of L* \(expected.l).")
        }
    }
    let url=root.appendingPathComponent("Bare CMYK paper.tif")
    try writeProofFixture(url,spaceName:CGColorSpace.genericCMYK,pixels:Array(repeating:0,count:32))
    let original=try OriginalProofImage(url)
    guard let paper=original.taggedProfile.mediaWhite else{throw WorkError("The CMYK profile has no media white.")}
    let lab=try original.sourceLabs([0,0,0,0])[0]
    try requireProof(lab.distance(paper)<0.5 && paper.distance(Lab(l:100,a:0,b:0))>5,"Bare CMYK paper reads \(lab) instead of its media white \(paper).")
}

private func verifyProofReadings()throws {
    let fields=["RGB_R","RGB_G","RGB_B","LAB_L","LAB_A","LAB_B"]
    let rgb=WorkTable(kind:"CTI3",fields:fields,rows:[["100","0","0","50","20","30"]])
    let map=try TransitionSupport.mapping(rgb,explicit:nil)
    for name in ["Argyll fakeread",SimulatedInstrument.originator] {
        var simulated=rgb;simulated.metadata["ORIGINATOR"]=name
        try requireProof((try? TransitionSupport.mapping(simulated,explicit:map))==nil,"Simulated readings appeared as physical measurements.")
    }
    var ink=rgb;ink.fields=["CMY_C","CMY_M","CMY_Y"]+fields.suffix(3)
    try requireProof((try? TransitionSupport.mapping(ink,explicit:nil))==nil && (try? TransitionSupport.mapping(ink,explicit:map))==nil,"CMY entered an RGB prediction.")
    var declared=rgb;declared.metadata["COLOR_REP"]="CMY_LAB"
    try requireProof((try? TransitionSupport.mapping(declared,explicit:map))==nil,"Explicit mapping bypassed the declared ink model.")
    for kind in ["CGATS.17","Delimited"] {
        var table=rgb;table.kind=kind
        try requireProof((try? TransitionSupport.mapping(table,explicit:nil))==nil && (try? TransitionSupport.mapping(table,explicit:map))==map,"A custom RGB table bypassed or lost column mapping.")
    }
    let lab=Lab(l:50,a:20,b:30),device=[1.0,0,0]
    let fitted=TransitionSupport(rgb:device,lab:lab,fresh:false,controlVariation:nil)
    let independent=TransitionSupport(rgb:device,lab:lab,fresh:true,controlVariation:nil)
    let samples=(0..<2500).map{i -> TransitionSample in
        let values=i==0 ? device:[0.95,0,0]
        return TransitionSample(point:.init(x:i,y:0),source:[0,0,0],artwork:lab,recipes:[values,values],predictions:[lab,lab])
    }
    for rows in [[fitted,independent],[independent,fitted]] {
        let evidence=TransitionEvidence(samples,side:0,support:rows)
        try requireProof(evidence.rows.count==2500 && evidence.rows.allSatisfy{$0[9].hasSuffix("independent")} && evidence.summary.contains("1 of 2"),"Measured support changed with order or lost repeated samples.")
    }
    try requireProof(TransitionEvidence(samples,side:0,support:[],cancelled:{true}).rows.isEmpty,"Cancellation did not stop prediction formatting.")
}

private func verifyDrawingGeometry(in root:URL)throws {
    func point(_ x:Int,_ y:Int=0)->ProofPoint {.init(x:x,y:y)}
    let encoder=JSONEncoder(),decoder=JSONDecoder()
    for fraction:CGFloat in [0,1,-1,1e18] {
        for split in [true,false] {
            var state=ProofPresentation()
            if split {state.split=fraction}else{state.opacity=fraction}
            let got=try? decoder.decode(ProofPresentation.self,from:encoder.encode(state))
            try requireProof((got != nil)==(0...1).contains(fraction),"A damaged proof fraction was accepted.")
        }
    }
    let extreme=ProofMark(kind:.line,from:point(-1),to:point(.max),count:2)
    try requireProof(extreme.points.isEmpty,"A malformed line was expanded.")
    for n in 2...25 {
        for dx in 0...12 {for dy in 0...12 {
            let a=point(0,dy),b=point(dx,0)
            let f=ProofMark(kind:.line,from:a,to:b,count:n),r=ProofMark(kind:.line,from:b,to:a,count:n)
            try requireProof(f.points==r.points.reversed(),"Reversing a sampled line changed its positions.")
        }}
    }
    var line=ProofMark(kind:.line,from:point(5),to:point(0),count:3,omitted:1)
    line.absoluteRounding=nil
    let legacy=try decoder.decode(ProofMark.self,from:encoder.encode(line))
    try requireProof(legacy.points==[point(5),point(2)],"Legacy rounding or omissions changed.")
    var cut=ProofMark(kind:.line,from:point(0),to:point(2),count:3,excluded:[0,1])
    cut.to=point(1)
    try requireProof(cut.points.isEmpty,"Shortening a drawing should offer to reset its exclusions.")
    let area=ProofCrop(x:0,y:0,width:10,height:10)
    for (dx,dy) in [(10,0),(0,10),(-10,0),(0,-10),(2,2)] {
        var drawing=ProofMark(kind:.line,from:point(5,5),to:point(9,9),count:5,excluded:[1])
        drawing.translate(dx:dx,dy:dy,in:area)
        try requireProof(drawing.to.x-drawing.from.x==4 && drawing.to.y-drawing.from.y==4 && drawing.points.count==4 && drawing.points.allSatisfy(area.contains),"A body translation resized a drawing or lost exclusions.")
    }
    for orientation in 1...8 {
        let url=root.appendingPathComponent("Orientation \(orientation).tif")
        try writeProofFixture(url,orientation:orientation)
        let picture=try OriginalProofImage(url),a=point(0),b=point(picture.width-1,picture.height-1)
        let valid=ProofMark(kind:.line,from:a,to:b,count:3,omitted:1)
        let source=ProofScopeArchive.Source(asset:nil,crop:picture.full,pins:[a],marks:[valid],selectedPin:nil,selectedMark:nil,assignedSRGB:false,framing:nil)
        try source.validateGeometry(at:url)
        for mark in [extreme,ProofMark(kind:.line,from:a,to:b,count:.max),ProofMark(kind:.line,from:a,to:point(picture.width,0),count:2)] {
            let source=ProofScopeArchive.Source(asset:nil,crop:picture.full,pins:[a],marks:[mark],selectedPin:nil,selectedMark:nil,assignedSRGB:false,framing:nil)
            try requireProof((try? source.validateGeometry(at:url))==nil,"Invalid sampling geometry passed at orientation \(orientation).")
        }
    }
    try requireProof(ProfileBrowser.sharedLine(shared:0.5,a:2,b:1,first:"B",second:"A")=="25% of B\n50% of A" &&
                     ProfileBrowser.sharedLine(shared:0.5,a:1,b:2,first:"B",second:"C")=="50% of B\n25% of C","Shared volumes followed position rather than profile.")
}

private func verifyProofCalibration(in root:URL)throws {
    func url(_ name:String)->URL {root.appendingPathComponent(name)}
    let cal="CAL\nDEVICE_CLASS OUTPUT\nCOLOR_REP iRGB\nNUMBER_OF_FIELDS 4\nBEGIN_DATA_FORMAT\nRGB_I RGB_R RGB_G RGB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 3\nBEGIN_DATA\n0 0 0 0\n0.5 0.30 0.45 0.60\n1 1 1 1\nEND_DATA\n"
    let file=url("calibration.cal")
    try Data(cal.utf8).write(to:file)
    let curve=try RGBPrintCalibration(table:WorkTable.read(file)[0]),hash=try OpenWork.stream(file).digest
    let stage=PrintCalibration.afterConversion(curve,sha256:hash)
    let p=PatchPrecision(requestedBits:16,rasterBits:8,printCalibration:stage)
    let grey=Array(repeating:0.5,count:3)
    let encoding=try TargetEncoding(flags:["-t45","-K","calibration.cal","-Q16"],calibration:file)
    let delivered=encoding.delivered(grey).map{Int(($0*1_000_000_000).rounded())}
    try requireProof(p.recipe(grey)==delivered && p.delivered(0.5)==32768.0/65535,"The profile input and calibrated print recipe were confused.")
    let levels=[0.0,0.25,0.50,0.75,1],source=url("Image.tif")
    var rows=[String]()
    for r in levels {for g in levels {for b in levels {
        let xyz=[0.436*r+0.385*g+0.143*b,0.222*r+0.717*g+0.061*b,0.014*r+0.097*g+0.714*b]
        rows.append(String(rows.count+1)+" "+([r,g,b]+xyz).map{String(format:"%.7f",$0*100)}.joined(separator:" "))
    }}}
    let lines=["CTI3","DEVICE_CLASS OUTPUT","COLOR_REP iRGB_XYZ","NUMBER_OF_FIELDS 7","BEGIN_DATA_FORMAT","SAMPLE_ID RGB_R RGB_G RGB_B XYZ_X XYZ_Y XYZ_Z","END_DATA_FORMAT","NUMBER_OF_SETS \(rows.count)","BEGIN_DATA"]+rows+["END_DATA",cal]
    try Data(lines.joined(separator:"\n").utf8).write(to:url("Paper.ti3"))
    let chart=["CTI2"]+Array(lines.dropFirst())
    try Data(chart.joined(separator:"\n").utf8).write(to:url("Paper.ti2"))
    let manifest=["sample_id,role,chart"]+rows.indices.map{"\($0+1),fit,Paper"}
    try Data(manifest.joined(separator:"\n").utf8).write(to:url("patch-roles.csv"))
    let files=["Paper.ti3","Paper.ti2","calibration.cal","commands.json","patch-roles.csv"].map{WorkFile(id:UUID(),path:$0)}
    let work=OpenWork(record:WorkRecord(name:"Calibration",files:files),urls:Dictionary(uniqueKeysWithValues:files.map{($0.id,url($0.path))}))
    for (flag,expected) in [("-K",stage),("-I",.printer(sha256:hash))] {
        try JSONEncoder().encode([["printtarg",flag,"calibration.cal","Paper"]]).write(to:url("commands.json"),options:.atomic)
        let plan=try work.patchPlan(files[0],table:WorkTable.read(url("Paper.ti3"))[0],target:files[1])
        try requireProof(plan.precision.printCalibration==expected && plan.files.contains(where:{$0.id==files[3].id}),"The patch plan lost \(flag) or the matching printtarg command.")
    }
    try FileManager.default.createDirectory(at:url("Standalone"),withIntermediateDirectories:false)
    let reading=url("Standalone/Paper.ti3"),targetFile=url("Standalone/Paper.ti2")
    try FileManager.default.copyItem(at:url("Paper.ti3"),to:reading)
    var bare=OpenWork(record:WorkRecord(name:"Standalone",files:[files[0]]),urls:[files[0].id:reading])
    let plan=try bare.patchPlan(files[0],table:WorkTable.read(reading)[0])
    var recipe=PrinterBuildRecipe();recipe.quality="l";recipe.mapping="";recipe.values["nc"]="on"
    let build=try CandidateBuild(reading,reference:nil,matte:false,name:"Standalone",folder:url("Omitted training"),patches:plan,recipe:recipe)
    let omitted=try WorkICC(build.profile)
    try requireProof(omitted.training==nil && PrintCalibration.effective(build.plan.precision.printCalibration,for:omitted) == .unknown,"Omitting the training data hid the standalone TI3 calibration.")
    try Data(lines.dropLast().joined(separator:"\n").utf8).write(to:reading)
    bare.record.files.append(files[1]);bare.urls[files[1].id]=targetFile
    for hasCurve in [false,true] {
        try Data(chart.dropLast(hasCurve ? 0:1).joined(separator:"\n").utf8).write(to:targetFile)
        let scan=try bare.patchPlan(files[0],table:WorkTable.read(reading)[0],target:files[1])
        try requireProof(scan.precision.printCalibration==(hasCurve ? .unknown:nil),"The standalone TI2 calibration was misidentified.")
    }
    func run(_ tool:String,_ arguments:[String])throws {
        let process=Process();process.executableURL=try argyllTool(tool);process.arguments=arguments;process.currentDirectoryURL=root
        try process.run();process.waitUntilExit()
        try requireProof(process.terminationStatus==0,tool+" failed to prepare the calibrated printer fixture.")
    }
    try run("colprof",["-ql","-al","Paper"])
    let profile=url("Paper.icc"),icc=try WorkICC(profile)
    _=try verifyFilePrintIntents(icc)
    guard let space=CGColorSpace(name:CGColorSpace.sRGB)?.copyICCData() else{throw WorkError("Missing sRGB.")}
    try (space as Data).write(to:url("Working.icc"))
    var mapped=lines
    let rowStart=lines.firstIndex(of:"BEGIN_DATA")!+1
    for i in rows.indices {
        let patch=rows[i].split(separator:" ").map(String.init)
        let xyz=zip(patch.suffix(3),[0.89,0.91,0.78]).map{String(format:"%.7f",Double($0)!*$1+2)}
        mapped[rowStart+i]=(Array(patch.prefix(4))+xyz).joined(separator:" ")
    }
    try Data(mapped.joined(separator:"\n").utf8).write(to:url("Mapped.ti3"))
    try run("colprof",["-ql","-bl","-al","-S","Working.icc","Mapped"])
    let mappedICC=try WorkICC(url("Mapped.icc"))
    let intentEffect=try verifyFilePrintIntents(mappedICC)
    try verifyNativeLoupePixels(in:root,printer:mappedICC)
    try requireProof(intentEffect>0.5,"The gamut-mapped printer control did not exercise perceptual mapping (\(intentEffect)).")
    try requireProof(PrintCalibration.effective(nil,for:icc) == .unknown,"A CAL tag was treated as proof of an application stage.")
    try writeProofFixture(source)
    let original=try OriginalProofImage(source),target=UUID(),image=UUID()
    let side=ProofSide(file:target,digest:icc.digest,intent:.relative,printCalibration:stage)
    var pair=ProofPair(image:image,imageDigest:try OpenWork.stream(source).digest,sourceTag:original.sourceName,sourceProfileDigest:original.profileDigest,crop:original.full,a:side,b:side,compensation:false,simulatePaper:false)
    pair.b.intent = .perceptual
    let directA=try ProofPrinting.submission(pair,side:0,printer:"Printer",status:noErr)
    let directB=try ProofPrinting.submission(pair,side:1,printer:"Printer",status:noErr)
    var history=ProofPair.OutputHistory()
    let ownerID=UUID(),revision=ProofPair.OutputHistory.Revision.occurrence(ownerID,target)
    history.remember([0:directA,1:directB],for:[revision,revision])
    try requireProof(history.choices(for:pair,side:0,revision:.occurrence(ownerID,UUID())).isEmpty &&
                     history.choices(for:pair,side:0,revision:.occurrence(UUID(),target)).isEmpty,
                     "A different named occurrence or project inherited an identical ICC's receipt.")
    do {
        _=try ProofPrinting.submission(pair,side:0,printer:"Canceled",status:-128)
        throw WorkError("A canceled job produced a receipt.")
    }catch is FileOperationCancelled {}
    do {
        _=try ProofPrinting.submission(pair,side:1,printer:"Studio inkjet",status:-52)
        throw WorkError("A failed job produced a receipt.")
    }catch{
        try requireProof(["Proof B","Studio inkjet","-52","print queue"].allSatisfy{error.localizedDescription.contains($0)},"A failed print lost the printer, proof side or retry guidance.")
    }
    try requireProof(pair.recordedPrint(forSide:0).path==nil && !pair.observedRecovery,"A submission became a physical observation.")
    pair.printPreset="Paper";pair.a.printID="Proof 1";pair.b.printID="Proof 2";pair.viewingLight="D50"
    pair.recordPrinting(directA,directB,note:"Relative retained detail",preserved:true)
    try requireProof(pair.observedRecovery && pair.recordedPrint(forSide:0).cmm=="Apple ColorSync" && pair.recordedPrintBPC(forSide:0)==false && pair.recordedPrintBPC(forSide:1)==false,"A direct print could not record the observed comparison.")
    var edited=pair
    edited.recordPrinting(directA,directB,note:"No difference",preserved:false)
    try requireProof(!edited.observedRecovery,"An edited legacy note forced the original result.")
    edited.points=[.init(x:0,y:0)]
    edited.restorePrints(from:pair)
    try requireProof(edited.observedRecovery && edited.observation==pair.observation && edited.points.count==1,"Discarding changes lost a saved comparison or a newer pin.")
    edited.restorePrints(from:nil)
    try requireProof(edited.recordedPrint(forSide:0).path==nil && edited.printPreset.isEmpty && edited.observation.isEmpty,"Discarded print details could return.")
    edited.compensation=true;edited.bOptions=pair.aOptions
    try requireProof(history.choices(for:edited,side:0,revision:revision)==[directA],"Changing preview BPC lost the submitted conversion.")
    edited.recordPrinting(directA,directB,note:"The earlier prints",preserved:true)
    try requireProof(edited.recordedPrintBPC(forSide:0)==false && edited.comparisonLimit != nil && !edited.observedRecovery,"A later preview replaced the submitted BPC.")
    edited.a.intent = .perceptual
    try requireProof(edited.recordedPrint(forSide:0).intent == .relative,"A later intent replaced the submitted intent.")
    edited.crop=ProofCrop(x:0,y:0,width:1,height:1)
    try requireProof(history.choices(for:edited,side:0,revision:revision).isEmpty,"A submission leaked to a different crop.")
    var legacy=pair
    legacy.clearPrints()
    legacy.printPath = .managed;legacy.printCMM="Original CMM";legacy.printBPC=true
    let prior=try JSONDecoder().decode(ProofPair.self,from:JSONEncoder().encode(legacy))
    try requireProof(prior.recordedPrint(forSide:1).cmm=="Original CMM" && prior.recordedPrintBPC(forSide:1)==true &&
                     prior.recordedPrint(forSide:1).receipt==nil,"A shared legacy method was discarded or labeled as a submission.")
    var workspace=ProofScopeArchive.Source(asset:.init(source,pair.imageDigest),crop:pair.crop,pins:[],marks:[],selectedPin:nil,selectedMark:nil,assignedSRGB:false,framing:nil)
    let oldWorkspace=try JSONDecoder().decode(ProofScopeArchive.Source.self,from:JSONEncoder().encode(workspace))
    workspace.outputs=history
    var savedWorkspace=try JSONDecoder().decode(ProofScopeArchive.Source.self,from:JSONEncoder().encode(workspace))
    savedWorkspace.outputs?.swapSides()
    try requireProof(oldWorkspace.outputs==nil && savedWorkspace.outputs?.choices(for:pair.mirrored,side:1,revision:revision)==[directA],
                     "The other artwork inherited a receipt or a reloaded submission lost its side.")
    var substituted=pair
    substituted.b=ProofSide(file:UUID(),digest:"different",intent:pair.b.intent)
    try requireProof(history.choices(for:substituted,side:1,revision:revision).isEmpty,"A different profile inherited a submission.")
    let transform=try ProofDeviceTransform(source:original.taggedProfile,printer:icc,intent:.relative,bpc:false)
    let input=try original.values(original.full)
    let converted=try transform.recipes(input),expected=try transform.recipes(input,calibration:stage)
    var invalidInput=input;invalidInput[0] = .nan
    let invalidSample=NativeProofSample(point:.init(x:0,y:0),channels:Array(invalidInput.prefix(original.channels)),alpha:1,color:nil)
    try requireProof((try? transform.recipes(invalidInput))==nil && (try? original.targetRGB([invalidSample],convertToSRGB:true))==nil &&
                     (try? icc.predict([0,.infinity,1]))==nil,"ColorSync accepted invalid source channels for print, targets or profile checks.")
    let external=try transform.recipes(input,calibration:.printer(sha256:hash))
    try requireProof(converted != expected && external==converted,"A printer-side curve was applied in the app.")
    let check=converted.enumerated().map{index,value in
        Int((curve.apply(Double(value)/65535,channel:index%3)*65535).rounded())
    }
    try requireProof(zip(check,expected).allSatisfy{abs($0-Int($1))<=1},"The post-ICC conversion omitted or doubled a nonlinear curve.")
    let fm=FileManager.default,link=url("Linked image.tif"),profileLink=url("Linked printer.icc")
    try fm.createSymbolicLink(at:link,withDestinationURL:source)
    try fm.createSymbolicLink(at:profileLink,withDestinationURL:profile)
    let job=ProofHandoff(pair:pair,image:link,profiles:[profileLink],selectedSide:0)
    let output=url("Single proof")
    try job.write(to:output)
    let package=ProofHandoff(pair:pair,image:link,profiles:[profileLink,profileLink])
    let export=url("Pair")
    let convertedPair=try package.write(to:export)
    guard let tiffA=convertedPair[0],let tiffB=convertedPair[1] else{throw WorkError("Missing device TIFF receipts.")}
    history.remember(convertedPair,for:[revision,revision])
    try requireProof(history.choices(for:pair,side:0,revision:revision).count==2 && pair.recordedPrint(forSide:0)==directA,"An export replaced an earlier print or its confirmed result.")
    var mixed=pair
    mixed.recordPrinting(tiffA,tiffB,note:"TIFFs",preserved:true)
    try requireProof(mixed.observedRecovery,"A matched device TIFF pair lost its observed result.")
    mixed.recordPrinting(directA,tiffB,note:"Mixed prints",preserved:true)
    let reopened=try JSONDecoder().decode(ProofPair.self,from:JSONEncoder().encode(mixed))
    try requireProof(!reopened.observedRecovery && reopened.comparisonLimit != nil && reopened.mirrored.recordedPrint(forSide:0)==tiffB && reopened.recordedPrint(forSide:0)==directA,"Mixed routes lost their identities or claimed to isolate intent.")
    let mixedFolder=url("Mixed")
    try ProofHandoff(pair:mixed,image:link,profiles:[profileLink,profileLink]).write(to:mixedFolder)
    let instructions=try String(contentsOf:mixedFolder.appendingPathComponent("Print instructions.txt"),encoding:.utf8)
    try requireProof(instructions.contains("Different print methods") && instructions.contains("Printer") && instructions.contains("Device B.tif"),"The handoff lost the mixed print methods or their comparison limit.")
    let managed=ProofPair.PrintUse(path:.managed,cmm:"External CMM",bpc:true,intent:.perceptual)
    mixed.recordPrinting(directA,managed,note:"Tagged original for B",preserved:true)
    let externalFolder=url("External B")
    try ProofHandoff(pair:mixed,image:link,profiles:[profileLink,profileLink]).write(to:externalFolder)
    let externalText=try String(contentsOf:externalFolder.appendingPathComponent("Print instructions.txt"),encoding:.utf8)
    try requireProof(externalText.contains("A recorded print · Print directly from Lightpress · Apple ColorSync") &&
                     externalText.contains("B recorded print · Tagged artwork in a print app · External CMM · Perceptual") &&
                     externalText.contains("B recorded print BPC · on") && externalText.contains("B · Profile B.icc · Perceptual · BPC off") &&
                     externalText.contains("Different print methods") && !mixed.observedRecovery,
                     "An external print inherited the direct method or its actual BPC was replaced with the new package settings.")
    let bytes=try Data(contentsOf:output.appendingPathComponent("Device A.tif"))
    try requireProof(bytes.suffix(expected.count*2)==expected.withUnsafeBytes{Data($0)},"The 16-bit TIFF did not receive the calibrated values.")
    try requireProof(job.disclosure.contains("outside the crop") && job.disclosure.contains("print IDs") && !job.disclosure.contains("observations"),"Single proof disclosure omits included private data.")
    let bounds=CGRect(x:0,y:0,width:612,height:792)
    let page=try ProofPrintPage(paper:bounds.size,printable:bounds,crop:pair.crop,scale:1,placement:.center)
    let pdf=url("Calibrated.pdf")
    try page.write(job,to:pdf)
    var measured=pair
    measured.a.measurement = .init(mode:"M1",basis:.standard)
    let recorded=ProofHandoff(pair:measured,image:link,profiles:[profileLink],selectedSide:0)
    try verifyDraftSheet(recorded,expected:expected,in:url("Calibrated sheet"))
    let sheet=try ProofTestSheetReview(folder:url("Calibrated sheet"))
    try requireProof(sheet.receipt.profileMeasurement==measured.a.measurement && sheet.profile.known,"The test sheet lost the recorded chart measurement basis.")
    let writer=try ProofDevicePDF(job,snapshot:source)
    let custom=CGSize(width:595.276,height:841.89),edges=CGRect(origin:.zero,size:custom)
    let rounded=try (1..<100).map{try ProofPrintPage(paper:custom,printable:edges,crop:pair.crop,scale:Double($0)/100,placement:.topRight).image}.first{!edges.contains($0)}
    guard let rounded,edges.insetBy(dx:-1e-9,dy:-1e-9).contains(rounded) else{throw WorkError("No corner placement rounds past this custom paper. Choose another size for the check.")}
    try writer.write(to:url("Rounded.pdf"),paper:custom,pictures:[.init(crop:pair.crop,frame:rounded)])
    let invalid=ProofDevicePDF.Picture(crop:pair.crop,frame:bounds.offsetBy(dx:-0.1,dy:0))
    try requireProof((try? writer.write(to:url("Clipped.pdf"),paper:bounds.size,pictures:[invalid]))==nil,"The PDF writer permitted physical clipping.")
    let pdfBytes=try Data(contentsOf:pdf)
    try requireProof(pdfBytes.range(of:expected.map(\.bigEndian).withUnsafeBytes{Data($0)}) != nil,"The calibrated device values were absent from the PDF.")
    var unknown=pair;unknown.a.printCalibration=nil
    let blocked=ProofHandoff(pair:unknown,image:source,profiles:[profile],selectedSide:0)
    try requireProof((try? page.write(blocked,to:url("Unknown.pdf")))==nil,"A CAL block of unknown origin reached direct print.")
    let taggedOnly=try blocked.write(to:url("Handoff"))
    try requireProof(!fm.fileExists(atPath:url("Handoff/Device A.tif").path) && taggedOnly.isEmpty,"A curve of unknown origin produced a device raster or a receipt.")
    try run("applycal",["-a","calibration.cal","Paper.icc","Modified.icc"])
    let modified=try WorkICC(url("Modified.icc"))
    try requireProof(PrintCalibration.effective(stage,for:modified) == .appliedToProfile,"ArgyllCMS applycal would receive the calibration twice.")
    let pixels=try ProofPixels(source),choice=ProofPreviewCache.Choice(profile:icc.digest,perceptual:false,compensation:false)
    let white=url("Zero ink.tif")
    try writeProofFixture(white,spaceName:CGColorSpace.genericCMYK,pixels:Array(repeating:0,count:32))
    let sample=try OriginalProofImage(white).nativeSamples([.init(x:0,y:0)])
    try requireProof(sample.first?.channels==[0,0,0,0] && sample.first?.alpha==1,"A zero-ink CMYK sample changed device values.")
    let cache=ProofPreviewCache(queue:OperationQueue())
    let frame=try cache.clean(side:0,source:pixels,icc:icc,choice:choice,paper:false,screen:.sRGB)
    let reused=try cache.clean(side:0,source:pixels,icc:icc,choice:choice,paper:false,screen:.sRGB)
    let p3=try cache.clean(side:0,source:pixels,icc:icc,choice:choice,paper:false,screen:.displayP3)
    try requireProof(frame===reused && frame !== p3 && (try? cache.clean(side:0,source:pixels,icc:modified,choice:choice,paper:false,screen:.sRGB))==nil,"The verified preview was not reused or a replacement escaped its cache key.")
    try requireProof((try? cache.sample(0,source:pixels,icc:modified,choice:choice))==nil,"The sample readout accepted a different ICC than the canvas.")
    let figures=try ProfileBrowser.ProofFigures.measure(pixels,printers:[icc,icc],choices:[choice,choice])
    try requireProof(figures.largest==0 && (try? ProfileBrowser.ProofFigures.measure(pixels,printers:[modified,icc],choices:[choice,choice]))==nil,"An ICC outside the displayed digest pair entered the comparison.")
    for transform in [try pixels.labTransform(),try pixels.labTransform(printedBy:icc)] {
        for invalid in [Float.nan,.infinity,-.infinity] {
            var samples:[Float]=[1,0.5,0.5,0,invalid,0.5]
            try requireProof((try? transform.normalize(&samples))==nil,"A non-finite Lab sample reached the proof.")
        }
    }
    for invalid:[Float] in [[1,0],[0,Float.nan,0],[0,0,Float.greatestFiniteMagnitude]] {
        try requireProof((try? ProofPixels.difference([0,0,0],invalid))==nil,"Invalid or unrepresentable Lab differences reached the highlight bins.")
    }
    let header=ProfileMeasurements.header(Data("CTI3\nTARGET_INSTRUMENT \"Test instrument\"\nBEGIN_DATA_FORMAT\nbroken\n".utf8))
    try requireProof(header.first?.1=="Test instrument","Reading the header required a full table or spectral conversion.")
    let scratch=url("Scratch")
    try fm.createDirectory(at:scratch,withIntermediateDirectories:false)
    let archive=OpenWork(record:WorkRecord(name:"Comparison",files:[WorkFile(id:image,path:source.lastPathComponent),WorkFile(id:target,path:profile.lastPathComponent)],proofPair:pair),urls:[image:source,target:profile])
    var tested=pair
    tested.points=[.init(x:0,y:0),.init(x:1,y:0)]
    let profileFile=archive.record.files[1]
    let report=try TransitionReport(archive,pair:tested,files:[profileFile,profileFile],selection:nil,job:TaskJournal("Checking samples"),progress:Progress(totalUnitCount:3))
    try requireProof(report.outputs.count==2 && report.outputs.allSatisfy{$0.display.rows.count==2} && report.analysis.samples.count==2,"Prediction analysis lost a pane or fabricated neighbors.")
    try verifyFitEvidence(archive,pair:tested,profile:profileFile,icc:icc,readings:url("Paper.ti3"),in:scratch)
    let canceled=Progress(totalUnitCount:3);canceled.cancel()
    try requireProof((try? TransitionReport(archive,pair:tested,files:[profileFile,profileFile],selection:nil,job:TaskJournal("Canceling"),progress:canceled))==nil,"Canceled inspection published a result.")
    try pair.protectInputs(archive,in:scratch)
    var asset=ProofScopeArchive.Asset(profile,icc.digest),verified=Set<URL>()
    try asset.keep(in:scratch,verified:&verified)
    let owner=UUID()
    let stored=ProofScopeArchive.Side(asset:asset,intent:.relative,bpc:false,paper:false,occurrence:target,projectID:owner,printCalibration:stage)
    let copy=try stored.verifiedCopy(asset,in:scratch)
    guard var live=ProfileCatalog.entry(profile,source:.project,origin:"Project",occurrence:target) else{throw WorkError("Printer fixture is missing.")}
    live.projectID=owner;live.printCalibration=stage
    try requireProof(copy.matchesProof(live),"The exact original was not recognized.")
    struct OldOutputs:Encodable {let sides:[Int:[ProofPair.PrintUse]]}
    let oldOutputs=try JSONEncoder().encode(OldOutputs(sides:[0:[directA],1:[directB]]))
    var previous=try JSONDecoder().decode(ProofPair.OutputHistory.self,from:oldOutputs)
    previous.resolveLegacy(using:[copy,nil])
    previous.resolveLegacy(using:[nil,copy])
    try requireProof(previous.choices(for:pair,side:0,revision:live.proofRevision)==[directA] &&
                     previous.choices(for:pair,side:0,revision:revision).isEmpty &&
                     previous.choices(for:pair,side:1,revision:copy.proofRevision).isEmpty,
                     "An older receipt lost its saved side or followed an unrelated selection.")
    var loose=live;loose.occurrence=nil;loose.projectID=nil
    var another=loose;another.url=profileLink
    guard case let .file(key)=loose.proofRevision else{throw WorkError("Missing loose file identity.")}
    let looseSide=ProofScopeArchive.Side(asset:asset,intent:.relative,bpc:false,paper:false,printCalibration:stage,originalFile:key)
    let reopenedLoose=try looseSide.verifiedCopy(asset,in:scratch)
    var looseHistory=ProofPair.OutputHistory()
    looseHistory.remember([0:directA],for:[loose.proofRevision])
    try requireProof(looseHistory.choices(for:pair,side:0,revision:reopenedLoose.proofRevision)==[directA] &&
                     looseHistory.choices(for:pair,side:0,revision:another.proofRevision).isEmpty,
                     "A loose ICC lost its receipt on reopen or shared it with another path.")
    var changed=live,missing=live,basis=live,unrelated=live,installed=live
    changed.digest=modified.digest;missing.fileIssue="Offline"
    basis.basis=ProfileBasis(illuminant:"D65",observer:"1931_2");unrelated.projectID=UUID()
    installed.occurrence=nil;installed.projectID=nil
    var differentMode=live;differentMode.measurementMode="M2"
    var knownBasis=live;knownBasis.basis = .standard
    try requireProof(![changed,missing,basis,unrelated,installed,differentMode,knownBasis].contains(where:copy.matchesProof),"A different printer, basis or occurrence replaced an archived proof.")
    try requireProof(ProfileCatalog.distinct([missing,installed,copy]).count==3,"A missing occurrence or installed duplicate hid a verified archive.")
    for angle in [1,6] {
        try writeProofFixture(source,orientation:angle,spaceName:CGColorSpace.displayP3)
        let recovered=try pair.recoveringInputs(archive,in:scratch)
        try requireProof(try OpenWork.stream(recovered.urls[image]!).digest==pair.imageDigest && recovered.record.proofPair?.observation==pair.observation,"Replacing artwork orphaned pending observations.")
    }
    try fm.moveItem(at:profile,to:url("Moved.icc"))
    try fm.copyItem(at:url("Modified.icc"),to:profile)
    try requireProof((try? live.verifiedICC())==nil && (try? copy.verifiedICC())?.digest==icc.digest,"The first selection accepted substituted bytes or lost the saved profile.")
    try requireProof(try OpenWork.stream(output.appendingPathComponent("Profile A.icc")).digest==icc.digest && OpenWork.stream(output.appendingPathComponent("Source/Linked image.tif")).digest==pair.imageDigest,"An exported symlink still depended on its original.")
}

private func verifyFitEvidence(_ archive:OpenWork,pair:ProofPair,profile:WorkFile,icc:WorkICC,readings:URL,in root:URL)throws {
    var base=archive
    let duplicate=root.appendingPathComponent("Copy.ti3")
    try FileManager.default.copyItem(at:readings,to:duplicate)
    let fit=base.add(readings),copy=base.add(duplicate),table=try WorkTable.read(duplicate)[0]
    base.record.a=profile.id;base.record.buildInputs[profile.id.uuidString]=fit.id;base.record.checked=Date()
    let mismatch=PatchOrigin(kind:.mismatch,reference:"Different paper")
    let cases:[(String,WorkFile,Bool,PatchOrigin?)]=[("Matching copy",copy,false,nil),("Comparison only",copy,true,nil),("Different print",fit,false,mismatch)]
    for (name,evidence,comparisonOnly,origin) in cases {
        var work=base
        work.record.evidence=evidence.id
        if comparisonOnly {work.record.fileSources=[evidence.id.uuidString:ProjectFileSource(comparisonOnly:true)]}
        if let origin {work.record.evidenceOrigins=[profile.id.uuidString+"/"+evidence.id.uuidString+"/0":origin]}
        let excluded=comparisonOnly || origin != nil,count=excluded ? 0:table.rows.count
        guard let display=try WorkInspector.readingsCheck(work,files:[profile],profiles:[icc],readings:(evidence,table,0),association:nil),
              let column=display.fields.firstIndex(of:"A · ΔE00"),display.rows.count==table.rows.count,
              display.rows.allSatisfy({excluded ? $0[column]=="—":Double($0[column]) != nil}) else{throw WorkError(name+" displayed incorrect fit errors.")}
        let report=try TransitionReport(work,pair:pair,files:[profile,profile],selection:nil,job:TaskJournal(name),progress:Progress(totalUnitCount:3))
        try requireProof(report.outputs.allSatisfy{$0.support.count==count && ($0.issue != nil)==excluded},name+" supplied incorrect proof support.")
        let saved=root.appendingPathComponent(name+".lightpresswork")
        try work.keep(to:saved,staging:root.appendingPathComponent(name+" staging"),progress:Progress())
        guard let result=try OpenWork.package(saved).record.checks?.first,result.count==count,result.excludedCount==table.rows.count-count,
              (result.origin?.kind == .mismatch)==excluded,(result.maximum==nil)==excluded,
              result.populations?.map(\.population)==(excluded ? []:[.fit]) else{throw WorkError(name+" saved incorrect fit totals.")}
    }
}

/// Keeps the last readable ArgyllCMS training tag, however often a damaged table repeats it
private func verifyRepeatedTrainingTags()throws {
    let base=try Data(contentsOf:URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/sRGB Profile.icc"))
    func word(_ i:Int)->Int {base[i..<i+4].reduce(0){$0*256+Int($1)}}
    func bytes(_ value:Int)->Data {withUnsafeBytes(of:UInt32(value).bigEndian){Data($0)}}
    /// Each entry names a body by its index
    func profile(_ entries:[Int],_ bodies:[Data])throws->WorkICC {
        let count=word(128),shift=entries.count*12
        var table=bytes(count+entries.count),starts=[Int](),end=base.count+shift
        for i in 0..<count {
            let t=132+i*12
            table += base[t..<t+4]+bytes(word(t+4)+shift)+base[t+8..<t+12]
        }
        for body in bodies {starts.append(end);end+=body.count}
        for i in entries {table += Data("targ".utf8)+bytes(starts[i])+bytes(bodies[i].count)}
        var header=base.prefix(128)
        header.replaceSubrange(0..<4,with:bytes(end));header.replaceSubrange(84..<100,with:Data(count:16))
        return try WorkICC(data:header+table+base.dropFirst(132+count*12)+bodies.reduce(Data(),+),fallbackName:"Repeated training")
    }
    func text(_ value:String)->Data {Data("text\0\0\0\0".utf8)+Data(value.utf8)}
    let mixed=try profile([0,1,2],[text("First\0\0\0"),text("La\0st\0\0"),Data("data\0\0\0\0Other\0\0\0".utf8)])
    try requireProof(mixed.training==Data("La\0st".utf8) && mixed.tags.filter{$0.signature=="targ"}.count==3,"The profile did not keep its last readable training data.")
    let started=Date(),zeros=try profile(Array(repeating:0,count:2000),[text(String(repeating:"\0",count:200_000))])
    let seconds=Date().timeIntervalSince(started)
    try requireProof(zeros.training==Data() && seconds<2,"Repeated training tags held the profile for \(seconds) seconds.")
}

private func verifyProofArchives(in root:URL)throws {
    let fm=FileManager.default,a=root.appendingPathComponent("Project A"),b=root.appendingPathComponent("Project B")
    for url in [a,b] {try fm.createDirectory(at:url,withIntermediateDirectories:false)}
    let file=root.appendingPathComponent("Source.tif")
    try writeProofFixture(file)
    let asset=ProofScopeArchive.Asset(file,try OpenWork.stream(file).digest)
    let source=ProofScopeArchive.Source(asset:asset,crop:nil,pins:[.init(x:0,y:0)],marks:[],selectedPin:0,selectedMark:nil,assignedSRGB:false,framing:nil)
    let side=ProofScopeArchive.Side(asset:nil,intent:.relative,bpc:false,paper:false)
    do {
        let locked=root.appendingPathComponent("Locked.tif"),project=root.appendingPathComponent("Locked artwork")
        try writeProofFixture(locked)
        try fm.setAttributes([.immutable:true],ofItemAtPath:locked.path)
        defer{try? fm.setAttributes([.immutable:false],ofItemAtPath:locked.path)}
        var kept=source;kept.asset = .init(locked,asset.digest)
        var work=ProofScopeArchive(version:1,source:kept,artwork:nil,ramps:nil,sides:[side,side],presentation:.init(),view:0,tool:"pan",overlay:nil)
        let saved=Result{try work.write(project)}
        let found=(fm.enumerator(at:ProofScopeArchive.folder(project),includingPropertiesForKeys:nil)?.allObjects as? [URL] ?? [])
        let copies=found.filter{$0.pathExtension=="tif"},staged=found.filter{$0.lastPathComponent.hasPrefix(".incoming-")}
        let immutable=try copies.map{try fm.attributesOfItem(atPath:$0.path)[.immutable] as? Bool ?? false}
        for url in found {try? fm.setAttributes([.immutable:false],ofItemAtPath:url.path)}
        try requireProof((try? saved.get()) != nil && staged.isEmpty && immutable==[false],"Artwork locked in Finder was not saved with its proof · \(saved) · \(staged.count) hidden copies.")
        try requireProof(try fm.attributesOfItem(atPath:locked.path)[.immutable] as? Bool==true && ProofScopeArchive.open(project)?.source.pins==source.pins,"Saving a proof unlocked the original artwork or lost its samples.")
    }
    var archive=ProofScopeArchive(version:1,source:source,artwork:source,ramps:nil,sides:[side,side],presentation:.init(),view:0,tool:"pan",overlay:nil)
    let writer=ProofScopeWriter(),blocked=ProofScopeArchive.folder(a)
    let empty=ProofScopeArchive.Source(asset:nil,crop:nil,pins:[],marks:[],selectedPin:nil,selectedMark:nil,assignedSRGB:false,framing:nil)
    let pristine=root.appendingPathComponent("Pristine")
    var blank=ProofScopeArchive(version:1,source:empty,artwork:nil,ramps:empty,sides:[side,side],presentation:.init(),view:1,tool:"Select",overlay:.init())
    func manifest(_ project:ProfileProject,at url:URL)throws {
        try fm.createDirectory(at:url,withIntermediateDirectories:true)
        try JSONEncoder().encode(project).write(to:url.appendingPathComponent("project.json"),options:.atomic)
    }
    let firstWorkspace=ProofWorkspace(UUID(),a),secondWorkspace=ProofWorkspace(UUID(),b),emptyWorkspace=ProofWorkspace(UUID(),pristine)
    for current in [firstWorkspace,secondWorkspace,emptyWorkspace] {try manifest(ProfileProject(id:current.id),at:current.folder)}
    try blank.write(pristine)
    try requireProof(!blank.hasWork && !writer.hasWork(in:emptyWorkspace) && !writer.hasWork(in:firstWorkspace),"A pristine proof or empty folder counted as work.")
    var marked=blank
    marked.ramps = .init(asset:nil,crop:nil,pins:[.init(x:1,y:2)],marks:[],selectedPin:0,selectedMark:nil,assignedSRGB:false,framing:nil)
    let received=root.appendingPathComponent("Active folder"),relocated=root.appendingPathComponent("Located folder")
    let owner=ProfileProject(id:UUID(),unfiled:true),replacementProject=ProfileProject(id:UUID())
    let unfiled=ProofWorkspace(owner.id,received),later=ProofWorkspace(replacementProject.id,received)
    try manifest(owner,at:received)
    writer.schedule(marked,in:unfiled)
    try fm.moveItem(at:received,to:relocated)
    try manifest(replacementProject,at:received)
    try blank.write(received)
    let other=ProofScopeArchive.folder(received).appendingPathComponent("Workspace.json")
    let original=try Data(contentsOf:other)
    let rejected=(try? writer.flush(unfiled))==nil
    try requireProof(try rejected && Data(contentsOf:other)==original,"Saving Current Work replaced another project’s proof at a reused path.")
    try requireProof((try? writer.requireSavedBeforeRestore(owner.id))==nil,"Restoring a backup could overwrite unsaved proof work at the same address.")
    try writer.requireSavedBeforeRestore(later.id)
    writer.schedule(archive,in:later)
    try writer.flush(later)
    let laterData=try Data(contentsOf:other)
    let opening=try ProjectOpening(later.id,in:received,title:"Replacement",revisions:false,loadProof:true,activity:TaskJournal("Checking proof"))
    try opening.requireCurrent(at:received)
    guard let prepared=opening.proof,prepared.current(in:later),!prepared.current(in:unfiled) else{
        throw WorkError("The project opening check did not verify the saved proof against its own folder.")
    }
    let artwork=try asset.url(in:ProofScopeArchive.folder(received))
    try Data(contentsOf:artwork).write(to:artwork,options:.atomic)
    try requireProof(!prepared.current(in:later),"A replaced proof file bypassed verification after the project finished loading.")
    try requireProof(try laterData != original && ProofScopeArchive.open(received)?.source.pins==source.pins && (try? writer.flush(nil))==nil,"A new project cleared a failed save from the previous occupant of its folder.")
    writer.relocate(owner.id,from:received,to:relocated)
    try writer.flush(nil)
    try requireProof(try ProofScopeArchive.open(relocated)?.ramps?.pins==marked.ramps?.pins && Data(contentsOf:other)==laterData,"Locate lost Current Work’s unsaved marks or overwrote a different project.")
    try writer.requireSavedBeforeRestore(owner.id)
    for same in [true,false] {
        let saved=ProfileProject(id:UUID())
        let prior=root.appendingPathComponent("Prior "+saved.id.uuidString)
        let recovered=same ? prior:root.appendingPathComponent("Restored "+saved.id.uuidString)
        let offline=root.appendingPathComponent("Offline "+saved.id.uuidString)
        try manifest(saved,at:prior)
        writer.schedule(marked,in:ProofWorkspace(saved.id,prior))
        try fm.moveItem(at:prior,to:offline)
        try requireProof((try? writer.requireSavedBeforeRestore(saved.id))==nil,"Recovery accepted a scheduled proof for a disconnected project.")
        writer.relocate(saved.id,from:prior,to:offline)
        try writer.flush(nil)
        try writer.requireSavedBeforeRestore(saved.id)
        try manifest(saved,at:recovered)
        var backup=marked
        backup.ramps = .init(asset:nil,crop:nil,pins:[.init(x:7,y:8)],marks:[],selectedPin:0,selectedMark:nil,assignedSRGB:false,framing:nil)
        try backup.write(recovered,owner:saved.id)
        let reading=try ProjectOpening(saved.id,in:recovered,title:saved.title,revisions:false,loadProof:true,activity:TaskJournal("Restore proof"))
        try writer.flush(nil)
        try requireProof(try reading.proof?.archive.ramps?.pins==backup.ramps?.pins &&
                         ProofScopeArchive.open(recovered)?.ramps?.pins==backup.ramps?.pins &&
                         ProofScopeArchive.open(offline)?.ramps?.pins==marked.ramps?.pins,
                         "Recovery leaked an earlier proof into the replacement project.")
    }
    print("Verified unsaved-proof protection and distinct pins in same-path and relocated project restores.")
    writer.schedule(marked,in:emptyWorkspace)
    try requireProof(writer.hasWork(in:emptyWorkspace) && !ProofScopeArchive.hasSavedWork(in:pristine),"A pending proof pin was missed before autosave.")
    let submit=writer.prepareFlush(emptyWorkspace)
    try requireProof(writer.hasWork(in:emptyWorkspace),"A submitted proof vanished during autosave.")
    try submit()
    try requireProof(ProofScopeWriter().hasWork(in:emptyWorkspace),"A retained ramp pin was missed after relaunch.")
    writer.schedule(blank,in:emptyWorkspace);try writer.flush(emptyWorkspace)
    try requireProof(!writer.hasWork(in:emptyWorkspace),"Clearing the last pin left the project occupied.")
    var profileOnly=blank;profileOnly.sides[0].asset=asset
    try requireProof(profileOnly.hasWork,"A selected profile was lost on a built-in ramp.")
    let unreadable=ProofScopeArchive.folder(pristine).appendingPathComponent("Workspace.json")
    try Data([0]).write(to:unreadable,options:.atomic)
    try requireProof(writer.hasWork(in:emptyWorkspace),"A damaged proof could be replaced as blank.")
    do{
        _=try ProofScopeArchive.open(pristine)
        throw WorkError("An unreadable proof opened.")
    }catch{
        try requireProof(error.localizedDescription.contains(unreadable.path),"A damaged proof omitted its workspace path.")
    }
    try fm.removeItem(at:unreadable)
    try fm.createSymbolicLink(at:unreadable,withDestinationURL:root.appendingPathComponent("Missing proof"))
    try requireProof(writer.hasWork(in:emptyWorkspace) && (try? blank.write(pristine))==nil,"A dangling workspace link could be replaced as blank.")
    try fm.removeItem(at:unreadable)
    let alias=root.appendingPathComponent("Other proof")
    try fm.createDirectory(at:alias,withIntermediateDirectories:false)
    try fm.createSymbolicLink(at:ProofScopeArchive.folder(alias),withDestinationURL:ProofScopeArchive.folder(pristine))
    try blank.write(pristine)
    try requireProof(writer.hasWork(in:ProofWorkspace(UUID(),alias)) && (try? ProofScopeArchive.open(alias))==nil,"A linked proof directory was followed outside the project.")
    let offline=root.appendingPathComponent("Offline proof"),retry=root.appendingPathComponent("Retry proof",isDirectory:false)
    let disconnected=ProofWorkspace(UUID(),offline),connected=ProofWorkspace(disconnected.id,retry)
    writer.schedule(marked,in:disconnected)
    try requireProof((try? writer.flush(disconnected))==nil,"An offline folder was recreated on save.")
    writer.relocate(disconnected.id,from:offline,to:retry)
    try manifest(ProfileProject(id:disconnected.id),at:retry)
    writer.schedule(blank,in:connected);try writer.flush(nil)
    try requireProof(!writer.hasWork(in:connected) && (try? ProofScopeArchive.open(retry))?.hasWork==false,"A retry at the new path overwrote a newer edit.")
    do {
        let gone=ProofWorkspace(UUID(),root.appendingPathComponent("Deleted project")),present=ProofWorkspace(UUID(),root.appendingPathComponent("Present project"))
        try manifest(ProfileProject(id:present.id),at:present.folder)
        let leaving=ProofScopeWriter()
        leaving.schedule(marked,in:gone)
        try requireProof((try? leaving.flush(nil))==nil && (try? leaving.flush(nil))==nil && leaving.hasWork(in:gone),"A proof whose project was deleted stopped reporting its failed save.")
        leaving.schedule(marked,in:present)
        try requireProof((try? leaving.flush(nil))==nil && leaving.hasWork(in:gone),"Saving another project’s proof forgot a failed save.")
        try requireProof(try ProofScopeArchive.open(present.folder)?.ramps?.pins==marked.ramps?.pins,"A failed save lost another project’s proof.")
    }
    do {
        let place=ProofWorkspace(UUID(),root.appendingPathComponent("Late failure")),late=ProofScopeWriter()
        var reports=0
        late.failed={_,_ in reports+=1}
        func deliver()throws {
            var delivered=false
            DispatchQueue.main.async{delivered=true}
            let deadline=Date()+10
            while !delivered,Date()<deadline {RunLoop.current.run(mode:.default,before:Date()+0.01)}
            try requireProof(delivered,"The queued save reports were not delivered.")
        }
        late.schedule(marked,in:place)
        try requireProof((try? late.flush(nil))==nil,"A proof saved into a missing folder.")
        try deliver()
        try requireProof(reports==1,"A failed proof save was not reported.")
        late.schedule(marked,in:place)
        try requireProof((try? late.flush(nil))==nil,"A proof saved into a missing folder.")
        late.schedule(marked,in:place)
        try deliver()
        try requireProof(reports==1,"An earlier failed save was reported after a newer one was waiting.")
        try requireProof((try? late.flush(nil))==nil,"A proof saved into a missing folder.")
        try deliver()
        try requireProof(reports==2,"A newer save that also failed was not reported.")
        late.schedule(marked,in:place)
        try requireProof((try? late.flush(nil))==nil,"A proof saved into a missing folder.")
        try manifest(ProfileProject(id:place.id),at:place.folder)
        try late.flush(nil);try deliver()
        try requireProof(reports==2,"A failed save was reported after its retry succeeded.")
    }
    try Data([1]).write(to:blocked)
    writer.schedule(archive,in:firstWorkspace);writer.schedule(archive,in:secondWorkspace)
    try writer.flush(secondWorkspace)
    try requireProof(try ProofScopeArchive.open(b)?.source.pins==source.pins,"B failed to save while A was blocked.")
    try requireProof((try? writer.flush(nil))==nil,"A failed save in another project was forgotten.")
    try fm.removeItem(at:blocked)
    try requireProof(writer.hasWork(in:firstWorkspace) && !ProofScopeArchive.hasSavedWork(in:a),"A failed save was treated as blank before retry.")
    try writer.flush(nil)
    try requireProof(try ProofScopeArchive.open(a)?.source.pins==source.pins,"Retry discarded A’s last snapshot.")
    let held=try asset.url(in:blocked)
    var invalid=archive
    invalid.source = .init(asset:asset,crop:nil,pins:[],marks:[.init(kind:.line,from:.init(x:0,y:0),to:.init(x:Int.max,y:1),count:2)],selectedPin:nil,selectedMark:0,assignedSRGB:false,framing:nil)
    try requireProof((try? invalid.write(a))==nil && (try? ProofScopeArchive.open(a))?.source.pins==source.pins,"Malformed drawing geometry replaced the last readable workspace.")
    var bad=ProofPresentation();bad.split=1e18
    invalid=ProofScopeArchive(version:1,source:source,artwork:nil,ramps:nil,sides:[side,side],presentation:bad,view:0,tool:"pan",overlay:nil)
    try requireProof((try? invalid.write(a))==nil && (try? ProofScopeArchive.open(a))?.source.pins==source.pins,"Invalid proof settings replaced the last readable workspace.")
    try Data([1,2,3]).write(to:held,options:.atomic)
    try archive.write(a)
    try requireProof(try ProofScopeArchive.open(a)?.source.asset?.digest==asset.digest,"A damaged copy survived saving.")
    let copies=try fm.contentsOfDirectory(atPath:held.deletingLastPathComponent().path)
    try requireProof(copies.contains{$0.hasPrefix("Previous-")},"The damaged copy was overwritten without a backup.")
    try fm.removeItem(at:held);try fm.createDirectory(at:held,withIntermediateDirectories:false)
    try requireProof((try? archive.write(a))==nil,"Saving accepted a directory in place of artwork.")
    let moved=root.appendingPathComponent("Renamed")
    writer.schedule(archive,in:secondWorkspace)
    try fm.moveItem(at:b,to:moved)
    try requireProof((try? writer.flush(secondWorkspace))==nil && !fm.fileExists(atPath:b.path),"A late save recreated a departed project.")
    writer.relocate(secondWorkspace.id,from:b,to:moved)
    try requireProof(!writer.hasWork(in:secondWorkspace) && writer.hasWork(in:ProofWorkspace(secondWorkspace.id,moved)),"A failed proof stayed associated with its old folder.")
    try writer.flush(nil)
    try requireProof(try ProofScopeArchive.open(moved)?.source.pins==source.pins && !fm.fileExists(atPath:b.path),"Renaming a project left a pending save at the departed path.")
    let folder=ProofScopeArchive.folder(moved)
    archive.ramps=empty;archive.source=empty
    try requireProof(archive.hasWork,"A retained artwork proof was treated as blank while viewing ramps.")
    writer.schedule(archive,in:ProofWorkspace(secondWorkspace.id,moved));try writer.flush(ProofWorkspace(secondWorkspace.id,moved))
    func inspect(_ live:Set<String>=[])throws->ProofStorage {
        try ProofStorage(project:moved,packages:[],live:live)
    }
    try requireProof(try inspect().unused.isEmpty,"Switching to ramps abandoned the retained artwork.")
    let before=try Data(contentsOf:folder.appendingPathComponent("Workspace.json"))
    archive.source=source;archive.artwork=nil
    try archive.write(moved)
    let replacement=root.appendingPathComponent("Replacement.tif")
    try writeProofFixture(replacement,orientation:6)
    let hash=try OpenWork.stream(replacement).digest
    archive.source.asset = .init(replacement,hash)
    try archive.write(moved)
    let old=try asset.url(in:folder),parent=old.deletingLastPathComponent(),backup=parent.appendingPathComponent("Previous-raw.tif")
    try fm.copyItem(at:old,to:backup)
    let external=parent.appendingPathComponent("Unknown.tif")
    try fm.createSymbolicLink(at:external,withDestinationURL:file)
    let recovery=folder.appendingPathComponent("Workspace-Recovered.json")
    try before.write(to:recovery)
    try requireProof(try inspect().unused.isEmpty,"An old workspace recovery file lost its artwork.")
    try fm.removeItem(at:recovery)
    try requireProof(try inspect([asset.digest]).unused.isEmpty,"A live draft lost its artwork.")
    let initial=try inspect()
    try requireProof(initial.unused.map(\.url.resolvedPath)==[old.resolvedPath] && initial.bytes>initial.unusedBytes,"Cleanup selected live assets, a link or a recovery copy.")
    let package=moved.appendingPathComponent("Validation/Check.lightpresswork")
    try fm.createDirectory(at:package,withIntermediateDirectories:true)
    let testSide=ProofSide(file:UUID(),digest:"unused",intent:.relative)
    let pair=ProofPair(image:UUID(),imageDigest:asset.digest,sourceTag:"RGB",sourceProfileDigest:"unused",crop:.init(x:0,y:0,width:4,height:2),a:testSide,b:testSide,compensation:false,simulatePaper:false)
    let record=WorkRecord(name:"Protected comparison",proofPair:pair)
    try JSONEncoder().encode(record).write(to:package.appendingPathComponent("work.json"))
    let protected=try inspect()
    var removed=false
    try requireProof(protected.unused.isEmpty && (try? initial.remove(rechecking:protected){_ in removed=true})==nil && !removed,"A saved comparison created after review was ignored.")
    try fm.removeItem(at:package)
    let reviewed=try inspect()
    try reviewed.remove(rechecking:inspect()){try fm.moveItem(at:$0,to:root.appendingPathComponent("Recovered old copy.tif"))}
    try requireProof(!fm.fileExists(atPath:old.path) && fm.fileExists(atPath:backup.path) && fm.fileExists(atPath:file.path) && (try? ProofScopeArchive.open(moved))?.source.asset?.digest==hash,"Cleanup damaged a protected file or active proof.")
}

/// Samples the untagged PNG and printer profile that the earlier checks leave in the folder
private func verifyAssignedSampling(in root:URL)throws {
    let artwork=try PatchImageInput(root.appendingPathComponent("Invalid 0.png"),expected:nil),printer=try WorkICC(root.appendingPathComponent("Paper.icc"))
    let pins=[ProofPoint(x:0,y:0),ProofPoint(x:1,y:0)],recipe=PatchImageInfo.Printer(name:printer.name,digest:printer.digest,side:nil,intent:.relative,bpc:false)
    func sample(_ assign:Bool)throws->PatchSource {
        try artwork.samples(name:"Untagged",editing:nil,drawings:.init(crop:artwork.original.full,pins:pins,marks:[]),requested:2,mode:.printer,
                            assignSRGB:assign,printer:recipe,profile:printer,cancelled:{false}).0
    }
    do {
        _=try sample(false)
        throw WorkError("Untagged artwork was converted without confirmation.")
    }catch{try requireProof(error.localizedDescription.contains("Confirm the sRGB assignment"),error.localizedDescription)}
    let confirmed=try sample(true)
    try requireProof(confirmed.rows.map(\.point)==pins && confirmed.image?.assignedSRGB==true,"Confirmed sRGB artwork could not be sampled for a printer.")
}

private func verifyPNGDeclarations(in root:URL)throws {
    func compressed(_ data:Data)throws->Data {
        var count=compressBound(UInt(data.count)),bytes=[UInt8](repeating:0,count:Int(count))
        let result=data.withUnsafeBytes{compress(&bytes,&count,$0.bindMemory(to:UInt8.self).baseAddress,UInt(data.count))}
        guard result==Z_OK else{throw WorkError("Unable to create a PNG test fixture.")}
        return Data(bytes.prefix(Int(count)))
    }
    func u32(_ n:UInt32)->Data{withUnsafeBytes(of:n.bigEndian){Data($0)}}
    func chunk(_ name:String,_ data:Data)->Data {
        let part=Data(name.utf8)+data
        let checksum=part.withUnsafeBytes{crc32(0,$0.bindMemory(to:UInt8.self).baseAddress,UInt32(part.count))}
        return u32(UInt32(data.count))+part+u32(UInt32(checksum))
    }
    func icc(_ data:Data)throws->Data{chunk("iCCP",try Data("Artwork\0\0".utf8)+compressed(data))}
    func alphaImage(_ name:String,_ gray:Bool,_ values:[UInt8])throws->OriginalProofImage {
        let color:CFString=gray ? CGColorSpace.genericGrayGamma2_2:CGColorSpace.sRGB
        guard let space=CGColorSpace(name:color)?.copyICCData() else{throw WorkError("Missing test profile.")}
        let width=UInt32(values.count/(gray ? 2:4)),url=root.appendingPathComponent(name+".png")
        let start=Data([137,80,78,71,13,10,26,10])+chunk("IHDR",u32(width)+u32(1)+Data([8,gray ? 4:6,0,0,0]))
        let end=try chunk("IDAT",compressed(Data([0]+values)))+chunk("IEND",Data())
        try (start+icc(space as Data)+end).write(to:url)
        return try OriginalProofImage(url)
    }
    let gray=try alphaImage("Gray",true,[40,255,84,128,144,0]),points=(0..<3).map{ProofPoint(x:$0,y:0)}
    let samples=try gray.nativeSamples(points)
    try requireProof(samples.count==3 && samples.allSatisfy{$0.channels.count==1} && abs(samples[0].channels[0]-40.0/255)<0.005 &&
                     abs(samples[1].channels[0]-84.0/255)<0.01 && abs(samples[1].alpha-128.0/255)<0.005 && samples[2].alpha==0 &&
                     gray.pointReader()(points[1])?.channels==samples[1].channels,"Tagged gray alpha samples or pointer lost the native channels.")
    let red=try alphaImage("Red",false,[255,0,0,0, 255,0,0,64, 255,0,0,128, 255,0,0,192, 255,0,0,255, 255,0,0,255])
    let original=try red.automaticPoints(in:red.full,excluding:[],count:6)
    let printed=try red.automaticPoints(in:red.full,excluding:[],count:6,compositeOnWhite:true)
    let prior=try red.automaticPoints(in:red.full,excluding:[points[1]],count:6,compositeOnWhite:true)
    try requireProof(original.count==1 && printed.count==4 && prior.count==3 && !prior.contains(points[1]) && !printed.contains(points[0]),"Printer RGB collapsed an opacity ramp or ignored its exclusions.")
    let panel=ProofSamplePanelModel()
    panel.entries=[samples[0]];panel.allEntries=samples
    try requireProof(panel.targetCount==2 && panel.entries.count==1,"The target count reflects only the selection or includes transparent pixels.")
    let start=Data([137,80,78,71,13,10,26,10])+chunk("IHDR",u32(2)+u32(1)+Data([8,2,0,0,0]))
    let end=try chunk("IDAT",compressed(Data([0,12,23,34,56,78,90])))+chunk("IEND",Data())
    func file(_ name:String,_ tags:Data)throws->URL {
        let path=root.appendingPathComponent(name+".png")
        try (start+tags+end).write(to:path,options:.atomic);return path
    }
    let srgb=chunk("sRGB",Data([0])),invalid=try icc(Data("broken".utf8))
    let bad=[Data(),try icc(Data()),invalid,chunk("cICP",Data([255,255,0,1])),chunk("cICP",Data([12,13,1,1]))]
    for (index,tags) in bad.enumerated(){
        let url=try file("Invalid \(index)",tags)
        try requireProof((try? OriginalProofImage(url))==nil,"PNG \(index) used decoder fallback as a verified profile.")
        try requireProof(try OriginalProofImage(url,assumeSRGB:true).assignedSRGB,"An unverified PNG skipped explicit assignment.")
    }
    let gamma=try file("Gamma only",chunk("gAMA",u32(100_000)))
    let whole=try ProofPixels(gamma,assumeSRGB:true),cropped=try ProofPixels(gamma,crop:whole.artwork.full,assumeSRGB:true)
    func colors(_ pixels:ProofPixels)->[UInt8] {pixels.bytes.enumerated().compactMap{$0.offset%4==3 ? nil:$0.element}}
    try requireProof(colors(whole)==[12,23,34,56,78,90] && colors(cropped)==colors(whole),"An assigned PNG’s uncropped proof changed its stored values · \(colors(whole)) · \(colors(cropped)).")
    for (name,space,tags) in [("sRGB",CGColorSpace.sRGB,srgb),("Display P3",CGColorSpace.displayP3,chunk("cICP",Data([12,13,0,1]))),("Fallback",CGColorSpace.sRGB,invalid+srgb)] {
        guard let expected=CGColorSpace(name:space)?.copyICCData() else{throw WorkError("Missing PNG control space.")}
        for (suffix,chunk) in [("",tags),(" ICC",try icc(expected as Data))] {
            let image=try OriginalProofImage(file(name+suffix,chunk))
            try requireProof(!image.assignedSRGB && image.space==CGColorSpace(name:space),"Incorrect PNG declaration for "+name+suffix)
        }
    }
}
