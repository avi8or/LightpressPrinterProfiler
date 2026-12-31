import AppKit

func argyllTool(_ name:String)throws->URL {
    try ArgyllInstallation.current().executable(name)
}

/// Resolve the saved port description at each use because ArgyllCMS can renumber the -c list
enum InstrumentPort {
    static func listed(in usage:String)->[String] {
        let lines=usage.components(separatedBy:.newlines)
        guard let start=lines.firstIndex(where:{$0.contains("-c listno")}) else{return []}
        var ports=[String]()
        for line in lines[(start+1)...] {
            let entry=line.trimmingCharacters(in:.whitespaces)
            guard let equals=entry.range(of:" = '"),entry.hasSuffix("'"),let number=Int(entry[..<equals.lowerBound]) else{break}
            let end=entry.index(before:entry.endIndex)
            guard number==ports.count+1,equals.upperBound<end else{return []}
            let name=String(entry[equals.upperBound..<end])
            guard !name.allSatisfy(\.isWhitespace) else{return []}
            ports.append(name)
        }
        return ports
    }
    static func usage(of tool:String)throws->String {
        try usage(at:argyllTool(tool))
    }
    static func usage(at url:URL)throws->String {
        let task=Process(),pipe=Pipe()
        task.executableURL=url;task.arguments=["-?"];task.standardOutput=pipe;task.standardError=pipe
        try ArgyllFailure.start(task)
        let stop=DispatchWorkItem{if task.isRunning{task.terminate()}}
        let force=DispatchWorkItem{if task.isRunning{kill(task.processIdentifier,SIGKILL)}}
        DispatchQueue.global().asyncAfter(deadline:.now()+8,execute:stop)
        DispatchQueue.global().asyncAfter(deadline:.now()+10,execute:force)
        defer{stop.cancel();force.cancel()}
        let data=pipe.fileHandleForReading.readDataToEndOfFile();task.waitUntilExit()
        let text=String(decoding:data,as:UTF8.self)
        if task.terminationReason == .uncaughtSignal {
            let retry=["chartread","spotread"].contains(url.lastPathComponent) ? "Reconnect the reader and choose Refresh in Settings › Measuring.":ArgyllInstallation.help
            throw WorkError("Checking options for “\(url.path)” stopped by signal \(task.terminationStatus). "+retry)
        }
        return text
    }
    struct Help {
        let executable:URL,text:String
        var ports:[String]{InstrumentPort.listed(in:text)}
        func resolvedPort(_ selection:String?)throws->(name:String,number:Int) {
            let available=ports
            guard let first=available.first else{throw WorkError("ArgyllCMS listed no usable instrument ports. Connect the reader, then choose Refresh in Settings › Measuring.")}
            let name=selection ?? first
            guard let index=available.firstIndex(of:name),index<40 else{throw WorkError("The instrument port “"+name+"” is unavailable. Reconnect the instrument or choose another port in Settings › Measuring.")}
            guard available.lastIndex(of:name)==index else{throw WorkError("More than one port is named “"+name+"”. Disconnect the other reader, then choose Refresh in Settings › Measuring.")}
            return (name,index+1)
        }
    }
}

