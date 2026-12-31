import Foundation

/// Only the workspace can retire Current Work after the worker publishes its files
struct ProjectAddition {
    let work:ProfileProject,existing:ProfileProject
    let from:URL,to:URL,stage:URL,keptRoot:URL
    let before:Data,packages:[(URL,WorkRecord)],keepDestinationProof:Bool

    struct Copy {
        let after:ProfileProject,files:ProjectMergeFiles
    }

    func publish(journal:TaskJournal?=nil)throws->Copy {
        let fm=FileManager.default,inside=from.standardizedFileURL.path+"/"
        var p=existing
        let hadChart=p.chart != nil,destination=p.id
        var conditions=p.importedReadingConditions ?? [:]
        let differentPaper=ProjectFileSource.differentPaper(work.condition,p.condition)
        func recordConditions(_ files:[WorkFile]) {
            for file in files where file.ext=="ti3" {
                let key=file.id.uuidString
                if let prior=work.importedReadingConditions?[key] {conditions[key]=prior}
                else if differentPaper {conditions[key]=work.condition}
            }
        }
        recordConditions(ProjectFolderExport.directFiles(work))
        for (_,record) in packages where record.project==work.id {recordConditions(record.files)}
        if !conditions.isEmpty {p.importedReadingConditions=conditions}
        try fm.createDirectory(at:stage,withIntermediateDirectories:true)
        defer{try? fm.removeItem(at:stage)}
        // Unit paths are relative to both staging and the destination
        var units=[String]()
        journal?.phase("Checking proof assets for “"+p.title+"”")
        let proof=try ProjectMergeFiles.stageProof(from:from,to:to,staging:stage,keepDestination:keepDestinationProof)
        func carry(_ file:WorkFile)throws {
            journal?.phase("Copying "+file.name)
            let unit="Files/"+file.id.uuidString
            try ProjectFolderExport.copyTree(from.appendingPathComponent(unit),to:stage.appendingPathComponent(unit));units.append(unit)
            if let digest=file.digest,try OpenWork.stream(OpenWork.member(file,stage)).digest != digest {throw WorkError(file.name+" has changed since it was added to the work.")}
        }
        let targetOffset=p.targets.count
        for (index,url) in work.targets.enumerated() {
            let inventory=try LinkedTargetFolders.targetFiles(url,project:work.id)
            if let selected=work.activeGeneratedReference,selected.folderIndex==index,let digest=work.activeTarget,inventory[selected.filename] != digest {
                throw WorkError("The selected chart in “"+url.lastPathComponent+"” changed. Restore the original before adding Current Work.")
            }
            guard url.standardizedFileURL.path.hasPrefix(inside) else{p.targets.append(url);continue}
            journal?.phase("Copying target · "+url.lastPathComponent)
            let unit=".restored-targets/"+UUID().uuidString
            let staged=stage.appendingPathComponent(unit).appendingPathComponent(url.lastPathComponent)
            try ProjectFolderExport.copyTree(url,to:staged)
            guard try LinkedTargetFolders.targetFiles(staged,project:nil)==inventory else{throw ProjectMergeFiles.Conflict(file:url)}
            units.append(unit)
            p.targets.append(to.appendingPathComponent(unit).appendingPathComponent(url.lastPathComponent))
        }
        for (url,identity) in try TargetPreset.generatorsToCollect(for:work.targets,from:from,to:to) {
            journal?.phase("Retaining generator input · "+url.lastPathComponent)
            let copy=try ProjectFolderExport.keepCurve(url,in:stage,identity:identity)
            units.append("Referenced files/"+copy.deletingLastPathComponent().lastPathComponent)
        }
        p.carryTargetGroups(from:work,offset:targetOffset)
        for revision in work.revisions {
            if let original=revision.originalReadings {try carry(original)}
            if revision.keptWork==nil {
                journal?.phase("Copying profile · "+work.profileLabel(revision))
                let unit="Revisions/"+revision.id.uuidString
                try ProjectFolderExport.copyTree(from.appendingPathComponent(unit),to:stage.appendingPathComponent(unit));units.append(unit)
            }
        }
        try p.carryProfiles(work.revisions,groups:work.profileGroups)
        var extra=p.extraReadings ?? [],assigned=p.readingTargets ?? [:],preferred=p.measurementSelection ?? [:]
        for (key,value) in work.readingTargets ?? [:] where assigned[key]==nil {assigned[key]=value}
        for (key,value) in work.measurementSelection ?? [:] where preferred[key]==nil {preferred[key]=value}
        journal?.phase("Checking reading assignments")
        // A partial reading can fit several charts, so automatic assignment requires a unique match
        let charts=Explorer.loadDesigns(for:work,folder:from,packages:packages).compactMap{design in (try? WorkTable.read(design.url,indexOnly:true))?.first.map{(digest:design.file.digest,table:$0)}}
        for file in work.extraReadings ?? [] {
            try carry(file);extra.append(file)
            if assigned[file.id.uuidString]==nil,let table=(try? WorkTable.read(OpenWork.member(file,from)))?.first {
                let matches=Set(charts.compactMap{ChartMatch.assess(table,$0.table).verified ? $0.digest:nil})
                if matches.count==1 {assigned[file.id.uuidString]=matches.first}
            }
        }
        if let chart=work.chart {
            if !hadChart {
                for file in [chart.target]+chart.sessions.map(\.file)+(work.chartCompanions ?? []) {try carry(file)}
                p.chart=chart;p.chartCompanions=work.chartCompanions
            }else{
                units.append(try ProjectMergeFiles.stageChart(chart,companions:work.chartCompanions ?? [],from:from,in:stage,for:p))
                for session in chart.sessions {
                    if let digest=chart.target.digest {assigned[session.file.id.uuidString]=digest}
                }
                if let digest=chart.target.digest,preferred[digest]==nil,let last=chart.sessions.last {
                    preferred[digest]=last.file.id.uuidString
                }
            }
        }
        if !extra.isEmpty {p.extraReadings=extra};if !assigned.isEmpty {p.readingTargets=assigned};if !preferred.isEmpty {p.measurementSelection=preferred}
        if let names=work.readingNames {p.readingNames=(p.readingNames ?? [:]).merging(names){existing,_ in existing}}
        if let jobs=work.confirmedPrints {p.confirmedPrints=(p.confirmedPrints ?? [:]).merging(jobs){existing,_ in existing}}
        if let approvals=work.verificationFitApprovals {p.verificationFitApprovals=(p.verificationFitApprovals ?? [:]).merging(approvals){existing,_ in existing}}
        if let jobs=work.printJobs,!jobs.isEmpty {p.printJobs=(p.printJobs ?? [])+jobs}
        var checks=p.spotChecks ?? []
        for check in work.spotChecks ?? [] {
            journal?.phase("Checking "+check.file)
            guard check.status(in:from).available else{throw WorkError("Recover the original "+check.file+" before adding this work.")}
            var name=check.file,number=1
            let base=(check.file as NSString).deletingPathExtension,ext=(check.file as NSString).pathExtension
            while fm.fileExists(atPath:to.appendingPathComponent("Spot checks/"+name).path) || units.contains("Spot checks/"+name) {
                number+=1;name=base+" "+String(number)+(ext.isEmpty ? "":"."+ext)
            }
            try ProjectFolderExport.copyTree(from.appendingPathComponent("Spot checks/"+check.file),to:stage.appendingPathComponent("Spot checks/"+name));units.append("Spot checks/"+name)
            var renamed=check;renamed.file=name
            guard renamed.status(in:stage).available else{throw WorkError("The Spot Read file “"+check.file+"” changed during the copy. Check the original in Current Work before retrying.")}
            checks.append(renamed)
        }
        if !checks.isEmpty {p.spotChecks=checks}
        for sourceReadings in ProjectFolders.packages(in:from) where fm.fileExists(atPath:sourceReadings.path) {
            for package in try fm.contentsOfDirectory(at:sourceReadings,includingPropertiesForKeys:nil) where package.pathExtension=="lightpresswork" {
                journal?.phase("Copying readings · "+package.lastPathComponent)
                let unit=sourceReadings.lastPathComponent+"/"+package.lastPathComponent,staged=stage.appendingPathComponent(unit)
                var record=try OpenWork.package(package).record
                guard record.project==work.id else{throw WorkError("The reading package “"+package.lastPathComponent+"” belongs to another project.")}
                recordConditions(record.files)
                if !conditions.isEmpty {p.importedReadingConditions=conditions}
                try ProjectFolderExport.copyTree(package,to:staged)
                record.transferProject(to:p)
                try JSONEncoder().encode(record).write(to:staged.appendingPathComponent("work.json"),options:.atomic)
                let verified=try OpenWork.package(staged)
                guard verified.record.project==destination,verified.record.files==record.files else{throw WorkError("The project copy of “"+record.name+"” could not be verified.")}
                units.append(unit)
            }
        }
        try ProjectFolders.retainInternalInputs(of:work,from:from,in:stage)
        if proof != nil {try ProofScopeArchive.rebindCopiedRevisions(in:stage,from:work,to:p)}
        if p.activeTarget==nil,!hadChart {
            p.activeTarget=work.activeTarget
            if var ref=work.activeGeneratedReference,work.targets.indices.contains(ref.folderIndex) {
                ref.folderIndex+=targetOffset;p.activeGeneratedReference=ref
            }else{p.activeChartID=work.activeChartID}
        }
        p.modified=Date()
        guard units.allSatisfy({fm.fileExists(atPath:stage.appendingPathComponent($0).path) && !fm.fileExists(atPath:to.appendingPathComponent($0).path)}) else{
            throw WorkError("Lightpress couldn’t verify the copy. The project hasn’t changed.")
        }
        guard try Data(contentsOf:to.appendingPathComponent("project.json"))==before else{throw ProjectMergeFiles.Conflict(file:to.appendingPathComponent("project.json"))}
        var changes=ProjectMergeFiles(folder:to)
        do {
            if let proof {try changes.publishProof(proof,journal:journal)}
            for unit in units {
                try changes.publish(stage.appendingPathComponent(unit),at:to.appendingPathComponent(unit),journal:journal)
            }
            let missing=try TargetPreset.missingGeneratorInputs(for:Array(p.targets.dropFirst(targetOffset)),in:to)
            if !missing.isEmpty {throw ProjectImportPlan.MissingInputs(files:missing)}
            journal?.phase("Updating records in “"+p.title+"”")
            for (url,_) in packages where url.deletingLastPathComponent().resolvingSymlinksInPath().path==keptRoot.resolvingSymlinksInPath().path {
                let manifest=url.appendingPathComponent("work.json"),old=try Data(contentsOf:manifest)
                var kept=try WorkRecord.read(at:manifest,from:old)
                guard kept.project==work.id else{throw ProjectMergeFiles.Conflict(file:manifest)}
                let prefix=from.resolvingSymlinksInPath().path+"/"
                if kept.files.contains(where:{OpenWork.member($0,url).resolvingSymlinksInPath().path.hasPrefix(prefix)}) {
                    throw WorkError("Collect the files in Current Work before adding them to this project. An older import still uses a file in the Current Work folder.")
                }
                kept.transferProject(to:p)
                try changes.replace(manifest,expected:old,with:JSONEncoder().encode(kept))
                _=try OpenWork.package(url)
            }
            // The native record pins each printed page inventory at its final path
            let record=try p.nativeRecord(in:to),after=try ProjectRecordIssue.decode(record,matching:p.id)
            guard after==p else{throw WorkError("Lightpress couldn’t verify the merged project record.")}
            try changes.replace(to.appendingPathComponent("project.json"),expected:before,with:record)
            if proof != nil {guard try ProofScopeArchive.open(to)?.hasWork==true else{throw WorkError("Couldn’t find the copied proof in “"+p.title+"”. Check the saved proof in Current Work and try again.")}}
            try changes.checkRecords()
            return Copy(after:after,files:changes)
        }catch{try rollback(changes,after:error,journal:journal)}
    }

    func rollback(_ changes:ProjectMergeFiles,after cause:Error,journal:TaskJournal?)throws->Never {
        journal?.phase("Rolling back Add to “"+existing.title+"”")
        do{try changes.restore(journal:journal){}}
        catch{throw WorkError(failureDetail(cause)+"\nCould not fully roll back Add to Project. Check "+to.path+".\n"+failureDetail(error))}
        throw cause
    }
}
