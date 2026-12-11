import AppKit

struct HelpTopic {
    let heading:String,text:String
    var keywords=""
    var opensGuide=false
    func searchableText(on page:String)->String {[page,heading,text,keywords].joined(separator:" ")}
    static func searchTerms(_ query:String)->[Substring] {
        let words=query.lowercased().split{!$0.isLetter && !$0.isNumber}
        let filler:Set<Substring>=["how","do","i","can","a","an","the","my","to","and"]
        let meaningful=words.filter{!filler.contains($0)}
        return meaningful.isEmpty ? words:meaningful
    }
}

final class HelpMenuSearch:NSObject,NSUserInterfaceItemSearching {
    private let entries:[(page:String,topic:HelpTopic,search:String)]
    private let show:(String,Bool)->Void
    init(_ pages:[(page:String,topics:[HelpTopic])],show:@escaping(String,Bool)->Void) {
        entries=pages.flatMap{page in page.topics.map{(page.page,$0,$0.searchableText(on:page.page))}}
        self.show=show
    }
    func searchForItems(withSearch query:String,resultLimit:Int,matchedItemHandler reply:@escaping ([Any])->Void) {
        let terms=HelpTopic.searchTerms(query)
        guard !terms.isEmpty,resultLimit>0 else{reply([]);return}
        let matches=entries.indices.filter{index in terms.allSatisfy{entries[index].search.localizedStandardContains(String($0))}}
        let titled=matches.filter{index in terms.allSatisfy{(entries[index].page+" "+entries[index].topic.heading).localizedStandardContains(String($0))}}
        let preferred=Set(titled)
        reply(Array((titled+matches.filter{!preferred.contains($0)}).prefix(resultLimit)))
    }
    func localizedTitles(forItem item:Any)->[String] {
        guard let index=item as? Int,entries.indices.contains(index) else{return []}
        return [entries[index].page,entries[index].topic.heading]
    }
    func performAction(forItem item:Any) {
        guard let index=item as? Int,entries.indices.contains(index) else{return}
        let entry=entries[index]
        DispatchQueue.main.async{self.show(entry.page+" "+entry.topic.heading,entry.topic.opensGuide)}
    }
    func showAllHelpTopics(forSearch query:String){DispatchQueue.main.async{self.show(query,false)}}
}

