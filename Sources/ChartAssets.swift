import Foundation
import CryptoKit

struct GeneratedSlot:Codable,Hashable {
    let project:UUID,index:Int
    func occurrence(_ name:String,digest:String)->UUID {
        let key="\(project)/\(index)/\(name)/\(digest)"
        let b=Array(SHA256.hash(data:Data(key.utf8)).prefix(16))
        return UUID(uuid:(b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7],b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15]))
    }
}

// Chart moves and reordering preserve the original package file IDs
struct GeneratedSlots:Codable,Equatable {
    let retained:[GeneratedSlot],future:UUID
    init(_ slots:[GeneratedSlot]) {
        let next=UUID()
        var used=Set<GeneratedSlot>()
        future=next
        retained=slots.enumerated().map{index,slot in
            used.insert(slot).inserted ? slot:GeneratedSlot(project:next,index:index)
        }
    }
}

extension ProfileProject {
    func generatedSlot(at index:Int)->GeneratedSlot {
        if let generatedSlots,generatedSlots.retained.indices.contains(index) {return generatedSlots.retained[index]}
        return GeneratedSlot(project:generatedSlots?.future ?? id,index:index)
    }
    func generatedDesigns(at index:Int)throws->[ImportedTargetDesign] {
        try ChartAssets.designs(in:targets[index],project:id,index:index,slot:generatedSlot(at:index))
    }
}

enum ChartAssets {
    static func exportFolder(in parent:URL,project:String?,kind:String)->URL {
        let allowed=CharacterSet.alphanumerics.union(CharacterSet(charactersIn:" -_"))
        let words=(project ?? "").components(separatedBy:allowed.inverted).joined(separator:" ").split(whereSeparator:\.isWhitespace)
        var title=""
        for character in words.joined(separator:" ") {
            guard title.utf8.count+String(character).utf8.count<=120 else{break}
            title.append(character)
        }
        title=title.trimmingCharacters(in:CharacterSet(charactersIn:" -"))
        let base=title.isEmpty ? kind:title+" - "+kind
        var folder=parent.appendingPathComponent(base),number=1
        while FileManager.default.fileExists(atPath:folder.path) {
            number+=1;folder=parent.appendingPathComponent(base+" "+String(number))
        }
        return folder
    }
    static let sidecars:Set<String>=["patch-roles.csv","preset.json","print-condition.json","target-purpose.json","SHA256SUMS","Target.txt","commands.json","calibration.cal"]

    static func requiresRoles(_ names:[String])->Bool {
        names.contains("patch-roles.csv") || names.contains("target-purpose.json") ||
            names.contains("preset.json") && (names.contains("Target.txt") || names.contains("commands.json"))
    }
    static func declaredNames(in urls:[URL])throws->[String] {
        var names=urls.map(\.lastPathComponent)
        for sums in urls where sums.lastPathComponent=="SHA256SUMS" && ProjectFolderExport.regularMember(sums,in:sums.deletingLastPathComponent()) {
            names += try manifestHashes(sums).keys.filter{$0==($0 as NSString).lastPathComponent}
        }
        return names
    }
    static func requiresRoles(in folder:URL)throws->Bool {
        let files=try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
        return try requiresRoles(declaredNames(in:files))
    }
    static func ambiguousPageStems(in urls:[URL])throws->Set<String> {
        try ambiguousPageStems(declaredNames(in:urls).filter{($0 as NSString).pathExtension.lowercased()=="ti2"})
    }

    static func ambiguousPageStems(_ chartNames:[String])->Set<String> {
        // Study_02.tif can be sheet 2 of Study.ti2 or the single page of Study_02.ti2
        let stems=Set(chartNames.map{($0 as NSString).deletingPathExtension})
        return Set(stems.filter{stem in
            guard let split=stem.lastIndex(of:"_"),Int(stem[stem.index(after:split)...]) != nil else{return false}
            return stems.contains(String(stem[..<split]))
        })
    }

