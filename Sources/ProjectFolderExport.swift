import Foundation
import Darwin

/// Portable archives share payload bytes while preserving each occurrence’s ID, name and evidence
struct ProjectFolderExport {
    let source:URL
    let name:String
    let imports:[(URL,WorkRecord)]
    let targets:[URL]
    let revisions:[(revision:ProjectRevision,url:URL)]
    /// projectRecord receives replacement paths in the same order as these source URLs
    var referenced:[URL]=[]
    var availableImports:[(URL,WorkRecord)]=[]
    var prepare:(()throws->Void)?=nil
    let projectRecord:([URL],[String])throws->Data
    var missingReferences:[URL] {referenced.filter{!FileManager.default.isReadableFile(atPath:$0.path)}}

    static func regularMember(_ url:URL,in folder:URL)->Bool {
        guard !url.pathComponents.contains(".."),let name=url.relativePath(in:folder) else{return false}
        let root=folder.resolvingSymlinksInPath().standardizedFileURL
        let member=root.appendingPathComponent(name)
        guard url.resolvingSymlinksInPath().standardizedFileURL.path==member.path,member.resolvingSymlinksInPath().standardizedFileURL.path==member.path else{return false}
        let flags=try? member.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
        return flags?.isRegularFile==true && flags?.isSymbolicLink==false
    }

    static func keepCurve(_ selected:URL,in folder:URL,identity:ExternalInputIdentity?=nil,copyOwned:Bool=false)throws->URL {
        let source=selected.resolvingSymlinksInPath()
        guard try source.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true else{throw WorkError("Choose a file instead of a folder or link.")}
        if !copyOwned,regularMember(source,in:folder) {try identity?.verify(source);return source}
        let destination=folder.appendingPathComponent("Referenced files/"+UUID().uuidString+"/"+source.lastPathComponent)
        do {
            try copyTree(source,to:destination)
            try identity?.verify(destination)
            return destination
        }catch{
            try? FileManager.default.removeItem(at:destination.deletingLastPathComponent())
            throw error
        }
    }

    private struct ImportedFiles:Codable {
        let libraryID:String
        let record:WorkRecord
        let paths:[String:String]
        var directoryDates:FileDates?
        var recordDates:FileDates?
        var manifestPath:String?
        var category:String?
        var fileDates:[String:FileDates]?
    }
    private struct Inventory:Codable {
        var imports:[ImportedFiles]
        var revisions:[String]
        var revisionSHA256:[String]?
        var dates:[String:FileDates]?
        var projectDirectoryDates:FileDates?
        var additionalMembers:[String]?
        /// A missing mapping selects the legacy folder layout
        var members:[String:String]?
        var fileSHA256:[String:String]?
        var folders:[String]?
    }
    struct FileDates:Codable {
        struct Exact:Codable,Equatable {
            let seconds:Int,nanoseconds:Int
            init(_ time:timespec){seconds=time.tv_sec;nanoseconds=time.tv_nsec}
            var value:timespec {timespec(tv_sec:seconds,tv_nsec:nanoseconds)}
        }
        let created:Date?,modified:Date?
        var birth:Exact?,mtime:Exact?
        init(_ url:URL)throws {
            let values=try url.resourceValues(forKeys:[.creationDateKey,.contentModificationDateKey])
            created=values.creationDate;modified=values.contentModificationDate
            var info=stat()
            if lstat(url.path,&info)==0 {birth=Exact(info.st_birthtimespec);mtime=Exact(info.st_mtimespec)}
        }
        func apply(to url:URL)throws {
            if let birth,let mtime {
                var list=attrlist()
                list.bitmapcount=UInt16(ATTR_BIT_MAP_COUNT)
                list.commonattr=attrgroup_t(ATTR_CMN_CRTIME | ATTR_CMN_MODTIME)
                var times=[birth.value,mtime.value]
                let status=times.withUnsafeMutableBytes{setattrlist(url.path,&list,$0.baseAddress,$0.count,UInt32(FSOPT_NOFOLLOW))}
                if status==0 {return}
            }
            var attributes=[FileAttributeKey:Any]()
            if let created {attributes[.creationDate]=created}
            if let modified {attributes[.modificationDate]=modified}
            if !attributes.isEmpty {try FileManager.default.setAttributes(attributes,ofItemAtPath:url.path)}
        }
    }
    private func folderName(_ name:String)->String{
        let clean=name.replacingOccurrences(of:"/",with:"-").replacingOccurrences(of:":",with:"-").trimmingCharacters(in:.whitespacesAndNewlines)
        guard !clean.hasPrefix(".") else{return "Project"}
        return Self.folderNamePrefix(clean,maxBytes:120)
    }
    static func folderNamePrefix(_ name:String,maxBytes:Int)->String {
        var result=""
        for character in name {
            guard result.utf8.count+String(character).utf8.count<=maxBytes else{break}
            result.append(character)
        }
        return result.isEmpty ? "Project":result
    }
    static func copyTree(_ original:URL,to destination:URL,dates:[String:FileDates]=[:])throws {
        let fm=FileManager.default
        let keys:Set<URLResourceKey>=[.isDirectoryKey,.isSymbolicLinkKey,.isRegularFileKey]
        let flags=try original.resourceValues(forKeys:keys)
        guard flags.isSymbolicLink != true else{throw WorkError("“"+original.path+"” is a symbolic link. Choose the original file or folder to export.")}
        if flags.isDirectory==true{
            try fm.createDirectory(at:destination,withIntermediateDirectories:true)
            for child in try fm.contentsOfDirectory(at:original,includingPropertiesForKeys:Array(keys)){
                try copyTree(child,to:destination.appendingPathComponent(child.lastPathComponent),dates:dates)
            }
        }else if flags.isRegularFile==true{
            try fm.createDirectory(at:destination.deletingLastPathComponent(),withIntermediateDirectories:true)
            try fm.copyItem(at:original,to:destination)
            // A file locked in Finder copies its lock, which blocks setting dates and removing the copy
            if try destination.resourceValues(forKeys:[.isUserImmutableKey]).isUserImmutable==true {
                var copy=destination,unlocked=URLResourceValues()
                unlocked.isUserImmutable=false;try copy.setResourceValues(unlocked)
            }
        }else{throw WorkError("Couldn’t copy “"+original.path+"”. Choose a regular file or folder.")}
        try (dates[original.standardizedFileURL.path] ?? FileDates(original)).apply(to:destination)
    }
    private struct Snapshot {
        struct File {
            let source:URL,path:String,size:Int
        }
        var files=[String:File]()
        var project=Data()
        var metadata=[String:Data]()
        var fileCount:Int {files.count+metadata.count+1}
        var inventory=Inventory(imports:[],revisions:[],revisionSHA256:[],dates:[:],members:[:],fileSHA256:[:])
        // Most Mac volumes treat names that differ only by case as the same file
        private var locations=Set<String>()
        var folders=Set<String>(),targetSources=[URL](),checks=0,unknownProfiles=0
        let progress:Progress?

