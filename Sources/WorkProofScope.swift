import Foundation
import ImageIO

/// Archive assets by name and digest so reopening a project does not depend on its original paths
struct ProofScopeArchive:Codable {
    struct AssetMismatch:LocalizedError {
        let asset:Asset
        var errorDescription:String? {"The archived proof file “"+asset.name+"” is missing or has changed. Relink the original file to reopen this proof."}
    }
    struct Asset:Codable {
        var digest:String
        let name:String
        var input:URL?
        enum CodingKeys:String,CodingKey {case name,digest}
        init(_ url:URL,_ digest:String?){input=url;name=url.lastPathComponent;self.digest=digest ?? ""}
        func url(in folder:URL)throws->URL {
            guard digest.count==64,digest.utf8.allSatisfy({(48...57).contains($0)||(97...102).contains($0)}),
                  !name.isEmpty,name != ".",name != "..",name==URL(fileURLWithPath:name).lastPathComponent else{throw WorkError("The saved proof has an invalid file name or checksum.")}
            let directory=folder.appendingPathComponent("Assets").appendingPathComponent(digest)
            let url=directory.appendingPathComponent(name)
            guard ProofScopeArchive.contains(folder,in:folder.deletingLastPathComponent()),
                  ProofScopeArchive.contains(directory,in:folder),
                  ProofScopeArchive.contains(url,in:directory) else{throw WorkError("A file in this proof points outside the project’s proof folder.")}
            return url
        }
        fileprivate func matches(_ url:URL)throws->Bool {
            guard FileManager.default.fileExists(atPath:url.path) else{return false}
            let flags=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            guard flags.isRegularFile==true,flags.isSymbolicLink==false else{throw WorkError("Invalid archived proof file “"+name+"”.")}
            return try OpenWork.stream(url).digest==digest
        }
        mutating func keep(in folder:URL,verified:inout Set<URL>)throws {
            if digest.isEmpty,let input {digest=try OpenWork.stream(input).digest}
            let dest=try url(in:folder)
            guard verified.insert(dest).inserted else{return}
            if try matches(dest){return}
            guard let input else{throw AssetMismatch(asset:self)}
            try install(from:input,at:dest,relinking:false)
        }
        func relink(from input:URL,in folder:URL)throws {
            try install(from:input,at:url(in:folder),relinking:true)
        }
        private func install(from input:URL,at dest:URL,relinking:Bool)throws {
            let fm=FileManager.default,directory=dest.deletingLastPathComponent()
            let source=input.resolvingSymlinksInPath()
            guard try source.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true else{throw WorkError("Choose the original file or an identical copy.")}
            try fm.createDirectory(at:directory,withIntermediateDirectories:true)
            let temp=directory.appendingPathComponent(".incoming-"+UUID().uuidString)
            try fm.copyItem(at:source,to:temp)
            defer{try? fm.removeItem(at:temp)}
            // Finder's Locked flag travels with the copy and would block its move, replacement and removal
            try? fm.setAttributes([.immutable:false],ofItemAtPath:temp.path)
            // Verify the staged bytes because the source can change during the copy
            guard try matches(temp) else{
                if relinking {throw WorkError("The file differs from the saved copy of “"+name+"”. Choose a file with the same SHA-256 checksum.")}
                throw WorkError("“"+name+"” changed while Lightpress was saving the proof. Reopen the file and save again.")
            }
            if fm.fileExists(atPath:dest.path) {
                if try matches(dest){return}
                _=try fm.replaceItemAt(dest,withItemAt:temp,backupItemName:"Previous-"+UUID().uuidString,
                                       options:[.usingNewMetadataOnly,.withoutDeletingBackupItem])
            }else{try fm.moveItem(at:temp,to:dest)}
        }
    }
    struct Source:Codable {
        var asset:Asset?
        let crop:ProofCrop?,pins:[ProofPoint],marks:[ProofMark],selectedPin:Int?,selectedMark:Int?,assignedSRGB:Bool,framing:ProofFraming?
        var details: [ProofDetailPin]?
        var needsReview:Bool?
        var outputs:ProofPair.OutputHistory?
        func validate(in folder:URL)throws {
            try validateGeometry(at:asset?.url(in:folder))
        }
        func validateGeometry(at url:URL?)throws {
            var size=ProofPixels.referenceSize
            if let url {
                guard let image=CGImageSourceCreateWithURL(url as CFURL,nil),
                      let info=CGImageSourceCopyPropertiesAtIndex(image,CGImageSourceGetPrimaryImageIndex(image),nil) as? [String:Any],
                      let w=info[kCGImagePropertyPixelWidth as String] as? Int,
                      let h=info[kCGImagePropertyPixelHeight as String] as? Int,
                      (1...Int(Int32.max)).contains(w),(1...Int(Int32.max)).contains(h) else{throw WorkError("Cannot read the archived artwork dimensions: "+url.lastPathComponent)}
                let orientation=info[kCGImagePropertyOrientation as String] as? Int ?? 1
                guard (1...8).contains(orientation) else{throw WorkError("Invalid archived artwork orientation.")}
                size=orientation>=5 ? (h,w):(w,h)
            }
            let area=crop ?? ProofCrop(x:0,y:0,width:size.width,height:size.height)
            guard area.fits(size.width,size.height),pins.allSatisfy(area.contains) else{throw WorkError("The saved crop or a sample point falls outside the artwork.")}
            guard ProofDetailPin.valid(details ?? [], in: area) else { throw WorkError("The saved proof contains invalid pinned details.") }
            for mark in marks {try mark.validate(in:area)}
        }
    }
    struct Side:Codable {
        var asset:Asset?
        let intent:ProofIntent,bpc:Bool,paper:Bool
        var occurrence:UUID?,projectID:UUID?,basis:ProfileBasis?
        var printCalibration:PrintCalibration?
        var measurementMode:String?
        var originalFile:Data?
        var paperWhitePreview:PaperWhiteEdit?,paperWhiteEdit:PaperWhiteEdit?
        func verifiedCopy(_ asset:Asset,in folder:URL)throws->CatalogProfile {
            let url=try asset.url(in:folder)
            guard var copy=ProfileCatalog.entry(url,source:.imported,origin:"Saved proof",basis:basis),copy.digest==asset.digest else{
                throw WorkError("Cannot verify archived proof profile: "+asset.name)
            }
            let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
            copy.savedProof=try .init(occurrence:occurrence,projectID:projectID,basis:encoder.encode(basis),calibration:encoder.encode(printCalibration),measurementMode:measurementMode,originalFile:originalFile)
            copy.printCalibration=printCalibration;copy.measurementMode=measurementMode;copy.paperWhiteEdit=paperWhiteEdit
            return copy
        }
    }
    let version:Int
    var source:Source,artwork:Source?,ramps:Source?,sides:[Side]
    let presentation:ProofPresentation,view:Int,tool:String,overlay:ProofOverlaySettings?
    var hasWork:Bool {
        // Opening the view can change framing and overlays before a proof exists
        if sides.contains(where:{$0.asset != nil}) {return true}
        for case let state? in [source,artwork,ramps] {
            if state.asset != nil || state.crop != nil || !state.pins.isEmpty || !state.marks.isEmpty || state.details?.isEmpty==false {return true}
        }
        return false
    }
    mutating func relocateInputs(_ move:(URL)->URL) {
        if let url=source.asset?.input {source.asset?.input=move(url)}
        if let url=artwork?.asset?.input {artwork?.asset?.input=move(url)}
        if let url=ramps?.asset?.input {ramps?.asset?.input=move(url)}
        for i in sides.indices {if let url=sides[i].asset?.input {sides[i].asset?.input=move(url)}}
    }
    static func folder(_ project:URL)->URL {project.appendingPathComponent("Proofing",isDirectory:true)}
    // Resolve the existing ancestor first so missing paths under /private/tmp use the same base
    static func contains(_ child:URL,in folder:URL)->Bool {
        func resolvedPath(_ url:URL)->String? {
            let fm=FileManager.default
            var existing=url,remaining=[String]()
            while !fm.fileExists(atPath:existing.path) {
                guard (try? fm.destinationOfSymbolicLink(atPath:existing.path))==nil else{return nil}
                let parent=existing.deletingLastPathComponent();guard parent.path != existing.path else{return nil}
                remaining.append(existing.lastPathComponent);existing=parent
            }
            return remaining.reversed().reduce(existing.resolvingSymlinksInPath()){$0.appendingPathComponent($1)}.path
        }
        guard let base=resolvedPath(folder),let destination=resolvedPath(child) else{return false}
        return destination.hasPrefix(base+"/")
    }
    private static let lock=NSLock()
    private static var activity=[String:(LinkedAsset.Stamp,Bool)]()
    private static func workspace(_ project:URL)throws->URL? {
        let folder=folder(project),file=folder.appendingPathComponent("Workspace.json")
        var item=stat()
        for (url,kind) in [(folder,S_IFDIR),(file,S_IFREG)] {
            guard lstat(url.path,&item)==0 else{
                if errno==ENOENT {return nil}
                throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO)
            }
            guard item.st_mode & S_IFMT == kind else{throw WorkError("The proof workspace must be a regular file inside the project.")}
        }
        return file
    }
    static func hasSavedWork(in project:URL)->Bool {
        // A menu lookup must not treat unreadable or unusually large proof records as blank projects
        do {
            guard let url=try workspace(project) else{return false}
            guard let stamp=LinkedAsset.Stamp(url),stamp.size<=65536 else{return true}
            if let (prior,active)=lock.withLock({activity[url.path]}),prior==stamp {return active}
            let active=try metadata(url).hasWork
            lock.withLock{activity[url.path]=(stamp,active)}
            return active
        }catch{return true}
    }
    private static func metadata(_ url:URL)throws->ProofScopeArchive {
        let archive:Self
        do{archive=try JSONDecoder().decode(Self.self,from:Data(contentsOf:url))}
        catch{throw WorkError(failureDetail(error,at:url))}
        guard archive.version==1 else{throw WorkError("This proof uses workspace format \(archive.version). Open it in the version of Lightpress that saved it.\n"+url.path)}
        guard archive.sides.count==2 else{throw WorkError("The saved proof has \(archive.sides.count) sides. Restore a workspace with both A and B.\n"+url.path)}
        return archive
    }
    static func open(_ project:URL,checking:((URL)throws->Void)?=nil)throws->ProofScopeArchive? {
        guard let file=try workspace(project) else{return nil}
        try checking?(file)
        let archive=try metadata(file),folder=folder(project)
        let sources=[archive.source,archive.artwork,archive.ramps].compactMap{$0}
        // Validate paths and built-in ramp geometry before offering to relink missing files
        let assets=sources.compactMap(\.asset)+archive.sides.compactMap(\.asset)
        let paths=try assets.map{try $0.url(in:folder)}
        for source in sources where source.asset==nil {try source.validate(in:folder)}
        var verified=Set<URL>()
        for (asset,path) in zip(assets,paths) where verified.insert(path).inserted {
            try checking?(path)
            guard try asset.matches(path) else{throw AssetMismatch(asset:asset)}
        }
        for source in sources where source.asset != nil {try source.validate(in:folder)}
        return archive
    }
    // Project copies can share ICC bytes and occurrence IDs across distinct owners
    static func rebindCopiedRevisions(in stage:URL,from source:ProfileProject,to destination:ProfileProject)throws {
        guard source.id != destination.id,let file=try workspace(stage) else{return}
        var archive=try metadata(file),changed=false
        func copied(_ owner:UUID?,_ occurrence:UUID,_ digest:String)->ProofPair.OutputHistory.Revision? {
            guard owner==source.id else{return nil}
            let originals=source.revisions.filter{($0.occurrence ?? $0.id)==occurrence}
            guard originals.count==1,let revision=originals.first,
                  revision.importedSHA256==nil || revision.importedSHA256==digest else{return nil}
            let copies=destination.revisions.filter{$0.id==revision.id}
            guard copies.count==1,let copy=copies.first else{return nil}
            changed=true
            return .occurrence(destination.id,copy.occurrence ?? copy.id)
        }
        for index in archive.sides.indices {
            let side=archive.sides[index]
            guard let occurrence=side.occurrence,let asset=side.asset,
                  case let .occurrence(owner,id)?=copied(side.projectID,occurrence,asset.digest) else{continue}
            archive.sides[index].projectID=owner;archive.sides[index].occurrence=id
        }
        archive.source.outputs?.rebind(copied)
        archive.artwork?.outputs?.rebind(copied)
        archive.ramps?.outputs?.rebind(copied)
        if changed {try archive.write(stage)}
    }
    mutating func write(_ project:URL,owner:UUID?=nil)throws {
        let workspace=owner.map{ProofWorkspace($0,project)}
        try workspace?.verify()
        let folder=Self.folder(project),fm=FileManager.default
        _=try Self.workspace(project)
        guard version==1,sides.count==2 else{throw WorkError("Check the proof workspace version and selected sides.")}
        try presentation.validate()
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        var verified=Set<URL>()
        try source.asset?.keep(in:folder,verified:&verified)
        try artwork?.asset?.keep(in:folder,verified:&verified)
        try ramps?.asset?.keep(in:folder,verified:&verified)
        for i in sides.indices{try sides[i].asset?.keep(in:folder,verified:&verified)}
        // A saved asset can differ from the live source by the time the workspace is published
        try source.validate(in:folder)
        try artwork?.validate(in:folder)
        try ramps?.validate(in:folder)
        let file=folder.appendingPathComponent("Workspace.json"),encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        guard Self.contains(file,in:folder) else{throw WorkError("Cannot save proof settings outside the project.")}
        let data=try encoder.encode(self)
        // An artwork copy can outlast a project move or replacement
        try workspace?.verify()
        if (try? Data(contentsOf:file)) != data {try data.write(to:file,options:.atomic)}
    }
}