    static func printedPage(_ page:URL,for chart:URL,excluding ambiguous:Set<String>=[])->Bool {
        !ambiguous.contains(page.deletingPathExtension().lastPathComponent) && PrintedChartPages.number(of:page,for:chart.lastPathComponent) != nil
    }

    static func availablePrintFiles(_ urls:[URL])->[URL] {
        urls.filter{
            var isDirectory:ObjCBool=false
            return FileManager.default.fileExists(atPath:$0.path,isDirectory:&isDirectory) && !isDirectory.boolValue &&
                (try? $0.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile)==true
        }
    }

    static func manifestHashes(_ sums:URL)throws->[String:String] {
        let invalid=WorkError("The checksums in “"+sums.deletingLastPathComponent().lastPathComponent+"” are incomplete or ambiguous.")
        var hashes=[String:String]()
        for line in try String(contentsOf:sums,encoding:.utf8).split(whereSeparator:\.isNewline) {
            let fields=line.split(maxSplits:1,whereSeparator:\.isWhitespace)
            guard fields.count==2,fields[0].utf8.count==64,fields[0].allSatisfy(\.isHexDigit) else{throw invalid}
            var name=String(fields[1]).trimmingCharacters(in:.whitespaces)
            if fields[1].first=="*" {name=String(name.dropFirst())}
            if name.hasPrefix("./") {name=String(name.dropFirst(2))}
            guard name != "SHA256SUMS",hashes[name]==nil,name.components(separatedBy:"/").allSatisfy({!["",".",".."].contains($0)}) else{throw invalid}
            hashes[name]=fields[0].lowercased()
        }
        guard !hashes.isEmpty else{throw invalid}
        return hashes
    }

