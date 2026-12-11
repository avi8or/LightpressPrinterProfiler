import AppKit

enum TargetDestination {
    static func isCloud(_ folder:URL)->Bool {
        let library=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        let roots=["Mobile Documents","CloudStorage"].map{library.appendingPathComponent($0).path}
        func provider(_ url:URL)->Bool {
            roots.contains{url.path==$0 || url.path.hasPrefix($0+"/")}
        }
        return provider(folder.standardizedFileURL) || provider(folder.resolvingSymlinksInPath().standardizedFileURL) ||
            FileManager.default.isUbiquitousItem(at:folder)
    }

    static func requireLocalFolder(_ folder:URL)throws {
        if isCloud(folder) { throw WorkError("Choose a local working directory. Generated targets and exports can be saved to a cloud folder.") }
    }

    static func validateName(_ name:String)throws {
        guard !name.isEmpty,!name.hasPrefix("."),!name.hasPrefix("-"),name.utf8.count<=180,
              !name.contains(where:{"/:".contains($0)}),name.rangeOfCharacter(from:.controlCharacters)==nil else{
            throw WorkError("Enter a short target name without a slash, colon, leading dot or leading dash.")
        }
    }

    static func choose(in window:NSWindow,projectFolder:URL?,projectName:String?,kind:String,summary:String,suggestedName:String?=nil,
                       generate:@escaping(URL)->Void) {
        let name=LiveTextField(string:suggestedName ?? projectFolder.map{ChartAssets.exportFolder(in:$0,project:projectName,kind:kind).lastPathComponent} ?? kind)
        name.setAccessibilityLabel("Target name")
        name.widthAnchor.constraint(greaterThanOrEqualToConstant:220).isActive=true
        func accept(_ parent:URL,create:Bool)throws {
            let title=name.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
            try validateName(title)
            if create {try FileManager.default.createDirectory(at:parent,withIntermediateDirectories:true)}
            let destination=parent.appendingPathComponent(title,isDirectory:true)
            guard !FileManager.default.fileExists(atPath:destination.path) else{throw WorkError("A folder named “"+title+"” already exists here. Choose another name.")}
            generate(destination)
        }
        func pickFolder(){
            let panel=NSOpenPanel()
            panel.title="Generate target";panel.prompt="Generate";panel.message=summary
            panel.canChooseDirectories=true;panel.canChooseFiles=false;panel.canCreateDirectories=true
            let entry=workStack([label("Target name"),name])
            entry.widthAnchor.constraint(greaterThanOrEqualToConstant:280).isActive=true
            panel.accessoryView=entry;panel.isAccessoryViewDisclosed=true
            panel.beginSheetModal(for:window){response in
                guard response == .OK,let parent=panel.url else{return}
                do{try accept(parent,create:false)}catch{
                    name.removeFromSuperview()
                    NSAlert(error:error).beginSheetModal(for:window){_ in pickFolder()}
                }
            }
        }
        guard let folder=projectFolder else{pickFolder();return}
        let prompt=NSAlert();prompt.messageText="Generate target"
        prompt.informativeText=summary+"\n\nProject folder: "+folder.path
        let confirm=prompt.addButton(withTitle:"Generate in Project")
        prompt.addButton(withTitle:"Choose Folder…");prompt.addButton(withTitle:"Cancel").keyEquivalent="\u{1b}"
        let entry=workStack([label("Target name"),name])
        let gated=formGate(entry,confirm:confirm,watching:[name]){
            do{
                let value=name.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
                try validateName(value)
                return FileManager.default.fileExists(atPath:folder.appendingPathComponent(value).path) ? "This name already exists in the project.":nil
            }
            catch{return error.localizedDescription}
        }
        prompt.fitAccessory(gated.view,relativeTo:window,preferredWidth:380)
        prompt.window.initialFirstResponder=name
        prompt.beginSheetModal(for:window){answer in
            name.changed=nil
            if answer == .alertSecondButtonReturn {name.removeFromSuperview();pickFolder();return}
            guard answer == .alertFirstButtonReturn else{return}
            do{try accept(folder,create:true)}catch{
                name.removeFromSuperview()
                NSAlert(error:error).beginSheetModal(for:window){_ in pickFolder()}
            }
        }
    }
}
