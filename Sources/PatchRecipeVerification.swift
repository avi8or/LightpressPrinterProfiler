import Foundation

func verifyGeneratorOptions(in folder:URL,profile:URL)throws {
    func check(_ value:Bool,_ why:String)throws {if !value {throw WorkError("Generator settings · "+why)}}
    func options(_ values:[String:String],keep:Bool=false)throws->[String] {
        try PatchRecipes(values:values,keepDuplicates:keep).arguments(build:2,gray:0)
    }
    func generate(_ values:[String:String],name:String="Options")throws->WorkTable {
        let args=try options(values)
        _=try runLayoutTool(argyllTool("targen"),in:folder,arguments:args+[name])
        return try WorkTable.read(folder.appendingPathComponent(name+".ti1"))[0]
    }
    for key in ["m","M","b","s","n","e","B"] {
        for value in ["0","1","2"] {
            let valid=(try? options([key:value])) != nil
            try check(valid==(value != "1" || ["e","B"].contains(key)),"unexpected count for -"+key+value)
        }
    }
    let full=["m":"5","M":"0"],surface=["m":"0","M":"5"]
    try check(try options(full).suffix(1)==["-m5"],"surface zero erased the full cube")
    try check(try options(surface).suffix(1)==["-M5"],"the wrong cube option was emitted")
    try check((try? options(["m":"5","M":"5"]))==nil,"conflicting cube modes")
    try check(try generate(full).rows.count==125,"wrong full cube")
    try check(try generate(surface).rows.count==98,"wrong surface cube")
    for (key,value,total) in [("m","47",103825),("M","131",101404),("b","38",105527)] {
        let inputs=[key:value]
        try check(try PatchRecipes(values:inputs).rawFixedCount(gray:0,build:2)==total,"wrong fixed-count estimate for -"+key)
        try check((try? options(inputs,keep:true))==nil,"oversize unfiltered grid")
        try check((try? options([key:value,"F":"50,0,0,30"],keep:true)) != nil,"ignored a filter before measuring the fixed rows")
    }
    for key in ["p","l","T"] {
        for value in ["0","-0.5","nan"] {try check((try? options([key:value]))==nil,"accepted -"+key+value)}
    }
    for key in ["l","T"] {
        try check((try? options([key:"0.04999"]))==nil,"a positive ink limit would be recorded as zero")
        try check(try options([key:"0.05"]).contains("-"+key+"0.05"),"the first recordable ink limit was rejected")
        try check(try options([key:""]).allSatisfy{!$0.hasPrefix("-"+key)},"an empty ink limit overrode the default")
    }
    for (key,low,high,invalid) in [("A","0","1","1.1"),("N","0","10","10.1"),("V","1","4","0.9"),("a","0","0.5","1")] {
        for value in [low,high] {try check((try? options([key:value])) != nil,"rejected -"+key+value)}
        try check((try? options([key:invalid]))==nil,"accepted -"+key+invalid)
    }
    _=try generate(["N":"10","m":"2"])
    let sphere="100 , 0 ,0, 5 "
    try check(try options(["F":sphere]).contains("-F100,0,0,5"),"the Lab sphere retained spaces before commas")
    try check(try options(["F":" 50.0 , -0.5 ,+2 ,1e1"]).contains("-F50,-0.5,2,10"),"noncanonical Lab sphere")
    try check((try? options(["F":sphere,"c":"none"]))==nil,"synthetic coordinates passed as Lab")
    try check((try? options(["F":"50,,0,10"]))==nil,"missing Lab component")
    for model in ["",profile.path] {
        let result=try generate(["m":"3","F":sphere,"c":model])
        guard let rgb=result.indices(rgbFields),result.rows.contains(where:{result.values($0,rgb)==[100,100,100]}) else{
            throw WorkError("A D50 paper-white sphere contained no paper white.")
        }
    }
    let file=folder.appendingPathComponent("Limit.cal")
    let cal="CAL\nDEVICE_CLASS OUTPUT\nCOLOR_REP iRGB\nNUMBER_OF_FIELDS 4\nBEGIN_DATA_FORMAT\nRGB_I RGB_R RGB_G RGB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 3\nBEGIN_DATA\n0 0 0 0\n0.5 0.30 0.45 0.60\n1 1 1 1\nEND_DATA\n"
    try Data(cal.replacingOccurrences(of:"0.45",with:"-0.1").utf8).write(to:file)
    try check((try? options(["C":file.path]))==nil,"negative curve sample")
    try Data(cal.utf8).write(to:file)
    try check((try? options(["c":"none","C":file.path]))==nil,"a disabled calibration was offered")
    let model=folder.appendingPathComponent("Embedded.icc")
    let training=try Data(contentsOf:profile.deletingPathExtension().appendingPathExtension("ti3"))
    try (training+Data(("\n"+cal).utf8)).write(to:model.deletingPathExtension().appendingPathExtension("ti3"))
    _=try runLayoutTool(argyllTool("colprof"),in:folder,arguments:["-ql","Embedded"])
    for explicitNone in [false,true] {
        var values=["c":model.path,"l":"200","m":"5"]
        if explicitNone {values["C"]="none"}
        let table=try generate(values)
        let limit=try PatchInkLimit(PatchRecipes(values:values))
        let dark=[0.0,0.5,0.5]
        try check(table.rows.count==(explicitNone ? 106:103) && limit?.accepts(dark)==explicitNone,
                  "embedded calibration differed between the generator and validation rows")
    }
    for (index,model) in ["",profile.path].enumerated() {
        for calibrated in [false,true] {
            let settings=["c":model,"C":calibrated ? file.path:"none","m":"5","l":"200","T":"140"]
            let table=try generate(settings)
            try check(table.metadata["TOTAL_INK_LIMIT"].flatMap(Double.init)==200 && table.rows.count==(calibrated ? 103:106),"ignored calibration in the fixed grid")
            let n=table.rows.count+2,name="Limit \(index) \(calibrated)"
            let preset=TargetPreset(fields:[:],menus:["source":0],rulerSpan:300,manualSpan:300,plannerTotal:n,
                                    validation:1,repeats:0,boundary:0,gray:0,recipes:PatchRecipes(colors:[[255,255,255]],values:settings))
            let job=TargetExport(printCondition:[:],preset:preset,total:n,capacity:300,pages:1,width:210,fullLength:297,
                                 finalLength:297,scanSpan:297,across:false,argyll:true,flags:["-ii1","-T45","-M6"])
            let output=folder.appendingPathComponent(name)
            try job.write(to:output,chartName:name)
            let written=try WorkTable.read(output.appendingPathComponent(name+".ti1"))[0]
            guard let rgb=written.indices(rgbFields),written.rows.count==n,written.metadata["TOTAL_INK_LIMIT"].flatMap(Double.init)==200,
                  written.metadata["TEXT_SPACER_TOTAL_INK_LIMIT"].flatMap(Double.init)==140 else{throw WorkError("The written chart lost an ink limit or a patch.")}
            for row in written.rows {
                guard let values=written.values(row,rgb) else{throw WorkError("Unusable TI1 values.")}
                var total=0.0
                for (channel,middle) in zip(values,[0.30,0.45,0.60]) {
                    let x=1-channel/100
                    total+=calibrated ? (x<=0.5 ? 2*x*middle:middle+2*(x-0.5)*(1-middle)):x
                }
                try check(total<=2.000001,"a published row exceeded the ink limit")
            }
            let black=PatchSource(name:"Black",kind:.custom,rows:[PatchSourceRow(rgb:[0,0,0])])
            try check((try? PatchOutput(generated:[],sources:[black],validation:0,repeats:0,
                                       encoding:TargetEncoding(flags:["-T45"]),recipes:preset.recipes))==nil,"a fixed black lay outside the ink limit")
        }
    }
    try verifyMixedEstimates(in:folder)
    try verifyDuplicateCurves(in:folder,profile:profile,curve:file)
    print("Verified targen grids, weights, Lab limits, iRGB CAL filtering, final checks and one scan estimate white.")
}