/// Cancellation covers the current preparation or profiling process until it exits
final class CandidateBuildRun {
    private let lock=NSLock()
    private var child:Process?,stopReason:Error?
    private var stage="Preparing measurements",tail=""
    private var warning:String?
    var savedWarning:String? {
        lock.withLock{warning.map{"Profile saved with warning · "+$0}}
    }
    func reportSaveWarning(_ message:String) {
        lock.withLock{warning=[warning,message].compactMap{$0}.joined(separator:" · ")}
        onTranscript?(message+"\n")
    }
    var onTranscript:((String)->Void)?
    let journal:TaskJournal?
    init(journal:TaskJournal?=nil) {
        self.journal=journal
        onTranscript=journal?.append
    }
    func finish(_ result:Result<Void,Error>) {
        switch result {
        case .success:journal?.finish(savedWarning ?? "Printer profile saved")
        case .failure(is CancellationError),.failure(is FileOperationCancelled):
            journal?.finish("Profile build canceled",canceled:true)
        case .failure(let error):journal?.finish(failureDetail(error),failed:true)
        }
    }
    let started=Date()
    func report(_ phase:String){
        lock.lock();stage=phase;lock.unlock()
        if let journal {journal.phase(phase)}else{onTranscript?("\n"+phase+"\n")}
    }
    var progress:(phase:String,output:String){lock.lock();defer{lock.unlock()};return (stage,tail)}
    func prepareMeasurements(in work:OpenWork,file:WorkFile,cached:Result<[WorkTable],Error>?,mapping:MappingExperiment?,refitAll:Bool,subset:MeasuredSubset?=nil,selection:ProfilePatchSelection?=nil)throws->(url:URL,plan:PatchPlan?,mode:String?) {
        try check()
        report("Checking measurements")
        let url=try work.url(file)
        guard let table=try (cached?.get() ?? WorkTable.read(url)).first else{throw WorkError("No measurements in “\(url.path)”. Select a TI3 with measured printer patches.")}
        try work.record.requireBuildInput(file,table:table,subset:subset)
        try check()
        report(mapping==nil ? "Checking patch roles and target files":"Checking the baseline measurements")
        var plan=mapping == nil ? try work.patchPlan(file,table:table,subset:subset).applying(selection):nil
        // A variant’s own receipt must carry the omission or the variant could not be refined or reused as a baseline
        if mapping != nil,let subset {plan=PatchPlan(roles:Array(repeating:.fit,count:table.rows.count),readingsSHA256:table.sourceDigest,subsets:[subset])}
        try check()
        let mode=try work.record.buildMode(for:file,table:table) ?? mapping.flatMap{work.record.candidateFits?[$0.baseline.id.uuidString]?.measurementMode}
        plan?.measurementMode=mode
        if refitAll,let original=plan {plan=try original.includingAllForRevision()}
        return (url,plan,mode)
    }
    func capture(_ task:Process,to handle:FileHandle?=nil)throws{
        let pipe=Pipe();task.standardOutput=pipe;task.standardError=pipe
        var decoder=ConsoleTextDecoder(),breaks=ConsoleLineBreaks()
        // A silent tool failure must not inherit a diagnostic from an earlier build step.
        lock.withLock{tail=""}
        try start(task)
        if let name=task.executableURL?.lastPathComponent{onTranscript?("\n"+name+"\n")}
        var pending=""
        while true {
            let data=pipe.fileHandleForReading.availableData
            let raw=decoder.append(data,final:data.isEmpty)
            if !raw.isEmpty {onTranscript?(raw)}
            let text=breaks.normalize(raw)
            lock.withLock {
                tail=String((tail+text).suffix(12000))
                guard warning==nil else{return}
                // colprof can append a warning directly to its progress stars and still exit successfully
                var lines=(pending+text).components(separatedBy:"\n")
                if !data.isEmpty {pending=String(lines.removeLast().drop(while:{$0=="*"}).prefix(512))}
                for line in lines {
                    let message=line.drop(while:{$0=="*" || $0.isWhitespace})
                    if message.hasPrefix("Warning:") {
                        warning=String(message.dropFirst("Warning:".count).drop(while:\.isWhitespace).prefix(200))
                    }else if message.hasPrefix("calc_ocent failed to return in-gamut focal point") {
                        warning=String(message.prefix(200))
                    }
                    if warning != nil {break}
                }
            }
            if data.isEmpty {break}
            do{try handle?.write(contentsOf:data)}
            catch{
                stop(WorkError("Couldn’t write the build log for "+(task.executableURL?.lastPathComponent ?? "ArgyllCMS")+". "+failureDetail(error,at:task.currentDirectoryURL)))
                break
            }
        }
        try wait(task)
    }
    var isCancelled:Bool {lock.withLock{stopReason is CancellationError}}
    func check()throws {try lock.withLock{if let stopReason {throw stopReason}}}
    func cancel(){stop(CancellationError())}
    private func stop(_ reason:Error){
        lock.lock();defer{lock.unlock()}
        guard stopReason==nil else{return}
        stopReason=reason
        guard let child,child.isRunning else{return}
        child.terminate()
        DispatchQueue.global().asyncAfter(deadline:.now()+2){[weak self,weak child] in
            guard let self,let child else{return}
            self.lock.lock();defer{self.lock.unlock()}
            if self.child===child,child.isRunning {kill(child.processIdentifier,SIGKILL)}
        }
    }
    func start(_ task:Process)throws{
        lock.lock();defer{lock.unlock()}
        if let stopReason {throw stopReason}
        try ArgyllFailure.start(task);child=task
    }
    func wait(_ task:Process)throws{
        task.waitUntilExit();lock.lock();child=nil;lock.unlock();try check()
    }
}

