import Foundation

func verifyPickerImports(in root:URL,layout:String,rows:String,includingProfiles:Bool=true)throws {
    let fm=FileManager.default
    let charts=root.appendingPathComponent("Printed"),loose=root.appendingPathComponent("Loose")
    try fm.createDirectory(at:charts,withIntermediateDirectories:true)
    try fm.createDirectory(at:loose,withIntermediateDirectories:true)
    let chart=charts.appendingPathComponent("Trial.ti2"),roles=charts.appendingPathComponent("patch-roles.csv")
    let scan=loose.appendingPathComponent("Loose.ti3"),wrong=loose.appendingPathComponent("Wrong.ti2")
    try Data(layout.utf8).write(to:chart)
    try verifyChartMenuTitle(chart)
    try Data(layout.replacingOccurrences(of:"A1 0 0 0",with:"A1 50 0 0").utf8).write(to:wrong)
    try Data(rows.utf8).write(to:scan)
    try Data("sample_id,role,chart\n1,fit,Trial\n2,validation,Trial\n".utf8).write(to:roles)
    let hashes=try [chart,roles].map{try OpenWork.stream($0).digest+"  "+$0.lastPathComponent+"\n"}.joined()
    try Data(hashes.utf8).write(to:charts.appendingPathComponent("SHA256SUMS"))
    try verifyReadingMerge(in:root.appendingPathComponent("Merge"),scan:scan)
    func reopen(_ project:ProfileProject,_ folder:URL)throws->ProfileProject {
        let url=folder.appendingPathComponent("project.json")
        try project.nativeRecord(in:folder).write(to:url,options:.atomic)
        var saved=try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:url))
        try saved.validatePlannerState()
        saved.restoreInputs(for:4)
        return saved
    }
    for ownership in [ImportOwnership.link,.copy] {
        let blank=ProfileProject(id:UUID()),folder=root.appendingPathComponent(blank.id.uuidString)
        let first=try ProjectInputFiles([chart])!.publish(to:blank,folder:folder,matching:nil,ownership:ownership,progress:Progress())
        var project=first.project
        project.useInputs(chart:project.activeTarget,readings:nil,for:4)
        let stored=try reopen(project,folder),record=try OpenWork.package(first.package)
        let sources=[(first.package,record.record)]
        guard let design=stored.selectedDesign(in:Explorer.loadDesigns(for:stored,folder:folder,packages:sources)),
              design.file.id==stored.activeChartID,design.requiresRoles,
              (record.linkSlots[design.file.id] != nil)==(ownership == .link) else{
            throw WorkError("Single-target import lost the selected chart, ownership or roles.")
        }
        let failed=Result{try ProjectInputFiles([wrong,scan])!.publish(to:stored,folder:folder,matching:nil,ownership:ownership,progress:Progress())}
        guard case .failure(let error as WorkError)=failed,error.message.hasPrefix("These measurements do not match") else{
            throw WorkError("A wrong-sheet import did not report a chart mismatch.")
        }
        for matching in [design,nil] {
            let prior=matching==nil ? ProfileProject(id:UUID()):stored
            let destination=root.appendingPathComponent(prior.id.uuidString)
            let second=try ProjectInputFiles([scan])!.publish(to:prior,folder:destination,matching:matching,ownership:ownership,progress:Progress())
            let work=try OpenWork.package(second.package)
            var picked=second.project
            guard let scan=work.record.files.first(where:{$0.ext=="ti3"}),
                  (work.linkSlots[scan.id] != nil)==(ownership == .link),
                  picked.measurementSelection?[picked.activeTarget ?? "no-target"]==scan.id.uuidString else{
                throw WorkError("Single-TI3 import lost the selected occurrence or ownership.")
            }
            var loose=work.record;loose.project=nil
            let imports=Explorer.ImportList([(second.package,work.record),(root,loose)]+sources,filed:[blank.id],current:picked.id)
            if matching==nil {
                guard imports.rows.map({$0.last})==["Current Work","Unassigned"],imports.entries.first?.1.files.contains(scan)==true else{
                    throw WorkError("Current Work TI3 was labeled as an unassigned import.")
                }
            }
            picked.useInputs(chart:picked.activeTarget,readings:scan.id.uuidString,for:4)
            let saved=try reopen(picked,destination)
            let packages=(matching==nil ? []:sources)+[(second.package,work.record)]
            let designs=Explorer.loadDesigns(for:saved,folder:destination,packages:packages)
            guard let measurements=try Explorer.loadMeasurements(saved,folder:destination,designs:designs,packages:packages),
                  let selection=measurements.selection,selection.file.id==scan.id,measurements.target?.file.id==matching?.file.id else{
                throw WorkError("Reopening selected different readings or assigned the wrong chart.")
            }
            if let matching,let digest=matching.file.digest {
                try verifyPrintReadings(saved,folder:destination,packages:packages,chart:matching,digest:digest,input:selection)
                try verifyManagedReadings(saved,folder:destination,packages:packages,chart:matching,input:selection,ownership:ownership)
            }
            let plan=try measurements.work(for:saved.id).patchPlan(scan,table:selection.table)
            guard plan.fitCount==(matching==nil ? 2:1),plan.holdoutCount==(matching==nil ? 0:1) else{
                throw WorkError("Reopening applied the wrong patch roles to a single TI3.")
            }
        }
    }
    guard includingProfiles else{return}
    let profileFolder=root.appendingPathComponent("Profiles"),moved=root.appendingPathComponent("Renamed")
    try fm.createDirectory(at:profileFolder,withIntermediateDirectories:true)
    let (profile,_)=try warmPaperICC(profileFolder)
    try verifyMixedLibraryImport(in:root,profile:profile)
    let bytes=try Data(contentsOf:profile),destination=root.appendingPathComponent("Revisions")
    guard let input=ProjectInputFiles([profile]),!input.opensForInspection else{throw WorkError("A printer ICC opened for inspection.")}
    var project=ProfileProject(id:UUID()),copies=[URL](),links=[URL]()
    for ownership in [ImportOwnership.copy,.link,.copy,.link] {
        let result=try input.publish(to:project,folder:destination,matching:nil,ownership:ownership,progress:Progress())
        project=try reopen(result.project,destination)
        let work=try OpenWork.package(result.package)
        guard let file=work.record.files.first(where:{$0.isProfile}),let revision=project.revisions.last,
              revision.keptWork?.uuidString==result.package.deletingPathExtension().lastPathComponent,
              revision.occurrence==file.id,revision.importedSHA256==file.digest,
              (work.linkSlots[file.id] != nil)==(ownership == .link),try Data(contentsOf:work.url(file))==bytes else{
            throw WorkError("A repeated printer profile lost its import record or contents.")
        }
        let slot=OpenWork.ownedMember(file,result.package)
        if ownership == .link {links.append(slot)}else{copies.append(slot)}
    }
    guard Set(project.revisions.map(\.id)).count==4,Set(project.revisions.compactMap(\.occurrence)).count==4,
          project.currentProfile==nil,Set(project.profileGroups.map(\.name)).count==4,
          project.profileGroups.allSatisfy({$0.next==2}),Set(copies+links).count==4 else{
        throw WorkError("Equal ICC files shared a profile, revision or storage slot, or were promoted automatically.")
    }
    let chosen=project.revisions[1]
    project.setCurrentProfile(chosen.id)
    try fm.moveItem(at:profileFolder,to:moved)
    let replacement=moved.appendingPathComponent(profile.lastPathComponent)
    try LinkedAsset.reconnect(links[0],to:replacement,expectedDigest:project.revisions[1].importedSHA256)
    for link in links {
        guard LinkedAsset.resolved(link).resolvingSymlinksInPath().path==replacement.resolvingSymlinksInPath().path else{
            throw WorkError("Repair did not follow both occurrences of the linked ICC.")
        }
    }
    try fm.removeItem(at:replacement)
    guard try reopen(project,destination).currentProfile==chosen else{
        throw WorkError("An offline linked revision was replaced by a different occurrence of the same profile.")
    }
    for copy in copies {
        guard LinkedAsset.id(at:copy)==nil,try Data(contentsOf:copy)==bytes else{throw WorkError("A local ICC copy depended on the original.")}
    }
    print("Verified picker imports, chart and reading choices after reopening, and separate copied and linked ICC revisions.")
}

