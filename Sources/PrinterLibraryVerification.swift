import Foundation

func verifyPrinterLibrary(in root:URL)throws {
    typealias Store=PrinterLibraryStore
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
    guard let defaults=UserDefaults(suiteName:root.appendingPathComponent("Test Library").path),
          case .new(let blank)=Store.read(defaults),blank.isEmpty else{throw WorkError("Expected an isolated printer library.")}
    let id=UUID(),old=["printer":["Retired":["printerModel":"Retired"]]]
    defaults.set(old,forKey:Store.legacyKey)
    guard case .new(let initial)=Store.read(defaults),initial==old else{throw WorkError("Legacy printers weren’t found.")}
    let library=Store.Library(records:["printer":["Inkjet":["printerModel":"Inkjet"]]],
                              identities:Store.Identities(current:["printer":["Inkjet":id]]))
    try Store.save(library,in:defaults)
    let data=try PropertyListEncoder().encode(library)
    var fields=try PropertyListSerialization.propertyList(from:data,format:nil) as! [String:Any]
    fields["future"]="retain"
    let original=try PropertyListSerialization.data(fromPropertyList:fields,format:.binary,options:0)
    defaults.set(original,forKey:Store.currentKey)
    guard case .current(let saved)=Store.read(defaults),saved.identities.current["printer"]?["Inkjet"]==id,
          defaults.data(forKey:Store.currentKey)==original else{throw WorkError("Startup replaced the current library.")}
    try Store.save(saved,in:defaults)
    guard let edited=defaults.data(forKey:Store.currentKey),
          let after=try PropertyListSerialization.propertyList(from:edited,format:nil) as? [String:Any],
          after["future"] as? String=="retain" else{throw WorkError("An edit dropped newer library fields.")}
    let missingID=try PropertyListEncoder().encode(Store.Library(records:library.records,identities:Store.Identities()))
    let duplicateID=try PropertyListEncoder().encode(Store.Library(records:["paper":["Matte":[:],"Satin":[:]]],
        identities:Store.Identities(current:["paper":["Matte":id,"Satin":id]])))
    defaults.set(duplicateID,forKey:Store.currentKey)
    guard case .unavailable(let issue)=Store.read(defaults),["paper","Matte","Satin"].allSatisfy({issue.contains($0)}) else{
        throw WorkError("The printer library didn’t identify both conflicting paper records.")
    }
    let truncated=Data(original.prefix(12))
    let wrapped=try PropertyListSerialization.data(fromPropertyList:[Store.currentKey:original],format:.binary,options:0)
    let replacement=try Store.restoredData(wrapped)
    guard replacement==original else{throw WorkError("The replacement library lost its original data.")}
    for (index,value) in ([missingID,"Unsupported version",truncated] as [Any]).enumerated() {
        defaults.set(value,forKey:Store.currentKey)
        guard case .unavailable(let detail)=Store.read(defaults),!detail.isEmpty,index != 0 || detail.contains("Inkjet") else{
            throw WorkError("An unreadable library lost the cause or fell back to old printers.")
        }
        let backup=root.appendingPathComponent("Library \(index).plist")
        try data.write(to:backup)
        guard (try? Store.save(library,in:defaults))==nil,
              (try? Store.recover(defaults,backup:backup,replacement:nil))==nil,try Data(contentsOf:backup)==data,
              (defaults.object(forKey:Store.currentKey) as? NSObject)?.isEqual(value)==true else{throw WorkError("A failed recovery overwrote a library.")}
        let fresh=root.appendingPathComponent("Backup \(index).plist")
        let restored=try Store.recover(defaults,backup:fresh,replacement:index==1 ? nil:replacement)
        let copy=try PropertyListSerialization.propertyList(from:Data(contentsOf:fresh),format:nil) as? [String:Any]
        guard (copy?[Store.currentKey] as? NSObject)?.isEqual(value)==true,case .current=Store.read(defaults),
              index==1 ? restored.records.isEmpty:restored.identities.current["printer"]?["Inkjet"]==id else{
            throw WorkError("Couldn’t back up and recover a printer library.")
        }
    }
    let older=try PropertyListSerialization.data(fromPropertyList:[Store.legacyKey:old,"NSWindow Frame":"0 0 1 1"],format:.binary,options:0)
    let upgraded=try Store.decode(Store.restoredData(older))
    guard upgraded.records==old,let retired=upgraded.identities.current["printer"]?["Retired"],
          upgraded.identities.legacy["printer"]?["Retired"]==retired else{throw WorkError("Restoring older preferences lost a printer or its identifier.")}
    let mixed=try PropertyListSerialization.data(fromPropertyList:[Store.legacyKey:old,Store.currentKey:original],format:.binary,options:0)
    guard try Store.restoredData(mixed)==original else{throw WorkError("Restoring preferences chose the older library over the current one.")}
    let damaged=["printer":["Retired":7]] as [String:Any],backup=root.appendingPathComponent("Backup legacy.plist")
    defaults.removeObject(forKey:Store.currentKey);defaults.set(damaged,forKey:Store.legacyKey)
    guard case .unavailable=Store.read(defaults) else{throw WorkError("A damaged older library was opened.")}
    _=try Store.recover(defaults,backup:backup,replacement:nil)
    let kept=try PropertyListSerialization.propertyList(from:Data(contentsOf:backup),format:nil) as? NSDictionary
    guard kept?.isEqual(to:[Store.legacyKey:damaged])==true,case .current=Store.read(defaults) else{
        throw WorkError("Recovery did not back up a damaged older library before replacing it.")
    }
    guard Store.needsName(automatic:"",hasSelection:false),Store.needsName(automatic:"Inkjet",hasSelection:true),
          !Store.needsName(automatic:"Inkjet",hasSelection:false) else{throw WorkError("A partial preset needs a way to supply a name.")}
    print("Verified legacy, current, extended and damaged printer libraries, protected backups, explicit recovery and partial preset naming.")
}
