import Foundation

private func captureCheck(_ result:@autoclosure ()throws->Bool,_ message:String)throws {
    guard try result() else{throw WorkError("Capture check failed · "+message)}
}

func verifyCaptureSafety(in folder:URL)throws {
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    try verifySimulatedOpenings()
    try verifyChartreadReader()
    try verifyScanProgress()
    try verifySpotreadReader()
    try verifySpotReadState()
    try verifyScanProvenance(in:folder)
    try verifyInstrumentRequests(in:folder)
    try verifySpotFiles(in:folder)
    try verifyChartCommands()
    try verifySpotPrompts()
    try verifySpotProvenance(in:folder)
    try verifySpotUpdates(in:folder)
    try verifyConsoleFragments(in:folder)
    try verifyScriptedReaders(in:folder)
    try verifyScriptedSpots(in:folder)
    _=try WantedPrinterFixture(in:folder)
    print("Verified scan identity, measurement conditions and reader safety.")
}

private func verifyScanProvenance(in folder:URL)throws {
    let target=folder.appendingPathComponent("Test target.ti2")
    let previous=folder.appendingPathComponent("Scan A.ti3")
    let fields="SAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B XYZ_X XYZ_Y XYZ_Z"
    func write(_ file:URL,_ header:String,spectrum:Bool=false)throws {
        let data=[header,"NUMBER_OF_FIELDS "+(spectrum ? "10":"8"),"BEGIN_DATA_FORMAT",fields+(spectrum ? " SPEC_380 SPEC_390":""),
                  "END_DATA_FORMAT","NUMBER_OF_SETS 1","BEGIN_DATA","1 \"A1\" 100 100 100 90 96 81"+(spectrum ? " 5 7":""),"END_DATA",""]
        try Data(data.joined(separator:"\n").utf8).write(to:file)
    }
    try write(target,"CTI2")
    let paper="CTI3\nDEVICE_CLASS OUTPUT\nCOLOR_REP RGB_XYZ\n"
    try write(previous,paper+"MEASUREMENT_CONDITION M1")
    let digest=try OpenWork.stream(previous).digest
    let measured=WorkFile(id:UUID(),path:"scan.ti3",digest:digest)
    let copy=WorkFile(id:UUID(),path:"copy.ti3",digest:digest)
    let job=PrintJobSnapshot(id:UUID(),printed:Date(),targetSHA256:try OpenWork.stream(target).digest,name:"Print A",condition:["paperName":"Coated"],pages:[],inspection:"")
    let receipt=AcquisitionAttempt(id:UUID(),date:Date(),targetSHA256:job.targetSHA256,printJobID:job.id,mode:"M1",priorReadingsSHA256:nil,
        rawSHA256:digest,outcome:.complete,observations:1,expected:1,spectralBands:0,exitStatus:0,message:"Saved",rawFile:measured.id,name:"Scan A")
    var saved=WorkRecord(name:"Scan")
    saved.files=[measured,copy];saved.acquisitionAttempts=[receipt];saved.printJobs=[job]
    try captureCheck(saved.acquisition(for:copy)==nil && saved.measurementMode(of:copy,table:nil)==nil,"a copy inherited another scan’s receipt")
    try captureCheck(saved.acquisition(for:measured)==receipt && WorkRecord.readingsTitle(copy,among:[saved])==copy.path,"the recorded occurrence did not survive a digest collision")
    var legacy=saved
    legacy.acquisitionAttempts?[0].rawFile=nil
    try captureCheck(legacy.acquisition(for:measured)==nil,"a legacy receipt guessed between two occurrences")
    legacy.files=[measured]
    try captureCheck(legacy.acquisition(for:measured)?.name=="Scan A" && legacy.acquisition(for:copy)==nil,"legacy matching escaped its own file set")
    let readings=try WorkTable.read(previous)[0]
    for owner:UUID? in [measured.id,nil] {
        var recorded=receipt,conflict=legacy
        recorded.rawFile=owner
        conflict.acquisitionAttempts=[recorded,recorded]
        try captureCheck(try conflict.resumeMode(for:measured,table:readings)=="M1","matching copies invalidated a receipt")
        for field in ["chart","print","mode","status","simulation","digest"] {
            let other=AcquisitionAttempt(id:receipt.id,date:receipt.date,targetSHA256:field=="chart" ? "different":job.targetSHA256,
                printJobID:field=="print" ? nil:job.id,mode:field=="mode" ? "M2":"M1",priorReadingsSHA256:nil,
                rawSHA256:field=="digest" ? "different":digest,outcome:field=="status" ? .partial:.complete,
                observations:1,expected:1,spectralBands:0,exitStatus:0,message:"Saved",rawFile:owner,simulated:field=="simulation" ? true:nil)
            for pair in [[recorded,other],[other,recorded]] {
                conflict.acquisitionAttempts=pair
                try captureCheck(conflict.acquisition(for:measured)==nil && conflict.measurementMode(of:measured,table:readings)==nil
                    && (try? conflict.resumeMode(for:measured,table:readings))==nil && (try? conflict.requireCompletedScan(measured,sha256:digest))==nil,
                    "conflicting "+field+" receipts fell back to the TI3")
            }
        }
    }

    let project=ProfileProject(id:UUID(),condition:["paperName":"Matte"])
    let source=ProjectFileSource(path:[.init(project:UUID(),title:"Original",item:"reading",name:"Imported",copied:Date())],print:job,mode:"M1")
    legacy.fileSources=ProjectFileSource.current(in:project,records:[legacy])
    try captureCheck(legacy.acquisition(for:measured)?.printJobID==job.id,"refreshing a local print hid the legacy scan receipt")
    legacy.fileSources=[measured.id.uuidString:source]
    try captureCheck(legacy.acquisition(for:measured)==nil,"a reused occurrence inherited an unrelated legacy receipt")
    var imported=WorkRecord(name:"Reuse")
    imported.fileSources=[copy.id.uuidString:source]
    var resumed=saved
    resumed.printJobs=nil;resumed.acquisitionAttempts?[0].priorFileID=copy.id
    for records in [[imported,resumed],[resumed,imported]] {
        let sources=ProjectFileSource.current(in:project,records:records)
        try captureCheck(sources[copy.id.uuidString]?.comparisonOnly==true && sources[measured.id.uuidString]?.comparisonOnly==true,"rereading cleared a prior print conflict")
    }
    func start(_ readings:URL?,mode:String="M1")throws->ChartAcquisition {
        try ChartAcquisition(target:target,readings:readings,mode:mode,job:nil,previous:nil,folder:folder.appendingPathComponent(UUID().uuidString))
    }
    for mismatch in ["INSTRUMENT_FILTER D65","ILLUMINANT D65","OBSERVER 1964_10","MEASUREMENT_CONDITION M2","MEASUREMENT_CONDITION M1\nINSTRUMENT_FILTER UVCUT"] {
        try write(previous,paper+mismatch)
        try captureCheck((try? start(previous))==nil,"resume accepted "+mismatch)
    }
    let incompatible=try WorkTable.read(previous)[0]
    try captureCheck(saved.measurementMode(of:measured,table:incompatible)==nil && (try? saved.resumeMode(for:measured,table:incompatible))==nil,
                     "a matching M1 receipt masked conflicting UV-cut metadata")
    let contradicted=try start(nil)
    try FileManager.default.copyItem(at:previous,to:contradicted.raw)
    try captureCheck(try contradicted.finish(status:0).outcome == .invalid,"a conflicting filter entered a completed scan")
    for mode in ["M1",ChartAcquisition.native] {
        let scan=try start(nil,mode:mode)
        try write(scan.raw,paper+"INSTRUMENT_FILTER D65")
        let table=try WorkTable.read(scan.raw)[0]
        try captureCheck((try? saved.resumeMode(for:measured,table:table))==nil,"an M1 receipt masked a D65 physical filter")
        try captureCheck(try scan.finish(status:0).outcome==(mode=="M1" ? .invalid:.complete),"an unclassified filter was relabeled or refused in native mode")
        try captureCheck(try WorkRecord(name:"Imported").resumeMode(for:copy,table:table)==ChartAcquisition.native,"a bare import was assigned a measurement condition")
    }
    let bands="SPECTRAL_BANDS 2\nSPECTRAL_START_NM 380\nSPECTRAL_END_NM 390"
    for malformed in ["SPECTRAL_BANDS 2",bands.replacingOccurrences(of:"380",with:"400"),bands.replacingOccurrences(of:"390",with:"395"),bands.replacingOccurrences(of:"BANDS 2",with:"BANDS 3")] {
        let scan=try start(nil)
        try write(scan.raw,paper+malformed,spectrum:true)
        try captureCheck(try scan.finish(status:0).outcome == .invalid,"invalid spectral grid entered a scan")
        try captureCheck((try? start(scan.raw))==nil,"invalid spectral grid reached chartread -r")
    }
    try write(previous,paper+"ILLUMINANT D50\nOBSERVER 1931_2\n"+bands,spectrum:true)
    let retried=try start(previous)
    try captureCheck(retried.arguments.contains("-r"),"compatible spectral set failed to resume")
    let failure="Setting requested filter not supported by instrument"
    try Data((failure+"\n").utf8).write(to:retried.log)
    let failed=try retried.finish(status:0)
    try captureCheck(failed.outcome == .interrupted && failed.message.contains(failure),"chartread’s zero-exit refusal disappeared")
    try captureCheck(try Data(contentsOf:previous)==Data(contentsOf:retried.raw),"a failed resume changed its input")
    for reason in ["Calibration aborted","The operator requested to abort"] {
        let aborted=try start(previous)
        try Data((reason+"\n").utf8).write(to:aborted.log)
        try captureCheck(try aborted.finish(status:0).outcome == .interrupted,"a real abort was treated as a successful pause")
    }
    let partial=folder.appendingPathComponent("Reader identity.ti3")
    let meter="TARGET_INSTRUMENT \"X-Rite i1 Pro 2\"\nDEVCALSTD XRGA"
    try write(partial,paper+meter)
    func continued(_ device:String)throws->ChartAcquisition {
        try ChartAcquisition(target:target,readings:partial,mode:ChartAcquisition.native,job:nil,previous:nil,
                             folder:folder.appendingPathComponent(UUID().uuidString),device:device)
    }
    try captureCheck((try? continued("X-Rite ColorMunki"))==nil,"a different instrument reached chartread -r")
    for (header,expected) in [
        ("TARGET_INSTRUMENT \"i1Pro 2\"\nDEVCALSTD XRGA",AcquisitionAttempt.Outcome.complete),
        ("TARGET_INSTRUMENT \"X-Rite ColorMunki\"\nDEVCALSTD XRGA",.invalid),
        ("TARGET_INSTRUMENT \"X-Rite i1 Pro 2\"\nDEVCALSTD GMDI",.invalid),
        (meter+"\n"+bands,.invalid),(meter+"\nILLUMINANT D65",.invalid),
        ("DEVCALSTD XRGA",.complete),("TARGET_INSTRUMENT \"i1Pro 2\"",.complete)
    ] {
        let scan=try continued("i1Pro 2")
        try write(scan.raw,paper+header,spectrum:header.contains("SPECTRAL_BANDS"))
        let result=try scan.finish(status:0)
        try captureCheck(result.outcome==expected,"resumed scan accepted conflicting evidence or lost an alias · "+header)
        if expected == .complete {
            let unknown = !header.contains("TARGET_INSTRUMENT") || !header.contains("DEVCALSTD")
            try captureCheck(result.message.contains("unverified")==unknown,"missing instrument evidence was presented as verified")
        }
    }
    try write(partial,paper+meter+"\n"+bands,spectrum:true)
    for shift in ["380.0001","380.1"] {
        let scan=try continued("X-Rite i1 Pro 2")
        try write(scan.raw,paper+meter+"\n"+bands.replacingOccurrences(of:"380",with:shift),spectrum:true)
        try captureCheck(try scan.finish(status:0).outcome==(shift=="380.1" ? .invalid:.complete),"resume wavelength tolerance disagrees with chartread")
    }
    let alias=folder.appendingPathComponent("Reference alias.ti3")
    try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:previous)
    let linked=try start(alias)
    let original=try Data(contentsOf:previous)
    try Data("Changed only the staging copy".utf8).write(to:linked.raw)
    try captureCheck(try Data(contentsOf:previous)==original,"resuming through a link overwrote the original")
    let stopped=try start(previous),cancelled=try stopped.finish(status:15,cancelled:true)
    try captureCheck(cancelled.outcome == .unchanged,"an intentional cancellation was relabeled as a resume error")
    let refused=try start(previous)
    try Data("Unable to start chartread: fixture\n".utf8).write(to:refused.log)
    let interrupted=try refused.finish(status:-1)
    try captureCheck(interrupted.outcome == .interrupted && interrupted.message.contains("Unable to start"),"launch failure lost its reason")
    guard var source=imported.fileSources else{throw WorkError("Missing measurement source")}
    source[copy.id.uuidString]?.comparisonOnly=true;resumed.fileSources=source
    try captureCheck((try? resumed.requireResumable(measured))==nil,"a prior comparison-only file escaped the resume guard")
    let sourceTable=try WorkTable.read(previous)[0]
    try captureCheck(try imported.resumeMode(for:copy,table:sourceTable)=="M1","a transferred condition was ignored")
    try captureCheck((try? ChartAcquisition(target:target,readings:previous,mode:"M1",job:nil,previous:nil,folder:folder.appendingPathComponent("conflict"),priorMode:"M2"))==nil,"a copied M2 receipt allowed a new M1 setting")
    for device in ["i1 Pro 2","ColorMunki Photo","DTP51","DTP41","Unclassified reader"] {
        let native=try ChartAcquisition(target:target,readings:nil,mode:ChartAcquisition.native,job:nil,previous:nil,folder:folder.appendingPathComponent(device),device:device)
        try captureCheck(native.arguments==["-v","session"],"a fixed reader received a filter setter")
        try captureCheck((try? ChartAcquisition(target:target,readings:nil,mode:"M0",job:nil,previous:nil,folder:folder.appendingPathComponent("Unsupported"),device:device))==nil,"a fixed reader accepted -Fn")
    }
    let selectable=try ChartAcquisition(target:target,readings:nil,mode:"M1",job:nil,previous:nil,folder:folder.appendingPathComponent("Selectable"),device:"i1 Pro 3")
    try captureCheck(selectable.arguments==["-v","-F5","session"],"a configurable reader lost M1")
    let chart=WorkFile(id:UUID(),path:"Test target.ti2"),verification=WorkFile(id:UUID(),path:"Verification.ti3",verificationOnly:true)
    let reference=try start(previous)
    try write(reference.raw,paper+"MEASUREMENT_CONDITION M1")
    var work=OpenWork(record:WorkRecord(name:"Verification",files:[chart,verification]),urls:[chart.id:target,verification.id:previous])
    let measuredAgain=try work.retain(reference.finish(status:0),acquisition:reference,target:chart,prior:verification)
    try captureCheck(measuredAgain.verificationOnly==true && work.record.files.last?.verificationOnly==true,"a resumed verification scan could enter training")
    let evidence=WorkFile(id:UUID(),path:"Comparison.ti3",comparisonEvidence:true)
    try captureCheck((try? work.record.requireResumable(evidence))==nil,"a comparison package could enter a new scan")
    let old=WorkRecord(name:"Legacy",files:[measured,WorkFile(id:UUID(),path:"Drift comparison.json",dependencies:[measured.id])])
    try captureCheck((try? old.requireResumable(measured))==nil,"a legacy drift receipt lost its restriction")
}

