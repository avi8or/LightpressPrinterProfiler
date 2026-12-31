import AppKit

func verifySelectedProofOutput(pair:ProofPair,side:Int,source:URL,printer:URL,
                               delivered:[UInt16],controlledTIFF:Data,in folder:URL)throws {
    func check(_ result:Bool,_ detail:String)throws {
        guard result else{throw WorkError("Selected proof output verification failed · "+detail)}
    }
    let name=side==0 ? "A":"B",other=side==0 ? "B":"A"
    let job=ProofHandoff(pair:pair,image:source,profiles:[printer],selectedSide:side)
    let handoff=folder.appendingPathComponent("Selected "+name),fm=FileManager.default
    try job.write(to:handoff)
    let one=try Data(contentsOf:handoff.appendingPathComponent("Device "+name+".tif"))
    try check(one==controlledTIFF,"single and paired handoffs contain identical recipes")
    try check(!fm.fileExists(atPath:handoff.appendingPathComponent("Profile "+other+".icc").path),"exports just the chosen profile")
    try check(!fm.fileExists(atPath:handoff.appendingPathComponent("Device "+other+".tif").path),"exports just the chosen device raster")
    let manifest=try JSONSerialization.jsonObject(with:Data(contentsOf:handoff.appendingPathComponent("Proof.json"))) as? [String:Any]
    try check(manifest?["side"] as? String==name && manifest?["pair"]==nil,"single-proof receipt identifies the selected side")

    let pdf=folder.appendingPathComponent("Print "+name+".pdf")
    let area=CGRect(x:15,y:25,width:550,height:700)
    let page=try ProofPrintPage(paper:CGSize(width:612,height:792),printable:area,crop:pair.crop,scale:0.5,placement:.bottomRight)
    try check(page.image.minY==area.minY && page.image.maxX==area.maxX && area.contains(page.image),"respects printable area, size and placement")
    try page.write(job,to:pdf)
    guard let document=CGPDFDocument(pdf as CFURL),document.numberOfPages==1,let leaf=document.page(at:1)?.dictionary,
          let catalog=document.catalog else{throw WorkError("The print spool file is unreadable.")}
    var resources:CGPDFDictionaryRef?,objects:CGPDFDictionaryRef?,photo:CGPDFStreamRef?,output:CGPDFArrayRef?,intent:CGPDFDictionaryRef?,icc:CGPDFStreamRef?
    guard CGPDFDictionaryGetDictionary(leaf,"Resources",&resources),let resources,
          CGPDFDictionaryGetDictionary(resources,"XObject",&objects),let objects,CGPDFDictionaryGetCount(objects)==1,
          CGPDFDictionaryGetStream(objects,"Photo",&photo),let photo,let properties=CGPDFStreamGetDictionary(photo),
          CGPDFDictionaryGetArray(catalog,"OutputIntents",&output),let output,CGPDFArrayGetDictionary(output,0,&intent),let intent,
          CGPDFDictionaryGetStream(intent,"DestOutputProfile",&icc),let icc else{throw WorkError("Missing proof image or destination ICC in the printed page.")}
    var resultType=CGPDFDataFormat.raw,space:UnsafePointer<CChar>?,bits:Int=0,width:Int=0,height:Int=0
    try check(CGPDFDictionaryGetName(properties,"ColorSpace",&space) && space.map{String(cString:$0)}=="DeviceRGB","spooled samples have no generic RGB conversion")
    try check(CGPDFDictionaryGetInteger(properties,"BitsPerComponent",&bits) && bits==16 &&
              CGPDFDictionaryGetInteger(properties,"Width",&width) && width==pair.crop.width &&
              CGPDFDictionaryGetInteger(properties,"Height",&height) && height==pair.crop.height,"spools the full upright crop at 16 bits")
    let expected=delivered.map(\.bigEndian).withUnsafeBytes{Data($0)}
    try check(CGPDFStreamCopyData(photo,&resultType) as Data?==expected,"exact printer recipes reach PDF in source orientation without display aids")
    let selectedICC=try Data(contentsOf:printer)
    try check(CGPDFStreamCopyData(icc,&resultType) as Data?==selectedICC,"output intent embeds the chosen printer profile")
    try verifyDraftSheet(job,expected:delivered,in:folder.appendingPathComponent("Draft "+name))
}