private func verifyManagedReadings(_ project:ProfileProject,folder:URL,packages:[(URL,WorkRecord)],chart:ImportedTargetDesign,
                                   input:ProjectMeasurements.Input,ownership:ImportOwnership)throws {
    let directory=folder.appendingPathComponent("Incoming"),original=directory.appendingPathComponent("Reserved.ti3")
    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
    let data=try Data(contentsOf:input.url)
    try data.write(to:original)
    let addition=try ProjectInputFiles([original])!.publish(to:project,folder:folder,matching:chart,ownership:ownership,progress:Progress(),verificationOnly:true)
    var p=addition.project
    let retained=try OpenWork.package(addition.package),all=packages+[(addition.package,retained.record)]
    let entries=ImportedFileEntry.entries(retained.record,source:.library(addition.package),project:p.id,location:p.title){OpenWork.ownedMember($0,addition.package)}
    guard let (slot,file)=entries.flatMap({$0.members}).first(where:{$0.value.ext=="ti3"}),
          file.id != input.file.id,file.digest==input.file.digest,file.requiredPatchRoles?.manifestSHA256 != nil else{
        throw WorkError("A second impression lost its occurrence, roles or package identity.")
    }
    let reading=ProjectReading(project:p.id,file:file,slot:slot)
    var work=try reading.open(in:p,folder:folder,packages:all)
    guard work.record.selected==file.id,(try? work.record.requireBuildInput(file,table:input.table))==nil,
          (try? reading.open(in:p,folder:folder,packages:packages))==nil else{
        throw WorkError("Managed File Open used the unreserved occurrence or accepted a missing owner.")
    }
    let designs=Explorer.loadDesigns(for:p,folder:folder,packages:all)
    guard var readings=try Explorer.loadMeasurements(p,folder:folder,designs:designs,packages:all) else{throw WorkError("Missing verification readings.")}
    readings.selection=readings.sets.first{$0.file.id==file.id}
    try p.approveVerificationFit(readings)
    work=try reading.open(in:p,folder:folder,packages:all)
    try work.record.requireBuildInput(file,table:input.table)
    let key=file.id.uuidString
    guard try work.patchPlan(file,table:input.table).fitCount==1 else{throw WorkError("Approval admitted held-out rows.")}
    var changed=work
    guard let current=changed.record.files.firstIndex(where:{$0.id==file.id}) else{throw WorkError("Missing reading.")}
    changed.record.files[current].requiredPatchRoles=PatchRoleSource(chart:chart.file.name,chartSHA256:chart.file.digest,manifestSHA256:"different")
    guard (try? changed.patchPlan(file,table:input.table))==nil else{throw WorkError("A different chart manifest replaced the original patch exclusions.")}
    work.record.targets[key]="none"
    guard (try? work.patchPlan(file,table:input.table))==nil else{throw WorkError("Unassigned released a held-out row.")}
    work.record.targets[key]=nil
    guard try work.patchPlan(file,table:input.table).holdoutCount==1 else{throw WorkError("Automatic did not restore the original roles.")}
    var legacy=file;legacy.requiredPatchRoles=nil
    if let index=work.record.files.firstIndex(where:{$0.id==file.id}) {work.record.files[index]=legacy}
    work.record.targets[key]="none"
    guard (try? work.patchPlan(legacy,table:input.table))==nil else{throw WorkError("A legacy role manifest was lost after disassociation.")}
    var detached=p,owner=work.record
    detached.readingTargets?[key]=nil
    owner.files[current].dependencies=nil
    let different=String(decoding:data,as:UTF8.self).replacingOccurrences(of:"A1 0 0 0",with:"A1 50 0 0")
    try Data(different.utf8).write(to:original,options:.atomic)
    let ambiguous=try reading.version(in:detached,folder:folder,packages:[(addition.package,owner)])
    guard ambiguous.chart==nil,ambiguous.original.requiredPatchRoles == .review else{
        throw WorkError("A detached legacy reading lost its mandatory role review when versioned.")
    }
    do {
        let unexpected=try ProjectInputFiles([original])!.publish(to:detached,folder:folder,matching:nil,ownership:ownership,progress:Progress(),versionOf:ambiguous)
        try unexpected.discard()
        throw WorkError("A changed legacy reading accepted a new version without a verified role assignment.")
    }catch let error as WorkError where error.message==PatchRoleSource.problem {}
    let updated=String(decoding:data,as:UTF8.self).replacingOccurrences(of:"96 1 1",with:"93 1 1")
    try Data(updated.utf8).write(to:original,options:.atomic)
    let version=try reading.version(in:p,folder:folder,packages:all)
    let saved=try ProjectInputFiles([original])!.publish(to:p,folder:folder,matching:chart,ownership:ownership,progress:Progress(),versionOf:version)
    let next=try OpenWork.package(saved.package)
    guard let new=next.record.files.first(where:{$0.ext=="ti3"}),new.id != file.id,new.digest != file.digest,
          saved.project.applyingFitApproval(to:new).verificationOnly==true,new.requiredPatchRoles==file.requiredPatchRoles,
          let table=try WorkTable.read(next.url(new)).first,
          (try? next.record.requireBuildInput(new,table:table))==nil,try next.patchPlan(new,table:table).holdoutCount==1 else{
        throw WorkError("New Version copied an old approval or dropped the verification purpose or exclusions.")
    }
    guard let other=packages.first(where:{$0.1.files.contains(where:{$0.id==input.file.id})}) else{throw WorkError("Missing ordinary readings.")}
    let ordinary=ProjectReading(project:p.id,file:input.file,slot:OpenWork.ownedMember(input.file,other.0))
    let purpose=try ordinary.version(in:p,folder:folder,packages:all)
    let fitting=try ProjectInputFiles([original])!.publish(to:p,folder:folder,matching:chart,ownership:ownership,progress:Progress(),versionOf:purpose)
    let usable=try OpenWork.package(fitting.package)
    guard let scan=usable.record.files.first(where:{$0.ext=="ti3"}),scan.verificationOnly != true,
          let fitTable=try WorkTable.read(usable.url(scan)).first,try usable.patchPlan(scan,table:fitTable).holdoutCount==1 else{
        throw WorkError("Versioning ordinary readings changed their purpose or dropped the original roles.")
    }
    try usable.record.requireBuildInput(scan,table:fitTable)
}

