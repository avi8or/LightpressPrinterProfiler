import AppKit
import CryptoKit

/// Match by sheet digest and physical patch position because both repeats share one RGB recipe
struct ProofTestSheetReview {
    typealias Receipt=ProofTestSheet.Receipt
    struct Measurement:Codable,Equatable {
        static let modes=["M0","M1","M2","M3"],observers=["1931_2","1964_10","2015_2","2015_10"],backings=["white","black","self"]
        var mode="",observer="",backing=""
        var valid:Bool {
            (mode.isEmpty || Self.modes.contains(mode)) && (observer.isEmpty || Self.observers.contains(observer)) && (backing.isEmpty || Self.backings.contains(backing))
        }
        var known:Bool {valid && !mode.isEmpty && !observer.isEmpty && !backing.isEmpty}
        var label:String {
            let observerName=["1931_2":"1931 2°","1964_10":"1964 10°","2015_2":"2015 2°","2015_10":"2015 10°"][observer]
            return [mode.isEmpty ? "Unknown mode":mode,observerName ?? "Unknown observer",backing.isEmpty ? "Unknown backing":backing+" backing"].joined(separator:" · ")
        }
    }
    struct Reading {
        let value:Lab,condition:Measurement
    }
    struct Entry {
        let page:Int,check:ProofTestSheet.Check,name:String,left:String,right:String
        func label(_ side:String)->String {"Page \(page) · \(side)\(check.detail) · \(name)"}
        func metrics(_ record:Record,profile:Measurement)->(left:Double?,right:Double?,spread:Double?) {
            func error(_ key:String)->Double? {
                guard profile.known,record.conditions?[key]==profile,let lab=record.readings[key] else{return nil}
                return workDE00(check.predictedAbsoluteD50,lab)
            }
            var spread:Double?
            if let a=record.readings[left],let b=record.readings[right],let context=record.conditions?[left],context.known,context==record.conditions?[right] {
                spread=workDE00(a,b)
            }
            return (error(left),error(right),spread)
        }
    }
    struct Record:Codable,Equatable {
        var submitted=false,printed=false,measured=false,reviewed=false
        var appearance="",note="",readings=[String:Lab]()
        var impression:UUID?=UUID(),conditions:[String:Measurement]?
        mutating func merge(_ values:[String:Reading]) {
            if conditions==nil {conditions=[:]}
            for (key,reading) in values {readings[key]=reading.value;conditions?[key]=reading.condition}
        }
        mutating func clear(_ key:String){
            readings[key]=nil;conditions?[key]=nil
            if conditions?.isEmpty==true {conditions=nil}
        }
    }
    private struct Revision:Codable {
        let receiptDigest:String,date:Date,record:Record
        var sequence:Int?,parentDigest:String?
    }
    let folder:URL,receipt:Receipt,entries:[Entry],digest:String
    private(set) var latest:Record,latestFile:URL?
    let issues:[String:String]
    var damaged:[String] {issues.keys.sorted()}
    private var history:[String:String],sequence:Int
    private static let header="Page\tDetail\tPatch\tIndependent\tL*\ta*\tb*\tR16\tG16\tB16\tSide\tChartID\tProfileSHA256\tPageSHA256\tSheetSHA256"
    private static let measuredHeader=header+"\tMode\tObserver\tBacking"

    var profile:Measurement {
        let basis=receipt.profileMeasurement,condition=receipt.condition
        let standard=basis?.standard ?? (condition.profileD50Confirmed==true)
        return Measurement(mode:basis?.mode ?? condition.profileMode ?? "",observer:standard ? "1931_2":"",backing:condition.profileBacking ?? "")
    }

