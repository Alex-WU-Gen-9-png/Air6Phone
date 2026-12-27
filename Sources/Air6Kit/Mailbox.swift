import Foundation

/// Both the badge and the rows refer to the same bounded result from this device.
public struct Mailbox:Equatable,Sendable {
    public var rows:[SMSItem]=[]
    public private(set) var refreshed:Date?
    public var unread:Int {rows.lazy.filter{!$0.read && !$0.sent}.count}
    public init(){}
    public init(rows:[SMSItem],refreshed:Date=Date()){
        var ids=Set<Int>()
        self.rows.reserveCapacity(min(100,rows.count))
        for row in rows where ids.insert(row.id).inserted {
            self.rows.append(row)
            if self.rows.count==100 {break}
        }
        self.refreshed=refreshed
    }
    public mutating func markRead(_ id:Int?){
        for i in rows.indices where id==nil || rows[i].id==id {rows[i].read=true}
    }
    public mutating func sent(_ row:SMSItem){
        guard row.sent else{return}
        rows.removeAll{$0.id==row.id}
        rows.insert(row,at:0)
        if rows.count>100 {rows.removeLast(rows.count-100)}
    }
}
public enum MailboxMode:String,Sendable,CaseIterable {
    case manual,readOnly,firmware
    public var label:String {
        switch self {case .manual:return "手动";case .readOnly:return "自动 · 只读";case .firmware:return "自动 · 固件导入"}
    }
    public func delay(foreground:Bool,failures:Int)->Int {
        if self == .manual {return 0}
        let normal=self == .readOnly ? (foreground ? 5:15):(foreground ? 18:45)
        return min(180,normal*(1 << min(4,max(0,failures))))
    }
}
/// A late or cancelled result can never overwrite the next device, a read receipt,
/// or a newer send. One outstanding list request per session.
public struct MailboxGate {
    public private(set) var inFlight:UUID?
    public private(set) var failures=0
    public init(){}
    public mutating func begin()->UUID?{
        guard inFlight==nil else{return nil}
        let id=UUID();inFlight=id;return id
    }
    public mutating func invalidate(){inFlight=nil}
    public mutating func finish(_ id:UUID,success:Bool)->Bool{
        guard inFlight==id else{return false}
        inFlight=nil
        failures=success ? 0:min(failures+1,5)
        return true
    }
}
