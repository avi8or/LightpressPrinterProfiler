import AppKit

final class GenerationProofView:NSStackView {
    private let summary=NSTextField(wrappingLabelWithString:""),media=NSTextField(wrappingLabelWithString:"")
    private let paper=LayoutPaper(),detail=NSTextField(wrappingLabelWithString:"")
    private let strip=RollStrip()
    private lazy var zoom=patchZoomControls(for:paper)
    private let picker=NSSegmentedControl(),pageNumber=NSTextField(string:"1"),stepper=NSStepper()
    private let pageEntry=NSStackView(),nounLabel=NSTextField(labelWithString:"")
    private let notice=NSTextField(wrappingLabelWithString:"")
    let activity=CanvasActivityView()
    private let thumbnailQueue=OperationQueue(),thumbnails=NSCache<NSURL,ImportedPageThumbnail>()
    private var job:TargetExport?,roll=false
    private var requestedRaster:URL?
    private var viewportHeight:NSLayoutConstraint?
    private(set) var selectedPage=1
    var pageChanged:((Int,TargetExport)->Void)?

    init() {
        super.init(frame:.zero)
        orientation = .vertical;alignment = .leading;spacing=8
        summary.font = .systemFont(ofSize:22,weight:.semibold)
        summary.identifier = .init("generateSummary");media.identifier = .init("generateMedia")
        media.font = .systemFont(ofSize:13);media.textColor = .secondaryLabelColor
        detail.identifier = .init("generatePageDetail");detail.font = .monospacedDigitSystemFont(ofSize:13,weight:.medium)
        paper.identifier = .init("generatePreview");paper.setAccessibilityRole(.image);paper.setAccessibilityElement(true)
        paper.pageActions={[weak self] in
            guard let self,let job else{return []}
            return LayoutPaper.navigationItems(roll:roll,page:selectedPage,pages:job.pages){[weak self] in self?.selectPage($0)}
        }
        strip.choose={[weak self] in self?.selectPage($0)}
        paper.wantsLayer=true;paper.layer?.cornerRadius=6;paper.layer?.masksToBounds=true
        picker.identifier = .init("generateCutPicker");picker.trackingMode = .selectOne;picker.target=self;picker.action=#selector(chooseSegment)
        pageNumber.alignment = .right;pageNumber.target=self;pageNumber.action=#selector(enterPage)
        pageNumber.widthAnchor.constraint(equalToConstant:60).isActive=true
        stepper.minValue=1;stepper.increment=1;stepper.valueWraps=false;stepper.target=self;stepper.action=#selector(stepPage)
        for control in [nounLabel,pageNumber,stepper] {pageEntry.addArrangedSubview(control)}
        pageEntry.spacing=6
        paper.addSubview(notice);notice.translatesAutoresizingMaskIntoConstraints=false
        notice.textColor = .secondaryLabelColor
        NSLayoutConstraint.activate([notice.centerXAnchor.constraint(equalTo:paper.centerXAnchor),
            notice.centerYAnchor.constraint(equalTo:paper.centerYAnchor),notice.widthAnchor.constraint(lessThanOrEqualTo:paper.widthAnchor,constant:-40)])
        activity.install(over:paper)
        for child in [summary,media,paper,strip,detail,picker,pageEntry,zoom] {
            addArrangedSubview(child)
            if child !== paper {child.setContentHuggingPriority(.required,for:.vertical)}
        }
        for child in [summary,media,paper,strip,detail] {child.widthAnchor.constraint(equalTo:widthAnchor).isActive=true}
        let proportional=paper.heightAnchor.constraint(equalTo:paper.widthAnchor,multiplier:0.5)
        proportional.priority = .init(150)
        NSLayoutConstraint.activate([proportional,paper.heightAnchor.constraint(greaterThanOrEqualToConstant:215)])
        thumbnailQueue.maxConcurrentOperationCount=1;thumbnailQueue.qualityOfService = .userInitiated
        thumbnails.totalCostLimit=48*1024*1024
        clear(message:"Preparing the printable layout…",failed:false)
    }
    required init?(coder:NSCoder){fatalError()}
    deinit {thumbnailQueue.cancelAllOperations()}

    func fitPreview(to clip:NSClipView,verticalInsets:CGFloat) {
        viewportHeight?.isActive=false
        let height=heightAnchor.constraint(equalTo:clip.heightAnchor,constant:-verticalInsets)
        height.priority = .defaultHigh;viewportHeight=height;height.isActive=job != nil
    }

    func clear(message:String,failed:Bool) {
        thumbnailQueue.cancelAllOperations();job=nil;requestedRaster=nil;paper.proof=nil;paper.needsDisplay=true
        viewportHeight?.isActive=false
        summary.stringValue=failed ? "Target preview unavailable":"Preparing target preview"
        media.stringValue=failed ? message:"";media.isHidden=media.stringValue.isEmpty
        for child in [paper,strip,detail,notice,picker,pageEntry,zoom] {child.isHidden=true}
    }

