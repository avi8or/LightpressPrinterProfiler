import AppKit
import CryptoKit
import UniformTypeIdentifiers

struct WantedChartRow:Equatable {
    let color:WantedColor,rgb:[Double],printable:Lab,difference:Double
    var source:WantedChart.Profile?
}

enum WantedChart {
    static let changedProfile="This profile changed. Choose the original profile or select the replacement explicitly."
    struct Profile:Equatable {
        let bytes:Data,digest:String,deviceClass:String
        var accepted=false
        func printer()throws->WorkICC {
            let icc=try WorkICC(data:bytes,fallbackName:"Printer")
            if !accepted {try icc.requireRGBChart()}
            return icc
        }
    }
    /// Converts D50 Lab to RGB in 0...1 using xicclu intent `a` (absolute), `r` (relative) or `p` (perceptual)
    static func recipes(_ labs:[Lab],profile:URL,intent:String="a",job:TaskJournal?=nil)throws->[[Double]] {
        if job?.cancellation?.isCancelled==true {throw CancellationError()}
        guard !labs.isEmpty else{return []}
        let task=Process()
        let input=FileManager.default.temporaryDirectory.appendingPathComponent("lightpress-xicclu-"+UUID().uuidString)
        try Data(labs.map{String(format:"%.6f %.6f %.6f\n",$0.l,$0.a,$0.b)}.joined().utf8).write(to:input,options:.withoutOverwriting)
        defer{try? FileManager.default.removeItem(at:input)}
        let handle=try FileHandle(forReadingFrom:input);defer{try? handle.close()}
        task.executableURL=try argyllTool("xicclu");task.arguments=["-fb","-i"+intent,"-pl",profile.path]
        task.standardInput=handle
        job?.phase("Converting wanted colors to RGB")
        job?.append("xicclu -fb -i"+intent+" -pl\n")
        var pending="",found=[[Double]]()
        func receive(_ chunk:String) {
            let lines=(pending+chunk).split(omittingEmptySubsequences:false,whereSeparator:\.isNewline)
            pending=String(lines.last ?? "")
            for line in lines.dropLast() {
                // A clipped xicclu result can include a suffix after [RGB]
                guard let end=line.range(of:" [RGB]"),let arrow=line[..<end.lowerBound].range(of:"-> ",options:.backwards) else{continue}
                let values=line[arrow.upperBound..<end.lowerBound].split(separator:" ").compactMap{Double($0)}
                if values.count==3,values.allSatisfy(\.isFinite) {found.append(values.map{min(1,max(0,$0))})}
            }
            if !found.isEmpty {job?.phase("Converted \(found.count) of \(labs.count) wanted colors")}
        }
        let log=try TaskProcess.capture(task,progress:job?.cancellation,output:receive,diagnostics:{job?.append($0)})
        receive("\n")
        guard task.terminationStatus==0 else{
            throw WorkError(ArgyllFailure.message(task,output:log.diagnostics+"\n"+log.output))
        }
        guard found.count==labs.count else{
            throw WorkError("ArgyllCMS xicclu returned \(found.count) usable RGB results for \(labs.count) colors. Check the RGB printer profile and retry the lookup.")
        }
        return found
    }
    static func lookup(_ colors:[WantedColor],profile:URL,expectedDigest:String?=nil,job:TaskJournal?=nil)throws->[WantedChartRow] {
        guard !colors.isEmpty else{return []}
        if job?.cancellation?.isCancelled==true {throw CancellationError()}
        guard colors.allSatisfy(\.compatible) else{throw WorkError(WantedColor.referenceRequired)}
        let bytes=try Data(contentsOf:profile)
        if let expectedDigest,expectedDigest != SHA256.hash(data:bytes).map({String(format:"%02x",$0)}).joined() {
            throw WorkError(changedProfile)
        }
        let icc=try WorkICC(data:bytes,fallbackName:profile.lastPathComponent)
        guard icc.space=="RGB " else{throw WorkError("“\(icc.name)” isn’t an RGB profile. Choose an RGB printer profile for this chart.")}
        let source=Profile(bytes:bytes,digest:icc.digest,deviceClass:icc.purpose)
        let snapshot=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".icc")
        try bytes.write(to:snapshot,options:.withoutOverwriting)
        defer{try? FileManager.default.removeItem(at:snapshot)}
        let rgb=try recipes(colors.map(\.lab),profile:snapshot,job:job)
        if job?.cancellation?.isCancelled==true {throw CancellationError()}
        job?.phase("Predicting printed colors")
        let printed=try icc.predict(rgb.flatMap{$0}.map(Float.init),absolute:true)
        return zip(colors,zip(rgb,printed)).map{WantedChartRow(color:$0,rgb:$1.0,printable:$1.1,difference:workDE00($0.lab,$1.1),source:source)}
    }
    static func delivered(_ rows:[WantedChartRow],encoding:TargetEncoding,profile:WorkICC)throws->[WantedChartRow] {
        guard !rows.isEmpty,rows.allSatisfy({row in
            guard let source=row.source else{return false}
            return source.digest==profile.digest && (source.deviceClass=="Printer output" || source.accepted)
        }) else{throw WorkError("The printer profile changed or needs confirmation. Look up the wanted colors again.")}
        let device=rows.map{encoding.delivered($0.rgb)}
        let printed=try profile.predict(device.flatMap{$0}.map(Float.init),absolute:true)
        return zip(rows,zip(device,printed)).map{row,result in
            WantedChartRow(color:row.color,rgb:result.0,printable:result.1,difference:workDE00(row.color.lab,result.1),source:row.source)
        }
    }
    /// Wanted colors are verification aims and stay out of the fit
    static func target(_ rows:[WantedChartRow],encoding:TargetEncoding,profileSHA256:String?)->SupplementalTarget {
        SupplementalTarget(purpose:.verification,profileSHA256:profileSHA256,fitSHA256:nil,patches:rows.map{
            .init(rgb:encoding.delivered($0.rgb),role:"validation",name:$0.color.name,wanted:$0.color.lab,condition:$0.color.condition,suppliedByArtist:$0.color.suppliedByArtist)
        })
    }
}

