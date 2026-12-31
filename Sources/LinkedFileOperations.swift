import AppKit

extension NSWindow {
    /// Hiding the app also hides its windows, but the work in them continues
    var isOpen:Bool {isVisible || NSApp.isHidden}
}

extension LinkedAsset {
    /// Volumes such as exFAT can’t share one file between two names
    static func linkOrCopy(_ source:URL,to destination:URL)throws {
        do{try FileManager.default.linkItem(at:source,to:destination)}
        catch{try FileManager.default.copyItem(at:source,to:destination)}
    }

    /// Trades two folders on the same volume. A failure leaves both where they were or names the folder it couldn’t return.
    static func exchange(_ folder:URL,with other:URL,
                         atomically:(String,String)->Int32={renamex_np($0,$1,UInt32(RENAME_SWAP))})throws {
        guard atomically(folder.path,other.path) != 0 else{return}
        guard errno==ENOTSUP else{throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno),userInfo:[NSFilePathErrorKey:folder.path])}
        let fm=FileManager.default,held=other.deletingLastPathComponent().appendingPathComponent(".exchange-"+UUID().uuidString)
        var undo=[(URL,URL)]()
        do {
            for (from,to) in [(folder,held),(other,folder),(held,other)] {
                try fm.moveItem(at:from,to:to);undo.append((to,from))
            }
        }catch{
            for (from,to) in undo.reversed() {
                do{try fm.moveItem(at:from,to:to)}
                catch let failure{throw WorkError(failureDetail(error)+"\nLightpress couldn’t return “"+from.path+"” to “"+to.path+"”. "+failureDetail(failure))}
            }
            throw error
        }
    }

    struct Copy {
        struct Part {
            let slot:URL,source:URL,size:Int64
            let original:Original
        }
        let parts:[Part],bytes:Int64

        init(_ entries:[ImportedFileEntry])throws {
            guard Set(entries.compactMap(\.project)).count<=1 else{throw WorkError("Choose files from one project at a time.")}
            var slots=Set<String>(),seen=Set<UUID>(),total:Int64=0
            var list=[Part](),issues=[String]()
            for entry in entries {
                for slot in entry.urls where slots.insert(slot.standardizedFileURL.path).inserted && LinkedAsset.id(at:slot) != nil {
                    let state=LinkedAsset.availability(at:slot)
                    guard state.isVerifiedOriginal,let original=LinkedAsset.original(at:slot),
                          entry.digests[slot].map({$0==original.digest}) ?? true else{
                        issues.append(slot.lastPathComponent+" · "+(state.isUnavailable ? state.title:"File conflict"));continue
                    }
                    let source=state.location.resolvingSymlinksInPath()
                    let size=try source.resourceValues(forKeys:[.fileSizeKey]).fileSize
                    guard let size else{throw WorkError("Couldn’t read the size of “"+source.lastPathComponent+"”.")}
                    let amount=seen.insert(original.grant).inserted ? Int64(size):0
                    list.append(Part(slot:slot,source:source,size:amount,original:original))
                    total+=amount
                }
            }
            guard issues.isEmpty else{throw WorkError("Locate the originals before copying these files.\n"+issues.joined(separator:"\n"))}
            if let parent=list.first?.slot.deletingLastPathComponent(),
               let free=ProjectFolderExport.availableSpace(in:parent),
               total>free {
                throw WorkError("The copies need "+ByteCountFormatter.string(fromByteCount:total,countStyle:.file)+". Free some space in the project folder and try again.")
            }
            parts=list;bytes=total
        }

        // Keep the original link folders until finish succeeds so every swap can be reversed
        func commit(progress:Progress,reusing:[String:URL]=[:],journal:TaskJournal?=nil,finish:()throws->Void = {})throws {
            let fm=FileManager.default
            var stages=[URL](),stagedCopies=[UUID:URL](),published=0
            let markerNames:Set<String>=[".lightpress-link",".lightpress-original"]
            func cancelled()throws {
                if progress.isCancelled {throw FileOperationCancelled()}
            }
            func check(_ part:Part)throws {
                let parent=part.slot.deletingLastPathComponent()
                guard parent.standardizedFileURL.path==parent.resolvingSymlinksInPath().standardizedFileURL.path,
                      !markerNames.contains(part.slot.lastPathComponent),
                      try Set(fm.contentsOfDirectory(atPath:parent.path)).isSubset(of:markerNames),
                      LinkedAsset.original(at:part.slot)==part.original,
                      LinkedAsset.resolved(part.slot).resolvingSymlinksInPath().path==part.source.path else{
                    throw WorkError("“"+part.slot.lastPathComponent+"” changed. Review the project files and try again.")
                }
            }
            func swap(_ index:Int)throws {try LinkedAsset.exchange(parts[index].slot.deletingLastPathComponent(),with:stages[index])}
            var committed=false
            defer{
                for (i,folder) in stages.enumerated() {
                    // Other files can appear during the copy, so remove only the expected names
                    let names=committed ? markerNames:[parts[i].slot.lastPathComponent]
                    for name in names {_=unlink(folder.appendingPathComponent(name).path)}
                    _=rmdir(folder.path)
                }
            }
            for (index,part) in parts.enumerated() {
                try cancelled()
                journal?.phase("Copying and checking link \(index+1) of \(parts.count)")
                try check(part)
                let parent=part.slot.deletingLastPathComponent().deletingLastPathComponent()
                let stage=parent.appendingPathComponent(".collect-"+UUID().uuidString)
                try fm.createDirectory(at:stage,withIntermediateDirectories:false)
                stages.append(stage)
                let target=stage.appendingPathComponent(part.slot.lastPathComponent)
                if let prior=stagedCopies[part.original.grant] {
                    try LinkedAsset.linkOrCopy(prior,to:target)
                }else if let local=reusing[part.source.path] {
                    guard local.resolvingSymlinksInPath().path != part.source.path,
                          ProjectFolderExport.regularMember(local,in:local.deletingLastPathComponent()),
                          try OpenWork.stream(local,progress:progress).digest==part.original.digest else{
                        throw WorkError("Check the collected target file “"+target.lastPathComponent+"” and try again.")
                    }
                    try LinkedAsset.linkOrCopy(local,to:target)
                    stagedCopies[part.original.grant]=target
                }else{
                    let dates=try ProjectFolderExport.FileDates(part.source)
                    guard fm.createFile(atPath:target.path,contents:nil) else{throw WorkError("Couldn’t copy “"+part.source.lastPathComponent+"”. Check free space and write access to "+parent.path+".")}
                    let output=try FileHandle(forWritingTo:target)
                    let digest:String
                    do{digest=try OpenWork.stream(part.source,to:output,progress:progress).digest;try output.close()}
                    catch{try? output.close();throw error}
                    guard digest==part.original.digest,try OpenWork.stream(target,progress:progress).digest==digest else {
                        throw WorkError("Lightpress couldn’t verify “"+target.lastPathComponent+"”. The project still uses the original.")
                    }
                    try dates.apply(to:target)
                    try fm.setAttributes([.posixPermissions:0o444],ofItemAtPath:target.path)
                    stagedCopies[part.original.grant]=target
                }
                progress.completedUnitCount+=1
            }
            try progress.beginPublication()
            do {
                for (index,part) in parts.enumerated() {
                    try cancelled()
                    journal?.phase("Replacing link \(index+1) of \(parts.count)")
                    try check(part)
                    try swap(index);published+=1
                }
                try cancelled()
                try finish()
                committed=true
            }catch{
                var recovery=[String]()
                if published>0 {journal?.phase("Restoring the previous links")}
                for index in (0..<published).reversed() {
                    do{try swap(index)}
                    catch{recovery.append(failureDetail(error)+"\n"+stages[index].path)}
                }
                if !recovery.isEmpty {
                    throw WorkError(failureDetail(error)+"\nLightpress couldn’t restore every link. The originals are unchanged. The previous link records are in these folders.\n"+recovery.joined(separator:"\n"))
                }
                throw error
            }
            if !parts.isEmpty {LinkedAsset.notifyChanged()}
        }
    }

    private static func review(_ title:String,detail:String,columns:[String],rows:[[String]],action:String,
                               in window:NSWindow,proceed:@escaping()->Void) {
        let alert=NSAlert();alert.messageText=title;alert.informativeText=detail
        alert.addButton(withTitle:action);alert.addButton(withTitle:"Cancel")
        let grid=WorkGrid(columns,rows,title:title)
        grid.valueLineBreakMode = .byTruncatingMiddle
        alert.fitAccessory(grid,relativeTo:window,preferredWidth:550)
        alert.beginSheetModal(for:window){if $0 == .alertFirstButtonReturn {proceed()}}
    }

    static func copyIntoProject(_ entries:[ImportedFileEntry],in window:NSWindow,done:@escaping()->Void) {
        withFileOperation(in:window,title:"Checking original files…",work:{try Copy(entries)}) {plan in
            guard window.isOpen else{return}
            do{
                let copy=try plan.get()
                guard !copy.parts.isEmpty else{throw WorkError("These files are already in the project.")}
                let space=ByteCountFormatter.string(fromByteCount:copy.bytes,countStyle:.file)
                review("Copy files into this project?",detail:"The files and their companions need "+space+". Other projects will keep using the originals.",
                       columns:["File","Original"],rows:copy.parts.map{[$0.slot.lastPathComponent,$0.source.path]},action:"Copy",in:window) {
                    let progress=Progress(totalUnitCount:Int64(copy.parts.count))
                    let journal=TaskConsole.shared.begin("Copying files into project",cancellation:progress)
                    withFileOperation(in:window,title:journal.name,cancellation:progress,journal:journal,work:{
                        try copy.commit(progress:progress,journal:journal)
                    }){result in
                        switch result {
                        case .success:journal.finish("Saved \(copy.parts.count) verified copies")
                        case .failure(let error):
                            journal.finishFileError(error){if window.isOpen {failureAlert($0,operation:"Couldn’t copy linked files into the project").beginSheetModal(for:window)}}
                        }
                        done()
                    }
                }
            }catch{
                let alert=failureAlert(error,operation:"Can’t copy files into this project")
                if entries.flatMap(\.urls).contains(where:{availability(at:$0).canLocate}) {
                    alert.addButton(withTitle:"Locate Missing Files…")
                    alert.addButton(withTitle:"Cancel")
                    alert.beginSheetModal(for:window){if $0 == .alertFirstButtonReturn {locateMissing(entries,in:window,done:done)}}
                }else{alert.beginSheetModal(for:window)}
            }
        }
    }

    static func locateMissing(_ entries:[ImportedFileEntry],in window:NSWindow,first:URL?=nil,done:@escaping()->Void) {
        let candidates=entries.flatMap{entry in entry.urls.compactMap{slot -> (slot:URL,path:URL,digest:String)? in
            let state=availability(at:slot)
            guard state.canLocate || slot==first && state.isLinked,
                  let digest=entry.digests[slot] ?? original(at:slot)?.digest else{return nil}
            return (slot,state.location,digest)
        }}
        guard let start=first.flatMap({selected in candidates.first{$0.slot==selected}}) ?? candidates.first else{
            let alert=NSAlert();alert.messageText="No missing links to repair"
            alert.informativeText="Refresh the file list or reconnect the drive that holds your project."
            alert.beginSheetModal(for:window);return
        }
        let panel=NSOpenPanel()
        panel.message="Choose the original “"+start.slot.lastPathComponent+"”.\nLast location · "+start.path.path
        panel.prompt="Check File"
        let find=NSButton(checkboxWithTitle:"Find other missing files in this folder",target:nil,action:nil)
        if candidates.count>1 {panel.showFileOption(find,explanation:"Lightpress checks the file contents before offering to repair links.")}
        panel.beginSheetModal(for:window){response in
            guard response == .OK,let source=panel.url else{return}
            let selected=find.state == .on ? candidates:[start]
            let progress=Progress(totalUnitCount:Int64(selected.count))
            withFileOperation(in:window,title:"Checking file contents…",cancellation:progress,work:{
                let folder=source.deletingLastPathComponent()
                var rows=[[String]](),fixes=[(URL,URL,String?)]()
                for item in selected {
                    let file=item.slot==start.slot ? source:folder.appendingPathComponent(item.path.lastPathComponent)
                    let status:String
                    if !ProjectFolderExport.regularMember(file,in:folder) {status="Missing or redirected file"}
                    else {
                        do {
                            if try OpenWork.stream(file,progress:progress).digest==item.digest {
                                status="Verified";fixes.append((item.slot,file,item.digest))
                            }else{status="Contents changed"}
                        }catch{status=failureDetail(error)}
                    }
                    if progress.isCancelled {throw FileOperationCancelled()}
                    rows.append([item.slot.lastPathComponent,status,file.path])
                    progress.completedUnitCount+=1
                }
                try progress.beginPublication()
                return (fixes,rows)
            }){result in
                guard window.isOpen,!progress.isCancelled else{return}
                do {
                    let (changes,preview)=try result.get()
                    guard !changes.isEmpty else{
                        let detail=preview.map{$0[1].contains($0[2]) ? $0[1]:$0[1]+" · "+$0[2]}.joined(separator:"\n")
                        let issue=WorkError("Choose the original files. If they were overwritten, add the changed files as new versions.\n\n"+detail)
                        failureAlert(issue,operation:"No matching files").beginSheetModal(for:window);return
                    }
                    review("Repair verified links?",detail:"All projects that share these originals will use the verified locations. Unresolved links and independent copies stay as they are.",
                           columns:["File","Match","Location"],rows:preview,action:"Relink",in:window) {
                        let journal=TaskConsole.shared.begin("Repairing file links")
                        withFileOperation(in:window,title:journal.name,journal:journal,work:{try repair(changes,journal:journal)}){result in
                            switch result {
                            case .success:journal.finish("Repaired \(changes.count) of \(selected.count) file links")
                            case .failure(let error):
                                journal.finishFileError(error){if window.isOpen {failureAlert($0,operation:"Couldn’t repair the file links",at:source).beginSheetModal(for:window)}}
                            }
                            done()
                        }
                    }
                }catch{failureAlert(error,operation:"Couldn’t verify the original files",at:source).beginSheetModal(for:window)}
            }
        }
    }
}
