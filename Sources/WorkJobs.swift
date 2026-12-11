import AppKit

func argyllTool(_ name:String)throws->URL {
    try ArgyllInstallation.current().executable(name)
}

/// The port chosen in Settings › Measuring, kept as the text chartread and spotread list for it: their -c takes a
/// place in that list, and the list is renumbered as devices come and go.
enum InstrumentPort {
    /// The quoted entries listed under '-c listno' in a tool's usage, in order.
    static func listed(in usage:String)->[String] {
        let lines=usage.components(separatedBy:.newlines)
        guard let start=lines.firstIndex(where:{$0.contains("-c listno")}) else{return []}
        var ports=[String]()
        for line in lines[(start+1)...] {
            let entry=line.trimmingCharacters(in:.whitespaces)
            guard let equals=entry.range(of:" = '"),entry.hasSuffix("'"),Int(entry[..<equals.lowerBound]) != nil else{break}
            ports.append(String(entry[equals.upperBound..<entry.index(before:entry.endIndex)]))
        }
        return ports
    }
    /// What `tool -?` prints, stdout and stderr together.
    static func usage(of tool:String)throws->String {
        try usage(at:argyllTool(tool))
    }
    static func usage(at url:URL)throws->String {
        let task=Process(),pipe=Pipe()
        task.executableURL=url;task.arguments=["-?"];task.standardOutput=pipe;task.standardError=pipe
        try task.run()
        let stop=DispatchWorkItem{if task.isRunning{task.terminate()}}
        let force=DispatchWorkItem{if task.isRunning{kill(task.processIdentifier,SIGKILL)}}
        DispatchQueue.global().asyncAfter(deadline:.now()+8,execute:stop)
        DispatchQueue.global().asyncAfter(deadline:.now()+10,execute:force)
        defer{stop.cancel();force.cancel()}
        let data=pipe.fileHandleForReading.readDataToEndOfFile();task.waitUntilExit()
        if task.terminationReason == .uncaughtSignal {throw WorkError("Instrument discovery stopped before Argyll returned its ports. Reconnect the device or retry in Settings.")}
        return String(decoding:data,as:UTF8.self)
    }
    struct Help {
        let executable:URL,text:String
        var ports:[String]{InstrumentPort.listed(in:text)}
        func number(for selection:String?)throws->Int? {
            guard let selection else{return nil}
            guard let index=ports.firstIndex(of:selection) else{throw WorkError("The instrument port “"+selection+"” is unavailable. Connect it or open “Measuring” in “Settings” to choose another port.")}
            return index+1
        }
    }
    /// The stored port's 1-based place in the tool's list now, or nil when none is chosen.
    static func number(of stored:String?,tool:String)throws->Int? {
        guard let stored else{return nil}
        guard let index=listed(in:try usage(of:tool)).firstIndex(of:stored) else{throw WorkError("The instrument port \(stored) is not connected. Connect it or open “Measuring” in “Settings” to choose another port.")}
        return index+1
    }
}

/// A build owns its Argyll child until exit, including the tools used to prepare its inputs.
final class CandidateBuildRun {
    private let lock=NSLock()
    private var child:Process?,stopped=false
    private var stage="Preparing measurements",tail=""
    let started=Date()
    func report(_ phase:String){lock.lock();stage=phase;lock.unlock()}
    var progress:(phase:String,output:String){lock.lock();defer{lock.unlock()};return (stage,tail)}
    func capture(_ task:Process,to handle:FileHandle)throws{
        let pipe=Pipe();task.standardOutput=pipe;task.standardError=pipe
        try start(task)
        while true {
            let data=pipe.fileHandleForReading.availableData
            if data.isEmpty {break}
            do{try handle.write(contentsOf:data)}catch{cancel();try? wait(task);throw error}
            let text=String(decoding:data,as:UTF8.self).replacingOccurrences(of:"\r",with:"\n")
            lock.lock();tail=String((tail+text).suffix(12000));lock.unlock()
        }
        try wait(task)
    }
    var isCancelled:Bool {lock.lock();defer{lock.unlock()};return stopped}
    func check()throws {if isCancelled {throw WorkError("Profile build canceled.")}}
    func cancel(){
        lock.lock();defer{lock.unlock()}
        stopped=true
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
        guard !stopped else{throw WorkError("Profile build canceled.")}
        try task.run();child=task
    }
    func wait(_ task:Process)throws{
        task.waitUntilExit();lock.lock();child=nil;lock.unlock();try check()
    }
}

