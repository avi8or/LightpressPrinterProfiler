import AppKit

enum MappingVariantDialog {
    static let sources=MappingExperiment.WorkingSpace.allCases.map(\.rawValue)+["Other RGB source ICC…","Gamut of tagged TIFF or JPEG…"]

    /// One sheet for the whole request: which revision to vary, what to call the variant and what to map from.
    /// `build` gets the chosen revision's place in `baselines`, the name, and the mapping source's place in `sources`.
    static func present(on window:NSWindow,baselines:[String],build:@escaping(Int,String,Int)->Void) {
        let alert=NSAlert();alert.messageText="Build a mapping variant"
        alert.informativeText="Choose a new source gamut for the perceptual table. When the saturation intent shares this table, it uses the new mapping too. The variant keeps the baseline’s fitted measurements, recorded paper surface and colorimetric tables."
        let confirm=alert.addButton(withTitle:"Build Variant");alert.addButton(withTitle:"Cancel")
        let baseline=NSPopUpButton(),title=LiveTextField(),source=NSPopUpButton()
        baseline.addItems(withTitles:baselines);baseline.selectItem(at:baselines.count-1)
        baseline.cell?.lineBreakMode = .byTruncatingMiddle;baseline.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        title.placeholderString="Variant name";source.addItems(withTitles:sources)
        let grid=NSGridView(views:[[label("Baseline"),baseline],[label("Name"),title],[label("Mapping reference"),source]])
        grid.column(at:0).xPlacement = .trailing
        alert.fitAccessory(grid,relativeTo:window,preferredWidth:400);alert.window.initialFirstResponder=title
        func name()->String {title.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)}
        // A variant is told from its baseline by its name alone, so there is nothing to build until it has one.
        confirm.isEnabled=false
        title.changed={[weak confirm] _ in confirm?.isEnabled = !name().isEmpty}
        alert.beginSheetModal(for:window){response in
            if response == .alertFirstButtonReturn {build(baseline.indexOfSelectedItem,name(),source.indexOfSelectedItem)}
        }
    }
}