struct FilePrint {
    static let spaces:[(name:String,space:CFString)]=[("sRGB",CGColorSpace.sRGB),("Adobe RGB (1998)",CGColorSpace.adobeRGB1998),("Display P3",CGColorSpace.displayP3),("ProPhoto RGB",CGColorSpace.rommrgb)]
    private let transform:ProofDeviceTransform,printer:WorkICC
    init(space:CFString,printer:WorkICC,intent:ProofIntent,bpc:Bool)throws {
        guard let data=CGColorSpace(name:space)?.copyICCData() else{throw WorkError("ColorSync couldn’t load the selected working space. Choose another RGB space.")}
        transform=try ProofDeviceTransform(source:WorkICC(data:data as Data,fallbackName:"Working space"),printer:printer,intent:intent,bpc:bpc);self.printer=printer
    }
    /// Predicts absolute D50 Lab from normalized file RGB
    func printed(_ rgb:[[Double]])throws->[Lab] {
        guard !rgb.isEmpty else{return []}
        return try printer.predict(try transform.recipes(rgb.flatMap{$0}.map(Float.init)).map{Float($0)/65535},absolute:true)
    }
    /// Searches for file RGB near the predicted patch in ΔE*ab. The sheet reports ΔE00 against the original aim.
    func nearest(to wanted:[Lab],cancelled:()->Bool={false})throws->[(rgb:[Double],printed:Lab)] {
        guard !wanted.isEmpty else{return []}
        if cancelled(){throw CancellationError()}
        let side=17,starts=4,grid=(0..<side*side*side).map{i in [i%side,i/side%side,i/(side*side)].map{Double($0)/Double(side-1)}},seen=try printed(grid)
        var best=try wanted.flatMap{lab->[(rgb:[Double],printed:Lab,distance:Double)] in
            if cancelled(){throw CancellationError()}
            let distances=seen.map{$0.distance(lab)}
            return distances.indices.sorted{distances[$0]<distances[$1]}.prefix(starts).map{(grid[$0],seen[$0],distances[$0])}
        }
        let moves=(0..<27).filter{$0 != 13}.map{[$0%3-1,$0/3%3-1,$0/9-1].map(Double.init)}
        var step=0.5/Double(side-1),rounds=0
        while step>=1.0/2048,rounds<400 {
            if cancelled(){throw CancellationError()}
            rounds+=1
            let tries=best.flatMap{found in moves.map{move in zip(found.rgb,move).map{min(1,max(0,$0+$1*step))}}}
            var prints=[Lab]()
            for start in stride(from:0,to:tries.count,by:2048) {
                if cancelled(){throw CancellationError()}
                prints+=try printed(Array(tries[start..<min(start+2048,tries.count)]))
            }
            var moved=false
            for index in best.indices {
                for move in moves.indices {
                    let distance=prints[index*moves.count+move].distance(wanted[index/starts])
                    if distance<best[index].distance-1e-6 {best[index]=(tries[index*moves.count+move],prints[index*moves.count+move],distance);moved=true}
                }
            }
            if !moved {step/=2}
        }
        return wanted.indices.map{colour in
            let found=best[colour*starts..<(colour+1)*starts].min{$0.distance<$1.distance}!
            return (found.rgb,found.printed)
        }
    }
}

