import AppKit

enum ImportOwnership:Int,CaseIterable {
    case copy, move, link
    static func picker()->NSPopUpButton {
        let picker=NSPopUpButton()
        picker.addItems(withTitles:["Copy into Project","Move into Project","Link to Original Files"])
        picker.setAccessibilityLabel("Import files");return picker
    }
}

extension ImportOwnership {
    static func canMove(_ originals:[URL],to destination:URL)->Bool {
        guard !originals.isEmpty,destination.isFileURL else{return false}
        var folder=destination.standardizedFileURL,entry=stat()
        while lstat(folder.path,&entry) != 0 {
            guard errno==ENOENT else{return false}
            let parent=folder.deletingLastPathComponent()
            // An unmounted disk's old path must not inherit the startup disk's identity.
            guard parent.path != folder.path,parent.path != "/Volumes" else{return false}
            folder=parent
        }
        guard stat(folder.path,&entry)==0 else{return false}
        let volume=entry.st_dev
        return originals.allSatisfy{source in
            // Copy follows a symlink, while Trash acts on the directory entry itself.
            source.isFileURL && stat(source.path,&entry)==0 && entry.st_dev==volume &&
                lstat(source.path,&entry)==0 && entry.st_dev==volume
        }
    }

    static func finishMove(_ originals:[URL],copied:[URL:String],to destination:URL)throws {
        let fm=FileManager.default
        guard !originals.isEmpty else{return}
        guard fm.fileExists(atPath:destination.path),canMove(originals,to:destination) else{
            throw WorkError("The originals remain in place. Move requires all selected files to be on the project's volume.")
        }
        var remaining=[String]()
        for url in Set(originals) {
            do {
                guard let hash=copied[url.standardizedFileURL],try OpenWork.stream(url).digest==hash,
                      fm.fileExists(atPath:destination.path),canMove([url],to:destination) else{throw WorkError("Source or destination has changed.")}
                try fm.trashItem(at:url,resultingItemURL:nil)
            } catch {remaining.append(url.path)}
        }
        if !remaining.isEmpty{throw WorkError("The copies were saved. These originals remain in place:\n"+remaining.joined(separator:"\n"))}
    }
}

struct ImportFileAvailability:Equatable {
    enum State {case stored,linked,offline,missing,unavailable}
    let state:State,location:URL,isLinked:Bool
    var offlineVolume:String?
    var title:String {
        switch state {
        case .stored:return "In project"
        case .linked:return "Linked"
        case .offline:return "Drive offline"
        case .missing:return "File missing"
        case .unavailable:return "File unavailable"
        }
    }
    var symbol:String? {
        switch state {
        case .stored:return nil
        case .linked:return "link"
        case .offline:return "externaldrive"
        case .missing,.unavailable:return "exclamationmark.triangle.fill"
        }
    }
    var isUnavailable:Bool {state != .stored && state != .linked}
    var canLocate:Bool {isLinked && isUnavailable}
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
        if Thread.isMainThread {changed()}
        else{DispatchQueue.main.async{[weak self] in self?.changed()}}
    }
}

