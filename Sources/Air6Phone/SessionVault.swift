import Foundation
import Security
import Air6Kit

/// The only persistent credential is a user-selected AirOS session, not the password.
struct SessionVault {
    let device:Device
    static let original=Bundle.main.url(forResource:"Device",withExtension:"plist").flatMap{try? Device.load($0)}
    var account:String { device==Self.original ? device.certificateSHA256 : device.identity }
    private var query:[String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"local.koala.air6phone.beta.session.v1",
         kSecAttrAccount as String:account,
         kSecAttrSynchronizable as String:kCFBooleanFalse as Any]
    }
    func get() -> String? {
        var q=query
        q[kSecReturnData as String]=true
        q[kSecMatchLimit as String]=kSecMatchLimitOne
        var item:CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&item)==errSecSuccess,let d=item as? Data,
              let s=String(data:d,encoding:.utf8),APIRequests.valid(s) else{return nil}
        return s
    }
    func store(_ token:String)->Bool {
        guard APIRequests.valid(token) else{return false}
        let properties=[kSecValueData as String:Data(token.utf8) as Any,
                        kSecAttrLabel as String:"Air6 电话 · 本机 AirOS 登录会话" as Any]
        let r=SecItemAdd(query.merging(properties){_,new in new} as CFDictionary,nil)
        if r==errSecDuplicateItem {return SecItemUpdate(query as CFDictionary,properties as CFDictionary)==errSecSuccess}
        return r==errSecSuccess
    }
    @discardableResult func remove()->Bool {
        let status=SecItemDelete(query as CFDictionary)
        return status==errSecSuccess || status==errSecItemNotFound
    }
}
