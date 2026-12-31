import AppKit

enum ImportOwnership:Int,CaseIterable {
    case copy, link
}

extension ImportOwnership {
    static func canMove(_ originals:[URL],to destination:URL)->Bool {
        guard !originals.isEmpty,destination.isFileURL else{return false}
        var folder=destination.standardizedFileURL,entry=stat()
        while lstat(folder.path,&entry) != 0 {
            guard errno==ENOENT else{return false}
            let parent=folder.deletingLastPathComponent()
            // Stop before a missing volume inherits the startup disk’s identity
            guard parent.path != folder.path,parent.path != "/Volumes" else{return false}
            folder=parent
        }
        guard stat(folder.path,&entry)==0 else{return false}
        let volume=entry.st_dev
        return originals.allSatisfy{source in
            // Copy follows the symlink while Trash moves its directory entry
            source.isFileURL && stat(source.path,&entry)==0 && entry.st_dev==volume &&
                lstat(source.path,&entry)==0 && entry.st_dev==volume
        }
    }

}

struct ImportFileAvailability:Equatable {
    enum State {case stored,linked,offline,missing,modified,checking,trashed,unavailable}
    let state:State,location:URL,isLinked:Bool
    var offlineVolume:String?
    var title:String {
        switch state {
        case .stored:return "In project"
        case .linked:return "Linked"
        case .offline:return "Drive offline"
        case .missing:return "File missing"
        case .modified:return "Modified"
        case .checking:return "Checking…"
        case .trashed:return "In Trash"
        case .unavailable:return "File unavailable"
        }
    }
    var symbol:String? {
        switch state {
        case .stored,.checking:return nil
        case .linked:return "link"
        case .offline:return "externaldrive"
        case .missing,.modified,.trashed,.unavailable:return "exclamationmark.triangle.fill"
        }
    }
    var isUnavailable:Bool {state != .stored && state != .linked}
    /// The bytes still match, so copying or exporting them is safe and rescues a file from the Trash
    var isVerifiedOriginal:Bool {state == .linked || state == .trashed}
    var canLocate:Bool {isLinked && isUnavailable && state != .checking}
}

