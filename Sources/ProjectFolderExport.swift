import Foundation
import Darwin

/// The portable record uses relative paths, including placeholders for missing design inputs.
struct ProjectFolderExport {
    let source:URL
    let name:String
    let imports:[(URL,WorkRecord)]
    let targets:[URL]
    let revisions:[(revision:ProjectRevision,url:URL)]
    /// Files the record names by absolute path; projectRecord gets each one's path in the export, in this order.
    var referenced:[URL]=[]
    var prepare:(()throws->Void)?=nil
    let projectRecord:([URL],[String])throws->Data
    var missingReferences:[URL] {referenced.filter{!Self.regularMember($0,in:source)}}

    static func regularMember(_ url:URL,in folder:URL)->Bool {
        let base=folder.standardizedFileURL.path+"/",path=url.standardizedFileURL.path
        guard path.hasPrefix(base),!url.pathComponents.contains("..") else{return false}
        let root=folder.resolvingSymlinksInPath().standardizedFileURL
        let member=root.appendingPathComponent(String(path.dropFirst(base.count)))
        guard url.resolvingSymlinksInPath().standardizedFileURL.path==member.path,member.resolvingSymlinksInPath().standardizedFileURL.path==member.path else{return false}
        let flags=try? member.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
        return flags?.isRegularFile==true && flags?.isSymbolicLink==false
    }

