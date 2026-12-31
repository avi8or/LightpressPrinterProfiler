import Foundation

extension ProjectInputFiles {
    struct Publication {
        let project:ProfileProject
        fileprivate let published:PublishedCandidatePackage
        var package:URL {published.url}
        func discard()throws {try published.rollBackImport()}
    }

    /// Publishes the input package and returns the project update for the caller to commit
    func publish(to project:ProfileProject,folder:URL,matching:ImportedTargetDesign?,ownership:ImportOwnership,progress:Progress,verificationOnly:Bool=false,versionOf:ProjectReading.Version?=nil,expectedProfile:CatalogProfile?=nil,journal:TaskJournal?=nil)throws->Publication {
        if progress.isCancelled {throw FileOperationCancelled()}
        journal?.phase("Checking the selected project files")
        var p=project
        let table=try readings.map{url -> WorkTable in
            guard let table=try WorkTable.read(url).first,table.sourceDigest != nil else{throw WorkError("Couldn’t read "+url.lastPathComponent+".")}
            try ProjectChart.check(table,against:nil)
            return table
        }
        var target=self.target
        if let readings,let table,target==nil {
            // The TI2 name and SAMPLE_ID identify the rows to exclude via patch-roles.csv
            let parent=readings.deletingLastPathComponent()
            if try ChartAssets.requiresRoles(in:parent) {
                let matches=try ChartAssets.designs(in:parent,project:p.id,index:p.targets.count).filter{design in
                    let chart=try ProjectMeasurements.Input(design.file,design.url,indexOnly:true)
                    return ChartMatch.assess(table,chart.table).verified
                }
                guard matches.count==1 else{throw WorkError("Select the matching TI2 and TI3 together so Lightpress can identify the patch roles.")}
                if let matching,matching.requiresRoles {
                    let roles=matching.companions.first{$0.0.name=="patch-roles.csv"}?.0.digest
                    guard roles != nil,roles==matches[0].companions.first(where:{$0.0.name=="patch-roles.csv"})?.0.digest else {
                        throw WorkError("The project chart and the chart beside these readings have different patch roles. Select the TI2 and TI3 that belong together.")
                    }
                }
                target=matches[0].url
            }
        }
        var files=[target,readings,profile].compactMap{$0}
        if let target {files += try ChartAssets.companions(for:target).filter{!files.contains($0)}}
        var work=try OpenWork.open(files)
        work.record.project=p.id;work.record.projectName=p.title
        func index(_ url:URL)throws->Int {
            guard let i=work.record.files.firstIndex(where:{work.urls[$0.id]?.standardizedFileURL==url.standardizedFileURL}) else{
                throw WorkError("Choose a file for "+url.lastPathComponent+".")
            }
            return i
        }
        var reference:WorkTable?,addedTarget:UUID?,copying=Set<UUID>()
        if let target {
            let i=try index(target)
            guard let chart=try WorkTable.read(target,indexOnly:true).first,let digest=chart.sourceDigest else{throw WorkError("Couldn’t read "+target.lastPathComponent+".")}
            work.record.files[i].digest=digest
            _=try ProjectChart(file:work.record.files[i],chart:chart)
            addedTarget=work.record.files[i].id;reference=chart;p.activeGeneratedReference=nil
        }else if let matching {
            reference=try ProjectMeasurements.Input(matching.file,matching.url,indexOnly:true).table
            if readings != nil {
                copying=try work.attach(matching)
                addedTarget=matching.file.id
            }
        }
        if (target != nil || readings != nil) && p.activeTarget != reference?.sourceDigest {p.activeTarget=reference?.sourceDigest}
        if let addedTarget {
            if target==nil,let matching {try p.chooseDesign(matching)}
            else{p.activeChartID=addedTarget}
        }
        if let readings,let table {
            try ProjectChart.check(table,against:reference)
            let i=try index(readings),key=work.record.files[i].id.uuidString
            work.record.files[i].digest=table.sourceDigest
            work.record.files[i].readingInfo = .init(table)
            if verificationOnly || versionOf?.original.verificationOnly==true {work.record.files[i].verificationOnly=true}
            if let versionOf {
                if let digest=versionOf.chart,digest != reference?.sourceDigest {throw WorkError("Choose the original chart to verify this version of the readings.")}
                work.record.files[i].requiredPatchRoles=versionOf.original.requiredPatchRoles
                work.record.files[i].comparisonEvidence=versionOf.original.comparisonEvidence
                if let condition=versionOf.importedCondition {
                    if p.importedReadingConditions==nil {p.importedReadingConditions=[:]}
                    p.importedReadingConditions?[key]=condition
                    work.record.retainImportedConditions(in:p)
                }
            }
            // Package associations use local file IDs while project associations use the chart digest
            if let addedTarget {work.record.targets[key]=addedTarget.uuidString}
            let reading=work.record.files[i]
            work.preservePatchRoles(for:reading,table:table)
            if versionOf != nil {_=try work.patchPlan(reading,table:table)}
            if let chart=reference?.sourceDigest {
                if p.readingTargets==nil {p.readingTargets=[:]}
                p.readingTargets?[key]=chart
            }
            if p.measurementSelection==nil {p.measurementSelection=[:]}
            p.measurementSelection?[p.activeTarget ?? "no-target"]=key
        }
        let packageID=UUID(),parent=folder.appendingPathComponent(ProjectFolders.category(work.record))
        let package=parent.appendingPathComponent(packageID.uuidString+".lightpresswork")
        let stage=parent.appendingPathComponent(".import-"+UUID().uuidString)
        let copy=parent.appendingPathComponent(".copy-"+UUID().uuidString)
        let fm=FileManager.default
        defer{try? fm.removeItem(at:stage);try? fm.removeItem(at:copy)}
        progress.totalUnitCount=Int64(work.record.files.count)
        try work.keep(to:stage,staging:copy,progress:progress,ownership:ownership,copying:copying,job:journal)
        journal?.phase("Verifying the project files")
        let stored=try OpenWork.package(stage,journal:journal,progress:progress)
        guard stored.problems.isEmpty else{throw WorkError(stored.problems.joined(separator:"\n"))}
        if let expectedProfile {
            guard expectedProfile.canImportRevision,expectedProfile.url.standardizedFileURL==profile?.standardizedFileURL,
                  stored.record.files.filter(\.isProfile).count==1 else{throw WorkError("Choose an available printer profile.")}
        }
        for file in stored.record.files where file.isProfile {
            journal?.phase("Checking the printer profile")
            let profile=try WorkICC(stored.url(file))
            guard profile.purpose=="Printer output" else{throw WorkError("Choose a printer profile.")}
            guard file.digest==profile.digest,expectedProfile.map({$0.digest==profile.digest}) ?? true else{
                throw WorkError("“"+(expectedProfile?.name ?? file.name)+"” changed after selection. Restore the original profile or use Choose File to import the replacement.")
            }
            let revision=ProjectRevision(id:UUID(),name:file.name,added:Date(),keptWork:packageID,occurrence:file.id,
                                         profileDescription:profile.name,importedSHA256:file.digest)
            try p.appendProfile(revision,to:nil,named:revision.title)
        }
        let published=try PublishedCandidatePackage(staging:stage,destination:package,verified:stored)
        try progress.beginPublication()
        journal?.phase("Saving the verified project files")
        try fm.moveItem(at:stage,to:package)
        return Publication(project:p,published:published)
    }
}

extension OpenWork {
    @discardableResult
    mutating func attach(_ chart:ImportedTargetDesign)throws->Set<UUID> {
        if chart.requiresRoles,!chart.companions.contains(where:{$0.0.name=="patch-roles.csv"}) {
            throw WorkError("The target is missing patch-roles.csv. Restore the original chart folder before importing.")
        }
        var attached=Set<UUID>()
        for (file,url) in [(chart.file,chart.url)]+chart.companions {
            if let previous=record.files.first(where:{$0.id==file.id}) {
                guard previous.digest==file.digest else{throw WorkError("The project assigns different files to "+file.name+".")}
            }else{
                record.files.append(file);urls[file.id]=url
            }
            attached.insert(file.id)
        }
        depend(chart.file,on:chart.companions.map{$0.0})
        if chart.requiresRoles {record.requiredRoleTargets=Array(Set(record.requiredRoleTargets ?? []).union([chart.file.id]))}
        return attached
    }
}
