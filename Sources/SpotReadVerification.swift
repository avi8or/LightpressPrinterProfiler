import AppKit

/// Uses synthetic spotread 3.5.0 output to exercise the parser across chunk boundaries
func verifySpotreadReader()throws {
    func check(_ ok:Bool,_ detail:String)throws{if !ok{throw WorkError("Spot reader verification: "+detail)}}
    let menu="\r\nPlace instrument on spot to be measured,\r\nand hit [A-Z] to read white and setup FWA compensation (keyed to letter)\r\n[a-z] to read and make FWA compensated reading from keyed reference\r\n'r' to set reference, 's' to save spectrum,\r\n'h' to toggle high res., 'k' to do a calibration\r\nHit ESC or Q to exit, instrument switch or any other key to take a reading: "
    let session="Connecting to the instrument ..\r\nInstrument Type:   X-Rite i1 Pro 3 Plus\r\nSerial Number:     0001234\r\nAperture:          8.0 mm\r\nPolarized Measurement ? : Yes\r\nInit instrument success !\r\n\r\n"
        + "Place the instrument on its reflective white reference S/N 0001234,\r\n and then hit any key to continue,\r\n or hit Esc or Q to abort: \r\nCalibration complete\r\n"+menu
        + "\r\n\r\nSpectrum from 380.000 to 730.000 nm in 4 steps\r\n0.25, 0.5, 0.75, 1\r\n\r\n Result is XYZ: 41.129953 43.066378 31.262763, D50 Lab: 71.600000 -1.199999 6.300000\r\n"+menu
        + "\r\n\r\nSpot read failed due to misread (Sample read failure)\r\nHit Esc or Q to give up, any other key to retry:\r\n"+menu
        + "\r\n\r\nSpot read failed due to the sensor being in the wrong position\r\n(Sensor should be in surface position)\r\n"+menu
        + "\r\n Reference is now XYZ: 41.129953 43.066378 31.262763 Lab: 71.600000 -1.199999 6.300000\r\n"+menu
        + "\r\n\r\nSpot read stopped at user request!\r\nHit Esc or Q to give up, any other key to retry:"
    let expected:[SpotEvent]=[.instrument(key:"Instrument Type",value:"X-Rite i1 Pro 3 Plus"),.instrument(key:"Serial Number",value:"0001234"),.instrument(key:"Aperture",value:"8.0 mm"),
        .instrument(key:"Polarized Measurement",value:"Yes"),.calibrate(instruction:"Place the instrument on its reflective white reference S/N 0001234"),.calibrationComplete,.ready,
        .spectrum(start:380,end:730,values:[0.25,0.5,0.75,1]),.reading(xyz:[41.129953,43.066378,31.262763],lab:Lab(l:71.6,a:-1.199999,b:6.3)),.ready,
        .problem(.misread(reason:"Sample read failure")),.ready,.warning(.position("Sensor should be in surface position")),.ready,.feedback("Reference is now XYZ: 41.129953 43.066378 31.262763 Lab: 71.600000 -1.199999 6.300000"),.ready,.stopped,.confirmAbort]
    for size in [session.count,1,7] {
        var reader=SpotreadReader(),events=[SpotEvent](),rest=Substring(session)
        while !rest.isEmpty {events += reader.feed(String(rest.prefix(size)));rest=rest.dropFirst(size)}
        try check(events==expected,"in pieces of \(size) read \(events)")
    }
    var reader=SpotreadReader()
    try check(reader.feed("\nSpot read failed because instruments needs calibration.\n")==[.warning(.needsCalibration)],"calibration needed")
    try check(reader.feed("\nSpot read failed due to communication problem.\nHit Esc or Q to give up, any other key to retry:")==[.problem(.communication)],"communication problem")
    try check(reader.feed("\nSet instrument sensor to calibration position,\n and then hit any key to continue,\n or hit Esc or Q to abort: ")==[.calibrate(instruction:"Set instrument sensor to calibration position")],"another instrument's calibration request is still a calibration")
    try check(reader.feed("\nCalibrating,\n Hit any key to continue,\n or hit Esc or Q to abort: ")==[.calibrate(instruction:"Calibrating")],"a calibration that needs nothing set up first is still asked for")
    try check(reader.feed("\nThere are saved spot readings in the instrument.\nHit ESC or Q to exit, N to not read saved reading,\nany other key to use reading:")==[.unknownPrompt("Use saved readings from the instrument?")],"the stored-reading question is recognized and waits for the operator")
    try check(reader.feed("\nEnter file").isEmpty && reader.feed("name (ie. xxxx.sp): ") == [.unknownPrompt("Enter filename (ie. xxxx.sp):")] && reader.feed("\nResult is XYZ: 1 2, D50 Lab: 3 4 5\n").isEmpty,"a split filename prompt requests text and a broken result is ignored")
    let header="Spectrum from 380 to 730 nm in 4 steps\n"
    let result="Result is XYZ: 1 2 3, D50 Lab: 4 5 6\n"
    for payload in ["","0.1, 0.2\n","0.1, bad, 0.3, 0.4\n","0.1, nan, 0.3, 0.4\n"] {
        try check(reader.feed(header+payload+result)==[.reading(xyz:[1,2,3],lab:Lab(l:4,a:5,b:6))],"an incomplete spectrum leaves the color reading available without spectral data")
    }
    let words=[SpotProblem.misread(reason:"Sample read failure"),.position("Sensor should be in surface position"),.needsCalibration,.communication,.other("x")].map(\.guidance)
    try check(words[0].title=="Reading failed" && words[1].advice=="Sensor should be in surface position. Then read again." && words.allSatisfy{!$0.title.isEmpty && !$0.advice.isEmpty} && Set(words.map(\.title)).count==5,"each problem has its own plain words")
    print("Verified the spot reader on spotread’s phrases split three ways: the instrument’s own description, calibration, readings with spectra, problems and unknown questions.")
}

func verifySpotObservationIntegrity()throws {
    let lab=Lab(l:55,a:1,b:2),event=SpotEvent.reading(xyz:[22,23,24],lab:lab)
    func grid(_ a:Int,_ b:Int,_ offset:Double,columns:Int)throws {
        var state=SpotReadState()
        for (count,shift) in [(a,0.0),(b,offset)] {
            _=state.apply(.spectrum(start:380+shift,end:730+shift,values:Array(repeating:0.5,count:count)))
            _=state.apply(event)
        }
        let rows=try state.csv.split(separator:"\n").map{$0.split(separator:",",omittingEmptySubsequences:false)}
        let bands=rows[0].indices.filter{rows[0][$0].hasSuffix(" nm")}
        guard bands.count==columns,Set(bands.map{rows[0][$0]}).count==columns,
              rows.dropFirst().map({row in bands.filter{!row[$0].isEmpty}.count})==[a,b] else{
            throw WorkError("A mixed spectrum duplicated or dropped a wavelength.")
        }
    }
    try grid(61,106,0,columns:151)
    try grid(36,36,0,columns:36)
    try grid(36,36,0.0002,columns:72)
    var collision=SpotReadState()
    _=collision.apply(.spectrum(start:400,end:400.0000002,values:[0,1]));_=collision.apply(event)
    do {_=try collision.csv;throw WorkError("Two bands in the same column were silently combined.")}
    catch let error as WorkError where error.message.contains("Reading #1") {}

    let wanted=SpotReference(wanted:[WantedColor(name:"Paper",lab:lab)])
    var moving=SpotReadState()
    moving.started(condition:"M1");moving.reference=wanted;moving.perSample=2
    _=moving.apply(event);_=moving.apply(event);moving.setUsed(false,reading:2)
    let prior=moving.readings[1]
    guard let proposal=moving.proposedMove(prior),moving.target==nil,moving.readings[1]==prior else{
        throw WorkError("Proposing a move changed the reading.")
    }
    _=moving.apply(event)
    let newest=moving.last
    guard moving.apply(proposal,undo:false),moving.readings[1].used==false,moving.target==wanted.patches[0],
          moving.last==newest,moving.referenceSummary?.contains("No eligible readings")==true,
          moving.apply(proposal,undo:true),moving.readings[1]==prior,moving.target==nil,moving.last==newest else{
        throw WorkError("Moving or undoing an excluded reading changed a newer reading or lost its original group.")
    }
    guard SpotReadState.Waiting.unknown("Use saved readings from the instrument?").response == .stored,
          SpotReadState.Waiting.unknown("Enter filename").response == .file,
          SpotReadState.Waiting.unknown("Continue?").response == .key,SpotReadState.Waiting.ready.response == .none else{
        throw WorkError("Saved readings, a spectrum file and typed responses used the same entry controls.")
    }
    var state=SpotReadState()
    state.started(condition:"M1");_=state.apply(event);_=state.apply(.luminance(y:22,lightness:53));state.ended()
    let kept=state.observations
    state.reference=wanted;state.assignClosest()
    guard state.current==nil,state.last==nil,state.observations==kept,state.summary.contains("2 readings") else{
        throw WorkError("A luminance reading left an older color active.")
    }
    let archive=SpotReadPage.Archive(version:1,name:"Mixed",readings:state.readings,photometry:state.photometry)
    var reopened=try JSONDecoder().decode(SpotReadPage.Archive.self,from:JSONEncoder().encode(archive)).restored()
    reopened.reference=wanted;reopened.assignClosest()
    guard reopened.observations==kept else{throw WorkError("Reopened readings were reassigned implicitly.")}
    reopened.assignClosest(readingID:kept.readings[0].id)
    guard reopened.readings[0].patch==wanted.patches[0] else{throw WorkError("An explicitly selected color was unavailable.")}
    _=state.apply(event);state.assignClosest()
    let order=try state.csv.split(separator:"\n").dropFirst().compactMap{Int($0.prefix(while:{$0 != ","}))}
    guard state.last?.number==3,state.last?.patch==wanted.patches[0],order==[1,2,3],
          SpotReadPage.rows(state).compactMap(\.reading)==[3,2,1] else{throw WorkError("Color and luminance readings lost their order or grouping.")}

    let digest=String(repeating:"a",count:64),key="source/absolute-D50/"+digest
    let patch=SpotReference.Patch(id:"A1",location:nil,rgb:[0.5,0.5,0.5],lab:lab)
    let reference=SpotReference(patch:patch,name:"ICC prediction",digest:digest,project:nil,key:key)
    let before=state.observations
    state.reference=reference;state.target=reference.patches[0];state.assignClosest()
    guard state.observations==before,reference.readOnlyComparison,!reference.estimated else{
        throw WorkError("An ICC prediction rewrote the preceding measurement.")
    }
    _=state.apply(event)
    var legacy=state.readings
    legacy[legacy.count-1].patch?.absoluteD50ProfileSHA256=nil
    try reopened.restore(legacy,photometry:state.photometry)
    let csv=try reopened.export(reference:key)
    guard reopened.last?.patch?.absoluteD50ProfileSHA256==digest,
          reopened.checkBreakdown(reference:key)?.detail.contains("ICC prediction · Absolute D50")==true,
          csv.contains("ICC prediction L*"),csv.contains(digest),csv.contains("ICC prediction · Absolute D50") else{
        throw WorkError("A saved ICC prediction lost the profile or absolute D50 intent.")
    }
    let help=InstrumentPort.Help(executable:URL(fileURLWithPath:"/unused"),text:" -c listno\n 1 = 'i1 Pro 3'\n 2 = 'DTP51'\n -F filter\n")
    let context=SpotOptions.Context(help:help)
    var live=SpotReadState()
    live.started(condition:"M1");live.usePaperKey("A");_=live.apply(.feedback("FWA content = 1"))
    let spectral=context.capabilities(override:"1"),color=context.capabilities(override:"2")
    guard live.paperSlots["A"] != nil,spectral.spectral==true,color.spectral==false else{throw WorkError("Reader capabilities or live paper slots were lost.")}
    live.started(condition:ChartAcquisition.native)
    guard live.paperSlots.isEmpty else{throw WorkError("Paper slots crossed a connection boundary.")}
    let profile=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".icc")
    guard let a=CGColorSpace(name:CGColorSpace.sRGB)?.copyICCData(),let b=CGColorSpace(name:CGColorSpace.displayP3)?.copyICCData() else{throw WorkError("Missing profile fixtures.")}
    try (a as Data).write(to:profile,options:.withoutOverwriting)
    defer{try? FileManager.default.removeItem(at:profile)}
    let expected=try WorkICC(profile).digest
    try (b as Data).write(to:profile,options:.atomic)
    do {
        _=try WantedChart.lookup([WantedColor(name:"Paper",lab:lab)],profile:profile,expectedDigest:expected)
        throw WorkError("A replaced catalog profile produced wanted color recipes.")
    }catch let error as WorkError where error.message==WantedChart.changedProfile {}
}

