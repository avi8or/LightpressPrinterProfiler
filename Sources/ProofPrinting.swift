import AppKit
import ApplicationServices
import CoreText

enum ProofPrintPlacement:String,CaseIterable {
    case center="Centered",topLeft="Top left",topRight="Top right",bottomLeft="Bottom left",bottomRight="Bottom right"
}

/// Write DeviceRGB streams directly because Quartz PDF drawing can attach a generic ICC profile
struct ProofPrintPage {
    let paper:CGRect,image:CGRect

    init(paper:CGSize,printable:CGRect,crop:ProofCrop,scale:Double,placement:ProofPrintPlacement)throws {
        let sheet=CGRect(origin:.zero,size:paper)
        let area=sheet.intersection(printable)
        guard !area.isEmpty,!area.isNull,crop.width>0,crop.height>0,
              scale.isFinite,scale>0,scale<=1 else{throw WorkError("Choose a printable page size and a scale up to 100%.")}
        let factor=min(area.width/CGFloat(crop.width),area.height/CGFloat(crop.height))*scale
        let size=CGSize(width:min(area.width,CGFloat(crop.width)*factor),height:min(area.height,CGFloat(crop.height)*factor))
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
        // Decode all strips from the same verified snapshot even if the original changes
        let input=url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString+"."+job.image.pathExtension)
        try FileManager.default.copyItem(at:job.image.resolvingSymlinksInPath(),to:input)
        defer{try? FileManager.default.removeItem(at:input)}
        let output=try ProofDevicePDF(job,snapshot:input)
        try output.write(to:url,paper:paper.size,pictures:[.init(crop:job.pair.crop,frame:image)])
    }
}

struct ProofDevicePDF {
    struct Picture {
        let crop:ProofCrop,frame:CGRect
        var checks:[CGRect]=[]
    }
    struct Label {
        let text:String,origin:CGPoint,maxWidth:CGFloat
    }
    private let original:OriginalProofImage,transform:ProofDeviceTransform,profileData:Data
    let profile:WorkICC
    let calibration:PrintCalibration?

    init(_ job:ProofHandoff,snapshot:URL)throws {
        guard let index=job.selectedSide,(0...1).contains(index),job.profiles.count==1 else{throw WorkError("Select one proof to print.")}
        let pair=job.pair,side=index==0 ? pair.a:pair.b
        guard try OpenWork.stream(snapshot).digest==pair.imageDigest else{throw WorkError("The tagged source changed. Reopen the proof before printing.")}
        original=try OriginalProofImage(snapshot)
        profileData=try Data(contentsOf:job.profiles[0])
        profile=try WorkICC(data:profileData,fallbackName:"Printer profile")
        guard original.profileDigest==pair.sourceProfileDigest,pair.crop.fits(original.width,original.height),profile.digest==side.digest else{throw WorkError("The source profile, crop or selected printer profile changed. Reopen the proof.")}
        guard profile.purpose=="Printer output",profile.space=="RGB " else{throw WorkError("Direct printing requires an RGB printer output profile.")}
        calibration=PrintCalibration.effective(side.printCalibration,for:profile)
        if calibration == .unknown {throw WorkError(PrintCalibration.unknown.instruction)}
        transform=try ProofDeviceTransform(source:original.taggedProfile,printer:profile,intent:side.intent,bpc:pair.options(forSide:index).compensation)
    }

