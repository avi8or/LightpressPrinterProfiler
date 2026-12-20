import AppKit
import SwiftUI

struct LibraryRegistration {
    let folder:URL,work:OpenWork
    let manifest:LinkedAsset.Stamp
    private var profiles=[(file:WorkFile,stamp:LinkedAsset.Stamp,revision:ProjectRevision)]()

    init(in folder:URL,expected:WorkRecord,build:Bool=false,journal:TaskJournal?=nil,progress:Progress?=nil)throws {
        self.folder=folder
        let recordURL=folder.appendingPathComponent("work.json")
        guard let stamp=LinkedAsset.Stamp(recordURL) else{throw WorkError("Couldn’t find the saved record for “"+expected.name+"”. Restore the complete package before retrying.\n"+recordURL.path)}
        manifest=stamp
        work=try OpenWork.package(folder,journal:journal,progress:progress)
        let record=work.record
        let matches=record.files.elementsEqual(expected.files){saved,source in
            saved.id==source.id && saved.path==source.path && (source.digest==nil || saved.digest==source.digest)
        }
        guard matches,record.project==expected.project,
              record.buildInputs==expected.buildInputs,record.a==expected.a,record.b==expected.b else{
            throw WorkError("The project or files in “"+expected.name+"” changed before registration. Check the saved package before retrying.\n"+recordURL.path)
        }
        let candidate=build ? (record.b ?? record.a):nil
        if build {
            guard let candidate,record.buildInputs[candidate.uuidString] != nil else{throw WorkError("The record for “"+record.name+"” no longer identifies the profile and its build readings. Rebuild the profile from the original readings.\n"+recordURL.path)}
        }
        guard record.project != nil,let package=UUID(uuidString:folder.deletingPathExtension().lastPathComponent) else{return}
        for file in record.files where record.listsProfile(file,candidate:candidate) {
            if progress?.isCancelled==true {throw FileOperationCancelled()}
            journal?.phase("Reading profile “"+file.name+"”")
            let url=OpenWork.member(file,folder)
            guard let stamp=LinkedAsset.Stamp(url) else {
                if build {throw WorkError("The newly built profile is missing. Check the destination and retry.\n"+url.path)}
                continue
            }
            let profile:WorkICC
            do {profile=try WorkICC(url)}
            catch {
                let detail="Couldn’t read “"+file.name+"” as an ICC profile. "+failureDetail(error,at:url)
                if build {throw WorkError(detail)}
                journal?.append(detail+"\n");continue
            }
            guard profile.purpose=="Printer output" else{
                if build {throw WorkError("“"+file.name+"” is a “"+profile.purpose+"” profile. A printer build needs an output profile. Check the saved build and try again.\n"+url.path)}
                continue
            }
            guard profile.digest==file.digest,stamp==LinkedAsset.Stamp(url) else{throw WorkError("The saved profile “"+file.name+"” changed while it was being checked.")}
            let title=record.buildInputs[file.id.uuidString]==nil ? profile.name:(file.name as NSString).deletingPathExtension
            let revision=ProjectRevision(id:UUID(),name:file.name,added:Date(),keptWork:package,occurrence:file.id,profileDescription:title,basis:record.recordedBasis(of:file))
            profiles.append((file,stamp,revision))
        }
        if build,profiles.isEmpty {throw WorkError("The saved package for “"+record.name+"” contains no ICC file matching the new build. Rebuild from the original readings.\n"+recordURL.path)}
    }

    // An ICC or its manifest may change between worker verification and registration
    func revisions()throws->[ProjectRevision] {
        guard manifest==LinkedAsset.Stamp(folder.appendingPathComponent("work.json")),
              profiles.allSatisfy({$0.stamp==LinkedAsset.Stamp(OpenWork.member($0.file,folder))}) else{
            throw WorkError("The saved files changed during registration. Check the package and try again.")
        }
        return profiles.map(\.revision)
    }
}

private final class LibraryDestination:NSPopUpButton {
    weak var nameField:NSTextField?
    @objc func updateNameField(){nameField?.isEnabled=indexOfSelectedItem==1}
}