extension ProofPair {
    func validateGeometry(at image:URL)throws {
        let source=ProofScopeArchive.Source(asset:nil,crop:crop,pins:points,marks:marks ?? [],selectedPin:nil,selectedMark:nil,assignedSRGB:false,framing:nil,details:details)
        try source.validateGeometry(at:image)
    }
}

struct ProofStorage {
    struct Copy:Equatable {
        let url:URL,stamp:LinkedAsset.Stamp
    }
    let project:URL
    private(set) var bytes:Int64=0,unused=[Copy]()
    var unusedBytes:Int64 {unused.reduce(0){$0+$1.stamp.size}}

    init(project:URL,packages:[URL],live:Set<String>)throws {
        self.project=project
        let fm=FileManager.default,folder=ProofScopeArchive.folder(project)
        let assets=folder.appendingPathComponent("Assets",isDirectory:true)
        guard let current=try ProofScopeArchive.open(project) else{throw WorkError("Save the proof workspace before reviewing its storage.")}
        var protected=live
        func include(_ archive:ProofScopeArchive) {
            let images=[archive.source,archive.artwork,archive.ramps].compactMap{$0?.asset?.digest}
            protected.formUnion(images+archive.sides.compactMap{$0.asset?.digest})
        }
        include(current)
        for file in try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil) {
            let name=file.lastPathComponent
            guard name != "Workspace.json",name.hasPrefix("Workspace") || name.hasPrefix("Previous-") else{continue}
            guard ProjectFolderExport.regularMember(file,in:folder) else{throw WorkError("Restore the original recovery file before cleaning up this proof.\n"+file.path)}
            let backup:ProofScopeArchive
            do{backup=try JSONDecoder().decode(ProofScopeArchive.self,from:Data(contentsOf:file))}
            catch{throw WorkError("Check the recovery copy before cleaning up this proof. "+failureDetail(error,at:file))}
            guard backup.version==1 else{throw WorkError("The recovery copy uses format \(backup.version). Open it in the version of Lightpress that saved it before cleanup.\n"+file.path)}
            include(backup)
        }
        let roots=Set((packages+ProjectFolders.packages(in:project)+[project]).map(\.standardizedFileURL))
        for root in roots where fm.fileExists(atPath:root.path) {
            for work in try fm.contentsOfDirectory(at:root,includingPropertiesForKeys:nil) where work.pathExtension.lowercased()=="lightpresswork" {
                let file=work.appendingPathComponent("work.json")
                guard ProjectFolderExport.regularMember(file,in:root) else{throw WorkError("Reconnect or repair the package before cleanup. Its record is missing or outside the package folder.\n"+file.path)}
                let record:WorkRecord
                do{record=try JSONDecoder().decode(WorkRecord.self,from:Data(contentsOf:file))}
                catch{throw WorkError("Lightpress can’t check the references in “"+work.lastPathComponent+"” before cleanup. "+failureDetail(error,at:file))}
                if let pair=record.proofPair {protected.formUnion([pair.imageDigest,pair.a.digest,pair.b.digest])}
                for member in record.files {
                    let slot=OpenWork.ownedMember(member,work)
                    if LinkedAsset.id(at:slot) != nil {
                        guard let hash=member.digest ?? LinkedAsset.original(at:slot)?.digest else{throw WorkError("Verify the link to “"+member.name+"” before cleanup.")}
                        protected.insert(hash)
                    }
                }
            }
        }
        guard fm.fileExists(atPath:assets.path) else{return}
        func directory(_ url:URL)throws->Bool {
            let values=try url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            return values.isDirectory==true && values.isSymbolicLink==false
        }
        guard try directory(folder),try directory(assets) else{throw WorkError("Only local proof copies can be cleaned up.")}
        for bucket in try fm.contentsOfDirectory(at:assets,includingPropertiesForKeys:nil) where try directory(bucket) {
            let digest=bucket.lastPathComponent
            for url in try fm.contentsOfDirectory(at:bucket,includingPropertiesForKeys:nil) {
                guard ProjectFolderExport.regularMember(url,in:assets),let stamp=LinkedAsset.Stamp(url) else{continue}
                bytes+=stamp.size
                let name=url.lastPathComponent
                guard !name.hasPrefix("."),!name.hasPrefix("Previous-"),!protected.contains(digest) else{continue}
                let asset=ProofScopeArchive.Asset(url,digest)
                guard (try? asset.url(in:folder))?.standardizedFileURL==url.standardizedFileURL,try asset.matches(url) else{continue}
                unused.append(Copy(url:url,stamp:stamp))
            }
        }
        unused.sort{$0.url.path<$1.url.path}
    }

    func remove(rechecking current:Self,move:(URL)throws->Void)throws {
        let changed=WorkError("The proof files or references changed. Review the list again before cleanup.")
        guard current.project==project,current.unused==unused else{throw changed}
        for item in unused {
            let root=ProofScopeArchive.folder(project).appendingPathComponent("Assets")
            guard ProjectFolderExport.regularMember(item.url,in:root),LinkedAsset.Stamp(item.url)==item.stamp else{throw changed}
            try move(item.url)
        }
    }
}

