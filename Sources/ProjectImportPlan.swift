import Foundation

struct ProjectImportPlan {
    enum Action:Equatable {case add, recover, registeredSource, alreadyRegistered}
    let folder:URL,portable:Bool,project:ProfileProject
    /// Paths outside the project folder that a copy would read
    let externalInputs:[String]
    private let record:Data
    init(_ folder:URL)throws {
        guard ProjectFolderExport.isNative(folder) else{throw WorkError("Choose a project folder containing its original project.json.")}
        self.folder=folder
        portable=ProjectFolderExport.isExport(folder)
        record=try Data(contentsOf:folder.appendingPathComponent("project.json"))
        var p=try ProjectRecordIssue.decode(record)
        try p.validatePlannerState()
        project=p
        if portable {externalInputs=[];return}
        // Report a problem with the recorded paths when the copy starts. Nothing is read from them before then.
        try? p.locateNativeInputs(from:record,in:folder)
        var paths=p.targets.map(\.path)
        p.mapDesignFiles{paths.append($0);return $0}
        let root=folder.resolvedPath+"/"
        externalInputs=Set(paths.filter{path in
            path.hasPrefix("/") && !URL(fileURLWithPath:path).resolvedPath.hasPrefix(root) && FileManager.default.fileExists(atPath:path)
        }).sorted()
    }
    func action(in locations:WorkspaceLocations)->Action {
        let original=locations.directory(project.id)
        let registered=locations.registered.contains(project.id)
        let hidden=locations.hidden.contains(project.id.uuidString)
        if !portable,original.resolvingSymlinksInPath().path==folder.resolvingSymlinksInPath().path {
            // Legacy Current Work may own library imports before its first registration
            return registered || hidden || project.unfiled==true ? .registeredSource:.add
        }
        var info=stat()
        let missing=lstat(original.appendingPathComponent("project.json").path,&info) != 0 && errno==ENOENT
        guard missing || ProjectFolderExport.isExport(original) else{return .alreadyRegistered}
        return registered || hidden ? .recover:.add
    }
    func canRegisterCopy(at destination:URL,as expected:Action,in locations:WorkspaceLocations)->Bool {
        guard let copy=try? WorkspaceLocations.workingProject(project.id,at:destination,title:project.title),copy.unfiled != true else{return false}
        if expected == .registeredSource {
            guard ProjectFolderExport.isNative(folder),!ProjectFolderExport.isExport(folder),
                  (try? Data(contentsOf:folder.appendingPathComponent("project.json")))==record else{return false}
        }
        // Restoring to the original empty location makes its registration valid again
        if expected == .recover,locations.directory(project.id).resolvingSymlinksInPath().path==destination.resolvingSymlinksInPath().path {return true}
        return action(in:locations)==expected
    }
    struct MissingInputs:LocalizedError {
        let files:[String]
        let guidance="Lightpress couldn’t verify these design files in the copy. Restore the complete project or locate the originals in Patch Design, Target Layout or Revise Target."
        var errorDescription:String? {guidance+"\n\n"+files.joined(separator:"\n")}
    }
    func copy(to destination:URL,filingAs name:String?,recoverIncompleteChecks:Bool,externalImports:[URL]=[],relinking:[String]=[],journal:TaskJournal?=nil)throws->UUID {
        journal?.phase("Checking the incoming project")
        journal?.append("Destination · "+destination.path+"\n")
        guard ProjectFolderExport.isExport(folder)==portable,
              try Data(contentsOf:folder.appendingPathComponent("project.json"))==record else{
            throw WorkError("The incoming project changed. Choose the project again to review it.")
        }
        let root=destination.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath:root.path) else{throw WorkError("Lightpress can’t save “"+project.title+"” in "+root.path+". Reconnect the drive or choose a writable directory in Settings → Workspace.")}
        if project.unfiled==true,name?.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty != false {
            throw WorkError("Enter a name for this project so it stays separate from Current Work.")
        }
        func review(_ missing:[String])throws {
            let files=Dictionary(grouping:missing,by:{$0}).map{label,entries in
                entries.count==1 ? label:"\(entries.count) files · "+label
            }.sorted()
            guard files.isEmpty || files==relinking else{throw MissingInputs(files:files)}
        }
        let id:UUID
        if portable {
            id=try ProjectFolderExport.restore(folder,in:root,recoverIncompleteChecks:recoverIncompleteChecks,projectDirectory:destination,
                                              filingAs:name,journal:journal,reviewMissingInputs:review)
        }else{
            id=try ProjectFolderExport.restoreNative(folder,to:destination,filingAs:name,externalImports:externalImports,journal:journal,reviewMissingInputs:review)
        }
        journal?.phase("Verifying the saved project")
        let copy=try ProjectImportPlan(destination)
        guard id==project.id,copy.project.id==id,copy.project.unfiled != true else{throw WorkError("The copy at "+destination.path+" could not be verified. It was not added to Projects.")}
        return id
    }
}
