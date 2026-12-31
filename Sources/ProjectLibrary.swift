import Foundation

struct ProjectRecordIssue:LocalizedError {
    let title:String?
    let reason:String
    var errorDescription:String? {title.map{"“"+$0+"” — "+reason} ?? reason}

    private struct Heading:Decodable {
        let id:UUID,title:String?
        private enum Keys:CodingKey {case id,name,unfiled,condition}
        init(from decoder:Decoder)throws {
            let fields=try decoder.container(keyedBy:Keys.self)
            id=try fields.decode(UUID.self,forKey:.id)
            let name=try? fields.decode(String.self,forKey:.name)
            let unfiled=try? fields.decode(Bool.self,forKey:.unfiled)
            let settings=try? fields.decode([String:String].self,forKey:.condition)
            let project=ProfileProject(id:id,name:name,condition:settings ?? [:],unfiled:unfiled)
            title=project.title=="Untitled project" || project.title.isEmpty ? nil:project.title
        }
    }

    static func decode(_ data:Data,matching id:UUID?=nil)throws->ProfileProject {
        let decoder=JSONDecoder()
        do {return try decoder.decode(ProfileProject.self,from:data)}
        catch {
            // A partial record can identify the row, but must never be opened or saved as a project.
            var title:String?
            if let header=try? decoder.decode(Heading.self,from:data),id==nil || header.id==id {
                title=header.title
            }
            let detail=(error as? DecodingError).map{recordProblem($0,in:"project.json")} ?? failureDetail(error)
            throw Self(title:title,reason:detail)
        }
    }
}

struct LoadedProject {
    let project:ProfileProject
    private(set) var repair:String?
    init(_ prior:ProfileProject)throws {
        var saved=prior
        try saved.validatePlannerState()
        if prior.automatic != saved.automatic || prior.layout?.menus["autoReserve"] != saved.layout?.menus["autoReserve"] {
            repair="Kept the saved validation and repeat counts. Scale with total was turned off because the saved counts differed."
        }else if prior.baseline != saved.baseline || prior.layout?.fields["total"] != saved.layout?.fields["total"] || prior.layout?.plannerTotal != saved.layout?.plannerTotal {
            repair="Restored the last valid patch allocation ("+String(saved.total)+" patches). Saved targets are unchanged."
        }
        saved.discardUnknownProfileSelections()
        LinkedTargetFolders.resolve(&saved)
        project=saved
    }
}

struct ReadingPage {
    let project:ProfileProject,missing:Bool,readings:ProjectMeasurements?
    init(_ project:ProfileProject,at stage:Int,folder:URL,designs:[ImportedTargetDesign],packages:[(URL,WorkRecord)])throws {
        var choice=project
        if stage==3 {
            if choice.activeTarget==nil {choice.activeTarget=designs.first?.file.digest}
        }else{choice.restoreReadingTarget(in:designs,packages:packages)}
        self.project=choice
        missing=choice.activeTarget != nil && choice.selectedDesign(in:designs)==nil
        readings=missing ? nil:try Explorer.loadMeasurements(choice,folder:folder,designs:designs,packages:packages)
    }
}

