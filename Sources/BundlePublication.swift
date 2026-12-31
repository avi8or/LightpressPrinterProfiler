import AppKit

struct FileOperationCancelled:LocalizedError {
    var errorDescription:String? {"Copy canceled."}
}

extension TaskJournal {
    func finishFileError(_ error:Error,in window:NSWindow,at url:URL?=nil) {
        finishFileError(error,at:url){failureAlert($0,operation:self.name,at:url).beginSheetModal(for:window)}
    }
    func finishFileError(_ error:Error,at url:URL?=nil,report:((Error)->Void)?=nil) {
        if error is FileOperationCancelled || error is CancellationError || (error as? CocoaError)?.code == .userCancelled {
            finish("Canceled · "+name,canceled:true)
        }else{
            finish(name+" · "+failureDetail(error,at:url),failed:true)
            report?(error)
        }
    }
}

private let publicationLock=NSLock()
extension Progress {
    // Cancel and the final commit can arrive on different queues
    func beginPublication()throws {
        try publicationLock.withLock {
            guard !isCancelled else{throw FileOperationCancelled()}
            isCancellable=false
        }
    }
    func requestFileCancellation() {
        publicationLock.withLock {if isCancellable {cancel()}}
    }
}

// A file operation owns its files while waiting for a sheet and through registration
enum FileOperationActivity {
    private static var holds=[UUID:ObjectIdentifier]()
    static func begin(in host:AnyObject)->()->Void {
        let token=UUID()
        holds[token]=ObjectIdentifier(host)
        return {holds[token]=nil}
    }
    static func isBusy(in host:AnyObject?=nil)->Bool {
        guard let host else{return !holds.isEmpty}
        return holds.values.contains(ObjectIdentifier(host))
    }
}

func withFileOperation<Value>(in window:NSWindow,title:String,cancellation:Progress?=nil,journal:TaskJournal?=nil,work:@escaping ()throws->Value,completion:@escaping (Result<Value,Error>)->Void) {
    let release=FileOperationActivity.begin(in:window)
    let activity=journal ?? TaskConsole.shared.begin(title,cancellation:cancellation)
    presentFileOperation(in:window,title:title,cancellation:cancellation,activity:activity,followPhase:journal != nil,work:work){result in
        defer{release()}
        if journal==nil {
            switch result {
            case .success:activity.finish("Finished · "+title)
            case .failure(let error):activity.finishFileError(error)
            }
        }
        completion(result)
    }
}

