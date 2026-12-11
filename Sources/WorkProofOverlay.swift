import SwiftUI

enum ProofOverlayMetric:String,CaseIterable,Codable {
    case flags="Out-of-gamut pixels",shift="Predicted color shift",difference="Difference between A and B",roundTrip="Transform round-trip error"
    var unit:String {self == .shift ? "ΔE00":"ΔE*ab"}
    var thresholdRange:ClosedRange<Double> {0...(self == .shift ? 100:400)}
    var detail:String {switch self {
    case .flags:return "Colors flagged by the printer profile’s gamut check."
    case .shift:return "Original artwork and predicted print, relative to paper white."
    case .difference:return "Matching pixels of A and B, each relative to its paper white."
    case .roundTrip:return "Relative colorimetric conversion through the profile and back."
    }}
}
enum ProofOverlaySide:String,CaseIterable,Codable {case a="A",b="B",either="Either side",both="Both sides"}
struct ProofOverlaySettings:Codable {
    var metric=ProofOverlayMetric.flags,side=ProofOverlaySide.a
    var thresholds:[ProofOverlayMetric:Double]=[.shift:3,.difference:2,.roundTrip:3]
    var graded=true,customBands=false
}
final class ProofOverlayControls:ObservableObject {
    @Published var metric=ProofOverlayMetric.flags
    @Published var side=ProofOverlaySide.a
    @Published var thresholds:[ProofOverlayMetric:Double]=[.shift:3,.difference:2,.roundTrip:3]
    @Published var graded=true
    @Published var customBands=false
    @Published var result=""
    @Published var available=true
    var changed:()->Void={}
    private var sliderRefresh:DispatchWorkItem?
    var threshold:Double{thresholds[metric] ?? 0}
    func slideThreshold(_ value:Double){
        thresholds[metric]=value
        guard sliderRefresh==nil else{return}
        let work=DispatchWorkItem{[weak self] in self?.finishSliding()}
        sliderRefresh=work;DispatchQueue.main.asyncAfter(deadline:.now()+0.08,execute:work)
    }
    func finishSliding(){sliderRefresh?.cancel();sliderRefresh=nil;changed()}
    func commitThreshold(_ value:Double)->Bool {
        guard value.isFinite,metric.thresholdRange.contains(value) else{return false}
        thresholds[metric]=value;finishSliding();return true
    }
    var settings:ProofOverlaySettings {
        get{.init(metric:metric,side:side,thresholds:thresholds,graded:graded,customBands:customBands)}
        set{metric=newValue.metric;side=newValue.side;thresholds=newValue.thresholds;graded=newValue.graded;customBands=newValue.customBands}
    }
    func choose(_ next:ProofOverlayMetric){
        metric=next;customBands=false
        if metric != .flags,side == .either || side == .both {side = .a}
        changed()
    }
}
struct ProofOverlayPanel:View {
    @ObservedObject var model:ProofOverlayControls
    private var analysis:some View {
        Picker("Analysis",selection:Binding(get:{model.metric},set:{model.choose($0)})){
            ForEach(ProofOverlayMetric.allCases,id:\.self){Text($0.rawValue).tag($0)}
        }.labelsHidden().accessibilityLabel("Overlay analysis").help(model.metric.detail)
    }
    @ViewBuilder private var side:some View {
        if model.metric != .difference {
            Picker("Profile",selection:Binding(get:{model.side},set:{model.side=$0;model.changed()})){
                ForEach(model.metric == .flags ? ProofOverlaySide.allCases:[.a,.b],id:\.self){Text($0.rawValue).tag($0)}
            }.accessibilityLabel("Overlay profile")
        }
    }
    private final class Options:ObservableObject {@Published var showing=false}
    @StateObject private var options=Options()
    @ViewBuilder private var threshold:some View {
        if model.metric != .flags,!model.customBands {
            HStack(spacing:4){Text("Above");ProofThresholdField(model:model).frame(width:54,height:22);Text(model.metric.unit).foregroundStyle(.secondary)}
        }
    }
    private var display:some View {
        Button {options.showing.toggle()} label:{Image(systemName:"slider.horizontal.3")}
            .buttonStyle(.borderless).accessibilityLabel("Highlight display options").help("Highlight display options")
            .popover(isPresented:$options.showing){
                VStack(alignment:.leading,spacing:10){
                    Text("Highlight display").font(.headline)
                    Text(model.metric.detail).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    if model.metric != .flags,!model.customBands {
                        HStack{Text("Threshold");Spacer();Text(model.threshold.formatted()+" "+model.metric.unit).monospacedDigit()}
                        Slider(value:Binding(get:{model.threshold},set:{model.slideThreshold($0)}),in:model.metric.thresholdRange,step:0.25,
                               onEditingChanged:{if !$0 {model.finishSliding()}}).accessibilityLabel("Overlay threshold slider")
                        Picker("Tint",selection:Binding(get:{model.graded},set:{model.graded=$0;model.changed()})){
                            Text("Graded").tag(true);Text("Flat").tag(false)
                        }.pickerStyle(.segmented)
                    }
                    if model.metric == .shift {
                        Button(model.customBands ? "Use single threshold":"Customize shift bands…"){
                            options.showing=false;model.customBands.toggle();model.changed()
                        }
                    }
                }.frame(width:240).padding(14)
            }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:4){
            ViewThatFits(in:.horizontal){
                HStack(spacing:10){analysis;side;threshold;display}.fixedSize(horizontal:true,vertical:false)
                VStack(alignment:.leading,spacing:2){HStack{analysis;display};HStack{side;threshold}}
            }
            HStack(spacing:10){result;legend}
        }.font(.callout).controlSize(.small).frame(maxWidth:.infinity,alignment:.leading)
    }
    private var result:some View {
        Text(model.result).fixedSize(horizontal:false,vertical:true)
            .foregroundStyle(model.available ? Color.primary:Color.secondary).font(.callout).monospacedDigit()
    }
    @ViewBuilder private var legend:some View {
        if model.graded,model.metric != .flags,!model.customBands{
            HStack(spacing:4){Text(model.threshold.formatted());LinearGradient(colors:[.pink.opacity(0.25),.pink],startPoint:.leading,endPoint:.trailing).frame(width:50,height:5);Text((model.threshold+10).formatted()+"+ "+model.metric.unit)}
                .font(.caption).foregroundStyle(.secondary).accessibilityLabel("Tint strength range")
        }
    }
}

