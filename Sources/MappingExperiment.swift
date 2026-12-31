import Foundation

/// Variants must reuse the baseline’s exact fit input
struct MappingExperiment {
    let name:String, baseline:WorkFile, expectedFitDigest:String
    var image:WorkFile?, imageURL:URL?
    var workingSpace:WorkingSpace?

    enum WorkingSpace: String, CaseIterable {
        case sRGB = "sRGB"
        case proPhoto = "ProPhoto (ROMM RGB)"

        func installedReference(run:CandidateBuildRun)throws->URL? {
            let paths: [String]
            switch self {
            case .sRGB:
                paths = ["/System/Library/ColorSync/Profiles/sRGB Profile.icc"]
            case .proPhoto:
                paths = ["/Library/Application Support/Adobe/Color/Profiles/Recommended/ProPhoto.icm",
                         "/System/Library/ColorSync/Profiles/ROMM RGB.icc"]
            }
            for path in paths where FileManager.default.isReadableFile(atPath: path) {
                let url = URL(fileURLWithPath: path)
                try run.check()
                if try MappingExperiment.hasForwardTransform(url,run:run) {return url}
            }
            return nil
        }
    }

    // A profile that opens in ColorSync can still lack a forward transform usable by Argyll
    static func hasForwardTransform(_ url: URL,run:CandidateBuildRun=CandidateBuildRun()) throws -> Bool {
        let task = Process()
        task.executableURL = try argyllTool("xicclu")
        task.arguments = ["-ff", "-ir", url.path]
        task.standardInput = FileHandle.nullDevice
        try run.capture(task)
        return task.terminationStatus == 0
    }

    struct PreparedMapping {
        let reference:URL, extraFlags:[String], receipt:[String:Any], files:[URL]
    }

    static func embeddedReference(in image:URL, to destination:URL,run:CandidateBuildRun=CandidateBuildRun())throws {
        let task=Process()
        task.executableURL=try argyllTool("extracticc")
        task.arguments=[image.path,destination.path]
        try run.capture(task)
        guard task.terminationStatus==0 else {throw WorkError(ArgyllFailure.message(task,output:run.progress.output))}
    }

