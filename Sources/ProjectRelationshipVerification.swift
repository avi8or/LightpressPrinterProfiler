import Foundation

private func verifyOverviewFacts()throws {
    typealias Facts=ProjectOverviewFacts
    let maker=Facts.setup(["printerMake":"Shop"])
    let empty=Facts.setup(["printerModel":"Unknown","paperName":"?"])
    let full=Facts.setup(["printerModel":"Studio","paperName":"Smooth","baseMedium":"Matte",
                          "qualitySetting":"High","colorBypass":"Off"])
    let steps=Facts.stages(goal:.create,names:Array(repeating:("Step",""),count:11),condition:maker.complete,target:false,
                           printed:false,readChart:(false,nil),hasSavedCheck:false,refined:false,revisions:0,setupDetail:maker.partial)
    guard !maker.complete,!empty.complete,empty.summary=="Not recorded",full.complete,full.partial==nil,
          steps.first?.word.contains("Partly done")==true,steps.first?.word.contains("Color correction")==true else{
        throw WorkError("A partial print setup counted as complete or didn’t explain what was missing.")
    }
    let partial=Facts.setup(["printerModel":"Navigation printer","paperName":"Navigation paper"])
    for measured in [false,true] {
        let stages=Facts.stages(goal:.create,names:Array(repeating:("Step",""),count:11),condition:partial.complete,target:measured,
            printed:false,readChart:(measured,nil),hasSavedCheck:measured,refined:false,revisions:measured ? 2:0,setupDetail:partial.partial)
        let overview=Facts(title:"Overview",goal:.create,completed:false,standing:[],stages:stages,events:[])
        guard overview.next?.stage==0,overview.next?.word.hasPrefix("Partly done · Missing ")==true,
              overview.caption==(measured ? "Steps · 2 of 4 required steps":"Steps · 0 of 4 required steps"),
              stages.first(where:{$0.stage==5})?.done==false,stages.first(where:{$0.stage==6})?.done==measured else{
            throw WorkError("A partial setup or imported revision skipped a required project step.")
        }
    }
    func spot(_ index:Int,_ time:TimeInterval)->SpotCheck {
        let id=UUID(uuidString:"00000000-0000-4000-8000-00000000000"+String(index))!
        return SpotCheck(id:id,date:Date(timeIntervalSince1970:time),file:"read.csv",condition:"M1",
                         patches:1,mean:Double(index),largest:Double(index),largestPatch:"White")
    }
    let old=spot(1,1),new=spot(2,3),tie=spot(3,3),middle=Date(timeIntervalSince1970:2)
    let recent=Facts.latestCheck(spots:[new,old],readings:[(middle,"Middle")])
    let undated=Facts.latestCheck(spots:[],readings:[(nil,"Zulu"),(nil,"Alpha")])
    guard recent==Facts.latestCheck(spots:[new],readings:[]),
          Facts.latestCheck(spots:[old],readings:[(middle,"Middle")]).hasSuffix("Middle"),
          Facts.latestCheck(spots:[tie,new],readings:[(tie.date,"Middle")])==Facts.latestCheck(spots:[tie],readings:[]),
          undated.contains("date not recorded"),undated.hasSuffix("Zulu") else{throw WorkError("The latest check followed merge order.")}
}

private func verifyProjectProfiles()throws {
    func revision()->ProjectRevision {
        ProjectRevision(id:UUID(),name:"Same.icc",added:Date(),occurrence:UUID(),profileDescription:"Same",importedSHA256:String(repeating:"a",count:64))
    }
    func reopen(_ project:ProfileProject)throws->ProfileProject {
        try LoadedProject(ProjectRecordIssue.decode(JSONEncoder().encode(project))).project
    }
    let a=revision(),b=revision(),c=revision(),d=revision(),sibling=revision()
    var old=ProfileProject(id:UUID())
    old.revisions=[a,b];old.validationProfileID=a.id;old.refineProfileID=b.id
    var legacy=try reopen(old)
    guard legacy.profileHistory==nil,legacy.revisions==[a,b],legacy.currentProfile==b,
          legacy.profileGroups.map(\.id)==[a.id,b.id],legacy.profileGroup(for:b)?.next==3,
          legacy.profileLabel(a)=="Same · r1",legacy.profileLabel(b)=="Same 2 · r2" else{
        throw WorkError("Legacy profile identities, numbering or the monitored revision changed on open.")
    }
    try legacy.appendProfile(sibling,to:nil,named:"same")
    legacy=try reopen(legacy)
    guard legacy.currentProfile==b,legacy.profileLabel(sibling)=="same 3 · r1",
          legacy.validationProfileID==a.id,legacy.refineProfileID==b.id else{
        throw WorkError("Adding a profile changed a legacy selection or combined matching names.")
    }
    var p=ProfileProject(id:UUID())
    try p.appendProfile(a,to:nil,named:"Standard")
    let standard=p.profileGroups[0].id
    try p.appendProfile(b,to:standard,named:"")
    try p.appendProfile(c,to:standard,named:"")
    guard p.currentProfile==nil else{throw WorkError("A new project chose a current profile automatically.")}
    p.setCurrentProfile(c.id);p.validationProfileID=a.id;p.refineProfileID=b.id
    try p.appendProfile(sibling,to:nil,named:"Measured white")
    let before=p
    guard (try? p.appendProfile(d,to:UUID(),named:"Expired"))==nil,p==before else{
        throw WorkError("A missing profile accepted a revision or consumed a revision number.")
    }
    try p.appendProfile(d,to:standard,named:"")
    p=try reopen(p)
    guard p.currentProfile==c,p.validationProfileID==a.id,p.refineProfileID==b.id,
          p.profileLabel(c)=="Standard · r3",p.profileLabel(d)=="Standard · r4",
          p.profileLabel(sibling)=="Measured white · r1",p.comparisonProfiles==[c,d] else{
        throw WorkError("A sibling or later revision changed the current profile, its history or tool selections.")
    }
    var incoming=ProfileProject(id:UUID())
    let incomingA=revision(),incomingB=revision()
    try incoming.appendProfile(incomingA,to:nil,named:"Standard")
    try incoming.appendProfile(incomingB,to:incoming.profileGroups.first?.id,named:"")
    incoming.setCurrentProfile(incomingB.id)
    try p.carryProfiles(incoming.revisions,groups:incoming.profileGroups)
    guard p.currentProfile==c,p.profileLabel(incomingB)=="Standard 2 · r2",p.profileGroups.count==3 else{
        throw WorkError("Current Work replaced the destination selection or lost a profile’s own revisions.")
    }
    p.removeProjectProfiles([c.id,d.id])
    p=try reopen(p)
    guard p.currentProfile==nil,p.profileGroup(for:a)?.next==5,p.profileLabel(b)=="Standard · r2",
          p.validationProfileID==a.id,p.refineProfileID==b.id else{
        throw WorkError("Removing the current profile promoted a different revision or reset a counter.")
    }
    p.profileHistory?.groups[0].revisions[b.id]=1
    guard (try? reopen(p))==nil else{throw WorkError("A conflicting profile revision number was accepted.")}
}

