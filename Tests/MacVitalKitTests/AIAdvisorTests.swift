import XCTest
@testable import MacVitalKit

final class AIAdvisorTests: XCTestCase {

    private func makeEvidence(
        id: UUID = UUID(),
        path: String = "~/Library/Caches/com.acme.app",
        kindHint: String = "缓存",
        headSnippet: String? = nil,
        rebuildEvidence: String? = nil
    ) -> AIEvidence {
        AIEvidence(
            itemID: id,
            redactedPath: path,
            kindHint: kindHint,
            ruleRationale: "测试规则",
            sizeBytes: 4096,
            fileCount: 2,
            isDirectory: true,
            ageInDays: 12,
            headSnippet: headSnippet,
            rebuildEvidence: rebuildEvidence
        )
    }

    private func makeStubSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubCloudURLProtocol.self]
        return URLSession(configuration: config)
    }

    // MARK: - CloudAdvisor

    func testCloudAdvisorRejectsEmptyAPIKey() async {
        let advisor = CloudAdvisor(configuration: .init(apiKey: ""), session: makeStubSession())
        do {
            _ = try await advisor.assess([makeEvidence()])
            XCTFail("expected notConfigured error")
        } catch AdvisorError.notConfigured {
            // expected
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testCloudAdvisorStripsFileContents() {
        let evidence = makeEvidence(headSnippet: "secret-token=12345")
        let sanitized = CloudAdvisor.removingFileContents(evidence)
        XCTAssertNil(sanitized.headSnippet)
        XCTAssertEqual(sanitized.itemID, evidence.itemID)
        XCTAssertEqual(sanitized.redactedPath, evidence.redactedPath)
    }

    func testCloudAdvisorOmitsBetaHeaderAndFallbacksByDefault() async throws {
        let itemID = UUID()
        let captured = CapturedRequestBox()
        let replyJSON = """
        {"assessments":[{"id":"\(itemID.uuidString)","whatItIs":"缓存","consequence":"自动重建","attribution":"Acme","recommendation":"safeToRemove","confidence":0.9}]}
        """
        let envelope = try JSONSerialization.data(withJSONObject: [
            "content": [["type": "text", "text": replyJSON]],
            "stop_reason": "end_turn",
        ])

        StubCloudURLProtocol.setHandler { request in
            captured.store(request)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil
            )!
            return (response, envelope)
        }
        defer { StubCloudURLProtocol.reset() }

        let advisor = CloudAdvisor(configuration: .init(apiKey: "test-key"), session: makeStubSession())
        let result = try await advisor.assess([makeEvidence(id: itemID, headSnippet: "should-strip")])
        XCTAssertEqual(result[itemID]?.source, .cloud)

        let req = try XCTUnwrap(captured.request)
        XCTAssertNil(req.value(forHTTPHeaderField: "anthropic-beta"))
        let body = try XCTUnwrap(captured.body)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertNil(json["fallbacks"])
        let bodyText = String(decoding: body, as: UTF8.self)
        XCTAssertFalse(bodyText.contains("should-strip"))
    }

    func testCloudAdvisorIncludesBetaHeaderAndFallbacksWhenConfigured() async throws {
        let itemID = UUID()
        let captured = CapturedRequestBox()
        let replyJSON = """
        {"assessments":[{"id":"\(itemID.uuidString)","whatItIs":"缓存","consequence":"自动重建","attribution":"Acme","recommendation":"safeToRemove","confidence":0.9}]}
        """
        let envelope = try JSONSerialization.data(withJSONObject: [
            "content": [["type": "text", "text": replyJSON]],
            "stop_reason": "end_turn",
        ])

        StubCloudURLProtocol.setHandler { request in
            captured.store(request)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil
            )!
            return (response, envelope)
        }
        defer { StubCloudURLProtocol.reset() }

        let advisor = CloudAdvisor(
            configuration: .init(apiKey: "test-key", betaHeader: "server-side-fallback-2026-07-01"),
            session: makeStubSession()
        )
        _ = try await advisor.assess([makeEvidence(id: itemID)])

        let req = try XCTUnwrap(captured.request)
        XCTAssertEqual(req.value(forHTTPHeaderField: "anthropic-beta"), "server-side-fallback-2026-07-01")
        let body = try XCTUnwrap(captured.body)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["fallbacks"] as? String, "default")
    }

    func testCloudAdvisorHandlesRefusalStopReason() async throws {
        let envelope = try JSONSerialization.data(withJSONObject: [
            "content": [],
            "stop_reason": "refusal",
            "stop_details": ["explanation": "policy refusal"],
        ])

        StubCloudURLProtocol.setHandler { request in
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil
            )!
            return (response, envelope)
        }
        defer { StubCloudURLProtocol.reset() }

        let advisor = CloudAdvisor(configuration: .init(apiKey: "test-key"), session: makeStubSession())
        do {
            _ = try await advisor.assess([makeEvidence()])
            XCTFail("expected refusal error")
        } catch AdvisorError.refused(let detail) {
            XCTAssertEqual(detail, "policy refusal")
        }
    }

    // MARK: - HeuristicAdvisor

    func testHeuristicAdvisorClassifiesCommonPaths() async throws {
        let advisor = HeuristicAdvisor()
        let buildItem = makeEvidence(path: "~/Projects/demo/node_modules", rebuildEvidence: "package-lock.json")
        let containerItem = makeEvidence(path: "~/Library/Containers/com.acme.App")
        let cacheItem = makeEvidence(path: "~/Library/Caches/com.acme.App")

        let results = try await advisor.assess([buildItem, containerItem, cacheItem])

        XCTAssertEqual(results[buildItem.itemID]?.recommendation, .safeToRemove)
        XCTAssertGreaterThanOrEqual(results[buildItem.itemID]?.confidence ?? 0, 0.85)
        XCTAssertEqual(results[containerItem.itemID]?.recommendation, .reviewFirst)
        XCTAssertEqual(results[cacheItem.itemID]?.recommendation, .safeToRemove)
    }

    // MARK: - CompositeAdvisor

    func testCompositeAdvisorFallsBackOnPrimaryFailure() async throws {
        let item = makeEvidence()
        let composite = CompositeAdvisor(primary: FailingAdvisor())
        let results = try await composite.assess([item])
        XCTAssertEqual(results[item.itemID]?.source, .heuristic)
    }

    func testCompositeAdvisorFallsBackOnTimeout() async throws {
        let item = makeEvidence()
        let composite = CompositeAdvisor(primary: SlowAdvisor(), timeout: .milliseconds(50))
        let results = try await composite.assess([item])
        XCTAssertEqual(results[item.itemID]?.source, .heuristic)
    }

    func testCompositeAdvisorDropsForeignIDsAndMergesValidOnes() async throws {
        let known = makeEvidence()
        let foreignID = UUID()
        let primary = StubPrimaryAdvisor(assessments: [
            known.itemID: AIAssessment(
                itemID: known.itemID,
                confidence: 0.92,
                attribution: "Acme",
                whatItIs: "已知缓存",
                consequence: "可重建",
                recommendation: .safeToRemove,
                source: .localModel
            ),
            foreignID: AIAssessment(
                itemID: foreignID,
                confidence: 0.99,
                whatItIs: "伪造项",
                consequence: "不应出现",
                recommendation: .safeToRemove,
                source: .localModel
            ),
        ])
        let composite = CompositeAdvisor(primary: primary)
        let results = try await composite.assess([known])
        XCTAssertEqual(results.count, 1)
        XCTAssertNil(results[foreignID])
        XCTAssertEqual(results[known.itemID]?.source, .localModel)
        XCTAssertEqual(results[known.itemID]?.attribution, "Acme")
    }
}

