import Foundation
import IOKit

/// Call on the main queue because cached replies and immediate failures run synchronously
final class InstrumentDiscovery {
    typealias Reply=(Result<InstrumentPort.Help,Error>)->Void
    static func sessionLabel(model:String?,simulated:Bool)->String {
        (simulated ? "Simulated ":"")+(model ?? "instrument")
    }
    static func portMessages(ports:[String],selected:String?,cached:Bool,failure:String?)->(idle:String,guidance:String) {
        var lines=[String]()
        if let failure {lines.append(failure)}
        if cached {lines.append("Using the current session’s port list. Refresh after disconnecting.")}
        if ports.isEmpty,failure==nil {lines.append("No ports reported. Connect the device and choose “Refresh”.")}
        if let selected,!ports.contains(selected),failure==nil {lines.append("Saved port “"+selected+"” isn’t in the list.")}
        let idle:String
        var detail="ArgyllCMS listed "+String(ports.count)+(ports.count==1 ? " communication port.":" communication ports.")
        if failure != nil {idle="Discovery failed · See Settings"}
        else if let port=selected ?? ports.first,ports.contains(port) {
            // A serial endpoint can appear in ArgyllCMS’s -c list without a reader attached
            if !port.hasPrefix("/dev/") || InstrumentDriver.family(port) != nil {idle="Detected · idle · "+port}
            else if selected != nil {
                idle="Port available · device unconfirmed · "+port
                detail="ArgyllCMS lists this serial port. Connect to confirm the instrument."
            }else if let reader=ports.dropFirst().first(where:{InstrumentDriver.family($0) != nil}) {
                idle="Reader listed · choose a port in Settings"
                detail="“First listed” uses a serial port. To use "+reader+", select it in the Port menu."
            }else{
                idle="No instrument identified"
                detail="A serial port is listed. Connect a reader and choose “Refresh”, or select its port manually."
            }
        }else{idle=selected.map{"Unavailable · "+$0} ?? "No instrument detected"}
        return (idle,lines.isEmpty ? detail:lines.joined(separator:" "))
    }
    private var cached=[URL:InstrumentPort.Help](),pending=[URL:[Reply]]()
    private var afterChange=[URL:[(active:()->Bool,reply:Reply)]]()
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
    func request(_ tool:String,active:@autoclosure @escaping()->Bool,refresh:Bool=false,reply:@escaping Reply){
        do {
            let url=try executable(tool),busy=active()
            if let help=cached[url],busy || !refresh{reply(.success(help));return}
            if busy {throw WorkError("Finish the current instrument session to check the selected ArgyllCMS installation.")}
            if pending[url] != nil {
                // The run under way may have listed its ports before the change behind this refresh
                if refresh {afterChange[url,default:[]].append((active,reply))} else {pending[url]?.append(reply)}
                return
            }
            pending[url]=[reply]
            worker.async {
                let result=Result{()throws->InstrumentPort.Help in
                    let text=try InstrumentPort.usage(at:url)
                    guard text.localizedCaseInsensitiveContains("usage:") else{
                        let reason=ArgyllFailure.diagnostic(text).map{"\n"+String($0.prefix(400))+"\n"} ?? " "
                        throw WorkError("“"+url.path+"” did not return its option list."+reason+ArgyllInstallation.help)
                    }
                    return InstrumentPort.Help(executable:url,text:text)
                }
                DispatchQueue.main.async{
                    if case .success(let help)=result{self.cached[url]=help}
                    let replies=self.pending.removeValue(forKey:url) ?? []
                    replies.forEach{$0(result)}
                    for (active,reply) in self.afterChange.removeValue(forKey:url) ?? [] {
                        // The first of these starts a run that also covers the others
                        if self.pending[url] != nil,!active() {self.pending[url]?.append(reply)}
                        else {self.request(tool,active:active(),refresh:true,reply:reply)}
                    }
                }
            }
        }catch{reply(.failure(error))}
    }
}
