import Foundation

enum PrinterChannels:String {
    case rgb="RGB",cmy="CMY",cmyk="CMYK"
    // colprof averages only these device endpoints to determine paper white
    func isDeviceWhite(_ values:[Double])->Bool {
        values.count==rawValue.count && values.allSatisfy{self == .rgb ? $0>0.999:$0<0.001}
    }
    init?(_ table:WorkTable) {
        guard table.kind=="CTI3",table.metadata["DEVICE_CLASS"]=="OUTPUT" else{return nil}
        guard let map=ColumnMap.standard(table),let space=map.printerSpace(in:table),
              let channels=Self(rawValue:space) else{return nil}
        self=channels
    }
}

extension WorkTable {
    func fwaRestriction(mode:String?)->String? {
        guard CandidateBuild.spectral(self) else{return "Whitener compensation needs spectral readings."}
        let filter=metadata["INSTRUMENT_FILTER"]?.uppercased().filter(\.isLetter) ?? ""
        let conditions=Set([mode,ChartAcquisition.declaredMode(self)].compactMap{$0})
        guard conditions.isDisjoint(with:["M2","M3"]),!filter.contains("UVCUT"),!filter.contains("POLAR") else{
            return "UV-cut and polarized measurements cannot estimate fluorescent whiteners. Measure with UV present or turn off compensation."
        }
        guard conditions.count==1,conditions.isSubset(of:["M0","M1"]) else{
            return "Confirm an M0 or M1 measurement condition before using whitener compensation."
        }
        // ArgyllCMS 3.5.0 spectro/insttypes.c supplies source spectra for these printer instruments only
        let supported=["X-Rite DTP20","X-Rite DTP22","X-Rite DTP41","X-Rite DTP51","GretagMacbeth Spectrolino",
                       "GretagMacbeth SpectroScan","GretagMacbeth SpectroScanT","Spectrocam","GretagMacbeth i1 Pro",
                       "X-Rite i1 Pro","X-Rite i1 Pro 2","X-Rite i1 Pro 3"]
        let name=metadata["TARGET_INSTRUMENT"]?.replacingOccurrences(of:"Xrite ",with:"X-Rite ") ?? ""
        guard supported.contains(name) else{
            return "Whitener compensation requires an instrument with a known UV source in ArgyllCMS. Check TARGET_INSTRUMENT or turn off compensation."
        }
        return nil
    }
}

