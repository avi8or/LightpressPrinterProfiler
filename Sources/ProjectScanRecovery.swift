import Foundation

extension ProjectScan {
    static func load(_ file:URL)throws->ProjectScan? {
        guard FileManager.default.fileExists(atPath:file.path) else{return nil}
        guard ProjectFolderExport.regularMember(file,in:file.deletingLastPathComponent()) else{
            throw WorkError("Check the example scan file in the project folder.")
        }
        let saved=try JSONDecoder().decode(Self.self,from:Data(contentsOf:file))
        try saved.validateReadings()
        return saved
    }

    struct Recovery {
        let file:URL,backup:URL
        private let observed:LinkedAsset.Stamp

        init?(_ url:URL) {
            let folder=url.deletingLastPathComponent()
            guard url.lastPathComponent=="scan.json",ProjectFolderExport.regularMember(url,in:folder),
                  let stamp=LinkedAsset.Stamp(url) else{return nil}
            file=url;observed=stamp
            backup=folder.appendingPathComponent("Example scan "+UUID().uuidString+".json")
        }

        func setAside(in folder:URL)throws {
            guard file.standardizedFileURL==folder.appendingPathComponent("scan.json").standardizedFileURL,
                  ProjectFolderExport.regularMember(file,in:folder),LinkedAsset.Stamp(file)==observed else{
                throw WorkError("The project or its example scan changed. Reopen the project to check it again.")
            }
            try FileManager.default.moveItem(at:file,to:backup)
        }
    }
}
