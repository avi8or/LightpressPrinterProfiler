import AppKit
import CryptoKit

struct MappingBaseline {
    static let eligibility="Choose a saved build with its original fit and an Adobe RGB, sRGB or custom ICC mapping reference. Percentage-only builds and profiles with an image gamut can’t be used."
    let settings:[String:Any],recipe:PrinterBuildRecipe
    let fitted:WorkFile,fitDigest:String,reference:WorkFile,matte:Bool,subset:MeasuredSubset?
    var imageRestriction:String? {
        do{_=try recipe.imageGamutFlags();return nil}catch{return error.localizedDescription}
    }
    static func savedRecipe(_ settings:[String:Any])throws->PrinterBuildRecipe {
        if settings["recipe"]==nil,settings["recipeVersion"]==nil {return PrinterBuildRecipe()}
        guard settings["recipeVersion"] as? Int==1 else{throw WorkError("This saved recipe requires a newer version of Lightpress.")}
        guard let encoded=settings["recipe"] as? [String:Any] else{throw WorkError("The recipe is missing or unreadable in build.json. Restore the original build record before rebuilding.")}
        let recipe=try JSONDecoder().decode(PrinterBuildRecipe.self,from:JSONSerialization.data(withJSONObject:encoded))
        for key in recipe.assets.keys {
            guard let item=BuildOption.all.first(where:{$0.id==key}),case .file=item.control else{throw WorkError("The saved recipe uses an unsupported file option “\(key)”. Open it in the version of Lightpress that saved this build.")}
        }
        return recipe.activeRecipe
    }
    init(_ profile:WorkFile,in record:WorkRecord,locate:(WorkFile)throws->URL)throws {
        let ids=Set(profile.dependencies ?? []),key=profile.id.uuidString
        let files=record.files.filter{ids.contains($0.id)},receipts=files.filter{$0.name=="build.json"}
        guard profile.isProfile,receipts.count==1,let receipt=receipts.first,let digest=profile.digest,digest.count==64,
              let fitted=files.first(where:{$0.id==record.buildInputs[key] && $0.ext=="ti3"}),
              fitted.verificationOnly != true,!record.isComparisonEvidence(fitted),
              record.candidateFits?[key].map({$0.actual==fitted.id}) ?? true else{throw WorkError(Self.eligibility)}
        try record.requireResumable(fitted)
        let bytes=try Data(contentsOf:locate(receipt))
        guard SHA256.hash(data:bytes).map({String(format:"%02x",$0)}).joined()==receipt.digest,
              let settings=try JSONSerialization.jsonObject(with:bytes) as? [String:Any],
              let flags=settings["arguments"] as? [String],settings["profileSHA256"] as? String==digest,
              let expected=settings["inputSHA256"] as? String,expected.count==64,fitted.digest==expected,
              (settings["exitStatus"] as? Int ?? 0)==0 else{throw WorkError("Check “\(profile.name)” and “\(fitted.name)” against build.json. Restore all three from the same successful build.")}
        subset=try MeasuredSubset.approved(in:settings,for:expected)
        if subset==nil {try record.requireCompletedScan(fitted,sha256:expected)}
        let recipe=try Self.savedRecipe(settings)
        guard recipe.usesReference,["-s","-S"].contains(recipe.mapping),
              let hash=settings["referenceSHA256"] as? String,hash.count==64,
              let ref=files.first(where:{$0.isProfile && $0.digest==hash}),
              recipe.assets["g"]==nil,settings["imageGamutSHA256"]==nil,!flags.contains(where:{$0.hasPrefix("-g")}),
              let mapping=flags.firstIndex(of:recipe.mapping),mapping+1<flags.count,
              !flags[mapping+1].hasPrefix("-"),Int(flags[mapping+1])==nil else{throw WorkError(Self.eligibility)}
        let hashes=settings["assetSHA256"] as? [String:String] ?? [:]
        for path in recipe.assets.values {
            let name=path.lastPathComponent
            guard let asset=hashes[name],files.contains(where:{$0.name==name && $0.digest==asset}) else{
                throw WorkError("Restore “"+name+"” from the original build.")
            }
        }
        // Older builds used the standard recipe before Lightpress stored it alongside the command
        if settings["recipe"]==nil,!(flags.contains("-qh") && flags.contains("-al") && flags.contains("-tp") && flags.contains("-cmt") && flags.contains("-dpp")) {
            throw WorkError("Rebuild with saved mapping settings before making a variant.")
        }
        let extra=flags.indices.filter{($0 != mapping) && ["-s","-S"].contains(flags[$0])}
        if recipe.mapping=="-S",let value=recipe.values["sourceCompression"],!value.isEmpty {
            guard extra.count==1,let index=extra.first,flags[index]=="-S",index+1<flags.count,
                  let percent=Int(value),(1...99).contains(percent),Int(flags[index+1])==percent else{throw WorkError(Self.eligibility)}
        }else if !extra.isEmpty {throw WorkError(Self.eligibility)}
        self.settings=settings;self.recipe=recipe;self.fitted=fitted;self.fitDigest=expected;reference=ref;matte=flags.contains("-Zm")
    }
}