func verifyProjectRelationships(in root:URL)throws {
    try verifyProjectProfiles()
    try verifyOverviewFacts()
    let fm=FileManager.default
    let folder=root.appendingPathComponent(UUID().uuidString)
    let destination=folder.appendingPathComponent("Destination/Readings")
    var p=ProfileProject(id:UUID()), other=ProfileProject(id:UUID())
    p.name="Metallic";other.name="Matte"
    p.condition=["printerModel":"Inkjet","paperName":"Metallic"];other.condition=["printerModel":"Inkjet","paperName":"Matte"]
    func check(_ success:Bool,_ reason:String)throws {if !success {throw WorkError("Project relationships · "+reason)}}
    func member(_ name:String,_ text:String)throws->(WorkFile,URL) {
        var file=WorkFile(id:UUID(),path:name)
        let url=OpenWork.member(file,folder)
        try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data(text.utf8).write(to:url)
        file.digest=try OpenWork.stream(url).digest
        return (file,url)
    }
    let chart=try member("Trial.ti2","CTI2\nNUMBER_OF_FIELDS 5\nBEGIN_DATA_FORMAT\nSAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 2\nBEGIN_DATA\n1 A1 0 0 0\n2 A2 100 100 100\nEND_DATA\n")
    let page=try member("Trial.tif","printable page")
    let raw=try member("Trial.ti3","CTI3\nDEVICE_CLASS OUTPUT\nMEASUREMENT_CONDITION M1\nNUMBER_OF_FIELDS 8\nBEGIN_DATA_FORMAT\nSAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 2\nBEGIN_DATA\n1 A1 0 0 0 15 0 1\n2 A2 100 100 100 94 1 1\nEND_DATA\n")
    let target=try ProjectMeasurements.Input(chart.0,chart.1),reading=try ProjectMeasurements.Input(raw.0,raw.1)
    try verifyNativeLinkedFiles(in:root.appendingPathComponent("Native links"),target:chart.1)
    try verifyNativeOccurrence(in:root.appendingPathComponent("Offline copy"),reading:raw.0,source:raw.1)
    var invalid=target.table
    for blank in [""," "," \t"] {
        invalid.rows[0][0]=blank
        try check((try? ProjectChart(file:chart.0,chart:invalid))==nil,"a blank patch identifier was accepted")
    }
    invalid.rows[0][0]="neutral-01"
    _=try ProjectChart(file:chart.0,chart:invalid)
    var opaque=reading.table;opaque.rows[0][0]="neutral-01"
    try ProjectChart.check(opaque,against:invalid)
    var record=try ProjectChart(file:chart.0,chart:target.table)
    var imported=raw.0
    imported.readingInfo = .init(reading.table)
    try record.importReadings(imported,table:reading.table,folder:folder)
    p.chart=record;p.chartCompanions=[page.0]
    let hash=chart.0.digest!
    try check(!ImportRemoval.dependencies(removing:[chart.1],from:[(p,folder)],packages:[]).isEmpty,"a retained reading lost its directly assigned chart")
    try check(ImportRemoval.dependencies(removing:[chart.1,raw.1],from:[(p,folder)],packages:[]).isEmpty,"removing both members of an otherwise unused pair was blocked")
    do {
        let unindexed=folder.appendingPathComponent("Legacy chart")
        try fm.createDirectory(at:unindexed,withIntermediateDirectories:true)
        var merged=p
        merged.targets=[unindexed]
        func undoUses(_ urls:[URL],_ others:[(ProfileProject,URL)]=[],packages:[(URL,WorkRecord)]=[])->[String] {
            ImportRemoval.dependencies(removing:urls,from:[(merged,folder)]+others,packages:packages,restoring:p.id)
        }
        try check(undoUses([unindexed]).isEmpty,"an unindexed folder blocked Undo while the original chart and its session stayed together")
        try check(!undoUses([unindexed,chart.1]).isEmpty && !undoUses([unindexed,page.1]).isEmpty,"Undo could detach the original session from its chart or printed page")
        var linked=other
        linked.targets=[unindexed];linked.extraReadings=[raw.0];linked.readingTargets=[raw.0.id.uuidString:hash]
        let dependent=WorkRecord(name:"Saved scan",files:[raw.0],project:p.id)
        try check(undoUses([unindexed],[(linked,destination)]).contains(other.title+" · "+raw.0.name),"Undo ignored another project using the same target folder")
        try check(!undoUses([unindexed],packages:[(destination,dependent)]).isEmpty,"Undo ignored a surviving scan package")
    }
    var separate=p;separate.chart=nil;separate.chartCompanions=nil;separate.readingTargets=[raw.0.id.uuidString:hash]
    let assigned=WorkRecord(name:"Reference",files:[chart.0],project:p.id),read=WorkRecord(name:"Read",files:[raw.0],project:p.id)
    let readFolder=folder.appendingPathComponent("Separate readings")
    try check(!ImportRemoval.dependencies(removing:[chart.1],from:[(separate,folder)],packages:[(folder,assigned),(readFolder,read)]).isEmpty,
              "a reading in another package lost its target")
    let generated=folder.appendingPathComponent("Saved chart")
    try fm.createDirectory(at:generated,withIntermediateDirectories:true)
    try Data((hash+"  Trial.ti2\n").utf8).write(to:generated.appendingPathComponent("SHA256SUMS"))
    separate.targets=[generated]
    try check(!ImportRemoval.dependencies(removing:[generated],from:[(separate,folder)],packages:[(readFolder,read)]).isEmpty,
              "a retained reading lost its generated chart")
    let job=PrintJobSnapshot(id:UUID(),printed:Date(),targetSHA256:hash,name:"Sheet 2",condition:p.condition,pages:[],inspection:"")
    var printed=p
    printed.chart=try ProjectChart(file:chart.0,chart:target.table)
    printed.printJobs=[job]
    func removal(_ slot:URL,_ packages:[(URL,WorkRecord)]=[])->[String] {
        ImportRemoval.dependencies(removing:[slot],from:[(printed,folder)],packages:packages)
    }
    try check(removal(chart.1).first?.contains(job.name)==true,"a recorded print lost its only chart")
    try check(ImportRemoval.dependencies(removing:[chart.1],from:[(printed,folder)],packages:[],restoring:printed.id).isEmpty,
              "a print being restored to Current Work blocked Undo Add to Project")
    let duplicate=try member("Trial.ti2",String(contentsOf:chart.1,encoding:.utf8)),otherPage=try member("Trial.tif","different stock")
    let second=WorkRecord(name:"Second chart",files:[duplicate.0,otherPage.0],project:printed.id)
    printed.printJobs?[0].pages=[.init(name:page.0.name,sha256:page.0.digest!)]
    try check(!removal(chart.1,[(folder,second)]).isEmpty && removal(duplicate.1,[(folder,second)]).isEmpty,
              "a page-identified print protected the wrong occurrence of a repeated chart")
    printed.chart=nil;printed.chartCompanions=nil;printed.targets=[generated]
    try check(!removal(generated).isEmpty,"a recorded print lost its generated chart")
    printed.targets=[]
    try check(!removal(duplicate.1,[(folder,second)]).isEmpty,"a print using substitute pages lost its only packaged chart")
    printed.chart=record;printed.chart?.sessions=[];printed.chartCompanions=[page.0]
    printed.printJobs=[PrintJobSnapshot(id:UUID(),printed:Date(),targetSHA256:"",name:"Unknown",condition:[:],pages:[],inspection:"")]
    try check(removal(chart.1).isEmpty,"a print without any chart blocked chart removal")
    p.printJobs=[job]
    let design=ImportedTargetDesign(file:chart.0,url:chart.1,pages:[page.1],companions:[page])
    let rid=ProjectRelationships.readingID(raw.0.id),tid=ProjectRelationships.chartID(chart.0),pid=ProjectRelationships.printID(job.id)
    let suggested=ProjectRelationships(p,folder:folder,designs:[design],packages:[],projects:[p,other])
    try check(suggested.item(rid)?.origin=="Suggested" && suggested.sourceInfo(rid).print==nil,"A layout match was treated as a confirmed print.")
    p.confirmedPrints=[raw.0.id.uuidString:job.id]
    p.readingNames=[raw.0.id.uuidString:"After drying"]
    p.useInputs(chart:hash,readings:raw.0.id.uuidString,for:5)
    p.useInputs(chart:hash,readings:"",for:6)
    p=try JSONDecoder().decode(ProfileProject.self,from:JSONEncoder().encode(p))
    p.restoreInputs(for:5)
    try check(p.measurementSelection?[hash]==raw.0.id.uuidString,"Build lost its selected readings after reopen.")
    p.restoreInputs(for:6)
    try check(p.measurementSelection?[hash]=="","Validate adopted another tool’s readings.")
    let inventory=ProjectRelationships(p,folder:folder,designs:[design],packages:[],projects:[p,other])
    let paper=ProjectReusePicker.matches(inventory,query:"metallic",kind:.target)
    try check(paper.count==1 && paper.first?.defaultsOnly==true &&
        ProjectReusePicker.matches(inventory,query:"Trial.tif",kind:.target).first?.defaultsOnly==false &&
        ProjectReusePicker.matches(inventory,query:"Matte",kind:nil).isEmpty,"Search confused source-project settings and file-specific facts.")
    try verifyMeasurementInventory(project:p,folder:folder,reading:imported,target:design)
    try check(inventory.item(rid)?.origin=="Confirmed" && inventory.item(rid)?.links.contains(where:{$0.1==pid})==true && inventory.item(pid)?.links.contains(where:{$0.1==rid})==true,"Print and measurement links are incomplete.")
    var snapshot=WorkRecord(name:"Earlier check",files:[imported],project:p.id)
    snapshot.fileSources=[imported.id.uuidString:inventory.sourceInfo(rid)]
    var cleared=p;cleared.confirmedPrints=nil
    let current=ProjectRelationships(cleared,folder:folder,designs:[design],packages:[(folder,snapshot)],projects:[cleared])
    try check(current.item(rid)?.origin=="Suggested" && current.item(rid)?.confirmable==true,"A saved check overrode a later correction.")
    let plan=try inventory.reuse(rid,in:other)
    let recorded=plan.input.flatMap{plan.work.record.fileSources?[$0.file.id.uuidString]?.print}
    try check(recorded?.condition==p.condition && plan.work.record.files.count==3,"Reading reuse lost the original conditions, target or page.")
    var stale=other
    stale.activeTarget=hash;stale.targets=[generated];stale.activeGeneratedReference = .init(folderIndex:0,filename:"Trial.ti2")
    let importedProject=try ProjectReuseBatch(destination:other,plan:plan,useReadings:true).applying(to:stale)
    let importedID=plan.work.record.files.first{$0.ext=="ti2"}!.id
    try check(importedProject.activeChartID==importedID && importedProject.activeGeneratedReference==nil &&
        importedProject.toolInputs?[4]?.chartID==importedID,"Adding readings reused a stale tool chart with identical target bytes.")
    let available=WorkRecord(name:"Saved",files:[imported],project:p.id)
    let outside=folder.appendingPathComponent("Missing duplicate")
    for copies in [[(outside,available),(folder,available)],[(folder,available),(outside,available)]] {
        let fixtures=ProjectRelationships(p,folder:folder,designs:[design],packages:copies,projects:[p,other])
        let reuse=try fixtures.reuse(rid,in:other)
        try check(try reuse.size()>0,"an unavailable copy hid the direct reading")
    }
    try plan.publish(in:destination,ownership:.copy)
    let package=try fm.contentsOfDirectory(at:destination,includingPropertiesForKeys:nil).first!
    let stored=try OpenWork.package(package)
    let copied=stored.record.files.first{$0.ext=="ti3"}!
    try check(stored.record.project==other.id && copied.id != raw.0.id && copied.digest==raw.0.digest && stored.linkSlots.isEmpty,"The copied reading was changed or shared an occurrence.")
    let source=stored.record.fileSources?[copied.id.uuidString]
    try check(source?.print==job && source?.path.last?.name=="After drying" && source?.mode=="M1","Copied print, measurement condition or reading identity was lost.")
    let packs=[(package,stored.record)]
    let audit=ProjectRelationships(p,folder:folder,designs:[design],packages:packs,projects:[p,other])
    try check(audit.external.values.contains(where:{$0.0==other.id && $0.1==plan.selection}),"The original does not point to its use.")
    let copiedDesign=ImportedTargetDesign(file:stored.record.files.first{$0.ext=="ti2"}!,folder:package,members:stored.record.files)
    let reopened=ProjectRelationships(other,folder:destination.deletingLastPathComponent(),designs:[copiedDesign],packages:packs,projects:[p,other])
    try check(reopened.sourceInfo(plan.selection).print==job && reopened.external.values.contains(where:{$0.0==p.id && $0.1==rid}),"The copy cannot trace back to the source.")
    guard let mismatch=try Explorer.loadMeasurements(other,folder:folder,designs:[copiedDesign],packages:packs) else{throw WorkError("Missing copied measurements.")}
    try check(mismatch.selection?.file.id==copied.id && !mismatch.ready && mismatch.forBuild.sets.isEmpty,"A comparison copy could build a profile for the wrong paper.")
    var matching=other;matching.condition=p.condition
    let eligible=try Explorer.loadMeasurements(matching,folder:folder,designs:[copiedDesign],packages:packs)
    try check(eligible?.forBuild.ready==true,"Matching copies cannot be used with their original print settings.")
    var loose=other;loose.extraReadings=[imported]
    loose.useInputs(chart:nil,readings:imported.id.uuidString,for:6)
    let unchanged=try Explorer.loadMeasurements(loose,folder:folder,designs:[copiedDesign],packages:packs)
    try check(unchanged?.target==nil && unchanged?.selection?.file.id==imported.id && unchanged?.sets.count==1,"Importing a new chart silently reassigned a TI3 without a reference.")
    let targetOnly=try inventory.reuse(tid,in:other)
    try check(targetOnly.work.record.files.count==2 && targetOnly.work.record.printJobs==nil && targetOnly.work.record.files.allSatisfy{$0.ext != "ti3"},"A reused chart brought old print results with it.")
    try check(reopened.existingUse(of:rid,from:inventory)==plan.selection,"An existing measurement has no Show in Project destination.")
    try verifyProjectLinks(in:folder,inventory:inventory,readingID:rid,chartID:tid,original:raw.1)
    try verifyInputPublication(in:folder,project:p,chart:chart.1,readings:raw.1,printable:page.1)
    try verifyDisputedReuse(in:folder,project:p,files:[chart.0,page.0,raw.0],reading:raw.0,destination:other)
    // Valid readings with one changed value, so only the checksum can reject them
    try Data(String(contentsOf:raw.1,encoding:.utf8).replacingOccurrences(of:" 15 0 1",with:" 16 0 1").utf8).write(to:raw.1)
    let refused=folder.appendingPathComponent("Rejected copy")
    try fm.createDirectory(at:refused,withIntermediateDirectories:false)
    var rejected=false
    do {try plan.publish(in:refused)}catch{rejected=true}
    try check(rejected && (try fm.contentsOfDirectory(atPath:refused.path)).isEmpty,"An invalid copy reached the project or left a staging directory.")
    _=try OpenWork.package(package)
    print("Verified project links and independent copies, profile inputs, per-tool selections, printable pages, print conditions, and failed-import rollback.")
}

