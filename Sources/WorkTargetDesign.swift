import AppKit
import CryptoKit
import ImageIO

struct TargetPrintFiles {
    var pages=[URL](),unlocated=[String](),expected=[URL:PrintJobSnapshot.Page]()
    var expectedCount:Int {pages.count+unlocated.count}
    var names:[String] {pages.map{expected[$0]?.name ?? $0.lastPathComponent}+unlocated}

    func verify(_ files:[URL])throws {
        for url in files {
            guard ProjectFolderExport.regularMember(url,in:url.deletingLastPathComponent()) else{throw WorkError("Locate the original “"+url.lastPathComponent+"”.")}
        }
        _=try PrintJobSnapshot.readPages(files,targetPages:expected)
    }
    func checkedPages()->(files:[URL],unavailable:[String]) {
        var verified=[URL](),unavailable=unlocated
        for page in pages {
            if (try? verify([page])) != nil {verified.append(page)}
            else{unavailable.append(expected[page]?.name ?? page.lastPathComponent)}
        }
        return (verified,unavailable)
    }
    func reveal(_ files:[URL],in window:NSWindow?,onFailure:((Error)->Void)?=nil) {
        guard let window,!files.isEmpty else{return}
        withFileOperation(in:window,title:"Checking print files…",work:{try verify(files)}){result in
            do {try result.get();NSWorkspace.shared.activateFileViewerSelecting(files)}
            catch {
                if let onFailure {onFailure(error)}
                else{failureAlert(error,operation:"Couldn’t reveal the print files",at:files.count==1 ? files.first:nil).beginSheetModal(for:window)}
            }
        }
    }
}

extension OpenWork {
    func pageCheck(_ page:WorkFile,at url:URL)->TargetPrintFiles? {
        let charts=record.files.filter{$0.ext=="ti2" && $0.dependencies?.contains(page.id)==true}
        let ids=Set(charts.flatMap{$0.dependencies ?? []})
        let parent=(page.path as NSString).deletingLastPathComponent
        let inventories=record.files.filter{file in
            file.name=="SHA256SUMS" && (ids.contains(file.id) || ids.isEmpty && (file.path as NSString).deletingLastPathComponent==parent)
        }
        var result=TargetPrintFiles(pages:[url]),expected=page.digest
        for inventory in inventories {
            guard let file=try? self.url(inventory),inventory.digest==nil || (try? OpenWork.stream(file).digest)==inventory.digest,
                  let hashes=try? ChartAssets.manifestHashes(file) else{return result}
            if let recorded=hashes[page.name] {
                guard expected==nil || expected==recorded else{return result}
                expected=recorded
            }
        }
        guard let expected else{return nil}
        result.expected[url]=PrintJobSnapshot.Page(name:page.name,sha256:expected)
        return result
    }
}

struct ImportedTargetDesign {
    let file:WorkFile,url:URL,pages:[URL]
    let ambiguousPageStems:Set<String>
    var printedPages:PrintedChartPages
    var companions:[(WorkFile,URL)]
    var requiresRoles:Bool
    let generatedIndex:Int?
    func recordedPurpose()throws->(target:SupplementalTarget?,title:String)? {
        guard let (url,identity)=try recordedFile("target-purpose.json") else{return nil}
        let data=try Data(contentsOf:url)
        guard SHA256.hash(data:data).map({String(format:"%02x",$0)}).joined()==identity.sha256 else{
            throw WorkError("The target purpose changed while reading it. Restore the original chart.")
        }
        let target=try readRecord(SupplementalTarget.self,at:url,from:data)
        // A fresh checksum can describe an older file without proving it belongs to the print
        guard companions.contains(where:{$0.0.digest != nil && ["target-purpose.json","SHA256SUMS"].contains($0.0.name)}) else{
            return (nil,target.description+" · Unverified purpose")
        }
        return (target,target.description)
    }

