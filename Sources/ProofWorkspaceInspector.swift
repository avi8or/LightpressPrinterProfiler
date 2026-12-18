import AppKit
import SwiftUI

final class ProofWorkspaceInspector {
    enum Tab: Int { case image, selection, profiles }
    private weak var pane: ContextInspector?
    private var previousTabs = ["Summary", "Files"]
    private var showingFiles = false
    private var source: URL?
    var reveal: (() -> ContextInspector?)?
    var selectionVisible: Bool { tab == .selection && pane?.view.window != nil && pane?.view.isHiddenOrHasHiddenAncestor == false }
    var tab: Tab? { pane.flatMap { Tab(rawValue: $0.tabs.selectedSegment) } }

    func leave() {
        if let pane, pane.tabTitles == Self.titles { pane.setTabs(previousTabs) }
        pane = nil
        source = nil
        showingFiles = false
    }

    private static let titles = ["Image", "Selection", "Profiles"]
    func attach(_ inspector: ContextInspector, artwork: URL?) {
        let switching = inspector !== pane
        if switching { leave() }
        pane = inspector
        let installing = inspector.tabTitles != Self.titles
        if installing {
            previousTabs = inspector.tabTitles
            inspector.setTabs(Self.titles)
        }
        if switching || installing || source != artwork {
            source = artwork
            showingFiles = false
            inspector.tabs.selectedSegment = (artwork == nil ? Tab.profiles : .image).rawValue
        }
        if tab != .profiles { showingFiles = false }
    }

    func show(_ section: Tab, files: Bool = false) {
        guard let pane = reveal?() ?? pane else { return }
        if pane.tabTitles != Self.titles { pane.refresh() }
        guard pane.tabTitles == Self.titles else { return }
        showingFiles = files
        pane.selectSection(section.rawValue)
    }

    func profiles(_ pane: ContextInspector, files: Bool) -> Bool {
        if files { showingFiles = true }
        let button = WorkButton(showingFiles ? "Back to Profiles" : "Show Files") { [weak self] in
            guard let self else { return }
            self.show(.profiles, files: !self.showingFiles)
        }
        button.bezelStyle = .inline
        pane.add(button)
        return showingFiles
    }

    func image(_ pane: ContextInspector, browser: ProfileBrowser) {
        let panel = ProofShiftInspector(model: browser.overlayControls, visible: browser.visibleProofSides.sorted(),
            analysis: { [weak browser] index in
                guard let browser else{return nil}
                return browser.showingHighlights ? browser.analysisMap(index):browser.highlightMap(at:index)
            }, status: { [weak browser] index in
                guard let browser else{return nil}
                if !browser.showingHighlights || browser.overlayControls.metric == .shift {return browser.highlightStatus(at:index)}
                return browser.overlayControls.available ? nil:browser.overlayControls.result
            }, showingHighlights: browser.showingHighlights)
        let host = ProofShiftHost(rootView: panel)
        host.sizingOptions = [.intrinsicContentSize]
        host.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pane.add(host, full: true)
        let inspect = WorkButton("Inspect Detail") { [weak browser] in browser?.details.inspectCenter() }
        inspect.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: nil)
        inspect.imagePosition = .imageLeading
        pane.add(inspect, full: true)
    }

    func selection(_ pane: ContextInspector, details: ProofDetails, hasLine: Bool, transition: @escaping () -> Void) {
        pane.add(details.panel, full: true)
        if hasLine {
            let item = WorkButton("Inspect Sample Predictions…", transition)
            item.toolTip = "Compare consecutive samples along the selected line."
            pane.add(item, full: true)
        }
    }
}

final class ProofNavigation {
    private var saved: [(NSSplitViewItem, Bool)] = []
    var items: (() -> [NSSplitViewItem])?
    var focused: Bool { !saved.isEmpty }
    func toggle() {
        if focused { restore(animated: true); return }
        saved = (items?() ?? []).filter(\.canCollapse).map { ($0, $0.isCollapsed) }
        for (item, collapsed) in saved where !collapsed { item.toggleFromEdge() }
    }
    func restore(animated: Bool = false) {
        let previous = saved
        saved = []
        for (item, collapsed) in previous where item.isCollapsed != collapsed {
            if animated { item.toggleFromEdge() } else { item.isCollapsed = collapsed }
        }
    }
}

enum ProofWorkspaceRecovery {
    static func view(for error: Error, workspace: ProofWorkspace, reopen: @escaping () -> Void) -> NSView {
        let message = NSTextField(wrappingLabelWithString: failureDetail(error, at: workspace.folder))
        message.isSelectable = true
        message.widthAnchor.constraint(lessThanOrEqualToConstant: 320).isActive = true
        message.alignment = .center
        let content = workStack([inspectorHeading("Can’t open the saved proof"), message], vertical: true)
        content.alignment = .centerX
        if let mismatch = error as? ProofScopeArchive.AssetMismatch {
            let asset = mismatch.asset
            content.addArrangedSubview(WorkButton("Relink…") { [weak content] in
                guard let window = content?.window else { return }
                let panel = NSOpenPanel()
                panel.title = "Relink " + asset.name
                panel.prompt = "Relink"
                panel.message = "Choose the original file or an identical copy to reopen this proof."
                panel.beginSheetModal(for: window) { response in
                    guard response == .OK, let url = panel.url else { return }
                    withFileOperation(in: window, title: "Checking the original file…", work: {
                        try workspace.verify()
                        try asset.relink(from: url, in: ProofScopeArchive.folder(workspace.folder))
                    }) { result in
                        do { try result.get(); reopen() }
                        catch { failureAlert(error, operation: "Couldn’t relink “"+asset.name+"”", at: url).beginSheetModal(for: window) }
                    }
                }
            })
        }
        content.addArrangedSubview(WorkButton("Try Again", reopen))
        return content
    }
}
