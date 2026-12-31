import AppKit

func waitForReadingCheck(_ browser:ProfileBrowser)throws{
    let deadline=Date().addingTimeInterval(60)
    while browser.checkingReadings,Date()<deadline {RunLoop.current.run(until:Date().addingTimeInterval(0.02))}
    if browser.checkingReadings {throw WorkError("The selected profile check did not finish.")}
}

// Route proof commands through a fixture key window while the application is in the background
private weak var selectedVerificationWindow:NSWindow?
func verificationWindowIsKey(_ window:NSWindow)->Bool {selectedVerificationWindow === window}
func focusVerificationWindow(_ window:NSWindow)throws{
    guard window.canBecomeKey else{throw WorkError("The verification window cannot become key.")}
    selectedVerificationWindow=window
    window.orderFront(nil)
}
import CryptoKit
import UniformTypeIdentifiers

private func requireWork(_ condition:Bool,_ message:String)throws {
    guard condition else {throw WorkError("Verification failed · "+message)}
}
private func verifyPartialProvenance(_ inspector:WorkInspector,profile:WorkFile,partial:(WorkFile,WorkTable),full:(WorkFile,WorkTable))throws {
    let icc=try inspector.profile(profile)
    guard let bytes=icc.training,let reference=try WorkTable.read(bytes).first,reference.rows.count==full.1.rows.count,
          let map=ColumnMap.standard(partial.1),partial.1.rows.count==20 else{throw WorkError("Missing full training table or partial readings.")}
    var work=inspector.work
    func groups()throws->PatchEvidence {
        try work.patchEvidence(profile:profile,icc:icc,evidence:partial.0,table:partial.1,index:0,mapping:map)
    }
    let imported=try groups()
    try requireWork(imported.populations==Array(repeating:.unknown,count:20) && imported.recipeSeen.allSatisfy{$0==true},"a partial match with embedded printer values leaves the readings’ origin unknown")
    // Only the retained source identifies which samples were used to fit this profile
    work.record.buildInputs[profile.id.uuidString]=full.0.id
    try requireWork(try groups().populations==Array(repeating:.fit,count:20),"the retained full readings identify all 20 fitted observations")
    print("Verified unknown provenance for a partial embedded match and build fit for 20 observations linked to a retained source.")
}
private func signature(_ work:OpenWork)throws->[String:String] {
    let r=work.record
    func url(_ id:UUID?)throws->URL {guard let id,let u=work.urls[id] else{throw WorkError("Missing comparison dependency.")};return u}
    let iccs=try [WorkICC(url(r.a)),WorkICC(url(r.b))]
    let readings=try WorkTable.read(url(r.evidence))[r.evidenceTable],map=ColumnMap.standard(readings)!
    let pixels=try ProofPixels(url(r.image))
    var result:[String:String]=[:]
    for (i,p) in iccs.enumerated(){
        let c=try ProfileCheck(p,table:readings,mapping:map)
        result["\(i) ΔE00"]="\(c.rows.count) \(c.median) \(c.p95) \(c.rows.first!.index)"
        let image=try pixels.render(p,perceptual:r.perceptual,bpc:r.compensation,paper:r.paper)
        result["\(i) proof"]=SHA256.hash(data:image.dataProvider!.data! as Data).map{String(format:"%02x",$0)}.joined()
        let g=try GamutSamples(p)
        result["\(i) gamut"]=g.slice(r.lightness).map{"\($0.x),\($0.y)"}.joined(separator:" ")
    }
    return result
}

