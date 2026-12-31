import Foundation

struct PatchReturn {
    let work:OpenWork
    let projectFolder:URL?
    let kept:Bool
    let stage:Int?

    func reopen(in currentFolder:URL?)throws->OpenWork {
        var result=work
        if let old=projectFolder {
            guard let currentFolder else{throw WorkError("The project containing this patch is no longer in the library.")}
            if old.standardizedFileURL != currentFolder.standardizedFileURL {
                let relocate=WorkspaceLocations.fileRelocation(from:old,to:currentFolder)
                result.urls=result.urls.mapValues(relocate)
                result.linkSlots=result.linkSlots.mapValues(relocate)
            }
        }
        _=result.refreshLinkedFiles()
        guard let file=result.record.files.first(where:{$0.id==result.record.selected}) else{throw WorkError("Open the original chart or readings again.")}
        let resolved=try result.url(file)
        guard resolved != result.linkSlots[file.id],FileManager.default.isReadableFile(atPath:resolved.path) else{
            throw WorkError("Locate “"+file.name+"” to inspect these readings again.")
        }
        if let digest=file.digest,try OpenWork.stream(resolved).digest != digest {
            throw WorkError("“"+file.name+"” changed during Spot Read. Open the updated file to inspect its patches.")
        }
        return result
    }
}
