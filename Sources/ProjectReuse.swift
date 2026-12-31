import Foundation

struct ProjectReuseBatch {
    let destination:ProfileProject
    let plan:ProjectRelationships.Reuse
    var ownership:ImportOwnership = .link
    var useReadings=false
    var selection:String {plan.selection}
    var category:String {ProjectFolders.category(plan.work.record)}
    var count:Int {plan.count}
    var use:(stage:Int,target:String?,reading:WorkFile,revision:UUID?)? {
        guard useReadings,let input=plan.input else{return nil}
        return (plan.revisions.isEmpty ? 4:6,input.target,input.file,plan.revisions.first?.id)
    }

    func publish(in root:URL,progress:Progress=Progress(),journal:TaskJournal?=nil)throws->[PublishedCandidatePackage] {
        [try plan.publish(in:root,ownership:ownership,progress:progress,journal:journal)]
    }

    func discard(_ published:[PublishedCandidatePackage])throws {
        for package in published where package.url.lastPathComponent==plan.packageID.uuidString+".lightpresswork" {
            try package.rollBackImport()
        }
    }

    func applying(to project:ProfileProject)throws->ProfileProject {
        guard project.id==destination.id,project.condition==destination.condition else{
            throw WorkError("The destination project changed. Check the print settings and add the files again.")
        }
        var updated=project
        try updated.carryProfiles(plan.revisions,groups:plan.groups)
        if let use {
            updated.activeTarget=use.target
            updated.activeChartID=plan.work.record.targets[use.reading.id.uuidString].flatMap(UUID.init(uuidString:))
            updated.useInputs(chart:use.target,readings:use.reading.id.uuidString,for:use.stage)
            if let revision=use.revision {updated.validationProfileID=revision}
        }
        updated.modified=Date()
        return updated
    }
}