func verifySpotReadState()throws {
    try verifySpotObservationIntegrity()
    func check(_ ok:Bool,_ detail:String)throws{if !ok{throw WorkError("Spot Read state verification: "+detail)}}
    func near(_ a:Double,_ b:Double)->Bool {abs(a-b)<0.0005}
    let space:[UInt8]=[32]
    var state=SpotReadState()
    try check(!state.connected && state.read().isEmpty && state.quit().isEmpty && state.display(requested:"M1").primary=="Connect" && state.summary=="No readings yet.","nothing is sent with no instrument connected")
    state.started(condition:"M1")
    try check(state.display(requested:"M1").title=="Connecting to the instrument…" && !state.display(requested:"M1").primaryEnabled,"connecting asks nothing of the person")
    for (key,value) in [("Instrument Type","Test Meter"),("Serial Number","42"),("Polarized Measurement","No")] {_=state.apply(.instrument(key:key,value:value))}
    try check(state.instrumentName=="Test Meter" && state.serial=="42" && state.polarised==false,"the instrument is known only by what it reported")
    _=state.apply(.calibrate(instruction:"Place the instrument on its reflective white reference S/N 42"))
    var shown=state.display(requested:"M1")
    try check(shown.title=="Place the instrument on its white tile" && shown.hint=="Tile S/N 42. Then choose “Continue”." && shown.primary=="Continue" && state.calibrate().isEmpty,"calibration is asked for in plain words")
    try check(state.read()==space && state.apply(.ready).isEmpty && state.waiting == .ready,"Continue answers the calibration and the menu follows")
    try check(state.display(requested:"M1").title=="Read a color" && state.read()==space && state.waiting == .working,"Read takes a reading")
    let first:[Double]=[41.129953,43.066378,31.262763],firstLab=Lab(l:71.6,a:-1.199999,b:6.3)
    _=state.apply(.spectrum(start:380,end:730,values:[0.1,0.2,0.3]));_=state.apply(.reading(xyz:first,lab:firstLab));_=state.apply(.ready)
    shown=state.display(requested:"M1")
    try check(state.readings.count==1 && state.readings[0].sample=="Sample 1" && state.readings[0].condition=="M1" && state.readings[0].spectrum?.values.count==3
              && shown.title=="Sample 1" && shown.now==firstLab && shown.values.contains("71.6") && shown.values.contains("XYZ") && state.summary=="1 sample · 1 reading","a reading is shown with its values")

    // An instrument switch can deliver a result without an app command
    state.perSample=3
    _=state.apply(.spectrum(start:380,end:730,values:[9,9,9]));_=state.apply(.problem(.misread(reason:"x")));_=state.apply(.ready)
    let more:[[Double]]=[[33.130745,30.402538,40.349431],[33.6,30.9,40.9],[30.1,27.6,37.0]]
    for xyz in more {_=state.apply(.reading(xyz:xyz,lab:labFromXYZ(xyz[0]/100,xyz[1]/100,xyz[2]/100)));_=state.apply(.ready)}
    var sample=state.samples[0]
    let mean=(0..<3).map{axis in more.map{$0[axis]}.reduce(0,+)/3},expected=labFromXYZ(mean[0]/100,mean[1]/100,mean[2]/100)
    try check(state.samples.map(\.name)==["Sample 2","Sample 1"] && sample.readings.count==3 && near(sample.lab!.l,expected.l) && near(sample.lab!.a,expected.a) && near(sample.lab!.b,expected.b),"three readings make one sample, averaged as XYZ")
    let away=more.map{workDE00(expected,labFromXYZ($0[0]/100,$0[1]/100,$0[2]/100))}
    try check(sample.spread.map{near($0.average,away.reduce(0,+)/3) && near($0.most,away.max()!)}==true && away.max()!>away.reduce(0,+)/3 && state.readings[1].spectrum==nil && state.display(requested:"M1").title=="Sample 2: average of 3","the spread is each reading's distance from the sample's mean, and a spectrum whose reading failed reaches no other reading")
    state.setUsed(false,reading:4);sample=state.samples[0]
    let kept=(0..<3).map{axis in (more[0][axis]+more[1][axis])/2},keptLab=labFromXYZ(kept[0]/100,kept[1]/100,kept[2]/100)
    try check(sample.readings.count==3 && sample.used.count==2 && near(sample.lab!.l,keptLab.l) && state.readings.count==4 && state.summary=="2 samples · 4 readings kept · 1 left out of averages"
              && state.display(requested:"M1").inclusion=="2 of 3 included · 1 excluded","a reading left out stays in the list and leaves the average")
    state.setUsed(false,reading:2);state.setUsed(false,reading:3);shown=state.display(requested:"M1")
    try check(shown.title=="Sample 2: all readings excluded","a sample with every reading left out is titled \"Sample 2: all readings excluded\": \(shown.title)")
    try check(shown.now==nil,"a sample with every reading left out shows no color as its own: \(String(describing:shown.now))")
    try check(shown.values.isEmpty,"a sample with every reading left out shows no figures: \(shown.values)")
    try check(shown.hint=="Select a reading in the Use column to include it in the average.","a sample with every reading left out says \"Select a reading in the Use column to include it in the average.\": \(shown.hint)")
    var disconnected=state
    disconnected.ended()
    let empty=disconnected.display(requested:"M1")
    try check(empty.primary=="Connect" && empty.primaryEnabled && empty.title==shown.title && empty.hint==shown.hint &&
              SpotReadPage.rows(disconnected).contains{$0.displayName.hasSuffix(" · All readings excluded")},"an empty average still explains how to restore readings after disconnecting")
    disconnected.setUsed(true,reading:2)
    try check(disconnected.display(requested:"M1").title=="Connect an instrument" && !SpotReadPage.rows(disconnected).contains{$0.emptyAverage},"restoring a reading clears the empty average without reconnecting")
    state.setUsed(true,reading:2);state.setUsed(true,reading:3)
    _=state.apply(.reading(xyz:first,lab:firstLab))
    try check(state.readings.last?.sample=="Sample 3","a full sample is followed by the next, however many of its readings count")
    state.newSample();_=state.apply(.reading(xyz:first,lab:firstLab))
    try check(state.readings.last?.sample=="Sample 4" && state.samples[1].readings.count==1,"New Sample starts the next sample before the present one is full")

    var reader=SpotreadReader()
    let beforeCommand=state.readings.count
    for line in ["Reference is now XYZ: 1 2 3","Writing file 'sample.sp' succeeded"] {
        try check(reader.feed(line+"\n")==[.feedback(line)] && state.apply(.feedback(line)).isEmpty && state.commandFeedback==line && state.readings.count==beforeCommand,"an instrument response acknowledges the command without creating a reading")
    }

    _=state.apply(.problem(.misread(reason:"Sample read failure")))
    shown=state.display(requested:"M1")
    try check(shown.tone == .danger && shown.title=="Reading failed" && shown.primary=="Retry" && state.read()==space && state.apply(.ready)==space && state.apply(.ready).isEmpty,"after a misread, Read answers the question and then takes the reading, once")
    let tile=SpotEvent.calibrate(instruction:"Place the instrument on its reflective white reference S/N 42")
    _=state.read()
    try check(state.apply(.warning(.needsCalibration)).isEmpty && state.apply(tile).isEmpty && state.read()==space && state.apply(.ready).isEmpty,"nothing is read unasked after a calibration, when the instrument is on its tile")
    _=state.read();_=state.apply(.warning(.needsCalibration));_=state.apply(tile);_=state.read();_=state.apply(.problem(.other("Calibration failed")))
    try check(state.read()==space && state.apply(.calibrationComplete).isEmpty && state.apply(.ready).isEmpty && state.waiting == .ready,"Retry after a failed calibration took a reading of the white tile")
    _=state.apply(.unknownPrompt("any other key to use reading:"))
    try check(!state.display(requested:"M1").primaryEnabled && state.read().isEmpty,"an unknown question is left to the console")
    _=state.apply(.ready)
    try check(state.display(requested:"M3").primary=="Reconnect" && state.display(requested:"M3").title=="Reconnect to use M3?" && state.calibrate()==[107] && state.quit()==[113],"another condition waits for a reconnection; Calibrate and Disconnect use spotread's keys")

    let chart="CTI3\nDEVICE_CLASS \"OUTPUT\"\nMEASUREMENT_CONDITION \"M1\"\nNUMBER_OF_FIELDS 8\nBEGIN_DATA_FORMAT\nSAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 5\nBEGIN_DATA\n"
        + "1 \"A1\" 0 0 0 20.0 0.0 0.0\n2 \"A2\" 50 50 50 72.6 -1.2 6.3\n3 \"B1\" 100 0 0 50.0 60.0 40.0\n4 \"B2\" 50 50 50 72.2 -1.0 6.1\n5 \"B3\" 0 0 100 30.0 20.0 -50.0\nEND_DATA\n"
    let reference=try SpotReference(name:"Chart",table:WorkTable.read(Data(chart.utf8)).first!,condition:nil)
    for targeted in [false,true] {
        var pair=SpotReadState();pair.perSample=2
        for serial in ["A","B"] {
            pair.started(condition:"M1");_=pair.apply(.instrument(key:"Instrument Type",value:"Test Meter"))
            _=pair.apply(.instrument(key:"Serial Number",value:serial))
            if targeted {pair.reference=reference;pair.target=reference.patches[0]}
            _=pair.apply(.reading(xyz:first,lab:firstLab));pair.ended()
        }
        try check(pair.samples.map(\.readings.count)==[1,1],"different instrument serials must produce separate samples, including on the same chart patch")
        if targeted {try check(pair.comparison(reference:reference.key)?.count==1 && pair.summary.hasPrefix("1 patch checked across 2 samples"),"two instruments measuring the same patch must count one patch")}
        var legacy=pair.readings
        legacy[1].group=legacy[0].group
        var restored=SpotReadState();try restored.restore(legacy);restored.setUsed(false,reading:1)
        let inputs=restored.samples.compactMap(ComparisonInput.init)
        try check(inputs.count==1 && inputs[0].instrument=="Test Meter · S/N B" && inputs[0].members?.map(\.number)==[2],"restoring an older mixed group and excluding its first reading must credit B alone")
    }
    let twin=Lab(l:72.4,a:-1.1,b:6.2),spread=(workDE00(twin,Lab(l:72.6,a:-1.2,b:6.3))+workDE00(twin,Lab(l:72.2,a:-1.0,b:6.1)))/2
    try check(reference.patches.count==5 && reference.condition=="M1" && reference.patches[1].name=="A2" && reference.repeatSpread.map{near($0,spread)}==true && reference.closest(to:Lab(l:49,a:58,b:41))?.name=="B1","earlier readings give each patch a place, a color and their own condition")
    try check((try? SpotReference(name:"x",table:WorkTable(kind:"CTI2"),condition:nil))==nil,"a target without readings is refused")
    func refusal(_ text:String)->String {do{_=try SpotReference(name:"x",table:WorkTable.read(Data(text.utf8)).first!,condition:nil);return "accepted"}catch{return error.localizedDescription}}
    let printerOnly="Choose a printer chart TI3 file with device values and measured Lab or XYZ values."
    let display=refusal(chart.replacingOccurrences(of:"DEVICE_CLASS \"OUTPUT\"",with:"DEVICE_CLASS \"DISPLAY\""))
    try check(display==printerOnly,"a chart with DEVICE_CLASS DISPLAY, expected “\(printerOnly)”, got “\(display)”")
    let unclassed=refusal(chart.replacingOccurrences(of:"DEVICE_CLASS \"OUTPUT\"\n",with:""))
    try check(unclassed==printerOnly,"a chart with no DEVICE_CLASS, expected “\(printerOnly)”, got “\(unclassed)”")
    let d65=refusal(chart.replacingOccurrences(of:"CTI3\n",with:"CTI3\nILLUMINANT_WHITE_POINT_XYZ \"0.950471 1.000000 1.088828\"\n"))
    try check(d65.contains("white point of 0.950471 1.000000 1.088828") && d65.contains("D50") && d65.contains("ΔE00"),"an OUTPUT chart declaring a D65 white, expected the white-point refusal naming it, got “\(d65)”")
    let polarized=try SpotReference(name:"Polarized",table:WorkTable.read(Data(chart.replacingOccurrences(of:"MEASUREMENT_CONDITION \"M1\"",with:"INSTRUMENT_FILTER \"POLARIZED\"").utf8)).first!,condition:nil)
    try check(polarized.condition=="M3","readings chartread wrote with INSTRUMENT_FILTER POLARIZED, expected condition M3, got "+(polarized.condition ?? "nil"))
    let contradictory=chart.replacingOccurrences(of:"CTI3\n",with:"CTI3\nINSTRUMENT_FILTER \"NONE\"\n")
    let unknown=try SpotReference(name:"Legacy",table:WorkTable.read(Data(chart.replacingOccurrences(of:"MEASUREMENT_CONDITION \"M1\"\n",with:"").utf8))[0],condition:nil)
    try check(refusal(contradictory).contains("conflicts") && unknown.condition==nil &&
              (try? SpotReference(name:"Conflict",table:WorkTable.read(Data(chart.utf8))[0],condition:"M2"))==nil,
              "a conflicting TI3 and reference mode is refused while an unrecorded condition stays unknown")
    let standIn=try SpotReference(name:"Practice",table:WorkTable.read(Data(chart.replacingOccurrences(of:"CTI3\n",with:"CTI3\nORIGINATOR \""+SimulatedInstrument.originator+"\"\n").utf8)).first!,condition:nil)
    try check(standIn.simulated && !reference.simulated,"earlier readings a stand-in made are marked simulated, and measured ones are not")
    state.reference=reference;state.target=reference.patches[1]
    shown=state.display(requested:"M1")
    try check(shown.title=="Read patch A2" && shown.earlier==reference.patches[1].lab && shown.now==nil,"the chosen patch is asked for, with its earlier color")
    _=state.apply(.reading(xyz:first,lab:firstLab));_=state.apply(.ready)
    let difference=workDE00(reference.patches[1].lab,firstLab)
    shown=state.display(requested:"M1")
    try check(state.readings.last?.sample=="A2" && near(state.samples[0].difference!,difference) && shown.title==String(format:"A2 differs by %.1f ΔE00",difference) && shown.earlier != nil && shown.now==firstLab
              && state.summary.hasPrefix(String(format:"1 patch checked · average %.1f ΔE00 · largest %.1f (A2) · repeat variation on this chart",difference,difference)),"the new reading is compared with the earlier one by ΔE00")
    try check(!shown.values.contains("M1"),"an M1 reading of an M1 chart has no condition note: \(shown.values)")
    state.target=nil
    let red:[Double]=[30,20,5]
    _=state.apply(.reading(xyz:red,lab:Lab(l:50.5,a:59,b:41)));state.assignClosest()
    try check(state.readings.last?.patch?.name=="B1" && state.readings.last?.sample=="B1" && state.target?.name=="B1" && state.comparison?.count==2,"a reading can be put on the nearest patch")
    var titled=SpotReadState();titled.reference=reference;titled.started(condition:"M1");titled.target=reference.patches[2]
    _=titled.apply(.reading(xyz:red,lab:Lab(l:50.5,a:59,b:41)));titled.renameGroup(titled.samples[0].group,to:"Top left")
    _=titled.apply(.reading(xyz:red,lab:Lab(l:50.5,a:59,b:41)));titled.target=nil
    _=titled.apply(.reading(xyz:red,lab:Lab(l:50.5,a:59,b:41)));titled.assignClosest()
    try check(titled.samples.count==1 && titled.readings.map(\.sample)==["Top left","Top left","Top left"],"later readings of a renamed patch sample went back to the patch name: \(titled.readings.map(\.sample))")
    let red40=WantedColor(name:"Red",lab:Lab(l:40,a:60,b:30))
    var wantedNames=SpotReadState();wantedNames.reference=SpotReference(wanted:[red40]);wantedNames.started(condition:"M1");wantedNames.target=wantedNames.reference!.patches[0]
    _=wantedNames.apply(.reading(xyz:red,lab:firstLab));wantedNames.renameGroup(wantedNames.samples[0].group,to:"Top left")
    for name in ["Red","Crimson"] {wantedNames.renameWanted(red40,to:name)}
    try check(wantedNames.readings[0].sample=="Top left" && wantedNames.readings[0].patch?.name=="Crimson","saving a wanted color replaced the name given to its sample: \(wantedNames.readings[0].sample)")
    var alone=SpotReadState();alone.reference=reference;alone.started(condition:"M1");alone.perSample=2
    _=alone.apply(.reading(xyz:first,lab:firstLab));_=alone.apply(.reading(xyz:first,lab:firstLab));alone.setUsed(false,reading:2);alone.assignClosest()
    let aloneRow=SpotReadPage.rows(alone).first{$0.reading==2}
    try check(aloneRow != nil,"reading 2 has a row of its own after it is put on its nearest patch")
    try check(aloneRow?.member==true,"a lone reading left out is listed as a member row, as an average's readings are")
    try check(aloneRow?.used==false,"a lone reading left out is listed as left out")
    try check(alone.display(requested:"M1").title.hasSuffix(": all readings excluded"),"a sample of one reading left out shows no figures as its own: \(alone.display(requested:"M1").title)")

    let lines=try state.csv.split(separator:"\n").map{$0.split(separator:",",omittingEmptySubsequences:false)}
    try check(lines.count==state.readings.count+1 && lines[0].prefix(4).map(String.init)==["Reading","Sample","Used","Condition"] && lines[0].filter{$0.hasSuffix(" nm")}.map(String.init)==["380 nm","555 nm","730 nm"]
              && lines[1].count==lines[0].count && lines[4][2]=="no" && lines.last?[1]=="\"B1\"" && lines.last?[10]=="50.0000" && lines[0][10]=="Baseline L*","every reading is exported with its sample, condition, earlier color and spectrum")
    let chartSHA=try WorkTable.read(Data(chart.utf8)).first!.sourceDigest
    try check(chartSHA != nil && reference.digest==chartSHA,"the earlier readings keep their file's SHA-256: \(reference.digest ?? "none")")
    try check(lines[0][14...16].map(String.init)==["Reference","Reference SHA-256","Reference condition"],"the export's columns 15 to 17 are Reference, Reference SHA-256 and Reference condition: \(lines[0][14...16])")
    try check(lines[7][1]=="\"A2\"","row 7 is the reading of A2: \(lines[7][1])")
    try check(lines[7][14]=="\"Chart\"","the A2 reading names the reference \"Chart\": \(lines[7][14])")
    try check(lines[7][15]==chartSHA ?? "","the A2 reading names the chart's SHA-256 \(chartSHA ?? ""): \(lines[7][15])")
    try check(lines[7][16]=="M1","the A2 reading names the chart's condition M1: \(lines[7][16])")
    try check(lines[1][14...16].allSatisfy(\.isEmpty),"a reading compared with nothing leaves the reference cells empty: \(lines[1][14...16])")
    var moved=SpotReadState();moved.started(condition:"M0");_=moved.apply(.reading(xyz:first,lab:firstLab))
    moved.reference=reference;moved.started(condition:"M1");moved.assignClosest()
    let movedLines=moved.display(requested:"M1").values.split(separator:"\n")
    try check(movedLines.count==2,"the band shows an earlier and a now line: \(movedLines)")
    try check(movedLines[0].hasSuffix("  M1"),"the chart's earlier figures end with its condition M1: \(movedLines[0])")
    try check(movedLines[1].hasSuffix("  M0"),"the M0 reading's figures end with M0: \(movedLines[1])")
    let movedPatch=moved.readings.last?.patch?.name ?? ""
    _=moved.apply(.reading(xyz:first,lab:firstLab))
    let movedSamples=moved.samples.filter{$0.name==movedPatch}
    try check(movedSamples.count==2,"an M0 reading put on \(movedPatch) and an M1 reading of it are two samples, not \(movedSamples.count)")
    try check(movedSamples.map(\.readings.count)==[1,1],"each of the two \(movedPatch) samples holds one reading: \(movedSamples.map(\.readings.count))")
    try check(movedSamples.map{$0.readings[0].condition}==["M1","M0"],"the \(movedPatch) samples, newest first, are under M1 and M0: \(movedSamples.map{$0.readings[0].condition})")
    state.ended()
    try check(!state.connected && state.readings.count==8 && state.display(requested:"M1").primary=="Connect","readings outlive the connection")
    let other=try SpotReference(name:"Reprint",table:WorkTable.read(Data(chart.utf8)).first!,condition:nil)
    state.started(condition:"M1");state.reference=other;state.target=other.patches[1]
    _=state.apply(.reading(xyz:first,lab:firstLab))
    state.started(condition:"M2");_=state.apply(.spectrum(start:400,end:700,values:[5,6]));_=state.apply(.reading(xyz:first,lab:firstLab))
    let named=state.samples.filter{$0.name=="A2"}
    try check(named.count==3 && named.allSatisfy{$0.readings.count==1} && Set(named.map(\.group)).count==3 && state.comparison?.count==3 && state.readings.suffix(2).map(\.reference)==["Reprint","Reprint"],"the four samples check three distinct chart patches across two charts and two conditions")
    try check(!state.summary.contains("repeat variation on this chart"),"with Chart and Reprint both read, the line gives neither chart's repeat spread: \(state.summary)")
    var mixed=SpotReadState();mixed.reference=reference;mixed.started(condition:"M1",simulated:"Stand-in");mixed.target=reference.patches[1]
    _=mixed.apply(.reading(xyz:first,lab:firstLab));mixed.ended();mixed.started(condition:"M1");_=mixed.apply(.reading(xyz:first,lab:firstLab))
    try check(mixed.samples.map(\.readings.count)==[1,1] && mixed.samples.map{$0.readings[0].simulated}==[false,true] && mixed.comparison(reference:"Chart")?.count==1
              && mixed.export(reference:"Chart").split(separator:"\n").count==2,"a stand-in's A2 and a measured A2 are two samples, and the check against the chart holds 1 patch and 1 data row: \(mixed.samples.map{($0.name,$0.readings.count)}) · \(mixed.comparison(reference:"Chart")?.count ?? 0) · \(mixed.export(reference:"Chart").split(separator:"\n").count-1) rows")
    var loose=SpotReadState();loose.perSample=2;loose.started(condition:"M1",simulated:"Stand-in");_=loose.apply(.reading(xyz:first,lab:firstLab))
    loose.ended();loose.started(condition:"M1");_=loose.apply(.reading(xyz:first,lab:firstLab))
    try check(loose.samples.map(\.name)==["Sample 2","Sample 1"],"with two readings per sample, a stand-in's reading and a measured one are Sample 1 and Sample 2: \(loose.samples.map(\.name))")
    let wide=try state.csv.split(separator:"\n").map{$0.split(separator:",",omittingEmptySubsequences:false)}
    let bands=wide[0].indices.filter{wide[0][$0].hasSuffix(" nm")}
    func spectrum(_ row:[Substring])->[String] {bands.map{String(row[$0])}}
    try check(spectrum(wide[0])==["380 nm","400 nm","555 nm","700 nm","730 nm"] && wide.allSatisfy{$0.count==wide[0].count} && spectrum(wide[1])==["0.1","","0.2","","0.3"] && spectrum(wide.last!)==["","5","","6",""],"spectra of different ranges each go under their own wavelengths")
    state.target=nil;state.started(condition:"M1");_=state.apply(.reading(xyz:first,lab:firstLab))
    try check(state.readings.last?.sample=="Sample 5","a sample is not carried across a change of condition")
    _=state.apply(.ready);state.target=other.patches[0]
    try check(state.read()==space,"Read asks for the chosen patch")
    state.target=other.patches[4];_=state.apply(.reading(xyz:first,lab:firstLab))
    try check(state.readings.last?.patch?.name=="A1" && state.readings.last?.sample=="A1" && state.target?.name=="B3","a reading belongs to the patch it was asked of, not the one chosen since")
    _=state.apply(.ready);_=state.apply(.reading(xyz:first,lab:firstLab))
    try check(state.readings.last?.patch?.name=="B3","a reading from the instrument's own switch is of the patch chosen when it arrives")
    let replacement=try SpotReference(name:"Chart",table:WorkTable.read(Data(chart.replacingOccurrences(of:"72.6",with:"73.6").utf8)).first!,condition:nil)
    var history=SpotReadState();history.started(condition:"M1");history.reference=reference;history.target=reference.patches[1]
    _=history.apply(.ready);_=history.read()
    history.reference=replacement;history.target=replacement.patches[1];_=history.apply(.reading(xyz:first,lab:firstLab))
    _=history.apply(.ready);_=history.read();_=history.apply(.reading(xyz:first,lab:firstLab))
    try check(history.readings.map(\.referenceDigest)==[reference.digest,replacement.digest] && history.samples.count==2 && history.comparison(reference:replacement.key)?.count==1,"replacement at one address preserves historical grouping and selected check")
    try check(history.csv.contains(reference.digest!) && history.csv.contains(replacement.digest!) && history.readings[0].patch?.id=="2" && history.readings[0].patch?.location=="A2","CSV and observations keep both versions and printed identities")
    let repeatedLabels=try SpotReference(name:"Repeats",table:WorkTable.read(Data(chart.replacingOccurrences(of:"\"B1\"",with:"\"A2\"").utf8)).first!,condition:nil)
    var archived=SpotReadState(),original=repeatedLabels.patches[2];original.sourceRow=nil
    archived.started(condition:"M1");archived.reference=repeatedLabels;archived.target=original
    _=archived.apply(.instrument(key:"Serial Number",value:"42"))
    _=archived.apply(.ready);_=archived.apply(.reading(xyz:first,lab:firstLab))
    var reopened=SpotReadState();try reopened.restore(archived.readings);reopened.reference=repeatedLabels
    reopened.started(condition:"M1");_=reopened.apply(.instrument(key:"Serial Number",value:"42"))
    reopened.target=repeatedLabels.patches[2];_=reopened.apply(.ready);_=reopened.apply(.reading(xyz:first,lab:firstLab))
    try check(reopened.samples.count==1 && reopened.readings.allSatisfy{$0.patch==repeatedLabels.patches[2]},
              "an archived reading with a duplicated location rejoins its identifiable sample when the reference reopens")
    let twins=try ["one","two"].map{try SpotReference(name:"Same title",table:WorkTable.read(Data(chart.utf8)).first!,condition:nil,key:$0)}
    for twin in twins {
        state.reference=twin;state.target=twin.patches[0];_=state.apply(.ready)
        try check(state.display(requested:state.condition).title=="Read patch A1" && !state.readings.contains(where:twin.contains),
                  "a fresh reference with the same A1 patch has no earlier result from the other chart")
        _=state.apply(.reading(xyz:first,lab:firstLab))
    }
    try check(state.comparison(reference:"one")?.count==1 && state.comparison(reference:"two")?.count==1 && state.export(reference:"one").split(separator:"\n").count==2
              && twins[0].key=="one" && reference.key=="Chart","readings against two sets of the same name stay apart, and each is saved alone")
    state.reference=other;_=state.apply(.ready);state.target=other.patches[2]
    try check(state.read()==space,"Read asks for B1 of Reprint")
    state.reference=twins[0];_=state.apply(.reading(xyz:first,lab:firstLab))
    try check(state.readings.last?.patch?.name=="B1","a reading asked of B1 before Compare with changed stays on B1: \(state.readings.last?.patch?.name ?? "no patch")")
    try check(state.readings.last?.reference=="Reprint","a reading asked of Reprint before Compare with changed is compared with Reprint: \(state.readings.last?.reference ?? "no reference")")
    try check(state.readings.last?.group.hasPrefix("Reprint")==true,"a reading asked of Reprint is grouped under Reprint: \(state.readings.last?.group ?? "")")
    try check(state.reference?.key=="one","Compare with stays on the reference chosen since: \(state.reference?.key ?? "none")")
    _=state.apply(.ready);state.reference=other;state.target=other.patches[3]
    try check(state.read()==space,"Read asks for B2 of Reprint")
    state.reference=twins[0];state.target=twins[0].patches[1];_=state.apply(.reading(xyz:first,lab:firstLab));_=state.apply(.ready)
    try check(state.readings.last?.patch?.name=="B2","a reading asked of B2 stays on B2 when a patch of the chart chosen since is clicked: \(state.readings.last?.patch?.name ?? "no patch")")
    try check(state.readings.last?.reference=="Reprint","a reading asked of Reprint stays compared with Reprint when a patch of the chart chosen since is clicked: \(state.readings.last?.reference ?? "no reference")")

    // Expected ΔE00 of 2.0425 comes from pair 1 in Sharma, Wu and Dalal’s CIEDE2000 test data
    let crimson=WantedColor(name:"Crimson",lab:Lab(l:50,a:2.6772,b:-79.7751),condition:"M2"),printed=Lab(l:50,a:0,b:-82.7485)
    let asked=SpotReference(wanted:[crimson,WantedColor(name:"Ochre",lab:Lab(l:60,a:20,b:60))])
    try check(asked.wanted && !reference.wanted && asked.name=="Wanted Colors" && asked.patches.map(\.name)==["Crimson","Ochre"] && asked.patches.allSatisfy(\.wanted) && asked.condition==nil && asked.project==nil
              && asked.closest(to:Lab(l:58,a:18,b:55))?.name=="Ochre","wanted colors stand as a reference of their own, with no condition and no project")
    try check(!asked.simulated,"wanted colors are not marked simulated")
    var unread=SpotReadState();unread.reference=asked;unread.started(condition:"M1");_=unread.apply(.ready)
    try check(unread.display(requested:"M1").title=="Select a wanted color","with wanted colors chosen and nothing read, the page asks which one")
    state.reference=asked
    state.target=asked.patches[0];_=state.apply(.ready)
    shown=state.display(requested:"M1")
    try check(shown.title=="Read a spot to compare with Crimson" && shown.hint=="Wanted: L* 50.0  a* 2.7  b* -79.8." && shown.earlier==crimson.lab && shown.now==nil && shown.referenceLabel=="Wanted color","the chosen wanted color is shown, and called wanted: \(shown.title) · \(shown.hint)")
    _=state.apply(.reading(xyz:first,lab:printed));_=state.apply(.ready)
    shown=state.display(requested:"M1")
    try check(state.samples[0].difference.map{abs($0-2.0425)<0.00005}==true && shown.title=="Crimson differs by 2.0 ΔE00" && shown.hint.hasPrefix("Wanted on the left, measured on the right. L* 0.0, chroma ")
              && shown.values.hasPrefix("Wanted ") && !shown.values.contains("Earlier") && shown.earlier==crimson.lab && shown.now==printed && shown.referenceLabel=="Wanted color"
              && state.comparison(reference:asked.key)?.count==1,"a reading is compared with the wanted color by ΔE00: \(state.samples[0].difference ?? -1) · \(shown.title) · \(shown.hint)")
    let stated=shown.values.split(separator:"\n")
    try check(stated.count==2 && stated[0].hasSuffix("  M2") && stated[1].hasSuffix("  M1") && asked.patches.map(\.condition)==["M2",nil],"a wanted color read under another condition is shown with both conditions: \(shown.values)")
    try check(state.summary.hasPrefix("9 patches and 1 color checked across 11 samples · ") && state.csv.hasPrefix("Reading,Sample,Used,Condition,X,Y,Z,L*,a*,b*,Against L*,Against a*,Against b*,"),"patches and wanted colors read together are counted and exported as each: \(state.summary)")
    var only=SpotReadState();only.reference=asked;only.started(condition:"M1");_=only.apply(.ready)
    only.target=asked.patches[1];_=only.apply(.reading(xyz:first,lab:printed))
    try check(only.display(requested:"M1").values.split(separator:"\n").allSatisfy{String($0).range(of:" M[0-3]$",options:.regularExpression)==nil} && only.summary.hasPrefix("1 color checked · "),"a typed color states no condition, and wanted colors are counted as colors: \(only.summary) · \(only.display(requested:"M1").values)")
    only.target=asked.patches[0];_=only.apply(.reading(xyz:first,lab:printed))
    try check(only.summary.hasPrefix("2 colors checked · ") && only.csv.hasPrefix("Reading,Sample,Used,Condition,X,Y,Z,L*,a*,b*,Wanted L*,Wanted a*,Wanted b*,"),"with wanted colors alone the summary counts colors and the export says Wanted: \(only.summary)")
    only.renameWanted(WantedColor(name:"Crimson",lab:Lab(l:1,a:2,b:3)),to:"Other")
    try check(only.samples[0].name=="Crimson","a color of the same name and other values is not the one renamed")
    only.renameWanted(crimson,to:"Scarlet")
    let renamed=SpotReference(wanted:[WantedColor(name:"Scarlet",lab:crimson.lab,condition:"M2"),WantedColor(name:"Ochre",lab:Lab(l:60,a:20,b:60))])
    only.reference=renamed;only.target=renamed.patches[0];_=only.apply(.reading(xyz:first,lab:printed))
    try check(only.samples.map(\.name)==["Scarlet","Ochre"] && only.samples[0].readings.count==2 && only.readings.allSatisfy{$0.patch?.name != "Crimson"} && only.comparison(reference:renamed.key)?.count==2,"a renamed color keeps its readings, and new ones join them: \(only.samples.map{($0.name,$0.readings.count)})")
    let retyped=SpotReference(wanted:[WantedColor(name:"Scarlet",lab:crimson.lab)])
    only.reference=retyped;only.target=retyped.patches[0];_=only.apply(.reading(xyz:first,lab:printed))
    let scarlet=only.samples.filter{$0.name=="Scarlet"}
    try check(scarlet.map(\.readings.count)==[1,2] && scarlet.map(\.patch?.condition)==[nil,"M2"],"A retyped reference keeps its unknown condition apart from the two M2 comparisons")
    let retypedLines=only.display(requested:"M1").values.split(separator:"\n")
    try check(retypedLines.allSatisfy{!$0.contains("  M")},"the band states no condition the list no longer records: \(retypedLines)")
    let changed=SpotReference(wanted:[WantedColor(name:"Crimson",lab:Lab(l:40,a:60,b:30))])
    state.reference=changed;state.target=changed.patches[0];_=state.apply(.reading(xyz:first,lab:printed))
    try check(state.samples.filter{$0.name=="Crimson"}.map(\.readings.count)==[1,1] && state.samples[0].patch?.lab==Lab(l:40,a:60,b:30),"a wanted color given new values under its old name starts a sample of its own")

    for mode in SpotOptions.capture.dropFirst().dropLast() {
        var settings=SpotOptions();settings.values["mode"]=mode
        var reading=SpotReadState()
        try check(reading.display(requested:"M1",options:settings).hint.contains(mode),"The connection hint names the selected measurement mode.")
        reading.started(condition:settings.measurementCondition("M1"));_=reading.apply(.ready)
        let active=reading.display(requested:"M2",options:settings)
        try check(active.primary=="Read" && !active.hint.contains("flat"),"Nonreflective modes need neither paper instructions nor an M condition.")
    }
    var filtered=SpotOptions();filtered.values["filter"]="D65"
    try check(SpotReadState().display(requested:"M0",options:filtered).hint.contains("D65 filter"),"The selected physical filter replaces the M condition.")
    var surface=SpotSurface()
    try check(surface.condition=="M1" && surface.readingsPerSample==1,"an unknown paper is measured as brightened")
    surface.brighteners = .no;surface.texture = .textured
    try check(surface.condition=="M0" && surface.readingsPerSample==4 && Set(["M0","M1","M2","M3"].map(SpotSurface.explain)).count==4,"no brighteners needs no filter, and texture asks for an average")
    print("Verified Spot Read’s state: calibration, readings by key or switch, samples averaged with readings left out, problems answered once, comparison with earlier readings, and export.")
}

