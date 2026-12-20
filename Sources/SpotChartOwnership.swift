import Foundation
import CryptoKit

struct SpotChartOwner:Equatable {
    let project:UUID,occurrence:UUID,title:String

    static func matches(_ reference:SpotReference,in projects:[(id:UUID,title:String,designs:[ImportedTargetDesign])])->[Self] {
        guard let file=reference.fileURL,let digest=reference.digest,let purpose=reference.purposeSHA256 else{return []}
        let chart=file.resolvingSymlinksInPath().standardizedFileURL
        let manifest=chart.deletingLastPathComponent().appendingPathComponent("target-purpose.json").standardizedFileURL
        var owners=[Self]()
        for project in projects {
            for design in project.designs where design.file.digest==digest {
                guard design.url.resolvingSymlinksInPath().standardizedFileURL==chart,
                      design.companions.contains(where:{item,url in
                          item.name=="target-purpose.json" && item.digest==purpose && url.resolvingSymlinksInPath().standardizedFileURL==manifest
                      }) else{continue}
                let candidate=Self(project:project.id,occurrence:design.file.id,title:project.title)
                if !owners.contains(candidate) {owners.append(candidate)}
            }
        }
        return owners
    }

    var label:String {title+" · "+occurrence.uuidString.prefix(8)}
    static func key(_ file:URL,digest:String,purpose:String,owner:Self?)->String {
        let source:String
        if let owner {source=owner.project.uuidString+"/"+owner.occurrence.uuidString}
        else {
            let path=file.resolvingSymlinksInPath().standardizedFileURL.path
            source="external/"+SHA256.hash(data:Data(path.utf8)).map{String(format:"%02x",$0)}.joined()
        }
        return "wanted-chart/"+source+"/"+digest+"/"+purpose
    }
}