extension WorkRecord {
    mutating func beginRevision(_ candidate:WorkFile,fitted:WorkFile) {
        checked=nil;checks=nil;proofPair=nil
        name=(candidate.name as NSString).deletingPathExtension
        buildInputs[candidate.id.uuidString]=fitted.id
    }
    func comparisonRows(required:Set<UUID>,sourceRow:(Int)->Int)->IndexSet {
        IndexSet(files.indices.filter{display in
            let id=files[sourceRow(display)].id
            return required.contains(id) || id==evidence
        })
    }
    func buildMode(for file:WorkFile,table:WorkTable)throws->String? {
        let mode=try resumeMode(for:file,table:table)
        return mode==ChartAcquisition.native ? nil:mode
    }
    mutating func refreshBuildSources(in project:ProfileProject) {
        let current=ProjectFileSource.current(in:project,records:[self])
        var sources=fileSources ?? [:]
        for file in files where file.ext=="ti3" {
            let key=file.id.uuidString
            if let source=current[key] {sources[key]=source}
            else if sources[key]?.confirmedIn==project.id {sources[key]?.print=nil;sources[key]?.confirmedIn=nil}
        }
        if !sources.isEmpty {fileSources=sources}
        let known=Set((project.printJobs ?? []).map(\.id))
        if !known.isEmpty {printJobs=(project.printJobs ?? [])+(printJobs ?? []).filter{!known.contains($0.id)}}
    }
    func requireBuildInput(_ file:WorkFile,table:WorkTable)throws {
        guard (table.sourceTableIndex ?? 0)==0 else{
            throw WorkError("ArgyllCMS builds from the first table. Save the selected readings first in a separate TI3 with the matching calibration.")
        }
        guard !table.simulated else{throw WorkError(SimulatedInstrument.refusal)}
        try requireCompletedScan(file,sha256:table.sourceDigest)
        let readings=Dictionary(files.filter{$0.ext=="ti3"}.map{($0.id,$0)},uniquingKeysWith:{first,_ in first})
        var pending=[readings[file.id] ?? file],visited=Set<UUID>()
        while let next=pending.popLast() {
            guard visited.insert(next.id).inserted else{continue}
            guard next.verificationOnly != true else{throw WorkError("These readings are marked for verification only. Reclassify the original scan in the project before building.")}
            guard !isComparisonEvidence(next) else{throw WorkError("Readings saved for a drift comparison can only be compared. Select the original scan to build a profile.")}
            try requireResumable(next)
            pending += (next.dependencies ?? []).compactMap{readings[$0]}
        }
    }
}