    var originAndPurpose:String {
        let origin=generatedIndex==nil ? "Imported target":"Generated in Lightpress"
        do {
            if let receipt=try recordedPurpose() {return origin+" · "+receipt.title}
            guard try recordedFile("patch-roles.csv",required:requiresRoles) != nil else{return origin+" · Purpose not recorded"}
            switch try fittingPurpose() {
            case .verification:return origin+" · Verification chart"
            case .diagnostic:return origin+" · Diagnostic chart"
            case .characterization:return origin+" · Refinement chart"
            case nil:return origin+" · Characterization chart"
            }
        }catch{return origin+" · Couldn’t verify chart purpose"}
    }
    var printFiles:TargetPrintFiles {
        let sums=companions.first{$0.0.name=="SHA256SUMS"}
        let hashes=sums.flatMap{asset->[String:String]? in
            guard asset.0.digest==nil || (try? OpenWork.stream(asset.1).digest)==asset.0.digest else{return nil}
            return try? ChartAssets.manifestHashes(asset.1)
        } ?? [:]
        let attachments=Dictionary(companions.map{($0.1,$0.0)},uniquingKeysWith:{first,_ in first})
        var result=TargetPrintFiles(pages:pages),names=Set<String>()
        for page in pages {
            let attachment=attachments[page]
            let name=attachment?.name ?? page.lastPathComponent
            names.insert(name)
            // A fresh hash cannot establish the original contents of a generated page
            guard let digest=hashes[name] ?? (sums==nil && generatedIndex==nil ? attachment?.digest:nil),
                  attachment?.digest.map({$0==digest}) != false else{continue}
            result.expected[page]=PrintJobSnapshot.Page(name:name,sha256:digest)
        }
        let chart=URL(fileURLWithPath:file.name)
        let missing=hashes.keys.filter{name in
            !names.contains(name) && name==(name as NSString).lastPathComponent && ChartAssets.printedPage(URL(fileURLWithPath:name),for:chart,excluding:ambiguousPageStems)
        }.sorted{$0.localizedStandardCompare($1) == .orderedAscending}
        if generatedIndex != nil,!missing.isEmpty {
            let generatedFolder=url.deletingLastPathComponent()
            for name in missing {
                let page=generatedFolder.appendingPathComponent(name)
                result.pages.append(page)
                result.expected[page]=PrintJobSnapshot.Page(name:name,sha256:hashes[name]!)
            }
            result.pages.sort{$0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending}
        }else{result.unlocated=missing}
        return result
    }
    init(file:WorkFile,url:URL,pages:[URL],companions:[(WorkFile,URL)]=[],requiresRoles:Bool=false,generatedIndex:Int?=nil,ambiguousPageStems:Set<String>=[]){
        self.ambiguousPageStems=ambiguousPageStems
        let references=Set(pages)
        let named=companions.filter{references.contains($0.1) && ChartAssets.printedPage(URL(fileURLWithPath:$0.0.name),for:URL(fileURLWithPath:file.name))}
        let known=Set(named.map(\.1))
        printedPages=PrintedChartPages(chartName:file.name,files:named.map{($0.0.name,$0.1)}+pages.filter{!known.contains($0)}.map{($0.lastPathComponent,$0)})
        self.file=file;self.url=url;self.pages=pages;self.companions=companions;self.requiresRoles=requiresRoles;self.generatedIndex=generatedIndex
    }
    init(file:WorkFile,folder:URL,members:[WorkFile],requiresRoles:Bool=false){
        let assets=ChartAssets.attachments(for:file,in:members){OpenWork.member($0,folder)}
        let printed=assets.pages.map{($0,OpenWork.member($0,folder))}
        let related=assets.sidecars.map{($0,OpenWork.member($0,folder))}+printed
        self.init(file:file,url:OpenWork.member(file,folder),pages:printed.map(\.1),
                  companions:related,requiresRoles:requiresRoles || assets.required,ambiguousPageStems:assets.ambiguous)
    }
}

