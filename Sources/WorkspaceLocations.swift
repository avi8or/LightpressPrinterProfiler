import AppKit

final class WorkspaceLocations {
    var reconnected:((UUID,URL,URL)->Void)?
    private let legacy: URL
    private var proposed=[UUID:URL]()
    private let defaults: UserDefaults
    init(legacy:URL, defaults:UserDefaults) {self.legacy=legacy;self.defaults=defaults}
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
    func choose(_ url:URL)throws {
        try TargetDestination.requireLocalFolder(url)
        guard try url.resourceValues(forKeys:[.isDirectoryKey]).isDirectory==true,
              FileManager.default.isWritableFile(atPath:url.path) else{throw WorkError("Choose a writable local directory.")}
        defaults.set(url.standardizedFileURL.path,forKey:"workspace.root")
    }
    func remember(_ url:URL,for id:UUID) {
        proposed[id]=nil
        guard entries[id.uuidString] != url.path else{return}
        var all=entries;all[id.uuidString]=url.path;defaults.set(all,forKey:"workspace.locations")
    }
    func forget(_ id:UUID){
        defaults.removeObject(forKey:"workspace.title."+id.uuidString)
        proposed[id]=nil;var all=entries;all.removeValue(forKey:id.uuidString);defaults.set(all,forKey:"workspace.locations")
    }
    func destination(_ p:ProfileProject,in parent:URL)->URL {
        let title=String(p.title.prefix(85)).components(separatedBy:CharacterSet(charactersIn:"/:").union(.controlCharacters)).joined(separator:"-").trimmingCharacters(in:CharacterSet(charactersIn:". "))
        return parent.appendingPathComponent(ProjectFolderExport.folderNamePrefix(title,maxBytes:240)+" – "+p.id.uuidString.prefix(8),isDirectory:true)
    }
    func prepare(_ p:ProfileProject)throws {
        let fm=FileManager.default
        if entries[p.id.uuidString] != nil {
            guard fm.fileExists(atPath:directory(p.id).appendingPathComponent("project.json").path) else{throw WorkError("The project folder is unavailable. In “Workspace” settings, choose “Locate…” beside the project.")}
            return
        }
        if proposed[p.id] != nil{return}
        guard !fm.fileExists(atPath:directory(p.id).path),p.unfiled != true else{return}
        if defaults.string(forKey:"workspace.root") != nil && !fm.fileExists(atPath:root.path){throw WorkError("The working directory is unavailable. In “Workspace” settings, choose “Locate Working Directory…”.")}
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        let path=destination(p,in:root)
        guard !fm.fileExists(atPath:path.path) else{throw WorkError("The project directory already exists. In “Workspace” settings, choose “Locate…” beside the project.")}
        proposed[p.id]=path
    }
    func transfer(_ project:ProfileProject,to parent:URL,packages:[URL]=[])throws -> ProfileProject {
        let dest=destination(project,in:parent)
        let copy=try Self.copyForTransfer(project,from:directory(project.id),to:dest,packages:packages)
        remember(dest,for:project.id)
        return copy
    }
    static func copyForTransfer(_ project:ProfileProject,from original:URL,to dest:URL,packages:[URL])throws->ProfileProject {
        let parent=dest.deletingLastPathComponent()
        try TargetDestination.requireLocalFolder(parent)
        let fm=FileManager.default,source=original.resolvingSymlinksInPath()
        guard dest != source,!parent.resolvingSymlinksInPath().path.hasPrefix(source.path+"/"),parent.resolvingSymlinksInPath().path != source.path,
              !fm.fileExists(atPath:dest.path) else{throw WorkError("Choose a folder outside this project with room for a separate copy.")}
        let staging=parent.appendingPathComponent(".transfer-"+UUID().uuidString)
        defer{try? fm.removeItem(at:staging)}
        try ProjectFolderExport.copyTree(source,to:staging)
        let staged=try BundlePublication.manifest(staging)
        guard try BundlePublication.manifest(source)==staged else{throw WorkError("The transfer could not verify every project file.")}
        for revision in project.revisions where revision.importedSHA256 != nil {
            try revision.verifyImport(staged["Revisions/"+revision.id.uuidString+"/"+revision.name])
        }
        for package in packages where !package.standardizedFileURL.path.hasPrefix(source.path+"/") {
            let target=staging.appendingPathComponent("Readings/"+package.lastPathComponent)
            try ProjectFolderExport.copyTree(package,to:target)
            guard try BundlePublication.manifest(package)==BundlePublication.manifest(target) else{throw WorkError("A retained reading package could not be verified.")}
        }
        func relocated(_ url:URL)->URL {
            let path=url.resolvingSymlinksInPath().path,prefix=source.path+"/"
            return path.hasPrefix(prefix) ? dest.appendingPathComponent(String(path.dropFirst(prefix.count))):url
        }
        var copy=project
        copy.targets=copy.targets.map(relocated)
        copy.mapDesignFiles{relocated(URL(fileURLWithPath:$0)).path}
        let record=staging.appendingPathComponent("project.json")
        try JSONEncoder().encode(copy).write(to:record,options:.atomic)
        guard try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:record))==copy else{throw WorkError("The transferred project record could not be read.")}
        try fm.moveItem(at:staging,to:dest)
        return copy
    }
    static func relocatedPath(_ path:String,from old:URL,to folder:URL)->String {
        let prefix=old.standardizedFileURL.path+"/",normalized=URL(fileURLWithPath:path).standardizedFileURL.path
        return normalized.hasPrefix(prefix) ? folder.appendingPathComponent(String(normalized.dropFirst(prefix.count))).path:path
    }
    static func reconnectFiles(in project:inout ProfileProject,from old:URL,to folder:URL) {
        func relocated(_ url:URL)->URL {
            let path=url.standardizedFileURL.path,prefix=old.path+"/"
            return path.hasPrefix(prefix) ? folder.appendingPathComponent(String(path.dropFirst(prefix.count))):url
        }
        project.targets=project.targets.map(relocated)
        project.mapDesignFiles{relocated(URL(fileURLWithPath:$0)).path}
    }
    func reconnect(_ id:UUID,to folder:URL)throws {
        try TargetDestination.requireLocalFolder(folder)
        let old=directory(id).standardizedFileURL,metadata=folder.appendingPathComponent("project.json")
        var project=try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:metadata))
        guard project.id==id else{throw WorkError("Choose the original folder for "+title(for:id)+".")}
        let original=project
        Self.reconnectFiles(in:&project,from:old,to:folder)
        if project != original {try JSONEncoder().encode(project).write(to:metadata,options:.atomic)}
        remember(folder,for:id);rememberTitle(project);reconnected?(id,old,folder)
    }
    func locate(_ id:UUID,in window:NSWindow,completed:(()->Void)?=nil) {
        let picker=NSOpenPanel()
        picker.canChooseFiles=false;picker.canChooseDirectories=true;picker.prompt="Locate"
        picker.message="Choose the project folder for "+title(for:id)+"."
        picker.beginSheetModal(for:window){answer in
            guard answer == .OK,let folder=picker.url else{return}
            do{try self.reconnect(id,to:folder);completed?()}
            catch{NSAlert(error:error).beginSheetModal(for:window)}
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
                catch{NSAlert(error:error).beginSheetModal(for:window)}
            }
        }
        chooseButton=select
        let note=NSTextField(wrappingLabelWithString:"New projects start in this folder. Existing projects keep their location. “Transfer Project…” copies a project to another working directory.")
        note.preferredMaxLayoutWidth=width-40
        let stack=workStack([inspectorHeading("Working directory"),path,workStack([select,reveal]),note],vertical:true)
        stack.edgeInsets=NSEdgeInsets(top:20,left:20,bottom:20,right:20)
        for id in registered where !hidden.contains(id.uuidString) && !FileManager.default.fileExists(atPath:directory(id).appendingPathComponent("project.json").path) {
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
