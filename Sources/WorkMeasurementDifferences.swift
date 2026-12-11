import AppKit
import simd

struct RepeatDifference {
    let first:Int,second:Int,count:Int,delta:Double

    static func review(_ samples:[(rgb:[Double],lab:Lab)])->[Self] {
        let groups=Dictionary(grouping:samples.indices,by:{samples[$0].rgb})
        return groups.values.compactMap{indices -> Self? in
            guard indices.count>1 else{return nil}
            var worst=Self(first:indices[0],second:indices[1],count:indices.count,delta:0)
            for (position,a) in indices.enumerated() {
                for b in indices.dropFirst(position+1) {
                    let delta=workDE00(samples[a].lab,samples[b].lab)
                    if delta>worst.delta{worst=Self(first:a,second:b,count:indices.count,delta:delta)}
                }
            }
            return worst
        }.sorted{$0.delta==$1.delta ? $0.first<$1.first : $0.delta>$1.delta}
    }
}

struct PatchColorColumns {
    let indices:[Int],name:String,space:TableColorSpace
    init?(_ table:WorkTable) {
        if let xyz=table.indices(xyzFields) {
            indices=xyz;name="XYZ";space = .xyz(.xyzColumns(in:table))
        }else if let lab=table.indices(labFields) {
            indices=lab;name="Lab";space = .lab(.d50)
        }else{return nil}
    }
    func comparisonLab(_ values:[Double])->Lab {
        if case .xyz(let white)=space {
            let p=white.toD50 * (SIMD3(values[0],values[1],values[2])/100)
            return labFromXYZ(p.x,p.y,p.z)
        }
        return Lab(l:values[0],a:values[1],b:values[2])
    }
}

