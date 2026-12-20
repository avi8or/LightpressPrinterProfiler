import Foundation

func verifyPickerImports(in root:URL,layout:String,rows:String)throws {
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
            }
            let plan=try measurements.work(for:saved.id).patchPlan(scan,table:selection.table)
            guard plan.fitCount==(matching==nil ? 2:1),plan.holdoutCount==(matching==nil ? 0:1) else{
                throw WorkError("Reopening applied the wrong patch roles to a single TI3.")
            }
        }
    }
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
          Set(copies+links).count==4 else{throw WorkError("Equal ICC files shared a revision or storage slot.")}
    try fm.moveItem(at:profileFolder,to:moved)
    let replacement=moved.appendingPathComponent(profile.lastPathComponent)
    try LinkedAsset.reconnect(links[0],to:replacement,expectedDigest:project.revisions[1].importedSHA256)
    for link in links {
        guard LinkedAsset.resolved(link).resolvingSymlinksInPath().path==replacement.resolvingSymlinksInPath().path else{
            throw WorkError("Repair did not follow both occurrences of the linked ICC.")
        }
    }
    try fm.removeItem(at:replacement)
    for copy in copies {
        guard LinkedAsset.id(at:copy)==nil,try Data(contentsOf:copy)==bytes else{throw WorkError("A local ICC copy depended on the original.")}
    }
    print("Verified picker imports, chart and reading choices after reopening, and separate copied and linked ICC revisions.")
}
