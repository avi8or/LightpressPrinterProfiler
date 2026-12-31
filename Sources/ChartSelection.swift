import Foundation

extension ProfileProject {
    private func approvedForFit(_ file:WorkFile)->Bool {
        guard let digest=file.digest else{return false}
        return verificationFitApprovals?[file.id.uuidString]==digest
    }

    func verificationStatus(of file:WorkFile)->String? {
        if approvedForFit(file) {return "Approved for Build"}
        return file.verificationOnly==true ? "Verification only":nil
    }

    func applyingFitApproval(to file:WorkFile)->WorkFile {
        guard file.verificationOnly==true,approvedForFit(file) else{return file}
        var allowed=file
        allowed.verificationOnly=false
        return allowed
    }

    mutating func approveVerificationFit(_ data:ProjectMeasurements)throws {
        guard let input=try data.verificationFitInput(),let digest=input.file.digest,
              try data.work(for:id).patchPlan(input.file,table:input.table).fitCount>0 else {
            throw WorkError("Choose complete readings from a characterization chart with matching patch roles.")
        }
        if verificationFitApprovals==nil {verificationFitApprovals=[:]}
        verificationFitApprovals?[input.file.id.uuidString]=digest
        useInputs(chart:activeTarget,readings:input.file.id.uuidString,for:5)
    }

    func selectedDesign(in designs:[ImportedTargetDesign])->ImportedTargetDesign? {
        selectedDesignIndex(in:designs).map{designs[$0]}
    }

    func hasAmbiguousChart(in designs:[ImportedTargetDesign])->Bool {
        guard let digest=activeTarget ?? designs.first?.file.digest,activeGeneratedReference==nil,activeChartID==nil else{return false}
        return designs.lazy.filter{$0.file.digest==digest}.prefix(2).count>1
    }

    func selectedDesignIndex(in designs:[ImportedTargetDesign])->Int? {
        guard !hasAmbiguousChart(in:designs) else{return nil}
        guard let digest=activeTarget else{return activeGeneratedReference==nil && activeChartID==nil ? designs.indices.first:nil}
        let matches:[Int]
        if let ref=activeGeneratedReference {
            guard targets.indices.contains(ref.folderIndex) else{return nil}
            let chart=targets[ref.folderIndex].appendingPathComponent(ref.filename).standardizedFileURL
            matches=designs.indices.filter{designs[$0].generatedIndex==ref.folderIndex && designs[$0].url.standardizedFileURL==chart && designs[$0].file.digest==digest}
        }else{
            matches=designs.indices.filter{designs[$0].file.digest==digest && (activeChartID==nil || activeChartID==designs[$0].file.id)}
        }
        return matches.count==1 ? matches.first:nil
    }

    mutating func chooseDesign(_ design:ImportedTargetDesign)throws {
        guard let digest=design.file.digest,try OpenWork.stream(design.url).digest==digest else{
            throw WorkError("This chart changed. Select its original file or import the revised chart.")
        }
        useDesign(design)
    }

    // Some legacy selections identify the exact TI3 but only the chart’s digest
    mutating func restoreReadingTarget(in designs:[ImportedTargetDesign],packages:[(URL,WorkRecord)]) {
        guard hasAmbiguousChart(in:designs),let digest=activeTarget,
              let reading=currentInputs.selectedReading.flatMap(UUID.init(uuidString:)) else{return}
        var matches=Set<UUID>()
        if let chart,chart.sessions.contains(where:{$0.file.id==reading}) {matches.insert(chart.target.id)}
        for (_,record) in packages where record.project==id {
            guard let raw=record.files.first(where:{$0.id==reading && $0.ext=="ti3"}),
                  !record.isComparisonEvidence(raw),!record.isBuildSubset(raw),
                  let target=record.targets[reading.uuidString] else{continue}
            guard let chart=record.files.first(where:{$0.ext=="ti2" && $0.id.uuidString==target && $0.digest==digest}) else{return}
            matches.insert(chart.id)
        }
        let bound=designs.filter{matches.contains($0.file.id) && $0.file.digest==digest}
        if matches.count==1,bound.count==1 {useDesign(bound[0])}
    }