func verifyDraftSheet(_ job:ProofHandoff,expected:[UInt16],in destination:URL)throws {
    let crop=job.pair.crop,corner=ProofCrop(x:crop.x,y:crop.y,width:1,height:1)
    let paper=CGSize(width:612,height:792)
    let details=[(name:"Épreuve (1)",crop:crop),(name:"赤い花 "+String(repeating:"長い名前",count:12),crop:corner)]
    func draft(_ width:Double,_ items:[(name:String,crop:ProofCrop)])throws->ProofTestSheet {
        try ProofTestSheet(job:job,details:items,widthInches:width,paperPoints:paper,marginInches:0.5)
    }
    let sheet=try draft(3,details)
    let multiple=try draft(7,Array(repeating:details[0],count:30))
    let outside=ProofCrop(x:crop.x+crop.width,y:crop.y,width:1,height:1)
    guard sheet.pages.count==1,sheet.pages[0].count==2,sheet.pages[0][0].frame.width==216,
          multiple.pages.count>1,multiple.pages.flatMap({$0}).count==30,
          multiple.pages.flatMap({$0}).allSatisfy({$0.frame.width==504}),
          (try? draft(8,details))==nil,(try? draft(3,[]))==nil,(try? draft(3,[("Outside",outside)]))==nil,
          (try? sheet.write(to:destination,condition:.init()))==nil else{
        throw WorkError("Draft sheets must preserve final print scale, pagination, crop bounds and condition checks.")
    }
    let condition=ProofTestSheet.Condition(printer:"Test",stock:"Matte",preset:"Preset",quality:"High",calibration:"Fixture",profileMode:"M1",profileBacking:"white",profileD50Confirmed:true)
    try sheet.write(to:destination,condition:condition)
    let data=try Data(contentsOf:destination.appendingPathComponent("Sheet.json"))
    let receipt=try JSONDecoder().decode(ProofTestSheet.Receipt.self,from:data)
    let center=3*((crop.height/2)*crop.width+crop.width/2),rgb=Array(expected[center..<center+3])
    guard let page=receipt.pages.first,page.checks.count==2,page.details.count==2,
          !receipt.printed,!receipt.submitted,!receipt.measured,!receipt.reviewed,
          receipt.profileDigest==sheet.profile.digest,receipt.sourceDigest==job.pair.imageDigest,
          receipt.profile=="Profile "+sheet.side+".icc",try OpenWork.stream(destination.appendingPathComponent(receipt.profile)).digest==receipt.profileDigest,
          receipt.intent==sheet.profile.intent,receipt.bpc==sheet.bpc,
          page.checks[0].rgb16==rgb,page.checks[1].rgb16==Array(expected.prefix(3)),
          page.details.allSatisfy({detail in detail.checks.count==2 && detail.checks.allSatisfy{!$0.intersects(detail.frame)}}),
          (try? sheet.write(to:destination,condition:condition))==nil else{
        throw WorkError("Draft sheets must preserve recipes, provenance and attribution without replacing previous drafts.")
    }
    let file=destination.appendingPathComponent(page.file)
    var resources:CGPDFDictionaryRef?,objects:CGPDFDictionaryRef?
    guard try OpenWork.stream(file).digest==page.digest,let pdf=CGPDFDocument(file as CFURL),
          let leaf=pdf.page(at:1)?.dictionary,CGPDFDictionaryGetDictionary(leaf,"Resources",&resources),let resources,
          CGPDFDictionaryGetDictionary(resources,"XObject",&objects),let objects,CGPDFDictionaryGetCount(objects)==4 else{
        throw WorkError("The draft sheet is missing details or repeat checks.")
    }
    for (key,samples) in [("Photo",expected),("Check0",rgb),("Photo1",Array(expected.prefix(3))),("Check1",Array(expected.prefix(3)))]{
        var stream:CGPDFStreamRef?,type=CGPDFDataFormat.raw
        let bytes=samples.map(\.bigEndian).withUnsafeBytes{Data($0)}
        guard CGPDFDictionaryGetStream(objects,key,&stream),let stream,CGPDFStreamCopyData(stream,&type) as Data?==bytes else{
            throw WorkError("Draft \(key) must match the selected proof’s 16-bit device recipes.")
        }
    }
    var stream:CGPDFStreamRef?,format=CGPDFDataFormat.raw
    guard CGPDFDictionaryGetStream(leaf,"Contents",&stream),let stream,
          let raw=CGPDFStreamCopyData(stream,&format) as Data?,let drawing=String(data:raw,encoding:.ascii) else{throw WorkError("Missing test sheet labels.")}
    for text in [sheet.side+"1  Épreuve (1)",sheet.side+"2  "+details[1].name,"Left","Right"] {
        let hex=text.utf16.map{String(format:"%04x",$0)}.joined()
        guard drawing.contains("/ActualText <feff"+hex+">") else{throw WorkError("The PDF lost a label or detail identifier.")}
    }
    guard drawing.contains(" c\n"),drawing.components(separatedBy:"0.5 w").count==5,
          page.details.flatMap(\.checks).allSatisfy({abs($0.width*25.4/72-10)<0.001 && $0.width==$0.height}) else{
        throw WorkError("Missing outlined labels or 10 mm patch locators.")
    }
    try verifyDraftReview(in:destination)
}

