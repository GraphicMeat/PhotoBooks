import Foundation
import Synchronization
import Testing
@testable import Credits

/// Records every request and answers each with one canned reply. No network.
private final class Transport: Sendable {
    private let sent = Mutex<[URLRequest]>([])
    private let reply: @Sendable (URLRequest) throws -> (Int, String)

    init(status: Int = 200, body: String) {
        reply = { _ in (status, body) }
    }

    init(error: any Error) {
        reply = { _ in throw error }
    }

    var requests: [URLRequest] { sent.withLock { $0 } }

    func api(_ store: StoreKind = .appStore) -> HTTPCreditsAPI {
        HTTPCreditsAPI(baseURL: URL(string: "https://example.invalid/api/photobooks/credits")!, store: store) {
            request in
            self.sent.withLock { $0.append(request) }
            let (status, body) = try self.reply(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (Data(body.utf8), response)
        }
    }
}

private let accountJSON = """
{"walletID":"3f1c9a2e-7b4d-4c8a-9e21-5d6f0a1b2c3d","environment":"production","booksLeft":2,"unlimited":null,"pass":null,
 "history":[{"at":"2026-12-17T09:33:20.000Z","type":"bought","pack":"books3","credits":3},
            {"at":"2026-12-17T09:40:00Z","type":"used","pack":null,"credits":1}]}
"""
private let grantJSON = #"{"ok":true,"walletID":"3f1c9a2e-7b4d-4c8a-9e21-5d6f0a1b2c3d","secret":"s3cret","environment":"production","account":\#(accountJSON)}"#

private struct Case: Sendable, CustomTestStringConvertible {
    let name: String
    let method: String
    let path: String
    let authorized: Bool
    let body: [String: String]?
    let reply: String
    let call: @Sendable (HTTPCreditsAPI) async throws -> Void
    var testDescription: String { name }
}

private let cases: [Case] = [
    Case(name: "createWallet", method: "POST", path: "/wallets", authorized: false, body: nil, reply: grantJSON) {
        _ = try await $0.createWallet()
    },
    Case(name: "appleWallet", method: "POST", path: "/wallets/apple", authorized: false,
         body: ["appTransaction": "jws"], reply: grantJSON) {
        _ = try await $0.appleWallet(appTransaction: "jws")
    },
    Case(name: "recoverWallet", method: "POST", path: "/wallets/recover", authorized: false,
         body: ["code": "ABCDE-FGHJK"], reply: grantJSON) {
        _ = try await $0.recoverWallet(code: "ABCDE-FGHJK")
    },
    Case(name: "resend", method: "POST", path: "/wallets/recover/resend", authorized: false,
         body: ["email": "a@example.invalid"], reply: #"{"ok":true}"#) {
        try await $0.resendRecoveryCode(email: "a@example.invalid")
    },
    Case(name: "account", method: "GET", path: "/account", authorized: true, body: nil,
         reply: #"{"ok":true,"account":\#(accountJSON)}"#) {
        _ = try await $0.account(secret: "s3cret")
    },
    Case(name: "appleTransaction", method: "POST", path: "/apple/transactions", authorized: true,
         body: ["transaction": "signed"], reply: #"{"ok":true,"account":\#(accountJSON)}"#) {
        _ = try await $0.submitAppleTransaction("signed", secret: "s3cret")
    },
    Case(name: "offers", method: "GET", path: "/offers", authorized: false, body: nil,
         reply: #"{"ok":true,"offers":[{"pack":"books1","eur":499,"usd":499}]}"#) {
        let offers = try await $0.offers()
        #expect(offers == [ServerOffer(pack: .books1, eur: 499, usd: 499)])
    },
    Case(name: "checkout", method: "POST", path: "/checkout", authorized: true,
         body: ["pack": "books3", "currency": "eur"], reply: #"{"ok":true,"url":"https://checkout.invalid/x"}"#) {
        let url = try await $0.checkout(pack: .books3, currency: "eur", secret: "s3cret")
        #expect(url == URL(string: "https://checkout.invalid/x"))
    },
    Case(name: "unlock", method: "POST", path: "/unlocks", authorized: true,
         body: ["requestID": "r1", "digest": "5KklEoqLOM2wV1IRAsDLdOqBpuMhboQvetnJEmaI_nc"],
         reply: #"{"ok":true,"receipt":"v1.a.b","account":\#(accountJSON)}"#) {
        let reply = try await $0.unlock(requestID: "r1", digest: "5KklEoqLOM2wV1IRAsDLdOqBpuMhboQvetnJEmaI_nc",
                                        secret: "s3cret")
        #expect(reply.receipt == "v1.a.b")
    },
    Case(name: "linkCodes", method: "POST", path: "/link-codes", authorized: true, body: nil,
         reply: #"{"ok":true,"code":"ABCDE-FGHJK","expiresAt":"2027-01-16T09:33:20.000Z"}"#) {
        let code = try await $0.createLinkCode(secret: "s3cret")
        #expect(code.expiresAt == Date(timeIntervalSince1970: 1_800_092_000))
    },
    Case(name: "link", method: "POST", path: "/link", authorized: true, body: ["code": "ABCDE-FGHJK"],
         reply: #"{"ok":true,"account":\#(accountJSON)}"#) {
        _ = try await $0.link(code: "ABCDE-FGHJK", secret: "s3cret")
    }
]

@Suite struct CreditsClientTests {
    @Test(arguments: cases)
    fileprivate func everyCallMatchesTheContract(_ c: Case) async throws {
        for store in [StoreKind.appStore, .direct] {
            let transport = Transport(body: c.reply)
            try await c.call(transport.api(store))

            let request = try #require(transport.requests.first)
            #expect(transport.requests.count == 1)
            #expect(request.httpMethod == c.method)
            #expect(request.url?.path == "/api/photobooks/credits" + c.path)
            #expect(request.timeoutInterval == 10)
            #expect(request.value(forHTTPHeaderField: "X-PhotoBooks-Store") == store.rawValue)
            #expect(request.value(forHTTPHeaderField: "Authorization") == (c.authorized ? "Bearer s3cret" : nil))
            if let body = c.body {
                let sent = try JSONDecoder().decode([String: String].self, from: try #require(request.httpBody))
                #expect(sent == body)
                #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            } else {
                #expect(request.httpBody == nil)
            }
        }
    }

    @Test func theStoreHeaderValuesAreTheContracts() {
        #expect(StoreKind.appStore.rawValue == "appstore")
        #expect(StoreKind.direct.rawValue == "direct")
        #expect(BookPack.allCases.map(\.rawValue) == ["books1", "books3", "books10", "lifetime"])
    }

    @Test func aGrantDecodesWithMillisecondDatesAndNulls() async throws {
        let grant = try await Transport(body: grantJSON).api().createWallet()

        #expect(grant.walletID == "3f1c9a2e-7b4d-4c8a-9e21-5d6f0a1b2c3d")
        #expect(grant.secret == "s3cret")
        #expect(grant.environment == .production)
        #expect(grant.account.booksLeft == 2)
        #expect(grant.account.unlimited == nil)
        #expect(grant.account.pass == nil)
        #expect(grant.account.history == [
            .init(at: Date(timeIntervalSince1970: 1_797_500_000), type: .bought, pack: .books3, credits: 3),
            .init(at: Date(timeIntervalSince1970: 1_797_500_400), type: .used, pack: nil, credits: 1)
        ])
    }