    func show(_ next:TargetExport,roll:Bool,reader:String) {
        guard let source=next.preparedLayout else{return}
        if job?.preparedLayout === source {return}
        job=next;self.roll=roll
        let unit=roll ? "roll cut":"sheet"
        let patchCount=next.total.formatted()+(next.total==1 ? " patch":" patches")
        summary.stringValue=patchCount+" on "+next.pages.formatted()+" "+unit+(next.pages==1 ? "":"s")
        let length=next.fullLength*Double(next.pages-1)+next.finalLength
        let mediaFacts=roll ? dimensionValue(next.width)+" mm roll width  ·  "+dimensionValue(length)+" mm of roll":
            dimensionValue(next.width)+" × "+dimensionValue(next.fullLength)+" mm sheets"
        let patchSource=next.preset.recipes?.savedChart?.name ?? "Patch plan: "+next.preset.plannerTotal.formatted()
        let slots=PatchSheetCapacity(nominal:next.capacity,reserved:next.firstPageReserve)
        let capacity=slots.reserved==0 ? next.capacity.formatted()+" slots per full "+unit:
            slots.first.formatted()+" on the first "+unit+" · "+slots.nominal.formatted()+" on subsequent full "+unit+"s"
        media.stringValue=[patchSource,reader,mediaFacts,capacity].filter{!$0.isEmpty}.joined(separator:"  ·  ");media.isHidden=false
        paper.isHidden=false;detail.isHidden=false;viewportHeight?.isActive=true
        zoom.isHidden=false;strip.isHidden = !roll
        let noun=roll ? "Cut":"Sheet"
        picker.isHidden = next.pages<2 || next.pages>4
        pageEntry.isHidden = next.pages<=4
        if !picker.isHidden {
            picker.segmentCount=next.pages;picker.setAccessibilityLabel("Choose "+noun.lowercased())
            for i in 0..<next.pages {picker.setLabel(noun+" "+String(i+1),forSegment:i)}
        }
        nounLabel.stringValue=noun
        pageNumber.setAccessibilityLabel(noun+" number");stepper.setAccessibilityLabel("Change "+noun.lowercased());stepper.maxValue=Double(next.pages)
        selectPage(1)
    }
    @objc private func chooseSegment(){selectPage(picker.selectedSegment+1)}
    @objc private func stepPage(){selectPage(stepper.integerValue)}
    @objc private func enterPage(){selectPage(Int(pageNumber.stringValue) ?? selectedPage)}

    func selectPage(_ requested:Int) {
        guard let job,let prepared=job.preparedLayout else{return}
        let page=min(job.pages,max(1,requested)),noun=roll ? "Cut":"Sheet"
        let length=page==job.pages ? job.finalLength:job.fullLength
        let patches=PatchSheetCapacity(nominal:job.capacity,reserved:job.firstPageReserve).patches(on:page,total:job.total)
        let title=noun+" "+String(page)+" of "+String(job.pages)
        selectedPage=page;pageNumber.integerValue=page;stepper.integerValue=page
        if roll {strip.show(cuts:job.pages,selected:page,standard:job.fullLength,last:job.finalLength)}
        pageChanged?(page,job)
        if !picker.isHidden {picker.selectedSegment=page-1}
        let inches=dimensionValue(job.width/25.4)+" × "+dimensionValue(length/25.4)+" in"
        let mm=dimensionValue(job.width)+" × "+dimensionValue(length)+" mm"
        detail.stringValue=[title,inches,mm,patches.formatted()+(patches==1 ? " patch":" patches")].joined(separator:"  ·  ")
        paper.media=NSSize(width:job.width,height:length);paper.referenceLength=job.fullLength
        paper.acrossFeed=job.across;paper.activeHeight=job.across ? job.scanSpan:min(length,job.scanSpan)
        let url=prepared.previewRaster(page:page,pages:job.pages,splitFinal:job.finalLength<job.fullLength && job.pages>1)
        if let url,requestedRaster==url,paper.proof != nil{return}
        thumbnailQueue.cancelAllOperations();requestedRaster=url;paper.proof=nil;paper.needsDisplay=true;paper.fitView()
        paper.setAccessibilityLabel(nil);notice.isHidden=false
        guard let url else{notice.stringValue=title+" preview unavailable.";return}
        notice.stringValue="Loading "+title.lowercased()+"…"
        thumbnailQueue.addOperation{[weak self,thumbnails] in
            let image=ImportedPageThumbnail.read(url,using:thumbnails,maxPixelSize:2400)
            DispatchQueue.main.async{[weak self] in
                guard let self,self.requestedRaster==url else{return}
                self.paper.proof=image.map{NSImage(cgImage:$0,size:.zero)}
                self.paper.needsDisplay=true;self.notice.isHidden=image != nil
                if image != nil {self.paper.setAccessibilityLabel("Prepared chart, "+self.detail.stringValue)}
                else{self.notice.stringValue=title+" preview unavailable."}
            }
        }
    }
}
