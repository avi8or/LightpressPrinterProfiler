import AppKit

/// Use PDF points from the lower left for placement and upright pixels from the upper left for source crops
struct ProofTestSheet {
    struct Condition:Codable {
        var printer="",stock="",preset="",quality="",calibration=""
        var profileMode:String?,profileBacking:String?,profileD50Confirmed:Bool?
        var complete:Bool {
            [printer,stock,preset,quality,calibration].allSatisfy{!$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty}
        }
    }
    struct ProfileMeasurement:Codable,Equatable {
        let mode:String?,basis:String?,standard:Bool?
        init?(mode:String?,basis:ProfileBasis?,prior:Self?=nil) {
            guard mode != nil || basis != nil || prior != nil else{return nil}
            self.mode=mode ?? prior?.mode
            self.basis=basis?.label ?? prior?.basis
            standard=basis.map{$0 == .standard} ?? prior?.standard
        }
    }
    struct Placement:Codable {
        let number:Int,name:String,crop:ProofCrop,frame:CGRect,checks:[CGRect]
    }
    struct Check:Codable {
        let detail:Int,sourcePixel:ProofPoint,rgb16:[UInt16],predictedAbsoluteD50:Lab
        var beforeCalibrationRGB16:[UInt16]?
    }
    struct Page:Codable {
        let file:String,digest:String,details:[Placement],checks:[Check]
    }
    struct Receipt:Codable {
        let chartID:UUID,condition:Condition,side:String,profile:String,profileName:String,profileDigest:String
        let source:String,sourceDigest:String,sourceProfileDigest:String,sourceCrop:ProofCrop
        let intent:ProofIntent,bpc:Bool,cmm:String,encoding:String
        let paperPoints:CGSize,marginPoints:Double,finalWidthInches:Double,pages:[Page]
        let submitted:Bool,printed:Bool,measured:Bool,reviewed:Bool
        var printCalibration:PrintCalibration?
        var profileMeasurement:ProfileMeasurement?
    }

    let job:ProofHandoff,side:String,profile:ProofSide,bpc:Bool
    let paper:CGSize,margin:Double,width:Double,pages:[[Placement]]
    var height:Double {width*Double(job.pair.crop.height)/Double(job.pair.crop.width)}
    var resolution:Double {Double(job.pair.crop.width)/width}

    init(job:ProofHandoff,details:[(name:String,crop:ProofCrop)],widthInches:Double,paperPoints:CGSize,marginInches:Double)throws {
        guard let index=job.selectedSide,(0...1).contains(index),job.profiles.count==1 else{throw WorkError("Choose a single proof side for this test sheet.")}
        guard !details.isEmpty else{throw WorkError("Choose at least one pinned detail.")}
        let area=job.pair.crop
        guard area.fits(Int.max,Int.max),widthInches.isFinite,(0.1...1000).contains(widthInches) else{throw WorkError("Enter a final artwork width from 0.1 to 1,000 inches.")}
        guard marginInches.isFinite,marginInches>=0.125,marginInches<=2,
              paperPoints.width.isFinite,paperPoints.height.isFinite else{throw WorkError("Use a margin from 0.125 to 2 inches.")}
        self.job=job;side=index==0 ? "A":"B";profile=index==0 ? job.pair.a:job.pair.b;bpc=job.pair.options(forSide:index).compensation
        paper=paperPoints;margin=marginInches*72;width=widthInches
        let bounds=CGRect(origin:.zero,size:paper).insetBy(dx:margin,dy:margin)
        guard paper.width-2*margin>=252,paper.height-2*margin>=100 else{throw WorkError("Use smaller margins or choose a larger sheet.")}
        let scale=widthInches*72/Double(area.width),chip=72*10/25.4,gutter=12.0
        let top=bounds.maxY-32
        var result=[[Placement]](),page=[Placement]()
        var x=bounds.minX,y=top,rowHeight=0.0
        for (i,detail) in details.enumerated(){
            let crop=detail.crop
            guard crop.x>=area.x,crop.y>=area.y,crop.fits(area.x+area.width,area.y+area.height) else{
                throw WorkError("“"+detail.name+"” extends beyond this proof. Deselect it or restore the original crop.")
            }
            let w=Double(crop.width)*scale,h=Double(crop.height)*scale
            let slotWidth=max(144,w),slotHeight=h+6+chip+14
            guard slotWidth<=bounds.width,slotHeight<=top-bounds.minY else{
                throw WorkError("“"+detail.name+"” won’t fit at final size. Choose a larger sheet, rotate it or deselect the detail.")
            }
            if x+slotWidth>bounds.maxX {x=bounds.minX;y-=rowHeight+gutter;rowHeight=0}
            if y-slotHeight<bounds.minY {
                result.append(page);page=[];x=bounds.minX;y=top;rowHeight=0
            }
            let frame=CGRect(x:x,y:y-h,width:w,height:h)
            let patches=[0.0,chip+6].map{CGRect(x:x+3+$0,y:y-slotHeight+14,width:chip,height:chip)}
            page.append(Placement(number:i+1,name:detail.name,crop:crop,frame:frame,checks:patches))
            rowHeight=max(rowHeight,slotHeight);x+=slotWidth+gutter
        }
        result.append(page);pages=result
    }

