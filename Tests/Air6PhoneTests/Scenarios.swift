import Foundation
import Testing
import Air6Kit
@testable import Air6Phone

@Suite(.serialized) struct Scenarios {
    @Test @MainActor func testIncomingThenConference() async throws {
        let p=Phone()
        p.preview()
        #expect(p.loggedIn && p.demo && p.state.idle)
        p.simulateRing()
        #expect(p.state.incoming && !p.voice.live && !p.voice.micEnabled)
        await p.perform(.answer)
        #expect(p.voice.live && p.voice.simulation && !p.voice.micEnabled)
        p.simulateRing()
        #expect(p.state.canAnswerWaiting)
        p.ignoreRing()
        #expect(p.ignored && p.state.count==2)
        await p.perform(.answerWaiting)
        let first=p.state.active?.id
        #expect(p.ongoingHere && p.state.canSwap)
        await p.perform(.swap)
        #expect(first != p.state.active?.id)
        #expect(p.ongoingHere)
        await p.perform(.merge)
        #expect(p.state.conference && p.ongoingHere && p.voice.simulation)
        await p.perform(.endAll)
        #expect(p.state.idle && !p.onCall && !p.voice.live)
        p.disconnect()
        #expect(!p.loggedIn && !p.onCall && !p.demo)
    }
    @Test @MainActor func testOutgoingAndDTMF() async throws {
        let p=Phone()
        p.preview()
        await p.perform(.dial("5550123"))
        #expect(p.onCall)
        try await Task.sleep(for:.milliseconds(1590))
        #expect(p.ongoingHere && p.voice.simulation && p.voice.live)
        await p.perform(.digit("*"))
        await p.perform(.swap)
        #expect(p.state.held != nil && !p.voice.live)
        await p.perform(.add("5550167"))
        try await Task.sleep(for:.milliseconds(1590))
        #expect(p.state.canMerge && p.ongoingHere)
        await p.perform(.endForeground)
        #expect(p.state.single && p.ongoingHere)
        await p.perform(.end)
        #expect(p.state.idle && p.state.recent.count == 5)
        p.disconnect()
    }
}

@Test @MainActor func testIsolatedProfilesAndSMS() async throws {
    let key="Air6Phone-tests-"+UUID().uuidString
    let prefs=UserDefaults(suiteName:key)!
    defer {prefs.removePersistentDomain(forName:key)}
    let pin=String(repeating:"a",count:64)
    let a=try Device(address:"192.168.1.1",certificateSHA256:pin)
    let b=try Device(address:"192.168.2.1",certificateSHA256:pin)
    let phone=Phone(store:prefs,bundled:a)
    let other=DeviceProfile(name:"Test peer",device:b)
    phone.saveProfile(other,activate:false)
    phone.setMailboxMode(.readOnly)
    #expect(phone.smsMode == .readOnly)
    phone.number="5550199";phone.smsBody="private";phone.smsTarget="5550133"
    phone.switchTo(other)
    #expect(phone.number.isEmpty && phone.smsBody.isEmpty && phone.smsTarget.isEmpty)
    #expect(phone.profile==b && phone.activeName=="Test peer" && !phone.loggedIn)
    #expect(phone.smsMode == .manual)
    let restored=Phone(store:prefs,bundled:a)
    #expect(restored.profile==b && restored.profiles.count==2)
    phone.preview()
    await phone.syncMessages()
    #expect(phone.mailbox.count==2 && phone.unreadCount==1)
    await phone.smsAction(.read(1))
    #expect(phone.unreadCount==0 && phone.mailbox.allSatisfy(\.read))
    let draft=try #require(SMSDraft(to:"5550133",body:"hello"))
    await phone.smsAction(.send(draft))
    #expect(phone.mailbox.count==3 && phone.mailbox.first?.sent==true)
    phone.simulateRing()
    phone.switchTo(DeviceProfile(name:"Air6",device:a))
    #expect(phone.profile==b)
    phone.disconnect()
    #expect(phone.mailbox.isEmpty && phone.state.idle && phone.smsTarget.isEmpty)
}
