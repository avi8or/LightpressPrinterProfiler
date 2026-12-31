import AppKit

final class PatchSourceList:NSStackView,NSTableViewDataSource,NSTableViewDelegate {
    var edit:((PatchSource)->Void)?,remove:((PatchSource)->Void)?,show:((PatchSource?)->Void)?,changeCount:((Int)->Void)?
    private let disclosure=NSButton(),summary=label("",12),scroll=NSScrollView(),table=RowActionTable()
    private lazy var editButton=WorkButton("Edit…"){[weak self] in
        if let self,let item=self.editable {self.edit?(item)}
    }
    private lazy var removeButton=WorkButton("Remove"){[weak self] in
        if let self,let item=self.editable {self.remove?(item)}
    }
    private lazy var identify=WorkButton("Show patches"){[weak self] in self?.showSelected()}
    private lazy var actions=workStack([editButton,removeButton,NSView(),identify])
    private lazy var visibleHeight=scroll.heightAnchor.constraint(equalToConstant:0)
    private var items=[PatchSource](),generator="",count=0
    var compact=false {
        didSet {
            guard compact != oldValue else{return}
            sizeRows()
            if expanded {revealSelection()}
        }
    }
    private func sizeRows(){
        let padding:CGFloat=compact ? 10:16
        edgeInsets = .init(top:padding,left:16,bottom:padding,right:16)
        spacing=compact ? 6:8
        let height:CGFloat=compact ? 40:44
        if table.rowHeight != height {table.rowHeight=height}
        summary.isHidden=items.isEmpty || (compact && expanded)
        let limit=compact ? 2:3
        scroll.hasVerticalScroller=items.count+1>limit
        visibleHeight.constant=expanded ? table.rowHeight*CGFloat(min(limit,items.count+1)):0
    }
    var expanded:Bool {
        get{disclosure.state == .on}
        set{disclosure.state=newValue ? .on:.off;toggle()}
    }