extension WorkInspector {
    private func restoredRecipe(_ settings:[String:Any],profile:WorkFile)throws->PrinterBuildRecipe {
        var recipe=PrinterBuildRecipe()
        let dependencies=(profile.dependencies ?? []).compactMap(file)
        if let encoded=settings["recipe"] {
            guard settings["recipeVersion"] as? Int==1 else{throw WorkError("This saved recipe requires a newer version of Lightpress.")}
            recipe=try JSONDecoder().decode(PrinterBuildRecipe.self,from:JSONSerialization.data(withJSONObject:encoded))
            let hashes=settings["assetSHA256"] as? [String:String] ?? [:]
            for (key,path) in recipe.assets {
                guard let digest=hashes[path.lastPathComponent],
                      let asset=dependencies.first(where:{$0.digest==digest && $0.name==path.lastPathComponent}),
                      try OpenWork.stream(work.url(asset)).digest==digest else{throw WorkError("A stored build option file is missing or changed.")}
                recipe.assets[key]=try work.url(asset)
            }
        }
        if let digest=settings["imageGamutSHA256"] as? String {
            guard let gamut=dependencies.first(where:{$0.ext=="gam" && $0.digest==digest}),
                  try OpenWork.stream(work.url(gamut)).digest==digest else{throw WorkError("The saved image gamut is missing or changed.")}
            recipe.assets["g"]=try work.url(gamut)
        }
        return recipe
    }
    func rebuildProfile(_ profile:WorkFile)throws {
        let dependencies=(profile.dependencies ?? []).compactMap(file)
        guard let receipt=dependencies.first(where:{$0.name=="build.json"}),
              let settings=try JSONSerialization.jsonObject(with:Data(contentsOf:work.url(receipt))) as? [String:Any],
              let flags=settings["arguments"] as? [String],let expected=settings["rawSHA256"] as? String,
              let source=dependencies.first(where:{$0.ext=="ti3" && $0.digest==expected}),
              let table=try tableList(source).first,table.sourceDigest==expected,
              settings["profileSHA256"] as? String == (try OpenWork.stream(work.url(profile)).digest)
        else{throw WorkError("The built profile and its original measurements must match the saved receipt.")}
        let mode=settings["fitRecipesAfterAveraging"] != nil ? "average":settings["refitFromOriginalRoles"] != nil ? "all":"keep"
        let title=(profile.name as NSString).deletingPathExtension
        var draft=PrinterBuildDraft(name:title+" copy",medium:flags.contains("-Zm") ? "Matte":"Glossy",handling:mode,basis:work.basis(of:profile))
        draft.recipe=try restoredRecipe(settings,profile:profile)
        if let hash=settings["referenceSHA256"] as? String {
            guard let ref=dependencies.first(where:{$0.isProfile && $0.digest==hash}),try OpenWork.stream(work.url(ref)).digest==hash else{throw WorkError("The original gamut mapping ICC is missing or changed.")}
            draft.recipe.source="Custom ICC";draft.reference=try work.url(ref)
        }
        buildDialog(source,table,using:draft)
    }
    /// Builds a named variant of `baseline` from its own fit input, asking for a file only when `source` needs one.
    func buildMappingVariant(_ baseline:WorkFile,name:String,source:Int) {
        do {
            guard let linked=file(baseline.id),let fitted=file(work.record.buildInputs[baseline.id.uuidString]),
                  let receipt=(linked.dependencies ?? []).compactMap({file($0)}).first(where:{$0.name=="build.json"})
            else{throw WorkError("This revision’s build package is not kept with it, so its fitted measurements and settings cannot be recovered.")}
            let settings=try JSONSerialization.jsonObject(with:Data(contentsOf:work.url(receipt))) as? [String:Any]
            guard let flags=settings?["arguments"] as? [String],let expected=settings?["inputSHA256"] as? String,
                  settings?["profileSHA256"] as? String == (try OpenWork.stream(work.url(linked)).digest),
                  try OpenWork.stream(work.url(fitted)).digest==expected else{throw WorkError("The candidate, fit input and build receipt do not match.")}
            guard !flags.contains("-g"),settings?["referenceSHA256"] is String else{
                throw WorkError("Choose a profile built with a source ICC and without an image-specific gamut.")
            }
            var recipe=try restoredRecipe(settings ?? [:],profile:linked)
            recipe.source="Custom ICC"
            let run:(WorkFile,WorkFile?,URL?)->Void={ ref,image,url in
                self.work.record.a=baseline.id;self.work.record.b=nil
                self.runBuild(fitted,ref:ref,matte:flags.contains("-Zm"),name:name,
                    mapping:MappingExperiment(name:name,baseline:linked,expectedFitDigest:expected,image:image,imageURL:url),basis:self.work.basis(of:linked),recipe:recipe)
            }
            if source==MappingVariantDialog.sources.count-1 {
                selectFile("Image-derived gamut",importTitle:"Import tagged artwork",candidates:work.record.files.filter{["tif","tiff","jpg","jpeg"].contains($0.ext)},ext:["tif","tiff","jpg","jpeg"]){image in
                    do{let url=try self.work.url(image),dir=self.scratch.appendingPathComponent(UUID().uuidString)
                        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
                        let tag=dir.appendingPathComponent("artwork-source.icc")
                        try MappingExperiment.embeddedReference(in:url,to:tag)
                        run(self.include(tag),image,url)
                    }catch{self.error(error)}
                }
            }else{
                let space=MappingExperiment.WorkingSpace(rawValue:MappingVariantDialog.sources[source])
                if let url=space?.installedReference {run(include(url),nil,nil);return}
                selectFile((space?.rawValue ?? "RGB")+" mapping reference",importTitle:"Import source profile",candidates:iccs.filter{$0.id != baseline.id},ext:["icc","icm"]){run($0,nil,nil)}
            }
        }catch{self.error(error)}
    }
}