extension ProjectRelationships {
    struct Reuse {
        let packageID:UUID,label:String,selection:String,count:Int
        let work:OpenWork,revisions:[ProjectRevision],groups:[ProjectProfileGroup]
        let input:(file:WorkFile,target:String?)?
        var comparisonOnly:Bool {work.record.fileSources?.values.contains{$0.comparisonOnly==true}==true}
        fileprivate let selectedReadings:[UUID]
        func package(in root:URL)->URL {root.appendingPathComponent(packageID.uuidString+".lightpresswork")}
        func size()throws->Int64 {
            var missing=[String](),total:Int64=0
            for file in work.record.files {
                let url=try work.url(file)
                guard let values=try? url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey]),values.isRegularFile==true,
                      let size=values.fileSize,FileManager.default.isReadableFile(atPath:url.path) else{
                    missing.append(file.name);continue
                }
                total+=Int64(size)
            }
            guard missing.isEmpty else{throw WorkError("Locate these files in the source project before adding them. "+missing.joined(separator:", "))}
            return total
        }

        /// One directory rename publishes the entire verified selection
        @discardableResult
        func publish(in root:URL,ownership:ImportOwnership = .link,progress:Progress=Progress(),journal:TaskJournal?=nil)throws->PublishedCandidatePackage {
            if progress.isCancelled {throw FileOperationCancelled()}
            journal?.phase("Checking the selected project files")
            let fm=FileManager.default
            let staging=root.appendingPathComponent(".reuse-"+UUID().uuidString)
            let copy=root.appendingPathComponent(".copy-"+UUID().uuidString)
            defer{try? fm.removeItem(at:staging);try? fm.removeItem(at:copy)}
            if ownership == .copy,
               let available=ProjectFolderExport.availableSpace(in:root.deletingLastPathComponent()),
               try size()>available {throw WorkError("There isn’t enough space in the project folder. Clear space or add links instead.")}
            progress.totalUnitCount=Int64(work.record.files.count)
            try work.keep(to:staging,staging:copy,progress:progress,ownership:ownership,job:journal)
            journal?.phase("Verifying the project files")
            let stored=try OpenWork.package(staging,journal:journal,progress:progress)
            guard stored.problems.isEmpty else{throw WorkError(stored.problems.joined(separator:"\n"))}
            journal?.phase("Checking targets, readings and profiles")
            var charts=[String:WorkTable]()
            for chart in stored.record.files where chart.ext=="ti2" {
                let input=try ProjectMeasurements.Input(chart,stored.url(chart),indexOnly:true)
                _=try ProjectChart(file:chart,chart:input.table)
                charts[chart.id.uuidString]=input.table
                if stored.record.requiredRoleTargets?.contains(chart.id)==true {
                    guard stored.record.files.contains(where:{$0.name=="patch-roles.csv" && chart.dependencies?.contains($0.id)==true})
                    else{throw WorkError("Restore patch-roles.csv for “"+chart.name+"” before adding this target.")}
                }
            }
            for file in stored.record.files where selectedReadings.contains(file.id) {
                let input=try ProjectMeasurements.Input(file,stored.url(file))
                guard !input.table.simulated else{throw WorkError("Simulated readings are for practice. Choose a measured chart.")}
                let chart=stored.record.targets[file.id.uuidString].flatMap{charts[$0]}
                try ProjectChart.check(input.table,against:chart)
                if let chart,chart.rows.count != input.table.rows.count {
                    throw WorkError("Finish measuring “"+file.name+"” before adding it to another project.")
                }
                _=try stored.patchPlan(file,table:input.table)
            }
            for revision in revisions {
                guard let file=stored.record.files.first(where:{$0.id==revision.occurrence}),
                      try WorkICC(stored.url(file)).purpose=="Printer output" else{
                    throw WorkError("Choose an ICC printer output profile.")
                }
                try revision.verifyImport(file.digest)
                if let confirmation=revision.originalConfirmation {
                    let input=stored.record.buildInputs[file.id.uuidString]
                    try confirmation.verify(profile:file.digest,readings:stored.record.files.first{$0.id==input}?.digest)
                }
            }
            let published=try PublishedCandidatePackage(staging:staging,destination:package(in:root),verified:stored)
            try progress.beginPublication()
            journal?.phase("Saving the verified project files")
            try fm.moveItem(at:staging,to:published.url)
            return published
        }
    }

    func reuse(_ id:String,in destination:ProfileProject)throws->Reuse {
        try reuse([id],in:destination)
    }

    func reuse(_ ids:[String],in destination:ProfileProject)throws->Reuse {
        guard let first=ids.first,let row=item(first),project.id != destination.id,
              Set(ids).count==ids.count,ids.allSatisfy({item($0)?.reusable==true})
        else{throw WorkError("Choose a target, a complete chart reading, or a profile from another project.")}
        let label=ids.count==1 ? row.title:"\(ids.count) items from "+project.title
        var draft=ReuseDraft(inventory:self,destination:destination,work:OpenWork(record:WorkRecord(name:label,project:destination.id,projectName:destination.title)))
        var selections=[String](),inputs=[(file:WorkFile,target:String?)](),copied=[UUID:UUID]()
        for id in ids {
            switch destinations[id] {
            case .target(let chart):
                let added=try draft.addTarget(chart)
                selections.append(Self.chartID(added))
            case .reading(let set):
                let file=try draft.addReading(set)
                inputs.append((file,set.target))
                selections.append(Self.readingID(file.id))
            case .profile(let revision):
                let added=try draft.addProfile(revision,id:id)
                copied[revision.id]=added.id
                selections.append("profile/"+added.id.uuidString)
            default:throw WorkError("Select a target, a chart reading, or a profile.")
            }
        }
        try draft.bindEvidence()
        let input=inputs.count==1 && draft.revisions.count<=1 ? inputs.first:nil
        let groups=project.profileGroups.compactMap{group->ProjectProfileGroup? in
            var members=[UUID:Int]()
            for (id,n) in group.revisions {if let added=copied[id] {members[added]=n}}
            return members.isEmpty ? nil:ProjectProfileGroup(id:UUID(),name:group.name,revisions:members,next:group.next)
        }
        return Reuse(packageID:draft.packageID,label:label,selection:selections[0],count:ids.count,
                     work:draft.work,revisions:draft.revisions,groups:groups,input:input,selectedReadings:inputs.map{$0.file.id})
    }
}

/// Profiles and readings that share a source occurrence must share its new local ID
private struct ReuseDraft {
    let inventory:ProjectRelationships,destination:ProfileProject
    var work:OpenWork
    let packageID=UUID()
    var revisions=[ProjectRevision]()
    var ids=[UUID:UUID]()
    var records=[URL:WorkRecord]()
    var targets=[UUID:WorkFile]()