func presentFileOperation<Value>(in window:NSWindow,title:String,cancellation:Progress?,activity:TaskJournal,followPhase:Bool,cancelTitle:String="Cancel",work:@escaping ()throws->Value,completion:@escaping (Result<Value,Error>)->Void) {
    if cancellation?.isCancelled==true {completion(.failure(FileOperationCancelled()));return}
    if window.attachedSheet != nil {
        activity.phase("Waiting for the current sheet to close")
        DispatchQueue.main.asyncAfter(deadline:.now()+0.1) {
            guard window.isOpen else{completion(.failure(FileOperationCancelled()));return}
            presentFileOperation(in:window,title:title,cancellation:cancellation,activity:activity,followPhase:followPhase,cancelTitle:cancelTitle,work:work,completion:completion)
        }
        return
    }
    activity.phase(title)
    let panel=NSPanel(contentRect:NSRect(x:0,y:0,width:380,height:130),styleMask:.titled,backing:.buffered,defer:false)
    panel.title=title;panel.titleVisibility = .hidden;panel.titlebarAppearsTransparent=true
    let heading=NSTextField(wrappingLabelWithString:title),status=NSTextField(labelWithString:"Working…")
    let headline=NSFont.preferredFont(forTextStyle:.headline)
    heading.font=headline;heading.preferredMaxLayoutWidth=340;heading.toolTip=title
    if followPhase {
        heading.maximumNumberOfLines=2;heading.cell?.truncatesLastVisibleLine=true
        let lineHeight=NSLayoutManager().defaultLineHeight(for:headline)
        heading.heightAnchor.constraint(greaterThanOrEqualToConstant:2*lineHeight).isActive=true
    }
    let bar=NSProgressIndicator()
    bar.isIndeterminate=true;bar.startAnimation(nil);bar.setAccessibilityLabel(title)
    let cancel=WorkButton(cancelTitle){cancellation?.requestFileCancellation()}
    cancel.keyEquivalent="\u{1b}"
    let log=WorkButton("Task Log…"){TaskConsole.shared.show(activity)}
    let actions=workStack([status,NSView(),log,cancel])
    actions.detachesHiddenViews=true;cancel.isHidden=cancellation?.isCancellable != true
    let content=workStack([heading,bar,actions],vertical:true)
    content.edgeInsets=NSEdgeInsets(top:6,left:20,bottom:20,right:20)
    for view in [heading,bar,actions] {view.widthAnchor.constraint(equalToConstant:340).isActive=true}
    panel.setContentSize(content.fittingSize)
    panel.contentView=content
    func refresh() {
        let phase=followPhase ? activity.view().phase:title
        if heading.stringValue != phase {
            heading.stringValue=phase;heading.toolTip=title+"\n"+phase
            bar.setAccessibilityLabel(phase+" · "+status.stringValue)
        }
        guard let task=cancellation else{return}
        cancel.isEnabled=task.isCancellable && !task.isCancelled
        let total=task.totalUnitCount,count=max(0,min(task.completedUnitCount,total))
        let active = !task.isCancelled && total>0 && count<total
        if active {
            bar.isIndeterminate=false;bar.maxValue=Double(total);bar.doubleValue=Double(count)
        }else if !bar.isIndeterminate {bar.isIndeterminate=true;bar.startAnimation(nil)}
        let message=task.isCancelled ? "Canceling…":(active ? "\(count) of \(total)":(task.isCancellable ? "Working…":"Finalizing…"))
        if status.stringValue != message {
            status.stringValue=message
            if !followPhase {activity.phase(title+" · "+message)}
            bar.setAccessibilityLabel(phase+" · "+message)
            NSAccessibility.post(element:status,notification:.valueChanged)
        }
    }
    refresh()
    let timer=Timer(timeInterval:0.1,repeats:true){_ in refresh()}
    RunLoop.main.add(timer,forMode:.common)
    window.beginSheet(panel)
    DispatchQueue.global(qos:.userInitiated).async {
        let result=Result{try work()}
        DispatchQueue.main.async {
            timer.invalidate()
            if window.attachedSheet===panel {window.endSheet(panel,returnCode:.stop)}
            completion(result)
        }
    }
}

struct ExportReceipt:Codable {
    let local:URL,destination:URL,project:UUID?,files:[String:String]
    var targetGroup:UUID?
    var url:URL {local.deletingLastPathComponent().appendingPathComponent(local.lastPathComponent+".pending-export")}
    func finish()throws {
        do {try FileManager.default.removeItem(at:url)}
        catch CocoaError.fileNoSuchFile {}
        try? FileManager.default.removeItem(at:local)
    }
}

struct PendingPublication: LocalizedError {
    let local: URL
    let destination: URL
    let cause: Error
    var errorDescription:String? {
        let problem=failureDetail(cause)
        return problem+"\n\nLocal export folder\n"+local.path+"\nDestination\n"+destination.path
    }

    func present(in window: NSWindow, completion: @escaping (URL) -> Void) {
        let alert=NSAlert()
        alert.messageText="Couldn’t finish the export"
        alert.informativeText="Retry copies the local export to its destination. Show in Finder opens the local copy."
        alert.addButton(withTitle: "Retry")
        alert.addButton(withTitle: "Show in Finder")
        alert.addButton(withTitle: "Close")
        alert.showLocations([("Local export folder",local.path),("Destination",destination.path)],relativeTo:window,detail:failureDetail(cause))
        alert.beginSheetModal(for: window) { response in
            if response == .alertSecondButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([local]) }
            guard response == .alertFirstButtonReturn else { return }
            BundlePublication.retry(local,to:destination,in:window,completion:completion)
        }
    }
}

