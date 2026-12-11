import Foundation

enum PrinterChannels:String {
    case rgb="RGB",cmy="CMY",cmyk="CMYK"
    init?(_ table:WorkTable) {
        guard table.kind=="CTI3",table.metadata["DEVICE_CLASS"]=="OUTPUT" else{return nil}
        if table.indices(rgbFields) != nil {self = .rgb}
        else if table.indices(["CMYK_C","CMYK_M","CMYK_Y","CMYK_K"]) != nil {self = .cmyk}
        else if table.indices(["CMY_C","CMY_M","CMY_Y"]) != nil {self = .cmy}
        else{return nil}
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
    static let all=[
        BuildOption("A","Manufacturer",.text),BuildOption("M","Model",.text),BuildOption("C","Copyright",.text),
        BuildOption("Zt","Transparent media",.toggle),BuildOption("Zn","Negative",.toggle),BuildOption("Zb","Black and white",.toggle),
        BuildOption("Zi","Profile header intent",.choice(["p","r","s","a"])),BuildOption("b","Inverse table quality",.choice(["l","m","h","u"])),
        BuildOption("ni","Omit device shaper curves",.toggle),BuildOption("np","Omit grid-position curves",.toggle),
        BuildOption("no","Omit PCS shaper curves",.toggle),BuildOption("nc","Omit embedded training data",.toggle),
        BuildOption("R","Restrict white, black and primary values",.toggle),BuildOption("V","Dark-region emphasis",.number(1...4)),
        BuildOption("r","Average measurement deviation (%)",.number(0...100)),
        BuildOption("k","Black generation · z, h, x, r, or p with five curve values",.text),
        BuildOption("K","Black locus · z, h, x, r, or p with five curve values",.text),
        BuildOption("l","Total ink limit (%)",.number(0...400)),BuildOption("L","Black ink limit (%)",.number(0...100)),
        BuildOption("f","Fluorescent whitener compensation",.choice(["Instrument","M0","M1","M2","A","C","D50","D50M2","D65","F5","F8","F10"])),
        BuildOption("fSpectrum","Custom FWA simulation illuminant",.file(["sp"])),
        BuildOption("nP","Colorimetric source gamut for perceptual",.toggle),BuildOption("nS","Colorimetric source gamut for saturation",.toggle),
        BuildOption("nI","Inverse gamut mapping in forward tables",.toggle),
        BuildOption("t","Perceptual table mapping intent",.choice(intents)),BuildOption("T","Saturation table mapping intent",.choice(intents)),
        BuildOption("c","Source viewing condition or parameters",.text),BuildOption("d","Destination viewing condition or parameters",.text),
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
        if !expansion.isEmpty{required.insert("-S")}
        if withImage{required.insert("-g")}
        for option in BuildOption.all where values[option.id]?.isEmpty==false || assets[option.id] != nil {required.insert(option.flag)}
        let missing=required.subtracting(Self.inventory(help)).sorted()
        guard missing.isEmpty else{throw WorkError("The selected colprof does not advertise "+missing.joined(separator:", ")+". Choose compatible settings or a different installation.")}
    }
    func assetName(_ key:String)->String? {
        assets[key].map{"option-"+key+"."+$0.pathExtension.lowercased()}
    }
    func options(matte:Bool,name:String,reference:String?,imageFlags:[String],basis:ProfileBasis,spectral:Bool,channels:PrinterChannels)throws->[String] {
        try TargetDestination.validateName(name)
        guard ["l","m","h","u"].contains(quality),["l","x"].contains(model),["","-s","-S"].contains(mapping) else{throw WorkError("Choose an available quality, table model and mapping rule.")}
        var flags=["-v","-q"+quality,"-a"+model]+(matte ? ["-Zm"]:[])+["-D",name]
        if usesReference {
            guard let reference else{throw WorkError("Choose the source ICC for gamut mapping.")}
            flags += [mapping,reference]
        }else if !mapping.isEmpty {
            guard let n=Double(percent),n.isFinite,(0...100).contains(n) else{throw WorkError("Enter a mapping percentage between 0 and 100.")}
            flags += [mapping,percent]
            if mapping=="-s",!expansion.isEmpty {
                guard let n=Double(expansion),n.isFinite,(0...100).contains(n) else{throw WorkError("Enter an expansion percentage between 0 and 100.")}
                flags += ["-S",expansion]
            }
        }
        guard values["k",default:""].isEmpty || values["K",default:""].isEmpty else{throw WorkError("Choose a black generation rule or a black locus, one at a time.")}
        guard values["f",default:""].isEmpty || assets["fSpectrum"]==nil else{throw WorkError("Choose a named FWA illuminant or a custom spectrum.")}
        for option in BuildOption.all {
            let key=option.id
            let value=values[key,default:""].trimmingCharacters(in:.whitespacesAndNewlines)
            guard !value.isEmpty || assets[key] != nil else{continue}
            if let reason=option.restriction(channels:channels,spectral:spectral){throw WorkError(option.title+". "+reason)}
            if key=="g" && (!usesReference || !imageFlags.isEmpty){throw WorkError("Choose a source ICC and a single image gamut.")}
            switch option.control {
            case .file:
                guard let leaf=assetName(key) else{throw WorkError("Choose the file for "+option.title+".")}
                if key=="Y"{flags += ["-Y","c:"+leaf]}
                else if key=="g"{flags += ["-g",leaf]}
                else if key=="fSpectrum"{flags.append("-f"+leaf)}
            case .toggle:flags.append("-"+key)
            case .number(let range):
                guard let n=Double(value),n.isFinite,range.contains(n) else{throw WorkError("Enter "+option.title+" within "+String(range.lowerBound)+"–"+String(range.upperBound)+".")}
                flags += [option.flag,value]
            case .choice(let choices):
                guard choices.contains(value) else{throw WorkError("Choose an available value for "+option.title+".")}
                if key=="Zi"{flags.append("-Z"+value)}
                else if key=="f"{flags.append("-f"+(value=="Instrument" ? "":value))}
                else{flags.append(option.flag+value)}
            case .text:
                if key=="k" || key=="K" {
                    let parts=value.split(whereSeparator:\.isWhitespace).map(String.init)
                    if parts.count==1,["z","h","x","r"].contains(value){flags.append(option.flag+value)}
                    else if parts.count==6,parts[0]=="p",parts.dropFirst().enumerated().allSatisfy({i,s in Double(s).map{$0.isFinite && $0>=0 && $0<=(i==4 ? 2:1)} ?? false}){
                        flags += [option.flag+"p"]+parts.dropFirst()
                    }else{throw WorkError("Enter a black generation rule or p followed by five numeric curve values.")}
                }else if key=="c" || key=="d" {
                    flags += value.split(whereSeparator:\.isWhitespace).map{option.flag+String($0)}
                }else{flags += [option.flag,value]}
            }
        }
        let abstracts=["pc","pp","ps"].map{assetName($0) ?? ""}
        if let single=assetName("pa") {
            guard abstracts.allSatisfy(\.isEmpty) else{throw WorkError("Choose an abstract profile for all tables or individual profiles per table.")}
            flags += ["-p",single]
        }else if abstracts.contains(where:{!$0.isEmpty}) {flags += ["-p",abstracts.joined(separator:",")]}
        flags += imageFlags
        if spectral {flags += ["-i",basis.light==nil ? basis.illuminant:"viewing-light.sp","-o",basis.observerFile==nil ? basis.observer:"observer.cmf"]}
        return flags+["-O",name+".icc","readings"]
    }
}