struct ProjectOpening {
    let folder:URL
    let loaded:LoadedProject
    let scan:Result<ProjectScan?,Error>
    let proof:ProofWorkspace.Prepared?
    private(set) var packages=[(URL,WorkRecord)](),designs=[ImportedTargetDesign]()
    private(set) var readingPage:ReadingPage?,facts:ProjectOverviewFacts?,inventory:ProjectRelationships?
    private(set) var draftPaper:DraftPaper.Opening?
    private var files=[(URL,LinkedAsset.Stamp?)]()
    private let record:LinkedAsset.Stamp?,example:LinkedAsset.Stamp?
    private let revisions:Bool
    init(_ id:UUID,in folder:URL,title:String,revisions:Bool,loadProof:Bool,activity:TaskJournal)throws {
        self.folder=folder
        self.revisions=revisions
        record=LinkedAsset.Stamp(folder.appendingPathComponent("project.json"))
        loaded=try LoadedProject(WorkspaceLocations.workingProject(id,at:folder,title:title))
        let file=folder.appendingPathComponent("scan.json")
        example=LinkedAsset.Stamp(file)
        if revisions {
            scan = .success(nil);proof=nil
        }else{
            activity.phase("Checking saved readings")
            scan=Result{try ProjectScan.load(file)}
            if loadProof,FileManager.default.fileExists(atPath:ProofScopeArchive.folder(folder).path) {
                activity.phase("Checking saved proof files")
                proof=try? ProofWorkspace.Prepared(ProofWorkspace(id,folder))
            }else{proof=nil}
        }
    }
    mutating func prepare(at requested:Int?,overview:Int,stages:[(String,String)],projects:[ProfileProject],
                          activity:TaskJournal,entries:()->[(URL,WorkRecord)])throws {
        guard !revisions,case .success=scan else{return}
        var project=loaded.project
        let stage=requested ?? (project.unfiled==true && project.resumeStage==overview ? 0:project.resumeStage)
        let showsDraft=stage==1 || stage==2 || stage==generateStage
        guard stage==overview || showsDraft || (3...6).contains(stage) else{return}
        activity.phase("Finding the project’s charts and measurements")
        let kept=entries()
        packages=kept.filter{$0.1.project==project.id}
        project.restoreInputs(for:stage)
        designs=Explorer.loadDesigns(for:project,folder:folder,packages:packages)

        // A package or linked chart can change without updating project.json
        var inputs=Set<URL>()
        for (package,record) in packages {
            inputs.insert(package.appendingPathComponent("work.json"))
            for file in record.files where file.ext=="ti3" {inputs.insert(OpenWork.member(file,package))}
        }
        for design in designs {
            inputs.insert(design.url)
            inputs.formUnion(design.companions.map(\.1))
        }
        for session in project.chart?.sessions ?? [] {inputs.insert(OpenWork.member(session.file,folder))}
        for file in project.extraReadings ?? [] {inputs.insert(OpenWork.member(file,folder))}
        files=inputs.map{($0,LinkedAsset.Stamp($0))}

        if showsDraft {
            let selected=project.selectedDesign(in:designs)
            if selected != nil {activity.phase("Checking the saved target layout")}
            draftPaper=DraftPaper.opening(project,selected:selected)
        }else if stage==overview {
            activity.phase("Checking project history")
            facts=Explorer.overviewFacts(project,folder:folder,kept:kept,designs:designs,names:stages)
            activity.phase("Matching files to their charts and profiles")
            inventory=ProjectRelationships(project,folder:folder,designs:designs,packages:kept,projects:projects)
        }else if (3...6).contains(stage) {
            activity.phase("Checking the selected chart and readings")
            readingPage=try ReadingPage(project,at:stage,folder:folder,designs:designs,packages:packages)
        }
    }
    func requireCurrent(at location:URL)throws {
        guard folder.standardizedFileURL.path==location.standardizedFileURL.path,
              !ProjectFolderExport.isExport(folder),ProjectFolderExport.isNative(folder),record != nil,
              LinkedAsset.Stamp(folder.appendingPathComponent("project.json"))==record,
              revisions || LinkedAsset.Stamp(folder.appendingPathComponent("scan.json"))==example,
              files.allSatisfy({LinkedAsset.Stamp($0.0)==$0.1}) else{
            throw WorkError("The project changed while opening. Open it again to use the latest files.")
        }
    }
}

/// Finds which projects removed from the library still have a folder
final class RemovedProjectFolders {
    private let lock=NSLock(),exists:(URL)->Bool
    private var checking=false,missing=Set<UUID>()
    init(exists:@escaping(URL)->Bool=ProjectFolderExport.isNative){self.exists=exists}
    /// An unreachable drive can block a file check for minutes. A folder that hasn’t answered in time counts as present, so its imports aren’t offered for removal.
    func present(_ folders:[UUID:URL])->Set<UUID> {
        let all=Set(folders.keys)
        // One stuck check is enough. Each new one would hold another thread
        guard !all.isEmpty,lock.withLock({if checking {return false};checking=true;missing=[];return true}) else{return all}
        let done=DispatchSemaphore(value:0)
        DispatchQueue.global(qos:.userInitiated).async{[self] in
            for (id,folder) in folders where !exists(folder) {lock.withLock{_=missing.insert(id)}}
            lock.withLock{checking=false}
            done.signal()
        }
        _=done.wait(timeout:.now()+0.5)
        return lock.withLock{all.subtracting(missing)}
    }
}

