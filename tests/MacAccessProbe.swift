import Foundation

@main
struct MacAccessProbe {
    static func main() throws {
        for input in ["http://voice.example.org", "https://user@voice.example.org", "voice.example.org/path",
                      "voice.example.org:8443", "voice.example.org?token=x", "127.0.0.1", "example.org#x",
                      "a.b.example.org%2f", "file:///tmp/server", "voice.example.org\u{0a}.evil.com"] {
            precondition((try? MemberOrigin(input)) == nil)
        }
        let site = try MemberOrigin("  HTTPS://Voice.Example.org/  ")
        precondition(site.address == "https://voice.example.org")
        let second = try MemberOrigin("friend.example.org")
        let proof = try LoginProof()
        precondition(proof.verifier.count == 64 && proof.challenge.count == 43)
        let state = String(repeating: "c", count: 64)
        let ticket = String(repeating: "a", count: 64)
        let url = try proof.authorize(site, appID: "cli_test", state: state)
        let query = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!
            .queryItems!.map { ($0.name, $0.value!) })
        precondition(url.host == "accounts.feishu.cn" && url.scheme == "https")
        precondition(query["state"] == state && query["code_challenge"] == proof.challenge)
        precondition(query["redirect_uri"] == site.address + "/v1/auth/feishu/callback")
        precondition(query["scope"] == nil && query["code_challenge_method"] == "S256")
        precondition(!url.absoluteString.contains(proof.verifier))
        let callback = "org.hushtype.login://return?state=\(state)&ticket=\(ticket)"
        let got = try proof.ticket(URL(string: callback)!, state: state)
        precondition(got == ticket)
        for unsafe in [callback+"&state="+state, callback+"&ticket="+ticket,
                       callback.replacingOccurrences(of: "return", with: "elsewhere"),
                       callback.replacingOccurrences(of: state, with: ticket),
                       callback.replacingOccurrences(of: "org.hushtype.login", with: "https"),
                       callback+"#garbage", callback+"&error=denied"] {
            precondition((try? proof.ticket(URL(string: unsafe)!, state: state)) == nil)
        }
        let login = try MemberProfile(origin:site, method:.feishu, account:state, token:ticket, lifetime:600)
        let again = try MemberProfile(origin:site, method:.feishu, account:state, token:state, lifetime:30)
        let another = try MemberProfile(origin:site, method:.feishu, account:ticket, token:state, lifetime:30)
        let otherSite = try MemberProfile(origin:second, method:.feishu, account:state, token:ticket, lifetime:45)
        let managed = EnterprisePolicy(host:site.host)
        let standard = EnterprisePolicy(host:nil)
        precondition(managed.required && !standard.required)
        precondition(managed.allows(site,.feishu) && !managed.allows(site,.invite))
        precondition(!managed.allows(second,.feishu) && standard.allows(second,.invite))
        precondition(managed.keychainAccount != standard.keychainAccount && standard.keychainAccount == "active-v1")
        precondition(managed.keychainAccount != EnterprisePolicy(host:second.host).keychainAccount)
        for invalid in ["", "http://voice.example.org", "voice.example.org/", "127.0.0.1", "$(MISSING)", true] as [Any] {
            let broken = EnterprisePolicy(host:invalid)
            precondition(broken.required && broken.site == nil && !broken.allows(site,.feishu))
        }
        precondition(login.scope == again.scope && login.scope != another.scope && login.scope != otherSite.scope)
        let request = login.voiceRequest
        precondition(request.url!.absoluteString == "wss://voice.example.org/v1/dictate")
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + ticket)
        precondition((try? MemberProfile(origin:site, method:.feishu, account:"../", token:ticket, lifetime:1)) == nil)
        precondition((try? MemberProfile(origin:site, method:.feishu, account:state, token:ticket, lifetime:86400)) == nil)
        print("Passed: HTTPS origins, native PKCE and callback binding, member WSS and per-server user isolation")
    }
}
