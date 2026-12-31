import Foundation
import Darwin

private func absentExternalInput(_ path:String,from folder:URL)->Bool {
    guard path.hasPrefix("/"),WorkspaceLocations.matchingRelocation(from:folder,to:folder)(URL(fileURLWithPath:path))==nil else{return false}
    var info=stat()
    return lstat(path,&info) != 0 && errno==ENOENT
}

// Finder preserves absolute URLs in project.json, so only rebase paths owned by the project
private struct NativePaths:Codable {
    struct Target:Codable {
        var relative:String?
        var manifest:String?
    }
    var targets=[Target]()
    var inputs=[String:String]()
}

private struct NativeRecord:Encodable {
    let project:ProfileProject,paths:NativePaths
    enum Key:String,CodingKey {case nativePaths}
    func encode(to encoder:Encoder)throws {
        try project.encode(to:encoder)
        var values=encoder.container(keyedBy:Key.self)
        try values.encode(paths,forKey:.nativePaths)
    }
}

extension ProfileProject {
    func nativeRecord(in folder:URL,readingFrom source:URL?=nil)throws->Data {
        // Import accepts a relative path only when the saved URL ends with it
        func relative(_ url:URL)->String? {
            url.relativePath(in:folder).flatMap{url.standardizedFileURL.path.hasSuffix("/"+$0) ? $0:nil}
        }
        var locations=NativePaths(),copy=self
        for url in targets {
            let path=relative(url),directory=path.map{(source ?? folder).appendingPathComponent($0)} ?? url
            let manifest=directory.appendingPathComponent("SHA256SUMS")
            let digest=LinkedTargetFolders.savedManifest(for:directory,project:id,alongside:targets) ??
                (ProjectFolderExport.regularMember(manifest,in:directory) ? try? OpenWork.stream(manifest).digest:nil)
            locations.targets.append(.init(relative:path,manifest:digest))
        }
        copy.mapDesignFiles{path in
            locations.inputs[path]=relative(URL(fileURLWithPath:path))
            return path
        }
        return try JSONEncoder().encode(NativeRecord(project:self,paths:locations))
    }

    mutating func fileIncoming(as name:String?)throws {
        guard unfiled==true else{return}
        guard let title=name?.trimmingCharacters(in:.whitespacesAndNewlines),!title.isEmpty else{
            throw WorkError("Enter a project name to keep this import separate from Current Work.")
        }
        unfiled=nil;self.name=title
    }

