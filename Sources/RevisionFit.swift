import Foundation

struct RevisionFit {
    let file:URL,digest:String?,basis:ProfileBasis
    var mode:String?=nil
    let requiresReceipt:Bool

    func cells(using cache:Cache)->[String] {
        func missing(_ problem:String)->[String]{[problem,"–","–"]}
        let status=LinkedAsset.availability(at:file)
        if status.isUnavailable {return missing(status.state == .modified ? "ICC changed":"Unavailable")}
        let url=status.location
        guard let stamp=LinkedAsset.Stamp(url),let icc=try? WorkICC(url) else{return missing("Unreadable ICC")}
        if requiresReceipt,digest==nil {return missing("No receipt")}
        if let digest,digest != icc.digest {return missing("ICC changed")}
        let values=cache.figures(icc,basis:basis,mode:mode)
        guard stamp==LinkedAsset.Stamp(url) else{return missing("ICC changed")}
        return values
    }

    final class Cache {
        private let lock=NSLock()
        private var entries=[String:(ProfileBasis,String?,[String])]()
        fileprivate func figures(_ icc:WorkICC,basis:ProfileBasis,mode:String?)->[String] {
            guard let training=icc.training else{return ["Not stored","–","–"]}
            if let (storedBasis,storedMode,values)=lock.withLock({entries[icc.digest]}),storedBasis==basis,storedMode==mode {return values}
            guard let found=ProfileMeasurements(icc,training:training,basis:basis,mode:mode) else{return ["Invalid data","–","–"]}
            let count=found.patches.formatted(.number.grouping(.automatic))
            guard let fit=found.fit else{return [count,found.fitIssue==nil ? "Unavailable":"Conversion failed","–"]}
            let values=[count,String(format:"%.2f",fit.median),String(format:"%.2f",fit.worst)]
            lock.withLock{entries[icc.digest]=(basis,mode,values)}
            return values
        }
    }
}