/// Workspace exit waits for package registration or recovery after colprof exits
final class CandidateBuildActivity {
    static let shared=CandidateBuildActivity()
    private var run:CandidateBuildRun?,retryExit:(()->Void)?,asking=false
    private weak var owner:WorkInspector?
    var discardPartial:(()->Void)?
    func begin(_ inspector:WorkInspector)throws->CandidateBuildRun{
        guard run==nil else{throw WorkError("A profile build is already in progress.")}
        let build=CandidateBuildRun(journal:TaskConsole.shared.begin("Building printer profile"))
        run=build;owner=inspector
        return build
    }
    func finish(_ result:Result<Void,Error>){
        run?.finish(result)
        run=nil;owner=nil;discardPartial=nil
        let retry=retryExit;retryExit=nil
        if let retry {DispatchQueue.main.async(execute:retry)}
    }
    func approveExit(in window:NSWindow,retry:@escaping()->Void)->Bool{
        guard let run else{return true}
        guard !asking,retryExit==nil else{return false}
        asking=true
        let alert=NSAlert();alert.messageText="A profile build is in progress"
        alert.informativeText="Wait for the profile to finish saving, or cancel the build and close the workspace."
        alert.addButton(withTitle:"Keep Working");alert.addButton(withTitle:"Cancel Build and Close")
        let parent=owner?.window ?? window
        alert.beginSheetModal(for:parent.attachedSheet ?? parent){choice in
            self.asking=false
            guard choice == .alertSecondButtonReturn else{return}
            guard self.run===run else{DispatchQueue.main.async(execute:retry);return}
            self.retryExit=retry;run.cancel();self.owner?.job?.requestFileCancellation();self.discardPartial?()
        }
        return false
    }
}