    private mutating func useDesign(_ design:ImportedTargetDesign) {
        // A linked import may refer to the generated TI2 itself
        activeTarget=design.file.digest
        if let index=design.generatedIndex,targets.indices.contains(index),
           targets[index].appendingPathComponent(design.file.name).standardizedFileURL==design.url.standardizedFileURL {
            activeGeneratedReference = .init(folderIndex:index,filename:design.file.name)
        }else{activeChartID=design.file.id}
    }

    func hasUnassignedReadings(in packages:[(URL,WorkRecord)])->Bool {
        if measurementSelection?["no-target"] != nil {return true}
        return packages.contains{_,record in
            record.project==id && record.files.contains{file in
                file.ext=="ti3" && record.targets[file.id.uuidString]=="none" &&
                    !record.isBuildSubset(file) && !record.isComparisonEvidence(file)
            }
        }
    }
}

extension ImportedTargetDesign {
    func refinementKey(among charts:[Self])->String {
        if let digest=file.digest,!charts.contains(where:{$0.file.digest==digest && $0.file.id != file.id}) {return digest}
        return ProjectRelationships.chartID(file)
    }
    static func refinementChoice(_ preferred:String?,among charts:[Self])->Self? {
        guard let key=preferred ?? charts.last?.file.digest else{return nil}
        let matches=charts.filter{$0.file.digest==key || ProjectRelationships.chartID($0.file)==key}
        return matches.count==1 ? matches[0]:nil
    }
    var roleIdentity:String {
        if let roles=companions.first(where:{$0.0.name=="patch-roles.csv"}) {return roles.0.digest ?? roles.0.id.uuidString}
        return requiresRoles ? "missing":"unmarked"
    }

    func fittingPurpose()throws->SupplementalTarget.Purpose? {
        if let receipt=try recordedPurpose() {
            guard let target=receipt.target else{throw WorkError("The saved chart purpose has no recorded checksum. Locate the original target before building.")}
            return target.purpose
        }
        guard let roles=companions.first(where:{$0.0.name=="patch-roles.csv"}) else{
            if requiresRoles {throw WorkError("Restore patch-roles.csv to check which patches can be used in a fit.")}
            return nil
        }
        guard let table=try WorkTable.read(roles.1).first,table.sourceDigest==roles.0.digest,let role=table.fields.firstIndex(of:"role"),!table.rows.isEmpty else{
            throw WorkError("Restore the original patch-roles.csv to check which patches can be used in a fit.")
        }
        let values=try table.rows.map{try ChartPatchRole(manifestValue:$0[role])}
        if values.contains(.fit){return nil}
        return values.contains(.diagnostic) ? .diagnostic:.verification
    }
}

extension ProjectMeasurements {
    func verificationFitInput()throws->Input? {
        guard let input=selection,input.file.verificationOnly==true,input.file.comparisonEvidence != true,
              !comparisonOnly,!simulated,isComplete(input),let target,let design=selectedDesign,
              try design.fittingPurpose()==nil else{return nil}
        // A role manifest can include both fitting rows and protected evidence on the same print
        let roles=try design.recordedFile("patch-roles.csv",required:rolesRequired)
        let plan=try PatchPlan.resolve(readings:input.table,target:target.table,
                                       chartName:(target.file.name as NSString).deletingPathExtension,manifest:roles?.0)
        guard plan.fitCount>0,plan.manifestSHA256==roles?.1.sha256 else{return nil}
        return input
    }

    var selectedDesign:ImportedTargetDesign? {
        guard let target else{return nil}
        let pages=patchFiles.filter{$0.0.isPage}.map(\.1)
        return ImportedTargetDesign(file:target.file,url:target.url,pages:pages,companions:patchFiles,requiresRoles:rolesRequired)
    }
}

extension ReadingSessions {
    func lastMeasurement(_ file:WorkFile)->AcquisitionAttempt? {
        history[file.id]?.last{$0.usable && $0.rawFile==file.id}
    }
}
