import AppKit
import CryptoKit
import UniformTypeIdentifiers

/// The digest identifies the entire original export even when comparison normalizes its columns
struct EarlierReadingImport {
    private var source:WorkTable
    private let format:String,scales:[Int]
    private let device:[Int],measured:[Int]
    private var needsLabReference:Bool {format != "Argyll TI3" && source.fields[measured[0]]=="LAB_L"}

    private static func unit(_ value:String)throws->Int {
        switch value.uppercased().replacingOccurrences(of:"–",with:"-") {
        case "1","0-1","0..1":return 1
        case "%","100","0-100","0..100","PERCENT":return 100
        case "255","0-255","0..255","8-BIT":return 255
        default:throw WorkError("Use a device scale of 0–1, 0–100 or 0–255.")
        }
    }

    private static func delimited(_ text:String)throws->WorkTable {
        var metadata=[String:String]()
        let keys=["DEVICE_CLASS","MEASUREMENT_CONDITION","INSTRUMENT_FILTER","TARGET_INSTRUMENT","INSTRUMENTATION",
                  "OBSERVER","OBSERVER_NAME","ILLUMINANT","ILLUMINANT_NAME","ILLUMINANT_WHITE_POINT_XYZ","RGB_SCALE","RGB_MAX","XYZ_SCALE"]
        for line in text.split(whereSeparator:\.endsRow) {
            let trimmed=line.drop(while:\.isWhitespace)
            if trimmed.isEmpty || trimmed.first=="#"{continue}
            guard let separator:Character=["\t",",",";"].first(where:{line.contains($0)}) else{break}
            let cells=try WorkTable.delimited(String(line),separator:separator).fields.map{$0.trimmingCharacters(in:.whitespaces)}
            if cells.count==2,let key=keys.first(where:{$0==cells[0].uppercased()}) {
                guard metadata[key]==nil,!cells[1].isEmpty else{throw WorkError("Check the \(key) declaration.")}
                metadata[key]=cells[1];continue
            }
            var table=try WorkTable.delimited(String(text[line.startIndex...]),separator:separator)
            table.metadata=metadata
            return table
        }
        throw WorkError("Choose a printer TI3, a CGATS measurement table or a CSV with device and measured color columns.")
    }

