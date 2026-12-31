import Foundation

func warmPaperICC(_ root:URL,distinctIntents:Bool=false,channels:PrinterChannels = .rgb)throws->(URL,WorkTable) {
    let model=channels.rawValue
    let base=root.appendingPathComponent(channels == .rgb ? "Warm":"Warm"+model)
    let ti3=base.appendingPathExtension("ti3")
    var rows=[String]()
    for k in 0...(channels == .cmyk ? 4:0) {
      for r in 0...4 {for g in 0...4 {for b in 0...4 {
        let rgb=[r,g,b].map{Double($0)/4}
        var device=channels == .rgb ? rgb:rgb.map{1-$0}
        if channels == .cmyk {device.append(Double(k)/4)}
        let v=rgb.map{pow($0,2.2)*0.988*(1-Double(k)*0.24)+0.012}
        let x=0.88*(43.6*v[0]+38.5*v[1]+14.32*v[2])
        let y=0.88*(22.2*v[0]+71.7*v[1]+6.1*v[2])
        let z=0.77*(1.4*v[0]+9.7*v[1]+71.39*v[2])
        let fields=device.map{$0*100}+[x,y,z]
        rows.append(String(rows.count+1)+" "+fields.map{String($0)}.joined(separator:" "))
      }}}
    }
    let names=model.map{model+"_"+String($0)}.joined(separator:" ")
    let text="""
    CTI3
    DESCRIPTOR "Warm stock"
    DEVICE_CLASS "OUTPUT"
    COLOR_REP "\(model)_XYZ"
    NUMBER_OF_FIELDS \(model.count+4)
    BEGIN_DATA_FORMAT
    SAMPLE_ID \(names) XYZ_X XYZ_Y XYZ_Z
    END_DATA_FORMAT
    NUMBER_OF_SETS \(rows.count)
    BEGIN_DATA
    \(rows.joined(separator:"\n"))
    END_DATA

    """
    try Data(text.utf8).write(to:ti3)
    let tool=Process(),pipe=Pipe()
    tool.executableURL=try argyllTool("colprof")
    let flags=distinctIntents ? ["-bl","-s","30"]:(channels == .cmyk ? ["-nc"]:[])
    tool.currentDirectoryURL=root;tool.arguments=["-ql","-al"]+flags+["-D","Warm paper",base.lastPathComponent]
    tool.standardOutput=pipe;tool.standardError=pipe
    try tool.run()
    let log=pipe.fileHandleForReading.readDataToEndOfFile()
    tool.waitUntilExit()
    guard tool.terminationStatus==0,let table=try WorkTable.read(ti3).first else{
        throw WorkError("Could not create a warm-paper ICC. "+String(decoding:log,as:UTF8.self))
    }
    return (base.appendingPathExtension("icc"),table)
}

