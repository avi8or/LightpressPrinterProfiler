import Foundation

func verifySettingsAndDemo(in root:URL)throws {
    let visible=CGRect(x:0,y:22,width:900,height:516)
    for rows in [0,1,40] {
        let expanded=CGRect(x:30,y:0,width:544,height:236+28*rows)
        let frame=SettingsViewport.fit(expanded,top:390,inside:visible)
        guard visible.contains(frame),frame.height==min(expanded.height,visible.height) else{
            throw WorkError("Recovery actions exceed the visible screen with \(rows) missing projects.")
        }
    }
    let example=root.appendingPathComponent("Original")
    try FileManager.default.createDirectory(at:example,withIntermediateDirectories:true)
    let file=example.appendingPathComponent("scan.json"),saved=example.appendingPathComponent("project.json")
    let project=ProfileProject(id:UUID())
    try JSONEncoder().encode(project).write(to:saved)
    let data=try Data(contentsOf:saved)
    let demo=ProjectScan(readings:[recipe(0,12)],repeats:[:])
    let broken=ProjectScan(readings:[recipe(1,12)],repeats:[:])
    for invalid in [Data("{".utf8),try JSONEncoder().encode(broken)] {
        try invalid.write(to:file)
        guard (try? ProjectScan.load(file))==nil,let move=ProjectScan.Recovery(file) else{throw WorkError("Invalid example scan wasn’t recoverable.")}
        try move.setAside(in:example)
        guard try Data(contentsOf:move.backup)==invalid,try ProjectScan.load(file)==nil,
              try Data(contentsOf:saved)==data,try JSONDecoder().decode(ProfileProject.self,from:data).id==project.id else{
            throw WorkError("Example scan recovery changed the project or dropped the original file.")
        }
    }
    let incoming=root.appendingPathComponent("Received"),workspace=root.appendingPathComponent("Chosen workspace")
    let archive=root.appendingPathComponent("Backup"),invalid=Data("{".utf8)
    for path in [incoming,workspace,archive] {try FileManager.default.createDirectory(at:path,withIntermediateDirectories:true)}
    try data.write(to:incoming.appendingPathComponent("project.json"))
    try invalid.write(to:incoming.appendingPathComponent("scan.json"))
    let portable=try ProjectFolderExport(source:incoming,name:"Demo",imports:[],targets:[],revisions:[],referenced:[]){_,_ in data}.write(in:archive)
    for source in [incoming,portable] {
        let copy=workspace.appendingPathComponent(UUID().uuidString)
        let journal=TaskJournal("Import")
        let id=try ProjectImportPlan(source).copy(to:copy,filingAs:nil,recoverIncompleteChecks:false,journal:journal)
        let event=journal.view()
        guard event.active,event.tail.contains(copy.path),event.phase=="Verifying the saved project",
              event.tail.contains(source==incoming ? "Verifying files for ":"Checking the exported file list") else{
            throw WorkError("A project import lost its destination or verification phase before registration.")
        }
        let scan=copy.appendingPathComponent("scan.json")
        guard id==project.id,(try? ProjectScan.load(scan))==nil,let restore=ProjectScan.Recovery(scan) else{
            throw WorkError("A malformed example blocked import or lost its recovery option.")
        }
        try restore.setAside(in:copy)
        guard try Data(contentsOf:restore.backup)==invalid,try ProjectScan.load(scan)==nil,
              try Data(contentsOf:incoming.appendingPathComponent("scan.json"))==invalid else{
            throw WorkError("Example recovery changed the incoming project.")
        }
    }
    try Data("bad".utf8).write(to:file)
    guard let stale=ProjectScan.Recovery(file) else{throw WorkError("No recovery offered.")}
    try JSONEncoder().encode(demo).write(to:file,options:.atomic)
    guard (try? stale.setAside(in:example))==nil,try ProjectScan.load(file)?.readings.count==1 else{
        throw WorkError("A stale recovery moved the replacement example.")
    }
    var cached=project
    cached.buildBasis = .standard
    try JSONEncoder().encode(cached).write(to:saved)
    let chosen=ProfileBasis(illuminant:"D65",observer:"1964_10")
    var writeAllowed=false
    let preferences=ProjectBasisPreference(load:{try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:saved))},write:{project in
        guard writeAllowed else{throw WorkError("Simulated write failure")}
        try JSONEncoder().encode(project).write(to:saved)
    },saved:{cached=$0})
    guard (try? preferences.update(chosen,for:project.id))==nil,cached.buildBasis == .standard,try preferences.load()?.buildBasis == .standard else{
        throw WorkError("A failed write leaked a spectral default.")
    }
    writeAllowed=true
    guard (try? preferences.update(chosen,for:UUID()))==nil,try preferences.load()?.buildBasis == .standard else{
        throw WorkError("A build in a different project changed the spectral default.")
    }
    try preferences.update(chosen,for:project.id)
    guard cached.buildBasis==chosen,try preferences.load()?.buildBasis==chosen else{throw WorkError("The new spectral default was lost.")}
    print("Verified a failed and successful spectral default update with a reopened project.")
    print("Verified short-screen settings bounds and recovery of malformed and invalid example scans without moving a replacement.")
}