final class ImportedTargetView:NSStackView {
    let source:ImportedTargetDesign
    var spotPatch:((Int)->Void)?
    var selectionChanged:((Int)->Void)?
    private let pagePicker=NSPopUpButton()
    private lazy var preview=ImportedPageCanvas()
    init(source:ImportedTargetDesign,layout:Bool,initialSelection:Int?=nil) {
        self.source=source
        super.init(frame:.zero)
        orientation = .vertical;alignment = .leading;spacing=10
        edgeInsets=NSEdgeInsets(top:6,left:16,bottom:12,right:16)
        let reveal=WorkButton("Show in Finder"){
            NSWorkspace.shared.activateFileViewerSelecting([source.url])
        }
        reveal.toolTip=source.url.path
        reveal.isBordered=false;reveal.contentTintColor = .linkColor;reveal.controlSize = .small
        let title=inspectorHeading(source.file.name)
        title.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title2).pointSize,weight:.semibold)
        title.lineBreakMode = .byTruncatingMiddle;title.toolTip=source.file.name
        title.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let header=workStack([title,NSView(),reveal])
        fillWidth(header);setCustomSpacing(4,after:header)
        do {
            guard let table=try WorkTable.read(source.url,indexOnly:true).first,table.kind=="CTI2",
                  source.file.digest==table.sourceDigest,let rgb=table.indices(rgbFields),
                  let id=table.fields.firstIndex(of:"SAMPLE_ID"),!table.rows.isEmpty else{throw WorkError("Check that the saved chart is an RGB TI2 with patch IDs.")}
            var facts=[source.originAndPurpose,"\(table.rows.count) \(table.rows.count==1 ? "patch":"patches")"]
            if table.paddingCount>0{facts.append("\(table.paddingCount) strip padding \(table.paddingCount==1 ? "position":"positions")")}
            if layout {
                facts.append(source.stockSummary(table))
                if let n=table.metadata["STEPS_IN_PASS"]{facts.append(n+" patches per pass")}
            }
            let description=NSTextField(wrappingLabelWithString:facts.joined(separator:"  ·  "))
            description.textColor = .secondaryLabelColor;description.font = .preferredFont(forTextStyle:.callout)
            fillWidth(description);setCustomSpacing(16,after:description)
            do {try PrintedPatchLayout.requireReadableLabels(table)}catch{
                fillWidth(NSTextField(wrappingLabelWithString:failureDetail(error)))
            }
            if layout && !source.pages.isEmpty {
                var physical=PhysicalPatchMap()
                if source.printedPages.count>0,(try? physical.append(table,pageCount:source.printedPages.count,bySampleID:false)) != nil {
                    let inputs=source.printedPages.images(for:physical.sheets.count)
                    for (index,sheet) in physical.sheets.enumerated() where inputs.indices.contains(index) {
                        if let url=inputs[index]{preview.patchSheets[url]=sheet}
                    }
                    preview.patchColors=physical.colors
                    preview.spotRead={[weak self] in self?.spotPatch?($0)}
                }
                // Adding directly to the menu keeps an entry for each page when linked files share a name
                for url in source.pages {pagePicker.menu?.addItem(withTitle:source.companions.first{$0.1==url}?.0.name ?? url.lastPathComponent,action:nil,keyEquivalent:"")}
                if let initialSelection,source.pages.indices.contains(initialSelection) {pagePicker.selectItem(at:initialSelection)}
                pagePicker.target=self;pagePicker.action=#selector(showPage)
                pagePicker.setAccessibilityLabel("Target page")
                let revealPage=WorkButton("Show Page in Finder"){[weak self] in
                    guard let self,source.pages.indices.contains(self.pagePicker.indexOfSelectedItem) else{return}
                    source.printFiles.reveal([source.pages[self.pagePicker.indexOfSelectedItem]],in:self.window)
                }
                pagePicker.cell?.lineBreakMode = .byTruncatingMiddle
                pagePicker.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
                revealPage.isBordered=false;revealPage.contentTintColor = .linkColor;revealPage.controlSize = .small
                fillWidth(workStack([pagePicker,revealPage,NSView(),preview.toolbar]))
                fillWidth(preview);showPage()
                return
            }
            let physical=PhysicalPatchSelection()
            let cube=RecipeCube(selection:physical),location=table.fields.firstIndex(of:"SAMPLE_LOC")
            cube.imported=try table.rows.map{row in
                guard let values=table.values(row,rgb),values.allSatisfy({(0...100).contains($0)}) else{throw WorkError("Invalid RGB values for patch "+row[id]+".")}
                let color=NSColor(srgbRed:values[0]/100,green:values[1]/100,blue:values[2]/100,alpha:1)
                let name=PhysicalPatchMap.label(sampleID:row[id],location:location.map{row[$0]})
                return (name,values.map{CGFloat($0)*2.55},color)
            }
            let map=ChartCoverage(table)
            let hasMap=map.positions.contains{$0 != nil}
            let cols=([id]+[location].compactMap{$0}+rgb)
            var roles:[ChartPatchRole]?
            if !layout,let manifest=source.companions.first(where:{$0.0.name=="patch-roles.csv"}),
               let plan=try? PatchPlan.resolve(readings:table,target:table,chartName:(source.file.name as NSString).deletingPathExtension,manifest:manifest.1),
               let digest=manifest.0.digest,digest==plan.manifestSHA256 {roles=plan.roles}
            if !layout,source.requiresRoles,roles==nil {addArrangedSubview(label("To see patch roles, restore the original patch-roles.csv file.",12))}
            let headers=(roles==nil ? []:["Purpose"])+cols.map{table.fields[$0]}
            let rows=table.rows.enumerated().map{index,row in (roles.map{[$0[index].rawValue.capitalized]} ?? [])+cols.map{row[$0]}}
            let grid=WorkGrid(headers,rows,title:"Imported patch RGB values",locations:table){[weak self,weak cube,weak map] i in
                physical.selected=i;cube?.needsDisplay=true;map?.selected=i;self?.selectionChanged?(i)
            }
            grid.table.allowsEmptySelection=true
            grid.selectionChanged={[weak grid,weak cube,weak map] in
                if grid?.table.selectedRow == -1 {physical.selected=nil;cube?.needsDisplay=true;map?.selected=nil}
            }
            let read:(Int)->Void={[weak self,weak grid] row in grid?.table.selectSourceRow(row);self?.spotPatch?(row)}
            physical.spotRead=read;map.spotRead=read
            map.onPatch={[weak grid] in grid?.table.selectSourceRow($0)}
            physical.choose={[weak grid] slot in
                if let slot {grid?.table.selectSourceRow(slot)}else{grid?.table.deselectAll(nil)}
            }
            if layout {
                if hasMap {
                    let chart=map.withZoomControls("Recorded patch locations")
                    fillWidth(chart);chart.heightAnchor.constraint(equalTo:heightAnchor,multiplier:0.45).isActive=true
                }else{
                    let note=NSTextField(wrappingLabelWithString:"This target has no page images or mapped patch locations.")
                    note.textColor = .secondaryLabelColor;fillWidth(note)
                }
            }
            fillWidth(workStack([inspectorHeading("Patch colors"),NSView(),grid.offerSpotRead(read)]))
            if !layout {
                do{try physical.map.append(table,bySampleID:false,pages:source.printedPages);physical.message="Printed locations · "+String(physical.map.sheets.count)+(physical.map.sheets.count==1 ? " sheet":" sheets")}catch{physical.message=failureDetail(error)}
                let canvases=NSStackView(views:[patchMapView(physical),cube])
                canvases.distribution = .fillEqually;canvases.alignment = .height
                fillWidth(canvases);canvases.heightAnchor.constraint(equalTo:heightAnchor,multiplier:0.42).isActive=true
                cube.setAccessibilityLabel("Imported patch RGB values")
            }
            fillWidth(grid);grid.table.selectSourceRow(initialSelection.flatMap{table.rows.indices.contains($0) ? $0:nil} ?? (layout ? map.firstSelectableSlot ?? 0:0))
        }catch{
            let issue=NSTextField(wrappingLabelWithString:failureDetail(error))
            issue.isSelectable=true;issue.preferredMaxLayoutWidth=556
            addArrangedSubview(issue)
            issue.widthAnchor.constraint(lessThanOrEqualTo:widthAnchor,constant:-32).isActive=true
        }
    }
    required init?(coder:NSCoder){fatalError()}
    private func fillWidth(_ child:NSView){
        addArrangedSubview(child);child.widthAnchor.constraint(equalTo:widthAnchor,constant:-32).isActive=true
    }
    @objc private func showPage(){
        let index=pagePicker.indexOfSelectedItem
        guard source.pages.indices.contains(index) else{return}
        selectionChanged?(index)
        let page=source.pages[index],files=source.printFiles,name=files.expected[page]?.name ?? page.lastPathComponent
        let number=PrintedChartPages.number(of:URL(fileURLWithPath:name),for:source.file.name)
        let position=number.map{source.printedPages.count>0 ? "Page \($0) of \(source.printedPages.count)":"Page \($0)"} ?? name
        preview.open(page,position:position,checking:files)
    }
}

