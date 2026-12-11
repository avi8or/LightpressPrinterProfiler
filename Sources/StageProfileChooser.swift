import AppKit
import SwiftUI

enum ProfileTool:Int {
    case validate=6,refine=7
    var title:String {self == .validate ? "Validate":"Refine"}
    func unavailable(_ profile:CatalogProfile)->String? {
        if let issue=profile.fileIssue{return issue}
        if profile.purpose != "Printer output" {return "Requires a printer output profile."}
        if self == .refine,profile.space.trimmingCharacters(in:.whitespaces) != "RGB" {return "Refinement charts use printer RGB."}
        return nil
    }
}

private struct StageProfileRow:Identifiable {
    let profile:CatalogProfile
    struct ID:Hashable {let url:URL,occurrence:UUID?,origin:String}
    var id:ID {ID(url:profile.url,occurrence:profile.occurrence,origin:profile.origin)}
}

private final class StageProfileSearch:ObservableObject {
    @Published var installed=[CatalogProfile]()
    @Published var scanning=true
    @Published var query=""
    @Published var selection:StageProfileRow.ID?
}

private struct StageProfileList:View {
    let tool:ProfileTool
    let local:[CatalogProfile],folders:[(label:String,url:URL)]
    let select:(CatalogProfile)->Void,cancel:()->Void,importFile:()->Void
    @ObservedObject var search:StageProfileSearch
    var body:some View {
        let ordered=ProfileCatalog.ordered(ProfileCatalog.distinct(local+search.installed))
        let catalog=ordered.filter{tool.unavailable($0)==nil}+ordered.filter{tool.unavailable($0) != nil}
        let rows=ProfileCatalog.matching(catalog,search.query).map{StageProfileRow(profile:$0)}
        let selected=rows.first{$0.id==search.selection && tool.unavailable($0.profile)==nil}
        VStack(alignment:.leading,spacing:12) {
            Text("Choose a profile to "+tool.title.lowercased()).font(.title2.weight(.semibold))
            TextField("Search profiles by name, source, or color space",text:$search.query)
                .textFieldStyle(.roundedBorder).accessibilityLabel("Search profiles")
            List(rows,selection:$search.selection){row in
                HStack {
                    VStack(alignment:.leading,spacing:2){
                        Text(row.profile.name)
                        Text(tool.unavailable(row.profile) ?? row.profile.facts).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(row.profile.origin).font(.caption).foregroundStyle(.secondary)
                }
                .tag(row.id)
            }
            .accessibilityLabel("Profile catalog")
            if rows.isEmpty {Text(search.scanning ? "Looking for profiles…":"No matching profiles.").foregroundStyle(.secondary)}
            HStack {
                Button("Choose ICC File…",action:importFile)
                if search.scanning {ProgressView().controlSize(.small).accessibilityLabel("Looking for installed profiles")}
                Spacer()
                Button("Cancel",action:cancel).keyboardShortcut(.cancelAction)
                Button("Use Profile"){if let selected {select(selected.profile)}}.disabled(selected==nil).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(minWidth:560,minHeight:380)
        .task {
            let found=await Task.detached(priority:.userInitiated){ProfileCatalog.scan(folders)}.value
            guard !Task.isCancelled else{return}
            search.installed=found;search.scanning=false
        }
    }
}

enum StageProfileChooser {
    static func present(tool:ProfileTool,local:[CatalogProfile],folders:[(label:String,url:URL)],in window:NSWindow,select:@escaping(CatalogProfile)->Void,file:@escaping()->Void) {
        let sheet=NSWindow(contentRect:NSRect(x:0,y:0,width:620,height:470),styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        sheet.title="Choose Profile";sheet.minSize=NSSize(width:560,height:380)
        func end(){window.endSheet(sheet)}
        sheet.contentViewController=NSHostingController(rootView:StageProfileList(tool:tool,local:local,folders:folders,select:{entry in end();select(entry)},cancel:end,importFile:{end();file()},search:StageProfileSearch()))
        window.beginSheet(sheet){_ in sheet.orderOut(nil);sheet.contentViewController=nil}
    }
}
