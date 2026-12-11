import AppKit

extension Explorer {
    func verifyPrinterBuild(in folder:URL)throws {
        let fm=FileManager.default
        let usage=try InstrumentPort.usage(of:"colprof")
        for option in BuildOption.all {
            var recipe=PrinterBuildRecipe(),expected=option.flag
            switch option.control {
            case .toggle:recipe.values[option.id]="on";expected="-"+option.id
            case .choice(let options):
                let chosen=options.last!;recipe.values[option.id]=chosen
                expected=option.id=="Zi" ? "-Z"+chosen:option.flag+chosen
            case .file(let ext):
                recipe.assets[option.id]=folder.appendingPathComponent("Fixture."+ext[0])
                if option.id=="fSpectrum"{expected="-foption-fSpectrum.sp"}
            case .text:
                if ["k","K"].contains(option.id){recipe.values[option.id]="p 0 0 1 1 1";expected=option.flag+"p"}
                else if ["c","d"].contains(option.id){recipe.values[option.id]="pp";expected=option.flag+"pp"}
                else{recipe.values[option.id]="Test field"}
            case .number(let range):recipe.values[option.id]=String(range.lowerBound)
            }
            try recipe.checkInstalled(usage,spectral:true,withImage:false)
            let flags=try recipe.options(matte:true,name:"Test print",reference:"source.icc",imageFlags:[],basis:.standard,spectral:true,channels:.cmyk)
            guard flags.contains(expected) else{throw WorkError("Missing argument for "+option.title)}
            if option.restriction(channels:.rgb,spectral:false) != nil,
               (try? recipe.options(matte:true,name:"Test print",reference:"source.icc",imageFlags:[],basis:.standard,spectral:false,channels:.rgb)) != nil{
                throw WorkError("Incorrect applicability for "+option.title)
            }
        }
        var built=[PrinterChannels:CatalogProfile](),rgbReadings:URL?
        // Analytic printer curves keep the profiling and installation checks independent of hardware and user files.
        for channels in [PrinterChannels.rgb,.cmy,.cmyk] {
            let count=channels.rawValue.count,levels=[0.0,0.33,0.66,1.0]
            var samples=[[Double]]([[]])
            for _ in 0..<count {samples=samples.flatMap{p in levels.map{p+[$0]}}}
            let fields=["SAMPLE_ID"]+channels.rawValue.map{channels.rawValue+"_"+String($0)}+xyzFields
            var lines=["CTI3","DESCRIPTOR \"Printer profile verification\"","DEVICE_CLASS \"OUTPUT\"",
                "COLOR_REP \""+channels.rawValue+"_XYZ\"","NUMBER_OF_FIELDS \(fields.count)","BEGIN_DATA_FORMAT",
                fields.joined(separator:" "),"END_DATA_FORMAT","NUMBER_OF_SETS \(samples.count)","BEGIN_DATA"]
            for (i,sample) in samples.enumerated(){
                let k=count==4 ? sample[3]:0
                let rgb=sample.prefix(3).map{max(0.012,pow(channels == .rgb ? $0 : (1-$0)*(1-0.92*k),1.8))}
                let (r,g,b)=(rgb[0],rgb[1],rgb[2])
                let xyz=[0.436*r+0.385*g+0.143*b,0.222*r+0.717*g+0.061*b,0.014*r+0.097*g+0.714*b]
                lines.append(String(i+1)+" "+(sample+xyz).map{String(format:"%.7f",$0*100)}.joined(separator:" "))
            }
            let dir=folder.appendingPathComponent(channels.rawValue+"-"+UUID().uuidString)
            try fm.createDirectory(at:dir,withIntermediateDirectories:true)
            let url=dir.appendingPathComponent("Reference print.ti3")
            try (lines+["END_DATA",""]).joined(separator:"\n").write(to:url,atomically:false,encoding:.utf8)
            let work=try OpenWork.open([url]),w=try inspector(work);w.kept=true
            guard let input=work.record.files.first,let table=try w.tableList(input).first else{throw WorkError("Verification readings missing.")}
            w.start();w.buildDialog(input,table)
            guard let page=w.printerBuildPage else{throw WorkError("Build setup did not appear for "+channels.rawValue)}
            page.editor.draft.name="Cotton Rag · "+channels.rawValue;page.editor.draft.medium="Matte"
            page.editor.usage=try InstrumentPort.usage(of:"colprof")
            page.editor.draft.recipe.quality="l";page.editor.draft.recipe.mapping=""
            page.editor.draft.recipe.model=channels == .rgb ? "x":"l"
            if channels == .cmyk {page.editor.draft.recipe.values["l"]="280";page.editor.draft.recipe.values["k"]="r"}
            guard page.canBuild else{throw WorkError("Build setup rejected "+channels.rawValue)}
            if channels == .rgb {
                w.window.setContentSize(NSSize(width:1240,height:880));RunLoop.current.run(until:Date().addingTimeInterval(0.3))
                try captureWindow(w.window,to:folder.appendingPathComponent("build.png"))
            }
            let before=Set(profileBrowser.everything.compactMap(\.occurrence))
            page.build(page.editor.draft,page.editor.usage)
            let timeout=Date().addingTimeInterval(60)
            while Date()<timeout && !profileBrowser.selected.contains(where:{$0.name==page.editor.draft.name && $0.occurrence.map{!before.contains($0)}==true}) {
                RunLoop.current.run(until:Date().addingTimeInterval(0.05))
            }
            guard let saved=profileBrowser.selected.first(where:{$0.name==page.editor.draft.name}),
                  let id=saved.occurrence,let profile=w.file(id),let receipt=(profile.dependencies ?? []).compactMap(w.file).first(where:{$0.name=="build.json"}) else{
                throw WorkError("The completed build was not selected in Profiles for "+channels.rawValue)
            }
            let icc=try WorkICC(saved.url),json=try JSONSerialization.jsonObject(with:Data(contentsOf:w.work.url(receipt))) as? [String:Any]
            guard icc.space.trimmingCharacters(in:.whitespaces)==channels.rawValue,json?["profileSHA256"] as? String==icc.digest,
                  json?["arguments"] as? [String]==(try page.flags.get()) else{throw WorkError("ICC or command receipt differs from Build setup.")}
            let install=ProfileInstallation(root:dir.appendingPathComponent("ColorSync test")),first=try install.install(saved)
            guard try install.install(saved)==first,install.installed(saved)==first,try OpenWork.stream(first).digest==icc.digest else{throw WorkError("Installation did not preserve ICC identity.")}
            try install.uninstall(saved,trash:{try fm.moveItem(at:$0,to:dir.appendingPathComponent("Removed installation.icc"))})
            guard install.installed(saved)==nil,try OpenWork.stream(saved.url).digest==icc.digest else{throw WorkError("Uninstall affected the archived ICC.")}
            try w.rebuildProfile(profile)
            guard let replay=w.printerBuildPage,replay.editor.draft.recipe.quality=="l",replay.editor.draft.recipe.model==page.editor.draft.recipe.model,
                  replay.editor.draft.recipe.mapping.isEmpty,replay.editor.draft.recipe.values==page.editor.draft.recipe.values else{throw WorkError("Reopening the saved recipe changed a fitting option.")}
            built[channels]=saved
            if channels == .rgb {rgbReadings=url}
        }
        if let rgb=built[.rgb],let cmy=built[.cmy],let rgbReadings {try verifyStageProfiles(rgb:rgb,cmy:cmy,readings:rgbReadings,output:folder)}
        print("Verified native Build setup, RGB/CMY/CMYK ICCs, command receipts, selection and user installation copies.")
    }
}