    private static func sha(_ data:Data)->String {
        SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
    }
    private static func positions(_ receipt:Receipt,digest:String)throws->[Entry] {
        var entries=[Entry](),seen=Set<Int>()
        for (offset,page) in receipt.pages.enumerated(){
            guard page.details.count==page.checks.count,!page.checks.isEmpty else{throw WorkError("Page \(offset+1) lists \(page.details.count) details and \(page.checks.count) check patches. Each detail needs one check. Restore the original Sheet.json or export the draft again.")}
            for (detail,check) in zip(page.details,page.checks){
                guard check.detail==detail.number,check.detail>0,seen.insert(check.detail).inserted,
                      detail.crop.fits(Int.max,Int.max),detail.checks.count==2,check.rgb16.count==3,check.sourcePixel==detail.crop.point(at:.init(x:0.5,y:0.5))
                else{throw WorkError("Page \(offset+1) contains an invalid or repeated detail (\(detail.number), “\(detail.name)”). Restore the original Sheet.json or export the draft again.")}
                func key(_ patch:String)->String {
                    let fields=[String(offset+1),String(check.detail),patch]+check.rgb16.map(String.init)
                    return (fields+[receipt.side,receipt.chartID.uuidString,receipt.profileDigest,page.digest,digest]).joined(separator:"\t")
                }
                entries.append(Entry(page:offset+1,check:check,name:detail.name,left:key("Left"),right:key("Right")))
            }
        }
        return entries
    }
    static func template(for receipt:Receipt,data:Data)throws->String {
        var lines=[measuredHeader]
        for entry in try positions(receipt,digest:sha(data)){
            for key in [entry.left,entry.right] {
                var columns=key.components(separatedBy:"\t")
                columns.insert(contentsOf:["","","",""],at:3)
                lines.append((columns+["","",""]).joined(separator:"\t"))
            }
        }
        return lines.joined(separator:"\n")+"\n"
    }