final class WantedChartForm:NSObject {
    let spaceMenu=NSPopUpButton(frame:.zero,pullsDown:false),intentMenu=NSPopUpButton(frame:.zero,pullsDown:false)
    let compensation=NSButton(checkboxWithTitle:"Black point compensation",target:nil,action:nil)
    let colorMenu=NSPopUpButton(frame:.zero,pullsDown:false),now=["R","G","B"].map{channel in let field=FormTextField(string:"");field.setAccessibilityLabel("Your file’s "+channel+" value, 0 to 255");return field}
    private(set) var fileGrid:WorkGrid?,nearest=[(rgb:[Double],printed:Lab)]()
    // Store normalized channels even though the fields use a 0 to 255 scale
    private(set) var held=[String:[Double]]()
    private var drafts=[String:[String]](),currentName=""
    private let entryProblem=NSTextField(wrappingLabelWithString:"")
    private let fileBox=NSView()
    static let fileColumns=["Wanted color","Nearest RGB","Predicted Lab","ΔE00","Your RGB","Your print Lab","Your ΔE00"]
    let sheet=NSWindow(contentRect:.zero,styleMask:[.titled],backing:.buffered,defer:true)
    let profileMenu=NSPopUpButton(frame:.zero,pullsDown:false),problem=NSTextField(wrappingLabelWithString:"")
    let activity=NSProgressIndicator()
    private lazy var notice=workStack([activity,problem])
    private(set) var grid:WorkGrid?,rows=[WantedChartRow](),profile:URL?
    private weak var profileItem:NSMenuItem?
    private var manualDigests=[URL:String]()
    private var expectedDigest:String? {
        if let entry=profileItem?.representedObject as? CatalogProfile {return entry.digest}
        return profile.flatMap{manualDigests[$0]}
    }
    private var profileJob:TaskJournal?,fileRequest=UUID()
    private weak var lastLookup:TaskJournal?
    private var search:Progress?,pending=[WantedChartRow]()
    lazy var loadProfile:([WantedColor],URL,@escaping(Result<[WantedChartRow],Error>)->Void)->Void={[weak self] colors,url,deliver in
        let job=self?.profileJob,expected=self?.expectedDigest
        DispatchQueue.global(qos:.userInitiated).async {
            let result=Result{try WantedChart.lookup(colors,profile:url,expectedDigest:expected,job:job)}
            DispatchQueue.main.async {deliver(result)}
        }
    }
    private var fileKey:String?,fileTransform:FilePrint?
    private(set) var loadingProfile=false,loadingFile=false
    private lazy var retry=WorkButton("Retry"){[weak self] in
        guard let self,let item=profileItem else{return}
        if rows.isEmpty {choose(item);return}
        guard let profile,let expectedDigest,(try? ExternalInputIdentity.capture(profile).sha256)==expectedDigest else{
            show([]);message(WantedChart.changedProfile,error:true);return
        }
        fileKey=nil;showFile()
    }
    private(set) lazy var cancel=WorkButton("Cancel"){[weak self] in self?.close()}
    private(set) lazy var acceptProfile:WorkButton=WorkButton("Use as Printer Profile"){[weak self] in
        guard let self,!self.pending.isEmpty else{return}
        let found=self.pending.map{row in var copy=row;copy.source?.accepted=true;return copy}
        self.pending=[];self.acceptProfile.isHidden=true
        self.message(nil);self.show(found)
    }
    private(set) lazy var done=WorkButton("Lay Out Chart…"){[weak self] in
        guard let self,let profile=self.profile,let source=self.rows.first?.source else{return}
        guard (try? ExternalInputIdentity.capture(profile).sha256)==source.digest else{
            self.show([]);self.message(WantedChart.changedProfile,error:true);return
        }
        self.close();self.submit(profile,self.rows)
    }
    private var width:NSLayoutConstraint?
    private let colors:[WantedColor],submit:(URL,[WantedChartRow])->Void,tableBox=NSView()
    static let columns=["Wanted color","Wanted L* a* b*","Absolute colorimetric L* a* b*","ΔE00","Printer RGB (%)"]