    private init(_ bytes:Data)throws {
        let utf16=bytes.starts(with:[255,254]) || bytes.starts(with:[254,255])
        guard let decoded=String(data:bytes,encoding:utf16 ? .utf16:.utf8) ?? String(data:bytes,encoding:.isoLatin1),
              !decoded.utf8.contains(0) else{throw WorkError("Choose a text export of the readings.")}
        let text=String(decoded.drop(while:{$0=="\u{feff}"}))
        var table:WorkTable
        let cgats=text.contains("BEGIN_DATA_FORMAT")
        if cgats {
            let tables=try WorkTable.read(utf16 ? Data(text.utf8):bytes)
            guard let first=tables.first,!["CTI1","CTI2","CAL"].contains(first.kind) else{
                throw WorkError("Choose measurements from a print. Chart references and calibration curves don’t contain measured patch colors.")
            }
            guard tables.dropFirst().allSatisfy({$0.kind=="CAL" && !$0.fields.contains("SAMPLE_ID")}) else{
                throw WorkError("This file contains several tables. Export one measurement condition at a time.")
            }
            table=first;format=first.kind=="CTI3" ? "Argyll TI3":"CGATS"
        }else{
            table=try Self.delimited(text);format="Delimited text"
        }
        guard !table.rows.isEmpty else{throw WorkError("This file contains no measured patches.")}
        guard !table.explicitlyEmissive,(table.metadata["DEVICE_CLASS"] ?? "OUTPUT").uppercased()=="OUTPUT" else{
            throw WorkError("Choose measurements from a printer chart.")
        }
        if let scale=table.metadata["XYZ_SCALE"],try Self.unit(scale) != 100 {
            throw WorkError("Export relative XYZ measurements with Y = 100 for reference white.")
        }
        table.sourceDigest=SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined()
        var declared=Set(try ["RGB_SCALE","RGB_MAX"].compactMap{table.metadata[$0]}.map(Self.unit))
        let bareLab=table.fields.contains("L") && table.fields.contains("a")
        table.fields=table.fields.map{raw in
            let name=raw.trimmingCharacters(in:.whitespaces)
            if bareLab && name=="b"{return "LAB_B"}
            let key=name.uppercased().filter{$0.isLetter || $0.isNumber || $0=="*" || $0=="%"}
            switch key {
            case "SAMPLEID","PATCH":return "SAMPLE_ID"
            case "SAMPLELOC","SAMPLELOCATION","POSITION":return "SAMPLE_LOC"
            case "LABL","L*","L":return "LAB_L"
            case "LABA","A*","A":return "LAB_A"
            case "LABB","B*":return "LAB_B"
            case "XYZX","X":return "XYZ_X"
            case "XYZY","Y":return "XYZ_Y"
            case "XYZZ","Z":return "XYZ_Z"
            default:break
            }
            for (index,names) in [["RGBR","RED","R"],["RGBG","GREEN","G"],["RGBB","BLUE","B"]].enumerated() {
                for label in names where key.hasPrefix(label) {
                    if key==label{return rgbFields[index]}
                    let suffix=String(key.dropFirst(label.count))
                    if let units=["%":100,"01":1,"0100":100,"0255":255,"8BIT":255][suffix] {
                        declared.insert(units);return rgbFields[index]
                    }
                }
            }
            return name
        }
        guard Set(table.fields).count==table.fields.count else{throw WorkError("Several columns have the same meaning. Export just one set of device and measurement columns.")}
        guard declared.count<=1 else{throw WorkError("The RGB scale declarations disagree.")}
        // CTI3 enables the standard column map on this comparison copy
        table.kind="CTI3";table.metadata["DEVICE_CLASS"]="OUTPUT"
        if table.metadata["COLOR_REP"]==nil,table.indices(labFields) != nil,table.indices(xyzFields) != nil {
            throw WorkError("This file has both Lab and XYZ. Export just one set of measured columns.")
        }
        guard let map=ColumnMap.standard(table),let channels=PrinterChannels(table) else{
            throw WorkError("Include the printer’s device values and all three measured Lab or XYZ columns.")
        }
        if let id=table.fields.firstIndex(of:"SAMPLE_ID") {
            var seen=Set<String>()
            for row in table.rows {
                let name=row[id].trimmingCharacters(in:.whitespaces)
                guard !name.isEmpty,seen.insert(name).inserted else{throw WorkError("Check for blank or repeated patch IDs in the export.")}
            }
        }else if !cgats {throw WorkError("Include a Patch or SAMPLE_ID column in the export.")}
        var maximum=0.0
        for (i,row) in table.rows.enumerated() {
            guard let values=table.values(row,map.device),values.allSatisfy({(0...255).contains($0)}),
                  let measured=table.values(row,map.measured),measured.allSatisfy({abs($0)<=300}) else{
                throw WorkError("Check the device and measured values in data row \(i+1). Use a period for decimals.")
            }
            maximum=max(maximum,values.max() ?? 0)
        }
        // Only a TI3 defines its device range, so the preview asks about other undeclared RGB values
        let units=declared.first ?? (format=="Argyll TI3" || channels != .rgb ? 100:nil)
        scales=[1,100,255].filter{Double($0)>=maximum && (units==nil || units==$0)}
        guard !scales.isEmpty,channels == .rgb || scales==[100] else{
            throw WorkError(declared.isEmpty ? "Some device values are above 100, but \(format=="Argyll TI3" ? "a TI3":"ink") uses 0–100. Export the device values from 0 to 100."
                                : "The device values exceed the declared scale. Check the export units.")
        }
        source=table;device=map.device;measured=map.measured
    }