    @Test func anUnlimitedAccountDecodes() async throws {
        let body = #"{"ok":true,"account":{"walletID":"w","environment":"sandbox","booksLeft":0,"unlimited":"donor","pass":"v1.p.s","history":[]}}"#
        let account = try await Transport(body: body).api().account(secret: "s")
        #expect(account.unlimited == .donor)
        #expect(account.pass == "v1.p.s")
        #expect(account.environment == .sandbox)
    }

    @Test func anUnknownHistoryTypeOrPackSkipsOnlyThatEntry() async throws {
        let body = #"""
        {"ok":true,"account":{"walletID":"w","environment":"production","booksLeft":4,"unlimited":null,"pass":null,
         "history":[{"at":"2026-12-17T09:33:20.000Z","type":"gifted","pack":"books3","credits":3},
                    {"at":"2026-12-17T09:33:20.000Z","type":"bought","pack":"books50","credits":50},
                    {"at":"2026-12-17T09:33:20.000Z","type":"bought","pack":"books1","credits":1}]}}
        """#
        let account = try await Transport(body: body).api().account(secret: "s")
        #expect(account.booksLeft == 4)
        #expect(account.history == [
            .init(at: Date(timeIntervalSince1970: 1_797_500_000), type: .bought, pack: .books1, credits: 1)
        ])
    }

    @Test(arguments: [
        (400, "bad_request"), (401, "unauthorized"), (402, "no_credits"), (403, "environment_mismatch"),
        (404, "invalid_code"), (409, "request_conflict"), (409, "already_unlimited"), (422, "not_verified"),
        (429, "rate_limited"), (503, "not_configured")
    ])
    func contractErrorCodesAreServerErrors(_ status: Int, _ code: String) async {
        let transport = Transport(status: status, body: #"{"ok":false,"error":"\#(code)"}"#)
        await #expect(throws: CreditsError.server(code)) { _ = try await transport.api().account(secret: "s") }
    }

    @Test(arguments: [
        (500, "<html>Internal error</html>"), (502, ""), (503, #"{"ok":false}"#), (504, #"{"ok":false,"error":"gateway"}"#),
        (404, "<html>Not found</html>"), (200, "not json"), (200, #"{"ok":true}"#), (200, #"{"ok":false,"account":{}}"#)
    ])
    func repliesWithoutAContractCodeAreUnreachable(_ status: Int, _ body: String) async {
        let transport = Transport(status: status, body: body)
        await #expect(throws: CreditsError.unreachable) { _ = try await transport.api().account(secret: "s") }
    }

    @Test(arguments: [URLError(.timedOut), URLError(.notConnectedToInternet), URLError(.cannotFindHost)])
    func transportFailuresAreUnreachable(_ error: URLError) async {
        let transport = Transport(error: error)
        await #expect(throws: CreditsError.unreachable) { _ = try await transport.api().account(secret: "s") }
    }

    @Test func theUnlockBodyHoldsOnlyTheRequestIDAndDigest() async throws {
        let placed = [
            PhotoFingerprint(id: "IMG_0042.HEIC", capturedAt: 1_797_400_000_123, width: 4032, height: 3024),
            PhotoFingerprint(id: "Šeima-ąžuolas.jpg", capturedAt: nil, width: 3000, height: 2000)
        ]
        let transport = Transport(body: #"{"ok":true,"receipt":"v1.a.b","account":\#(accountJSON)}"#)
        _ = try await transport.api().unlock(requestID: "r1", digest: BookUnlockRule.digest(of: placed), secret: "s")

        let body = try #require(transport.requests.first?.httpBody)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(Set(object.keys) == ["requestID", "digest"])
        let text = try #require(String(data: body, encoding: .utf8))
        for photo in placed {
            #expect(!text.contains(photo.id))
        }
        #expect(!text.contains("4032"))
    }
}