    mutating func locateNativeInputs(from data:Data,in root:URL)throws {
        struct Header:Decodable {let nativePaths:NativePaths?}
        let paths=try JSONDecoder().decode(Header.self,from:data).nativePaths
        let invalid=WorkError("The original target or design file can’t be identified. Export a portable project from the original workspace.")
        guard paths==nil || paths?.targets.count==targets.count else{throw invalid}
        func inventory(_ folder:URL)throws->[String:String] {
            guard !ChartAssets.generatedPrintFiles(in:folder).isEmpty else{throw invalid}
            let files=try LinkedTargetFolders.targetFiles(folder,project:nil)
            var pending=[folder]
            while let directory=pending.popLast() {
                let flags=try directory.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
                guard flags.isDirectory==true,flags.isSymbolicLink==false else{throw invalid}
                for item in try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil,options:.skipsHiddenFiles) {
                    guard let name=item.relativePath(in:folder) else{throw invalid}
                    if files[name]==nil {pending.append(item)}
                }
            }
            return files
        }
        func locate(_ original:URL,owned:String?,target:Bool=false)throws->URL {
            guard original.isFileURL else{throw invalid}
            if let owned {
                guard owned.components(separatedBy:"/").allSatisfy({!["",".",".."].contains($0)}),
                      original.standardizedFileURL.path.hasSuffix("/"+owned) else{throw invalid}
                return root.appendingPathComponent(owned)
            }
            guard paths==nil else{return original}
            let parts=original.standardizedFileURL.pathComponents
            let matches=parts.indices.compactMap{index -> URL? in
                guard ["Targets",".restored-targets","Referenced files"].contains(parts[index]) else{return nil}
                let candidate=root.appendingPathComponent(parts[index...].joined(separator:"/"))
                return FileManager.default.fileExists(atPath:candidate.path) ? candidate:nil
            }
            guard matches.count<=1 else{throw invalid}
            guard let candidate=matches.first else{return original}
            guard original.standardizedFileURL.path != candidate.standardizedFileURL.path,
                  FileManager.default.fileExists(atPath:original.path) else{return candidate}
            if target {
                // The same TI2 can accompany different printable pages
                guard try inventory(original)==inventory(candidate) else{throw invalid}
            }else{
                guard ProjectFolderExport.regularMember(original,in:original.deletingLastPathComponent()),
                      ProjectFolderExport.regularMember(candidate,in:root),
                      try ExternalInputIdentity.capture(original)==ExternalInputIdentity.capture(candidate) else{throw invalid}
            }
            return candidate
        }
        var claimed=[String:URL]()
        for index in targets.indices {
            let original=targets[index],saved=paths?.targets[index]
            let url=try locate(original,owned:saved?.relative,target:true)
            let resolved=url.resolvingSymlinksInPath().standardizedFileURL.path
            if let prior=claimed[resolved],prior.standardizedFileURL.path != original.standardizedFileURL.path {throw invalid}
            claimed[resolved]=original
            if let expected=saved?.manifest {
                let file=url.appendingPathComponent("SHA256SUMS")
                guard ProjectFolderExport.regularMember(file,in:url),try OpenWork.stream(file).digest==expected else{
                    throw WorkError("The inventory for “"+url.lastPathComponent+"” is missing or changed. Restore the original target or import a portable project.")
                }
            }
            targets[index]=url
        }
        try mapDesignFiles{try locate(URL(fileURLWithPath:$0),owned:paths?.inputs[$0]).path}
    }

    mutating func collectNativeInputs(in stage:URL)throws->[String] {
        let fm=FileManager.default
        for index in targets.indices {
            let folder=targets[index]
            let flags=try folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            guard flags.isDirectory==true,flags.isSymbolicLink==false else{throw WorkError("Locate the original target folder “"+folder.lastPathComponent+"”.")}
            let files=try LinkedTargetFolders.targetFiles(folder,project:id)
            guard !files.isEmpty else{throw WorkError("No original target files were found in “"+folder.lastPathComponent+"”.")}
            if let reference=activeGeneratedReference,reference.folderIndex==index,let hash=activeTarget,files[reference.filename] != hash {
                throw WorkError("The selected target differs from the project’s saved reference. Restore the original chart before importing.")
            }
            if !folder.standardizedFileURL.path.hasPrefix(stage.standardizedFileURL.path+"/") {
                let local=stage.appendingPathComponent(".restored-targets/\(index)/"+folder.lastPathComponent)
                guard !fm.fileExists(atPath:local.path) else{throw WorkError("The project already contains another copy of “"+folder.lastPathComponent+"”.")}
                for (name,digest) in files {
                    let file=local.appendingPathComponent(name)
                    try ProjectFolderExport.copyTree(folder.appendingPathComponent(name),to:file)
                    guard try OpenWork.stream(file).digest==digest else{throw WorkError("A target file changed during import. Try again.")}
                }
                try ProjectFolderExport.FileDates(folder).apply(to:local)
                targets[index]=local
            }
        }
        let prior=self
        var missing=Set<String>()
        mapDesignFiles{path in
            guard absentExternalInput(path,from:stage) else{return path}
            let key=(path as NSString).pathExtension.lowercased()=="cal" ? "C":"c"
            if let identity=prior.designIdentity(for:path),
               let retained=TargetPreset.storedInput(path,key:key,identity:identity,in:stage) {return retained.path}
            missing.insert(path)
            return path
        }
        try identifyDesignFiles(in:stage,unavailable:missing)
        let saved=self
        var stored=[String:String]()
        try mapDesignFiles{path in
            if let known=stored[path] {return known}
            let url=URL(fileURLWithPath:path)
            let local:URL
            if missing.contains(path) {
                // A later file at the sender’s path needs explicit confirmation with Locate
                local=stage.appendingPathComponent("Referenced files/"+UUID().uuidString+"/"+url.lastPathComponent)
            }else{local=try ProjectFolderExport.keepCurve(url,in:stage,identity:saved.designIdentity(for:path))}
            stored[path]=local.path
            return local.path
        }
        for target in targets {
            for (url,identity) in try TargetPreset.generatorFiles(for:target,in:stage,reviewingMissing:true) {
                _=try ProjectFolderExport.keepCurve(url,in:stage,identity:identity)
            }
        }
        return missing.map{"Draft · "+($0 as NSString).lastPathComponent}
    }
}

private extension PatchRecipes {
    // The saved patches no longer need the file that generated them
    var hasFixedMix:Bool {sources?.generated != nil}
}

