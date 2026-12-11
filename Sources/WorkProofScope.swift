import Foundation
import ImageIO

/// Portable proof state only refers to verified copies inside this workspace.
struct ProofScopeArchive:Codable {
    struct Asset:Codable {
        var digest:String
        let name:String
        var input:URL?
        enum CodingKeys:String,CodingKey {case name,digest}
        init(_ url:URL,_ digest:String?){input=url;name=url.lastPathComponent;self.digest=digest ?? ""}
        func url(in folder:URL)throws->URL {
            guard digest.count==64,digest.utf8.allSatisfy({(48...57).contains($0)||(97...102).contains($0)}),
                  !name.isEmpty,name != ".",name != "..",name==URL(fileURLWithPath:name).lastPathComponent else{throw WorkError("Invalid file identity in the proof workspace.")}
            let url=folder.appendingPathComponent("Assets").appendingPathComponent(digest).appendingPathComponent(name)
            guard ProofScopeArchive.contains(url,in:folder) else{throw WorkError("A proof asset points outside its workspace.")}
            return url
        }
        mutating func keep(in folder:URL)throws {
            guard let input else{return}
            if digest.isEmpty{digest=try OpenWork.stream(input).digest}
            let dest=try url(in:folder),fm=FileManager.default
            if fm.fileExists(atPath:dest.path){return}
            try fm.createDirectory(at:dest.deletingLastPathComponent(),withIntermediateDirectories:true)
            let temp=dest.deletingLastPathComponent().appendingPathComponent(".incoming-"+UUID().uuidString)
            defer{try? fm.removeItem(at:temp)}
            try fm.copyItem(at:input.resolvingSymlinksInPath(),to:temp)
            guard try OpenWork.stream(temp).digest==digest else{throw WorkError("The proof input changed while it was being saved: "+name)}
            try fm.moveItem(at:temp,to:dest)
        }
    }
    struct Source:Codable {
        var asset:Asset?
        let crop:ProofCrop?,pins:[ProofPoint],marks:[ProofMark],selectedPin:Int?,selectedMark:Int?,assignedSRGB:Bool,framing:ProofFraming?
        func validate(in folder:URL)throws {
            var size=ProofPixels.referenceSize
            if let asset {
                let url=try asset.url(in:folder)
                guard let image=CGImageSourceCreateWithURL(url as CFURL,nil),
                      let info=CGImageSourceCopyPropertiesAtIndex(image,CGImageSourceGetPrimaryImageIndex(image),nil) as? [String:Any],
                      let w=info[kCGImagePropertyPixelWidth as String] as? Int,
                      let h=info[kCGImagePropertyPixelHeight as String] as? Int,
                      (1...Int(Int32.max)).contains(w),(1...Int(Int32.max)).contains(h) else{throw WorkError("Cannot read the archived artwork dimensions: "+asset.name)}
                let orientation=info[kCGImagePropertyOrientation as String] as? Int ?? 1
                guard (1...8).contains(orientation) else{throw WorkError("Invalid archived artwork orientation.")}
                size=orientation>=5 ? (h,w):(w,h)
            }
            let area=crop ?? ProofCrop(x:0,y:0,width:size.width,height:size.height)
            guard area.fits(size.width,size.height),pins.allSatisfy(area.contains) else{throw WorkError("Saved proof crop or points fall outside the artwork.")}
            for mark in marks {
                guard mark.kind.counts.contains(mark.count),area.contains(mark.from),area.contains(mark.to) else{throw WorkError("Saved proof drawing has invalid endpoints or sample count.")}
                let maximum=mark.kind == .line ? mark.count:mark.count*mark.count
                guard (0...maximum).contains(mark.omitted ?? 0),mark.excluded?.allSatisfy({(0..<maximum).contains($0)}) != false else{throw WorkError("Saved proof drawing contains invalid excluded positions.")}
            }
        }
    }
    struct Side:Codable {var asset:Asset?;let intent:ProofIntent,bpc:Bool,paper:Bool}
    let version:Int
    var source:Source,artwork:Source?,ramps:Source?,sides:[Side]
    let presentation:ProofPresentation,view:Int,tool:String,overlay:ProofOverlaySettings?
    static func folder(_ project:URL)->URL {project.appendingPathComponent("Proofing",isDirectory:true)}
    // Foundation resolves an existing parent under /private/tmp differently from a file that has yet to be written.
    private static func contains(_ child:URL,in folder:URL)->Bool {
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
    static func open(_ project:URL)throws->ProofScopeArchive? {
        let folder=folder(project),url=folder.appendingPathComponent("Workspace.json")
        guard FileManager.default.fileExists(atPath:url.path) else{return nil}
        guard contains(url,in:project) else{throw WorkError("The proof workspace points outside the project.")}
        let archive=try JSONDecoder().decode(Self.self,from:Data(contentsOf:url))
        guard archive.version==1,archive.sides.count==2 else{throw WorkError("Unsupported proof workspace version.")}
        try archive.source.validate(in:folder);try archive.artwork?.validate(in:folder);try archive.ramps?.validate(in:folder)
        return archive
    }
    mutating func write(_ project:URL)throws {
        let folder=Self.folder(project),fm=FileManager.default
        guard Self.contains(folder,in:project) else{throw WorkError("Cannot save proof assets outside the project.")}
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        try source.asset?.keep(in:folder);try artwork?.asset?.keep(in:folder);try ramps?.asset?.keep(in:folder)
        for i in sides.indices{try sides[i].asset?.keep(in:folder)}
        let file=folder.appendingPathComponent("Workspace.json"),encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        guard Self.contains(file,in:folder) else{throw WorkError("Cannot save proof settings outside the project.")}
        let data=try encoder.encode(self)
        if (try? Data(contentsOf:file)) != data {try data.write(to:file,options:.atomic)}
    }
}

final class ProofScopeWriter {
    private let queue=DispatchQueue(label:"lightpress.proof.workspace",qos:.utility)
    private var pending=[URL:ProofScopeArchive](),timer:DispatchWorkItem?
    private var errors=[URL:Error]() // accessed on queue
    var failed:((URL,Error)->Void)?
    func schedule(_ archive:ProofScopeArchive,in folder:URL){
        pending[folder]=archive;timer?.cancel()
        let item=DispatchWorkItem{[weak self] in self?.submit()}
        timer=item;DispatchQueue.main.asyncAfter(deadline:.now()+0.25,execute:item)
    }
    private func submit(){
        timer?.cancel();timer=nil
        let work=pending;pending.removeAll()
        for (folder,archive) in work{
            queue.async{[self] in
                do{var copy=archive;try copy.write(folder);errors[folder]=nil}
                catch{errors[folder]=error;DispatchQueue.main.async{[weak self] in self?.failed?(folder,error)}}
            }
        }
    }
    func prepareFlush(_ folder:URL?)->()throws->Void {
        submit()
        return { [self] in
            let error=queue.sync{folder.flatMap{errors[$0]}}
            if let error{throw error}
        }
    }
    func flush(_ folder:URL?)throws {try prepareFlush(folder)()}

}