        mutating func include(_ url:URL,as path:String,expected:String?=nil)throws->(path:String,digest:String) {
            let flags=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            guard flags.isRegularFile==true,flags.isSymbolicLink != true else{throw WorkError("Choose the original file for “"+url.lastPathComponent+"”.")}
            let (digest,size)=try OpenWork.stream(url,progress:progress)
            guard expected==nil || digest==expected else{throw WorkError("“"+url.lastPathComponent+"” has changed. Locate the original version before exporting.")}
            if let known=files[digest] {return (known.path,digest)}
            let location=locations.insert(path.lowercased()).inserted ? path:"Additional copies/"+UUID().uuidString+"/"+url.lastPathComponent
            files[digest]=File(source:url,path:location,size:size)
            inventory.fileSHA256?[location]=digest
            return (location,digest)
        }
        mutating func member(_ url:URL,as path:String,expected:String?=nil)throws {
            let file=try include(url,as:path,expected:expected)
            if let existing=inventory.members?[path],existing != file.path {throw WorkError("Two files use the same project path “"+path+"”.")}
            inventory.members?[path]=file.path
            inventory.dates?[path]=try FileDates(url)
        }
        mutating func target(_ url:URL,as path:String,project:UUID)throws {
            let flags=try url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            guard flags.isDirectory==true,flags.isSymbolicLink != true else{throw WorkError("Locate the target folder “"+url.lastPathComponent+"”.")}
            let files=try LinkedTargetFolders.targetFiles(url,project:project)
            guard !files.isEmpty else{throw WorkError("Locate the original files for “"+url.lastPathComponent+"”.")}
            targetSources.append(url)
            folders.insert(path)
            inventory.dates?[path]=try FileDates(url)
            for (name,digest) in files {try member(url.appendingPathComponent(name),as:path+"/"+name,expected:digest)}
        }
        func verifyDesignFiles(_ project:ProfileProject)throws {
            func verify(_ path:String?,_ identity:ExternalInputIdentity?)throws {
                guard let path,path != "none",!path.isEmpty else{return}
                guard let member=inventory.members?[path],let hash=inventory.fileSHA256?[member],identity==nil || identity?.sha256==hash else{
                    throw WorkError("Restore the original “"+(path as NSString).lastPathComponent+"” in Patch Design before exporting.")
                }
            }
            let presets=[project.layout].compactMap{$0}+(project.previousTargetDrafts ?? []).map(\.preset)
            for preset in presets {try verify(preset.calibration,preset.calibrationIdentity)}
            for recipes in [project.recipes].compactMap({$0})+presets.compactMap(\.recipes) {
                for key in ["c","C"] {try verify(recipes.values[key],recipes.fileIdentities?[key])}
            }
        }
        var bytes:Int64 {
            files.values.reduce(Int64(project.count)){$0+Int64($1.size)} + metadata.values.reduce(Int64(0)){$0+Int64($1.count)}
        }
    }

