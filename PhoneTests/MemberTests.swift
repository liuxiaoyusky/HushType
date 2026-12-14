#if targetEnvironment(simulator)
import CryptoKit
import XCTest
@testable import HushPhone

@MainActor
final class MemberTests: XCTestCase {
    func testLogoutAndSwitchDiscardKeyboardDelivery() throws {
        guard !Pairing.isConfigured, !MemberAccount.selected,
              Bundle.main.bundleIdentifier == "org.example.hushtype" else {
            throw XCTSkip("Requires an unused open-source test simulator")
        }
        let bridge = try PhoneBridge()
        guard try bridge.current() == nil else { throw XCTSkip("An exchange is already active") }
        let first = try MemberProfile(origin:MemberOrigin("voice.example.org"), method:.feishu,
                                      account:String(repeating:"a",count:64), token:String(repeating:"1",count:64), lifetime:60)
        let second = try MemberProfile(origin:MemberOrigin("home.example.org"), method:.invite,
                                       account:String(repeating:"b",count:64), token:String(repeating:"2",count:64), lifetime:60)
        let model = PhoneDictation()
        try MemberAccount.signIn(first)
        defer { try? MemberAccount.clear(usePersonal:true) }
        XCTAssertEqual(MemberAccount.current?.scope, first.scope)
        XCTAssertTrue(Pairing.isConfigured)
        let (client, request) = try XCTUnwrap(Pairing.connection())
        client.invalidateAndCancel()
        XCTAssertEqual(request.url?.host, first.origin.host)
        XCTAssertThrowsError(try MemberAccount.signIn(second))

        let id = UUID()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try bridge.request(id:id, recipientKey:key.publicKey)
        defer { try? bridge.discard(id) }
        for (old,new) in [(PhoneBridge.Phase.requested,PhoneBridge.Phase.starting),
                          (.starting,.recording),(.recording,.stopRequested),(.stopRequested,.processing)] {
            XCTAssertTrue(try bridge.transition(id, from:old, to:new, lifetime:10))
        }
        XCTAssertTrue(try bridge.complete(id, text:"First account draft"))
        try MemberAccount.clear()
        model.accountChanged()
        XCTAssertTrue(MemberAccount.selected)
        XCTAssertNil(Pairing.connection())
        XCTAssertNil(try bridge.current())
        try MemberAccount.signIn(second)
        model.accountChanged()
        XCTAssertNil(try bridge.takeResult(id, recipient:key))
        Pairing.rejected(request)
        XCTAssertEqual(MemberAccount.current?.scope,second.scope)
        Pairing.rejected(second.voiceRequest)
        XCTAssertFalse(Pairing.isConfigured)
        XCTAssertNil(Pairing.connection())
    }
}
#endif
