import Foundation
import CoreGraphics

private func checkColor(_ ok:Bool,_ message:String)throws {
    if !ok {throw WorkError("Color verification · "+message)}
}

func verifyColorSafety(in folder:URL)throws {
    let reference=try WorkICC(URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/sRGB Profile.icc"))
    for n in [12,19,20,150] {
        let group=PatchGroupStats(population:.fresh,count:n,median:1,percentile95:2,maximum:2,worstRow:0)
        try checkColor(group.displayPercentile95==(n<20 ? nil:2) && group.percentile95==2,"95th-percentile display for \(n) fresh checks")
        let rows=(0..<n).map{String($0+1)+" "+String(Double($0)/2)+" 10 20 50 0 0"}
        let table=Data((["CTI3","DEVICE_CLASS OUTPUT","COLOR_REP RGB_LAB","NUMBER_OF_FIELDS 7","BEGIN_DATA_FORMAT","SAMPLE_ID RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B","END_DATA_FORMAT","NUMBER_OF_SETS \(n)","BEGIN_DATA"]+rows+["END_DATA",""]).joined(separator:"\n").utf8)
        let parsed=try WorkTable.read(table)[0]
        let paired=SharedPatches(now:parsed,earlier:parsed)
        let comparison=ReadingComparison.ResultRow(candidate:UUID(),condition:"M1",method:"Matched",pairs:paired?.pairs ?? [],p95:paired?.p95)
        try checkColor(comparison.displayedP95==(n<20 ? nil:0) && comparison.p95==0,"percentile in comparison grid and CSV for \(n) patches")
        let embedded=ProfileMeasurements(reference,training:table)
        try checkColor(embedded?.fit != nil && embedded?.fitLine.contains("95% ")==(n>=20),"95th-percentile display for \(n) embedded patches")
        try checkColor(paired?.pairs.count==n && paired?.summary(conditions:(nil,nil)).contains("95% within")==(n>=20),"95th-percentile display for \(n) shared patches")
    }
    let root=folder.appendingPathComponent("Color "+UUID().uuidString)
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
    try verifyCGATSValues(in:root)
    try verifyReadingIntegrity(in:root)
    try verifyColorInputs(in:root)
    try verifyPatchInputs(at:root)
    try Explorer.verifyBuildArguments(in:root)
    try verifyJoinedCuts(in:root.appendingPathComponent("Cuts"),includingInspector:false)
    try verifyDeliveredCodes(in:root)
    try verifySpectralEvidence(in:root)
    try verifyProofNeutrals(in:root)
    try verifyColorMapping(in:root)
    try verifyBuildTranscript(in:root)
    try verifyRefinementInputs()
    try verifyProfileChoices(in:root)
    try verifyGamutSemantics()
    try verifyJoinedSources(in:root)
    try verifyUndatedSave(in:root)
    try verifyInspectionModels(in:root)
    try verifyRepeatCalculations()
    try verifyAveragingTolerance(in:root)
    try verifyCandidateOrigin()
}

private func verifyAveragingTolerance(in root:URL)throws {
    for (i,code) in ["10.0005","10.0011","10"].enumerated() {
        let folder=root.appendingPathComponent("Average \(i)")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let input=folder.appendingPathComponent("contributors.ti3"),output=folder.appendingPathComponent("average.ti3")
        let data="""
        CTI3
        DEVICE_CLASS "OUTPUT"
        COLOR_REP "RGB_LAB"
        NUMBER_OF_FIELDS 7
        BEGIN_DATA_FORMAT
        SAMPLE_ID RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B
        END_DATA_FORMAT
        NUMBER_OF_SETS 3
        BEGIN_DATA
        1 10 25 30 18 1 2
        2 10 25 30 22 1 2
        3 \(code) 25 30 50 1 2
        END_DATA

        """
        try Data(data.utf8).write(to:input)
        let table=try WorkTable.read(input)[0],samples=try ColumnMap.standard(table)!.samples(table)
        let plan=FitAverage.grouping(samples,precision:PatchPrecision())
        try checkColor((plan.issue != nil)==(i==0),"the build form misclassified near-equal RGB values")
        if i==0 {
            var reason=""
            do{_=try FitAverage(contributors:input,precision:PatchPrecision(),output:output)}catch{reason=error.localizedDescription}
            try checkColor(reason.contains("0.001") && !FileManager.default.fileExists(atPath:output.path),"Argyll average ran before the ambiguity was detected")
        }else{
            let run=CandidateBuildRun()
            var log="";run.onTranscript={log+=$0}
            let result=try FitAverage(contributors:input,precision:PatchPrecision(),output:output,run:run)
            try checkColor(result.count==(i==1 ? 2:1) && log.contains("\naverage\n"),"the averaged patch count or live transcript was incorrect")
        }
    }
    let folder=root.appendingPathComponent("Average with calibration")
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    let levels=[0.0,25,50,75,100]
    var rows=[String]()
    for r in levels {for g in levels {for b in levels {
        let y=[r,g,b].map{pow($0/100,1.9)}
        rows.append("\(rows.count+1) \(r) \(g) \(b) \(3+40*y[0]+30*y[1]+12*y[2]) \(3+20*y[0]+60*y[1]+6*y[2]) \(3+2*y[0]+8*y[1]+60*y[2])")
    }}}
    rows += ["126 50 50 50 20 21 14","127 50 50 50 26 24 20"]
    let curve=(0..<256).map{i in let v=Double(i)/255;return "\(v) \(pow(v,1.1)) \(pow(v,1.05)) \(v)"}
    let text=(["CTI3","","DESCRIPTOR \"Caf\u{e9} matte\"","DEVICE_CLASS \"OUTPUT\"","COLOR_REP \"RGB_XYZ\"","NUMBER_OF_FIELDS 7","BEGIN_DATA_FORMAT","SAMPLE_ID RGB_R RGB_G RGB_B XYZ_X XYZ_Y XYZ_Z","END_DATA_FORMAT",
               "NUMBER_OF_SETS \(rows.count)","BEGIN_DATA"]+rows+["END_DATA","CAL","","DESCRIPTOR \"Argyll Device Calibration Curves\"","ORIGINATOR \"Argyll printcal\"","DEVICE_CLASS \"OUTPUT\"","COLOR_REP \"RGB\"",
               "NUMBER_OF_FIELDS 4","BEGIN_DATA_FORMAT","RGB_I RGB_R RGB_G RGB_B","END_DATA_FORMAT","NUMBER_OF_SETS 256","BEGIN_DATA"]+curve+["END_DATA",""]).joined(separator:"\n")
    let source=folder.appendingPathComponent("Calibrated.ti3")
    try text.data(using:.isoLatin1)!.write(to:source)
    let original=try WorkTable.read(source)
    var recipe=PrinterBuildRecipe();recipe.mapping="";recipe.quality="l"
    let build=try CandidateBuild(source,reference:nil,matte:false,name:"Calibrated average",folder:folder.appendingPathComponent("Build"),averageRepeats:true,recipe:recipe)
    let averaged=try WorkTable.read(build.fittedReadings),map=ColumnMap.standard(averaged[0])!
    let gray=averaged[0].rows.compactMap{averaged[0].values($0,map.device+map.measured)}.filter{$0.prefix(3)==[50,50,50]}
    let model=3+40*pow(0.5,1.9)+30*pow(0.5,1.9)+12*pow(0.5,1.9)
    try checkColor(averaged.map(\.kind)==["CTI3","CAL"] && averaged[0].rows.count==125 && averaged[1].rows==original[1].rows && averaged[1].metadata==original[1].metadata,
                   "averaging lost the printer calibration · \(averaged.map{"\($0.kind) \($0.rows.count)"})")
    try checkColor(gray.count==1 && abs(gray[0][3]-(model+20+26)/3)<0.0001,"three readings of one recipe did not average to their mean XYZ · \(gray)")
    try checkColor(try WorkICC(build.profile).training != nil,"colprof did not store the averaged readings with their calibration")
}

private func verifyCandidateOrigin()throws {
    let source=WorkFile(id:UUID(),path:"scan.ti3"),reference=WorkFile(id:UUID(),path:"Mapping.icc")
    let candidate=WorkFile(id:UUID(),path:"New print.icc",dependencies:[source.id,reference.id])
    var original=WorkRecord(name:"Check · Old scan",files:[source,reference],a:reference.id,checked:Date())
    original.checks=[]
    var next=original
    next.files.append(candidate)
    next.beginRevision(candidate,fitted:source)
    try checkColor(next.files.filter{next.listsProfile($0,candidate:candidate.id)}==[candidate] && next.files.filter{next.listsProfile($0)}==[candidate],"a mapping dependency was registered as another printer revision")
    try checkColor(ProjectFolders.category(next)=="Profiles" && next.checked==nil && next.checks==nil && next.name=="New print" && ProjectFolders.category(original)=="Validation" && original.checked != nil,"a new build inherited the prior check history")
}

private func verifyRepeatCalculations()throws {
    let precision=PatchPrecision(requestedBits:16,rasterBits:8,dithered:false)
    let table=WorkTable(sourceDigest:"equal",kind:"CTI3",metadata:["DEVICE_CLASS":"OUTPUT"],fields:rgbFields+labFields,rows:[
        ["50.00076","10","80","30","0","0"],["50.2","10","80","80","0","0"]])
    let map=ColumnMap.standard(table)!,samples=try map.samples(table)
    let groups=RepeatDifference.groups(samples,precision:precision)
    let srgb=try WorkICC(URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/sRGB Profile.icc"))
    let check=try ProfileCheck(srgb,table:table,mapping:map,precision:precision,includeRepeats:true)
    let repeated=RepeatDifference.review(samples,groups:groups)
    try checkColor(RepeatDifference.groups(samples,precision:PatchPrecision()).isEmpty && repeated?.count==1 && repeated?.first?.delta==check.rows.first?.variation,"repeat grouping disagreed with Validate for an 8-bit TIFF")
    let identical=SharedPatches(now:table,earlier:table,nowPrecision:precision,earlierPrecision:precision,commonTarget:false)
    try checkColor(identical?.pairs.first?.difference==0 && identical?.pairs.first?.earlierMembers.count==2,"equal-content independent readings lost their zero-change comparison")
    let calibration=try RGBPrintCalibration(table:WorkTable(kind:"CAL",fields:["RGB_I"]+rgbFields,rows:[
        ["0","0","0","0"],["0.5","0.30","0.45","0.60"],["1","1","1","1"]]))
    let pairTable=WorkTable(kind:"CTI3",metadata:["DEVICE_CLASS":"OUTPUT"],fields:rgbFields+labFields,rows:[19,18].map{r in
        [r,21,172].map{String(Double($0)*100/255)}+[String(40+r),"0","0"]
    })
    let pairMap=ColumnMap.standard(pairTable)!,pairSamples=try pairMap.samples(pairTable)
    let applied=PrintCalibration.afterConversion(calibration,sha256:"sample")
    for (depth,curve,overlap) in [(8,applied,true),(16,applied,false),(8,PrintCalibration.printer(sha256:"sample"),false)] {
        let precision=PatchPrecision(requestedBits:8,rasterBits:depth,printCalibration:curve)
        let groups=RepeatDifference.groups(pairSamples,precision:precision)
        let compared=try ProfileCheck(srgb,table:pairTable,mapping:pairMap,precision:precision,includeRepeats:true)
        try checkColor(groups.count==(overlap ? 1:0) && compared.rows.allSatisfy{($0.variation != nil)==overlap},
                       "repeat detection did not match the printed codes after calibration")
        try checkColor(compared.rows[0].predicted != compared.rows[1].predicted,"the raster replaced the original profile coordinates")
    }
    var many=Array(repeating:samples[0],count:4_000)
    many[4].lab=Lab(l:0,a:0,b:0);many[6].lab=Lab(l:100,a:0,b:0)
    many[7].lab=many[4].lab;many[8].lab=many[6].lab
    let large=RepeatDifference.groups(many,precision:precision)
    let pair=RepeatDifference.review(many,groups:large)?.first
    try checkColor(pair?.first==4 && pair?.second==6 && pair?.count==4_000 && pair?.delta==100,"the worst pair lost its stable source-row tie break")
    let spread=try RepeatDifference.variations(many,precision:precision,cancelled:{false})
    let anchor=max(workDE00(many[0].lab,many[4].lab),workDE00(many[0].lab,many[6].lab))
    try checkColor(spread[4]==100 && spread[6]==100 && spread[7]==100 && spread[8]==100 && spread[0]==anchor && spread[3999]==anchor,"the per-patch maximum lost a tied or repeated Lab value")
    var passes=0
    for index in many.indices {many[index].lab.l=Double(index)/40}
    let canceled=RepeatDifference.review(many,groups:large){passes+=1;return passes==3}
    try checkColor(canceled==nil && passes==3,"the repeat search completed after cancellation")
    passes=0
    do {
        _=try RepeatDifference.variations(many,precision:precision){passes+=1;return passes==3}
        throw WorkError("Validation ignored a canceled repeat comparison.")
    }catch is CancellationError {}
    try checkColor(passes==3,"validation did not stop at the next repeat check")
    let white=["ILLUMINANT_WHITE_POINT_XYZ":"0.950471 1.000000 1.088828"]
    let xyz=WorkTable(kind:"CTI3",metadata:white,fields:rgbFields+xyzFields)
    let lab=WorkTable(kind:"CTI3",metadata:white,fields:rgbFields+labFields)
    let x=PatchColorColumns(xyz)!.comparisonLab([95.04707,100,108.8828])
    let y=PatchColorColumns(lab)!.comparisonLab([100,-2.385025,-19.38913])
    try checkColor(workDE00(x,y)<0.002,"equivalent D65 XYZ and Lab values produced different measured colors")
}

private func verifyInspectionModels(in root:URL)throws {
    let spectra=WorkTable(kind:"Delimited",fields:["ID","SPEC_600","SPEC_400","SPEC_500"],rows:[["1","20","40","30"]])
    let sorted=spectra.orderedBands
    try checkColor(sorted.map(\.nm)==[400,500,600] && spectra.values(spectra.rows[0],sorted.map(\.column))==[40,30,20],"spectral columns lost their wavelengths")
    for bad in ["SPEC_400","SPEC_x","SPEC_0"] {
        var copy=spectra;copy.fields.append(bad)
        try checkColor(copy.orderedBands.isEmpty,"an ambiguous spectral axis enabled a plot")
    }
    for printer in [PrinterChannels.rgb,.cmy] {
        let fields=printer.rawValue.map{printer.rawValue+"_"+String($0)}
        let white=printer == .rgb ? "100":"0",black=printer == .rgb ? "0":"100"
        let rows=[[white,white,white,"98","0","0"],[black,black,black,"13","0","0"],[black,black,black,"11","0","0"]]
        let t=WorkTable(sourceDigest:"source",sourceTableIndex:0,kind:"CTI3",fields:fields+labFields,rows:rows)
        let info=t.inspectionGroups
        try checkColor(info?.space==printer.rawValue && info?.white==[0] && info?.repeats==[[1,2]] && info?.neutral==[2,1,0],"the \(printer.rawValue) patch groups reverse the ramp or paper")
        var second=t;second.sourceTableIndex=1
        try checkColor(t.patchSelectionKey("Patches") != second.patchSelectionKey("Patches"),"two tables shared the same saved selection")
    }
    let keys=SortableDataTable.columnKeys(["Patch","Value","Value"])
    let small=SortableDataTable.columnKeys(["Patch","Value"])
    try checkColor(Set(keys).count==3 && small==Array(keys.prefix(2)),"duplicate field widths and sort descriptors share a preference key")
    try checkColor(SortableDataTable.columnOrder([keys[2],keys[1],keys[1],keys[0]],in:small)==[keys[1],keys[0]],"a duplicate column was restored twice")
    for source in ["Source RGB","Source CMYK","Source gray"] {
        try checkColor(SortableDataTable.swatchRole(source+" · Lab")==source,"an artwork swatch was labeled Device")
    }
    try checkColor(SortableDataTable.swatchRole("Predicted Lab")=="Predicted" && SortableDataTable.swatchRole("Measured Lab")=="Measured","the profile swatches lost their roles")
    let methods=try [nil,nil,"M1","M1","M0"].enumerated().map{i,mode in
        try ComparisonInput(WorkFile(id:UUID(),path:"\(i).ti3"),table:WorkTable(sourceDigest:String(i),kind:"CTI3",metadata:["DEVICE_CLASS":"OUTPUT"],
            fields:["SAMPLE_ID"]+rgbFields+labFields,rows:[["1","0","0","0","10","0","0"]]),url:root,name:"Reading",condition:mode,target:nil,precision:nil)
    }
    for (a,b,differs) in [(0,1,true),(0,2,true),(2,0,true),(2,3,false),(2,4,true)] {
        try checkColor(methods[a].differsInMethod(from:methods[b])==differs,"\(methods[a].condition ?? "unrecorded") against \(methods[b].condition ?? "unrecorded") readings misreported whether their conditions are confirmed to match")
    }
    let left=WorkTable(kind:"Delimited",fields:["ID","ID"],rows:[["1","2"],["2","1"],["",""]])
    let right=WorkTable(kind:"Delimited",fields:["ID","Color"],rows:[["1","red"],["2","blue"],["","gray"],[" \t","pink"]])
    let straight=PatchJoin(left,right,x:0,y:0),reverse=PatchJoin(left,right,x:1,y:0)
    try checkColor(straight.matches.map{$0.last}==["red","blue"] && reverse.matches.map{$0.last}==["blue","red"] &&
                   straight.summary.contains("Blank IDs 1 / 2") && straight.preview.first?[3]=="Blank ID","the ID columns or blank row counts changed")
    var repeated=right
    repeated.rows=[["1","a"],["1","b"],["3","c"]]
    let rejected=PatchJoin(left,repeated,x:0,y:0)
    try checkColor(rejected.matches.isEmpty && rejected.summary.contains("Duplicate IDs 1 / 2") && rejected.summary.contains("Unmatched IDs 1 / 1"),"the preview and retained rows disagree")
    let files=["Z.icc","Y.tif","A-unrelated.csv","Imported.CGATS"].map{WorkFile(id:UUID(),path:$0)}
    var record=WorkRecord(name:"Save pair",files:files)
    record.a=files[0].id;record.evidence=files[1].id
    let display=[2,3,1,0]
    let chosen=record.comparisonRows(required:[files[0].id],sourceRow:{display[$0]})
    let ids=Set(chosen.map{files[display[$0]].id})
    try checkColor(chosen==[2,3] && OpenWork(record:record).selection(ids,includeComparison:true).record.files==Array(files.prefix(2)),"a saved sort added unrelated files to Save Pair")
    try checkColor(record.measurementChoices.map(\.id)==[files[2].id,files[3].id],"the measurements picker lost a CGATS file")
}

private func verifyJoinedSources(in root:URL)throws {
    let folder=root.appendingPathComponent("Joined sources")
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    var work=OpenWork(record:WorkRecord(name:"Join test"))
    let left=work.add(folder.appendingPathComponent("Codes.csv"))
    let right=work.add(folder.appendingPathComponent("Readings.ti3"))
    let receipt=work.add(folder.appendingPathComponent("Join.json"))
    let joined=work.add(folder.appendingPathComponent("Joined.csv"))
    let profile=work.add(URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/sRGB Profile.icc"))
    work.depend(joined,on:[left,right,receipt])
    let recipe:[String:Any]=["derived":joined.id.uuidString,"left":left.id.uuidString,"right":right.id.uuidString,"leftTable":0,"rightTable":0]
    try JSONSerialization.data(withJSONObject:recipe).write(to:work.url(receipt))
    try Data("ID,R,G,B\n1,100,100,100\n".utf8).write(to:work.url(left))
    try Data("ID,R,G,B,SAMPLE_ID,LAB_L,LAB_A,LAB_B\n1,100,100,100,1,95,2,0\n".utf8).write(to:work.url(joined))
    let table=try WorkTable.read(work.url(joined))[0]
    let map=ColumnMap(device:[1,2,3],measured:[5,6,7],xyz:false,maximum:100)
    work.record.a=profile.id;work.record.evidence=joined.id;work.record.checked=Date()
    work.record.mappings[joined.id.uuidString+"/0"]=map
    for (i,header) in ["ORIGINATOR \""+SimulatedInstrument.originator+"\"","DEVICE_CLASS DISPLAY","ILLUMINANT D65","DEVICE_CLASS OUTPUT"].enumerated() {
        let data="CTI3\n"+header+"\nBEGIN_DATA_FORMAT\nSAMPLE_ID LAB_L LAB_A LAB_B\nEND_DATA_FORMAT\nBEGIN_DATA\n1 95 2 0\nEND_DATA\n"
        try Data(data.utf8).write(to:work.url(right))
        let ok=i==3
        let allowed=(try? work.measured(joined,table:table,index:0,mapping:map,for:profile)) != nil
        try checkColor(allowed==ok,"manual joins lost the source restriction "+header)
        let url=folder.appendingPathComponent("Save \(i).lightpresswork")
        let saved=(try? work.keep(to:url,staging:folder.appendingPathComponent("Save \(i)"),progress:Progress(totalUnitCount:5))) != nil
        try checkColor(saved==ok,"Save Check disagreed with the source restriction "+header)
    }
    try checkColor((try? work.requireJoinedSources(joined,measured:[2,5,6]))==nil,"a single measured Lab triple spanned both join sources")
    do {
        // printtarg writes the estimated white of its expected colors as APPROX_WHITE_POINT
        let chart=work.add(folder.appendingPathComponent("Chart.ti2")),record=work.add(folder.appendingPathComponent("Chart join.json")),file=work.add(folder.appendingPathComponent("Chart join.csv"))
        let folderOfRecord=folder.appendingPathComponent("Chart record")
        try FileManager.default.createDirectory(at:folderOfRecord,withIntermediateDirectories:true)
        let named=folderOfRecord.appendingPathComponent("Join.json"),i=work.record.files.firstIndex{$0.id==record.id}!
        work.record.files[i]=WorkFile(id:record.id,path:"Join.json");work.urls[record.id]=named
        work.depend(file,on:[chart,right,record])
        try JSONSerialization.data(withJSONObject:["derived":file.id.uuidString,"left":chart.id.uuidString,"right":right.id.uuidString,"leftTable":0,"rightTable":0]).write(to:named)
        for kind in ["CTI1","CTI2"] {
            try Data("\(kind)\nAPPROX_WHITE_POINT \"95.106486 100.000000 108.844025\"\nCOLOR_REP iRGB\nBEGIN_DATA_FORMAT\nSAMPLE_ID RGB_R RGB_G RGB_B XYZ_X XYZ_Y XYZ_Z\nEND_DATA_FORMAT\nBEGIN_DATA\n1 100 100 100 95.106 100 108.84\nEND_DATA\n".utf8).write(to:work.url(chart))
            try Data("SAMPLE_ID,RGB_R,RGB_G,RGB_B,XYZ_X,XYZ_Y,XYZ_Z,SAMPLE_ID,LAB_L,LAB_A,LAB_B\n1,100,100,100,95.106,100,108.84,1,95,2,0\n".utf8).write(to:work.url(file))
            let table=try WorkTable.read(work.url(file))[0]
            let readings=try work.measured(file,table:table,index:0,mapping:ColumnMap(device:[1,2,3],measured:[8,9,10],xyz:false,maximum:100),for:profile)
            let sample=try readings.mapping.samples(readings.table)[0]
            try checkColor(sample.lab==Lab(l:95,a:2,b:0) && sample.rgb==[1,1,1],"a \(kind) chart could not supply device values for measured Lab")
            var refusal=""
            do{_=try work.measured(file,table:table,index:0,mapping:ColumnMap(device:[1,2,3],measured:[4,5,6],xyz:true,maximum:100),for:profile)}catch{refusal=error.localizedDescription}
            try checkColor(refusal.contains("estimated colors"),"\(kind) estimates entered a profile check · \(refusal)")
        }
    }
}

private func verifyUndatedSave(in root:URL)throws {
    let folder=root.appendingPathComponent("Undated save")
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    let chart="CTI2\nBEGIN_DATA_FORMAT\nSAMPLE_ID RGB_R RGB_G RGB_B\nEND_DATA_FORMAT\nBEGIN_DATA\n1 100 100 100\n2 0 0 0\nEND_DATA\n"
    let readings="CTI3\nDEVICE_CLASS OUTPUT\nBEGIN_DATA_FORMAT\nSAMPLE_ID RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B\nEND_DATA_FORMAT\nBEGIN_DATA\n1 100 100 100 100 0 0\n2 0 0 0 0 0 0\nEND_DATA\n"
    var work=OpenWork(record:WorkRecord(name:"Imported folder"))
    func add(_ name:String,_ text:String)throws->WorkFile {
        let url=folder.appendingPathComponent(name);try Data(text.utf8).write(to:url)
        return work.add(url)
    }
    let profile=work.add(URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/sRGB Profile.icc"))
    let evidence=try add("Readings.ti3",readings),first=try add("Chart.ti2",chart)
    _=try add("Chart copy.ti2",chart)
    work.record.a=profile.id;work.record.evidence=evidence.id
    func save(_ name:String,_ work:OpenWork)throws->OpenWork {
        let url=folder.appendingPathComponent(name+".lightpresswork")
        try work.keep(to:url,staging:folder.appendingPathComponent(name),progress:Progress(totalUnitCount:5))
        return try OpenWork.package(url)
    }
    let undated=try save("Undated",work)
    try checkColor(undated.record.checks?.isEmpty==true && undated.record.checked==nil && undated.record.files.count==4,"an optional check blocked a save")
    var dated=work;dated.record.checked=Date()
    var refusal=""
    do{_=try save("Dated",dated)}catch{refusal=error.localizedDescription}
    try checkColor(refusal.contains("Several TI2 charts match"),"a dated check saved without its result · \(refusal)")
    dated.record.targets[evidence.id.uuidString]=first.id.uuidString
    let checked=try save("Assigned",dated)
    try checkColor(checked.record.checks?.map(\.profile)==[profile.id] && checked.record.checks?.first?.count==2,"assigning the chart did not complete the dated check")
}

private func verifyGamutSemantics()throws {
    for (space,black,white) in [("RGB ",[Float](arrayLiteral:0,0,0),[Float](arrayLiteral:1,1,1)),("CMY ",[1,1,1],[0,0,0]),("CMYK",[0,0,0,1],[0,0,0,0]),("GRAY",[0],[1])] {
        for index in 0...32 {
            let step=Float(index)/32
            let expected=zip(black,white).map{$0+step*($1-$0)}
            try checkColor(WorkICC.neutral(space:space,step:step)==expected,"the neutral ramp reversed a paper or black endpoint in "+space)
        }
    }
    let a=NeutralAxisView.Curve(slot:0,name:"A",ramp:[])
    let b=NeutralAxisView.Curve(slot:1,name:"B",ramp:[])
    for curves in [[a,b],[b,a],[b]] {
        let second=curves.first{$0.name=="B"}
        try checkColor(second?.slot==1 && second?.legend=="B dashed" && a.legend=="A solid","the neutral plot reassigned an isolated or swapped B curve")
    }
}

private func verifyProfileChoices(in root:URL)throws {
    let url=root.appendingPathComponent("Cotton.icc")
    var first=CatalogProfile(url:url,name:"Printer",source:.project,origin:"Press · r1",purpose:"Printer output",space:"RGB ",version:"2.4",digest:"equal",occurrence:UUID(),readingName:"First.ti3")
    var next=CatalogProfile(url:url,name:first.name,source:.project,origin:"Press · r2",purpose:first.purpose,space:first.space,version:first.version,digest:first.digest,occurrence:UUID(),readingName:"Second.ti3")
    let installed=CatalogProfile(url:root.appendingPathComponent("Installed.icc"),name:first.name,source:.colorSync,origin:"Test",purpose:first.purpose,space:first.space,version:first.version,digest:first.digest)
    for tool in [ProfileTool.refine,.validate] {
        let choices=StageProfileChooser.rows(tool:tool,profiles:[first,next],query:"Cotton")
        try checkColor(choices.map(\.id)==[first.identity,next.identity] && choices[0].label.contains("First.ti3") && choices[1].label.contains("Second.ti3"),"the profile picker collapsed identical revisions or hid their original readings")
        first.fileIssue="Disconnected";next.fileIssue="Missing"
        let broken=StageProfileChooser.rows(tool:tool,profiles:[first,next,installed],query:"")
        try checkColor(broken.count==3 && broken.first?.profile==installed && broken.dropFirst().allSatisfy{$0.problem != nil},"a missing project revision hid an installed counterpart")
        first.fileIssue=nil;next.fileIssue=nil
    }
    let cmyk=CatalogProfile(url:url,name:"Cotton Rag",source:.project,origin:"Press",purpose:first.purpose,space:"CMYK",version:"2.4",digest:"cmyk",occurrence:UUID())
    let rejected=StageProfileChooser.rows(tool:.refine,profiles:[first,cmyk],query:"CMYK")
    try checkColor(rejected.count==1 && rejected[0].label.contains("Choose an RGB printer profile") && ProfileTool.validate.unavailable(cmyk)==nil,
                   "An unavailable refinement match hid its reason or excluded CMYK validation.")
}

private func verifyRefinementInputs()throws {
    func region(_ degrees:Double)->RefineRegion {
        let angle=degrees*Double.pi/180
        return RefineRegion(lab:Lab(l:55,a:50*cos(angle),b:50*sin(angle)),black:6)
    }
    // Every device color prints green here, so patches chosen by device hue would all be green recipes
    let cast=try SupplementalTarget.regional(counts:[.greens:8],controls:1,checks:0,fit:[[1,1,1]],avoiding:[],fitControls:[[1,1,1]],encoding:TargetEncoding(flags:["-t45"]),
                                             seed:0,profileSHA256:nil,fitSHA256:nil){$0.map{v in v.allSatisfy{$0==0} ? Lab(l:6,a:0,b:0):Lab(l:55,a:-40,b:10)}}
    let casts=cast.patches.filter{$0.role=="build"}.map(\.rgb)
    try checkColor(casts.count==8 && casts.contains{$0[1]<max($0[0],$0[2])},"the predicted green cast was assigned by device hue · \(casts)")
    try checkColor([0.0,40,59.99,60.01,90,135,180,300,325,359].map(region)==[.reds,.reds,.reds,.yellows,.yellows,.greens,.cyans,.blues,.magentas,.reds],"Lab hue sectors overlap or do not wrap through red")
    var issue=""
    do{_=try RefineEvidence.observation(Lab(l:50,a:1e15,b:0),row:4)}catch{issue=error.localizedDescription}
    try checkColor(issue.contains("row 5"),"an unusable Lab value did not identify the input row")
    try checkColor(try RefineEvidence.observation(Lab(l:-0.05,a:-1,b:2),row:0)==[-500,-10000,20000],"slightly negative L* was rejected")
    let predict:([[Double]])->[Lab]={$0.map{v in Lab(l:8+92*(v[0]+v[1]+v[2])/3,a:90*(v[0]-v[1]),b:90*(v[1]-v[2]))}}
    let near=[55.0,111,65].map{$0/255+1/65535}
    let addition=try SupplementalTarget.regional(counts:[.greens:1],controls:1,checks:0,fit:[near,[1,1,1]],avoiding:[],fitControls:[[1,1,1]],encoding:TargetEncoding(flags:["-t45"]),seed:0,profileSHA256:nil,fitSHA256:nil,predict:predict)
    let result=predict([near,addition.patches[0].rgb])
    try checkColor(result[0].distance(result[1])>5,"an 8-bit refinement repeated a 16-bit neighbor")
}

private func verifyBuildTranscript(in root:URL)throws {
    let folder=root.appendingPathComponent("Build preparation")
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    let url=folder.appendingPathComponent("Sample.ti3")
    try Data("CTI3\nDEVICE_CLASS OUTPUT\nMEASUREMENT_CONDITION M1\nBEGIN_DATA_FORMAT\nSAMPLE_ID RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B\nEND_DATA_FORMAT\nBEGIN_DATA\n1 100 100 100 98 0 0\nEND_DATA\n".utf8).write(to:url)
    let work=try OpenWork.open([url]),reading=work.record.files[0],table=try WorkTable.read(url)[0]
    let preparing=TaskJournal("Build"),run=CandidateBuildRun(journal:preparing)
    let inputs=try run.prepareMeasurements(in:work,file:reading,cached:nil,mapping:nil,refitAll:true)
    try checkColor(inputs.url==url && inputs.plan?.readingsSHA256==table.sourceDigest && inputs.plan?.refitFrom?["fit"]==1 &&
                   inputs.plan?.measurementMode=="M1" && preparing.view().active && preparing.view().tail.contains("Checking measurements") &&
                   preparing.view().phase.contains("patch roles"),"the live build lost the checked TI3, refit roles, mode, or preparation status")
    let mapping=MappingExperiment(name:"Variant",baseline:WorkFile(id:UUID(),path:"Original.icc"),expectedFitDigest:table.sourceDigest!)
    let variant=try run.prepareMeasurements(in:work,file:reading,cached:.success([table]),mapping:mapping,refitAll:false)
    try checkColor(variant.mode=="M1" && variant.plan==nil,"a mapping variant repartitioned the baseline measurements")
    var restricted=work
    restricted.record.files[0].verificationOnly=true
    try checkColor((try? run.prepareMeasurements(in:restricted,file:reading,cached:.success([table]),mapping:mapping,refitAll:false))==nil,
                   "cached measurements bypassed the updated restrictions")
    run.cancel()
    do {
        _=try run.prepareMeasurements(in:work,file:reading,cached:.failure(WorkError("Stale cache")),mapping:nil,refitAll:false)
        throw WorkError("A canceled build kept preparing its input.")
    }catch is CancellationError {}

    let cases=[Data("café ✓ 🖨\r\nL*".utf8),Data([0x61,0xC0,0x80,0xC2,0xE0,0xE2,0x9C,0x93,0xFF,0x0A,0xC3]),Data([0xF0,0x9F,0x8C])]
    for bytes in cases {
        for index in 0...bytes.count {
            var decoder=ConsoleTextDecoder()
            var output=decoder.append(bytes.prefix(index))
            output+=decoder.append(bytes.dropFirst(index))
            output+=decoder.append(Data(),final:true)
            try checkColor(output==String(decoding:bytes,as:UTF8.self),"a split UTF-8 sequence was lost at byte \(index)")
        }
    }
    let log=root.appendingPathComponent("split.log")
    try Data().write(to:log)
    let handle=try FileHandle(forWritingTo:log)
    defer{try? handle.close()}
    let build=CandidateBuildRun(),task=Process(),gate=Pipe()
    task.executableURL=URL(fileURLWithPath:"/bin/sh")
    task.standardInput=gate
    task.arguments=["-c",#"printf '%12010sready\342' ''; read ok; printf '\234\223\r\nsecond\rthird\303' >&2"#]
    var lines="",sent=false
    build.onTranscript={text in
        lines+=text
        if !sent,lines.hasSuffix("ready") {
            sent=true
            try? gate.fileHandleForWriting.write(contentsOf:Data("\n".utf8))
        }
    }
    let timeout=DispatchWorkItem{build.cancel()}
    DispatchQueue.global().asyncAfter(deadline:.now()+5,execute:timeout)
    defer{timeout.cancel()}
    try build.capture(task,to:handle)
    let bytes=try Data(contentsOf:log)
    let ending="ready✓\r\nsecond\rthird�"
    try checkColor(sent && bytes.last==0xC3 && String(decoding:bytes,as:UTF8.self).hasSuffix(ending) && lines.hasSuffix(ending),"the saved and live build transcripts disagree")
    try checkColor(build.progress.output.count==12_000 && build.progress.output.hasSuffix("ready✓\nsecond\nthird�"),"the rolling output lost a split scalar, line break, or its size bound")
    let lookup=CandidateBuildRun(),delayed=Process()
    delayed.executableURL=URL(fileURLWithPath:"/bin/sh")
    delayed.arguments=["-c","printf probing; exec /bin/sleep 10"]
    lookup.onTranscript={[weak lookup] text in if text.contains("probing"){lookup?.cancel()}}
    try checkColor((try? lookup.capture(delayed))==nil && lookup.isCancelled && !delayed.isRunning,"a canceled source lookup kept its child alive")
    let next=Process();next.executableURL=URL(fileURLWithPath:"/usr/bin/true")
    try checkColor((try? lookup.start(next))==nil,"a canceled lookup launched the next preparation process")

    let journal=TaskJournal("Profile build"),failed=CandidateBuildRun(journal:journal),writer=Process()
    let readOnly=try FileHandle(forReadingFrom:log)
    defer{try? readOnly.close()}
    writer.executableURL=URL(fileURLWithPath:"/bin/sh")
    writer.arguments=["-c","printf diagnostic; exec /bin/sleep 10"]
    let result=Result{try failed.capture(writer,to:readOnly)}
    failed.finish(result)
    let report=journal.view()
    try checkColor(!failed.isCancelled && !writer.isRunning && report.state == .failed &&
                   report.phase.contains("build log") && report.tail.contains("diagnostic"),
                   "a log write failure was hidden as cancellation or lost the last process output")
    failed.cancel()
    try checkColor(!failed.isCancelled && (try? failed.start(next))==nil,"a late cancellation replaced the log failure or allowed another build step")
}

private func verifyProofNeutrals(in root:URL)throws {
    let url=root.appendingPathComponent("Neutrals.tiff")
    try ProofPixels.reference(at:url)
    let image=try ProofPixels(url)
    let printer=try gamutFixture(sRGB:CGColorSpace(name:CGColorSpace.sRGB)!,allInside:true)
    let original=try image.lab(),printed=try image.lab(printedBy:printer)
    let transform=try image.labTransform(printedBy:printer),source=try image.labTransform()
    let white=image.width-1
    for pixel in [white/2,white] {
        let proof=try image.lab(at:pixel,through:transform)
        let initial=try image.lab(at:pixel,through:source)
        let pin=try image.artwork.relativeLab(at:ProofPoint(x:pixel,y:0),through:source)
        try checkColor(proof.distance(ProofPixels.labValue(printed,pixel))<0.001 && initial.distance(ProofPixels.labValue(original,pixel))<0.001,"individual proof samples disagree with the whole-image transform")
        try checkColor(abs(proof.a)<0.01 && abs(proof.b)<0.01 && pin.distance(initial)<0.01,"a neutral proof pixel gained a chromatic offset")
    }
    try checkColor(try ProofPixels.difference(original,printed)[white]<0.05 && ProofPixels.predictedShifts(original:original,printed:printed)[white]<0.05,"mixed XYZ and Lab PCS introduced a shift at white")
}

private func verifyCGATSValues(in root:URL)throws {
    let white="95.106486 100.000000 108.844025",limit=" 60.0"
    var stored=PatchSources(items:[],generated:[PatchSourceRow(rgb:[1,1,1])],generatedMetadata:["APPROX_WHITE_POINT":white,"TOTAL_INK_LIMIT":limit])
    var recipes=PatchRecipes();recipes.sources=stored
    try checkColor(try stored.valid && PatchInkLimit(recipes)?.percent==60,"a padded targen ink limit did not reopen")
    for (typed,saved,expected) in [("240.25","240.2",240.25),("240.04","240.0",240.04),("240.26","240.2",240.2),("240.25","200.0",200),("200","240.0",200)] {
        let limit=try PatchInkLimit(PatchRecipes(values:["l":typed]),generatedLimit:saved)
        try checkColor(limit?.percent==expected,"an ink limit of \(typed)% recorded as \(saved)% became \(limit?.percent ?? 0)%")
    }
    for (key,value) in [("APPROX_WHITE_POINT","95 100"),("APPROX_WHITE_POINT","95 100 NaN"),("TOTAL_INK_LIMIT","0"),("TEXT_SPACER_TOTAL_INK_LIMIT","60\""),("TOTAL_INK_LIMIT","60\n70")] {
        stored.generatedMetadata=["APPROX_WHITE_POINT":white]
        stored.generatedMetadata?[key]=value
        try checkColor(!stored.valid,"invalid chart metadata \(key) survived")
    }
    let name="Rag \"edition\" #1",label="A\"1"
    let table=WorkTable(kind:"CTI3",fields:["SAMPLE_ID","SAMPLE_LOC"]+rgbFields+labFields)
    let row=["1",label,"50","25","75","44","-1","6"]
    let text=["CTI3","DEVICE_CLASS OUTPUT","COLOR_REP RGB_LAB","DESCRIPTOR "+WorkTable.cgatsValue(name),"NUMBER_OF_FIELDS 8","BEGIN_DATA_FORMAT",table.fields.joined(separator:" "),"END_DATA_FORMAT",
              "NUMBER_OF_SETS 1","BEGIN_DATA",table.cgatsRow(row),"END_DATA",""].joined(separator:"\n")
    let input=root.appendingPathComponent("Quoted.ti3"),subset=root.appendingPathComponent("Quoted subset.ti3")
    try Data(text.utf8).write(to:input)
    let parsed=try WorkTable.read(input)[0]
    try checkColor(text.contains("1 \"A\"\"1\" 50") && parsed.rows==[row] && parsed.metadata["DESCRIPTOR"]==name,"CGATS text changed quoted metadata or a strip label")
    try PatchPlan.writeSubset(input,rows:[0],to:subset,devicePrecision:.init(rasterBits:8))
    let kept=try WorkTable.read(subset)[0]
    try checkColor(kept.rows[0][1]==label && kept.rows[0].suffix(3)==row.suffix(3) && kept.rows[0][2]=="50.1960784314","a quoted location shifted the columns in the delivered TI3")
    try checkColor((try? PatchPlan.writeSubset(input,rows:[1],to:subset,devicePrecision:.init(rasterBits:8)))==nil,"a vanished source row was accepted")
    // Windows-1252 writes an ellipsis as 0x85, which Latin-1 reads as a Unicode line break
    let ellipsis="Matte\u{85} heavy",wide=root.appendingPathComponent("Ellipsis.ti3"),wideSubset=root.appendingPathComponent("Ellipsis subset.ti3")
    for newline in ["\n","\r\n","\r"] {
        let lines=["CTI3","DEVICE_CLASS OUTPUT","COLOR_REP RGB_LAB","DESCRIPTOR \"\(ellipsis)\"","NUMBER_OF_FIELDS 8","BEGIN_DATA_FORMAT",table.fields.joined(separator:" "),"END_DATA_FORMAT",
                   "NUMBER_OF_SETS 2","BEGIN_DATA","1 \"A\u{85}1\" 50 25 75 44 -1 6","2 \"A2\" 0 0 0 9 0 0","END_DATA",""]
        let bytes=lines.joined(separator:newline).data(using:.isoLatin1)!
        try bytes.write(to:wide)
        let opened=try WorkTable.read(wide)[0]
        try checkColor(opened.metadata["DESCRIPTOR"]==ellipsis && opened.rows.map{$0[1]}==["A\u{85}1","A2"],"a 0x85 byte split a quoted CGATS value")
        try checkColor(ProfileMeasurements.header(bytes).first{$0.0=="DESCRIPTOR"}?.1==ellipsis,"a 0x85 byte cut the stored description")
        try PatchPlan.writeSubset(wide,rows:[0],to:wideSubset)
        let expected=(lines[..<8]+["NUMBER_OF_SETS 1"]+lines[9..<11]+lines[12...]).joined(separator:newline).data(using:.isoLatin1)!
        try checkColor(try Data(contentsOf:wideSubset)==expected,"selecting a patch changed a 0x85 byte or the line endings")
    }
    let csv=try WorkTable.delimited("ID,Note\n1,Matte\u{85} heavy\n2,Fine\n",separator:",")
    try checkColor(csv.rows==[["1",ellipsis],["2","Fine"]],"a 0x85 byte split a delimited row")
}

func verifyReadingIntegrity(in root:URL)throws {
    let columns=rgbFields+labFields
    let observation=["50","0","0","50","0","0"]
    let original=WorkTable(kind:"CTI3",metadata:["DEVICE_CLASS":"OUTPUT"],fields:columns,rows:[observation])
    guard let mapping=ColumnMap.standard(original) else{throw WorkError("Missing unique CTI3 columns.")}
    for name in ["RGB_R","LAB_L"] {
        for index in [0,columns.count] {
            var duplicate=original
            duplicate.fields.insert(name,at:index);duplicate.rows[0].insert("0",at:index)
            let text=["CTI3","BEGIN_DATA_FORMAT",duplicate.fields.joined(separator:" "),"END_DATA_FORMAT","BEGIN_DATA",duplicate.rows[0].joined(separator:" "),"END_DATA"].joined(separator:"\n")
            do{_=try WorkTable.read(Data(text.utf8));throw WorkError("CTI3 accepted a duplicate heading.")}
            catch let issue as WorkError {try checkColor(issue.message.contains("Two columns are named "+name),"duplicate name was not identified")}
            try checkColor(ColumnMap.standard(duplicate)==nil,"duplicate field acquired a default mapping")
        }
    }
    var joined=original
    joined.kind="Delimited";joined.fields+=columns;joined.rows[0]+=observation
    try checkColor(try mapping.samples(joined).first?.lab.l==50,"an indexed CSV mapping lost its column numbers")
    try checkColor(ColumnMap.suggestedColumns(joined.fields,names:labFields)==[nil,nil,nil],"duplicate CSV fields were guessed")
    for value in ["1e200","nan","inf"] {
        var bad=original;bad.rows.append(observation);bad.rows[1][3]=value
        do{_=try mapping.samples(bad);throw WorkError("Accepted an invalid color.")}
        catch let issue as WorkError {try checkColor(issue.message.contains("Row 2 has an invalid color value"),"invalid color lost its row number")}
    }
    var bright=original;bright.rows[0]=["100","100","100","103.2","-2.4","-6"]
    try checkColor(try mapping.samples(bright).first?.lab==Lab(l:103.2,a:-2.4,b:-6),"paper white or a signed channel was clipped")
    try checkColor(!workDE00(Lab(l:1e200,a:1e200,b:0),Lab(l:50,a:0,b:0)).isFinite,"overflow became a finite difference")
    var repeated=original
    repeated.rows.append(["50","-0","0","50","0","0"])
    for overlap in [SharedPatches(now:repeated,earlier:original),SharedPatches(now:original,earlier:repeated)] {
        try checkColor(overlap?.pairs.count==1 && overlap?.pairs.first.map{$0.nowMembers.count+$0.earlierMembers.count}==3,"Signed zero reused a baseline or lost a repeated reading.")
    }
    var pair=original
    pair.rows.append(["50.19","0","0","90","0","0"])
    let eight=PatchPrecision(rasterBits:8)
    for _ in 0...1 {
        let mixed=SharedPatches(now:pair,earlier:original,nowPrecision:eight)
        let reverse=SharedPatches(now:original,earlier:pair,earlierPrecision:eight)
        let delivered=SharedPatches(now:pair,earlier:original,nowPrecision:eight,earlierPrecision:eight)
        try checkColor(mixed?.median==0 && reverse?.median==0 && mixed?.pairs.first?.nowMembers.count==1 && delivered?.pairs.first?.nowMembers.count==2,"row order or one known precision changed patch membership")
        pair.rows.reverse()
    }
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
    let url=root.appendingPathComponent("Observations.lightpresscomparison")
    let samples=try [original,bright].enumerated().map{i,table in
        try ComparisonInput(WorkFile(id:UUID(),path:"Trial.ti3"),table:table,url:root.appendingPathComponent("Run \(i)/Trial.ti3"),name:"Trial",condition:"M1",target:nil,precision:nil)
    }
    let names=ReadingComparison(inputs:samples,baseline:samples[0].id).displayNames
    try checkColor(samples.map{names[$0.id]}==["Trial · Run 0","Trial · Run 1"],"Matching filenames need the shortest distinct folder.")
    var other=samples[1]
    other.table?.rows[0]=["50","0","0","40","-2","1"]
    var report=ReadingComparison(inputs:[samples[0],other],baseline:samples[0].id).snapshot()
    let fresh=report.results(),csv=report.csv
    try report.write(to:url,csv:false)
    try checkColor(try ReadingComparison.read(url).originalSummary==nil,"untouched results were reported as damaged")
    var wrong=fresh;wrong[0].median=0
    for damaged in [[],wrong,fresh+fresh,[ReadingComparison.ResultRow(candidate:samples[0].id,condition:"M1",method:"Wrong baseline")]] {
        report.savedResults=damaged
        try JSONEncoder().encode(report).write(to:url)
        let (restored,warning)=try ReadingComparison.checkedArchive(url)
        try checkColor(warning && restored.results()==fresh && restored.csv==csv && restored.originalSummary==damaged,"saved results replaced measured values or lost their history")
        try restored.write(to:url,csv:false)
        let resaved=try ReadingComparison.checkedArchive(url)
        try checkColor(!resaved.recalculated && resaved.comparison.originalSummary==damaged,"saving a correction lost history or kept the warning")
    }
}

private func verifyColorInputs(in root:URL)throws {
    let encoded=labFromXYZ(0.18,0.2,0.16)
    let nominal=labFromRelativeXYZ(0.18/0.9642,0.2,0.16/0.8249)
    let daylight=labFromRelativeXYZ(0.18/0.95047,0.2,0.16/1.08883)
    try checkColor(encoded.distance(Lab(l:51.83721153,a:-6.63962839,b:1.18913448))<0.0000001 &&
                   nominal.distance(Lab(l:51.83721153,a:-6.63934379,b:1.18888207))<0.0000001 &&
                   daylight.distance(Lab(l:51.83721153,a:-5.26992447,b:11.42082116))<0.0000001,"ICC D50 or explicitly relative XYZ used a different reference white")
    let file=WorkFile(id:UUID(),path:"Trial.ti3")
    let primary="CTI3\nDEVICE_CLASS OUTPUT\nCOLOR_REP RGB_XYZ\nBEGIN_DATA_FORMAT\nSAMPLE_ID RGB_R RGB_G RGB_B XYZ_X XYZ_Y XYZ_Z LAB_L LAB_A LAB_B\nEND_DATA_FORMAT\nBEGIN_DATA\n1 100 100 100 96.42 100 82.49 45 0 0\nEND_DATA\n"
    let second="CTI3\nDEVICE_CLASS OUTPUT\nCOLOR_REP CMY_LAB\nBEGIN_DATA_FORMAT\nSAMPLE_ID CMY_C CMY_M CMY_Y LAB_L LAB_A LAB_B\nEND_DATA_FORMAT\nBEGIN_DATA\n1 0 0 0 98 0 0\nEND_DATA\n"
    let calibration="CAL\nBEGIN_DATA_FORMAT\nRGB_I\nEND_DATA_FORMAT\nBEGIN_DATA\n1\nEND_DATA\n"
    var record=WorkRecord(name:"Trial",files:[file])
    let tables=try WorkTable.read(Data((primary+second).utf8)),table=tables[0]
    try checkColor(ColumnMap.standard(table)?.xyz==true && PrinterChannels(tables[1]) == .cmy,"COLOR_REP did not select the declared observations")
    var dual=table
    dual.metadata["COLOR_REP"]="RGB_LAB"
    try checkColor(ColumnMap.standard(dual)?.xyz==false && PatchColorColumns(dual)?.name=="Lab" && PatchColorColumns(table)?.name=="XYZ","the display and calculations selected different measured columns")
    var earlier=dual,current=dual
    earlier.rows=[dual.rows[0],dual.rows[0]]
    earlier.rows[0][1]="49.96";earlier.rows[1][1]="50.04"
    earlier.rows[0][7]="10";earlier.rows[1][7]="90"
    current.rows[0][1]="50";current.rows[0][7]="50"
    try checkColor(SharedPatches(now:current,earlier:earlier)==nil,"an approximate collision masked a drift of 40 L*")
    earlier.rows[0][1]="50";earlier.rows[1][1]="50"
    try checkColor(SharedPatches(now:current,earlier:earlier)?.pairs.first?.earlierMembers.count==2,"a true repeat did not contribute to the mean")
    try record.requireBuildInput(file,table:table)
    try checkColor((try? record.requireBuildInput(file,table:tables[1]))==nil,"a preview of the second printer table enabled Build")
    try record.requireBuildInput(file,table:WorkTable.read(Data((primary+calibration).utf8))[0])
    for newline in ["\n","\r\n"] {
        let malformed=["CTI3","","BEGIN_DATA_FORMAT","SAMPLE_ID","END_DATA_FORMAT","BEGIN_DATA","","# comment","1 2","END_DATA"].joined(separator:newline)
        var errorText=""
        do{_=try WorkTable.read(Data(malformed.utf8))}catch{errorText=error.localizedDescription}
        try checkColor(errorText.contains("line 9"),"the row error used a logical line number")
    }
    var project=ProfileProject(id:UUID())
    project.condition=["paperName":"Gloss"]
    let job=PrintJobSnapshot(id:UUID(),printed:Date(),targetSHA256:"fixture",name:"Print",condition:["paperName":"Cotton"],pages:[],inspection:"")
    record.fileSources=[file.id.uuidString:ProjectFileSource(print:job,mode:"M1")]
    record.refreshBuildSources(in:project)
    try checkColor((try? record.requireBuildInput(file,table:table))==nil,"a comparison-only scan could start a build")
    project.condition=job.condition
    record.refreshBuildSources(in:project)
    try record.requireBuildInput(file,table:table)
    let jobs=OpenWork(record:record).refinementPrintJobs(for:[(file,nil)])
    try checkColor(jobs==[job],"refinement lost a print assigned after import")
    record.files.append(WorkFile(id:UUID(),path:"Drift comparison.json",dependencies:[file.id]))
    try checkColor((try? record.requireBuildInput(file,table:table))==nil,"a legacy comparison receipt admitted a fit")
    for (channels,white) in [(PrinterChannels.rgb,[1.0,1,1]),(.cmy,[0,0,0]),(.cmyk,[0,0,0,0])] {
        try checkColor(channels.isDeviceWhite(white) && !channels.isDeviceWhite(white.map{1-$0}),"wrong paper endpoint for "+channels.rawValue)
        let samples=[(white.map{1-$0},Lab(l:14,a:0,b:0)),(white,Lab(l:95,a:0,b:0))]
        for role in [ChartPatchRole.holdout,.control,.diagnostic] {
            try checkColor((try? PatchPlan(roles:[.fit,role]).requireFittingWhite(samples,channels:channels))==nil,"a reserved white supplied the paper endpoint")
        }
    }
    let bin=root.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at:bin,withIntermediateDirectories:true)
    for tool in ["colprof","profcheck"] {
        let url=bin.appendingPathComponent(tool)
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to:url)
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:url.path)
        var message=""
        do{try preflightWorkPatchFixtures(installation:.selected(bin),spectrum:nil)}catch{message=error.localizedDescription}
        try checkColor(message.contains(tool=="colprof" ? "profcheck":"F8.sp"),"work fixture preflight gave the wrong diagnostic")
    }
    let fixture=root.appendingPathComponent("custom.sp")
    try Data("test".utf8).write(to:fixture)
    try checkColor(try preflightWorkPatchFixtures(installation:.selected(bin),spectrum:fixture.path)==fixture,"the explicit test spectrum was ignored")
}

private func verifyDeliveredCodes(in root:URL)throws {
    let levels=[0.0,0.25,0.5000076,0.75,1]
    var rows=[String]()
    for r in levels {for g in levels {for b in levels {
        let xyz=[0.436*r+0.385*g+0.143*b,0.222*r+0.717*g+0.061*b,0.014*r+0.097*g+0.714*b]
        rows.append(String(rows.count+1)+" "+([r,g,b]+xyz).map{String(format:"%.7f",$0*100)}.joined(separator:" "))
    }}}
    rows.append("126 50.00076 50.00076 50.00076 48.0 50.1 41.2")
    let located=rows.enumerated().map{$0.element+" \"A\($0.offset+1)\""}
    let lines=["CTI3","DEVICE_CLASS OUTPUT","COLOR_REP RGB_XYZ","NUMBER_OF_FIELDS 8","BEGIN_DATA_FORMAT","SAMPLE_ID RGB_R RGB_G RGB_B XYZ_X XYZ_Y XYZ_Z SAMPLE_LOC","END_DATA_FORMAT","NUMBER_OF_SETS \(rows.count)","BEGIN_DATA"]+located+["END_DATA",""]
    let original=Data(lines.joined(separator:"\n").utf8),input=root.appendingPathComponent("Raster reference.ti3")
    try original.write(to:input)
    let raw=try WorkTable.read(input)[0],p=PatchPrecision(requestedBits:16,rasterBits:8)
    let expected=128.0/255.0
    try checkColor(p.delivered(0.5000076)==expected,"-Q16 lost 8-bit TIFF quantization")
    var recipe=PrinterBuildRecipe();recipe.mapping="";recipe.quality="l"
    let usage=try InstrumentPort.usage(of:"colprof")
    for test in ["All","Subset","Average","Dither"] {
        var plan=PatchPlan(roles:Array(repeating:.fit,count:rows.count),readingsSHA256:raw.sourceDigest,precision:p)
        if test=="Subset"{plan.roles[7] = .holdout}
        if test=="Dither"{plan.precision.dithered=true}
        let build=try CandidateBuild(input,reference:nil,matte:false,name:test,folder:root.appendingPathComponent(test),patches:plan,averageRepeats:test=="Average",recipe:recipe,toolUsage:usage)
        let fit=try WorkTable.read(build.fittedReadings)[0]
        let values=try ColumnMap.standard(fit)!.samples(fit)
        let expectedValue=test=="Dither" ? 32768.0/65535.0:expected
        try checkColor(values.contains{$0.rgb.allSatisfy{abs($0-expectedValue)<0.00001}},test+" fitted the wrong midtone")
        try checkColor(values.count==(test=="All" || test=="Dither" ? 126:125),test+" fitted the wrong number of rows")
        try checkColor(try Data(contentsOf:input)==original,test+" modified the source TI3")
        if test=="All" {
            let icc=try WorkICC(build.profile)
            var work=OpenWork(record:WorkRecord(name:"ICC only"))
            let profile=work.add(build.profile),evidence=work.add(build.fittedReadings)
            let groups=try work.patchEvidence(profile:profile,icc:icc,evidence:evidence,table:fit,index:0,mapping:ColumnMap.standard(fit)!)
            try checkColor(groups.populations.allSatisfy{$0 == .embeddedMatch},"the complete embedded table was split or presented as proven input")
            let recorded=try WorkTable.read(icc.training!)[0]
            var different=fit
            different.rows[0][4]="2"
            try checkColor(!PatchEvidence.matchesEmbedded(different,recorded),"a different measurement matched the embedded table")
            different=fit;different.rows[0][0]=different.rows[1][0]
            try checkColor(!PatchEvidence.matchesEmbedded(different,different),"nonunique sample IDs were treated as proof of ancestry")
            work.record.buildInputs=[profile.id.uuidString:evidence.id]
            let known=try work.patchEvidence(profile:profile,icc:icc,evidence:evidence,table:fit,index:0,mapping:ColumnMap.standard(fit)!)
            try checkColor(known.populations.allSatisfy{$0 == .fit},"a retained input lost its stronger identity")
        }
    }
    let next=root.appendingPathComponent("Round.ti3")
    try PatchPlan.writeSubset(input,rows:[62,125],to:next)
    let new=try String(contentsOf:next,encoding:.utf8).replacingOccurrences(of:"50.1 41.2",with:"50.7 41.2")
    try Data(new.utf8).write(to:next)
    let round=try WorkTable.read(next)[0]
    let control=try CompatibleRound(base:raw,round:round,plan:PatchPlan(roles:[.control,.fit],precision:p),baselinePrecision:p)
    try checkColor(control.controls.count==1,"the matching control was lost")
    let priorURL=root.appendingPathComponent("All/All.icc")
    let (merged,_,receipt)=try control.write(baseURL:input,roundURL:next,directory:root.appendingPathComponent("Merged"),profileSHA:OpenWork.stream(priorURL).digest,condition:"Job",mode:"M1",decision:"Checked")
    let joined=try WorkTable.read(merged)[0]
    let text=try String(contentsOf:merged,encoding:.utf8)
    try checkColor(text.contains("\"A-A1\"") && text.contains("\"B-A126\""),"the merged readings lost the quoted Argyll strip locations")
    let mergedValues=try ColumnMap.standard(joined)!.samples(joined)
    try checkColor(mergedValues[62].rgb==mergedValues[126].rgb && abs(mergedValues[62].rgb[0]-expected)<1e-9,"refinement did not use the delivered code")
    var work=OpenWork(record:WorkRecord(name:"Merged"))
    let combined=work.add(merged)
    work.record.roundMerges=[combined.id.uuidString:receipt]
    let plan=try work.patchPlan(combined,table:joined)
    try checkColor(plan.readingsSHA256==receipt.inputSHA256,"refinement did not pin the reviewed bytes")
    let profileURL=root.appendingPathComponent("Average/Average.icc")
    let prior=work.add(priorURL),current=work.add(profileURL),base=work.add(input),added=work.add(next)
    work.depend(combined,on:[prior,base,added])
    work.record.candidateFits=[current.id.uuidString:CandidateFitRecord(source:combined.id,actual:combined.id,chartSHA256:nil,manifestSHA256:nil,conditionSHA256:nil,precision:p,fitCount:joined.rows.count,holdoutCount:0,controlCount:0,chart:nil,manifest:nil)]
    let repeated=try work.patchEvidence(profile:current,icc:WorkICC(profileURL),evidence:added,table:round,index:0,mapping:ColumnMap.standard(round)!)
    try checkColor(repeated.populations==[.control,.fit] && repeated.independentControls.isEmpty && repeated.precision==p,"an equal-valued control lost the recorded role or precision in its refinement round")
    let copy=work.add(next)
    let unconfirmed=try work.patchEvidence(profile:current,icc:WorkICC(profileURL),evidence:copy,table:round,index:0,mapping:ColumnMap.standard(round)!)
    try checkColor(unconfirmed.populations.allSatisfy{$0 == .fit},"another occurrence inherited the refinement receipt on matching bytes alone")
    var reversed=try String(contentsOf:merged,encoding:.utf8).components(separatedBy:"\n")
    let row=reversed.firstIndex(of:"BEGIN_DATA")!+1
    reversed.swapAt(row,row+1)
    try Data(reversed.joined(separator:"\n").utf8).write(to:merged)
    var failure=""
    do{_=try CandidateBuild(merged,reference:nil,matte:false,name:"Changed",folder:root.appendingPathComponent("changed"),patches:plan)}catch{failure=error.localizedDescription}
    try checkColor(failure.contains("file changed"),"reordered merged rows passed the digest check")
    for key in ["TARGET_INSTRUMENT","INSTRUMENT_FILTER","MEASUREMENT_SOURCE"] {
        var other=round
        other.metadata[key]="Different"
        var reason=""
        do{_=try CompatibleRound(base:raw,round:other,plan:control.plan,baselinePrecision:p)}catch{reason=error.localizedDescription}
        try checkColor(reason.contains(key),"incompatible measurement metadata was silently merged for "+key)
    }
}

private func verifySpectralEvidence(in root:URL)throws {
    let folder=root.appendingPathComponent("Spectra")
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    func path(_ name:String)->URL{folder.appendingPathComponent(name)}
    let wavelengths=Array(stride(from:380,through:730,by:10))
    let fields=["SAMPLE_ID"]+rgbFields+xyzFields+wavelengths.map{"SPEC_"+String($0)}
    func reading(_ id:Int,_ code:Int,xyz:String,white:Bool=false)->String{
        let spectrum=wavelengths.map{w->String in
            let peak=exp(-pow((Double(w)-440)/24,2))
            return String(format:"%.5f",white ? 90+13*peak-6*exp(-(Double(w)-380)/15):26+1.5*peak)
        }
        return ([String(id)]+Array(repeating:String(code),count:3)+[xyz]+spectrum).joined(separator:" ")
    }
    let white=reading(1,100,xyz:"95 99 88",white:true)
    let patch=reading(2,50,xyz:"1 1 1")
    let alternate=reading(3,50,xyz:"20 21 25")
    func save(_ name:String,_ rows:[String],mode:String="M0",device:String="X-Rite i1 Pro 3",locations:Bool=false)throws->URL {
        let fields=fields+(locations ? ["SAMPLE_LOC"]:[])
        let header=["CTI3","DEVICE_CLASS OUTPUT","TARGET_INSTRUMENT \"\(device)\"","MEASUREMENT_CONDITION \"\(mode)\"",
                    "COLOR_REP RGB_XYZ","SPECTRAL_BANDS 36","SPECTRAL_START_NM 380","SPECTRAL_END_NM 730",
                    "NUMBER_OF_FIELDS \(fields.count)","BEGIN_DATA_FORMAT",fields.joined(separator:" "),"END_DATA_FORMAT","NUMBER_OF_SETS \(rows.count)","BEGIN_DATA"]
        let file=path(name+".ti3")
        try Data((header+rows+["END_DATA",""]).joined(separator:"\n").utf8).write(to:file)
        return file
    }
    let full=try save("full",[white,patch,alternate]),subset=try save("subset",[patch]),fit=try save("fit",[white,alternate])
    let raw=try WorkTable.read(full)[0],held=try WorkTable.read(subset)[0],fitting=try WorkTable.read(fit)[0]
    let basis=ProfileBasis(illuminant:"D50",observer:"1931_2",fwa:"M2")
    let cache=path("Cache")
    let fullBytes=try Data(contentsOf:full),subsetBytes=try Data(contentsOf:subset)
    let cancellation=Progress(totalUnitCount:0),job=TaskJournal("Spectral conversion",cancellation:cancellation)
    let first=try raw.under(basis,bytes:fullBytes,cacheFolder:cache,job:job)
    try checkColor(job.view().tail.contains("spec2cie "),"spectral conversion omitted the command from its task log")
    cancellation.requestFileCancellation()
    do{_=try raw.under(basis,bytes:fullBytes,cacheFolder:cache,job:job);throw WorkError("A canceled conversion returned cached readings.")}
    catch is CancellationError {}
    let cached=try FileManager.default.contentsOfDirectory(at:cache,includingPropertiesForKeys:[.contentModificationDateKey])
    let before=try cached.map{try $0.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate}
    let again=try raw.under(basis,bytes:fullBytes,cacheFolder:cache)
    let after=try cached.map{try $0.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate}
    try checkColor(before==after && !before.isEmpty && first.rows==again.rows,"an identical FWA conversion recomputed its cache")
    var other=basis;other.fwa="M1"
    _=try raw.under(other,bytes:fullBytes,cacheFolder:cache)
    try checkColor(try FileManager.default.contentsOfDirectory(atPath:cache.path).count==cached.count+1,"a second FWA condition reused an unrelated conversion")
    let booth=ProfileBasis(illuminant:"F8",observer:"1931_2")
    _=try raw.under(booth,bytes:fullBytes,cacheFolder:cache)
    let daylight=try FileManager.default.contentsOfDirectory(at:cache,includingPropertiesForKeys:nil)
    _=try raw.under(booth,bytes:fullBytes,cacheFolder:cache)
    let warm=try FileManager.default.contentsOfDirectory(at:cache,includingPropertiesForKeys:nil)
    try checkColor(daylight.count==cached.count+2 && Set(warm)==Set(daylight),"the F8 conversion did not keep an isolated cache entry")
    try checkColor((try? raw.under(basis,bytes:subsetBytes,cacheFolder:cache))==nil,"cached conversion ignored a changed source")
    try checkColor((try? held.under(basis,bytes:subsetBytes))==nil,"FWA used a per-band maximum in place of measured paper")
    let shared=verificationPreferences!.deletingLastPathComponent().appendingPathComponent("Lightpress Printer Profiler readings basis v2")
    let priorConversions=Set((try? FileManager.default.contentsOfDirectory(atPath:shared.path)) ?? [])
    let isolated=try held.under(basis,bytes:subsetBytes,paper:fitting)
    let ownConversions=Set((try? FileManager.default.contentsOfDirectory(atPath:shared.path)) ?? []).subtracting(priorConversions)
    try checkColor(ownConversions.count==2,"a verification run read or left conversions outside its own folder · \(ownConversions)")
    do {
        let tools=path("Other ArgyllCMS"),ran=path("Other spec2cie ran"),real=try argyllTool("spec2cie")
        try FileManager.default.createDirectory(at:tools,withIntermediateDirectories:true)
        for name in ArgyllInstallation.tools where name != "spec2cie" {
            try FileManager.default.createSymbolicLink(at:tools.appendingPathComponent(name),withDestinationURL:argyllTool(name))
        }
        let other=tools.appendingPathComponent("spec2cie")
        try Data("#!/bin/sh\necho run >> '\(ran.path)'\nexec '\(real.path)' \"$@\"\n".utf8).write(to:other)
        try FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:other.path)
        func runs()->Int {(try? String(contentsOf:ran,encoding:.utf8))?.split(separator:"\n").count ?? 0}
        let previous=appPreferences.string(forKey:ArgyllInstallation.preference)
        defer{appPreferences.set(previous,forKey:ArgyllInstallation.preference)}
        try ArgyllInstallation.useFolder(tools)
        let switched=try raw.under(basis,bytes:fullBytes,cacheFolder:cache)
        try checkColor(runs()==1 && switched.rows==first.rows,"another ArgyllCMS installation reused the previous one’s conversion")
        _=try raw.under(basis,bytes:fullBytes,cacheFolder:cache)
        try checkColor(runs()==1,"the selected ArgyllCMS installation did not reuse its own conversion")
        try FileManager.default.setAttributes([.modificationDate:Date(timeIntervalSinceReferenceDate:1000)],ofItemAtPath:other.path)
        _=try raw.under(basis,bytes:fullBytes,cacheFolder:cache)
        try checkColor(runs()==2,"an updated spec2cie reused the earlier version’s conversion")
    }
    let completeLab=try ColumnMap.standard(first)!.samples(first)[1].lab
    let heldLab=try ColumnMap.standard(isolated)!.samples(isolated)[0].lab
    try checkColor(isolated.rows.count==1 && workDE00(completeLab,heldLab)<0.001 && fitting.rows.count==2,"the helper white entered the score or changed an isolated control")
    for mode in ["M2","M3","unknown"] {
        let file=try save(mode,[white,patch],mode:mode),t=try WorkTable.read(file)[0],bytes=try Data(contentsOf:file)
        try checkColor((try? t.under(basis,bytes:bytes))==nil,"FWA accepted "+mode+" source measurements")
        var recipe=PrinterBuildRecipe();recipe.values["f"]="M1"
        var refusal=""
        do{_=try CandidateBuild(file,reference:nil,matte:false,name:"UV",folder:path("UV"),recipe:recipe)}catch{refusal=error.localizedDescription}
        try checkColor(refusal==t.fwaRestriction(mode:nil),"Build did not preflight "+mode+" source measurements")
    }
    var filtered=raw
    filtered.metadata["INSTRUMENT_FILTER"]="UVCUT"
    try checkColor(filtered.fwaRestriction(mode:"M0") != nil,"a recorded UV-cut filter was ignored")
    filtered=raw;filtered.metadata["TARGET_INSTRUMENT"]="X-Rite ColorMunki"
    try checkColor(filtered.fwaRestriction(mode:"M0") != nil,"FWA accepted a lamp without UV")
    for kind in ["DISPLAY","INPUT","EMISINPUT"]{
        var input=raw;input.metadata["DEVICE_CLASS"]=kind
        try checkColor((try? input.under(.standard,bytes:fullBytes,recalculate:true))==nil,kind+" entered a printer evaluation")
    }
    var work=OpenWork(record:WorkRecord(name:"Spectral controls"))
    let iccURL=URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/sRGB Profile.icc")
    let a=work.add(iccURL),b=work.add(iccURL),source=work.add(full),actual=work.add(fit),check=work.add(subset)
    work.depend(actual,on:[source]);work.depend(check,on:[source]);work.depend(a,on:[source,actual]);work.depend(b,on:[source,actual])
    let fitInfo=CandidateFitRecord(source:source.id,actual:actual.id,chartSHA256:nil,manifestSHA256:nil,conditionSHA256:nil,precision:PatchPrecision(),fitCount:2,holdoutCount:1,controlCount:0,chart:nil,manifest:nil,basis:.standard,usedSpectra:true,measurementMode:"M0")
    work.record.candidateFits=[a.id.uuidString:fitInfo,b.id.uuidString:fitInfo]
    work.record.candidateFits?[b.id.uuidString]?.basis=basis
    let m=try work.measured(source,table:raw,index:0,mapping:ColumnMap.standard(raw)!,for:a)
    let values=try m.mapping.samples(m.table)
    try checkColor(m.table.basis == .standard && m.table.recordedDisagreement != nil && workDE00(values[1].lab,values[2].lab)<0.001,"a D50 spectral check used the inconsistent recorded coordinates")
    let isolatedCheck=try work.measured(check,table:held,index:0,mapping:ColumnMap.standard(held)!,for:b)
    try checkColor(isolatedCheck.table.rows.count==1 && workDE00(try isolatedCheck.mapping.samples(isolatedCheck.table)[0].lab,completeLab)<0.001,"the held-out file lost its fitting white")
    let profile=try WorkICC(iccURL)
    do {
        let secondWhite=(["4 100 100 100 87 90 75"]+Array(repeating:"90",count:wavelengths.count)).joined(separator:" ")
        let file=try save("Refit",[white,patch,alternate,secondWhite]),table=try WorkTable.read(file)[0]
        let converted=try table.under(basis,bytes:Data(contentsOf:file))
        let refitLab=try ColumnMap.standard(converted)!.samples(converted)[1].lab
        try checkColor(workDE00(completeLab,refitLab)>0.5,"the second white did not exercise FWA")
        var pair=OpenWork(record:WorkRecord(name:"Two paper whites"))
        let first=pair.add(iccURL),second=pair.add(iccURL),all=pair.add(file),prior=pair.add(fit)
        pair.depend(prior,on:[all]);pair.depend(first,on:[all,prior]);pair.depend(second,on:[all])
        pair.record.a=first.id;pair.record.b=second.id;pair.record.evidence=all.id;pair.record.checked=Date()
        func trace(_ actual:WorkFile,_ count:Int)->CandidateFitRecord {
            CandidateFitRecord(source:all.id,actual:actual.id,chartSHA256:nil,manifestSHA256:nil,conditionSHA256:nil,precision:PatchPrecision(),fitCount:count,holdoutCount:4-count,controlCount:0,chart:nil,manifest:nil,basis:basis,usedSpectra:true,measurementMode:"M0")
        }
        pair.record.candidateFits=[first.id.uuidString:trace(prior,2),second.id.uuidString:trace(prior,2)]
        func compare(_ snapshot:OpenWork,_ files:[WorkFile])throws->ReadingsCheck {
            guard let result=try WorkInspector.readingsCheck(snapshot,files:files,profiles:[profile,profile],readings:(all,table,0),association:nil) else{throw WorkError("Missing FWA comparison.")}
            return result
        }
        let shared=try compare(pair,[first,second])
        try checkColor(shared.fields.contains("Measured Lab · "+basis.label) && shared.fields.contains("Within-file repeat ΔE00"),"identical FWA measurements lost their shared columns")
        pair.record.candidateFits?[second.id.uuidString]=trace(all,4)
        for files in [[first,second],[second,first]] {
            let split=try compare(pair,files)
            guard let gray=split.rows.first(where:{$0[0]=="2"}) else{throw WorkError("Missing gray patch.")}
            for (i,item) in files.enumerated() {
                let side=i==0 ? "A":"B"
                guard let index=split.fields.firstIndex(of:side+" · measured Lab · "+basis.label),
                      split.swatches[i].column==index,gray[index]==(item.id==first.id ? completeLab:refitLab).label,
                      split.fields.contains(side+" · Within-file repeat ΔE00 · "+basis.label) else{throw WorkError("A shared FWA label hid the effect of a different fitting white.")}
            }
        }
        let saved=path("FWA refit.lightpresswork")
        try pair.keep(to:saved,staging:path("Refit staging"),progress:Progress())
        var reopened=try OpenWork.package(saved)
        let beforeSave=try compare(pair,[first,second]),afterSave=try compare(reopened,[first,second])
        try checkColor(beforeSave.fields==afterSave.fields && beforeSave.rows==afterSave.rows,"saving the FWA refit changed its measurements")
        let files=[first,second].compactMap{item in reopened.record.files.first{$0.id==item.id}}
        guard files.count==2,let evidence=reopened.record.files.first(where:{$0.id==all.id}) else{throw WorkError("Missing saved FWA inputs.")}
        func matches(_ list:[WorkFile])throws->Bool {
            try WorkInspector.readingsCheck(reopened,files:list,profiles:[profile,profile],readings:(evidence,table,0),association:nil)?.matchesSavedCheck==true
        }
        try checkColor(try matches(files) && matches(files.reversed()) && !matches([files[0],files[0]]),"a saved comparison lost a profile or matched one side twice")
        reopened.record.candidateFits?[first.id.uuidString]?.basis = .standard
        try checkColor(try !matches(files),"a change of measurement basis kept the original save date")
        reopened.record.candidateFits?[first.id.uuidString]?.basis=basis
        reopened.record.checks?[0].populations=[]
        try checkColor(try !matches(files),"changed evidence totals kept the original save date")
    }
    do {
        let recipes=["20 20 20","54 50 44","0 40 100","0 50 60","50 50 50"]
        let rows=recipes.enumerated().map{i,rgb in
            reading(10+i,40,xyz:"35 36 30").replacingOccurrences(of:" 40 40 40 ",with:" "+rgb+" ")
        }
        let project=UUID()
        let test=try save("Separate checks",rows+[reading(15,100,xyz:"94 98 89",white:true)]),table=try WorkTable.read(test)[0]
        var pair=work
        pair.record.project=project
        let file=pair.add(test)
        pair.record.candidateFits?[b.id.uuidString]=fitInfo
        pair.record.a=a.id;pair.record.b=b.id;pair.record.evidence=file.id;pair.record.checked=Date()
        pair.record.evidenceOrigins=Dictionary(uniqueKeysWithValues:[a,b].map{($0.id.uuidString+"/"+file.id.uuidString+"/0",PatchOrigin(kind:.separate,reference:"New print"))})
        func result(_ p:OpenWork,_ ids:[UUID])throws->ReadingsCheck {
            let files=ids.compactMap{id in p.record.files.first{$0.id==id}}
            let ref=p.record.files.first{$0.id==file.id}!
            guard let check=try WorkInspector.readingsCheck(p,files:files,profiles:files.map{_ in profile},readings:(ref,table,0),association:nil) else{throw WorkError("Missing independent check.")}
            return check
        }
        let both=try result(pair,[a.id,b.id])
        guard let index=both.fields.firstIndex(of:"Outside both fits"),
              both.rows.filter({$0[index] != "—"}).count==4,
              both.rows.first(where:{$0[0]=="14"})?[index]=="—",
              both.rows.first(where:{$0[0]=="10"})?[index]=="Interior · equal RGB",
              both.rows.first(where:{$0[0]=="11"})?[index].contains("A C*ab < 5")==true,
              both.notes.contains(where:{$0.contains("1 on faces, 1 on edges or corners, 1 with equal RGB") && $0.contains("A 1, B 1")}) else{
            throw WorkError("A shared check omitted unseen samples, counted a fitted recipe or confused equal RGB with predicted neutrals.")
        }
        let location=path("Shared check.lightpresswork")
        try pair.keep(to:location,staging:path("Shared staging"),progress:Progress())
        let heldPair=try OpenWork.package(location)
        guard let entries=heldPair.record.checks,entries.count==2 else{throw WorkError("The saved pair lost a check.")}
        for entry in entries {
            let restored=try OpenWork.savedValidation(in:location,project:project,check:entry)
            let sides=[restored.record.a,restored.record.b].compactMap{$0}
            let replay=try result(restored,sides)
            try checkColor(sides==[a.id,b.id] && restored.record.selected==entry.profile &&
                           restored.record.checked==heldPair.record.checked && restored.record.evidence==file.id &&
                           restored.record.evidenceTable==entry.table && replay.matchesSavedCheck &&
                           replay.rows==both.rows && replay.fields==both.fields,"opening a side of a saved comparison lost its partner, date or shared coverage")
        }
        var stale=entries[0];stale.inputSHA256="old"
        try checkColor((try? OpenWork.savedValidation(in:location,project:UUID(),check:entries[0]))==nil,"another project opened the check")
        try checkColor((try? OpenWork.savedValidation(in:location,project:project,check:stale))==nil,"a stale History entry opened a different check")
        let saved=try result(heldPair,[b.id,a.id])
        try checkColor(saved.notes==both.notes && saved.rows==both.rows,"saving a check or swapping profiles changed the shared patch list")
        var one=pair;one.record.b=nil
        let solo=path("Single check.lightpresswork")
        try one.keep(to:solo,staging:path("Single staging"),progress:Progress())
        guard let only=try OpenWork.package(solo).record.checks?.first else{throw WorkError("Missing single check.")}
        let restored=try OpenWork.savedValidation(in:solo,project:project,check:only)
        let single=try result(restored,[a.id])
        try checkColor(restored.record.a==a.id && restored.record.b==nil && single.matchesSavedCheck,"a saved single check opened with a second side or lost its date")
        try checkColor(single.fields.contains("Outside fit") && !single.fields.contains("Outside both fits"),"a single profile claimed a comparison")
        pair.record.candidateFits?[b.id.uuidString]?.basis=basis
        let different=try result(pair,[a.id,b.id])
        try checkColor(!different.fields.contains("Outside both fits") && different.notes.contains(where:{$0.contains("separately")}),"a combined check compared different FWA results")
    }
    let chart=path("Controls.ti2"),roles=path("patch-roles.csv")
    try Data("CTI2\nBEGIN_DATA_FORMAT\nSAMPLE_ID RGB_R RGB_G RGB_B\nEND_DATA_FORMAT\nBEGIN_DATA\n2 50 50 50\nEND_DATA\n".utf8).write(to:chart)
    try Data("sample_id,role,chart\n2,control,Controls\n".utf8).write(to:roles)
    let target=work.add(chart),manifest=work.add(roles)
    work.depend(target,on:[manifest]);work.record.targets[check.id.uuidString]=target.id.uuidString
    work.record.a=a.id;work.record.b=b.id;work.record.evidence=check.id;work.record.checked=Date()
    work.record.evidenceOrigins=Dictionary(uniqueKeysWithValues:[a,b].map{($0.id.uuidString+"/"+check.id.uuidString+"/0",PatchOrigin(kind:.separate,reference:"Separate controls"))})
    do {
        _=try WorkInspector.readingsCheck(work,files:[a,b],profiles:[profile,profile],readings:(check,held,0),association:nil,job:job)
        throw WorkError("A canceled readings comparison produced results.")
    }catch is CancellationError {}
    guard let display=try WorkInspector.readingsCheck(work,files:[a,b],profiles:[profile,profile],readings:(check,held,0),association:nil) else{throw WorkError("No control comparison.")}
    try checkColor(display.fields.contains("A · measured Lab · "+ProfileBasis.standard.label) && display.fields.contains("B · measured Lab · "+basis.label),"the measured columns omitted their respective color bases")
    let columns=display.fields.indices.filter{display.fields[$0].contains("Max control")}
    try checkColor(columns.count==2 && columns.allSatisfy{display.rows[0][$0]=="0.000"},"control comparison used recorded instead of common-basis values")
    let archive=path("Saved controls.lightpresswork")
    try work.keep(to:archive,staging:path("staging"),progress:Progress())
    var reopened=try OpenWork.package(archive)
    let results=reopened.record.checks ?? []
    guard let evidence=reopened.record.files.first(where:{$0.id==check.id}) else{throw WorkError("Missing saved evidence.")}
    let savedFiles=[a,b].compactMap{item in reopened.record.files.first{$0.id==item.id}}
    func savedMatch()throws->Bool {
        try WorkInspector.readingsCheck(reopened,files:savedFiles,profiles:[profile,profile],readings:(evidence,held,0),association:nil)?.matchesSavedCheck==true
    }
    try checkColor(savedFiles.count==2 && !display.matchesSavedCheck,"a new check claimed an entry in History")
    try checkColor(try savedMatch(),"a saved check lost its matching History status")
    reopened.record.evidenceOrigins=nil
    try checkColor(try !savedMatch(),"an edited origin still matched the saved check")
    try checkColor(results.count==2 && results.allSatisfy{$0.transform.contains("spectra") && $0.populations?.first?.maxControlVariation==0},"saved control variations differed from the two displayed results")
    do {
        // The recorded XYZ of these spectral readings is wrong, so only a check that knows the fit used spectra recalculates it
        let project=UUID(),elsewhere=path("Another project.lightpresswork")
        var owned=work;owned.record.project=project;owned.record.checked=nil;owned.record.checks=nil
        try owned.keep(to:elsewhere,staging:path("Another staging"),progress:Progress())
        let packages=try [archive,elsewhere].map{($0,try OpenWork.package($0).record)}
        func entry(_ file:WorkFile,_ folder:URL,_ project:UUID?,_ source:CatalogProfile.Source)throws->CatalogProfile {
            guard var entry=ProfileCatalog.entry(try OpenWork.package(folder).url(file),source:source,origin:"Test") else{throw WorkError("Couldn’t read a saved profile.")}
            entry.occurrence=file.id;entry.projectID=project
            return entry
        }
        let unassigned=try entry(a,archive,nil,.imported),revision=try entry(b,elsewhere,project,.project)
        let keptID=UUID(uuidString:elsewhere.deletingPathExtension().lastPathComponent)
        for entries in [[unassigned],[unassigned,revision],[revision,unassigned]] {
            let opened=try Explorer.catalogWork(entries,mode:"Check",packages:packages){_ in keptID}
            try checkColor([opened.record.a,opened.record.b].compactMap{$0}==entries.compactMap(\.occurrence),"inherited build files replaced the chosen profiles in A or B")
            guard let mine=opened.record.files.first(where:{$0.id==a.id}),let reading=opened.record.files.first(where:{$0.id==source.id}) else{throw WorkError("A selected profile lost its fit.")}
            let checked=try opened.measured(reading,table:raw,index:0,mapping:ColumnMap.standard(raw)!,for:mine)
            let labs=try checked.mapping.samples(checked.table).map(\.lab),recorded=try ColumnMap.standard(raw)!.samples(raw).map(\.lab)
            try checkColor(labs==values.map(\.lab) && workDE00(labs[1],recorded[1])>10,"a profile checked outside its project used the recorded XYZ of a spectral fit")
        }
        let damaged=path("Damaged.lightpresswork")
        try FileManager.default.copyItem(at:elsewhere,to:damaged)
        guard let held=packages[1].1.files.first(where:{$0.id==source.id}) else{throw WorkError("The saved fit has no readings.")}
        let member=OpenWork.member(held,damaged)
        try FileManager.default.removeItem(at:member);try Data("changed".utf8).write(to:member)
        func open(_ mode:String)throws->OpenWork {try Explorer.catalogWork([revision],mode:mode,packages:[(damaged,packages[1].1)]){_ in nil}}
        try checkColor(try open("Proof").record.a==b.id,"a damaged reading stopped a proof of an intact profile")
        try checkColor((try? open("Check"))==nil,"a check opened without the damaged readings its fit needs")
    }
    let broken=ProfileBasis(illuminant:"broken.sp",observer:"1931_2",light:Data("invalid spectrum".utf8))
    let failed=path("Invalid light"),log=failed.appendingPathComponent("colprof.log")
    var recipe=PrinterBuildRecipe();recipe.mapping="";recipe.quality="l"
    var result=""
    do{_=try CandidateBuild(full,reference:nil,matte:false,name:"Bad spectrum",folder:failed,basis:broken,recipe:recipe)}catch{result=error.localizedDescription}
    let error=try String(contentsOf:log,encoding:.utf8).components(separatedBy:.newlines).first{$0.contains("Diagnostic:") || $0.contains("Error")}
    try checkColor(error.map(result.contains)==true && result.contains(log.path),"ArgyllCMS process error did not include the original line and log path")
    let channels=[(620.0,48.0),(540.0,38.0),(440.0,41.0)]
    let weights=wavelengths.map{wave in channels.map{peak,width in exp(-0.5*pow((Double(wave)-peak)/width,2))}}
    let sheet=(0..<125).map{i->String in
        let rgb=[i/25,i/5%5,i%5].map{$0*25}
        let light=rgb.map{pow(Double($0)/100,1.7)}
        let bands=weights.map{w in
            let y=zip(light,w).reduce(0){$0+$1.0*$1.1}/w.reduce(0,+)
            return String(format:"%.5f",2.3+89*y)
        }
        return ([String(i+1)]+rgb.map(String.init)+["1","1","1"]+bands).joined(separator:" ")
    }
    let synthetic=try save("M0 spectrum",sheet)
    let forward=try CandidateBuild(synthetic,reference:nil,matte:false,name:"Forward",folder:path("D50 build"),recipe:recipe)
    let located=try save("Located",sheet.enumerated().map{$0.element+" \"A\"\"\($0.offset+1)\""},locations:true)
    for input in [synthetic,located] {
        try verifyForwardAgreement(readings:input,profile:forward.profile,in:folder)
    }
    let readings=WorkTable(kind:"CTI3",fields:["SAMPLE_ID","SAMPLE_LOC"],rows:[["Row 1","A 1"],["Row 1","B 1"]])
    let report=["[0.000000] Row 1 @ B 1: 1 1 1 -> 99 0 0 should be 99 0 0",
                "[0.000000] Row 1 @ A 1: 0 0 0 -> 19 0 0 should be 19 0 0"]
    let matched=try profcheckRows(report.joined(separator:"\n"),matching:readings,channels:3)
    try checkColor(matched.map{$0.measured.l}==[19,99],"profcheck rows lost multiword IDs or locations")
    for invalid in [[report[0]],report+[report[0]],[report[0],report[1].replacingOccurrences(of:"19",with:"NaN")]] {
        try checkColor((try? profcheckRows(invalid.joined(separator:"\n"),matching:readings,channels:3))==nil,"ambiguous or incomplete profcheck output passed")
    }
    recipe.values["f"]="M2"
    var plan=PatchPlan(roles:Array(repeating:.fit,count:sheet.count));plan.roles[62] = .holdout
    let build=try CandidateBuild(synthetic,reference:nil,matte:false,name:"UV simulation",folder:path("UV build"),patches:plan,recipe:recipe)
    let receipt=try JSONSerialization.jsonObject(with:Data(contentsOf:build.settings)) as? [String:Any]
    let trained=try WorkTable.read(build.fittedReadings)[0],reserved=try WorkTable.read(build.heldOut!)[0]
    try checkColor(build.usedSpectra && build.measurementMode=="M0" && (receipt?["arguments"] as? [String])?.contains("-fM2")==true && receipt?["usedSpectra"] as? Bool==true,"the spectral build omitted the simulation or its evidence basis")
    try checkColor(trained.rows.count==124 && reserved.rows.count==1 && reserved.rows[0][0]=="63" && !trained.rows.contains{$0[0]=="63"},"a spectral holdout entered the fit")
    do {
        // chartread’s M condition can be recorded by the app alone, so the stored TI3 may not declare it
        let unlabeled=path("Unlabeled.ti3")
        try Data(try String(contentsOf:synthetic,encoding:.utf8).replacingOccurrences(of:"MEASUREMENT_CONDITION \"M0\"\n",with:"").utf8).write(to:unlabeled)
        let built=try CandidateBuild(unlabeled,reference:nil,matte:false,name:"Recorded mode",folder:path("Recorded mode"),recipe:recipe,measurementMode:"M0")
        let icc=try WorkICC(built.profile)
        guard let training=icc.training else{throw WorkError("The compensated profile stored no readings.")}
        let unknown=ProfileMeasurements(icc,training:training,basis:built.basis),stored=ProfileMeasurements(icc,training:training,basis:built.basis,mode:built.measurementMode)
        try checkColor(unknown?.fit==nil && unknown?.fitIssue?.contains("Confirm an M0 or M1")==true,"whitener compensation guessed the condition of unlabeled readings")
        let converted=path("Hand converted.ti3")
        _=try runLayoutTool(argyllTool("spec2cie"),in:folder,arguments:["-fM2","-i","D50","-o","1931_2",unlabeled.lastPathComponent,converted.lastPathComponent])
        let table=try WorkTable.read(converted)[0],samples=try ColumnMap.standard(table)!.samples(table)
        guard let paper=samples.first(where:{$0.rgb==[1,1,1]})?.lab,let fit=stored?.fit else{throw WorkError("A stored whitener-compensated fit could not be evaluated · "+(stored?.fitIssue ?? "no issue"))}
        let predicted=try icc.predict(samples.flatMap{$0.rgb.map(Float.init)},absolute:true)
        let errors=zip(predicted,samples).map{workDE00($0,$1.lab)}
        try checkColor(stored?.mode=="M0" && stored?.paper.map{workDE00($0,paper)<0.001}==true && abs(fit.worst-errors.max()!)<0.01,
                       "the stored fit disagrees with spec2cie · worst \(fit.worst) against \(errors.max()!)")
        let cached=RevisionFit.Cache()
        func cells(_ mode:String?)->[String] {RevisionFit(file:built.profile,digest:icc.digest,basis:built.basis,mode:mode,requiresReceipt:true).cells(using:cached)}
        try checkColor(cells("M0")==["125",String(format:"%.2f",fit.median),String(format:"%.2f",fit.worst)] && cells(nil)==["125","Conversion failed","–"],
                       "the revision list ignored the recorded measurement condition · \(cells("M0"))")
    }
}

private func verifyColorMapping(in root:URL)throws {
    func flags(_ value:PrinterBuildRecipe)throws->[String]{
        try value.options(matte:true,name:"Profile",reference:"source.icc",imageFlags:[],basis:.standard,spectral:false,channels:.rgb)
    }
    var recipe=PrinterBuildRecipe()
    for n in ["3","3.1","4"] {
        recipe.values["V"]=n
        try checkColor(((try? flags(recipe)) != nil)==(n=="3"),"unexpected colprof dark-region range")
    }
    recipe.values["V"]=nil
    for invalid in ["12.5","1e1","+5","-5"," 10","10 ","0"] {
        recipe.mapping="-S";recipe.values["sourceCompression"]=invalid
        try checkColor((try? flags(recipe))==nil,"a noninteger ICC compression was accepted")
        recipe.mapping="-s";recipe.source="Percentage";recipe.percent=invalid;recipe.expansion=""
        try checkColor((try? flags(recipe))==nil,"a noninteger compression was accepted")
        recipe.percent="30";recipe.expansion=invalid
        try checkColor((try? flags(recipe))==nil,"a noninteger expansion was accepted")
        recipe=PrinterBuildRecipe()
    }
    recipe.source="Percentage";recipe.percent="100"
    try checkColor(try flags(recipe).contains("100"),"perceptual compression lost the 100% endpoint")
    recipe.values["T"]="s"
    try checkColor(recipe.separateSaturation && (try? flags(recipe))==nil,"an implicit saturation override collapsed the gamut")
    recipe.percent="30";recipe.values["t"]="rl"
    try checkColor((try? flags(recipe))==nil,"Lab and Jab intents were mixed")
    recipe.mapping="";recipe.values["P"]="on"
    try checkColor(try flags(recipe).allSatisfy{!["-P","-trl","-Ts","-cmt","-dpp"].contains($0)},"ineffective gamut diagnostics were still emitted")
    func described(_ name:String,_ key:String?=nil,_ value:String="")->(flags:[String],field:String?,message:String) {
        var draft=PrinterBuildRecipe();draft.mapping="";draft.quality="l"
        if let key {draft.values[key]=value}
        do {return (try draft.options(matte:false,name:name,reference:nil,imageFlags:[],basis:.standard,spectral:false,channels:.rgb),nil,"")}
        catch {return ([],(error as? PrinterBuildProblem)?.field,error.localizedDescription)}
    }
    func argument(_ flags:[String],_ flag:String)->String? {flags.lastIndex(of:flag).flatMap{$0+1<flags.count ? flags[$0+1]:nil}}
    for (typed,stored) in [("P900 · Cotton Rag · Fine","P900 - Cotton Rag - Fine"),("Café Étude","Cafe Etude"),("Plain","Plain")] {
        let made=described(typed)
        try checkColor(argument(made.flags,"-D")==stored && argument(made.flags,"-O")==typed+".icc","“\(typed)” became “\(argument(made.flags,"-D") ?? made.message)” inside the ICC")
    }
    let symbol=described("Rag ☃ 7")
    try checkColor(symbol.field=="name" && symbol.message.contains("☃") && symbol.message.contains("Profile name"),"a character colprof cannot store was not named · "+symbol.message)
    for (key,title) in [("A","Manufacturer"),("M","Model"),("C","Copyright"),("H","Characterization target tag")] {
        for bad in ["-Epson","—Epson"," - Epson"] {
            let refused=described("Plain",key,bad)
            try checkColor(refused.field==key && refused.message.contains(title) && refused.message.contains("dash"),"“\(bad)” in \(title) reached colprof as an option")
        }
        try checkColor(argument(described("Plain",key,"© Étude-7").flags,"-"+key)=="(C) Etude-7","\(title) text was not stored in plain characters")
    }
    do {
        let folder=root.appendingPathComponent("Text tags")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let levels=[0.0,50,100]
        let rows=levels.flatMap{r in levels.flatMap{g in levels.map{b in "\(r) \(g) \(b) \(8+0.3*r+0.4*g+0.2*b) \(0.4*r-0.4*g) \(0.3*(r+g)/2-0.3*b)"}}}.enumerated().map{"\($0.offset+1) "+$0.element}
        let readings=folder.appendingPathComponent("Readings.ti3")
        try Data((["CTI3","DEVICE_CLASS \"OUTPUT\"","COLOR_REP \"RGB_LAB\"","NUMBER_OF_FIELDS 7","BEGIN_DATA_FORMAT","SAMPLE_ID RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B","END_DATA_FORMAT","NUMBER_OF_SETS \(rows.count)","BEGIN_DATA"]+rows+["END_DATA",""]).joined(separator:"\n").utf8).write(to:readings)
        var draft=PrinterBuildRecipe();draft.mapping="";draft.quality="l";draft.values["C"]="© Étude"
        let built=try CandidateBuild(readings,reference:nil,matte:false,name:"P900 · Fine",folder:folder.appendingPathComponent("Build"),recipe:draft)
        let bytes=try Data(contentsOf:built.profile)
        try checkColor(built.profile.lastPathComponent=="P900 · Fine.icc" && bytes.range(of:Data("P900 - Fine".utf8)) != nil && bytes.range(of:Data("(C) Etude".utf8)) != nil && bytes.range(of:Data("P900 ?".utf8))==nil,
                       "colprof stored a damaged description or copyright")
    }
    try verifyImageMapping(root:root)
    let image=root.appendingPathComponent("Linked image.tif")
    try FileManager.default.createSymbolicLink(at:image,withDestinationURL:root.appendingPathComponent("image-mapping/test.tif"))
    let experiment=MappingExperiment(name:"Artwork",baseline:WorkFile(id:UUID(),path:"Baseline.icc"),expectedFitDigest:"fixture",image:WorkFile(id:UUID(),path:"test.tif"),imageURL:image)
    for code in ["p","rl","al"] {
        let folder=root.appendingPathComponent("Image "+code)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        var source=PrinterBuildRecipe()
        source.values["c"]="pp a:50 b:20";source.values["t"]=code
        if code != "p" {source.values["nP"]="on"}
        let built=try MappingExperiment.prepare(reference:nil,experiment:experiment,folder:folder,recipe:source)
        try checkColor(ProjectFolderExport.regularMember(folder.appendingPathComponent("artwork.tif"),in:folder),"an image gamut retained an external artwork link")
        let expected=code=="p" ? ["-pj","-ip","-cpp","-ca:50","-cb:20"]:["-pl",code=="rl" ? "-ir":"-ia"]
        let header=try String(contentsOf:folder.appendingPathComponent("artwork.gam"),encoding:.utf8)
        try checkColor((built.receipt["imageGamutArguments"] as? [String])?.starts(with:expected)==true && header.contains(code=="p" ? "COLOR_REP \"JAB\"":"COLOR_REP \"LAB\""),"the artwork gamut ignored source viewing conditions or PCS for "+code)
    }
}