extension WorkInspector {
    func refreshBuildSources()throws {
        if let id=work.record.project,let projectForBuild {
            let current=try projectForBuild(id)
            guard current.id==id else{throw WorkError("Reopen this project before building.")}
            work.record.refreshBuildSources(in:current)
        }
    }
    func keepDialog(required:Set<UUID>=[],includeComparison:Bool=false,then:(()->Void)?=nil){
        guard job==nil else{return}
        let choices=projects()
        let a=NSAlert();a.messageText="Add files to library";let confirm=a.addButton(withTitle:"Add files");a.addButton(withTitle:"Cancel")
        let name=LiveTextField(string:work.record.name),dest=LibraryDestination()
        // Adding directly to the menu preserves duplicate project titles
        dest.menu?.addItem(withTitle:"Current Work",action:nil,keyEquivalent:"");dest.menu?.addItem(withTitle:"New project",action:nil,keyEquivalent:"")
        for p in choices {dest.menu?.addItem(withTitle:p.2,action:nil,keyEquivalent:"").representedObject=p.0}
        dest.selectItem(at:0)
        if let id=work.record.project {let i=dest.indexOfItem(withRepresentedObject:id);if i>1 {dest.selectItem(at:i)}}
        let projectName=FormTextField(string:work.record.projectName ?? "");projectName.placeholderString="New project name"
        if let id=work.record.project,let previous=work.record.projectName,previous != "Current Work",!choices.contains(where:{$0.0==id}){dest.selectItem(at:1)}
        dest.nameField=projectName;dest.target=dest;dest.action=#selector(LibraryDestination.updateNameField);dest.updateNameField()
        let ownership=ImportOptionsView()
        ownership.ownership=initialImportOwnership
        let grid=NSGridView(views:[[label("Name"),name],[label("Project"),dest],[label("New project"),projectName]])
        grid.column(at:0).xPlacement = .trailing
        let files=work.record.files
        let selection=WorkGrid(["Keep files"],files.map{[$0.path]},title:"Select files to keep")
        selection.table.allowsMultipleSelection=true
        let initiallySelected=includeComparison ? work.record.comparisonRows(required:required,sourceRow:selection.table.sourceRow):IndexSet(integersIn:files.indices)
        selection.table.selectRowIndexes(initiallySelected,byExtendingSelection:false)
        let adds=label("",12);adds.textColor = .secondaryLabelColor;adds.lineBreakMode = .byTruncatingTail;adds.maximumNumberOfLines=1
        adds.setAccessibilityLabel("Files that will be added")
        // Let long filenames truncate before they widen the sheet
        adds.setContentCompressionResistancePriority(.init(1),for:.horizontal)
        let form=workStack([grid,ownership,selection,adds],vertical:true)
        let viewport=selection.preferredViewport(maxRows:8)
        NSLayoutConstraint.activate([grid.widthAnchor.constraint(equalTo:form.widthAnchor),ownership.widthAnchor.constraint(equalTo:form.widthAnchor),selection.widthAnchor.constraint(equalTo:form.widthAnchor),
            adds.widthAnchor.constraint(equalTo:form.widthAnchor),selection.heightAnchor.constraint(equalToConstant:viewport.height)])
        let chosen={Set(selection.table.selectedRowIndexes.map{files[selection.table.sourceRow($0)].id}).union(required)}
        let describe={[weak self] in guard let self else{return}
            let picked=chosen(),copied=self.work.selection(picked,includeComparison:includeComparison).record.files
            let more=copied.filter{!picked.contains($0.id)},n=copied.count,plural=n==1 ? "file":"files"
            if more.isEmpty {adds.stringValue="Adds \(n) \(plural).";adds.toolTip=copied.map(\.path).joined(separator:"\n");return}
            let names=more.map{($0.path as NSString).lastPathComponent}.joined(separator:", ")
            let noChart=more.contains{$0.ext=="ti2"} && files.contains{picked.contains($0.id) && $0.ext=="ti3" && self.work.record.targets[$0.id.uuidString]==nil}
            adds.stringValue="Adds \(n) \(plural). "+(noChart ? "No chart is assigned, so all charts are included. ":"")+"\(n-more.count) selected, \(more.count) related (\(names))."
            adds.toolTip=copied.map(\.path).joined(separator:"\n")
        }
        let gated=formGate(form,confirm:confirm,watching:[name]){[weak selection] in
            if name.stringValue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {return ""}
            return required.isEmpty && selection?.table.selectedRowIndexes.isEmpty != false ? "Select a file to add.":nil
        }
        selection.selectionChanged={gated.refresh();describe()}
        describe()
        a.fitAccessory(gated.view,relativeTo:window,preferredWidth:max(360,viewport.width));a.window.initialFirstResponder=name
        a.beginSheetModal(for:window){[weak self] res in
            selection.selectionChanged=nil
            guard res == .alertFirstButtonReturn,let self else{return}
            let i=dest.indexOfSelectedItem
            func keep() {
                do {
                    let title=name.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
                    var source=self.work.selection(chosen(),includeComparison:includeComparison)
                    let newName=i==1 ? (projectName.stringValue.isEmpty ? title:projectName.stringValue):nil
                    source.record.project=i==1 ? UUID():dest.selectedItem?.representedObject as? UUID
                    if i==0 {source.record.project=try self.currentWorkID?()}
                    source.record.projectName=newName ?? choices.first{$0.0==source.record.project}?.1
                    source.record.name=title
                    let library:URL
                    if let id=source.record.project,let newName,let prepare=self.newProjectLibrary {library=try prepare(id,newName,source.record)}
                    else{library=source.record.project.flatMap{self.projectLibrary?($0,source.record)} ?? self.library}
                    try FileManager.default.createDirectory(at:library,withIntermediateDirectories:true)
                    let url=library.appendingPathComponent(UUID().uuidString+".lightpresswork")
                    self.save(to:url,source:source,newProjectName:newName,ownership:ownership.ownership,then:then)
                }catch{self.error(error,operation:"Couldn’t add files to the library")}
            }
            if i<2 {self.prepareWorkspace(keep)} else {keep()}
        }
    }
    func save(to url:URL,staging:URL?=nil,source snapshot:OpenWork?=nil,newProjectName:String?=nil,ownership:ImportOwnership = .link,didFail:((Error)->Void)?=nil,build:CandidateBuildRun?=nil,discardBuild:((Error)->Void)?=nil,then:(()->Void)?=nil){
        let source=snapshot ?? work,stage=staging ?? url.deletingLastPathComponent().appendingPathComponent(".copy-"+UUID().uuidString)
        build?.report(staging==nil ? "Copying profile, settings and measurements":"Retrying the profile copy")
        // Keep the snapshot’s new date out of the open record and drop inherited dates for plain files
        let checked=source.record.checked == nil ? nil:work.record.checked
        let progress=Progress(totalUnitCount:Int64(source.record.files.count));job=progress
        let title=build==nil ? "Adding files to library":"Saving profile files"
        let journal=build?.journal ?? TaskConsole.shared.begin(title,cancellation:progress)
        let release=build==nil ? FileOperationActivity.begin(in:window):nil
        let scratchRoot=scratch.resolvingSymlinksInPath().path+"/"
        presentFileOperation(in:window,title:title,cancellation:progress,activity:journal,followPhase:true,work:{
            let package=try PublishedCandidatePackage(staging:stage,destination:url,files:source.record.files)
            // Scratch files must survive inspector cleanup even when the user links originals
            let temporary=Set(source.urls.compactMap{id,location in
                location.resolvingSymlinksInPath().path.hasPrefix(scratchRoot) ? id:nil
            })
            try source.keep(to:url,staging:stage,progress:progress,ownership:ownership,copying:temporary,job:journal,publishing:true)
            return package
        }){result in
            self.job=nil
            switch result{
            case .success(let package):
                self.registerPackage(package,expected:source.record,run:build,journal:journal,release:release,checked:checked,newProjectName:newProjectName,didFail:didFail,discardBuild:discardBuild,then:then)
            case .failure(let error):
                if build?.isCancelled==true {try? FileManager.default.removeItem(at:stage);discardBuild?(error);return}
                let canceled=error is FileOperationCancelled || error is CancellationError
                let reason=canceled ? "":failureDetail(error,at:url)
                if let build {build.report(canceled ? "Profile copy canceled":"Profile copy incomplete. "+reason)}
                else{journal.finishFileError(error)}
                didFail?(error)
                let progressText="Processed \(progress.completedUnitCount) of \(source.record.files.count) \(source.record.files.count==1 ? "file":"files")."
                let a=failureAlert(WorkError(progressText+(canceled ? "":"\n\n"+reason)),operation:canceled ? "Copy canceled":"Copy incomplete")
                if canceled {a.alertStyle = .informational}
                a.addButton(withTitle:"Retry");a.addButton(withTitle:"Discard partial copy")
                if build != nil {CandidateBuildActivity.shared.discardPartial={self.window.endSheet(a.window,returnCode:.alertSecondButtonReturn)}}
                a.beginSheetModal(for:self.window){r in
                    defer{release?()}
                    if build != nil {CandidateBuildActivity.shared.discardPartial=nil}
                    if r == .alertFirstButtonReturn{self.save(to:url,staging:stage,source:source,newProjectName:newProjectName,ownership:ownership,didFail:didFail,build:build,discardBuild:discardBuild,then:then)}
                    else{try? FileManager.default.removeItem(at:stage);discardBuild?(error)}
                }
            }
        }
    }
    private func registerPackage(_ package:PublishedCandidatePackage,expected:WorkRecord,run:CandidateBuildRun?,journal:TaskJournal,release:(()->Void)?,checked:Date?,newProjectName:String?,didFail:((Error)->Void)?,discardBuild:((Error)->Void)?,then:(()->Void)?){
        let activity=CandidateBuildActivity.shared
        func discard(_ reason:Error){
            do{try package.discard();discardBuild?(reason)}
            catch{
                let issue=WorkError(failureDetail(error)+"\nYou can discard the build and leave its files at "+package.url.path+".")
                let alert=failureAlert(issue,operation:"Couldn’t remove the profile files")
                alert.addButton(withTitle:"Retry Removal");alert.addButton(withTitle:"Leave Package")
                alert.beginSheetModal(for:self.window){answer in
                    if answer == .alertFirstButtonReturn{discard(reason)}else{discardBuild?(error)}
                }
            }
        }
        guard run?.isCancelled != true else{discard(CancellationError());return}
        let title=run==nil ? "Checking saved files and their checksums":"Verifying the saved profile and its checksums"
        let progress=Progress(totalUnitCount:-1);progress.isCancellable=run != nil;job=progress
        presentFileOperation(in:window,title:title,cancellation:progress,activity:journal,followPhase:true,cancelTitle:"Cancel Build",work:{
            let retained=try package.withPublishedPackage{try LibraryRegistration(in:$0,expected:expected,build:run != nil,journal:journal,progress:progress)}
            try progress.beginPublication()
            journal.phase(run==nil ? "Registering saved files in the library":"Registering the profile in the library")
            return retained
        }){opened in
            self.job=nil
            guard run?.isCancelled != true else{discard(CancellationError());return}
            do{
                let registration=try opened.get(),retained=registration.work
                try package.withPublishedPackage{url in
                    if retained.record.checked != nil {self.registeringCheck=registration}
                    defer{self.registeringCheck=nil}
                    if let register=self.register {try register(registration,newProjectName)}
                    else{try self.didKeep(url,retained.record,newProjectName)}
                }
                self.work=retained;self.work.record.checked=checked;self.kept=true
                self.lastSavedCheck=retained.record.checked
                self.status.stringValue=run?.savedWarning ?? (run==nil ? "Files added to library.":"Profile saved. Open Profiles to see it.")
                if run==nil || self.didPublishProfile==nil {self.render()}
                if run==nil {journal.finish("Files added to library");release?()}
                then?()
            }catch let error as FileOperationCancelled {
                if run != nil {discard(CancellationError())}
                else{journal.finishFileError(error);release?();didFail?(error)}
            }catch{
                let detail=failureDetail(error)+"\nThe copy is at "+package.url.path+". Retry to use that copy."
                journal.phase("Registration failed. "+detail)
                let alert=failureAlert(WorkError(detail),operation:"Couldn’t register the saved files")
                alert.addButton(withTitle:"Retry");alert.addButton(withTitle:run==nil ? "Leave Package":"Discard Build")
                if run != nil {activity.discardPartial={self.window.endSheet(alert.window,returnCode:.alertSecondButtonReturn)}}
                alert.beginSheetModal(for:self.window){answer in
                    if run != nil {activity.discardPartial=nil}
                    if answer == .alertFirstButtonReturn {
                        journal.phase("Retrying registration")
                        self.registerPackage(package,expected:expected,run:run,journal:journal,release:release,checked:checked,newProjectName:newProjectName,didFail:didFail,discardBuild:discardBuild,then:then)
                    }else if run != nil {discard(error)}
                    else{
                        journal.finishFileError(error);release?()
                        didFail?(error)
                    }
                }
            }
        }
    }
    func buildDialog(_ f:WorkFile,_ table:WorkTable,using saved:PrinterBuildDraft?=nil){
        do{try refreshBuildSources();try work.record.requireBuildInput(f,table:table)}catch{self.error(error,operation:"Couldn’t use “"+f.name+"” to build a profile",at:work.urls[f.id]);return}
        guard ColumnMap.standard(table) != nil,PrinterChannels(table) != nil else{error(WorkError("Choose RGB, CMY or CMYK printer readings."));return}
        if !CandidateBuild.spectral(table) {
            do{try table.require(.standard)}catch{
                let alert=NSAlert();alert.messageText="Choose compatible build readings"
                alert.informativeText="“"+f.name+"” · "+failureDetail(error)+" Choose a D50 printer TI3 or the original spectral readings."
                alert.addButton(withTitle:"Choose Readings…");alert.addButton(withTitle:"Cancel")
                alert.beginSheetModal(for:window){[weak self] result in
                    guard result == .alertFirstButtonReturn,let self else{return}
                    self.selectFile("Build readings",importTitle:"Import printer TI3",candidates:self.readings.filter{$0.id != f.id},ext:["ti3"]){other in
                        do{guard let t=try self.tableList(other).first else{throw WorkError("The file contains no tables. Choose a complete printer TI3.")};self.buildDialog(other,t)}catch{self.error(error,operation:"Couldn’t read “"+other.name+"”",at:self.work.urls[other.id])}
                    }
                }
                return
            }
        }
        var partition:PatchPlan
        do{
            try collectChartArtifacts(for:f,table:table)
            partition=try work.patchPlan(f,table:table)
            partition.measurementMode=try work.record.buildMode(for:f,table:table)
        }
        catch{self.error(error,operation:"Couldn’t verify the chart for “"+f.name+"”",at:work.urls[f.id]);return}
        guard partition.individualCutOf<=1 else{error(WorkError("This is one cut of a larger target. Open “Build profile” in its project and choose “Build from all cuts…”."));return}
        guard partition.fitCount>0 else{error(WorkError("This chart checks a profile. To build one, choose readings from a characterization chart."));return}
        if let (_,_,m)=match(f,table),m.observed<m.total {error(WorkError("This session has readings for \(m.observed) of \(m.total) patches. Choose a complete session to build the profile."));return}
        if !kept {keepDialog(required:[f.id]){[weak self] in self?.buildDialog(f,table,using:saved)};return}
        guard let channels=PrinterChannels(table) else{error(WorkError("Choose an RGB, CMY or CMYK printer TI3."));return}
        let spectral=CandidateBuild.spectral(table)
        let naming=OutputNameContext(values:nameContext(),starting:1+work.record.files.filter(\.isProfile).count)
        let samples=(try? ColumnMap.standard(table)?.samples(table)) ?? []
        let fitting=samples.indices.filter{partition.roles[$0] == .fit}.map{samples[$0]}
        let averaging=FitAverage.grouping(fitting,precision:partition.precision)
        var defaultBasis=ProfileBasis.standard
        if spectral,saved==nil {
            do {defaultBasis=try projectBasis?.load()?.buildBasis ?? .standard}
            catch {self.error(WorkError("Check the selected illuminant and observer before building. "+failureDetail(error)),operation:"Couldn’t load the project’s spectral defaults")}
        }
        var draft=saved ?? PrinterBuildDraft(name:naming.suggestion(.profile),basis:defaultBasis)
        if draft.handling=="average",averaging.issue != nil || averaging.groups.count==fitting.count || channels != .rgb {draft.handling="keep"}
        let form=PrinterBuildForm(input:f.name,channels:channels,spectral:spectral,plan:partition,unique:averaging.groups.count,averageRestriction:averaging.issue,fwaRestriction:table.fwaRestriction(mode:partition.measurementMode),
            destination:work.record.project.flatMap{id in projects().first{$0.0==id}?.1} ?? "App library",draft:draft,cancel:{[weak self] in
            guard let self else{return}
            if self.canGoBack {self.goBack(nil)}else{self.close()}
        },build:{[weak self] draft,usage in
            guard let self else{return}
            do {
                let ref:URL?
                if draft.recipe.usesReference {
                    let url:URL
                    switch draft.recipe.source {
                    case "sRGB":url=URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/sRGB Profile.icc")
                    case "Custom ICC":
                        guard let chosen=draft.reference else{throw WorkError("Choose a mapping source ICC.")};url=chosen
                    default:
                        if let kept=self.iccs.first(where:{$0.digest==CandidateBuild.mappingReferenceDigest}){url=try self.work.url(kept)}
                        else{url=URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/AdobeRGB1998.icc")}
                    }
                    ref=url
                }else{ref=nil}
                let suffix=draft.handling=="all" ? " · all-row refit":draft.handling=="average" ? " · averaged repeats":""
                var warning:String?
                if spectral {
                    do {try self.projectBasis?.update(draft.basis)}
                    catch {warning="This build uses "+draft.basis.label+". Couldn’t save it as the project default. "+failureDetail(error)}
                }
                self.runBuild(f,ref:ref,matte:draft.medium=="Matte",name:draft.name+suffix,refitAll:draft.handling=="all",averageRepeats:draft.handling=="average",basis:draft.basis,recipe:draft.recipe,toolUsage:usage,defaultWarning:warning)
            }catch{self.error(error,operation:"Couldn’t prepare the build from “"+f.name+"”")}
        })
        buildSetup=NSHostingView(rootView:form)
        form.editor.host=buildSetup
        go("Build setup")
    }
    func runBuild(_ f:WorkFile,ref:URL?,matte:Bool,name:String,mapping:MappingExperiment?=nil,refitAll:Bool=false,averageRepeats:Bool=false,basis:ProfileBasis = .standard,recipe:PrinterBuildRecipe=PrinterBuildRecipe(),toolUsage:String?=nil,defaultWarning:String?=nil){
        let folder=scratch.appendingPathComponent(UUID().uuidString)
        do{
            let activity=CandidateBuildActivity.shared,run=try activity.begin(self)
            let alert=NSAlert();alert.messageText="Building \(name)";alert.informativeText="Checking print settings"
            let transcript=NSTextView();transcript.isEditable=false;transcript.font = .monospacedSystemFont(ofSize:11,weight:.regular)
            let scroll=NSScrollView(frame:NSRect(x:0,y:0,width:420,height:110));scroll.hasVerticalScroller=true;scroll.documentView=transcript
            transcript.isVerticallyResizable=true;transcript.textContainer?.widthTracksTextView=true;transcript.frame=scroll.bounds
            let log=WorkButton("Show Task Log"){TaskConsole.shared.show(run.journal)}
            let activityView=workStack([scroll,log],vertical:true)
            if let defaultWarning {
                let warning=NSTextField(wrappingLabelWithString:defaultWarning)
                warning.preferredMaxLayoutWidth=420;warning.isSelectable=true
                activityView.insertArrangedSubview(warning,at:0)
                warning.widthAnchor.constraint(equalToConstant:420).isActive=true
                run.onTranscript?(defaultWarning+"\n")
            }
            activityView.alignment = .trailing
            scroll.widthAnchor.constraint(equalToConstant:420).isActive=true
            scroll.heightAnchor.constraint(equalToConstant:110).isActive=true
            activityView.frame.size=activityView.fittingSize;alert.accessoryView=activityView
            run.report(alert.informativeText)
            let timer=Timer.scheduledTimer(withTimeInterval:0.25,repeats:true){_ in
                let update=run.progress
                alert.informativeText=update.phase+" · \(Int(Date().timeIntervalSince(run.started))) seconds elapsed"
                if transcript.string != update.output{transcript.string=update.output;transcript.scrollToEndOfDocument(nil)}
            }
            alert.addButton(withTitle:"Cancel Build")
            alert.beginSheetModal(for:window){answer in if answer == .alertFirstButtonReturn {run.cancel()}}
            // Project lookup can repair the planner, so resolve it before handing the value to the worker
            let snapshot=Result{try refreshBuildSources();return work},cached=parsed[f.id]
            DispatchQueue.global(qos:.userInitiated).async {
                let result=Result{()throws->CandidateBuild in
                    let source=try snapshot.get()
                    let input=try run.prepareMeasurements(in:source,file:f,cached:cached,mapping:mapping,refitAll:refitAll)
                    return try CandidateBuild(input.url,reference:ref,matte:matte,name:name,folder:folder,patches:input.plan,mapping:mapping,averageRepeats:averageRepeats,basis:basis,recipe:recipe,toolUsage:toolUsage,measurementMode:input.mode,run:run)
                }
                DispatchQueue.main.async {
                    timer.invalidate()
                    if self.window.attachedSheet===alert.window {self.window.endSheet(alert.window,returnCode:.stop)}
                    switch result{
                    case .success where run.isCancelled, .failure(is CancellationError):
                        try? FileManager.default.removeItem(at:folder)
                        activity.finish(.failure(CancellationError()))
                    case .success(let build):
                        let original=self.work
                        self.bindDigest(build.plan.readingsSHA256 ?? mapping?.expectedFitDigest,to:f.id)
                        self.installCandidate(build,from:f,reference:ref.map(self.include))
                        self.save(to:(self.work.record.project.flatMap{self.projectLibrary?($0,self.work.record)} ?? self.library).appendingPathComponent(UUID().uuidString+".lightpresswork"),build:run,discardBuild:{error in
                            if error is CancellationError || error is FileOperationCancelled {run.cancel()}
                            self.work=original;try? FileManager.default.removeItem(at:folder);self.render();activity.finish(.failure(error))
                        }){
                            try? FileManager.default.removeItem(at:folder)
                            if let publish=self.didPublishProfile,let saved=self.file(self.work.record.b ?? self.work.record.a),let url=try? self.work.url(saved){
                                run.report("Selecting the saved profile")
                                publish(url,saved.id)
                            }
                            activity.finish(.success(()))
                        }
                    case .failure(let e):activity.finish(.failure(e));self.error(e,operation:"Couldn’t build “"+name+"” from “"+f.name+"”")
                    }
                }
            }
        }catch{self.error(error,operation:"Couldn’t start the build for “"+name+"”")}
    }
    func installCandidate(_ build:CandidateBuild,from f:WorkFile,reference:WorkFile?){
        // A linked reference must match the bytes colprof used even if the original changed during fitting.
        if let reference {bindDigest(build.referenceSHA256,to:reference.id)}
        let candidate=include(build.profile),settings=include(build.settings),log=include(build.log)
        let fitted=build.usedOriginalReadings ? f:include(build.fittedReadings)
        let derived=[build.heldOut,build.controls].compactMap{$0}.map(include)
        let chart=build.plan.files.first{$0.ext=="ti2"},manifest=build.plan.files.first{$0.name=="patch-roles.csv"}
        for d in derived+(fitted.id==f.id ? []:[fitted]) {
            work.depend(d,on:[f]+build.plan.files)
            work.record.targets[d.id.uuidString]=work.record.joinedCuts?[f.id.uuidString] != nil ? "none":chart?.id.uuidString
        }
        var dependencies=[f,fitted,settings,log]+[reference].compactMap{$0}+build.plan.files+derived+build.mappingFiles.map(include)
        var unaveraged:WorkFile?
        if let a=build.average {
            let observations=include(a.contributors)
            let notes=[include(a.log),include(a.receipt)]+(a.deviceInput==a.contributors ? []:[include(a.deviceInput)])
            work.depend(observations,on:[f]+build.plan.files)
            work.depend(fitted,on:[observations]+notes);dependencies += [observations]+notes;unaveraged=observations
        }
        if let m=build.mapping {dependencies += [m.baseline]+[m.image].compactMap{$0}}
        if let light=build.light {dependencies.append(include(light))}
        work.depend(candidate,on:dependencies)
        work.record.beginRevision(candidate,fitted:fitted)
        let fit=build.mapping.flatMap{work.record.candidateFits?[$0.baseline.id.uuidString]} ?? CandidateFitRecord(source:f.id,actual:fitted.id,chartSHA256:build.plan.chartSHA256,manifestSHA256:build.plan.manifestSHA256,conditionSHA256:build.plan.conditionSHA256,precision:build.plan.precision,fitCount:build.plan.fitCount,holdoutCount:build.plan.holdoutCount,controlCount:build.plan.controlCount,chart:chart?.id,manifest:manifest?.id,unaveraged:unaveraged?.id,fittedRecipes:build.average?.count,basis:build.basis)
        if work.record.candidateFits==nil{work.record.candidateFits=[:]}
        work.record.candidateFits?[candidate.id.uuidString]=fit
        work.record.candidateFits?[candidate.id.uuidString]?.usedSpectra=build.usedSpectra
        work.record.candidateFits?[candidate.id.uuidString]?.measurementMode=build.measurementMode ?? fit.measurementMode
        if work.record.a==nil,let raw=try? Data(contentsOf:work.url(f),options:.mappedIfSafe){
            work.record.a=iccs.first{p in p.id != candidate.id && (try? profile(p).training)==raw}?.id
        }
        if work.record.a==nil{work.record.a=candidate.id;work.record.b=nil}else{work.record.b=candidate.id}
        work.record.evidence=derived.first?.id ?? f.id;work.record.evidenceTable=0;work.record.mode="Check"
    }
    /// A settled scan skips the print and measurement prompts when reopening
    func prepareScan(_ target:WorkFile,_ reading:WorkFile?=nil,settled:(job:PrintJobSnapshot?,mode:String,name:String?)?=nil,simulating:SimulatedInstrument?=nil,port:Int?=nil,device:String?=nil,begin:@escaping(ChartAcquisition)->Void){
        do {
            let hash=try OpenWork.stream(work.url(target)).digest
            let jobs=(work.record.printJobs ?? []).filter{$0.targetSHA256==hash}
            let previous=reading.flatMap{work.record.acquisition(for:$0)}
            let capabilities=InstrumentCapabilities(device:device,simulation:simulating)
            let priorMode=try reading.map{file in
                guard let table=try tableList(file).first else{throw WorkError("The saved scan has no measurements.")}
                return try work.record.resumeMode(for:file,table:table)
            }
            if let priorMode,!capabilities.conditions.contains(priorMode) {
                throw WorkError("This reader cannot select the previous \(priorMode) condition. Reconnect the original reader or start a new scan.")
            }
            let original=reading.flatMap{renamedReading?($0.id)} ?? previous?.name
            func start(_ job:PrintJobSnapshot?,_ mode:String,_ name:String?)throws {
                if let reading {try self.work.record.requireResumable(reading)}
                if let name {try TargetDestination.validateName(name)}
                var acquisition=try ChartAcquisition(target:self.work.url(target),readings:try reading.map(self.work.url),
                    mode:mode,job:job,previous:previous,folder:self.scratch.appendingPathComponent(UUID().uuidString),port:port,simulating:simulating,device:device,priorMode:priorMode)
                acquisition.name=name
                begin(acquisition)
            }
            if let settled {try start(settled.job,settled.mode,settled.name ?? original);return}
            let panel=NSAlert();panel.messageText=previous==nil ? "Start chart reading":"Resume chart reading"
            let ok=panel.addButton(withTitle:"Start");panel.addButton(withTitle:"Cancel")
            let prints=LivePopUpButton(),mode=LivePopUpButton(),name=LiveTextField(string:""),labelField=LiveTextField(string:"")
            prints.addItem(withTitle:"Measure Without a Print Record")
            for j in jobs {prints.menu?.addItem(withTitle:j.name+" · "+j.printed.formatted(date:.abbreviated,time:.shortened),action:nil,keyEquivalent:"")}
            let fallback=PrintJobSnapshot.fallbackName(in:jobs)
            prints.addItem(withTitle:"Record New Print…");labelField.placeholderString="Optional · defaults to "+fallback
            labelField.setAccessibilityLabel("Print name or mark (optional)")
            let fixed=priorMode
            mode.addItems(withTitles:fixed.map{[$0]} ?? capabilities.conditions)
            if fixed==nil {mode.selectItem(withTitle:capabilities.defaultCondition)}
            mode.setAccessibilityLabel("Measurement condition");mode.isEnabled=mode.numberOfItems>1
            let explanation=NSTextField(wrappingLabelWithString:"")
            explanation.font = .preferredFont(forTextStyle:.callout);explanation.textColor = .secondaryLabelColor
            let comparison=fixed.map{$0==ChartAcquisition.native ? "Continue only with the same instrument and filter. The original M condition is unknown.":"Continue with “"+$0+"” to match the rows already measured."}
                ?? "Changing the measurement condition can change the reading for the same patch."
            func conditionText(_ selected:String)->String {SpotSurface.explain(selected)+" "+comparison}
            if previous==nil,let id=preferredPrint(),let index=jobs.firstIndex(where:{$0.id==id}) {prints.selectItem(at:index+1)}
            if let previous {
                if let id=previous.printJobID {guard let i=jobs.firstIndex(where:{$0.id==id}) else{throw WorkError("Restore the original print record to resume.")};prints.selectItem(at:i+1)}
                prints.isEnabled=false
            }
            var suggested=""
            let count=try tableList(target).first?.rows.count
            let taken=self.existingReadingNames().union((work.record.acquisitionAttempts ?? []).compactMap(\.name))
            func update(){
                let i=prints.indexOfSelectedItem
                labelField.isEnabled=i==jobs.count+1
                var context=self.nameContext()
                if jobs.indices.contains(i-1) {context.merge(FileNameKind.context(jobs[i-1].condition)){_,value in value};context["Print"]=jobs[i-1].name}
                else if labelField.isEnabled{
                    let mark=labelField.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
                    context["Print"]=mark.isEmpty ? fallback:mark
                }
                context["Condition"]=mode.titleOfSelectedItem;context["Target"]=(target.name as NSString).deletingPathExtension;context["Patches"]=count.map(String.init);context["Instrument"]=simulating?.name ?? context["Instrument"]
                if let selected=mode.titleOfSelectedItem {
                    explanation.stringValue=conditionText(selected)
                    mode.setAccessibilityHelp(explanation.stringValue)
                }
                let naming=OutputNameContext(values:context,reserved:taken)
                self.outputNamePreview?(.reading,naming)
                let value=original ?? naming.suggestion(.reading)
                if name.stringValue.isEmpty || name.stringValue==suggested {name.stringValue=value};suggested=value
            }
            let conditionLabel=label("Measurement condition")
            let grid=NSGridView(views:[[label("Physical print"),prints],[label("Print name or mark"),labelField],
                                       [conditionLabel,mode],[NSGridCell.emptyContentView,explanation],[label("Reading name"),name]])
            let parentWidth=min(window.contentLayoutRect.width,window.screen?.visibleFrame.width ?? window.contentLayoutRect.width)
            let noteWidth=min(300,max(1,parentWidth-48-conditionLabel.fittingSize.width-grid.columnSpacing))
            explanation.widthAnchor.constraint(equalToConstant:noteWidth).isActive=true
            explanation.preferredMaxLayoutWidth=noteWidth
            // Reserve the tallest explanation to avoid clipping when measurement modes change
            let heights=mode.itemTitles.map{title in
                explanation.stringValue=conditionText(title);return explanation.intrinsicContentSize.height
            }
            if let tallest=heights.max(){explanation.heightAnchor.constraint(equalToConstant:ceil(tallest)).isActive=true}
            update()
            let gated=formGate(grid,confirm:ok,watching:[name]){do{
                try TargetDestination.validateName(name.stringValue)
                if name.stringValue != original,taken.contains(where:{$0.caseInsensitiveCompare(name.stringValue) == .orderedSame}){return "A reading already has this name. Choose another name."}
                return nil
            }catch{return failureDetail(error)}}
            func refreshChoices(){update();gated.refresh()}
            labelField.changed={_ in refreshChoices()};prints.changed=refreshChoices;mode.changed=refreshChoices
            panel.fitAccessory(gated.view,relativeTo:window,preferredWidth:470)
            panel.beginSheetModal(for:window){response in
                labelField.changed=nil;prints.changed=nil;mode.changed=nil;name.changed=nil
                self.outputNamePreview?(.reading,nil)
                guard response == .alertFirstButtonReturn,let selected=mode.titleOfSelectedItem else{return}
                do{
                    var job=jobs.indices.contains(prints.indexOfSelectedItem-1) ? jobs[prints.indexOfSelectedItem-1]:nil
                    if labelField.isEnabled {
                        let label=labelField.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
                        job=PrintJobSnapshot(id:UUID(),printed:Date(),targetSHA256:hash,name:label.isEmpty ? fallback:label,condition:self.printCondition?() ?? [:],pages:[],inspection:"",automaticName:label.isEmpty ? true:nil)
                        if let job {try self.recordPhysicalPrint?(job);self.work.record.printJobs=(self.work.record.printJobs ?? [])+[job]}
                    }
                    try start(job,selected,name.stringValue)
                }catch{self.error(error,operation:"Couldn’t start reading “"+target.name+"”")}
            }
        }catch{self.error(error,operation:"Couldn’t prepare to read “"+target.name+"”")}
    }
    /// The completion receives nil for readings when the saved attempt produced no usable TI3
    func retainScan(_ result:Result<AcquisitionAttempt,Error>,acquisition:ChartAcquisition,target:WorkFile,reading:WorkFile?,didFail:((Error)->Void)?=nil,then:@escaping(AcquisitionAttempt,WorkFile?)->Void){
        do{
            let attempt=try result.get()
            let selected=try work.retain(attempt,acquisition:acquisition,target:target,prior:reading)
            work.record.selected=selected.id;work.record.tableIndex=0;work.record.mode="File";status.stringValue=attempt.message
            save(to:(work.record.project.flatMap{projectLibrary?($0,work.record)} ?? library).appendingPathComponent(UUID().uuidString+".lightpresswork"),didFail:didFail,then:{then(attempt,attempt.usable ? selected:nil)})
        }catch{didFail?(error);self.error(error,operation:"Couldn’t keep the scan for “"+target.name+"”")}
    }
}