    func write(to destination:URL,condition:Condition)throws {
        guard condition.complete else{throw WorkError("Record the printer, stock, driver preset, quality and calibration for this sheet.")}
        let fm=FileManager.default,parent=destination.deletingLastPathComponent(),cloud=TargetDestination.isCloud(parent)
        guard !fm.fileExists(atPath:destination.path) else{throw WorkError("Choose a new folder to keep earlier drafts intact.")}
        let id=UUID(),stage=try BundlePublication.stagingParent(for:parent).appendingPathComponent((cloud ? "Sheet draft-":".sheet-")+id.uuidString)
        try fm.createDirectory(at:stage,withIntermediateDirectories:false)
        var retained=false
        defer{if !retained {try? fm.removeItem(at:stage)}}
        let source=stage.appendingPathComponent("Source")
        try fm.createDirectory(at:source,withIntermediateDirectories:false)
        let snapshot=source.appendingPathComponent(job.image.lastPathComponent)
        try fm.copyItem(at:job.image.resolvingSymlinksInPath(),to:snapshot)
        let printer=stage.appendingPathComponent("Profile "+side+".icc")
        try fm.copyItem(at:job.profiles[0].resolvingSymlinksInPath(),to:printer)
        let checked=ProofHandoff(pair:job.pair,image:snapshot,profiles:[printer],selectedSide:job.selectedSide)
        let pdf=try ProofDevicePDF(checked,snapshot:snapshot)
        var records=[Page]()
        for (pageIndex,placements) in pages.enumerated(){
            let file=stage.appendingPathComponent("Draft \(side) - \(pageIndex+1).pdf")
            let banner="DRAFT \(id.uuidString.prefix(12))  \(pageIndex+1)/\(pages.count)  \(side)  \(profile.intent.perceptual ? "Perceptual":"Relative")  BPC \(bpc ? "on":"off")"
            let line="ICC \(profile.digest.prefix(12))  \(condition.stock)  /  \(condition.printer)  /  \(condition.preset)"
            var labels=[ProofDevicePDF.Label(text:banner,origin:.init(x:margin,y:paper.height-margin-9),maxWidth:paper.width-2*margin),
                        .init(text:line,origin:.init(x:margin,y:paper.height-margin-21),maxWidth:paper.width-2*margin)]
            let pictures=placements.map{item in
                for (label,patch) in zip(["Left","Right"],item.checks) {
                    labels.append(.init(text:label,origin:.init(x:patch.minX,y:patch.minY-11),maxWidth:patch.width))
                }
                let block=item.checks[1],x=block.maxX+7,labelWidth=max(144,item.frame.width)+item.frame.minX-x
                labels.append(.init(text:"\(side)\(item.number)  \(item.name)",origin:.init(x:x,y:block.midY+2),maxWidth:labelWidth))
                let size=String(format:"%.2f x %.2f in",item.frame.width/72,item.frame.height/72)
                labels.append(.init(text:size,origin:.init(x:x,y:block.midY-8),maxWidth:labelWidth))
                return ProofDevicePDF.Picture(crop:item.crop,frame:item.frame,checks:item.checks)
            }
            let recipes=try pdf.write(to:file,paper:paper,pictures:pictures,labels:labels)
            let predictions=try pdf.profile.predict(recipes.flatMap{$0.logical.map{Float($0)/65535}},absolute:true)
            guard predictions.count==placements.count else{throw WorkError("“\(pdf.profile.name)” returned \(predictions.count) predictions for \(placements.count) checks on page \(pageIndex+1). Verify the printer profile and export the draft again.")}
            let checks=placements.indices.map{i in
                Check(detail:placements[i].number,sourcePixel:placements[i].crop.point(at:.init(x:0.5,y:0.5)),rgb16:recipes[i].printed,predictedAbsoluteD50:predictions[i],
                      beforeCalibrationRGB16:pdf.calibration?.curve==nil ? nil:recipes[i].logical)
            }
            records.append(Page(file:file.lastPathComponent,digest:try OpenWork.stream(file).digest,details:placements,checks:checks))
        }
        let receipt=Receipt(chartID:id,condition:condition,side:side,profile:printer.lastPathComponent,
                            profileName:pdf.profile.name,profileDigest:profile.digest,source:"Source/"+snapshot.lastPathComponent,
                            sourceDigest:job.pair.imageDigest,sourceProfileDigest:job.pair.sourceProfileDigest,sourceCrop:job.pair.crop,
                            intent:profile.intent,bpc:bpc,cmm:"Apple ColorSync",encoding:"DeviceRGB 16-bit",
                            paperPoints:paper,marginPoints:margin,finalWidthInches:width,pages:records,
                            submitted:false,printed:false,measured:false,reviewed:false,printCalibration:pdf.calibration,profileMeasurement:profile.measurement)
        let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
        let data=try encoder.encode(receipt)
        try data.write(to:stage.appendingPathComponent("Sheet.json"))
        let template=try ProofTestSheetReview.template(for:receipt,data:data)
        try template.write(to:stage.appendingPathComponent("Readings.tsv"),atomically:true,encoding:.utf8)
        let note="""
        Experimental test sheets for proof \(side) · \(id.uuidString)

        Check the print
        Lightpress saved these drafts without sending them to a printer. ColorSync has already converted the artwork to 16-bit printer RGB. A PDF viewer, RIP or driver can change those values or scale the page. Check both size and color on the print.
        \(pdf.calibration?.instruction ?? "")

        The final artwork measures \(width) × \(height) inches. Sheet.json gives PDF positions in points from the bottom left and source pixels from the top left of the upright image.

        Record independent readings
        The two 10 mm patches below each detail repeat its center pixel. Check the chart ID, page, detail, print condition and exact 16-bit RGB values before entering a reading. Use only measurements independent of those used to build the profile.

        1. Make a copy of Readings.tsv.
        2. For each patch you measured, enter “yes” under Independent and fill in the absolute D50 L*, a* and b* values. Use a decimal point.
        3. Record the optical mode (M0, M1, M2 or M3), observer (1931_2, 1964_10, 2015_2 or 2015_10) and backing (white, black or self). Leave unknown values blank.
        4. Leave measurement cells blank for unused patches. Keep every identifier unchanged and save the copy as tab-separated text.
        5. In Review Test Sheet, open this folder. Use New Print for a reprint. Merge TSV adds readings to the current impression.
        6. Keep every Review-*.json file with the sheet. If you edit two copies separately, keep each folder intact. Combining their reviews can leave two competing versions.

        Lightpress compares measurements made under matching conditions. The profile comparison needs a known D50 1931 2° basis and the same mode and backing as the original chart. Judge print appearance separately.
        """
        try note.write(to:stage.appendingPathComponent("Read me.txt"),atomically:true,encoding:.utf8)
        do{try BundlePublication.publish(stage,to:destination,coordinated:cloud)}
        catch let error as PendingPublication {retained=true;throw error}
    }
}