    private func snapshot(progress:Progress?)throws->Snapshot {
        try prepare?()
        let fm=FileManager.default
        let missing=missingReferences
        guard missing.isEmpty else{throw WorkError("Locate these design files before exporting.\n"+missing.map(\.path).joined(separator:"\n"))}
        var result=Snapshot(progress:progress)
        let relativeTargets=targets.enumerated().map{index,target in
            target.deletingLastPathComponent().standardizedFileURL.path==source.appendingPathComponent("Targets").standardizedFileURL.path
                ? "Targets/"+target.lastPathComponent:"Generated targets/"+String(index+1)+" - "+folderName(target.lastPathComponent)
        }
        let targetPaths=relativeTargets.map{URL(string:$0.addingPercentEncoding(withAllowedCharacters:.urlPathAllowed)!)!}
        let prefix=source.standardizedFileURL.path+"/"
        let referencedPaths=referenced.map{url in
            let path=url.standardizedFileURL.path
            return path.hasPrefix(prefix+"Referenced files/") ? String(path.dropFirst(prefix.count)):"Referenced files/"+UUID().uuidString+"/"+url.lastPathComponent
        }
        result.project=try projectRecord(targetPaths,referencedPaths)
        let project=try ProjectRecordIssue.decode(result.project)
        let packages=try Self.portableInputs(for:project,source:source,imports:imports,availableImports:availableImports)
        guard revisions.map(\.revision)==project.revisions else{throw WorkError("The project’s profile list changed. Start the export again.")}
        var profiles=[String](),records=[ImportedFiles]()
        for (index,entry) in revisions.enumerated() {
            let revision=entry.revision
            guard !["",".",".."].contains(revision.name),revision.name==(revision.name as NSString).lastPathComponent else{throw WorkError("Profile revision \(index+1) in “\(project.title)” has an invalid filename (“\(revision.name)”). Restore the original project record before exporting.")}
            let profile:URL
            if let package=revision.keptWork {
                guard let occurrence=revision.occurrence,let work=packages.first(where:{$0.0.deletingPathExtension().lastPathComponent==package.uuidString})?.1,
                      let linked=work.record.files.first(where:{$0.id==occurrence && $0.name==revision.name})
                else{throw WorkError("Restore the saved ICC revision “"+revision.name+"” before exporting.")}
                profile=try work.url(linked)
                if work.record.buildInputs[occurrence.uuidString]==nil && revision.originalReadings==nil {result.unknownProfiles+=1}
            }else{
                guard Self.regularMember(entry.url,in:source) else{throw WorkError("Locate the original profile “"+revision.name+"” before exporting.")}
                profile=entry.url
                if revision.originalReadings==nil {result.unknownProfiles+=1}
            }
            let file=try result.include(profile,as:"ICC profiles/r"+String(index+1)+"/"+revision.name)
            try revision.verifyImport(file.digest)
            profiles.append(file.path)
            result.inventory.revisionSHA256?.append(file.digest)
        }
        let roots=Set(ProjectFolders.names)
        for (index,entry) in packages.enumerated() {
            let (package,work)=entry
            let category=package.deletingLastPathComponent().lastPathComponent
            let folder="Imports/"+String(index+1)+" - "+folderName(work.record.name)+"/"
            var paths=[String:String](),dates=[String:FileDates]()
            for file in work.record.files {
                let original=try work.url(file)
                paths[file.id.uuidString]=try result.include(original,as:folder+file.path,expected:file.digest).path
                dates[file.id.uuidString]=try FileDates(original)
            }
            let manifest=package.appendingPathComponent("work.json")
            guard Self.regularMember(manifest,in:package) else{throw WorkError("Restore the import record for “"+work.record.name+"”.")}
            records.append(try ImportedFiles(libraryID:package.deletingPathExtension().lastPathComponent,record:work.record,paths:paths,
                directoryDates:FileDates(package),recordDates:FileDates(manifest),manifestPath:"Import records/"+String(index+1)+".json",
                category:roots.contains(category) ? category:"Readings",fileDates:dates))
            result.checks += work.record.checked==nil ? 0:work.record.checks?.count ?? 0
        }
        result.inventory.imports=records
        result.inventory.revisions=profiles
        result.checks += project.spotChecks?.count ?? 0
        for (path,digest) in try Self.supportingFiles(for:project,in:source) {
            try result.member(source.appendingPathComponent(path),as:path,expected:digest)
        }
        for file in Self.directFiles(project) {
            try result.member(Self.input(file,in:source),as:"Files/"+file.id.uuidString+"/"+file.name,expected:file.digest)
        }
        for (url,path) in zip(referenced,referencedPaths) {
            if !Self.regularMember(url,in:source) {
                guard let identity=project.designIdentity(for:path) else{
                    throw WorkError("Choose “"+url.lastPathComponent+"” in Patch Design to confirm which version to include.")
                }
                try identity.verify(url)
            }
            try result.member(url,as:path)
        }
        for directory in ProjectFolders.packages(in:source) where fm.fileExists(atPath:directory.path) {
            result.inventory.dates?[directory.lastPathComponent]=try FileDates(directory)
        }
        var live=project
        live.targets=targets
        LinkedTargetFolders.resolve(&live)
        var retained=Set(referencedPaths.compactMap{project.designIdentity(for:$0)?.sha256})
        for (target,path) in zip(live.targets,relativeTargets) {
            try result.target(target,as:path,project:project.id)
            for (url,identity) in try TargetPreset.generatorFiles(for:target,in:source) where retained.insert(identity.sha256).inserted {
                let path="Referenced files/"+identity.sha256+"/"+url.lastPathComponent
                try result.member(url,as:path,expected:identity.sha256)
            }
        }
        try result.verifyDesignFiles(project)
        result.inventory.folders=result.folders.sorted()
        result.inventory.projectDirectoryDates=try FileDates(source)
        let record=source.appendingPathComponent("project.json")
        if fm.fileExists(atPath:record.path) {result.inventory.dates?["project.json"]=try FileDates(record)}
        let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        for entry in records {
            if let path=entry.manifestPath {
                result.metadata[path]=try encoder.encode(entry.record)
                result.inventory.dates?[path]=entry.recordDates
            }
        }
        result.metadata["Project files.json"]=try encoder.encode(result.inventory)
        return result
    }