private func verifyProjectLinks(in folder:URL,inventory:ProjectRelationships,readingID:String,chartID:String,original:URL)throws {
    var middle=ProfileProject(id:UUID()),last=ProfileProject(id:UUID())
    middle.name="Baryta";last.name="Third project"
    middle.condition=inventory.project.condition;last.condition=middle.condition
    middle.useInputs(chart:nil,readings:"",for:5)
    let parent=folder.appendingPathComponent("Baryta/Measurements")
    let plan=try inventory.reuse([readingID,chartID],in:middle)
    var batch=ProjectReuseBatch(destination:middle,plan:plan)
    let reuseProgress=Progress(),reuseLog=TaskJournal("Reuse")
    let published=try batch.publish(in:parent,progress:reuseProgress,journal:reuseLog)
    let reused=reuseLog.view()
    guard reuseProgress.completedUnitCount==3,reuseProgress.totalUnitCount==3,!reuseProgress.isCancellable,
          reused.active,reused.tail.contains("Adding file 3 of 3"),reused.tail.contains("Checking saved file 3 of 3"),
          reused.tail.contains("Checking targets, readings and profiles"),reused.phase=="Saving the verified project files" else{
        throw WorkError("Reuse lost its member counts, verification or pending registration state.")
    }
    let url=published[0].url
    let saved=try OpenWork.package(url)
    let kept=try batch.applying(to:middle)
    guard saved.linkSlots.count==3,saved.record.files.count==3,kept.toolInputs==middle.toolInputs,
          let target=saved.record.files.first(where:{$0.ext=="ti2"}),
          let reading=saved.record.files.first(where:{$0.ext=="ti3"}),
          try saved.url(reading).isSameLocation(as:original),
          saved.record.targets[reading.id.uuidString]==target.id.uuidString else{
        throw WorkError("The batch duplicated a target, changed the selection, or copied a file.")
    }
    batch.useReadings=true
    let chosen=try batch.applying(to:middle)
    guard chosen.toolInputs?[4]?.readings[target.digest!]==reading.id.uuidString,
          chosen.toolInputs?[5]==middle.toolInputs?[5] else{throw WorkError("Use These Readings changed the wrong tool.")}
    let design=ImportedTargetDesign(file:target,folder:url,members:saved.record.files)
    let second=ProjectRelationships(kept,folder:parent.deletingLastPathComponent(),designs:[design],packages:[(url,saved.record)],projects:[inventory.project,kept,last])
    let thirdPlan=try second.reuse(plan.selection,in:last)
    let third=ProjectReuseBatch(destination:last,plan:thirdPlan)
    let finalURL=try third.publish(in:folder.appendingPathComponent("Third/Measurements"))[0].url
    let linked=try OpenWork.package(finalURL)
    guard let finalReading=linked.record.files.first(where:{$0.ext=="ti3"}),
          let slot=linked.linkSlots[finalReading.id],let prior=saved.linkSlots[reading.id],
          let originalID=LinkedAsset.original(at:prior),LinkedAsset.original(at:slot)==originalID else{
        throw WorkError("The intermediate project created a second original.")
    }
    let fm=FileManager.default,moved=parent.appendingPathComponent("Original")
    try fm.moveItem(at:url,to:moved)
    try fm.createDirectory(at:url,withIntermediateDirectories:false)
    let replacement=url.appendingPathComponent("work.json"),note=url.appendingPathComponent("Added.txt")
    try Data("replacement".utf8).write(to:replacement)
    guard (try? batch.discard(published))==nil,try Data(contentsOf:replacement)==Data("replacement".utf8) else{throw WorkError("Discard deleted a replacement package.")}
    try fm.removeItem(at:url);try fm.moveItem(at:moved,to:url)
    try Data("addition".utf8).write(to:note)
    guard (try? batch.discard(published))==nil,try Data(contentsOf:note)==Data("addition".utf8) else{throw WorkError("Discard deleted a later addition.")}
    try fm.removeItem(at:note)
    try Data("added copy".utf8).write(to:prior)
    guard (try? batch.discard(published))==nil,try Data(contentsOf:prior)==Data("added copy".utf8) else{
        throw WorkError("Discard deleted a new local file from a previously linked slot.")
    }
    try fm.removeItem(at:prior)
    try batch.discard(published)
    let reopened=try OpenWork.package(finalURL)
    guard try reopened.url(finalReading).isSameLocation(as:original),
          reopened.record.fileSources?[finalReading.id.uuidString]?.path.map(\.project)==[inventory.project.id,kept.id] else{
        throw WorkError("The third project depended on the intermediate package.")
    }
    let reverse=ProjectRelationships(inventory.project,folder:folder,designs:[],packages:[(finalURL,reopened.record)],projects:[inventory.project,last])
    guard reverse.external.values.contains(where:{$0.0==last.id && $0.1==third.selection}) else{
        throw WorkError("The third project is missing from the original’s uses.")
    }
    try verifyReuseInputs(in:folder,source:kept,record:saved.record,design:design,target:target,reading:reading,destination:last)
}