    mutating func add(_ file:WorkFile,_ url:URL,key:String?=nil,path:String?=nil)throws->WorkFile {
        guard let digest=file.digest else{throw WorkError("The saved checksum for “"+file.name+"” is missing.")}
        if let id=ids[file.id],let existing=work.record.files.first(where:{$0.id==id}) {
            guard existing.digest==digest else{throw WorkError("Two records disagree about the contents of “"+file.name+"”.")}
            return existing
        }
        let added=WorkFile(id:UUID(),path:path ?? file.path,digest:digest,readingInfo:file.readingInfo,
                           comparisonEvidence:file.comparisonEvidence,verificationOnly:file.verificationOnly,
                           paperWhiteEdit:file.paperWhiteEdit,paperCalibration:file.paperCalibration,requiredPatchRoles:file.requiredPatchRoles)
        ids[file.id]=added.id
        work.record.files.append(added);work.urls[added.id]=url
        if let key {
            var origin=inventory.sourceInfo(key)
            let project=inventory.project
            origin.path.append(.init(project:project.id,title:project.title,item:key,name:inventory.item(key)?.title ?? file.name,copied:Date()))
            if file.ext=="ti3",origin.importedCondition==nil,ProjectFileSource.differentPaper(project.condition,destination.condition) {
                origin.importedCondition=project.condition
            }
            origin.comparisonOnly=origin.conflicts(with:destination) || (origin.print==nil && origin.comparisonOnly==true)
            if work.record.fileSources==nil {work.record.fileSources=[:]}
            work.record.fileSources?[added.id.uuidString]=origin
        }
        return added
    }

    mutating func addTarget(_ design:ImportedTargetDesign)throws->WorkFile {
        if let added=targets[design.file.id] {return added}
        let key=ProjectRelationships.chartID(design.file)
        let chart=try add(design.file,design.url,key:key)
        targets[design.file.id]=chart
        let files=design.printFiles
        guard files.unlocated.isEmpty,files.pages.allSatisfy({page in design.companions.contains(where:{$0.1==page})}) else {
            throw WorkError("Locate the missing printable files for “"+chart.name+"” before adding this target.")
        }
        var names=[String:WorkFile]()
        for (attachment,url) in design.companions {
            if let previous=names[attachment.name] {
                guard previous.digest==attachment.digest else{throw WorkError("Two different files use the name “"+attachment.name+"”. Check the files for this target.")}
                continue
            }
            if let expected=files.expected[url],expected.sha256 != attachment.digest {
                throw WorkError("“"+attachment.name+"” differs from the saved target page.")
            }
            let parent=(chart.path as NSString).deletingLastPathComponent
            let path=parent.isEmpty ? attachment.name:parent+"/"+attachment.name
            names[attachment.name]=try add(attachment,url,path:path)
        }
        work.depend(chart,on:names.values.sorted{$0.name<$1.name})
        if design.requiresRoles {requireRoles(chart.id)}
        return chart
    }

    mutating func requireRoles(_ id:UUID) {
        if work.record.requiredRoleTargets==nil {work.record.requiredRoleTargets=[]}
        if work.record.requiredRoleTargets?.contains(id) != true {work.record.requiredRoleTargets?.append(id)}
    }

    mutating func addReading(_ set:ProjectRelationships.Reading)throws->WorkFile {
        let reading=try add(set.file,set.url,key:ProjectRelationships.readingID(set.file.id))
        work.urls[reading.id]=set.url
        let candidates=inventory.packages.filter{$0.1.files.contains(where:{$0.id==set.file.id})}
        let owner=candidates.first{OpenWork.member(set.file,$0.0).standardizedFileURL==set.url.standardizedFileURL} ?? candidates.first
        if let (root,record)=owner {
            try include(set.file.id,from:record,in:root)
        }
        if set.target != nil,owner?.1.targets[set.file.id.uuidString]==nil {
            let matches=inventory.designs(for:set)
            guard matches.count==1,let design=matches.first else{
                throw WorkError("Locate the original target for “"+set.file.name+"” or import the matching TI2 and TI3 together before adding these readings.")
            }
            let target=try addTarget(design)
            work.record.targets[reading.id.uuidString]=target.id.uuidString
            work.depend(reading,on:[target])
        }
        return reading
    }

