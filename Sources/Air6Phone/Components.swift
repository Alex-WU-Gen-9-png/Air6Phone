import SwiftUI
import AppKit
import Air6Kit

extension Color {
    static let ocean=Color(red:0.0,green:0.59,blue:0.57)
    static let phoneGreen=Color(red:0.07,green:0.73,blue:0.34)
    static let berry=Color(red:0.96,green:0.23,blue:0.23)
}

extension View {
    @ViewBuilder func roundPlate(_ selected:Bool=false)->some View {
        if #available(macOS 26,*) {
            self.glassEffect(.regular.tint(selected ? .accentColor.opacity(0.16):nil).interactive(), in:.circle)
        }else {
            self.background(.regularMaterial,in:Circle()).overlay(Circle().stroke(Color.primary.opacity(0.07)))
        }
    }
    @ViewBuilder func clearPanel() ->some View {
        if #available(macOS 26,*) {
            self.glassEffect(.regular,in:.rect(cornerRadius:24))
        } else { self.background(.regularMaterial,in:RoundedRectangle(cornerRadius:24)) }
    }
    func settingsPanel()->some View {
        self.padding(16).background(Color(nsColor:.controlBackgroundColor).opacity(0.74),in:RoundedRectangle(cornerRadius:16))
            .overlay(RoundedRectangle(cornerRadius:16).stroke(.primary.opacity(0.075),lineWidth:1))
    }
}

struct PressStyle:ButtonStyle {
    var round=true
    func makeBody(configuration:Configuration)->some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.72:1)
            .scaleEffect(configuration.isPressed ? (round ? 0.91:0.98):1)
            .animation(.snappy(duration:0.16),value:configuration.isPressed)
    }
}
struct SmallStatus:View {
    let text:String
    var color:Color
    var body:some View {
        HStack(spacing:6){
            Circle().fill(color).frame(width:7,height:7)
            Text(text).font(.system(size:12,weight:.medium))
        }.foregroundStyle(.secondary).lineLimit(1)
    }
}
struct DetailHeadline:View {
    let text:String
    var body:some View {Text(text).font(.system(size:23,weight:.bold,design:.rounded)).frame(maxWidth:.infinity,alignment:.leading)}
}
struct InfoLabel:View {
    var label:String
    var icon:String="info.circle.fill"
    var tone:Color = .secondary
    var body:some View {
        HStack(alignment:.firstTextBaseline,spacing:6){
            Image(systemName:icon).foregroundStyle(tone)
            Text(label).fixedSize(horizontal:false,vertical:true)
        }.font(.system(size:12)).foregroundStyle(.secondary)
    }
}
struct CallButton:View {
    let symbol:String
    let text:String
    var color:Color?=nil
    var active=false
    var size:CGFloat=61
    var showLabel=true
    var action:()->Void
    @Environment(\.isEnabled) private var enabled
    var body:some View {
        Button(action:action) {
            VStack(spacing:7) {
                ZStack{
                    if let color {
                        Circle().fill(color.gradient).shadow(color:color.opacity(0.16),radius:6,y:3)
                    } else if active {
                        Circle().fill(Color.primary)
                    } else {
                        Color.clear.roundPlate()
                    }
                    Image(systemName:symbol)
                        .font(.system(size:size*0.38,weight:.medium))
                        .foregroundStyle(color != nil ? Color.white : (active ? Color(nsColor:.windowBackgroundColor) : Color.primary))
                        .contentTransition(.symbolEffect(.replace))
                }.frame(width:size,height:size)
                if showLabel { Text(text).font(.system(size:12,weight:.medium)).lineLimit(1).fixedSize() }
            }.contentShape(Rectangle()).opacity(enabled ? 1:0.4)
        }.buttonStyle(PressStyle()).accessibilityLabel(text).help(text)
    }
}
struct Digits:View {
    static let cells=[("1",""),("2","ABC"),("3","DEF"),("4","GHI"),("5","JKL"),("6","MNO"),("7","PQRS"),("8","TUV"),("9","WXYZ"),("*",""),("0","+"),("#","")]
    let diameter:CGFloat
    var action:(String)->Void
    var body:some View {
        Grid(horizontalSpacing:diameter*0.38,verticalSpacing:diameter*0.16) {
            ForEach(0..<4,id:\.self){r in
                GridRow {
                    ForEach(0..<3,id:\.self){c in
                        let digit=Self.cells[r*3+c]
                        Button{action(digit.0)}label:{
                            ZStack{
                                Circle().fill(Color.primary.opacity(0.069))
                                VStack(spacing:-1){
                                    Text(digit.0).font(.system(size:diameter*0.47,weight:.regular,design:.rounded))
                                        .offset(y:digit.0=="*" ? diameter*0.095:0)
                                    if digit.0 != "*" && digit.0 != "#" {
                                        Text(digit.1.isEmpty ? " " : digit.1).font(.system(size:diameter*0.135,weight:.bold)).tracking(1.1)
                                    }
                                }
                            }.frame(width:diameter,height:diameter).contentShape(Circle())
                        }.buttonStyle(PressStyle()).accessibilityLabel(digit.0)
                    }
                }
            }
        }
    }
}
struct DialForm:View {
    @Binding var raw:String
    var size:CGFloat=67
    var place:String="输入号码"
    var onCall:()->Void
    var enabled=true
    @FocusState private var focus:Bool
    var body:some View {
        VStack(spacing:14){
            TextField(place,text:$raw).font(.system(size:size*0.48,weight:.medium,design:.rounded))
                .textFieldStyle(.plain).multilineTextAlignment(.center)
                .lineLimit(1).focused($focus)
                .frame(maxWidth:415).frame(height:48).padding(.bottom,3)
                .onSubmit{if enabled && Telephone.normalized(raw) != nil{onCall()}}
                .onChange(of:raw){_,new in if new.count>34 {raw=String(new.prefix(34))}}
            Digits(diameter:size){ key in
                if raw.count<28 {raw+=key};focus=true
            }
            HStack(spacing:size*0.38){
                Button{if !raw.hasPrefix("+"){raw.insert("+",at:raw.startIndex)}} label: {
                    Image(systemName:"plus").font(.system(size:21,weight:.medium)).frame(width:size,height:size)
                }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("添加国际前缀").help("在号码前加上 +")
                CallButton(symbol:"phone.fill",text:"拨号",color:.phoneGreen,size:size,showLabel:false,action:onCall)
                    .disabled(!enabled)
                Button{ if !raw.isEmpty{raw.removeLast()} }label:{
                    Image(systemName:"delete.left").font(.system(size:23,weight:.regular)).frame(width:size,height:size)
                }.buttonStyle(.plain).foregroundStyle(.secondary).opacity(raw.isEmpty ? 0.22:1)
                    .disabled(raw.isEmpty).help("删除一位").accessibilityLabel("删除一位")
                    .contextMenu{Button("清空号码"){raw=""}}
            }
        }.onKeyPress(.escape){raw="";return .handled}
        .onAppear{if raw.isEmpty{focus=true}}
    }
}
struct Meter:View {
    var level:Float
    var tint:Color
    var body:some View {
        HStack(spacing:2.5) {
            ForEach(0..<22,id:\.self){ n in
                Capsule().fill(level>Float(n)/22 ? (n>19 ? Color.orange:tint):Color.secondary.opacity(0.16))
                    .frame(height:7)
            }
        }.accessibilityElement().accessibilityLabel("电平").accessibilityValue("\(Int(level*100))%")
    }
}