struct ProjectLibrary {
    struct Locations {
        let legacy:URL,registered:[UUID:URL],hidden:Set<String>
        init(legacy:URL,workspace:WorkspaceLocations) {
            self.legacy=legacy
            registered=Dictionary(uniqueKeysWithValues:Set(workspace.registered).map{($0,workspace.directory($0))})
            hidden=workspace.hidden
        }
        func hiddenBlockers(removing files:[URL],excluding owner:UUID?)->Set<String> {
            guard !hidden.isEmpty,!files.isEmpty else{return []}
            let paths=files.map{$0.resolvingSymlinksInPath().standardizedFileURL.path}
            func affected(_ url:URL,folder:Bool=false)->Bool {
                let other=url.resolvingSymlinksInPath().standardizedFileURL.path
                return paths.contains{$0==other || other.hasPrefix($0+"/") || folder && $0.hasPrefix(other+"/")}
            }
            var blockers=Set<String>()
            let shared=Explorer.keptEntries(in:[legacy.appendingPathComponent("Kept")])
            for id in hidden.compactMap(UUID.init(uuidString:)) where id != owner {
                let root=registered[id] ?? legacy.appendingPathComponent(id.uuidString,isDirectory:true)
                var info=stat()
                if lstat(root.path,&info) != 0,errno==ENOENT {continue}
                do {
                    guard !ProjectFolderExport.isExport(root) else{continue}
                    guard ProjectFolderExport.isNative(root) else{throw WorkError("Restore the project.json record.")}
                    var project=try ProjectRecordIssue.decode(Data(contentsOf:root.appendingPathComponent("project.json")),matching:id)
                    guard project.id==id else{continue}
                    var used=affected(root) || project.targets.contains{affected(LinkedTargetFolders.location(of:$0,project:id),folder:true)}
                    project.mapDesignFiles{path in
                        if affected(URL(fileURLWithPath:path)) {used=true}
                        return path
                    }
                    func check(_ members:[WorkFile],in folder:URL)throws {
                        for file in members {
                            if let link=try LinkedAsset.dependencyLocation(OpenWork.ownedMember(file,folder)),affected(link) {used=true}
                        }
                    }
                    try check(ProjectFolderExport.directFiles(project),in:root)
                    let imports=Explorer.keptEntries(in:ProjectFolders.packages(in:root)){issue in
                        blockers.insert("Couldn’t check a saved import in “"+project.title+"”. "+issue)
                    }
                    for (package,record) in imports+shared where record.project==id {try check(record.files,in:package)}
                    if used {blockers.insert("“"+project.title+"” still uses files in this folder. Collect its files first.")}
                }catch {
                    blockers.insert("Couldn’t check the project at "+root.path+". "+failureDetail(error))
                }
            }
            return blockers
        }
        func packageFolders(opening folder:URL)->[URL] {
            // Open in Place verifies a hidden project before adding it back to the library
            let local=ProjectFolders.packages(in:folder)
            var seen=Set(local.map{$0.standardizedFileURL.path})
            let prior=(try? FileManager.default.contentsOfDirectory(atPath:legacy.path))?.compactMap(UUID.init(uuidString:)) ?? []
            let others=Set(prior).union(registered.keys).filter{!hidden.contains($0.uuidString)}
            let roots=others.flatMap{ProjectFolders.packages(in:registered[$0] ?? legacy.appendingPathComponent($0.uuidString))}
            return local+roots.filter{seen.insert($0.standardizedFileURL.path).inserted}+[legacy.appendingPathComponent("Kept")]
        }
    }

    private(set) var projects=[LoadedProject](),unavailable=[UUID:URL](),issues=[UUID:ProjectRecordIssue](),packageFolders=[URL]()
    init(_ locations:Locations,activity:TaskJournal?=nil) {
        let fm=FileManager.default,root=locations.legacy
        let legacy=(try? fm.contentsOfDirectory(atPath:root.path))?.compactMap(UUID.init(uuidString:)) ?? []
        let ids=Set(legacy).union(locations.registered.keys).filter{!locations.hidden.contains($0.uuidString)}
        for (index,id) in ids.enumerated() {
            if index%10==0 || index+1==ids.count {activity?.phase("Reading project \(index+1) of \(ids.count)")}
            let folder=locations.registered[id] ?? root.appendingPathComponent(id.uuidString,isDirectory:true)
            guard fm.fileExists(atPath:folder.appendingPathComponent("project.json").path),!ProjectFolderExport.isExport(folder) else{
                if locations.registered[id] != nil {unavailable[id]=folder}
                continue
            }
            var title:String?
            do {
                let record=try WorkspaceLocations.workingProject(id,at:folder,title:folder.lastPathComponent)
                title=record.title
                projects.append(try LoadedProject(record))
                packageFolders+=ProjectFolders.packages(in:folder)
            }catch{
                let issue=error as? ProjectRecordIssue ?? ProjectRecordIssue(title:title,reason:failureDetail(error))
                issues[id]=issue
                unavailable[id]=folder
                activity?.append(issue.localizedDescription+"\n"+folder.appendingPathComponent("project.json").path+"\n")
            }
        }
        packageFolders.append(root.appendingPathComponent("Kept"))
    }
}
