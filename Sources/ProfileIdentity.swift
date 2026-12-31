import Foundation

extension ProfileProject {
    mutating func discardUnknownProfileSelections() {
        let owned=Set(revisions.map(\.id))
        if let validationProfileID,!owned.contains(validationProfileID){self.validationProfileID=nil}
        if let refineProfileID,!owned.contains(refineProfileID){self.refineProfileID=nil}
        refinementCharts=refinementCharts?.filter{UUID(uuidString:$0.key).map(owned.contains)==true}
    }
}

extension CatalogProfile {
    enum Identity:Hashable,Encodable {
        case occurrence(UUID?,UUID)
        case file(URL)
        case archived(URL,SavedProof)

        func relocating(_ move:(URL)->URL)->Identity {
            if case .file(let url)=self {return .file(move(url).standardizedFileURL)}
            if case .archived(let url,let source)=self {return .archived(move(url).standardizedFileURL,source)}
            return self
        }
    }
    var identity:Identity {
        if let savedProof {return .archived(url.standardizedFileURL,savedProof)}
        return occurrence.map{.occurrence(projectID,$0)} ?? .file(url.standardizedFileURL)
    }

    func revision(in projects:[ProfileProject],location:(ProjectRevision,UUID)->URL)->(project:ProfileProject,revision:ProjectRevision)? {
        guard source == .project else{return nil}
        var found:(ProfileProject,ProjectRevision)?
        for project in projects where projectID==nil || project.id==projectID {
            for revision in project.revisions {
                if let occurrence {
                    guard occurrence==(revision.occurrence ?? revision.id) else{continue}
                }else if location(revision,project.id).standardizedFileURL != url.standardizedFileURL {continue}
                guard found==nil else{return nil}
                found=(project,revision)
            }
        }
        return found
    }
}

extension WorkRecord {
    // ICCs bundled with proofs or checks provide evidence without creating revisions
    func listsProfile(_ file:WorkFile,candidate:UUID?=nil)->Bool {
        guard file.isProfile else{return false}
        if let candidate {return candidate==file.id}
        if !buildInputs.isEmpty {return buildInputs[file.id.uuidString] != nil && checked==nil && proofPair==nil}
        return checked==nil && proofPair==nil && (checks ?? []).isEmpty
    }
}

extension ProfileCatalog {
    static func matchingIndex(in list:[CatalogProfile],url:URL,occurrence:UUID?,project:UUID?=nil)->Int? {
        if let occurrence {
            let matches=list.indices.filter{list[$0].occurrence==occurrence}
            if let project {
                let owned=matches.filter{list[$0].projectID==project}
                return owned.count==1 ? owned[0]:nil
            }
            if matches.count==1 {return matches[0]}
            if matches.count>1 {return nil}
        }
        // An inspector can open a file before it has a catalog entry
        let compatible=list.indices.filter{index in
            let item=list[index]
            return (occurrence==nil || item.occurrence==nil) && (project==nil || item.projectID==project)
        }
        let urls=compatible.filter{list[$0].url.standardizedFileURL==url.standardizedFileURL}
        return urls.count==1 ? urls[0]:nil
    }
}