func wantedCheckDefaults()->UserDefaults {
    try? FileManager.default.createDirectory(at:wantedCheckFile.deletingLastPathComponent(),withIntermediateDirectories:true)
    let defaults=UserDefaults(suiteName:wantedCheckSuite)!
    defaults.removePersistentDomain(forName:wantedCheckSuite);return defaults
}

func discardWantedCheckDefaults() {
    UserDefaults(suiteName:wantedCheckSuite)?.removePersistentDomain(forName:wantedCheckSuite)
    CFPreferencesAppSynchronize(wantedCheckSuite as CFString)
    try? FileManager.default.removeItem(at:wantedCheckFile)
}
// A suite path in the run directory isolates concurrent checks and keeps the user’s colors untouched
private let wantedCheckSuite=verificationPreferences!.deletingLastPathComponent().appendingPathComponent("LightpressPrinterProfiler.Verification.WantedColours").path
let wantedCheckFile=URL(fileURLWithPath:wantedCheckSuite+".plist")

func verifyWantedColors()throws {
    func check(_ ok:Bool,_ detail:String)throws{if !ok{throw WorkError("Wanted color verification: "+detail)}}
    func refusal(_ make:()throws->Void)->String? {do{try make();return nil}catch{return error.localizedDescription}}
    let typed=try WantedColor(name:"Crimson",l:" 40.5",a:"-60",b:"30.25 ")
    try check(typed==WantedColor(name:"Crimson",lab:Lab(l:40.5,a:-60,b:30.25)),"a color is made from the name and values typed")
    for (l,a,b,words) in [("100.1","0","0","Enter an L* value from 0 to 100."),("-1","0","0","Enter an L* value from 0 to 100."),("","0","0","Enter an L* value from 0 to 100."),("50","151","0","Enter an a* value from -150 to 150."),
                          ("50","red","0","Enter an a* value from -150 to 150."),("50","0","nan","Enter a b* value from -150 to 150."),("50","0","-inf","Enter a b* value from -150 to 150."),("50","0","4,0,5","Enter a b* value from -150 to 150."),("50","0","4,0.5","Enter a b* value from -150 to 150.")] {
        try check(refusal{_=try WantedColor(name:"x",l:l,a:a,b:b)}==words,"L* \(l), a* \(a), b* \(b) is refused with the reason")
    }
    try check((try? WantedColor(name:"x",l:"40,5",a:"-60,25",b:"30.5"))?.lab==Lab(l:40.5,a:-60.25,b:30.5) && (try? WantedColor(name:"x",l:"1,000",a:"0",b:"0"))?.lab.l==1,"a single comma is read as the decimal mark on every Mac")
    try check((try? WantedColor(name:"Paper",l:"96.4",a:"−0,2",b:"−2.8"))?.lab==Lab(l:96.4,a:-0.2,b:-2.8) &&
              (try? WantedColor(name:"Paper",l:"96.4",a:"0.2",b:"−151"))==nil,"pasted minus signs preserve the value and its range check")
    try check((try? WantedColor(name:"x",l:"0",a:"-150",b:"150"))?.lab==Lab(l:0,a:-150,b:150) && (try? WantedColor(name:"x",l:"100",a:"0",b:"0")) != nil,"the ends of each range are allowed")
    let defaults=wantedCheckDefaults()
    defer{discardWantedCheckDefaults()}
    let runFolder=verificationPreferences!.deletingLastPathComponent().path
    try check(wantedCheckFile.deletingLastPathComponent().path==runFolder,"the checks' preferences are kept in the run's folder: expected \(runFolder), got \(wantedCheckFile.deletingLastPathComponent().path)")
    var colors=WantedColors(defaults:defaults)
    try check(colors.all.isEmpty,"the list starts empty")
    try check(try colors.add(WantedColor(name:"  Crimson ",lab:typed.lab))==typed && colors.all==[typed],"a color is added under its name, trimmed")
    try check(refusal{try colors.add(WantedColor(name:"Crimson",lab:Lab(l:1,a:2,b:3)))}=="There is already a wanted color named “Crimson”." && refusal{try colors.add(WantedColor(name:" \n",lab:typed.lab))}=="Give the color a name." && colors.all==[typed],"a second color of the same name, and one with no name, are refused")
    let ochre=WantedColor(name:"Ochre",lab:Lab(l:60.123456789,a:20,b:60))
    try colors.add(ochre)
    CFPreferencesAppSynchronize(wantedCheckSuite as CFString)
    try check(FileManager.default.fileExists(atPath:wantedCheckFile.path),"two colors added are written to \(wantedCheckFile.path)")
    try check((NSDictionary(contentsOf:wantedCheckFile) as? [String:Any])?["spotRead.wantedColours.v1"] != nil,"the file in the run's folder holds the list under spotRead.wantedColours.v1")
    try check(WantedColors(defaults:defaults).all==[typed,ochre],"the colors are read back from the preferences as they were kept, values in full")
    try check(refusal{try colors.replace("Ochre",with:WantedColor(name:"Crimson",lab:ochre.lab))} != nil && colors.all==[typed,ochre],"a color cannot take another's name")
    try check(try colors.replace("Ochre",with:WantedColor(name:"Yellow ochre",lab:ochre.lab)).name=="Yellow ochre" && colors.all.map(\.name)==["Crimson","Yellow ochre"] && colors.all[1].lab==ochre.lab
              && WantedColors(defaults:defaults).all==colors.all,"a renamed color keeps its place and values, and is kept under its new name")
    try check(try colors.replace("Crimson",with:WantedColor(name:"Crimson",lab:Lab(l:41,a:-60,b:30))).lab.l==41 && colors.all.map(\.name)==["Crimson","Yellow ochre"],"a color keeps its own name and its place when its values change")
    try colors.delete("Crimson")
    try check(colors.all.map(\.name)==["Yellow ochre"] && WantedColors(defaults:defaults).all==colors.all,"a deleted color is gone from the list and from the preferences")
    let stored=wantedCheckDefaults()
    try check(WantedColors(defaults:stored).all.isEmpty,"emptied preferences hold no colors")
    stored.set(Data(#"[{"name":"Old","lab":{"l":1,"a":2,"b":3}}]"#.utf8),forKey:"spotRead.wantedColours.v1")
    var conditioned=WantedColors(defaults:stored)
    try check(conditioned.all==[WantedColor(name:"Old",lab:Lab(l:1,a:2,b:3))] && conditioned.all[0].condition==nil,"colors kept before conditions were recorded are read back with none")
    try conditioned.add(WantedColor(name:"Read",lab:typed.lab,condition:"M1"))
    try check(try conditioned.replace("Read",with:WantedColor(name:"Read again",lab:typed.lab,condition:"M1")).condition=="M1" && WantedColors(defaults:stored).all.map(\.condition)==[nil,"M1"],"a color's condition is kept with it, through a rename and the preferences")
    func submitted(editing:WantedColor?=nil,_ change:(WantedColorForm)->Void)->WantedColor? {
        var got:WantedColor?
        let form=WantedColorForm(editing:editing,latest:(Lab(l:50,a:10,b:-10),"M2")){got=$0}
        change(form);_=form.done.sendAction(form.done.action,to:form.done.target);return got
    }
    func latest(_ form:WantedColorForm) {form.name.stringValue="x";_=form.useLatest.sendAction(form.useLatest.action,to:form.useLatest.target)}
    let kept=WantedColor(name:"Read",lab:typed.lab,condition:"M1")
    try check(submitted{latest($0)}?.condition=="M2" && submitted{latest($0);$0.values[0].stringValue="51"}==WantedColor(name:"x",lab:Lab(l:51,a:10,b:-10))
              && submitted(editing:kept){$0.name.stringValue="Renamed"}==WantedColor(name:"Renamed",lab:typed.lab,condition:"M1") && submitted(editing:kept){$0.values[2].stringValue="31"}?.condition==nil
              && submitted{$0.name.stringValue="x";for field in $0.values {field.stringValue="5"}}?.condition==nil,"the sheet records a reading's condition with its values, and none with values typed or changed by hand")
    guard let artist=submitted({form in
        form.name.stringValue="Artist sample";for field in form.values {field.stringValue="5"};form.supplied.stringValue="M2"
    }) else{throw WorkError("The typed Lab form did not save the supplied condition")}
    try check((try? colors.add(artist))==nil && WantedColors(defaults:stored).all==conditioned.all,"a stale edit must leave the new list intact")
    try conditioned.add(artist)
    guard let again=WantedColors(defaults:stored).all.first(where:{$0.name==artist.name}),again.condition=="M2",again.suppliedByArtist==true else{throw WorkError("Artist’s condition did not survive reopen")}
    var state=SpotReadState();let reference=SpotReference(wanted:[again,kept])
    state.reference=reference;state.started(condition:"M1")
    for patch in reference.patches{state.target=patch;_=state.apply(.ready);_=state.apply(.reading(xyz:[10,10,10],lab:again.lab))}
    try check(state.csv.contains("Supplied by artist") && state.csv.contains("Recorded measurement"),"exports distinguish declared and measured conditions")
    discardWantedCheckDefaults()
    try check(!FileManager.default.fileExists(atPath:wantedCheckFile.path),"the checks leave no preferences file behind")
    print("Verified wanted colors: values typed and refused, names kept apart, and the list added to, renamed, deleted from and read back from the preferences.")
}

func verifySpotReadSettingsLayout(_ page:SpotReadPage,in window:NSWindow)throws {
    guard let settings=page.conditionMenu.enclosingScrollView,let readings=page.table.enclosingScrollView else{throw WorkError("Missing Spot Read settings or readings table.")}
    let frame=window.frame
    defer{window.setFrame(frame,display:false);window.layoutIfNeeded()}
    var compactTable:CGFloat=0,compactSettings:CGFloat=0
    for width in [window.minSize.width,window.minSize.width+400] {
        window.setFrame(NSRect(x:frame.minX,y:frame.minY,width:width,height:frame.height),display:false);window.layoutIfNeeded()
        for menu in [page.brighteners,page.texture,page.perSampleMenu] as [NSView] {
            let available=settings.contentView.bounds.width-32
            guard abs(menu.alignmentRect(forFrame:menu.frame).width-available)<=1 else{throw WorkError("A Spot Read measurement menu lost its full width at \(width) points.")}
        }
        if width==window.minSize.width {
            compactTable=readings.frame.width;compactSettings=settings.frame.width
            guard abs(window.frame.width-width)<=1 else{throw WorkError("The Spot Read settings widened the workspace beyond its requested minimum.")}
            let colorColumns=page.table.tableColumns.prefix(while:{$0.identifier.rawValue != "use"})
            let needed=colorColumns.reduce(CGFloat.zero){$0+$1.minWidth+page.table.intercellSpacing.width}
            guard readings.contentView.bounds.width>=needed else{throw WorkError("The Spot Read table needs \(needed) points for the sample, swatches and color values at minimum width.")}
        }else if settings.frame.width<=compactSettings || readings.frame.width<=compactTable {
            throw WorkError("Widening Spot Read needs to give both the readings and their settings more room.")
        }
    }
}

/// Set `LIGHTPRESS_MOCK_INSTRUMENT` to the fixture ID before running this Spot Read check
private func verifyPaperWhiteEditor(_ page:SpotReadPage,in window:NSWindow,folder:URL,simulated:SimulatedInstrument)throws {
    func check(_ ok:Bool,_ detail:String)throws{if !ok {throw WorkError("Paper white editor · "+detail)}}
    func wait(_ detail:String,_ ready:()->Bool)throws {
        let limit=Date().addingTimeInterval(10)
        while !ready() {
            try check(Date()<limit,"Timed out waiting for "+detail)
            RunLoop.current.run(until:Date().addingTimeInterval(0.01))
        }
    }
    func press(_ control:NSControl){_=control.sendAction(control.action,to:control.target)}
    let measured=SpotReading(number:1,xyz:[85,90,70],lab:Lab(l:96,a:1,b:3),condition:"M1",sample:"Blank paper",group:"1")
    let archive=SpotReadPage.Archive(version:1,name:"Existing session",readings:[measured])
    page.replaceSession(archive)
    defer{page.replaceSession(nil)}
    let source=page.state.readings
    var actions=[PaperWhiteEdit?]()
    func open(_ current:PaperWhiteEdit?=nil)->PaperWhiteEditor {
        let editor=PaperWhiteEditor(name:"Printer",original:nil,mode:"M2",current:current,spot:page,preview:{actions.append($0)},save:{edit,_ in actions.append(edit)})
        editor.show(on:window)
        return editor
    }
    let editor=open(),reader=editor.reader
    defer{reader.close()}
    func choose(_ index:Int){editor.methods.selectedSegment=index;press(editor.methods);editor.sheet.layoutIfNeeded()}
    func click(_ title:String,in form:PaperWhiteEditor)throws {
        guard let button=descendants(form.sheet.contentView!,NSButton.self).first(where:{$0.title==title && $0.isEnabled}) else{throw WorkError("Missing paper white action “"+title+"”")}
        press(button)
        try wait("dismissal"){window.attachedSheet==nil}
    }
    choose(1)
    func visible(_ text:String)->Bool {
        descendants(editor.sheet.contentView!,NSTextField.self).contains{!$0.isHiddenOrHasHiddenAncestor && $0.stringValue==text}
    }
    try check(editor.edit?.lab==measured.lab && editor.edit?.condition=="M1","the current Spot Read sample lost its values or condition")
    try check(visible("Profile M2 · Paper M1"),"a mismatch did not identify both conditions")
    let file=folder.appendingPathComponent("Paper white.lightpressspot")
    var saved=measured;saved.sample="Saved paper"
    try JSONEncoder().encode(SpotReadPage.Archive(version:1,name:"Saved session",readings:[saved])).write(to:file)
    editor.load(try SpotReadPage.Archive.read(file).state.samples,name:"Saved session")
    try check(editor.edit?.source.contains("Saved paper")==true && page.state.readings==source,"opening a saved sample replaced live readings")
    choose(2)
    for (field,number) in zip(editor.fields,["95,5","1","-2"]) {field.stringValue=number}
    editor.update()
    try check(visible("Unknown measurement condition"),"a missing paper condition was not identified")
    editor.condition.selectItem(withTitle:"M2");press(editor.condition)
    try check(visible("The profile and paper use M2."),"a match was not confirmed")
    editor.condition.selectItem(withTitle:"M0");press(editor.condition)
    try check(editor.edit?.lab==Lab(l:95.5,a:1,b:-2) && editor.edit?.condition=="M0","manual D50 Lab values did not update")
    editor.fields[0].stringValue="nan";editor.update()
    try check(editor.edit==nil && !descendants(editor.sheet.contentView!,NSButton.self).contains{$0.isEnabled && ["Use in Proof","Save Profile…"].contains($0.title)},"a nonnumeric lightness could be applied")
    let canStart=page.canStartInstrument
    page.canStartInstrument={false}
    choose(0)
    try check(reader.view.isHiddenOrHasHiddenAncestor && reader.canStartInstrument?()==false && editor.edit==nil,"a busy instrument was offered for a paper reading")
    page.canStartInstrument=canStart
    choose(1)
    choose(0)
    try wait("keyboard focus on the reader"){editor.sheet.firstResponder===reader.view}
    try check(reader.requested=="M2" && reader.view.bounds.width>=580 && (reader.table.enclosingScrollView?.frame.height ?? 0)>=99 && editor.sheet.frame.height<700,"the measurement controls do not fit or use the wrong measurement condition")
    reader.perSampleMenu.selectItem(withTitle:"2");press(reader.perSampleMenu)
    reader.runPrimary()
    try wait("paper calibration"){if case .calibrate=reader.state.waiting{return true};return false}
    reader.runPrimary()
    try wait("calibration completion"){reader.state.waiting == .ready}
    for count in 1...2 {
        reader.runPrimary()
        try wait("paper sample \(count)"){reader.state.readings.count==count && reader.state.waiting == .ready}
    }
    try check(editor.edit?.lab==reader.state.current?.lab && editor.edit?.condition=="M2" && reader.state.current?.used.count==2,"the paper average or measurement mode changed")
    guard let box=reader.table.view(atColumn:reader.table.column(withIdentifier:.init("use")),row:2,makeIfNecessary:true) as? NSButton else{throw WorkError("No paper reading exclusion control")}
    box.performClick(nil)
    try check(editor.edit?.lab==reader.state.readings.first?.lab,"the omitted reading remained in the average")
    try? captureWindow(editor.sheet,to:folder.appendingPathComponent("Edit Paper White.png"))
    try click("Cancel",in:editor)
    try check(!reader.isConnected && page.state.readings==source && actions.isEmpty,"cancel changed the proof, profile or Spot Read session")
    page.simulated=simulated
    defer{page.simulated=nil}
    let blocked=open()
    try check(blocked.reader.view.isHiddenOrHasHiddenAncestor && blocked.reader.canStartInstrument?()==false && blocked.edit?.lab==measured.lab,"simulation allowed a new paper measurement or blocked existing real data")
    try click("Use in Proof",in:blocked)
    try wait("the paper preview"){actions.count==1}
    let restored=open(actions[0])
    try check(restored.edit==actions[0],"reopening changed the preview’s provenance")
    try click("Reset to Profile",in:restored)
    try wait("resetting the preview"){actions.count==2 && actions[1]==nil}
    var savedEdit:PaperWhiteEdit?,resume:(()->Void)?
    let profile=PaperWhiteEditor(name:"Printer",original:measured.lab,mode:"M1",current:nil,spot:page,preview:nil,save:{savedEdit=$0;resume=$1})
    profile.show(on:window)
    try check(!descendants(profile.sheet.contentView!,NSButton.self).contains{$0.title=="Use in Proof" && !$0.isHiddenOrHasHiddenAncestor},"the Profiles editor offered a proof-only action")
    try click("Save Profile…",in:profile)
    try wait("the save callback"){savedEdit?.lab==measured.lab}
    resume?();resume=nil
    try check(profile.methods.selectedSegment==1 && profile.edit==savedEdit && !profile.reader.isConnected,"returning from Save Profile discarded or replaced the sample")
    profile.methods.selectedSegment=2;press(profile.methods)
    for (field,number) in zip(profile.fields,["96.4","1","-2"]) {field.stringValue=number}
    profile.condition.selectItem(withTitle:"M2");press(profile.condition)
    try click("Save Profile…",in:profile)
    try wait("the manual draft"){savedEdit?.condition=="M2" && resume != nil}
    resume?();resume=nil
    try check(profile.methods.selectedSegment==2 && profile.edit==savedEdit && profile.fields.first?.stringValue=="96.4" && page.state.readings==source,"returning from Save Profile lost manual values or changed Spot Read")
    try click("Cancel",in:profile)
    print("Verified Edit Paper White with manual Lab, current and saved spot readings, capture, exclusions, simulated instrument safeguards, cancellation and proof reset.")
}

func verifySpotProjectActions()throws {
    let window=HeldSheetWindow(contentRect:.init(x:0,y:0,width:760,height:640),styleMask:[.titled],backing:.buffered,defer:true)
    let page=SpotReadPage(wanted:WantedColors(defaults:appPreferences))
    window.isReleasedWhenClosed=false;window.contentView=page.view
    defer{page.close();window.close()}
    let lab=Lab(l:55,a:1,b:2)
    var state=SpotReadState()
    state.perSample=2
    _=state.apply(.reading(xyz:[22,23,24],lab:lab))
    _=state.apply(.luminance(y:22,lightness:53))
    _=state.apply(.reading(xyz:[24,25,26],lab:lab))
    _=state.apply(.reading(xyz:[40,41,42],lab:lab))
    state.ended()
    page.projectSpotFolder={URL(fileURLWithPath:"/unused")}
    page.replaceSession((name:"Paper",state:state),from:nil)
    guard page.saveCheck.isEnabled,!page.saveCheck.isHiddenOrHasHiddenAncestor,page.saveCheck.title=="Save to Project",
          page.referenceSummary.isHidden else{throw WorkError("Saving a session without a reference is unavailable in the project.")}
    var patch=SpotReference.Patch(id:"A1",location:nil,rgb:[],lab:lab)
    page.aimAtPatch(SpotReference(patch:patch,name:"Baseline",digest:nil,project:nil,key:"baseline"))
    let rows=SpotReadPage.rows(page.state)
    guard let average=rows.firstIndex(where:{$0.average}),let member=rows.firstIndex(where:{$0.reading==1}),
          rows[member].name.contains(state.readings[0].sample),rows[average].now==state.samples.last?.lab else{
        throw WorkError("A luminance reading obscured the sample or its average.")
    }
    page.table.selectSourceRow(average)
    guard !page.closest.isEnabled else{throw WorkError("Selecting a sample average offered to move the latest color reading.")}
    page.table.selectSourceRow(member)
    guard page.closest.isEnabled,page.closest.title=="Assign Reading 1…" else{throw WorkError("The selected color was unavailable.")}
    patch.absoluteD50ProfileSHA256="profile"
    page.aimAtPatch(SpotReference(patch:patch,name:"Prediction",digest:"profile",project:nil,key:"prediction"))
    guard !page.referenceSummary.isHiddenOrHasHiddenAncestor,!page.saveCheck.isEnabled,
          page.closest.accessibilityHelp()?.contains("ICC prediction")==true else{
        throw WorkError("An ICC prediction retained the previous assignment or project action.")
    }
}

func verifySpotPortPreview()throws {
    let window=HeldSheetWindow(contentRect:.init(x:0,y:0,width:760,height:640),styleMask:[.titled],backing:.buffered,defer:true)
    let page=SpotReadPage(wanted:WantedColors(defaults:appPreferences))
    window.isReleasedWhenClosed=false;window.contentView=page.view
    defer{page.close();window.close()}
    let help=InstrumentPort.Help(executable:URL(fileURLWithPath:"/unused"),text:" -c listno\n 1 = 'i1 Pro 3'\n 2 = 'DTP51'\n -F filter\n")
    page.selectedPort={"i1 Pro 3"};page.discover={_,reply in reply(.success(help))}
    page.instrumentSettingsChanged()
    page.conditionMenu.selectItem(withTitle:"M2")
    _=page.conditionMenu.sendAction(page.conditionMenu.action,to:page.conditionMenu.target)
    func choose(_ port:String,_ next:String,_ response:NSApplication.ModalResponse)throws {
        guard let options=descendants(page.view,NSButton.self).first(where:{$0.title=="Session Options…"}),
              options.sendAction(options.action,to:options.target),
              let sheet=window.attachedSheet,let content=sheet.contentView,
              let field=descendants(content,LiveTextField.self).first(where:{$0.accessibilityLabel()=="Port override"}),
              let apply=descendants(content,NSButton.self).first(where:{$0.title=="Apply"}) else{
            throw WorkError("The port override field did not open.")
        }
        field.stringValue=port;field.changed?(port)
        guard apply.isEnabled,window.text.contains("will use “"+next+"”") else{
            throw WorkError("The proposed port did not preview its own measurement condition.")
        }
        window.endSheet(sheet,returnCode:response)
    }
    try choose("2",ChartAcquisition.native,.cancel)
    guard page.requested=="M2",page.options.values["-c"]==nil else{throw WorkError("Cancel changed the measurement setup.")}
    try choose("2",ChartAcquisition.native,.OK)
    guard page.requested==ChartAcquisition.native else{throw WorkError("A colorimeter inherited the spectral reader’s M2 condition.")}
    try choose("","M2",.OK)
    guard page.requested=="M2" else{throw WorkError("Returning to the original port lost the requested condition.")}
}

func verifySpotReadPage(in folder:URL,instrument simulated:SimulatedInstrument)throws {
    func check(_ ok:Bool,_ detail:String)throws{if !ok{throw WorkError("Spot Read page verification with "+simulated.name+": "+detail)}}
    let instrument=try simulated.program("spotread")
    let first=simulated.conditions.contains("M1") ? "M1":simulated.conditions[0],second=simulated.conditions.contains("M2") && first != "M2" ? "M2":simulated.conditions.first{$0 != first}
    // Read the fixture banner independently so a parser error cannot change the expected result
    let said=simulated.banner.compactMap{line->(key:String,value:String)? in
        line.firstIndex(of:":").map{(line[..<$0].trimmingCharacters(in:CharacterSet(charactersIn:" ?")),line[line.index(after:$0)...].trimmingCharacters(in:.whitespaces))}
    }
    let model=said.first{["Instrument Type","Device"].contains($0.key)}?.value,serial=said.first{["Serial Number","Serial No"].contains($0.key)}?.value
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    let wantedDefaults=wantedCheckDefaults()
    let draft=folder.appendingPathComponent("Spot Read.json")
    let incomplete=Data(#"{"session":{"version":1,"name":"Draft"},"exported":false}"#.utf8)
    try incomplete.write(to:draft,options:.withoutOverwriting)
    let damaged=SpotReadPage(wanted:WantedColors(defaults:wantedDefaults),draftFolder:folder)
    let issue=damaged.result.toolTip ?? ""
    try check(issue.contains("session.readings") && issue.contains(draft.path) && !damaged.state.hasResults,
              "an unreadable draft lost its field or location")
    damaged.close()
    try check(try Data(contentsOf:draft)==incomplete,"reviewing a damaged Spot Read draft replaced it")
    let page=SpotReadPage(wanted:WantedColors(defaults:wantedDefaults));page.instrument=instrument;page.selectedPort={simulated.name}
    var renamed=[String]()
    page.onCommands={[weak page] in if let page {renamed.append(page.primary.title)}}
    let window=NSWindow(contentRect:NSRect(x:0,y:0,width:760,height:640),styleMask:[.titled,.resizable],backing:.buffered,defer:false)
    window.isReleasedWhenClosed=false;window.contentView=page.view;window.layoutIfNeeded()
    defer{page.close();window.close();discardWantedCheckDefaults()}
    if simulated.id=="i1pro3" {
        try verifySpotProjectActions()
        try verifySpotPortPreview()
        try verifyPaperWhiteEditor(page,in:window,folder:folder,simulated:simulated)
    }
    try check((page.table.enclosingScrollView?.frame.width ?? 0)>=498,"a 760-point page keeps room for the full compact readings table")
    func wait(_ what:String,_ done:@escaping()->Bool)throws {
        let limit=Date().addingTimeInterval(15)
        while !done() {
            guard Date()<limit else{throw WorkError("Spot Read page verification: waited too long for "+what+" · showing “"+page.title.stringValue+"”")}
            RunLoop.current.run(until:Date().addingTimeInterval(0.01))
        }
    }
    func ready()->Bool {page.state.waiting == .ready}
    func picture(_ name:String) {try? captureWindow(window,to:folder.appendingPathComponent(name+".png"))}
    func read(_ count:Int)throws {page.runPrimary();try wait("reading \(count)"){page.state.readings.count==count && ready()}}
    func press(_ button:NSButton) {_=button.sendAction(button.action,to:button.target)}
    let host=page.view
    func inside(_ view:NSView)->Bool {host.bounds.insetBy(dx:-0.5,dy:-0.5).contains(view.convert(view.bounds,to:host))}

    let baseline=SpotReference(patch:.init(id:"A1",location:nil,rgb:[],lab:Lab(l:55,a:0,b:0),condition:"M2"),name:"Old paper",digest:nil,project:nil,key:"previous")
    for archive in [nil,SpotReadPage.Archive(version:1,name:"Opened",readings:[]),nil] {
        page.aimAtPatch(baseline);page.returnToPatch={}
        try check(page.requested=="M2" && page.state.reference != nil,"baseline condition selected before session replacement")
        page.replaceSession(archive)
        try check(page.state.reference==nil && page.referenceMenu.titleOfSelectedItem=="Nothing" && page.chartBox.isHidden && page.requested=="M1" && page.returnToPatch==nil && page.readingTitle==(archive?.name ?? ""),"session replacement retained a prior baseline, condition or navigation action")
    }
    try check(page.title.stringValue=="Connect an instrument" && page.primary.title=="Connect" && !page.disconnect.isEnabled && !page.calibrate.isEnabled && !page.export.isEnabled && page.conditionMenu.titleOfSelectedItem=="M1"
              && page.menuCommands.map(\.title)==["Save Session…","New Session…","Add Wanted Color…","Edit Wanted Color…","New Chart from Wanted Colors…"] && page.commands.map(\.title)==["Calibrate","New Sample","Export…","Save to Project","Disconnect","Connect"] && page.addWanted.isEnabled && !page.editWanted.isEnabled && !page.saveCheck.isEnabled && page.commands.filter(\.primary).count==1 && page.subtitle=="No instrument connected","the page opens ready to connect, with one primary command")
    picture("1 Connect")
    page.conditionMenu.selectItem(withTitle:first);press(page.conditionMenu)
    page.runPrimary()
    try wait("the calibration question"){if case .calibrate=page.state.waiting {return true};if case .instrumentCalibration=page.state.waiting{return true};return false}
    let request=simulated.calibration.trimmingCharacters(in:CharacterSet(charactersIn:", ")),tile=request.contains("white reference")
    if simulated.id=="dtp22" {
        try check(page.hint.stringValue==request+"." && !page.primary.isEnabled,"the instrument button, not a keyboard key, confirms this calibration")
    }else{
        try check(page.title.stringValue==(tile ? "Place the instrument on its white tile":"Calibrate the instrument")
              && page.hint.stringValue==(tile ? (request.contains("S/N ") ? "Tile S/N 0000000. ":"")+"Then choose “Continue”.":request+". Then choose “Continue”.") && page.primary.title=="Continue" && page.disconnect.isEnabled,"calibration is asked for on the page, as this instrument asks: \(page.title.stringValue) · \(page.hint.stringValue)")
    }
    // Letter keys are spotread commands and can change the measurement
    func key(_ characters:String,_ code:UInt16) {
        page.view.keyDown(with:NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:0,context:nil,characters:characters,charactersIgnoringModifiers:characters,isARepeat:false,keyCode:code)!)
    }
    if simulated.id != "dtp22" {
        key("k",40)
        RunLoop.current.run(until:Date().addingTimeInterval(0.2))
        try check({if case .calibrate=page.state.waiting {return true};return false}(),"a letter key is not sent to the instrument")
        key(" ",49)
    }
    try wait("the menu"){ready()}
    host.layoutSubtreeIfNeeded()
    try check(page.title.stringValue=="Read a color" && page.primary.title=="Read" && page.calibrate.isEnabled && page.notice.isHidden
              && (said.isEmpty ? page.instrumentNote.stringValue=="No instrument details available.":page.instrumentNote.stringValue.hasPrefix(said[0].key+": "+said[0].value) && page.instrumentNote.stringValue.hasSuffix("As reported by the instrument."))
              && page.subtitle==([model,serial.map{"S/N "+$0}].compactMap{$0}+[first+" requested"]).joined(separator:" · ") && page.chartBox.isHidden,"the instrument is described in its own words and no others: \(page.subtitle) · \(page.instrumentNote.stringValue)")
    try check([page.swatch,page.title,page.hint,page.table.enclosingScrollView!,page.conditionMenu,page.perSampleMenu,page.instrumentNote,page.result,page.console.bar].allSatisfy(inside) && page.table.enclosingScrollView!.frame.height>=96,"the band, the list, the settings and the bars fit the page's smallest window")
    try read(1)
    try check((page.state.readings[0].spectrum != nil)==simulated.spectral && !page.state.readings[0].simulated,"a spectrum comes with a reading only from a spectral instrument")
    try check(page.title.stringValue=="Sample 1" && page.values.stringValue.contains("71.6") && page.table.numberOfRows==1 && page.result.stringValue=="1 sample · 1 reading" && page.export.isEnabled
              && page.table.tableColumn(withIdentifier:.init("use"))?.isHidden==true && page.table.tableColumn(withIdentifier:.init("difference"))?.isHidden==true,"one reading is one sample, with nothing to compare or average")

    (page.texture.arrangedSubviews[1] as! NSButton).performClick(nil)
    try check(page.state.perSample==4 && page.perSampleMenu.titleOfSelectedItem=="4" && page.averagingNote.stringValue.contains("angle to the weave"),"a textured surface asks for four readings of each sample")
    (page.texture.arrangedSubviews[0] as! NSButton).performClick(nil)
    page.perSampleMenu.selectItem(withTitle:"2");press(page.perSampleMenu)
    try check(page.averagingNote.stringValue.contains("variation across the print") && !page.averagingNote.stringValue.contains("weave"),"a smooth surface read twice is not told about weave: \(page.averagingNote.stringValue)")
    press(page.newSample)
    try read(2)
    page.runPrimary()
    try wait("the staged misread"){if case .problem=page.state.waiting {return true};return false}
    try check(page.title.stringValue=="Reading failed" && page.title.textColor == .systemRed && page.primary.title=="Retry" && page.console.line.stringValue.contains("to retry") && !page.title.stringValue.contains("misread"),"a failed reading is explained in place, with spotread's words in the console")
    try read(3)
    try check(page.title.stringValue=="Sample 2: average of 2" && page.table.numberOfRows==4 && page.table.tableColumn(withIdentifier:.init("use"))?.isHidden==false && page.inclusion.stringValue=="2 of 2 included" && page.state.display(requested:first).details.contains("Spread ·"),"two readings make an averaged sample, each still listed")
    guard let box=page.table.view(atColumn:page.table.column(withIdentifier:.init("use")),row:2,makeIfNecessary:true) as? NSButton,box.tag==3,
          page.table.view(atColumn:page.table.column(withIdentifier:.init("use")),row:0,makeIfNecessary:true)==nil else{throw WorkError("Spot Read page verification: each reading of an averaged sample has a Use box, and the average has none")}
    box.performClick(nil)
    picture("2 Average")
    guard let chip=page.table.view(atColumn:page.table.column(withIdentifier:.init("now")),row:2,makeIfNecessary:true) as? SwatchCell,
          chip.chip.alphaValue==1,SpotReadPage.rows(page.state)[2].displayName=="Reading 3 · Excluded" else{
        throw WorkError("The excluded reading lost its measured color or inclusion label.")
    }
    try check(page.state.readings[2].used==false && page.title.stringValue=="Sample 2" && page.result.stringValue=="2 samples · 3 readings kept · 1 left out of averages","unticking a reading leaves it out of its average and in the list")
    guard let secondBox=page.table.view(atColumn:page.table.column(withIdentifier:.init("use")),row:1,makeIfNecessary:true) as? NSButton,secondBox.tag==2 else{throw WorkError("Spot Read page verification: row 1 has the Use box of reading 2")}
    secondBox.performClick(nil)
    try check(page.title.stringValue=="Sample 2: all readings excluded","with both readings unticked the band says \"Sample 2: all readings excluded\": \(page.title.stringValue)")
    secondBox.performClick(nil)
    try check(page.title.stringValue=="Sample 2","ticking reading 2 again shows Sample 2: \(page.title.stringValue)")

    let chart="CTI3\nDEVICE_CLASS \"OUTPUT\"\nNUMBER_OF_FIELDS 8\nBEGIN_DATA_FORMAT\nSAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 4\nBEGIN_DATA\n"
        + "4 \"B2\" 0 0 100 30.0 20.0 -50.0\n1 \"A1\" 0 0 0 20.0 0.0 0.0\n3 \"B1\" 100 0 0 50.0 60.0 40.0\n2 \"A2\" 50 50 50 72.6 -1.2 6.3\nEND_DATA\n"
    let file=folder.appendingPathComponent("earlier.ti3");try Data(chart.utf8).write(to:file)
    let table=try WorkTable.read(file).first!
    let owner=UUID()
    var kept=[(reference:String,project:UUID?,readings:String,patches:Int)]()
    page.save={reference,readings,found in kept.append((reference.name,reference.project,readings,found.count));return "“"+reference.name+"”"}
    let secondProject=UUID(),broken=UUID()
    let sets:[SpotReadPage.Source]=["one.ti3 · aaaaaaaa","two.ti3 · bbbbbbbb"].map{name in
        let id=UUID()
        return (name,id,{try SpotReference(name:"Two sets",table:table,condition:first,project:secondProject,key:"two/"+name,occurrence:id)})
    }
    page.sources={[("Project chart",owner,{try SpotReference(name:"Project chart",table:table,condition:first,project:owner,key:"owner/readings")}),("Broken",broken,{throw WorkError("unreadable")}),
                   ("Two sets",secondProject,{throw SpotReadPage.Undecided(message:"“Two sets” has several sets of chart readings and none is chosen.",sets:sets)})]}
    page.listSources()
    try check(page.referenceMenu.itemTitles==["Nothing","Open Chart Estimates…","Wanted Colors","","Readings · Project chart","Readings · Broken","Readings · Two sets","","Other Readings…","Wanted Colors Chart…"],"the menu lists nothing, the wanted colors, the projects' readings and a file of the person's choosing: \(page.referenceMenu.itemTitles)")
    func askedForSet()throws->(alert:NSAlert,sets:NSPopUpButton) {
        page.referenceMenu.selectItem(withTitle:"Readings · Two sets");press(page.referenceMenu)
        guard let asking=page.choosing else{throw WorkError("Spot Read page verification with "+simulated.name+": choosing a project with several unchosen sets asks which to compare with, got no question")}
        try check(window.attachedSheet===asking.alert.window,"the question about which set is a sheet on the page's window, got \(String(describing:window.attachedSheet))")
        try check(asking.sets.itemTitles==sets.map(\.name),"the question lists both sets, expected \(sets.map(\.name)), got \(asking.sets.itemTitles)")
        return asking
    }
    let cancelled=try askedForSet()
    window.endSheet(cancelled.alert.window,returnCode:.alertSecondButtonReturn)
    try wait("the question about which set to close"){window.attachedSheet==nil && page.choosing==nil}
    try check(page.state.reference==nil,"Cancel leaves nothing compared with, got \(page.state.reference?.key ?? "")")
    let picked=try askedForSet()
    picked.sets.selectItem(at:1);window.endSheet(picked.alert.window,returnCode:.alertFirstButtonReturn)
    try wait("the second set to be compared with"){page.state.reference != nil}
    try check(page.state.reference?.key=="two/"+sets[1].name,"Compare compares with the set picked, expected key two/\(sets[1].name), got \(page.state.reference?.key ?? "none")")
    try check(page.choosing==nil && window.attachedSheet==nil,"Compare puts the question away: question \(page.choosing==nil ? "gone":"still held"), sheet \(String(describing:window.attachedSheet))")
    try check(page.referenceMenu.titleOfSelectedItem=="Readings · Two sets","the menu shows the project compared with, got \(page.referenceMenu.titleOfSelectedItem ?? "none")")
    page.listSources()
    try check(page.referenceMenu.selectedItem?.representedObject as? UUID==secondProject && page.referenceMenu.selectedItem?.identifier?.rawValue==sets[1].id.uuidString,"refresh preserves both project and reading IDs")
    page.referenceMenu.selectItem(withTitle:"Readings · Project chart");press(page.referenceMenu)
    host.layoutSubtreeIfNeeded()
    let recorded=first==ChartAcquisition.native ? nil:first
    let description="4 patches · "+(recorded ?? "condition not recorded")
    let advice=recorded.map{"The baseline used "+$0+"."} ?? SpotReadPage.unrecordedCondition
    try check(!page.chartBox.isHidden && page.chartView.rows.map(\.name)==["A","B"] && page.chartView.rows[0].patches.map(\.name)==["A1","A2"] && page.chartView.frames["A1"]!.minX<page.chartView.frames["A2"]!.minX
              && page.chartView.frames.count==4 && page.conditionMenu.isEnabled && page.referenceMenu.titleOfSelectedItem=="Readings · Project chart" && page.closest.title=="Assign Last Color Reading…"
              && inside(page.chartScroll) && page.table.enclosingScrollView!.frame.height>=96,"earlier readings bring their chart and leave room for the list")
    try check(page.state.reference?.condition==recorded && page.referenceNote.stringValue==description && page.conditionNote.stringValue.contains(advice),
              "expected \(description) and \(advice), got \(page.referenceNote.stringValue) and \(page.conditionNote.stringValue)")
    page.referenceMenu.selectItem(withTitle:"Readings · Broken");press(page.referenceMenu)
    try check(page.state.reference?.key=="owner/readings" && page.referenceMenu.titleOfSelectedItem=="Readings · Project chart" && !page.chartBox.isHidden,"readings that can't be opened replaced the baseline: \(page.state.reference?.key ?? "none"), \(page.referenceMenu.titleOfSelectedItem ?? "none")")
    guard let unreadable=window.attachedSheet,let words=unreadable.contentView.map({descendants($0,NSTextField.self).map(\.stringValue).joined(separator:" ")}),words.contains("unreadable") else{
        throw WorkError("Spot Read page verification with "+simulated.name+": readings that can't be opened gave no reason")
    }
    window.endSheet(unreadable)
    try wait("the baseline error to close"){window.attachedSheet==nil}
    if let experimental=second {
        guard page.conditionMenu.item(withTitle:experimental)?.isEnabled==true else{throw WorkError("The comparison reader did not offer "+experimental+".")}
        page.conditionMenu.selectItem(withTitle:experimental);press(page.conditionMenu)
        try check(page.requested==experimental && page.state.reference?.condition==first && page.conditionNote.stringValue.contains("The baseline used "+first+".") && page.conditionNote.stringValue.contains("You selected "+experimental+".") && page.primary.title=="Reconnect","comparison condition can differ from the chosen baseline")
        page.conditionMenu.selectItem(withTitle:first);press(page.conditionMenu)
    }else{
        try check(page.conditionMenu.itemArray.filter(\.isEnabled).map(\.title)==[ChartAcquisition.native] && page.primary.title=="Read","a fixed reader offered another filter")
    }
    func reference(_ locations:[String],metadata:[String]=[])throws->SpotReference {
        let lines=["CTI3","DEVICE_CLASS \"OUTPUT\""]+metadata+["NUMBER_OF_FIELDS 8","BEGIN_DATA_FORMAT","SAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B","END_DATA_FORMAT","NUMBER_OF_SETS \(locations.count)","BEGIN_DATA"]
            + locations.enumerated().map{"\($0.offset+1) \"\($0.element)\" 50 50 50 50.0 0.0 0.0"}+["END_DATA",""]
        let url=folder.appendingPathComponent(UUID().uuidString+".ti3");try Data(lines.joined(separator:"\n").utf8).write(to:url)
        return try SpotReference(name:"Numbered",table:try WorkTable.read(url).first!,condition:first)
    }
    let numbered=SpotChartView()
    numbered.show(try reference(["C2","A1","B1","C1","A2"],metadata:["INDEX_ORDER \"PATCH_THEN_STRIP\"","STRIP_INDEX_PATTERN \"0-9;1-9\"","PATCH_INDEX_PATTERN \"A-Z\""]))
    numbered.layout(width:250)
    let start=numbered.frames["A2"]!,end=numbered.frames["C2"]!
    try check(numbered.rows.map(\.name)==["1","2"] && start.midY==end.midY && end.midX>start.midX &&
              numbered.patch(at:NSPoint(x:(start.midX+end.midX)/2,y:end.midY))==nil &&
              numbered.patch(at:NSPoint(x:end.midX,y:end.midY))?.id=="1" && numbered.neighbour(of:"C1",across:0,down:1)?.name=="C2",
              "patch-first strips keep the missing position empty and arrow navigation follows the same printed step")
    numbered.show(try reference(["A1","A1"]));numbered.layout(width:250)
    try check(numbered.inSourceOrder && Set(numbered.frames.values.compactMap{numbered.patch(at:NSPoint(x:$0.midX,y:$0.midY))?.id})==["1","2"],
              "two readings labeled A1 remain individually selectable in file order")
    numbered.show(try reference(["10A","2B","1B","2A","1A"]))
    try check(numbered.rows.map(\.name)==["1","2","10"] && numbered.rows[0].patches.map(\.name)==["1A","1B"],"numbered rows in reading order, expected 1, 2, 10 with row 1 holding 1A then 1B, got \(numbered.rows.map(\.name))")
    let alphabet=Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ").map(String.init),letters=(0..<100).map{(n:Int)->String in (n>=26 ? alphabet[n/26-1]:"")+alphabet[n%26]}
    numbered.show(try reference(letters.map{"1"+$0}));numbered.layout(width:300)
    try check(numbered.rows.count==1 && numbered.rows[0].patches.count==100 && numbered.frame.width>300 && numbered.frame.width>=numbered.frames["1CV"]!.maxX,"a 100-patch strip widens the chart past a 300-point view so the last patch can be scrolled to, got width \(numbered.frame.width)")
    numbered.show(try reference((1...25).map{"A\($0)"}+["??"]))
    try check(numbered.rows.map(\.patches.count)==[20,6],"one location that does not decode wraps the readings 20 to a row, expected 20 and 6, got \(numbered.rows.map(\.patches.count))")
    let spot=page.chartView.frames["A2"]!
    try check(page.chartView.patch(at:NSPoint(x:spot.midX,y:spot.midY))?.name=="A2" && page.chartView.patch(at:NSPoint(x:-5,y:-5))==nil,"a click finds the patch under it")
    func arrow(_ code:UInt16) {key("",code)}
    try check(page.chartNote.stringValue=="Strips run left to right here. Click a patch or use the arrow keys.","the chart explains its orientation and how a patch is chosen")
    arrow(124)
    try check(page.state.target?.name=="A1","with no patch chosen, an arrow chooses the first")
    arrow(125);arrow(124);arrow(124)
    try check(page.state.target?.name=="B2" && page.chartView.selected=="B2","down and right move to the next strip and along it, and stop at the end")
    arrow(126);arrow(123);arrow(123);arrow(126)
    try check(page.state.target?.name=="A1","up and left move back, and stop at the first patch")
    let spoken=page.chartView.accessibilityChildren() as? [NSAccessibilityElement] ?? []
    try check(page.chartView.accessibilityRole() == .group && spoken.count==4 && spoken.map{$0.accessibilityLabel() ?? ""}.contains("Patch A2, baseline L* 72.6, a* -1.2, b* 6.3") && spoken.allSatisfy{$0.accessibilityRole() == .button},"each patch is a button VoiceOver can name")
    try check(spoken.first{$0.accessibilityLabel()?.hasPrefix("Patch B1,")==true}?.accessibilityPerformPress()==true && page.state.target?.name=="B1","pressing a patch through accessibility chooses it")
    page.chartView.onPick?(page.chartView.patch(at:NSPoint(x:spot.midX,y:spot.midY))!)
    try check(page.averagingNote.stringValue.contains("A2 · Readings with the same settings") && !page.perSampleMenu.isEnabled && page.perSampleMenu.isHiddenOrHasHiddenAncestor && page.closest.toolTip?.contains("latest reading")==true,"Spot Read explains how repeated patch measurements are grouped and which reading will move.")
    try check(page.title.stringValue=="Read patch A2" && page.chartView.selected=="A2" && page.chartNote.stringValue=="Patch A2 selected." && !page.newSample.isEnabled,"the picked patch is the one asked for")
    try read(4)
    // The mock cycles back to L* 71.6 on the fourth reading
    let difference=workDE00(Lab(l:72.6,a:-1.2,b:6.3),page.state.readings[3].lab)
    try check(page.saveCheck.isEnabled,"a check against a project's readings can be saved to it")
    page.session?.change{$0.commandFeedback="Exported old.csv"}
    press(page.saveCheck)
    try check(!page.result.stringValue.contains("old.csv"),"old export feedback hid the destination of the saved check")
    let rowsKept=kept.first?.readings.split(separator:"\n") ?? []
    try check(kept.count==1 && kept[0].reference=="Project chart" && kept[0].project==owner && kept[0].patches==1 && rowsKept.count==2 && rowsKept[1].hasPrefix("4,\"A2\",yes,"+first+",")
              && page.result.stringValue.hasSuffix(" · Saved 1 patch to “Project chart”"),"Save to Project hands over the check's readings and says where they went: \(page.result.stringValue)")
    let keptCells=rowsKept.count>1 ? rowsKept[1].split(separator:",",omittingEmptySubsequences:false):[]
    try check(keptCells.count>16 && keptCells[14]=="\"Project chart\"","the saved row names the readings \"Project chart\": \(rowsKept.dropFirst().first ?? "")")
    try check(keptCells.count>16 && keptCells[15]==table.sourceDigest ?? "-","the saved row names the readings' SHA-256 \(table.sourceDigest ?? "none"): \(rowsKept.dropFirst().first ?? "")")
    guard let use=page.table.view(atColumn:page.table.column(withIdentifier:.init("use")),row:2,makeIfNecessary:true) as? NSButton,use.tag==2 else{throw WorkError("Spot Read page verification: no Use box for reading 2")}
    use.performClick(nil)
    try check(!page.result.stringValue.contains(" · Saved ") && page.state.readings[1].used==false,"a change to the readings ends the saved note")
    (page.table.view(atColumn:page.table.column(withIdentifier:.init("use")),row:2,makeIfNecessary:true) as? NSButton)?.performClick(nil)
    try check(page.state.readings[1].used && kept.last?.reference=="Project chart","the reading counts again")
    let heard=(page.chartView.accessibilityChildren() as? [NSAccessibilityElement] ?? []).first{$0.accessibilityLabel()?.hasPrefix("Patch A2,")==true}
    try check(heard?.accessibilityLabel()=="Patch A2, baseline L* 72.6, a* -1.2, b* 6.3, read" && heard?.isAccessibilitySelected()==true && spoken.filter{$0.isAccessibilitySelected()}.count==1 && page.table.acceptsFirstResponder,"VoiceOver identifies the selected read patch, and the readings table accepts focus for its row menu")
    try check(page.title.stringValue==String(format:"A2 differs by %.1f ΔE00",difference) && page.hint.stringValue.hasPrefix("Baseline on the left, measured on the right. L* -1.0") && page.chartView.done==["A2"]
              && page.result.stringValue.hasPrefix("Entire session · 1 sample · 1 patch checked") && page.referenceSummary.stringValue==String(format:"This reference · 1 patch · mean %.1f ΔE00",difference) && page.table.frame.width<=page.table.enclosingScrollView!.contentSize.width+1 && page.table.tableColumns.filter{!$0.isHidden}.count==8 && page.table.tableColumn(withIdentifier:.init("difference"))?.isHidden==false && page.table.tableColumns[0].title=="Patch","the reading is compared with the patch's earlier color · list \(page.table.frame.width) in \(page.table.enclosingScrollView!.contentSize.width) · columns \(page.table.tableColumns.map{$0.isHidden ? 0:$0.width}) · \(page.title.stringValue) · \(page.hint.stringValue)")

    picture("3 Compared")
    page.referenceMenu.selectItem(withTitle:"Nothing");press(page.referenceMenu)
    try check(page.chartBox.isHidden && page.conditionMenu.isEnabled && page.state.reference==nil && page.state.readings[3].patch?.name=="A2","dropping the earlier readings keeps what was compared")
    let practice=try WorkTable.read(Data(chart.replacingOccurrences(of:"CTI3\n",with:"CTI3\nORIGINATOR \""+SimulatedInstrument.originator+"\"\n").utf8)).first!
    page.compare{try SpotReference(name:"Project chart",table:practice,condition:first,project:owner,key:"owner/readings")}
    try check(page.state.reference?.simulated==true && page.state.comparison(reference:"owner/readings")==nil && !page.saveCheck.isEnabled
              && page.saveCheck.toolTip=="Project checks need a measured baseline. This baseline uses simulated readings." && page.referenceNote.stringValue==description+" · simulated",
              "with a stand-in's earlier readings, Save to Project is off, says why, and the note says simulated: \(page.saveCheck.isEnabled) · \(page.saveCheck.toolTip ?? "") · \(page.referenceNote.stringValue)")
    press(page.saveCheck)
    try check(kept.count==1,"a check against a stand-in's earlier readings is not kept: \(kept.count) kept")
    page.referenceMenu.selectItem(withTitle:"Nothing");press(page.referenceMenu)
    try check(page.state.reference==nil && page.referenceMenu.titleOfSelectedItem=="Nothing","the earlier readings are dropped again")

    func form()throws->WantedColorForm {
        guard let form=page.wantedForm,window.attachedSheet===form.sheet else{throw WorkError("Spot Read page verification with "+simulated.name+": no sheet asks for a wanted color")}
        return form
    }
    func closed()throws {try wait("the wanted color sheet to close"){window.attachedSheet==nil && page.wantedForm==nil}}
    page.referenceMenu.selectItem(withTitle:"Wanted Colors");press(page.referenceMenu)
    var asking=try form()
    try check(page.wanted.all.isEmpty && page.state.reference==nil && page.referenceMenu.titleOfSelectedItem=="Nothing" && asking.done.title=="Add" && (asking.done.keyEquivalent=="\r" || asking.sheet.defaultButtonCell===asking.done.cell) && asking.delete.isHidden && asking.problem.isHidden
              && asking.useLatest.isEnabled && asking.sheet.contentView.map{descendants($0,NSScrollView.self).isEmpty}==true,"with no wanted colors, choosing them asks for one here and compares with nothing yet")
    asking.sheet.layoutIfNeeded()
    try check(asking.sheet.contentView.map{asking.useLatest.convert(asking.useLatest.bounds,to:$0).maxX<=$0.bounds.width-19}==true,"the sheet is wide enough for the three values and Use Reading")
    asking.name.stringValue="Crimson";asking.values[0].stringValue="140";asking.values[1].stringValue="60";asking.values[2].stringValue="30"
    press(asking.done)
    try check(window.attachedSheet===asking.sheet && !asking.problem.isHidden && asking.problem.stringValue=="Enter an L* value from 0 to 100." && asking.values.map(\.stringValue)==["140","60","30"] && asking.name.stringValue=="Crimson"
              && page.wanted.all.isEmpty && page.state.reference==nil,"a value out of range is refused in the sheet, which keeps what was typed: \(asking.problem.stringValue)")
    asking.values[0].stringValue="40";press(asking.done)
    try closed()
    host.layoutSubtreeIfNeeded()
    let crimson=WantedColor(name:"Crimson",lab:Lab(l:40,a:60,b:30))
    try check(page.wanted.all==[crimson] && page.state.reference?.wanted==true && page.referenceMenu.titleOfSelectedItem=="Wanted Colors" && page.state.target?.name=="Crimson" && page.title.stringValue=="Read a spot to compare with Crimson"
              && page.hint.stringValue=="Wanted: L* 40.0  a* 60.0  b* 30.0." && !page.chartBox.isHidden && page.chartView.rows.count==1 && page.chartView.selected=="Crimson" && page.referenceNote.stringValue=="1 color"
              && page.conditionMenu.isEnabled && !page.conditionNote.stringValue.contains(SpotReadPage.unrecordedCondition) && page.editWanted.isEnabled && page.chartNote.stringValue=="Crimson selected." && page.closest.title=="Assign Last Color Reading…","a color added by its values is kept, listed and chosen to read against: \(page.title.stringValue) · \(page.hint.stringValue) · \(page.referenceNote.stringValue)")
    try read(5)
    let printed=page.state.readings[4].lab,apart=workDE00(crimson.lab,printed)
    try check(page.state.samples[0].difference==apart && page.title.stringValue==String(format:"Crimson differs by %.1f ΔE00",apart) && page.hint.stringValue.hasPrefix("Wanted on the left, measured on the right. L* -2.4, chroma ")
              && page.values.stringValue.hasPrefix("Wanted ") && page.swatch.accessibilityLabel()=="Wanted color and color read" && page.chartView.done==["Crimson"] && !page.saveCheck.isEnabled
              && page.table.tableColumn(withIdentifier:.init("earlier"))?.title=="Against" && page.table.tableColumn(withIdentifier:.init("earlier"))?.isHidden==false && page.result.stringValue.hasPrefix("Entire session · 2 samples · 1 patch and 1 color checked · ") && page.referenceSummary.stringValue.contains("outside a project"),"the reading is shown beside the wanted color with their ΔE00: \(page.title.stringValue) · \(page.hint.stringValue)")
    picture("3a Wanted")
    press(page.addWanted);asking=try form()
    try check(asking.useLatest.isEnabled && asking.values.allSatisfy{$0.stringValue.isEmpty},"the sheet offers the latest reading")
    press(asking.useLatest)
    try check(asking.values.map(\.stringValue)==[printed.l,printed.a,printed.b].map{String(format:"%.4f",$0)},"Use Reading fills in the color last read: \(asking.values.map(\.stringValue))")
    asking.name.stringValue="Crimson";press(asking.done)
    try check(window.attachedSheet===asking.sheet && asking.problem.stringValue=="There is already a wanted color named “Crimson”." && page.wanted.all==[crimson],"a name already used is refused in the sheet")
    asking.name.stringValue="As printed";press(asking.done)
    try closed()
    try check(page.wanted.all.map(\.name)==["Crimson","As printed"] && page.wanted.all.map(\.condition)==[nil,first] && page.wanted.all[1].lab.distance(printed)<0.0002 && page.state.target?.name=="As printed" && page.referenceNote.stringValue=="2 colors"
              && page.title.stringValue=="Read a spot to compare with As printed","the latest reading is kept as a wanted color and chosen: \(page.wanted.all) · \(page.title.stringValue)")
    let line=page.chartView.frames["Crimson"]!
    try check(page.chartView.patch(at:NSPoint(x:line.maxX+60,y:line.midY))?.name=="Crimson" && (page.chartView.accessibilityChildren() as? [NSAccessibilityElement])?.first?.accessibilityLabel()=="Crimson, wanted L* 40.0, a* 60.0, b* 30.0, read","a wanted color is chosen along its row and named to VoiceOver")
    try check((page.chartView.accessibilityChildren() as? [NSAccessibilityElement])?.last?.accessibilityLabel()?.hasSuffix(", read as "+first)==true,"a color taken from a reading is listed with the condition it was read under")
    key("",126)
    try check(page.state.target?.name=="Crimson" && page.chartView.rows.count==2,"the colors are listed one to a row, and the up arrow chooses the one above")
    for (from,to) in [("Crimson","Carmine"),("Carmine","Crimson")] {
        press(page.editWanted);asking=try form()
        asking.name.stringValue=to;press(asking.done)
        try closed()
        try check(page.wanted.all.map(\.name)==[to,"As printed"] && page.chartView.done==[to] && page.state.readings[4].patch?.name==to && page.state.readings[4].sample==to && page.state.samples[0].difference==apart && page.state.target?.name==to
                  && !page.state.readings.contains{$0.sample==from},"\(from) renamed \(to) keeps its tick and its reading: \(page.chartView.done) · \(page.state.readings[4].sample)")
    }
    key("",125)
    press(page.editWanted);asking=try form()
    let before=page.wanted.all[1].lab
    try check(asking.name.stringValue=="As printed" && asking.done.title=="Save" && !asking.delete.isHidden && asking.values.compactMap{Double($0.stringValue)}==[before.l,before.a,before.b],"the chosen color is edited with its name and values filled in")
    asking.name.stringValue="Paper red";press(asking.done)
    try closed()
    try check(page.wanted.all==[crimson,WantedColor(name:"Paper red",lab:before,condition:first)] && page.state.target?.name=="Paper red" && page.chartView.rows.map{$0.patches[0].name}==["Crimson","Paper red"]
              && WantedColors(defaults:wantedDefaults).all==page.wanted.all,"a renamed color keeps its values and its place, and the stored list reads back the same")
    press(page.editWanted);asking=try form()
    press(asking.cancel)
    try closed()
    try check(page.wanted.all.count==2,"Cancel changes nothing")
    func delete(_ form:WantedColorForm,_ answer:NSApplication.ModalResponse)throws {
        press(form.delete)
        guard let alert=form.deleting,form.sheet.attachedSheet===alert.window,alert.buttons.map(\.title)==["Cancel","Delete"],alert.buttons[1].hasDestructiveAction else{
            throw WorkError("Spot Read page verification with "+simulated.name+": Delete does not ask before deleting a wanted color")
        }
        form.sheet.endSheet(alert.window,returnCode:answer)
        try wait("the delete question to close"){form.deleting==nil && form.sheet.attachedSheet==nil}
    }
    press(page.editWanted);asking=try form()
    try delete(asking,.alertFirstButtonReturn)
    try check(page.wanted.all.count==2 && window.attachedSheet===asking.sheet,"Cancel at the question keeps the color and the sheet")
    try delete(asking,.alertSecondButtonReturn)
    try closed()
    try check(page.wanted.all==[crimson] && page.state.reference?.wanted==true && page.chartView.rows.count==1 && page.state.target==nil && !page.editWanted.isEnabled && page.title.stringValue==String(format:"Crimson differs by %.1f ΔE00",apart)
              && WantedColors(defaults:wantedDefaults).all==[crimson],"a deleted color leaves the list and the preferences; the reading against the other stays")
    page.chartView.onPick?(page.state.reference!.patches[0])
    press(page.editWanted);asking=try form()
    try delete(asking,.alertSecondButtonReturn)
    try closed()
    try check(page.wanted.all.isEmpty && page.state.reference==nil && page.chartBox.isHidden && page.referenceMenu.titleOfSelectedItem=="Nothing" && page.state.readings.count==5 && page.state.readings[4].patch?.name=="Crimson"
              && WantedColors(defaults:wantedDefaults).all.isEmpty,"deleting the last wanted color leaves nothing to compare with, and keeps what was read")
    page.compare{try SpotReference(name:"Polarised chart",table:table,condition:"M3")}
    try check(!page.saveCheck.isEnabled && !page.result.stringValue.contains(" · Saved "),"readings from a file belong to no project, so there is nowhere to save a check")
    let m3=simulated.conditions.contains("M3") && page.state.polarised != false
    try check(page.conditionMenu.isEnabled && page.chartView.done.isEmpty && !page.conditionMenu.autoenablesItems && page.conditionMenu.item(withTitle:"M3")?.isEnabled==m3,"a new chart clears completion marks and respects the available filters")
    if m3 {try check(page.conditionMenu.titleOfSelectedItem=="M3" && page.title.stringValue=="Reconnect to use M3?" && page.primary.title=="Reconnect","a supported baseline condition is offered on reconnect")}
    else {
        try check(page.requested==first && page.conditionMenu.titleOfSelectedItem==first && page.primary.title=="Read"
                  && page.conditionNote.stringValue.contains("The baseline used M3.")
                  && page.conditionNote.stringValue.contains(first==ChartAcquisition.native ? "default M condition is unverified":"You selected "+first+"."),
                  "an unsupported M3 baseline changed the active condition or hid its mismatch")
    }
    page.compare(nil)
    if let other=second {
        page.conditionMenu.selectItem(withTitle:other);press(page.conditionMenu)
        try check(page.title.stringValue=="Reconnect to use \(other)?" && page.primary.title=="Reconnect" && page.conditionNote.stringValue.contains("Reconnect to apply this change."),"another condition needs a reconnection, and the page says so")
        picture("4 Reconnect")
        page.runPrimary()
        try wait("the reconnected instrument's calibration"){if case .calibrate=page.state.waiting {return page.state.condition==other};return false}
        try check(window.attachedSheet==nil && page.state.readings.count==5 && page.state.readings.allSatisfy{$0.condition==first},"reconnecting keeps the readings, each marked with its condition")
        page.runPrimary();try wait("the menu"){ready()}
        try read(6)
        try check(page.state.readings[5].condition==other && page.subtitle.contains(other+" requested"),"readings after the change carry the new condition")
    }else{
        try check(page.conditionMenu.itemArray.filter(\.isEnabled).map(\.title)==[ChartAcquisition.native] && page.state.readings.count==5,"fixed readers keep their readings and offer only their default")
    }

    page.console.toggle();host.layoutSubtreeIfNeeded()
    try check(page.console.isOpen && inside(page.console.text.enclosingScrollView!) && page.console.text.string.contains("Result is XYZ:") && page.table.enclosingScrollView!.frame.height>=96,"the console opens under the page without pushing the list out")
    page.console.togglePopOut()
    try check(page.console.window?.isVisible==true && page.console.window?.title=="Spot Read Console","the console pops out to a window of its own")
    page.console.window?.performClose(nil);page.console.toggle()
    guard let lastSession=page.session else{throw WorkError("Missing Spot Read session before disconnect.")}
    press(page.disconnect)
    try wait("the instrument to be released"){!page.isConnected}
    try check(window.attachedSheet==nil && page.primary.title=="Connect" && page.state.readings.count==(second==nil ? 5:6) && page.export.isEnabled && page.console.text.string.contains("Spot read stopped at user request!"),"Disconnect ends spotread by its own key and keeps the readings")
    try check(!lastSession.send("s") && lastSession.state.commandFeedback?.contains("spotread")==true &&
              page.console.text.string.contains("Couldn’t send") && lastSession.state.waiting == .disconnected,
              "a command on a closed console was acknowledged or advanced to the spectrum prompt")
    var expected:Set<String>=["Continue","Read","Retry","Connect","Finishing…"]
    if simulated.id=="dtp22" {expected.remove("Continue");expected.insert("Calibrating")}
    try check(Set(renamed)==(second==nil ? expected:expected.union(["Reconnect"])) && renamed.last=="Connect","the toolbar follows the same primary command as the page: \(renamed)")
    print("Verified a spot-reading session on the page with a stand-in for the "+simulated.name+": calibration by Space, a failed reading tried again, an averaged sample with a reading left out, comparison with earlier readings and with wanted colors, a change of condition and disconnection.")
}

func verifySharedPatches()throws {
    func check(_ ok:Bool,_ detail:String)throws{if !ok{throw WorkError("Shared patch verification: "+detail)}}
    func chart(_ rows:[String])->WorkTable {
        let text="CTI3\nDEVICE_CLASS \"OUTPUT\"\nNUMBER_OF_FIELDS 8\nBEGIN_DATA_FORMAT\nSAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS \(rows.count)\nBEGIN_DATA\n"+rows.joined(separator:"\n")+"\nEND_DATA\n"
        return try! WorkTable.read(Data(text.utf8)).first!
    }
    let earlier=chart(["1 \"A1\" 0 0 0 20 0 0","2 \"A2\" 50 50 50 60 0 0","3 \"A3\" 50 50 50 62 0 0","4 \"A4\" 100 0 0 50 60 40","5 \"A5\" 0 100 0 80 -60 60"])
    let reread=chart(["3 A3 50 50 50 75 0 0","2 A2 50 50 50 48 0 0"])
    let pairs=SharedPatches(now:reread,earlier:earlier,commonTarget:true)?.pairs ?? []
    try check(pairs.count==2 && pairs.contains{$0.name=="A3" && $0.earlier.l==62 && $0.now.l==75} && pairs.contains{$0.name=="A2" && $0.earlier.l==60 && $0.now.l==48},"reordered partial rereads keep separate impressions of the same RGB")
    for invalid in [chart(["3 A2 50 50 50 75 0 0"]),chart(["3 A3 50.04 50 50 75 0 0"]),chart(["3 A3 50 50 50 75 0 0","3 A3 50 50 50 76 0 0"])] {
        try check(SharedPatches(now:invalid,earlier:earlier,commonTarget:true)==nil,"a conflicting location, changed recipe or ambiguous ID cannot identify the same printed patch")
    }
    let repeatedSpot=chart(["3 A3 50 50 50 61 0 0","9 A3 0 60 90 25 0 0"]),blankID=chart(["\"\" B3 20 40 60 72 0 0"])
    try check(ChartMatch.assess(reread,repeatedSpot).slots.isEmpty && !ChartMatch.assess(blankID,blankID).verified,"a repeated physical location or blank ID cannot verify chart coverage")
    let sameSheet=MeasurementDifferencesView(readings:reread,target:nil,earlier:(shown:"Reread",name:"First scan",table:earlier,conditions:(now:nil,earlier:nil)),commonTarget:true)
    try check(sameSheet.comparison?.pairs==pairs,"Measure & review keeps both physical impressions of the repeated gray")
    let now=chart(["1 \"K1\" 100 0 0 50 60 40","2 \"K2\" 50 50 50 64 0 0","3 \"K3\" 0 0 0 21 0 0","4 \"K4\" 12 34 56 40 5 5"])
    guard let shared=SharedPatches(now:now,earlier:earlier) else{throw WorkError("Shared patch verification: three shared recipes were not found")}
    let tied=chart(["1 A 80 0 0 50 0 0","2 A 25 0 0 50 0 0","3 A 70 0 0 50 0 0"])
    try check(SharedPatches(now:tied,earlier:tied)?.sourceRows.map(\.now)==[[0],[1],[2]],"equal differences and labels must retain source order across launches")
    let adjacent=chart(["1 A1 50.001 50 50 60 0 0","2 A2 50.003 50 50 62 0 0","3 A3 50.003 50 50 60 0 0"])
    let precision=PatchPrecision(rasterBits:16)
    let exact=SharedPatches(now:adjacent,earlier:adjacent,nowPrecision:precision,earlierPrecision:precision)
    try check(exact?.pairs.count==2 && exact?.pairs.map{$0.nowMembers.count}.sorted()==[1,2],"two distinct 16-bit codes remain separate while identical codes average")
    try check(SharedPatches(now:adjacent,earlier:adjacent)?.pairs.map{$0.earlierMembers.count}.sorted()==[1,2],"a rounding collision cannot average two distinct recipes")
    let grey=workDE00(Lab(l:61,a:0,b:0),Lab(l:64,a:0,b:0)),black=workDE00(Lab(l:20,a:0,b:0),Lab(l:21,a:0,b:0))
    try check(shared.pairs.map(\.name)==["K2","K3","K1"] && abs(shared.pairs[0].difference-grey)<1e-9 && shared.pairs[0].earlier==Lab(l:61,a:0,b:0) && shared.pairs[2].difference==0,"patches are paired by recipe, repeats are averaged, and the largest difference comes first")
    try check(abs(shared.median-black)<1e-9 && abs(shared.p95-grey)<1e-9,"the median and the 95th percentile of the differences")
    let line=shared.summary(conditions:(now:"M1",earlier:"M1")),expectedLine=String(format:"3 shared patches · median %.1f ΔE00 · largest %.1f (K2)",black,grey)
    try check(line==expectedLine,"the summary gives the figures and names no set, expected “\(expectedLine)”, got “\(line)”")
    let differing=shared.summary(conditions:(now:"M1",earlier:"M2"))
    try check(differing.hasSuffix("· Comparison M1 · baseline M2."),"differing conditions are stated and no cause is claimed, expected the line to end “· Comparison M1 · baseline M2.”, got “\(differing)”")
    try check(shared.summary(conditions:(now:"M1",earlier:nil))==expectedLine && shared.summary(conditions:(now:nil,earlier:"M1"))==expectedLine,"a missing condition prints no note")
    try check(SharedPatches(now:chart(["1 \"K1\" 1 2 3 40 5 5"]),earlier:earlier)==nil,"charts with no recipe in common have nothing to compare")
    try check(SharedPatches(now:chart(["1 \"K1\" 18.82353 18.82353 18.82353 40 5 5"]),earlier:chart(["1 \"K1\" 18.75029 18.75029 18.75029 41 5 5"]))?.pairs.count==1,"recipes that round to the same 0.1% in every channel are one pair")
    try check(SharedPatches(now:chart(["1 \"K1\" 18.76 50 50 40 5 5"]),earlier:chart(["1 \"K1\" 18.74 50 50 41 5 5"]))==nil,"recipes that round to different 0.1% steps in one channel are not paired")
    var before=[String](),after=[String](),moved=[Double]()
    for index in 0..<22 {
        let was=Double(20+index*2),isNow:Double=was+Double(index+1)*0.25
        before.append("\(index+1) \"A\(index+1)\" \(index) \(index) \(index) \(was) 0 0")
        after.append("\(index+1) \"K\(index+1)\" \(index) \(index) \(index) \(isNow) 0 0")
        moved.append(workDE00(Lab(l:was,a:0,b:0),Lab(l:isNow,a:0,b:0)))
    }
    moved.sort()
    let old=chart(before),new=chart(after)
    guard let many=SharedPatches(now:new,earlier:old) else{throw WorkError("Shared patch verification: twenty-two shared recipes were not found")}
    try check(many.summary(conditions:(now:nil,earlier:nil)).contains("95% within"),"larger shared comparisons retain their percentile")
    try check(many.pairs.count==22 && abs(many.median-(moved[10]+moved[11])/2)<1e-9 && abs(many.p95-moved[20])<1e-9 && moved[20]<moved[21] && abs(many.pairs[0].difference-moved[21])<1e-9,"an even count's median and a 95% figure below the largest")
    let none=MeasurementDifferencesView(readings:chart(["1 \"K1\" 1 2 3 40 5 5"]),target:nil,earlier:(shown:"Chart R2",name:"Chart R1",table:earlier,conditions:(now:nil,earlier:nil)))
    try check(descendants(none,WorkGrid.self).first?.rows.isEmpty==true,"charts with nothing in common list no rows")
    try check(descendants(none,NSTextField.self).contains{$0.stringValue=="Comparison: Chart R2\nBaseline: Chart R1\nNo printer RGB values match the baseline."},"charts with nothing in common name both sets and say so: \(descendants(none,NSTextField.self).map(\.stringValue))")
    let view=MeasurementDifferencesView(readings:now,target:nil,earlier:(shown:"Chart R2",name:"Chart R1",table:earlier,conditions:(now:nil,earlier:nil)))
    try check(descendants(view,NSTextField.self).contains{$0.stringValue.hasPrefix("Comparison: Chart R2\nBaseline: Chart R1\n3 shared patches · median ")},"the comparison names both sets above its figures: \(descendants(view,NSTextField.self).map(\.stringValue))")
    try check(descendants(view,NSTextField.self).contains{$0.stringValue.hasSuffix(")\nApproximate RGB groups (nearest 0.1% per channel) · Groups omitted from baseline: 1, comparison: 1.")},"the comparison must name its rounding rule and both omitted group counts: \(descendants(view,NSTextField.self).map(\.stringValue))")
    let grid=descendants(view,WorkGrid.self).first
    try check(grid?.rows.count==3 && grid?.rows.first?.first=="K2" && grid?.table.accessibilityLabel()=="Baseline comparison" && grid?.table.tableColumns.contains(where:{$0.title=="ΔE00 vs. Chart R1" && !$0.isHidden})==true,"the review opens on the comparison when earlier readings are chosen")
    let copied=view.copyText(for:0)
    try check(copied.contains("K2\t") && copied.contains("A2\t") && copied.contains("A3\t") && !copied.contains("K1\t"),"copy includes the raw readings behind the selected pair")
    let standalone=MeasurementDifferencesView(readings:now,target:nil)
    try check(descendants(standalone,WorkGrid.self).first?.rows.count==4,"without earlier readings the review lists every measurement")
    for (review,count) in [(standalone,1),(view,2),(none,0)] {
        let toggle=descendants(review,NSButton.self).first{$0.title=="Color patches"}
        let colors=descendants(review,WorkGrid.self).first?.table.tableColumns.filter{!$0.isHidden && $0.identifier.rawValue.hasPrefix("swatch-")}
        try check(toggle?.isEnabled == (count>0) && toggle?.state == (count>0 ? .on:.off) && colors?.count==count,
                  "Color patches should start checked whenever the review has swatches. Expected visible swatch count: \(count).")
    }
    let itself=MeasurementDifferencesView(readings:now,target:nil,earlier:(shown:"Chart R2",name:"Chart R1",table:now,conditions:(now:nil,earlier:nil)))
    let itselfGrid=descendants(itself,WorkGrid.self).first,itselfText=descendants(itself,NSTextField.self).map(\.stringValue)
    try check(itselfGrid?.table.accessibilityLabel()=="Baseline comparison","readings compared with the same file open on Earlier readings, got \(String(describing:itselfGrid?.table.accessibilityLabel()))")
    try check(itselfGrid?.rows.isEmpty==true,"readings compared with the same file list no rows, got \(itselfGrid?.rows.count ?? -1)")
    try check(itselfText.contains("Choose another chart reading. Both selections refer to the same file."),"readings compared with the same file say so: \(itselfText)")
    try check(!itselfText.contains{$0.contains("median")},"readings compared with the same file give no median: \(itselfText)")
    var undigested=now;undigested.sourceDigest=nil
    try check(descendants(MeasurementDifferencesView(readings:undigested,target:nil,earlier:(shown:"Chart R2",name:"Chart R1",table:undigested,conditions:(now:nil,earlier:nil))),WorkGrid.self).first?.rows.count==4,"readings with no digest are compared like any other, listing 4 shared rows")
    print("Verified shared patches between two charts: pairing by recipe, averaged repeats, summary figures and the review's Earlier readings view.")
}

struct WantedPrinterFixture {
    static let colors=[WantedColor(name:"Crimson",lab:Lab(l:40,a:60,b:30),condition:"M1"),WantedColor(name:"Ochre",lab:Lab(l:60,a:20,b:60)),WantedColor(name:"Slate",lab:Lab(l:45,a:-2,b:-8))]
    static let entered=["200","150.5","50"]
    let url:URL,rows:[WantedChartRow],fileLab:[Lab]

    init(in folder:URL)throws {
        let profile=try warmPaperICC(folder,distinctIntents:true).0
        url=profile
        let icc=try WorkICC(profile)
        let rows=try WantedChart.lookup(Self.colors,profile:profile)
        self.rows=rows
        func lookup(_ direction:String,_ intent:String,_ values:[[Double]])throws->[[Double]] {
            let process=Process(),input=Pipe(),output=Pipe()
            process.executableURL=try argyllTool("xicclu")
            process.arguments=["-v0",direction,intent,"-pl",profile.path]
            process.standardInput=input;process.standardOutput=output;process.standardError=FileHandle.nullDevice
            try process.run()
            let request=values.map{$0.map{String($0)}.joined(separator:" ")}.joined(separator:"\n")+"\n"
            try input.fileHandleForWriting.write(contentsOf:Data(request.utf8))
            try input.fileHandleForWriting.close()
            let text=String(decoding:output.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
            process.waitUntilExit()
            let result=text.split(whereSeparator:\.isNewline).map{$0.split(whereSeparator:\.isWhitespace).compactMap{Double($0)}}
            guard process.terminationStatus==0,result.count==values.count,result.allSatisfy({$0.count==3}) else{
                throw WorkError("Unexpected xicclu result for the warm-paper verification profile.")
            }
            return result
        }
        let recipes=try lookup("-fb","-ia",Self.colors.map{[$0.lab.l,$0.lab.a,$0.lab.b]})
        let absolute=try lookup("-ff","-ia",recipes),relative=try lookup("-ff","-ir",recipes)
        // Warm paper separates the intents by more than the measured difference between ColorSync and xicclu interpolation
        guard recipes==rows.map(\.rgb),rows.indices.allSatisfy({index in
            let result=rows[index].printable,a=absolute[index],r=relative[index]
            return result.distance(Lab(l:a[0],a:a[1],b:a[2]))<1.5 && result.distance(Lab(l:r[0],a:r[1],b:r[2]))>2
        }) else{throw WorkError("Wanted colors no longer predict absolute Lab at the xicclu printer recipes.")}
        let input=Self.entered.map{Double($0)!/255}
        fileLab=try [(ProofIntent.perceptual,true),(.relative,true),(.relative,false)].map{intent,bpc in
            try FilePrint(space:CGColorSpace.sRGB,printer:icc,intent:intent,bpc:bpc).printed([input])[0]
        }
        guard workDE00(fileLab[0],fileLab[1])>1,workDE00(fileLab[1],fileLab[2])>1 else{
            throw WorkError("The test printer cannot distinguish rendering intent and black point compensation.")
        }
    }
}

func verifyWantedChart(in folder:URL)throws {
    func check(_ ok:Bool,_ detail:String)throws{if !ok{throw WorkError("Wanted chart verification: "+detail)}}
    let fm=FileManager.default
    try fm.createDirectory(at:folder,withIntermediateDirectories:true)
    let colors=WantedPrinterFixture.colors
    let rows=zip(colors,[[0.8,0.1,0.2],[0.7,0.5,0.1],[0.4,0.42,0.47]]).map{WantedChartRow(color:$0,rgb:$1,printable:$0.lab,difference:0)}
    let flags=["-i3p","-T45","-M6"],encoding=TargetEncoding(flags:flags)
    let plan=WantedChart.target(rows,encoding:encoding,profileSHA256:"abc")
    try check(plan.purpose == .verification && plan.description=="Wanted colors chart" && plan.patches.map(\.name)==["Crimson","Ochre","Slate"] && plan.patches.map(\.wanted)==colors.map(\.lab) && plan.patches.map(\.condition)==["M1",nil,nil]
              && plan.patches.allSatisfy{$0.role=="validation"} && plan.patches[0].rgb==encoding.delivered([0.8,0.1,0.2]) && plan.fitSHA256==nil,"the chart is a verification chart whose patches carry each color's name, values and condition")
    let plain=try JSONDecoder().decode(SupplementalTarget.self,from:Data(#"{"purpose":"verification","patches":[{"rgb":[0,0,0],"role":"validation"}]}"#.utf8))
    try check(plain.description=="Separate verification chart" && plain.patches[0].name==nil,"a verification chart made before wanted colors existed loads, and is named as it was")
    let chartFolder=folder.appendingPathComponent("Wanted colors chart 1"),count=plan.patches.count
    let preset=TargetPreset(fields:["dpi":"45"],menus:["instrument":0,"format":0],rulerSpan:0,manualSpan:0,calibration:nil,plannerTotal:count,validation:0,repeats:0,boundary:0)
    try TargetExport(printCondition:["printerModel":"Test printer"],preset:preset,total:count,capacity:count,pages:1,width:210,fullLength:297,finalLength:297,scanSpan:297,across:false,argyll:false,flags:flags,supplemental:plan).write(to:chartFolder)
    let printed=try SpotReference(wantedChart:chartFolder)
    guard let ti2=try fm.contentsOfDirectory(at:chartFolder,includingPropertiesForKeys:nil).first(where:{$0.pathExtension=="ti2"}),let table=try WorkTable.read(ti2).first,
          let id=table.fields.firstIndex(of:"SAMPLE_ID"),let place=table.fields.firstIndex(of:"SAMPLE_LOC"),let device=table.indices(rgbFields) else{throw WorkError("Wanted chart verification: the chart has a TI2")}
    // Derive expected patch positions from the TI2 independently of SpotReference
    let placed=Dictionary(uniqueKeysWithValues:table.rows.map{(Int($0[id])!-1,(place:$0[place],rgb:table.values($0,device)!.map{$0/100}))})
    try check(printed.wanted && !printed.wantedList && printed.name=="Wanted Colors · Wanted colors chart 1" && printed.key != SpotReference.wantedKey && SpotReference.wantedKey=="Wanted Colours" && SpotReference.wantedName=="Wanted Colors" && printed.condition==nil && printed.project==nil
              && Set(printed.patches.map(\.name))==["Crimson","Ochre","Slate"] && printed.patches.allSatisfy{patch in
                  guard let index=colors.firstIndex(where:{$0.name==patch.name}),let spot=placed[index] else{return false}
                  return patch.lab==colors[index].lab && patch.condition==colors[index].condition && patch.place==spot.place && encoding.key(spot.rgb)==encoding.key(rows[index].rgb)
              },"the printed chart is read back as wanted colors, each named, with its values, its condition and its place on the sheet: \(printed.patches.map{($0.name,$0.place ?? "")})")
    let owner=UUID()
    let link=SpotChartOwner(project:owner,occurrence:UUID(),title:"Paper")
    let linked=try SpotReference(wantedChart:chartFolder,owner:link)
    try check(linked.project==owner && linked.key != printed.key && printed.project==nil,"only an identified occurrence can receive a wanted chart check")
    try check((try? SpotReference(wantedChart:folder))==nil,"a folder that holds no chart of wanted colors is refused")
    let malformed=folder.appendingPathComponent("Damaged wanted chart")
    try fm.createDirectory(at:malformed,withIntermediateDirectories:true)
    let manifest=malformed.appendingPathComponent("target-purpose.json")
    try Data(#"{"purpose":"verification","patches":[{"role":"validation"}]}"#.utf8).write(to:manifest)
    do{_=try SpotReference(wantedChart:malformed);throw WorkError("An incomplete wanted chart opened.")}
    catch let e as WorkError where e.message.contains("patches[0].rgb") && e.message.contains(manifest.path) {}
    var state=SpotReadState();state.reference=printed;state.started(condition:"M1");_=state.apply(.ready)
    state.target=printed.patches.first{$0.name=="Ochre"};_=state.apply(.reading(xyz:[30,30,10],lab:Lab(l:61,a:20,b:60)))
    try check(state.display(requested:"M1").title==String(format:"Ochre differs by %.1f ΔE00",workDE00(Lab(l:60,a:20,b:60),Lab(l:61,a:20,b:60))) && state.summary.hasPrefix("1 color checked · ") && state.readings[0].reference==printed.key,"a patch of the chart is compared with the color wanted there, by name")
    let original=try Data(contentsOf:ti2)
    let rowsWithBounds=[["1","A1"],[String(count),"A2"],[String(Int.min),"A3"],["99999999999999999999999999","A4"],["0","A5"]]
    let ids="CTI2\nNUMBER_OF_FIELDS 2\nBEGIN_DATA_FORMAT\nSAMPLE_ID SAMPLE_LOC\nEND_DATA_FORMAT\nNUMBER_OF_SETS 5\nBEGIN_DATA\n"+rowsWithBounds.map{$0.joined(separator:" ")}.joined(separator:"\n")+"\nEND_DATA\n"
    let decoy=chartFolder.appendingPathComponent("other.ti2")
    try Data(ids.utf8).write(to:decoy)
    try check(try SpotReference(wantedChart:chartFolder).digest==printed.digest,"an unrelated TI2 beside the chart leaves its printed positions intact")
    try Data(ids.utf8).write(to:ti2)
    try check((try? SpotReference(wantedChart:chartFolder))==nil,"a replaced TI2 cannot supply locations for the saved wanted colors")
    try original.write(to:ti2)
    let legacy=folder.appendingPathComponent("Legacy wanted colors")
    try fm.createDirectory(at:legacy,withIntermediateDirectories:true)
    try fm.copyItem(at:chartFolder.appendingPathComponent("target-purpose.json"),to:legacy.appendingPathComponent("target-purpose.json"))
    try fm.moveItem(at:decoy,to:legacy.appendingPathComponent("legacy.ti2"))
    let safe=try SpotReference(wantedChart:legacy)
    try check(safe.patches.map(\.printedID)==["1",String(count)],"only representable one-based patch identifiers in the manifest resolve")
    try original.write(to:legacy.appendingPathComponent("another.ti2"))
    try check((try? SpotReference(wantedChart:legacy))==nil,"multiple candidate TI2s without a saved file list need a choice")
    let onChart=state.readings[0],listed=SpotReference(wanted:colors)
    state.reference=listed;state.target=listed.patches.first{$0.name=="Ochre"};_=state.apply(.reading(xyz:[30,30,10],lab:Lab(l:61,a:20,b:60)))
    let csv=try state.csv.split(separator:"\n").map{$0.split(separator:",",omittingEmptySubsequences:false)}
    guard let printedColumn=csv[0].firstIndex(of:"Printed patch ID"),let locationColumn=csv[0].firstIndex(of:"Chart location") else{throw WorkError("Missing printed identity columns.")}
    try check(csv[1][printedColumn]=="2" && csv[1][locationColumn]==placed[1]!.place && csv[2][printedColumn].isEmpty && csv[2][locationColumn].isEmpty,"only a printed wanted chart supplies its patch ID and location")
    state.renameWanted(colors[1],to:"Sand")
    try check(state.readings[0].patch?.name=="Ochre" && state.readings[0].sample=="Ochre","a reading of the printed chart keeps its patch's name Ochre after the list's Ochre is renamed: patch \(state.readings[0].patch?.name ?? "none"), sample \(state.readings[0].sample)")
    try check(state.readings[0].patch?.place != nil && state.readings[0].patch?.place==onChart.patch?.place,"a reading of the printed chart keeps its place on the sheet \(onChart.patch?.place ?? "none"): \(state.readings[0].patch?.place ?? "none")")
    try check(state.readings[0].group==onChart.group,"a reading of the printed chart stays in its sample, so the chart keeps its tick")
    try check(state.readings[0].reference==printed.key,"a reading of the printed chart is still against the chart")
    try check(state.readings[1].patch?.name=="Sand" && state.readings[1].sample=="Sand" && state.readings[1].reference==SpotReference.wantedKey,"the reading against the list is renamed Sand: patch \(state.readings[1].patch?.name ?? "none"), sample \(state.readings[1].sample), reference \(state.readings[1].reference ?? "none")")

    guard let bytes=CGColorSpace(name:CGColorSpace.sRGB)?.copyICCData() else{throw WorkError("Wanted chart verification: no RGB profile to look colors up in")}
    let profile=folder.appendingPathComponent("Reference RGB.icc");try (bytes as Data).write(to:profile)
    var list=WantedColors(defaults:wantedCheckDefaults());defer{discardWantedCheckDefaults()}
    for color in colors {try list.add(color)}
    let page=SpotReadPage(wanted:list)
    let window=NSWindow(contentRect:NSRect(x:0,y:0,width:960,height:680),styleMask:[.titled,.resizable],backing:.buffered,defer:false)
    window.isReleasedWhenClosed=false;window.contentView=page.view;window.layoutIfNeeded()
    defer{page.close();window.close()}
    func press(_ button:NSButton) {_=button.sendAction(button.action,to:button.target)}
    try check(page.menuCommands.map(\.title).contains("New Chart from Wanted Colors…") && !page.newChart.isEnabled && page.newChart.enclosingScrollView==nil,"the chart command is in the page's commands, and waits for the wanted colors to be chosen")
    page.referenceMenu.selectItem(withTitle:"Wanted Colors");press(page.referenceMenu)
    try check(page.state.reference?.wantedList==true && page.newChart.isEnabled && page.referenceMenu.itemTitles.contains("Wanted Colors Chart…"),"with the wanted colors chosen a chart of them can be made")
    var asked:(profile:URL,rows:[WantedChartRow])?
    var reopen:((URL)->Void)?
    page.layOutChart={profile,rows,saved in asked=(profile,rows);reopen=saved;saved(chartFolder)}
    page.chartOwners={_ in [link]}
    page.chartProfiles={[CatalogProfile(url:profile,name:"Reference RGB",source:.imported,origin:"Check",purpose:"Display / RGB reference",space:"RGB ",version:"2.1"),
                         CatalogProfile(url:profile,name:"Press",source:.imported,origin:"Check",purpose:"Printer output",space:"CMYK",version:"2.1")]}
    press(page.newChart)
    guard let form=page.chartForm,window.attachedSheet===form.sheet else{throw WorkError("Wanted chart verification: no sheet shows the colors through a profile")}
    func checkSheetGeometry()throws {
        form.sheet.layoutIfNeeded()
        try verifyHeaderClearance(form.profileMenu,in:form.sheet)
        let footer=form.done.convert(form.done.bounds,to:nil)
        try check(form.sheet.frame.height<=window.contentLayoutRect.height+1 && footer.minY>=8,
                  "the chart header, results and confirmation fit the parent window at \(form.sheet.frame.size)")
    }
    try checkSheetGeometry()
    try check(form.profileMenu.itemTitles==["No profile chosen","","Other Profile…"],"Printer profile lists no display RGB or CMYK printer profile, only one to choose from a file: \(form.profileMenu.itemTitles)")
    try check(form.profileMenu.indexOfSelectedItem==0 && form.rows.isEmpty && !form.done.isEnabled && form.done.title=="Lay Out Chart…"
              && form.done.enclosingScrollView==nil && form.problem.isHidden,"the sheet makes no chart until a profile is chosen: selected \(form.profileMenu.indexOfSelectedItem), \(form.rows.count) rows")
    form.offer(folder.appendingPathComponent("Missing.icc"))
    try check(form.loadingProfile && !form.activity.isHiddenOrHasHiddenAncestor,"choosing a profile shows activity while the lookup is running")
    func waitForChart(_ form:WantedChartForm)throws{
        let deadline=Date().addingTimeInterval(20)
        while (form.loadingProfile || form.loadingFile),Date()<deadline {RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
        if !form.acceptProfile.isHidden {
            try check(form.rows.isEmpty && !form.done.isEnabled && form.problem.stringValue.contains("tagged"),"unconfirmed RGB file reached the printer preview")
            press(form.acceptProfile)
            while form.loadingFile,Date()<deadline {RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
        }
        try check(!form.loadingProfile && !form.loadingFile,"the profile lookup finished before the deadline")
        try check(form.rows.isEmpty || (form.nearest.count==form.rows.count && form.fileGrid?.rows.count==form.rows.count),
                  "incomplete file predictions after lookup · "+form.problem.stringValue)
    }
    try waitForChart(form)
    try checkSheetGeometry()
    let retry=descendants(form.sheet.contentView!,WorkButton.self).first{$0.title=="Retry"}
    try check(form.rows.isEmpty && !form.done.isEnabled && form.activity.isHiddenOrHasHiddenAncestor && retry?.isHiddenOrHasHiddenAncestor==false && !form.problem.isHidden && !form.problem.stringValue.isEmpty,"a failed lookup replaces the activity indicator with an explanation and retry")
    form.offer(profile)
    let lookup=Date().addingTimeInterval(20)
    while form.loadingProfile,Date()<lookup {RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
    try check(!form.loadingProfile && !form.acceptProfile.isHidden && form.rows.isEmpty,"a display profile supplied printer recipes before it was confirmed")
    try waitForChart(form)
    try checkSheetGeometry()
    let shown=form.grid?.rows ?? []
    try check(form.rows.map(\.color)==colors && form.done.isEnabled && form.problem.isHidden && form.activity.isHiddenOrHasHiddenAncestor && shown.count==3 && shown[0][0]=="Crimson" && shown[0][1]=="40.0  60.0  30.0"
              && shown.allSatisfy{$0.count==WantedChartForm.columns.count} && zip(shown,form.rows).allSatisfy{$0[3]==String(format:"%.1f",$1.difference) && $1.difference==workDE00($1.color.lab,$1.printable)},
              "each color is listed with the values wanted, its absolute colorimetric prediction and the ΔE00 between them: \(shown)")
    let printer=WantedChartForm(colors:colors,profiles:[CatalogProfile(url:profile,name:"Reference RGB",source:.imported,origin:"Check",purpose:"Printer output",space:"RGB ",version:"2.1",digest:try WorkICC(profile).digest)]){_,_ in}
    try check(printer.profileMenu.itemTitles==["No profile chosen","Reference RGB","","Other Profile…"],"an RGB printer profile in Profiles is listed under Printer profile: \(printer.profileMenu.itemTitles)")
    try check(printer.profileMenu.indexOfSelectedItem==1,"the sheet opens with the RGB printer profile chosen: selected \(printer.profileMenu.indexOfSelectedItem)")
    try waitForChart(printer)
    let fixture=try WantedPrinterFixture(in:folder)
    let other=fixture.url
    let sibling=folder.appendingPathComponent("Printer").appendingPathComponent(folder.lastPathComponent)
    try fm.createDirectory(at:sibling,withIntermediateDirectories:true)
    let second=sibling.appendingPathComponent(profile.lastPathComponent)
    try Data(contentsOf:other).write(to:second)
    let manual=WantedChartForm(colors:colors,profiles:[]){_,_ in}
    manual.offer(profile);manual.offer(second);manual.offer(second)
    try waitForChart(manual)
    let files=manual.profileMenu.itemArray.filter{$0.representedObject is URL}
    try check(files.count==2 && Set(files.map(\.title)).count==2 && files.allSatisfy{$0.toolTip==($0.representedObject as? URL)?.path}
              && manual.profileMenu.toolTip==second.path && manual.rows==fixture.rows,"Other Profile must distinguish the same filename in two identically named folders and use the selected printer")
    manual.profileMenu.selectItem(at:0);press(manual.profileMenu)
    try check(manual.profileMenu.toolTip==nil && manual.rows.isEmpty && !manual.done.isEnabled,"clearing the profile left an earlier file or its recipes selected")
    let copies=try [profile,other].map{CatalogProfile(url:$0,name:"Press",source:.imported,origin:"Check",purpose:"Printer output",space:"RGB ",version:"2.1",digest:try WorkICC($0).digest)}
    var submitted:(URL,[WantedChartRow])?
    let duplicate=WantedChartForm(colors:colors,profiles:copies){submitted=($0,$1)}
    let offered=duplicate.profileMenu.itemArray.filter{$0.representedObject is CatalogProfile}
    try check(Set(offered.compactMap{($0.representedObject as? CatalogProfile)?.url})==Set([profile,other]) && Set(offered.map(\.title)).count==2,"both same-name profiles remain identifiable and selectable")
    var delayed:(()->Void)?
    let load=duplicate.loadProfile
    duplicate.loadProfile={colors,choice,deliver in
        if choice==profile {delayed={deliver(.success(printer.rows))}}
        else{load(colors,choice,deliver)}
    }
    duplicate.offer(profile);duplicate.offer(other);try waitForChart(duplicate)
    try check(delayed != nil && printer.rows != fixture.rows,"the two profiles must give different chart predictions")
    delayed?();try waitForChart(duplicate)
    func figures(_ lab:Lab)->String {String(format:"%.1f  %.1f  %.1f",lab.l,lab.a,lab.b)}
    try check(duplicate.profile==other && duplicate.rows==fixture.rows && duplicate.grid?.rows.map{$0[2]}==fixture.rows.map{figures($0.printable)},"a late profile response replaced the current chart")
    duplicate.colorMenu.selectItem(at:1);press(duplicate.colorMenu)
    for (field,value) in zip(duplicate.now,WantedPrinterFixture.entered) {field.stringValue=value}
    _=duplicate.now[2].sendAction(duplicate.now[2].action,to:duplicate.now[2].target)
    for index in fixture.fileLab.indices {
        if index==1 {duplicate.intentMenu.selectItem(at:1);press(duplicate.intentMenu)}
        if index==2 {duplicate.compensation.state = .off;press(duplicate.compensation)}
        try waitForChart(duplicate)
        let listed=duplicate.fileGrid?.rows ?? []
        try check(duplicate.spaceMenu.indexOfSelectedItem==0 && listed.count==colors.count && listed[1][5]==figures(fixture.fileLab[index]),"wrong sRGB prediction after changing intent or black point compensation at step \(index)")
    }
    press(duplicate.done)
    try check(submitted?.0==other && submitted?.1==fixture.rows,"layout received stale printer recipes")
    try check(printer.rows.count==3,"the colors are shown through the RGB printer profile it opens with: \(printer.rows.count) rows")
    try check(WantedChartForm.columns[2]=="Absolute colorimetric L* a* b*","the profile's result is headed Absolute colorimetric L* a* b*: \(WantedChartForm.columns)")
    let claims=descendants(form.sheet.contentView!,NSTextField.self).map(\.stringValue).filter{$0.contains("earest printable")}
    try check(claims.isEmpty,"no text in the sheet calls the profile's result the nearest printable color: \(claims)")
    form.sheet.layoutIfNeeded()
    try check([form.grid,form.fileGrid].allSatisfy{$0?.showsEveryColumn==true && $0?.table.effectiveStyle == .fullWidth},"both tables of the sheet show every column, ΔE00 included, without scrolling sideways: sheet \(form.sheet.frame.width)")
    func fileRows()->[[String]] {form.fileGrid?.rows ?? []}
    let icc=try WorkICC(profile)
    var through=try FilePrint(space:CGColorSpace.sRGB,printer:icc,intent:.perceptual,bpc:true)
    try check(form.spaceMenu.itemTitles==["sRGB","Adobe RGB (1998)","Display P3","ProPhoto RGB"] && form.intentMenu.itemTitles==["Perceptual","Relative colorimetric"] && form.compensation.state == .on && form.colorMenu.itemTitles==colors.map(\.name)
              && form.nearest.count==3 && fileRows().count==3 && fileRows().allSatisfy{$0.count==WantedChartForm.fileColumns.count && $0[4...6].allSatisfy(\.isEmpty)} && fileRows()[0][0]=="Crimson"
              && zip(fileRows(),zip(form.nearest,colors)).allSatisfy{$0[1]==$1.0.rgb.map{String(format:"%.1f",$0*255)}.joined(separator:"  ") && $0[2]==figures($1.0.printed) && $0[3]==String(format:"%.1f",workDE00($1.1.lab,$1.0.printed))}
              && form.nearest.map(\.printed)==(try through.printed(form.nearest.map(\.rgb))),"each color is listed with the file RGB found to print nearest it, what that prints as, and the ΔE00: \(fileRows())")
    form.colorMenu.selectItem(withTitle:"Ochre");press(form.colorMenu)
    let typedRGB=["200","150,5","50"]
    for (field,value) in zip(form.now,typedRGB) {field.stringValue=value}
    _=form.now[2].sendAction(form.now[2].action,to:form.now[2].target)
    let entered=[200/255.0,150.5/255,50/255.0],predicted=try through.printed([entered])[0]
    try check(form.held==["Ochre":entered] && fileRows()[1][4]=="200.0  150.5  50.0" && fileRows()[1][5]==figures(predicted) && fileRows()[1][6]==String(format:"%.1f",workDE00(colors[1].lab,predicted))
              && fileRows()[0][4].isEmpty && fileRows()[2][4].isEmpty,"a file value entered for one color is listed with its predicted print and ΔE00 from the color wanted: \(fileRows()[1])")
    form.intentMenu.selectItem(at:1);press(form.intentMenu);form.spaceMenu.selectItem(at:1);press(form.spaceMenu);form.compensation.state = .off;press(form.compensation)
    try check(form.loadingFile && !form.activity.isHiddenOrHasHiddenAncestor,"updating the predicted file values shows which calculation is in progress")
    through=try FilePrint(space:CGColorSpace.adobeRGB1998,printer:icc,intent:.relative,bpc:false)
    try waitForChart(form)
    let again=try through.printed([entered])[0]
    try check(form.now.map(\.stringValue)==typedRGB && form.held==["Ochre":entered],
              "changing print settings altered the typed RGB or parsed values · \(form.now.map(\.stringValue))")
    try check(fileRows()[1][5]==figures(again) && again != predicted && form.nearest.map(\.printed)==(try through.printed(form.nearest.map(\.rgb))),
              "expected \(figures(again)) with Adobe RGB, relative intent and BPC off, got \(fileRows()[1])")
    form.now[0].stringValue="256";_=form.now[0].sendAction(form.now[0].action,to:form.now[0].target)
    form.colorMenu.selectItem(at:2);press(form.colorMenu);form.colorMenu.selectItem(at:1);press(form.colorMenu)
    try check(form.held["Ochre"]==entered && form.now[0].stringValue=="256","invalid draft or last complete RGB was lost on switching colors")
    form.now[0].stringValue="201";_=form.now[0].sendAction(form.now[0].action,to:form.now[0].target)
    try check(form.held["Ochre"]?.first==201.0/255,"correcting the invalid channel did not update the comparison")
    for field in form.now {field.stringValue=""}
    _=form.now[0].sendAction(form.now[0].action,to:form.now[0].target)
    try check(form.held.isEmpty && fileRows()[1][4...6].allSatisfy(\.isEmpty),"clearing all three channels did not remove the comparison")
    press(form.done)
    let limit=Date().addingTimeInterval(5)
    while (window.attachedSheet != nil || page.chartForm != nil),Date()<limit {RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
    try check(asked?.profile==profile && asked?.rows==form.rows && page.chartForm==nil && window.attachedSheet==nil,"Lay Out Chart hands on the profile chosen and each color's printer RGB")
    try check(page.state.reference?.key==linked.key && page.state.reference?.wantedList==false && !page.newChart.isEnabled && !page.editWanted.isEnabled && page.referenceMenu.titleOfSelectedItem==printed.name
              && page.chartView.rows.count==3 && page.referenceNote.stringValue=="3 colors · Saves to “Paper”" && page.closest.title=="Assign Last Color Reading…" && page.saveCheck.title=="Save Check to Paper",
              "the chart just made is what the next readings are compared with, listed by color: \(page.referenceMenu.titleOfSelectedItem ?? "")")
    try check(page.state.reference?.project==owner,"the chart just made belongs to the project that holds it, so a check against it can be saved there")
    try check(page.saveCheck.toolTip=="Save this check to “Paper”.","Save to Project says it keeps the check with the project that holds the chart: \(page.saveCheck.toolTip ?? "")")
    let spoken=(page.chartView.accessibilityChildren() as? [NSAccessibilityElement] ?? []).compactMap{$0.accessibilityLabel()}
    try check(spoken.contains{$0.hasPrefix("Crimson, wanted L* 40.0, a* 60.0, b* 30.0, read as M1, patch ")},"each color of a chart is listed with its place on the sheet: \(spoken)")
    let shared=SpotChartOwner(project:UUID(),occurrence:UUID(),title:"Second paper")
    page.chartOwners={_ in [link,shared]}
    reopen?(chartFolder)
    guard let choice=page.choosing,window.attachedSheet===choice.alert.window,choice.sets.numberOfItems==2 else{throw WorkError("Wanted chart verification: a chart in two projects didn't ask which one receives checks")}
    try check(page.state.reference?.project==owner,"the chart changed projects before one was chosen")
    choice.sets.selectItem(at:1);window.endSheet(choice.alert.window,returnCode:.alertFirstButtonReturn)
    func wait(_ what:String,_ done:()->Bool)throws {
        let limit=Date().addingTimeInterval(8)
        while !done() {
            guard Date()<limit else{throw WorkError("Wanted chart verification: waited too long for "+what)}
            RunLoop.current.run(until:Date().addingTimeInterval(0.01))
        }
    }
    try wait("the chosen project"){page.choosing==nil && page.state.reference?.project != owner}
    try check(page.state.reference?.project==shared.project && page.referenceNote.stringValue=="3 colors · Saves to “Second paper”","choosing the second project selected \(page.referenceNote.stringValue)")
    var kept=[UUID?]()
    page.save={reference,_,_ in kept.append(reference.project);return "“Second paper”"}
    page.instrument=try scriptedSpotReader(in:folder)
    page.connect();try wait("the reader"){page.state.waiting == .ready}
    page.chartView.onPick?(page.state.reference!.patches[0])
    page.session?.read();try wait("a reading of the shared chart"){page.state.readings.count==1 && page.state.waiting == .ready}
    press(page.saveCheck)
    try check(kept==[shared.project],"a check of the shared chart went to \(kept) instead of the chosen project")
    page.endSession();try wait("the reader to close"){!page.isConnected}
    print("Verified a chart from wanted colors: patches that carry each color's name and values, the printed chart read back by color, and the sheet that shows the colors through a profile.")
}

func verifySpotRead()throws {
    let base=SpotReading(number:1,xyz:[85,90,70],lab:Lab(l:96,a:1,b:3),condition:"M1",sample:"Blank",group:"1")
    for modify:(inout SpotReading)->Void in [{$0.simulated=true},{$0.simulatedReference=true},{$0.used=false},
                                           {$0.basis="D65"},{$0.paperWhite="Reference"},{$0.relativeWhite=[1,1,1]}] {
        var reading=base;modify(&reading)
        let sample=SpotSample(group:"1",name:"Blank",patch:nil,readings:[reading])
        if (try? PaperWhiteEditor.measured(sample)) != nil {throw WorkError("An incompatible, excluded or simulated reading was accepted as paper white.")}
    }
    try verifySharedPatches()
    try verifySpotreadReader()
    try verifySpotReadState()
    try verifyWantedColors()
}