/// Main-thread ownership continues after colprof exits until its candidate has been archived or discarded.
final class CandidateBuildActivity {
    static let shared=CandidateBuildActivity()
    private var run:CandidateBuildRun?,retryExit:(()->Void)?,asking=false
    private weak var owner:WorkInspector?
    var discardPartial:(()->Void)?
    func begin(_ inspector:WorkInspector)throws->CandidateBuildRun{
        guard run==nil else{throw WorkError("A profile build is already in progress.")}
        let build=CandidateBuildRun();run=build;owner=inspector;return build
    }
    func finish(){
        run=nil;owner=nil;discardPartial=nil
        let retry=retryExit;retryExit=nil
        if let retry {DispatchQueue.main.async(execute:retry)}
    }
    func approveExit(in window:NSWindow,retry:@escaping()->Void)->Bool{
        guard let run else{return true}
        guard !asking,retryExit==nil else{return false}
        asking=true
        let alert=NSAlert();alert.messageText="A profile build is in progress"
        alert.informativeText="Wait for the candidate to finish saving, or cancel the build and close the workspace."
        alert.addButton(withTitle:"Keep Working");alert.addButton(withTitle:"Cancel Build and Close")
        let parent=owner?.window ?? window
        alert.beginSheetModal(for:parent.attachedSheet ?? parent){choice in
            self.asking=false
            guard choice == .alertSecondButtonReturn else{return}
            guard self.run===run else{retry();return}
            self.retryExit=retry;run.cancel();self.owner?.job?.cancel();self.discardPartial?()
        }
        return false
    }
}

