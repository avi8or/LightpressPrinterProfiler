import AppKit
import UniformTypeIdentifiers

struct ExternalInputIdentity:Codable,Equatable {
    let sha256:String
    static func capture(_ url:URL)throws->Self { Self(sha256:try OpenWork.stream(url).digest) }
    func verify(_ url:URL)throws {
        guard try Self.capture(url)==self else{
            throw WorkError("This file differs from the original. Use “Locate…” for the original or “Choose…” to replace it.")
        }
    }
}

final class ExternalInputRow:NSStackView {
    private enum Status {case empty,checking,available,missing,changed}
    private var path:String,identity:ExternalInputIdentity?,request:UUID?,status=Status.empty
    private let title:String,extensions:[String],validate:(URL)throws->Void,changed:(URL,ExternalInputIdentity)throws->URL
    private let cleared:(()throws->Void)?,copyTo:(()throws->URL)?
    private let name=NSTextField(wrappingLabelWithString:"")
    private lazy var choose=WorkButton("Choose…"){[weak self] in self?.pick(locate:false)}
    private lazy var action=WorkButton(""){[weak self] in
        guard let self else{return}
        if status == .available{refresh(reveal:true)}else{pick(locate:true)}
    }
    private lazy var clear=WorkButton("Clear"){[weak self] in
        guard let self else{return}
        do{try cleared?();update(path:"",identity:nil)}catch{show(error)}
    }
    init(path:String,identity:ExternalInputIdentity?,title:String,extensions:[String],validate:@escaping(URL)throws->Void,
         copyTo:(()throws->URL)?=nil,changed:@escaping(URL,ExternalInputIdentity)throws->URL,cleared:(()throws->Void)?=nil) {
        self.path=path;self.identity=identity;self.title=title;self.extensions=extensions;self.validate=validate;self.copyTo=copyTo;self.changed=changed;self.cleared=cleared
        super.init(frame:.zero)
        orientation = .vertical;alignment = .leading;spacing=5;detachesHiddenViews=true
        clear.isBordered=false
        let buttons=workStack([choose,action,clear]);buttons.detachesHiddenViews=true
        name.lineBreakMode = .byTruncatingMiddle;name.maximumNumberOfLines=1
        addArrangedSubview(name);addArrangedSubview(buttons);refresh()
    }
    required init?(coder:NSCoder){fatalError()}
    func update(path:String,identity:ExternalInputIdentity?){request=nil;self.path=path;self.identity=identity;refresh()}
    func chooseReplacement(){pick(locate:false)}
    private func display(_ next:Status,path shown:String) {
        status=next
        let prefix:String
        switch next{case .checking:prefix="Checking… ";case .missing:prefix="Missing · ";case .changed:prefix="Changed · ";default:prefix=""}
        name.isHidden=next == .empty;name.stringValue=prefix+(shown as NSString).lastPathComponent
        name.toolTip=shown;name.setAccessibilityLabel(title+" "+name.stringValue)
        name.textColor=next == .changed || next == .missing ? .systemOrange:.labelColor
        action.title=next == .available ? "Show in Finder":"Locate…";action.isHidden=next == .empty || next == .checking
        choose.setAccessibilityLabel("Choose "+title);action.setAccessibilityLabel(action.title+" · "+title)
        clear.isHidden=shown.isEmpty || cleared==nil;clear.setAccessibilityLabel("Clear "+title)
        if window != nil{NSAccessibility.post(element:name,notification:.valueChanged)}
    }
    private func start(_ url:URL)->UUID{let token=UUID();request=token;display(.checking,path:url.path);return token}
    func refresh(){refresh(reveal:false)}
    private func refresh(reveal:Bool){
        guard request==nil else{return}
        guard !path.isEmpty else{display(.empty,path:"");return}
        let url=URL(fileURLWithPath:path),expected=identity,token=start(url)
        DispatchQueue.global(qos:.userInitiated).async{[weak self] in
            let checked:Status
            if !FileManager.default.isReadableFile(atPath:url.path){checked = .missing}
            else if let expected{
                if let found=try? ExternalInputIdentity.capture(url){checked = found==expected ? .available:.changed}
                else{checked = .missing}
            }else{checked = .available}
            DispatchQueue.main.async{[weak self] in
                guard let self,request==token else{return}
                request=nil;display(checked,path:url.path)
                if reveal {
                    if checked == .available{NSWorkspace.shared.activateFileViewerSelecting([url])}else{pick(locate:true)}
                }
            }
        }
    }
    private func show(_ error:Error,at url:URL?=nil){if let window{failureAlert(error,operation:"Couldn’t update “"+title+"”",at:url).beginSheetModal(for:window)}}
    private func pick(locate:Bool){
        guard let window else{return}
        let folder:URL?
        do{folder=try copyTo?()}catch{show(error);return}
        let token=UUID();request=token
        let panel=NSOpenPanel();panel.prompt=locate ? "Locate":"Choose";panel.message=(locate ? "Locate ":"Choose ")+title+"."
        panel.allowedContentTypes=extensions.compactMap{UTType(filenameExtension:$0)}
        panel.beginSheetModal(for:window){[weak self] response in
            guard let self,request==token else{return}
            request=nil
            guard response == .OK,let url=panel.url else{refresh();return}
            do {guard try copyTo?()==folder else{refresh();return}}
            catch {refresh();show(error,at:url);return}
            selectFile(url,locate:locate)
        }
    }

