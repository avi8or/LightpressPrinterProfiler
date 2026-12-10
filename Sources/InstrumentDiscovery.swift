import Foundation

/// Requests and callbacks belong to the main queue. One help subprocess supplies all requesters for a given tool.
final class InstrumentDiscovery {
    typealias Reply=(Result<InstrumentPort.Help,Error>)->Void
    private var cached=[URL:InstrumentPort.Help](),pending=[URL:[Reply]]()
    private let worker=DispatchQueue(label:"Lightpress.instrument-discovery",qos:.userInitiated)
    private let executable:(String)throws->URL
    init(executable:@escaping(String)throws->URL=argyllTool){self.executable=executable}
    func request(_ tool:String,active:Bool,refresh:Bool=false,reply:@escaping Reply){
        do {
            let url=try executable(tool)
            if let help=cached[url],active || !refresh{reply(.success(help));return}
            if active {throw WorkError("Finish the current instrument session to check the selected ArgyllCMS installation.")}
            if pending[url] != nil{pending[url]?.append(reply);return}
            pending[url]=[reply]
            worker.async {
                let result=Result{()throws->InstrumentPort.Help in
                    let text=try InstrumentPort.usage(at:url)
                    guard text.localizedCaseInsensitiveContains("usage:") else{throw WorkError("“"+tool+"” did not return its option list. Check the ArgyllCMS installation and retry.")}
                    return InstrumentPort.Help(executable:url,text:text)
                }
                DispatchQueue.main.async{
                    if case .success(let help)=result{self.cached[url]=help}
                    let replies=self.pending.removeValue(forKey:url) ?? []
                    replies.forEach{$0(result)}
                }
            }
        }catch{reply(.failure(error))}
    }
}
