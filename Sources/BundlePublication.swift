import AppKit

func withFileOperation<Value>(in window:NSWindow,title:String,work:@escaping ()throws->Value,completion:@escaping (Result<Value,Error>)->Void) {
    let progress=NSAlert()
    progress.messageText=title
    let bar=NSProgressIndicator(frame:NSRect(x:0,y:0,width:300,height:16))
    bar.isIndeterminate=true;bar.setAccessibilityLabel(title);bar.startAnimation(nil)
    progress.accessoryView=bar;progress.addButton(withTitle:"Working…").isEnabled=false
    progress.beginSheetModal(for:window)
    DispatchQueue.global(qos:.userInitiated).async {
        let result=Result{try work()}
        DispatchQueue.main.async {
            window.endSheet(progress.window)
            completion(result)
        }
    }
}

struct ExportReceipt:Codable {
    let local:URL,destination:URL,project:UUID?,files:[String:String]
    var url:URL {local.deletingLastPathComponent().appendingPathComponent(local.lastPathComponent+".pending-export")}
    func finish()throws {
        try FileManager.default.removeItem(at:url)
        try? FileManager.default.removeItem(at:local)
    }
}

/// A locally completed bundle remains recoverable when a file provider refuses publication.
struct PendingPublication: LocalizedError {
    let local: URL
    let destination: URL
    let cause: Error
    var errorDescription: String? { "The completed files are in " + local.path + ". " + cause.localizedDescription }

    func present(in window: NSWindow, completion: @escaping (URL) -> Void) {
        let alert = NSAlert()
        alert.messageText = "The destination could not accept this folder"
        alert.informativeText = errorDescription ?? ""
        alert.addButton(withTitle: "Retry")
        alert.addButton(withTitle: "Show in Finder")
        alert.addButton(withTitle: "Close")
        alert.beginSheetModal(for: window) { response in
            if response == .alertSecondButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([local]) }
            guard response == .alertFirstButtonReturn else { return }
            BundlePublication.retry(local,to:destination,in:window,completion:completion)
        }
    }
}

enum BundlePublication {
    static var recoveryFolder:URL {
        let support=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        return verificationPreferences?.deletingLastPathComponent().appendingPathComponent("Pending Exports",isDirectory:true)
            ?? support.appendingPathComponent("Lightpress Printer Profiler/Pending Exports",isDirectory:true)
    }
    static func pending(in root:URL = recoveryFolder,damaged:((URL)->Void)?=nil)throws->[ExportReceipt] {
        guard FileManager.default.fileExists(atPath:root.path) else{return []}
        return try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)
            .filter{$0.pathExtension=="pending-export"}.sorted{$0.lastPathComponent<$1.lastPathComponent}.compactMap{file in
              do {
                let receipt=try JSONDecoder().decode(ExportReceipt.self,from:Data(contentsOf:file))
                guard receipt.url.standardizedFileURL.path==file.standardizedFileURL.path else{throw WorkError("The recovery record does not match its local copy.")}
                return receipt
              }catch{damaged?(file);return nil}
            }
    }
    static func recover(in window:NSWindow,attach:@escaping(ExportReceipt,@escaping(Bool)->Void)->Void) {
        let receipts:[ExportReceipt]
        var damaged=[URL]()
        do{receipts=try pending{damaged.append($0)}}catch{NSAlert(error:error).beginSheetModal(for:window);return}
        let alert=NSAlert();alert.messageText="Pending exports"
        let finder="Show Local Copies in Finder"
        let damage=damaged.isEmpty ? "":"These recovery records could not be read: "+damaged.map(\.lastPathComponent).joined(separator:", ")+". Choose “"+finder+"” to inspect the retained files."
        guard !receipts.isEmpty else {
            alert.informativeText=damage.isEmpty ? "There are no exports waiting to retry.":damage
            alert.addButton(withTitle:"Done")
            if FileManager.default.fileExists(atPath:recoveryFolder.path){alert.addButton(withTitle:finder)}
            alert.beginSheetModal(for:window){if $0 == .alertSecondButtonReturn{NSWorkspace.shared.open(recoveryFolder)}}
            return
        }
        let picker=LivePopUpButton(),path=NSTextField(wrappingLabelWithString:"")
        path.isSelectable=true;path.preferredMaxLayoutWidth=400
        for item in receipts{picker.menu?.addItem(withTitle:item.destination.lastPathComponent,action:nil,keyEquivalent:"")}
        picker.selectItem(at:0)
        let update={path.stringValue=receipts[picker.indexOfSelectedItem].destination.path}
        picker.changed=update;update();picker.setAccessibilityLabel("Export to recover")
        alert.informativeText=["Choose “Retry” to finish saving to the original destination.",damage].filter{!$0.isEmpty}.joined(separator:"\n\n")
        alert.fitAccessory(workStack([picker,path],vertical:true),relativeTo:window,preferredWidth:420)
        alert.addButton(withTitle:"Retry");alert.addButton(withTitle:"Show in Finder");alert.addButton(withTitle:"Close")
        if !damaged.isEmpty {alert.addButton(withTitle:finder)}
        alert.beginSheetModal(for:window){answer in
            if answer.rawValue==NSApplication.ModalResponse.alertFirstButtonReturn.rawValue+3 {NSWorkspace.shared.activateFileViewerSelecting(damaged);return}
            let receipt=receipts[picker.indexOfSelectedItem]
            if answer == .alertSecondButtonReturn{NSWorkspace.shared.activateFileViewerSelecting([receipt.local]);return}
            guard answer == .alertFirstButtonReturn else{return}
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
            case .failure(let error):NSAlert(error:error).beginSheetModal(for:window)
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
        alert.informativeText="The provider accepted every file on this Mac. It may still be syncing them to other devices."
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

    static func publish(_ source: URL, to destination: URL, coordinated: Bool, retry:Bool=false,project:UUID?=nil) throws {
        let fm = FileManager.default
        if !coordinated { try fm.moveItem(at:source,to:destination); return }
        do {
            let expected = try manifest(source)
            var receipt=ExportReceipt(local:source,destination:destination,project:project,files:expected)
            if fm.fileExists(atPath:receipt.url.path) {
                receipt=try JSONDecoder().decode(ExportReceipt.self,from:Data(contentsOf:receipt.url))
                guard receipt.local.standardizedFileURL.path==source.standardizedFileURL.path,receipt.destination.standardizedFileURL.path==destination.standardizedFileURL.path,
                      receipt.files==expected else{throw WorkError("The local files have changed since this export was prepared.")}
            }else{
                try JSONEncoder().encode(receipt).write(to:receipt.url,options:.atomic)
            }
            let requestedParent=destination.deletingLastPathComponent()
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
                    try fm.copyItem(at:source,to:staging)
                    guard try manifest(staging) == expected else { throw WorkError("The destination copy differs from the generated files.") }
                    try fm.moveItem(at:staging,to:target)
                    guard try manifest(target) == expected else { throw WorkError("The published folder could not be verified.") }
                    verified=true
                } catch { writeError = error }
            }
            if let error = writeError ?? coordinationError { throw error }
            guard verified else{throw WorkError("The destination did not confirm the published files.")}
            if receipt.project==nil {try receipt.finish()}
        } catch { throw PendingPublication(local:source,destination:destination,cause:error) }
    }
}
