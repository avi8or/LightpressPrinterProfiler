import Foundation

enum PrinterLibraryStore {
    typealias Records=[String:[String:[String:String]]]
    struct Identities:Codable {
        var current=[String:[String:UUID]](),legacy=[String:[String:UUID]]()
    }
    struct Library:Codable {
        let records:Records,identities:Identities
        var setupComponents:[String:[String:UUID]]?
    }
    enum State {
        case new(Records)
        case current(Library)
        case unavailable(String)
    }
    static let currentKey="printerSetup.library.v2",legacyKey="printerSetup.library.v1"
    static let problem="Lightpress couldn’t read the saved printer and paper library. Your projects and their print settings are still available."

    static func read(_ defaults:UserDefaults)->State {
        if let value=defaults.object(forKey:currentKey) {
            guard let bytes=value as? Data else{return .unavailable("The saved printer library has an unsupported format.")}
            do{return .current(try decode(bytes))}
            catch{return .unavailable(failureDetail(error))}
        }
        guard let old=defaults.object(forKey:legacyKey) else{return .new([:])}
        guard let records=old as? Records else{return .unavailable("The older printer library contains an unsupported record.")}
        return .new(records)
    }
    static func decode(_ bytes:Data)throws->Library {
        let saved=try PropertyListDecoder().decode(Library.self,from:bytes)
        for (scope,records) in saved.records {
            var owners=[UUID:String]()
            for name in records.keys.sorted() {
                guard let id=saved.identities.current[scope]?[name] else{
                    throw WorkError("The saved \(scope) “\(name)” has no identifier.")
                }
                if let other=owners.updateValue(name,forKey:id) {
                    throw WorkError("The saved \(scope) records “\(other)” and “\(name)” have the same identifier.")
                }
            }
        }
        return saved
    }
    static func needsName(automatic:String,hasSelection:Bool)->Bool {
        hasSelection || automatic.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
    }

    static func save(_ library:Library,in defaults:UserDefaults)throws {
        if case .unavailable(let issue)=read(defaults) {throw WorkError(issue+" Choose Recover Library… in Printer Setup.")}
        let data=try PropertyListEncoder().encode(library)
        guard let previous=defaults.data(forKey:currentKey),
              var saved=try PropertyListSerialization.propertyList(from:previous,format:nil) as? [String:Any],
              let update=try PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any] else{
            defaults.set(data,forKey:currentKey)
            return
        }
        // Older versions of Lightpress must preserve unfamiliar fields in a readable library
        var identities=saved["identities"] as? [String:Any] ?? [:]
        identities.merge(update["identities"] as? [String:Any] ?? [:]){_,value in value}
        saved.merge(update){_,value in value}
        saved["identities"]=identities
        defaults.set(try PropertyListSerialization.data(fromPropertyList:saved,format:.binary,options:0),forKey:currentKey)
    }

    static func restoredData(_ input:Data)throws->Data {
        let contents=try PropertyListSerialization.propertyList(from:input,format:nil) as? [String:Any]
        // Preferences from before version 2 hold only the records
        if contents?[currentKey]==nil,let records=contents?[legacyKey] as? Records {
            let ids=records.mapValues{$0.mapValues{_ in UUID()}}
            return try PropertyListEncoder().encode(Library(records:records,identities:Identities(current:ids,legacy:ids)))
        }
        let data=contents?[currentKey] as? Data ?? input
        _=try decode(data)
        return data
    }

    static func recover(_ defaults:UserDefaults,backup:URL,replacement:Data?)throws->Library {
        guard case .unavailable=read(defaults) else{throw WorkError("The library changed. Reopen Lightpress before trying again.")}
        let saved=try replacement.map(decode) ?? Library(records:[:],identities:Identities())
        let bytes=try replacement ?? PropertyListEncoder().encode(saved)
        let key=defaults.object(forKey:currentKey)==nil ? legacyKey:currentKey
        guard let value=defaults.object(forKey:key) else{throw WorkError(problem)}
        let original=[key:value]
        let encoded=try PropertyListSerialization.data(fromPropertyList:original,format:.binary,options:0)
        try encoded.write(to:backup,options:.withoutOverwriting)
        guard try Data(contentsOf:backup)==encoded,
              let current=defaults.object(forKey:key),NSDictionary(dictionary:original).isEqual(to:[key:current]),
              case .unavailable=read(defaults) else{throw WorkError("The library or backup changed. Nothing was reset.")}
        defaults.set(bytes,forKey:currentKey)
        return saved
    }
}