struct CandidateBuild {
    static let mappingReferenceDigest="304f569a83c1e5eddaddac54e99ed03339333db013738bb499ab64f049887e28"
    let folder:URL, settings:URL, log:URL, profile:URL
    let fittedReadings:URL,heldOut:URL?,controls:URL?,plan:PatchPlan,mapping:MappingExperiment?,mappingFiles:[URL]
    let average:FitAverage?
    let referenceSHA256:String?
    let usedOriginalReadings:Bool
    let usedSpectra:Bool,measurementMode:String?
    let basis:ProfileBasis, light:URL?
    // Pass colprof -i and -o only when spectra are available for CIE conversion
    static func spectral(_ table:WorkTable)->Bool {table.metadata["SPECTRAL_BANDS"] != nil && table.fields.contains{$0.hasPrefix("SPEC_")}}
    init(_ readings:URL,reference:URL?,matte:Bool,name:String,folder:URL,patches:PatchPlan?=nil,mapping:MappingExperiment?=nil,averageRepeats:Bool=false,basis:ProfileBasis = .standard,recipe:PrinterBuildRecipe=PrinterBuildRecipe(),toolUsage:String?=nil,measurementMode:String?=nil,run:CandidateBuildRun=CandidateBuildRun())throws {
        try run.check()
        self.folder=folder
        self.mapping=mapping
        let recipe=recipe.activeRecipe
        var viewingBasis=basis
        viewingBasis.fwa=recipe.values["f"];viewingBasis.fwaFile=nil
        if let spectrum=recipe.assets["fSpectrum"]{viewingBasis.fwa=spectrum.lastPathComponent;viewingBasis.fwaFile=try Data(contentsOf:spectrum)}
        self.basis=viewingBasis
        let fm=FileManager.default
        // Fit, control and holdout rows must come from the exact bytes checked for patch roles
        let raw=try Data(contentsOf:readings)
        let tables=try WorkTable.read(raw,extension:readings.pathExtension.lowercased())
        guard let table=tables.first,let channels=PrinterChannels(table),let columns=ColumnMap.standard(table) else {throw WorkError("Choose an RGB, CMY or CMYK printer TI3 with measured Lab or XYZ.")}
        guard !table.simulated else{throw WorkError(SimulatedInstrument.refusal)}
        usedSpectra=CandidateBuild.spectral(table)
        self.measurementMode=measurementMode ?? patches?.measurementMode ?? ChartAcquisition.declaredMode(table)
        if recipe.usesFWA,let reason=table.fwaRestriction(mode:self.measurementMode){throw WorkError(reason)}
        if !usedSpectra {
            guard basis == .standard else{throw WorkError("These readings have no spectral data. Use the recorded values to build the profile.")}
            try table.require(basis)
        }
        let recipes=try columns.samples(table)
        guard !recipes.isEmpty else{throw WorkError("The TI3 has no measured patches.")}
        var partition=patches ?? PatchPlan(roles:Array(repeating:.fit,count:recipes.count))
        // colprof -nc removes the CAL evidence that would otherwise block unverified device output
        if partition.precision.printCalibration==nil,tables.contains(where:{$0.kind=="CAL"}) {
            partition.precision.printCalibration = .unknown
        }
        guard partition.individualCutOf<=1 else{throw WorkError("Use Build from All Cuts… in the project to fit the complete characterization target.")}
        guard partition.readingsSHA256.map({$0==table.sourceDigest}) ?? true else{throw WorkError("The TI3 file changed after Lightpress checked the patch roles. Reopen the readings.")}
        try partition.requireFittingWhite(recipes,channels:channels)
        self.plan=partition
        let tool=try argyllTool("colprof")
        let usage=try toolUsage ?? InstrumentPort.usage(at:tool)
        try recipe.checkInstalled(usage,spectral:CandidateBuild.spectral(table),withImage:mapping?.image != nil)
        try fm.createDirectory(at:folder,withIntermediateDirectories:false)
        let input=folder.appendingPathComponent("readings.ti3")
        light=try basis.light.map{data in let url=folder.appendingPathComponent("viewing-light.sp");try data.write(to:url);return url}
        fittedReadings=input
        let prepared:MappingExperiment.PreparedMapping?
        if recipe.usesReference {
            prepared=try MappingExperiment.prepare(reference:reference,experiment:mapping,folder:folder,allowAlternate:recipe.source != "Adobe RGB (1998)",recipe:recipe,run:run)
        }else{prepared=nil}
        var artifacts=prepared?.files ?? [],assetHashes=[String:String](),archived=recipe
        for (key,source) in recipe.assets {
            guard let leaf=recipe.assetName(key) else{continue}
            let dest=folder.appendingPathComponent(leaf)
            if key=="fSpectrum",let bytes=viewingBasis.fwaFile {try bytes.write(to:dest,options:.withoutOverwriting)}
            else {
                let resolved=source.resolvingSymlinksInPath()
                guard try resolved.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true else{throw WorkError("Select a file for \(key).")}
                try fm.copyItem(at:resolved,to:dest)
            }
            assetHashes[leaf]=try OpenWork.stream(dest).digest
            archived.assets[key]=URL(fileURLWithPath:leaf,relativeTo:URL(fileURLWithPath:"/"))
            artifacts.append(dest)
        }
        if let observer=basis.observerFile {
            let dest=folder.appendingPathComponent("observer.cmf");try observer.write(to:dest,options:.withoutOverwriting);artifacts.append(dest)
        }
        func subset(_ role:ChartPatchRole,to dest:URL)throws->URL? {
            let rows=Set(partition.roles.indices.filter{partition.roles[$0]==role})
            guard !rows.isEmpty else{return nil}
            try PatchPlan.writeSubset(raw,rows:rows,to:dest);return dest
        }
        let contributors=averageRepeats ? folder.appendingPathComponent("unaveraged-fit.ti3"):input
        let normalize=channels == .rgb && !averageRepeats && recipes.indices.contains{i in
            partition.roles[i] == .fit && recipes[i].rgb.contains{abs(partition.precision.delivered($0)-$0)>1e-7}
        }
        usedOriginalReadings = !averageRepeats && !normalize && partition.fitCount==recipes.count
        if normalize {
            let selected=Set(partition.roles.indices.filter{partition.roles[$0] == .fit})
            try PatchPlan.writeSubset(raw,rows:selected,to:contributors,devicePrecision:partition.precision)
        }else if partition.fitCount==recipes.count{try raw.write(to:contributors,options:.withoutOverwriting)}
        else{_=try subset(.fit,to:contributors)}
        average=averageRepeats ? try FitAverage(contributors:contributors,precision:partition.precision,output:input,run:run):nil
        heldOut=try subset(.holdout,to:folder.appendingPathComponent("same-sheet-holdouts.ti3"))
        controls=try subset(.control,to:folder.appendingPathComponent("printed-controls.ti3"))
        guard try OpenWork.stream(readings).digest==table.sourceDigest else{throw WorkError("The raw readings changed while preparing this revision.")}
        try TargetDestination.validateName(name)
        profile=folder.appendingPathComponent(name).appendingPathExtension("icc");settings=folder.appendingPathComponent("build.json");log=folder.appendingPathComponent("colprof.log")
        // colprof empties an existing output before it reads the mapping source
        guard !fm.fileExists(atPath:profile.path) else{throw WorkError("Choose another profile name. Lightpress uses “"+name+"” for a file in this build.")}
        let flags=try recipe.options(matte:matte,name:name,reference:prepared?.reference.lastPathComponent,imageFlags:prepared?.extraFlags ?? [],basis:basis,spectral:CandidateBuild.spectral(table),channels:channels)
        var receipt:[String:Any]=["executable":tool.path,"arguments":flags,"readings":readings.lastPathComponent,"inputSHA256":try OpenWork.stream(input).digest,
            "recipeVersion":1,"recipe":try JSONSerialization.jsonObject(with:JSONEncoder().encode(archived)),"assetSHA256":assetHashes,"deviceSpace":channels.rawValue]
        receipt["toolVersion"]=usage.components(separatedBy:.newlines).first{$0.contains("Version")}
        referenceSHA256=try prepared.map{try OpenWork.stream($0.reference).digest}
        receipt["referenceSHA256"]=referenceSHA256
        if let mapping,receipt["inputSHA256"] as? String != mapping.expectedFitDigest {throw WorkError("The fitted TI3 differs from the baseline revision.")}
        receipt.merge(prepared?.receipt ?? [:]){_,new in new}
        receipt["usedSpectra"]=usedSpectra
        receipt["measurementMode"]=self.measurementMode
        if usedSpectra {receipt["viewingLight"]=basis.illuminant}
        if let light{receipt["viewingLightSHA256"]=try OpenWork.stream(light).digest}
        receipt["rawSHA256"]=table.sourceDigest;receipt["targetSHA256"]=partition.chartSHA256;receipt["roleManifestSHA256"]=partition.manifestSHA256
        if !partition.subsets.isEmpty {receipt["measuredSubsets"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(partition.subsets))}
        receipt["targetCount"]=partition.targetCount
        let omitted=partition.omittedRows
        if !omitted.isEmpty {
            let id=table.fields.firstIndex(of:"SAMPLE_ID"),location=table.fields.firstIndex(of:"SAMPLE_LOC")
            receipt["omittedPatches"]=omitted.map{i in
                var patch:[String:Any]=["sourceRow":i+1]
                if let id {patch["sampleID"]=table.rows[i][id]}
                if let location {patch["location"]=table.rows[i][location]}
                return patch
            }
        }
        receipt["fitUsesDeliveredCodes"]=normalize || average?.deviceInput != nil && average?.deviceInput != average?.contributors
        receipt["measurementTable"]=1
        receipt["fitCount"]=partition.fitCount;receipt["sameSheetHoldoutCount"]=partition.holdoutCount;receipt["controlCount"]=partition.controlCount
        receipt["refitFromOriginalRoles"]=partition.refitFrom
        receipt["fitRecipesAfterAveraging"]=average?.count
        if let average{receipt["unaveragedFitSHA256"]=try OpenWork.stream(average.contributors).digest}
        let receiptURL=settings
        func save()throws {try JSONSerialization.data(withJSONObject:receipt,options:[.prettyPrinted,.sortedKeys]).write(to:receiptURL,options:.atomic)}
        try save()
        fm.createFile(atPath:log.path,contents:nil)
        let handle=try FileHandle(forWritingTo:log);defer{try? handle.close()}
        let task=Process();task.executableURL=tool;task.arguments=flags;task.currentDirectoryURL=folder
        run.report("Fitting profile with colprof")
        try run.capture(task,to:handle)
        run.report("Checking ICC profile")
        receipt["exitStatus"]=task.terminationStatus
        if task.terminationStatus==0 { receipt["profileSHA256"]=try OpenWork.stream(profile).digest }
        try save()
        guard task.terminationStatus==0 else {
            let output=(try? String(contentsOf:log,encoding:.utf8)) ?? run.progress.output
            throw WorkError(ArgyllFailure.message(task,output:output)+"\nBuild log\n"+log.path)
        }
        _=try WorkICC(profile)
        if recipe.values["P"] != nil {
            artifacts += try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil).filter{$0.lastPathComponent.hasPrefix("gammap_")}
        }
        mappingFiles=artifacts
        run.report("Saving profile and build record")
    }
}