    static func verify()throws {
        let ti3="""
        CTI3
        DEVICE_CLASS OUTPUT
        OBSERVER "2"
        BEGIN_DATA_FORMAT
        SAMPLE_ID RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B
        END_DATA_FORMAT
        BEGIN_DATA
        1 100 100 100 96.4240 -0.3800 2.1300
        4 100 0 0 51.2300 59.3400 44.4600
        END_DATA
        """
        let data=Data("MEASUREMENT_CONDITION,M1\nPatch,R (%),G (%),B (%),L*,a*,b*\n4,100,0,0,51.2017,58.9000,45.0000\n1,100,100,100,96.4240,-0.3800,2.1300".utf8)
        let earlier=try Self(Data(ti3.utf8)).comparison(100),now=try Self(data).comparison(100,labReference:"D50")
        guard earlier.comparisonBasis=="D50 / 1931_2",now.sourceDigest==SHA256.hash(data:data).map({String(format:"%02x",$0)}).joined(),
              ChartAcquisition.declaredMode(now)=="M1",now.rows[0].last=="45.0000",
              let match=SharedPatches(now:now,earlier:earlier),match.pairs.count==2,abs(match.pairs[0].difference-0.38)<0.01,
              match.sourceRows[0].now==[0],match.sourceRows[0].earlier==[1] else{throw WorkError("Imported readings lost precision, basis, file identity or source rows.")}
        var incompatible=earlier
        incompatible.metadata["OBSERVER"]="10°"
        guard incompatible.comparisonBasis=="D50 / 1964_10",SharedPatches(now:now,earlier:incompatible)==nil else{throw WorkError("Different standard observers produced a comparison.")}
        let tab=try Self(Data("SAMPLE_ID\tR\tG\tB\tX\tY\tZ\nA1\t0.5000\t1\t0\t19.420\t20\t22".utf8))
        let unit=try tab.comparison(1)
        guard tab.scales==[1,100,255],unit.rows[0][1]=="0.5000",unit.rows[0].suffix(3)==["50.0","100.0","0.0"],
              try Self(Data(ti3.replacingOccurrences(of:"CTI3",with:"CGATS.17").utf8)).comparison(100,labReference:"D50").rows==earlier.rows else{
            throw WorkError("Delimited RGB scales or CGATS reading values changed.")
        }
        let d65=try Self(Data("ILLUMINANT,D65\nPatch,R (%),G (%),B (%),L*,a*,b*\n1,100,100,100,100,0,0".utf8))
        let xyz=try Self(Data("ILLUMINANT,D65\nPatch,R (%),G (%),B (%),X,Y,Z\n1,100,100,100,95.047,100,108.883".utf8)).comparison(100)
        let normalized=try d65.comparison(100,labReference:"D65")
        let argyll=try Self(Data(ti3.replacingOccurrences(of:"OBSERVER",with:"ILLUMINANT D65\nOBSERVER").utf8)).comparison(100)
        guard (try? d65.comparison(100))==nil,let delta=SharedPatches(now:xyz,earlier:normalized)?.median,delta<0.001,
              argyll.rows==earlier.rows else{throw WorkError("The Lab reference white was assumed or applied twice.")}
        for bad in [ti3.replacingOccurrences(of:"CTI3",with:"CTI2"),ti3.replacingOccurrences(of:"OUTPUT",with:"DISPLAY"),
                    "Patch;R;G;B;X;Y;Z\n1;0;0;0;1;1;1\n1;0;0;0;0;0;0","Patch,R,G,B,L*,a*,b*\n4,0,0,0,NaN,1,2"] {
            guard (try? Self(Data(bad.utf8)))==nil else{throw WorkError("Invalid comparison readings were accepted.")}
        }
        func issue(_ text:String)->String {do{_=try Self(Data(text.utf8));return ""}catch{return error.localizedDescription}}
        let cgats=ti3.replacingOccurrences(of:"CTI3",with:"CGATS.17")
        func scaled(_ device:String)->String {cgats.replacingOccurrences(of:"100 100 100 96",with:device+" 96").replacingOccurrences(of:"4 100 0 0",with:"4 1 0 0")}
        for (text,expected) in [(scaled("1 1 1"),[1,100,255]),(cgats,[100,255]),(scaled("255 255 255"),[255]),(ti3,[100])] {
            let found=try Self(Data(text.utf8)).scales
            guard found==expected else{throw WorkError("Undeclared device values were offered as \(found) instead of \(expected).")}
        }
        let bytes=try Self(Data(cgats.replacingOccurrences(of:"100 100 100 96",with:"255 255 255 96").replacingOccurrences(of:"4 100 0 0",with:"4 51 0 0").utf8)).comparison(255,labReference:"D50")
        guard let match=SharedPatches(now:bytes,earlier:try Self(Data(ti3.replacingOccurrences(of:"4 100 0 0",with:"4 20 0 0").utf8)).comparison(100)),match.pairs.count==2 else{
            throw WorkError("8-bit CGATS device values did not match the same printer values in a TI3.")
        }
        let overrange=issue(ti3.replacingOccurrences(of:"100 100 100 96",with:"255 255 255 96"))
        guard overrange.contains("a TI3 uses 0–100"),!overrange.contains("declared") else{throw WorkError("A TI3 with 8-bit values was accepted or blamed on a missing declaration · "+overrange)}
        guard issue(ti3.replacingOccurrences(of:"OBSERVER",with:"RGB_SCALE 1\nOBSERVER")).contains("exceed the declared scale") else{throw WorkError("A declared scale was ignored.")}
        let both=issue("Patch,R (%),G (%),B (%),L*,a*,b*,X,Y,Z\n1,100,100,100,96,0,0,87,90,74")
        guard both.contains("both Lab and XYZ") else{throw WorkError("A file with two sets of measured columns gave no way forward · "+both)}
        let note=try Self("Patch,R (%),G (%),B (%),X,Y,Z,Note\n1,100,100,100,87,90,74,Matte\u{85} heavy".data(using:.isoLatin1)!)
        guard note.source.rows==[["1","100","100","100","87","90","74","Matte\u{85} heavy"]] else{throw WorkError("A Windows ellipsis split a reading into two rows.")}
        print("Verified earlier TI3, CGATS and delimited readings, device units, observer matching, source precision and reordered patches.")
    }