func verifySavedBuildLookup(in root:URL)throws {
    let fm=FileManager.default
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    let folder=root.appendingPathComponent(UUID().uuidString+".lightpresswork")
    var input=OpenWork(record:WorkRecord(name:"Saved build",project:UUID()))
    let printer=input.add(root.appendingPathComponent("Printer.icc")),source=input.add(root.appendingPathComponent("Source.ti3"))
    let receipt=input.add(root.appendingPathComponent("build.json")),reference=input.add(root.appendingPathComponent("Reference.icc"))
    let lines=["CTI3","DEVICE_CLASS OUTPUT","COLOR_REP RGB_XYZ","NUMBER_OF_FIELDS 7","BEGIN_DATA_FORMAT",
               "SAMPLE_ID RGB_R RGB_G RGB_B XYZ_X XYZ_Y XYZ_Z","END_DATA_FORMAT","NUMBER_OF_SETS 1","BEGIN_DATA","1 100 100 100 90 96 85","END_DATA",""]
    try Data("Profile bytes".utf8).write(to:input.url(printer))
    try Data("Reference bytes".utf8).write(to:input.url(reference))
    try Data(lines.joined(separator:"\n").utf8).write(to:input.url(source))
    let settings:[String:Any]=["arguments":["-Zm"],"profileSHA256":try OpenWork.stream(input.url(printer)).digest,
                               "rawSHA256":try OpenWork.stream(input.url(source)).digest,"referenceSHA256":try OpenWork.stream(input.url(reference)).digest]
    try JSONSerialization.data(withJSONObject:settings).write(to:input.url(receipt))
    input.depend(printer,on:[source,receipt,reference])
    input.record.buildInputs[printer.id.uuidString]=source.id
    try input.keep(to:folder,staging:root.appendingPathComponent("Staging"),progress:Progress())
    let url=OpenWork.ownedMember(printer,folder),progress=Progress(totalUnitCount:-1)
    let log=TaskJournal("Rebuild",cancellation:progress)
    var profile=CatalogProfile(url:url,name:"Printer",source:.project,origin:"Saved build",purpose:"Printer output",space:"RGB",version:"4",
                               digest:try OpenWork.stream(url).digest,occurrence:printer.id,built:true,projectID:input.record.project)
    let setup=try Explorer.savedBuild(profile,in:[root],journal:log)
    try setup.requireCurrent()
    guard setup.profile.id==printer.id,setup.source.id==source.id,setup.tables.first?.rows.count==1,setup.draft.medium=="Matte",
          setup.draft.reference==OpenWork.ownedMember(reference,folder),progress.completedUnitCount==4,
          log.view().active,log.view().tail.contains("4 of 4") else{throw WorkError("Rebuild lost its input or stopped reporting before Build setup.")}
    profile.projectID=UUID()
    guard (try? Explorer.savedBuild(profile,in:[root],journal:log))==nil else{throw WorkError("Rebuild accepted an occurrence from another project.")}
    profile.projectID=input.record.project
    progress.cancel()
    do {
        _=try Explorer.savedBuild(profile,in:[root],journal:log)
        throw WorkError("A canceled rebuild still opened the saved settings.")
    }catch is FileOperationCancelled {}
    let measurements=OpenWork.ownedMember(source,folder)
    try Data("Different readings".utf8).write(to:measurements,options:.atomic)
    guard (try? setup.requireCurrent())==nil else{throw WorkError("Build setup ignored a change after verification.")}
    guard (try? Explorer.savedBuild(profile,in:[root],journal:TaskJournal("Changed input")))==nil else{
        throw WorkError("Rebuild accepted a modified package member.")
    }
}

