import Foundation
import CryptoKit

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

    static func ambiguousPageStems(_ chartNames:[String])->Set<String> {
        // Study_02.tif could be sheet two of Study.ti2 or the single sheet of Study_02.ti2.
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
        var hashes=[String:String]()
        for line in try String(contentsOf:sums,encoding:.utf8).split(whereSeparator:\.isNewline) {
            let fields=line.split(separator:" ",maxSplits:1)
            if fields.count==2 {hashes[String(fields[1]).trimmingCharacters(in:.whitespaces)]=String(fields[0])}
        }
        return hashes
    }

    static func generatedPrintFiles(in folder:URL)->[URL] {
        let files=(try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil,options:[.skipsHiddenFiles])) ?? []
        let charts=files.filter{$0.pathExtension.lowercased()=="ti2" && ProjectFolderExport.regularMember($0,in:folder)}
        return files.filter{file in charts.contains{printedPage(file,for:$0)} && ProjectFolderExport.regularMember(file,in:folder)}
            .sorted{$0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending}
    }

    // The export location can change on restore. Bind occurrence IDs to the saved target index and contents.
    private static func occurrence(_ key:String)->UUID {
        let b=Array(SHA256.hash(data:Data(key.utf8)).prefix(16))
        return UUID(uuid:(b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7],b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15]))
    }

    static func designs(in folder:URL,project:UUID,index:Int)throws->[ImportedTargetDesign] {
        let fm=FileManager.default,sums=folder.appendingPathComponent("SHA256SUMS")
        let paths=try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.isRegularFileKey],options:[.skipsHiddenFiles])
            .sorted{$0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending}
        let hashes=ProjectFolderExport.regularMember(sums,in:folder) ? try manifestHashes(sums):[:]
        func file(_ url:URL)throws->WorkFile {
            guard ProjectFolderExport.regularMember(url,in:folder) else{throw WorkError("Invalid chart attachment "+url.lastPathComponent)}
            let name=url.lastPathComponent
            let digest=try hashes[name] ?? OpenWork.stream(url).digest
            return WorkFile(id:occurrence("\(project)/\(index)/\(name)/\(digest)"),path:name,digest:digest)
        }
        let charts=paths.filter{$0.pathExtension.lowercased()=="ti2"}.sorted{left,right in
            let full=left.lastPathComponent.hasSuffix("-full.ti2"),otherFull=right.lastPathComponent.hasSuffix("-full.ti2")
            if full != otherFull {return full}
            return left.lastPathComponent.localizedStandardCompare(right.lastPathComponent) == .orderedAscending
        }
        // A lost TI2 can still own a numbered page listed in the saved manifest.
        let recorded=hashes.keys.filter{($0 as NSString).pathExtension.lowercased()=="ti2" && $0==($0 as NSString).lastPathComponent}
        let ambiguous=ambiguousPageStems(charts.map(\.lastPathComponent)+recorded)
        return try charts.map{chart in
            let pages=paths.filter{printedPage($0,for:chart,excluding:ambiguous)}
            let assets=try (paths.filter{sidecars.contains($0.lastPathComponent)}+pages).map{(try file($0),$0)}
            return ImportedTargetDesign(file:try file(chart),url:chart,pages:pages,companions:assets,requiresRoles:true,generatedFolder:folder,ambiguousPageStems:ambiguous)
        }
    }

    static func companions(for chart:URL)throws->[URL] {
        let folder=chart.deletingLastPathComponent()
        let urls=try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil,options:[.skipsHiddenFiles])
        let generated=requiresRoles(urls.map(\.lastPathComponent))
        let ambiguous=ambiguousPageStems(urls.filter{$0.pathExtension.lowercased()=="ti2"}.map(\.lastPathComponent))
        let related=urls.filter{printedPage($0,for:chart,excluding:ambiguous) || generated && sidecars.contains($0.lastPathComponent)}
        for url in related where !ProjectFolderExport.regularMember(url,in:folder) {throw WorkError("Invalid chart attachment "+url.lastPathComponent)}
        return related.sorted{$0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending}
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
