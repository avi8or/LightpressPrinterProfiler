import AppKit

extension Explorer {
    private func verifyBuildFooter(_ w:WorkInspector,_ form:PrinterBuildForm,in folder:URL)throws {
        let window=w.window,editor=form.editor,original=window.frame
        defer{window.setFrame(original,display:true)}
        func settle(){RunLoop.current.run(until:Date().addingTimeInterval(0.2));window.layoutIfNeeded()}
        window.setContentSize(NSSize(width:780,height:590))
        settle()
        if let doc=w.outer.documentView {doc.scrollToVisible(NSRect(x:0,y:doc.bounds.maxY-1,width:1,height:1))}
        settle()
        let origin=w.outer.contentView.bounds.origin
        editor.showOptions(true);settle()
        guard w.outer.contentView.bounds.origin==origin else{throw WorkError("Opening All Argyll options moved the Build form.")}
        editor.showHelp=true;editor.showCommand=true
        settle()
        guard let footer=editor.footer,let doc=w.outer.documentView,doc.frame.height>w.outer.bounds.height*2,
              window.toolbar?.items.contains(where:{$0.label=="Done"})==false else{throw WorkError("Build setup lost its scrolling options or still offers Done.")}
        doc.scrollToVisible(NSRect(x:0,y:doc.bounds.maxY-1,width:1,height:1));settle()
        guard [footer.submit,footer.cancel].allSatisfy({$0.window===window && $0.enclosingScrollView==nil && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty}),
              footer.submit.isEnabled,footer.submit.keyEquivalent=="\r",footer.cancel.keyEquivalent=="\u{1b}" else{throw WorkError("Build and Cancel must stay reachable below the options.")}
        try captureWindow(window,to:folder.appendingPathComponent("Build - expanded.png"))
        editor.filter="Fluorescent";editor.showHelp=false;editor.showCommand=false;settle()
        doc.scrollToVisible(NSRect(x:0,y:doc.bounds.maxY-1,width:1,height:1));settle()
        let help=descendants(doc,ColorChoiceInfoButton.self)
        guard let fwa=help.first(where:{$0.accessibilityLabel()=="About Fluorescent whitener compensation"}),
              fwa.isEnabled,!fwa.visibleRect.isEmpty else{throw WorkError("An unavailable FWA setting must still offer help.")}
        let before=try form.flags.get()
        fwa.performClick(nil);settle()
        guard fwa.helpIsVisible,try form.flags.get()==before else{throw WorkError("Build help must open without changing the profile.")}
        fwa.openHelp();settle()
        print("Verified Build help for an unavailable setting without changing the colprof command.")
        editor.showHelp=true;editor.showCommand=true
        editor.advanced=false;editor.filter="Copyright";editor.draft.recipe.values["V"]="5"
        settle()
        guard !footer.submit.isEnabled,!footer.show.isHidden,footer.reason.stringValue.contains("Dark-region emphasis") else{throw WorkError("The invalid advanced setting was not identified in the footer.")}
        footer.show.performClick(nil)
        let timeout=Date().addingTimeInterval(3)
        while (window.firstResponder as? NSTextView)?.string != "5",Date()<timeout {settle()}
        try captureWindow(window,to:folder.appendingPathComponent("Build - fix field.png"))
        guard editor.advanced,editor.filter.isEmpty,editor.reveal==nil,
              (window.firstResponder as? NSTextView)?.string=="5" else{throw WorkError("Show field did not reveal and focus the invalid advanced setting.")}
        window.makeFirstResponder(nil)
        editor.draft.recipe.values["V"]=nil;editor.advanced=false;editor.showHelp=false;editor.showCommand=false
        editor.draft.medium=""
        guard !footer.submit.isEnabled,footer.reason.stringValue.contains("paper surface") else{throw WorkError("Missing paper surface did not explain the unavailable build.")}
        footer.show.performClick(nil);settle()
        guard editor.reveal==nil else{throw WorkError("The paper surface field was not revealed.")}
        window.makeFirstResponder(nil)
        editor.draft.medium="Matte"
        doc.scrollToVisible(NSRect(x:0,y:0,width:1,height:1));settle()
        guard footer.submit.isEnabled,footer.reason.isHidden else{throw WorkError("A corrected draft could not build.")}
    }

