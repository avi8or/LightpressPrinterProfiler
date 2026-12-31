import Foundation

func verifyChartMenuTitle(_ chart:URL)throws {
    let purpose=chart.deletingLastPathComponent().appendingPathComponent("target-purpose.json")
    let item=WorkFile(id:UUID(),path:chart.lastPathComponent,digest:try OpenWork.stream(chart).digest)
    let companion=WorkFile(id:UUID(),path:purpose.lastPathComponent)
    let design=ImportedTargetDesign(file:item,url:chart,pages:[],companions:[(companion,purpose)])
    var menu=ChartMenuTitles()
    guard menu.title(design).contains(item.name) else{throw WorkError("No fallback chart name.")}
    var saved=design
    var original=Data()
    for kind in [SupplementalTarget.Purpose.verification,.diagnostic] {
        let model=SupplementalTarget(purpose:kind,profileSHA256:nil,fitSHA256:nil,patches:[])
        try JSONEncoder().encode(model).write(to:purpose,options:.atomic)
        let title=menu.title(design)
        guard title.hasPrefix(model.description),title.contains("Unverified purpose"),
              design.originAndPurpose.contains("Unverified purpose"),try design.recordedPurpose()?.target==nil else{
            throw WorkError("A legacy purpose lost its descriptive label or became a trusted receipt.")
        }
        if kind == .verification {
            original=try Data(contentsOf:purpose)
            saved.companions[0].0.digest=try OpenWork.stream(purpose).digest
            guard !menu.title(saved).contains("Unverified"),try saved.recordedPurpose()?.target==model else{
                throw WorkError("A verified receipt kept a cached legacy label.")
            }
        }else{
            guard menu.title(saved).contains("Couldn’t verify"),saved.originAndPurpose.contains("Couldn’t verify"),
                  (try? saved.recordedPurpose())==nil,(try? saved.fittingPurpose())==nil else{
                throw WorkError("A replaced purpose changed a saved target’s identity.")
            }
        }
    }
    try original.write(to:purpose,options:.atomic)
    guard menu.title(saved).hasPrefix("Separate verification chart"),try saved.fittingPurpose() == .verification else{
        throw WorkError("The restored chart purpose did not reappear.")
    }
    let sums=chart.deletingLastPathComponent().appendingPathComponent("SHA256SUMS")
    let inventory=try [chart,purpose].map{try OpenWork.stream($0).digest+"  "+$0.lastPathComponent+"\n"}.joined()
    try Data(inventory.utf8).write(to:sums,options:.withoutOverwriting)
    var inventoried=design
    inventoried.companions.append((WorkFile(id:UUID(),path:"SHA256SUMS",digest:try OpenWork.stream(sums).digest),sums))
    guard !menu.title(inventoried).contains("Unverified"),try inventoried.recordedPurpose()?.target?.purpose == .verification else{
        throw WorkError("The original inventory did not verify a legacy receipt.")
    }
    try Data((inventory+"\n").utf8).write(to:sums,options:.atomic)
    guard menu.title(inventoried).contains("Couldn’t verify"),(try? inventoried.recordedPurpose())==nil else{
        throw WorkError("A changed inventory reused the previous purpose.")
    }
    try FileManager.default.removeItem(at:sums)
    try FileManager.default.removeItem(at:purpose)
    guard menu.title(design).contains(item.name),menu.title(saved).contains("Couldn’t verify") else{
        throw WorkError("A chart menu retained a missing purpose.")
    }
}

func verifyMixedLibraryImport(in root:URL,profile:URL)throws {
    let fm=FileManager.default,folder=root.appendingPathComponent("Mixed folder")
    try fm.createDirectory(at:folder,withIntermediateDirectories:true)
    let first=ProfileLibraryImport([profile],ownership:.copy,packages:[])
    var packages=[(URL,WorkRecord)]()
    func persist(_ plan:ProfileLibraryImport)throws {
        let path=root.appendingPathComponent(UUID().uuidString+".lightpresswork")
        try plan.work.keep(to:path,staging:root.appendingPathComponent(UUID().uuidString),progress:Progress(),ownership:.copy)
        packages.append((path,try OpenWork.package(path).record))
    }
    try persist(first)
    try fm.copyItem(at:profile,to:folder.appendingPathComponent("Present.icc"))
    _=try warmPaperICC(folder,distinctIntents:true)
    let bad=folder.appendingPathComponent("Broken.icm")
    try Data("Unreadable".utf8).write(to:bad)
    let log=TaskJournal("Add Profiles")
    let mixed=ProfileLibraryImport([folder],ownership:.copy,packages:packages,journal:log)
    guard log.view().tail.contains("Checking ICC profile 3"),log.view().phase.contains("2 readable profiles"),log.view().active else{
        throw WorkError("Profile discovery lost its checked count or reported success before adding the files.")
    }
    guard mixed.work.record.files.count==1,mixed.known==1,mixed.skipped.map(\.lastPathComponent)==["Broken.icm"] else{
        throw WorkError("A mixed ICC folder lost a new, known or unreadable profile.")
    }
    try persist(mixed)
    let repeated=ProfileLibraryImport([folder],ownership:.copy,packages:packages)
    guard repeated.work.record.files.isEmpty,repeated.previous != nil,repeated.known==2,repeated.skipped.count==1 else{
        throw WorkError("A second folder import repeated a profile or lost a warning.")
    }
    let stop=Progress()
    stop.requestFileCancellation()
    let canceled=ProfileLibraryImport([folder],ownership:.copy,packages:[],journal:TaskJournal("Canceled",cancellation:stop))
    guard canceled.work.record.files.isEmpty,canceled.skipped.isEmpty else{throw WorkError("A canceled Add Profiles still read the selected folder.")}
    print("Verified restored chart names and a mixed ICC folder import, including the second import.")
}