enum WorkflowHelp {
    static let guideTitle="Check a profile against a printed sheet"
    static let printSheet=HelpTopic(heading:"The physical print and its target",text:"The TIFF, PostScript or EPS file contains the chart to print. Its TI2 reference gives each patch’s position and intended RGB values. Printing at actual size preserves the patch dimensions. Color correction in the printing app or driver can change the RGB values sent to the printer.",keywords:"record print job raster scaling 100 percent chart actual size TIFF PostScript EPS TI2")
    static let refine=HelpTopic(heading:"New colors, repeat patches and fresh checks",text:"The count for each region sets how many new colors the revised profile will use there. For example, “Shadows” adds dark colors to the fit. “Repeat patches” reprints RGB values from the original chart to show how much the two prints differ. “Fresh check patches” holds new colors out of the fit so their readings can test the revised profile.",keywords:"refine refinement repeat patches fresh holdout shadows")
    static let tasks:[String:[HelpTopic]]=[
        "Projects":[HelpTopic(heading:"Project destinations for unfiled work",text:"When the subtitle reads “No project”, “Keep Work as a Project” offers two destinations. “As a New Project” keeps the work with its print condition and patch plan. Adding the work to an existing project brings its targets, readings, profiles and checks into that project. The destination keeps its own print condition and patch plan.",keywords:"save draft unfiled library"),
                    HelpTopic(heading:"Project search and export",text:"The search in “Projects” matches the project name, printer, paper and print settings. The project overview shows its goal, steps and history. “Export Folder…” makes a copy for import into another library. The working project stays in its current location.",keywords:"find move project overview open export import backup")],
        "Printers":[HelpTopic(heading:"Saved printer records",text:"The “Printer” menu in “Printer setup” stores details such as the model and printer unit for reuse across projects. “Printers” lists the projects associated with each saved printer, so two units of the same model can have separate project histories.")],
        "Papers":[HelpTopic(heading:"Saved paper records",text:"“Paper manufacturer” identifies the maker, such as Hahnemühle, and “Paper” identifies the product, such as Photo Rag. The “Paper” menu in “Printer setup” recalls both fields and the printable side. “Papers” lists the projects associated with each saved stock.",keywords:"brand maker paper name")],
        "Printer setup":[HelpTopic(heading:"Planned and recorded print settings",text:"“Printer setup” describes the planned print condition, including paper, media setting, quality and color correction. “Record print” keeps the settings used for a particular sheet. The media setting matters even on the same paper because it can change how the printer lays down ink.",keywords:"printer setup media preset driver")],
        "Generate":[HelpTopic(heading:"Target files and printed copies",text:"“Generate Targets…” saves the chart as TIFF, PostScript or EPS, according to the selected “Format”. Each TI2 reference describes the positions and RGB values of the patches. A TI3 contains their measurements after scanning. “Record Print…” links a physical copy to its label and print settings.",keywords:"name folder export print generate targets")],
        "Design patches":[HelpTopic(heading:"Patch positions and RGB values",text:"“Strips” shows patches in reading order. “Sheet overview” shows the selected patch on its printed page. “Patch Recipes…” sets the gray steps, while “Add RGB…” adds a specific RGB value to the chart.",keywords:"find patch location pagination custom gray sheet strips Patch RGB table"),HelpTopic(heading:"Fitting, validation and repeat patches",text:"Within the chart’s patch budget, “Validation” reserves patches whose readings stay out of the fit. They test the profile on the same print run. “Repeats” prints extra copies of fitting colors to show variation across patches. “New Verification Chart…” creates a chart for a separate print run.",keywords:"reserve allocation holdouts same sheet patch budget")],
        "Target layout":[HelpTopic(heading:"Patch count and paper allowance",text:"With “Patch count”, the number of patches is fixed and the layout calculates the paper required. With “Sheet allowance” or “Roll allowance”, the count beneath the allowance is the number of patches that fit across all sheets or cuts. Profiling patches, validation patches and repeats share that space. For rolls, the length used can be less than the length available. The selected instrument affects the patch dimensions and spacing.",keywords:"fit capacity feet layout start with generate target print chart roll cuts"),
                         HelpTopic(heading:"Previewing sheets and roll cuts",text:"Changing the layout settings updates the preview for the whole target. The visible sheet or cut is prepared first, followed by nearby pages. Moving between pages leaves the patch order and cut lengths unchanged.",keywords:"preview updating loading previous next page")],
        "Profiles":[HelpTopic(heading:"Two views of a soft proof",text:"Each pane in “Proof” shows the same image through its own profile and rendering intent. With the same profile on both sides, differences can come from the rendering settings. “Simulate Paper” includes the predicted paper white. “Split” shows the two results across one image with a movable divider.",keywords:"soft proof compare artwork rendering intent")],
        "Record print":[printSheet,HelpTopic(heading:"An existing print record or a new impression",text:"“Save job evidence” fills gaps in the selected print’s settings and saves inspection notes. Known settings stay attached to that print. “New printed job” records a separate impression of the same target, with its own label and settings.",keywords:"physical sheet reprint missing evidence print job")],
        "Measure & review":[HelpTopic(heading:"Saved rows and resumed scans",text:"“Scan Chart…” reads the printed patches against their TI2 target. “Finish…” saves the rows read so far. “Continue Scanning…” resumes that measurement set for the same sheet and measurement condition. “Stop Scan” discards rows read since the current scan began.",keywords:"start pause resume scan partial save retry instrument TI3"),
                            HelpTopic(heading:"Measurement conditions and paper response",text:"“Target layout” groups measurement conditions that share the same patch size. The condition recorded with a scan describes how the instrument measured the sheet. A change of condition can affect the measured color even on the same print. "+ChartAcquisition.modes.map{SpotSurface.explain($0.0)}.joined(separator:" "),keywords:"choose M0 M1 M2 M3 filter brighteners UV")],
        "Build profile":[HelpTopic(heading:"Which readings contribute to the fit",text:"“Keep every fitting observation” uses the readings allocated to the fit. Averaging repeated readings gives each repeated RGB value one averaged observation. On a 48-patch chart, for example, “Refit all 48 observations in a new revision” also uses the held-out patches and printed controls. A check against that sheet then measures how closely the profile fits its own data.",keywords:"build profile ICC revision refit fit inputs average repeats")],
        "Validate":[HelpTopic(heading:"Profile checks against a printed sheet",text:"A check compares the profile’s predicted colors with measurements from a particular sheet. The source of the measurements distinguishes a fit check on the build data from a check on a separate print. The illustrated guide follows a six-patch example from sheet selection through the saved result.",keywords:"verify verification validate compare measured chart independent check record source save results tutorial screenshots",opensGuide:true)],
        "Refine":[refine],
        "Spot Read":[HelpTopic(heading:"A spot reading or a sample average",text:"“Compare with” shows the difference in ΔE00 between a measured patch and its reference color. For repeated readings of one spot, “Compare Readings…” uses the displayed sample average. “Exclude from Average” removes one reading from the calculation while keeping it in the session. “Use as Baseline” on a reading’s row uses that individual measurement as the reference.",keywords:"spot read match color compare baseline M0 M1 condition sample export save wanted colors"),
                    HelpTopic(heading:"Options for the next instrument connection",text:"In “Session Options…”, “Reflection” measures light reflected by a surface such as a printed patch. The “Color” settings include instrument corrections and reference spectra. “Locate…” reconnects a missing file. Changes saved with “Apply” take effect on the next connection.",keywords:"capture reflective paper illuminant observer colorimeter correction session options"),
                    HelpTopic(heading:"Comparison documents and CSV tables",text:"“Add Files…” accepts saved spot sessions and chart readings. “Save Comparison…” preserves the baseline, source readings and results in a comparison that can be reopened. “Export CSV…” writes the results as a table for a spreadsheet.",keywords:"comparison archive reopen CSV export file baseline")],
        "Settings":[HelpTopic(heading:"Filename previews",text:"In “File Names”, each “File type” has its own pattern. For a chart reading, “Print” expands to the selected sheet’s label. “Preview” uses the current project, and “Example” uses sample values when no project is open. Previewing a pattern leaves the next sequence number available.",keywords:"filenames naming pattern preview sequence print label"),
                    HelpTopic(heading:"ArgyllCMS installation and tool availability",text:ArgyllInstallation.credit+" “Set Up ArgyllCMS…” shows which folder the app found and which tools are missing. It also offers a download link and a choice of folder for an existing installation.",keywords:"install installation download setup find locate missing folder Homebrew bin dependencies moved migration new Mac"),
                    HelpTopic(heading:"Credits and software license",text:"Graeme Gill wrote ArgyllCMS. Lightpress Studios built the Mac interface and project workflow around his tools. In “About Lightpress Printer Profiler”, “Donate to ArgyllCMS” opens the donation section of Graeme’s website. The window also links to his project, the app’s source code and its license. Lightpress Printer Profiler uses the "+ArgyllInstallation.license+".",keywords:"author attribution copyright licence license open source donation"),
                    HelpTopic(heading:"Simulated instruments",text:"The simulated instruments in “Measuring” produce sample data for chart scanning and spot readings. Simulated results are labeled in the app. Building a profile or saving a print check requires readings from a physical instrument.",keywords:"practice simulation demo connect scanner")]
    ]
}