private func verifyReadingMerge(in root:URL,scan:URL)throws {
    for paper in ["Gloss","Cotton"] {
        let fm=FileManager.default,from=root.appendingPathComponent(paper+"/Work"),to=root.appendingPathComponent(paper+"/Project")
        var work=ProfileProject(id:UUID()),existing=ProfileProject(id:UUID())
        work.condition["paperName"]="Cotton";existing.condition["paperName"]=paper
        let direct=WorkFile(id:UUID(),path:scan.lastPathComponent,digest:try OpenWork.stream(scan).digest)
        let slot=OpenWork.ownedMember(direct,from)
        try fm.createDirectory(at:slot.deletingLastPathComponent(),withIntermediateDirectories:true)
        try fm.copyItem(at:scan,to:slot)
        work.extraReadings=[direct]
        let addition=try ProjectInputFiles([scan])!.publish(to:work,folder:from,matching:nil,ownership:.link,progress:Progress())
        let package=try OpenWork.package(addition.package)
        try fm.createDirectory(at:to,withIntermediateDirectories:true)
        let before=try existing.nativeRecord(in:to)
        try before.write(to:to.appendingPathComponent("project.json"))
        let transaction=ProjectAddition(work:addition.project,existing:existing,from:from,to:to,stage:root.appendingPathComponent("Stage"),
            keptRoot:root,before:before,packages:[(addition.package,package.record)],keepDestinationProof:false)
        _=try transaction.publish()
        var p=try ProjectRecordIssue.decode(Data(contentsOf:to.appendingPathComponent("project.json")),matching:existing.id)
        let local=to.appendingPathComponent(addition.package.deletingLastPathComponent().lastPathComponent).appendingPathComponent(addition.package.lastPathComponent)
        let copied=try OpenWork.package(local),packages=[(local,copied.record)]
        guard let linked=copied.record.files.first(where:{$0.ext=="ti3"}),let table=try WorkTable.read(scan).first else{throw WorkError("Missing merged readings.")}
        for (file,parent) in [(direct,to),(linked,local)] {
            let reading=ProjectReading(project:p.id,file:file,slot:OpenWork.ownedMember(file,parent))
            var opened=try reading.open(in:p,folder:to,packages:packages)
            let limited=paper != "Cotton",key=file.id.uuidString
            guard (opened.record.fileSources?[key]?.comparisonOnly==true)==limited,
                  ((try? opened.record.requireBuildInput(file,table:table))==nil)==limited else{
                throw WorkError("An unconfirmed merged reading lost its original paper or blocked a matching setup.")
            }
            if !limited {continue}
            var job=PrintJobSnapshot(id:UUID(),printed:Date(),targetSHA256:"chart",name:"Actual print",condition:work.condition,pages:[],inspection:"")
            p.printJobs=[job];p.confirmedPrints=[key:job.id]
            opened.record.refreshBuildSources(in:p)
            guard (try? opened.record.requireBuildInput(file,table:table))==nil else{throw WorkError("An incompatible print cleared the paper conflict.")}
            job.condition=p.condition;p.printJobs=[job]
            opened.record.refreshBuildSources(in:p)
            try opened.record.requireBuildInput(file,table:table)
            p.confirmedPrints=nil
            opened.record.refreshBuildSources(in:p)
            guard (try? opened.record.requireBuildInput(file,table:table))==nil else{throw WorkError("Clearing Identify Print cleared the imported paper restriction.")}
        }
    }
}
