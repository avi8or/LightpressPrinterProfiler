import AppKit
import UniformTypeIdentifiers

struct PaperProfileCopy {
    let profile:CatalogProfile,edit:PaperWhiteEdit,name:String

    func checkName()throws {
        try TargetDestination.validateName(name)
        guard ![profile.name,profile.url.deletingPathExtension().lastPathComponent].contains(where:{$0.localizedCaseInsensitiveCompare(name) == .orderedSame}) else{
            throw WorkError("Give the corrected profile a different name so you can tell the two copies apart.")
        }
    }

    private func writeICC(at url:URL,progress:Progress)throws->WorkICC {
        try checkName()
        if progress.isCancelled {throw FileOperationCancelled()}
        let source=try profile.verifiedICC()
        guard source.name.localizedCaseInsensitiveCompare(name) != .orderedSame else{throw WorkError("Choose a different profile name.")}
        let bytes=try source.correctingPaperWhite(edit.lab,name:name)
        try bytes.write(to:url,options:.withoutOverwriting)
        let saved=try WorkICC(url)
        guard try Data(contentsOf:url)==bytes,saved.name==name else{throw WorkError("Couldn’t verify the saved ICC. Check the destination and try again.")}
        return saved
    }

    func export(to url:URL,progress:Progress)throws {
        let fm=FileManager.default
        guard !fm.fileExists(atPath:url.path) else{throw WorkError("Choose an unused filename. Lightpress keeps existing profiles intact.")}
        let stage=url.deletingLastPathComponent().appendingPathComponent("."+UUID().uuidString+".icc")
        do {
            _=try writeICC(at:stage,progress:progress)
            try progress.beginPublication()
            try fm.moveItem(at:stage,to:url)
        }catch{try BundlePublication.discardStage(stage,after:error)}
    }

    struct Retained {
        let package:PublishedCandidatePackage,saved:LibraryRegistration
        func register(_ apply:(LibraryRegistration)throws->Void)throws {
            do {try package.withPublishedPackage{_ in try apply(saved)}}
            catch {try package.rollBackImport();throw error}
        }
    }

    func retain(in root:URL,project:UUID?,group:UUID?,progress:Progress)throws->Retained {
        let fm=FileManager.default,id=UUID().uuidString
        let stage=root.appendingPathComponent(".copy-"+id),url=root.appendingPathComponent(id+".lightpresswork")
        var file=WorkFile(id:UUID(),path:name+".icc",paperWhiteEdit:edit,paperCalibration:profile.printCalibration)
        let target=OpenWork.ownedMember(file,stage)
        do {
            try fm.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
            file.digest=try writeICC(at:target,progress:progress).digest
            var record=WorkRecord(name:name,files:[file],project:project,a:file.id)
            if let basis=profile.basis {record.profileBases=[file.id.uuidString:basis]}
            if project != nil {record.profilePlacement=ProfilePlacement(groupID:group,name:name,fileID:file.id)}
            try JSONEncoder().encode(record).write(to:stage.appendingPathComponent("work.json"))
            let verified=try OpenWork.package(stage,journal:nil,progress:progress)
            let package=try PublishedCandidatePackage(staging:stage,destination:url,verified:verified)
            try progress.beginPublication()
            try fm.moveItem(at:stage,to:url)
            do {
                let saved=try package.withPublishedPackage{try LibraryRegistration(in:$0,expected:record)}
                let registered=try saved.revisions()
                guard saved.work.record.files==record.files,project==nil || registered.count==1 else{
                    throw WorkError("Couldn’t verify the corrected profile in the library.")
                }
                return Retained(package:package,saved:saved)
            }catch{try package.rollBackImport();throw error}
        }catch{try BundlePublication.discardStage(stage,after:error)}
    }
}

enum PaperProfileDestination {
    case project(UUID,group:UUID?),newProject(String),currentWork,library,export(URL)

    struct Recovery {
        let retry:()->Void,back:()->Void
        func offer(_ error:Error,in window:NSWindow,at url:URL?=nil) {
            let alert=failureAlert(error,operation:"Couldn’t save the paper profile",at:url)
            alert.addButton(withTitle:"Try Again…")
            alert.addButton(withTitle:"Back to Paper White").keyEquivalent="\u{1b}"
            alert.beginSheetModal(for:window){response in
                if response == .alertFirstButtonReturn {retry()}else{back()}
            }
        }
    }

