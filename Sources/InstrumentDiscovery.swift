import Foundation
import IOKit

/// Requests and callbacks belong to the main queue. One help subprocess supplies all requesters for a given tool.
final class InstrumentDiscovery {
    typealias Reply=(Result<InstrumentPort.Help,Error>)->Void
    private var cached=[URL:InstrumentPort.Help](),pending=[URL:[Reply]]()
    private let worker=DispatchQueue(label:"Lightpress.instrument-discovery",qos:.userInitiated)
    private let executable:(String)throws->URL
    private var notificationPort:IONotificationPortRef?,arrivals:io_iterator_t=0,departures:io_iterator_t=0
    private var changed:(()->Void)?,refreshWork:DispatchWorkItem?
    func observeUSB(_ action:@escaping()->Void) {
        guard notificationPort==nil,let port=IONotificationPortCreate(kIOMainPortDefault) else{return}
        changed=action;notificationPort=port;IONotificationPortSetDispatchQueue(port,.main)
        let notify:IOServiceMatchingCallback={context,iterator in
            var device=IOIteratorNext(iterator)
            while device != 0{IOObjectRelease(device);device=IOIteratorNext(iterator)}
            guard let context else{return}
            let owner=Unmanaged<InstrumentDiscovery>.fromOpaque(context).takeUnretainedValue()
            owner.refreshWork?.cancel()
            let task=DispatchWorkItem{[weak owner] in owner?.changed?()}
            owner.refreshWork=task;DispatchQueue.main.asyncAfter(deadline:.now()+0.5,execute:task)
        }
        let context=Unmanaged.passUnretained(self).toOpaque()
        for addition in [true,false] {
            var iterator:io_iterator_t=0
            let event=addition ? kIOFirstMatchNotification:kIOTerminatedNotification
            guard IOServiceAddMatchingNotification(port,event,IOServiceMatching("IOUSBHostDevice"),notify,context,&iterator)==KERN_SUCCESS else{continue}
            if addition{arrivals=iterator}else{departures=iterator}
            var device=IOIteratorNext(iterator)
            while device != 0{IOObjectRelease(device);device=IOIteratorNext(iterator)}
        }
    }
    deinit {
        refreshWork?.cancel()
        if arrivals != 0{IOObjectRelease(arrivals)};if departures != 0{IOObjectRelease(departures)}
        if let notificationPort{IONotificationPortDestroy(notificationPort)}
    }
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