    static func verifyBuildArguments(in folder:URL)throws {
        let usage=try InstrumentPort.usage(of:"colprof")
        guard BuildOption.all.filter({$0.matches("-nP")}).map(\.id)==["nP"],
              BuildOption.all.filter({$0.matches("-np")}).map(\.id)==["np"],
              BuildOption.all.contains(where:{$0.matches("COPYRIGHT")}),
              Set(BuildOption.all.map{$0.guidance.detail}).count==BuildOption.all.count else{
            throw WorkError("Build options need distinct guidance and case-sensitive Argyll flag searches.")
        }
        var combined=PrinterBuildRecipe()
        combined.mapping="-S";combined.values["sourceCompression"]="20"
        func mappingFlags(_ recipe:PrinterBuildRecipe)throws->[String] {
            try recipe.options(matte:true,name:"Mapping check",reference:"source.icc",imageFlags:[],basis:.standard,spectral:false,channels:.rgb)
        }
        let restored=try JSONDecoder().decode(PrinterBuildRecipe.self,from:JSONEncoder().encode(combined))
        let dual=try mappingFlags(restored)
        guard let start=dual.firstIndex(of:"-S"),dual[start...].starts(with:["-S","source.icc","-S","20"]) else{throw WorkError("Lost ICC luminance with percentage compression.")}
        combined.assets["g"]=folder.appendingPathComponent("test.gam")
        guard (try? mappingFlags(combined))==nil else{throw WorkError("An image gamut would be ignored with percentage compression.")}
        combined.mapping=""
        let inactive=try JSONSerialization.jsonObject(with:JSONEncoder().encode(combined))
        let reopened=try MappingBaseline.savedRecipe(["recipeVersion":1,"recipe":inactive])
        guard combined.activeRecipe.assets.isEmpty,reopened.assets.isEmpty,combined.assetName("g")==nil,
              try !mappingFlags(combined).contains("-g") else{throw WorkError("A disabled image gamut stayed in the saved recipe.")}
        combined.mapping="-S"
        guard combined.activeRecipe.assets["g"] != nil else{throw WorkError("Toggling mapping lost the draft gamut.")}
        combined.assets["g"]=nil
        for value in ["0","100","101","nan"] {
            combined.values["sourceCompression"]=value
            guard (try? mappingFlags(combined))==nil else{throw WorkError("Invalid ICC compression was accepted.")}
        }
        combined.mapping="-s"
        guard try mappingFlags(combined)==mappingFlags(PrinterBuildRecipe()) else{throw WorkError("An inactive compression field changed perceptual mapping.")}
        combined.source="Percentage";combined.percent="100";combined.expansion="5"
        guard try mappingFlags(combined).contains("100") else{throw WorkError("Lost independent compression and expansion.")}
        combined.expansion="100"
        guard (try? mappingFlags(combined))==nil else{throw WorkError("A collapsed expansion gamut was accepted.")}
        for option in BuildOption.all {
            guard !option.guidance.summary.isEmpty,!option.guidance.detail.isEmpty else{throw WorkError("Missing Build guidance for "+option.title)}
            var recipe=PrinterBuildRecipe(),expected=option.flag,argument:String?
            if option.id=="T" {recipe.values["t"]="rl"}
            if option.id=="nS" {recipe.mapping="-S"}
            for (code,_) in option.presets {
                recipe.values[option.id]=option.applyingPreset(code,to:"mt a:50 b:20")
                let args=try recipe.options(matte:true,name:"Preset check",reference:"source.icc",imageFlags:[],basis:.standard,spectral:false,channels:.cmyk)
                let key=option.flag
                guard let i=args.firstIndex(of:key+code),
                      !["c","d"].contains(option.id) || args[i...].starts(with:[key+code,key+"a:50",key+"b:20"]) else{throw WorkError("Lost preset or parameters for "+option.title)}
            }
            switch option.control {
            case .toggle:recipe.values[option.id]="on";expected="-"+option.id
            case .choice(let options):
                let chosen=options.last!;recipe.values[option.id]=chosen
                expected=option.id=="Zi" ? "-Z"+chosen:option.flag+chosen
            case .file(let ext):
                recipe.assets[option.id]=folder.appendingPathComponent("Fixture."+ext[0])
                let leaf="option-"+option.id+"."+ext[0]
                if option.id=="fSpectrum"{expected="-foption-fSpectrum.sp"}
                else{argument=["Y":"c:"+leaf,"pc":leaf+",,","pp":","+leaf+",","ps":",,"+leaf][option.id,default:leaf]}
            case .text:
                if ["k","K"].contains(option.id){recipe.values[option.id]="p 0 0 1 1 1";expected=option.flag+"p"}
                else if ["c","d"].contains(option.id){recipe.values[option.id]="pp";expected=option.flag+"pp"}
                else{recipe.values[option.id]="Test field";argument="Test field"}
            case .number(let range):argument=String(range.lowerBound+1.5);recipe.values[option.id]=argument
            }
            try recipe.checkInstalled(usage,spectral:true,withImage:false)
            let flags=try recipe.options(matte:true,name:"Test print",reference:"source.icc",imageFlags:[],basis:.standard,spectral:true,channels:.cmyk)
            guard flags.contains(expected) else{throw WorkError("Missing argument for "+option.title)}
            if let argument {
                let i=flags.lastIndex(of:expected)!
                guard flags[i+1]==argument else{throw WorkError(option.title+" passed “"+flags[i+1]+"” to colprof instead of “"+argument+"”.")}
            }
            if option.restriction(channels:.rgb,spectral:false) != nil,
               (try? recipe.options(matte:true,name:"Test print",reference:"source.icc",imageFlags:[],basis:.standard,spectral:false,channels:.rgb)) != nil{
                throw WorkError("Incorrect applicability for "+option.title)
            }
        }
    }