    private func comparison(_ scale:Int,labReference:String?=nil)throws->WorkTable {
        guard scales.contains(scale) else{throw WorkError("Select the RGB scale used in the file.")}
        var table=source
        if needsLabReference {
            guard let labReference,["D50","D65"].contains(labReference) else{
                throw WorkError("Confirm the reference white used to calculate Lab, or export the original XYZ readings.")
            }
            table.metadata["LIGHTPRESS_LAB_REFERENCE"]=labReference
            if labReference=="D65" {
                for i in measured {table.fields[i]+=" (D65)"}
                table.fields+=labFields
                // ArgyllCMS reports LAB_* relative to D50 even for D65 measurements
                let white=SwatchWhite.d65.xyz
                func inverse(_ f:Double)->Double {f>6.0/29 ? f*f*f:(116*f-16)*27/24389}
                for i in source.rows.indices {
                    let raw=source.values(source.rows[i],measured)!,fy=(raw[0]+16)/116
                    let lab=labFromXYZ(white.x*inverse(fy+raw[1]/500),inverse(fy),white.z*inverse(fy-raw[2]/200))
                    table.rows[i]+=[String(lab.l),String(lab.a),String(lab.b)]
                }
            }
        }
        if scale != 100 {
            for i in device {table.fields[i]+=" (0–\(scale))"}
            table.fields+=rgbFields
            for i in source.rows.indices {
                let values=source.values(source.rows[i],device)!
                table.rows[i]+=values.map{String($0/Double(scale)*100)}
            }
        }
        try ProjectChart.check(table,against:nil)
        return table
    }

