import Foundation

// Folder listings return paths with every symlink followed, even when the folder was named through a link.
// These compare what two spellings refer to. ProjectFolderExport.regularMember decides whether a file may be used.
extension URL {
    /// The path with symlinks followed, including when the last components don’t exist yet
    var resolvedPath:String {
        var existing=standardizedFileURL,missing=[String]()
        while existing.path != "/" {
            if let real=realpath(existing.path,nil) {
                defer{free(real)}
                return missing.reversed().reduce(String(cString:real)){$0+"/"+$1}
            }
            missing.append(existing.lastPathComponent);existing.deleteLastPathComponent()
        }
        return "/"+missing.reversed().joined(separator:"/")
    }

    func isSameLocation(as other:URL)->Bool {resolvedPath==other.resolvedPath}

    /// The item’s path inside the folder, or nil when it is elsewhere. A link keeps its own name.
    func relativePath(in folder:URL)->String? {
        func name(_ path:String,_ base:String)->String? {
            let prefix=base=="/" ? base:base+"/"
            return path.hasPrefix(prefix) && path != prefix ? String(path.dropFirst(prefix.count)):nil
        }
        let item=standardizedFileURL
        return name(item.path,folder.standardizedFileURL.path) ??
            name(item.deletingLastPathComponent().resolvedPath+"/"+item.lastPathComponent,folder.resolvedPath)
    }
}
