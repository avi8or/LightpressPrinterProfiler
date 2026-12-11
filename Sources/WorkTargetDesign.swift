import AppKit
import ImageIO

struct TargetPrintFiles {
    var pages=[URL](),unlocated=[String](),expected=[URL:PrintJobSnapshot.Page]()
}

struct ImportedTargetDesign {
    let file:WorkFile,url:URL,pages:[URL]
    let ambiguousPageStems:Set<String>
    var printedPages:PrintedChartPages
    var companions:[(WorkFile,URL)]
    var requiresRoles:Bool
    private var generatedFolder:URL?
    var printFiles:TargetPrintFiles {
        let sums=companions.first{$0.0.name=="SHA256SUMS"}
        let hashes=sums.flatMap{try? ChartAssets.manifestHashes($0.1)} ?? [:]
        let attachments=Dictionary(companions.map{($0.1,$0.0)},uniquingKeysWith:{first,_ in first})
        var result=TargetPrintFiles(pages:pages),names=Set<String>()
        for page in pages {
            let attachment=attachments[page]
            let name=attachment?.name ?? page.lastPathComponent
            names.insert(name)
            // An export folder is rediscovered on each visit. Only its saved manifest predates this lookup.
            guard let digest=hashes[name] ?? (sums==nil && generatedFolder==nil ? attachment?.digest:nil),
                  attachment?.digest.map({$0==digest}) != false else{continue}
            result.expected[page]=PrintJobSnapshot.Page(name:name,sha256:digest)
        }
        let chart=URL(fileURLWithPath:file.name)
        let missing=hashes.keys.filter{name in
            !names.contains(name) && name==(name as NSString).lastPathComponent && ChartAssets.printedPage(URL(fileURLWithPath:name),for:chart,excluding:ambiguousPageStems)
        }.sorted{$0.localizedStandardCompare($1) == .orderedAscending}
        if let generatedFolder,!missing.isEmpty {
            for name in missing {
                let page=generatedFolder.appendingPathComponent(name)
                result.pages.append(page)
                result.expected[page]=PrintJobSnapshot.Page(name:name,sha256:hashes[name]!)
            }
            result.pages.sort{$0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending}
        }else{result.unlocated=missing}
        return result
    }
    init(file:WorkFile,url:URL,pages:[URL],companions:[(WorkFile,URL)]=[],requiresRoles:Bool=false,generatedFolder:URL?=nil,ambiguousPageStems:Set<String>=[]){
        self.ambiguousPageStems=ambiguousPageStems
        let references=Set(pages)
        let named=companions.filter{references.contains($0.1) && ChartAssets.printedPage(URL(fileURLWithPath:$0.0.name),for:URL(fileURLWithPath:file.name))}
        let known=Set(named.map(\.1))
        printedPages=PrintedChartPages(chartName:file.name,files:named.map{($0.0.name,$0.1)}+pages.filter{!known.contains($0)}.map{($0.lastPathComponent,$0)})
        self.file=file;self.url=url;self.pages=pages;self.companions=companions;self.requiresRoles=requiresRoles;self.generatedFolder=generatedFolder
    }
    init(file:WorkFile,folder:URL,members:[WorkFile]){
        let parent=(file.path as NSString).deletingLastPathComponent
        let chart=URL(fileURLWithPath:file.name)
        let siblings=members.filter{($0.path as NSString).deletingLastPathComponent==parent}
        let ambiguous=ChartAssets.ambiguousPageStems(siblings.filter{$0.ext=="ti2"}.map(\.name))
        let pages=siblings.filter{ChartAssets.printedPage(URL(fileURLWithPath:$0.name),for:chart,excluding:ambiguous)}.sorted{$0.path.localizedStandardCompare($1.path) == .orderedAscending}
        let related=siblings.filter{ChartAssets.sidecars.contains($0.name)}+pages
        self.init(file:file,url:OpenWork.member(file,folder),pages:pages.map{OpenWork.member($0,folder)},
                  companions:related.map{($0,OpenWork.member($0,folder))},requiresRoles:ChartAssets.requiresRoles(related.map(\.name)),ambiguousPageStems:ambiguous)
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
        addArrangedSubview(workStack([inspectorHeading(source.file.name),reveal]))
        do {
            guard let table=try WorkTable.read(source.url,indexOnly:true).first,table.kind=="CTI2",
                  source.file.digest==table.sourceDigest,let rgb=table.indices(rgbFields),
                  let id=table.fields.firstIndex(of:"SAMPLE_ID"),!table.rows.isEmpty else{throw WorkError("Unable to verify the saved RGB chart.")}
            var facts=["\(table.rows.count) patches"]
            if table.paddingCount>0{facts.append("\(table.paddingCount) strip padding positions")}
            if layout {
                if let size=table.metadata["PAPER_SIZE"]{facts.append(size.replacingOccurrences(of:"x",with:" × ")+" mm")}
                if let n=table.metadata["STEPS_IN_PASS"]{facts.append(n+" patches per pass")}
            }
            addArrangedSubview(label(facts.joined(separator:"   ·   "),13))
            if layout && !source.pages.isEmpty {
                var physical=PhysicalPatchMap()
                if (try? physical.append(table,pageCount:source.pages.count,bySampleID:false)) != nil {
                    let inputs=source.printedPages.images(for:physical.sheets.count)
                    for (index,sheet) in physical.sheets.enumerated() where inputs.indices.contains(index) {
                        if let url=inputs[index]{preview.patchSheets[url]=sheet}
                    }
                    preview.patchColors=physical.colors
                    preview.spotRead={[weak self] in self?.spotPatch?($0)}
                }
                for url in source.pages{pagePicker.addItem(withTitle:url.lastPathComponent)}
                if let initialSelection,source.pages.indices.contains(initialSelection) {pagePicker.selectItem(at:initialSelection)}
                pagePicker.target=self;pagePicker.action=#selector(showPage)
                pagePicker.setAccessibilityLabel("Target page")
                let revealPage=WorkButton("Show Page in Finder"){[weak self] in
                    guard let self,source.pages.indices.contains(self.pagePicker.indexOfSelectedItem) else{return}
                    NSWorkspace.shared.activateFileViewerSelecting([source.pages[self.pagePicker.indexOfSelectedItem]])
                }
                addArrangedSubview(workStack([pagePicker,revealPage]));fillWidth(preview.toolbar)
                fillWidth(preview);showPage()
                return
            }
            let cube=RecipeCube(),location=table.fields.firstIndex(of:"SAMPLE_LOC")
            cube.imported=try table.rows.map{row in
                guard let values=table.values(row,rgb),values.allSatisfy({(0...100).contains($0)}) else{throw WorkError("Invalid RGB values for patch "+row[id]+".")}
                let color=NSColor(srgbRed:values[0]/100,green:values[1]/100,blue:values[2]/100,alpha:1)
                let name=PhysicalPatchMap.label(sampleID:row[id],location:location.map{row[$0]})
                return (name,values.map{CGFloat($0)*2.55},color)
            }
            let map=ChartCoverage(table)
            let hasMap=map.positions.contains{$0 != nil}
            let cols=([id]+[location].compactMap{$0}+rgb)
            let physical=PhysicalPatchSelection()
            var roles:[ChartPatchRole]?
            if !layout,let manifest=source.companions.first(where:{$0.0.name=="patch-roles.csv"}),
               let plan=try? PatchPlan.resolve(readings:table,target:table,chartName:(source.file.name as NSString).deletingPathExtension,manifest:manifest.1),
               let digest=manifest.0.digest,digest==plan.manifestSHA256 {roles=plan.roles}
            if !layout,source.requiresRoles,roles==nil {addArrangedSubview(label("Patch purposes unavailable · the original role manifest could not be verified.",12))}
            let headers=(roles==nil ? []:["Purpose"])+cols.map{table.fields[$0]}
            let rows=table.rows.enumerated().map{index,row in (roles.map{[$0[index].rawValue.capitalized]} ?? [])+cols.map{row[$0]}}
            let grid=WorkGrid(headers,rows,title:"Imported patch RGB values",locations:table){[weak self,weak cube,weak map] i in cube?.importedSelection=i;map?.selected=i;physical.selected=i;self?.selectionChanged?(i)}
            let read:(Int)->Void={[weak self,weak grid] row in grid?.table.selectSourceRow(row);self?.spotPatch?(row)}
            physical.spotRead=read;map.spotRead=read
            addArrangedSubview(grid.offerSpotRead(read))
            let select:(Int)->Void={ [weak grid] i in
                grid?.table.selectSourceRow(i)
            }
            map.onPatch=select;cube.chooseImported=select;physical.choose=select
            if layout {
                if hasMap {
                    let chart=map.withZoomControls("Recorded patch locations")
                    fillWidth(chart);chart.heightAnchor.constraint(equalTo:heightAnchor,multiplier:0.45).isActive=true
                }else{addArrangedSubview(label("No page images or mapped patch locations in this import.",13))}
            }else{
                do{try physical.map.append(table,bySampleID:false,pages:source.printedPages);physical.message="Printed locations · "+String(physical.map.sheets.count)+" sheets"}catch{physical.message=error.localizedDescription}
                let canvases=NSStackView(views:[patchMapView(physical),cube])
                canvases.distribution = .fillEqually;canvases.alignment = .height
                fillWidth(canvases);canvases.heightAnchor.constraint(equalTo:heightAnchor,multiplier:0.42).isActive=true
                cube.setAccessibilityLabel("Imported patch RGB values")
            }
            fillWidth(grid);select(initialSelection.flatMap{table.rows.indices.contains($0) ? $0:nil} ?? (layout ? map.firstSelectableSlot ?? 0:0))
        }catch{addArrangedSubview(label(error.localizedDescription,13))}
    }
    required init?(coder:NSCoder){fatalError()}
    private func fillWidth(_ child:NSView){
        addArrangedSubview(child);child.widthAnchor.constraint(equalTo:widthAnchor,constant:-32).isActive=true
    }
    @objc private func showPage(){
        let index=pagePicker.indexOfSelectedItem
        guard source.pages.indices.contains(index) else{return}
        selectionChanged?(index)
        preview.open(source.pages[index],position:"Page \(index+1) of \(source.pages.count)")
    }
}