final class ImportedPageCanvas:ImportedChartCanvas {
    private let imageView=NSImageView(),status=NSTextField(labelWithString:""),activity=CanvasActivityView()
    private let unavailable=NSTextField(wrappingLabelWithString:"")
    private let pageReader=OperationQueue(),thumbnails=NSCache<NSURL,ImportedPageThumbnail>()
    private var pageRequest=0
    var patchSheets=[URL:PatchSheet](),patchColors=[Int:NSColor](),spotRead:((Int)->Void)?
    private var activeSheet:PatchSheet?
    private func slot(at point:NSPoint)->Int? {
        let frame=imageView.frame
        guard let activeSheet,let area=activeSheet.patchBounds,frame.width>0,frame.height>0 else{return nil}
        let grid=CGRect(x:frame.minX+area.minX*frame.width,y:frame.minY+area.minY*frame.height,width:area.width*frame.width,height:area.height*frame.height)
        guard grid.contains(point),grid.width>0,grid.height>0 else{return nil}
        let pass=Int((point.x-grid.minX)/grid.width*CGFloat(activeSheet.rows.count))
        guard activeSheet.rows.indices.contains(pass) else{return nil}
        let row=activeSheet.rows[pass],step=Int((point.y-grid.minY)/grid.height*CGFloat(row.slots.count))
        guard row.slots.indices.contains(step),let slot=row.slots[step] else{return nil}
        return slot
    }
    override func cursor(at point:NSPoint)->NSCursor {
        spotRead != nil && slot(at:point) != nil ? .pointingHand:super.cursor(at:point)
    }
    override func menu(for event:NSEvent)->NSMenu? {
        guard let read=spotRead,let slot=slot(at:convert(event.locationInWindow,from:nil)) else{return super.menu(for:event)}
        let menu=NSMenu();menu.items=[RowCommand("Spot read this patch…"){read(slot)}];return menu
    }
    private lazy var controls=patchZoomControls(for:self)
    lazy var toolbar=workStack([status,NSView(),controls])