struct CandidateBuild {
    static let mappingReferenceDigest="304f569a83c1e5eddaddac54e99ed03339333db013738bb499ab64f049887e28"
    let folder:URL, settings:URL, log:URL, profile:URL
    let fittedReadings:URL,heldOut:URL?,controls:URL?,plan:PatchPlan,mapping:MappingExperiment?,mappingFiles:[URL]
    let average:FitAverage?
    /// `light` is the measured light's spectrum as colprof read it, beside the readings; nil for a named light.
    let basis:ProfileBasis, light:URL?
    /// colprof's -i and -o apply only to spectral readings, and it refuses them on a TI3 that lacks SPECTRAL_BANDS or SPEC_ columns.
    static func spectral(_ table:WorkTable)->Bool {table.metadata["SPECTRAL_BANDS"] != nil && table.fields.contains{$0.hasPrefix("SPEC_")}}
    init(_ readings:URL,reference:URL?,matte:Bool,name:String,folder:URL,patches:PatchPlan?=nil,mapping:MappingExperiment?=nil,averageRepeats:Bool=false,basis:ProfileBasis = .standard,recipe:PrinterBuildRecipe=PrinterBuildRecipe(),toolUsage:String?=nil,run:CandidateBuildRun=CandidateBuildRun())throws {
        try run.check()
        self.folder=folder
        self.mapping=mapping
        var viewingBasis=basis
        viewingBasis.fwa=recipe.values["f"];viewingBasis.fwaFile=nil
        if let spectrum=recipe.assets["fSpectrum"]{viewingBasis.fwa=spectrum.lastPathComponent;viewingBasis.fwaFile=try Data(contentsOf:spectrum)}
        self.basis=viewingBasis
        let fm=FileManager.default
        let table=try WorkTable.read(readings).first
        guard let table,let channels=PrinterChannels(table),let columns=ColumnMap.standard(table) else {throw WorkError("Choose an RGB, CMY or CMYK printer TI3 with measured Lab or XYZ.")}
        // Every build passes through here, so this is where readings that were never measured are turned away.
        guard !table.simulated else{throw WorkError(SimulatedInstrument.refusal)}
        if !CandidateBuild.spectral(table) {
            guard basis == .standard else{throw WorkError("These readings hold no spectra, so they can only be built from their values as recorded.")}
            try table.require(basis)
        }
        let recipes=try columns.samples(table)
        guard !recipes.isEmpty else{throw WorkError("The TI3 has no measured patches.")}
        let partition=patches ?? PatchPlan(roles:Array(repeating:.fit,count:recipes.count))
        guard partition.individualCutOf<=1 else{throw WorkError("Use Build from all cuts in the project to fit the complete characterization target.")}
        guard partition.readingsSHA256.map({$0==table.sourceDigest}) ?? true else{throw WorkError("The measured TI3 changed since its patch membership was checked.")}
        guard partition.roles.count==recipes.count,partition.fitCount>0 else{throw WorkError("No fit-eligible observations. Use a characterization chart to build.")}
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
            guard let reference else{throw WorkError("Choose the gamut mapping source profile.")}
            prepared=try MappingExperiment.prepare(reference:reference,experiment:mapping,folder:folder,allowAlternate:recipe.source != "Adobe RGB (1998)",run:run)
        }else{prepared=nil}
        var artifacts=prepared?.files ?? [],assetHashes=[String:String](),archived=recipe
        for (key,source) in recipe.assets {
            guard let leaf=recipe.assetName(key) else{continue}
            let dest=folder.appendingPathComponent(leaf)
            try fm.copyItem(at:source,to:dest)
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
            try PatchPlan.writeSubset(readings,rows:rows,to:dest);return dest
        }
        let contributors=averageRepeats ? folder.appendingPathComponent("unaveraged-fit.ti3"):input
        if partition.fitCount==recipes.count{try fm.copyItem(at:readings,to:contributors)}
        else{_=try subset(.fit,to:contributors)}
        average=averageRepeats ? try FitAverage(contributors:contributors,precision:partition.precision,output:input,run:run):nil
        heldOut=try subset(.holdout,to:folder.appendingPathComponent("same-sheet-holdouts.ti3"))
        controls=try subset(.control,to:folder.appendingPathComponent("printed-controls.ti3"))
        guard try OpenWork.stream(readings).digest==table.sourceDigest else{throw WorkError("The raw readings changed while preparing this revision.")}
        try TargetDestination.validateName(name)
        profile=folder.appendingPathComponent(name).appendingPathExtension("icc");settings=folder.appendingPathComponent("build.json");log=folder.appendingPathComponent("colprof.log")
        let flags=try recipe.options(matte:matte,name:name,reference:prepared?.reference.lastPathComponent,imageFlags:prepared?.extraFlags ?? [],basis:basis,spectral:CandidateBuild.spectral(table),channels:channels)
        var receipt:[String:Any]=["executable":tool.path,"arguments":flags,"readings":readings.lastPathComponent,"inputSHA256":try OpenWork.stream(input).digest,
            "recipeVersion":1,"recipe":try JSONSerialization.jsonObject(with:JSONEncoder().encode(archived)),"assetSHA256":assetHashes,"deviceSpace":channels.rawValue]
        receipt["toolVersion"]=usage.components(separatedBy:.newlines).first{$0.contains("Version")}
        if let ref=prepared?.reference {receipt["referenceSHA256"]=try OpenWork.stream(ref).digest}
        if let mapping,receipt["inputSHA256"] as? String != mapping.expectedFitDigest {throw WorkError("The fitted TI3 differs from the baseline revision.")}
        receipt.merge(prepared?.receipt ?? [:]){_,new in new}
        if CandidateBuild.spectral(table) {receipt["viewingLight"]=basis.illuminant}
        if let light{receipt["viewingLightSHA256"]=try OpenWork.stream(light).digest}
        receipt["rawSHA256"]=table.sourceDigest;receipt["targetSHA256"]=partition.chartSHA256;receipt["roleManifestSHA256"]=partition.manifestSHA256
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
        run.report("Verifying ICC")
        receipt["exitStatus"]=task.terminationStatus
        if task.terminationStatus==0 { receipt["profileSHA256"]=try OpenWork.stream(profile).digest }
        try save()
        guard task.terminationStatus==0 else {
            let reason=(try? String(contentsOf:log,encoding:.utf8))?.components(separatedBy:.newlines).first(where:{$0.contains("Error")})
            throw WorkError((reason ?? "colprof exited with status \(task.terminationStatus).")+" See \(log.path).")
        }
        _=try WorkICC(profile)
        if recipe.values["P"] != nil {
            artifacts += try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil).filter{$0.lastPathComponent.hasPrefix("gammap_")}
        }
        mappingFiles=artifacts
        run.report("Saving build and receipt")
    }
}
