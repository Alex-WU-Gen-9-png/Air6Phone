import SwiftUI
import Air6Kit
import AVFoundation

struct DevicePicker:View {
    @ObservedObject var voice:Voice
    let input:Bool
    var compact=false
    var list:[Route] {input ? voice.routes.inputs:voice.routes.outputs}
    var current:String {input ? voice.input:voice.output}
    var chosen:Route? {input ? voice.chosenInput:voice.chosenOutput}
    var title:String {input ? "麦克风":"扬声器"}
    var selection:Binding<String> {
        Binding(get:{current},set:{ id in if input {voice.choose(input:id)}else{voice.choose(output:id)} })
    }
    var body:some View {
        VStack(alignment:.leading,spacing:9){
            HStack(spacing:8){
                Image(systemName:input ? "mic.fill":"speaker.wave.2.fill")
                    .foregroundStyle(input ? Color.ocean:Color.blue).frame(width:20)
                Text(title).fontWeight(.medium)
                Spacer(minLength:4)
                Picker(title,selection:selection){
                    Text("系统默认").tag("")
                    if !current.isEmpty && !list.contains(where:{$0.id==current}) {Text("设备已离线").tag(current)}
                    Divider()
                    ForEach(list){r in Text(r.name).tag(r.id)}
                }.labelsHidden().frame(maxWidth:compact ? 180:238)
            }
            if let chosen {
                Text(chosen.detail).lineLimit(1).font(.caption).foregroundStyle(.secondary)
            } else { Text("设备未连接，请重新选择").font(.caption).foregroundStyle(.orange) }
            Meter(level:input ? voice.levelIn:voice.levelOut,tint:input ? .ocean:.blue)
        }
    }
}

struct AudioOptions:View {
    @ObservedObject var v:Voice
    var compact=false
    var body:some View {
        VStack(alignment:.leading,spacing:14){
            DevicePicker(voice:v,input:true,compact:compact)
            Divider()
            DevicePicker(voice:v,input:false,compact:compact)
            HStack{
                Image(systemName:"speaker.fill").foregroundStyle(.secondary)
                Slider(value:$v.loudness,in:0...1).accessibilityLabel("本机播放音量")
                Image(systemName:"speaker.wave.3.fill").foregroundStyle(.secondary)
            }
            Divider()
            Toggle("Apple 语音处理",isOn:Binding(get:{v.selectedProcessing},set:{v.choose(process:$0)}))
                .toggleStyle(.switch).controlSize(.small).disabled(v.bluetooth || !v.input.isEmpty || !v.output.isEmpty)
                .frame(maxWidth:.infinity,alignment:.leading)
            if v.bluetooth {
                InfoLabel(label:"已识别蓝牙音频。先接入麦克风，再按协商后的采样率开启播放。",icon:"headphones")
            } else if !v.input.isEmpty || !v.output.isEmpty {
                InfoLabel(label:"当前使用独立路由，建议戴耳机。将两项设为系统默认可启用回声消除。",icon:"headphones")
            } else if v.live && !v.simulation {
                InfoLabel(label:v.processing ? "正在使用系统回声消除。" : "当前未启用回声消除。",icon:"waveform")
            } else if !compact {
                InfoLabel(label:"通话中优先启用系统回声消除。设备选择只影响 Air6 电话。",icon:"waveform")
            }
        }
        .onAppear {v.refresh()}
    }
}