private func verifyInstrumentRequests(in folder:URL)throws {
    let active=InstrumentDiscovery.sessionLabel(model:"i1 Pro 3",simulated:false)
    let simulated=InstrumentDiscovery.sessionLabel(model:"Practice",simulated:true)
    let empty=InstrumentDiscovery.portMessages(ports:[],selected:nil,cached:false,failure:nil)
    let offline=InstrumentDiscovery.portMessages(ports:["Port 1"],selected:"Port 2",cached:true,failure:nil)
    let failure=InstrumentDiscovery.portMessages(ports:[],selected:nil,cached:false,failure:"Reader unavailable")
    try captureCheck(active=="i1 Pro 3" && simulated=="Simulated Practice" && empty.guidance.contains("No ports") &&
                     offline.guidance.contains("current session") && offline.guidance.contains("Port 2") &&
                     offline.idle=="Unavailable · Port 2" && failure.guidance=="Reader unavailable" && failure.idle.contains("failed"),
                     "active and simulated readers or port discovery messages collided")
    let serial="/dev/cu.Bluetooth-Incoming-Port",reader="usb:/bus0/dev1/ (X-Rite i1 Pro 3)"
    let help=InstrumentPort.Help(executable:folder.appendingPathComponent("unused"),
                                 text:" -c listno\n 1 = '\(serial)'\n 2 = '\(reader)'\n")
    let alone=InstrumentDiscovery.portMessages(ports:[serial],selected:nil,cached:false,failure:nil)
    let mixed=InstrumentDiscovery.portMessages(ports:help.ports,selected:nil,cached:false,failure:nil)
    let explicit=InstrumentDiscovery.portMessages(ports:help.ports,selected:serial,cached:false,failure:nil)
    let chosen=InstrumentDiscovery.portMessages(ports:help.ports,selected:reader,cached:false,failure:nil)
    let firstPort=try help.resolvedPort(nil),readerPort=try help.resolvedPort(reader)
    try captureCheck(alone.idle=="No instrument identified" && alone.guidance.contains("serial port") &&
                     mixed.idle.contains("choose a port") && mixed.guidance.contains(reader) &&
                     explicit.idle.contains("unconfirmed") && explicit.idle.contains(serial) &&
                     chosen.idle=="Detected · idle · "+reader && firstPort.number==1 && readerPort.number==2,
                     "an unconfirmed serial endpoint was counted as a reader or changed ArgyllCMS port selection")
    let baseline=folder.appendingPathComponent("Reference spectrum.sp"),extensionPath=folder.appendingPathComponent("Alias.sp")
    let fixture=Data("SPECT\nNUMBER_OF_FIELDS 2\nBEGIN_DATA_FORMAT\nSPEC_400 SPEC_700\nEND_DATA_FORMAT\nNUMBER_OF_SETS 1\nBEGIN_DATA\n0.25 0.50\nEND_DATA\n".utf8)
    try fixture.write(to:baseline)
    try FileManager.default.createSymbolicLink(at:extensionPath,withDestinationURL:baseline)
    for path in [baseline.path,extensionPath.path] {
        let options=SpotOptions(values:["-R":baseline.path,"log":path])
        try captureCheck((try? options.validateInputs())==nil,"a log could overwrite a spectrum")
    }
    try captureCheck(try Data(contentsOf:baseline)==fixture,"opening options modified an input")
    let context=SpotOptions.Context(port:"i1 Pro 3")
    for (key,value) in [("-D","verbose"),("-D","/tmp/log"),("-D","2words"),("-c","41"),("-c","0"),("rate","4.99"),("rate","NaN"),("rate","150.01")] {
        var options=SpotOptions(values:[key:value])
        if key=="rate" {options.values["mode"]="Emission"}
        try captureCheck((try? options.command(condition:"M1",context:context))==nil,"invalid \(key) value became a command")
    }
    for (device,spectral) in [("i1 Pro 2",true),("ColorMunki Photo",true),("DTP51",false),("SwatchMate Cube",false)] {
        let deviceContext=SpotOptions.Context(port:device)
        let args=try SpotOptions().command(condition:ChartAcquisition.native,context:deviceContext)
        try captureCheck(args.contains("-s")==spectral && !args.contains(where:{$0.hasPrefix("-F")}),"unsupported options for "+device)
        try captureCheck((try? SpotOptions().command(condition:"M1",context:deviceContext))==nil,"forced a filter on "+device)
        if !spectral {
            let light=SpotOptions(values:["-i":"D65"])
            try captureCheck((try? light.command(condition:ChartAcquisition.native,context:deviceContext))==nil,"a colorimeter was asked for a spectral illuminant")
        }
    }
    try captureCheck(try SpotOptions().command(condition:"M1",context:context)==["-v","-s","-F5"],"a capable connection lost its spectrum or M mode")
    for rate in ["5","150"] {
        let args=try SpotOptions(values:["mode":"Emission","rate":rate,"-D":"0","-c":"40"]).command(condition:"M1",context:context)
        try captureCheck(args.suffix(4)==["-Y","R:"+rate,"-D","0"] && !args.contains("-F5"),"valid limits rejected")
    }
    for mode in ["Reflection","Ambient","Ambient flash"] {
        for report in ["Show","Hide"] {
            let options=SpotOptions(values:["mode":mode,"-T":report])
            let args=try options.command(condition:ChartAcquisition.native,context:context)
            try captureCheck(options.rendering==(report=="Show") && args.contains("-T")==((report=="Show") != (mode != "Reflection")),"temperature report inverted in "+mode)
        }
    }
    for (space,flag) in [("Lab",""),("Yxy","-x"),("LCh","-h"),("Yuv","-u")] {
        let args=try SpotOptions(values:["coordinates":space]).command(condition:"M1",context:context)
        try captureCheck(args.filter{["-x","-h","-u"].contains($0)}==(flag.isEmpty ? []:[flag]),"multiple coordinate switches could reach the reader")
    }
    let removed=SpotOptions(values:["service":"List serial display modes"])
    try captureCheck((try? removed.command(condition:"M1",context:context))==nil,"a usage-only option reached a live measurement")
    for model in SimulatedInstrument.all {
        let known=InstrumentCapabilities(device:model.name)
        try captureCheck(Set(known.conditions)==Set(model.conditions) && known.spectral==model.spectral,"mock capabilities drifted from the driver for "+model.name)
        for baseline in ChartAcquisition.modes.map(\.0) {
            let manual=known.conditions.last!
            let accepted=known.spotCondition(baseline,manual:manual,polarised:nil)
            try captureCheck(accepted==(known.conditions.contains(baseline) ? baseline:manual),"an unavailable baseline replaced a supported manual choice on "+model.name)
            let fallback=known.spotCondition(baseline,manual:"M3",polarised:false)
            try captureCheck(known.conditions.contains(fallback) && fallback != "M3","a nonpolarizing device accepted M3 on "+model.name)
        }
    }
}

