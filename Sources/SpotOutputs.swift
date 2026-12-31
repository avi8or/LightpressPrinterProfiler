import Foundation

struct SpotOutputs {
    // spotread truncates its positional log at launch and prefixes the entire sensitivity path with “xyz”
    static let staged=["log":"readings.tsv","oneSpectrum":"reading.sp","tile":"white.sp","sensitivity":"sensitivity.cmf"]
    private let files:[String:URL]

    init(_ values:[String:String],interactive:URL?=nil)throws {
        var files=[String:URL]()
        for (key,basename) in Self.staged {
            guard let path=values[key] else{continue}
            guard path.hasPrefix("/"),!path.hasSuffix("/"),path.rangeOfCharacter(from:.controlCharacters)==nil else{
                throw WorkError("Choose a full output path without control characters.")
            }
            let destination=URL(fileURLWithPath:path)
            files[basename]=destination
            if key=="sensitivity" {files["xyz"+basename]=destination.deletingLastPathComponent().appendingPathComponent("xyz"+destination.lastPathComponent)}
        }
        let fm=FileManager.default
        var paths=Set<String>()
        for file in Array(files.values)+[interactive].compactMap({$0}) {
            let parent=file.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
            let resolved=parent.appendingPathComponent(file.lastPathComponent).path
            var info=stat(),directory:ObjCBool=false
            guard paths.insert(resolved.lowercased()).inserted else{throw WorkError("Choose a different file for each output. “\(file.lastPathComponent)” is already selected.")}
            guard lstat(file.path,&info) != 0,errno==ENOENT else{throw WorkError("“\(file.path)” already exists. Choose a new output file for this connection.")}
            guard fm.fileExists(atPath:parent.path,isDirectory:&directory),directory.boolValue,fm.isWritableFile(atPath:parent.path) else{
                throw WorkError("Choose a writable folder for “\(file.lastPathComponent)”.")
            }
        }
        self.files=files
    }

    func publish(from folder:URL,calibrationOnly:Bool=false)throws {
        var failures=[String]()
        let fm=FileManager.default
        for name in files.keys.sorted() where !name.hasPrefix("xyz") {
            guard let url=files[name] else{continue}
            let source=folder.appendingPathComponent(name)
            if calibrationOnly,name==Self.staged["oneSpectrum"],!fm.fileExists(atPath:source.path){continue}
            do {
                if let partner=files["xyz"+name] {
                    let second=folder.appendingPathComponent("xyz"+name)
                    for member in [source,second] {try SpotOptions.validateFile(member,key:"observerFile")}
                    try fm.copyItem(at:source,to:url)
                    let created=try fm.attributesOfItem(atPath:url.path)[.systemFileNumber] as? NSNumber
                    do {try fm.copyItem(at:second,to:partner)}
                    catch {
                        if let created,let current=try? fm.attributesOfItem(atPath:url.path)[.systemFileNumber] as? NSNumber,created==current {
                            try fm.removeItem(at:url)
                        }
                        throw error
                    }
                }else {
                    if name != Self.staged["log"] {try SpotOptions.validateFile(source,key:"-R")}
                    try fm.copyItem(at:source,to:url)
                }
            }catch{failures.append("Couldn’t save “\(url.path)”. "+failureDetail(error))}
        }
        if !failures.isEmpty {throw WorkError(failures.joined(separator:"\n"))}
    }
}