    init(){
        super.init(frame:.zero)
        clipsToBounds=true
        imageView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(imageView)
        unavailable.alignment = .center;unavailable.preferredMaxLayoutWidth=420;unavailable.isSelectable=true
        unavailable.isHidden=true;unavailable.translatesAutoresizingMaskIntoConstraints=false;addSubview(unavailable)
        NSLayoutConstraint.activate([unavailable.centerXAnchor.constraint(equalTo:centerXAnchor),
            unavailable.centerYAnchor.constraint(equalTo:centerYAnchor),
            unavailable.widthAnchor.constraint(lessThanOrEqualTo:widthAnchor,constant:-24)])
        activity.install(over:self)
        pageReader.maxConcurrentOperationCount=1;pageReader.qualityOfService = .userInitiated
        thumbnails.totalCostLimit=64*1024*1024
    }
    required init?(coder:NSCoder){fatalError()}
    deinit{pageReader.cancelAllOperations()}
    override var navigationExtent:NSRect? {
        guard let size=imageView.image?.size,size.width>0,size.height>0,bounds.width>0,bounds.height>0 else{return nil}
        let scale=min(bounds.width/size.width,bounds.height/size.height)
        return NSRect(origin:.zero,size:NSSize(width:size.width*scale,height:size.height*scale))
    }
    override func constrainNavigation(){
        super.constrainNavigation()
        if let rect=navigationExtent {
            imageView.frame=NSRect(origin:displayed(rect.origin),size:NSSize(width:rect.width*zoom,height:rect.height*zoom))
        }
    }
    override func hitTest(_ point:NSPoint)->NSView? {
        let hit=super.hitTest(point)
        return hit===imageView ? self:hit
    }
    func open(_ url:URL,position:String="",clearImmediately:Bool=false,checking files:TargetPrintFiles?=nil){
        pageRequest+=1
        activeSheet=nil
        let request=pageRequest,message=position.isEmpty ? "Opening page…":"Opening "+position.lowercased()+"…"
        pageReader.cancelAllOperations()
        controls.isEnabled=false;status.stringValue=message;unavailable.isHidden=true
        let showLoading={ [weak self] in
            guard let self,pageRequest==request else{return}
            imageView.image=nil;imageView.setAccessibilityLabel(nil);imageView.cell?.setAccessibilityLabel(nil)
            activity.show(message)
        }
        if activity.isHidden && !clearImmediately {DispatchQueue.main.asyncAfter(deadline:.now()+0.15,execute:showLoading)}else{showLoading()}
        let sheet=patchSheets[url],colors=patchColors
        pageReader.addOperation{[weak self,thumbnails] in
            let problem:String?
            do {try files?.verify([url]);problem=nil}
            catch {problem=failureDetail(error)}
            let image=problem==nil ? ImportedPageThumbnail.read(url,using:thumbnails,maxPixelSize:4096):nil
            let geometry=sheet.flatMap{candidate -> PatchSheet? in
                guard image != nil else{return nil}
                var verified=candidate;verified.loadPage(url,colors:colors,fullPageGrid:nil)
                return verified.patchBounds==nil ? nil:verified
            }
            DispatchQueue.main.async{[weak self] in
                guard let self,pageRequest==request else{return}
                activeSheet=geometry
                // Ignore the delayed loading overlay when a thumbnail finishes first
                pageRequest+=1;activity.show(nil)
                imageView.image=image.map{NSImage(cgImage:$0,size:.zero)}
                imageView.setAccessibilityLabel(image==nil ? nil:url.lastPathComponent)
                imageView.cell?.setAccessibilityLabel(image==nil ? nil:url.lastPathComponent)
                controls.isEnabled=image != nil;fitView()
                unavailable.isHidden=image != nil
                unavailable.stringValue=image==nil ? problem ?? "Unable to open \(url.lastPathComponent).\nRestore the original file and reopen the chart.":""
                unavailable.toolTip=unavailable.stringValue
                status.stringValue=position;status.toolTip=problem
            }
        }
    }
}

final class ImportedPageThumbnail {
    let image:CGImage,modified:Date,size:Int
    init(_ image:CGImage,modified:Date,size:Int){self.image=image;self.modified=modified;self.size=size}

    static func read(_ url:URL,using cache:NSCache<NSURL,ImportedPageThumbnail>,maxPixelSize:Int)->CGImage? {
        let key=url as NSURL
        let attributes=try? FileManager.default.attributesOfItem(atPath:url.path)
        let modified=attributes?[.modificationDate] as? Date,size=(attributes?[.size] as? NSNumber)?.intValue
        if let existing=cache.object(forKey:key),existing.modified==modified,existing.size==size{return existing.image}
        let options:[CFString:Any]=[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,
                                    kCGImageSourceShouldCacheImmediately:true,kCGImageSourceThumbnailMaxPixelSize:maxPixelSize]
        guard let source=CGImageSourceCreateWithURL(url as CFURL,nil),
              let image=CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary) else{return nil}
        if let modified,let size {
            cache.setObject(ImportedPageThumbnail(image,modified:modified,size:size),forKey:key,cost:image.bytesPerRow*image.height)
        }
        return image
    }
}