    func preview()throws->String {
        let contents=try snapshot(progress:nil)
        let count=contents.fileCount
        let size=ByteCountFormatter.string(fromByteCount:contents.bytes,countStyle:.file)
        let paths=contents.files.values.map{$0.source}
        let pages=paths.filter{["tif","tiff","pdf","ps","eps"].contains($0.pathExtension.lowercased())}.count
        let logs=paths.filter{$0.pathExtension.lowercased()=="log" || $0.lastPathComponent=="build.json"}.count
        var lines=["\(count) files · About "+size,
                   "Printable files · \(pages)\nICC revisions · \(revisions.count)\nSaved checks · \(contents.checks)\nBuild records and logs · \(logs)"]
        if contents.unknownProfiles>0 {lines.append("Profiles without recorded build inputs · \(contents.unknownProfiles). You can use these profiles, but the export may lack the readings needed to rebuild them.")}
        lines.append("The folder includes copies of linked files. Your working project keeps its links.")
        if !targets.isEmpty {lines.append("Target receipts and logs may contain original file paths, including your user or folder names. Review them before sharing.")}
        return lines.joined(separator:"\n\n")
    }

    static func availableSpace(in directory:URL)->Int64? {
        if let free=try? directory.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,free>0 {return free}
        let attributes=try? FileManager.default.attributesOfFileSystem(forPath:directory.path)
        return (attributes?[.systemFreeSize] as? NSNumber)?.int64Value
    }

    func write(in parent:URL,progress:Progress?=nil,journal:TaskJournal?=nil)throws->URL {
        if progress?.isCancelled==true {throw FileOperationCancelled()}
        let fm=FileManager.default
        let cloud=TargetDestination.isCloud(parent)
        let parent=parent.resolvingSymlinksInPath().standardizedFileURL
        journal?.phase("Checking the current project files")
        let snapshot=try snapshot(progress:progress)
        progress?.totalUnitCount=Int64(snapshot.fileCount)
        progress?.completedUnitCount=0
        for source in [source]+snapshot.targetSources+imports.map({$0.0}){
            let path=source.resolvingSymlinksInPath().standardizedFileURL.path
            guard parent.path != path && !parent.path.hasPrefix(path+"/") else{throw WorkError("Choose a destination outside the folders being exported.")}
        }
        let staging=try BundlePublication.stagingParent(for:parent).appendingPathComponent((cloud ? folderName(name)+"-" : ".lightpress-export-")+UUID().uuidString)
        if let free=Self.availableSpace(in:staging.deletingLastPathComponent()),free<snapshot.bytes {
            throw WorkError("Choose a folder with at least "+ByteCountFormatter.string(fromByteCount:snapshot.bytes,countStyle:.file)+" of free space.")
        }
        try fm.createDirectory(at:staging,withIntermediateDirectories:false)
        do {return try publish(snapshot,staging:staging,in:parent,cloud:cloud,progress:progress,journal:journal)}
        catch let pending as PendingPublication {throw pending}
        catch {try BundlePublication.discardStage(staging,after:error)}
    }
    private func publish(_ snapshot:Snapshot,staging:URL,in parent:URL,cloud:Bool,progress:Progress?,journal:TaskJournal?)throws->URL {
        let fm=FileManager.default,total=snapshot.fileCount
        for folder in snapshot.folders {try fm.createDirectory(at:staging.appendingPathComponent(folder),withIntermediateDirectories:true)}
        for (index,entry) in snapshot.files.enumerated() {
            let (digest,file)=entry
            let destination=staging.appendingPathComponent(file.path)
            if progress?.isCancelled==true {throw FileOperationCancelled()}
            journal?.phase("Copying file \(index+1) of \(total)")
            try Self.copyTree(file.source,to:destination)
            journal?.phase("Verifying copy \(index+1) of \(total)")
            guard Self.regularMember(destination,in:staging),try OpenWork.stream(destination,progress:progress).digest==digest else {
                throw WorkError("“"+file.source.lastPathComponent+"” changed during export. Check the original and try again.")
            }
            progress?.completedUnitCount+=1
        }
        journal?.phase("Writing project records")
        for (path,data) in snapshot.metadata {
            if progress?.isCancelled==true {throw FileOperationCancelled()}
            let manifest=staging.appendingPathComponent(path)
            try fm.createDirectory(at:manifest.deletingLastPathComponent(),withIntermediateDirectories:true)
            try data.write(to:manifest,options:.withoutOverwriting)
            try snapshot.inventory.dates?[path]?.apply(to:manifest)
            progress?.completedUnitCount+=1
        }
        let project=staging.appendingPathComponent("project.json")
        try snapshot.project.write(to:project,options:.withoutOverwriting)
        try snapshot.inventory.dates?["project.json"]?.apply(to:project)
        progress?.completedUnitCount+=1
        try progress?.beginPublication()
        journal?.phase("Finishing export")
        let base=folderName(name)
        var suffix=1
        while true{
            let dest=parent.appendingPathComponent(suffix==1 ? base:base+" ("+String(suffix)+")")
            if fm.fileExists(atPath:dest.path){suffix+=1;continue}
            do{try BundlePublication.publish(staging,to:dest,coordinated:cloud,journal:journal);return dest}
            catch let error as PendingPublication {throw error}
            catch{guard fm.fileExists(atPath:dest.path) else{throw error};suffix+=1}
        }
    }
}

extension ProjectFolderExport {
    static func isExport(_ folder:URL)->Bool {
        FileManager.default.fileExists(atPath:folder.appendingPathComponent("Project files.json").path)
    }