    /// Return one RGB16 recipe per checked picture, in picture order, sampled from the converted center pixel
    @discardableResult
    func write(to url:URL,paper:CGSize,pictures:[Picture],labels:[Label]=[])throws->[(printed:[UInt16],logical:[UInt16])] {
        // Corner placement can round a hair past the sheet, and 0.001 pt is far below any printer's resolution
        let sheet=CGRect(origin:.zero,size:paper).insetBy(dx:-0.001,dy:-0.001)
        guard !pictures.isEmpty,pictures.allSatisfy({ picture in
            picture.crop.fits(original.width,original.height) && ([picture.frame]+picture.checks).allSatisfy{!$0.isEmpty && sheet.contains($0)}
        }) else{throw WorkError("Keep every detail and check patch inside the sheet.")}
        let total=pictures.reduce(Double(profileData.count)){ $0 + Double($1.crop.width)*Double($1.crop.height)*6 }
        guard total+Double(pictures.count)*2048<9_999_990_000 else{throw WorkError("Choose a smaller print crop.")}
        try (Data("%PDF-1.7\n%".utf8)+Data([0xd1,0xc2,0xb3,0xa4,0x0a])).write(to:url,options:.withoutOverwriting)
        let stream=try FileHandle(forWritingTo:url);defer{try? stream.close()}
        try stream.seekToEnd()
        func text(_ value:String)throws{try stream.write(contentsOf:Data(value.utf8))}
        func number(_ value:CGFloat)->String{String(format:"%.4f",locale:Locale(identifier:"en_US_POSIX"),Double(value))}
        var offsets=[UInt64]()
        func object(_ contents:String)throws{offsets.append(try stream.offset());try text("\(offsets.count) 0 obj\n"+contents)}
        let images=pictures.count+pictures.filter{!$0.checks.isEmpty}.count
        let contentID=4+images
        try object("<< /Type /Catalog /Pages 2 0 R /OutputIntents [\(contentID+1) 0 R] >>\nendobj\n")
        try object("<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n")
        var resources="",paint="",checks=[(printed:[UInt16],logical:[UInt16])]()
        func name(_ index:Int)->String{index==0 ? "Photo":"Photo\(index)"}
        for (index,picture) in pictures.enumerated(){
            resources+="/\(name(index)) \(index+4) 0 R "
            if !picture.checks.isEmpty {
                resources+="/Check\(index) \(pictures.count+4+checks.count) 0 R "
                checks.append(([],[]))
            }
        }
        try object("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(number(paper.width)) \(number(paper.height))] /Resources << /XObject << \(resources)>> >> /Contents \(contentID) 0 R >>\nendobj\n")
        func startImage(_ width:Int,_ height:Int)throws{
            try object("<< /Type /XObject /Subtype /Image /Width \(width) /Height \(height) /ColorSpace /DeviceRGB /BitsPerComponent 16 /Length \(width*height*6) >>\nstream\n")
        }
        func place(_ image:CGRect,_ resource:String){
            paint+="q \(number(image.width)) 0 0 \(number(image.height)) \(number(image.minX)) \(number(image.minY)) cm /\(resource) Do Q\n"
        }
        func writeSamples(_ values:[UInt16])throws{
            try values.map(\.bigEndian).withUnsafeBytes{try stream.write(contentsOf:Data($0))}
        }
        var checkIndex=0
        for (index,picture) in pictures.enumerated(){
            let crop=picture.crop,center=3*((picture.crop.height/2)*picture.crop.width+picture.crop.width/2)
            try startImage(crop.width,crop.height)
            var offset=0
            try original.readRows(in:crop){row in
                let samples=try transform.recipes(row,calibration:calibration)
                if !picture.checks.isEmpty,offset<=center,center<offset+samples.count {
                    let first=center-offset
                    let printed=Array(samples[first..<first+3])
                    let start=(first/3)*transform.channels
                    let logical=calibration?.curve==nil ? printed:try transform.recipes(Array(row[start..<start+transform.channels]))
                    checks[checkIndex]=(printed,logical)
                }
                offset+=samples.count
                try writeSamples(samples)
            }
            if !picture.checks.isEmpty {checkIndex+=1}
            try text("\nendstream\nendobj\n")
            place(picture.frame,name(index))
        }
        checkIndex=0
        for (index,picture) in pictures.enumerated() where !picture.checks.isEmpty {
            let recipe=checks[checkIndex].printed;checkIndex+=1
            guard recipe.count==3 else{throw WorkError("The detail’s printer RGB check could not be read.")}
            try startImage(1,1);try writeSamples(recipe);try text("\nendstream\nendobj\n")
            for rect in picture.checks {
                place(rect,"Check\(index)")
                paint+="q 0 G 0.5 w\n"
                for sx:CGFloat in [-1,1] {for sy:CGFloat in [-1,1] {
                    let x=(sx<0 ? rect.minX:rect.maxX)+sx*1.5,y=(sy<0 ? rect.minY:rect.maxY)+sy*1.5
                    paint+="\(number(x-sx*4)) \(number(y)) m \(number(x)) \(number(y)) l \(number(x)) \(number(y-sy*4)) l S\n"
                }}
                paint+="Q\n"
            }
        }
        for label in labels {paint+=label.outlines()}
        try object("<< /Length \(paint.utf8.count) >>\nstream\n"+paint+"endstream\nendobj\n")
        try object("<< /Type /OutputIntent /S /GTS_PDFX /OutputConditionIdentifier (\(profile.digest)) /DestOutputProfile \(contentID+2) 0 R >>\nendobj\n")
        try object("<< /N 3 /Length \(profileData.count) >>\nstream\n")
        try stream.write(contentsOf:profileData);try text("\nendstream\nendobj\n")
        let start=try stream.offset()
        try text("xref\n0 \(offsets.count+1)\n0000000000 65535 f \n")
        for offset in offsets{try text(String(format:"%010llu 00000 n \n",offset))}
        try text("trailer\n<< /Size \(offsets.count+1) /Root 1 0 R >>\nstartxref\n\(start)\n%%EOF\n")
        return checks
    }
}

