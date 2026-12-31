import Foundation

func verifyPatchReturn(in root:URL)throws {
    let fm=FileManager.default,old=root.appendingPathComponent("Original"),new=root.appendingPathComponent("Renamed")
    try fm.createDirectory(at:old,withIntermediateDirectories:true)
    let url=old.appendingPathComponent("Reading.ti3")
    try Data("first".utf8).write(to:url)
    var work=OpenWork(record:WorkRecord(name:"Inspected",project:UUID()))
    let file=work.add(url)
    work.record.files[0].digest=try OpenWork.stream(url).digest
    work.record.selected=file.id
    let source=PatchReturn(work:work,projectFolder:old,kept:true,stage:4)
    try fm.moveItem(at:old,to:new)
    let moved=new.appendingPathComponent(file.name),reopened=try source.reopen(in:new)
    guard try reopened.url(file).standardizedFileURL==moved.standardizedFileURL,(try? source.reopen(in:nil))==nil else{
        throw WorkError("Back to Patch didn’t follow its project.")
    }
    try Data("other".utf8).write(to:moved)
    guard (try? source.reopen(in:new))==nil else{throw WorkError("Back to Patch accepted changed readings.")}
    try fm.removeItem(at:moved)
    guard (try? source.reopen(in:new))==nil else{throw WorkError("Back to Patch accepted missing readings.")}
}

func verifyPatchSelection()throws {
    func check(_ pass:Bool,_ reason:String)throws {if !pass{throw WorkError("Patch Design · "+reason)}}
    for (white,black,expected) in [(1,1,[43,3,2]),(1,0,[43,4,1]),(0,1,[43,4,1]),(0,0,[43,5,0])] {
        try check(ArgyllSpread.allocation(build:48,graySteps:5,white:white,black:black)==expected,"gray counts with custom endpoints")
    }
    let old=(0..<48).map{recipe($0,12,48)}
    let endSlots=PatchSelection.slots(in:old,kind:"White, black")
    try check(endSlots.count==8 && endSlots.allSatisfy{old[$0].rgb==[0,0,0] || old[$0].rgb==[255,255,255]},"white and black marks")
    for n in 47...49 {
        for reserved in 0...2 {
            let build=n-reserved
            let next=(0..<build).map{recipe($0,12,build)}
            let changed=PatchSelection.replacements(in:next,generated:build,baseline:[12,24,4,8,0,0])
            let expected=Set(old.indices.filter{next.indices.contains($0) && old[$0].rgb != next[$0].rgb})
            try check(changed==expected && (build != 47 || changed.contains(0)),"wrong change marks with \(build) generated slots")
        }
    }
    let lab=Lab(l:50,a:0,b:0)
    let repeatPatch=Patch(slot:48,rgb:old[0].rgb,kind:"Repeat",prediction:lab,reading:lab,originalSlot:0)
    try check(PatchSelection.slots(in:old+[repeatPatch],kind:"Repeat")==[0,48],"repeat partner omitted")
    let pending=PhysicalPatchMap.provisional(old+[repeatPatch],steps:8,capacity:48)
    try check(pending.resolvedPatch(48)==nil && pending.resolvedPatch(0)==nil,"a placeholder was ready for prediction")
    let rows=[PatchSourceRow(rgb:[0.4,0.4,0.4]),PatchSourceRow(rgb:[0.4001,0.4001,0.4001])]
    var map=PhysicalPatchMap()
    let table=WorkTable(kind:"CTI2",metadata:["STEPS_IN_PASS":"3"],fields:["SAMPLE_ID","SAMPLE_LOC"]+rgbFields,
                        rows:[["1","B3","40","40","40"],["2","A1","40.01","40.01","40.01"]])
    try map.append(table,bySampleID:true)
    try check(map.sortRanks==[1:0,0:1],"the printed order was lost")
    for depth in [8,16] {
        map.draftValues=DraftPatchValues(rows:rows,encoding:TargetEncoding(flags:[depth==8 ? "-t100":"-T100"]),version:"chart")
        guard let a=map.resolvedPatch(0),let b=map.resolvedPatch(1) else{throw WorkError("Missing values for resolved patches.")}
        try check((a.codes==b.codes)==(depth==8) && a.detail != b.detail,"device codes lost their output precision")
        if depth==16 {try check(a.codes.hasPrefix("26214") && b.codes.hasPrefix("26221"),"wrong TIFF16 code")}
    }
    let project=UUID(),profile=String(repeating:"b",count:64)
    func reference(_ value:Double,version:String)->SpotReference {
        let values=DraftPatchValues(rows:[PatchSourceRow(rgb:[value,value,value])],encoding:TargetEncoding(flags:["-T"]),version:version)
        let patch=values.patch(at:0)!
        let expected=Lab(l:value*100,a:0,b:0)
        let key=patch.key(project:project,id:"stable")+"/absolute-D50/"+profile
        return SpotReference(patch:.init(id:"1",location:nil,rgb:patch.prediction,lab:expected),name:"D50",digest:profile,project:project,key:key)
    }
    let first=reference(0.5,version:"chart"),second=reference(0.6,version:"chart"),third=reference(0.6,version:"new")
    try check(Set([first.key,second.key,third.key]).count==3,"reference version or printed color missing")
    var session=SpotReadState()
    for current in [first,second] {
        session.reference=current;session.target=current.patches[0]
        session.started(condition:"M1");_=session.apply(.ready)
        _=session.apply(.reading(xyz:[20,20,20],lab:lab))
    }
    try check(session.comparison(reference:first.key)?.mean==0 && session.comparison(reference:second.key)?.count==1 &&
              (session.comparison(reference:second.key)?.mean ?? 0)>9 && session.readings(reference:second.key).count==1 &&
              session.readings(reference:first.key).count==1,"two draft versions were pooled on save")
    print("Verified allocation marks, recipe changes, printed ranks, 8/16-bit codes and separate Spot comparisons after replacing a draft color.")
}