private func verifyDisputedReuse(in folder:URL,project:ProfileProject,files:[WorkFile],reading:WorkFile,destination:ProfileProject)throws {
    var source=project,other=destination
    source.chart=nil;source.chartCompanions=nil;source.confirmedPrints=nil;source.printJobs=nil
    other.condition=source.condition
    func job(_ name:String)->PrintJobSnapshot {
        PrintJobSnapshot(id:UUID(),printed:Date(),targetSHA256:files[0].digest!,name:name,condition:source.condition,pages:[],inspection:"")
    }
    func receipt(_ job:PrintJobSnapshot)->AcquisitionAttempt {
        AcquisitionAttempt(id:UUID(),date:Date(),targetSHA256:job.targetSHA256,printJobID:job.id,mode:"M1",priorReadingsSHA256:nil,
            rawSHA256:reading.digest,outcome:.complete,observations:2,expected:2,spectralBands:0,exitStatus:0,message:"")
    }
    let jobs=[job("Sheet 1"),job("Sheet 2")]
    for count in [1,2] {
        var record=WorkRecord(name:"Archived scan",files:files,project:source.id)
        record.targets=[reading.id.uuidString:files[0].id.uuidString]
        record.printJobs=Array(jobs.prefix(count));record.acquisitionAttempts=jobs.prefix(count).map(receipt)
        let disputed=count==2
        let inventory=ProjectRelationships(source,folder:folder,designs:[],packages:[(folder,record)],projects:[source,other])
        let id=ProjectRelationships.readingID(reading.id)
        guard inventory.sourceInfo(id).comparisonOnly==disputed,(inventory.sourceInfo(id).print==nil)==disputed else{
            throw WorkError("The archived scan receipts did not set the source’s print restriction.")
        }
        let plan=try inventory.reuse(id,in:other),root=folder.appendingPathComponent("Archived copy \(count)")
        guard plan.comparisonOnly==disputed else{throw WorkError("Reuse hid whether \(count) scan receipts agree about the print.")}
        try plan.publish(in:root,ownership:.copy)
        let stored=try OpenWork.package(plan.package(in:root)).record,copy=plan.input!.file
        guard ProjectFileSource.current(in:other,records:[stored])[copy.id.uuidString]?.comparisonOnly==disputed,
              stored.acquisitionAttempts?.map(\.rawFile)==(disputed ? [copy.id,copy.id]:nil),
              stored.printJobs?.map(\.id)==(disputed ? jobs.map(\.id):nil) else{
            throw WorkError("Reusing readings with \(count) archived scan receipts lost or invented a print conflict.")
        }
    }
}