extension ProjectProfileGroup {
    var revisionChoice:String {name+" · r\(next)"}
}

extension LivePopUpButton {
    func offerProfileChoices(_ groups:[ProjectProfileGroup]) {
        removeAllItems()
        addItem(withTitle:"New Profile · r1")
        cell?.lineBreakMode = .byTruncatingMiddle
        setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        guard !groups.isEmpty else{return}
        menu?.autoenablesItems=false
        menu?.addItem(.separator())
        menu?.addItem(withTitle:"Revise Existing Profile",action:nil,keyEquivalent:"").isEnabled=false
        for group in groups {
            let item=menu?.addItem(withTitle:group.revisionChoice,action:nil,keyEquivalent:"")
            item?.representedObject=group.id;item?.indentationLevel=1
        }
    }
    var selectedProfileID:UUID? {selectedItem?.representedObject as? UUID}
}

enum MappingVariantDialog {
    static let sources=MappingExperiment.WorkingSpace.allCases.map(\.rawValue)+["Other RGB source ICC…","Gamut of tagged TIFF or JPEG…"]
    struct Choice {let title:String,imageRestriction:String?}

    static func present(on window:NSWindow,baselines:[Choice],groups:[ProjectProfileGroup],build:@escaping(Int,String,Int,UUID?)->Void) {
        guard !baselines.isEmpty else{return}
        let alert=NSAlert();alert.messageText="Build a mapping variant"
        alert.informativeText="Keep the fitted measurements, paper surface and colorimetric settings. A different source can change perceptual and saturation mapping."
        let confirm=alert.addButton(withTitle:"Build Variant");alert.addButton(withTitle:"Cancel")
        let baseline=LivePopUpButton(),title=LiveTextField(),source=LivePopUpButton()
        baseline.addItems(withTitles:baselines.map(\.title));baseline.selectItem(at:baselines.count-1)
        baseline.cell?.lineBreakMode = .byTruncatingMiddle;baseline.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        title.placeholderString="Variant name";source.addItems(withTitles:sources)
        source.menu?.autoenablesItems=false
        let note=NSTextField(wrappingLabelWithString:"")
        note.font = .systemFont(ofSize:12);note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth=440
        note.heightAnchor.constraint(greaterThanOrEqualToConstant:64).isActive=true
        let placement=LivePopUpButton();placement.offerProfileChoices(groups)
        let grid=NSGridView(views:[[label("Baseline"),baseline],[label("Save as"),placement],[label("Name"),title],[label("Mapping reference"),source]])
        grid.column(at:0).xPlacement = .trailing;grid.column(at:1).xPlacement = .fill
        grid.columnSpacing=12;grid.rowSpacing=8;grid.row(at:1).topPadding=8
        baseline.setAccessibilityLabel("Baseline");title.setAccessibilityLabel("Variant name")
        source.setAccessibilityLabel("Mapping reference")
        baseline.toolTip="Baselines use an ICC source without an image gamut."
        let update={ [weak baseline,weak source,weak title,weak note,weak confirm] in
            guard let baseline,let source,let title,baselines.indices.contains(baseline.indexOfSelectedItem) else{return}
            let reason=baselines[baseline.indexOfSelectedItem].imageRestriction
            let image=source.item(at:sources.count-1)
            if reason != nil,source.indexOfSelectedItem==sources.count-1 {source.select(nil)}
            image?.isEnabled=reason==nil;image?.toolTip=reason
            note?.stringValue=reason ?? "For an image gamut, choose a TIFF or JPEG with an embedded RGB profile."
            source.setAccessibilityHelp(note?.stringValue)
            confirm?.isEnabled=source.selectedItem?.isEnabled==true && !title.stringValue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        }
        title.changed={_ in update()};source.changed=update;baseline.changed=update;update()
        let form=workStack([grid,note],vertical:true);form.alignment = .width
        alert.fitAccessory(form,relativeTo:window,preferredWidth:440);alert.window.initialFirstResponder=title
        alert.beginSheetModal(for:window){response in
            update()
            if response == .alertFirstButtonReturn,confirm.isEnabled {build(baseline.indexOfSelectedItem,title.stringValue.trimmingCharacters(in:.whitespacesAndNewlines),source.indexOfSelectedItem,placement.selectedProfileID)}
        }
    }
}

