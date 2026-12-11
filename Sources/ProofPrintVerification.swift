import AppKit

/// Checks the actual PDF image and ICC streams without submitting a job to a print queue.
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
}

func verifyPrintRouteSelection()throws {
    let ppd="""
    *DefaultColorModel: RGB
    *ColorModel RGB/Color: "<</cupsColorSpace 1>>setpagedevice"
    *ColorModel Standard/sRGB: "<</cupsColorSpace 19>>setpagedevice"
    *ColorModel Gray/Gray: "<</cupsColorSpace 18>>setpagedevice"
    """
    guard ProofPrinting.acceptsDeviceRGB(ppd:ppd,colorModel:nil),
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