private func verifyReuseInputs(in folder:URL,source:ProfileProject,record:WorkRecord,design:ImportedTargetDesign,
                               target:WorkFile,reading:WorkFile,destination:ProfileProject)throws {
    var project=source,package=record
    let build=UUID(),root=folder.appendingPathComponent(build.uuidString+".lightpresswork")
    let profile=WorkFile(id:UUID(),path:"Baryta.icc",digest:String(repeating:"f",count:64),dependencies:[reading.id])
    let revision=ProjectRevision(id:UUID(),name:profile.name,added:Date(),keptWork:build,occurrence:profile.id)
    try project.appendProfile(revision,to:nil,named:"Baryta proof")
    project.setCurrentProfile(revision.id);package.files.append(profile)
    package.buildInputs=[profile.id.uuidString:reading.id]
    package.candidateFits=[profile.id.uuidString:CandidateFitRecord(source:reading.id,actual:reading.id,chartSHA256:target.digest,manifestSHA256:nil,
        conditionSHA256:nil,precision:PatchPrecision(),fitCount:2,holdoutCount:0,controlCount:0,chart:target.id,manifest:nil,
        usedSpectra:true,measurementMode:"M0")]
    let jobs=["Refined","Cut","Unrelated"].map{PrintJobSnapshot(id:UUID(),printed:Date(),targetSHA256:target.digest!,name:$0,condition:[:],pages:[],inspection:"")}
    package.printJobs=jobs
    package.roundMerges=[reading.id.uuidString:RoundMergeReceipt(inputSHA256:reading.digest!,baselineSHA256:"B",roundSHA256:"C",profileSHA256:"D",
        baselineRows:1,addedRows:1,controlErrors:[],condition:"Same",mode:"M1",decision:"Include",rowSources:[],printJobs:[jobs[0].id])]
    package.joinedCuts=[profile.id.uuidString:JoinedCutReceipt(inputSHA256:"A",manifestSHA256:"B",inventorySHA256:"C",precision:PatchPrecision(),
        conditionSHA256:nil,condition:nil,physicalConditionID:nil,conditionEvidence:"Ticket",mode:"M1",
        members:[.init(name:"Cut 1",chart:target.id,chartSHA256:target.digest!,raw:reading.id,rawSHA256:reading.digest!,printJobID:jobs[1].id,sampleIDs:[],roles:[])],
        manifest:target.id,document:target.id)]
    let source=ProjectRelationships(project,folder:folder,designs:[design],packages:[(root,package)],projects:[project,destination])
    let plan=try source.reuse("profile/"+revision.id.uuidString,in:destination)
    let copy=try ProjectReuseBatch(destination:destination,plan:plan).applying(to:destination)
    guard let imported=plan.revisions.first,copy.profileLabel(imported)=="Baryta proof · r1",
          copy.currentProfile==destination.currentProfile,copy.profileGroup(for:imported)?.id != project.profileGroup(for:revision)?.id else{
        throw WorkError("Adding a profile lost its name, reused a source group or changed the destination’s current profile.")
    }
    project.revisions[0].importedSHA256=String(repeating:"0",count:64)
    let mismatch=ProjectRelationships(project,folder:folder,designs:[design],packages:[(root,package)],projects:[project,destination])
    guard (try? mismatch.reuse("profile/"+revision.id.uuidString,in:destination))==nil else{throw WorkError("Reuse discarded a saved revision checksum.")}
    let result=plan.work.record
    guard let added=plan.revisions.first,added.id != revision.id,added.keptWork==plan.packageID,
          let occurrence=added.occurrence,occurrence != profile.id,
          let fit=result.candidateFits?[occurrence.uuidString],fit.source != reading.id,
          fit.actual==result.buildInputs[occurrence.uuidString],fit.chart != target.id,
          fit.chart==result.files.first(where:{$0.ext=="ti2"})?.id,
          result.fileSources?[fit.source.uuidString]?.print != nil else{
        throw WorkError("Adding a profile changed its build inputs or lost its print evidence.")
    }
    guard fit.usedSpectra==true,fit.measurementMode=="M0" else{throw WorkError("Adding a profile lost the spectra or measurement condition used to build it.")}
    guard result.printJobs?.map(\.id)==jobs.prefix(2).map(\.id) else{throw WorkError("Adding a profile lost a print named only by its refinement or joined cuts, or added an unrelated print.")}
}

private func verifyInputPublication(in root:URL,project:ProfileProject,chart:URL,readings:URL,printable:URL)throws {
    let fm=FileManager.default,inputs=root.appendingPathComponent("Source"),destination=root.appendingPathComponent("Files")
    try fm.createDirectory(at:inputs,withIntermediateDirectories:true)
    for url in [chart,readings,printable] {try fm.copyItem(at:url,to:inputs.appendingPathComponent(url.lastPathComponent))}
    let reference=inputs.appendingPathComponent(chart.lastPathComponent),measurement=inputs.appendingPathComponent(readings.lastPathComponent)
    try verifyReservedImport(root:root,project:project,reference:reference,measurement:measurement)
    let files=ProjectInputFiles([reference,measurement])!
    let first=try files.publish(to:project,folder:destination,matching:nil,ownership:.link,progress:Progress())
    let linked=try OpenWork.package(first.package)
    guard linked.linkSlots.count==3,let key=first.project.activeTarget,let scan=first.project.measurementSelection?[key],
          linked.record.targets[scan] != nil,first.project.readingTargets?[scan]==key,first.project.toolInputs==project.toolInputs else{
        throw WorkError("Import lost a chart page, an exact input or an existing tool choice.")
    }
    let progress=Progress()
    let importLog=TaskJournal("Import")
    let second=try files.publish(to:first.project,folder:destination,matching:nil,ownership:.copy,progress:progress,journal:importLog)
    let imported=importLog.view()
    guard progress.completedUnitCount==3,progress.totalUnitCount==3,!progress.isCancellable,
          imported.active,imported.tail.contains("Adding file 3 of 3"),imported.tail.contains("Checking saved file 3 of 3"),
          imported.phase=="Saving the verified project files" else{
        throw WorkError("Import did not count every member or remained cancellable after publication.")
    }
    let copied=try OpenWork.package(second.package)
    guard copied.linkSlots.isEmpty,copied.record.files.count==3,second.project.measurementSelection?[key] != scan,
          second.project.readingTargets?[scan]==key else{throw WorkError("Import combined two scans or made a linked copy.")}
    let canceled=Progress();canceled.cancel()
    guard (try? files.publish(to:project,folder:destination,matching:nil,ownership:.link,progress:canceled))==nil,
          try fm.contentsOfDirectory(atPath:first.package.deletingLastPathComponent().path).count==2 else{
        throw WorkError("Cancel left a partial import.")
    }
    let checking=Progress(),checkingLog=TaskJournal("Checking copied files")
    let observer=checking.observe(\.completedUnitCount,options:.new){step,_ in
        if step.completedUnitCount==1,checkingLog.view().phase=="Checking saved file 1 of 3" {step.requestFileCancellation()}
    }
    do {
        _=try files.publish(to:project,folder:destination,matching:nil,ownership:.copy,progress:checking,journal:checkingLog)
        throw WorkError("Canceling verification still published the package.")
    }catch is FileOperationCancelled {}
    observer.invalidate()
    guard checking.completedUnitCount==1,try fm.contentsOfDirectory(atPath:first.package.deletingLastPathComponent().path).count==2 else{
        throw WorkError("Canceling while checking the copied files left a partial import.")
    }
    let fresh=root.appendingPathComponent("Canceled project")
    let only=try files.publish(to:project,folder:fresh,matching:nil,ownership:.copy,progress:Progress())
    try only.discard()
    ProjectFolders.removeEmpty(fresh)
    guard !fm.fileExists(atPath:fresh.path) else{throw WorkError("A failed import into a new project left its empty folder behind.")}
    try Data("changed".utf8).write(to:measurement)
    guard let previous=copied.record.files.first(where:{$0.ext=="ti3"}),try OpenWork.stream(copied.url(previous)).digest==previous.digest else{
        throw WorkError("A change to the linked scan overwrote an independent copy.")
    }
    let arrival=second.package.appendingPathComponent("Later")
    try Data("Preserve".utf8).write(to:arrival)
    guard (try? second.discard())==nil,fm.fileExists(atPath:arrival.path) else{throw WorkError("A failed import removed another file.")}
    try fm.removeItem(at:arrival)
    ProjectFolders.removeEmpty(destination)
    guard fm.fileExists(atPath:second.package.path) else{throw WorkError("Cleaning up a failed import removed saved files.")}
    try second.discard()
    guard !fm.fileExists(atPath:second.package.path) else{throw WorkError("Import rollback retained its published copy.")}
}