final class ImportedPageCanvas:ImportedChartCanvas {
    private let imageView=NSImageView(),status=NSTextField(labelWithString:""),activity=CanvasActivityView()
    private let pageReader=OperationQueue(),thumbnails=NSCache<NSURL,ImportedPageThumbnail>()
    private var pageRequest=0
    var patchSheets=[URL:PatchSheet](),patchColors=[Int:NSColor](),spotRead:((Int)->Void)?
    private var activeSheet:PatchSheet?
    override func menu(for event:NSEvent)->NSMenu? {
        let point=convert(event.locationInWindow,from:nil),frame=imageView.frame
        guard let activeSheet,let area=activeSheet.patchBounds,frame.width>0,frame.height>0,let read=spotRead else{return super.menu(for:event)}
        let grid=CGRect(x:frame.minX+area.minX*frame.width,y:frame.minY+area.minY*frame.height,width:area.width*frame.width,height:area.height*frame.height)
        guard grid.contains(point),grid.width>0,grid.height>0 else{return nil}
        let pass=Int((point.x-grid.minX)/grid.width*CGFloat(activeSheet.rows.count))
        guard activeSheet.rows.indices.contains(pass) else{return nil}
        let row=activeSheet.rows[pass],step=Int((point.y-grid.minY)/grid.height*CGFloat(row.slots.count))
        guard row.slots.indices.contains(step),let slot=row.slots[step] else{return nil}
        let menu=NSMenu();menu.items=[RowCommand("Spot read this patch…"){read(slot)}];return menu
    }
    private lazy var controls=patchZoomControls(for:self)
    lazy var toolbar=workStack([status,NSView(),controls])

