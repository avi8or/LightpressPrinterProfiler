import AppKit
import ApplicationServices

enum ProofPrintPlacement:String,CaseIterable {
    case center="Centered",topLeft="Top left",topRight="Top right",bottomLeft="Bottom left",bottomRight="Bottom right"
}

/// A print spool page contains the device samples themselves. Drawing a device-RGB CGImage
/// into a Quartz PDF context can attach a generic ICC profile and trigger another conversion.
struct ProofPrintPage {
    let paper:CGRect,image:CGRect

    init(paper:CGSize,printable:CGRect,crop:ProofCrop,scale:Double,placement:ProofPrintPlacement)throws {
        let sheet=CGRect(origin:.zero,size:paper)
        let area=sheet.intersection(printable)
        guard !area.isEmpty,!area.isNull,crop.width>0,crop.height>0,
              scale.isFinite,scale>0,scale<=1 else{throw WorkError("Choose a printable page size and a scale up to 100%.")}
        let factor=min(area.width/CGFloat(crop.width),area.height/CGFloat(crop.height))*scale
        let size=CGSize(width:CGFloat(crop.width)*factor,height:CGFloat(crop.height)*factor)
        let origin:CGPoint
        switch placement {
        case .center:origin=CGPoint(x:area.midX-size.width/2,y:area.midY-size.height/2)
        case .topLeft:origin=CGPoint(x:area.minX,y:area.maxY-size.height)
        case .topRight:origin=CGPoint(x:area.maxX-size.width,y:area.maxY-size.height)
        case .bottomLeft:origin=area.origin
        case .bottomRight:origin=CGPoint(x:area.maxX-size.width,y:area.minY)
        }
        self.paper=sheet;image=CGRect(origin:origin,size:size)
    }

    func write(_ job:ProofHandoff,to url:URL)throws {
        guard let index=job.selectedSide,(0...1).contains(index),job.profiles.count==1 else{throw WorkError("Select one proof to print.")}
        let pair=job.pair,side=index==0 ? pair.a:pair.b,crop=pair.crop
        // An external original can change while the native sheet is open. A checked copy binds
        // the entire (possibly lazy, strip-by-strip) decode to the image that was proofed.
        let input=url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString+"."+job.image.pathExtension)
        try FileManager.default.copyItem(at:job.image,to:input)
        defer{try? FileManager.default.removeItem(at:input)}
        guard try OpenWork.stream(input).digest==pair.imageDigest else{throw WorkError("The tagged source changed. Reopen the proof before printing.")}
        let original=try OriginalProofImage(input)
        let profileData=try Data(contentsOf:job.profiles[0]),profile=try WorkICC(data:profileData,fallbackName:"Printer profile")
        guard original.profileDigest==pair.sourceProfileDigest,crop.fits(original.width,original.height),profile.digest==side.digest else{throw WorkError("The source profile, crop or selected printer profile changed. Reopen the proof.")}
        guard profile.purpose=="Printer output",profile.space=="RGB " else{throw WorkError("Direct printing requires an RGB printer output profile.")}
        let transform=try ProofDeviceTransform(source:original.taggedProfile,printer:profile,intent:side.intent,bpc:pair.options(forSide:index).compensation)
        let length=UInt64(crop.width)*UInt64(crop.height)*6
        guard length+UInt64(profileData.count)<9_999_990_000 else{throw WorkError("Choose a smaller print crop.")}
        try (Data("%PDF-1.7\n%".utf8)+Data([0xd1,0xc2,0xb3,0xa4,0x0a])).write(to:url,options:.withoutOverwriting)
        let stream=try FileHandle(forWritingTo:url);defer{try? stream.close()}
        try stream.seekToEnd()
        func text(_ value:String)throws{try stream.write(contentsOf:Data(value.utf8))}
        func number(_ value:CGFloat)->String{String(format:"%.4f",locale:Locale(identifier:"en_US_POSIX"),Double(value))}
        var offsets=[UInt64]()
        func object(_ contents:String)throws{offsets.append(try stream.offset());try text("\(offsets.count) 0 obj\n"+contents)}
        try object("<< /Type /Catalog /Pages 2 0 R /OutputIntents [6 0 R] >>\nendobj\n")
        try object("<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n")
        try object("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(number(paper.width)) \(number(paper.height))] /Resources << /XObject << /Photo 4 0 R >> >> /Contents 5 0 R >>\nendobj\n")
        try object("<< /Type /XObject /Subtype /Image /Width \(crop.width) /Height \(crop.height) /ColorSpace /DeviceRGB /BitsPerComponent 16 /Length \(length) >>\nstream\n")
        try original.readRows(in:crop){row in
            let bigEndian=try transform.recipes(row).map(\.bigEndian)
            try bigEndian.withUnsafeBytes{try stream.write(contentsOf:Data($0))}
        }
        try text("\nendstream\nendobj\n")
        let paint="q \(number(image.width)) 0 0 \(number(image.height)) \(number(image.minX)) \(number(image.minY)) cm /Photo Do Q\n"
        try object("<< /Length \(paint.utf8.count) >>\nstream\n"+paint+"endstream\nendobj\n")
        try object("<< /Type /OutputIntent /S /GTS_PDFX /OutputConditionIdentifier (\(profile.digest)) /DestOutputProfile 7 0 R >>\nendobj\n")
        try object("<< /N 3 /Length \(profileData.count) >>\nstream\n")
        try stream.write(contentsOf:profileData);try text("\nendstream\nendobj\n")
        let start=try stream.offset()
        try text("xref\n0 \(offsets.count+1)\n0000000000 65535 f \n")
        for offset in offsets{try text(String(format:"%010llu 00000 n \n",offset))}
        try text("trailer\n<< /Size \(offsets.count+1) /Root 1 0 R >>\nstartxref\n\(start)\n%%EOF\n")
    }
}