struct StreamReadout:View {
    @ObservedObject var v:Voice
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack{
                Label("上行已确认",systemImage:"arrow.up.circle").foregroundStyle(.secondary)
                Spacer()
                Text(String(format:"%.1f 秒",Double(v.sent)/PCM.rate)).monospacedDigit()
            }
            HStack{
                Label("下行已收到",systemImage:"arrow.down.circle").foregroundStyle(.secondary)
                Spacer()
                Text(String(format:"%.1f 秒",Double(v.received)/PCM.rate)).monospacedDigit()
            }
            let m=v.health
            HStack{Text(m.opus ? "Opus · 24 kbit/s":"自适应 PCM").foregroundStyle(.secondary);Spacer()
                Text(m.rxTargetMS>40 || m.txBatchMS>40 ? "抗抖动":"低延迟").foregroundStyle(Color.ocean)
            }
            HStack{Text("上行分包 / 确认耗时");Spacer();Text("\(m.txBatchMS) / \(m.rttMS) ms")}
            HStack{Text("本机上行 / 播放缓存");Spacer();Text("\(m.txQueueMS) / \(m.rxQueueMS) ms")}
            HStack{Text("缺帧 / 下行重连 / 设备恢复");Spacer();Text("\(m.starved) / \(m.rxRestarts) / \(m.routeRestarts)")}
            HStack{Text("检测到信号");Spacer()
                Text("麦克风"+(m.micFrames>0 ? " ✓":" —")+"  下行"+(m.downFrames>0 ? " ✓":" —")+"  渲染"+(m.renderBlocks>0 ? " ✓":" —"))
                    .help("仅表示本通话曾检测到超过 −60 dBFS 的采样，不代表实际听感。")
            }
            if m.upDiscarded>0 {Text("上行过期音频 \(m.upDiscarded/16) ms").foregroundStyle(.orange)}
            if v.lost>0 {Text("下行跳过约 \(v.lost) 帧").foregroundStyle(.orange)}
        }.font(.system(size:12))
    }
}