extension TargetPreset {
    fileprivate static func storedInput(_ value:String,key:String,identity:ExternalInputIdentity,in folder:URL)->URL? {
        let original=URL(fileURLWithPath:value),extensions=key=="c" ? ["icc","icm","mpp"]:["cal"]
        func matches(_ file:URL)->Bool {
            extensions.contains(file.pathExtension.lowercased()) && ProjectFolderExport.regularMember(file,in:folder) &&
                (try? ExternalInputIdentity.capture(file))==identity
        }
        if matches(original) {return original}
        let library=folder.appendingPathComponent("Referenced files")
        let files=FileManager.default.enumerator(at:library,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
        while let file=files?.nextObject() as? URL {
            // Keep the project’s own spelling, which its saved records use
            if matches(file),let name=file.relativePath(in:library) {return library.appendingPathComponent(name)}
        }
        return nil
    }

    private static func unresolvedGenerators(for targets:[URL],in folder:URL)throws->[(target:String,key:String,value:String,identity:ExternalInputIdentity?,optional:Bool)] {
        var missing=[(String,String,String,ExternalInputIdentity?,Bool)]()
        for target in targets {
            let file=target.appendingPathComponent("preset.json")
            guard ProjectFolderExport.regularMember(file,in:target) else{continue}
            let preset=try readRecord(Self.self,at:file)
            guard let recipe=preset.recipes else{continue}
            for key in ["c","C"] {
                guard let value=recipe.values[key],!value.isEmpty,value != "none" else{continue}
                let identity=recipe.fileIdentities?[key]
                if let identity,storedInput(value,key:key,identity:identity,in:folder) != nil {continue}
                missing.append((target.lastPathComponent,key,value,identity,recipe.hasFixedMix))
            }
        }
        return missing
    }

    static func missingGeneratorInputs(for targets:[URL],in folder:URL)throws->[String] {
        try unresolvedGenerators(for:targets,in:folder).filter{!$0.optional}.map{$0.target+" · "+($0.value as NSString).lastPathComponent}
    }

    // The receipt can be the only remaining reference to a profile after the editable draft changes
    static func generatorsToCollect(for targets:[URL],from source:URL,to destination:URL)throws->[(URL,ExternalInputIdentity)] {
        var required=[(URL,ExternalInputIdentity)](),seen=Set<String>()
        for item in try unresolvedGenerators(for:targets,in:destination) {
            if item.optional {
                if let identity=item.identity,let url=try? generatorInput(item.value,key:item.key,identity:identity,in:source),
                   seen.insert(item.key+identity.sha256).inserted {required.append((url,identity))}
                continue
            }
            guard let identity=item.identity else{
                throw WorkError("“"+item.target+"” has no checksum for “"+(item.value as NSString).lastPathComponent+"”. Keep the original files with this project until you restore the verified target.")
            }
            if seen.insert(item.key+identity.sha256).inserted {
                let url=try generatorInput(item.value,key:item.key,identity:identity,in:source)
                required.append((url,identity))
            }
        }
        return required
    }

    private static func generatorInput(_ value:String,key:String,identity:ExternalInputIdentity,in folder:URL)throws->URL {
        if let found=storedInput(value,key:key,identity:identity,in:folder) {return found}
        let original=URL(fileURLWithPath:value),extensions=key=="c" ? ["icc","icm","mpp"]:["cal"]
        guard value.hasPrefix("/"),extensions.contains(original.pathExtension.lowercased()),
              ProjectFolderExport.regularMember(original,in:original.deletingLastPathComponent()),
              (try? ExternalInputIdentity.capture(original))==identity else{
            throw PresetInputIssue(key:key,name:original.lastPathComponent,changed:FileManager.default.fileExists(atPath:value))
        }
        return original
    }

    // Resolve generator files by digest because editing preset.json would invalidate the inventory
    mutating func resolveStoredInputs(in folder:URL)throws {
        guard var recipe=recipes else{return}
        for key in ["c","C"] {
            guard let value=recipe.values[key],!value.isEmpty,value != "none",let identity=recipe.fileIdentities?[key] else{continue}
            recipe.values[key]=try Self.generatorInput(value,key:key,identity:identity,in:folder).path
        }
        recipes=recipe
    }

    /// The recipe with each file the projects hold a copy of. A file they don't hold keeps its recorded path
    func recipes(storedIn projects:[URL])->PatchRecipes? {
        guard var recipe=recipes else{return nil}
        for key in ["c","C"] {
            guard let value=recipe.values[key],!value.isEmpty,value != "none",let identity=recipe.fileIdentities?[key],
                  let file=projects.lazy.compactMap({Self.storedInput(value,key:key,identity:identity,in:$0)}).first else{continue}
            recipe.values[key]=file.path
        }
        return recipe
    }

    static func generatorFiles(for target:URL,in project:URL,reviewingMissing:Bool=false)throws->[(URL,ExternalInputIdentity)] {
        let file=target.appendingPathComponent("preset.json")
        guard ProjectFolderExport.regularMember(file,in:target) else{return []}
        guard let recipe=try readRecord(Self.self,at:file).recipes else{return []}
        return try ["c","C"].compactMap{key in
            guard let identity=recipe.fileIdentities?[key],let value=recipe.values[key],!value.isEmpty,value != "none" else{return nil}
            do{return (try generatorInput(value,key:key,identity:identity,in:project),identity)}
            catch where recipe.hasFixedMix || reviewingMissing && absentExternalInput(value,from:project) {return nil}
        }
    }
}
