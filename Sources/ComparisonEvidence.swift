import Foundation

extension WorkRecord {
    func isComparisonEvidence(_ file:WorkFile)->Bool {
        if let evidence=file.comparisonEvidence {return evidence}
        // Earlier drift receipts listed the two original inputs only as dependencies
        return file.ext=="ti3" && files.contains{
            $0.name=="Drift comparison.json" && ($0.dependencies?.contains(file.id) ?? true)
        }
    }
}

extension DriftComparisonReceipt {
    struct Reading {
        let name:String,url:URL,original:WorkFile?,table:WorkTable,condition:String?,precision:PatchPrecision?,project:ProfileProject?
    }

    static func archive(_ current:Reading,_ baseline:Reading,comparison:SharedPatches,records:[WorkRecord],
                        filingIn project:ProfileProject?,receipt:URL,progress:Progress)throws->OpenWork {
        var work=OpenWork(record:WorkRecord(name:"Drift comparison · "+current.name+" / "+baseline.name))
        work.record.project=project?.id;work.record.projectName=project?.title
        var inputs=[Input]()
        for reading in [current,baseline] {
            let digest=try OpenWork.stream(reading.url,progress:progress).digest
            guard digest==reading.table.sourceDigest,reading.original.map({$0.digest==digest}) != false else{
                throw WorkError("The readings in "+reading.url.lastPathComponent+" changed. Reimport the file before saving this comparison.")
            }
            let original=reading.original
            let file=WorkFile(id:UUID(),path:reading.url.lastPathComponent,digest:digest,comparisonEvidence:true)
            work.record.files.append(file);work.urls[file.id]=reading.url
            let related=records.filter{reading.project != nil && $0.project==reading.project?.id}
            let attempt=original.flatMap{WorkRecord.acquisition(for:$0,among:related)}
            var source=ProjectFileSource()
            if let owner=reading.project,let original {
                source=ProjectFileSource.current(in:owner,records:related)[original.id.uuidString] ?? source
                source.path.append(.init(project:owner.id,title:owner.title,item:original.id.uuidString,name:reading.name,copied:Date()))
            }
            source.comparisonOnly=true;source.mode=reading.condition
            if work.record.fileSources==nil {work.record.fileSources=[:]}
            work.record.fileSources?[file.id.uuidString]=source
            inputs.append(.init(name:reading.name,occurrence:file.id,sha256:digest,condition:reading.condition,precision:reading.precision,
                                attempt:attempt,printJob:source.print,sourceOccurrence:original?.id))
            progress.completedUnitCount+=1
        }
        let report=Self(date:Date(),inputs:inputs,matching:comparison.matching,
                        summary:comparison.summary(conditions:(current.condition,baseline.condition)),pairs:comparison.pairs,
                        simulated:current.table.simulated || baseline.table.simulated)
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys,.prettyPrinted]
        let data=try encoder.encode(report)
        try progress.beginPublication()
        try data.write(to:receipt,options:.withoutOverwriting)
        let reportFile=work.add(receipt)
        work.depend(reportFile,on:Array(work.record.files.dropLast()))
        work.record.selected=reportFile.id;work.record.mode="File"
        progress.completedUnitCount+=1
        return work
    }
}