    mutating func addProfile(_ source:ProjectRevision,id:String)throws->ProjectRevision {
        let occurrence=source.occurrence ?? source.id
        if let package=source.keptWork {
            guard let (root,record)=inventory.packages.first(where:{$0.0.deletingPathExtension().lastPathComponent==package.uuidString}) else{
                throw WorkError("Locate the saved build for “"+source.name+"” before adding this profile.")
            }
            try include(occurrence,from:record,in:root)
        }else{
            guard let slot=inventory.item(id)?.location else{throw WorkError("Locate “"+source.name+"” before adding this profile.")}
            let url=LinkedAsset.resolved(slot)
            let digest=try source.importedSHA256 ?? OpenWork.stream(url).digest
            _=try add(WorkFile(id:occurrence,path:source.name,digest:digest,paperWhiteEdit:source.paperWhiteEdit,paperCalibration:source.paperCalibration),url,key:id)
        }
        guard let profile=work.record.files.first(where:{$0.id==ids[occurrence]}) else{
            throw WorkError("The saved build has no record of “"+source.name+"”.")
        }
        try source.verifyImport(profile.digest)
        if let original=source.originalReadings {
            guard case .reading(let reading)=inventory.destinations[ProjectRelationships.readingID(original.id)] else{
                throw WorkError("Locate the original readings for “"+source.name+"”.")
            }
            let input=try addReading(reading)
            work.record.buildInputs[profile.id.uuidString]=input.id
        }
        let revision=ProjectRevision(id:UUID(),name:source.name,added:source.added,keptWork:packageID,occurrence:profile.id,
                                     profileDescription:source.profileDescription,basis:source.basis,importedSHA256:source.importedSHA256 ?? profile.digest,
                                     originalConfirmation:source.originalConfirmation,paperWhiteEdit:source.paperWhiteEdit,paperCalibration:source.paperCalibration)
        revisions.append(revision)
        return revision
    }

    mutating func include(_ start:UUID,from record:WorkRecord,in root:URL)throws {
        records[root]=record
        let files=Dictionary(record.files.map{($0.id,$0)},uniquingKeysWith:{a,_ in a})
        var pending=[start],seen=Set<UUID>()
        while let id=pending.popLast() {
            guard seen.insert(id).inserted else{continue}
            guard let file=files[id] else{throw WorkError("A file is missing from “"+record.name+"”. Restore the import and try again.")}
            let key=id.uuidString
            var source:String?
            if file.isProfile {source=inventory.project.revisions.first{$0.occurrence==id}.map{"profile/"+$0.id.uuidString}}
            if file.ext=="ti3" {source=ProjectRelationships.readingID(id)}
            if file.ext=="ti2" {source=ProjectRelationships.chartID(file)}
            let added=try add(file,OpenWork.member(file,root),key:source)
            pending+=file.dependencies ?? []
            if let fit=record.candidateFits?[key] {pending += [fit.source,fit.actual,fit.chart,fit.manifest,fit.unaveraged].compactMap{$0}}
            if let input=record.buildInputs[key] {pending.append(input)}
            if let target=record.targets[key].flatMap(UUID.init(uuidString:)) {pending.append(target)}
            if let joined=record.joinedCuts?[key] {
                pending += [joined.document,joined.manifest]
                pending += joined.members.flatMap{[$0.raw,$0.chart]}
            }
            if record.requiredRoleTargets?.contains(id)==true {requireRoles(added.id)}
        }
    }

    func local(_ old:UUID)throws->UUID {
        guard let id=ids[old] else{throw WorkError("The selected files are missing a required build input.")}
        return id
    }

