import SwiftUI

extension ProofTestSheetReview {
    static func open(in host:NSWindow) {
        let panel=NSOpenPanel()
        panel.title="Review Test Sheet";panel.prompt="Open Draft"
        panel.message="Choose the exported folder containing Sheet.json, the profile and the draft PDFs."
        panel.canChooseDirectories=true;panel.canChooseFiles=false;panel.allowsMultipleSelection=false
        panel.beginSheetModal(for:host){answer in
            guard answer == .OK,let folder=panel.url else{return}
            withFileOperation(in:host,title:"Checking the test sheet and printer profile…",work:{try Self(folder:folder)}){result in
                do{
                    let review=try result.get()
                    func show(){
                        let window=NSWindow(contentRect:.init(x:0,y:0,width:820,height:630),styleMask:[.titled,.resizable],backing:.buffered,defer:false)
                        window.title="Review Test Sheet"
                        window.contentViewController=NSHostingController(rootView:SheetReviewView(review:review,window:window))
                        host.beginSheet(window){_ in window.orderOut(nil);window.contentViewController=nil}
                    }
                    guard !review.damaged.isEmpty else{show();return}
                    let details=review.damaged.map{$0+" · "+(review.issues[$0] ?? "")}.joined(separator:"\n")
                    let alert=failureAlert(WorkError("These reviews will stay in place.\n\n"+details),operation:"Some reviews couldn’t be verified",at:folder)
                    let choice=review.latestFile.map{"Recover "+$0.lastPathComponent} ?? "Start a blank review"
                    alert.addButton(withTitle:choice);alert.addButton(withTitle:"Cancel")
                    alert.beginSheetModal(for:host){if $0 == .alertFirstButtonReturn {show()}}
                }catch{failureAlert(error,operation:"Couldn’t open the test sheet draft",at:folder).beginSheetModal(for:host)}
            }
        }
    }
}

private struct SheetReviewView:View {
    let window:NSWindow
    private var review:ProofTestSheetReview {editor.review}
    private final class Editor:ObservableObject {
        var review:ProofTestSheetReview
        private var baseline:ProofTestSheetReview.Record
        @Published var record:ProofTestSheetReview.Record
        var changed:Bool {record != baseline}
        init(_ value:ProofTestSheetReview){review=value;baseline=value.latest;record=value.latest}
        func reset(){baseline = .init();record=baseline}
    }
    @StateObject private var editor:Editor
    init(review:ProofTestSheetReview,window:NSWindow){
        self.window=window
        _editor=StateObject(wrappedValue:Editor(review))
    }
    private func load(){
        let panel=NSOpenPanel();panel.title="Import Independent Readings"
        panel.message="Choose your completed copy of Readings.tsv.\nThis replaces matching readings in this review and keeps older reviews intact."
        panel.directoryURL=review.folder;panel.allowsMultipleSelection=false
        panel.beginSheetModal(for:window){answer in
            guard answer == .OK,let file=panel.url else{return}
            let sheet=review
            withFileOperation(in:window,title:"Matching independent readings…",work:{
                try sheet.readings(from:String(contentsOf:file,encoding:.utf8))
            }){result in
                do{editor.record.merge(try result.get())}
                catch{failureAlert(error,operation:"Couldn’t import independent readings",at:file).beginSheetModal(for:window)}
            }
        }
    }
    private func leave(startNew:Bool){
        guard window.attachedSheet==nil else{return}
        window.makeFirstResponder(nil)
        func finish(){
            if startNew {editor.reset()}else{window.sheetParent?.endSheet(window)}
        }
        guard editor.changed else{finish();return}
        let alert=NSAlert()
        alert.messageText=startNew ? "Save this review before starting a new print?":"Discard changes to this review?"
        alert.informativeText=startNew ? "A new print starts with empty readings, notes, status and assessment. Saved reviews stay intact.":
            "You changed the current review. Discarding it leaves earlier reviews and the original TSV intact."
        let keep=alert.addButton(withTitle:"Keep Editing")
        alert.addButton(withTitle:startNew ? "Save and Start New Print":"Save Review")
        let discard=alert.addButton(withTitle:startNew ? "Start Without Saving":"Discard Changes")
        discard.hasDestructiveAction=true;discard.keyEquivalent=""
        // AppKit gives a default button only one key equivalent when the sheet becomes key.
        let panel=alert.window
        panel.defaultButtonCell=keep.cell as? NSButtonCell
        let escape=NSEvent.addLocalMonitorForEvents(matching:.keyDown){[weak panel,weak keep] event in
            guard let panel,event.window===panel,event.keyCode==53,
                  event.modifierFlags.intersection([.command,.option,.control,.shift]).isEmpty,let keep else{return event}
            keep.performClick(nil)
            return nil
        }
        alert.beginSheetModal(for:window){answer in
            if let escape {NSEvent.removeMonitor(escape)}
            switch answer {
            case .alertSecondButtonReturn:DispatchQueue.main.async{save(startNew:startNew)}
            case .alertThirdButtonReturn:finish()
            default:break
            }
        }
    }
    private func save(startNew:Bool){
        guard window.attachedSheet==nil else{return}
        window.makeFirstResponder(nil)
        let draft=editor.record,sheet=review
        withFileOperation(in:window,title:"Saving a new review…",work:{try sheet.save(draft)}){result in
            do{
                editor.review=try result.get()
                if startNew {editor.reset()}else{window.sheetParent?.endSheet(window)}
            }
            catch{failureAlert(error,operation:"Couldn’t save the test sheet review",at:review.folder).beginSheetModal(for:window)}
        }
    }

