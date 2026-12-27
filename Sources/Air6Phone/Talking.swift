import SwiftUI
import Air6Kit

struct Timing:View {
    var start:Date
    var body:some View {
        TimelineView(.periodic(from:start,by:1)){instant in
            let s=max(0,Int(instant.date.timeIntervalSince(start)))
            Text(s>3599 ? String(format:"%d:%02d:%02d",s/3600,(s/60)%60,s%60):String(format:"%02d:%02d",s/60,s%60))
                .font(.system(size:16,weight:.medium,design:.rounded)).monospacedDigit()
        }
    }
}
struct LineList:View {
    let state:CallState
    var body:some View {
        VStack(spacing:6) {
            ForEach(Array(state.lines.prefix(4).enumerated()),id:\.offset){_,item in
                HStack(spacing:12){
                    Image(systemName:item.isHeld ? "pause.fill":(item.waiting ? "phone.arrow.down.left.fill":"phone.fill"))
                        .foregroundStyle(item.isHeld ? Color.orange:Color.ocean).frame(width:23)
                    Text(item.pretty).font(.system(size:17,weight:.medium,design:.rounded)).lineLimit(1)
                    Spacer()
                    Text(item.multiparty ? "会议中":item.label).font(.system(size:12,weight:.medium)).foregroundStyle(.secondary)
                }.padding(.horizontal,15).frame(height:45)
                    .background(Color.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:14))
            }
        }.frame(maxWidth:364)
    }
}
struct CallControls:View {
    @ObservedObject var phone:Phone
    @ObservedObject var voice:Voice
    private var s:CallState {phone.state}
    var body:some View {
        VStack(spacing:17) {
            HStack(spacing:33) {
                CallButton(symbol:voice.muted ? "mic.slash.fill":"mic.fill",text:voice.muted ? "取消静音":"静音",active:voice.muted) {
                    voice.muted.toggle()
                }.disabled(!voice.live)
                CallButton(symbol:"circle.grid.3x3.fill",text:"键盘",active:phone.keypad){phone.keypad.toggle()}
                    .disabled(s.active==nil || s.incoming || !phone.canAct)
                CallButton(symbol:"speaker.wave.2.fill",text:"音频",active:phone.showSound){phone.showSound.toggle()}
                    .popover(isPresented:$phone.showSound,arrowEdge:.trailing){AudioPopup(phone:phone,voice:voice)}
            }
            HStack(spacing:33) {
                if s.canMerge {
                    CallButton(symbol:"arrow.triangle.merge",text:"合并"){phone.request(.merge)}.disabled(!phone.canAct)
                } else if s.single && s.held != nil {
                    CallButton(symbol:"plus",text:"添加通话"){phone.addSheet=true}.disabled(!phone.canAct)
                } else {
                    CallButton(symbol:voice.deafened ? "speaker.slash.fill":"speaker.wave.1.fill",
                               text:voice.deafened ? "恢复听筒":"听筒静音",active:voice.deafened) {voice.deafened.toggle()}
                        .disabled(!voice.live)
                }
                CallButton(symbol:"phone.down.fill",text:s.conference ? "全部挂断":(s.count>1 ? "结束当前":"挂断"),color:.berry){
                    if s.conference {phone.request(.endAll)}
                    else if s.count>1 {phone.request(.endForeground)}
                    else {phone.request(.end)}
                }.disabled(!phone.canAct || !(s.single || s.canEndForeground || (s.conference && s.complete)))
                if s.canSwap {
                    let word=s.count==2 ? "切换":(s.held != nil ? "恢复":"保持")
                    CallButton(symbol:s.count==2 ? "arrow.triangle.2.circlepath":(s.held != nil ? "play.fill":"pause.fill"),text:word,active:s.held != nil && s.count==1){phone.request(.swap)}
                        .disabled(!phone.canAct)
                }else{
                    CallButton(symbol:"pause.fill",text:"保持"){}.disabled(true)
                }
            }
            if s.count>1 && !s.conference && s.complete && !s.incoming {
                Button("结束全部通话",role:.destructive){phone.request(.endAll)}
                    .foregroundStyle(Color.berry).buttonStyle(.plain).disabled(!phone.canAct)
            }else if s.single && s.active != nil {
                Text("保持当前通话后可添加第二路").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct WaitingControls:View {
    @ObservedObject var phone:Phone
    var floating=false
    var body:some View {
        let waiting=phone.state.invite?.waiting==true || phone.state.count>1
        let sz:CGFloat=floating ? 48:65
        HStack(spacing:floating ? 20:68){
            if waiting {
                CallButton(symbol:"bell.slash.fill",text:phone.ignored ? "已忽略":"忽略提醒",size:sz,showLabel:!floating){phone.ignoreRing()}
                    .disabled(phone.ignored)
                CallButton(symbol:"phone.fill",text:"接听等待来电",color:.phoneGreen,size:sz,showLabel:!floating){
                    phone.request(.answerWaiting)
                }.disabled(!phone.canAct || !phone.state.canAnswerWaiting)
            }else {
                CallButton(symbol:"phone.down.fill",text:"拒接",color:.berry,size:sz,showLabel:!floating){
                    phone.request(.end)
                }.disabled(!phone.canAct || !phone.state.single)
                CallButton(symbol:"phone.fill",text:"接听",color:.phoneGreen,size:sz,showLabel:!floating){
                    phone.request(.answer)
                }.disabled(!phone.canAct || !phone.state.single)
            }
        }
    }
}

struct Talking:View {
    @ObservedObject var phone:Phone
    @ObservedObject var voice:Voice
    private var s:CallState {phone.state}
    @State private var second=""
    var body:some View {
        ViewThatFits(in:.vertical){
            contents.padding(.vertical,16)
            ScrollView {contents.padding(.vertical,22).frame(maxWidth:.infinity)}
        }
        .padding(.horizontal,24)
        .sheet(isPresented:$phone.addSheet){
            VStack(spacing:18){
                HStack{
                    Button("取消"){phone.addSheet=false}.keyboardShortcut(.cancelAction)
                    Spacer()
                    Text("添加通话").font(.headline)
                    Spacer()
                    Button("取消"){}.hidden()
                }
                Text("原通话将继续保持").foregroundStyle(.secondary)
                DialForm(raw:$second,size:59,onCall:{
                    guard let n=Telephone.normalized(second) else{return}
                    phone.addSheet=false
                    Task { @MainActor in
                        try? await Task.sleep(for:.milliseconds(260))
                        if phone.state.single && phone.state.held != nil {phone.request(.add(n))}
                    }
                },enabled:Telephone.normalized(second) != nil)
            }.padding(26).frame(width:390).onAppear{second=""}
        }
        .task {
            while !Task.isCancelled {
                if phone.demo {phone.demoTick()}
                try? await Task.sleep(for:.milliseconds(phone.demo ? 80:1400))
            }
        }
    }
    @ViewBuilder private var contents:some View {
        VStack(spacing:13){
            HStack(spacing:7){
                if phone.busy {ProgressView().controlSize(.small)}
                else {Image(systemName:s.conference ? "person.2.fill":(s.incoming ? "phone.arrow.down.left.fill":"phone.fill"))}
                Text((phone.demo ? "模拟 · ":"")+phone.phase).font(.system(size:14,weight:.semibold))
                if let since=phone.since, s.active != nil {Text("·");Timing(start:since)}
            }.foregroundStyle(Color.ocean)
            if phone.keypad {
                Text(phone.dtmf.isEmpty ? phone.displayNumber:phone.dtmf)
                    .font(.system(size:25,weight:.medium,design:.rounded)).lineLimit(1).minimumScaleFactor(0.6)
                Digits(diameter:58){key in phone.key(key)}.disabled(!phone.canAct)
                HStack(spacing:36){
                    CallButton(symbol:"phone.down.fill",text:"挂断",color:.berry,size:56){
                        if s.single {phone.request(.end)}
                        else if s.canEndForeground {phone.request(.endForeground)}
                        else {phone.request(.endAll)}
                    }.disabled(!phone.canAct || !s.complete)
                    Button("隐藏键盘"){phone.keypad=false}.controlSize(.large)
                }
            } else {
                if s.lines.count>1 {
                    LineList(state:s)
                }else{
                    ZStack{
                        Circle().fill(LinearGradient(colors:[Color.ocean.opacity(0.16),Color.blue.opacity(0.10)],startPoint:.topLeading,endPoint:.bottomTrailing))
                        Image(systemName:"person.fill").font(.system(size:41,weight:.medium)).foregroundStyle(Color.ocean.gradient)
                    }.frame(width:86,height:86).padding(.top,5)
                    Text(phone.displayNumber).font(.system(size:31,weight:.semibold,design:.rounded)).monospacedDigit()
                        .minimumScaleFactor(0.55).lineLimit(1).textSelection(.enabled)
                }
                if s.incoming {
                    Signal(input:0.84,output:1.04).frame(width:272,height:80)
                    if s.invite?.waiting==true {
                        Text("接听后，运营商将处理当前通话的保持。").font(.caption).foregroundStyle(.secondary)
                    }
                    WaitingControls(phone:phone).padding(.top,9)
                    if s.active != nil {
                        HStack(spacing:16){
                            Button(voice.muted ? "取消静音":"静音"){voice.muted.toggle()}.disabled(!voice.live)
                            Button("音频设备"){phone.showSound.toggle()}.popover(isPresented:$phone.showSound){AudioPopup(phone:phone,voice:voice)}
                        }
                    }
                } else {
                    Signal(input:voice.live ? voice.levelIn*1.42:0,output:voice.live ? voice.levelOut*1.42:0)
                        .frame(width:292,height:65)
                    if voice.suspended || (s.active != nil && !phone.ongoingHere) {
                        Button(voice.suspended ? "恢复本机通话音频":"在此 Mac 上接管通话音频",systemImage:"mic.and.signal.meter.fill") {
                            Task {await phone.takeAudio()}
                        }.controlSize(.large).disabled(!phone.canAct)
                    } else if voice.live {
                        HStack(spacing:20){
                            HStack{Image(systemName:voice.muted ? "mic.slash.fill":"mic.fill");Meter(level:voice.levelIn,tint:.ocean)}.frame(width:130)
                            HStack{Image(systemName:voice.deafened ? "speaker.slash.fill":"speaker.wave.2.fill");Meter(level:voice.levelOut,tint:.blue)}.frame(width:130)
                        }.foregroundStyle(.secondary).font(.caption)
                    }
                    CallControls(phone:phone,voice:voice).padding(.top,7)
                }
                Group {
                    if !voice.error.isEmpty {Text(voice.error)}
                    else if !phone.warning.isEmpty {Text(phone.warning)}
                    else if !phone.demo && voice.live && (s.ulMuted || s.dlMuted || !s.speechOn) {
                        Text("Air6 语音通道未完全开启，请点「音频」检查。")
                    } else if !phone.demo && voice.live && voice.received>0 && voice.sent==0 && !voice.muted && voice.micEnabled {
                        Text("已收到下行音频，正在等待送话确认。")
                    }
                }.font(.caption).foregroundStyle(.orange).multilineTextAlignment(.center).frame(maxWidth:380)
            }
        }
    }
}
