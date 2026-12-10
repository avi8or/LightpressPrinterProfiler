import AppKit

extension WorkInspector {
    func showChartInventory(pages:[UUID:[WorkFile]]) {
        let charts=targets,files=work.record.files
        let heading=NSTextField(labelWithString:"Import overview")
        heading.font = .systemFont(ofSize:21,weight:.semibold)
        add(heading)
        let counts=[(charts.count,"target","targets"),(Set(pages.values.flatMap{$0.map(\.id)}).count,"TIFF page","TIFF pages"),
                    (readings.count,"measurement set","measurement sets"),(iccs.count,"ICC profile","ICC profiles")]
        note(counts.map{"\($0.0) "+($0.0==1 ? $0.1:$0.2)}.joined(separator:"   ·   "))
        if readings.isEmpty {
            metadata("No TI3 measurements were included. After measuring a printed chart, import its readings to check or build a profile.")
        }else if iccs.isEmpty {
            metadata("The import includes measurements. Open a reading set to check its chart coverage before building a profile.")
        }
        var actions=[NSView]()
        if canAddImport {actions.append(button("Add files to library…"){$0.keepDialog()})}
        actions.append(button("View all \(files.count) files"){ $0.go("Details") })
        body.addArrangedSubview(workStack(actions))
        let rule=NSBox();rule.boxType = .separator;add(rule,full:true)
        add(inspectorHeading("Targets"))
        let grid=WorkGrid(["Chart","Patches","TIFF pages"],charts.map{chart in
            let count:String
            switch chartIndex[chart.id] {
            case .success(let t):count=String(t.rows.count)
            case .failure:count="Unavailable"
            case nil:count="Reading…"
            }
            return [chart.path,count,String(pages[chart.id]?.count ?? 0)]
        },title:"Imported targets")
        grid.table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        for column in grid.table.tableColumns.dropFirst() {
            column.width=max(86,column.minWidth);column.maxWidth=column.width
            column.resizingMask=[]
        }
        grid.valueLineBreakMode = .byTruncatingMiddle
        add(grid,full:true,height:grid.preferredViewport(maxRows:5).height)
        let gallery=ImportedChartPagesView(open:{[weak self] file in self?.choose(file)})
        add(gallery,full:true)
        let inspect=button("Inspect chart"){owner in
            let row=grid.table.selectedSourceRow
            guard charts.indices.contains(row) else{return}
            owner.choose(charts[row])
        }
        body.addArrangedSubview(inspect)
        grid.selectionChanged={[weak self,weak grid,weak gallery] in
            guard let self,let row=grid?.table.selectedSourceRow,charts.indices.contains(row) else{return}
            let chart=charts[row]
            self.overviewChart=chart.id
            gallery?.show(pages[chart.id] ?? [],work:self.work)
        }
        let row=charts.firstIndex{$0.id==overviewChart} ?? charts.firstIndex{!(pages[$0.id] ?? []).isEmpty} ?? 0
        grid.table.selectSourceRow(row)
    }
}

private final class ImportedChartPagesView:NSStackView {
    private let tiles=NSStackView(),title=inspectorHeading("Chart pages")
    private let navigation=NSSegmentedControl(images:[NSImage(systemSymbolName:"chevron.left",accessibilityDescription:"Previous pages")!,
                                                      NSImage(systemSymbolName:"chevron.right",accessibilityDescription:"Next pages")!],
                                              trackingMode:.momentary,target:nil,action:nil)
    private let thumbnails=NSCache<NSURL,ImportedPageThumbnail>(),loader=OperationQueue()
    private let open:(WorkFile)->Void
    private var pages=[(file:WorkFile,url:URL?)](),offset=0
    private let chunk=3

    init(open:@escaping(WorkFile)->Void) {
        self.open=open
        super.init(frame:.zero)
        orientation = .vertical;alignment = .leading;spacing=7
        navigation.target=self;navigation.action=#selector(advance)
        navigation.setAccessibilityLabel("Browse chart pages")
        navigation.setToolTip("Previous pages",forSegment:0);navigation.setToolTip("Next pages",forSegment:1)
        addArrangedSubview(workStack([title,navigation]))
        tiles.orientation = .horizontal;tiles.distribution = .fillEqually;tiles.spacing=10
        addArrangedSubview(tiles)
        tiles.widthAnchor.constraint(equalTo:widthAnchor).isActive=true
        thumbnails.totalCostLimit=8*1024*1024
        loader.maxConcurrentOperationCount=2;loader.qualityOfService = .userInitiated
    }
    required init?(coder:NSCoder){fatalError()}
    deinit{loader.cancelAllOperations()}
    func show(_ files:[WorkFile],work:OpenWork) {
        pages=files.map{($0,try? work.url($0))};offset=0;drawPages()
    }
    @objc private func advance(){
        offset=max(0,min(((pages.count-1)/chunk)*chunk,offset+(navigation.selectedSegment==0 ? -chunk:chunk)))
        drawPages()
    }
    private func drawPages() {
        loader.cancelAllOperations()
        for v in tiles.arrangedSubviews{v.removeFromSuperview()}
        tiles.isHidden=pages.isEmpty
        navigation.isHidden=pages.count<=chunk
        navigation.setEnabled(offset>0,forSegment:0)
        navigation.setEnabled(offset+chunk<pages.count,forSegment:1)
        let end=min(offset+chunk,pages.count)
        title.stringValue=pages.isEmpty ? "No matching TIFF pages" : pages.count<=chunk ? "Chart pages" : "Chart pages · \(offset+1)–\(end) of \(pages.count)"
        for i in offset..<end {
            let item=pages[i],tile=WorkButton("Page \(i+1)"){[open] in open(item.file)}
            tile.isBordered=false;tile.imagePosition = .imageAbove
            (tile.cell as? NSButtonCell)?.imageScaling = .scaleProportionallyDown
            tile.font = .preferredFont(forTextStyle:.callout);tile.toolTip=item.file.path
            tile.setAccessibilityLabel("Open page \(i+1), "+item.file.name)
            tile.image=NSImage(systemSymbolName:"doc",accessibilityDescription:nil)
            tile.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            tiles.addArrangedSubview(tile)
            tile.heightAnchor.constraint(equalToConstant:210).isActive=true
            loader.addOperation{[weak tile,thumbnails] in
                let pixels=item.url.flatMap{ImportedPageThumbnail.read($0,using:thumbnails,maxPixelSize:640)}
                DispatchQueue.main.async { [weak tile] in
                    guard let tile else{return}
                    guard let pixels else{tile.title="Page \(i+1) · Preview unavailable";return}
                    let scale=min(304/CGFloat(pixels.width),180/CGFloat(pixels.height))
                    tile.image=NSImage(cgImage:pixels,size:NSSize(width:CGFloat(pixels.width)*scale,height:CGFloat(pixels.height)*scale))
                }
            }
        }
    }
}

