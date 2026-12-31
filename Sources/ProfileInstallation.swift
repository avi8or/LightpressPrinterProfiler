import AppKit

struct ProfileInstallation {
    let root:URL
    static var current:Self {
        Self(root:FileManager.default.urls(for:.libraryDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("ColorSync/Profiles/Lightpress Printer Profiler",isDirectory:true))
    }
    private func location(_ profile:CatalogProfile)throws->URL {
        guard profile.digest.count==64,profile.digest.allSatisfy(\.isHexDigit) else{throw WorkError("Lightpress couldn’t verify this ICC profile. Reopen it in Profiles.")}
        let fm=FileManager.default
        if fm.fileExists(atPath:root.path),try root.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink==true {
            throw WorkError("The Lightpress installation folder is a symbolic link. Choose Show in Finder to inspect the profile.")
        }
        return root.appendingPathComponent(profile.digest+".icc")
    }
    // Menu state comes from the last scan and can outlive the file it describes
    func scannedCopy(_ profile:CatalogProfile,in scanned:[CatalogProfile])->URL? {
        guard let file=try? location(profile),scanned.contains(where:{$0.url.path==file.path && $0.digest==profile.digest}) else{return nil}
        return file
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
        guard try WorkICC(data:data,fallbackName:profile.name).digest==profile.digest else{throw WorkError("This profile has changed. Reopen Profiles before installing it.")}
        let staged=root.appendingPathComponent(".install-"+UUID().uuidString)
        defer{try? fm.removeItem(at:staged)}
        try data.write(to:staged,options:.withoutOverwriting)
        do{try fm.linkItem(at:staged,to:file)}catch{
            if let existing=installed(profile){return existing}
            // fileExists follows links, so a broken link would look absent
            guard (try? fm.attributesOfItem(atPath:file.path)) != nil else{throw error}
            throw WorkError("The installed copy of this profile was changed outside Lightpress. Move “"+file.lastPathComponent+"” to the Trash in Finder, then install the profile again.\n"+file.path)
        }
        return file
    }
    func installAndVerify(_ profile:CatalogProfile,journal:TaskJournal)throws->CatalogProfile {
        let file=try install(profile)
        journal.phase("Verifying the installed copy")
        guard let stored=ProfileCatalog.entry(file,source:.colorSync,origin:"This user"),stored.digest==profile.digest else{
            throw WorkError("The installed profile could not be verified. Check "+file.path+" and refresh Profiles.")
        }
        return stored
    }
    func uninstall(_ profile:CatalogProfile,journal:TaskJournal?=nil,trash:(URL)throws->Void={try FileManager.default.trashItem(at:$0,resultingItemURL:nil)})throws {
        journal?.phase("Checking the installed copy and its links")
        guard let file=installed(profile) else{throw WorkError("The installed copy has changed or moved. Refresh Profiles to inspect it.")}
        let uses=LinkedAsset.blockingUses(of:[file])
        guard uses.isEmpty else{
            throw WorkError("This installed ICC is a linked original. Make independent copies before uninstalling.\n"+uses.joined(separator:"\n"))
        }
        journal?.phase("Moving the Lightpress copy to the Trash")
        try trash(file)
        guard !FileManager.default.fileExists(atPath:file.path) else{throw WorkError("A profile is still present at "+file.path+". Refresh Profiles and review the file.")}
    }
}