extension Explorer {
    func verifyExistingWork(){
        let args=CommandLine.arguments
        func arg(_ s:String)->URL?{guard let i=args.firstIndex(of:s),i+1<args.count else{return nil};return URL(fileURLWithPath:args[i+1])}
        guard let root=arg("--verification-directory") else{exit(2)}
        func child(_ name:String)->URL {root.appendingPathComponent(name)}
        do{
            let fm=FileManager.default,bundle=child("Comparison.lightpresswork")
            let numbers=child("Expected.json"),keep=keptRoot.appendingPathComponent("7B6F1A0E-89DE-4649-A846-97A4DBAD38F3.lightpresswork")
            if let folder=arg("--restore-project"){
                try verifyMoabRestore(folder)
                print("Verified editable Moab project round trip.");NSApp.terminate(nil);return
            }
            if let index=args.firstIndex(of:"--export-project"){
                guard index+1<args.count,let id=UUID(uuidString:args[index+1]),let parent=arg("--export-to") else{
                    throw WorkError("Project export requires --export-project <UUID> and --export-to <folder>.")
                }
                print("Exported project folder: "+(try verificationExport(id,to:parent)).path);NSApp.terminate(nil);return
            }
            if args.contains("--work-reopen"){
                let pkg=try OpenWork.package(args.contains("--portable") ? bundle:keep)
                let expected=try JSONDecoder().decode([String:String].self,from:Data(contentsOf:numbers))
                try requireWork(try signature(pkg)==expected,"reproduced numerical results and proof pixels")
                try requireWork(pkg.record.checks?.count==2 && pkg.record.checks?.last?.relationship=="Build fit","saved numerical evidence")
                try requireWork(pkg.record.checked==nil,"a kept comparison is not dated as a check saved from Readings, got \(String(describing:pkg.record.checked))")
                try requireWork(pkg.record.targets.count>0 && pkg.record.mappings.count>0 && pkg.record.buildInputs.count==1,"retained interpretation")
                let re=try inspector(pkg);re.kept=true;re.start()
                try verifyInspectorAppearance(re)
                for f in pkg.record.files {let url=try pkg.url(f);try requireWork(fm.isReadableFile(atPath:url.path),"readable "+f.path)}
                for mode in ["Check","Proof","Details"]{re.go(mode);re.window.layoutIfNeeded()}
                if args.contains("--portable"){
                    let second=keptRoot.appendingPathComponent("Imported.lightpresswork")
                    try fm.createDirectory(at:keptRoot,withIntermediateDirectories:true)
                    try pkg.keep(to:second,staging:child(".portable-stage"),progress:Progress())
                    try requireWork(try signature(OpenWork.package(second))==expected,"independent portable Library")
                }else{
                    guard let id=pkg.record.project,let chart=re.targets.first(where:{$0.name.contains("Moab")}) else{throw WorkError("Missing linked Moab chart.")}
                    try verifyProjectFiles(id,chart:chart)
                }
                print("Verified reopened work, hashes, mappings, comparison values and proof pixels.");NSApp.terminate(nil);return
            }
            let pura=child("Sources/BC-PuraSmooth"),moab=child("Sources/Moab-Lasal-Photo-Matte-230")
            let source=try OpenWork.open([pura,moab]),w=try inspector(source)
            w.window.setContentSize(.init(width:1180,height:750));w.start()
            try verifyInspectorAppearance(w)
            let data=try w.readings.map{f in (f,try w.tableList(f)[0])}
            guard let partial=data.first(where:{$0.1.rows.count==20}),let full=data.first(where:{$0.0.name.contains("PuraSmooth") && $0.0.name.contains("_raw_")}) else{throw WorkError("Missing fixture sessions.")}
            let m=try [partial,full].map{f,t->(WorkFile,WorkTable,ChartMatch) in guard let match=w.match(f,t) else{throw WorkError("No match for "+f.path)};return match}
            try requireWork(m[0].0.id==m[1].0.id && m[0].2.slots.count==20 && m[1].2.slots.count==3440,"partial and full share the chart")
            guard let unrelated=data.first(where:{$0.0.name.contains("Moab")}) else{throw WorkError("Missing second chart readings.")}
            let projectBuild=try verifyTargetFirst(target:source.url(m[0].0),partial:source.url(partial.0),full:source.url(full.0),unrelated:source.url(unrelated.0))
            try requireWork(source.record.files.contains{$0.name=="BC_DecorMatte_PRO6600_R1_01.tif"},"page occurrences")
            w.work.record.targets[partial.0.id.uuidString]=m[0].0.id.uuidString;w.choose(partial.0)
            try captureWork(w,child("Reading session.png"))
            let tableView=descendants(w.body,WorkGrid.self).first!.table
            tableView.selectRowIndexes(IndexSet(integer:0),byExtendingSelection:false)
            let arrow=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:w.window.windowNumber,context:nil,characters:"\u{f701}",charactersIgnoringModifiers:"\u{f701}",isARepeat:false,keyCode:125)!
            tableView.keyDown(with:arrow)
            try requireWork(tableView.selectedRow==1,"keyboard patch navigation")
            // Chart slots use source rows even when the table sorts by printed location
            guard let slot=m[0].2.slots[tableView.selectedSourceRow],let map=descendants(w.body,ChartCoverage.self).first else{throw WorkError("Missing chart slot for the selected reading.")}
            try requireWork(map.selected==slot && map.locations[slot]=="A2","selected chart location after moving from A1 to A2")
            try requireWork(tableView.accessibilityLabel()=="Patch and data table","accessible table")
            let gradient=source.record.files.first{$0.name.contains("gradients.csv")}!
            w.choose(gradient);let gt=try w.tableList(gradient)[0]
            try requireWork(gt.fields==["ramp","position","source_R","source_G","source_B","device_R","device_G","device_B","mapped_L","mapped_a","mapped_b"],"unaltered gradient columns")
            w.work.record.mappings[gradient.id.uuidString+"/0"]=ColumnMap(device:[5,6,7],measured:[8,9,10],xyz:false,maximum:1)
            let lab=TableColorSpace.lab(.d50).color([54.29,80.81,69.89])?.usingColorSpace(.sRGB)
            try requireWork((lab?.redComponent ?? 0)>0.99 && (lab?.greenComponent ?? 1)<0.03 && (lab?.blueComponent ?? 1)<0.03,"D50 Lab red rendered as red")
            let csv=WorkTable(kind:"Delimited",fields:["b","l","g","a","r","bb"],rows:[["0","50","0","0","128","0"]])
            let mapped=SwatchColumn.imported(csv,mapping:ColumnMap(device:[4,2,0],measured:[1,3,5],xyz:false,maximum:255))
            let rgb=mapped.first?.color(in:csv.rows[0],at:0)?.usingColorSpace(.sRGB)
            try requireWork(mapped.map(\.column)==[4,1] && abs((rgb?.redComponent ?? 0)-128.0/255)<0.001 && mapped[0].color(in:["bad"],at:0)==nil,"mapped CSV channels, units and missing values")
            try requireWork((try WorkTable.read(w.work.url(w.work.record.files.first{$0.ext=="ti1"}!))).count>1,"additional CGATS tables")
            let broken=child("malformed.ti3");try "CTI3\nBEGIN_DATA\n1\n".write(to:broken,atomically:true,encoding:.utf8)
            let bad=w.include(broken);w.choose(bad);try requireWork((try? w.tableList(bad))==nil,"isolated malformed sibling")
            guard let ref=w.iccs.first(where:{$0.name=="AdobeRGB1998.icc"}),let a=w.iccs.first(where:{$0.name.contains("PuraSmooth")}),let mb=w.iccs.first(where:{$0.name.contains("Moab")}) else{throw WorkError("Missing ICC fixtures.")}
            try requireWork(try w.profile(ref).purpose != w.profile(a).purpose,"reference vs output")
            try verifyWorkRoutes(w.work.url(a),w.work.url(mb))
            try verifyProofWorkflow(printer:w.work.url(a),in:root)
            try verifyCompareStage(printer:w.work.url(a))
            try verifyForwardAgreement(readings:w.work.url(partial.0),profile:w.work.url(a),in:root)
            try verifyPartialProvenance(w,profile:a,partial:partial,full:full)
            w.choose(a);w.work.record.b=mb.id
            w.work.record.evidence=full.0.id;w.work.record.evidenceTable=0
            let checker=w.go("Check");window.layoutIfNeeded()
            try waitForReadingCheck(profileBrowser)
            try requireWork(checker !== w && checker.work.record.evidence==full.0.id && profileBrowser.view.window===window && window.title=="Profiles" && profileBrowser.readingsShown?.check?.rows.count==full.1.rows.count && w.work.record.mode=="File","checking against readings hands the record to the Profiles page's Readings view and leaves the inspection on its file · \(window.title), \(String(describing:profileBrowser.readingsShown?.check?.rows.count)) rows, mode \(w.work.record.mode)")
            try requireWork(try checker.checkPackage().record.checked != nil,"Save Check to Library dates the check it keeps")
            let readingHeadlines=profileBrowser.readingsShown?.check?.lines.joined().filter(\.headline).map(\.text) ?? []
            try requireWork(!readingHeadlines.isEmpty,"the Readings view shows headline figures for the checked profiles")
            for headline in readingHeadlines {try requireWork(headline.contains(" · D50 · 2° · "),"each Readings headline names the profile's light and observer, expected “ · D50 · 2° · ” in “\(headline)”")}
            let readingSource=profileBrowser.readingsShown?.check?.source ?? ""
            try requireWork(!readingSource.contains("D50"),"the Readings source line leaves the light and observer to each figure, found “\(readingSource)”")
            try w.setProofImage(try w.referenceProofURL())
            let proofPage=try ProofPageFixture(w)
            try captureWindow(proofPage.window,to:child("Soft proof.png"))
            try verifyProofPanning(proofPage)
            try verifyProofLayouts(proofPage,output:root)
            proofPage.close()
            guard let img=w.file(w.work.record.image) else{throw WorkError("Tagged reference missing.")}
            let pixels=try ProofPixels(w.work.url(img))
            try verifyV4Proof(arg("--v4"),pixels:pixels,in:child("V4 proof"))
            if let gray=arg("--gray-proof") {
                let p=try WorkICC(gray)
                try requireWork(p.version.hasPrefix("4.") && p.purpose=="Printer output" && p.space=="GRAY","v4 gray printer output")
                try requireWork(try GamutSamples(p).ramp.count==33,"v4 gray ramp")
                _=try pixels.render(p,perceptual:true,bpc:false,paper:false)
                try verifyProofRecovery(in:child("Gray proof recovery"),gray:gray)
            }
            try requireWork(abs(workDE00(Lab(l:50,a:2.6772,b:-79.7751),Lab(l:50,a:0,b:-82.7485))-2.0425)<0.0001,"CIEDE2000 reference")
            try fm.createDirectory(at:keptRoot,withIntermediateDirectories:true)
            let original=keptRoot.appendingPathComponent("Sources.lightpresswork"),stage=child(".stage")
            let cancel=Progress(totalUnitCount:Int64(w.work.record.files.count))
            let observer=cancel.observe(\.completedUnitCount,options:.new){p,_ in if p.completedUnitCount>=3{p.cancel()}}
            do{try w.work.keep(to:original,staging:stage,progress:cancel)}catch{try requireWork(!fm.fileExists(atPath:original.path),"cancelled publication");try requireWork(error.localizedDescription.hasPrefix("Copy canceled"),"a cancelled copy says \"Copy canceled\": \(error.localizedDescription)")}
            observer.invalidate()
            try requireWork(cancel.isCancelled && cancel.completedUnitCount==3 && fm.fileExists(atPath:stage.appendingPathComponent("receipt.json").path),"bounded cancellation receipt")
            try w.work.keep(to:original,staging:stage,progress:Progress())
            w.work=try OpenWork.package(original);w.kept=true
            let hashes=Dictionary(uniqueKeysWithValues:w.work.record.files.map{($0.id,$0.digest)})
            for f in source.record.files{
                try requireWork(try OpenWork.stream(source.url(f)).digest==hashes[f.id], "original occurrence hash "+f.path)
            }
            let selected=w.work
            DispatchQueue.global(qos:.userInitiated).async {
                do{
                    let mixed=try verifyMixedPatchBuild(at:root,readings:projectBuild.input,reference:selected.url(ref))
                    try verifyRefinedAndImageCandidates(baseline:mixed,reference:selected.url(ref),in:root)
                    let build=try CandidateBuild(projectBuild.input,reference:selected.url(ref),matte:true,name:"PuraSmooth verification candidate",folder:child("Candidate build"))
                    try verifyMappingBuild(build,in:child("Mapping verification"))
                    let verifyBuiltProject:@MainActor ()->Void={
                        do {
                            let builder=projectBuild.inspector,input=builder.readings[0]
                            builder.installCandidate(build,from:input,reference:builder.include(try selected.url(ref)))
                            let destination=self.keptRoot.appendingPathComponent(UUID().uuidString+".lightpresswork")
                            try builder.work.keep(to:destination,staging:child(".chart-build"),progress:Progress())
                            try builder.didKeep(destination,builder.work.record,nil)
                            let builtProject=self.directory(builder.work.record.project!).appendingPathComponent("project.json")
                            let newest=try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:builtProject)).revisions.last
                            try requireWork(newest?.basis == .standard,"the newest revision of a build under the standard basis should record D50 · 2°, found \(newest?.basis?.label ?? "none")")
                            try self.verifyChartRevision(builder.work.record.project!)
                            try self.verifyRefineStage(builder.work.record.project!)
                            w.installCandidate(build,from:full.0,reference:ref)
                            w.work.record.lightness=42;w.work.record.compensation=true;w.work.record.perceptual=true
                            w.go("Check");w.go("Proof");w.window.layoutIfNeeded()
                            let expected=try signature(w.work)
                            try JSONEncoder().encode(expected).write(to:numbers)
                            w.work.record.project=UUID();w.work.record.projectName="Verification project"
                            try w.work.keep(to:keep,staging:child(".keep"),progress:Progress())
                            try w.didKeep(keep,w.work.record,"Verification project")
                            guard let moabChart=w.targets.first(where:{$0.name.contains("Moab")}) else{throw WorkError("Missing Moab chart.")}
                            try self.verifyDesignStages(target:w.work.url(moabChart),pages:3,projectID:w.work.record.project)
                            let projectJSON=self.directory(w.work.record.project!).appendingPathComponent("project.json")
                            let p=try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:projectJSON))
                            let package=try OpenWork.package(keep)
                            try requireWork(p.created != nil,"a project made by keeping work should have a start date")
                            guard p.revisions.count==1,let candidate=p.revisions.first?.occurrence,
                                  package.record.buildInputs.count==1,package.record.buildInputs[candidate.uuidString] != nil else{
                                throw WorkError("Only the fitted candidate should become a profile revision.")
                            }
                            for original in [a,mb] {
                                guard let file=package.record.files.first(where:{$0.id==original.id}),
                                      try OpenWork.stream(package.url(file)).digest==hashes[original.id] else{
                                    throw WorkError("Missing original comparison profile "+original.name)
                                }
                            }
                            try w.work.keep(to:bundle,staging:child(".export"),progress:Progress())
                            print("Verified imported sessions, original profiles, proof, check, retained candidate build and portable export.");NSApp.terminate(nil)
                        }catch{fputs(error.localizedDescription+"\n",stderr);exit(1)}
                    }
                    // Enter through the run loop so the checks can wait for callbacks on the main queue
                    RunLoop.main.perform {MainActor.assumeIsolated(verifyBuiltProject)}
                }catch{fputs(error.localizedDescription+"\n",stderr);exit(1)}
            }
        }catch{fputs(error.localizedDescription+"\n",stderr);exit(1)}
    }
}