    static func keepCurve(_ selected:URL,in folder:URL,identity:ExternalInputIdentity?=nil,copyOwned:Bool=false)throws->URL {
        let source=selected.resolvingSymlinksInPath()
        guard try source.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true else{throw WorkError("Choose a regular input file.")}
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
    }
    private struct Inventory:Codable {
        let imports:[ImportedFiles]
        let revisions:[String]
        var revisionSHA256:[String]?
        var dates:[String:FileDates]?
        var projectDirectoryDates:FileDates?
        var additionalMembers:[String]?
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
        guard flags.isSymbolicLink != true else{throw WorkError("Cannot export a symbolic link: "+original.lastPathComponent)}
        if flags.isDirectory==true{
            try fm.createDirectory(at:destination,withIntermediateDirectories:true)
            for child in try fm.contentsOfDirectory(at:original,includingPropertiesForKeys:Array(keys)){
                try copyTree(child,to:destination.appendingPathComponent(child.lastPathComponent),dates:dates)
            }
        }else if flags.isRegularFile==true{
            try fm.createDirectory(at:destination.deletingLastPathComponent(),withIntermediateDirectories:true)
            try fm.copyItem(at:original,to:destination)
        }else{throw WorkError("Cannot copy "+original.lastPathComponent)}
        try (dates[original.standardizedFileURL.path] ?? FileDates(original)).apply(to:destination)
    }
    func write(in parent:URL)throws->URL {
        try prepare?()
        let fm=FileManager.default
        let cloud=TargetDestination.isCloud(parent)
        let parent=parent.resolvingSymlinksInPath().standardizedFileURL
        for source in [source]+targets+imports.map({$0.0}){
            let path=source.resolvingSymlinksInPath().standardizedFileURL.path
            guard parent.path != path && !parent.path.hasPrefix(path+"/") else{throw WorkError("Choose a destination outside the folders being exported.")}
        }
        let staging=try BundlePublication.stagingParent(for:parent).appendingPathComponent((cloud ? folderName(name)+"-" : ".lightpress-export-")+UUID().uuidString)
        var preserve=false
        try fm.createDirectory(at:staging,withIntermediateDirectories:false)
        defer{if !preserve {try? fm.removeItem(at:staging)}}
        var additional=[String]()
        for file in try fm.contentsOfDirectory(at:source,includingPropertiesForKeys:nil) where !["project.json",".restored-targets","Readings"].contains(file.lastPathComponent) {
            try Self.copyTree(file,to:staging.appendingPathComponent(file.lastPathComponent))
            if !["Targets","Revisions","Files","Referenced files","scan.json","Spot checks","Spot readings"].contains(file.lastPathComponent) {additional.append(file.lastPathComponent)}
        }
        let readings=source.appendingPathComponent("Readings")
        if fm.fileExists(atPath:readings.path) {
            for file in try fm.contentsOfDirectory(at:readings,includingPropertiesForKeys:nil) where file.pathExtension != "lightpresswork" {
                try Self.copyTree(file,to:staging.appendingPathComponent("Readings/"+file.lastPathComponent))
            }
        }
        var copies=[URL:URL](),linked=[ImportedFiles]()
        for (index,entry) in imports.enumerated(){
            let (package,record)=entry,work=try OpenWork.package(package)
            var paths=[String:String]()
            let prefix="Imports/"+String(index+1)+" - "+folderName(record.name)+"/"
            for file in work.record.files{
                let parts=file.path.components(separatedBy:"/")
                guard parts.allSatisfy({!$0.isEmpty && $0 != "." && $0 != ".."}) else{throw WorkError("Invalid imported path: "+file.path)}
                var path=prefix+file.path
                if fm.fileExists(atPath:staging.appendingPathComponent(path).path){path="Additional copies/"+file.id.uuidString+"/"+file.name}
                let original=try work.url(file),destination=staging.appendingPathComponent(path)
                try Self.copyTree(original,to:destination)
                copies[original.standardizedFileURL]=destination
                paths[file.id.uuidString]=path
            }
            let manifestPath="Import records/"+String(index+1)+".json"
            try Self.copyTree(package.appendingPathComponent("work.json"),to:staging.appendingPathComponent(manifestPath))
            linked.append(try ImportedFiles(libraryID:package.deletingPathExtension().lastPathComponent,record:work.record,paths:paths,
                directoryDates:FileDates(package),recordDates:FileDates(package.appendingPathComponent("work.json")),manifestPath:manifestPath))
        }
        var targetPaths=[URL]()
        for (index,target) in targets.enumerated(){
            let inProject=target.deletingLastPathComponent().standardizedFileURL.path==source.appendingPathComponent("Targets").standardizedFileURL.path
            let relative=inProject ? "Targets/"+target.lastPathComponent:"Generated targets/"+String(index+1)+" - "+folderName(target.lastPathComponent)
            if !inProject {try Self.copyTree(target,to:staging.appendingPathComponent(relative))}
            else if !fm.fileExists(atPath:staging.appendingPathComponent(relative).path){throw WorkError("Missing target: "+target.lastPathComponent)}
            targetPaths.append(URL(string:relative.addingPercentEncoding(withAllowedCharacters:.urlPathAllowed)!)!)
        }
        var profilePaths=[String](),profileDigests=[String]()
        for (index,entry) in revisions.enumerated(){
            let (revision,url)=entry
            guard revision.name==(revision.name as NSString).lastPathComponent else{throw WorkError("Invalid ICC revision filename.")}
            let path="ICC profiles/r"+String(index+1)+"/"+revision.name,destination=staging.appendingPathComponent(path)
            try fm.createDirectory(at:destination.deletingLastPathComponent(),withIntermediateDirectories:true)
            let original=copies[url.standardizedFileURL] ?? url
            try Self.copyTree(original,to:destination)
            let digest=try OpenWork.stream(destination).digest
            try revision.verifyImport(digest)
            profilePaths.append(path)
            profileDigests.append(digest)
        }
        var referencedPaths=[String]()
        for url in referenced {
            let prefix=source.standardizedFileURL.path+"/",path=url.standardizedFileURL.path
            let owned=path.hasPrefix(prefix+"Referenced files/")
            let relative=owned ? String(path.dropFirst(prefix.count)):"Referenced files/"+UUID().uuidString+"/"+url.lastPathComponent
            if Self.regularMember(url,in:source),!owned {try Self.copyTree(url,to:staging.appendingPathComponent(relative))}
            referencedPaths.append(relative)
        }
        let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        let encoded=try projectRecord(targetPaths,referencedPaths)
        if let project=try? JSONDecoder().decode(ProfileProject.self,from:encoded) {
            let chart=(project.chart.map{[$0.target]+$0.sessions.map(\.file)} ?? [])+(project.chartCompanions ?? [])
            for file in chart+(project.extraReadings ?? [])+project.revisions.compactMap(\.originalReadings) {
                let original=OpenWork.ownedMember(file,source)
                guard LinkedAsset.id(at:original)==file.id else{continue}
                let destination=OpenWork.ownedMember(file,staging),external=LinkedAsset.resolved(original)
                guard try OpenWork.stream(external).digest==file.digest else{throw WorkError("Locate the original "+file.name+" before exporting.")}
                try Self.copyTree(external,to:destination)
                guard try OpenWork.stream(destination).digest==file.digest else{throw WorkError("The exported copy of "+file.name+" differs from the linked file.")}
                let marker=destination.deletingLastPathComponent().appendingPathComponent(".lightpress-link")
                if fm.fileExists(atPath:marker.path){try fm.removeItem(at:marker)}
            }
        }
        try encoded.write(to:staging.appendingPathComponent("project.json"))
        let sourceRecord=source.appendingPathComponent("project.json")
        if fm.fileExists(atPath:sourceRecord.path) {try FileDates(sourceRecord).apply(to:staging.appendingPathComponent("project.json"))}
        var dates=[String:FileDates]()
        if let walk=fm.enumerator(at:staging,includingPropertiesForKeys:[.creationDateKey,.contentModificationDateKey]) {
            for case let file as URL in walk {dates[String(file.path.dropFirst(staging.path.count+1))]=try FileDates(file)}
        }
        if fm.fileExists(atPath:readings.path) {
            dates["Readings"]=try FileDates(readings)
        }
        try encoder.encode(Inventory(imports:linked,revisions:profilePaths,revisionSHA256:profileDigests,dates:dates,
            projectDirectoryDates:FileDates(source),additionalMembers:additional.sorted())).write(to:staging.appendingPathComponent("Project files.json"))
        let base=folderName(name)
        var suffix=1
        while true{
            let dest=parent.appendingPathComponent(suffix==1 ? base:base+" ("+String(suffix)+")")
            if fm.fileExists(atPath:dest.path){suffix+=1;continue}
            do{try BundlePublication.publish(staging,to:dest,coordinated:cloud);return dest}
            catch let error as PendingPublication {preserve=true;throw error}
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
    static func restoreNative(_ folder:URL,to destination:URL)throws->UUID {
        let root=folder.standardizedFileURL,record=root.appendingPathComponent("project.json")
        var project=try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:record))
        try project.validatePlannerState()
        guard workflowTools.indices.contains(project.stage) else{throw WorkError("Unknown workflow stage.")}
        let scan=root.appendingPathComponent("scan.json")
        if FileManager.default.fileExists(atPath:scan.path) {try JSONDecoder().decode(ProjectScan.self,from:Data(contentsOf:scan)).validateReadings()}
        // An intact project copied in Finder still names its previous absolute folder.
        func rebase(_ url:URL)->URL {
            let parts=url.standardizedFileURL.pathComponents
            for i in parts.indices.reversed() where ["Targets",".restored-targets","Referenced files"].contains(parts[i]) {
                let candidate=root.appendingPathComponent(parts[i...].joined(separator:"/"))
                if FileManager.default.fileExists(atPath:candidate.path){return candidate}
            }
            return url
        }
        project.targets=project.targets.map(rebase)
        project.mapDesignFiles{rebase(URL(fileURLWithPath:$0)).path}
        return try WorkspaceLocations.copyForTransfer(project,from:root,to:destination,packages:[]){stage in
            try ownNativeFiles(for:project,in:stage)
        }.id
    }