final class MeasurementDifferencesView:NSStackView {
    private struct Section {
        let title:String,detail:String,columns:[String],rows:[[String]],swatches:[SwatchColumn]
    }
    private var sections=[Section]()
    private let picker=NSSegmentedControl(),detail=NSTextField(wrappingLabelWithString:"")
    private var grid:WorkGrid?
    private var patchButton:NSButton?
    private let observed:WorkTable
    private let spotPatch:((Int)->Void)?
    private(set) var comparison:SharedPatches?
    /// With `earlier`, the patches both sets share are compared and that comparison is shown first.
    init(readings:WorkTable,target:WorkTable?,earlier:(shown:String,name:String,table:WorkTable,conditions:(now:String?,earlier:String?))?=nil,precision:PatchPrecision?=nil,earlierPrecision:PatchPrecision?=nil,commonTarget:Bool=false,spotPatch:((Int)->Void)?=nil) {
        self.observed=readings;self.spotPatch=spotPatch
        super.init(frame:.zero)
        orientation = .vertical;alignment = .leading;spacing=8
        let id=readings.fields.firstIndex(of:"SAMPLE_ID"),loc=readings.fields.firstIndex(of:"SAMPLE_LOC")
        let keys=[id,loc].compactMap{$0},keyNames=keys.map{readings.fields[$0]}
        let measured=PatchColorColumns(readings)
        let rgb=readings.indices(rgbFields) ?? []
        let samples=ColumnMap.standard(readings).flatMap{try? $0.samples(readings)} ?? []
        let repeats=RepeatDifference.review(samples)
        let summary=repeats.first.map{"\(repeats.count) repeated RGB values · Largest spread \(String(format:"%.2f",$0.delta)) ΔE00"} ?? "Each set of measured RGB values occurs once."
        let deltaColumn="ΔE00 vs. estimate"
        var chartSection:Section?
        if let target,let estimate=PatchColorColumns(target),let measured {
            let match=ChartMatch.assess(readings,target)
            if match.verified {
                let rows=readings.rows.indices.compactMap{i -> [String]? in
                    guard let slot=match.slots[i],let est=target.values(target.rows[slot],estimate.indices),let obs=readings.values(readings.rows[i],measured.indices) else{return nil}
                    func triple(_ v:[Double])->String {v.map{String(format:"%.2f",$0)}.joined(separator:"   ")}
                    let delta=workDE00(estimate.comparisonLab(est),measured.comparisonLab(obs))
                    return keys.map{readings.rows[i][$0]}+[triple(est),triple(obs),String(format:"%.3f",delta)]
                }
                if !rows.isEmpty {
                    chartSection=Section(title:"Chart estimates",detail:"ΔE00 compares each reading with the chart’s estimate for patch recognition. Larger values mean a greater color difference.",
                        columns:keyNames+["Target estimate · "+estimate.name,(readings.simulated ? "Simulated ":"Measured ")+measured.name,deltaColumn],rows:rows,
                        swatches:[SwatchColumn(estimate.space,[keys.count]),SwatchColumn(measured.space,[keys.count+1])])
                }
            }
        }
        var names=keyNames,swatches=[SwatchColumn](),groups=[[Int]]()
        if !rgb.isEmpty {
            swatches.append(SwatchColumn(.rgb(100),[names.count]));names.append("Printer RGB");groups.append(rgb)
        }
        if let measured {
            swatches.append(SwatchColumn(measured.space,[names.count]));names.append((readings.simulated ? "Simulated ":"Measured ")+measured.name);groups.append(measured.indices)
        }
        // The device swatch draws the nominal channels as sRGB. Evaluate those same channels in D50 Lab before
        // comparing with the measured color, including on a TI3 that arrived without a chart estimate.
        let deviceLabs:[Lab]?
        if !rgb.isEmpty,let bytes=CGColorSpace(name:CGColorSpace.sRGB)?.copyICCData(),let srgb=try? WorkICC(data:bytes as Data,fallbackName:"sRGB") {
            deviceLabs=try? srgb.predict(samples.flatMap{$0.rgb}.map(Float.init))
        }else{deviceLabs=nil}
        let readingRows=readings.rows.enumerated().map{i,row -> [String] in
            var delta="—"
            if let deviceLabs,deviceLabs.indices.contains(i),let measured,let observation=readings.values(row,measured.indices) {
                delta=String(format:"%.3f",workDE00(deviceLabs[i],measured.comparisonLab(observation)))
            }
            return keys.map{row[$0]} + groups.map{indices in indices.map{row[$0]}.joined(separator:"   ")} + [delta]
        }
        let detailText="ΔE00 compares the device swatch (printer RGB displayed as sRGB) with the measured color. Validate compares the printer ICC’s prediction with that reading. "+summary
        sections.append(Section(title:"Readings",detail:detailText,columns:names+["ΔE00 vs. sRGB"],rows:readingRows,swatches:swatches))
        if let chartSection{sections.append(chartSection)}
        if !repeats.isEmpty,let measured {
            func patch(_ i:Int)->String{keys.isEmpty ? "Row \(i+1)":keys.map{readings.rows[i][$0]}.joined(separator:" · ")}
            let rows=repeats.map{d in [rgb.map{readings.rows[d.first][$0]}.joined(separator:"   "),String(d.count),patch(d.first),patch(d.second),String(format:"%.3f",d.delta)]}
            var first=SwatchColumn(measured.space,[2]),second=SwatchColumn(measured.space,[3])
            first.reading={i in readings.values(readings.rows[repeats[i].first],measured.indices)}
            second.reading={i in readings.values(readings.rows[repeats[i].second],measured.indices)}
            sections.append(Section(title:"Repeated patches",detail:"For each set of RGB values printed more than once, the table shows the two patches whose readings differ most. Larger ΔE00 values mean a greater color difference.",
                columns:["RGB values","Samples","First patch","Second patch","Max ΔE00"],rows:rows,swatches:[SwatchColumn(.rgb(100),[0]),first,second]))
        }
        var opening=0
        if let earlier {
            func triple(_ lab:Lab)->String {String(format:"%.2f   %.2f   %.2f",lab.l,lab.a,lab.b)}
            let sets=(readings.simulated || earlier.table.simulated ? "Simulated readings · practice comparison\n":"")+"Comparison: "+earlier.shown+"\nBaseline: "+earlier.name+"\n"
            if let digest=readings.sourceDigest,digest==earlier.table.sourceDigest {
                sections.append(Section(title:"Baseline comparison",detail:"Choose another measurement set. Both selections refer to the same file.",columns:["Patch"],rows:[],swatches:[]))
            }else if readings.comparisonBasis==nil || readings.comparisonBasis != earlier.table.comparisonBasis {
                let bases="Comparison basis: "+(readings.comparisonBasis ?? "Unavailable")+"\nBaseline basis: "+(earlier.table.comparisonBasis ?? "Unavailable")+"\n"
                sections.append(Section(title:"Baseline comparison",detail:sets+bases+"Choose readings with the same illuminant, observer and reference white.",columns:["Patch"],rows:[],swatches:[]))
            }else if let shared=SharedPatches(now:readings,earlier:earlier.table,nowPrecision:precision,earlierPrecision:earlierPrecision,commonTarget:commonTarget) {
                comparison=shared
                let rows=shared.pairs.map{[$0.name,$0.rgb.map{String(format:"%g",$0*100)}.joined(separator:"   "),triple($0.earlier),triple($0.now),String(format:"%.3f",$0.difference),$0.earlierMembers.joined(separator:", "),$0.nowMembers.joined(separator:", ")]}
                sections.append(Section(title:"Baseline comparison",detail:sets+shared.summary(conditions:earlier.conditions)+"\n"+shared.matching+".",
                    columns:["Patch","Printer RGB","Baseline Lab","Comparison Lab","ΔE00","Baseline patches (RGB %)","Comparison patches (RGB %)"],rows:rows,swatches:[SwatchColumn(.rgb(100),[1]),SwatchColumn(.lab(.d50),[2]),SwatchColumn(.lab(.d50),[3])]))
            }else{
                let detail=commonTarget ? "No patches could be matched to the same recorded chart positions.":"These readings share no printer RGB values with the baseline, so there is nothing to compare."
                sections.append(Section(title:"Baseline comparison",detail:sets+detail,columns:["Patch"],rows:[],swatches:[]))
            }
            opening=sections.count-1
        }
        picker.segmentCount=sections.count;picker.trackingMode = .selectOne
        for (i,s) in sections.enumerated(){picker.setLabel(s.title,forSegment:i)}
        picker.selectedSegment=opening;picker.target=self;picker.action=#selector(showSection)
        if sections.count>1{addArrangedSubview(picker)}
        detail.font = .preferredFont(forTextStyle:.callout);detail.textColor = .secondaryLabelColor
        addArrangedSubview(detail);detail.widthAnchor.constraint(equalTo:widthAnchor).isActive=true
        showSection()
    }
    required init?(coder:NSCoder){fatalError()}
    @objc private func showSection(){
        if let grid{removeArrangedSubview(grid);grid.removeFromSuperview()}
        if let patchButton{removeArrangedSubview(patchButton);patchButton.removeFromSuperview();self.patchButton=nil}
        let section=sections[picker.selectedSegment];detail.stringValue=section.detail
        let hasPatches=(section.title=="Readings" || section.title=="Chart estimates") && section.rows.count==observed.rows.count
        let table=WorkGrid(section.columns,section.rows,title:section.title,swatches:section.swatches,locations:hasPatches ? observed:nil)
        if hasPatches,let spotPatch {
            let button=table.offerSpotRead(spotPatch);addArrangedSubview(button);patchButton=button
        }
        table.fitColorColumns()
        addArrangedSubview(table);table.widthAnchor.constraint(equalTo:widthAnchor).isActive=true;grid=table
    }
}