struct ProofWorkspace:Hashable {
    let id:UUID,folder:URL
    init(_ id:UUID,_ folder:URL){
        self.id=id
        self.folder=URL(fileURLWithPath:folder.standardizedFileURL.path,isDirectory:true)
    }
    struct Prepared {
        let workspace:ProofWorkspace,archive:ProofScopeArchive
        private let stamps:[URL:LinkedAsset.Stamp]
        init(_ workspace:ProofWorkspace)throws {
            try workspace.verify()
            var checked=[URL:LinkedAsset.Stamp]()
            let reading=try ProofScopeArchive.open(workspace.folder){path in
                guard let stamp=LinkedAsset.Stamp(path) else{throw WorkError("Restore the missing proof file and try again.\n"+path.path)}
                checked[path]=stamp
            }
            guard let reading else{throw WorkError("No proof workspace.")}
            self.workspace=workspace;archive=reading;stamps=checked
        }
        func current(in scope:ProofWorkspace)->Bool {
            workspace==scope && stamps.allSatisfy{
                ProjectFolderExport.regularMember($0.key,in:scope.folder) && LinkedAsset.Stamp($0.key)==$0.value
            }
        }
    }
    func verify()throws {
        struct Identity:Decodable {let id:UUID}
        let record=folder.appendingPathComponent("project.json")
        guard ProjectFolderExport.isNative(folder),!ProjectFolderExport.isExport(folder) else{
            throw WorkError("The original working folder is unavailable. Use Locate in Workspace settings before retrying.\n"+folder.path)
        }
        let saved:Identity
        do{saved=try JSONDecoder().decode(Identity.self,from:Data(contentsOf:record))}
        catch{throw WorkError(failureDetail(error,at:record))}
        guard saved.id==id else{throw WorkError("This folder belongs to another project. Use Locate in Workspace settings to reconnect the original folder.\n"+folder.path)}
    }
}