/// Only locally authorized bookmarks may resolve external data. Exported work carries the file bytes.
enum LinkedAsset {
    static let didRelocate=Notification.Name("LightpressLinkedFileRelocated")
    private struct Reference:Codable {
        let bookmark:Data,path:String,digest:String
        var volumeUUID:String?,volumeName:String?
    }
    private static func key(_ id:UUID)->String {"import.link."+id.uuidString}
    static func install(_ source:URL,id:UUID,digest:String,at slot:URL)throws {
        let bookmark=try source.bookmarkData(options:.suitableForBookmarkFile,includingResourceValuesForKeys:nil,relativeTo:nil)
        let volume=try? source.resourceValues(forKeys:[.volumeUUIDStringKey,.volumeNameKey,.volumeIsLocalKey])
        let record=Reference(bookmark:bookmark,path:source.path,digest:digest,
                             volumeUUID:volume?.volumeIsLocal==true ? volume?.volumeUUIDString:nil,volumeName:volume?.volumeName)
        try FileManager.default.createDirectory(at:slot.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data(id.uuidString.utf8).write(to:marker(slot),options:.atomic)
        appPreferences.set(try JSONEncoder().encode(record),forKey:key(id))
    }
    private static func marker(_ slot:URL)->URL {slot.deletingLastPathComponent().appendingPathComponent(".lightpress-link")}
    static func id(at slot:URL)->UUID? {
        guard let id=UUID(uuidString:slot.deletingLastPathComponent().lastPathComponent),
              (try? String(contentsOf:marker(slot),encoding:.utf8))==id.uuidString else{return nil}
        return id
    }
    private static func reference(_ id:UUID)->Reference? {
        appPreferences.data(forKey:key(id)).flatMap{try? JSONDecoder().decode(Reference.self,from:$0)}
    }
    private static func currentURL(_ ref:Reference)->URL? {
        var stale=false
        let url=(try? URL(resolvingBookmarkData:ref.bookmark,options:[.withoutUI,.withoutMounting],relativeTo:nil,bookmarkDataIsStale:&stale)) ?? URL(fileURLWithPath:ref.path)
        var directory:ObjCBool=false
        guard FileManager.default.fileExists(atPath:url.path,isDirectory:&directory),!directory.boolValue,
              FileManager.default.isReadableFile(atPath:url.path) else{return nil}
        // A different drive can mount at the original drive's path.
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
    static func availability(at slot:URL,mountedVolumeIDs volumes:@autoclosure ()->Set<String>? = mountedVolumeIDs())->ImportFileAvailability {
        if FileManager.default.fileExists(atPath:slot.path){
            return .init(state:FileManager.default.isReadableFile(atPath:slot.path) ? .stored:.unavailable,location:slot,isLinked:false)
        }
        guard let id=id(at:slot) else{return .init(state:.missing,location:slot,isLinked:false)}
        guard let ref=reference(id) else{return .init(state:.unavailable,location:slot,isLinked:true)}
        if let url=currentURL(ref){return .init(state:.linked,location:url,isLinked:true)}
        let original=URL(fileURLWithPath:ref.path)
        guard let uuid=ref.volumeUUID,let mounted=volumes() else{return .init(state:.unavailable,location:original,isLinked:true)}
        if !mounted.contains(uuid){
            return .init(state:ref.volumeName==nil ? .unavailable:.offline,location:original,isLinked:true,offlineVolume:ref.volumeName)
        }
        if FileManager.default.fileExists(atPath:original.path){return .init(state:.unavailable,location:original,isLinked:true)}
        return .init(state:.missing,location:original,isLinked:true)
    }
    static func resolved(_ slot:URL)->URL {
        guard !FileManager.default.fileExists(atPath:slot.path),let id=id(at:slot),let ref=reference(id) else{return slot}
        return currentURL(ref) ?? slot
    }
    static func reconnect(_ slot:URL,to url:URL,expectedDigest:String?=nil)throws {
        guard let id=id(at:slot) else{throw WorkError("The linked file is no longer in this import.")}
        let savedDigest=reference(id)?.digest
        if let expectedDigest,let savedDigest,expectedDigest != savedDigest {throw WorkError("The saved link and import refer to different files.")}
        guard let digest=expectedDigest ?? savedDigest,
              try OpenWork.stream(url).digest==digest else{throw WorkError("This is a different file. Locate the original, or import this file as new evidence.")}
        try install(url,id:id,digest:digest,at:slot)
        NotificationCenter.default.post(name:didRelocate,object:slot)
    }
    static func locate(_ slot:URL,in window:NSWindow,expectedDigest:String?=nil,done:@escaping()->Void = {}) {
        guard let id=id(at:slot) else{return}
        guard expectedDigest != nil || reference(id) != nil else {
            NSAlert(error:WorkError("Open Project Files and locate the original from its saved import record.")).beginSheetModal(for:window)
            return
        }
        let panel=NSOpenPanel();panel.prompt="Locate";panel.message="Locate “"+slot.lastPathComponent+"”. Its contents will be checked against the imported file."
        panel.beginSheetModal(for:window){response in
            guard response == .OK,let url=panel.url else{return}
            do{try reconnect(slot,to:url,expectedDigest:expectedDigest);done()}
            catch{NSAlert(error:error).beginSheetModal(for:window)}
        }
    }
}
