import Foundation
import Testing
@testable import LibraryCore

/// Responde 503 nas primeiras `fails` chamadas a um host de teste, depois 200.
final class Flaky503: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var fails: [String: Int] = [:]
    nonisolated(unsafe) static var hits: [String: Int] = [:]
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host?.hasSuffix(".flaky.test") == true
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let host = request.url!.host!
        let status: Int = Self.lock.withLock {
            Self.hits[host, default: 0] += 1
            return Self.hits[host]! <= (Self.fails[host] ?? 0) ? 503 : 200
        }
        let resp = HTTPURLResponse(url: request.url!, statusCode: status,
                                   httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// 503 isolado (o Google faz isso com a chave boa) nao pausa o host:
/// a chamada repete e volta 200. 503 persistente ainda bloqueia.
@Test func transient503IsRetriedNotBlocked() async throws {
    URLProtocol.registerClass(Flaky503.self)
    defer { URLProtocol.unregisterClass(Flaky503.self) }
    let saved = RateGate.transientRetryDelays
    RateGate.transientRetryDelays = [0, 0]
    defer { RateGate.transientRetryDelays = saved }

    Flaky503.lock.withLock {
        Flaky503.fails["once.flaky.test"] = 1
        Flaky503.fails["always.flaky.test"] = 99
    }
    let gate = RateGate()
    let (_, ok) = try await gate.data(from: URL(string: "https://once.flaky.test/x")!)
    #expect(ok.statusCode == 200)
    #expect(await !gate.isBlocked("once.flaky.test"))

    await #expect(throws: RateGate.Blocked.self) {
        _ = try await gate.data(from: URL(string: "https://always.flaky.test/x")!)
    }
    #expect(await gate.isBlocked("always.flaky.test"))
    // 1 chamada + 2 repeticoes, nao mais
    #expect(Flaky503.lock.withLock { Flaky503.hits["always.flaky.test"] } == 3)
}
