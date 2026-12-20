import AppKit

private func fieldPath(_ keys:[CodingKey])->String {
    keys.reduce(""){value,key in
        if let index=key.intValue {return value+"[\(index)]"}
        return value+(value.isEmpty ? "":".")+key.stringValue
    }
}

func readRecord<T:Decodable>(_ type:T.Type,at url:URL,from snapshot:Data?=nil)throws->T {
    do{return try JSONDecoder().decode(type,from:snapshot ?? Data(contentsOf:url))}
    catch{throw WorkError(failureDetail(error,at:url))}
}

func recordProblem(_ error:DecodingError,in record:String)->String {
    switch error {
    case .keyNotFound(let key,let context):
        return "The required field “"+fieldPath(context.codingPath+[key])+"” is missing from "+record+"."
    case .valueNotFound(_,let context) where !context.codingPath.isEmpty:
        return "The field “"+fieldPath(context.codingPath)+"” has no value in "+record+"."
    case .typeMismatch(_,let context),.dataCorrupted(let context):
        if !context.codingPath.isEmpty {return "The value of “"+fieldPath(context.codingPath)+"” in "+record+" is invalid or unsupported."}
        return "The contents of "+record+" are incomplete or in an unsupported format."
    default:return "There is no readable value in "+record+"."
    }
}

func failureDetail(_ error:Error,at url:URL?=nil)->String {
    let ns=error as NSError
    let file=(ns.userInfo[NSURLErrorKey] as? URL).flatMap{$0.isFileURL ? $0:nil}
    let path=ns.userInfo[NSFilePathErrorKey] as? String ?? file?.path ?? url.flatMap{$0.isFileURL ? $0.path:nil}
    var message=ns.localizedDescription
    var advice=ns.localizedRecoverySuggestion
    switch error {
    case let problem as DecodingError:
        let name=path.map{"“"+URL(fileURLWithPath:$0).lastPathComponent+"”"} ?? "the saved data"
        message=recordProblem(problem,in:name)
        if path != nil {advice="Check that you have the complete file or restore an intact copy."}
    case EncodingError.invalidValue(_,let context):
        let field=fieldPath(context.codingPath)
        message=field.isEmpty ? "The current values can’t be saved.":"The value of “"+field+"” can’t be saved."
        advice="Check the selected settings and numeric values, then try saving again."
    case let problem as CocoaError:
        switch problem.code {
        case .fileReadNoSuchFile,.fileNoSuchFile:
            advice="Check whether the file moved. Reconnect its drive or restore it to the original location."
        case .fileReadNoPermission:
            advice="Check read access to the file and its folder in Finder → Get Info → Sharing & Permissions."
        case .fileWriteNoPermission:
            advice="Check write access to the folder in Finder → Get Info → Sharing & Permissions."
        case .fileWriteVolumeReadOnly:
            advice="Use a writable drive or folder and try again."
        case .fileWriteFileExists:
            advice="Choose another name or move the existing item before trying again."
        case .fileWriteOutOfSpace:
            advice="Free up space on the destination drive and try again."
        case .fileReadCorruptFile:
            advice="Check the file format and try an intact copy from the original source."
        case .fileWriteInvalidFileName,.fileReadInvalidFileName:
            advice="Use a shorter name without a slash or colon and try again."
        default:break
        }
    case let problem as POSIXError:
        switch problem.code {
        case .ENOSPC:advice="Free up space on the destination drive and try again."
        case .EPERM,.EACCES:advice="Check access to this location in Finder → Get Info → Sharing & Permissions."
        case .ENOENT:advice="Check the file location and reconnect the drive if necessary."
        default:break
        }
    default:break
    }
    if !(error is DecodingError || error is EncodingError),let reason=ns.userInfo[NSLocalizedFailureReasonErrorKey] as? String,
       !reason.isEmpty,!message.localizedCaseInsensitiveContains(reason) {message+=" "+reason}
    if let advice,!advice.isEmpty,!message.contains(advice) {message+=" "+advice}
    if let path,!path.isEmpty,!message.contains(path) {message+="\n"+path}
    return message
}

@preconcurrency @MainActor func failureAlert(_ error:Error,operation:String,at url:URL?=nil)->NSAlert {
    let alert=NSAlert()
    alert.messageText=operation.count>120 ? String(operation.prefix(117))+"…":operation
    var detail=failureDetail(error,at:url)
    if operation.count>120 {detail=operation+"\n\n"+detail}
    if detail.count>380 || detail.filter({$0=="\n"}).count>4 {
        let scroll=NSTextView.scrollableTextView()
        scroll.frame=NSRect(x:0,y:0,width:390,height:146)
        if let text=scroll.documentView as? NSTextView {
            text.isEditable=false;text.isRichText=false;text.isSelectable=true
            text.font = .systemFont(ofSize:12);text.textContainerInset=NSSize(width:5,height:5)
            text.string=detail;text.setAccessibilityLabel("Error details")
        }
        alert.accessoryView=scroll
    }else{alert.informativeText=detail}
    return alert
}
