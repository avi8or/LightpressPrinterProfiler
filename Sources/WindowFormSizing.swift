import AppKit

extension WorkGrid {
    func preferredViewport(maxRows:Int?=nil)->NSSize {
        tile()
        let count=min(rows.count,maxRows ?? rows.count)
        let columnInset=table.numberOfColumns>0 ? max(0,table.rect(ofColumn:0).minX):0
        let rowInset=rows.isEmpty ? 0:max(0,table.rect(ofRow:0).minY)
        let width=table.tableColumns.reduce(2*columnInset){$0+$1.width+table.intercellSpacing.width}
        let height=(table.headerView?.frame.height ?? 0)+2*rowInset+CGFloat(max(1,count))*(table.rowHeight+table.intercellSpacing.height)
        return NSScrollView.frameSize(forContentSize:NSSize(width:ceil(width),height:ceil(height)),
            horizontalScrollerClass:NSScroller.self,verticalScrollerClass:NSScroller.self,
            borderType:borderType,controlSize:.regular,scrollerStyle:scrollerStyle)
    }
}

private final class FormProblemNote:NSTextField {
    // The validator can retain its fields, so their callbacks capture the note weakly
    var problem:(()->String?)?
}

/// Only nil enables confirmation. An empty message waits silently. Call refresh after changes outside the watched fields.
func formGate(_ form:NSView,confirm:NSButton,watching fields:[LiveTextField],hint:String?=nil,problem:@escaping()->String?)->(view:NSView,refresh:()->Void) {
    let note=FormProblemNote(wrappingLabelWithString:""),font=NSFont.systemFont(ofSize:12)
    note.problem=problem;note.font=font
    note.maximumNumberOfLines=2
    // NSAlert measures its accessory before validation can reveal a second line
    if hint==nil {note.heightAnchor.constraint(equalToConstant:2*ceil(font.ascender-font.descender+font.leading)+2).isActive=true}
    note.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
    let both=workStack([form,note],vertical:true)
    for view in [form,note] {view.widthAnchor.constraint(equalTo:both.widthAnchor).isActive=true}
    let refresh={[weak confirm,weak note] in
        guard let note else{return}
        let found=note.problem?()
        let error=found?.isEmpty==false ? found:nil
        confirm?.isEnabled=found==nil;note.stringValue=error ?? hint ?? " "
        note.textColor=error==nil ? .secondaryLabelColor:.systemRed
        note.toolTip=error
        note.setAccessibilityLabel(error==nil && hint != nil ? "Hint":"Problem with this form")
        note.setAccessibilityValue(error ?? hint ?? "")
    }
    for field in fields {field.changed={_ in refresh()}}
    refresh();return (both,refresh)
}

final class LivePopUpButton:NSPopUpButton {
    var changed:(()->Void)? {didSet{target=self;action=#selector(choose)}}
    @objc private func choose(){changed?()}
}

extension NSAlert {
    func showLocations(_ locations:[(String,String)],relativeTo parent:NSWindow,detail:String?=nil) {
        let rows=workStack([],vertical:true)
        rows.spacing=4
        rows.edgeInsets = .init(top:4,left:6,bottom:0,right:6)
        for (title,path) in locations {
            let text=NSTextField(wrappingLabelWithString:path)
            text.font = .monospacedSystemFont(ofSize:12,weight:.regular)
            text.preferredMaxLayoutWidth=420;text.lineBreakMode = .byCharWrapping
            text.isSelectable=true;text.setAccessibilityLabel(title)
            let heading=inspectorHeading(title)
            heading.usesSingleLineMode=false;heading.lineBreakMode = .byWordWrapping
            heading.maximumNumberOfLines=0;heading.preferredMaxLayoutWidth=420
            rows.addArrangedSubview(heading)
            heading.widthAnchor.constraint(equalTo:rows.widthAnchor,constant:-12).isActive=true
            rows.addArrangedSubview(text)
            text.widthAnchor.constraint(equalTo:rows.widthAnchor,constant:-12).isActive=true
            rows.setCustomSpacing(12,after:text)
        }
        if let detail,!detail.isEmpty {
            let text=NSTextField(wrappingLabelWithString:detail)
            text.isSelectable=true;text.font = .preferredFont(forTextStyle:.callout)
            text.preferredMaxLayoutWidth=420
            rows.addArrangedSubview(inspectorHeading("Details"))
            rows.addArrangedSubview(text)
            text.widthAnchor.constraint(equalTo:rows.widthAnchor,constant:-12).isActive=true
        }
        fitAccessory(rows,relativeTo:parent,preferredWidth:420)
    }

    func fitAccessory(_ form:NSView,relativeTo parent:NSWindow,preferredWidth:CGFloat=0) {
        let available=parent.contentLayoutRect.size,screen=parent.screen?.visibleFrame.size ?? available
        let ideal=(form as? WorkGrid)?.preferredViewport() ?? form.fittingSize
        let width=max(1,min(max(preferredWidth,ceil(ideal.width)),min(available.width,screen.width)-48))
        // The alert’s native controls can reflow at the final width
        let measure=NSView(frame:NSRect(x:0,y:0,width:width,height:1))
        accessoryView=measure;layout()
        let limit=max(1,floor(min(available.height,screen.height)-12-(window.frame.height-measure.frame.height)))
        let widthConstraint=form.widthAnchor.constraint(equalToConstant:width)
        widthConstraint.isActive=true
        let fullHeight=ceil(form is WorkGrid ? ideal.height:form.fittingSize.height)
        let size=NSSize(width:width,height:min(fullHeight,limit))
        if fullHeight<=limit || form is NSScrollView {
            // NSAlert measures the accessory again on presentation. A lone editable field can then shrink to its bezel.
            form.frame=NSRect(origin:.zero,size:size);accessoryView=form
        }else{
            let scroll=NSScrollView(frame:NSRect(origin:.zero,size:size))
            scroll.hasVerticalScroller=true;scroll.drawsBackground=false
            scroll.tile()
            widthConstraint.constant=scroll.contentSize.width
            scroll.widthAnchor.constraint(equalToConstant:width).isActive=true
            // A flipped document keeps the first field visible when the sheet retiles
            let document=WorkFlippedView(frame:NSRect(x:0,y:0,width:scroll.contentSize.width,height:ceil(form.fittingSize.height)))
            document.autoresizingMask=[.width];form.frame=document.bounds;form.autoresizingMask=[.width]
            document.addSubview(form);scroll.documentView=document
            accessoryView=scroll
        }
    }
}