private final class ProofPrintControls:NSViewController,NSPrintPanelAccessorizing {
    let summary:String,crop:ProofCrop
    let scale=NSSlider(value:100,minValue:1,maxValue:100,target:nil,action:nil),placement=NSPopUpButton()
    let dimensions=NSTextField(labelWithString:"")
    private var observations=[NSKeyValueObservation]()
    init(_ title:String,summary:String,crop:ProofCrop){
        self.summary=summary;self.crop=crop;super.init(nibName:nil,bundle:nil);self.title=title
        scale.target=self;scale.action=#selector(refreshSize);scale.isContinuous=true
        scale.widthAnchor.constraint(equalToConstant:170).isActive=true
        placement.addItems(withTitles:ProofPrintPlacement.allCases.map(\.rawValue))
        scale.setAccessibilityLabel("Size within printable area");placement.setAccessibilityLabel("Placement")
        let heading=NSTextField(wrappingLabelWithString:summary)
        let grid=NSGridView(views:[[NSTextField(labelWithString:"Size within printable area"),scale],[NSTextField(labelWithString:"Image size on page"),dimensions],[NSTextField(labelWithString:"Placement"),placement]])
        let group=NSStackView(views:[heading,grid]);group.orientation = .vertical;group.alignment = .leading;group.spacing=10
        group.frame=CGRect(x:0,y:0,width:420,height:160);heading.preferredMaxLayoutWidth=410;view=group
    }
    required init?(coder:NSCoder){fatalError("init(coder:) has not been implemented")}
    var fraction:Double{scale.doubleValue.rounded()/100}
    var position:ProofPrintPlacement{ProofPrintPlacement.allCases[placement.indexOfSelectedItem]}
    override var representedObject:Any?{didSet{
        observations=[]
        guard let info=representedObject as? NSPrintInfo else{return}
        observations=[info.observe(\.paperSize){[weak self] _,_ in self?.refreshSize()},
                      info.observe(\.orientation){[weak self] _,_ in self?.refreshSize()},
                      info.observe(\.printer){[weak self] _,_ in self?.refreshSize()}]
        refreshSize()
    }}
    @objc private func refreshSize(){
        guard let info=representedObject as? NSPrintInfo,
              let page=try? ProofPrintPage(paper:info.paperSize,printable:info.imageablePageBounds,crop:crop,scale:fraction,placement:position) else{dimensions.stringValue="Choose a printer and paper size";return}
        dimensions.stringValue=String(format:"%.1f × %.1f mm · %.0f%%",page.image.width*25.4/72,page.image.height*25.4/72,fraction*100)
    }
    func localizedSummaryItems()->[[NSPrintPanel.AccessorySummaryKey:String]]{
        [[.itemName:"Print proof",.itemDescription:summary],[.itemName:"Size and placement",.itemDescription:dimensions.stringValue+" · "+(placement.titleOfSelectedItem ?? "")]]
    }
}

