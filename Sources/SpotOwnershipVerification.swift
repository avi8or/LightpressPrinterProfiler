import Foundation

func wantedChartFixture(_ folder:URL,_ lightness:Double)throws->URL {
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    let recipe="CTI2\nNUMBER_OF_FIELDS 5\nBEGIN_DATA_FORMAT\nSAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 1\nBEGIN_DATA\n1 A1 40 40 40\nEND_DATA\n"
    try Data(recipe.utf8).write(to:folder.appendingPathComponent("Proof.ti2"))
    let gray=SupplementalTarget.Impression(rgb:[0.4,0.4,0.4],role:"validation",name:"Gray",wanted:Lab(l:lightness,a:0,b:0))
    let plan=SupplementalTarget(purpose:.verification,profileSHA256:nil,fitSHA256:nil,patches:[gray])
    try JSONEncoder().encode(plan).write(to:folder.appendingPathComponent("target-purpose.json"))
    return folder
}

func verifySpotOwnership(in root:URL)throws {
    let first=try wantedChartFixture(root.appendingPathComponent("First wanted chart",isDirectory:true),40)
    let second=try wantedChartFixture(root.appendingPathComponent("Second wanted chart",isDirectory:true),50)
    let a=UUID(),b=UUID()
    let left=try ChartAssets.designs(in:first,project:a,index:0),right=try ChartAssets.designs(in:second,project:b,index:0)
    let shared=try ChartAssets.designs(in:first,project:b,index:1)
    let base=try SpotReference(wantedChart:first),other=try SpotReference(wantedChart:second)
    let candidates=[(a,"Paper · 1",left),(b,"Paper · 2",right)]
    let owners=SpotChartOwner.matches(base,in:candidates+[(b,"Paper · 2",shared)])
    guard let owner=owners.first,owners.count==2,owner.project==a,owners[1].project==b,
          base.digest==other.digest,base.purposeSHA256 != other.purposeSHA256,
          SpotChartOwner.matches(base,in:candidates)==[owner],
          SpotChartOwner.matches(other,in:candidates).map(\.project)==[b] else{
        throw WorkError("Wanted chart ownership ignored the file occurrence or purpose record.")
    }
    let linked=try SpotReference(wantedChart:first,owner:owner)
    var state=SpotReadState()
    state.reference=linked;state.started(condition:"M1");_=state.apply(.ready)
    state.target=linked.patches.first;_=state.apply(.reading(xyz:[10,10,10],lab:Lab(l:44,a:0,b:0)))
    guard state.comparison(reference:linked.key)?.count==1 else{throw WorkError("Missing wanted spot check.")}
    for next in [try SpotReference(wantedChart:first,owner:owners[1]),try SpotReference(wantedChart:second,owner:owner),base] {
        state.reference=next
        guard next.key != linked.key,state.comparison(reference:next.key)==nil,state.checkBreakdown(reference:next.key)==nil,
              state.readings(reference:next.key).isEmpty else{throw WorkError("Spot readings followed a different project, purpose record or unowned copy.")}
    }
    try Data(contentsOf:second.appendingPathComponent("target-purpose.json")).write(to:first.appendingPathComponent("target-purpose.json"))
    guard try SpotChartOwner.matches(SpotReference(wantedChart:first),in:candidates).isEmpty else{
        throw WorkError("A replaced wanted colors manifest kept a prior project association.")
    }
    try verifySpotCSV(in:root.appendingPathComponent("Spot recovery"),reference:linked)
    print("Verified wanted chart identities, two project owners, distinct aims for identical RGB, replaced and missing Spot CSVs and legacy checks.")
}

private func verifySpotCSV(in root:URL,reference:SpotReference)throws {
    let folder=root.appendingPathComponent("Spot checks",isDirectory:true)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    let source=root.appendingPathComponent("Original.csv"),file=folder.appendingPathComponent("Check.csv")
    let original=Data("Reading,Sample\n1,A1\n".utf8),replacement=Data("Reading,Sample\n1,B1\n".utf8)
    try original.write(to:source)
    let record=SpotCheck(id:UUID(),date:Date(),file:file.lastPathComponent,condition:"M1",patches:1,mean:4,largest:4,largestPatch:"A1",
                         reference:reference.name,referenceSHA256:reference.digest,fileSHA256:try OpenWork.stream(source).digest,
                         referenceProject:reference.project,referenceOccurrence:reference.occurrence,purposeSHA256:reference.purposeSHA256)
    guard record.status(in:root) == .missing,try record.restored(from:source,in:root)==record,record.status(in:root) == .verified else{
        throw WorkError("An absent Spot CSV did not recover at the recorded path.")
    }
    try replacement.write(to:file)
    var legacy=record;legacy.fileSHA256=nil
    guard legacy.status(in:root) == .legacy,record.status(in:root) == .changed,(try? record.restored(from:file,in:root))==nil else{
        throw WorkError("A changed Spot CSV passed a digest check or a legacy check claimed verified contents.")
    }
    let copy=try record.restored(from:source,in:root)
    var renamed=record;renamed.file=copy.file
    guard try JSONDecoder().decode(SpotCheck.self,from:JSONEncoder().encode(copy))==renamed,copy.file != record.file,
          copy.status(in:root) == .verified,try Data(contentsOf:file)==replacement,try Data(contentsOf:source)==original else{
        throw WorkError("Spot CSV recovery changed a summary, source or same-named replacement.")
    }
}