private func verifyScriptedSpots(in folder:URL)throws {
    guard let model=SimulatedInstrument.all.first(where:{$0.id=="i1pro3"}) else{throw WorkError("The scripted spot reader is missing.")}
    let context=SpotOptions.Context(simulation:model)
    let previous=folder.appendingPathComponent("Earlier reading.sp")
    var resume=SpotReadState()
    for run in 0..<3 {
        let log=folder.appendingPathComponent("Connection \(run).txt")
        let spectrum=folder.appendingPathComponent("Reading \(run).sp")
        var settings=["log":log.path]
        if run==1 {settings["oneSpectrum"]=spectrum.path;settings["-N"]="On"}
        if run==2 {settings["-O"]="On"}
        let options=SpotOptions(values:settings)
        var result:(state:SpotReadState,code:Int32,issue:String?)?,stream=""
        let active=try SpotReadSession(state:resume,condition:"M1",simulating:model,options:options,context:context){result=($0,$1,$2)}
        active.onOutput={stream+=$0}
        defer{active.stop()}
        if run != 1 {
            try waitForCapture("spot calibration"){if case .calibrate=active.state.waiting{return true};return false}
            active.read()
        }
        if run != 2 {
            try waitForCapture("spot ready"){active.state.waiting == .ready}
            active.read()
            try waitForCapture("spot result"){active.state.readings.count==run+1}
        }
        if run==0 {
            try waitForCapture("armed spot"){active.state.waiting == .ready}
            active.send("s")
            try captureCheck(active.state.waiting == .working,"the reader accepted a command before the filename prompt")
            try waitForCapture("spectrum filename"){active.state.waitingForSpectrumFile}
            try Data("Earlier reading".utf8).write(to:previous)
            try captureCheck((try? active.saveSpectrum(to:previous))==nil && (try? active.saveSpectrum(to:log))==nil,"interactive spectrum could replace an existing input or the active log")
            try active.saveSpectrum(to:spectrum)
            try captureCheck(active.state.waiting == .working,"the reader still accepted a filename after saving")
            try waitForCapture("interactive spectrum"){active.state.waiting == .ready}
            try captureCheck(try String(contentsOf:previous,encoding:.utf8)=="Earlier reading","interactive output replaced the previous file")
            active.send("s")
            try waitForCapture("cancel spectrum"){active.state.waitingForSpectrumFile}
            active.send("\r")
            active.quit()
        }
        try waitForCapture("spot completion"){result != nil}
        let closed=result!
        try captureCheck(closed.issue==nil && closed.code==0 && closed.state.calibrated==(run != 1) && closed.state.readings.count==min(2,run+1),"spot completion \(run) failed: "+(closed.issue ?? stream))
        let lines=try String(contentsOf:log,encoding:.utf8).split(separator:"\n")
        try captureCheck(lines.count==(run==2 ? 1:2) && lines.first?.hasPrefix("Reading\tX")==true,"text log replaced with spectral data")
        if run != 2 {
            try SpotOptions.validateFile(spectrum,key:"-R")
            try captureCheck(stream.contains("Result is XYZ") && closed.state.last?.simulated==true,"final spot output missing")
        }
        try captureCheck((try? options.command(condition:"M1",context:context))==nil,"reconnect could truncate the saved log")
        resume=closed.state
    }
}