struct BuildOption:Identifiable {
    enum Control {case toggle,text,number(ClosedRange<Double>),choice([String]),file([String])}
    let id:String,title:String,control:Control
    init(_ id:String,_ title:String,_ control:Control){self.id=id;self.title=title;self.control=control}
    var flag:String {switch id {
    case "Zt","Zn","Zb","Zi":return "-Z"
    case "pa","pc","pp","ps":return "-p"
    case "fSpectrum":return "-f"
    default:return "-"+id
    }}
    static let intents=["a","aw","aa","r","la","p","pa","lp","ms","s","al","rl"]
    static let viewingPresets=[
        ("pc","Critical print evaluation"),("pp","Practical print viewing"),("pe","Print evaluation · CIE 116"),
        ("pm","Print with partial midtone adaptation"),("mb","Bright monitor in bright surroundings"),
        ("mt","Monitor in typical surroundings"),("md","Monitor in the dark"),("jm","Projector in dim surroundings"),
        ("jd","Projector in the dark"),("tv","TV or film studio"),("pcd","Photo CD outdoors"),
        ("ob","Bright outdoor scene"),("cx","Transparency on a light box")
    ]
    var presets:[(String,String)] {
        switch id {
        case "c","d":return Self.viewingPresets
        case "k","K":return [("z","No black"),("h","Half black"),("x","Maximum black"),("r","Black ramp")]
        default:return []
        }
    }
    func applyingPreset(_ code:String,to value:String)->String {
        guard id=="c" || id=="d" else{return code}
        // Argyll encodes individual viewing overrides as key:value tokens
        let parameters=value.split(whereSeparator:\.isWhitespace).filter{$0.contains(":")}.map(String.init)
        return ([code]+parameters).joined(separator:" ")
    }
    func choiceTitle(_ code:String)->String {
        let name:String?
        switch id {
        case "Zi":name=["p":"Perceptual","r":"Relative colorimetric","s":"Saturation","a":"Absolute colorimetric"][code]
        case "b":name=["l":"Low","m":"Medium","h":"High","u":"Ultra (experimental)"][code]
        case "t","T":
            name=["a":"Absolute colorimetric · Jab","aw":"Absolute scaled to white","aa":"Absolute appearance",
                  "r":"White-matched appearance","la":"Luminance matched","p":"Perceptual","pa":"Perceptual appearance",
                  "lp":"Preserve luminance","ms":"Saturation","s":"Enhanced saturation",
                  "al":"Absolute colorimetric · Lab","rl":"White-matched colorimetric · Lab"][code]
        case "f" where code=="Instrument":return "Use viewing illuminant"
        default:return code
        }
        return name.map{$0+" ("+code+")"} ?? code
    }
    static let all=[
        BuildOption("A","Manufacturer",.text),BuildOption("M","Model",.text),BuildOption("C","Copyright",.text),
        BuildOption("Zt","Transparent media",.toggle),BuildOption("Zn","Negative",.toggle),BuildOption("Zb","Black and white",.toggle),
        BuildOption("Zi","Profile header intent",.choice(["p","r","s","a"])),BuildOption("b","Inverse table quality",.choice(["l","m","h","u"])),
        BuildOption("ni","Omit device shaper curves",.toggle),BuildOption("np","Omit grid-position curves",.toggle),
        BuildOption("no","Omit PCS shaper curves",.toggle),BuildOption("nc","Omit embedded training data",.toggle),
        BuildOption("R","Restrict white, black and primary values",.toggle),
        // colprof 3.5.0 advertises -V 4 but rejects values above 3
        BuildOption("V","Dark-region emphasis",.number(1...3)),
        BuildOption("r","Average measurement deviation (%)",.number(0...100)),
        BuildOption("k","Black generation",.text),BuildOption("K","Black locus",.text),
        BuildOption("l","Total ink limit (%)",.number(0...400)),BuildOption("L","Black ink limit (%)",.number(0...100)),
        BuildOption("f","Fluorescent whitener compensation",.choice(["Instrument","M0","M1","M2","A","C","D50","D50M2","D65","F5","F8","F10"])),
        BuildOption("fSpectrum","Custom FWA simulation illuminant",.file(["sp"])),
        BuildOption("nP","Colorimetric source gamut for perceptual",.toggle),BuildOption("nS","Colorimetric source gamut for saturation",.toggle),
        BuildOption("nI","Inverse gamut mapping in forward tables",.toggle),
        BuildOption("t","Perceptual table mapping intent",.choice(intents)),BuildOption("T","Saturation table mapping intent",.choice(intents)),
        BuildOption("c","Source viewing condition",.text),BuildOption("d","Destination viewing condition",.text),
        BuildOption("g","Image gamut",.file(["gam"])),BuildOption("pa","Abstract profile for all tables",.file(["icc","icm"])),
        BuildOption("pc","Colorimetric abstract profile",.file(["icc","icm"])),
        BuildOption("pp","Perceptual abstract profile",.file(["icc","icm"])),BuildOption("ps","Saturation abstract profile",.file(["icc","icm"])),
        BuildOption("Y","Calibration override",.file(["cal"])),BuildOption("P","Save gamut-mapping diagnostics",.toggle),
        BuildOption("H","Characterization target tag",.text)
    ]
    func restriction(channels:PrinterChannels,spectral:Bool)->String? {
        if ["k","K","l","L","Y"].contains(id),channels != .cmyk{return "Requires CMYK printer measurements."}
        if ["f","fSpectrum"].contains(id),!spectral{return "Requires spectral measurements from a compatible instrument."}
        return nil
    }
}