    @MainActor static func choose(in window:NSWindow,completion:@escaping(Result<(URL,WorkTable)?,Error>)->Void) {
        let panel=NSOpenPanel()
        panel.allowedContentTypes=["ti3","cgats","txt","csv","tsv","cgt","it8"].compactMap{UTType(filenameExtension:$0)}
        panel.message="Choose earlier printer readings with device values and measured Lab or XYZ."
        panel.prompt="Review"
        panel.beginSheetModal(for:window){response in
            guard response == .OK,let url=panel.url else{completion(.success(nil));return}
            DispatchQueue.global(qos:.userInitiated).async {
                let result=Result{try Self(Data(contentsOf:url,options:.mappedIfSafe))}
                DispatchQueue.main.async {
                    do{try result.get().preview(in:window,url:url,completion:completion)}
                    catch{completion(.failure(error))}
                }
            }
        }
    }

    @MainActor private func preview(in window:NSWindow,url:URL,completion:@escaping(Result<(URL,WorkTable)?,Error>)->Void) {
        let sheet=NSAlert()
        sheet.messageText="Compare with \(url.lastPathComponent)?"
        let condition=ChartAcquisition.declaredMode(source) ?? "M condition unknown"
        let basis=source.comparisonBasis ?? "Unknown color basis"
        sheet.informativeText="\(format) · \(source.rows.count.formatted()) \(source.rows.count==1 ? "patch":"patches") · \(condition)\n\(basis) · Missing values default to D50 and 2°.\nThese readings are for comparison only."
        let use=sheet.addButton(withTitle:"Compare")
        sheet.addButton(withTitle:"Cancel").keyEquivalent="\u{1b}"
        let id=source.fields.firstIndex(of:"SAMPLE_ID"),space=PrinterChannels(source)!.rawValue
        let rows=source.rows.prefix(5).enumerated().map{i,row in
            [id.map{row[$0]} ?? String(i+1),device.map{row[$0]}.joined(separator:"   "),measured.map{row[$0]}.joined(separator:"   ")]
        }
        let grid=WorkGrid(["Patch",space,source.fields[measured[0]]=="LAB_L" ? "Lab":"XYZ"],rows,title:"Earlier readings preview",swatches:[])
        let form=workStack([grid],vertical:true),picker=LivePopUpButton(),lab=LivePopUpButton()
        form.setCustomSpacing(14,after:grid)
        grid.heightAnchor.constraint(equalToConstant:grid.preferredViewport().height).isActive=true
        grid.widthAnchor.constraint(equalTo:form.widthAnchor).isActive=true
        if scales.count>1 {
            picker.addItem(withTitle:"Choose range…")
            picker.setAccessibilityLabel("Printer RGB scale")
            for scale in scales {picker.addItem(withTitle:"0–\(scale)");picker.lastItem?.tag=scale}
            form.addArrangedSubview(workStack([label("Printer RGB scale"),picker]))
        }else{form.addArrangedSubview(label("\(space) scale · 0–\(scales[0])"))}
        if needsLabReference {
            lab.addItems(withTitles:["Choose white…","D50","D65"])
            lab.setAccessibilityLabel("Lab reference white")
            form.addArrangedSubview(workStack([label("Lab reference white"),lab]))
            let note=NSTextField(wrappingLabelWithString:"Choose the white used to calculate Lab. It can differ from the illuminant. If unsure, export the original XYZ readings.")
            note.font = .preferredFont(forTextStyle:.callout);note.textColor = .secondaryLabelColor
            form.addArrangedSubview(note)
            note.widthAnchor.constraint(lessThanOrEqualTo:form.widthAnchor).isActive=true
        }
        let refresh:()->Void={[weak use,weak picker,weak lab] in
            use?.isEnabled=(scales.count==1 || (picker?.indexOfSelectedItem ?? 0)>0) && (!needsLabReference || (lab?.indexOfSelectedItem ?? 0)>0)
        }
        picker.changed=refresh;lab.changed=refresh;refresh()
        sheet.fitAccessory(form,relativeTo:window,preferredWidth:max(460,grid.preferredViewport().width))
        sheet.beginSheetModal(for:window){answer in
            guard answer == .alertFirstButtonReturn else{completion(.success(nil));return}
            completion(Result{(url,try comparison(picker.selectedItem?.tag ?? scales[0],labReference:lab.titleOfSelectedItem))})
        }
    }
}