    private static func ownNativeFiles(for project:ProfileProject,in stage:URL)throws {
        let fm=FileManager.default
        func own(_ file:WorkFile,in folder:URL)throws {
            let slot=OpenWork.ownedMember(file,folder)
            guard !file.name.isEmpty,![".",".."].contains(file.name) else{throw WorkError("Invalid project file name.")}
            if regularMember(slot,in:folder) {
                guard try OpenWork.stream(slot).digest==file.digest else{throw WorkError(file.name+" differs from the original project file.")}
                return
            }
            let parent=slot.deletingLastPathComponent(),marker=parent.appendingPathComponent(".lightpress-link")
            guard regularMember(marker,in:folder),LinkedAsset.id(at:slot)==file.id else{throw WorkError("Missing original project file: "+file.name)}
            let availability=LinkedAsset.availability(at:slot)
            guard availability.state == .linked else{throw WorkError("Locate the original "+file.name+" before importing this project.")}
            let dates=try FileDates(parent)
            try copyTree(availability.location,to:slot)
            guard try OpenWork.stream(slot).digest==file.digest else{throw WorkError("The linked original "+file.name+" differs from the file recorded by the project.")}
            try fm.removeItem(at:marker)
            try dates.apply(to:parent)
        }
        let chart=project.chart.map{[$0.target]+$0.sessions.map(\.file)} ?? []
        for file in chart+(project.chartCompanions ?? [])+(project.extraReadings ?? [])+project.revisions.compactMap(\.originalReadings) {
            try own(file,in:stage)
        }
        let readings=stage.appendingPathComponent("Readings")
        var records=[UUID:WorkRecord]()
        if fm.fileExists(atPath:readings.path) {
            for folder in try fm.contentsOfDirectory(at:readings,includingPropertiesForKeys:nil) where folder.pathExtension=="lightpresswork" {
                let work=try OpenWork.package(folder)
                for file in work.record.files where work.linkSlots[file.id] != nil {try own(file,in:folder)}
                if let id=UUID(uuidString:folder.deletingPathExtension().lastPathComponent){records[id]=work.record}
            }
        }
        for revision in project.revisions {
            if let package=revision.keptWork {
                guard let record=records[package],record.project==nil || record.project==project.id,
                      let occurrence=revision.occurrence,record.files.contains(where:{$0.id==occurrence && $0.name==revision.name && $0.isProfile})
                else{throw WorkError("The project is missing the retained profile "+revision.name+" or its original work package.")}
            }else{
                guard revision.name==(revision.name as NSString).lastPathComponent,
                      regularMember(stage.appendingPathComponent("Revisions/"+revision.id.uuidString+"/"+revision.name),in:stage)
                else{throw WorkError("The project is missing the profile "+revision.name+".")}
            }
        }
    }