    var body:some View {
        let receipt=review.receipt,condition=receipt.condition
        VStack(alignment:.leading,spacing:12) {
            VStack(alignment:.leading,spacing:4) {
                Text("Proof \(receipt.side) · \(receipt.profileName)").font(.title2.weight(.semibold)).lineLimit(1)
                    .truncationMode(.middle).help(receipt.profileName).accessibilityAddTraits(.isHeader)
                Text("Chart \(receipt.chartID.uuidString.prefix(12)) · \(receipt.intent.rawValue) · BPC \(receipt.bpc ? "on":"off")")
                let settings=[condition.printer,condition.stock,condition.preset,condition.quality,condition.calibration].joined(separator:" · ")
                Text(settings).lineLimit(2).foregroundStyle(.secondary).help(settings)
                let basis=receipt.profileMeasurement?.basis ?? (condition.profileD50Confirmed==true ? "D50 · 1931 2° (confirmed)":"Unknown basis")
                let mode=review.profile.mode.isEmpty ? "Unknown mode":review.profile.mode
                let backing=review.profile.backing.isEmpty ? "Unknown backing":review.profile.backing+" backing"
                Text("Profile chart · "+[basis,mode,backing].joined(separator:" · ")).font(.callout).foregroundStyle(.secondary)
                if receipt.profileMeasurement?.standard==false {Text("The profile’s basis differs from D50 1931 2°. Prediction errors are unavailable.").font(.callout)}
            }.textSelection(.enabled)
            HStack(spacing:12){
                Text("Print "+String(editor.record.impression?.uuidString.prefix(8) ?? "")).monospacedDigit()
                Toggle("Submitted",isOn:$editor.record.submitted)
                Toggle("Printed",isOn:$editor.record.printed)
                Toggle("Measured",isOn:$editor.record.measured)
                Toggle("Reviewed",isOn:$editor.record.reviewed)
                Spacer()
                Button("New Print…"){leave(startNew:true)}
            }
            Divider()
            HStack{
                Text("Independent readings").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text("\(editor.record.readings.count) of \(review.entries.count*2) patches").monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Button("Merge TSV…",action:load)
            }
            Text("Use a copy of Readings.tsv for this print. Enter “yes” under Independent, then add absolute D50 Lab, mode, observer and backing. ΔE00 requires matching conditions.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:10){
                    ForEach(review.entries,id:\.left){entry in
                        row(entry)
                        Divider()
                    }
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
            Divider()
            HStack{
                Picker("Visual assessment",selection:$editor.record.appearance){
                    Text("Unassessed").tag("")
                    Text("Acceptable").tag("Acceptable")
                    Text("Needs adjustment").tag("Needs adjustment")
                }.fixedSize()
                TextField("Viewing light and notes",text:$editor.record.note)
            }
            HStack{
                Text("Save Review adds a dated copy to the draft folder.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel"){leave(startNew:false)}.keyboardShortcut(.cancelAction)
                Button("Save Review"){save(startNew:false)}.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }.padding(18).frame(minWidth:620,minHeight:450)
    }

    private func row(_ entry:ProofTestSheetReview.Entry)->some View {
        let readings=editor.record.readings,values=entry.metrics(editor.record,profile:review.profile)
        func metric(_ value:Double?)->String {value.map{String(format:"%.2f",$0)} ?? "—"}
        func patch(_ name:String,_ key:String,_ error:Double?)->some View {
            let reading=readings[key],condition=editor.record.conditions?[key] ?? .init()
            return VStack(alignment:.leading,spacing:3) {
                Text(name + (error == nil ? "" : "   "+metric(error)+" ΔE00")).fontWeight(.medium)
                    .accessibilityLabel(name+" prediction error, "+(error == nil ? "unavailable":metric(error)+" ΔE00"))
                Text(reading?.label ?? "No reading").foregroundStyle(.secondary).font(.callout)
                if reading != nil {
                    Text(condition.label).font(.caption)
                    if error==nil {Text(!condition.known || !review.profile.known ? "Unverified conditions":"Conditions differ").font(.caption).foregroundStyle(.secondary)}
                    Button("Clear"){editor.record.clear(key)}.controlSize(.small).accessibilityLabel("Clear "+name+" reading for "+entry.label(review.receipt.side))
                }
            }.frame(minWidth:135,maxWidth:.infinity,alignment:.leading)
        }
        return VStack(alignment:.leading,spacing:6){
            Text(entry.label(review.receipt.side)).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
            HStack(alignment:.top){
                VStack(alignment:.leading,spacing:3){
                    Text("Predicted Lab")
                    Text(entry.check.predictedAbsoluteD50.label).font(.callout).foregroundStyle(.secondary)
                }.frame(width:145,alignment:.leading)
                patch("Left",entry.left,values.left)
                patch("Right",entry.right,values.right)
                VStack(alignment:.leading){
                    Text("Spread   "+metric(values.spread)+(values.spread == nil ? "":" ΔE00"))
                    .accessibilityLabel("Repeat spread, "+(values.spread == nil ? "unavailable":metric(values.spread)+" ΔE00"))
                    if values.spread==nil,readings[entry.left] != nil,readings[entry.right] != nil {
                        Text("Different or unknown conditions").font(.caption).foregroundStyle(.secondary)
                    }
                }.frame(width:110,alignment:.leading)
            }.monospacedDigit()
        }
    }
}
