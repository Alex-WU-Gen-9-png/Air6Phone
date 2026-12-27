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