func verifyValidationGamutRotation(_ plot:LabView) {
    let window=plot.window!
    window.layoutIfNeeded()
    let pivot=Lab(l:50,a:0,b:0),outsideAxis=Lab(l:56,a:42,b:-17)
    let surface=Set(demoSurface.flatMap(\.vertices))
    let center=NSPoint(x:plot.bounds.midX,y:plot.bounds.midY)
    func event(_ type:NSEvent.EventType,_ step:Int)->NSEvent {
        let t=CGFloat(step)/48
        let point=NSPoint(x:plot.bounds.width*(0.1+0.8*t),y:center.y+sin(t*2 * .pi)*plot.bounds.height/5)
        return NSEvent.mouseEvent(with:type,location:plot.convert(point,to:nil),modifierFlags:[],timestamp:0,
                                  windowNumber:window.windowNumber,context:nil,eventNumber:step,clickCount:1,pressure:1)!
    }
    for zoomed in [false,true] {
        plot.fitView()
        if zoomed {
            plot.zoomBy(4,around:center)
            plot.pan(dx:38,dy:16)
        }
        let anchor=plot.coordinates(pivot).point,zoom=plot.zoom
        let initial=plot.coordinates(outsideAxis).point
        var moved=false
        plot.mouseDown(with:event(.leftMouseDown,0))
        for step in 1...48 {
            plot.mouseDragged(with:event(.leftMouseDragged,step))
            let position=plot.coordinates(outsideAxis).point
            moved = moved || hypot(position.x-initial.x,position.y-initial.y)>1
            precondition(plot.coordinates(pivot).point==anchor && plot.zoom==zoom,"Validate rotation displaced the camera")
            if !zoomed {
                precondition(surface.allSatisfy{plot.bounds.contains(plot.coordinates($0).point)},"Fit clipped the rotating gamut")
            }
        }
        plot.mouseUp(with:event(.leftMouseUp,48))
        plot.pan(dx:0,dy:0)
        precondition(moved && plot.coordinates(pivot).point==anchor && plot.zoom==zoom,"The camera jumped after rotation")
    }
    plot.fitView()
    plot.zoomBy(1.25,around:center)
    plot.scrollToVisible(plot.bounds)
    window.layoutIfNeeded()
    let origin=plot.coordinates(pivot).point,angle=plot.coordinates(outsideAxis).depth,scale=plot.zoom
    plot.rightMouseDown(with:event(.rightMouseDown,22))
    plot.rightMouseDragged(with:event(.rightMouseDragged,23))
    plot.rightMouseUp(with:event(.rightMouseUp,23))
    let dragged=plot.coordinates(pivot).point
    precondition(dragged.x != origin.x && dragged.y != origin.y)
    let wheel=event(.mouseMoved,24).cgEvent!.copy()!
    wheel.type = .scrollWheel
    wheel.setIntegerValueField(.scrollWheelEventIsContinuous,value:1)
    wheel.setIntegerValueField(.scrollWheelEventPointDeltaAxis2,value:-3)
    wheel.setIntegerValueField(.scrollWheelEventPointDeltaAxis1,value:3)
    window.sendEvent(NSEvent(cgEvent:wheel)!)
    let scrolled=plot.coordinates(pivot).point
    precondition(scrolled.x<dragged.x && scrolled.y>dragged.y && plot.zoom==scale && plot.coordinates(outsideAxis).depth==angle,"Trackpad pan on Validate")
    plot.fitView()
    print("Verified two-axis trackpad and right-drag pan at 125% of Fit on Validate.")
    print("Verified a fixed Validate gamut pivot during native drags at Fit and after zoom and pan.")
}

func descendants<T:NSView>(_ v:NSView,_ type:T.Type)->[T] {
    (v as? T).map{[$0]} ?? v.subviews.flatMap{descendants($0,type)}
}

