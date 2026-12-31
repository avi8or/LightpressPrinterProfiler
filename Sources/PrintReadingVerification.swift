import Foundation

func verifyPrintReadings(_ project:ProfileProject,folder:URL,packages:[(URL,WorkRecord)],chart:ImportedTargetDesign,digest:String,input:ProjectMeasurements.Input)throws {
    let print=PrintJobSnapshot(id:UUID(),printed:Date(),targetSHA256:digest,name:"Print 1",condition:project.condition,pages:[],inspection:"")
    let colliding=[1,2].map{index in
        PrintJobSnapshot(id:UUID(uuidString:"10203040-0000-4000-8000-00000000000\(index)")!,printed:print.printed,targetSHA256:digest,name:print.name,
            condition:["printerUnit":"Unit \(index)","baseMedium":"Media \(index)","qualitySetting":"Fine"],pages:[],inspection:"")
    }
    guard Set(colliding.map{$0.historyID(among:colliding)}).count==2,colliding[0].historyID(among:colliding)==colliding[0].id.uuidString,
          colliding[1].runDetails.contains("Unit 2"),colliding[1].runDetails.contains("Media 2"),colliding[1].runDetails.contains("Fine") else{
        throw WorkError("Identically named print runs could not be distinguished by their IDs and settings.")
    }
    var p=project
    p.printJobs=[print]
    let file=input.file,id=file.id.uuidString
    func references(_ packages:[(URL,WorkRecord)])->[ProjectRelationships.PrintReading] {
        ProjectRelationships.printReadings(print.id,in:p,folder:folder,packages:packages)
    }
    guard references(packages).isEmpty else{throw WorkError("A chart match alone assigned a print.")}
    p.confirmedPrints=[id:print.id];p.readingNames=[id:"Dry"]
    var same=packages
    let twin=WorkFile(id:UUID(),path:file.path,digest:file.digest)
    same.append((folder,WorkRecord(name:"Other",files:[twin],project:p.id)))
    let identified=references(same)
    let inventory=ProjectRelationships(p,folder:folder,designs:[chart],packages:same,projects:[p])
    guard identified.count==1,let item=identified.first,item.file.id==file.id,item.label=="Dry · Confirmed",
          try item.verifiedURL().standardizedFileURL.path==input.url.standardizedFileURL.path,
          inventory.item(ProjectRelationships.printID(print.id))?.links.contains(where:{$0.1==ProjectRelationships.readingID(file.id)})==true else{
        throw WorkError("Record Print and inventory disagree about manually identified readings.")
    }
    let reading=ProjectReading(project:p.id,file:item.file,slot:item.slot)
    let opened=try reading.open(in:p,folder:folder,packages:same)
    try opened.record.requireBuildInput(file,table:input.table)
    guard opened.record.selected==file.id,opened.record.fileSources?[id]?.print?.id==print.id,
          try opened.patchPlan(file,table:input.table).holdoutCount==1 else{throw WorkError("Print Actions opened another occurrence or lost its roles.")}
    var moved=ProfileProject(id:UUID())
    moved.condition=["paperName":"Gloss"]
    var oldPrint=print;oldPrint.condition=["paperName":"Cotton"];moved.printJobs=[oldPrint];moved.confirmedPrints=p.confirmedPrints
    var record=WorkRecord(name:"Earlier proof",files:[file],project:p.id)
    let borrowed=UUID(),outside=UUID().uuidString
    record.fileSources=[id:ProjectFileSource(print:oldPrint,confirmedIn:p.id),
                        outside:ProjectFileSource(print:oldPrint,confirmedIn:borrowed)]
    record.transferProject(to:moved)
    var checks=ProjectMeasurements(target:try ProjectMeasurements.Input(chart.file,chart.url))
    checks.patchFiles=chart.companions;checks.rolesRequired=chart.requiresRoles
    checks.include(file,input.url,unassigned:true);checks.selection=checks.sets.first
    checks.bindSources(in:moved,records:[record])
    guard checks.comparisonOnly,!checks.ready,checks.forBuild.sets.isEmpty,
          record.fileSources?[outside]?.confirmedIn==borrowed else{
        throw WorkError("Transferred readings bypassed paper checks or reassigned a borrowed print.")
    }
    moved.confirmedPrints=nil
    checks.bindSources(in:moved,records:[record])
    guard !checks.comparisonOnly,checks.ready,checks.sources[id]?.print==nil,checks.sources[outside]?.comparisonOnly==true else{
        throw WorkError("Clearing an incorrect identification left a stale print association after a project transfer.")
    }
    p.confirmedPrints=nil
    guard references(packages).isEmpty else{throw WorkError("Removing a print identification retained a reading link.")}
    var captured=packages
    let attempt=AcquisitionAttempt(id:UUID(),date:Date(),targetSHA256:digest,printJobID:print.id,mode:"M1",priorReadingsSHA256:nil,
                                   rawSHA256:file.digest,outcome:.complete,observations:2,expected:2,spectralBands:0,exitStatus:0,message:"",rawFile:file.id)
    guard let index=captured.firstIndex(where:{$0.1.files.contains(file)}) else{throw WorkError("Missing print fixture.")}
    captured[index].1.acquisitionAttempts=[attempt]
    let reopened=try reading.open(in:p,folder:folder,packages:captured)
    guard reopened.record.acquisition(for:file)?.id==attempt.id else{throw WorkError("Opening an acquired reading lost its receipt.")}
    let recorded=references(captured+captured)
    guard recorded.count==1,recorded.first?.origin=="Acquired",recorded.first?.file.id==file.id else{
        throw WorkError("An acquisition disappeared or was mistaken for a manual print identification.")
    }
    var legacy=WorkRecord(name:"Archived measurement",files:[file],project:p.id)
    legacy.printJobs=[oldPrint]
    legacy.acquisitionAttempts=[attempt]
    legacy.acquisitionAttempts?[0].rawFile=nil
    let archived=references([(folder,legacy)])
    legacy.transferProject(to:moved)
    checks.bindSources(in:moved,records:[legacy])
    guard archived.count==1,archived.first?.origin=="Acquired",checks.comparisonOnly,!checks.ready else{
        throw WorkError("The only match for a legacy scan lost its recorded print or its paper restriction after transfer.")
    }
    legacy.files.append(twin)
    checks.bindSources(in:moved,records:[legacy])
    guard checks.sources[id]?.print==nil,checks.sources[twin.id.uuidString]?.print==nil else{
        throw WorkError("A legacy print was guessed from identical measurement bytes.")
    }
    legacy.files=[file]
    legacy.acquisitionAttempts=[AcquisitionAttempt(id:UUID(),date:Date(),targetSHA256:digest,printJobID:nil,mode:"M1",
        priorReadingsSHA256:nil,rawSHA256:file.digest,outcome:.complete,observations:2,expected:2,spectralBands:0,exitStatus:0,message:"")]
    checks.bindSources(in:moved,records:[legacy])
    guard checks.sources[id]?.print==nil,checks.ready else{
        throw WorkError("A scan with no print assignment inherited a job from its project.")
    }
    legacy.acquisitionAttempts?[0].rawFile=file.id
    var another=legacy
    another.acquisitionAttempts=[attempt]
    for records in [[legacy,another],[another,legacy]] {
        checks.bindSources(in:moved,records:records)
        guard checks.comparisonOnly,!checks.ready,checks.sources[id]?.print==nil else{
            throw WorkError("Record order decided which conflicting scan receipt to use.")
        }
    }
}