private func verifyReservedImport(root:URL,project:ProfileProject,reference:URL,measurement:URL)throws {
    let fm=FileManager.default,generated=root.appendingPathComponent("Verification"),loose=root.appendingPathComponent("Readings only")
    try fm.createDirectory(at:generated,withIntermediateDirectories:true)
    try fm.createDirectory(at:loose,withIntermediateDirectories:true)
    let chart=generated.appendingPathComponent(reference.lastPathComponent)
    let scan=generated.appendingPathComponent(measurement.lastPathComponent),other=loose.appendingPathComponent(measurement.lastPathComponent)
    try fm.copyItem(at:reference,to:chart)
    try fm.copyItem(at:measurement,to:scan)
    try fm.copyItem(at:measurement,to:other)
    let roles=generated.appendingPathComponent("patch-roles.csv")
    try Data("sample_id,role,chart\n1,verification,Trial\n2,verification,Trial\n".utf8).write(to:roles)
    let hashes=try [chart,roles].map{try OpenWork.stream($0).digest+"  "+$0.lastPathComponent+"\n"}.joined()
    try Data(hashes.utf8).write(to:generated.appendingPathComponent("SHA256SUMS"))
    let plain=ImportedTargetDesign(file:project.chart!.target,url:reference,pages:[])
    let marked=try ChartAssets.designs(in:generated,project:project.id,index:0)[0]
    var assigned=try ProjectMeasurements(target:ProjectMeasurements.Input(plain.file,plain.url))
    let reading=WorkFile(id:UUID(),path:other.lastPathComponent,digest:try OpenWork.stream(other).digest)
    let verification=WorkFile(id:UUID(),path:scan.lastPathComponent,digest:reading.digest)
    assigned.include(reading,other);assigned.include(verification,scan)
    try assigned.bindTargets([reading.id:plain,verification.id:marked])
    for (file,count) in [(reading,2),(verification,0),(reading,2)] {
        assigned.selection=assigned.resolveSelection(file.id.uuidString)
        let work=try assigned.work(for:project.id)
        guard let chosen=assigned.selection,try work.patchPlan(file,table:chosen.table).fitCount==count else{
            throw WorkError("Equal target layouts exchanged patch roles when switching readings.")
        }
    }
    let legacy=root.appendingPathComponent("Legacy project"),package=legacy.appendingPathComponent("Measurements/"+UUID().uuidString+".lightpresswork")
    var savedProject=ProfileProject(id:UUID())
    savedProject.targets=[generated]
    savedProject.readingTargets=[reading.id.uuidString:marked.file.digest!]
    let standalone=OpenWork(record:WorkRecord(name:"Older import",files:[reading],project:savedProject.id),urls:[reading.id:other])
    try fm.createDirectory(at:package.deletingLastPathComponent(),withIntermediateDirectories:true)
    try standalone.keep(to:package,staging:legacy.appendingPathComponent(".staging"),progress:Progress())
    try savedProject.nativeRecord(in:legacy).write(to:legacy.appendingPathComponent("project.json"))
    let retained=try OpenWork.open([package])
    guard let table=try WorkTable.read(other).first,try retained.patchPlan(reading,table:table).fitCount==0 else{
        throw WorkError("The older project-only assignment disappeared when opening the import.")
    }
    try verifyInventoryReading(savedProject,in:legacy,package:package,reading:reading)
    for mode in [ImportOwnership.link,.copy] {
        let protected=try ProjectInputFiles([reference,measurement])!.publish(to:project,folder:root,matching:nil,ownership:mode,progress:Progress(),verificationOnly:true)
        let paired=try OpenWork.package(protected.package)
        guard let reading=paired.record.files.first(where:{$0.ext=="ti3"}),reading.verificationOnly==true else{throw WorkError("A verification pair lost its intended use.")}
        var reserved=ProjectMeasurements(target:nil)
        reserved.include(reading,try paired.url(reading));reserved.selection=reserved.sets.first
        guard reserved.selection != nil,!reserved.ready,reserved.forBuild.sets.isEmpty else{throw WorkError("A verification-only import reached Build.")}
        for (source,matching) in [(scan,plain),(other,marked)] {
            let incoming=ProjectInputFiles([source])!
            let saved=try incoming.publish(to:project,folder:root,matching:matching,ownership:mode,progress:Progress())
            let opened=try OpenWork.open([saved.package])
            guard let file=opened.record.files.first(where:{$0.ext=="ti3"}),
                  let id=opened.record.targets[file.id.uuidString],
                  saved.project.activeChartID?.uuidString==id,saved.project.activeGeneratedReference==nil,
                  opened.record.requiredRoleTargets?.contains(where:{$0.uuidString==id})==true,
                  let table=try WorkTable.read(opened.url(file)).first,
                  try opened.patchPlan(file,table:table).fitCount==0 else{
                throw WorkError("Opening retained verification readings lost their assigned chart or admitted reserved rows.")
            }
        }
    }
    let unmatched=root.appendingPathComponent("Another cut"),refused=root.appendingPathComponent("Refused")
    try fm.createDirectory(at:unmatched,withIntermediateDirectories:true)
    for url in [roles,other] {try fm.copyItem(at:url,to:unmatched.appendingPathComponent(url.lastPathComponent))}
    let cut=unmatched.appendingPathComponent(chart.lastPathComponent)
    try Data(String(contentsOf:chart,encoding:.utf8).replacingOccurrences(of:"100 100 100",with:"50 50 50").utf8).write(to:cut)
    try Data([cut,roles].map{try OpenWork.stream($0).digest+"  "+$0.lastPathComponent+"\n"}.joined().utf8).write(to:unmatched.appendingPathComponent("SHA256SUMS"))
    for mode in [ImportOwnership.link,.copy] {
        var refusal=""
        do{_=try ProjectInputFiles([unmatched.appendingPathComponent(other.lastPathComponent)])!.publish(to:project,folder:refused,matching:nil,ownership:mode,progress:Progress())}
        catch{refusal=error.localizedDescription}
        guard refusal=="Select the matching TI2 and TI3 together so Lightpress can identify the patch roles.",!fm.fileExists(atPath:refused.path) else{
            throw WorkError("Readings beside only another cut’s chart were imported or left files behind. "+refusal)
        }
    }
    try fm.removeItem(at:roles)
    guard (try? ChartAssets.companions(for:chart))==nil else{
        throw WorkError("A chart with a missing required role file could be imported as a plain TI2.")
    }
}