    init(addSource:NSPopUpButton) {
        super.init(frame:.zero)
        orientation = .vertical;alignment = .width;detachesHiddenViews=true
        disclosure.setButtonType(.toggle);disclosure.isBordered=false
        disclosure.title="Sources";disclosure.alignment = .left;disclosure.contentTintColor = .labelColor
        disclosure.image=NSImage(systemSymbolName:"chevron.right",accessibilityDescription:nil)
        disclosure.alternateImage=NSImage(systemSymbolName:"chevron.down",accessibilityDescription:nil)
        disclosure.imagePosition = .imageLeading
        disclosure.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title3).pointSize,weight:.semibold)
        disclosure.target=self;disclosure.action=#selector(toggle)
        let header=workStack([disclosure,NSView(),addSource])
        summary.alignment = .left;summary.textColor = WorkspacePalette.paneCaption
        summary.lineBreakMode = .byTruncatingTail;summary.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        for button in [editButton,removeButton,identify] {
            button.controlSize = .small;button.font = .systemFont(ofSize:NSFont.smallSystemFontSize)
        }
        actions.spacing=5
        let col=NSTableColumn(identifier:.init("source"));col.minWidth=30
        table.addTableColumn(col);table.headerView=nil;table.style = .fullWidth;table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.allowsEmptySelection=false;table.allowsTypeSelect=true;table.setAccessibilityLabel("Patch sources")
        table.delegate=self;table.dataSource=self;table.target=self;table.doubleAction=#selector(showSelected)
        table.actionsForRow={[weak self] row in
            guard let self,row>0 || self.count>0 else{return []}
            let item=source(row)
            var actions:[NSMenuItem]=[RowCommand("Show patches"){[weak self] in self?.show?(item)}]
            if let item,item.kind != .frozen {
                actions.append(RowCommand("Edit…"){[weak self] in self?.edit?(item)})
                actions.append(RowCommand("Remove"){[weak self] in self?.remove?(item)})
            }
            return actions
        }
        scroll.autohidesScrollers=true;scroll.documentView=table
        for view in [header,summary,scroll,actions] as [NSView] {
            addArrangedSubview(view)
        }
        setCustomSpacing(3,after:header)
        visibleHeight.isActive=true
        setHuggingPriority(.required,for:.vertical)
        expanded=true
    }
    required init?(coder:NSCoder){fatalError()}

    func update(_ items:[PatchSource],generator:String,count:Int) {
        let prior=source(table.selectedRow)?.id,wasGenerator=table.selectedRow==0 && !self.items.isEmpty
        self.items=items;self.generator=generator;self.count=count
        let added=items.reduce(0){$0+$1.rows.count}
        let patches=added==1 ? "1 patch":"\(added.formatted()) patches"
        let sources=items.count==1 ? "1 source":"\(items.count.formatted()) sources"
        summary.stringValue="\(patches) added from \(sources)"
        summary.toolTip=summary.stringValue
        disclosure.setAccessibilityLabel(items.isEmpty ? "Sources":"Sources, "+summary.stringValue)
        toggle()
        table.reloadData()
        let row=items.isEmpty || wasGenerator ? 0:(items.firstIndex{$0.id==prior} ?? 0)+1
        table.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false)
        updateAction()
    }

    func revealLastSource() {
        expanded=true
        table.selectRowIndexes(IndexSet(integer:items.count),byExtendingSelection:false)
        revealSelection()
    }
    private func revealSelection() {
        // Wait for the expanded viewport to lay out before scrolling to the selection
        DispatchQueue.main.async { [weak self] in
            guard let self,expanded,table.selectedRow>=0 else{return}
            window?.layoutIfNeeded()
            table.scrollRowToVisible(table.selectedRow)
        }
    }

    @objc private func toggle() {
        scroll.isHidden = !expanded;actions.isHidden = !expanded || items.isEmpty
        sizeRows()
        disclosure.setAccessibilityExpanded(expanded)
    }
    private func source(_ row:Int)->PatchSource? {items.indices.contains(row-1) ? items[row-1]:nil}
    private var editable:PatchSource? {
        guard let item=source(table.selectedRow),item.kind != .frozen else{return nil}
        return item
    }
    private func description(_ row:Int)->String {
        let item=source(row),n=item?.rows.count ?? count
        return (item?.name ?? generator)+", "+(item?.description ?? "Generated")+", \(n.formatted()) "+(n==1 ? "patch":"patches")
    }
    private func updateAction() {
        identify.isEnabled=table.selectedRow>0 || table.selectedRow==0 && count>0
        editButton.isEnabled=editable != nil;removeButton.isEnabled=editable != nil
        let spoken=description(table.selectedRow)
        identify.setAccessibilityLabel("Show patches, "+spoken)
        editButton.setAccessibilityLabel("Edit, "+spoken)
        removeButton.setAccessibilityLabel("Remove, "+spoken)
    }
    @objc private func showSelected() {
        guard identify.isEnabled else{return}
        show?(source(table.selectedRow))
    }
    @objc private func propose(_ field:NSTextField) {
        let proposed=Int(field.stringValue.trimmingCharacters(in:.whitespaces))
        // Keep the accepted count visible until paper review succeeds
        field.integerValue=count
        if let proposed,proposed != count {changeCount?(proposed)}
    }
    func numberOfRows(in tableView:NSTableView)->Int {items.count+1}
    func tableViewSelectionDidChange(_ notification:Notification){updateAction()}
    func tableView(_ tableView:NSTableView,typeSelectStringFor column:NSTableColumn?,row:Int)->String? {source(row)?.name ?? generator}
    func tableView(_ tableView:NSTableView,didAdd rowView:NSTableRowView,forRow row:Int) {rowView.setAccessibilityLabel(description(row))}
    func tableView(_ tableView:NSTableView,viewFor column:NSTableColumn?,row:Int)->NSView? {
        let item=source(row),spoken=description(row),cell=NSTableCellView()
        let title=label(item?.name ?? generator,13,.medium),kind=label(item?.description ?? "Generated",12)
        title.lineBreakMode = .byTruncatingMiddle;kind.lineBreakMode = .byTruncatingTail
        kind.textColor = .secondaryLabelColor
        let quantity:NSControl
        if let item,item.kind != .frozen {
            let number=WorkButton(item.rows.count.formatted()){[weak self] in self?.edit?(item)}
            number.isBordered=false;number.contentTintColor = .controlAccentColor
            number.setAccessibilityLabel("Edit patch count, "+spoken);number.toolTip="Review the patches in "+item.name
            quantity=number
        }else if let item {
            quantity=label(item.rows.count.formatted())
        }else{
            let field=FormTextField(string:String(count))
            let format=NumberFormatter();format.minimum=0;format.maximum=100000;format.allowsFloats=false
            field.formatter=format;field.target=self;field.action=#selector(propose(_:))
            (field.cell as? NSTextFieldCell)?.sendsActionOnEndEditing=true
            field.setAccessibilityLabel("Generated patch count, "+spoken)
            field.toolTip="Edit the generated count to review a new total."
            quantity=field
        }
        quantity.alignment = .right;quantity.font = .monospacedDigitSystemFont(ofSize:13,weight:.regular)
        cell.textField=title;cell.toolTip=spoken
        for view in [title,kind,quantity] {cell.addSubview(view);view.translatesAutoresizingMaskIntoConstraints=false}
        for text in [title,kind] {
            text.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            text.leadingAnchor.constraint(equalTo:cell.leadingAnchor,constant:8).isActive=true
            text.trailingAnchor.constraint(equalTo:quantity.leadingAnchor,constant:-8).isActive=true
        }
        NSLayoutConstraint.activate([title.bottomAnchor.constraint(equalTo:cell.centerYAnchor,constant:-1),
            kind.topAnchor.constraint(equalTo:cell.centerYAnchor,constant:1),
            quantity.trailingAnchor.constraint(equalTo:cell.trailingAnchor,constant:-8),
            quantity.centerYAnchor.constraint(equalTo:cell.centerYAnchor),
            quantity.widthAnchor.constraint(equalToConstant:66)])
        return cell
    }
}