private func verifyDraftReview(in folder:URL)throws {
    let review=try ProofTestSheetReview(folder:folder)
    let template=try String(contentsOf:folder.appendingPathComponent("Readings.tsv"),encoding:.utf8)
    var lines=template.split(whereSeparator:{$0.isNewline}).map(String.init)
    let entry=review.entries[0]
    let measured=[Lab(l:52,a:11,b:3),Lab(l:53,a:12,b:2)]
    for (i,value) in measured.enumerated(){
        var fields=lines[i+1].components(separatedBy:"\t")
        fields.replaceSubrange(3...6,with:["yes",String(value.l),String(value.a),String(value.b)])
        fields.replaceSubrange(15...17,with:["M1","1931_2","white"])
        lines[i+1]=fields.joined(separator:"\t")
    }
    var record=review.latest
    func merge(_ row:String)throws {
        record.merge(try review.readings(from:lines[0]+"\n"+row))
    }
    try merge(lines[1]);try merge(lines[2])
    let metrics=entry.metrics(record,profile:review.profile)
    guard record.readings.count==2,metrics.left==workDE00(entry.check.predictedAbsoluteD50,measured[0]),
          metrics.spread==workDE00(measured[0],measured[1]),(try? review.readings(from:template))==nil else{
        throw WorkError("Draft checks must compare independent readings to predictions and one another.")
    }
    for (index,value) in [(15,"M2"),(16,"1964_10"),(17,"black"),(15,"")] {
        var fields=lines[2].components(separatedBy:"\t")
        fields[index]=value
        try merge(fields.joined(separator:"\t"))
        let result=entry.metrics(record,profile:review.profile)
        guard result.spread==nil,result.right==nil,result.left != nil else{throw WorkError("Incompatible measurements were compared.")}
    }
    try merge(lines[2])
    let legacy=lines.prefix(2).map{$0.components(separatedBy:"\t").prefix(15).joined(separator:"\t")}.joined(separator:"\n")
    var earlier=review.latest
    earlier.merge(try review.readings(from:legacy))
    guard earlier.readings.count==1,entry.metrics(earlier,profile:review.profile).left==nil else{throw WorkError("A prior template acquired an invented measurement condition.")}
    for index in [0,1,2,3,4,7,10,11,12,13,14,15,16,17] {
        var fields=lines[1].components(separatedBy:"\t")
        fields[index]=index==4 ? "nan":"mismatch"
        guard (try? review.readings(from:lines[0]+"\n"+fields.joined(separator:"\t")))==nil else{
            throw WorkError("Draft review accepted mismatched reading column \(index).")
        }
    }
    for (row,reason) in [("1\t2","18 tab-separated columns"),(lines[1],"repeats an earlier patch")] {
        for gap in [[],[""]] as [[String]] {
            for newline in ["\n","\r\n"] {
                do {
                    _=try review.readings(from:([lines[0],lines[1]]+gap+[row]).joined(separator:newline))
                    throw WorkError("Draft review accepted an invalid row.")
                } catch let issue as WorkError where issue.localizedDescription.contains("Row \(3+gap.count)") && issue.localizedDescription.contains(reason) {}
            }
        }
    }
    record.measured=true
    let continuation=try review.save(record)
    let saved=try ProofTestSheetReview(folder:folder)
    guard continuation.latest==record,saved.latest==record,
          let written=continuation.latestFile,let reopened=saved.latestFile,
          written.resolvingSymlinksInPath()==reopened.resolvingSymlinksInPath() else{
        throw WorkError("Save and Start New Print lost the saved review.")
    }
    let copy=folder.deletingLastPathComponent().appendingPathComponent("Next impression "+UUID().uuidString)
    try FileManager.default.copyItem(at:folder,to:copy)
    let firstPrint=try ProofTestSheetReview(folder:copy)
    var nextPrint=ProofTestSheetReview.Record();nextPrint.note="Second impression"
    let secondPrint=try firstPrint.save(nextPrint)
    nextPrint.reviewed=true
    let finalPrint=try secondPrint.save(nextPrint)
    guard finalPrint.latest==nextPrint,try ProofTestSheetReview(folder:copy).latest==nextPrint,finalPrint.latestFile != secondPrint.latestFile else{
        throw WorkError("The next print could not continue from the review saved in this window.")
    }
    guard saved.latest.readings==record.readings,saved.latest.measured,!saved.latest.printed,!saved.latest.submitted,
          !saved.latest.reviewed,saved.latest.appearance.isEmpty,(try? review.save(record))==nil,
          let first=saved.latestFile else{
        throw WorkError("An independent review must preserve recorded events and reject stale edits.")
    }
    var old=try JSONSerialization.jsonObject(with:Data(contentsOf:first)) as! [String:Any]
    old["date"]=Date().timeIntervalSinceReferenceDate+3600
    old["sequence"]=nil;old["parentDigest"]=nil
    try JSONSerialization.data(withJSONObject:old).write(to:first,options:.atomic)
    guard (try? saved.save(record))==nil else{throw WorkError("An existing review changed under the same name.")}
    let future=try ProofTestSheetReview(folder:folder)
    record.reviewed=true;record.appearance="Needs adjustment"
    try future.save(record)
    let firstID=record.impression
    record = .init()
    try merge(lines[2])
    guard record.impression != firstID,!record.reviewed,!record.measured,record.appearance.isEmpty,record.readings.count==1,
          entry.metrics(record,profile:review.profile).spread==nil else{throw WorkError("A reprint reused a prior assessment or reading.")}
    try merge(lines[1])
    record.clear(entry.left)
    guard record.readings[entry.left]==nil,record.conditions?[entry.left]==nil,
          record.readings[entry.right]==measured[1],record.conditions?[entry.right]?.mode=="M1" else{
        throw WorkError("Clearing one patch changed the other reading or retained its metadata.")
    }
    record.clear(entry.right)
    guard record.readings.isEmpty && record.conditions==nil else{throw WorkError("Removing the final reading left stale measurement metadata.")}
    let fm=FileManager.default
    let files=try fm.contentsOfDirectory(atPath:folder.path)
    guard files.filter({$0.hasPrefix("Review-")}).count==2 else{throw WorkError("Previous reviews must survive each save.")}
    old["receiptDigest"]="foreign"
    let bad=folder.appendingPathComponent("Review-damaged.json")
    try Data("{".utf8).write(to:bad)
    try JSONSerialization.data(withJSONObject:old).write(to:folder.appendingPathComponent("Review-foreign.json"))
    let recovered=try ProofTestSheetReview(folder:folder)
    guard recovered.damaged==["Review-damaged.json","Review-foreign.json"],recovered.latest.appearance=="Needs adjustment",
          recovered.issues["Review-foreign.json"]?.contains("different sheet")==true,recovered.issues["Review-damaged.json"]?.contains("incomplete")==true,
          recovered.latest.impression==firstID else{throw WorkError("Damaged reviews or a clock change obscured the last valid revision.")}
    try recovered.save(record)
    let fresh=try ProofTestSheetReview(folder:folder)
    guard fresh.latest.impression==record.impression,fresh.damaged==recovered.damaged,try Data(contentsOf:bad)==Data("{".utf8)
    else{throw WorkError("Recovery changed the damaged files or failed to select the new print.")}
    try verifyReviewHistory(fresh,first:first)
}

