import Foundation

struct ChartMenuTitles {
    private struct Companion:Equatable {
        let name:String,url:URL,digest:String?,stamp:LinkedAsset.Stamp?
    }
    private struct Entry {
        let chart:LinkedAsset.Stamp,digest:String?,companions:[Companion],title:String
    }
    private var entries=[URL:Entry]()

    mutating func title(_ design:ImportedTargetDesign)->String {
        let url=design.url.standardizedFileURL
        let companions=design.companions.filter{["target-purpose.json","SHA256SUMS"].contains($0.0.name)}.map{
            Companion(name:$0.0.name,url:$0.1,digest:$0.0.digest,stamp:LinkedAsset.Stamp($0.1))
        }
        let chart=LinkedAsset.Stamp(url)
        if let hit=entries[url],hit.digest==design.file.digest,hit.chart==chart,hit.companions==companions {
            return hit.title
        }
        var parts=[String](),readable=true
        do {parts.append(try design.recordedPurpose()?.title ?? design.file.name)}
        catch {parts=[design.file.name,"Couldn’t verify chart purpose"];readable=false}
        let patches=try? WorkTable.read(url,indexOnly:true).first?.rows.count
        if let patches {parts.append("\(patches) \(patchLabel(patches))")}
        if let date=try? url.resourceValues(forKeys:[.creationDateKey]).creationDate {
            parts.append(DateFormatter.localizedString(from:date,dateStyle:.medium,timeStyle:.none))
        }
        let title=parts.joined(separator:" · ")
        if let chart,patches != nil,readable {
            entries[url]=Entry(chart:chart,digest:design.file.digest,companions:companions,title:title)
        }else{entries[url]=nil}
        return title
    }
}