private func verifyDuplicateCurves(in folder:URL,profile:URL,curve:URL)throws {
    let fm=FileManager.default,source=folder.appendingPathComponent("Curve project")
    let duplicate=folder.appendingPathComponent("Curve duplicate"),moved=folder.appendingPathComponent("Moved duplicate")
    let model=try ProjectFolderExport.keepCurve(profile,in:source),cal=try ProjectFolderExport.keepCurve(curve,in:source)
    let identity=try ExternalInputIdentity.capture(cal)
    var recipes=PatchRecipes(values:["c":model.path,"C":cal.path],spread:"q")
    recipes.fileIdentities=["c":try ExternalInputIdentity.capture(model),"C":identity]
    func layout(_ mode:Int)->TargetPreset {
        TargetPreset(fields:[:],menus:["cal":mode],rulerSpan:297,manualSpan:297,calibration:cal.path,
                     plannerTotal:48,validation:0,repeats:0,boundary:0,gray:0,recipes:recipes,calibrationIdentity:identity)
    }
    var original=ProfileProject(id:UUID(),name:"Curves")
    original.recipes=recipes;original.layout=layout(1);original.previousTargetDrafts=[.init(name:"Recorded",preset:layout(2))]
    try original.nativeRecord(in:source).write(to:source.appendingPathComponent("project.json"))
    var copy=ProfileProject(id:UUID(),name:"Copies")
    copy.recipes=recipes;copy.layout=original.layout;copy.previousTargetDrafts=original.previousTargetDrafts
    try ProjectDuplicate.write(copy,original:original,source:source,folder:duplicate,imports:[])
    try Data("changed".utf8).write(to:cal)
    let failed=folder.appendingPathComponent("Changed input")
    guard (try? ProjectDuplicate.write(copy,original:original,source:source,folder:failed,imports:[]))==nil,
          !fm.fileExists(atPath:failed.path) else{throw WorkError("A changed design input published a partial duplicate.")}
    try fm.moveItem(at:source,to:folder.appendingPathComponent("Offline source"))
    try fm.moveItem(at:duplicate,to:moved)
    let data=try Data(contentsOf:moved.appendingPathComponent("project.json"))
    var project=try JSONDecoder().decode(ProfileProject.self,from:data)
    try project.locateNativeInputs(from:data,in:moved)
    guard let active=project.layout,let earlier=project.previousTargetDrafts?.first?.preset,
          let local=active.calibration,local==earlier.calibration,project.recipes?.values["C"]==local,
          ProjectFolderExport.regularMember(URL(fileURLWithPath:local),in:moved) else{
        throw WorkError("The duplicated project did not retain its calibration.")
    }
    for (flag,preset) in [("-K",active),("-I",earlier)] {
        let opened=try PreparedTargetPreset(preset,in:moved).take()
        guard opened==preset,let printer=opened.recipes?.values["c"],opened.recipes?.values["C"]==local,
              ProjectFolderExport.regularMember(URL(fileURLWithPath:printer),in:moved) else{
            throw WorkError("Reopening a moved duplicate needed an external generator input.")
        }
        var job=TargetExport(printCondition:[:],preset:opened,total:48,capacity:300,pages:1,width:210,fullLength:297,
                             finalLength:297,scanSpan:297,across:false,argyll:true,flags:["-ii1","-T45","-M6",flag,local])
        job.preparedLayout=try PreparedPatchLayout(job)
        let output=folder.appendingPathComponent("Duplicate "+flag)
        try job.write(to:output)
        try identity.verify(output.appendingPathComponent("calibration.cal"))
    }
    for changed in [true,false] {
        if changed {try Data("changed".utf8).write(to:URL(fileURLWithPath:local))}
        else{try fm.removeItem(at:URL(fileURLWithPath:local))}
        do {_=try PreparedTargetPreset(active,in:moved);throw WorkError("Reopening accepted an unavailable calibration.")}
        catch let issue as PresetInputIssue where issue.key=="cal" && issue.changed==changed {}
    }
    print("Verified independent duplicate calibration and generator files after both folders moved, -K and -I export, and missing or changed file prompts.")
}