private struct FailingAdvisor: AIAdvisor {
    let source: AISource = .cloud
    func assess(_ batch: [AIEvidence]) async throws -> [UUID: AIAssessment] {
        throw AdvisorError.transport("boom")
    }
}

private struct SlowAdvisor: AIAdvisor {
    let source: AISource = .localModel
    func assess(_ batch: [AIEvidence]) async throws -> [UUID: AIAssessment] {
        try await Task.sleep(for: .seconds(5))
        return [:]
    }
}

private struct StubPrimaryAdvisor: AIAdvisor {
    let source: AISource = .localModel
    let assessments: [UUID: AIAssessment]
    func assess(_ batch: [AIEvidence]) async throws -> [UUID: AIAssessment] {
        assessments
    }
}

private final class CapturedRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedRequest: URLRequest?
    private var storedBody: Data?

    func store(_ request: URLRequest) {
        let body = request.httpBody ?? Self.readStream(request.httpBodyStream)
        lock.lock()
        storedRequest = request
        storedBody = body
        lock.unlock()
    }

    var request: URLRequest? {
        lock.lock(); defer { lock.unlock() }
        return storedRequest
    }

    var body: Data? {
        lock.lock(); defer { lock.unlock() }
        return storedBody
    }

    private static func readStream(_ stream: InputStream?) -> Data? {
        guard let stream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

private final class StubCloudURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var handler: ((URLRequest) -> (HTTPURLResponse, Data))?

    static func setHandler(_ block: @escaping (URLRequest) -> (HTTPURLResponse, Data)) {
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
        let (response, data) = block(request)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
