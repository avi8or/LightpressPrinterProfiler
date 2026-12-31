import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ProfileTool:Int {
    case validate=6,refine=7
    var title:String {self == .validate ? "Validate":"Refine"}
    var purpose:String {self == .validate ? "validation":"refinement"}
    func unavailable(_ profile:CatalogProfile)->String? {
        if let issue=profile.fileIssue{return issue}
        if profile.purpose != "Printer output" {return "Choose a printer output profile."}
        if self == .refine,profile.space.trimmingCharacters(in:.whitespaces) != "RGB" {return "Choose an RGB printer profile for refinement."}
        return nil
    }
}

struct StageProfileRow:Identifiable {
    let profile:CatalogProfile
    let problem:String?
    var id:CatalogProfile.Identity {profile.identity}
    var detail:String {
        [ProfileBrowser.sourceLabel(profile),profile.url.lastPathComponent,profile.readingName].compactMap{$0}.joined(separator:" · ")
    }
    var label:String {[profile.name,detail,problem ?? profile.facts].joined(separator:", ")}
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
        let rows=StageProfileChooser.rows(tool:tool,profiles:local+search.installed,query:search.query)
        let available=rows.filter{$0.problem==nil},unavailable=rows.filter{$0.problem != nil}
        let selected=rows.first{$0.id==search.selection && $0.problem==nil}
        VStack(alignment:.leading,spacing:12) {
            Text("Choose a profile to "+tool.title.lowercased()).font(.title2.weight(.semibold))
            TextField("Search profiles by name, source, or color space",text:$search.query)
                .textFieldStyle(.roundedBorder).accessibilityLabel("Search profiles")
            List(selection:$search.selection){
                if !available.isEmpty {
                    Section("Available for "+tool.purpose){ForEach(available){profileRow($0)}}
                }
                if !unavailable.isEmpty {
                    Section("Unavailable for "+tool.purpose){ForEach(unavailable){profileRow($0)}}
                }
            }
            .accessibilityLabel("Profile catalog")
            .overlay {
                if rows.isEmpty {
                    VStack(spacing:6) {
                        if search.scanning {
                            ProgressView("Looking for profiles…").controlSize(.small)
                        } else if search.query.isEmpty {
                            Text("No printer profiles yet").font(.headline)
                            Text("Choose an ICC file to "+tool.title.lowercased()+" a printer profile.").foregroundStyle(.secondary)
                        } else {
                            Text("No matching profiles").font(.headline)
                            Button("Clear Search"){search.query=""}
                        }
                    }
                }
            }
            Divider()
            HStack {
                Button("Choose ICC File…",action:importFile)
                if search.scanning && !rows.isEmpty {ProgressView().controlSize(.small).accessibilityLabel("Looking for installed profiles")}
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
    private func profileRow(_ row:StageProfileRow)->some View {
        VStack(alignment:.leading,spacing:3){
            Text(row.profile.name).fontWeight(.medium).foregroundStyle(row.problem==nil ? Color.primary:Color.secondary)
            Text(row.detail).font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            if let problem=row.problem {
                Label(problem,systemImage:"exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal:false,vertical:true)
            }else{Text(row.profile.facts).font(.caption).foregroundStyle(.secondary)}
        }
        .padding(.vertical,3)
        .accessibilityElement(children:.ignore).accessibilityLabel(row.label)
        .help(row.label+"\n"+row.profile.url.path)
        .tag(row.id)
    }
}

enum StageProfileChooser {
    static func rows(tool:ProfileTool,profiles:[CatalogProfile],query:String)->[StageProfileRow] {
        let catalog=ProfileCatalog.ordered(ProfileCatalog.distinct(profiles))
        let rows=ProfileCatalog.matching(catalog,query).map{StageProfileRow(profile:$0,problem:tool.unavailable($0))}
        return rows.filter{$0.problem==nil}+rows.filter{$0.problem != nil}
    }

    static func present(tool:ProfileTool,local:[CatalogProfile],folders:[(label:String,url:URL)],in window:NSWindow,
                        select:@escaping(CatalogProfile)throws->Void,file:@escaping(URL)throws->CatalogProfile) {
        let sheet=NSWindow(contentRect:.zero,styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        sheet.title="Choose Profile"
        func end(){window.endSheet(sheet)}
        func choose(_ url:URL,entry:CatalogProfile?=nil) {
            do{
                let profile=try entry ?? file(url)
                try select(profile)
                end()
            }catch{
                let title="Couldn’t use “"+url.lastPathComponent+"” for "+tool.title+"."
                failureAlert(error,operation:title,at:url).beginSheetModal(for:sheet)
            }
        }
        func importFile(){
            let panel=NSOpenPanel();panel.title="Choose a printer profile";panel.prompt="Choose"
            panel.message="Choose an ICC or ICM printer profile."
            panel.allowedContentTypes=["icc","icm"].compactMap{UTType(filenameExtension:$0)}
            panel.beginSheetModal(for:sheet){result in
                guard result == .OK,let url=panel.url else{return}
                DispatchQueue.main.async{if window.attachedSheet===sheet {choose(url)}}
            }
        }
        sheet.contentViewController=NSHostingController(rootView:StageProfileList(tool:tool,local:local,folders:folders,select:{choose($0.url,entry:$0)},cancel:end,importFile:importFile,search:StageProfileSearch()))
        sheet.contentMinSize=NSSize(width:560,height:380)
        sheet.setContentSize(NSSize(width:620,height:470))
        window.beginSheet(sheet){_ in sheet.orderOut(nil);sheet.contentViewController=nil}
    }
}