    struct IncompleteChecks:LocalizedError {
        let files:[String]
        var errorDescription:String? {"Missing spot-check evidence: "+files.joined(separator:", ")}
    }
    static func restore(_ folder:URL,in library:URL,recoverIncompleteChecks:Bool=false,projectDirectory:URL?=nil)throws->UUID {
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
        let decoder=JSONDecoder()
        var project=try decoder.decode(ProfileProject.self,from:Data(contentsOf:member("project.json")))
        try project.validatePlannerState()
        let inventory=try decoder.decode(Inventory.self,from:Data(contentsOf:member("Project files.json")))
        var dates=[String:FileDates]()
        for (path,value) in inventory.dates ?? [:] {dates[try member(path).standardizedFileURL.path]=value}
        func copyMember(_ url:URL,to destination:URL)throws {try copyTree(url,to:destination,dates:dates)}
        guard workflowTools.indices.contains(project.stage),
              inventory.revisions.count==project.revisions.count,inventory.revisionSHA256.map({$0.count==project.revisions.count}) ?? true,
              (project.spotChecks ?? []).allSatisfy({validName($0.file)}) else{throw WorkError("The exported project record is incomplete.")}
        let destination=projectDirectory ?? library.appendingPathComponent(project.id.uuidString)
        guard !fm.fileExists(atPath:destination.path) else{throw WorkError("This project is already in the Library. Open it from the Projects page.")}
        let stage=library.appendingPathComponent(".restore-"+UUID().uuidString),local=stage.appendingPathComponent("Project")
        try fm.createDirectory(at:local,withIntermediateDirectories:true)
        defer{try? fm.removeItem(at:stage)}
        let additional=inventory.additionalMembers ?? []
        guard additional.allSatisfy({validName($0) && !["project.json","Project files.json","Readings","Revisions","Targets",".restored-targets","Referenced files"].contains($0)}) else{throw WorkError("Invalid additional project member.")}
        for name in ["Files","scan.json","Spot checks","Spot readings","Readings","Referenced files","Targets","Revisions"]+additional where fm.fileExists(atPath:root.appendingPathComponent(name).path){
            try copyMember(member(name),to:local.appendingPathComponent(name))
        }
        let missing=(project.spotChecks ?? []).map(\.file).filter{!regularMember(local.appendingPathComponent("Spot checks/"+$0),in:local)}
        if !missing.isEmpty && !recoverIncompleteChecks {throw IncompleteChecks(files:missing)}
        if fm.fileExists(atPath:local.appendingPathComponent("scan.json").path){
            let scan=try decoder.decode(ProjectScan.self,from:Data(contentsOf:local.appendingPathComponent("scan.json")))
            try scan.validateReadings()
        }
        let direct=(project.chart.map{[$0.target]+$0.sessions.map(\.file)} ?? [])+(project.extraReadings ?? [])+(project.chartCompanions ?? [])
        for file in direct+project.revisions.compactMap(\.originalReadings) {
            guard validName(file.name),try OpenWork.stream(OpenWork.member(file,local)).digest==file.digest else{throw WorkError("Invalid project measurement or target: "+file.path)}
        }
        var packages=[URL]()
        for entry in inventory.imports {
            guard validName(entry.libraryID),entry.record.project==project.id else{throw WorkError("Invalid linked import in the project inventory.")}
            let package=stage.appendingPathComponent(entry.libraryID+".lightpresswork")
            try fm.createDirectory(at:package,withIntermediateDirectories:false)
            for file in entry.record.files {
                guard validName(file.name),let path=entry.paths[file.id.uuidString] else{throw WorkError("Missing imported file: "+file.path)}
                let source=try member(path),dest=OpenWork.member(file,package)
                guard try source.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true else{throw WorkError("Missing exported file: "+path)}
                try fm.createDirectory(at:dest.deletingLastPathComponent(),withIntermediateDirectories:true)
                try copyMember(source,to:dest)
            }
            if let path=entry.manifestPath {
                let record=try member(path)
                let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
                guard try encoder.encode(decoder.decode(WorkRecord.self,from:Data(contentsOf:record)))==encoder.encode(entry.record) else{throw WorkError("The archived import record differs from its inventory.")}
                try copyMember(record,to:package.appendingPathComponent("work.json"))
            }else{try JSONEncoder().encode(entry.record).write(to:package.appendingPathComponent("work.json"))}
            try entry.recordDates?.apply(to:package.appendingPathComponent("work.json"))
            try entry.directoryDates?.apply(to:package)
            _=try OpenWork.package(package)
            packages.append(package)
        }
        for (index,revision) in project.revisions.enumerated(){
            let path=inventory.revisions[index]
            guard validName(revision.name) else{throw WorkError("Invalid ICC revision filename.")}
            let profile=try member(path),digest:String
            if let id=revision.keptWork,let occurrence=revision.occurrence {
                let linked=stage.appendingPathComponent(id.uuidString+".lightpresswork/Files/"+occurrence.uuidString+"/"+revision.name)
                digest=try OpenWork.stream(profile).digest
                guard try OpenWork.stream(linked).digest==digest else{throw WorkError("Linked ICC revision differs from "+path)}
            }else{
                let dir=local.appendingPathComponent("Revisions/"+revision.id.uuidString)
                try fm.createDirectory(at:dir,withIntermediateDirectories:true)
                let destination=dir.appendingPathComponent(revision.name)
                // Historical exports designate the ICC in their inventory as the revision's canonical copy.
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
            guard validName(original) else{throw WorkError("Invalid generated target name.")}
            let relative=inProject ? "Targets/"+original:".restored-targets/"+String(index)+"/"+original
            if !inProject {try copyMember(source,to:local.appendingPathComponent(relative))}
            return destination.appendingPathComponent(relative)
        }
        var restoredInputs=[String:String]()
        try project.mapDesignFiles{cal in
            if let known=restoredInputs[cal]{return known}
            let name=(cal as NSString).lastPathComponent
            guard validName(name) else{throw WorkError("Invalid calibration filename.")}
            let portable=cal.hasPrefix("Referenced files/") && cal.components(separatedBy:"/").allSatisfy(validName)
            let relative=portable ? cal:"Referenced files/"+UUID().uuidString+"/"+name
            if !cal.hasPrefix("/"),let original=try? member(cal),regularMember(original,in:root) {
                if !fm.fileExists(atPath:local.appendingPathComponent(relative).path) {try copyMember(original,to:local.appendingPathComponent(relative))}
                guard regularMember(local.appendingPathComponent(relative),in:local) else{throw WorkError("Could not restore "+name)}
            }
            let restored=destination.appendingPathComponent(relative).path
            restoredInputs[cal]=restored;return restored
        }
        try JSONEncoder().encode(project).write(to:local.appendingPathComponent("project.json"))
        let sourceRecord=root.appendingPathComponent("project.json")
        try (dates[sourceRecord.path] ?? FileDates(sourceRecord)).apply(to:local.appendingPathComponent("project.json"))
        let kept=projectDirectory==nil ? library.appendingPathComponent("Kept"):local.appendingPathComponent("Readings")
        try fm.createDirectory(at:kept,withIntermediateDirectories:true)
        var installed=[URL]()
        do {
            for package in packages {
                let target=kept.appendingPathComponent(package.lastPathComponent)
                try fm.moveItem(at:package,to:target);installed.append(target)
            }
            if projectDirectory != nil {try dates[root.appendingPathComponent("Readings").path]?.apply(to:kept)}
            try inventory.projectDirectoryDates?.apply(to:local)
            try fm.moveItem(at:local,to:destination)
        }catch{
            for url in installed{try? fm.removeItem(at:url)}
            throw error
        }
        return project.id
    }
}