    static func prepare(reference supplied:URL?,experiment:MappingExperiment?,folder:URL,allowAlternate:Bool=false,recipe:PrinterBuildRecipe=PrinterBuildRecipe(),run:CandidateBuildRun=CandidateBuildRun())throws->PreparedMapping {
        try run.check()
        var files=[URL](),imageFlags=[String](),snapshot:URL?,imageSHA:String?,tag:URL?
        if let imageURL=experiment?.imageURL,let image=experiment?.image {
            imageFlags=try recipe.imageGamutFlags()
            let ext=imageURL.pathExtension.lowercased()
            guard ["tif","tiff","jpg","jpeg"].contains(ext) else{throw WorkError("Choose a tagged TIFF or JPEG for image mapping.")}
            run.report("Reading the embedded artwork profile")
            let copy=folder.appendingPathComponent("artwork."+ext),embedded=folder.appendingPathComponent("embedded.icc")
            let resolved=imageURL.resolvingSymlinksInPath()
            guard try resolved.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true else{throw WorkError("Choose a tagged TIFF or JPEG file.")}
            try FileManager.default.copyItem(at:resolved,to:copy)
            let digest=try OpenWork.stream(copy).digest
            guard image.digest.map({$0==digest}) ?? true else{throw WorkError("The artwork changed since it was selected.")}
            try embeddedReference(in:copy,to:embedded,run:run)
            snapshot=copy;imageSHA=digest;tag=embedded
        }else if experiment?.imageURL != nil || experiment?.image != nil {throw WorkError("The tagged image is missing.")}
        run.report("Checking the source profile")
        let reference:URL
        if let chosen=supplied ?? tag {reference=chosen}
        else if let space=experiment?.workingSpace {
            guard let installed=try space.installedReference(run:run) else{
                throw WorkError("No compatible \(space.rawValue) profile is available. Choose Other RGB source ICC… to import one.")
            }
            reference=installed
        }else{throw WorkError("Choose the gamut mapping source profile.")}
        let bytes=try Data(contentsOf:reference)
        let source=try WorkICC(data:bytes,fallbackName:reference.lastPathComponent)
        if let tag,try OpenWork.stream(tag).digest != source.digest {throw WorkError("Choose the same ICC profile that’s embedded in the artwork.")}
        guard ["Input","Display / RGB reference","Printer output","Color space"].contains(source.purpose) else{
            throw WorkError("Choose an input, display, printer or color space ICC for source gamut mapping.")
        }
        if let experiment {
            guard !experiment.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  source.space=="RGB ",["Display / RGB reference","Color space","Input"].contains(source.purpose)
            else{throw WorkError("Name the experiment and choose an RGB source profile.")}
        }else if !allowAlternate && source.digest != CandidateBuild.mappingReferenceDigest {
            throw WorkError("Use the original Adobe RGB (1998) profile for gamut mapping.")
        }
        let ref=folder.appendingPathComponent(experiment==nil && !allowAlternate ? "AdobeRGB1998.icc":"mapping-source.icc")
        try bytes.write(to:ref,options:.withoutOverwriting)
        guard try OpenWork.stream(reference).digest==source.digest else{throw WorkError("The mapping reference changed while preparing this build.")}
        if supplied==nil {files.append(ref)}
        guard let experiment else{return PreparedMapping(reference:ref,extraFlags:[],receipt:[:],files:[])}
        guard try hasForwardTransform(ref,run:run) else {
            let recovery = experiment.image == nil ? "Choose an ICC profile for this color space that ArgyllCMS can read." : "Convert a copy of the image to an RGB profile that ArgyllCMS can read. Embed that profile in the copy."
            throw WorkError("ArgyllCMS could not open the RGB transform in \(source.name). " + recovery)
        }
        var receipt:[String:Any]=["mappingExperiment":experiment.name,"mappingBaselineID":experiment.baseline.id.uuidString,
                                  "expectedFitSHA256":experiment.expectedFitDigest,"mappingSource":source.name]
        guard let snapshot,let digest=imageSHA,let image=experiment.image else{
            return PreparedMapping(reference:ref,extraFlags:[],receipt:receipt,files:files)
        }
        run.report("Computing the artwork gamut")
        let gamut=folder.appendingPathComponent("artwork.gam"),log=folder.appendingPathComponent("tiffgamut.log")
        let tool=try argyllTool("tiffgamut"),args=imageFlags+["-O",gamut.lastPathComponent,ref.lastPathComponent,snapshot.lastPathComponent]
        try Data((tool.path+" "+args.joined(separator:" ")+"\n").utf8).write(to:log,options:.withoutOverwriting)
        let handle=try FileHandle(forWritingTo:log);defer{try? handle.close()}
        try handle.seekToEnd()
        let task=Process();task.executableURL=tool;task.arguments=args;task.currentDirectoryURL=folder
        try run.capture(task,to:handle)
        guard task.terminationStatus==0 else{throw WorkError(ArgyllFailure.message(task,output:run.progress.output)+"\nGamut log\n"+log.path)}
        guard FileManager.default.fileExists(atPath:gamut.path) else{throw WorkError("ArgyllCMS tiffgamut finished without creating \(gamut.lastPathComponent). Review the image gamut settings and retry.\nGamut log\n"+log.path)}
        receipt["imageSHA256"]=digest;receipt["imageFileID"]=image.id.uuidString;receipt["imageGamutSHA256"]=try OpenWork.stream(gamut).digest
        receipt["imageGamutArguments"]=args;receipt["imageGamutExecutable"]=tool.path
        return PreparedMapping(reference:ref,extraFlags:["-g",gamut.lastPathComponent],receipt:receipt,files:files+[snapshot,gamut,log])
    }
}