func verifyProfileIdentity(in root:URL)throws {
    func verify(_ ok:Bool,_ problem:String)throws{if !ok {throw WorkError("Profiles · "+problem)}}
    let fm=FileManager.default
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    let partial=root.appendingPathComponent("Incomplete.icc"),invalid=root.appendingPathComponent("Other.icm")
    try Data(repeating:0,count:31).write(to:partial)
    try Data(repeating:0,count:132).write(to:invalid)
    let issues=TaskJournal("Importing profiles")
    let skipped=ProfileLibraryImport([partial,invalid],ownership:.copy,packages:[],journal:issues)
    try verify(skipped.skipped==[partial,invalid] && [partial.path,"31 bytes",invalid.path,"ICC signature"].allSatisfy{issues.view().tail.contains($0)},
               "The skipped ICC profiles lost their paths or individual causes.")
    try verifySavedBuildLookup(in:root.appendingPathComponent("Rebuild"))
    let (url,table)=try warmPaperICC(root)
    guard let original=ProfileCatalog.entry(url,source:.project,origin:"First"),let map=ColumnMap.standard(table) else{
        throw WorkError("The printer profile or measurements could not be loaded.")
    }
    let icc=try WorkICC(url),samples=try map.samples(table)
    try icc.requireRGBChart()
    for model in [PrinterChannels.cmy,.cmyk] {
        let (file,measurements)=try warmPaperICC(root,channels:model)
        let ink=try WorkICC(file)
        guard let profile=ProfileCatalog.entry(file,source:.imported,origin:"Test"),
              let columns=ColumnMap.standard(measurements),PrinterChannels(measurements)==model,
              (ink.training != nil)==(model == .cmy) else{throw WorkError("Missing "+model.rawValue+" validation fixture.")}
        try verify(ProfileTool.validate.unavailable(profile)==nil && ProfileTool.refine.unavailable(profile) != nil,
                   model.rawValue+" picker offered the wrong tool")
        try verify((try? ink.requireRGBChart())==nil && (try? ProfileCheck(ink,table:table,mapping:map))==nil,
                   model.rawValue+" accepted an RGB chart or the wrong readings")
        try verify(try ProfileCheck(ink,table:measurements,mapping:columns).rows.count==measurements.rows.count,
                   "Validate lost matching "+model.rawValue+" measurements")
    }
    do {
        let packageID=UUID(),folder=root.appendingPathComponent(packageID.uuidString+".lightpresswork")
        var input=OpenWork(record:WorkRecord(name:"Saved revision",project:UUID()))
        let file=input.add(url),journal=TaskJournal("Registration")
        try input.keep(to:folder,staging:root.appendingPathComponent("Registration stage"),progress:Progress())
        let ready=try LibraryRegistration(in:folder,expected:input.record,journal:journal)
        let revisions=try ready.revisions()
        try verify(revisions.count==1 && revisions[0].occurrence==file.id && revisions[0].keptWork==packageID &&
                   revisions[0].title==icc.name && journal.view().phase.contains(file.name),"A saved profile lost its occurrence, name or verification stage.")
        var other=input.record;other.project=UUID()
        try verify((try? LibraryRegistration(in:folder,expected:other))==nil,"An unrelated project claimed the saved revision.")
        var stale=input.record;stale.files[0].digest=String(repeating:"0",count:64)
        try verify((try? LibraryRegistration(in:folder,expected:stale))==nil,"The saved revision did not match the selected ICC.")
        let manifest=folder.appendingPathComponent("work.json")
        try Data(contentsOf:manifest).write(to:manifest,options:.atomic)
        try verify((try? ready.revisions())==nil,"Registration accepted a replaced manifest.")
        let retry=try LibraryRegistration(in:folder,expected:input.record)
        let member=OpenWork.ownedMember(file,folder)
        try fm.removeItem(at:member)
        try Data("Changed after verification".utf8).write(to:member)
        try verify((try? retry.revisions())==nil,"Registration accepted a replaced ICC.")
    }
    let rows=try ProfileCheck(icc,table:table,mapping:map).rows
    var whiteError=Double.infinity
    for row in rows {
        let rgb=samples[row.index].rgb
        let predicted=try icc.spotPrediction(rgb,bases:[.standard])
        try verify(workDE00(predicted,row.predicted)<0.001,"Spot and Validate disagree at row \(row.index).")
        if rgb==[1,1,1] {whiteError=workDE00(predicted,row.measured)}
    }
    try verify(whiteError<1 && (try icc.predict([1,1,1])).first.map{workDE00($0,samples.last!.lab)>5}==true,"The fixture did not distinguish paper-relative and measured white.")
    try verify((try? icc.spotPrediction([1,1,1],bases:[.init(illuminant:"D65",observer:"1931_2")]))==nil,"Non-D50 comparison reached Spot.")
    let fit=RevisionFit.Cache()
    let slot=root.appendingPathComponent("Restored.icc")
    let stored=RevisionFit(file:slot,digest:icc.digest,basis:.standard,requiresReceipt:true)
    try verify(stored.cells(using:fit)[0]=="Unavailable","A missing profile was treated as an empty fit.")
    try fm.copyItem(at:url,to:slot)
    let shown=stored.cells(using:fit)
    try verify(shown[0]=="125" && Double(shown[1]) != nil,"Restoration did not recover fit statistics. \(shown)")
    let wrong=RevisionFit(file:slot,digest:String(repeating:"0",count:64),basis:.standard,requiresReceipt:true)
    try verify(wrong.cells(using:fit)[0]=="ICC changed","A replacement reused a cached fit.")
    let basis=ProfileBasis(illuminant:"D65",observer:"1931_2")
    let changed=RevisionFit(file:slot,digest:icc.digest,basis:basis,requiresReceipt:true)
    try verify(changed.cells(using:fit) != shown && stored.cells(using:fit)==shown,"The comparison basis was ignored.")
    var live=OpenWork(record:WorkRecord(name:"Live"))
    _=live.add(slot)
    let watched=ComparisonFiles(live)
    try verify(watched.current,"Fresh evidence looks stale.")
    try Data(contentsOf:url).write(to:slot,options:.atomic)
    try verify(!watched.current,"An in-flight job did not notice an atomic ICC replacement.")
    var current=ProfileProject(id:UUID())
    let session=UUID(),permanent=UUID()
    current.validationProfileID=session;current.refineProfileID=permanent
    current.revisions=[.init(id:permanent,name:"Saved.icc",added:Date())]
    current.refinementCharts=[session.uuidString:"temp",permanent.uuidString:"saved"]
    current.discardUnknownProfileSelections()
    try verify(current.validationProfileID==nil && current.refineProfileID==permanent && current.refinementCharts==[permanent.uuidString:"saved"],"A session choice outlived its file or displaced a saved revision.")
    let printID=UUID(),reading=UUID().uuidString
    current.printJobs=[.init(id:printID,printed:Date(),targetSHA256:"A",name:"Print 1",condition:["paperName":"Matte"],pages:[],inspection:"")]
    let before=ProfileEvidence(current)
    current.confirmedPrints=[reading:printID]
    let identified=ProfileEvidence(current)
    try verify(before != identified,"Identifying a print did not invalidate validation evidence.")
    current.printJobs?[0].condition["paperName"]="Gloss"
    try verify(identified != ProfileEvidence(current),"An edit to an existing print did not invalidate the result.")
    let edited=ProfileEvidence(current)
    current.confirmedPrints=nil
    try verify(edited != ProfileEvidence(current),"Clearing a print identification retained the old review.")
    let owner=root.appendingPathComponent("Borrowed project.json")
    try JSONEncoder().encode(current).write(to:owner)
    let borrowedEvidence=ProfileEvidence(current,owner:owner)
    try JSONEncoder().encode(ProfileProject(id:UUID())).write(to:owner,options:.atomic)
    try verify(borrowedEvidence != ProfileEvidence(current,owner:owner),"Refine kept the previous owner's print after a source change.")
    do {
        let folder=root.appendingPathComponent(UUID().uuidString+".lightpresswork")
        var input=OpenWork(record:WorkRecord(name:"Check",project:current.id))
        let profile=input.add(url),readings=input.add(url.deletingPathExtension().appendingPathExtension("ti3"))
        input.record.a=profile.id;input.record.evidence=readings.id;input.record.checked=Date()
        try input.keep(to:folder,staging:root.appendingPathComponent("Check stage"),progress:Progress())
        let saved=try LibraryRegistration(in:folder,expected:input.record)
        let listed=try fm.contentsOfDirectory(at:root,includingPropertiesForKeys:nil).filter{$0.lastPathComponent==folder.lastPathComponent}
            .map{root.appendingPathComponent($0.lastPathComponent)}
        let refreshed=ProfileEvidence(current,packages:listed)
        var pending=ProfileEvidence(current)
        try verify(pending != refreshed,"An unregistered check appeared in History.")
        pending.includeSavedCheck(saved)
        try verify(pending==refreshed,"Registration replaced the inspector before its saved date appeared.")
        var changed=current;changed.condition["ink"]="Other ink"
        try verify(pending != ProfileEvidence(changed,packages:listed),"Saving a check hid a change to the print condition.")
        let manifest=folder.appendingPathComponent("work.json")
        try Data(contentsOf:manifest).write(to:manifest,options:.atomic)
        try verify(pending != ProfileEvidence(current,packages:listed),"Saving a check hid a replaced package record.")
    }
    print("Verified ICC restoration, basis, receipt, live evidence and temporary profile choices.")
    let installation=ProfileInstallation(root:root.appendingPathComponent("ColorSync fixture"))
    let installLog=TaskJournal("Install"),removeLog=TaskJournal("Uninstall")
    let occupied=installation.root.appendingPathComponent(original.digest+".icc")
    try fm.createDirectory(at:installation.root,withIntermediateDirectories:true)
    for replace in [{try Data("changed".utf8).write(to:occupied)},
                    {try fm.createSymbolicLink(at:occupied,withDestinationURL:root.appendingPathComponent("Missing.icc"))}] {
        try replace()
        var reason=""
        do{_=try installation.install(original)}catch{reason=failureDetail(error)}
        try verify(reason.contains("Move “"+occupied.lastPathComponent+"” to the Trash") && reason.contains(occupied.path),"A changed installed copy did not say how to replace it · "+reason)
        try verify((try? fm.attributesOfItem(atPath:occupied.path)) != nil,"Installing removed a file that Lightpress did not write.")
        try fm.removeItem(at:occupied)
    }
    let checkedCopy=try installation.installAndVerify(original,journal:installLog),installed=checkedCopy.url
    try verify(installLog.view().phase=="Verifying the installed copy" && installLog.view().active &&
               installation.scannedCopy(original,in:[checkedCopy])==installed && installation.scannedCopy(original,in:[original])==nil,
               "The menu confused a matching library profile with the verified installation.")
    var rowsInCatalog=[CatalogProfile](),projects=[ProfileProject](),entries=[ImportedFileEntry](),folders=[URL]()
    for name in ["First","Second"] {
        var p=ProfileProject(id:UUID(),name:name),work=OpenWork(record:WorkRecord(name:name))
        work.record.project=p.id
        let file=work.add(installed)
        let folder=root.appendingPathComponent(name+".lightpresswork")
        try work.keep(to:folder,staging:root.appendingPathComponent(".writing-"+name),progress:Progress(),ownership:.link)
        let saved=try OpenWork.package(folder)
        var profile=original;profile.url=installed;profile.occurrence=file.id;profile.projectID=p.id
        p.revisions=[ProjectRevision(id:UUID(),name:file.name,added:Date(),occurrence:file.id,importedSHA256:original.digest)]
        try verify(saved.record.listsProfile(file),"An explicit ICC import was hidden.")
        var validation=saved.record;validation.checked=Date()
        try verify(!validation.listsProfile(file),"Validation promoted a borrowed profile.")
        validation.checked=nil;validation.buildInputs=[UUID().uuidString:UUID()]
        try verify(!validation.listsProfile(file),"Mapping source became the current revision.")
        entries+=ImportedFileEntry.entries(saved.record,source:.library(folder),project:p.id,location:name){OpenWork.ownedMember($0,folder)}
        rowsInCatalog.append(profile);projects.append(p);folders.append(folder)
    }
    for order in [rowsInCatalog,Array(rowsInCatalog.reversed())] {
        let list=ProfileCatalog.distinct(order+order)
        try verify(list.count==2 && ProfileCatalog.matchingIndex(in:list,url:installed,occurrence:nil)==nil,"An ambiguous legacy path selected a revision.")
        for (index,item) in order.enumerated() {
            let resolved=item.revision(in:projects){_,_ in installed}
            try verify(resolved?.project.id==item.projectID && resolved?.revision.occurrence==item.occurrence,"The wrong project owns this check.")
            try verify(ProfileCatalog.matchingIndex(in:list,url:installed,occurrence:item.occurrence,project:item.projectID)==index,"Rescan lost the chosen link.")
            try verify(ProfileCatalog.matchingIndex(in:list,url:installed,occurrence:item.occurrence,project:order[1-index].projectID)==nil,"An ID miss fell back to another project.")
        }
    }
    let names=Dictionary(uniqueKeysWithValues:projects.map{($0.id,$0.title)})
    LinkedAsset.index(entries,projectNames:names,unavailable:[])
    LinkedAsset.index(Array(entries.prefix(1)),projectNames:names,unavailable:[projects[1].id])
    let uses=LinkedAsset.blockingUses(of:[installed])
    try verify(uses==["First","Second"],"Missing or offline ICC link disappeared.")
    var removed=false
    do{try installation.uninstall(original,trash:{_ in removed=true})}catch{}
    try verify(!removed,"An installation still in use could be removed.")
    for entry in entries {try LinkedAsset.Copy([entry]).commit(progress:Progress())}
    LinkedAsset.index(entries,projectNames:names,unavailable:[])
    try installation.uninstall(original,journal:removeLog,trash:{try fm.moveItem(at:$0,to:root.appendingPathComponent("Uninstalled.icc"))})
    try verify(removeLog.view().tail.contains("Checking the installed copy") && removeLog.view().active && installation.installed(original)==nil,
               "Removing the installation lost the link check or finished before refreshing the profile row.")
    for folder in folders {
        let saved=try OpenWork.package(folder)
        guard let file=saved.record.files.first else{throw WorkError("Lost the project copy.")}
        try verify(try OpenWork.stream(saved.url(file)).digest==icc.digest,"A collected ICC depended on the removed installation.")
    }
    print("Verified two links in both orders, offline dependencies, independent copies, check-only evidence and \(rows.count) warm-stock predictions. White error \(String(format:"%.3f",whiteError)) ΔE00.")
}