final class FileAvailabilityObservation:NSObject {
    private let changed:()->Void
    init(_ changed:@escaping()->Void) {
        self.changed=changed
        super.init()
        let workspace=NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.didMountNotification,NSWorkspace.didUnmountNotification,NSWorkspace.didRenameVolumeNotification] {
            workspace.addObserver(self,selector:#selector(refresh),name:event,object:nil)
        }
        for event in [NSApplication.didBecomeActiveNotification,LinkedAsset.didRelocate] {
            NotificationCenter.default.addObserver(self,selector:#selector(refresh),name:event,object:nil)
        }
    }
    @objc private func refresh(_ note:Notification) {
        // A finished check also posts didRelocate, so clearing failures then would repeat them forever
        if note.name != LinkedAsset.didRelocate {LinkedAsset.retryFailedChecks()}
        if Thread.isMainThread {changed()}
        else{DispatchQueue.main.async{[weak self] in self?.changed()}}
    }
}

/// External references require a local grant. Portable exports carry the bytes.
enum LinkedAsset {
    static let didRelocate=Notification.Name("LightpressLinkedFileRelocated")
    /// Occurrence IDs can recur in saved checks. A grant locates one authorized file version on this Mac.
    struct Original:Codable,Equatable {
        let id:UUID,version:UUID,grant:UUID,digest:String
    }
    private struct Reference:Codable {
        let bookmark:Data,path:String,digest:String
        var volumeUUID:String?,volumeName:String?
        var original:Original?
        var stamp:Stamp?
    }
    struct Stamp:Codable,Equatable {
        let device:dev_t,inode:ino_t,size:off_t,seconds:Int,nanos:Int,changed:Int,changeNanos:Int
        init?(_ url:URL) {
            var entry=stat()
            guard stat(url.path,&entry)==0,entry.st_mode & S_IFMT == S_IFREG else{return nil}
            device=entry.st_dev;inode=entry.st_ino;size=entry.st_size
            seconds=entry.st_mtimespec.tv_sec;nanos=entry.st_mtimespec.tv_nsec
            changed=entry.st_ctimespec.tv_sec;changeNanos=entry.st_ctimespec.tv_nsec
        }
    }
    private static let lock=NSLock()
    private static var checked=[String:(Stamp,String)]()
    private static var pending=Set<String>()
    private static func verified(_ url:URL,against ref:Reference,deferHash:Bool=false)->ImportFileAvailability.State {
        guard let stamp=Stamp(url) else{return .unavailable}
        if stamp==ref.stamp {return .linked}
        if let (previous,digest)=lock.withLock({checked[url.path]}),previous==stamp,deferHash || !digest.isEmpty {
            return digest.isEmpty ? .unavailable:digest==ref.digest ? .linked:.modified
        }
        if deferHash {
            if lock.withLock({pending.insert(url.path).inserted}) {
                DispatchQueue.global(qos:.utility).async {
                    let digest=(try? OpenWork.stream(url).digest) ?? ""
                    lock.withLock {
                        pending.remove(url.path)
                        if stamp==Stamp(url){checked[url.path]=(stamp,digest)}
                    }
                    notifyChanged()
                }
            }
            return .checking
        }
        guard let digest=try? OpenWork.stream(url).digest,stamp==Stamp(url) else{return .unavailable}
        lock.withLock{checked[url.path]=(stamp,digest)}
        return digest==ref.digest ? .linked:.modified
    }
    static func retryFailedChecks() {lock.withLock{checked=checked.filter{!$0.value.1.isEmpty}}}
    static func isInTrash(_ url:URL)->Bool {url.pathComponents.contains{$0==".Trash" || $0==".Trashes"}}
    private static func key(_ id:UUID)->String {"import.link."+id.uuidString}
    private static var grants:[String:String] {
        get{appPreferences.dictionary(forKey:"import.grants") as? [String:String] ?? [:]}
        set{appPreferences.set(newValue,forKey:"import.grants")}
    }
    private static func authorize(_ source:URL,digest expected:String?,progress:Progress?=nil)throws->Reference {
        let stamp=Stamp(source)
        let digest=try OpenWork.stream(source,progress:progress).digest
        guard let stamp,stamp==Stamp(source),expected.map({$0==digest}) ?? true else {
            throw WorkError("“"+source.lastPathComponent+"” doesn’t match the saved version. Locate the original or add this file as a new version.")
        }
        let bookmark=try source.bookmarkData(options:.suitableForBookmarkFile,includingResourceValuesForKeys:nil,relativeTo:nil)
        let volume=try? source.resourceValues(forKeys:[.volumeUUIDStringKey,.volumeNameKey,.volumeIsLocalKey])
        return Reference(bookmark:bookmark,path:source.path,digest:digest,
                         volumeUUID:volume?.volumeIsLocal==true ? volume?.volumeUUIDString:nil,volumeName:volume?.volumeName,stamp:stamp)
    }
    @discardableResult static func install(_ source:URL,id:UUID,digest expected:String?,at slot:URL,progress:Progress?=nil)throws->String {
        guard ![".lightpress-link",".lightpress-original"].contains(slot.lastPathComponent),
              !FileManager.default.fileExists(atPath:slot.path) else{throw WorkError("A file already uses this name. Choose another name for “"+slot.lastPathComponent+"”.")}
        let url=source.standardizedFileURL.resolvingSymlinksInPath()
        var record=try authorize(url,digest:expected,progress:progress)
        let digest=record.digest
        try FileManager.default.createDirectory(at:slot.deletingLastPathComponent(),withIntermediateDirectories:true)
        try lock.withLock {
            var originalID:UUID?,match:Original?
            let candidates=grants
            for (key,path) in candidates where path==url.path {
                guard let grant=UUID(uuidString:key),let ref=reference(grant) else{continue}
                // Finder can leave a replacement at the bookmarked file’s old path
                if let live=currentURL(ref),live.resolvingSymlinksInPath().path != url.path {continue}
                originalID=ref.original?.id ?? grant
                if ref.digest==digest {
                    match=ref.original ?? Original(id:grant,version:grant,grant:grant,digest:digest)
                    break
                }
            }
            let grant=reference(id)==nil ? id:UUID()
            let original=match ?? Original(id:originalID ?? UUID(),version:UUID(),grant:grant,digest:digest)
            record.original=original
            let bytes=try JSONEncoder().encode(record)
            try JSONEncoder().encode(original).write(to:identityFile(slot),options:.atomic)
            try Data(id.uuidString.utf8).write(to:marker(slot),options:.atomic)
            appPreferences.set(bytes,forKey:self.key(original.grant))
            if candidates[original.grant.uuidString] != url.path {grants[original.grant.uuidString]=url.path}
        }
        return digest
    }
    private static func marker(_ slot:URL)->URL {slot.deletingLastPathComponent().appendingPathComponent(".lightpress-link")}
    private static func identityFile(_ slot:URL)->URL {slot.deletingLastPathComponent().appendingPathComponent(".lightpress-original")}
    static func id(at slot:URL)->UUID? {
        guard let id=UUID(uuidString:slot.deletingLastPathComponent().lastPathComponent),
              FileManager.default.fileExists(atPath:marker(slot).path),
              ProjectFolderExport.regularMember(marker(slot),in:slot.deletingLastPathComponent()),
              (try? String(contentsOf:marker(slot),encoding:.utf8))==id.uuidString else{return nil}
        return id
    }
    private static func reference(_ id:UUID)->Reference? {
        appPreferences.data(forKey:key(id)).flatMap{try? JSONDecoder().decode(Reference.self,from:$0)}
    }
    static func original(at slot:URL)->Original? {
        guard let id=id(at:slot) else{return nil}
        if FileManager.default.fileExists(atPath:identityFile(slot).path) {
            guard ProjectFolderExport.regularMember(identityFile(slot),in:slot.deletingLastPathComponent()) else{return nil}
            return try? JSONDecoder().decode(Original.self,from:Data(contentsOf:identityFile(slot)))
        }
        guard let ref=reference(id) else{return nil}
        return ref.original ?? Original(id:id,version:id,grant:id,digest:ref.digest)
    }
    private static func reference(at slot:URL)->Reference? {
        guard let original=original(at:slot),let ref=reference(original.grant),original.digest==ref.digest,
              ref.original==nil || ref.original==original else{return nil}
        return ref
    }
    private static func currentURL(_ ref:Reference)->URL? {
        var stale=false
        let url=(try? URL(resolvingBookmarkData:ref.bookmark,options:[.withoutUI,.withoutMounting],relativeTo:nil,bookmarkDataIsStale:&stale)) ?? URL(fileURLWithPath:ref.path)
        var directory:ObjCBool=false
        guard FileManager.default.fileExists(atPath:url.path,isDirectory:&directory),!directory.boolValue,
              FileManager.default.isReadableFile(atPath:url.path) else{return nil}
        // A different drive can mount at the original path
        if let expected=ref.volumeUUID,(try? url.resourceValues(forKeys:[.volumeUUIDStringKey]).volumeUUIDString) != expected{return nil}
        return url
    }
    static func mountedVolumeIDs()->Set<String>? {
        FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys:[.volumeIsLocalKey],options:[]).map{mounts in
            Set(mounts.compactMap{url in
                guard (try? url.resourceValues(forKeys:[.volumeIsLocalKey]).volumeIsLocal)==true else{return nil}
                return try? url.resourceValues(forKeys:[.volumeUUIDStringKey]).volumeUUIDString
            })
        }
    }
    static func availability(at slot:URL,mountedVolumeIDs volumes:@autoclosure ()->Set<String>? = mountedVolumeIDs(),deferHash:Bool=false)->ImportFileAvailability {
        if FileManager.default.fileExists(atPath:slot.path){
            return .init(state:FileManager.default.isReadableFile(atPath:slot.path) ? .stored:.unavailable,location:slot,isLinked:false)
        }
        guard id(at:slot) != nil else{return .init(state:.missing,location:slot,isLinked:false)}
        guard let ref=reference(at:slot) else{return .init(state:.unavailable,location:slot,isLinked:true)}
        if let url=currentURL(ref){
            let state=verified(url,against:ref,deferHash:deferHash)
            return .init(state:state == .linked && isInTrash(url) ? .trashed:state,location:url,isLinked:true)
        }
        let original=URL(fileURLWithPath:ref.path)
        guard let uuid=ref.volumeUUID,let mounted=volumes() else{return .init(state:.unavailable,location:original,isLinked:true)}
        if !mounted.contains(uuid){
            return .init(state:ref.volumeName==nil ? .unavailable:.offline,location:original,isLinked:true,offlineVolume:ref.volumeName)
        }
        if FileManager.default.fileExists(atPath:original.path){return .init(state:.unavailable,location:original,isLinked:true)}
        return .init(state:.missing,location:original,isLinked:true)
    }
    static func resolved(_ slot:URL)->URL {
        guard !FileManager.default.fileExists(atPath:slot.path),let ref=reference(at:slot),
              let url=currentURL(ref),verified(url,against:ref) == .linked else{return slot}
        return url
    }
    static func dependencyLocation(_ slot:URL)throws->URL? {
        guard FileManager.default.fileExists(atPath:marker(slot).path) else{return nil}
        guard let ref=reference(at:slot) else{throw WorkError("Locate the original for “"+slot.lastPathComponent+"” in Manage Files.")}
        return currentURL(ref) ?? URL(fileURLWithPath:ref.path)
    }
    static func reconnect(_ slot:URL,to url:URL,expectedDigest:String?=nil)throws {
        try repair([(slot,url,expectedDigest)])
    }
    static func repair(_ fixes:[(URL,URL,String?)],journal:TaskJournal?=nil)throws {
        var updates=[UUID:(Data,String)]()
        for (index,fix) in fixes.enumerated() {
            let (slot,url,expected)=fix
            journal?.phase("Checking replacement \(index+1) of \(fixes.count)")
            guard let occurrence=id(at:slot),!FileManager.default.fileExists(atPath:slot.path) else{throw WorkError("“"+slot.lastPathComponent+"” is no longer linked in this import. Refresh Manage Files before retrying.")}
            let identity=original(at:slot),grant=identity?.grant ?? occurrence
            let saved=reference(grant)
            guard identity != nil || !FileManager.default.fileExists(atPath:identityFile(slot).path),
                  saved?.original==nil || saved?.original==identity,
                  let digest=expected ?? identity?.digest ?? saved?.digest,
                  saved.map({$0.digest==digest}) ?? true,identity.map({$0.digest==digest}) ?? true else {
                throw WorkError("The saved link and import disagree about “"+slot.lastPathComponent+"”. Locate the original from its saved import record in Manage Files.")
            }
            let source=url.standardizedFileURL.resolvingSymlinksInPath()
            var ref=try authorize(source,digest:digest)
            ref.original=identity ?? Original(id:occurrence,version:occurrence,grant:occurrence,digest:digest)
            updates[grant]=(try JSONEncoder().encode(ref),source.path)
        }
        journal?.phase("Saving the verified links")
        publish(updates)
        notifyChanged()
    }
    static func reconnectMembers(from prior:URL,to folder:URL,files:[String:String])throws {
        let prefix=canonical(prior)+"/"
        var updates=[UUID:(Data,String)]()
        for (key,path) in grants where path.hasPrefix(prefix) {
            let name=String(path.dropFirst(prefix.count))
            guard let grant=UUID(uuidString:key),let saved=reference(grant),files[name]==saved.digest else{continue}
            let url=folder.appendingPathComponent(name).resolvingSymlinksInPath()
            var updated=try authorize(url,digest:saved.digest)
            updated.original=saved.original
            updates[grant]=(try JSONEncoder().encode(updated),url.path)
        }
        publish(updates)
    }
    private static func publish(_ updates:[UUID:(Data,String)]) {
        lock.withLock {
            var paths=grants
            for (grant,update) in updates {
                appPreferences.set(update.0,forKey:key(grant))
                paths[grant.uuidString]=update.1
            }
            grants=paths
        }
    }
    static func notifyChanged() {
        if Thread.isMainThread {NotificationCenter.default.post(name:didRelocate,object:nil)}
        else{DispatchQueue.main.async{NotificationCenter.default.post(name:didRelocate,object:nil)}}
    }
    private struct Use:Codable,Equatable {
        let project:UUID?,title:String,slot:String,grant:UUID?,folder:Bool
        var path:String?
    }
    private static var uses=appPreferences.data(forKey:"import.uses").flatMap{try? JSONDecoder().decode([Use].self,from:$0)} ?? [] {
        didSet{if let data=try? JSONEncoder().encode(uses){appPreferences.set(data,forKey:"import.uses")}}
    }
    private static func canonical(_ url:URL)->String {url.standardizedFileURL.resolvingSymlinksInPath().path}
    static func index(_ entries:[ImportedFileEntry],projectNames:[UUID:String],unavailable:Set<UUID>) {
        let previous=lock.withLock{uses}
        var active=previous.filter{$0.project.map(unavailable.contains)==true}
        for i in active.indices where active[i].folder {
            active[i].path=canonical(LinkedTargetFolders.location(of:URL(fileURLWithPath:active[i].slot),project:active[i].project))
        }
        var locations=[String:String]()
        for entry in entries {
            switch entry.source {case .opened,.inspection:continue;default:break}
            for slot in entry.urls {
                let owned=canonical(slot),grant=original(at:slot)?.grant ?? id(at:slot)
                var path:String?=entry.source == .targetFolder ? canonical(LinkedTargetFolders.location(of:slot,project:entry.project)):owned
                if let grant {
                    if let ref=reference(at:slot) {
                        let live=currentURL(ref).map(canonical) ?? ref.path
                        locations[grant.uuidString]=live;path=live
                    }else {path=previous.first{$0.slot==owned}?.path}
                }
                let title=entry.project.flatMap{projectNames[$0]} ?? entry.location
                active.append(Use(project:entry.project,title:title,slot:owned,grant:grant,folder:entry.source == .targetFolder,path:path))
            }
        }
        lock.withLock {
            let paths=grants
            let known=paths.merging(locations){_,new in new}
            if paths != known{grants=known}
            for i in active.indices {
                if let grant=active[i].grant,let path=known[grant.uuidString] {active[i].path=path}
            }
            if previous != active {uses=active}
        }
    }
    static func projects(using slot:URL)->[String] {
        let records=lock.withLock{uses},owned=canonical(slot)
        let path=records.first{$0.slot==owned}?.path ?? owned
        var found=Set<String>()
        return records.compactMap{use in
            guard let location=use.path,location==path || use.folder && path.hasPrefix(location+"/") || location.hasPrefix(path+"/"),
                  found.insert(use.project?.uuidString ?? use.title).inserted else{return nil}
            return use.title
        }.sorted()
    }
    static func blockingUses(of files:[URL],excluding project:UUID?=nil,removingTargetsOf owner:UUID?=nil)->[String] {
        let paths=files.map(canonical)
        guard !paths.isEmpty else{return []}
        func includes(_ location:String)->Bool {paths.contains{location==$0 || location.hasPrefix($0+"/")}}
        let blocked=lock.withLock{uses}.compactMap{use -> String? in
            if let project,use.project==project{return nil}
            if use.folder,let location=use.path {
                if let owner,use.project==owner,paths.contains(location){return nil}
                return includes(location) || paths.contains(where:{$0.hasPrefix(location+"/")}) ? use.title:nil
            }
            guard use.grant != nil,!includes(use.slot) else{return nil}
            guard let location=use.path else{return use.title+" (unresolved link)"}
            return includes(location) ? use.title:nil
        }
        return Set(blocked).sorted()
    }
    static func locate(_ slot:URL,in window:NSWindow,expectedDigest:String?=nil,done:@escaping()->Void = {}) {
        guard id(at:slot) != nil else{return}
        guard expectedDigest != nil || reference(at:slot) != nil else {
            let issue=WorkError("Lightpress has no saved checksum for this link. Open Manage Files and locate the original from its saved import record.")
            failureAlert(issue,operation:"Couldn’t verify “"+slot.lastPathComponent+"”").beginSheetModal(for:window)
            return
        }
        var entry=ImportedFileEntry(source:.opened,project:nil,name:slot.lastPathComponent,location:"",kind:"File",urls:[slot])
        entry.digests[slot]=expectedDigest
        locateMissing([entry],in:window,first:slot,done:done)
    }
}