private func verifySpotFiles(in folder:URL)throws {
    let fm=FileManager.default
    let output=folder.appendingPathComponent("Spot Exports"),privateFolder=folder.appendingPathComponent("Staging")
    for dir in [output,privateFolder] {try fm.createDirectory(at:dir,withIntermediateDirectories:false)}
    let log=output.appendingPathComponent("once.tsv"),spectrum=output.appendingPathComponent("once.sp")
    let model=SpotOptions.Context(port:"i1 Pro 3")
    for writeLog in [false,true] {
        for writeSpectrum in [false,true] {
            var options=SpotOptions(values:["-O":"On"])
            if writeLog {options.values["log"]=log.path}
            if writeSpectrum {options.values["oneSpectrum"]=spectrum.path}
            let args=try options.command(condition:"M1",context:model)
            let expected=["-O"]+(writeSpectrum ? ["reading.sp"]:[])+["-v","-s","-F5"]+(writeLog ? ["readings.tsv"]:[])
            try captureCheck(args==expected,"optional spectrum name consumed a log")
        }
    }
    let meter=SpotOptions.Context(port:"i1 Display Pro")
    let raw=output.appendingPathComponent("Device curves.cmf"),pair=output.appendingPathComponent("xyzDevice curves.cmf")
    let export=SpotOptions(values:["sensitivity":raw.path])
    try captureCheck(try export.command(condition:ChartAcquisition.native,context:meter)==["-v","-Y","S:sensitivity.cmf"],"sensitivity output gave Argyll an absolute path")
    let curves=Data("CMF\nNUMBER_OF_FIELDS 2\nBEGIN_DATA_FORMAT\nSPEC_400 SPEC_700\nEND_DATA_FORMAT\nNUMBER_OF_SETS 3\nBEGIN_DATA\n0.1 0.9\n0.6 0.4\n0.8 0.2\nEND_DATA\n".utf8)
    for name in ["sensitivity.cmf","xyzsensitivity.cmf"] {try curves.write(to:privateFolder.appendingPathComponent(name))}
    let plan=try SpotOutputs(export.values)
    let protected=Data("Other output".utf8)
    try protected.write(to:pair)
    try captureCheck((try? export.validateInputs())==nil,"a companion file could be overwritten")
    try captureCheck((try? plan.publish(from:privateFolder))==nil && !fm.fileExists(atPath:raw.path),"failed companion publication left half a pair")
    try captureCheck(try Data(contentsOf:pair)==protected,"the companion destination changed during a failed publication")
    try fm.removeItem(at:pair)
    try plan.publish(from:privateFolder)
    try captureCheck(try Data(contentsOf:raw)==curves && Data(contentsOf:pair)==curves,"validated sensitivity exports were not saved together")
    let linkedFolder=folder.appendingPathComponent("Other name")
    try fm.createSymbolicLink(at:linkedFolder,withDestinationURL:output)
    let other=linkedFolder.appendingPathComponent(log.lastPathComponent)
    try captureCheck((try? SpotOutputs(["log":log.path,"tile":other.path]))==nil,"two outputs can name one file through a link")
    try captureCheck((try? SpotOutputs(["log":log.path],interactive:other))==nil,"interactive export can use a reserved log name")
    let settings=SpotOptions(values:["log":log.path])
    let staged=try SpotOutputs(settings.values)
    try protected.write(to:log)
    try Data("new".utf8).write(to:privateFolder.appendingPathComponent("readings.tsv"))
    try captureCheck((try? staged.publish(from:privateFolder))==nil && (try? settings.validateInputs())==nil,"reconnect could replace an existing log")
    try captureCheck(try Data(contentsOf:log)==protected,"a late destination collision destroyed a log")
    for (label,target) in [("linked",log),("dangling",spectrum)] {
        let alias=output.appendingPathComponent(label+".tsv")
        let pending=try SpotOutputs(["log":alias.path])
        try fm.createSymbolicLink(at:alias,withDestinationURL:target)
        try captureCheck((try? pending.publish(from:privateFolder))==nil && (try? SpotOutputs(["log":alias.path]))==nil,
                         "a "+label+" destination allowed an export")
        try captureCheck(try Data(contentsOf:log)==protected && !fm.fileExists(atPath:spectrum.path),
                         "a new symlink redirected a pending log")
    }
    let unused=output.appendingPathComponent("failed.tsv")
    let failed=try? SpotReadSession(state:SpotReadState(),condition:"M1",executable:folder.appendingPathComponent("missing"),options:SpotOptions(values:["log":unused.path]),context:model){_,_,_ in}
    try captureCheck(failed==nil && !fm.fileExists(atPath:unused.path),"a failed launch created a log")
}

private func verifyChartCommands()throws {
    let question="Hit Return to use it anyway, any other key to retry, Esc or 'q' to give up:"
    let menu="Trigger instrument switch to start reading."
    let warning="There is at least one patch with an very unexpected response! (DeltaE 23.400000)\n"+question
    let one="Ready to read strip pass A\n"+menu+"\n"+warning+"\nReady to read strip pass A (!! ALL ROWS READ !!)\n"+menu
    let partial="Ready to read strip pass B (This row has been read)\n"+menu+"\nDone ? - At least one unread patch (2, A2), Are you sure [y/n]: "
    let patch="Ready to read patch '1' at 'A1'\n    Instrument switch,   <return> or <space> to read:\n Patch read OK\nReady to read patch '2' at 'A2'\n    <return> or <space> to read:"
    for text in [one,partial,patch] {
        for split in 0...text.count {
            var parser=ChartreadReader()
            let events=parser.feed(String(text.prefix(split)))+parser.feed(String(text.dropFirst(split)))
            var progress=ScanProgress(rows:["A"],patches:["A":2],policy:ScanRetryPolicy())
            var keys=[UInt8]()
            for event in events {
                keys+=progress.apply(event)
                if case .problem=event {keys+=progress.useAnyway()}
            }
            if text==one {
                try captureCheck(keys==[13] && progress.allRead && progress.marks["A"] == .kept && progress.problem==nil && progress.pause == .save && progress.finish()==[100],"accepted final strip failed to save at split \(split)")
            }else if text==partial {
                try captureCheck(events==[.ready(strip:"B",allRead:false,again:true),.awaiting,.confirmUnread(location:"A2")] && progress.display.hint.contains("A2") && progress.answerUnread(false)==[110],"repeat/partial answer lost at split \(split)")
            }else{
                try captureCheck(progress.atPatchMenu && progress.pause == .save && progress.holdsReadings && progress.finish()==[100] && progress.apply(.confirmUnread(location:"A2"))==[121],"patch handoff failed at split \(split)")
            }
        }
    }
    var scan=ScanProgress(rows:["A","B"],patches:["A":2,"B":2],priorCounts:["A":1,"B":2],policy:ScanRetryPolicy())
    _=scan.apply(.ready(strip:"B",allRead:true))
    try captureCheck(!scan.allRead && scan.unfinished && scan.patchesRead==3 && scan.move(.nextUnread).isEmpty,"a partial strip was treated as complete")
    var parser=ChartreadReader()
    let response=parser.feed(menu).flatMap{scan.apply($0)}
    try captureCheck(response==[102] && scan.focus=="A","Next Unread could skip the partly measured strip on a switch-only reader")
    _=scan.apply(.ready(strip:"A",allRead:true));_=scan.apply(.awaiting)
    _=scan.apply(.problem(.wrongStrip(read:"B",wanted:"A"),useAnyway:true));_=scan.useAnyway()
    _=scan.apply(.problem(.unexpected(deltaE:23.4),useAnyway:true))
    try captureCheck(scan.waiting == .key && !scan.allRead && scan.marks["A"] == .failed,"second warning inherited permission to keep")
    _=scan.useAnyway();_=scan.apply(.ready(strip:"A",allRead:true));_=scan.apply(.awaiting)
    try captureCheck(scan.allRead && scan.patchesRead==4 && scan.problem==nil && scan.marks["A"] == .kept && scan.finish()==[100],"accepted final strip was not retained")
    var unknown=ScanProgress(rows:[],patches:[:],policy:ScanRetryPolicy())
    _=unknown.apply(.unknownPrompt("hit return to continue, Esc or 'q' to give up"))
    try captureCheck(unknown.pause == .manual && unknown.finish().isEmpty,"an XY table could be stopped automatically")
}

private func waitForCapture(_ prompt:String,until ready:()->Bool)throws {
    let deadline=Date().addingTimeInterval(8)
    while !ready() {
        guard Date()<deadline else{throw WorkError("No simulated response to "+prompt)}
        RunLoop.current.run(until:Date().addingTimeInterval(0.01))
    }
}