    init(folder:URL)throws {
        self.folder=folder
        let file=folder.appendingPathComponent("Sheet.json")
        let data=try Data(contentsOf:file),digest=Self.sha(data)
        let receipt:Receipt
        do{receipt=try JSONDecoder().decode(Receipt.self,from:data)}
        catch{throw WorkError(failureDetail(error,at:file))}
        guard ["A","B"].contains(receipt.side),receipt.condition.complete,!receipt.pages.isEmpty,receipt.encoding=="DeviceRGB 16-bit",
              receipt.sourceCrop.fits(Int.max,Int.max),
              !receipt.submitted,!receipt.printed,!receipt.measured,!receipt.reviewed else{
            throw WorkError("Open the original test sheet draft. Record printing and measurement in Review Test Sheet and leave Sheet.json unchanged.")
        }
        guard receipt.profile=="Profile "+receipt.side+".icc" else{throw WorkError("The recorded printer profile path does not match this proof side.")}
        let icc=try WorkICC(folder.appendingPathComponent(receipt.profile))
        guard icc.digest==receipt.profileDigest,icc.purpose=="Printer output",icc.space=="RGB " else{throw WorkError("The printer profile has changed. Restore the ICC file that came with this draft.")}
        for (offset,page) in receipt.pages.enumerated(){
            let file=folder.appendingPathComponent("Draft \(receipt.side) - \(offset+1).pdf")
            guard file.lastPathComponent==page.file,try OpenWork.stream(file).digest==page.digest,
                  let document=CGPDFDocument(file as CFURL),document.numberOfPages==1,let leaf=document.page(at:1)?.dictionary else{
                throw WorkError("Page \(offset+1) is missing or has changed. Restore the original PDF.")
            }
            var resources:CGPDFDictionaryRef?,images:CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(leaf,"Resources",&resources),let resources,
                  CGPDFDictionaryGetDictionary(resources,"XObject",&images),let images else{throw WorkError("“\(page.file)” has no check images. Restore the original PDF.")}
            for (index,check) in page.checks.enumerated(){
                var stream:CGPDFStreamRef?,type=CGPDFDataFormat.raw
                let recipe=check.rgb16.map(\.bigEndian).withUnsafeBytes{Data($0)}
                guard CGPDFDictionaryGetStream(images,"Check\(index)",&stream),let stream,
                      CGPDFStreamCopyData(stream,&type) as Data?==recipe else{throw WorkError("The check patch on page \(offset+1) has different RGB values. Restore the original PDF and Sheet.json.")}
            }
        }
        self.receipt=receipt;self.digest=digest
        entries=try Self.positions(receipt,digest:digest)
        let files=try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)
        var revisions=[(revision:Revision,url:URL,hash:String)](),corrupt=[String:String](),inventory=[String:String]()
        var seen=Set<String>()
        let valid=Set(entries.flatMap{[$0.left,$0.right]})
        for url in files.sorted(by:{$0.lastPathComponent<$1.lastPathComponent}) where url.lastPathComponent.hasPrefix("Review-") && url.pathExtension=="json" {
            let name=url.lastPathComponent
            inventory[name]="unreadable"
            guard ProjectFolderExport.regularMember(url,in:folder) else{corrupt[name]="Expected a regular file inside the draft folder.";continue}
            let bytes:Data
            do{bytes=try Data(contentsOf:url)}catch{corrupt[name]=failureDetail(error);continue}
            let hash=Self.sha(bytes)
            inventory[name]=hash
            let revision:Revision
            do{revision=try JSONDecoder().decode(Revision.self,from:bytes)}catch{corrupt[name]=failureDetail(error);continue}
            guard revision.receiptDigest==digest else{corrupt[name]="This review belongs to a different sheet.";continue}
            guard (0..<Int.max).contains(revision.sequence ?? 0) else{corrupt[name]="The review sequence number is out of range.";continue}
            guard Self.valid(revision.record,keys:valid) else{corrupt[name]="The saved measurements or patch references are invalid.";continue}
            if seen.insert(hash).inserted {revisions.append((revision,url,hash))}
        }
        // Dates order legacy reviews until the first linked revision establishes a single chain
        revisions.sort {
            ($0.revision.sequence ?? 0,$0.revision.date,$0.url.lastPathComponent) <
            ($1.revision.sequence ?? 0,$1.revision.date,$1.url.lastPathComponent)
        }
        var parent=digest,prior=0,linked=false
        for entry in revisions {
            let number=entry.revision.sequence ?? 0,source=entry.revision.parentDigest
            let conflict=WorkError("This sheet has competing reviews near \(entry.url.lastPathComponent). Keep both copies and reopen the complete folder for the review you want.")
            if number>0 && number==prior {throw conflict}
            if let source {
                if source != parent,source==digest || seen.contains(source) {throw conflict}
                guard number>0,source==parent else{throw WorkError("The earlier review for \(entry.url.lastPathComponent) is missing or changed. Restore the original review files and reopen the folder.")}
                linked=true
            }else if linked {throw conflict}
            parent=entry.hash;prior=number
        }
        let recent=revisions.last
        var record=recent?.revision.record ?? Record()
        if record.impression==nil {record.impression=UUID()}
        latest=record;latestFile=recent?.url;sequence=recent?.revision.sequence ?? 0
        issues=corrupt;history=inventory
    }
    private static func valid(_ record:Record,keys:Set<String>)->Bool {
        record.readings.allSatisfy{keys.contains($0.key) && validLab($0.value)} &&
        (record.conditions ?? [:]).allSatisfy{record.readings[$0.key] != nil && $0.value.valid}
    }

    private static func validLab(_ lab:Lab)->Bool {
        (0...100).contains(lab.l) && (-200...200).contains(lab.a) && (-200...200).contains(lab.b)
    }
    func readings(from text:String)throws->[String:Reading] {
        let lines=text.split(omittingEmptySubsequences:false,whereSeparator:{$0.isNewline}).map(String.init)
        let columns=lines.first==Self.measuredHeader ? 18:15
        guard columns==18 || lines.first==Self.header else{throw WorkError("Use the draft’s tab-separated Readings.tsv with its original headers.")}
        let valid=Set(entries.flatMap{[$0.left,$0.right]})
        var readings=[String:Reading](),seen=Set<String>()
        for (index,line) in lines.dropFirst().enumerated(){
            if line.trimmingCharacters(in:.whitespaces).isEmpty {continue}
            var row=line.components(separatedBy:"\t")
            guard row.count==columns else{throw WorkError("Row \(index+2) needs \(columns) tab-separated columns. Keep the empty cells in Readings.tsv.")}
            var condition=Measurement()
            if columns==18 {
                condition=Measurement(mode:row[15].uppercased(),observer:row[16],backing:row[17].lowercased())
                row.removeLast(3)
                guard condition.valid else{throw WorkError("Row \(index+2) has an unknown optical mode, observer or backing. See Read me.txt for accepted codes, or leave unknown fields blank.")}
            }
            let values=Array(row[3...6])
            row.removeSubrange(3...6)
            let key=row.joined(separator:"\t")
            guard valid.contains(key) else{throw WorkError("Row \(index+2) doesn’t match a patch in this draft. Copy the row from the original Readings.tsv and edit only Independent, Lab, Mode, Observer and Backing.")}
            guard seen.insert(key).inserted else{throw WorkError("Row \(index+2) repeats an earlier patch. Keep one row for each Left and Right patch.")}
            // Blank measurement cells leave the existing reading intact when the editor merges an import
            if values.allSatisfy(\.isEmpty){continue}
            guard values[0].lowercased()=="yes",let l=Double(values[1]),let a=Double(values[2]),let b=Double(values[3]),
                  Self.validLab(Lab(l:l,a:a,b:b)) else{
                throw WorkError("In row \(index+2), enter “yes” under Independent and use absolute D50 Lab values. L* must be 0 to 100, a* and b* each −200 to 200. Use a decimal point.")
            }
            readings[key]=Reading(value:Lab(l:l,a:a,b:b),condition:condition)
        }
        guard !readings.isEmpty else{throw WorkError("Fill in at least one independent reading before importing the TSV.")}
        return readings
    }

    @discardableResult func save(_ record:Record)throws->Self {
        let valid=Set(entries.flatMap{[$0.left,$0.right]})
        guard Self.valid(record,keys:valid) else{throw WorkError("A reading or measurement condition does not belong to this sheet.")}
        var next=sequence+1
        while next<Int.max,history["Review-\(next).json"] != nil {next+=1}
        guard next<Int.max else{throw WorkError("The review sequence is invalid. Check the saved review files.")}
        let parent=latestFile.flatMap{history[$0.lastPathComponent]} ?? digest
        let revision=Revision(receiptDigest:digest,date:Date(),record:record,sequence:next,parentDigest:parent)
        let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
        let stage=folder.appendingPathComponent(".review-"+UUID().uuidString)
        let data=try encoder.encode(revision)
        try data.write(to:stage,options:.withoutOverwriting)
        defer{try? FileManager.default.removeItem(at:stage)}
        let current=try Self(folder:folder),destination=folder.appendingPathComponent("Review-\(next).json")
        guard current.digest==digest,current.history==history else{throw WorkError("This sheet or review changed. Reopen it before saving.")}
        // Concurrent editors can propose the same sequence number, but only one may publish it
        func fail(_ code:Int32)->Error {
            code==EEXIST ? WorkError("Another editor saved a review. Reopen the test sheet before saving."):POSIXError(POSIXErrorCode(rawValue:code) ?? .EIO)
        }
        // The next impression must continue from exactly this save, even if another editor writes later.
        var saved=self
        saved.latest=record;saved.latestFile=destination;saved.sequence=next
        saved.history[destination.lastPathComponent]=Self.sha(data)
        guard renamex_np(stage.path,destination.path,UInt32(RENAME_EXCL)) != 0 else{return saved}
        guard errno==ENOTSUP else{throw fail(errno)}
        // exFAT and FAT32 lack exclusive renames, so claim the name before moving the review onto it
        let claim=Darwin.open(destination.path,O_WRONLY|O_CREAT|O_EXCL,0o644)
        guard claim>=0 else{throw fail(errno)}
        close(claim)
        guard rename(stage.path,destination.path)==0 else{
            let code=errno;unlink(destination.path);throw fail(code)
        }
        return saved
    }
}