    func verifyPrinterBuild(in folder:URL)throws {
        let fm=FileManager.default
        try Self.verifyBuildArguments(in:folder)
        let original=ProfileDefaults.copyright
        defer{ProfileDefaults.copyright=original}
        var built=[PrinterChannels:CatalogProfile](),rgbReadings:URL?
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
            ProfileDefaults.copyright=channels == .rgb ? "© 2026 Sample Press":""
            w.start();w.buildDialog(input,table)
            if channels == .rgb {
                let escape=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:w.window.windowNumber,context:nil,characters:"\u{1b}",charactersIgnoringModifiers:"\u{1b}",isARepeat:false,keyCode:53)!
                w.window.sendEvent(escape)
                guard w.activeBuildForm==nil,w.window.toolbar?.items.contains(where:{$0.label=="Done"})==true else{throw WorkError("Escape did not cancel setup and restore the inspection commands.")}
                w.buildDialog(input,table)
            }
            guard let page=w.printerBuildPage else{throw WorkError("Build setup did not appear for "+channels.rawValue)}
            page.editor.draft.name="Cotton Rag · "+channels.rawValue;page.editor.draft.medium="Matte"
            page.editor.usage=try InstrumentPort.usage(of:"colprof")
            page.editor.draft.recipe.quality="l";page.editor.draft.recipe.mapping=""
            page.editor.draft.recipe.model=channels == .rgb ? "x":"l"
            if channels == .cmyk {page.editor.draft.recipe.values["l"]="280";page.editor.draft.recipe.values["k"]="r"}
            guard page.canBuild else{throw WorkError("Build setup rejected "+channels.rawValue)}
            if channels == .rgb {
                let tags=page.editor.draft.recipe.values
                guard tags["C"]=="© 2026 Sample Press",tags["A"]==nil,tags["M"]==nil else{
                    throw WorkError("An independent reading must pick up copyright without borrowing a printer from a project.")
                }
                try verifyBuildFooter(w,page,in:folder)
                w.window.setContentSize(NSSize(width:1240,height:880));RunLoop.current.run(until:Date().addingTimeInterval(0.3))
                try captureWindow(w.window,to:folder.appendingPathComponent("build.png"))
            }
            let before=Set(profileBrowser.everything.compactMap(\.occurrence))
            guard let footer=page.editor.footer else{throw WorkError("The printer form needs a fixed Build action.")}
            if channels == .rgb {
                guard footer.submit.keyEquivalent=="\r",w.window.makeFirstResponder(nil) else{throw WorkError("The valid build did not restore Return.")}
                let key=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:w.window.windowNumber,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",isARepeat:false,keyCode:36)!
                w.window.sendEvent(key)
                guard w.window.attachedSheet != nil else{throw WorkError("Return did not begin a valid build.")}
            }else{footer.submit.performClick(nil)}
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
            let corrected=try WorkICC(data:icc.correctingPaperWhite(Lab(l:96,a:1,b:3),name:"Corrected "+channels.rawValue),fallbackName:"")
            guard corrected.training==icc.training,corrected.space==icc.space else{throw WorkError("Paper white correction lost the build data.")}
            let install=ProfileInstallation(root:dir.appendingPathComponent("ColorSync test")),first=try install.install(saved)
            guard try install.install(saved)==first,install.installed(saved)==first,try OpenWork.stream(first).digest==icc.digest else{throw WorkError("Installation did not preserve ICC identity.")}
            try install.uninstall(saved,trash:{try fm.moveItem(at:$0,to:dir.appendingPathComponent("Removed installation.icc"))})
            guard install.installed(saved)==nil,try OpenWork.stream(saved.url).digest==icc.digest else{throw WorkError("Uninstall affected the archived ICC.")}
            if channels == .rgb {
                let bytes=try Data(contentsOf:saved.url)
                guard bytes.range(of:Data("(C) 2026 Sample Press".utf8)) != nil else{throw WorkError("The ICC lost its default copyright.")}
            }
            ProfileDefaults.copyright="Changed after the build"
            try w.rebuildProfile(SavedProfileBuild(profile,in:w.work))
            guard let replay=w.printerBuildPage,replay.editor.draft.recipe.quality=="l",replay.editor.draft.recipe.model==page.editor.draft.recipe.model,
                  replay.editor.draft.recipe.mapping.isEmpty,replay.editor.draft.recipe.values==page.editor.draft.recipe.values else{throw WorkError("Reopening the saved recipe changed a fitting option.")}
            built[channels]=saved
            if channels == .rgb {rgbReadings=url}
        }
        if let rgb=built[.rgb],let cmy=built[.cmy],let rgbReadings {try verifyStageProfiles(rgb:rgb,cmy:cmy,readings:rgbReadings,output:folder)}
        print("Verified native Build setup, RGB/CMY/CMYK ICCs, command receipts, selection and user installation copies.")
    }
}