struct PrinterBuildProblem:LocalizedError {
    let field:String?,message:String
    init(_ field:String?,_ message:String){self.field=field;self.message=message}
    var errorDescription:String? {message}
}

struct PrinterBuildRecipe:Codable {
    var quality="h",model="l",mapping="-s",source="Adobe RGB (1998)",percent="",expansion=""
    var values=["Zi":"p","t":"p","c":"mt","d":"pp"]
    var assets=[String:URL]()
    init(){}
    private enum CodingKeys:String,CodingKey {case quality,model,mapping,source,percent,expansion,values,assets}
    init(from decoder:Decoder)throws {
        let stored=try decoder.container(keyedBy:CodingKeys.self)
        quality=try stored.decode(String.self,forKey:.quality);model=try stored.decode(String.self,forKey:.model)
        mapping=try stored.decode(String.self,forKey:.mapping);source=try stored.decode(String.self,forKey:.source)
        percent=try stored.decode(String.self,forKey:.percent);expansion=try stored.decodeIfPresent(String.self,forKey:.expansion) ?? ""
        values=try stored.decode([String:String].self,forKey:.values);assets=try stored.decode([String:URL].self,forKey:.assets)
    }
    var usesReference:Bool {mapping != "" && source != "Percentage"}
    var activeRecipe:Self {
        var submitted=self
        submitted.assets=assets.filter{mappingRestriction($0.key)==nil}
        return submitted
    }
    var usesFWA:Bool {values["f"]?.isEmpty==false || assets["fSpectrum"] != nil}
    var separateSaturation:Bool {
        mapping=="-S" || mapping=="-s" && (source=="Percentage" && !expansion.isEmpty || values["T"]?.isEmpty==false)
    }
    func mappingRestriction(_ key:String)->String? {
        if mapping.isEmpty,["t","T","c","d","nP","nS","nI","P","g"].contains(key){return "Choose gamut mapping to use this option."}
        if key=="nS",!separateSaturation{return "Requires a separate saturation table."}
        return nil
    }
    private enum MappingSpace {case jab,absoluteJab,lab,absoluteLab}
    private func mappingSpace(_ key:String)->MappingSpace {
        switch values[key] {
        case "a","aw":return .absoluteJab
        case "al":return .absoluteLab
        case "rl":return .lab
        default:return .jab
        }
    }
    func imageGamutFlags()throws->[String] {
        guard usesReference else{
            throw WorkError("Choose a baseline mapped from a full source ICC gamut to use an image.")
        }
        guard mapping != "-S" || values["sourceCompression"]?.isEmpty != false else{
            throw WorkError("ICC compression rules out an image gamut. Choose another baseline to use artwork. With compression, a different ICC can produce the same tables.")
        }
        let colorimetric=values["nP"]?.isEmpty==false
        guard !separateSaturation || (colorimetric && values["nS"]?.isEmpty==false && mappingSpace("t")==mappingSpace("T")) else{
            throw WorkError("This profile uses separate source intents. Choose an ICC baseline with one mapping table or the same colorimetric source for both tables.")
        }
        // Mirror profout.c’s PCS and source intent together because a viewing override forces tiffgamut into Jab
        switch mappingSpace("t") {
        case .absoluteJab:
            throw WorkError("This mapping uses a common white derived from both profiles. Choose a baseline without absolute appearance mapping.")
        case .lab:return ["-pl",colorimetric ? "-ir":"-ip"]
        case .absoluteLab:return ["-pl",colorimetric ? "-ia":"-iP"]
        case .jab:
            let viewing=values["c",default:""].split(whereSeparator:\.isWhitespace).map{"-c"+String($0)}
            return ["-pj",colorimetric ? "-ir":"-ip"]+viewing
        }
    }
    static func inventory(_ help:String)->Set<String> {
        Set(help.components(separatedBy:.newlines).compactMap{line in
            guard line.hasPrefix(" -"),let word=line.split(whereSeparator:\.isWhitespace).first else{return nil}
            return String(word)
        })
    }
    static let namedFlags:Set<String>=Set(BuildOption.all.map(\.flag)).union(["-v","-q","-a","-s","-S","-Z","-D","-O","-i","-o","-u","-ua","-uc","-B"])
    func checkInstalled(_ help:String,spectral:Bool,withImage:Bool)throws {
        var required:Set<String>=["-v","-q","-a","-Z","-D","-O"]
        if spectral {required.formUnion(["-i","-o"])}
        if !mapping.isEmpty{required.insert(mapping)}
        if mapping=="-s",source=="Percentage",!expansion.isEmpty{required.insert("-S")}
        if withImage{required.insert("-g")}
        for option in BuildOption.all where mappingRestriction(option.id)==nil && (values[option.id]?.isEmpty==false || assets[option.id] != nil) {required.insert(option.flag)}
        let missing=required.subtracting(Self.inventory(help)).sorted()
        guard missing.isEmpty else{throw WorkError("This version of colprof doesn’t list "+missing.joined(separator:", ")+". Change those settings or choose another ArgyllCMS installation.")}
    }
    func assetName(_ key:String)->String? {
        guard mappingRestriction(key)==nil else{return nil}
        return assets[key].map{"option-"+key+"."+$0.pathExtension.lowercased()}
    }
    func options(matte:Bool,name:String,reference:String?,imageFlags:[String],basis:ProfileBasis,spectral:Bool,channels:PrinterChannels)throws->[String] {
        do{try TargetDestination.validateName(name)}
        catch{throw PrinterBuildProblem("name","Enter a short profile name without slashes or colons. Don’t start with a dot or dash.")}
        guard ["l","m","h","u"].contains(quality),["l","x"].contains(model),["","-s","-S"].contains(mapping) else{throw WorkError("Choose an available quality, table model and mapping rule.")}
        func percentage(_ text:String,key:String,expands:Bool)throws->String {
            // colprof can parse a non-digit as a filename and 100% expansion collapses the gamut
            let limit=expands ? 99:100
            guard text.utf8.allSatisfy({(48...57).contains($0)}),let n=Int(text),(1...limit).contains(n) else{
                throw PrinterBuildProblem(key,"Enter a whole percentage from 1 to \(limit) using digits only.")
            }
            return String(n)
        }
        if separateSaturation,mappingSpace("t") != mappingSpace("T"){
            throw PrinterBuildProblem("T","Use the same mapping space for the perceptual and saturation intents. Match Lab, absolute Lab, Jab or absolute Jab on both tables.")
        }
        // colprof 3.5.0 stores each non-ASCII character in these ICC text tags as “?”
        func tagText(_ text:String,field:String,title:String)throws->String {
            let plain=text.replacingOccurrences(of:"·",with:"-").applyingTransform(StringTransform("Any-Latin; Latin-ASCII"),reverse:false) ?? text
            guard plain.utf8.allSatisfy({$0<128}) else{
                let kept=Set(plain.filter{!$0.isASCII}).sorted().map(String.init).joined(separator:" ")
                throw PrinterBuildProblem(field,"ICC text fields can’t store “\(kept)”. Remove it from “\(title)”.")
            }
            guard !plain.hasPrefix("-") else{throw PrinterBuildProblem(field,"Don’t start “\(title)” with a dash.")}
            return plain
        }
        var flags=["-v","-q"+quality,"-a"+model]+(matte ? ["-Zm"]:[])+["-D",try tagText(name,field:"name",title:"Profile name")]
        if usesReference {
            guard let reference else{throw PrinterBuildProblem("reference","Choose the source ICC for gamut mapping.")}
            flags += [mapping,reference]
            if mapping=="-S",let compression=values["sourceCompression"],!compression.isEmpty {
                guard assets["g"]==nil,imageFlags.isEmpty else{throw PrinterBuildProblem("sourceCompression","Clear the ICC compression percentage to use an image gamut.")}
                flags += ["-S",try percentage(compression,key:"sourceCompression",expands:true)]
            }
        }else if !mapping.isEmpty {
            flags += [mapping,try percentage(percent,key:"percent",expands:mapping=="-S" || separateSaturation && expansion.isEmpty)]
            if mapping=="-s",!expansion.isEmpty {
                flags += ["-S",try percentage(expansion,key:"expansion",expands:true)]
            }
        }
        guard values["k",default:""].isEmpty || values["K",default:""].isEmpty else{throw PrinterBuildProblem("K","Choose either black generation or a black locus. Clear the other field.")}
        guard values["f",default:""].isEmpty || assets["fSpectrum"]==nil else{throw PrinterBuildProblem("f","Choose a named FWA illuminant or a custom spectrum.")}
        for option in BuildOption.all {
            let key=option.id
            if mappingRestriction(key) != nil {continue}
            let value=values[key,default:""].trimmingCharacters(in:.whitespacesAndNewlines)
            guard !value.isEmpty || assets[key] != nil else{continue}
            if let reason=option.restriction(channels:channels,spectral:spectral){throw WorkError(option.title+". "+reason)}
            if key=="g" && (!usesReference || !imageFlags.isEmpty){throw PrinterBuildProblem("g","Choose a source ICC or clear the image gamut.")}
            switch option.control {
            case .file:
                guard let leaf=assetName(key) else{throw PrinterBuildProblem(key,"Choose the file for "+option.title+".")}
                if key=="Y"{flags += ["-Y","c:"+leaf]}
                else if key=="g"{flags += ["-g",leaf]}
                else if key=="fSpectrum"{flags.append("-f"+leaf)}
            case .toggle:flags.append("-"+key)
            case .number(let range):
                guard let n=Double(value),n.isFinite,range.contains(n) else{throw PrinterBuildProblem(key,"For “"+option.title+"”, enter a value from "+range.lowerBound.formatted()+" to "+range.upperBound.formatted()+".")}
                flags += [option.flag,value]
            case .choice(let choices):
                guard choices.contains(value) else{throw PrinterBuildProblem(key,"Choose an available value for "+option.title+".")}
                if key=="Zi"{flags.append("-Z"+value)}
                else if key=="f"{flags.append("-f"+(value=="Instrument" ? "":value))}
                else{flags.append(option.flag+value)}
            case .text:
                if key=="k" || key=="K" {
                    let parts=value.split(whereSeparator:\.isWhitespace).map(String.init)
                    if parts.count==1,["z","h","x","r"].contains(value){flags.append(option.flag+value)}
                    else if parts.count==6,parts[0]=="p",parts.dropFirst().enumerated().allSatisfy({i,s in Double(s).map{$0.isFinite && $0>=0 && $0<=(i==4 ? 2:1)} ?? false}){
                        flags += [option.flag+"p"]+parts.dropFirst()
                    }else{throw PrinterBuildProblem(key,"Choose a preset or enter p followed by five curve values.")}
                }else if key=="c" || key=="d" {
                    flags += value.split(whereSeparator:\.isWhitespace).map{option.flag+String($0)}
                }else{flags += [option.flag,try tagText(value,field:key,title:option.title)]}
            }
        }
        let abstracts=["pc","pp","ps"].map{assetName($0) ?? ""}
        if let single=assetName("pa") {
            guard abstracts.allSatisfy(\.isEmpty) else{throw PrinterBuildProblem("pa","Choose one abstract profile for all tables or a separate profile for each table.")}
            flags += ["-p",single]
        }else if abstracts.contains(where:{!$0.isEmpty}) {flags += ["-p",abstracts.joined(separator:",")]}
        flags += imageFlags
        if spectral {flags += ["-i",basis.light==nil ? basis.illuminant:"viewing-light.sp","-o",basis.observerFile==nil ? basis.observer:"observer.cmf"]}
        return flags+["-O",name+".icc","readings"]
    }
}
