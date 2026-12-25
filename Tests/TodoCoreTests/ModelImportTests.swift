import Foundation
import Testing
@testable import TodoCore

struct ModelImportTests {
    @Test func sendsOpenAICompatibleRequestToConfiguredGateway() throws {
        let settings = try ModelImportConfiguration(baseURL: #"https\://example.test/v1/"#, model: "fixture-model")
        let request = try ModelImportClient(configuration: settings)
            .makeRequest(text: "交报告", apiKey: "fixture-key")
        #expect(request.url?.absoluteString == "https://example.test/v1/chat/completions")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
        let data = try #require(request.httpBody)
        let payload = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(payload["model"] as? String == "fixture-model")
        let messages = try #require(payload["messages"] as? [[String: String]])
        #expect(messages.last?["content"] == "交报告")
    }

    @Test func keepsSourceDeadlinesAndDropsDatesInventedByModel() throws {
        let settings = try ModelImportConfiguration(baseURL: "https://example.test/v1", model: "fixture-model")
        let client = ModelImportClient(configuration: settings)
        let content = #"{"tasks":[{"action":"Submit report","owner":"Alex","system":"CRM","due":"12/2/2025"},{"action":"Review report","due":"12/4/2026"}]}"#
        let response = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content]]]])
        let now = ISO8601DateFormatter().date(from: "2026-11-30T01:00:00Z")!
        let zone = TimeZone(secondsFromGMT: 8 * 3600)!
        let rows = try client.decode(response, source: "Alex: Submit report by 12/2/2025. Review report.", relativeTo: now, in: zone)
        #expect(rows.map(\.task.title) == ["Submit report", "Review report"])
        #expect(rows.first?.task.dueAt == ISO8601DateFormatter().date(from: "2025-12-02T15:59:00Z"))
        #expect(rows.last?.task.dueAt == nil)
        #expect(rows.first?.owner == "Alex")
    }

    @Test func surfacesGatewayAuthenticationErrorBeforeImportingAnything() async throws {
        let configuration = try ModelImportConfiguration(baseURL: "https://example.test/v1", model: "fixture-model")
        let options = URLSessionConfiguration.ephemeral
        options.protocolClasses = [AuthenticationFailure.self]
        let session = URLSession(configuration: options)
        defer { session.finishTasksAndInvalidate() }
        let client = ModelImportClient(configuration: configuration, session: session)

        do {
            _ = try await client.extract("fixture text", apiKey: "fixture-key")
            Issue.record("Expected the fixture gateway to reject authentication")
        } catch ModelImportError.httpStatus(let code) {
            #expect(code == 401)
        }
    }

    @Test func rejectsInsecureOrEmbeddedCredentialsInGatewayURL() {
        #expect(throws: ModelImportError.self) {
            try ModelImportConfiguration(baseURL: "http://example.test/v1", model: "fixture-model")
        }
        #expect(throws: ModelImportError.self) {
            try ModelImportConfiguration(baseURL: "https://user:pass@example.test/v1", model: "fixture-model")
        }
    }
}


private final class AuthenticationFailure: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "example.test"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