private func verifyInventoryReading(_ project:ProfileProject,in folder:URL,package:URL,reading:WorkFile)throws {
    var record=try OpenWork.package(package).record
    record.files[0].verificationOnly=true
    let packages=[(package,record)]
    let inventory=ProjectRelationships(project,folder:folder,designs:[],packages:packages,projects:[project])
    guard case .reading(let row)=inventory.destinations[ProjectRelationships.readingID(reading.id)],let target=row.target else{
        throw WorkError("Missing saved reading or its assigned TI2.")
    }
    do {
        _=try row.openForMeasurement(in:project,chart:nil){_ in nil}
        throw WorkError("Opening a reading without its assigned chart lost the verification restriction.")
    }catch let error as WorkError {
        guard error.localizedDescription.contains("TI2"),error.localizedDescription.contains("Manage Files") else{throw error}
    }
    let designs=try project.generatedDesigns(at:0)
    func load(_ p:ProfileProject)throws->ProjectMeasurements? {
        try Explorer.loadMeasurements(p,folder:folder,designs:designs,packages:packages)
    }
    let opened=try row.openForMeasurement(in:project,chart:designs.first,load:load)
    guard let data=try load(opened),let input=data.selection,input.file.verificationOnly==true,
          try data.work(for:project.id).patchPlan(input.file,table:input.table).fitCount==0 else{
        throw WorkError("Opening a restored chart lost the reading’s verification rows.")
    }
    let loose=ProjectRelationships.Reading(file:input.file,url:input.url,target:nil,source:row.source)
    var sets=ProjectMeasurements(target:nil)
    sets.sets=[input]
    let detached=try loose.openForMeasurement(in:opened,chart:nil){_ in sets}
    guard detached.activeTarget==nil,detached.toolInputs?[4]?.selectedReading==reading.id.uuidString else{throw WorkError("Couldn’t open an unassigned TI3.")}
    var replaced=input.file;replaced.digest=String(repeating:"0",count:64)
    let stale=ProjectRelationships.Reading(file:replaced,url:input.url,target:nil,source:row.source)
    guard (try? stale.openForMeasurement(in:opened,chart:nil){_ in sets})==nil else{throw WorkError("The same reading ID hid a changed TI3.")}
    let other=WorkFile(id:UUID(),path:reading.path,digest:reading.digest)
    sets.sets=[try ProjectMeasurements.Input(other,input.url)]
    guard (try? loose.openForMeasurement(in:opened,chart:nil){_ in sets})==nil else{throw WorkError("Equal bytes substituted a different print.")}
    func continuation(_ digest:String?)->ReadingSessions {
        ReadingSessions([AcquisitionAttempt(id:UUID(),date:Date(),targetSHA256:target,printJobID:nil,mode:"M1",
            priorReadingsSHA256:reading.digest,rawSHA256:digest,outcome:.complete,observations:2,expected:2,
            spectralBands:0,exitStatus:0,message:"",rawFile:other.id,priorFileID:reading.id)])
    }
    sets.sessions=continuation(other.digest)
    let resumed=try loose.openForMeasurement(in:opened,chart:nil){_ in sets}
    guard resumed.toolInputs?[4]?.selectedReading==other.id.uuidString,
          (try? stale.openForMeasurement(in:opened,chart:nil){_ in sets})==nil else{throw WorkError("The resumed scan lost its original TI3 or latest checkpoint.")}
    sets.sessions=continuation(replaced.digest)
    guard (try? loose.openForMeasurement(in:opened,chart:nil){_ in sets})==nil else{throw WorkError("The continued scan differs from its saved receipt.")}
}

private func verifyNativeOccurrence(in root:URL,reading:WorkFile,source:URL)throws {
    let fm=FileManager.default,folder=root.appendingPathComponent("Incoming"),restored=root.appendingPathComponent("Restored")
    let package=folder.appendingPathComponent("Measurements/"+UUID().uuidString+".lightpresswork")
    var project=ProfileProject(id:UUID())
    project.extraReadings=[reading]
    let slot=OpenWork.ownedMember(reading,folder)
    try fm.createDirectory(at:slot.deletingLastPathComponent(),withIntermediateDirectories:true)
    try Data(reading.id.uuidString.utf8).write(to:slot.deletingLastPathComponent().appendingPathComponent(".lightpress-link"))
    try project.nativeRecord(in:folder).write(to:folder.appendingPathComponent("project.json"))
    func retain(_ file:WorkFile)throws {
        let owned=OpenWork.ownedMember(file,package)
        try fm.createDirectory(at:owned.deletingLastPathComponent(),withIntermediateDirectories:true)
        try fm.copyItem(at:source,to:owned)
        try JSONEncoder().encode(WorkRecord(name:"Scan",files:[file],project:project.id)).write(to:package.appendingPathComponent("work.json"))
    }
    try retain(WorkFile(id:UUID(),path:reading.path,digest:reading.digest))
    guard (try? ProjectFolderExport.restoreNative(folder,to:restored))==nil,!fm.fileExists(atPath:restored.path) else{
        throw WorkError("A different scan with the same bytes replaced the missing original.")
    }
    try retain(reading)
    _=try ProjectFolderExport.restoreNative(folder,to:restored)
    try fm.removeItem(at:folder)
    let owned=OpenWork.ownedMember(reading,restored)
    guard LinkedAsset.id(at:owned)==nil,try OpenWork.stream(owned).digest==reading.digest else{
        throw WorkError("A retained copy of the same scan was lost without the original link grant.")
    }
}

