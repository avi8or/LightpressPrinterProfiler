import AppKit

/// New copies remain temporary until the same project accepts the entire preset
final class PreparedTargetPreset {
    private var preset:TargetPreset
    private var created=[URL]()

    init(_ draft:TargetPreset,in folder:URL,embedded:Data?=nil,copyCurve:Bool=false,located:[String:URL]=[:])throws {
        preset=draft
        try draft.validatePlannerState()
        let fm=FileManager.default
        let temp=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var madeTemp=false
        defer{if madeTemp {try? fm.removeItem(at:temp)}}
        var inputs=[(String,URL,ExternalInputIdentity)]()
        func verify(_ url:URL,key:String,expected:ExternalInputIdentity?)throws->ExternalInputIdentity {
            let file=url.lastPathComponent
            guard let actual=try? ExternalInputIdentity.capture(url),expected.map({$0==actual}) ?? (located[key] != nil) else{
                throw PresetInputIssue(key:key,name:file,changed:fm.fileExists(atPath:url.path))
            }
            if key=="cal" || key=="C" {
                let tables=try WorkTable.read(url)
                guard tables.count==1 else{throw WorkError("Choose one RGB printer calibration for “"+file+"”.")}
                _=try RGBPrintCalibration(table:tables[0])
            }else{try PatchRecipes.validateFile(url,key:key)}
            return actual
        }
        if (draft.menus["cal"] ?? 0) != 0 {
            let url:URL
            if let embedded {
                try fm.createDirectory(at:temp,withIntermediateDirectories:false)
                madeTemp=true
                url=temp.appendingPathComponent("calibration.cal")
                try embedded.write(to:url)
                preset.calibrationIdentity=try ExternalInputIdentity.capture(url)
            }else if let file=located["cal"] ?? draft.calibration.map({URL(fileURLWithPath:$0)}) {url=file}
            else{throw PresetInputIssue(key:"cal",name:"calibration.cal",changed:false)}
            inputs.append(("cal",url,try verify(url,key:"cal",expected:preset.calibrationIdentity)))
        }
        if preset.recipes?.sources?.generated==nil {
            for key in ["c","C"] {
                if let file=located[key] {preset.recipes?.values[key]=file.path}
            }
            try preset.resolveStoredInputs(in:folder)
            for key in ["c","C"] {
                guard let value=preset.recipes?.values[key],value != "none",!value.isEmpty else{continue}
                let file=URL(fileURLWithPath:value)
                let id=try verify(file,key:key,expected:preset.recipes?.fileIdentities?[key])
                inputs.append((key,file,id))
            }
        }
        for (key,url,identity) in inputs {
            let copy=try ProjectFolderExport.keepCurve(url,in:folder,identity:identity,copyOwned:key=="cal" && copyCurve)
            if copy.standardizedFileURL != url.resolvingSymlinksInPath().standardizedFileURL {created.append(copy)}
            if key=="cal" {
                preset.calibration=copy.path;preset.calibrationIdentity=identity
            }else{
                preset.recipes?.values[key]=copy.path
                if preset.recipes?.fileIdentities==nil {preset.recipes?.fileIdentities=[:]}
                preset.recipes?.fileIdentities?[key]=identity
            }
        }
    }

    func take()->TargetPreset {
        created.removeAll()
        return preset
    }

    deinit {
        for url in created {try? FileManager.default.removeItem(at:url.deletingLastPathComponent())}
    }
}

extension PresetInputIssue {
    func locate(in window:NSWindow,located:[String:URL],then:@escaping([String:URL])->Void) {
        let panel=NSOpenPanel()
        panel.title="Locate "+name
        panel.message=localizedDescription
        panel.prompt="Locate"
        panel.canChooseDirectories=false;panel.allowsMultipleSelection=false
        panel.beginSheetModal(for:window){answer in
            guard answer == .OK,let url=panel.url else{return}
            var found=located;found[key]=url
            then(found)
        }
    }
}
