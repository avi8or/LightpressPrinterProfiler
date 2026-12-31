import Foundation

struct ProjectProfileGroup:Codable,Equatable {
    let id:UUID
    var name:String
    var revisions:[UUID:Int]
    var next:Int
}

struct ProjectProfileHistory:Codable,Equatable {
    var groups=[ProjectProfileGroup]()
    var current:UUID?

    static func uniqueName(_ proposed:String,used:inout Set<String>)->String {
        let trimmed=proposed.trimmingCharacters(in:.whitespacesAndNewlines)
        let base=trimmed.isEmpty ? "Profile":trimmed
        var title=base,n=1
        while !used.insert(title.lowercased()).inserted {
            n+=1;title=base+" "+String(n)
        }
        return title
    }
    func availableName(_ proposed:String)->String {
        var used=Set(groups.map{$0.name.lowercased()})
        return Self.uniqueName(proposed,used:&used)
    }

    func validate(_ revisions:[ProjectRevision])throws {
        var ids=Set<UUID>(),assigned=Set<UUID>()
        for group in groups {
            guard ids.insert(group.id).inserted,!group.name.isEmpty,!group.revisions.isEmpty,
                  group.next>1,group.next<Int.max,Set(group.revisions.values).count==group.revisions.count,
                  group.revisions.allSatisfy({assigned.insert($0.key).inserted && (1..<group.next).contains($0.value)})
            else{throw WorkError("The project has conflicting profile revisions.")}
        }
        guard assigned.count==revisions.count,assigned==Set(revisions.map(\.id)),current.map(assigned.contains) != false
        else{throw WorkError("The project’s profile history does not match its saved revisions.")}
    }
}

extension ProfileProject {
    // Old records identify only a project-wide ordinal. Freeze that ordinal and the
    // previous default before the first edit, without joining similar-looking ICCs.
    private var history:ProjectProfileHistory {
        if let profileHistory {return profileHistory}
        var old=ProjectProfileHistory(current:revisions.last?.id)
        var used=Set<String>()
        for (i,revision) in revisions.enumerated() {
            let suffix=" · revision \(i+1)"
            let title=revision.title.hasSuffix(suffix) ? String(revision.title.dropLast(suffix.count)):revision.title
            let name=ProjectProfileHistory.uniqueName(title,used:&used)
            old.groups.append(.init(id:revision.id,name:name,revisions:[revision.id:i+1],next:i+2))
        }
        return old
    }
    var profileGroups:[ProjectProfileGroup] {history.groups}
    var profileCount:Int {profileHistory?.groups.count ?? revisions.count}
    var currentProfile:ProjectRevision? {
        guard let profileHistory else{return revisions.last}
        return revisions.first{$0.id==profileHistory.current}
    }
    var comparisonProfiles:[ProjectRevision] {
        guard profileHistory != nil,let current=currentProfile,let other=revisions.last(where:{$0.id != current.id}) else{
            return Array(revisions.suffix(2))
        }
        return [current,other]
    }
    func availableProfileName(_ proposed:String)->String {history.availableName(proposed)}
    func profileGroup(for revision:ProjectRevision)->ProjectProfileGroup? {
        profileGroups.first{$0.revisions[revision.id] != nil}
    }
    func profileLabel(_ revision:ProjectRevision)->String {
        guard let group=profileGroup(for:revision),let n=group.revisions[revision.id] else{return revision.title}
        return group.name+" · r\(n)"
    }
    mutating func setCurrentProfile(_ id:UUID?) {
        if let id,!revisions.contains(where:{$0.id==id}) {return}
        var saved=history
        saved.current=id
        profileHistory=saved
    }
    mutating func appendProfile(_ revision:ProjectRevision,to groupID:UUID?,named name:String)throws {
        var saved=history
        if let groupID {
            guard let i=saved.groups.firstIndex(where:{$0.id==groupID}) else{
                throw WorkError("The profile chosen for this revision is no longer in the project. Choose another profile or save a new one.")
            }
            saved.groups[i].revisions[revision.id]=saved.groups[i].next
            saved.groups[i].next+=1
        }else{
            saved.groups.append(.init(id:revision.id,name:saved.availableName(name),revisions:[revision.id:1],next:2))
        }
        revisions.append(revision)
        profileHistory=saved
    }
    mutating func removeProjectProfiles(_ ids:Set<UUID>) {
        guard !ids.isEmpty else{return}
        var saved=history
        for i in saved.groups.indices {saved.groups[i].revisions=saved.groups[i].revisions.filter{!ids.contains($0.key)}}
        saved.groups.removeAll{$0.revisions.isEmpty}
        if let id=saved.current,ids.contains(id){saved.current=nil}
        revisions.removeAll{ids.contains($0.id)}
        profileHistory=saved
        discardUnknownProfileSelections()
    }
    mutating func carryProfiles(_ incoming:[ProjectRevision],groups:[ProjectProfileGroup])throws {
        guard !incoming.isEmpty else{return}
        var saved=history
        for var group in groups {
            group.name=saved.availableName(group.name)
            saved.groups.append(group)
        }
        let combined=revisions+incoming
        try saved.validate(combined)
        revisions=combined
        profileHistory=saved
    }
}