    mutating func bindEvidence()throws {
        var fits=[String:CandidateFitRecord](),cuts=[String:JoinedCutReceipt](),merges=[String:RoundMergeReceipt]()
        var attempts=[AcquisitionAttempt](),jobs=[PrintJobSnapshot](),bases=[String:ProfileBasis]()
        for record in records.values {
            for file in record.files {
                guard let id=ids[file.id],let index=work.record.files.firstIndex(where:{$0.id==id}) else{continue}
                let old=file.id.uuidString,key=id.uuidString
                if let dependencies=file.dependencies {
                    let prior=work.record.files[index].dependencies ?? []
                    let additions=try dependencies.map(local)
                    work.record.files[index].dependencies=prior+additions.filter{!prior.contains($0)}
                }
                if let target=record.targets[old] {
                    work.record.targets[key]=try UUID(uuidString:target).map{try local($0).uuidString} ?? target
                }
                if let input=record.buildInputs[old] {work.record.buildInputs[key]=try local(input)}
                if let basis=record.profileBases?[old] {bases[key]=basis}
                if let merge=record.roundMerges?[old] {merges[key]=merge}
                if let fit=record.candidateFits?[old] {
                    fits[key]=try CandidateFitRecord(source:local(fit.source),actual:local(fit.actual),chartSHA256:fit.chartSHA256,
                        manifestSHA256:fit.manifestSHA256,conditionSHA256:fit.conditionSHA256,precision:fit.precision,
                        fitCount:fit.fitCount,holdoutCount:fit.holdoutCount,controlCount:fit.controlCount,
                        chart:fit.chart.map(local),manifest:fit.manifest.map(local),unaveraged:fit.unaveraged.map(local),
                        fittedRecipes:fit.fittedRecipes,basis:fit.basis,usedSpectra:fit.usedSpectra,measurementMode:fit.measurementMode,omittedRows:fit.omittedRows)
                }
                if let cut=record.joinedCuts?[old] {
                    let members=try cut.members.map{part in
                        try JoinedCutReceipt.Member(name:part.name,chart:local(part.chart),chartSHA256:part.chartSHA256,raw:local(part.raw),
                                                    rawSHA256:part.rawSHA256,printJobID:part.printJobID,sampleIDs:part.sampleIDs,roles:part.roles,subset:part.subset)
                    }
                    cuts[key]=try JoinedCutReceipt(inputSHA256:cut.inputSHA256,manifestSHA256:cut.manifestSHA256,inventorySHA256:cut.inventorySHA256,
                        precision:cut.precision,conditionSHA256:cut.conditionSHA256,condition:cut.condition,physicalConditionID:cut.physicalConditionID,
                        conditionEvidence:cut.conditionEvidence,mode:cut.mode,members:members,manifest:local(cut.manifest),document:local(cut.document))
                }
            }
            for (name,mapping) in record.mappings {
                let parts=name.split(separator:"/")
                guard parts.count==2,let old=UUID(uuidString:String(parts[0])),let id=ids[old] else{continue}
                work.record.mappings[id.uuidString+"/"+parts[1]]=mapping
            }
            for (name,origin) in record.evidenceOrigins ?? [:] {
                let parts=name.split(separator:"/")
                guard parts.count==3,let p=UUID(uuidString:String(parts[0])),let r=UUID(uuidString:String(parts[1])),
                      let profile=ids[p],let reading=ids[r] else{continue}
                if work.record.evidenceOrigins==nil {work.record.evidenceOrigins=[:]}
                work.record.evidenceOrigins?[profile.uuidString+"/"+reading.uuidString+"/"+parts[2]]=origin
            }
            for var attempt in record.acquisitionAttempts ?? [] {
                // Legacy receipts that disagree name no file, so tie them to the copy to keep the conflict
                let source=attempt.rawFile ?? (attempt.usable ? record.files.first{file in
                    guard file.ext=="ti3",file.digest==attempt.rawSHA256 else{return false}
                    let origin=inventory.sourceInfo(ProjectRelationships.readingID(file.id))
                    return origin.print==nil && origin.comparisonOnly==true
                }?.id:nil)
                guard let raw=source.flatMap({ids[$0]}),!attempts.contains(where:{$0.id==attempt.id}) else{continue}
                attempt.rawFile=raw;attempt.priorFileID=attempt.priorFileID.flatMap{ids[$0]}
                attempt.receipt=attempt.receipt.flatMap{ids[$0]};attempt.transcript=attempt.transcript.flatMap{ids[$0]}
                // Clear the session ID so reuse cannot create a second Current.ti3 mirror
                attempt.sessionID=nil
                attempts.append(attempt)
            }
            let used=Set(attempts.compactMap(\.printJobID)+merges.values.flatMap{$0.printJobs ?? []}+cuts.values.flatMap{$0.members.compactMap(\.printJobID)})
            for job in record.printJobs ?? [] where used.contains(job.id) && !jobs.contains(where:{$0.id==job.id}) {
                jobs.append(job)
            }
        }
        if !fits.isEmpty {work.record.candidateFits=fits}
        if !bases.isEmpty {work.record.profileBases=bases}
        if !merges.isEmpty {work.record.roundMerges=merges}
        if !cuts.isEmpty {work.record.joinedCuts=cuts}
        if !attempts.isEmpty {work.record.acquisitionAttempts=attempts}
        if !jobs.isEmpty {work.record.printJobs=jobs}
    }
}