    static func generatedPrintFiles(in folder:URL)->[URL] {
        let files=(try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil,options:[.skipsHiddenFiles])) ?? []
        let charts=files.filter{$0.pathExtension.lowercased()=="ti2" && ProjectFolderExport.regularMember($0,in:folder)}
        guard let ambiguous=try? ambiguousPageStems(in:files) else{return []}
        return files.filter{file in charts.contains{printedPage(file,for:$0,excluding:ambiguous)} && ProjectFolderExport.regularMember(file,in:folder)}
            .sorted{$0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending}
    }

    static func designs(in folder:URL,project:UUID,index:Int,slot:GeneratedSlot?=nil)throws->[ImportedTargetDesign] {
        let fm=FileManager.default,sums=folder.appendingPathComponent("SHA256SUMS")
        let identity=slot ?? GeneratedSlot(project:project,index:index)
        if let original=LinkedTargetFolders.savedManifest(for:folder,project:project),
           !ProjectFolderExport.regularMember(sums,in:folder) || (try? OpenWork.stream(sums).digest) != original {
            throw WorkError("The target inventory changed. Locate the original folder for “"+folder.lastPathComponent+"”.")
        }
        let paths=try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.isRegularFileKey],options:[.skipsHiddenFiles])
            .sorted{$0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending}
        let hashes=ProjectFolderExport.regularMember(sums,in:folder) ? try manifestHashes(sums):[:]
        func file(_ url:URL)throws->WorkFile {
            guard ProjectFolderExport.regularMember(url,in:folder) else{throw WorkError("Invalid chart attachment "+url.lastPathComponent)}
            let name=url.lastPathComponent
            let digest=try hashes[name] ?? OpenWork.stream(url).digest
            return WorkFile(id:identity.occurrence(name,digest:digest),path:name,digest:digest)
        }
        let charts=paths.filter{$0.pathExtension.lowercased()=="ti2"}.sorted{left,right in
            let full=left.lastPathComponent.hasSuffix("-full.ti2"),otherFull=right.lastPathComponent.hasSuffix("-full.ti2")
            if full != otherFull {return full}
            return left.lastPathComponent.localizedStandardCompare(right.lastPathComponent) == .orderedAscending
        }
        // A missing TI2 can still own a numbered page listed in the manifest
        let recorded=hashes.keys.filter{($0 as NSString).pathExtension.lowercased()=="ti2" && $0==($0 as NSString).lastPathComponent}
        let ambiguous=ambiguousPageStems(charts.map(\.lastPathComponent)+recorded)
        return try charts.map{chart in
            let pages=paths.filter{printedPage($0,for:chart,excluding:ambiguous)}
            let assets=try (paths.filter{sidecars.contains($0.lastPathComponent)}+pages).map{(try file($0),$0)}
            return ImportedTargetDesign(file:try file(chart),url:chart,pages:pages,companions:assets,requiresRoles:true,generatedIndex:index,ambiguousPageStems:ambiguous)
        }
    }

    static func companions(for chart:URL)throws->[URL] {
        let folder=chart.deletingLastPathComponent()
        let urls=try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil,options:[.skipsHiddenFiles])
        let names=try declaredNames(in:urls),generated=requiresRoles(names)
        guard !generated || ProjectFolderExport.regularMember(folder.appendingPathComponent("patch-roles.csv"),in:folder) else{
            throw WorkError("The target is missing patch-roles.csv. Restore the original chart folder before importing.")
        }
        let ambiguous=ambiguousPageStems(names.filter{($0 as NSString).pathExtension.lowercased()=="ti2"})
        let inventoried=names.dropFirst(urls.count).contains(chart.lastPathComponent)
        let related=urls.filter{printedPage($0,for:chart,excluding:ambiguous) || generated && sidecars.contains($0.lastPathComponent) || inventoried && $0.lastPathComponent=="SHA256SUMS"}
        for url in related where !ProjectFolderExport.regularMember(url,in:folder) {throw WorkError("Invalid chart attachment "+url.lastPathComponent)}
        return related.sorted{$0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending}
    }
    static func attachments(for chart:WorkFile,in members:[WorkFile],url:(WorkFile)throws->URL)->(pages:[WorkFile],sidecars:[WorkFile],required:Bool,ambiguous:Set<String>) {
        let parent=(chart.path as NSString).deletingLastPathComponent
        let siblings=members.filter{($0.path as NSString).deletingLastPathComponent==parent}
        let ids=Set(chart.dependencies ?? [])
        let related=ids.isEmpty ? siblings:members.filter{ids.contains($0.id)}
        let saved=related.filter{sidecars.contains($0.name)}
        var names=siblings.filter{$0.ext=="ti2"}.map(\.name)+saved.map(\.name)
        for sums in saved where sums.name=="SHA256SUMS" {
            guard let file=try? url(sums),
                  sums.digest==nil || (try? OpenWork.stream(file).digest)==sums.digest,
                  let hashes=try? manifestHashes(file) else{return ([],saved,true,[])}
            names += hashes.keys.filter{$0==($0 as NSString).lastPathComponent}
        }
        let ambiguous=ambiguousPageStems(names.filter{($0 as NSString).pathExtension.lowercased()=="ti2"})
        let reference=URL(fileURLWithPath:chart.name)
        let pages=related.filter{printedPage(URL(fileURLWithPath:$0.name),for:reference,excluding:ambiguous)}
            .sorted{$0.path.localizedStandardCompare($1.path) == .orderedAscending}
        return (pages,saved,requiresRoles(names),ambiguous)
    }
    static func copyCompanions(from chart:URL,to projectFolder:URL)throws->[WorkFile] {
        let fm=FileManager.default
        var files=[WorkFile]()
        do {
            for url in try companions(for:chart) {
                var file=WorkFile(id:UUID(),path:url.lastPathComponent)
                let dest=OpenWork.member(file,projectFolder)
                try fm.createDirectory(at:dest.deletingLastPathComponent(),withIntermediateDirectories:true)
                files.append(file)
                try fm.copyItem(at:url,to:dest)
                file.digest=try OpenWork.stream(dest).digest;files[files.count-1]=file
            }
            return files
        }catch{remove(files,from:projectFolder);throw error}
    }

    static func remove(_ files:[WorkFile],from folder:URL) {
        for file in files {try? FileManager.default.removeItem(at:OpenWork.member(file,folder).deletingLastPathComponent())}
    }
}