private extension ProofDevicePDF.Label {
    // Outlining after Core Text selects fallback fonts keeps the DeviceRGB streams untouched
    func outlines()->String {
        let font=CTFontCreateWithName("Helvetica" as CFString,8,nil)
        func line(_ string:String)->CTLine {
            let text=NSAttributedString(string:string,attributes:[NSAttributedString.Key(kCTFontAttributeName as String):font])
            return CTLineCreateWithAttributedString(text)
        }
        let full=line(text)
        guard let row=CTLineCreateTruncatedLine(full,maxWidth,.end,line("…")) else{return ""}
        let hex=text.utf16.map{String(format:"%04x",$0)}.joined()
        var commands="/Span << /ActualText <feff\(hex)> >> BDC\nq 0 g 0.001 0 0 0.001 0 0 cm\n"
        func point(_ p:CGPoint)->String {"\(Int((p.x*1000).rounded())) \(Int((p.y*1000).rounded()))"}
        for run in CTLineGetGlyphRuns(row) as! [CTRun] {
            let face=(CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
            let count=CTRunGetGlyphCount(run),all=CFRange(location:0,length:0)
            var glyphs=[CGGlyph](repeating:0,count:count),positions=[CGPoint](repeating:.zero,count:count)
            CTRunGetGlyphs(run,all,&glyphs);CTRunGetPositions(run,all,&positions)
            for i in glyphs.indices {
                var offset=CGAffineTransform(translationX:origin.x+positions[i].x,y:origin.y+positions[i].y)
                guard let path=CTFontCreatePathForGlyph(face,glyphs[i],&offset) else{continue}
                var last=CGPoint.zero
                path.applyWithBlock{element in
                    let points=element.pointee.points
                    switch element.pointee.type {
                    case .moveToPoint: last=points[0];commands+=point(last)+" m\n"
                    case .addLineToPoint: last=points[0];commands+=point(last)+" l\n"
                    case .addQuadCurveToPoint:
                        func control(_ end:CGPoint)->CGPoint {.init(x:(end.x+2*points[0].x)/3,y:(end.y+2*points[0].y)/3)}
                        commands+=[control(last),control(points[1]),points[1]].map(point).joined(separator:" ")+" c\n"
                        last=points[1]
                    case .addCurveToPoint:
                        commands+=[points[0],points[1],points[2]].map(point).joined(separator:" ")+" c\n"
                        last=points[2]
                    case .closeSubpath:commands+="h\n"
                    @unknown default:break
                    }
                }
                commands+="f\n"
            }
        }
        return commands+"Q\nEMC\n"
    }
}

private final class PrintScaleSlider:NSSlider {
    private func step(_ delta:Double)->Bool {
        let value=doubleValue.rounded()+delta
        guard isEnabled,value>=minValue,value<=maxValue,let action else{return false}
        doubleValue=value
        return sendAction(action,to:target)
    }
    override func keyDown(with event:NSEvent) {
        switch event.keyCode {
        case 123,125:_=step(-1)
        case 124,126:_=step(1)
        default:super.keyDown(with:event)
        }
    }
    override func accessibilityPerformIncrement()->Bool {step(1)}
    override func accessibilityPerformDecrement()->Bool {step(-1)}
}

private final class ProofPrintControls:NSViewController,NSPrintPanelAccessorizing {
    let summary:String,crop:ProofCrop
    let scale=PrintScaleSlider(value:100,minValue:1,maxValue:100,target:nil,action:nil),placement=NSPopUpButton()
    let dimensions=NSTextField(wrappingLabelWithString:""),percentage=NSTextField(labelWithString:"100%")
    private var observations=[NSKeyValueObservation]()
    init(_ title:String,summary:String,crop:ProofCrop){
        self.summary=summary;self.crop=crop;super.init(nibName:nil,bundle:nil);self.title=title
        scale.target=self;scale.action=#selector(refreshSize);scale.isContinuous=true
        scale.widthAnchor.constraint(equalToConstant:156).isActive=true
        percentage.alignment = .right;percentage.widthAnchor.constraint(equalToConstant:46).isActive=true
        percentage.setAccessibilityElement(false)
        dimensions.setAccessibilityLabel("Image size on page")
        dimensions.preferredMaxLayoutWidth=210
        for field in [percentage,dimensions] {field.font = .monospacedDigitSystemFont(ofSize:NSFont.systemFontSize,weight:.regular)}
        placement.addItems(withTitles:ProofPrintPlacement.allCases.map(\.rawValue))
        scale.setAccessibilityLabel("Size within printable area");placement.setAccessibilityLabel("Placement")
        let details=summary.hasPrefix(title+"\n") ? String(summary.dropFirst(title.count+1)):summary
        let heading=NSTextField(wrappingLabelWithString:details)
        heading.toolTip=summary;heading.font = .preferredFont(forTextStyle:.callout)
        heading.textColor = .secondaryLabelColor;heading.preferredMaxLayoutWidth=410
        let grid=NSGridView(views:[[label("Size within printable area"),workStack([scale,percentage])],[label("Image size on page"),dimensions],[label("Placement"),placement]])
        grid.rowSpacing=8;grid.columnSpacing=12;grid.rowAlignment = .firstBaseline
        let separator=NSBox();separator.boxType = .separator
        let group=workStack([heading,separator,grid],vertical:true)
        for row in [heading,separator,grid] as [NSView] {row.widthAnchor.constraint(equalTo:group.widthAnchor).isActive=true}
        group.frame=CGRect(x:0,y:0,width:420,height:group.fittingSize.height)
        view=group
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
        scale.doubleValue=scale.doubleValue.rounded()
        percentage.stringValue="\(scale.integerValue)%"
        scale.setAccessibilityValueDescription(percentage.stringValue)
        guard let info=representedObject as? NSPrintInfo,
              let page=try? ProofPrintPage(paper:info.paperSize,printable:info.imageablePageBounds,crop:crop,scale:fraction,placement:position) else{dimensions.stringValue="Choose a printer and paper size";return}
        dimensions.stringValue=String(format:"%.2f × %.2f in\n%.1f × %.1f mm",page.image.width/72,page.image.height/72,page.image.width*25.4/72,page.image.height*25.4/72)
    }
    func localizedSummaryItems()->[[NSPrintPanel.AccessorySummaryKey:String]]{
        [[.itemName:"Print proof",.itemDescription:summary],[.itemName:"Size and placement",.itemDescription:dimensions.stringValue+" · "+percentage.stringValue+" · "+(placement.titleOfSelectedItem ?? "")]]
    }
}

enum ProofPrinting {
    // PMPrintSettings can mark several option groups after ColorModel, so only a unique declared RGB choice is usable
    static func acceptsDeviceRGB(ppd:String,colorModel:String?,selected:(String)->String?={_ in nil})->Bool {
        var entries=[String]()
        for line in ppd.split(whereSeparator:\.isNewline) {
            let text=line.trimmingCharacters(in:.whitespaces)
            if text.hasPrefix("*") {entries.append(text)}
            else if !entries.isEmpty {entries[entries.count-1]+=" "+text}
        }
        let defaults=entries.filter{$0.hasPrefix("*DefaultColorModel:")}.map{$0.dropFirst("*DefaultColorModel:".count).trimmingCharacters(in:.whitespaces)}
        guard let model=colorModel ?? (defaults.count==1 ? defaults[0]:nil),!model.isEmpty else{return false}
        // CUPS space 1 carries device RGB, while space 19 declares sRGB and may trigger another conversion
        if let explicit=selected("cupsColorSpace"),explicit != "1" {return false}
        var confirmed=false
        for entry in entries where !entry.hasPrefix("*%") && entry.contains("cupsColorSpace") {
            guard let colon=entry.firstIndex(of:":") else{return false}
            let heading=entry[..<colon].split(separator:"/",maxSplits:1)[0].split(whereSeparator:\.isWhitespace)
            guard heading.count==2 else{return false}
            let option=String(heading[0].dropFirst()),choice=String(heading[1])
            if let marked=option=="ColorModel" ? model:selected(option),choice != marked {continue}
            let body=entry[entry.index(after:colon)...].trimmingCharacters(in:.whitespaces)
            guard body.components(separatedBy:"cupsColorSpace").count==2,
                  body.range(of:#"^"\s*<<\s*(?:/[a-zA-Z0-9]+\s+(?:\d+|true|false|\[[\d\s]+\])\s*)*>>\s*setpagedevice\s*"$"#,options:.regularExpression) != nil,
                  body.range(of:#"/cupsColorSpace\s+1(?=[\s/>])"#,options:.regularExpression) != nil else{return false}
            if option=="ColorModel" {
                guard !confirmed else{return false}
                confirmed=true
            }
        }
        return confirmed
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
              acceptsDeviceRGB(ppd:String(decoding:ppd.takeRetainedValue() as Data,as:UTF8.self),colorModel:value("ColorModel"),selected:value)
        else{throw WorkError("Lightpress can’t confirm that this printer and preset accept printer RGB values without another color conversion. Choose a different preset or export the proof for your print app.")}
        return printer
    }
    static func submission(_ pair:ProofPair,side:Int,printer:String,status:OSStatus)throws->ProofPair.PrintUse {
        if status == OSStatus(userCanceledErr) {throw FileOperationCancelled()}
        guard status==noErr else{throw WorkError("The print service returned error \(status) for Proof \(side==0 ? "A":"B") on “\(printer)”. Check the print queue before trying again to avoid a duplicate print.")}
        return pair.convertedPrint(.direct,side:side,destination:printer)
    }
    static func show(_ job:ProofHandoff,in host:NSWindow,submitted:@escaping(String,[Int:ProofPair.PrintUse])->Void,export:@escaping()->Void)throws{
        guard let side=job.selectedSide,job.profiles.count==1 else{throw WorkError("Select the proof to print.")}
        let profile=try WorkICC(job.profiles[0]),selected=side==0 ? job.pair.a:job.pair.b
        guard profile.digest==selected.digest else{throw WorkError("The printer profile changed. Reopen the proof.")}
        func offerExport(_ reason:String){
            let alert=NSAlert();alert.messageText="Export this proof for printing?";alert.informativeText=reason
            alert.addButton(withTitle:"Export Print Package…");alert.addButton(withTitle:"Cancel")
            alert.beginSheetModal(for:host){if $0 == .alertFirstButtonReturn {export()}}
        }
        guard profile.purpose=="Printer output" else{throw WorkError("Select a printer output profile to print this proof. The selected profile is "+profile.purpose+".")}
        let calibration=PrintCalibration.effective(selected.printCalibration,for:profile)
        if calibration == .unknown {offerExport(PrintCalibration.unknown.instruction);return}
        guard profile.space=="RGB " else{
            offerExport("Direct printing requires an RGB printer profile. Export the original artwork, crop and profile to print with another app.");return
        }
        let label=side==0 ? "A":"B",opts=job.pair.options(forSide:side),preset=side==0 ? job.pair.printPreset:(job.pair.printPresetForB ?? job.pair.printPreset)
        var summary="Proof \(label) · \(profile.name)\n\(selected.intent.rawValue) · Black point compensation \(opts.compensation ? "on":"off")\n"+(preset.isEmpty ? "Select the printer, media and quality used for this profile.":"Printer and media preset · "+preset)
        if let calibration {summary+="\n"+calibration.instruction}
        let panel=NSPrintPanel(),info=NSPrintInfo.shared.copy() as! NSPrintInfo
        let controls=ProofPrintControls("Proof "+label+" · "+profile.name,summary:summary,crop:job.pair.crop)
        info.scalingFactor=1
        guard PMPrintSettingsSetValue(PMPrintSettings(info.pmPrintSettings()),kPMColorMatchingModeStr as CFString,kPMApplicationColorMatchingStr as CFString,false)==noErr else{
            offerExport("The print service couldn’t let Lightpress manage color. Export the proof to print with another app.");return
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
                let prepared=PMPrintSettingsSetJobName(settings,name as CFString)
                guard prepared==noErr else{throw WorkError("The print service couldn’t name the job for “\(selectedInfo.printer.name)” (error \(prepared)). Choose the printer again or export the proof.")}
                withFileOperation(in:host,title:"Preparing "+name+"…",work:{
                    let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
                    let pdf=directory.appendingPathComponent("Print proof.pdf")
                    do{try page.write(job,to:pdf);return pdf}catch{try? FileManager.default.removeItem(at:directory);throw error}
                }){result in
                    do{
                        let pdf=try result.get();defer{try? FileManager.default.removeItem(at:pdf.deletingLastPathComponent())}
                        let status=withExtendedLifetime(selectedInfo){PMPrinterPrintWithFile(printer,settings,format,"application/pdf" as CFString,pdf as CFURL)}
                        let receipt=try submission(job.pair,side:side,printer:selectedInfo.printer.name,status:status)
                        let message="Proof "+label+" submitted to "+selectedInfo.printer.name+" · "+profile.name
                        submitted(message,[side:receipt])
                        NSAccessibility.post(element:host,notification:.announcementRequested,userInfo:[.announcement:message,.priority:NSAccessibilityPriorityLevel.medium.rawValue])
                    }catch is FileOperationCancelled {}catch{offerExport(failureDetail(error))}
                }
            }catch{offerExport(failureDetail(error))}
        }
    }
}