    init(colors:[WantedColor],profiles:[CatalogProfile],submit:@escaping(URL,[WantedChartRow])->Void) {
        self.colors=colors;self.submit=submit
        super.init()
        let heading=inspectorHeading("New chart from wanted colors")
        heading.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title2).pointSize,weight:.semibold)
        let offered=profiles.filter{$0.space=="RGB " && $0.purpose=="Printer output"}.sorted{$0.name.lowercased()<$1.name.lowercased()}
        profileMenu.cell?.lineBreakMode = .byTruncatingMiddle
        profileMenu.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        profileMenu.addItem(withTitle:"No profile chosen")
        for (index,entry) in offered.enumerated() {
            let duplicates=offered.filter{$0.name==entry.name}
            var title=entry.name
            if duplicates.count>1 {
                title+=" · "+entry.origin
                if duplicates.filter({$0.origin==entry.origin}).count>1 {title+=" · "+String(index+1)}
            }
            let item=NSMenuItem(title:title,action:nil,keyEquivalent:"");item.representedObject=entry;item.toolTip=entry.url.path
            profileMenu.menu?.addItem(item)
        }
        profileMenu.menu?.addItem(.separator());profileMenu.addItem(withTitle:"Other Profile…");profileMenu.lastItem?.tag = -1
        profileMenu.target=self;profileMenu.action=#selector(chooseProfile);profileMenu.setAccessibilityLabel("Printer profile for the chart")
        let facts=NSTextField(wrappingLabelWithString:"Choose a printer profile to predict each color using absolute colorimetric intent and D50 Lab (2°). Lower ΔE00 means a closer match. Turn off color correction when printing.")
        facts.font = .systemFont(ofSize:12);facts.textColor = .secondaryLabelColor
        activity.style = .spinning;activity.controlSize = .regular;activity.isIndeterminate=true;activity.isDisplayedWhenStopped=false
        activity.setAccessibilityElement(false)
        problem.isHidden=true;notice.isHidden=true;notice.detachesHiddenViews=true
        done.keyEquivalent="\r";done.bezelColor = .controlAccentColor;cancel.keyEquivalent="\u{1b}"
        let spacer=NSView();spacer.setContentHuggingPriority(.init(1),for:.horizontal)
        let log=WorkButton("Task Log…"){[weak self] in TaskConsole.shared.show(self?.lastLookup)}
        let buttons=workStack([log,spacer,cancel,done]),choice=workStack([label("Printer profile",13),profileMenu])
        spaceMenu.addItems(withTitles:FilePrint.spaces.map(\.name));spaceMenu.setAccessibilityLabel("Working space of the file")
        intentMenu.addItems(withTitles:[ProofIntent.perceptual,.relative].map(\.rawValue));intentMenu.setAccessibilityLabel("Rendering intent")
        colorMenu.addItems(withTitles:colors.map(\.name));colorMenu.setAccessibilityLabel("Color to compare with your file")
        currentName=colorMenu.titleOfSelectedItem ?? ""
        compensation.state = .on
        for control in [spaceMenu,intentMenu,compensation,colorMenu] as [NSControl] {control.target=self;control.action=#selector(fileChanged)}
        for field in now {field.target=self;field.action=#selector(valueEntered);field.placeholderString="0–255";field.widthAnchor.constraint(equalToConstant:64).isActive=true}
        let fileHeading=inspectorHeading("Compare file RGB values (0–255)")
        fileHeading.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title3).pointSize,weight:.semibold)
        let fileChoice=workStack([label("Color space",13),spaceMenu,label("Intent",13),intentMenu,compensation])
        let fileFacts=NSTextField(wrappingLabelWithString:"Enter your file’s RGB values to compare its predicted print with the closest RGB values found for the patch. Both ΔE00 columns measure the difference from the wanted color.")
        fileFacts.font = .systemFont(ofSize:12);fileFacts.textColor = .secondaryLabelColor
        let entry=workStack([label("Your RGB for",13),colorMenu]+zip(["R","G","B"],now).flatMap{[label($0,13),$1] as [NSView]})
        retry.isHidden=true;acceptProfile.isHidden=true
        entryProblem.isHidden=true;entryProblem.textColor = .systemRed
        let form=workStack([heading,choice,facts,notice,retry,acceptProfile,tableBox,fileHeading,fileChoice,fileFacts,fileBox,entry,entryProblem,buttons],vertical:true)
        form.detachesHiddenViews=true;form.spacing=8;form.edgeInsets = .init(top:18,left:20,bottom:16,right:20)
        form.setCustomSpacing(14,after:heading);form.setCustomSpacing(20,after:tableBox);form.setCustomSpacing(16,after:entry)
        for wide in [choice,facts,notice,tableBox,fileFacts,fileBox,buttons] as [NSView] {wide.widthAnchor.constraint(equalTo:form.widthAnchor,constant:-40).isActive=true}
        width=form.widthAnchor.constraint(equalToConstant:560)
        width!.priority = .defaultHigh
        let tableHeight=tableBox.heightAnchor.constraint(equalToConstant:150)
        tableHeight.priority = .init(500)
        NSLayoutConstraint.activate([width!,tableHeight,tableBox.heightAnchor.constraint(greaterThanOrEqualToConstant:48),
            fileBox.heightAnchor.constraint(equalTo:tableBox.heightAnchor)])
        sheet.isReleasedWhenClosed=false;sheet.contentView=form
        if !offered.isEmpty,let item=profileMenu.item(at:1) {choose(item)} else {show([])}
        sheet.setContentSize(form.fittingSize)
    }
    func fit(in parent:NSWindow) {
        guard let form=sheet.contentView else{return}
        sheet.fitOpeningContent(form.fittingSize,relativeTo:parent)
    }
    @objc private func chooseProfile() {
        guard let item=profileMenu.selectedItem else{return}
        if item.representedObject != nil {choose(item);return}
        guard item.tag == -1 else{cancelLookup();profile=nil;profileItem=nil;profileMenu.toolTip=nil;pending=[];acceptProfile.isHidden=true;message(nil);show([]);return}
        let panel=NSOpenPanel();panel.allowedContentTypes=["icc","icm"].compactMap{UTType(filenameExtension:$0)};panel.message="Choose the RGB printer profile to use for the patch values."
        panel.beginSheetModal(for:sheet){[weak self] answer in
            guard let self else{return}
            guard answer == .OK,let url=panel.url else{self.profileMenu.select(self.profileItem ?? self.profileMenu.item(at:0));return}
            self.offer(url)
        }
    }
    func offer(_ url:URL) {
        manualDigests[url]=nil
        if let item=profileMenu.itemArray.first(where:{($0.representedObject as? URL)==url}) {choose(item)}
        else{
            let base=url.deletingPathExtension().lastPathComponent+" · "+url.deletingLastPathComponent().lastPathComponent
            let used=Set(profileMenu.itemTitles)
            var title=base,number=2
            while used.contains(title) {title=base+" · "+String(number);number+=1}
            let item=NSMenuItem(title:title,action:nil,keyEquivalent:"");item.representedObject=url;item.toolTip=url.path
            profileMenu.menu?.insertItem(item,at:1)
            choose(item)
        }
    }
    private func cancelLookup() {
        profileJob?.cancellation?.requestFileCancellation()
        profileJob=nil;loadingProfile=false
    }
    private func choose(_ item:NSMenuItem) {
        let entry=item.representedObject as? CatalogProfile
        guard let url=entry?.url ?? (item.representedObject as? URL) else{return}
        cancelLookup()
        pending=[];acceptProfile.isHidden=true
        profileItem=item;profile=url;profileMenu.select(item);profileMenu.toolTip=url.path
        show([])
        if let issue=entry?.fileIssue {message(issue,error:true);return}
        if entry?.digest.isEmpty==true {message("The saved profile has no checksum. Choose it explicitly with Other Profile…",error:true);return}
        let expected=expectedDigest
        let progress=Progress(totalUnitCount:0)
        progress.isCancellable=true
        let job=TaskConsole.shared.begin("Looking up colors in "+url.lastPathComponent,cancellation:progress)
        profileJob=job;lastLookup=job;loadingProfile=true
        message("Looking up colors in "+url.lastPathComponent+"…")
        loadProfile(colors,url){[weak self] result in
            guard let self,self.profileJob===job else{job.finish("Lookup canceled",canceled:true);return}
            self.profileJob=nil;self.loadingProfile=false
            if progress.isCancelled {
                job.finish("Lookup canceled",canceled:true)
                self.message("Lookup canceled. Retry or choose another profile.",error:true)
                return
            }
            switch result {
            case .success(let found):
                guard let source=found.first?.source,expected.map({$0==source.digest}) ?? true,
                      found.allSatisfy({$0.source?.digest==source.digest}) else{
                    job.finish(WantedChart.changedProfile,failed:true)
                    self.message(WantedChart.changedProfile,error:true);return
                }
                if entry==nil {
                    self.manualDigests[url]=source.digest
                    if let icc=try? WorkICC(data:source.bytes,fallbackName:url.lastPathComponent) {
                        let title=icc.name+" · "+url.lastPathComponent
                        let used=Set(self.profileMenu.itemArray.filter{$0 !== item}.map(\.title))
                        var unique=title,index=2
                        while used.contains(unique) {unique=title+" · "+String(index);index+=1}
                        item.title=unique
                    }
                }
                job.finish("Converted \(found.count) wanted colors")
                if source.deviceClass != "Printer output",!source.accepted {
                    self.pending=found;self.acceptProfile.isHidden=false
                    self.message("This RGB profile is tagged “\(source.deviceClass)”. Confirm only if you know it describes this printer and paper and its class is incorrect.",error:true)
                    self.retry.isHidden=true
                }else{self.message(nil);self.show(found)}
            case .failure(let error):
                let detail=failureDetail(error,at:url)
                job.finish(detail,failed:true)
                self.message(detail,error:true)
            }
        }
    }
    private func message(_ text:String?,error:Bool=false){
        if text==nil,notice.isHidden {return}
        let running=text != nil && !error
        activity.isHidden = !running
        if running{activity.startAnimation(nil)}else{activity.stopAnimation(nil)}
        problem.textColor=error ? .systemRed:.labelColor
        problem.stringValue=text ?? "";problem.toolTip=text;notice.isHidden=text==nil;problem.isHidden=text==nil;retry.isHidden = !error
        if let parent=sheet.sheetParent {fit(in:parent)}
    }
    @objc private func fileChanged() {
        drafts[currentName]=now.map(\.stringValue)
        currentName=colorMenu.titleOfSelectedItem ?? ""
        for (field,text) in zip(now,drafts[currentName] ?? ["","",""]) {field.stringValue=text}
        valueEntered()
    }
    @objc private func valueEntered() {
        let fields=now.map(\.stringValue)
        drafts[currentName]=fields
        do {
            held[currentName]=try Self.entry(fields)
            entryProblem.isHidden=true
        }catch{
            let previous=held[currentName]==nil ? "":" The table keeps the last complete value."
            entryProblem.stringValue=failureDetail(error)+previous
            entryProblem.isHidden=false
        }
        showFile()
    }
    static func entry(_ values:[String])throws->[Double]? {
        let text=values.map{$0.trimmingCharacters(in:.whitespaces)}
        if text.allSatisfy(\.isEmpty) {return nil}
        return try zip(["R","G","B"],text).map{channel,typed in
            guard !typed.isEmpty else{throw WorkError("Enter \(channel) or clear all three channels.")}
            guard let value=Double(typed.replacingOccurrences(of:",",with:".")),(0...255).contains(value) else{
                throw WorkError("Enter a \(channel) value from 0 to 255.")
            }
            return value/255
        }
    }
    private func showFile() {
        func values(_ lab:Lab)->String {String(format:"%.1f  %.1f  %.1f",lab.l,lab.a,lab.b)}
        func rgb(_ value:[Double])->String {value.map{String(format:"%.1f",$0*255)}.joined(separator:"  ")}
        var listed=[[String]]()
        if let source=rows.first?.source {
            let intent=intentMenu.indexOfSelectedItem==0 ? ProofIntent.perceptual:.relative
            let space=max(0,spaceMenu.indexOfSelectedItem),bpc=compensation.state == .on
            let key=[source.digest,String(space),intent.rawValue,String(bpc)].joined(separator:"/")
            if key != fileKey {
                fileKey=key;let request=UUID();fileRequest=request;fileTransform=nil;nearest=[];loadingFile=true
                search?.cancel()
                let task=Progress(totalUnitCount:1);search=task
                replaceFileGrid([]);message("Finding the nearest file RGB values…")
                let target=rows.map(\.printable)
                DispatchQueue.global(qos:.userInitiated).async {[weak self] in
                    let result=Result{let transform=try FilePrint(space:FilePrint.spaces[space].space,printer:try source.printer(),intent:intent,bpc:bpc)
                        return (transform,try transform.nearest(to:target,cancelled:{task.isCancelled}))}
                    DispatchQueue.main.async {
                        guard let self,self.fileRequest==request else{return}
                        self.loadingFile=false
                        switch result {
                        case .success(let value):self.fileTransform=value.0;self.nearest=value.1;self.showFile()
                        case .failure(let error):self.fileKey=nil;self.message(failureDetail(error),error:true)
                        }
                    }
                }
                return
            }
            guard let print=fileTransform else{return}
            do{
                let entered=rows.map{held[$0.color.name]},prints=try print.printed(entered.compactMap{$0})
                var next=0
                listed=zip(rows,nearest).enumerated().map{index,pair in
                    let (row,found)=pair
                    var line=[row.color.name,rgb(found.rgb),values(found.printed),String(format:"%.1f",workDE00(row.color.lab,found.printed))]
                    if let value=entered[index] {line += [rgb(value),values(prints[next]),String(format:"%.1f",workDE00(row.color.lab,prints[next]))];next+=1} else {line += ["","",""]}
                    return line
                }
                message(nil)
            }catch{message(failureDetail(error),error:true)}
        }else{search?.cancel();fileRequest=UUID();fileKey=nil;fileTransform=nil;nearest=[];loadingFile=false}
        replaceFileGrid(listed)
    }
    private func replaceFileGrid(_ listed:[[String]]){
        let displayed=listed.isEmpty ? colors.map{[$0.name,"","","","","",""]}:listed
        let made=WorkGrid(Self.fileColumns,displayed,title:"Wanted colors as file values",swatches:[SwatchColumn(.lab(.d50),[2]),SwatchColumn(.lab(.d50),[5])])
        fileGrid?.removeFromSuperview();fileGrid=made
        made.translatesAutoresizingMaskIntoConstraints=false;fileBox.addSubview(made)
        NSLayoutConstraint.activate([made.topAnchor.constraint(equalTo:fileBox.topAnchor),made.bottomAnchor.constraint(equalTo:fileBox.bottomAnchor),
            made.leadingAnchor.constraint(equalTo:fileBox.leadingAnchor),made.trailingAnchor.constraint(equalTo:fileBox.trailingAnchor)])
        width?.constant=max(560,[grid,fileGrid].compactMap{$0?.preferredViewport().width}.max() ?? 0)+40
        if let parent=sheet.sheetParent {fit(in:parent)}
    }
    private func show(_ found:[WantedChartRow]) {
        rows=found;done.isEnabled = !found.isEmpty
        func values(_ lab:Lab)->String {String(format:"%.1f  %.1f  %.1f",lab.l,lab.a,lab.b)}
        let displayed=found.isEmpty ? colors.map{[$0.name,values($0.lab),"","",""]}:
            found.map{[$0.color.name,values($0.color.lab),values($0.printable),String(format:"%.1f",$0.difference),$0.rgb.map{String(format:"%.1f",$0*100)}.joined(separator:"  ")]}
        let made=WorkGrid(Self.columns,displayed,
                          title:"Wanted colors through the profile",swatches:[SwatchColumn(.lab(.d50),[1]),SwatchColumn(.lab(.d50),[2])])
        grid?.removeFromSuperview();grid=made
        made.translatesAutoresizingMaskIntoConstraints=false;tableBox.addSubview(made)
        NSLayoutConstraint.activate([made.topAnchor.constraint(equalTo:tableBox.topAnchor),made.bottomAnchor.constraint(equalTo:tableBox.bottomAnchor),
            made.leadingAnchor.constraint(equalTo:tableBox.leadingAnchor),made.trailingAnchor.constraint(equalTo:tableBox.trailingAnchor)])
        showFile()
    }
    func close() {search?.cancel();cancelLookup();fileRequest=UUID();loadingFile=false;activity.stopAnimation(nil);sheet.sheetParent?.endSheet(sheet)}
    deinit {search?.cancel();profileJob?.cancellation?.requestFileCancellation()}
}
