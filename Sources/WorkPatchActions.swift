import AppKit

extension WorkInspector {
    func collectChartArtifacts(for reading:WorkFile,table:WorkTable)throws {
        if work.joinedCutSource(for:reading) != nil{return}
        if work.record.roundMerges?[reading.id.uuidString] != nil {return}
        let fm=FileManager.default,raw=try work.url(reading)
        var target=match(reading,table)?.0
        if target==nil {
            let root=raw.deletingLastPathComponent(),manifest=root.appendingPathComponent("patch-roles.csv")
            let known=["preset.json","target-purpose.json","Target.txt","commands.json"].filter{fm.fileExists(atPath:root.appendingPathComponent($0).path)}
            if ChartAssets.requiresRoles(known),!fm.fileExists(atPath:manifest.path) {throw WorkError("This generated target is missing patch-roles.csv. Restore its role manifest before fitting.")}
            if work.record.targets[reading.id.uuidString] != nil {
                guard !fm.fileExists(atPath:manifest.path) else{throw WorkError("Choose the TI2 that belongs to this patch role manifest.")}
                return
            }
            if fm.fileExists(atPath:manifest.path),let roles=try WorkTable.read(manifest).first,let col=roles.fields.firstIndex(of:"chart") {
                let matches=try Set(roles.rows.map{$0[col]}).compactMap{ name->URL? in
                    guard (name as NSString).lastPathComponent==name else{throw WorkError("Invalid chart name in role manifest.")}
                    let path=root.appendingPathComponent(name+".ti2")
                    guard fm.fileExists(atPath:path.path),let chart=try WorkTable.read(path,indexOnly:true).first,ChartMatch.assess(table,chart).verified else{return nil}
                    return path
                }
                guard matches.count==1,let chart=matches.first else{throw WorkError("Choose the TI2 that matches these readings and their role manifest.")}
                target=include(chart)
            }else if fm.fileExists(atPath:manifest.path) {
                throw WorkError("The saved patch role manifest is unreadable. Restore the matching target folder.")
            }
        }
        guard let target else{return}
        try work.bindChartArtifacts(target)
        work.record.targets[reading.id.uuidString]=target.id.uuidString
    }

    func identifyEvidence(for profile:WorkFile,reading:WorkFile,index:Int){
        let key=profile.id.uuidString+"/"+reading.id.uuidString+"/\(index)"
        let prior=work.record.evidenceOrigins?[key],origin=LivePopUpButton()
        origin.addItems(withTitles:PatchOrigin.Kind.allCases.map(\.rawValue))
        if let prior,let index=PatchOrigin.Kind.allCases.firstIndex(of:prior.kind){origin.selectItem(at:index)}
        let reference=LiveTextField(string:prior?.reference ?? "")
        reference.placeholderString="Print or session identifier and condition record"
        let alert=NSAlert();alert.messageText="Identify the printed observations"
        alert.informativeText="“Separate print run · same condition” means another run with the same printer, paper, media setting, quality, color-correction bypass and measurement condition as this revision. “Job reference” identifies the print, scan or condition record behind that choice."
        let confirm=alert.addButton(withTitle:"Record source");alert.addButton(withTitle:"Cancel")
        let grid=NSGridView(views:[[label("Source"),origin],[label("Job reference"),reference]])
        let gated=formGate(grid,confirm:confirm,watching:[reference]){[weak origin] in
            guard let origin,PatchOrigin.Kind.allCases[origin.indexOfSelectedItem] != .unknown,
                  reference.stringValue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{return nil}
            return "Include a job, scan or condition reference for this source."
        }
        origin.changed=gated.refresh
        alert.fitAccessory(gated.view,relativeTo:window,preferredWidth:465)
        alert.beginSheetModal(for:window){[weak self] result in
            guard let self,result == .alertFirstButtonReturn else{return}
            let kind=PatchOrigin.Kind.allCases[origin.indexOfSelectedItem],id=reference.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
            if self.work.record.evidenceOrigins==nil{self.work.record.evidenceOrigins=[:]}
            self.work.record.evidenceOrigins?[key]=PatchOrigin(kind:kind,reference:id)
            self.render()
        }
    }
}
