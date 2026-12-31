import Foundation

func verifyChartSelection(in root:URL)throws {
    func check(_ ok:@autoclosure ()throws->Bool,_ message:String)throws {
        guard try ok() else{throw WorkError("Chart selection · "+message)}
    }
    let fm=FileManager.default
    func file(_ name:String,_ text:String)throws->WorkFile {
        var f=WorkFile(id:UUID(),path:name)
        let url=OpenWork.ownedMember(f,root)
        try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data(text.utf8).write(to:url)
        f.digest=try OpenWork.stream(url).digest
        return f
    }
    let layout="CTI2\nNUMBER_OF_FIELDS 5\nBEGIN_DATA_FORMAT\nSAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 2\nBEGIN_DATA\n1 A1 0 0 0\n2 A2 100 100 100\nEND_DATA\n"
    let rows="CTI3\nDEVICE_CLASS OUTPUT\nCOLOR_REP RGB_LAB\nMEASUREMENT_CONDITION M1\nNUMBER_OF_FIELDS 8\nBEGIN_DATA_FORMAT\nSAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 2\nBEGIN_DATA\n1 A1 0 0 0 10 0 0\n2 A2 100 100 100 96 1 1\nEND_DATA\n"
    try verifyPickerImports(in:root.appendingPathComponent("Picker"),layout:layout,rows:rows)
    var p=ProfileProject(id:UUID(),name:"Test")
    func pair(_ name:String,_ role:String,_ secondRole:String?=nil)throws->WorkRecord {
        let roles=try file("patch-roles.csv","sample_id,role,chart\n1,\(role),Trial\n2,\(secondRole ?? role),Trial\n")
        var chart=try file("Trial.ti2",layout)
        chart.dependencies=[roles.id]
        let raw=try file("Trial.ti3",rows)
        var record=WorkRecord(name:name,files:[chart,roles,raw],project:p.id)
        record.targets[raw.id.uuidString]=chart.id.uuidString;record.requiredRoleTargets=[chart.id]
        return record
    }
    let a=try pair("Characterization","fit"),b=try pair("Verification","validation")
    let first=a.files[2],second=b.files[2],digest=a.files[0].digest!
    let packages=[(root,a),(root,b)]
    func reopen(_ p:ProfileProject,_ entries:[(URL,WorkRecord)])throws->ProjectMeasurements {
        var project=try JSONDecoder().decode(ProfileProject.self,from:JSONEncoder().encode(p))
        project.restoreInputs(for:4)
        let designs=Explorer.loadDesigns(for:project,folder:root,packages:entries)
        guard let data=try Explorer.loadMeasurements(project,folder:root,designs:designs,packages:entries) else{throw WorkError("The chosen reading is missing.")}
        return data
    }
    func overview(_ entries:[(URL,WorkRecord)],project:ProfileProject)->Bool {
        let designs=Explorer.loadDesigns(for:project,folder:root,packages:entries)
        let measured=try? Explorer.loadMeasurements(project,folder:root,designs:designs,packages:entries)
        return Explorer.chartProgress(project,folder:root,designs:designs,packages:entries,current:measured).complete
    }
    let strip=try pair("Proof samples","diagnostic")
    let unmeasured=WorkRecord(name:"No readings",files:Array(a.files.prefix(2)),project:p.id)
    try check(!overview([(root,strip)],project:p),"A diagnostic chart completed the profiling measurement step.")
    try check(!overview([(root,b)],project:p),"Held-out measurements completed the profiling measurement step.")
    try check(!overview([(root,b),(root,unmeasured)],project:p),"An identical but unmeasured fitting target borrowed a validation print.")
    for entries in [packages,Array(packages.reversed())] {
        try check(overview(entries,project:p),"A separate verification print hid the completed characterization chart.")
    }
    p.useInputs(chart:digest,readings:first.id.uuidString,for:4)
    p.useInputs(chart:digest,readings:second.id.uuidString,for:4)
    p.useInputs(chart:digest,readings:first.id.uuidString,for:5)
    for entries in [packages,Array(packages.reversed())] {
        let data=try reopen(p,entries)
        try check(data.selection?.file.id==second.id && data.target?.file.id==b.files[0].id,"A saved selection followed a digest collision.")
        let work=try data.work(for:p.id)
        let plan=try work.patchPlan(second,table:data.selection!.table)
        try check(plan.fitCount==0 && plan.holdoutCount==2 && plan.manifestSHA256==b.files[1].digest,"The verification print contributed fitting patches.")
        try check(try data.selectedDesign?.fittingPurpose() == .verification,"Build did not recognize a verification-only manifest.")
        var positive=data;positive.selection=data.resolveSelection(first.id.uuidString)
        let other=try positive.work(for:p.id)
        try check(try other.patchPlan(first,table:positive.selection!.table).fitCount==2,"The characterization print inherited verification roles.")
        try check(data.resolveSelection(second.digest)==nil,"A hash identified one of two independent prints.")
    }
    for file in [first,second] {
        let input=OpenWork.ownedMember(file,root)
        guard let data=try ProjectRelationships.originalMeasurements(at:input,in:p,folder:root,packages:packages),
              let picked=data.selection,picked.file.id==file.id else{throw WorkError("The TI3 chooser lost the selected project reading.")}
        let work=try data.work(for:p.id),plan=try work.patchPlan(file,table:picked.table)
        try check(plan.fitCount==(file.id==first.id ? 2:0),"The TI3 chooser read patch roles from a different chart.")
    }
    do {
        var loose=ProfileProject(id:p.id)
        let job=PrintJobSnapshot(id:UUID(),printed:Date(),targetSHA256:digest,name:"Check",condition:[:],pages:[],inspection:"")
        loose.extraReadings=[second];loose.printJobs=[job];loose.confirmedPrints=[second.id.uuidString:job.id]
        let chart=WorkRecord(name:"Check",files:Array(b.files.prefix(2)),project:p.id,requiredRoleTargets:[b.files[0].id])
        guard let known=try ProjectRelationships.originalMeasurements(at:OpenWork.ownedMember(second,root),in:loose,folder:root,packages:[(root,chart)]),
              let input=known.selection else{throw WorkError("The original measurement chooser lost a confirmed print.")}
        try check(try known.work(for:p.id).patchPlan(second,table:input.table).fitCount==0,"The confirmed print lost its held-out rows.")
        loose.useInputs(chart:nil,readings:second.id.uuidString,for:4)
        let designs=Explorer.loadDesigns(for:loose,folder:root,packages:[(root,chart)])
        let detached=try Explorer.loadMeasurements(loose,folder:root,designs:designs,packages:[(root,chart)])
        try check(detached?.ready != true,"The same verified readings became eligible through No Target.")
        loose.confirmedPrints=nil
        try check(try Explorer.loadMeasurements(loose,folder:root,designs:designs,packages:[(root,chart)])?.ready==true,
                  "Clearing a mistaken identification left the loose TI3 attached to the old print.")
    }
    let selected=try reopen(p,packages)
    let original=OpenWork.ownedMember(second,root),moved=root.appendingPathComponent("Moved.ti3")
    try fm.moveItem(at:original,to:moved)
    let offline=try reopen(p,packages)
    try check(offline.selection==nil && offline.sets.count==1 && !offline.issues.isEmpty,"A missing print was replaced or its recovery warning was hidden.")
    try Data(rows.replacingOccurrences(of:"M1",with:"M2").utf8).write(to:original)
    try check(try reopen(p,packages).selection==nil,"A changed local print kept its condition.")
    let now=selected.sets.first{$0.file.id==first.id}!,old=selected.selection!
    guard let comparison=SharedPatches(now:now.table,earlier:old.table,commonTarget:true) else{throw WorkError("Expected common patches.")}
    let current=DriftComparisonReceipt.Reading(name:"Now",url:now.url,original:first,table:now.table,condition:"M1",precision:nil,project:p)
    let foreign=ProfileProject(id:UUID(),name:"Other printer")
    let prior=DriftComparisonReceipt.Reading(name:"Before",url:old.url,original:second,table:old.table,condition:"M1",precision:nil,project:foreign)
    let receipt=root.appendingPathComponent("Drift comparison.json")
    func archive(_ progress:Progress)throws->OpenWork {
        try DriftComparisonReceipt.archive(current,prior,comparison:comparison,records:[a,b],filingIn:p,receipt:receipt,progress:progress)
    }
    let changed=Result{try archive(Progress())}
    guard case .failure=changed else{throw WorkError("Comparison accepted changed readings.")}
    try fm.removeItem(at:original);try fm.moveItem(at:moved,to:original)
    let canceled=Progress(totalUnitCount:3)
    canceled.requestFileCancellation()
    do {_=try archive(canceled);throw WorkError("Canceled comparison was saved.")}
    catch is FileOperationCancelled {}
    try check(!fm.fileExists(atPath:receipt.path),"Canceling a comparison left a receipt.")
    let progress=Progress(totalUnitCount:3)
    let saved=try archive(progress)
    progress.requestFileCancellation()
    try check(!progress.isCancelled && !progress.isCancellable,"A late cancel could discard the completed comparison.")
    let package=root.appendingPathComponent("Comparison.lightpresswork")
    try saved.keep(to:package,staging:root.appendingPathComponent("Stage"),progress:Progress())
    let kept=try OpenWork.package(package)
    try check(progress.isFinished && kept.record.files.filter{kept.record.isComparisonEvidence($0)}.count==2,"Lost drift evidence.")
    let report=try JSONDecoder().decode(DriftComparisonReceipt.self,from:Data(contentsOf:receipt))
    try check(report.inputs.map(\.sourceOccurrence)==[first.id,second.id] && report.inputs[1].occurrence != second.id,"The comparison lost the original or reused a print ID.")
    var legacy=kept.record
    for i in legacy.files.indices {legacy.files[i].comparisonEvidence=nil}
    try check(try reopen(p,packages+[(package,legacy)]).sets.count==2,"A legacy receipt added a fit candidate.")
    let refreshed=try reopen(p,packages+[(package,kept.record)])
    try check(Set(refreshed.forBuild.sets.map(\.file.id))==Set([first.id,second.id]),"A comparison changed the available measurements.")
    var loose=try file("Separate.ti3",rows)
    loose.verificationOnly=true
    var standalone=WorkRecord(name:"Unassigned",files:[loose],project:p.id)
    standalone.targets[loose.id.uuidString]="none"
    let all=packages+[(root,standalone)]
    try check(p.hasUnassignedReadings(in:all),"An explicit unassigned reading was hidden.")
    p.useInputs(chart:nil,readings:loose.id.uuidString,for:4)
    let unassigned=try reopen(p,all)
    try check(unassigned.target==nil && unassigned.selection?.file.id==loose.id && unassigned.forBuild.sets.isEmpty,"Unassigned verification lost its restriction.")
    try check(!overview([(root,standalone)],project:p),"An unapproved verification set counted as fitting measurements.")
    try check((try? p.approveVerificationFit(unassigned))==nil,"An unassigned print bypassed its chart roles.")
    var bare=a
    bare.files.remove(at:1);bare.files[0].dependencies=nil;bare.requiredRoleTargets=nil
    let mixed=try pair("With holdouts","validation","build")
    for (record,label) in [(bare,"Purpose not recorded"),(mixed,"Characterization chart"),(b,"Verification chart"),(strip,"Diagnostic chart")] {
        var reserved=record,project=ProfileProject(id:p.id)
        let slot=reserved.files.count-1
        reserved.files[slot].verificationOnly=true
        let reading=reserved.files[slot],entries=[(root,reserved)]
        project.useInputs(chart:digest,readings:reading.id.uuidString,for:4)
        let data=try reopen(project,entries)
        try check(data.selectedDesign?.originAndPurpose=="Imported target · "+label,"Wrong saved chart origin or purpose.")
        try check(data.forBuild.sets.isEmpty && project.verificationStatus(of:reading)=="Verification only",
                  "A verification import was eligible before approval.")
        if record.name==b.name || record.name==strip.name {
            try check(try data.verificationFitInput()==nil && (try? project.approveVerificationFit(data))==nil,
                      "A verification-only or diagnostic chart became eligible for Build.")
            continue
        }
        try check(try data.verificationFitInput()?.file.id==reading.id,"An eligible verification import could not be reviewed.")
        try project.approveVerificationFit(data)
        let saved=try JSONDecoder().decode(ProfileProject.self,from:JSONEncoder().encode(project))
        let approved=try reopen(saved,entries)
        try check(approved.forBuild.selection?.file.id==reading.id && overview(entries,project:saved) &&
                  saved.verificationStatus(of:reading)=="Approved for Build" && saved.verificationStatus(of:approved.selection!.file)=="Approved for Build",
                  "Approval or its status was lost on reopening.")
        var changed=reading;changed.digest="other"
        try check(saved.applyingFitApproval(to:changed).verificationOnly==true,"Approval survived a file change.")
        if record.name==mixed.name {
            let plan=try approved.work(for:p.id).patchPlan(reading,table:approved.selection!.table)
            try check(plan.roles==[.holdout,.fit],"Approval promoted a protected row into the fit.")
            var invalid=ProjectMeasurements(target:data.target)
            invalid.selection=data.selection;invalid.rolesRequired=true
            let mismatch=try file("patch-roles.csv","sample_id,role,chart\n3,build,Trial\n2,build,Trial\n")
            var unverified=record.files[1];unverified.digest=nil
            for files in [[],[(mismatch,OpenWork.ownedMember(mismatch,root))],[(record.files[1],OpenWork.ownedMember(mismatch,root))],
                          [(unverified,OpenWork.ownedMember(unverified,root))]] {
                invalid.patchFiles=files
                try check((try? invalid.verificationFitInput())==nil && (try? project.approveVerificationFit(invalid))==nil,
                          "A missing, mismatched, changed or unverified role file qualified for approval.")
            }
            let printed=SupplementalTarget.Impression(rgb:[1,1,1],role:"holdout",wanted:Lab(l:96,a:1,b:1))
            for (purpose,expected) in [(SupplementalTarget.Purpose.verification,"Wanted colors chart"),(.diagnostic,"Local diagnostic strip"),(.characterization,"Refinement chart")] {
                let target=SupplementalTarget(purpose:purpose,profileSHA256:nil,fitSHA256:nil,patches:[printed])
                let receipt=try file("target-purpose.json",String(decoding:JSONEncoder().encode(target),as:UTF8.self))
                let files=data.patchFiles+[(receipt,OpenWork.ownedMember(receipt,root))]
                let generated=ImportedTargetDesign(file:data.target!.file,url:data.target!.url,pages:[],companions:files,requiresRoles:true,generatedIndex:0)
                try check(generated.originAndPurpose=="Generated in Lightpress · "+expected,"A generated target lost its purpose.")
                invalid.patchFiles=files
                try check(try invalid.verificationFitInput()==nil,"A supplemental target was offered as a new baseline.")
            }
        }
    }
    let firstDate=Date(timeIntervalSince1970:100)
    let capture=AcquisitionAttempt(id:UUID(),date:firstDate,targetSHA256:digest,printJobID:nil,mode:"M1",priorReadingsSHA256:nil,rawSHA256:first.digest,
        outcome:.complete,observations:2,expected:2,spectralBands:0,exitStatus:0,message:"Saved",rawFile:first.id)
    let retry=AcquisitionAttempt(id:UUID(),date:firstDate.addingTimeInterval(300),targetSHA256:digest,printJobID:nil,mode:"M1",priorReadingsSHA256:first.digest,
        rawSHA256:first.digest,outcome:.unchanged,observations:2,expected:2,spectralBands:0,exitStatus:0,message:"Unchanged",parentAttemptID:capture.id)
    let history=ReadingSessions([capture,retry])
    try check(history.history[first.id]?.count==2 && history.lastMeasurement(first)?.date==firstDate,"An empty retry changed the comparison date.")
    print("Verified chart origin and purpose, fit approvals on reopen and protected verification rows.")
    print("Verified reading identity, role collisions in both orders, verification restrictions, drift saves, and retry dates.")
}