    static func isNative(_ folder:URL)->Bool {
        regularMember(folder.appendingPathComponent("project.json"),in:folder)
    }
    static func restoreNative(_ folder:URL,to destination:URL,filingAs name:String?=nil,externalImports:[URL]=[],journal:TaskJournal?=nil,
                             reviewMissingInputs:@escaping ([String])throws->Void={files in
                                 if !files.isEmpty {throw ProjectImportPlan.MissingInputs(files:files)}
                             })throws->UUID {
        let root=folder.standardizedFileURL,record=root.appendingPathComponent("project.json")
        try WorkspaceLocations.requireWorkspace(destination.deletingLastPathComponent(),outside:root)
        guard regularMember(record,in:root) else{throw WorkError("Choose a folder containing the project’s original project.json.")}
        let data=try Data(contentsOf:record)
        var project=try ProjectRecordIssue.decode(data)
        try project.validatePlannerState()
        try project.fileIncoming(as:name)
        guard workflowTools.indices.contains(project.stage) else{throw WorkError("“\(project.title)” uses an unknown workflow step (\(project.stage)). Open it with the version of Lightpress that saved it.")}
        let scan=root.appendingPathComponent("scan.json")
        // Only a verified copy can set aside a damaged example scan without touching the incoming folder
        if FileManager.default.fileExists(atPath:scan.path),!regularMember(scan,in:root) {throw WorkError("Check the example scan file in the project folder.")}
        try project.locateNativeInputs(from:data,in:root)
        return try WorkspaceLocations.copyForTransfer(project,from:root,to:destination,packages:externalImports,journal:journal){stage,copy in
            journal?.phase("Checking linked files and design inputs")
            guard try Data(contentsOf:stage.appendingPathComponent("project.json"))==data else{throw WorkError("The incoming project changed during import. Try again.")}
            let missing=try copy.collectNativeInputs(in:stage)
            try ownNativeFiles(for:copy,in:stage)
            try reviewMissingInputs(missing+TargetPreset.missingGeneratorInputs(for:copy.targets,in:stage))
            for (path,digest) in try supportingFiles(for:copy,in:stage) {
                if let digest,try OpenWork.stream(stage.appendingPathComponent(path)).digest != digest {
                    throw WorkError("The project file “"+path+"” differs from its saved version.")
                }
            }
        }.id
    }

    // The app lists saved work by its recorded project, so these files would appear in someone else’s project
    private static func foreignPackage(_ record:WorkRecord,in project:ProfileProject)->WorkError {
        WorkError("“"+record.name+"” in “"+project.title+"” belongs to another project. Ask the sender to remove it from this project or send a new copy.")
    }
    private static func ownNativeFiles(for project:ProfileProject,in stage:URL)throws {
        let fm=FileManager.default
        // Bookmarks stay on the sender’s Mac, so a retained copy needs both matching bytes and a matching occurrence
        var retained=[UUID:URL](),linked=[(WorkFile,URL)]()
        func own(_ file:WorkFile,in folder:URL)throws {
            let slot=OpenWork.ownedMember(file,folder)
            guard !file.name.isEmpty,![".",".."].contains(file.name) else{throw WorkError("“\(project.title)” has an invalid file name in “\(file.path)”. Restore the original project record before importing.")}
            if regularMember(slot,in:folder) {
                guard try OpenWork.stream(slot).digest==file.digest else{throw WorkError(file.name+" differs from the original project file.")}
                return
            }
            let parent=slot.deletingLastPathComponent(),marker=parent.appendingPathComponent(".lightpress-link")
            guard regularMember(marker,in:folder),LinkedAsset.id(at:slot)==file.id else{throw WorkError("“"+project.title+"” is missing the original file “"+file.name+"”. Choose Collect Files into Project on the source Mac and transfer the complete project.")}
            let source:URL
            if let local=retained[file.id] {source=local}
            else{
                let availability=LinkedAsset.availability(at:slot)
                guard availability.isVerifiedOriginal else{throw WorkError("Locate the original "+file.name+" before importing this project.")}
                source=availability.location
            }
            let dates=try FileDates(parent)
            try copyTree(source,to:slot)
            guard try OpenWork.stream(slot).digest==file.digest else{throw WorkError("The linked file “"+file.name+"” has changed since you added it to the project.")}
            try fm.removeItem(at:marker)
            let original=parent.appendingPathComponent(".lightpress-original")
            if fm.fileExists(atPath:original.path) {try fm.removeItem(at:original)}
            try dates.apply(to:parent)
        }
        var records=[UUID:WorkRecord]()
        for readings in ProjectFolders.packages(in:stage) where fm.fileExists(atPath:readings.path) {
            for folder in try fm.contentsOfDirectory(at:readings,includingPropertiesForKeys:nil) where folder.pathExtension=="lightpresswork" {
                let work=try OpenWork.package(folder)
                guard work.record.project==nil || work.record.project==project.id else{throw foreignPackage(work.record,in:project)}
                for file in work.record.files {
                    if work.linkSlots[file.id] != nil {linked.append((file,folder))}
                    else if work.record.project==project.id {retained[file.id]=OpenWork.ownedMember(file,folder)}
                }
                if let id=UUID(uuidString:folder.deletingPathExtension().lastPathComponent){records[id]=work.record}
            }
        }
        for file in directFiles(project) {
            try own(file,in:stage)
            retained[file.id]=OpenWork.ownedMember(file,stage)
        }
        for (file,folder) in linked {try own(file,in:folder)}
        for folder in Set(linked.map(\.1)) {_=try OpenWork.package(folder)}
        for revision in project.revisions {
            if let package=revision.keptWork {
                guard let record=records[package],record.project==nil || record.project==project.id,
                      let occurrence=revision.occurrence,record.files.contains(where:{$0.id==occurrence && $0.name==revision.name && $0.isProfile})
                else{throw WorkError("The project is missing the saved profile "+revision.name+" or its original work package.")}
            }else{
                guard revision.name==(revision.name as NSString).lastPathComponent,
                      regularMember(stage.appendingPathComponent("Revisions/"+revision.id.uuidString+"/"+revision.name),in:stage)
                else{throw WorkError("The project is missing the profile "+revision.name+".")}
            }
        }
    }