private func verifyMeasurementInventory(project:ProfileProject,folder:URL,reading:WorkFile,target:ImportedTargetDesign)throws {
    let fm=FileManager.default,packageID=UUID(),profileID=UUID(),sessionID=UUID()
    let root=folder.appendingPathComponent("Measurements/"+packageID.uuidString+".lightpresswork")
    let source=OpenWork.member(reading,folder),slot=OpenWork.ownedMember(reading,root)
    try fm.createDirectory(at:slot.deletingLastPathComponent(),withIntermediateDirectories:true)
    try fm.copyItem(at:source,to:slot)
    let receipt=AcquisitionAttempt(id:UUID(),date:Date(),targetSHA256:target.file.digest!,printJobID:project.printJobs?.first?.id,mode:"M1",
        priorReadingsSHA256:nil,rawSHA256:reading.digest,outcome:.complete,observations:2,expected:2,spectralBands:0,exitStatus:0,
        message:"",rawFile:reading.id,sessionID:sessionID)
    let subsets=["fit","controls","holdout","before average"].map{WorkFile(id:UUID(),path:$0+".ti3",digest:reading.digest,dependencies:[reading.id])}
    let profile=WorkFile(id:profileID,path:"Candidate.icc",dependencies:[reading.id]+subsets.map(\.id))
    var record=WorkRecord(name:"Candidate",files:[reading,profile]+subsets,project:project.id)
    record.acquisitionAttempts=[receipt]
    var saved=project
    let revision=ProjectRevision(id:UUID(),name:profile.name,added:Date(),keptWork:packageID,occurrence:profileID)
    saved.revisions=[revision]
    func built()->Bool {
        let names=Array(repeating:(title:"Step",about:""),count:11)
        let steps=ProjectOverviewFacts.stages(goal:.create,names:names,condition:true,target:true,printed:true,
            readChart:(true,nil),hasSavedCheck:false,refined:false,revisions:1,
            built:ProjectOverviewFacts.hasBuild(in:saved,packages:[(root,record)]),monitoring:.pending)
        return steps.first{$0.stage==5}?.done==true
    }
    guard !built() else{throw WorkError("An imported profile completed the build step.")}
    record.candidateFits=[profileID.uuidString:CandidateFitRecord(source:reading.id,actual:subsets[0].id,chartSHA256:target.file.digest,manifestSHA256:nil,
        conditionSHA256:nil,precision:PatchPrecision(),fitCount:1,holdoutCount:1,controlCount:0,chart:target.file.id,manifest:nil,unaveraged:subsets[3].id)]
    guard built() else{throw WorkError("A saved local fit did not count as a build.")}
    var merged=record
    merged.roundMerges=[reading.id.uuidString:RoundMergeReceipt(inputSHA256:"A",baselineSHA256:"B",roundSHA256:"C",
        profileSHA256:"D",baselineRows:300,addedRows:42,controlErrors:[0.1],condition:"Same",mode:"M1",decision:"Include",rowSources:[])]
    for average in [true,false] {
        merged.buildInputs=[profileID.uuidString:average ? subsets[0].id:reading.id]
        if !average {merged.candidateFits=nil}
        let reopened=try JSONDecoder().decode(WorkRecord.self,from:JSONEncoder().encode(merged))
        guard reopened.refinement(for:profileID)?.addedRows==42,reopened.originalInput(for:profileID)==reading.id,
              reopened.buildInputs[profileID.uuidString]==(average ? subsets[0].id:reading.id) else{
            throw WorkError("Averaging hid the previous refinement or changed the fit file.")
        }
    }
    print("Verified partial and complete setup, dated and undated checks and averaged and unaveraged refinement history.")
    let packages=[(root,record)]
    var measurements=ProjectMeasurements(target:nil)
    measurements.sessions=ReadingSessions([receipt])
    let input=try ProjectMeasurements.Input(reading,slot)
    guard !measurements.ownsScan(input,in:root.appendingPathComponent("Other project"),packages:packages) else{
        throw WorkError("Another project claimed the recording project’s session copy.")
    }
    let sharedID=UUID(),grant=root.appendingPathComponent("Other project/Files/"+sharedID.uuidString+"/"+reading.name)
    try LinkedAsset.install(slot,id:sharedID,digest:reading.digest,at:grant)
    for linked in [true,false] {
        if !linked {try fm.removeItem(at:grant.deletingLastPathComponent())}
        guard measurements.ownsScan(input,in:folder,packages:packages) else{throw WorkError("Sharing a scan prevented the recording project from using its session copy.")}
        let file=try ReadingSessions.currentFile(for:input,session:sessionID,in:folder)
        guard file.lastPathComponent=="Current.ti3",try OpenWork.stream(file).digest==reading.digest else{throw WorkError("The session copy no longer matches the recorded scan.")}
    }
    let mirror=try ReadingSessions.currentFile(for:input,session:sessionID,in:folder)
    var collision=measurements
    collision.sets=[input];collision.currentFiles[reading.id]=mirror
    var named=project
    named.readingNames=[reading.id.uuidString:"Print 02"]
    try fm.removeItem(at:mirror)
    try fm.createDirectory(at:mirror,withIntermediateDirectories:false)
    collision.restoreSessionFiles(in:folder,project:named,packages:packages)
    guard collision.currentURL(input)==slot,collision.issues.contains(where:{
        $0.contains("Print 02") && $0.contains("Current.ti3") && $0.contains(slot.lastPathComponent)
    }),try OpenWork.stream(slot).digest==reading.digest else{throw WorkError("A failed TI3 repair hid the saved measurement or its fallback.")}
    try fm.removeItem(at:mirror)
    _=try ReadingSessions.currentFile(for:input,session:sessionID,in:folder)
    let second=WorkFile(id:UUID(),path:reading.path,digest:reading.digest)
    let partial=AcquisitionAttempt(id:UUID(),date:receipt.date.addingTimeInterval(1),targetSHA256:receipt.targetSHA256,
        printJobID:receipt.printJobID,mode:"M1",priorReadingsSHA256:nil,rawSHA256:reading.digest,outcome:.partial,
        observations:2,expected:2,spectralBands:0,exitStatus:1,message:"",rawFile:second.id,sessionID:UUID())
    measurements.sessions=ReadingSessions([receipt,partial])
    measurements.selection=input
    guard measurements.ready,!measurements.isComplete(try ProjectMeasurements.Input(second,slot)) else{
        throw WorkError("Two identical readings used the latest patch count instead of their individual scan results.")
    }
    let comparison=WorkFile(id:UUID(),path:"comparison.ti3",digest:reading.digest,comparisonEvidence:true)
    record.files += [second,comparison]
    let rows=ProjectRelationships(saved,folder:folder,designs:[target],packages:[(root,record)],projects:[saved]).items
    let scans=rows.filter{$0.kind == .measurement}
    let identities=scans.compactMap{$0.fields.first(where:{$0.0=="Reading ID"})?.1}
    let hashes=scans.compactMap{$0.fields.first(where:{$0.0=="SHA-256 prefix"})?.1}
    guard scans.count==2,Set(identities).count==2,Set(hashes).count==1,
          let candidate=rows.first(where:{$0.kind == .profile}),subsets.allSatisfy({file in candidate.fields.contains{$0.1==file.name}}) else{
        throw WorkError("Build subsets or comparison evidence appeared as independent prints, or two identical scans shared a reading ID.")
    }
    let check=SavedCheck(profile:profileID,readings:reading.id,table:0,relationship:"Build fit",
        mapping:ColumnMap(device:[2,3,4],measured:[5,6,7],xyz:false,maximum:100),count:2,median:1,percentile95:1,worstRow:0,maximum:1,transform:"D50")
    record.checks=[check];record.evidence=reading.id
    func validations()->[ProjectInventoryItem] {
        ProjectRelationships(saved,folder:folder,designs:[],packages:[(root,record)],projects:[saved]).items.filter{$0.kind == .validation}
    }
    guard validations().isEmpty else{throw WorkError("An automatic fit appeared in saved checks.")}
    record.name="Check · "+reading.name
    guard validations().first?.detail.hasPrefix("Date not recorded")==true else{throw WorkError("A legacy check was lost or given a fabricated date.")}
    record.checked=Date()
    guard validations().count==1 else{throw WorkError("A dated validation was lost.")}
    record.acquisitionAttempts?[0].simulated=true;record.files[0].readingInfo = .init(input.table)
    guard validations().isEmpty else{throw WorkError("A simulated measurement became saved validation evidence.")}
}