struct SavedProfileBuild {
    let work:OpenWork,profile:WorkFile,source:WorkFile,tables:[WorkTable],draft:PrinterBuildDraft
    let selection:ProfilePatchSelection?
    private let stamps:[URL:LinkedAsset.Stamp]

    fileprivate static func restoredRecipe(_ settings:[String:Any],dependencies:[WorkFile],progress:Progress?=nil,locate:(WorkFile)throws->URL)throws->PrinterBuildRecipe {
        var recipe=try MappingBaseline.savedRecipe(settings)
        if !recipe.assets.isEmpty {
            let hashes=settings["assetSHA256"] as? [String:String] ?? [:]
            for (key,path) in recipe.assets {
                guard let digest=hashes[path.lastPathComponent],
                      let asset=dependencies.first(where:{$0.digest==digest && $0.name==path.lastPathComponent}) else{throw WorkError("Restore the original file “"+path.lastPathComponent+"”.")}
                let url=try locate(asset)
                guard try OpenWork.stream(url,progress:progress).digest==digest else{throw WorkError("“\(url.path)” differs from the saved build settings. Restore the original file before rebuilding.")}
                recipe.assets[key]=url
            }
        }
        if recipe.usesReference,let digest=settings["imageGamutSHA256"] as? String {
            guard let gamut=dependencies.first(where:{$0.ext=="gam" && $0.digest==digest}) else{throw WorkError("This build is missing its image gamut (.gam) file. Restore the original build package or start a new build from the source image.")}
            let url=try locate(gamut)
            guard try OpenWork.stream(url,progress:progress).digest==digest else{throw WorkError("The image gamut at “\(url.path)” has changed. Restore the .gam file from the original build.")}
            recipe.assets["g"]=url
        }
        return recipe
    }
    init(_ profile:WorkFile,in work:OpenWork,journal:TaskJournal?=nil)throws {
        let progress=journal?.cancellation
        var checked=[URL:LinkedAsset.Stamp]()
        func locate(_ file:WorkFile)throws->URL {
            if progress?.isCancelled==true {throw FileOperationCancelled()}
            let url=try work.url(file)
            guard let stamp=LinkedAsset.Stamp(url) else{throw WorkError("Restore “"+file.name+"” before rebuilding.")}
            checked[url]=stamp
            return url
        }
        journal?.phase("Reading saved build settings")
        func record(of profile:WorkFile)throws->(files:[WorkFile],settings:[String:Any]) {
            let dependencies=(profile.dependencies ?? []).compactMap{id in work.record.files.first{$0.id==id}}
            guard let receipt=dependencies.first(where:{$0.name=="build.json"}) else{throw WorkError("“\(profile.name)” is missing build.json. Restore the original build package to reuse its settings.")}
            let bytes=try Data(contentsOf:locate(receipt))
            guard SHA256.hash(data:bytes).map({String(format:"%02x",$0)}).joined()==receipt.digest,
                  let settings=try JSONSerialization.jsonObject(with:bytes) as? [String:Any],
                  let digest=settings["profileSHA256"] as? String,digest==profile.digest,
                  try OpenWork.stream(locate(profile),progress:progress).digest==digest else{throw unverified(profile)}
            return (dependencies,settings)
        }
        func unverified(_ profile:WorkFile)->WorkError {
            WorkError("Couldn’t verify the build record for “\(profile.name)”. Restore build.json, the ICC and its original TI3 from the same build.")
        }
        let (dependencies,settings)=try record(of:profile)
        // A mapping variant reuses its baseline’s prepared fitting table, so only the first build records the scan and how repeats were handled
        var original=(files:dependencies,settings:settings),followed:Set=[profile.id]
        while let id=(original.settings["mappingBaselineID"] as? String).flatMap(UUID.init(uuidString:)) {
            // Reusing a revision in another project gives its files new IDs, while the receipt keeps the original one
            let baseline=original.files.first{$0.id==id} ?? original.files.first{file in
                file.isProfile && work.record.files.contains{$0.name=="build.json" && file.dependencies?.contains($0.id)==true}
            }
            guard let baseline,followed.insert(baseline.id).inserted else{
                throw WorkError("“\(profile.name)” is missing the baseline profile it was made from. Restore the original build package to reuse its settings.")
            }
            let earlier=try record(of:baseline)
            guard let fit=earlier.settings["inputSHA256"] as? String,fit==original.settings["expectedFitSHA256"] as? String else{throw unverified(baseline)}
            original=earlier
        }
        guard let flags=settings["arguments"] as? [String],let expected=original.settings["rawSHA256"] as? String,
              let source=original.files.first(where:{$0.ext=="ti3" && $0.digest==expected}) else{throw unverified(profile)}
        journal?.phase("Reading the original measurements")
        let tables=try WorkTable.read(locate(source))
        if progress?.isCancelled==true {throw FileOperationCancelled()}
        guard let table=tables.first,table.sourceDigest==expected else{throw WorkError("Restore the readings used by the original build.")}
        let approved=try MeasuredSubset.approved(in:original.settings,for:expected)
        if original.settings["omittedPatches"] != nil || approved != nil {
            let plan=try work.patchPlan(source,table:table,subset:approved)
            var choice=try ProfilePatchSelection(plan)
            choice.finished=approved != nil
            if let saved=original.settings["omittedPatches"] {
                guard let entries=saved as? [[String:Any]],!entries.isEmpty,
                      original.settings["targetSHA256"] as? String==choice.chartSHA256,
                      original.settings["roleManifestSHA256"] as? String==choice.manifestSHA256 else{throw unverified(profile)}
                for entry in entries {
                    guard let row=entry["sourceRow"] as? Int,row>0,row<=table.rows.count,
                          choice.omitted.insert(row-1).inserted else{throw unverified(profile)}
                }
            }
            selection=choice
        }else{selection=nil}
        let mode=original.settings["fitRecipesAfterAveraging"] != nil ? "average":original.settings["refitFromOriginalRoles"] != nil ? "all":"keep"
        let title=(profile.name as NSString).deletingPathExtension
        var draft=PrinterBuildDraft(name:title+" copy",medium:flags.contains("-Zm") ? "Matte":"Glossy",handling:mode,basis:work.basis(of:profile))
        journal?.phase("Checking build options and reference files")
        draft.recipe=try Self.restoredRecipe(settings,dependencies:dependencies,progress:progress,locate:locate)
        if let hash=settings["referenceSHA256"] as? String {
            guard let ref=dependencies.first(where:{$0.isProfile && $0.digest==hash}) else{throw WorkError("“\(profile.name)” is missing its gamut mapping reference ICC. Restore the original build package or start a new build with a different reference.")}
            let url=try locate(ref)
            guard try OpenWork.stream(url,progress:progress).digest==hash else{throw WorkError("The gamut mapping ICC at “\(url.path)” has changed. Restore the reference profile used to build “\(profile.name)”.")}
            draft.recipe.source="Custom ICC";draft.reference=url
        }
        self.work=work;self.profile=profile;self.source=source;self.tables=tables;self.draft=draft;stamps=checked
    }

