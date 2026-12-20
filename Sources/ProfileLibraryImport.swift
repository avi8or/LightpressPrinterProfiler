import Foundation

struct ProfileLibraryImport {
    private struct Key:Hashable {let source:URL?,digest:String}
    let work:OpenWork,previous:UUID?,known:Int,skipped:[URL]
    var summary:String {
        "\(work.record.files.count) added · \(known) already present · \(skipped.count) unreadable"+(skipped.isEmpty ? "":" · See Task Log")
    }

    init(_ urls:[URL],ownership:ImportOwnership,packages:[(URL,WorkRecord)],journal:TaskJournal?=nil) {
        var missed=Set<URL>()
        func skip(_ url:URL,_ error:Error) {
            if missed.insert(url).inserted {journal?.append(failureDetail(error,at:url)+"\n")}
        }
        let progress=journal?.cancellation
        let profiles=urls.enumerated().flatMap{index,url -> [CatalogProfile] in
            guard progress?.isCancelled != true else{return []}
            journal?.phase("Checking selection \(index+1) of \(urls.count)")
            if (try? url.resourceValues(forKeys:[.isDirectoryKey]).isDirectory)==true {
                return ProfileCatalog.scan([(url.lastPathComponent,url)],options:[],journal:journal,unreadable:skip)
            }
            guard ["icc","icm"].contains(url.pathExtension.lowercased()) else{
                skip(url,WorkError("Choose a profile with the .icc or .icm extension."));return []
            }
            guard let profile=ProfileCatalog.entry(url,source:.imported,origin:"",unreadable:skip) else{return []}
            return [profile]
        }
        skipped=missed.sorted{$0.path<$1.path}
        journal?.phase("Comparing \(profiles.count) readable profiles with the library")
        let digests=Set(profiles.map(\.digest))
        var existing=[Key:UUID](),last:UUID?
        for (folder,record) in packages where record.project==nil {
            if progress?.isCancelled==true {break}
            for file in record.files where record.listsProfile(file) {
                if progress?.isCancelled==true {break}
                guard let digest=file.digest,digests.contains(digest) else{continue}
                let slot=OpenWork.ownedMember(file,folder),original=LinkedAsset.resolved(slot)
                guard (original != slot)==(ownership == .link),(try? OpenWork.stream(original,progress:progress).digest)==digest else{continue}
                let source=ownership == .link ? original.resolvingSymlinksInPath().standardizedFileURL:nil
                existing[Key(source:source,digest:digest)]=file.id
            }
        }
        var new=OpenWork(record:WorkRecord(name:urls.map(\.lastPathComponent).joined(separator:" + ")))
        for profile in profiles {
            let original=ownership == .link ? profile.url.resolvingSymlinksInPath().standardizedFileURL:nil
            let key=Key(source:original,digest:profile.digest)
            if let id=existing[key] {last=id;continue}
            existing[key]=new.add(original ?? profile.url).id
            new.record.files[new.record.files.count-1].digest=profile.digest
        }
        previous=last;work=new;known=profiles.count-new.record.files.count
    }
}
