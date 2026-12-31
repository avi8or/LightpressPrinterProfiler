import AppKit

/// Print history depends on project.targets order. Local bookmarks let folders move without rewriting offline projects.
enum LinkedTargetFolders {
    // Keep the recorded folder name for bookmark lookup even if the folder has moved
    private static func path(_ url:URL)->String {
        var parent=url.deletingLastPathComponent(),names=[url.lastPathComponent]
        // Foundation can change the spelling of an alias when an entire project moves.
        while parent.pathComponents.count>1 && !FileManager.default.fileExists(atPath:parent.path) {
            names.append(parent.lastPathComponent)
            parent.deleteLastPathComponent()
        }
        return parent.resolvingSymlinksInPath().appendingPathComponent(names.reversed().joined(separator:"/"),isDirectory:true).path
    }
    private struct Folder:Codable {
        let id:UUID
        var aliases:[UUID:Set<String>]
        var path:String,bookmark:Data?,volume:String?,volumeName:String?
        var files:[String:String]
        var location:URL {
            var stale=false
            if let bookmark,let live=try? URL(resolvingBookmarkData:bookmark,options:[.withoutUI,.withoutMounting],relativeTo:nil,bookmarkDataIsStale:&stale),
               (try? live.resourceValues(forKeys:[.isDirectoryKey]).isDirectory)==true,!LinkedAsset.isInTrash(live) {
                return live.resolvingSymlinksInPath()
            }
            return URL(fileURLWithPath:path,isDirectory:true)
        }
        mutating func bind(_ url:URL)throws {
            let attrs=try url.resourceValues(forKeys:[.volumeIsLocalKey,.volumeUUIDStringKey,.volumeNameKey,.isDirectoryKey,.isSymbolicLinkKey])
            guard attrs.isDirectory==true,attrs.isSymbolicLink != true else{throw WorkError("Choose the target folder itself.")}
            bookmark=try url.bookmarkData(options:.suitableForBookmarkFile,includingResourceValuesForKeys:nil,relativeTo:nil)
            path=LinkedTargetFolders.path(url)
            volume=attrs.volumeIsLocal==true ? attrs.volumeUUIDString:nil;volumeName=attrs.volumeName
        }
    }
    private static let lock=NSLock()
    private static var checked=[UUID:([String:LinkedAsset.Stamp],ImportFileAvailability.State)]()
    private static var records=appPreferences.data(forKey:"import.targetFolders").flatMap{try? JSONDecoder().decode([Folder].self,from:$0)} ?? [] {
        didSet{if let data=try? JSONEncoder().encode(records){appPreferences.set(data,forKey:"import.targetFolders")}}
    }
    private static func record(for url:URL,project:UUID?)->Folder? {
        guard let project else{return nil}
        let path=path(url)
        return lock.withLock{records.first{$0.aliases[project]?.contains(path)==true}}
    }
    static func location(of url:URL,project:UUID?)->URL {record(for:url,project:project)?.location ?? url}
    static func savedManifest(for url:URL,project:UUID,alongside targets:[URL]=[])->String? {
        guard let saved=record(for:url,project:project) else{return nil}
        if !targets.isEmpty {
            // Saving project.json precedes the alias update for new targets
            let live=saved.location.path
            if path(url) != live,targets.contains(where:{path($0)==live}) {return nil}
        }
        return saved.files["SHA256SUMS"]
    }
    private static func declared(_ url:URL)throws->[String:String] {
        let sums=url.appendingPathComponent("SHA256SUMS")
        guard FileManager.default.fileExists(atPath:sums.path) else{return [:]}
        guard ProjectFolderExport.regularMember(sums,in:url) else{throw WorkError("Check SHA256SUMS in “"+url.lastPathComponent+"”.")}
        var files=try ChartAssets.manifestHashes(sums)
        files["SHA256SUMS"]=try OpenWork.stream(sums).digest
        return files
    }
    private static func check(_ folder:URL,against expected:[String:String],journal:TaskJournal?=nil)throws->[String:String] {
        let declared=try declared(folder)
        var files=expected.merging(declared){saved,_ in saved}
        for (index,entry) in files.enumerated() {
            let (name,digest)=entry
            journal?.phase("Checking target file \(index+1) of \(files.count)")
            let file=folder.appendingPathComponent(name)
            guard ProjectFolderExport.regularMember(file,in:folder) else{
                throw WorkError("“"+name+"” is missing or redirected. Choose the folder that contains the original target and its printable pages.")
            }
            guard try OpenWork.stream(file).digest==digest,declared[name].map({$0==digest}) ?? true else{
                throw WorkError("The saved checksum for “"+name+"” doesn’t match this target folder. Choose the original folder or add the changed target separately.")
            }
        }
        // Legacy targets may lack SHA256SUMS
        if declared.isEmpty {
            journal?.phase("Checking the remaining target files")
            for url in try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil,options:.skipsHiddenFiles) {
                let name=url.lastPathComponent
                guard files[name]==nil,["ti1","ti2","ti3","tif","tiff","pdf","ps","eps","txt","log"].contains(url.pathExtension.lowercased()) || ChartAssets.sidecars.contains(name) else{continue}
                guard ProjectFolderExport.regularMember(url,in:folder) else{throw WorkError("Check “"+name+"” in the target folder.")}
                files[name]=try OpenWork.stream(url).digest
            }
        }
        return files
    }
    private static func pinLegacy(_ folder:Folder) {
        DispatchQueue.global(qos:.utility).async {
            guard let files=try? check(folder.location,against:folder.files),!files.isEmpty else{return}
            lock.withLock {
                var list=records
                guard let index=list.firstIndex(where:{$0.id==folder.id}),list[index].path==folder.path,
                      list[index].files==folder.files else{return}
                list[index].files=files;records=list
            }
        }
    }
    static func remember(_ project:ProfileProject) {
        var copy=project
        resolve(&copy)
    }
    static func forget(_ project:UUID) {
        lock.withLock {
            var list=records
            for index in list.indices where list[index].aliases[project] != nil {
                list[index].aliases[project]=nil
                if list[index].aliases.isEmpty {checked[list[index].id]=nil}
            }
            list.removeAll{$0.aliases.isEmpty}
            records=list
        }
    }
    static func resolve(_ project:inout ProfileProject) {
        lock.withLock {
            var list=records,changed=false
            let paths=Set(project.targets.filter(\.isFileURL).map(path))
            // A new revision can occupy a vacated name while offline projects still need its old alias
            for index in list.indices where list[index].aliases[project.id] != nil {
                let current=list[index].location.path
                if paths.contains(current),list[index].aliases[project.id] != [current] {
                    list[index].aliases[project.id]=[current];changed=true
                }else if list[index].aliases[project.id]?.isDisjoint(with:paths)==true {
                    list[index].aliases[project.id]=nil;changed=true
                    if list[index].aliases.isEmpty {checked[list[index].id]=nil}
                }
            }
            list.removeAll{$0.aliases.isEmpty}
            for (i,url) in project.targets.enumerated() where url.isFileURL {
                let path=path(url)
                let prior=list.firstIndex{$0.aliases[project.id]?.contains(path)==true}
                let match=prior ?? list.firstIndex{folder in
                    guard folder.location.path==path else{return false}
                    guard let digest=folder.files["SHA256SUMS"] else{return true}
                    let sums=url.appendingPathComponent("SHA256SUMS")
                    return ProjectFolderExport.regularMember(sums,in:url) && (try? OpenWork.stream(sums).digest)==digest
                }
                let index:Int
                if let match {index=match}
                else {
                    var folder=Folder(id:UUID(),aliases:[:],path:path,bookmark:nil,volume:nil,volumeName:nil,files:[:])
                    try? folder.bind(url)
                    list.append(folder);index=list.count-1;changed=true
                }
                let current=list[index].location
                if current.path != path {project.targets[i]=current}
                if list[index].aliases[project.id,default:[]].insert(path).inserted {changed=true}
                if list[index].aliases[project.id,default:[]].insert(current.path).inserted {changed=true}
                if list[index].path != current.path {
                    try? list[index].bind(current)
                    changed=true
                }
                if list[index].files.isEmpty {
                    if let declared=try? declared(current),!declared.isEmpty {
                        list[index].files=declared;changed=true
                    }else if let ref=project.activeGeneratedReference,ref.folderIndex==i,let digest=project.activeTarget,
                             digest.count==64,ref.filename==(ref.filename as NSString).lastPathComponent {
                        list[index].files=[ref.filename:digest];changed=true
                    }
                }
                if match==nil,list[index].bookmark != nil,list[index].files["SHA256SUMS"]==nil {pinLegacy(list[index])}
            }
            if changed{records=list}
        }
    }

    static func targetFiles(_ folder:URL,project:UUID?)throws->[String:String] {
        let saved=record(for:folder,project:project)
        if let volume=saved?.volume,(try? folder.resourceValues(forKeys:[.volumeUUIDStringKey]).volumeUUIDString) != volume {
            throw WorkError("Reconnect the drive that holds “"+folder.lastPathComponent+"” or locate the folder in Manage Files.")
        }
        let files=try check(folder,against:saved?.files ?? [:])
        if saved?.files.isEmpty != false,!files.isEmpty {
            lock.withLock {
                var list=records
                if let index=list.firstIndex(where:{$0.id==saved?.id}),list[index].files.isEmpty {
                    list[index].files=files;records=list
                }
            }
        }
        return files
    }
    static func verify(_ project:ProfileProject)throws {
        for folder in project.targets {_=try targetFiles(folder,project:project.id)}
    }
    static func availability(_ url:URL,project:UUID?,in root:URL?,volumes:Set<String>?)->ImportFileAvailability {
        let saved=record(for:url,project:project),folder=saved?.location ?? url
        let linked=root.map{!folder.resolvingSymlinksInPath().path.hasPrefix($0.path+"/")} ?? false
        func state(_ value:ImportFileAvailability.State)->ImportFileAvailability {
            .init(state:value,location:folder,isLinked:linked)
        }
        if let id=saved?.volume,let volumes,!volumes.contains(id) {
            return .init(state:.offline,location:folder,isLinked:linked,offlineVolume:saved?.volumeName)
        }
        var directory:ObjCBool=false
        guard FileManager.default.fileExists(atPath:folder.path,isDirectory:&directory) else{return state(.missing)}
        guard directory.boolValue,FileManager.default.isReadableFile(atPath:folder.path) else{return state(.unavailable)}
        if let volume=saved?.volume,(try? folder.resourceValues(forKeys:[.volumeUUIDStringKey]).volumeUUIDString) != volume{return state(.unavailable)}
        if let saved,!saved.files.isEmpty {
            var stamps=[String:LinkedAsset.Stamp]()
            for name in saved.files.keys {
                let url=folder.appendingPathComponent(name)
                guard let stamp=LinkedAsset.Stamp(url),ProjectFolderExport.regularMember(url,in:folder) else{return state(.modified)}
                stamps[name]=stamp
            }
            let snapshot=stamps
            if let previous=lock.withLock({checked[saved.id]}),previous.0==snapshot {
                return state(previous.1 == .linked && !linked ? .stored:previous.1)
            }
            lock.withLock{checked[saved.id]=(snapshot,.checking)}
            DispatchQueue.global(qos:.utility).async {
                let matches=(try? check(folder,against:saved.files)) != nil
                lock.withLock{checked[saved.id]=(snapshot,matches ? .linked:.modified)}
                LinkedAsset.notifyChanged()
            }
            return state(.checking)
        }
        return state(linked ? .linked:.stored)
    }

    static func reconnect(_ previous:URL,project:UUID,to chosen:URL,journal:TaskJournal?=nil)throws {
        guard var saved=record(for:previous,project:project),!saved.files.isEmpty else{
            throw WorkError("Lightpress has no checksum for this folder. Reconnect the original drive or add the target separately.")
        }
        let old=URL(fileURLWithPath:saved.path,isDirectory:true)
        let files=try check(chosen,against:saved.files,journal:journal)
        journal?.phase("Reconnecting the verified target folder")
        try saved.bind(chosen)
        saved.files=files
        try lock.withLock {
            var list=records
            guard let index=list.firstIndex(where:{$0.id==saved.id}),list[index].path==old.path else{
                throw WorkError("The location changed. Review the target folder and try again.")
            }
            saved.aliases=list[index].aliases
            for id in saved.aliases.keys {saved.aliases[id]?.insert(saved.path)}
            try LinkedAsset.reconnectMembers(from:old,to:chosen,files:files)
            list[index]=saved;records=list
        }
        LinkedAsset.notifyChanged()
    }

    static func locate(_ previous:URL,project:UUID,in window:NSWindow,done:@escaping()->Void) {
        let panel=NSOpenPanel()
        panel.canChooseDirectories=true;panel.canChooseFiles=false;panel.prompt="Check Folder"
        panel.title="Locate "+previous.lastPathComponent+"…"
        let prior=record(for:previous,project:project)
        panel.message="Choose the original target folder.\nLast location · "+(prior?.path ?? previous.path)
        panel.beginSheetModal(for:window){response in
            guard response == .OK,let chosen=panel.url else{return}
            let uses=LinkedAsset.projects(using:previous)
            let review=NSAlert();review.messageText="Relink “"+previous.lastPathComponent+"”?"
            review.informativeText="Lightpress will check the target files in "+chosen.path+" before updating the links." +
                (uses.isEmpty ? "":"\n\nProjects using this folder\n"+uses.joined(separator:"\n"))
            review.addButton(withTitle:"Relink");review.addButton(withTitle:"Cancel")
            review.beginSheetModal(for:window){answer in
                guard answer == .alertFirstButtonReturn else{return}
                let journal=TaskConsole.shared.begin("Relinking “"+previous.lastPathComponent+"”")
                withFileOperation(in:window,title:"Checking target files…",journal:journal,work:{
                    try reconnect(previous,project:project,to:chosen,journal:journal)
                }){result in
                    do {try result.get();journal.finish("Relinked to "+chosen.path);done()}
                    catch {journal.finishFileError(error){if window.isVisible {failureAlert($0,operation:"Couldn’t relink “"+previous.lastPathComponent+"”",at:chosen).beginSheetModal(for:window)}}}
                }
            }
        }
    }
}
