import AppKit

final class WorkspaceLocations {
    var reconnected:((ProfileProject,URL,URL)->Void)?
    private let legacy: URL
    private var proposed=[UUID:URL]()
    private let defaults: UserDefaults
    init(legacy:URL, defaults:UserDefaults) {self.legacy=legacy;self.defaults=defaults}
    var hasChosenRoot:Bool {defaults.string(forKey:"workspace.root") != nil}
    var root:URL {defaults.string(forKey:"workspace.root").map{URL(fileURLWithPath:$0,isDirectory:true)} ?? legacy}
    private var entries:[String:String] {defaults.dictionary(forKey:"workspace.locations") as? [String:String] ?? [:]}
    var registered:[UUID] {entries.keys.compactMap(UUID.init(uuidString:))}
    func title(for id:UUID)->String {
        if let name=defaults.string(forKey:"workspace.title."+id.uuidString){return name}
        let name=directory(id).lastPathComponent,suffix=" – "+id.uuidString.prefix(8)
        return name.hasSuffix(suffix) ? String(name.dropLast(suffix.count)):name
    }
    func rememberTitle(_ project:ProfileProject) {
        let key="workspace.title."+project.id.uuidString
        if defaults.string(forKey:key) != project.title {defaults.set(project.title,forKey:key)}
    }
    var hidden:Set<String> {Set(defaults.stringArray(forKey:"workspace.trashed") ?? [])}
    func mark(_ id:UUID,trashed:Bool) {
        var ids=hidden
        if trashed {ids.insert(id.uuidString)} else {ids.remove(id.uuidString)}
        defaults.set(Array(ids),forKey:"workspace.trashed")
    }
    func directory(_ id:UUID)->URL {
        entries[id.uuidString].map{URL(fileURLWithPath:$0,isDirectory:true)} ?? proposed[id] ?? legacy.appendingPathComponent(id.uuidString,isDirectory:true)
    }
    func usesWorkingDirectory(_ id:UUID)->Bool {
        directory(id).deletingLastPathComponent().resolvingSymlinksInPath().path==root.resolvingSymlinksInPath().path
    }
    static func requireWorkspace(_ url:URL,outside incoming:URL?=nil)throws {
        try TargetDestination.requireLocalFolder(url)
        guard try url.resourceValues(forKeys:[.isDirectoryKey]).isDirectory==true,
              FileManager.default.isWritableFile(atPath:url.path) else{throw WorkError("Choose a local folder you can write to.")}
        if let incoming,matchingRelocation(from:incoming,to:incoming)(url) != nil {
            throw WorkError("Choose a working directory outside the incoming project or backup.\n\nWorking directory\n"+url.path+"\n\nIncoming folder\n"+incoming.path)
        }
        // Unregistered projects and portable backups both contain a Lightpress record
        var folder=url.resolvingSymlinksInPath().standardizedFileURL
        let home=verificationPreferences?.deletingLastPathComponent() ?? FileManager.default.homeDirectoryForCurrentUser
        let boundary=home.resolvingSymlinksInPath().standardizedFileURL.path
        while folder.path != "/" && folder.path != boundary {
            let record=folder.appendingPathComponent("project.json")
            var info=stat()
            if lstat(record.path,&info)==0,info.st_mode & S_IFMT == S_IFREG,
               let data=try? Data(contentsOf:record,options:.mappedIfSafe),
               (try? JSONDecoder().decode(ProfileProject.self,from:data)) != nil {
                throw WorkError("Choose a folder outside the Lightpress project or backup at "+folder.path+". Its parent folder can hold projects side by side.")
            }
            folder.deleteLastPathComponent()
        }
    }
    func choose(_ url:URL,outside incoming:URL?=nil)throws {
        try Self.requireWorkspace(url,outside:incoming)
        defaults.set(url.standardizedFileURL.path,forKey:"workspace.root")
    }
    @discardableResult
    func requireRoot(outside incoming:URL?=nil)throws->URL {
        let folder=root
        try Self.requireWorkspace(folder,outside:incoming)
        return folder
    }
    func nestedProjects(in folder:URL,excluding id:UUID?) -> [String] {
        let matches=Self.matchingRelocation(from:folder,to:folder)
        return registered.filter{$0 != id && matches(directory($0)) != nil}.map{title(for:$0)}
    }
    func remember(_ url:URL,for id:UUID) {
        proposed[id]=nil
        guard entries[id.uuidString] != url.path else{return}
        var all=entries;all[id.uuidString]=url.path;defaults.set(all,forKey:"workspace.locations")
    }
    func registerImportedCopy(_ folder:URL,for id:UUID) {
        // An alias at a reused path may still follow the old project to another drive
        LinkedTargetFolders.forget(id)
        remember(folder,for:id)
        mark(id,trashed:false)
    }
    func forget(_ id:UUID){
        defaults.removeObject(forKey:"workspace.title."+id.uuidString)
        proposed[id]=nil;var all=entries;all.removeValue(forKey:id.uuidString);defaults.set(all,forKey:"workspace.locations")
    }
    func destination(_ p:ProfileProject,in parent:URL,suffix:String="")->URL {
        let title=String(p.title.prefix(85)).components(separatedBy:CharacterSet(charactersIn:"/:").union(.controlCharacters)).joined(separator:"-").trimmingCharacters(in:CharacterSet(charactersIn:". "))
        return parent.appendingPathComponent(ProjectFolderExport.folderNamePrefix(title,maxBytes:240-suffix.utf8.count)+suffix+" – "+p.id.uuidString.prefix(8),isDirectory:true)
    }
    func copyDestination(_ p:ProfileProject,from source:URL)throws->URL {
        let folder=try requireRoot(outside:source)
        var candidate=destination(p,in:folder),version=1
        while FileManager.default.fileExists(atPath:candidate.path) || (try? FileManager.default.destinationOfSymbolicLink(atPath:candidate.path)) != nil {
            version+=1
            candidate=destination(p,in:folder,suffix:" (\(version))")
        }
        return candidate
    }
    func workingProject(_ id:UUID,at location:URL?=nil)throws->ProfileProject {
        try Self.workingProject(id,at:location ?? directory(id),title:title(for:id))
    }
    static func workingProject(_ id:UUID,at folder:URL,title:String)throws->ProfileProject {
        let backup=WorkError("Choose the original working folder. To restore a portable backup, use File → Import Project or Files… and choose the backup folder.")
        guard !ProjectFolderExport.isExport(folder) else{throw backup}
        guard ProjectFolderExport.isNative(folder) else{
            throw WorkError("Lightpress couldn’t verify the saved project at "+folder.path+". In “Workspace” settings, choose “Locate…” beside the project.")
        }
        let saved=try ProjectRecordIssue.decode(Data(contentsOf:folder.appendingPathComponent("project.json")),matching:id)
        guard saved.id==id else{throw WorkError("Choose the original folder for "+title+".")}
        guard saved.targets.allSatisfy({$0.isFileURL}) else{throw backup}
        return saved
    }
    func requireProject(_ id:UUID)throws {
        var saved=try workingProject(id)
        try saved.validatePlannerState()
    }
    func prepare(_ p:ProfileProject)throws {
        let fm=FileManager.default,record=directory(p.id).appendingPathComponent("project.json")
        if entries[p.id.uuidString] != nil || fm.fileExists(atPath:record.path) || (try? fm.destinationOfSymbolicLink(atPath:record.path)) != nil {
            return try requireProject(p.id)
        }
        if let folder=proposed[p.id] {return try Self.requireWorkspace(folder.deletingLastPathComponent())}
        guard !fm.fileExists(atPath:directory(p.id).path),p.unfiled != true || hasChosenRoot else{return}
        if defaults.string(forKey:"workspace.root") != nil && !fm.fileExists(atPath:root.path){throw WorkError("The working directory is unavailable. In “Workspace” settings, choose “Locate Working Directory…”.")}
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        try requireRoot()
        let path=destination(p,in:root)
        guard !fm.fileExists(atPath:path.path) else{throw WorkError("The project directory already exists. In “Workspace” settings, choose “Locate…” beside the project.")}
        proposed[p.id]=path
    }
    func rename(_ id:UUID,to name:String?,journal:TaskJournal?=nil)throws->ProfileProject {
        let original=directory(id)
        var updated=try workingProject(id)
        guard updated.unfiled != true else{throw WorkError("Keep this work as a project before renaming it.")}
        try updated.validatePlannerState()
        updated.name=name
        updated.modified=Date()
        let folder=destination(updated,in:original.deletingLastPathComponent())
        let moving=original.lastPathComponent != folder.lastPathComponent
        var workingDirectory:URL?
        if moving {
            let relocate=Self.matchingRelocation(from:original,to:folder)
            guard relocate(legacy)==nil else{throw WorkError("This project folder contains the app’s library. Transfer the project to a separate folder before renaming it.")}
            if let nested=nestedProjects(in:original,excluding:id).first {
                throw WorkError("This folder also contains the project “"+nested+"”. Transfer the project you want to rename to a separate folder first.")
            }
            workingDirectory=relocate(root)
            Self.reconnectFiles(in:&updated,from:original,to:folder)
        }
        journal?.phase("Preparing “"+updated.title+"”")
        let data=try updated.nativeRecord(in:folder,readingFrom:original)
        if moving {
            journal?.phase("Renaming the folder to "+folder.lastPathComponent)
            try Self.moveProjectFolder(from:original,to:folder)
        }
        do {
            journal?.phase("Saving “"+updated.title+"”")
            try data.write(to:folder.appendingPathComponent("project.json"),options:.atomic)
        } catch {
            let writeError=error
            if moving {
                journal?.phase("Restoring the original folder name")
                do {try Self.moveProjectFolder(from:folder,to:original)}
                catch {throw WorkError("The record for “"+updated.title+"” could not be saved and its folder could not be moved back. Use “Locate…” to select "+folder.path+".\n\n"+failureDetail(writeError)+"\n\n"+failureDetail(error))}
            }
            throw writeError
        }
        if let workingDirectory {defaults.set(workingDirectory.path,forKey:"workspace.root")}
        remember(folder,for:id);rememberTitle(updated)
        return updated
    }
    static func matchingRelocation(from old:URL,to folder:URL)->(URL)->URL? {
        let lexical=old.standardizedFileURL.pathComponents,resolved=old.resolvingSymlinksInPath().pathComponents
        let insensitive=(try? folder.deletingLastPathComponent().resourceValues(forKeys:[.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames==false
        func relocate(_ path:[String],under source:[String],directory:Bool)->URL? {
            guard path.starts(with:source,by:{insensitive ? $0.caseInsensitiveCompare($1) == .orderedSame:$0==$1}) else{return nil}
            if path.count==source.count {return folder}
            return folder.appendingPathComponent(path.dropFirst(source.count).joined(separator:"/"),isDirectory:directory)
        }
        return {url in
            guard url.isFileURL else{return nil}
            let path=url.standardizedFileURL.pathComponents
            return relocate(path,under:lexical,directory:url.hasDirectoryPath) ??
                relocate(url.resolvingSymlinksInPath().pathComponents,under:resolved,directory:url.hasDirectoryPath)
        }
    }
    private static func moveProjectFolder(from original:URL,to folder:URL)throws {
        // Exclusive rename permits case-only changes on case-insensitive volumes
        guard renamex_np(original.path,folder.path,UInt32(RENAME_EXCL))==0 else {
            let code=errno
            if code==EEXIST {throw WorkError("An item named “"+folder.lastPathComponent+"” already exists in this folder. Choose another project name.")}
            throw NSError(domain:NSPOSIXErrorDomain,code:Int(code),userInfo:[NSFilePathErrorKey:original.path])
        }
    }
    func registerTransfer(_ updated:ProfileProject,from old:URL,to dest:URL,journal:TaskJournal?=nil)throws {
        journal?.phase("Registering “"+updated.title+"”")
        do {
            let record=dest.appendingPathComponent("project.json")
            let original=try workingProject(updated.id)
            var expected=original
            Self.reconnectFiles(in:&expected,from:old,to:dest)
            // Opening legacy projects may repair the plan or reconnect targets before the copy starts
            if expected != updated {
                expected=try LoadedProject(original).project
                Self.reconnectFiles(in:&expected,from:old,to:dest)
            }else{
                var checked=original
                try checked.validatePlannerState()
            }
            guard directory(updated.id).standardizedFileURL.path==old.standardizedFileURL.path,expected==updated,
                  ProjectFolderExport.isNative(dest),!ProjectFolderExport.isExport(dest),
                  try ProjectRecordIssue.decode(Data(contentsOf:record),matching:updated.id)==updated else {
                throw WorkError("The project changed during transfer. Check both folders before switching.")
            }
            remember(dest,for:updated.id);rememberTitle(updated)
        }catch{
            let message="Lightpress couldn’t switch “"+updated.title+"” to the copy at "+dest.path+". The original location is "+old.path+".\n\n"+failureDetail(error)
            journal?.finish(message,failed:true)
            throw WorkError(message)
        }
    }
    static func copyForTransfer(_ project:ProfileProject,from original:URL,to dest:URL,packages:[URL],journal:TaskJournal?=nil,prepareStagedFiles:((URL,inout ProfileProject)throws->Void)?=nil)throws->ProfileProject {
        let parent=dest.deletingLastPathComponent()
        try requireWorkspace(parent)
        let fm=FileManager.default,source=original.resolvingSymlinksInPath()
        guard matchingRelocation(from:source,to:source)(dest)==nil,!fm.fileExists(atPath:dest.path) else{
            throw WorkError("Choose a folder outside this project with room for a separate copy.")
        }
        let staging=parent.appendingPathComponent(".transfer-"+UUID().uuidString)
        defer{try? fm.removeItem(at:staging)}
        journal?.phase("Copying “"+project.title+"” to "+dest.path)
        try ProjectFolderExport.copyTree(source,to:staging)
        journal?.phase("Verifying files for “"+project.title+"”")
        let staged=try BundlePublication.manifest(staging)
        guard try BundlePublication.manifest(source)==staged else{throw WorkError("The copy of “"+project.title+"” differs from the original at "+source.path+". Finish saving any changes and transfer it again.")}
        for package in packages where !package.resolvingSymlinksInPath().path.hasPrefix(source.path+"/") {
            journal?.phase("Copying and verifying measurements for “"+project.title+"”")
            let target=staging.appendingPathComponent("Measurements/"+package.lastPathComponent)
            try ProjectFolderExport.copyTree(package,to:target)
            guard try BundlePublication.manifest(package)==BundlePublication.manifest(target) else{throw WorkError("The copied readings differ from the original at "+package.path+". Check the original package before retrying the transfer.")}
        }
        journal?.phase("Checking project links and profiles")
        try ProjectFolders.retainInternalInputs(of:project,from:source,in:staging)
        var copy=project
        Self.reconnectFiles(in:&copy,from:source,to:staging)
        if let prepareStagedFiles {try prepareStagedFiles(staging,&copy)}
        else {
            for target in copy.targets where target.standardizedFileURL.path.hasPrefix(staging.standardizedFileURL.path+"/") {
                _=try LinkedTargetFolders.targetFiles(target,project:nil)
            }
        }
        for revision in project.revisions where revision.importedSHA256 != nil {
            if let package=revision.keptWork {
                guard let occurrence=revision.occurrence else{throw WorkError("The project has no file ID for the saved profile “"+revision.name+"”.")}
                let file=WorkFile(id:occurrence,path:revision.name,digest:revision.importedSHA256)
                guard let root=ProjectFolders.package(in:staging,id:package) else{throw WorkError("Locate the saved package for “"+revision.name+"”.")}
                let url=OpenWork.member(file,root)
                try revision.verifyImport(try OpenWork.stream(url).digest)
            }else{try revision.verifyImport(staged["Revisions/"+revision.id.uuidString+"/"+revision.name])}
        }
        journal?.phase("Saving the verified copy of “"+project.title+"”")
        Self.reconnectFiles(in:&copy,from:staging,to:dest)
        let record=staging.appendingPathComponent("project.json")
        try copy.nativeRecord(in:dest,readingFrom:staging).write(to:record,options:.atomic)
        guard try ProjectRecordIssue.decode(Data(contentsOf:record),matching:copy.id)==copy else{throw WorkError("The copied record for “"+copy.title+"” differs from the source. Check the original project before retrying the transfer.")}
        try ProjectFolderExport.FileDates(original.appendingPathComponent("project.json")).apply(to:record)
        try ProjectFolderExport.FileDates(source).apply(to:staging)
        try fm.moveItem(at:staging,to:dest)
        return copy
    }
    static func fileRelocation(from old:URL,to folder:URL)->(URL)->URL {
        let relocate=matchingRelocation(from:old,to:folder)
        return {relocate($0) ?? $0}
    }
    static func relocatedURL(_ url:URL,from old:URL,to folder:URL)->URL {
        fileRelocation(from:old,to:folder)(url)
    }
    static func relocatedPath(_ path:String,from old:URL,to folder:URL)->String {
        let url=URL(fileURLWithPath:path),relocated=relocatedURL(url,from:old,to:folder)
        return relocated==url ? path:relocated.path
    }
    static func reconnectFiles(in project:inout ProfileProject,from old:URL,to folder:URL) {
        project.targets=project.targets.map{relocatedURL($0,from:old,to:folder)}
        project.mapDesignFiles{relocatedPath($0,from:old,to:folder)}
    }
    struct LocatedProject {
        let project:ProfileProject,old:URL,folder:URL,stamp:LinkedAsset.Stamp,updated:Data?
        init(_ id:UUID,title:String,from old:URL,to folder:URL)throws {
            try TargetDestination.requireLocalFolder(folder)
            guard let stamp=LinkedAsset.Stamp(folder.appendingPathComponent("project.json")) else{
                throw WorkError("Choose the original project folder for "+title+".")
            }
            var project=try WorkspaceLocations.workingProject(id,at:folder,title:title)
            try project.validatePlannerState()
            let original=project
            WorkspaceLocations.reconnectFiles(in:&project,from:old,to:folder)
            updated=project==original ? nil:try project.nativeRecord(in:folder)
            self.old=old;self.folder=folder;self.stamp=stamp;self.project=project
        }
    }
    func reconnect(_ id:UUID,to folder:URL)throws {
        try register(LocatedProject(id,title:title(for:id),from:directory(id).standardizedFileURL,to:folder))
    }
    func register(_ located:LocatedProject)throws {
        let project=located.project,old=located.old,folder=located.folder,id=project.id
        let metadata=folder.appendingPathComponent("project.json")
        guard directory(id).standardizedFileURL.path==old.path,ProjectFolderExport.isNative(folder),
              !ProjectFolderExport.isExport(folder),LinkedAsset.Stamp(metadata)==located.stamp else{
            throw WorkError("The project or its location changed. Locate it again to use the latest files.")
        }
        try located.updated?.write(to:metadata,options:.atomic)
        if defaults.string(forKey:"workspace.root") != nil,!FileManager.default.fileExists(atPath:root.path),
           let workingDirectory=Self.matchingRelocation(from:old,to:folder)(root) {
            defaults.set(workingDirectory.path,forKey:"workspace.root")
        }
        remember(folder,for:id);rememberTitle(project);reconnected?(project,old,folder)
    }
    func locate(_ id:UUID,in window:NSWindow,completed:(()->Void)?=nil) {
        let picker=NSOpenPanel()
        picker.canChooseFiles=false;picker.canChooseDirectories=true;picker.prompt="Locate"
        picker.message="Choose the project folder for "+title(for:id)+"."
        picker.beginSheetModal(for:window){answer in
            guard answer == .OK,let folder=picker.url else{return}
            let old=self.directory(id).standardizedFileURL,name=self.title(for:id)
            let activity=TaskConsole.shared.begin("Locating "+name)
            withFileOperation(in:window,title:"Checking "+name+"…",journal:activity,work:{
                try LocatedProject(id,title:name,from:old,to:folder)
            }){result in
                do{
                    let located=try result.get()
                    activity.phase("Reconnecting "+name)
                    try self.register(located)
                    activity.finish("Reconnected "+folder.path)
                    completed?()
                }catch{
                    activity.finishFileError(error){failureAlert($0,operation:"Couldn’t reconnect “"+name+"”",at:folder).beginSheetModal(for:window)}
                }
            }
        }
    }
    func settings(width:CGFloat,recover:@escaping(NSWindow)->Void)->NSView {
        let path=NSTextField(wrappingLabelWithString:root.path)
        path.isSelectable=true;path.preferredMaxLayoutWidth=width-40
        let reveal=WorkButton("Show in Finder"){[weak self] in if let root=self?.root {NSWorkspace.shared.activateFileViewerSelecting([root])}}
        reveal.isEnabled=FileManager.default.fileExists(atPath:root.path)
        weak var chooseButton:WorkButton?
        let select=WorkButton(FileManager.default.fileExists(atPath:root.path) ? "Choose Folder…":"Locate Working Directory…"){[weak self,weak path] in
            guard let self,let window=path?.window else{return}
            let panel=NSOpenPanel();panel.canChooseFiles=false;panel.canChooseDirectories=true;panel.canCreateDirectories=true;panel.prompt="Use Folder"
            panel.beginSheetModal(for:window){response in
                guard response == .OK,let url=panel.url else{return}
                do{try self.choose(url);path?.stringValue=self.root.path;reveal.isEnabled=true;chooseButton?.title="Choose Folder…"}
                catch{failureAlert(error,operation:"Couldn’t set the working directory",at:url).beginSheetModal(for:window)}
            }
        }
        chooseButton=select
        let note=NSTextField(wrappingLabelWithString:"Choose one folder for new projects and Current Work. Existing projects stay where they are. Use Transfer Project to copy one to a different folder.")
        note.preferredMaxLayoutWidth=width-40
        let stack=workStack([inspectorHeading("Working directory"),path,workStack([select,reveal]),note],vertical:true)
        stack.edgeInsets=NSEdgeInsets(top:20,left:20,bottom:20,right:20)
        for id in registered where !hidden.contains(id.uuidString) && (try? requireProject(id))==nil {
            let row=workStack([label(title(for:id),12)])
            row.toolTip=directory(id).path
            let locate=WorkButton("Locate…"){[weak self,weak path,weak row] in
                guard let self,let window=path?.window else{return}
                self.locate(id,in:window){row?.removeFromSuperview()}
            }
            row.addArrangedSubview(locate);stack.addArrangedSubview(row)
        }
        stack.addArrangedSubview(WorkButton("Pending Exports…"){[weak path] in if let window=path?.window{recover(window)}})
        return stack
    }
}
