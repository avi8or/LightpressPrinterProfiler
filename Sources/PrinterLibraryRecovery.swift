import AppKit

enum PrinterLibraryRecovery {
    static func show(issue:String?,in panel:NSStackView) {
        guard let message=panel.arrangedSubviews.dropFirst().first as? NSTextField else{return}
        message.stringValue=PrinterLibraryStore.problem+(issue.map{"\n"+$0} ?? "")
    }
    static func view(issue:String?=nil,_ recover:@escaping (NSWindow)->Void)->NSStackView {
        let heading=inspectorHeading("Recover saved settings")
        heading.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title2).pointSize,weight:.semibold)
        let message=NSTextField(wrappingLabelWithString:"")
        message.textColor = .secondaryLabelColor
        let button=WorkButton("Recover Library…"){[weak message] in
            if let window=message?.window {recover(window)}
        }
        button.bezelColor = .controlAccentColor
        let panel=workStack([heading,message,button],vertical:true)
        panel.setCustomSpacing(4,after:heading);panel.setCustomSpacing(12,after:message)
        show(issue:issue,in:panel)
        message.widthAnchor.constraint(equalTo:panel.widthAnchor).isActive=true
        return panel
    }

    static func present(in window:NSWindow,defaults:UserDefaults,done:@escaping (PrinterLibraryStore.Library)->Void) {
        func backUp(_ replacement:Data?) {
            let folder=NSOpenPanel()
            folder.message="Choose a folder to save the unreadable library before replacing it. Existing backups will be kept."
            folder.canChooseDirectories=true;folder.canChooseFiles=false;folder.canCreateDirectories=true
            folder.prompt=replacement==nil ? "Back Up and Reset":"Back Up and Restore"
            folder.beginSheetModal(for:window){response in
                guard response == .OK,let url=folder.url else{return}
                let backup=url.appendingPathComponent("Lightpress Printer Library "+UUID().uuidString+".plist")
                do {
                    let saved=try PrinterLibraryStore.recover(defaults,backup:backup,replacement:replacement)
                    done(saved)
                    let alert=NSAlert()
                    alert.messageText=replacement==nil ? "Started an empty library.":"Restored your library."
                    alert.informativeText="The previous library was saved at "+backup.path
                    alert.beginSheetModal(for:window)
                } catch {
                    failureAlert(error,operation:"Couldn’t recover the printer library. Your saved library hasn’t been replaced.",at:backup).beginSheetModal(for:window)
                }
            }
        }
        let alert=NSAlert()
        alert.messageText="Recover saved printers, papers and setups?"
        alert.informativeText="If you used a newer version of Lightpress, try opening it there first. You can restore a readable library from a Lightpress preferences or library file, or start empty. Both options save the unreadable data first and keep your projects."
        alert.addButton(withTitle:"Cancel")
        alert.addButton(withTitle:"Restore Library…")
        alert.addButton(withTitle:"Start Empty…").hasDestructiveAction=true
        alert.beginSheetModal(for:window){response in
            if response == .alertThirdButtonReturn {backUp(nil);return}
            guard response == .alertSecondButtonReturn else{return}
            let panel=NSOpenPanel()
            panel.message="Choose a Lightpress preferences or printer library property list."
            panel.prompt="Use Library"
            panel.beginSheetModal(for:window){response in
                guard response == .OK,let url=panel.url else{return}
                do {backUp(try PrinterLibraryStore.restoredData(Data(contentsOf:url)))}
                catch {failureAlert(error,operation:"Couldn’t read the replacement printer library",at:url).beginSheetModal(for:window)}
            }
        }
    }
}