private func verifyScriptedReaders(in folder:URL)throws {
    let target=try scanFixtureChart(in:folder.appendingPathComponent("Scripted target"))
    for patchFirst in [false,true] {
        let fixture=try scanFixtureChart(in:folder.appendingPathComponent("Numbered \(patchFirst)"),numberFirst:true,patchFirst:patchFirst)
        _=try ChartAcquisition(target:fixture,readings:nil,mode:ChartAcquisition.native,job:nil,previous:nil,folder:fixture.deletingLastPathComponent().appendingPathComponent("Launch"))
    }
    let old=folder.appendingPathComponent("Ambiguous.ti2"),blocked=folder.appendingPathComponent("Blocked")
    let ambiguous=try String(contentsOf:target,encoding:.utf8).replacingOccurrences(of:"\"A1\"",with:"\"CF\"")
    try Data(ambiguous.utf8).write(to:old)
    try captureCheck((try? ChartAcquisition(target:old,readings:nil,mode:ChartAcquisition.native,job:nil,previous:nil,folder:blocked))==nil && !FileManager.default.fileExists(atPath:blocked.path),"an unreadable randomized label entered the scan folder")
    guard let model=SimulatedInstrument.all.first(where:{$0.id=="spectrolino"}) else{throw WorkError("The scripted patch reader is missing.")}
    let input=try ChartAcquisition(target:target,readings:nil,mode:"M0",job:nil,previous:nil,folder:folder.appendingPathComponent("Patch reader"),simulating:model)
    let chart=ScanChart(input.target,pageCount:0)
    let progress=ScanProgress(rows:chart.rows.map(\.name),patches:Dictionary(uniqueKeysWithValues:chart.rows.map{($0.name,$0.patches)}),starts:chart.starts,policy:ScanRetryPolicy())
    var done:Result<AcquisitionAttempt,Error>?
    let session=try ScanSession(acquisition:input,progress:progress){done=$0}
    defer{session.stop()}
    try waitForCapture("patch reader calibration"){session.progress.answersKey}
    for code:UInt16 in [0,36,48,53,125,126] {
        try captureCheck(!session.shortcut(code) && session.progress.answersKey,"unrelated key advanced calibration")
    }
    try captureCheck(session.shortcut(49),"Space did not answer calibration")
    try waitForCapture("patch A1"){session.progress.atPatchMenu}
    session.anyKey()
    try waitForCapture("patch A2"){session.progress.atPatchMenu && session.progress.holdsReadings}
    try captureCheck(session.progress.patchesRead==1 && session.progress.pause == .save,"handoff would discard a fresh patch")
    session.finish()
    try waitForCapture("saving one fresh patch"){done != nil}
    let attempt=try done!.get()
    let reopened=try ChartAcquisition(target:target,readings:input.raw,mode:"M0",job:nil,previous:attempt,folder:folder.appendingPathComponent("Resume patch reader"),simulating:model)
    let prior=try WorkTable.read(reopened.raw).first
    try captureCheck(attempt.outcome == .partial && attempt.observations==1 && prior?.rows.first?[1]=="A1" && reopened.arguments.contains("-r"),"the saved first patch could not be resumed")
    var paused:Result<AcquisitionAttempt,Error>?
    let resumed=try ScanSession(acquisition:reopened,progress:progress){paused=$0}
    defer{resumed.stop()}
    try waitForCapture("resume patch calibration"){resumed.progress.answersKey}
    resumed.anyKey()
    try waitForCapture("resumed patch menu"){resumed.progress.atPatchMenu}
    resumed.finish()
    try waitForCapture("pausing without a new patch"){paused != nil}
    let unchanged=try paused!.get()
    try captureCheck(unchanged.outcome == .unchanged && unchanged.rawSHA256==attempt.rawSHA256,"the patch menu’s abort instruction was mistaken for a failed save")
    enum Stop:String {case handoff,forced,interrupted,resumed}
    for reason in [Stop.handoff,.forced,.interrupted,.resumed] {
        let continuing=reason == .resumed
        let scan=try ChartAcquisition(target:target,readings:continuing ? input.raw:nil,mode:"M0",job:nil,previous:continuing ? attempt:nil,
                                      folder:folder.appendingPathComponent("Calibration "+reason.rawValue),simulating:model)
        var finished:Result<AcquisitionAttempt,Error>?
        let reader=try ScanSession(acquisition:scan,progress:progress){finished=$0}
        defer{reader.stop()}
        try waitForCapture("calibration before "+reason.rawValue){reader.progress.answersKey}
        switch reason {
        case .handoff,.resumed:reader.stop(forEmptyHandoff:true)
        case .forced:reader.stop()
        case .interrupted:reader.task.terminate()
        }
        try waitForCapture("stopped reader · "+reason.rawValue){finished != nil}
        let result=try finished!.get()
        try captureCheck(reader.pausedBeforeReading(result)==(reason == .handoff),"incorrect handoff after "+reason.rawValue)
    }
    for device in ["DTP51","i1 Pro 3"] {
        let scan=try ChartAcquisition(target:target,readings:nil,mode:ChartAcquisition.native,job:nil,previous:nil,folder:folder.appendingPathComponent("Direction "+device),device:device)
        var prompt=progress
        prompt.configure(chart:chart,prior:nil,supportsReverse:scan.supportsReverse)
        _=prompt.apply(.ready(strip:"A",allRead:false))
        try captureCheck(prompt.display.hint.contains(device=="DTP51" ? "starting at A1":"in either direction"),"unsupported direction for "+device)
    }
    try verifyPortChanges(target,progress:progress,in:folder)
    try verifyTerminalBytes(target,progress:progress,in:folder)
}

