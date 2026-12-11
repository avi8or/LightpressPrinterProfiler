import AppKit

final class GenerateWorkspace:NSView {
    private let modes:NSSegmentedControl
    private let header=NSStackView(),spacer=NSView(),body=NSView()
    private let actions:NSStackView
    private let makeDraft:()->NSView,makeHistory:()->NSView
    private let changeMode:(Bool)->Void
    private var draft:NSView?,history:NSView?

    init(count:Int,showHistory:Bool,generate:NSButton,edit:NSButton,makeDraft:@escaping()->NSView,
         makeHistory:@escaping()->NSView,changeMode:@escaping(Bool)->Void) {
        self.makeDraft=makeDraft;self.makeHistory=makeHistory;self.changeMode=changeMode
        modes=NSSegmentedControl(labels:["Current layout","Generated targets (\(count))"],trackingMode:.selectOne,target:nil,action:nil)
        actions=workStack([edit,generate])
        super.init(frame:.zero)
        modes.setAccessibilityLabel("Generate view");modes.target=self;modes.action=#selector(selectMode)
        modes.setEnabled(count>0,forSegment:1);modes.selectedSegment=count>0 && showHistory ? 1:0
        header.orientation = .horizontal;header.alignment = .centerY;header.spacing=10
        for item in [modes as NSView,spacer,actions] {header.addArrangedSubview(item)}
        spacer.setContentHuggingPriority(.init(1),for:.horizontal)
        let line=NSBox();line.boxType = .separator
        for item in [header,line,body] {item.translatesAutoresizingMaskIntoConstraints=false;addSubview(item)}
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo:leadingAnchor,constant:20),header.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-20),
            header.topAnchor.constraint(equalTo:topAnchor,constant:6),line.topAnchor.constraint(equalTo:header.bottomAnchor,constant:12),
            line.leadingAnchor.constraint(equalTo:leadingAnchor),line.trailingAnchor.constraint(equalTo:trailingAnchor),
            body.topAnchor.constraint(equalTo:line.bottomAnchor),body.leadingAnchor.constraint(equalTo:leadingAnchor),
            body.trailingAnchor.constraint(equalTo:trailingAnchor),body.bottomAnchor.constraint(equalTo:bottomAnchor)])
        showSelection()
    }
    required init?(coder:NSCoder){fatalError()}
    override func setFrameSize(_ newSize:NSSize) {
        super.setFrameSize(newSize)
        let compact=newSize.width<620
        guard compact != (header.orientation == .vertical) else{return}
        header.orientation=compact ? .vertical:.horizontal;header.alignment=compact ? .leading:.centerY
        spacer.isHidden=compact
    }
    @objc private func selectMode(){changeMode(modes.selectedSegment==1);showSelection()}
    private func showSelection(){
        let saved=modes.selectedSegment==1
        actions.isHidden=saved
        let selected:NSView
        if saved {
            let view=history ?? makeHistory();history=view;selected=view
        }else{
            let view=draft ?? makeDraft();draft=view;selected=view
        }
        guard selected.superview !== body else{return}
        body.subviews.forEach{$0.removeFromSuperview()}
        selected.translatesAutoresizingMaskIntoConstraints=false;body.addSubview(selected)
        NSLayoutConstraint.activate([selected.topAnchor.constraint(equalTo:body.topAnchor),selected.bottomAnchor.constraint(equalTo:body.bottomAnchor),
            selected.leadingAnchor.constraint(equalTo:body.leadingAnchor),selected.trailingAnchor.constraint(equalTo:body.trailingAnchor)])
    }

    static func draftViewport(_ proof:NSView)->NSScrollView {
        let scroll=NSScrollView(),document=WorkFlippedView()
        scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true;scroll.drawsBackground=false;scroll.documentView=document
        document.translatesAutoresizingMaskIntoConstraints=false;proof.translatesAutoresizingMaskIntoConstraints=false;document.addSubview(proof)
        let clip=scroll.contentView
        let fill=document.heightAnchor.constraint(equalTo:clip.heightAnchor);fill.priority = .defaultLow
        NSLayoutConstraint.activate([document.leadingAnchor.constraint(equalTo:clip.leadingAnchor),document.topAnchor.constraint(equalTo:clip.topAnchor),
            document.widthAnchor.constraint(equalTo:clip.widthAnchor),fill,proof.leadingAnchor.constraint(equalTo:document.leadingAnchor,constant:20),
            proof.trailingAnchor.constraint(equalTo:document.trailingAnchor,constant:-20),proof.topAnchor.constraint(equalTo:document.topAnchor,constant:16),
            document.bottomAnchor.constraint(greaterThanOrEqualTo:proof.bottomAnchor,constant:16)])
        (proof as? GenerationProofView)?.fitPreview(to:clip,verticalInsets:32)
        return scroll
    }
}