private func verifyReviewHistory(_ review:ProofTestSheetReview,first:URL)throws {
    guard let last=review.latestFile else{throw WorkError("A saved review has no revision file.")}
    let folder=review.folder,copy=folder.appendingPathComponent("Review-copy.json")
    let bytes=try Data(contentsOf:last),initial=try Data(contentsOf:first)
    var item=try JSONSerialization.jsonObject(with:bytes) as! [String:Any]
    let fm=FileManager.default
    try bytes.write(to:copy)
    defer{try? fm.removeItem(at:copy)}
    guard try ProofTestSheetReview(folder:folder).latest.impression==review.latest.impression else{
        throw WorkError("An identical copy changed the selected review.")
    }
    func reject(_ reason:String)throws {
        do {
            _=try ProofTestSheetReview(folder:folder)
            throw WorkError("A conflicting review was silently selected.")
        }catch let error as WorkError where error.localizedDescription.contains(reason){}
    }
    var record=review.latest
    record.note="Parallel review"
    item["record"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(record))
    try JSONSerialization.data(withJSONObject:item).write(to:copy)
    try reject("competing")
    item["sequence"]=10
    try JSONSerialization.data(withJSONObject:item).write(to:copy)
    try reject("competing")
    try fm.removeItem(at:copy)
    var earlier=try JSONSerialization.jsonObject(with:initial) as! [String:Any]
    earlier["date"]=item["date"]
    try JSONSerialization.data(withJSONObject:earlier).write(to:first)
    defer{try? initial.write(to:first)}
    try reject("missing or changed")
    try initial.write(to:first)
    let second=folder.appendingPathComponent("Review-2.json")
    let parent=try JSONSerialization.jsonObject(with:Data(contentsOf:second)) as! [String:Any]
    var tie=try JSONSerialization.jsonObject(with:bytes) as! [String:Any]
    tie["date"]=parent["date"]
    try JSONSerialization.data(withJSONObject:tie).write(to:last)
    defer{try? bytes.write(to:last)}
    guard try ProofTestSheetReview(folder:folder).latest.impression==review.latest.impression else{
        throw WorkError("Equal timestamps obscured the last linked review.")
    }
}