enum BundlePublication {
    static func discardStage(_ stage:URL,after failure:Error)throws->Never {
        do {try FileManager.default.removeItem(at:stage)}
        catch let error as CocoaError where error.code == .fileNoSuchFile {}
        catch {
            throw WorkError(failureDetail(failure)+"\nLightpress couldn’t remove the temporary files. "+failureDetail(error,at:stage))
        }
        throw failure
    }
    static var recoveryFolder:URL {
        let support=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        return verificationPreferences?.deletingLastPathComponent().appendingPathComponent("Pending Exports",isDirectory:true)
            ?? support.appendingPathComponent("Lightpress Printer Profiler/Pending Exports",isDirectory:true)
    }
    static func pending(in root:URL = recoveryFolder,damaged:((URL,Error)->Void)?=nil)throws->[ExportReceipt] {
        guard FileManager.default.fileExists(atPath:root.path) else{return []}
        return try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)
            .filter{$0.pathExtension=="pending-export"}.sorted{$0.lastPathComponent<$1.lastPathComponent}.compactMap{file in
              do {
                let receipt=try JSONDecoder().decode(ExportReceipt.self,from:Data(contentsOf:file))
                guard receipt.url.standardizedFileURL.path==file.standardizedFileURL.path else{throw WorkError("The recovery record does not match its local copy.")}
                return receipt
              }catch{damaged?(file,error);return nil}
            }
    }
    private static let activityLock=NSLock()
    private static var publishing=Set<String>()
    /// The list can outlast the export it names
    static func requirePending(_ receipt:ExportReceipt)throws {
        if activityLock.withLock({publishing.contains(receipt.local.resolvedPath)}) {throw stillSaving(receipt.destination)}
        guard FileManager.default.fileExists(atPath:receipt.url.path) else{
            throw WorkError("“"+receipt.destination.lastPathComponent+"” is no longer waiting to be saved. Choose “Pending Exports…” again to see the current list.")
        }
    }
    private static func stillSaving(_ destination:URL)->WorkError {
        WorkError("Lightpress is still saving “"+destination.lastPathComponent+"”. Wait for it to finish, then try again.")
    }
    static func recover(in window:NSWindow,check:@escaping(ExportReceipt)throws->Void,attach:@escaping(ExportReceipt,@escaping(Bool)->Void)->Void) {
        let receipts:[ExportReceipt]
        var damaged=[URL](),issues=[String]()
        do{receipts=try pending{damaged.append($0);issues.append(failureDetail($1,at:$0))}}
        catch{failureAlert(error,operation:"Couldn’t check pending exports",at:recoveryFolder).beginSheetModal(for:window);return}
        let alert=NSAlert();alert.messageText="Pending exports"
        let finder="Show Local Copies in Finder"
        let damage=damaged.isEmpty ? "":"Lightpress couldn’t read \(damaged.count) recovery "+(damaged.count==1 ? "record.":"records.")+" Choose “"+finder+"” to check the local copies."
        let details=NSTextField(wrappingLabelWithString:issues.joined(separator:"\n\n"))
        details.isSelectable=true;details.preferredMaxLayoutWidth=420
        details.font = .preferredFont(forTextStyle:.callout)
        guard !receipts.isEmpty else {
            alert.informativeText=damage.isEmpty ? "No exports are waiting to be saved.":damage
            alert.addButton(withTitle:"Done")
            if FileManager.default.fileExists(atPath:recoveryFolder.path){alert.addButton(withTitle:finder)}
            if !issues.isEmpty {alert.fitAccessory(details,relativeTo:window,preferredWidth:420)}
            alert.beginSheetModal(for:window){if $0 == .alertSecondButtonReturn{NSWorkspace.shared.open(recoveryFolder)}}
            return
        }
        let picker=LivePopUpButton(),path=NSTextField(wrappingLabelWithString:"")
        path.isSelectable=true;path.preferredMaxLayoutWidth=420
        path.textColor = .secondaryLabelColor;path.font = .preferredFont(forTextStyle:.callout)
        picker.cell?.lineBreakMode = .byTruncatingMiddle
        picker.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        for item in receipts{picker.menu?.addItem(withTitle:item.destination.lastPathComponent,action:nil,keyEquivalent:"")}
        picker.selectItem(at:0)
        let update={path.stringValue=receipts[picker.indexOfSelectedItem].destination.path}
        picker.changed=update;update();picker.setAccessibilityLabel("Export to recover")
        alert.informativeText=["Choose “Retry” to finish saving to the original destination.",damage].filter{!$0.isEmpty}.joined(separator:"\n\n")
        let form=workStack([picker,path],vertical:true)
        form.spacing=4
        picker.widthAnchor.constraint(equalTo:form.widthAnchor).isActive=true
        path.widthAnchor.constraint(equalTo:form.widthAnchor).isActive=true
        if !issues.isEmpty {
            form.setCustomSpacing(16,after:path)
            form.addArrangedSubview(inspectorHeading("Unreadable records"))
            form.addArrangedSubview(details)
        }
        alert.fitAccessory(form,relativeTo:window,preferredWidth:420)
        alert.addButton(withTitle:"Retry");alert.addButton(withTitle:"Show in Finder");alert.addButton(withTitle:"Close")
        if !damaged.isEmpty {alert.addButton(withTitle:finder)}
        alert.beginSheetModal(for:window){answer in
            if answer.rawValue==NSApplication.ModalResponse.alertFirstButtonReturn.rawValue+3 {NSWorkspace.shared.activateFileViewerSelecting(damaged);return}
            let receipt=receipts[picker.indexOfSelectedItem]
            if answer == .alertSecondButtonReturn{NSWorkspace.shared.activateFileViewerSelecting([receipt.local]);return}
            guard answer == .alertFirstButtonReturn else{return}
            do{try requirePending(receipt);try check(receipt)}
            catch{failureAlert(error,operation:"Couldn’t retry the export",at:receipt.destination).beginSheetModal(for:window);return}
            retry(receipt.local,to:receipt.destination,in:window){destination in
                if receipt.project==nil {reveal(destination,in:window)}
                else{attach(receipt){if $0 {reveal(destination,in:window)}}}
            }
        }
    }
    static func retry(_ local:URL,to destination:URL,in window:NSWindow,completion:@escaping(URL)->Void) {
        withFileOperation(in:window,title:"Retrying export to "+destination.lastPathComponent,work:{try publish(local,to:destination,coordinated:true,retry:true)}) { result in
            switch result {
            case .success:completion(destination)
            case .failure(let error as PendingPublication):error.present(in:window,completion:completion)
            case .failure(let error):failureAlert(error,operation:"Couldn’t retry the export",at:destination).beginSheetModal(for:window)
            }
        }
    }
    static func reveal(_ url:URL,in window:NSWindow,printedPages:Bool=false) {
        func show() {
            let pages=printedPages ? ChartAssets.generatedPrintFiles(in:url):[]
            NSWorkspace.shared.activateFileViewerSelecting(pages.isEmpty ? [url]:pages)
        }
        guard TargetDestination.isCloud(url) else{show();return}
        let alert=NSAlert()
        alert.messageText="Saved to "+url.lastPathComponent
        alert.informativeText="All files are saved on this Mac. They may still be syncing to other devices."
        alert.addButton(withTitle:"Show in Finder");alert.addButton(withTitle:"Done")
        alert.beginSheetModal(for:window){if $0 == .alertFirstButtonReturn{show()}}
    }
    static func manifest(_ root: URL) throws -> [String:String] {
        let fm = FileManager.default
        let root = root.resolvingSymlinksInPath().standardizedFileURL
        var entries = [String:String]()
        func visit(_ folder: URL, prefix:String) throws {
            for file in try fm.contentsOfDirectory(at:folder, includingPropertiesForKeys:[.isRegularFileKey,.isDirectoryKey,.isSymbolicLinkKey]) {
                let values = try file.resourceValues(forKeys:[.isRegularFileKey,.isDirectoryKey,.isSymbolicLinkKey])
                guard values.isSymbolicLink != true else { throw WorkError("A bundle contains a symbolic link at " + file.lastPathComponent) }
                // Finder can add this file whenever someone opens the folder
                if file.lastPathComponent==".DS_Store" {continue}
                let path = prefix+file.lastPathComponent
                if values.isDirectory == true { entries[path] = "/"; try visit(file,prefix:path+"/") }
                else if values.isRegularFile == true { entries[path] = try OpenWork.stream(file).digest }
                else { throw WorkError("Cannot verify " + path) }
            }
        }
        try visit(root,prefix:"")
        return entries
    }

    static func stagingParent(for parent: URL) throws -> URL {
        guard TargetDestination.isCloud(parent) else { return parent }
        let root=recoveryFolder
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        return root
    }

    static func publish(_ source: URL, to destination: URL, coordinated: Bool, retry:Bool=false,project:UUID?=nil,targetGroup:UUID?=nil,journal:TaskJournal?=nil) throws {
        let fm = FileManager.default
        if !coordinated { try fm.moveItem(at:source,to:destination); return }
        let key=source.resolvedPath
        guard activityLock.withLock({publishing.insert(key).inserted}) else{throw stillSaving(destination)}
        defer{activityLock.withLock{_=publishing.remove(key)}}
        do {
            journal?.phase("Checking the local export")
            let expected = try manifest(source)
            var receipt=ExportReceipt(local:source,destination:destination,project:project,files:expected,targetGroup:targetGroup)
            if fm.fileExists(atPath:receipt.url.path) {
                receipt=try readRecord(ExportReceipt.self,at:receipt.url)
                guard receipt.local.standardizedFileURL.path==source.standardizedFileURL.path,receipt.destination.standardizedFileURL.path==destination.standardizedFileURL.path,
                      receipt.files==expected else{throw WorkError("The local files have changed since this export was prepared.")}
            }else{
                try JSONEncoder().encode(receipt).write(to:receipt.url,options:.atomic)
            }
            let requestedParent=destination.deletingLastPathComponent().resolvingSymlinksInPath()
            guard try requestedParent.resourceValues(forKeys:[.isDirectoryKey]).isDirectory==true else{
                throw WorkError("The destination folder is unavailable. Reconnect it and choose “Retry”.")
            }
            var coordinationError: NSError?, writeError: Error?
            var verified=false
            NSFileCoordinator().coordinate(writingItemAt:requestedParent, options:.forMerging, error:&coordinationError) { parent in
                let target = parent.appendingPathComponent(destination.lastPathComponent)
                let staging = parent.appendingPathComponent(".lightpress-" + UUID().uuidString)
                do {
                    if fm.fileExists(atPath:target.path) {
                        if retry,try manifest(target)==expected {verified=true;return}
                        throw WorkError("A folder with this name already exists.")
                    }
                    defer { try? fm.removeItem(at:staging) }
                    journal?.phase("Copying to the destination")
                    try fm.copyItem(at:source,to:staging)
                    journal?.phase("Verifying the destination copy")
                    guard try manifest(staging) == expected else { throw WorkError("The destination copy differs from the generated files.") }
                    journal?.phase("Publishing the verified export")
                    try fm.moveItem(at:staging,to:target)
                    journal?.phase("Confirming the published files")
                    guard try manifest(target) == expected else { throw WorkError("Couldn’t verify the exported folder.") }
                    verified=true
                } catch { writeError = error }
            }
            if let error = writeError ?? coordinationError { throw error }
            guard verified else{throw WorkError("Couldn’t confirm that the files reached their destination.")}
            if receipt.project==nil {try receipt.finish()}
        } catch { throw PendingPublication(local:source,destination:destination,cause:error) }
    }
}