func verifyCenteredTableLabels(_ table:NSTableView,row:Int,columns:[String])throws {
    table.window?.layoutIfNeeded()
    for key in columns {
        let index=table.column(withIdentifier:.init(key))
        guard index>=0,let cell=table.view(atColumn:index,row:row,makeIfNecessary:true)
        else{throw WorkError("Missing table cell \(key) in row \(row+1).")}
        cell.layoutSubtreeIfNeeded()
        let labels=descendants(cell,NSTextField.self)
        // AppKit draws a single line at the top of a field stretched to the whole row.
        let box=labels.reduce(NSRect.null){$0.union($1.convert($1.bounds,to:table))}
        guard !box.isNull,abs(box.midY-table.rect(ofRow:row).midY)<=1,
              labels.allSatisfy({$0.bounds.height<=$0.intrinsicContentSize.height+1})
        else{throw WorkError("Text in \(table.tableColumns[index].title) must be centered in row \(row+1).")}
    }
}

struct MeasuredProofViewport {
    let width:CGFloat,center:NSPoint
    init(_ canvas:ProofImageView) {
        let clip=canvas.enclosingScrollView!.contentView.bounds,size=canvas.frame.size
        width=size.width
        center=NSPoint(x:clip.midX/size.width,y:clip.midY/size.height)
    }
    func matches(_ other:Self)->Bool {
        abs(width-other.width)<2 && abs(center.x-other.center.x)<0.004 && abs(center.y-other.center.y)<0.004
    }
}

private func dragProof(_ image:ProofImageView,dx:CGFloat,dy:CGFloat)throws {
    let area=image.visibleImageRect
    guard let window=image.window,let content=window.contentView,let host=content.superview,!area.isEmpty else{throw WorkError("Missing visible proof canvas for panning.")}
    let start=image.convert(NSPoint(x:area.midX,y:area.midY),to:nil),end=NSPoint(x:start.x+dx,y:start.y+dy)
    let hit=content.hitTest(host.convert(start,from:nil))
    try requireWork(hit===image,"the visible proof receives the pan gesture at \(area), hit \(String(describing:hit))")
    func event(_ type:NSEvent.EventType,_ point:NSPoint)->NSEvent {
        NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
    }
    image.mouseDown(with:event(.leftMouseDown,start))
    image.mouseDragged(with:event(.leftMouseDragged,end))
    image.mouseUp(with:event(.leftMouseUp,end))
    window.layoutIfNeeded()
}

private func verifyIndependentProofWheel(_ a:ProofImageView,_ b:ProofImageView)throws {
    guard let window=b.window,let content=window.contentView,let host=content.superview,
          let stage=b.enclosingScrollView?.superview as? ProofStage,stage.paired,!stage.swapped,!stage.framing.linked,
          let left=a.enclosingScrollView?.contentView,let right=b.enclosingScrollView?.contentView else{throw WorkError("Missing visible proof scroll views.")}
    window.layoutIfNeeded()
    let settleDeadline=Date(timeIntervalSinceNow:1)
    var bounds=[left.bounds,right.bounds],stableSince=Date()
    repeat {
        RunLoop.main.run(until:Date(timeIntervalSinceNow:0.015));window.layoutIfNeeded()
        let current=[left.bounds,right.bounds]
        if current != bounds{bounds=current;stableSince=Date()}
    }while Date().timeIntervalSince(stableSince)<0.06 && Date()<settleDeadline
    try requireWork(Date().timeIntervalSince(stableSince)>=0.06,"proof viewports settle before the wheel · \(bounds)")
    // Retiling restores fractional origins. Start on backing pixels so snapping cannot look like a pan.
    let framing=stage.framing,scale=window.backingScaleFactor
    for clip in [left,right] {
        let p=clip.bounds.origin
        clip.setBoundsOrigin(NSPoint(x:(p.x*scale).rounded()/scale,y:(p.y*scale).rounded()/scale))
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
    }
    let beforeA=left.bounds,beforeB=right.bounds,point=right.convert(NSPoint(x:beforeB.midX,y:beforeB.midY),to:nil)
    // A bare Quartz wheel uses the desktop pointer and lacks the target window
    guard let wheel=NSEvent.mouseEvent(with:.mouseMoved,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:0,pressure:0)?.cgEvent?.copy() else{throw WorkError("Cannot create the window-local proof wheel.")}
    wheel.type = .scrollWheel
    wheel.setIntegerValueField(.scrollWheelEventIsContinuous,value:1)
    wheel.setIntegerValueField(.scrollWheelEventPointDeltaAxis2,value:-36)
    guard let event=NSEvent(cgEvent:wheel),event.window === window,event.scrollingDeltaX == -36,event.scrollingDeltaY==0,
          content.hitTest(host.convert(event.locationInWindow,from:nil)) === b else{
        let made=NSEvent(cgEvent:wheel)
        throw WorkError("The native wheel does not target proof B · same window \(made?.window === window), delta \(String(describing:made?.scrollingDeltaX)), hit \(String(describing:made.flatMap{content.hitTest(host.convert($0.locationInWindow,from:nil))})), B clip \(beforeB) in window \(right.convert(beforeB,to:nil)), window \(window.frame)")
    }
    let target=beforeB.offsetBy(dx:-event.scrollingDeltaX,dy:0)
    window.sendEvent(event)
    let deadline=ProcessInfo.processInfo.systemUptime+1
    while right.bounds != target && ProcessInfo.processInfo.systemUptime<deadline {
        RunLoop.main.run(until:Date(timeIntervalSinceNow:0.01))
    }
    let after=stage.framing
    try requireWork(left.bounds==beforeA && right.bounds==target && !after.linked && after.lastB &&
                    after.a==framing.a && after.b.zoom==framing.b.zoom && after.b.centerX>framing.b.centerX,
                    "independent wheel scrolling on B leaves A stationary · A \(beforeA) → \(left.bounds), B \(beforeB) → \(right.bounds)")
}

