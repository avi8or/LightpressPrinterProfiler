import AppKit

/// Copies installed by Lightpress live together so uninstall can verify both their owner and their bytes.
struct ProfileInstallation {
    let root:URL
    static var current:Self {
        Self(root:FileManager.default.urls(for:.libraryDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("ColorSync/Profiles/Lightpress Printer Profiler",isDirectory:true))
    }
    private func location(_ profile:CatalogProfile)throws->URL {
        guard profile.digest.count==64,profile.digest.allSatisfy(\.isHexDigit) else{throw WorkError("The ICC has no verified file identity.")}
        let fm=FileManager.default
        if fm.fileExists(atPath:root.path),try root.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink==true {
            throw WorkError("The Lightpress installation folder is a symbolic link. Choose Show in Finder to inspect the profile.")
        }
        return root.appendingPathComponent(profile.digest+".icc")
    }
    func installed(_ profile:CatalogProfile)->URL? {
        guard let file=try? location(profile),FileManager.default.fileExists(atPath:file.path),
              let flags=try? file.resourceValues(forKeys:[.isSymbolicLinkKey,.isRegularFileKey]),
              flags.isSymbolicLink != true,flags.isRegularFile==true,
              (try? OpenWork.stream(file).digest)==profile.digest else{return nil}
        return file
    }
    func install(_ profile:CatalogProfile)throws->URL {
        if let existing=installed(profile){return existing}
        let file=try location(profile),fm=FileManager.default
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        let data=try Data(contentsOf:profile.url)
        guard try WorkICC(data:data,fallbackName:profile.name).digest==profile.digest else{throw WorkError("This profile changed. Reopen Profiles before installing it.")}
        let staged=root.appendingPathComponent(".install-"+UUID().uuidString)
        defer{try? fm.removeItem(at:staged)}
        try data.write(to:staged,options:.withoutOverwriting)
        do{try fm.linkItem(at:staged,to:file)}catch{
            if let existing=installed(profile){return existing}
            throw error
        }
        return file
    }
    func uninstall(_ profile:CatalogProfile,trash:(URL)throws->Void={try FileManager.default.trashItem(at:$0,resultingItemURL:nil)})throws {
        guard let file=installed(profile) else{throw WorkError("The installed copy has changed or moved. Refresh Profiles to inspect it.")}
        try trash(file)
    }
}