    func requireCurrent()throws {
        guard stamps.allSatisfy({LinkedAsset.Stamp($0.key)==$0.value}) else{
            throw WorkError("A saved build file changed during verification. Reopen the profile and try again.")
        }
    }
}

extension WorkInspector {
    func rebuildProfile(_ setup:SavedProfileBuild)throws {
        try setup.requireCurrent()
        guard let table=setup.tables.first else{throw WorkError("“\(setup.source.name)” contains no measurement tables. Restore the original TI3 before rebuilding.")}
        parsed[setup.source.id] = .success(setup.tables)
        buildDialog(setup.source,table,using:setup)
    }
    func buildMappingVariant(_ baseline:WorkFile,name:String,source:Int,groupID:UUID?) {
        do {
            guard MappingVariantDialog.sources.indices.contains(source),let linked=file(baseline.id)
            else{throw WorkError("The build package is missing. Restore it to recover this revision’s readings and settings.")}
            let saved=try MappingBaseline(linked,in:work.record,locate:work.url)
            for member in [linked,saved.fitted,saved.reference] {
                guard try OpenWork.stream(work.url(member)).digest==member.digest else{throw WorkError(member.name+" has changed since the baseline was built. Restore the original file before building a variant.")}
            }
            var recipe=try SavedProfileBuild.restoredRecipe(saved.settings,dependencies:(linked.dependencies ?? []).compactMap(file),locate:work.url)
            recipe.source="Custom ICC"
            let run:(URL?,WorkFile?,URL?,MappingExperiment.WorkingSpace?)->Void={ ref,image,url,space in
                self.work.record.a=baseline.id;self.work.record.b=nil
                self.runBuild(saved.fitted,ref:ref,matte:saved.matte,name:name,groupID:groupID,
                    mapping:MappingExperiment(name:name,baseline:linked,expectedFitDigest:saved.fitDigest,image:image,imageURL:url,workingSpace:space),basis:self.work.basis(of:linked),recipe:recipe,subset:saved.subset)
            }
            if source==MappingVariantDialog.sources.count-1 {
                _=try recipe.imageGamutFlags()
                selectFile("Image-derived gamut",importTitle:"Import tagged artwork",candidates:work.record.files.filter{["tif","tiff","jpg","jpeg"].contains($0.ext)},ext:["tif","tiff","jpg","jpeg"]){image in
                    do{run(nil,image,try self.work.url(image),nil)}catch{self.error(error)}
                }
            }else{
                let space=MappingExperiment.WorkingSpace(rawValue:MappingVariantDialog.sources[source])
                if let space {run(nil,nil,nil,space);return}
                selectFile("RGB mapping reference",importTitle:"Import source profile",candidates:iccs.filter{$0.id != baseline.id},ext:["icc","icm"]){ref in
                    do{run(try self.work.url(ref),nil,nil,nil)}catch{self.error(error)}
                }
            }
        }catch{self.error(error)}
    }
}
