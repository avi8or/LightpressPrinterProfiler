import AppKit

func verifyTargetGrouping(_ fixture:ProfileProject)throws {
    func reopen(_ p:ProfileProject)throws->ProfileProject {
        var decoded=try JSONDecoder().decode(ProfileProject.self,from:JSONEncoder().encode(p))
        try decoded.validatePlannerState()
        guard decoded==p else{throw WorkError("Target grouping did not survive a project round trip.")}
        return decoded
    }
    var p=try reopen(fixture)
    let groups=p.availableTargetGroups
    guard groups.count==3,p.targetGroups==nil,let original=groups.first(where:{$0.revisions[1]==1}) else {
        throw WorkError("Opening a legacy project changed its target organization.")
    }
    let chooser=TargetGroupingChoice(groups:groups,selected:original.id)
    guard chooser.destination==original,let fresh=descendants(chooser,NSButton.self).first(where:{$0.title=="New target"}),
          let revision=descendants(chooser,NSButton.self).first(where:{$0.title=="Revision"}),revision.state == .on else {
        throw WorkError("The generation sheet lost its proposed target revision.")
    }
    fresh.performClick(nil)
    guard chooser.destination==nil,fresh.state == .on,revision.state == .off else{throw WorkError("New target still refers to an earlier target.")}
    revision.performClick(nil)
    guard chooser.destination==original else{throw WorkError("Switching back lost the selected target.")}
    p.targetGroups=groups;p.revisingTarget=original.id
    p.activeTarget="shared TI2";p.activeGeneratedReference = .init(folderIndex:2,filename:"Canvas-final.ti2")
    p.readingTargets=["scan":"shared TI2"]
    p.printJobs=[PrintJobSnapshot(id:UUID(),printed:Date(),targetSHA256:"shared TI2",name:"Sheet 4",condition:[:],pages:[],inspection:"")]
    p.revisions=[ProjectRevision(id:UUID(),name:"Paper.icc",added:Date())]
    let before=p
    p.groupTarget(2,with:original.id,name:"")
    p=try reopen(p)
    guard p.targetGroups?.first(where:{$0.id==original.id})?.revisions==[1:1,2:2] else {
        throw WorkError("The selected saved occurrence did not become revision 2.")
    }
    p.groupTarget(2,with:nil,name:"Another chart")
    let separate=try reopen(p)
    guard separate.targetGroups?.first(where:{$0.name=="Another chart"})?.revisions==[2:1],
          separate.targets==before.targets,separate.revisions==before.revisions,separate.printJobs==before.printJobs,
          separate.activeGeneratedReference==before.activeGeneratedReference,separate.readingTargets==before.readingTargets else {
        throw WorkError("Separating a target changed its files, active reference, readings, print jobs or ICC revisions.")
    }
    p.groupTarget(2,with:original.id,name:"")
    p.removeTargetFolders([fixture.targets[0].standardizedFileURL])
    p=try reopen(p)
    guard p.targetGroups?.first(where:{$0.id==original.id})?.revisions==[0:1,1:3],
          p.activeGeneratedReference?.folderIndex==1,p.targets[1]==fixture.targets[2] else {
        throw WorkError("Removing an unrelated folder changed the target revisions or reused a retired number.")
    }
    var combined=fixture
    combined.targets+=p.targets;combined.carryTargetGroups(from:p,offset:fixture.targets.count)
    guard try reopen(combined).targetGroups?.first?.revisions==[3:1,4:3] else {
        throw WorkError("Adding targets to a project changed their grouping.")
    }
    combined.targetGroups?.append(TargetGroup("Conflicting chart",index:4))
    guard (try? combined.validatePlannerState())==nil else{throw WorkError("One export was assigned two target revisions.")}
    print("Verified target revisions, regrouping, retained occurrence identity, project round trips and transfers into a project.")
}