struct SoundView:View {
    @ObservedObject var phone:Phone
    @ObservedObject var voice:Voice
    var body:some View {
        ScrollView{
            VStack(alignment:.leading,spacing:16) {
                HStack{
                    DetailHeadline(text:"声音与设备")
                    Button{voice.refresh()}label:{Image(systemName:"arrow.clockwise")}.buttonStyle(.plain).help("刷新音频设备")
                }
                VStack(alignment:.leading,spacing:16){
                    AudioOptions(v:voice)
                    HStack{
                        Button(voice.testing ? "停止拾音":"测试麦克风",systemImage:voice.testing ? "stop.fill":"mic.fill") {
                            Task{await voice.testMicrophone()}
                        }.disabled(voice.testOutput || voice.duplexCheck || phone.demo)
                        Button(voice.testOutput ? "停止播放":"测试扬声器",systemImage:voice.testOutput ? "stop.fill":"speaker.wave.2.fill") {
                            voice.testSpeaker()
                        }.disabled(voice.testing || voice.duplexCheck || phone.demo)
                        Button(voice.duplexCheck ? "停止检查":"双向自检",systemImage:voice.duplexCheck ? "stop.fill":"waveform") {
                            Task{await voice.testDuplex()}
                        }.disabled(voice.testing || voice.testOutput || phone.demo).help("同时打开麦克风和扬声器，听到测试音后请说话。仅在本机完成。")
                    }.controlSize(.large)
                    if phone.demo {
                        InfoLabel(label:"模拟模式不访问麦克风或扬声器。退出模拟后即可在这里测试。")
                    } else if voice.duplexCheck {
                        InfoLabel(label:"听到短音后请说几句话。5 秒后结束，不录音或上传。",icon:"waveform",tone:.ocean)
                    } else if voice.testing {
                        InfoLabel(label:"请说几句话，6 秒后自动停止。仅在本机测量电平。",icon:"mic.fill",tone:.ocean)
                    } else if !voice.error.isEmpty {
                        InfoLabel(label:voice.error,icon:"exclamationmark.triangle.fill",tone:.orange)
                    } else if !voice.report.isEmpty {
                        InfoLabel(label:voice.report,icon:"checkmark.circle.fill",tone:.ocean)
                    } else {
                        InfoLabel(label:"测试在本机进行，声音不上传、不保存。")
                    }
                    if voice.permission == .denied {
                        Button("打开麦克风隐私设置"){if let url=URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"){NSWorkspace.shared.open(url)}}
                    }
                }.settingsPanel()
                VStack(alignment:.leading,spacing:10){
                    HStack{
                        Label("来电通知",systemImage:"bell.badge.fill").font(.headline)
                        Spacer()
                        Button("模拟来电通知"){phone.simulateNotification?()}.controlSize(.regular)
                    }
                    Toggle("使用 macOS 通知中心",isOn:Binding(get:{phone.systemRingEnabled},set:{phone.toggleAlerts?($0)}))
                    if !phone.notificationStatus.isEmpty{Text(phone.notificationStatus).font(.caption).foregroundStyle(.secondary)}
                    Toggle("来电时播放系统提示音",isOn:$phone.ringSound)
                    Toggle("浮动来电提醒隐藏号码",isOn:$phone.hideNumber)
                    Text("关闭窗口后，保持 App 运行即可在菜单栏接听来电。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }.toggleStyle(.switch).controlSize(.small).frame(maxWidth:.infinity,alignment:.leading).settingsPanel()
                if voice.health.finished && !phone.demo {
                    VStack(alignment:.leading,spacing:12){
                        Label("上次通话的本机统计",systemImage:"waveform.path.ecg").font(.headline)
                        StreamReadout(v:voice)
                        Text("上行最大确认间隔 \(voice.health.txGapMS) ms · 下行最大到包间隔 \(voice.health.rxGapMS) ms")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("确认耗时仅代表本机到设备的请求，不代表对方听到声音的时间。").font(.caption).foregroundStyle(.secondary)
                    }.settingsPanel()
                }
                HStack{
                    Text(Signal.accelerated ? "Metal 波形":"原生二维波形")
                    Spacer()
                    Text(voice.live && voice.health.opus ? "局域网 Opus · 20 ms · 单声道":"自适应 PCM · \(Int(PCM.rate/1000)) kHz · 16 bit · 单声道")
                }.font(.caption).foregroundStyle(.secondary)
            }.padding(.horizontal,34).padding(.vertical,22).frame(maxWidth:630)
            .frame(maxWidth:.infinity)
        }.onDisappear{voice.cancelTest()}
    }
}

struct AudioPopup:View {
    @ObservedObject var phone:Phone
    @ObservedObject var voice:Voice
    var body:some View {
        VStack(alignment:.leading,spacing:11) {
            Text("通话音频").font(.title3.bold())
            AudioOptions(v:voice,compact:true)
            if !phone.demo { StreamReadout(v:voice) }
            if phone.demo { InfoLabel(label:"正在模拟，未接入实际声音。") }
            HStack {
                Text("Air6 通话音量")
                Spacer()
                Text("\(phone.state.volume) / 7").monospacedDigit().foregroundStyle(.secondary)
                Stepper("调整设备音量",value:Binding(get:{phone.state.volume},set:{phone.request(.volume($0))}),in:1...7)
                    .labelsHidden().disabled(!phone.canAct || phone.state.incoming || phone.state.active==nil)
            }
            if !phone.demo && phone.state.active != nil && !phone.state.incoming {
                HStack{
                    Button("重连语音"){Task{await phone.takeAudio()}}
                    Button(phone.state.speechOn ? "重建设备音频":"开启 PCM"){phone.request(.enableSpeech)}.help("调用 AirOS 的语音开启接口，刷新基带音频路由并保留静音状态。")
                    if phone.state.ulMuted {Button("恢复送话"){phone.request(.unmuteUp)}}
                    if phone.state.dlMuted {Button("恢复听筒"){phone.request(.unmuteDown)}}
                }.disabled(!phone.canAct)
            }
            if !voice.error.isEmpty {InfoLabel(label:voice.error,icon:"exclamationmark.triangle.fill",tone:.orange)}
        }.padding(20).frame(width:342)
    }
}