enum ProofPrinting {
    /// CUPS space 1 is device RGB. Other RGB modes such as sRGB (19) introduce another color space.
    static func acceptsDeviceRGB(ppd:String,colorModel:String?)->Bool {
        let lines=ppd.components(separatedBy:.newlines)
        let fallback=lines.first{$0.hasPrefix("*DefaultColorModel:")}?.dropFirst("*DefaultColorModel:".count).trimmingCharacters(in:.whitespaces)
        guard let choice=colorModel ?? fallback,!choice.isEmpty else{return false}
        let prefix="*ColorModel "+choice
        guard let entry=lines.first(where:{$0.hasPrefix(prefix+":") || $0.hasPrefix(prefix+"/")}) else{return false}
        return entry.range(of:#"/cupsColorSpace\s+1(?=[\s/>])"#,options:.regularExpression) != nil
    }

    private static func selectedPrinter(_ info:NSPrintInfo)throws->PMPrinter {
        let session=PMPrintSession(info.pmPrintSession()),settings=PMPrintSettings(info.pmPrintSettings())
        var printer:PMPrinter?,destination=PMDestinationType(0)
        guard PMSessionGetDestinationType(session,settings,&destination)==noErr,destination==kPMDestinationPrinter,
              PMSessionGetCurrentPrinter(session,&printer)==noErr,let printer else{throw WorkError("Choose a physical printer for this device-RGB proof.")}
        var description:Unmanaged<CFURL>?,ppd:Unmanaged<CFData>?,mimeTypes:Unmanaged<CFArray>?
        func value(_ key:String)->String?{
            var result:Unmanaged<CFTypeRef>?
            guard PMPrintSettingsGetValue(settings,key as CFString,&result)==noErr else{return nil}
            return result?.takeUnretainedValue() as? String
        }
        guard value(kPMColorMatchingModeStr)==kPMApplicationColorMatchingStr,
              !["monochrome","bi-level","process-monochrome"].contains(value("print-color-mode") ?? ""),
              PMPrinterGetMimeTypes(printer,settings,&mimeTypes)==noErr,
              (mimeTypes?.takeUnretainedValue() as? [String])?.contains("application/pdf")==true,
              PMPrinterCopyDescriptionURL(printer,"PMPPDDescriptionType" as CFString,&description)==noErr,let description,
              PMCopyPPDData(description.takeRetainedValue(),&ppd)==noErr,let ppd,
              acceptsDeviceRGB(ppd:String(decoding:ppd.takeRetainedValue() as Data,as:UTF8.self),colorModel:value("ColorModel"))
        else{throw WorkError("This printer or preset does not report an application-managed device-RGB print path. Export the tagged artwork and profile for your print application.")}
        return printer
    }
    static func show(_ job:ProofHandoff,in host:NSWindow,submitted:@escaping(String)->Void,export:@escaping()->Void)throws{
        guard let side=job.selectedSide,job.profiles.count==1 else{throw WorkError("Select the proof to print.")}
        let profile=try WorkICC(job.profiles[0]),selected=side==0 ? job.pair.a:job.pair.b
        guard profile.digest==selected.digest else{throw WorkError("The printer profile changed. Reopen the proof.")}
        func offerExport(_ reason:String){
            let alert=NSAlert();alert.messageText="Export this proof for printing?";alert.informativeText=reason
            alert.addButton(withTitle:"Export Print Package…");alert.addButton(withTitle:"Cancel")
            alert.beginSheetModal(for:host){if $0 == .alertFirstButtonReturn {export()}}
        }
        guard profile.purpose=="Printer output" else{throw WorkError("Select a printer output profile to print this proof. The selected profile is "+profile.purpose+".")}
        guard profile.space=="RGB " else{
            offerExport("For this profile, use the tagged original, its crop and the selected conversion settings in your print application.");return
        }
        let label=side==0 ? "A":"B",opts=job.pair.options(forSide:side),preset=side==0 ? job.pair.printPreset:(job.pair.printPresetForB ?? job.pair.printPreset)
        let summary="Proof \(label) · \(profile.name)\n\(selected.intent.rawValue) · Black point compensation \(opts.compensation ? "on":"off")\n"+(preset.isEmpty ? "Select the printer, media and quality used for this profile.":"Media preset for this proof · "+preset)
        let panel=NSPrintPanel(),info=NSPrintInfo.shared.copy() as! NSPrintInfo
        let controls=ProofPrintControls("Proof "+label+" · "+profile.name,summary:summary,crop:job.pair.crop)
        info.scalingFactor=1
        guard PMPrintSettingsSetValue(PMPrintSettings(info.pmPrintSettings()),kPMColorMatchingModeStr as CFString,kPMApplicationColorMatchingStr as CFString,false)==noErr else{
            offerExport("The print service could not set up application-managed color for this proof.");return
        }
        info.updateFromPMPrintSettings()
        panel.jobStyleHint = .photo;panel.options.remove([.showsPageRange,.showsScaling]);panel.options.insert([.showsCopies,.showsPaperSize,.showsOrientation])
        panel.setDefaultButtonTitle("Print Proof "+label)
        panel.addAccessoryController(controls)
        panel.beginSheet(using:info,on:host){result in
            guard result == .printed else{return}
            let selectedInfo=panel.printInfo
            do{
                let printer=try selectedPrinter(selectedInfo)
                let page=try ProofPrintPage(paper:selectedInfo.paperSize,printable:selectedInfo.imageablePageBounds,crop:job.pair.crop,scale:controls.fraction,placement:controls.position)
                let name="Proof "+label+" · "+profile.name+" · "+selected.intent.rawValue+" · BPC "+(opts.compensation ? "on":"off")
                let settings=PMPrintSettings(selectedInfo.pmPrintSettings()),format=PMPageFormat(selectedInfo.pmPageFormat())
                guard PMPrintSettingsSetJobName(settings,name as CFString)==noErr else{throw WorkError("The print service could not prepare this job.")}
                withFileOperation(in:host,title:"Preparing "+name+"…",work:{
                    let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
                    let pdf=directory.appendingPathComponent("Print proof.pdf")
                    do{try page.write(job,to:pdf);return pdf}catch{try? FileManager.default.removeItem(at:directory);throw error}
                }){result in
                    do{
                        let pdf=try result.get();defer{try? FileManager.default.removeItem(at:pdf.deletingLastPathComponent())}
                        let status=withExtendedLifetime(selectedInfo){PMPrinterPrintWithFile(printer,settings,format,"application/pdf" as CFString,pdf as CFURL)}
                        guard status==noErr else{throw WorkError("The print service returned error \(status) while submitting the proof.")}
                        let message="Proof "+label+" submitted to "+selectedInfo.printer.name+" · "+profile.name
                        submitted(message)
                        NSAccessibility.post(element:host,notification:.announcementRequested,userInfo:[.announcement:message,.priority:NSAccessibilityPriorityLevel.medium.rawValue])
                    }catch{offerExport(error.localizedDescription)}
                }
            }catch{offerExport(error.localizedDescription)}
        }
    }
}
