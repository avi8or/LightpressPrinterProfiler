import Foundation

func verifyPatchSources(in folder:URL)throws {
    func check(_ success:Bool,_ reason:String)throws {
        if !success {throw WorkError("Patch sources · "+reason)}
    }
    let encoder=JSONEncoder(),decoder=JSONDecoder(),fm=FileManager.default
    try fm.createDirectory(at:folder,withIntermediateDirectories:true)
    let legacy=Data(#"{"colors":[[1,2,3],[1,2,3]],"values":{},"spread":"","keepDuplicates":false}"#.utf8)
    let manual=try decoder.decode(PatchRecipes.self,from:legacy)
    func colors(_ recipes:PatchRecipes)->[[Double]] {recipes.additions.flatMap{$0.rows.map(\.rgb)}}
    let v=100.0/65535,near=101.0/65535
    var image=PatchRecipes(colors:[[0,0,0],[1,2,3],[0,0,0]])
    image.sampled = .init(imageDigest:"image",profileName:"sRGB",profileDigest:"profile",bits:16,conversion:nil,rows:[
        .init(rgb:[v,0,0],point:.init(x:0,y:0),alpha:0.5),.init(rgb:colors(manual)[0],point:nil,alpha:nil),
        .init(rgb:[near,0,0],point:.init(x:1,y:0),alpha:1)])
    let saved=try decoder.decode(SavedChartRecipes.self,from:Data(#"{"name":"reference.ti2","digest":"sample","rows":[{"id":"a","rgb":["0.00016","10","20"],"role":"build"}]}"#.utf8))
    var exact=PatchRecipes(colors:saved.rows.map(\.preview));exact.savedChart=saved
    let combined=image.replacingSources(PatchSources(items:image.additions+manual.additions))
    try check(colors(combined)==colors(image)+colors(manual) && combined.validSampleSource,"legacy manual edits, duplicates or near-equal pixels changed")
    struct LegacyReader:Decodable {let colors:[[Int]]}
    let encoded=try encoder.encode(combined)
    try check((try? decoder.decode(LegacyReader.self,from:encoded))==nil,"an old reader could flatten the source list")
    var bad=combined
    bad.sources?.version=2
    let unknown=try encoder.encode(bad)
    try check((try? decoder.decode(PatchRecipes.self,from:unknown))==nil,"unknown version")
    bad=combined;bad.sources?.items[0].rows[1].id=combined.additions[0].rows[0].id
    let damaged=try encoder.encode(bad)
    try check((try? decoder.decode(PatchRecipes.self,from:damaged))==nil,"duplicate row ID")
    for (n,recipes) in [PatchRecipes(),manual,image,exact,combined].enumerated() {
        let total=recipes.completeSource ? recipes.addedCount:48
        let preset=TargetPreset(fields:[:],menus:["source":n%2],rulerSpan:100,manualSpan:100,plannerTotal:total,validation:0,repeats:0,boundary:0,gray:0,recipes:recipes)
        var p=ProfileProject(id:UUID());p.recipes=recipes;p.layout=preset;p.total=total;p.source=n%2
        p.previousTargetDrafts=[.init(name:"Original",preset:preset)]
        let source=folder.appendingPathComponent("Draft \(n)"),copy=folder.appendingPathComponent("Duplicate \(n)")
        try fm.createDirectory(at:source,withIntermediateDirectories:true)
        let record=source.appendingPathComponent("project.json")
        let data=try encoder.encode(p)
        try data.write(to:record)
        let before=try ProjectFolderExport.FileDates(record)
        var read=try decoder.decode(ProfileProject.self,from:data)
        try read.validatePlannerState()
        try check(read==p && read.recipes?.additions==recipes.additions,"draft migration or identity changed on read")
        var duplicate=ProfileProject(id:UUID())
        duplicate.recipes=recipes;duplicate.layout=preset;duplicate.previousTargetDrafts=p.previousTargetDrafts;duplicate.total=total
        try ProjectDuplicate.write(duplicate,original:p,source:source,folder:copy,imports:[])
        let restored=try decoder.decode(ProfileProject.self,from:Data(contentsOf:copy.appendingPathComponent("project.json")))
        try check(restored==duplicate && ProjectFolderExport.FileDates(record).mtime==before.mtime,"duplicate or original date")
        let export=ProjectFolderExport(source:source,name:"Portable \(n)",imports:[],targets:[],revisions:[],projectRecord:{_,_ in data})
        let archive=try export.write(in:folder),reopen=folder.appendingPathComponent("Offline \(n)")
        _=try ProjectFolderExport.restore(archive,in:folder,projectDirectory:reopen)
        let offline=try decoder.decode(ProfileProject.self,from:Data(contentsOf:reopen.appendingPathComponent("project.json")))
        try check(offline==p,"portable draft lost rows or precision")
    }
    let start=try PatchBudget(total:1400,validation:0,repeats:0,recipes:PatchRecipes())
    func samples(_ count:Int)->PatchSource {
        var legacy=image
        legacy.sampled?.rows=(0..<count).map{.init(rgb:[Double($0)/65535,0,0],point:.init(x:$0,y:0),alpha:1)}
        legacy.colors=colors(legacy).map{$0.map{Int(($0*255).rounded())}}
        return legacy.additions[0]
    }
    let photo=image.replacingSources(PatchSources(items:[samples(100)]))
    let grow=try start.changing(to:photo,generated:1400,automatic:false)
    let keep=try start.changing(to:photo,generated:nil,automatic:false)
    try check(grow.total==1500 && grow.generated==1400 && keep.generated==1300,"grow and keep total")
    let twenty=PatchSource(name:"Warm tones",kind:.custom,rows:(0..<20).map{PatchSourceRow(rgb:[Double($0)/255,0,0])})
    let mix=image.replacingSources(PatchSources(items:[samples(150),twenty]))
    let plan=try PatchBudget(total:1500,validation:30,repeats:0,recipes:mix)
    try check(plan.fitting==1470 && plan.generated==1300 && plan.addedBuild==170,"slot accounting")
    let rounded=try PatchBudget(total:5,validation:1,repeats:0,recipes:image)
    let sameSize=try rounded.changing(to:image,generated:1,automatic:true)
    try check(sameSize.total==5 && sameSize.validation==1,"equal-size source edit lost a validation patch")
    for n in 0...150 {
        let scaled=try start.changing(to:photo,generated:n,automatic:true)
        try check(scaled.generated==n && !(100..<scaled.total).contains{t in
            let r=suggestedReserves(t)
            return t-r.validation-r.repeats==n+100
        },"first scaled fit")
    }
    for total in [0,1,2,3,100_000,100_001] {
        let fits=PatchBudget.valid(total:total,validation:0,repeats:0,recipes:manual,automatic:false)
        try check(fits == (3...100_000).contains(total),"manual minimum or bounds")
    }
    print("Verified legacy and mixed draft reads, rejection by older readers, duplication, portable restore, protected counts and reserve rounding.")
}