final class ProofScopeWriter {
    private let queue=DispatchQueue(label:"lightpress.proof.workspace",qos:.utility)
    private var pending=[ProofWorkspace:ProofScopeArchive](),timer:DispatchWorkItem?
    // Menus need pending saves without waiting for image copies on the writer queue
    private let lock=NSLock()
    private var active=[UUID:ProofWorkspace]()
    // The last submitted save of each workspace, until it succeeds
    private var newest=[ProofWorkspace:UUID]()
    // Only a later save of the same workspace can clear a failed snapshot
    private var unsaved=[ProofWorkspace:(archive:ProofScopeArchive,error:Error,id:UUID)]()
    var failed:((ProofWorkspace,Error)->Void)?
    func hasWork(in workspace:ProofWorkspace)->Bool {
        if pending[workspace]?.hasWork==true {return true}
        if lock.withLock({active.values.contains(workspace)}) {return true}
        return ProofScopeArchive.hasSavedWork(in:workspace.folder)
    }
    func schedule(_ archive:ProofScopeArchive,in workspace:ProofWorkspace){
        pending[workspace]=archive;timer?.cancel()
        let item=DispatchWorkItem{[weak self] in self?.submit()}
        timer=item;DispatchQueue.main.asyncAfter(deadline:.now()+0.25,execute:item)
    }
    private func submit(){
        timer?.cancel();timer=nil
        let work=pending;pending.removeAll()
        for (workspace,archive) in work{
            let id=UUID()
            lock.withLock {
                newest[workspace]=id
                if archive.hasWork {active[id]=workspace}
            }
            queue.async{[self] in
                write(archive,in:workspace,id:id)
                if let failure=unsaved[workspace] {
                    DispatchQueue.main.async{[weak self] in
                        // A newer save or a successful retry can overtake this report, which would replace a later message
                        guard let self,pending[workspace]==nil,lock.withLock({self.newest[workspace]==id}) else{return}
                        failed?(workspace,failure.error)
                    }
                }
            }
        }
    }
    private func write(_ archive:ProofScopeArchive,in workspace:ProofWorkspace,id:UUID) {
        let replaced=unsaved[workspace]?.id
        do{
            var copy=archive
            try copy.write(workspace.folder,owner:workspace.id)
            unsaved[workspace]=nil
        } catch {unsaved[workspace]=(archive,error,id)}
        lock.withLock {
            if let replaced,replaced != id {active[replaced]=nil}
            if unsaved[workspace]==nil {
                active[id]=nil
                if newest[workspace]==id {newest[workspace]=nil}
            }
        }
    }
    func prepareFlush(_ location:ProofWorkspace?)->()throws->Void {
        submit()
        return { [self] in
            try queue.sync {
                let workspaces=unsaved.keys.filter{location==nil || $0==location}.sorted{$0.folder.path<$1.folder.path}
                var problems=[String]()
                for workspace in workspaces {
                    if let pending=unsaved[workspace] {write(pending.archive,in:workspace,id:pending.id)}
                    if let failure=unsaved[workspace] {problems.append(failureDetail(failure.error,at:workspace.folder))}
                }
                if !problems.isEmpty {
                    throw WorkError("Lightpress couldn’t save these proof workspaces. Restore access to the folders and original files, then retry.\n\n"+problems.joined(separator:"\n\n"))
                }
            }
        }
    }
    func flush(_ workspace:ProofWorkspace?)throws {try prepareFlush(workspace)()}
    func requireSavedBeforeRestore(_ id:UUID)throws {
        submit()
        try queue.sync {
            // A backup can reuse both the original project ID and its missing folder
            if let failed=unsaved.first(where:{$0.key.id==id}) {
                throw WorkError("An unsaved proof belongs to this project. Locate the original folder before restoring the backup.\n\n"+failureDetail(failed.value.error,at:failed.key.folder))
            }
        }
    }
    func prepareStorage(_ workspace:ProofWorkspace,packages:[URL],live:Set<String>,removing reviewed:ProofStorage?=nil)->()throws->ProofStorage {
        let flush=prepareFlush(nil)
        return { [self] in
            try flush()
            return try queue.sync {
                try workspace.verify()
                let current=try ProofStorage(project:workspace.folder,packages:packages,live:live)
                if let reviewed {
                    try workspace.verify()
                    try reviewed.remove(rechecking:current){try FileManager.default.trashItem(at:$0,resultingItemURL:nil)}
                }
                return current
            }
        }
    }
    func relocate(_ id:UUID,from old:URL,to folder:URL) {
        let move=WorkspaceLocations.fileRelocation(from:old,to:folder)
        let source=ProofWorkspace(id,old),target=ProofWorkspace(id,folder)
        lock.withLock {active=active.mapValues{$0==source ? target:$0}}
        let work=pending;pending.removeAll()
        for (location,var copy) in work {
            copy.relocateInputs(move)
            pending[location==source ? target:location]=copy
        }
        queue.async { [self] in
            let retry=unsaved;unsaved.removeAll()
            for (location,var failure) in retry {
                failure.archive.relocateInputs(move)
                unsaved[location==source ? target:location]=failure
            }
        }
    }
}
