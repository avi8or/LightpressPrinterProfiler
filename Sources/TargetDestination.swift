import AppKit

enum TargetDestination {
    private static let maxNameBytes=180
    static func revisionName(_ group:TargetGroup)->String {
        let suffix="-r\(group.next)",budget=maxNameBytes-suffix.utf8.count
        var base=""
        for character in group.name {
            guard base.utf8.count+String(character).utf8.count<=budget else{break}
            base.append(character)
        }
        base=base.trimmingCharacters(in:.whitespacesAndNewlines)
        return ((try? validateName(base))==nil ? "Target":base)+suffix
    }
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
        if isCloud(folder) { throw WorkError("Choose a local folder for your work. You can still save targets and exports to a cloud folder.") }
    }

    static func validateName(_ name:String)throws {
        guard !name.isEmpty else{throw WorkError("Enter a name.")}
        if name.hasPrefix(".") {throw WorkError("Remove the dot at the start of the name.")}
        if name.hasPrefix("-") {throw WorkError("Remove the dash at the start of the name.")}
        if name.utf8.count>maxNameBytes {throw WorkError("Shorten the name to \(maxNameBytes) UTF-8 bytes or fewer.")}
        if name.contains("/") {throw WorkError("Remove the slash from the name.")}
        if name.contains(":") {throw WorkError("Remove the colon from the name.")}
        if name.rangeOfCharacter(from:.controlCharacters) != nil {throw WorkError("Remove line breaks and control characters from the name.")}
    }

    static func attachmentSummary(_ output:URL,registered:URL)->String {
        let same=registered.resolvingSymlinksInPath().standardizedFileURL.path==output.resolvingSymlinksInPath().standardizedFileURL.path
        return (same ? "Project uses the file in ":"Project copy saved in ")+registered.path
    }

    static func choose(in window:NSWindow,projectFolder:URL?,projectName:String?,kind:String,summary:String,suggestedName:String?=nil,
                       grouping:TargetGroupingChoice?=nil,editedName:String?=nil,generate:@escaping(URL)->Void) {
        let name=LiveTextField(string:suggestedName ?? projectFolder.map{ChartAssets.exportFolder(in:$0,project:projectName,kind:kind).lastPathComponent} ?? kind)
        name.setAccessibilityLabel("Target name")
        name.widthAnchor.constraint(greaterThanOrEqualToConstant:220).isActive=true
        let original=name.stringValue
        var proposed=original
        func suggest(_ group:TargetGroup?) {
            let value=group.map(revisionName) ?? original
            if name.stringValue==proposed {
                name.stringValue=value
                name.changed?(value)
            }
            proposed=value
        }
        grouping?.changed=suggest
        suggest(grouping?.destination)
        if let editedName,!editedName.isEmpty {name.stringValue=editedName}
        func accessory()->NSStackView {
            let row=workStack([label("Target name"),name])
            guard let grouping else{return row}
            grouping.removeFromSuperview()
            let form=workStack([grouping,row],vertical:true)
            form.spacing=12
            for view in [grouping,row] {view.widthAnchor.constraint(equalTo:form.widthAnchor).isActive=true}
            return form
        }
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
            panel.title="Generate target";panel.prompt="Generate"
            panel.message=summary+(projectFolder==nil ? "":"\nThe target will also appear in this project.")
            panel.canChooseDirectories=true;panel.canChooseFiles=false;panel.canCreateDirectories=true
            let entry=accessory(),container=workStack([entry],vertical:true)
            container.edgeInsets = .init(top:10,left:20,bottom:10,right:20)
            entry.widthAnchor.constraint(equalTo:container.widthAnchor,constant:-40).isActive=true
            entry.widthAnchor.constraint(greaterThanOrEqualToConstant:280).isActive=true
            panel.accessoryView=container;panel.isAccessoryViewDisclosed=true
            panel.beginSheetModal(for:window){response in
                guard response == .OK,let parent=panel.url else{return}
                do{try accept(parent,create:false)}catch{
                    name.removeFromSuperview()
                    failureAlert(error,operation:"Couldn’t use this target folder",at:parent).beginSheetModal(for:window){_ in pickFolder()}
                }
            }
        }
        guard let folder=projectFolder else{pickFolder();return}
        let prompt=NSAlert();prompt.messageText="Generate target"
        prompt.informativeText=summary+"\n\nThe target stays in this project even if you save it elsewhere.\n\n"+folder.path
        let confirm=prompt.addButton(withTitle:"Generate in Project")
        prompt.addButton(withTitle:"Choose Another Folder…");prompt.addButton(withTitle:"Cancel").keyEquivalent="\u{1b}"
        let entry=accessory()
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
                failureAlert(error,operation:"Couldn’t save the target in this project",at:folder).beginSheetModal(for:window){_ in pickFolder()}
            }
        }
    }
}