    init(){
        super.init(frame:.zero)
        clipsToBounds=true
        imageView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(imageView);activity.install(over:self)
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
    func open(_ url:URL,position:String="",clearImmediately:Bool=false){
        pageRequest+=1
        activeSheet=nil
        let request=pageRequest,message=position.isEmpty ? "Opening page…":"Opening "+position.lowercased()+"…"
        pageReader.cancelAllOperations()
        controls.isEnabled=false;status.stringValue=message
        let showLoading={ [weak self] in
            guard let self,pageRequest==request else{return}
            imageView.image=nil;imageView.setAccessibilityLabel(nil);imageView.cell?.setAccessibilityLabel(nil)
            activity.show(message)
        }
        if activity.isHidden && !clearImmediately {DispatchQueue.main.asyncAfter(deadline:.now()+0.15,execute:showLoading)}else{showLoading()}
        let sheet=patchSheets[url],colors=patchColors
        pageReader.addOperation{[weak self,thumbnails] in
            let image=ImportedPageThumbnail.read(url,using:thumbnails,maxPixelSize:4096)
            let geometry=sheet.flatMap{candidate -> PatchSheet? in
                guard image != nil else{return nil}
                var verified=candidate;verified.loadPage(url,colors:colors,fullPageGrid:nil)
                return verified.patchBounds==nil ? nil:verified
            }
            DispatchQueue.main.async{[weak self] in
                guard let self,pageRequest==request else{return}
                activeSheet=geometry
                pageRequest+=1;activity.show(nil)
                imageView.image=image.map{NSImage(cgImage:$0,size:.zero)}
                imageView.setAccessibilityLabel(image==nil ? nil:url.lastPathComponent)
                imageView.cell?.setAccessibilityLabel(image==nil ? nil:url.lastPathComponent)
                controls.isEnabled=image != nil;fitView()
                status.stringValue=image==nil ? "Unable to open "+url.lastPathComponent:position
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