    // A replacement can occupy the canceled copy’s path before asynchronous cleanup runs
    private struct Selection {
        let url:URL,identity:ExternalInputIdentity,copy:FileHandle?
        func discard(){
            guard let copy else{return}
            DispatchQueue.global(qos:.utility).async{
                var held=stat(),current=stat()
                guard fstat(copy.fileDescriptor,&held)==0,lstat(url.path,&current)==0,held.st_dev==current.st_dev,held.st_ino==current.st_ino else{return}
                if unlink(url.path)==0 {_ = rmdir(url.deletingLastPathComponent().path)}
            }
        }
    }
    func selectFile(_ url:URL,locate:Bool){
        let folder:URL?
        do{folder=try copyTo?()}catch{show(error);return}
        let token=start(url),expected=identity,validate=self.validate
        let parent=window,hadWindow=window != nil
        DispatchQueue.global(qos:.userInitiated).async{[weak self,weak parent] in
            let result=Result{()throws->Selection in
                try validate(url)
                let found=try ExternalInputIdentity.capture(url)
                if locate,let expected,expected != found{throw WorkError("The selected file differs from the original. Use “Locate…” to find the original or “Choose…” to replace it.")}
                let source=url.resolvingSymlinksInPath()
                let stored=try folder.map{try ProjectFolderExport.keepCurve(source,in:$0,identity:found)} ?? url
                let copy=folder != nil && stored.standardizedFileURL != source.standardizedFileURL ? try FileHandle(forReadingFrom:stored):nil
                return Selection(url:stored,identity:found,copy:copy)
            }
            DispatchQueue.main.async{[weak self,weak parent] in
                guard let self,request==token else{(try? result.get())?.discard();return}
                func current()->Bool {
                    guard self.request==token else{return false}
                    if hadWindow {guard let parent,self.window===parent,parent.isOpen else{return false}}
                    return (try? self.copyTo?())==folder
                }
                func restore(){if self.request==token{self.request=nil;self.refresh()}}
                guard current() else{(try? result.get())?.discard();restore();return}
                do{
                    let selection=try result.get()
                    func commit(_ use:Bool){
                        guard use,current() else{selection.discard();restore();return}
                        do{
                            let stored=try self.changed(selection.url,selection.identity)
                            guard self.request==token else{return}
                            self.request=nil;self.path=stored.path;self.identity=selection.identity;self.display(.available,path:stored.path)
                        }catch{selection.discard();restore();self.show(error,at:url)}
                    }
                    if locate,expected==nil,let parent{
                        let alert=NSAlert();alert.messageText="Use this file for “"+self.title+"”?"
                        alert.informativeText="Only the file path was saved. The format matches, but Lightpress can’t confirm this is the original file."
                        alert.addButton(withTitle:"Use File");alert.addButton(withTitle:"Cancel")
                        alert.beginSheetModal(for:parent){commit($0 == .alertFirstButtonReturn)}
                    }else{commit(true)}
                }catch{restore();show(error,at:url)}
            }
        }
    }
}