private func verifyMixedEstimates(in folder:URL)throws {
    let url=folder.appendingPathComponent("Saved.ti2")
    let data="CTI2\nCOLOR_REP iRGB\nAPPROX_WHITE_POINT \"96.42 100 82.49\"\nNUMBER_OF_FIELDS 8\nBEGIN_DATA_FORMAT\nSAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B XYZ_X XYZ_Y XYZ_Z\nEND_DATA_FORMAT\nNUMBER_OF_SETS 1\nBEGIN_DATA\n1 A1 100 100 100 96.42 100 82.49\nEND_DATA\n"
    try Data(data.utf8).write(to:url)
    let file=WorkFile(id:UUID(),path:"Saved.ti2",digest:try OpenWork.stream(url).digest)
    let saved=try SavedChartRecipes(ImportedTargetDesign(file:file,url:url,pages:[]))
    let mixed=[try PatchSource.frozen(saved),PatchSource(name:"New",kind:.custom,rows:[PatchSourceRow(rgb:[1,1,1])])]
    let recipes=PatchRecipes().replacingSources(PatchSources(items:mixed))
    let preset=TargetPreset(fields:[:],menus:["source":1],rulerSpan:297,manualSpan:297,plannerTotal:2,
                            validation:0,repeats:0,boundary:0,gray:0,recipes:recipes)
    let job=TargetExport(printCondition:[:],preset:preset,total:2,capacity:300,pages:1,width:210,fullLength:297,
                         finalLength:297,scanSpan:297,across:false,argyll:false,flags:["-ii1","-T45","-M6"])
    let output=folder.appendingPathComponent("Mixed white")
    try job.write(to:output,chartName:"Mixed")
    let table=try WorkTable.read(output.appendingPathComponent("Mixed.ti1"))[0]
    guard let xyz=table.indices(["XYZ_X","XYZ_Y","XYZ_Z"]),table.rows.count==2,
          table.rows.allSatisfy({table.values($0,xyz)==[95.05,100,108.90]}),
          table.metadata["APPROX_WHITE_POINT"]=="95.05 100 108.90",table.metadata["ACCURATE_EXPECTED_VALUES"]==nil,
          saved.rows[0].xyz==["96.42","100","82.49"] else{throw WorkError("Identical device whites had different scan estimates or the saved XYZ changed.")}
}