final class HelpConcepts:NSObject {
    let window=NSWindow(contentRect:NSRect(x:0,y:0,width:560,height:640),styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:true)
    let filter=FormSearchField()
    let noMatch=NSTextField(labelWithString:"No help text matches this search.")
    private var sections:[(title:NSTextField,topics:[(heading:NSTextField,body:NSTextField,link:NSButton?,search:String)])]=[]
    init(_ pages:[(page:String,topics:[HelpTopic])],openGuide:@escaping()->Void,openSources:@escaping()->Void) {
        super.init()
        let list=NSStackView();list.orientation = .vertical;list.alignment = .leading;list.spacing=8
        list.edgeInsets = .init(top:18,left:22,bottom:22,right:22)
        noMatch.textColor = .secondaryLabelColor;noMatch.isHidden=true;list.addArrangedSubview(noMatch)
        for page in pages {
            let title=inspectorHeading(page.page);title.font = .systemFont(ofSize:17,weight:.semibold)
            list.addArrangedSubview(title);list.setCustomSpacing(10,after:title)
            var topics:[(heading:NSTextField,body:NSTextField,link:NSButton?,search:String)]=[]
            for topic in page.topics {
                let heading=inspectorHeading(topic.heading);heading.font = .systemFont(ofSize:13,weight:.semibold)
                let body=NSTextField(wrappingLabelWithString:topic.text);body.font = .preferredFont(forTextStyle:.body);body.isSelectable=true
                list.addArrangedSubview(heading);list.setCustomSpacing(2,after:heading)
                list.addArrangedSubview(body);list.setCustomSpacing(14,after:body)
                body.widthAnchor.constraint(equalTo:list.widthAnchor,constant:-44).isActive=true
                let link=topic.opensGuide ? WorkButton("Open illustrated guide",openGuide):nil
                if let link {
                    list.setCustomSpacing(4,after:body);list.addArrangedSubview(link);list.setCustomSpacing(14,after:link)
                }
                topics.append((heading,body,link,topic.searchableText(on:page.page)))
            }
            if let last=list.arrangedSubviews.last {list.setCustomSpacing(26,after:last)}
            sections.append((title,topics))
        }
        filter.placeholderString="Search by page, task or setting";filter.setAccessibilityLabel(filter.placeholderString)
        filter.sendsSearchStringImmediately=true;filter.target=self;filter.action=#selector(applyFilter)
        let document=WorkFlippedView();document.addSubview(list)
        let scroll=NSScrollView();scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true;scroll.drawsBackground=false;scroll.documentView=document
        let sources=WorkButton("Sources…",openSources)
        let content=NSView();content.addSubview(filter);content.addSubview(sources);content.addSubview(scroll)
        for view in [list,document,filter,sources,scroll] as [NSView] {view.translatesAutoresizingMaskIntoConstraints=false}
        NSLayoutConstraint.activate([list.topAnchor.constraint(equalTo:document.topAnchor),list.bottomAnchor.constraint(equalTo:document.bottomAnchor),
            list.leadingAnchor.constraint(equalTo:document.leadingAnchor),list.trailingAnchor.constraint(equalTo:document.trailingAnchor),
            document.topAnchor.constraint(equalTo:scroll.contentView.topAnchor),document.leadingAnchor.constraint(equalTo:scroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo:scroll.contentView.widthAnchor),
            filter.topAnchor.constraint(equalTo:content.safeAreaLayoutGuide.topAnchor,constant:16),filter.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:22),
            filter.trailingAnchor.constraint(equalTo:sources.leadingAnchor,constant:-8),
            sources.centerYAnchor.constraint(equalTo:filter.centerYAnchor),sources.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-22),
            scroll.topAnchor.constraint(equalTo:filter.bottomAnchor,constant:6),scroll.bottomAnchor.constraint(equalTo:content.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo:content.leadingAnchor),scroll.trailingAnchor.constraint(equalTo:content.trailingAnchor)])
        window.title="Lightpress Printer Profiler Concepts";window.isReleasedWhenClosed=false;window.contentView=content;window.initialFirstResponder=filter
        window.contentMinSize=NSSize(width:420,height:320);window.center()
    }
    @objc func applyFilter(){
        let terms=HelpTopic.searchTerms(filter.stringValue)
        var any=false
        for section in sections {
            var kept=false
            for topic in section.topics {
                let shown=terms.allSatisfy{topic.search.localizedStandardContains(String($0))}
                topic.heading.isHidden = !shown;topic.body.isHidden = !shown;topic.link?.isHidden = !shown;kept = kept || shown
            }
            section.title.isHidden = !kept;any = any || kept
        }
        noMatch.isHidden=any
    }
    func focusFilter(){window.makeFirstResponder(filter);filter.selectText(nil)}
}