private func verifyTerminalBytes(_ target:URL,progress:ScanProgress,in folder:URL)throws {
    let tool=folder.appendingPathComponent("Fragmented reader")
    let script=#"""
    #!/bin/sh
    stty -echo
    printf 'Hit any key to continue\n\377 split \342'
    IFS= read -r answer
    printf '\234\223\rnext\nend\303'
    """#
    try Data(script.utf8).write(to:tool)
    try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:tool.path)
    let scan=try ChartAcquisition(target:target,readings:nil,mode:ChartAcquisition.native,job:nil,previous:nil,folder:folder.appendingPathComponent("Fragmented scan"))
    var scanOutput="",spotOutput="",scanDone:Result<AcquisitionAttempt,Error>?,spotDone=false
    let session=try ScanSession(acquisition:scan,progress:progress,executable:tool){scanDone=$0}
    defer{session.stop()}
    session.onOutput={scanOutput+=$0}
    guard let model=SimulatedInstrument.all.first(where:{$0.id=="i1pro3"}) else{throw WorkError("Missing simulated reader.")}
    let spot=try SpotReadSession(state:SpotReadState(),condition:"M1",executable:tool,options:SpotOptions(),context:.init(simulation:model)){_,status,issue in
        spotDone=status==0 && issue==nil
    }
    defer{spot.stop()}
    spot.onOutput={spotOutput+=$0}
    try waitForCapture("split terminal prompts"){scanOutput.contains(" split ") && spotOutput.contains(" split ")}
    guard session.progress.answersKey,case .calibrate=spot.state.waiting else{throw WorkError("A pending UTF-8 scalar delayed a reader prompt.")}
    session.send("\r");spot.send("\r")
    try waitForCapture("terminal EOF"){scanDone != nil && spotDone}
    _=try scanDone?.get()
    for text in [scanOutput,spotOutput] {
        try captureCheck(text.contains("� split ✓\rnext") && text.contains("end�"),"the reader lost a split scalar or the final bytes before completion")
    }
    let raw=try Data(contentsOf:scan.log)
    try captureCheck(raw.range(of:Data([255])+Data(" split ✓".utf8)) != nil && raw.contains(0xc3),"chartread did not preserve the original terminal bytes")
}

private func verifyPortChanges(_ target:URL,progress:ScanProgress,in folder:URL)throws {
    let tool=folder.appendingPathComponent("Pinned test chart reader")
    let script="""
    #!/bin/sh
    if [ "$1" = '-?' ]; then cat "${0%/*}/ports"; exit 0; fi
    printf '%s\\n' "$*" > arguments
    """
    try Data(script.utf8).write(to:tool)
    try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:tool.path)
    let chosen="i1 Pro 3",other="i1 Pro 2",serial="/dev/cu.Reader"
    func help(_ entries:String)->InstrumentPort.Help {
        .init(executable:tool,text:" -c listno\n"+entries+"\n -F filter\n")
    }
    for entries in [""," 1 = '"," 1 = ''"," 2 = 'not first'"," 1 = 'duplicate'\n 2 = 'duplicate'"] {
        let report=help(entries)
        for selection in [nil,"duplicate"] {
            let context=SpotOptions.Context(help:report,port:selection)
            try captureCheck((try? report.resolvedPort(selection))==nil && (try? SpotOptions().command(condition:ChartAcquisition.native,context:context))==nil,
                             "an empty, malformed or ambiguous instrument list started a reader")
        }
    }
    let two=help(" 1 = '\(serial)'\n 2 = '\(chosen)'")
    try captureCheck(try two.resolvedPort(nil).name==serial && two.resolvedPort(serial).number==1 && two.resolvedPort(chosen).number==2,
                     "the first or selected serial reader was not preserved")
    let manual=SpotOptions(values:["-c":"2"])
    for entries in [""," 1 = 'duplicate'\n 2 = 'duplicate'"] {
        let context=SpotOptions.Context(help:help(entries),port:chosen)
        try captureCheck(try manual.command(condition:ChartAcquisition.native,context:context)==["-v","-c","2"],"an explicit spot port depended on automatic discovery")
    }
    for ports in [[other,chosen],[other],[chosen,chosen],[]] {
        let scan=try ChartAcquisition(target:target,readings:nil,mode:"M1",job:nil,previous:nil,folder:folder.appendingPathComponent(UUID().uuidString),port:1,device:chosen)
        let list=ports.enumerated().map{" \($0.offset+1) = '\($0.element)'\n"}.joined()
        try Data(help(list).text.utf8).write(to:folder.appendingPathComponent("ports"))
        var result:Result<AcquisitionAttempt,Error>?
        let session=try ScanSession(acquisition:scan,progress:progress,executable:tool,device:chosen){result=$0}
        defer{session.stop()}
        try waitForCapture("pinned executable"){result != nil}
        let outcome=try result!.get()
        let arguments=try? String(contentsOf:scan.folder.appendingPathComponent("arguments"),encoding:.utf8)
        if ports==[other,chosen] {
            try captureCheck(arguments=="-v -c 2 -F5 session\n","the reader used a stale port after reorder")
        }else{
            try captureCheck(arguments==nil && outcome.outcome == .interrupted && outcome.message.contains("Unable to start"),"an absent or ambiguous port reached chartread")
        }
    }
}

private func verifySpotPrompts()throws {
    let ready="Hit ESC or Q to exit, instrument switch or any other key to take a reading:"
    let failed="Spot read failed due to misread (Sample read failure)\nHit Esc or Q to give up, any other key to retry:"
    let position="Spot read failed due to the sensor being in the wrong position\n(Sensor should be in surface position)\n"+ready
    let calibration="Spot read failed because instruments needs calibration.\nPlace the instrument on its reflective white reference S/N 42,\n and then hit any key to continue,\n or hit Esc or Q to abort:"
    let exit="Spot read stopped at user request!\nHit Esc or Q to give up, any other key to retry:"
    let reading=SpotEvent.reading(xyz:[20,20,20],lab:Lab(l:51,a:0,b:0))
    let reference=SpotReference(wanted:[WantedColor(name:"Ink",lab:Lab(l:51,a:0,b:0))])
    var base=SpotReadState()
    base.started(condition:"M1",options:SpotOptions(values:["-I":"M2"]))
    base.reference=reference;base.target=reference.patches[0]
    _=base.apply(.ready)
    for size in 0...failed.count {
        for (command,button) in [("A",65),("a",97),(" ",32)] {
            var state=base
            if command==" " {_=state.read()}
            else {
                if command=="a" {
                    state.usePaperKey("A");_=state.apply(.feedback("FWA content = 1"));_=state.apply(.ready)
                }
                state.usePaperKey(command)
            }
            var reader=SpotreadReader()
            for event in reader.feed(String(failed.prefix(size)))+reader.feed(String(failed.dropFirst(size))) {_=state.apply(event)}
            state.target=nil
            try captureCheck(state.read()==[32] && state.apply(.ready)==[UInt8(button)],"a retry changed trigger \(command) at split \(size)")
            if command=="A" {
                _=state.apply(.feedback("FWA content = 1"))
                try captureCheck(state.paperSlots["A"]=="Paper A" && !state.hasResults,"retry lost the white setup")
            }else{
                _=state.apply(reading)
                try captureCheck(state.last?.patch==reference.patches[0] && state.last?.fwaIlluminant==(command=="a" ? "M2":nil),"retry lost its original patch or paper")
            }
        }
    }
    base.usePaperKey("A");_=base.apply(.feedback("FWA content = 1"));_=base.apply(.ready)
    base.usePaperKey("a");_=base.apply(reading);_=base.apply(.ready)
    for text in [position,calibration,exit] {
        for size in 0...text.count {
            var state=base,reader=SpotreadReader()
            if text==exit {try captureCheck(state.quit()==[113],"disconnect failed")}
            else{state.usePaperKey("a")}
            let events=reader.feed(String(text.prefix(size)))+reader.feed(String(text.dropFirst(size)))
            let sent=events.flatMap{state.apply($0)}
            if text==exit {
                try captureCheck(sent==[113] && state.apply(.confirmAbort).isEmpty && state.quit().isEmpty,"quit confirmation sent incorrectly at split \(size)")
            }else{
                if text==calibration {
                    try captureCheck(state.waiting == .calibrate(instruction:"Place the instrument on its reflective white reference S/N 42") && state.read()==[32],"direct calibration was replaced with Retry")
                    _=state.apply(.ready)
                }else{try captureCheck(state.warning == .position("Sensor should be in surface position"),"lost sensor warning")}
                try captureCheck(sent.isEmpty && state.read()==[32],"unexpected input at split \(size)")
                _=state.apply(reading)
                try captureCheck(state.samples.count==2 && state.last?.paperWhite==nil && state.last?.fwaIlluminant==nil,"a plain reading inherited compensation at split \(size)")
            }
        }
    }
    var closing=base
    closing.waitForSpectrumMenu()
    try captureCheck(closing.quit().isEmpty && closing.apply(.unknownPrompt("Enter filename (ie. xxxx.sp):"))==[13] &&
                     closing.apply(.ready)==[113],"disconnect before the prompt entered q into the filename")
    closing=base
    _=closing.apply(.unknownPrompt("Enter filename (ie. xxxx.sp):"))
    try captureCheck(closing.quit()==[13] && closing.apply(.ready)==[113] && closing.apply(.problem(.communication)).isEmpty,"quit became a filename or answered an unrelated prompt")
    let dark="Place the instrument on light trap, or in the dark,\nand distant from any surface,"
    let adapter="Place ambient adapter and cap on the instrument,\nor place on the calibration reference,"
    let white="Place the instrument on its reflective white reference S/N 42,"
    let click="Click the instrument on its reflective white reference 42,"
    for lines in [dark,adapter,white,click] {
        let text=lines+"\n"+(lines==click ? "":" and then hit any key to continue,\n or hit Esc or Q to abort:")
        let expected=String(lines.dropLast()).replacingOccurrences(of:"\n",with:" ")
        var scan=ScanProgress(rows:[],patches:[:],policy:ScanRetryPolicy()),spot=base
        var chartReader=ChartreadReader(),spotReader=SpotreadReader()
        for character in text {
            for event in chartReader.feed(String(character)) {_=scan.apply(event)}
            for event in spotReader.feed(String(character)) {_=spot.apply(event)}
        }
        try captureCheck(scan.display.hint==expected+"." && scan.answersKey==(lines != click),"chart calibration instruction incomplete")
        let prompt:SpotReadState.Waiting=lines==click ? .instrumentCalibration(expected):.calibrate(instruction:expected)
        try captureCheck(spot.waiting==prompt && spot.read()==(lines==click ? []:[32]),"spot calibration instruction incomplete")
    }
    for index in [3,4,6,7,10] {
        let options=SpotOptions(values:["mode":SpotOptions.capture[index]])
        var state=SpotReadState(),reader=SpotreadReader()
        state.started(condition:options.measurementCondition("M1"),options:options)
        for event in reader.feed("Place instrument on white reference spot,\n"+ready) {_=state.apply(event)}
        try captureCheck(state.waiting == .whiteReference && state.display(requested:"M1",options:options).primary=="Read White" && state.read()==[32],"a relative mode asked for the sample first")
        for event in reader.feed("\nMaking result XYZ: 90 95 82, D50 Lab: 98 0 0 white reference.\n"+ready) {_=state.apply(event)}
        try captureCheck(state.waiting == .ready && !state.hasResults && state.read()==[32],"a normalization white counted as a patch")
        _=state.apply(reading)
        try captureCheck(state.last?.relativeWhite==[90,95,82] && state.csv.contains("90.0 95.0 82.0"),"relative white absent from the sample")
    }
    var parser=SpotreadReader()
    for malformed in ["10 corrupt 20 30","10 20 30 40","10 nan 20","10 20 inf"] {
        for line in ["XYZ: "+malformed+", D50 Lab: 51 0 0","XYZ: 10 20 30, D50 Lab: "+malformed,"XYZ: 10 20 30, Yxy: "+malformed,"Y: 20, L*: "+malformed] {
            try captureCheck(parser.feed("Result is "+line+"\n").isEmpty,"malformed result accepted: "+line)
        }
    }
    for space in ["LCh","Yxy","Yuv"] {
        var state=SpotReadState()
        let events=parser.feed("Result is XYZ: 10 20 30, "+space+": 20 0.2146 0.3333\n")
        for event in events {_=state.apply(event)}
        _=state.apply(.ready)
        let display=state.display(requested:"M0").values
        try captureCheck(state.last?.reportedSpace==space && state.csv.contains(space) && display.contains(space),"alternate coordinates disappeared")
        if space != "LCh" {try captureCheck(display.hasSuffix("0.2146 0.3333"),"chromaticity lost precision in "+space)}
    }
    try captureCheck(parser.feed("Result is Y: 10, L*: 51\n")==[.luminance(y:10,lightness:51)],"monochrome result rejected")
}

private func verifySpotProvenance(in folder:URL)throws {
    let neutral=Lab(l:51,a:0,b:0),wanted=WantedColor(name:"Ink",lab:neutral)
    let reference=SpotReference(wanted:[wanted])
    let reading=SpotEvent.reading(xyz:[20,20,20],lab:neutral)
    let filter=folder.appendingPathComponent("Correction file")
    try Data("Synthetic correction identity".utf8).write(to:filter)
    let identity=try ExternalInputIdentity.capture(filter)
    let emission=SpotOptions(values:["mode":"Emission","-E":filter.path],identities:["-E":identity])
    var readings=SpotReadState()
    readings.perSample=4
    for failed in [false,true,true,false] {
        var parser=SpotreadReader()
        readings.started(condition:"Emission",options:emission)
        _=readings.apply(.instrument(key:"Serial Number",value:"99"))
        if failed {
            let line="Setting emission filter compensation failed with 'Unsupported' (Unsupported) !!!\r\n"
            for character in line {for event in parser.feed(String(character)){_=readings.apply(event)}}
        }
        _=readings.apply(.ready)
        try captureCheck(readings.display(requested:"M1",options:emission).hint.contains("emission filter")==failed,
                         "a rejected filter was hidden or persisted after a new connection")
        _=readings.read()
        if failed {
            _=readings.apply(.problem(.misread(reason:"Retry")))
            _=readings.read();_=readings.apply(.ready)
        }
        _=readings.apply(reading);_=readings.apply(.ready)
        try captureCheck(readings.last?.corrections?.contains(identity.sha256)==true &&
                         readings.last?.corrections?.contains("failed")==failed,"effective filter lost after a retry")
        readings.ended()
    }
    var archived=SpotReadState()
    try archived.restore(JSONDecoder().decode([SpotReading].self,from:JSONEncoder().encode(readings.readings)))
    try captureCheck(archived.samples.map{$0.used.count}==[1,2,1] && archived.csv.contains("Emission filter failed"),
                     "readings with a rejected filter were pooled or exported as corrected")
    try captureCheck(SpotReadPage.rows(archived).filter{$0.name.contains("emission filter failed")}.count==1,
                     "the archived average lost the instrument’s filter warning")
    let corrected=ComparisonInput(archived.readings[0]),uncorrected=ComparisonInput(archived.readings[1])
    try captureCheck(corrected.differsInMethod(from:uncorrected),"filter failure missing from the comparison")
    var relative=emission,meter=SpotReadState()
    relative.values["mode"]="Display white relative"
    meter.started(condition:relative.measurementCondition("M1"),options:relative)
    _=meter.apply(.emissionFilterFailure);_=meter.apply(.whiteReference(xyz:[90,95,82]))
    _=meter.apply(.ready);_=meter.read();_=meter.apply(.luminance(y:20,lightness:50))
    let file=folder.appendingPathComponent("Luminance.lightpressspot")
    _=try SpotReadPage.Archive.save(meter,to:file)
    let result=try SpotReadPage.Archive.read(file)
    try captureCheck(result.csv.contains(identity.sha256) && result.csv.contains("Emission filter failed") &&
                     result.csv.contains("90.0 95.0 82.0"),"a luminance reading lost its correction or relative white on reopen")
    var state=SpotReadState()
    state.reference=reference;state.target=reference.patches[0]
    for standard in ["A","A","G"] {
        let options=SpotOptions(values:["-A":standard,"-X":filter.path],identities:["-X":identity])
        state.started(condition:"M1",options:options)
        _=state.apply(.instrument(key:"Serial Number",value:"11"))
        _=state.apply(.spectrum(start:380,end:390,values:[2,3]))
        _=state.apply(reading)
    }
    try captureCheck(state.samples.map{$0.used.count}==[1,2] && state.csv.contains("XRGA") && state.csv.contains("GMDI") && state.csv.contains(identity.sha256),"calibration standards were pooled or lost")
    let options=SpotOptions(values:["-I":filter.path,"-E":filter.path],identities:["-I":identity,"-E":identity])
    state.started(condition:"M2",options:options)
    _=state.apply(.instrument(key:"Serial Number",value:"22"))
    _=state.apply(.ready)
    state.usePaperKey("A");_=state.apply(.feedback("FWA content = 1"));_=state.apply(.ready)
    state.usePaperKey("a");_=state.apply(.reading(xyz:[50,50,50],lab:Lab(l:76,a:0,b:0)))
    let compensated=state.last!
    try captureCheck(compensated.paperWhiteID != nil && compensated.fwaIlluminant?.contains(identity.sha256)==true && compensated.corrections?.contains("Emission filter")==true && state.csv.contains(compensated.paperWhiteID!.uuidString),"compensation context missing")
    try captureCheck(SpotOptions(values:["-i":"D65"]).fwaIlluminant=="D65" && SpotOptions().fwaIlluminant=="D50","FWA default ignored the active illuminant")
    let restored=try JSONDecoder().decode([SpotReading].self,from:JSONEncoder().encode(state.readings))
    var opened=SpotReadState()
    try opened.restore(restored)
    opened.reference=reference
    let summary=opened.checkBreakdown(reference:reference.key)
    try captureCheck(opened.readings==state.readings && opened.samples.count==3 && opened.comparison(reference:reference.key)?.count==1,"sample identity lost on reopen")
    try captureCheck(summary?.conditions=="M1, M2" && summary?.samples==3 && summary?.largestCondition=="M2" && summary?.detail.contains("S/N 22")==true && summary?.detail.contains("FWA")==true,"saved check obscured counts, instruments or highest condition")
    opened.setUsed(false,reading:compensated.number)
    try captureCheck(opened.checkBreakdown(reference:reference.key)?.conditions=="M1","excluded condition counted as measured")
    opened.started(condition:"M0")
    try captureCheck(opened.outputCondition(spectrum:true)=="M1" && opened.outputCondition(spectrum:false)=="M1 + M2","proposed filename followed the selector")
    _=opened.apply(.luminance(y:10,lightness:25))
    try captureCheck(opened.outputCondition(spectrum:false)=="M0 + M1 + M2","luminance mode missing from mixed export")
    opened.reference=SpotReference(wanted:[WantedColor(name:"Ink",lab:Lab(l:42,a:2,b:8))])
    try captureCheck(opened.readings(reference:reference.key).isEmpty && opened.checkBreakdown(reference:reference.key)==nil,"a different wanted Lab inherited completed readings")
    opened.renameWanted(wanted,to:"Old ink")
    opened.reference=SpotReference(wanted:[WantedColor(name:"Old ink",lab:neutral)])
    try captureCheck(opened.readings(reference:reference.key).count==4,"a name-only edit orphaned the readings")

    let chart="CTI3\nORIGINATOR \"Argyll fakeread\"\nDEVICE_CLASS \"OUTPUT\"\nNUMBER_OF_FIELDS 8\nBEGIN_DATA_FORMAT\nSAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 2\nBEGIN_DATA\n1 \"A1\" 0 0 0 20.0 0.0 0.0\n2 \"A2\" 50 50 50 72.6 -1.2 6.3\nEND_DATA\n"
    let simulated=try SpotReference(name:"Simulation",table:WorkTable.read(Data(chart.utf8))[0],condition:"M1")
    var physical=SpotReadState()
    physical.started(condition:"M1")
    physical.reference=simulated;physical.target=simulated.patches[0]
    _=physical.apply(reading);physical.target=nil
    _=physical.apply(reading);physical.assignClosest();physical.reference=nil
    var prior=SpotReadState()
    try prior.restore(JSONDecoder().decode([SpotReading].self,from:JSONEncoder().encode(physical.readings)))
    try captureCheck(prior.includesSimulation && prior.readings.allSatisfy{$0.simulatedReference==true && !$0.simulated} && prior.comparison(reference:simulated.key)==nil && prior.csv.contains("Simulated reference") && prior.summary.contains("simulated baseline"),"a simulated baseline escaped after deselection and reopen")
    var legacy=physical.readings
    for i in legacy.indices {legacy[i].simulatedReference=nil}
    try prior.restore(legacy)
    try captureCheck(prior.csv.contains("Unverified reference"),"a legacy reference was presented as measured")
    prior.reference=simulated;prior.reference=nil
    try captureCheck(prior.includesSimulation && prior.comparison(reference:simulated.key)==nil,"matching the old archive to its simulated baseline did not restore provenance")

    var custom=SpotReadState()
    let basis=SpotOptions(values:["-i":"D65","-w":"On"])
    let colour=Lab(l:60,a:50,b: -35)
    custom.started(condition:"M1",options:basis)
    _=custom.apply(.reading(xyz:[20,20,20],lab:colour));_=custom.apply(.ready)
    let preview=SpotSwatchView.color(colour,white:"D65")
    try captureCheck(custom.display(requested:"M1",options:basis).white=="D65" && SpotReadPage.rows(custom).first?.white=="D65" && preview != nil && preview==TableColorSpace.lab(.d65).color([60,50,-35]) && preview != SpotSwatchView.color(colour) && SpotSwatchView.color(colour,white:"F8")==nil,"Lab white absent or misinterpreted in previews")
}

private func verifySpotUpdates(in folder:URL)throws {
    let values=SpotEvent.reading(xyz:[20,20,20],lab:Lab(l:51,a:0,b:0))
    var state=SpotReadState()
    for target in ["M1","M2"] {
        state.started(condition:"M1",options:SpotOptions(values:["-I":target]))
        state.usePaperKey("A");_=state.apply(.feedback("FWA content = 1"));_=state.apply(.ready)
        state.usePaperKey("a");_=state.apply(values);_=state.apply(.ready)
    }
    _=state.read();_=state.apply(values)
    let inputs=state.samples.compactMap(ComparisonInput.init)
    try captureCheck(inputs.count==3 && inputs[0].fwaIlluminant==nil && inputs[1].paperWhite==inputs[2].paperWhite,"a plain reading inherited FWA")
    let report=ReadingComparison(inputs:inputs,baseline:inputs[2].id)
    let comparison=folder.appendingPathComponent("FWA.lightpresscomparison"),csv=folder.appendingPathComponent("FWA.csv")
    try report.write(to:comparison,csv:false)
    try report.write(to:csv,csv:true)
    let reopened=try ReadingComparison.read(comparison)
    try captureCheck(try String(contentsOf:csv,encoding:.utf8)==report.csv,"comparison export differed from the saved report")
    try captureCheck(reopened.results().allSatisfy{$0.method.contains("Different") && $0.condition.contains("FWA M1")} && reopened.csv.contains("FWA M2") && reopened.csv==report.csv,"comparison lost FWA differences on reopen")
    var damaged=report;damaged.baseline=UUID()
    try JSONEncoder().encode(damaged).write(to:comparison)
    try captureCheck((try? ReadingComparison.read(comparison))==nil,"a missing baseline replaced the open comparison")

    var updated=SpotReadState()
    updated.started(condition:"M1");updated.perSample=3;_=updated.apply(values)
    let file=folder.appendingPathComponent("Comparison sample.lightpressspot")
    let project=folder.appendingPathComponent("Project/Spot readings/Press.lightpressspot")
    let snapshot=try SpotReadPage.Archive.save(updated,to:project,inProject:true)
    let restored=try SpotReadPage.Archive.read(project)
    try captureCheck(restored.name=="Press" && restored.csv==updated.csv && snapshot.csv==updated.csv && snapshot.ids==Set(restored.state.readings.map(\.id)),"project spot save lost the name, readings or source IDs")
    try captureCheck((try? SpotReadPage.Archive.save(state,to:project,inProject:true))==nil,"project spot save overwrote an existing session")
    try captureCheck(try SpotReadPage.Archive.read(project).csv==updated.csv,"failed save changed the first archive")
    func load()throws->ComparisonInput {
        _=try SpotReadPage.Archive.save(updated,to:file)
        return try ComparisonInput.samples(in:file)[0]
    }
    let original=try load()
    var live=ReadingComparison(inputs:[inputs[1],original],baseline:original.id).snapshot()
    let first=live.results().first?.median
    try captureCheck(live.include([original]).updated==0 && live.savedResults != nil,"unchanged import reset the saved comparison")
    _=updated.apply(.reading(xyz:[50,50,50],lab:Lab(l:76,a:0,b:0)))
    try captureCheck(snapshot.csv != updated.csv && snapshot.ids.count==1,"a reading added after saving became part of the saved session")
    let added=try load()
    try captureCheck(try !original.sourceMatches(file),"changed contents still accepted as an exact relocation")
    try captureCheck(live.include([added,added]).updated==1 && live.inputs.count==2 && live.baseline==original.id && live.savedResults==nil && live.results()[0].median != first,"repeat ignored or baseline lost")
    updated.renameGroup(updated.samples[0].group,to:"Coated")
    let renamed=try load()
    live=live.snapshot()
    try captureCheck(live.include([renamed]).updated==1 && live.savedResults==nil && live.inputs[1].name.contains("Coated"),"rename ignored")
    updated.setUsed(false,reading:1)
    let excluded=try load()
    live=live.snapshot()
    try captureCheck(live.include([excluded]).updated==1 && live.savedResults==nil && live.baseline==original.id && live.inputs[1].members?.map(\.used)==[false,true] && live.results()[0].pairs[0].earlierMembers.count==1,"exclusion ignored")
}

private func verifyConsoleFragments(in folder:URL)throws {
    let date=Date(),stamp="["+date.formatted(date:.omitted,time:.standard)+"] "
    let raw=Data("Instrument Type: i1 Pro 3\rCalibration complete\r\nPatch ✓\rReady:".utf8)
    let expected=["Instrument Type: i1 Pro 3","Calibration complete","Patch ✓","Ready:"].map{stamp+$0}.joined(separator:"\n")
    for offset in 0...raw.count {
        var log=InstrumentConsoleLog(),decoder=ConsoleTextDecoder()
        let first=log.append(decoder.append(raw.prefix(offset)),at:date)
        let second=log.append(decoder.append(raw.dropFirst(offset),final:true),at:date)
        try captureCheck(first+second==expected && log.report.latest=="Ready:" && log.report.driver=="i1pro3" &&
                         log.report.calibrated==date,"reader display or report changed at byte \(offset)")
    }
    let marks=Data("Instrument Type: i1 Pro 3\r\u{301}x\r\n\u{301}y".utf8)
    let lines=["Instrument Type: i1 Pro 3","\u{301}x","\u{301}y"]
    for offset in 0...marks.count {
        var console=InstrumentConsoleLog(),decoder=ConsoleTextDecoder(),display=""
        let job=TaskJournal("Reading")
        for piece in [decoder.append(marks.prefix(offset)),decoder.append(marks.dropFirst(offset),final:true)] {
            display+=console.append(piece,at:date)
            job.append(piece)
        }
        let view=job.view()
        try captureCheck(display.utf8.elementsEqual(lines.map{stamp+$0}.joined(separator:"\n").utf8) &&
                         view.tail.utf8.elementsEqual(lines.joined(separator:"\n").utf8) && view.line==lines[2] &&
                         console.report.driver=="i1pro3" && console.report.latest==lines[2],
                         "a combining mark changed console line breaks at byte \(offset)")
    }
    var history=InstrumentConsoleLog()
    let body=String(repeating:"0123456789",count:15_000)+"\r"
    let visible=NSMutableAttributedString(string:history.append(body,at:date))
    InstrumentConsoleLog.trim(visible)
    let separator=history.begin(tool:"spotread",model:nil)
    let last=history.append("\nReading patch ",at:date)+history.append("B4",at:date)
    visible.append(NSAttributedString(string:separator+last))
    InstrumentConsoleLog.trim(visible)
    let file=folder.appendingPathComponent("Full console.log")
    try history.transcript.write(to:file)
    try captureCheck(visible.length<=InstrumentConsoleLog.displayLimit && visible.string.hasSuffix(stamp+"Reading patch B4") &&
                     last.hasPrefix(stamp+"\n") && history.report.latest=="Reading patch B4" &&
                     (try String(contentsOf:file,encoding:.utf8))==body+separator+"\nReading patch B4",
                     "trimming the console lost prompt state or the original full transcript")
    let edge=NSMutableAttributedString(string:"📄"+String(repeating:"A",count:InstrumentConsoleLog.displayLimit-1))
    InstrumentConsoleLog.trim(edge)
    try captureCheck(edge.length==InstrumentConsoleLog.displayLimit-1 && edge.string.first=="A","the display cut a Unicode character in half")
    for (name,driver) in [("i1 Pro 3","i1pro3"),("SpyderX2","spydX2")] {
        for message in ["Calibration complete","Calibration successful"] {
            let text="Instrument Type: "+name+"\n"+message+"\nHit any key:"
            let date=Date()
            for offset in 0...text.count {
                var report=InstrumentReport()
                report.append(String(text.prefix(offset)),at:date)
                report.append(String(text.dropFirst(offset)),at:date)
                try captureCheck(report.driver==driver && report.latest=="Hit any key:" && report.calibrated==date,"model, prompt or calibration split at \(offset) for "+name)
                report.append("\nReading patch ",at:date.addingTimeInterval(30))
                report.append("A3",at:date.addingTimeInterval(31))
                try captureCheck(report.latest=="Reading patch A3" && report.calibrated==date,"an earlier console message replaced the latest reading")
                report=InstrumentReport()
                try captureCheck(report.driver==nil && report.latest.isEmpty && report.calibrated==nil,"previous console state leaked into a new connection")
            }
        }
    }
}