func verifyPrintRouteSelection()throws {
    let ppd="""
    *DefaultColorModel: RGB
    *ColorModel RGB/Color: "<</cupsColorSpace 1>>setpagedevice"
    *ColorModel Standard/sRGB: "<</cupsColorSpace 19>>setpagedevice"
    *ColorModel Gray/Gray: "<</cupsColorSpace 18>>setpagedevice"
    """
    let multiline=ppd.replacingOccurrences(of:"Space 1>>",with:"Space\n  1\n>>")
    let conflicting=ppd.replacingOccurrences(of:"Space 1>>",with:"Space 1 /cupsColorSpace 19>>")
    let overridden=ppd+"\n*Resolution 1440dpi: \"<</HWResolution [1440 1440] /cupsColorSpace 19>>setpagedevice\""
    guard ProofPrinting.acceptsDeviceRGB(ppd:multiline,colorModel:"RGB"),
          !ProofPrinting.acceptsDeviceRGB(ppd:conflicting,colorModel:"RGB"),
          !ProofPrinting.acceptsDeviceRGB(ppd:overridden,colorModel:"RGB"),
          !ProofPrinting.acceptsDeviceRGB(ppd:overridden,colorModel:"RGB",selected:{$0=="Resolution" ? "1440dpi":nil}),
          ProofPrinting.acceptsDeviceRGB(ppd:ppd,colorModel:nil),
          ProofPrinting.acceptsDeviceRGB(ppd:ppd,colorModel:"RGB"),
          !ProofPrinting.acceptsDeviceRGB(ppd:ppd,colorModel:"Standard"),
          !ProofPrinting.acceptsDeviceRGB(ppd:ppd,colorModel:"Gray"),
          !ProofPrinting.acceptsDeviceRGB(ppd:"",colorModel:"RGB") else{throw WorkError("Unsupported print queue color modes must offer the managed handoff.")}
}

func verifyManagedProofExport(_ pair:ProofPair,source:URL,in root:URL)throws {
    guard let data=CGColorSpace(name:CGColorSpace.genericCMYK)?.copyICCData() else{throw WorkError("The CMYK verification profile is unavailable.")}
    let file=root.appendingPathComponent("Managed CMYK.icc"),folder=root.appendingPathComponent("Managed B")
    try (data as Data).write(to:file)
    var copy=pair;copy.b=ProofSide(file:UUID(),digest:try WorkICC(file).digest,intent:.relative)
    let job=ProofHandoff(pair:copy,image:source,profiles:[file],selectedSide:1)
    try job.write(to:folder)
    let names=try FileManager.default.contentsOfDirectory(atPath:folder.path)
    guard Set(names)==Set(["Source","Profile B.icc","Proof.json","Print instructions.txt"]) else{throw WorkError("Managed CMYK handoff contains unexpected files.")}
    let page=try ProofPrintPage(paper:CGSize(width:100,height:100),printable:CGRect(x:0,y:0,width:100,height:100),crop:copy.crop,scale:1,placement:.center)
    do{try page.write(job,to:root.appendingPathComponent("Unexpected CMYK job.pdf"))}
    catch let error as WorkError where error.localizedDescription.contains("RGB printer output profile"){return}
    throw WorkError("CMYK destination must use the managed-original handoff.")
}
