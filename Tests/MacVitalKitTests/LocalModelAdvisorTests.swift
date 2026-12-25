import XCTest
@testable import MacVitalKit

final class LocalModelAdvisorTests: XCTestCase {
    func testOnlyNumericLoopbackEndpointsAreAccepted() throws {
        XCTAssertTrue(LocalModelAdvisor.isNumericLoopback(
            try XCTUnwrap(URL(string: "http://127.0.0.1:11434/api/chat"))
        ))
        XCTAssertTrue(LocalModelAdvisor.isNumericLoopback(
            try XCTUnwrap(URL(string: "http://[::1]:11434/api/chat"))
        ))
        XCTAssertFalse(LocalModelAdvisor.isNumericLoopback(
            try XCTUnwrap(URL(string: "http://localhost:11434/api/chat"))
        ))
        XCTAssertFalse(LocalModelAdvisor.isNumericLoopback(
            try XCTUnwrap(URL(string: "https://example.com/api/chat"))
        ))
    }

    func testRedirectOffLoopbackIsBlockedWithoutFollowingSecondHop() async throws {
        let itemID = UUID()
        let requestCount = RequestCounter()
        StubLoopbackURLProtocol.setHandler { request in
            requestCount.increment()
            let redirect = HTTPURLResponse(
                url: request.url!,
                statusCode: 307,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": "https://evil.example/steal"]
            )!
            return .redirect(response: redirect, to: URL(string: "https://evil.example/steal")!)
        }
        defer { StubLoopbackURLProtocol.reset() }

        let advisor = LocalModelAdvisor(configuration: .default, session: makeStubSession())
        do {
            _ = try await advisor.assess([sampleEvidence(id: itemID)])
            XCTFail("expected redirect response to be rejected")
        } catch AdvisorError.transport(let detail) {
            XCTAssertTrue(detail.contains("307"), "unexpected error detail: \(detail)")
        }
        XCTAssertEqual(requestCount.value, 1, "must not follow redirect off loopback")
    }

    func testValidLoopbackResponseDecodesAssessments() async throws {
        let itemID = UUID()
        let inner = """
        {"assessments":[{"id":"\(itemID.uuidString)","whatItIs":"缓存","consequence":"可重建","attribution":"Acme","recommendation":"safeToRemove","confidence":0.9}]}
        """
        let envelope = try JSONSerialization.data(withJSONObject: ["message": ["content": inner]])
        StubLoopbackURLProtocol.setHandler { request in
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil
            )!
            return .data(response: response, body: envelope)
        }
        defer { StubLoopbackURLProtocol.reset() }

        let advisor = LocalModelAdvisor(configuration: .default, session: makeStubSession())
        let assessments = try await advisor.assess([sampleEvidence(id: itemID)])
        let assessment = try XCTUnwrap(assessments[itemID])
        XCTAssertEqual(assessment.source, .localModel)
        XCTAssertEqual(assessment.recommendation, .safeToRemove)
        XCTAssertEqual(assessment.attribution, "Acme")
    }

    func testMalformedLoopbackResponseThrowsMalformedError() async throws {
        StubLoopbackURLProtocol.setHandler { request in
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil
            )!
            return .data(response: response, body: Data("not-json".utf8))
        }
        defer { StubLoopbackURLProtocol.reset() }

        let advisor = LocalModelAdvisor(configuration: .default, session: makeStubSession())
        do {
            _ = try await advisor.assess([sampleEvidence(id: UUID())])
            XCTFail("expected malformedResponse")
        } catch AdvisorError.malformedResponse {
            // expected
        }
    }

    private func makeStubSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubLoopbackURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func sampleEvidence(id: UUID) -> AIEvidence {
        AIEvidence(
            itemID: id,
            redactedPath: "~/Library/Caches/com.acme.app",
            kindHint: "缓存",
            ruleRationale: "App 缓存",
            sizeBytes: 1024,
            fileCount: 3,
            isDirectory: true,
            ageInDays: 10
        )
    }
}

private final class RequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    func increment() {
        lock.lock()
        storage += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private final class StubLoopbackURLProtocol: URLProtocol {
    enum StubResult {
        case data(response: HTTPURLResponse, body: Data)
        case redirect(response: HTTPURLResponse, to: URL)
    }

    private static let lock = NSLock()
    private static var handler: ((URLRequest) -> StubResult)?

    static func setHandler(_ block: @escaping (URLRequest) -> StubResult) {
        lock.lock()
        handler = block
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        handler = nil
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let block = Self.handler
        Self.lock.unlock()

        guard let block else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        switch block(request) {
        case .data(let response, let body):
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        case .redirect(let response, let target):
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