final class ProofPageFixture {
    let browser=ProfileBrowser(),window:NSWindow,settings=ContextInspector()
    init(_ keeper:WorkInspector,size:NSSize=NSSize(width:1180,height:750))throws {
        window=NSWindow(contentRect:NSRect(origin:.zero,size:size),styleMask:[.titled,.resizable,.closable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        browser.proofWindowIsKey=verificationWindowIsKey
        let host=NSViewController();host.view=browser.view;window.contentViewController=host;window.setContentSize(size)
        _=settings.view
        settings.populate={[weak self] pane,files in self?.browser.inspect(pane,files:files)}
        let record=keeper.work.record
        var listed=[CatalogProfile]()
        for id in record.proofPair.map({[$0.a.file,$0.b.file]}) ?? [record.a,record.b].compactMap({$0}) {
            guard !listed.contains(where:{$0.occurrence==id}),let file=keeper.file(id) else{continue}
            let url=try keeper.work.url(file).standardizedFileURL
            guard var entry=ProfileCatalog.entry(url,source:record.project==nil ? .imported:.project,origin:"Check",
                    basis:record.recordedBasis(of:file),occurrence:id) else{throw WorkError("Cannot open the proof fixture’s printer ICC.")}
            entry.projectID=record.project
            listed.append(entry)
        }
        browser.show(listed,folders:[])
        browser.proofSession={_ in keeper}
        browser.selectionChanged={[weak self] in self?.settings.refresh()}
        if record.proofPair != nil {try browser.proof(keeper)}
        else if !browser.inspect(listed,view:.proof){throw WorkError("The proof fixture’s profiles were not selected.")}
        try focusVerificationWindow(window);window.layoutIfNeeded()
    }
    /// Requery after settings, layout or order changes because the proof can replace its image views
    var images:[ProofImageView] {descendants(browser.view,ProofImageView.self)}
    func control<T:NSView>(_ type:T.Type,_ name:String)throws->T {
        window.layoutIfNeeded()
        if let found=(descendants(browser.view,type)+descendants(settings.view,type)).first(where:{$0.accessibilityLabel()==name}) {return found}
        let controls=descendants(browser.view,NSControl.self).filter{!$0.isHiddenOrHasHiddenAncestor}.compactMap{$0.accessibilityLabel()}
        throw WorkError("The proof has no control named "+name+". Available: "+controls.joined(separator:", "))
    }
    func menuItem(_ name:String,_ title:String)throws->NSMenuItem {
        let picker=try control(NSPopUpButton.self,name)
        guard let item=picker.menu?.items.dropFirst(picker.pullsDown ? 1:0).first(where:{$0.title==title}) else{throw WorkError(name+" has no item named "+title)}
        return item
    }
    private func activate(_ item:NSMenuItem)throws {
        guard let menu=item.menu,item.isEnabled else{throw WorkError("Unavailable menu command "+item.title)}
        menu.performActionForItem(at:menu.index(of:item));window.layoutIfNeeded()
    }
    func zoom(_ letter:String?,by factor:Double)throws {
        if let letter {try control(NSButton.self,"Focus proof "+letter).performClick(nil)}
        try activate(menuItem("Proof zoom",factor>1 ? "Zoom In":"Zoom Out"))
    }
    func choose(_ layout:ProofLayout)throws {
        try activate(menuItem("Proof layout",layout.title))
    }
    func press(_ title:String)throws {
        if let button=descendants(browser.view,NSButton.self).first(where:{$0.title==title}){button.performClick(nil);window.layoutIfNeeded();return}
        try activate(menuItem("Proof layout",title))
    }
    /// One profile fills both panes, so different intents tell A from B
    func distinguishPanes()throws {
        let intent=try control(ProofIntentChoice.self,"Rendering intent for A")
        intent.selectedSegment=0;_=intent.sendAction(intent.action,to:intent.target);window.layoutIfNeeded()
    }
    func lock()throws->NSMenuItem {try menuItem("Proof layout","Lock zoom and pan together")}
    func measured()throws->[MeasuredProofViewport] {
        let shown=images
        guard shown.count==2 else{throw WorkError("The proof does not show two pictures.")}
        return shown.map(MeasuredProofViewport.init)
    }
    func subjects()->[String] {images.map{String(($0.accessibilityLabel() ?? "").dropFirst(1))}}
    func close(){window.close()}
}

func verifyProofNavigation(_ owner:WorkInspector,output:URL)throws {
    let original=owner.work.record
    defer{owner.work.record=original}
    let legacy=Data(#"{"layout":0,"swapped":false,"layerVisible":true,"opacity":0.5,"split":0.5}"#.utf8)
    owner.work.record.proofPair?.presentation=try JSONDecoder().decode(ProofPresentation.self,from:legacy)
    let page=try ProofPageFixture(owner);defer{page.close()}
    func toggleLock()throws {try page.press("Lock zoom and pan together")}
    try requireWork(try page.lock().state == .on,"a proof saved without navigation settings opens with zoom and pan locked together")

    let initial=try page.measured()
    for _ in 0..<3{try page.zoom("A",by:1.25)}
    let magnified=try page.measured()
    try requireWork(magnified[0].width>initial[0].width*1.8 && magnified[0].matches(magnified[1]),"locked zoom magnifies both displayed images")
    try page.zoom("B",by:0.8);let reduced=try page.measured()
    try requireWork(reduced[0].width<magnified[0].width && reduced[0].matches(reduced[1]),"locked zoom out reduces both images")
    try page.zoom("A",by:1.25)
    try dragProof(page.images[0],dx:-28,dy:14);let leftPan=try page.measured()
    try requireWork(!leftPan[0].matches(magnified[0]) && leftPan[0].matches(leftPan[1]),"panning A moves B to the same source position")
    try dragProof(page.images[1],dx:20,dy:-8);let rightPan=try page.measured()
    try requireWork(!rightPan[1].matches(leftPan[1]) && rightPan[0].matches(rightPan[1]),"panning B moves A to the same source position")

    try toggleLock();try page.zoom("A",by:0.8)
    let aZoom=try page.measured()
    try requireWork(aZoom[0].width<rightPan[0].width && aZoom[1].matches(rightPan[1]),"unlocked, zooming out changes only A")
    for _ in 0..<2{try page.zoom("B",by:1.25)}
    let bZoom=try page.measured()
    try requireWork(bZoom[0].matches(aZoom[0]) && bZoom[1].width>aZoom[1].width,"unlocked, zooming in changes only B")
    try dragProof(page.images[0],dx:42,dy:14);let aPan=try page.measured()
    try requireWork(!aPan[0].matches(bZoom[0]) && aPan[1].matches(bZoom[1]),"unlocked, dragging A leaves B stationary")
    try verifyIndependentProofWheel(page.images[0],page.images[1])
    try page.distinguishPanes()
    try dragProof(page.images[1],dx:-54,dy:-35)
    let separate=try page.measured(),named=page.subjects()
    try requireWork(named[0] != named[1],"the swap needs two differently named proofs · \(named)")
    try captureWindow(page.window,to:output.appendingPathComponent("Independent proof navigation.png"))
    try page.press("Swap A and B")
    var placed=try page.measured()
    try requireWork(placed[0].matches(separate[1]) && placed[1].matches(separate[0]) && page.subjects()==[named[1],named[0]],"each proof keeps its own magnification and position after swapping · \(page.subjects()) from \(named)")

    let keeper=try page.browser.keeper()
    let package=owner.scratch.appendingPathComponent("Proof navigation.lightpresswork")
    try keeper.work.selection([],includeComparison:true).keep(to:package,staging:owner.scratch.appendingPathComponent(".navigation-copy"),progress:Progress())
    let reopened=try WorkInspector(work:OpenWork.package(package),library:owner.library,projects:{[]},didKeep:{_,_,_ in})
    defer{reopened.window.close()}
    let again=try ProofPageFixture(reopened);defer{again.close()}
    let retained=try again.measured()
    try requireWork(try again.lock().state == .off && retained[0].matches(placed[0]) && retained[1].matches(placed[1]) && again.subjects()==page.subjects(),"reopening a kept proof restores its panes' own views and their order")
    again.window.orderOut(nil);page.window.makeKeyAndOrderFront(nil)

    try page.choose(.split);let composite=try page.measured()[0]
    try requireWork(composite.matches(separate[1]) && page.images[0].overlayImage != nil && page.images[1].isHiddenOrHasHiddenAncestor,"Split aligns both renderings at the last-used framing")
    try page.choose(.overlay)
    try requireWork(try page.measured()[0].matches(composite) && page.images[0].overlayImage != nil,"Overlay and Split register both images at the same position")
    try dragProof(page.images[0],dx:18,dy:7)
    try page.choose(.pair);placed=try page.measured()
    try requireWork(placed[0].matches(separate[1]) && placed[1].matches(separate[0]),"returning from the composite restores both independent frames")
    try dragProof(page.images[0],dx:20,dy:-12);let first=try page.measured()[0]
    try toggleLock();let fromFirst=try page.measured()
    try requireWork(fromFirst.allSatisfy{$0.matches(first)},"relocking adopts the pane last moved")
    try toggleLock();try page.zoom("A",by:0.8);try dragProof(page.images[1],dx:-34,dy:11)
    let second=try page.measured()[1]
    try toggleLock()
    try requireWork(!second.matches(first) && page.measured().allSatisfy{$0.matches(second)},"relocking adopts the other pane when it was the last moved")

    page.window.setContentSize(NSSize(width:760,height:560));page.window.layoutIfNeeded()
    for name in ["Profile for A","Profile for B","Focus proof A","Focus proof B","Proof zoom","Proof layout"] {
        let found=descendants(page.browser.view,NSControl.self).first{$0.accessibilityLabel()==name}
        try requireWork(found != nil && found?.isHiddenOrHasHiddenAncestor==false && found?.enclosingScrollView==nil,name+" stays on the proof, outside any scrolling area")
    }
    let bounds=page.browser.view.bounds
    for pane in descendants(page.browser.view,LinkedProofScroll.self) where !pane.isHiddenOrHasHiddenAncestor {
        try requireWork(pane.frame.height>=200 && bounds.insetBy(dx:-1,dy:-1).contains(pane.convert(pane.bounds,to:page.browser.view)),"each proof pane fits within a compact window · \(pane.convert(pane.bounds,to:page.browser.view)) in \(bounds)")
    }
    try verifyOrdinaryProofNavigation(owner,output:output)
    print("Verified linked and independent proof navigation, source-identified zoom and pan, native scrolling, swaps, compact controls, saved views and registered comparisons.")
}

private func verifyOrdinaryProofNavigation(_ owner:WorkInspector,output:URL)throws {
    var work=owner.work
    work.record.proofPair=nil;work.record.b=nil
    let plain=try WorkInspector(work:work,library:owner.library,projects:{[]},didKeep:{_,_,_ in})
    defer{plain.window.close()}
    let page=try ProofPageFixture(plain);defer{page.close()}
    try requireWork(page.images.count==1,"opening a printer ICC starts with one clean proof")
    try page.press("Compare A and B")
    try verifyProofPanning(page)
    try page.distinguishPanes()
    try verifyProofLayouts(page,output:output)
}

func verifyProofPanning(_ page:ProofPageFixture)throws {
    for _ in 0..<6{try page.zoom("A",by:1.25)}
    func panes()->[LinkedProofScroll] {descendants(page.browser.view,LinkedProofScroll.self).filter{!$0.isHiddenOrHasHiddenAncestor}}
    guard panes().count==2,let image=page.images.last,let pane=image.enclosingScrollView as? LinkedProofScroll else{throw WorkError("Missing soft-proof panes · \(panes().count)")}
    let reach=image.frame.height-pane.contentView.bounds.height
    try requireWork(reach>=19,"the magnified proof can be panned vertically · \(reach)")
    let start=NSPoint(x:140,y:floor(min(125,reach-19)))
    pane.move(to:start);page.window.layoutIfNeeded()
    try dragProof(image,dx:-28,dy:19)
    let offset=NSPoint(x:start.x+28,y:start.y+19)
    func checkPosition(_ action:String)throws {
        let origins=panes().map{$0.contentView.bounds.origin}
        try requireWork(origins.count==2 && origins.allSatisfy{abs($0.x-offset.x)<1.5 && abs($0.y-offset.y)<1.5},"both proof panes after \(action) · expected \(offset), saw \(origins)")
    }
    try checkPosition("dragging the image")
    let beforeClick=panes().map{$0.contentView.bounds.origin}
    try dragProof(image,dx:2,dy:0)
    try requireWork(panes().map{$0.contentView.bounds.origin}==beforeClick,"a click with slight pointer movement keeps both proof panes stationary")
    for (index,name) in ["Black-point compensation for A","Simulate paper for B"].enumerated() {
        let button=try page.control(NSButton.self,name),expected=button.state != .on
        guard let previous=page.images[index].image else{throw WorkError(name+" has no preview to update.")}
        button.performClick(nil);page.window.layoutIfNeeded()
        guard let rendered=page.images[index].image,let pair=try page.browser.keeper().work.record.proofPair else{throw WorkError(name+" lost its saved proof.")}
        let options=pair.options(forSide:index),saved=index==0 ? options.compensation:options.simulatePaper
        try requireWork(rendered !== previous && saved==expected,name+" redraws its pane and updates the saved option")
        try checkPosition(name)
    }
    for _ in 0..<2 {
        let intent=try page.control(ProofIntentChoice.self,"Rendering intent for A"),previous=page.images[0].image
        intent.selectedSegment=1-intent.selectedSegment;_=intent.sendAction(intent.action,to:intent.target);page.window.layoutIfNeeded()
        try requireWork(page.images[0].image !== previous && page.images[0].accessibilityLabel()?.contains(intent.selectedSegment==1 ? "Perceptual":"Relative colorimetric")==true,"the intent redraws the visible proof and names itself")
        try checkPosition("changing the intent")
    }
    let width=page.images[0].frame.width
    try page.zoom("A",by:0.8)
    try requireWork(page.images[0].frame.width<width,"proof zoom reduces image width")
    for _ in 0..<5{try page.zoom("A",by:0.8)}
    print("Verified drag-to-pan and stationary proof detail through intent, BPC and paper changes.")
}

func verifyProofLayouts(_ page:ProofPageFixture,output:URL)throws {
    func panes()->[LinkedProofScroll] {descendants(page.browser.view,LinkedProofScroll.self)}
    let named=page.subjects()
    try requireWork(named[0] != named[1],"the swap needs two differently named proofs · \(named)")
    try page.press("Swap A and B")
    try requireWork(page.subjects()==[named[1],named[0]] && page.browser.selected.count>=1,"swap exchanges the painted proofs")
    for _ in 0..<5{try page.zoom("A",by:1.25)}
    guard let canvas=page.images.first,let host=panes().first,let stage=host.superview else{throw WorkError("Missing proof images.")}
    // Choose an off-center point that the wider Split view can still center
    let spare=canvas.frame.width-stage.bounds.width
    try requireWork(spare>0,"the magnified proof is wider than the whole canvas · \(spare)")
    host.move(to:.init(x:canvas.frame.width/2+min(40,spare/4)-host.contentView.bounds.width/2,y:265))
    let width=canvas.frame.width,focus=host.contentView.bounds
    try page.choose(.split)
    guard let wide=page.images.first,let single=panes().first else{throw WorkError("Missing split proof.")}
    let splitFocus=single.contentView.bounds
    try requireWork(panes()[1].isHidden && wide.overlayImage != nil && abs(width-wide.frame.width)<2 && abs(splitFocus.midX/wide.frame.width-focus.midX/width)<0.004 && abs(splitFocus.midY-focus.midY)<2,"split keeps detail centered at the same magnification · hidden \(panes()[1].isHidden), width \(width) → \(wide.frame.width), focus \(focus) → \(splitFocus)")
    guard let handle=wide.subviews.compactMap({$0 as? NSControl}).first(where:{$0.accessibilityLabel()=="Proof split position"}) else{throw WorkError("Missing draggable divider.")}
    let visible=wide.visibleImageRect
    func event(_ type:NSEvent.EventType,_ x:CGFloat)->NSEvent{
        let point=wide.convert(NSPoint(x:visible.minX+x*visible.width,y:visible.midY),to:nil)
        return NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:0,windowNumber:page.window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
    }
    let down=event(.leftMouseDown,0.5)
    guard let content=page.window.contentView,let parent=content.superview else{throw WorkError("Missing proof window.")}
    try requireWork(content.hitTest(parent.convert(down.locationInWindow,from:nil))===handle,"divider receives clicks over image")
    handle.mouseDown(with:down);handle.mouseDragged(with:event(.leftMouseDragged,0.72))
    try requireWork(abs(wide.presentation.split-0.72)<0.005 && single.contentView.bounds==splitFocus,"moving the divider keeps the image still")
    _=handle.accessibilityPerformDecrement()
    try requireWork(abs(wide.presentation.split-0.67)<0.005,"divider can be adjusted without dragging")
    try page.choose(.overlay)
    let slider=try page.control(NSSlider.self,"Opacity of B")
    slider.doubleValue=0.31;_=slider.sendAction(slider.action,to:slider.target)
    guard let layered=page.images.first else{throw WorkError("Missing overlay proof.")}
    try requireWork(layered.presentation.opacity==0.31 && layered.overlayImage != nil && abs(panes()[0].contentView.bounds.midX-splitFocus.midX)<2,"overlay keeps both rendered images, its opacity and the framing")
    let over=page.subjects()
    try requireWork(over[0] != over[1],"the overlay swap needs two differently named proofs · \(over)")
    try page.press("Swap A and B")
    try requireWork(page.subjects()==[over[1],over[0]] && page.images.first?.overlayImage != nil && page.images.first?.presentation.opacity==0.31,"overlay swaps base and top proof and keeps its opacity")
    try page.choose(.pair)
    try requireWork(!panes()[1].isHidden && page.images.first?.overlayImage==nil && panes()[0].contentView.bounds.origin==panes()[1].contentView.bounds.origin,"return to locked proof panes")
    for _ in 0..<5{try page.zoom("A",by:0.8)}
    try page.choose(.split);try captureWindow(page.window,to:output.appendingPathComponent("Split proof.png"))
    try page.choose(.overlay);try captureWindow(page.window,to:output.appendingPathComponent("Overlay proof.png"))
    let views=try page.control(NSSegmentedControl.self,"Inspect view")
    for index in [0,2] {views.selectedSegment=index;_=views.sendAction(views.action,to:views.target);page.window.layoutIfNeeded()}
    try requireWork(try page.menuItem("Proof layout",ProofLayout.overlay.title).state == .on,"the layout survives a visit to another view")
    let size=page.window.contentView?.frame.size ?? .zero
    page.window.setContentSize(NSSize(width:760,height:560));page.window.layoutIfNeeded()
    try page.choose(.split)
    guard let image=page.images.first else{throw WorkError("Missing compact split view.")}
    try requireWork(image.visibleImageRect.width>200 && image.visibleImageRect.height>100 && image.presentation.layout == .split,"split stays a usable canvas in a narrow window")
    page.window.setContentSize(size);try page.choose(.pair)
    try verifyCompositePixels()
    print("Verified A/B identity, linked detail, split dragging, overlay visibility and opacity, and composited pixels.")
}

private func verifyCompositePixels()throws {
    let size=NSSize(width:120,height:60),canvas=ProofImageView(frame:NSRect(origin:.zero,size:size))
    func solid(_ color:NSColor)->NSImage{NSImage(size:size,flipped:false){rect in color.setFill();rect.fill();return true}}
    let window=NSWindow(contentRect:canvas.frame,styleMask:.borderless,backing:.buffered,defer:false)
    window.contentView=canvas;window.layoutIfNeeded()
    defer{withExtendedLifetime(window){}}
    canvas.image=solid(.black);canvas.overlayImage=solid(.white)
    func value(_ x:Int)throws->CGFloat{
        canvas.needsDisplay=true
        guard let bitmap=canvas.bitmapImageRepForCachingDisplay(in:canvas.bounds) else{throw WorkError("Missing proof bitmap.")}
        canvas.cacheDisplay(in:canvas.bounds,to:bitmap)
        guard let color=bitmap.colorAt(x:bitmap.pixelsWide*x/120,y:bitmap.pixelsHigh/2)?.usingColorSpace(.sRGB) else{throw WorkError("Missing composited pixel.")}
        return color.redComponent
    }
    canvas.presentation.layout = .overlay
    for alpha:CGFloat in [0,0.5,1]{
        canvas.presentation.opacity=alpha
        let pixel=try value(25)
        try requireWork(alpha==0 ? pixel<0.02:alpha==1 ? pixel>0.98:(0.2...0.85).contains(pixel),"overlay pixel at opacity \(alpha) was \(pixel)")
    }
    canvas.presentation.layerVisible=false
    try requireWork(try value(90)<0.02,"hidden overlay paints only base")
    canvas.presentation.layout = .split;canvas.presentation.split=0.6
    let left=try value(30),right=try value(94)
    try requireWork(left<0.02 && right>0.98,"wipe shows aligned base on left and overlay on right (\(left), \(right))")
}

func pressPatchZoomSegment(_ control:NSSegmentedControl,_ index:Int)throws {
    // AppKit reports the momentary segment only while dispatching the press
    guard let buttons=(control.cell as? NSSegmentedCell)?.accessibilityChildren(),buttons.indices.contains(index),
          (buttons[index] as AnyObject).accessibilityPerformPress?() != nil else{throw WorkError("The zoom segment could not be pressed.")}
}

func verifyThreePatchZoom(_ inspector:WorkInspector)throws {
    guard let target=inspector.targets.first else{throw WorkError("Missing three-patch target.")}
    inspector.choose(target)
    defer{inspector.go("Overview")}
    let deadline=Date().addingTimeInterval(10)
    while descendants(inspector.body,ChartCoverage.self).isEmpty,Date()<deadline {
        RunLoop.current.run(until:Date().addingTimeInterval(0.02))
    }
    inspector.window.layoutIfNeeded()
    guard let map=descendants(inspector.body,ChartCoverage.self).first,
          let grid=descendants(inspector.body,WorkGrid.self).first,
          let zoom=descendants(inspector.body,NSSegmentedControl.self).first(where:{$0.accessibilityLabel()=="Chart zoom"}),
          let plus=(0..<zoom.segmentCount).first(where:{zoom.label(forSegment:$0)=="+"}),
          let fit=(0..<zoom.segmentCount).first(where:{zoom.label(forSegment:$0)=="Fit"}),
          let sort=grid.table.tableColumns.first?.sortDescriptorPrototype else{throw WorkError("Imported chart is missing its zoom, Fit or patch table.")}
    grid.table.sortDescriptors=[NSSortDescriptor(key:sort.key,ascending:false)]
    func clickNearTop()throws->Int {
        let point=map.convert(NSPoint(x:map.bounds.midX,y:map.bounds.height*(map.isFlipped ? 0.1:0.9)),to:nil)
        for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
            guard let event=NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:0,windowNumber:inspector.window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1) else{throw WorkError("Could not create chart click.")}
            if type == .leftMouseDown {map.mouseDown(with:event)}else{map.mouseUp(with:event)}
        }
        return grid.table.selectedSourceRow
    }
    try requireWork(try clickNearTop()==0,"the first printed location selects A1 in the sorted patch table")
    grid.table.selectSourceRow(1)
    for _ in 0..<6{try pressPatchZoomSegment(zoom,plus)}
    try requireWork(try clickNearTop()==1,"zooming in enlarges A2 into the top of the viewport and selects its original row")
    try pressPatchZoomSegment(zoom,fit)
    try requireWork(try clickNearTop()==0,"Fit restores A1 to the top of the chart")
}

private func captureWork(_ inspector:WorkInspector,_ url:URL)throws {
    let window=inspector.window
    window.setFrame(NSRect(origin:window.frame.origin,size:NSSize(width:1180,height:800)),display:true)
    try captureWindow(window,to:url)
}

func captureWindow(_ window:NSWindow,to url:URL)throws{
    window.layoutIfNeeded()
    let frame=window.contentView!.superview!
    guard let bitmap=frame.bitmapImageRepForCachingDisplay(in:frame.bounds) else{throw WorkError("No native window snapshot.")}
    frame.cacheDisplay(in:frame.bounds,to:bitmap)
    try bitmap.representation(using:.png,properties:[:])!.write(to:url)
}

extension Explorer {
    func verifyWorkRoutes(_ a:URL,_ b:URL)throws {
        func waitForWindow(_ name:String)throws->NSWindow {
            let deadline=Date().addingTimeInterval(8)
            repeat{
                if let w=NSApp.windows.first(where:{$0.isVisible && $0.title==name}){return w}
                RunLoop.current.run(until:Date().addingTimeInterval(0.025))
            }while Date()<deadline
            throw WorkError("Window did not open for "+name)
        }
        guard let file=NSApp.mainMenu?.item(withTitle:"File")?.submenu?.items.first(where:{$0.keyEquivalent=="o"}) else{throw WorkError("Missing File import command.")}
        try requireWork(file.keyEquivalentModifierMask == .command,"⌘O binding")
        application(NSApp,open:[a])
        let profileWindow=try waitForWindow(a.lastPathComponent)
        try requireWork(descendants(profileWindow.contentView!,NSButton.self).contains{$0.title=="Soft proof"} && !descendants(profileWindow.contentView!,NSButton.self).contains{$0.title=="Inspect gamut"},"a profile opened directly offers proof and readings, and leaves gamuts to the Profiles page")
        profileWindow.close()
        let board=NSPasteboard.withUniqueName()
        defer{board.releaseGlobally()}
        board.writeObjects([a as NSURL,b as NSURL])
        guard let drop=window as? WorkDropWindow else{throw WorkError("Missing drop destination.")}
        try requireWork(drop.responds(to:NSSelectorFromString("performDragOperation:")) && drop.acceptDrop(board),"Finder URL drop")
        let deadline=Date().addingTimeInterval(15)
        while FileOperationActivity.isBusy(in:window),Date()<deadline {RunLoop.current.run(until:Date().addingTimeInterval(0.02))}
        try requireWork(!FileOperationActivity.isBusy(in:window),"the dropped ICC profiles finished opening")
        window.layoutIfNeeded()
        let views=descendants(profileBrowser.view,NSSegmentedControl.self).first{$0.accessibilityLabel()=="Inspect view"}
        try requireWork(window.title=="Profiles" && profileBrowser.view.window===window && profileBrowser.selected.map(\.url.standardizedFileURL)==[a,b].map(\.standardizedFileURL) && views?.selectedSegment==2,"two dropped profiles open on the Profiles page's proof, selected · \(window.title) \(profileBrowser.selected.map(\.name))")
        try requireWork(!NSApp.windows.contains{$0.isVisible && $0.title==a.lastPathComponent+" + "+b.lastPathComponent} && descendants(profileBrowser.view,ProofImageView.self).count==2 && profileBrowser.selected.allSatisfy{$0.origin=="Opened from a file"},"two profiles get no window of their own and are listed as opened from a file")
        application(NSApp,open:[b])
        try waitForWindow(b.lastPathComponent).close()
    }
}

private func verifyInspectorAppearance(_ w:WorkInspector)throws {
    let saved=w.work.record.mode,frame=w.window.frame
    defer{w.window.setFrame(frame,display:false);w.go(saved)}
    w.gridSheet("Table metadata",["Field","Value"],[["Instrument","i1Pro"]])
    guard let sheet=w.window.attachedSheet,let content=sheet.contentView,let grid=descendants(content,WorkGrid.self).first,let done=descendants(content,NSButton.self).first(where:{$0.title=="Done"}) else{throw WorkError("Missing table detail sheet.")}
    let deadline=Date().addingTimeInterval(2)
    func fitsRow()->Bool {
        let cells=grid.table.frameOfCell(atColumn:0,row:0).union(grid.table.frameOfCell(atColumn:1,row:0))
        return !cells.isEmpty && grid.table.visibleRect.insetBy(dx:-1,dy:-1).contains(cells)
    }
    repeat {
        sheet.layoutIfNeeded()
        if fitsRow(){break}
        RunLoop.current.run(until:Date().addingTimeInterval(0.02))
    }while Date()<deadline
    try requireWork(fitsRow(),"both metadata cells visible at opening size \(grid.bounds.size)")
    try requireWork((done.keyEquivalent=="\r" || sheet.defaultButtonCell===done.cell) && (sheet.firstResponder===grid.table || sheet.initialFirstResponder===grid.table),"table detail keyboard interaction (Done key \(done.keyEquivalent.debugDescription), first responder \(String(describing:sheet.firstResponder)))")
    done.performClick(nil)
    w.window.setFrame(NSRect(origin:frame.origin,size:w.window.minSize),display:true)
    guard let toggle=w.window.toolbar?.items.first(where:{$0.itemIdentifier==ContextInspector.toolbarID}),let action=toggle.action else{throw WorkError("Missing inspector toggle.")}
    let origin=w.work.record.mode
    w.go("Details")
    if origin != "Details" {
        guard let back=w.window.toolbar?.items.first(where:{$0.itemIdentifier==WorkInspector.backID}) else{throw WorkError("Missing Back in the inspection toolbar.")}
        try requireWork(w.canGoBack && w.validateToolbarItem(back),"Back is offered after the window's content changes")
        w.goBack(nil)
        try requireWork(w.work.record.mode==origin,"Back returns to the previous content")
        w.go("Details")
    }
    guard let table=descendants(w.body,WorkGrid.self).first else{throw WorkError("Missing source catalog.")}
    let collapsed=w.context.item.isCollapsed
    try requireWork(NSApp.sendAction(action,to:toggle.target,from:toggle) && w.context.item.isCollapsed != collapsed,"inspector toggle")
    if w.context.item.isCollapsed {w.context.togglePane()}
    for index in [1,0,1]{
        w.context.tabs.selectedSegment=index
        w.context.tabs.sendAction(w.context.tabs.action,to:w.context.tabs.target)
        w.window.layoutIfNeeded()
        try requireWork(!w.context.item.isCollapsed && w.work.record.mode=="Details" && descendants(w.body,WorkGrid.self).first===table,"inspector tabs preserve the main view")
    }
    try requireWork(descendants(w.context.view,WorkGrid.self).first?.rows.count==w.work.record.files.count,"file inspector lists every source")
    w.context.togglePane()
    try verifyTableSize(w,scale:1)
    if CommandLine.arguments.contains("--large-work-text"){
        let sample=try WorkInspector(work:w.work,library:w.library,projects:w.projects,didKeep:w.didKeep)
        sample.go("Details")
        enlargeTestContent(sample.body)
        sample.window.layoutIfNeeded()
        try requireWork(!sample.window.isVisible,"enlarged text sample stays offscreen")
        try verifyTableSize(sample,scale:1.25)
    }

    print("Verified native inspector toolbar navigation and workspace table typography.")
}

private func verifyTableSize(_ w:WorkInspector,scale:CGFloat)throws {
    guard let grid=descendants(w.body,WorkGrid.self).first,
          let cell=grid.table.view(atColumn:0,row:0,makeIfNecessary:true) as? SwatchCell,
          let font=cell.textField?.font else{throw WorkError("Missing inspector file table.")}
    try requireWork(abs(font.pointSize-NSFont.preferredFont(forTextStyle:.callout).pointSize*scale)<0.01 && grid.table.rowHeight==24*scale,"inspector table cell and row size")
}

private func enlargeTestContent(_ view:NSView){
    func enlarged(_ font:NSFont)->NSFont{NSFontManager.shared.convert(font,toSize:font.pointSize*1.25)}
    if let table=view as? NSTableView{
        table.rowHeight *= 1.25
        for column in table.tableColumns{
            if let cell=column.dataCell as? NSCell,let font=cell.font{cell.font=enlarged(font)}
            column.width *= 1.25
        }
        table.reloadData()
    }else{
        if let control=view as? NSControl,let font=control.font{control.font=enlarged(font)}
        for child in view.subviews{enlargeTestContent(child)}
    }
}