private struct ProofThresholdField:NSViewRepresentable {
    @ObservedObject var model:ProofOverlayControls
    final class Coordinator:NSObject,NSTextFieldDelegate {
        let model:ProofOverlayControls,format:NumberFormatter
        init(_ model:ProofOverlayControls){
            self.model=model;format=NumberFormatter();format.numberStyle = .decimal;format.usesGroupingSeparator=false;format.maximumFractionDigits=4
        }
        @objc func commit(_ field:NSTextField){
            let number=try? Double(field.stringValue,format:.number, lenient:false)
            if let number,model.commitThreshold(number){field.toolTip=nil}else{
                NSSound.beep();field.toolTip="Enter a value from 0 to "+model.metric.thresholdRange.upperBound.formatted()
            }
            field.stringValue=format.string(from:NSNumber(value:model.threshold)) ?? model.threshold.formatted()
        }
        func controlTextDidEndEditing(_ note:Notification){if let field=note.object as? NSTextField{commit(field)}}
    }
    func makeCoordinator()->Coordinator{Coordinator(model)}
    func makeNSView(context:Context)->NSTextField{
        let field=NSTextField(string:"");field.controlSize = .small;field.font = .monospacedDigitSystemFont(ofSize:11,weight:.regular)
        field.setAccessibilityLabel("Overlay threshold value");field.delegate=context.coordinator;return field
    }
    func updateNSView(_ view:NSTextField,context:Context){
        if view.currentEditor()==nil {view.stringValue=context.coordinator.format.string(from:NSNumber(value:model.threshold)) ?? model.threshold.formatted()}
        view.setAccessibilityHelp("Threshold in "+model.metric.unit+", from 0 to "+model.metric.thresholdRange.upperBound.formatted())
    }
}