    struct IncompleteChecks:LocalizedError {
        let files:[String]
        var errorDescription:String? {"Missing spot check files: "+files.joined(separator:", ")}
        var restoredTitle:String {"Restored with \(files.count) missing spot check "+(files.count==1 ? "file":"files")}
        static func restored(_ project:ProfileProject,in folder:URL)->Self? {
            var seen=Set<String>(),missing=[String]()
            for check in project.spotChecks ?? [] where check.status(in:folder) == .missing && seen.insert(check.file).inserted {
                missing.append(check.name.map{$0+" · "+check.file} ?? check.file)
            }
            return missing.isEmpty ? nil:Self(files:missing)
        }
    }
    static func restore(_ folder:URL,in library:URL,recoverIncompleteChecks:Bool=false,projectDirectory:URL?=nil,filingAs name:String?=nil,journal:TaskJournal?=nil,
                        reviewMissingInputs:([String])throws->Void={_ in})throws->UUID {
        let fm=FileManager.default,root=folder.resolvingSymlinksInPath().standardizedFileURL
        func validName(_ name:String)->Bool {
            !name.isEmpty && name != "." && name != ".." && !name.contains("/")
        }
        func member(_ path:String)throws->URL {
            guard path.components(separatedBy:"/").allSatisfy(validName) else{throw WorkError("Invalid project path: "+path)}
            let url=root.appendingPathComponent(path)
            guard url.path==url.resolvingSymlinksInPath().standardizedFileURL.path else{throw WorkError("Project files must be inside the exported folder: "+path)}
            return url
        }
        var project=try ProjectRecordIssue.decode(Data(contentsOf:member("project.json")))
        try project.validatePlannerState()
        try project.fileIncoming(as:name)
        journal?.phase("Checking the exported file list")
        let list=try member("Project files.json"),inventory:Inventory
        do {inventory=try readRecord(Inventory.self,at:list)}
        catch {throw WorkError("Couldn’t read the exported file list for “"+project.title+"”. "+failureDetail(error))}
        var dates=[String:FileDates]()
        for (path,value) in inventory.dates ?? [:] {dates[try member(path).standardizedFileURL.path]=value}
        func copyMember(_ url:URL,to destination:URL)throws {try copyTree(url,to:destination,dates:dates)}
        guard workflowTools.indices.contains(project.stage) else{throw WorkError("“\(project.title)” uses an unknown workflow step (\(project.stage)). Open it with the version of Lightpress that saved it.")}
        guard inventory.revisions.count==project.revisions.count else{
            throw WorkError("“\(project.title)” lists \(project.revisions.count) profile revisions in project.json and \(inventory.revisions.count) in Project files.json. Restore both records from the same export.")
        }
        if let hashes=inventory.revisionSHA256,hashes.count != project.revisions.count {
            throw WorkError("The export of “\(project.title)” has \(hashes.count) checksums for \(project.revisions.count) profiles. Restore Project files.json from the original export.")
        }
        if let check=project.spotChecks?.first(where:{!validName($0.file)}) {
            throw WorkError("“\(project.title)” contains an invalid Spot Read filename (“\(check.file)”). Restore project.json from the original export.")
        }
        let destination=projectDirectory ?? library.appendingPathComponent(project.id.uuidString)
        let nested=WorkspaceLocations.matchingRelocation(from:root,to:root)
        guard nested(library)==nil,nested(destination)==nil else{
            throw WorkError("Choose a working directory outside the incoming portable project.")
        }
        if fm.fileExists(atPath:library.path) {try WorkspaceLocations.requireWorkspace(library,outside:root)}
        else{try TargetDestination.requireLocalFolder(library)}
        guard !fm.fileExists(atPath:destination.path) else{throw WorkError("This project is already in the Library. Open it from the Projects page.")}
        let stage=library.appendingPathComponent(".restore-"+UUID().uuidString),local=stage.appendingPathComponent("Project")
        try fm.createDirectory(at:local,withIntermediateDirectories:true)
        defer{try? fm.removeItem(at:stage)}
        if let members=inventory.members {
            func localURL(_ path:String)throws->URL {
                let parts=path.components(separatedBy:"/")
                guard parts.allSatisfy(validName),parts.first != "project.json",parts.first != "Project files.json",
                      !parts.contains(where:{[".lightpress-link",".lightpress-original"].contains($0) || $0.hasSuffix(".lightpresswork")}) else{
                    throw WorkError("The export contains an invalid project path “"+path+"”.")
                }
                return local.appendingPathComponent(path)
            }
            let folders=inventory.folders ?? []
            for path in folders {try fm.createDirectory(at:localURL(path),withIntermediateDirectories:true)}
            let spots=Set((project.spotChecks ?? []).map{"Spot checks/"+$0.file})
            var required=Set(inventory.revisions)
            for entry in inventory.imports {
                required.formUnion(entry.paths.values)
                if let path=entry.manifestPath {required.insert(path)}
            }
            for (path,payload) in members where !spots.contains(path) {required.insert(payload)}
            for (index,entry) in members.enumerated() {
                let (path,payload)=entry
                journal?.phase("Restoring file \(index+1) of \(members.count)")
                let original=try member(payload),file=try localURL(path)
                var flags=stat()
                if spots.contains(path),!required.contains(payload),inventory.fileSHA256?[payload] != nil,
                   lstat(original.path,&flags) != 0,errno==ENOENT {continue}
                guard regularMember(original,in:root),let expected=inventory.fileSHA256?[payload] else{
                    throw WorkError("Couldn’t verify “"+path+"” in “"+project.title+"”. Restore “"+payload+"” and Project files.json from the same export.")
                }
                try copyMember(original,to:file)
                // A deduplicated payload can also be an ICC revision with its own digest checks
                if !inventory.revisions.contains(payload),try OpenWork.stream(file).digest != expected {
                    throw WorkError("“"+file.lastPathComponent+"” differs from the version in the portable project.")
                }
                try inventory.dates?[path]?.apply(to:file)
            }
            for path in folders.sorted(by:>) {try inventory.dates?[path]?.apply(to:localURL(path))}
            _=try ProofScopeArchive.open(local)
        }else{
            let additional=inventory.additionalMembers ?? []
            journal?.phase("Restoring project files")
            guard additional.allSatisfy({validName($0) && !["project.json","Project files.json","Readings","Revisions","Targets",".restored-targets","Referenced files"].contains($0)}) else{throw WorkError("The export lists an extra project file with an invalid or reserved name.")}
            for name in ["Files","scan.json","Spot checks","Spot readings","Readings","Referenced files","Targets","Revisions"]+additional where fm.fileExists(atPath:root.appendingPathComponent(name).path){
                try copyMember(member(name),to:local.appendingPathComponent(name))
            }
            for directory in ProjectFolders.packages(in:local) where fm.fileExists(atPath:directory.path) {
                for folder in try fm.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil) where folder.pathExtension.lowercased()=="lightpresswork" {
                    let record=try OpenWork.package(folder).record
                    guard record.project==nil || record.project==project.id else{throw foreignPackage(record,in:project)}
                }
            }
        }
        journal?.phase("Checking saved readings and spot checks")
        let missing=(project.spotChecks ?? []).map(\.file).filter{!regularMember(local.appendingPathComponent("Spot checks/"+$0),in:local)}
        if !missing.isEmpty && !recoverIncompleteChecks {throw IncompleteChecks(files:missing)}
        for index in project.spotChecks?.indices ?? 0..<0 where missing.contains(project.spotChecks![index].file) {
            project.spotChecks![index].restoredWithoutFile=true
        }
        let scan=local.appendingPathComponent("scan.json")
        if fm.fileExists(atPath:scan.path),!regularMember(scan,in:local) {throw WorkError("Check the example scan file in the project folder.")}
        for file in directFiles(project) {
            let owned=OpenWork.ownedMember(file,local)
            guard validName(file.name),regularMember(owned,in:local),try OpenWork.stream(owned).digest==file.digest else{throw WorkError("“"+project.title+"” is missing the expected measurement or target “"+file.path+"”, or its contents changed. Restore the complete export.")}
        }
        var packages=[(URL,String)]()
        for (index,entry) in inventory.imports.enumerated() {
            journal?.phase("Restoring package \(index+1) of \(inventory.imports.count)")
            let category=entry.category ?? "Readings"
            guard validName(entry.libraryID),entry.record.project==project.id,ProjectFolders.names.contains(category) else{throw WorkError("The saved import “\(entry.record.name)” in Project files.json has an invalid location or belongs to a different project. Restore the complete export of “\(project.title)”.")}
            let package=stage.appendingPathComponent(entry.libraryID+".lightpresswork")
            try fm.createDirectory(at:package,withIntermediateDirectories:false)
            for file in entry.record.files {
                guard validName(file.name),let path=entry.paths[file.id.uuidString] else{throw WorkError("Missing imported file: "+file.path)}
                let source=try member(path),dest=OpenWork.ownedMember(file,package)
                guard try source.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true else{throw WorkError("Missing exported file: "+path)}
                try fm.createDirectory(at:dest.deletingLastPathComponent(),withIntermediateDirectories:true)
                try copyMember(source,to:dest)
                try entry.fileDates?[file.id.uuidString]?.apply(to:dest)
            }
            if let path=entry.manifestPath {
                let record=try member(path)
                let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
                guard try encoder.encode(WorkRecord.read(at:record))==encoder.encode(entry.record) else{throw WorkError("“"+path+"” doesn’t match Project files.json. Restore both files from the same export of “"+project.title+"”.")}
                try copyMember(record,to:package.appendingPathComponent("work.json"))
            }else{try JSONEncoder().encode(entry.record).write(to:package.appendingPathComponent("work.json"))}
            try entry.recordDates?.apply(to:package.appendingPathComponent("work.json"))
            try entry.directoryDates?.apply(to:package)
            _=try OpenWork.package(package)
            packages.append((package,category))
        }
        for (index,revision) in project.revisions.enumerated(){
            journal?.phase("Checking profile \(index+1) of \(project.revisions.count)")
            let path=inventory.revisions[index]
            guard validName(revision.name) else{throw WorkError("Profile revision \(index+1) in “\(project.title)” has an invalid filename (“\(revision.name)”). Restore project.json from the original export.")}
            let profile=try member(path),digest:String
            if let id=revision.keptWork,let occurrence=revision.occurrence {
                let linked=stage.appendingPathComponent(id.uuidString+".lightpresswork/Files/"+occurrence.uuidString+"/"+revision.name)
                digest=try OpenWork.stream(profile).digest
                guard try OpenWork.stream(linked).digest==digest else{throw WorkError("Linked ICC revision differs from "+path)}
            }else{
                let dir=local.appendingPathComponent("Revisions/"+revision.id.uuidString)
                try fm.createDirectory(at:dir,withIntermediateDirectories:true)
                let destination=dir.appendingPathComponent(revision.name)
                // For direct revisions, restore the inventory ICC over any conflicting staged copy
                digest=try OpenWork.stream(profile).digest
                try revision.verifyImport(digest)
                if let expected=inventory.revisionSHA256?[index],expected != digest {throw WorkError(path+" differs from the ICC revision recorded at export.")}
                if fm.fileExists(atPath:destination.path) {
                    if try OpenWork.stream(destination).digest != digest {
                        try fm.removeItem(at:destination);try copyMember(profile,to:destination)
                    }
                }else{try copyMember(profile,to:destination)}
            }
            try revision.verifyImport(digest)
            if let expected=inventory.revisionSHA256?[index],expected != digest {throw WorkError(path+" differs from the ICC revision recorded at export.")}
        }
        project.targets=try project.targets.enumerated().map{index,url in
            let source=try member(url.path),prefix=String(index+1)+" - "
            let name=source.lastPathComponent
            let inProject=url.path.hasPrefix("Targets/")
            let original=(!inProject && name.hasPrefix(prefix)) ? String(name.dropFirst(prefix.count)):name
            guard validName(original) else{throw WorkError("Target \(index+1) in “\(project.title)” has an invalid folder name (“\(name)”). Restore project.json from the original export.")}
            let relative=inProject ? "Targets/"+original:".restored-targets/"+String(index)+"/"+original
            if inventory.members != nil {
                guard inventory.folders?.contains(url.path)==true else{throw WorkError("The target folder “"+original+"” is missing.")}
                if !inProject {
                    guard url.path.hasPrefix("Generated targets/") else{throw WorkError("“"+url.path+"” is outside the exported target folders. Restore the original export of “"+project.title+"”.")}
                    let to=local.appendingPathComponent(relative)
                    try fm.createDirectory(at:to.deletingLastPathComponent(),withIntermediateDirectories:true)
                    try fm.moveItem(at:local.appendingPathComponent(url.path),to:to)
                }
            }else if !inProject {try copyMember(source,to:local.appendingPathComponent(relative))}
            return destination.appendingPathComponent(relative)
        }
        let generated=local.appendingPathComponent("Generated targets")
        if inventory.members != nil,fm.fileExists(atPath:generated.path),(try fm.contentsOfDirectory(atPath:generated.path)).isEmpty {
            try fm.removeItem(at:generated)
        }
        let stagedTargets=project.targets.map{WorkspaceLocations.relocatedURL($0,from:destination,to:local)}
        for (index,target) in stagedTargets.enumerated() {
            journal?.phase("Checking target \(index+1) of \(stagedTargets.count)")
            let files=try LinkedTargetFolders.targetFiles(target,project:nil)
            guard !files.isEmpty else{throw WorkError("Restore the original target “"+target.lastPathComponent+"” before importing.")}
            if let ref=project.activeGeneratedReference,ref.folderIndex==index,let hash=project.activeTarget,files[ref.filename] != hash {
                throw WorkError("The selected target differs from the project’s saved reference. Restore the original chart before importing.")
            }
        }
        var unresolved=try TargetPreset.missingGeneratorInputs(for:stagedTargets,in:local)
        let saved=project
        var restoredInputs=[String:String]()
        try project.mapDesignFiles{cal in
            if let known=restoredInputs[cal]{return known}
            let name=(cal as NSString).lastPathComponent
            guard validName(name) else{throw WorkError("“"+saved.title+"” has an invalid calibration file path (“"+cal+"”). Restore project.json from the original export.")}
            let portable=cal.hasPrefix("Referenced files/") && cal.components(separatedBy:"/").allSatisfy(validName)
            let relative=portable ? cal:"Referenced files/"+UUID().uuidString+"/"+name
            let file=local.appendingPathComponent(relative)
            // An absolute path in an old export is a hint for relinking and cannot identify a file on this Mac
            if cal.hasPrefix("/") {unresolved.append("Draft · "+name)}
            else {
                if inventory.members==nil,!fm.fileExists(atPath:file.path) {
                    let original=try member(cal)
                    if regularMember(original,in:root) {try copyMember(original,to:file)}
                }
                if regularMember(file,in:local) {try saved.designIdentity(for:cal)?.verify(file)}
                else if inventory.members==nil {unresolved.append("Draft · "+name)}
                else{throw WorkError("The portable project is missing the design file “"+name+"”. Restore the complete backup before importing.")}
            }
            let restored=destination.appendingPathComponent(relative).path
            restoredInputs[cal]=restored;return restored
        }
        try reviewMissingInputs(unresolved)
        journal?.phase("Saving the restored project")
        try project.nativeRecord(in:destination,readingFrom:local).write(to:local.appendingPathComponent("project.json"))
        let sourceRecord=root.appendingPathComponent("project.json")
        try (dates[sourceRecord.path] ?? FileDates(sourceRecord)).apply(to:local.appendingPathComponent("project.json"))
        var installed=[URL]()
        do {
            for (package,category) in packages {
                let kept=projectDirectory==nil ? library.appendingPathComponent("Kept"):local.appendingPathComponent(category)
                try fm.createDirectory(at:kept,withIntermediateDirectories:true)
                let target=kept.appendingPathComponent(package.lastPathComponent)
                try fm.moveItem(at:package,to:target);installed.append(target)
            }
            if projectDirectory != nil {
                for dir in ProjectFolders.names where fm.fileExists(atPath:local.appendingPathComponent(dir).path) {
                    try inventory.dates?[dir]?.apply(to:local.appendingPathComponent(dir))
                }
            }
            try inventory.projectDirectoryDates?.apply(to:local)
            try fm.moveItem(at:local,to:destination)
        }catch{
            for url in installed{try? fm.removeItem(at:url)}
            throw error
        }
        return project.id
    }
}