    static func choose(on window:NSWindow,profile:CatalogProfile,edit:PaperWhiteEdit,owner:ProfileProject?,
                       projects:[(ProfileProject,String)],active:UUID?,currentWork:ProfileProject?=nil,back:@escaping()->Void,
                       save:@escaping(PaperProfileCopy,Self,Recovery)->Void) {
        let alert=NSAlert();alert.messageText="Save Profile"
        alert.informativeText="The copy keeps the original color tables and measurements. You can install it separately from Profiles."
        let confirm=alert.addButton(withTitle:"Save")
        alert.addButton(withTitle:"Back to Paper White").keyEquivalent="\u{1b}"
        let destination=LivePopUpButton(),project=LivePopUpButton(),placement=LivePopUpButton()
        destination.addItems(withTitles:["Project","Profiles library","Save As…"])
        project.addItems(withTitles:["Current Work","New Project…"])
        for (p,title) in projects {
            let item=project.menu?.addItem(withTitle:title,action:nil,keyEquivalent:"")
            item?.representedObject=p.id
            if p.id==active,let item {project.select(item)}
        }
        project.cell?.lineBreakMode = .byTruncatingMiddle
        project.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let newProject=LiveTextField(string:""),name=LiveTextField(string:"")
        var stem=profile.name.components(separatedBy:CharacterSet(charactersIn:"/:").union(.controlCharacters)).joined(separator:"-")
        while stem.utf8.count>146 {stem.removeLast()}
        let proposal=stem+" - Paper White"
        name.stringValue=owner?.availableProfileName(proposal) ?? proposal
        name.setAccessibilityLabel("Profile name");newProject.setAccessibilityLabel("New project name")
        placement.setAccessibilityLabel("Save as");destination.setAccessibilityLabel("Destination");project.setAccessibilityLabel("Project")
        let note=NSTextField(wrappingLabelWithString:"")
        note.preferredMaxLayoutWidth=492;note.font = .preferredFont(forTextStyle:.callout)
        let grid=NSGridView(views:[[label("Profile name"),name],[label("Destination"),destination],[label("Project"),project],
                                   [label("New project"),newProject],[label("Save as"),placement]])
        grid.column(at:0).xPlacement = .trailing
        grid.rowSpacing=8;grid.columnSpacing=10
        newProject.placeholderString="Project name"
        if let owner {
            project.removeAllItems();project.addItem(withTitle:owner.title);project.isEnabled=false
            grid.row(at:1).isHidden=true
        }
        func selectedProject()->ProfileProject? {
            if let owner {return owner}
            if project.indexOfSelectedItem==0 {return currentWork}
            return projects.first{$0.0.id==project.selectedProfileID}?.0
        }
        func copy()->PaperProfileCopy {
            PaperProfileCopy(profile:profile,edit:edit,name:name.stringValue.trimmingCharacters(in:.whitespacesAndNewlines))
        }
        func projectName()->String {newProject.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)}
        func update(){
            let filing=destination.indexOfSelectedItem==0,creating=filing && project.indexOfSelectedItem==1
            grid.row(at:2).isHidden = !filing;grid.row(at:3).isHidden = !creating;grid.row(at:4).isHidden = !filing
            confirm.title=destination.indexOfSelectedItem==2 ? "Continue…":"Save"
            do {
                try copy().checkName()
                if creating {
                    guard !projectName().isEmpty else{throw WorkError("Enter a project name.")}
                    try TargetDestination.validateName(projectName())
                }
                note.textColor = .secondaryLabelColor
                note.stringValue=filing ? "Use Make Current in Profiles to change which revision Overview monitors.":"The original ICC stays in place."
                confirm.isEnabled=true
            }catch{note.stringValue=failureDetail(error);note.textColor = .systemRed;confirm.isEnabled=false}
        }
        func changeProject(){placement.offerProfileChoices(selectedProject()?.profileGroups ?? []);update()}
        let form=NSView()
        for field in [grid,note] as [NSView] {
            field.translatesAutoresizingMaskIntoConstraints=false;form.addSubview(field)
        }
        NSLayoutConstraint.activate([grid.topAnchor.constraint(equalTo:form.topAnchor),grid.leadingAnchor.constraint(equalTo:form.leadingAnchor),
            note.topAnchor.constraint(equalTo:grid.bottomAnchor,constant:8),note.leadingAnchor.constraint(equalTo:form.leadingAnchor),
            note.trailingAnchor.constraint(equalTo:form.trailingAnchor),note.bottomAnchor.constraint(lessThanOrEqualTo:form.bottomAnchor)])
        grid.column(at:1).xPlacement = .fill;grid.column(at:1).width=395
        note.heightAnchor.constraint(greaterThanOrEqualToConstant:40).isActive=true
        alert.fitAccessory(form,relativeTo:window,preferredWidth:506)
        alert.window.initialFirstResponder=name;changeProject()
        var lastExport:(profile:String,filename:String,folder:URL?)?
        func present(){
            destination.changed=update;project.changed=changeProject
            name.changed={_ in update()};newProject.changed={_ in update()}
            update()
            alert.beginSheetModal(for:window,completionHandler:respond)
        }
        func respond(_ response:NSApplication.ModalResponse){
            project.changed=nil;destination.changed=nil;name.changed=nil;newProject.changed=nil
            guard response == .alertFirstButtonReturn else{back();return}
            update();guard confirm.isEnabled else{present();return}
            let request=copy()
            let recovery=Recovery(retry:present,back:back)
            switch destination.indexOfSelectedItem {
            case 0:
                if let p=selectedProject(){save(request,.project(p.id,group:placement.selectedProfileID),recovery)}
                else if project.indexOfSelectedItem==1 {save(request,.newProject(projectName()),recovery)}
                else{save(request,.currentWork,recovery)}
            case 1:save(request,.library,recovery)
            default:
                do {
                    let icc=try profile.verifiedICC()
                    let panel=NSSavePanel();panel.nameFieldStringValue=request.name+".icc"
                    if let lastExport,lastExport.profile==request.name {
                        panel.nameFieldStringValue=lastExport.filename;panel.directoryURL=lastExport.folder
                    }
                    if let type=UTType(filenameExtension:"icc"){panel.allowedContentTypes=[type]}
                    panel.title="Save ICC Profile";panel.message="Choose a new filename. Existing profiles will be kept."
                    if let calibration=PrintCalibration.effective(profile.printCalibration,for:icc),calibration != .appliedToProfile {
                        panel.message="An ICC alone may need separate calibration. "+calibration.instruction
                    }
                    panel.beginSheetModal(for:window){result in
                        lastExport=(request.name,panel.nameFieldStringValue,panel.directoryURL)
                        guard result == .OK,let url=panel.url else{present();return}
                        save(request,.export(url),recovery)
                    }
                }catch{recovery.offer(error,in:window,at:profile.url)}
            }
        }
        present()
    }
}
