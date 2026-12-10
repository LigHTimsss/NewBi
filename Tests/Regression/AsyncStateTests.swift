import Foundation
import Testing
import os
@testable import NewBi

/// 使用真正的业务模型和 BiliClient，以可控响应重排请求完成顺序；不访问 B 站。
@Suite(.serialized)
@MainActor
struct AsyncStateTests {
    @Test func oldAuthenticationCannotCommitOrCancelNewLogin() throws {
        let old = Credentials.beginLogin()
        let current = Credentials.beginLogin()
        defer { Credentials.cancelLogin(current) }
        Credentials.cancelLogin(old)
        #expect(Credentials.isCurrent(current))
        // 无效世代必须在操作 Cookie / Keychain 前返回；不写入测试账号。
        let cookies = ["SESSDATA": "regression-session", "DedeUserID": "0"].map { name, value in
            HTTPCookie(properties: [.domain: ".bilibili.com", .path: "/", .name: name, .value: value])!
        }
        #expect(!Credentials.commit(cookies: cookies, token: nil, generation: old))
        #expect(Credentials.isCurrent(current))
    }

    @Test func isolatedClientDoesNotShareAuthenticationCookies() async throws {
        let fixture = HTTPFixture()
        defer { fixture.close() }
        #expect(BiliClient.csrfToken == "regression-csrf")
        let cookies = await fixture.client.cookies()
        #expect(!cookies.contains { $0.name == "bili_jct" })
        #expect(BiliClient.csrfToken == "regression-csrf")
    }

    @Test func doubleCommentSubmissionIsRejectedAndFailureAllowsRetry() async throws {
        let fixture = HTTPFixture()
        defer { fixture.close() }
        let model = CommentModel(oid: 1, client: fixture.client)
        let first = Task { try await model.send("first") }
        let request = try await fixture.next()
        #expect(model.isSending)
        do {
            try await model.send("duplicate")
            Issue.record("同一评论区不能并发提交第二条评论")
        } catch BiliError.operationInProgress {
        }
        request.respond(code: -400, data: "null")
        do { _ = try await first.value; Issue.record("失败响应应抛错") } catch {}
        #expect(!model.isSending)
        let retry = Task { try await model.send("retry") }
        try await fixture.next().respond(data: "{}")
        _ = try await retry.value
        #expect(!model.isSending)
        #expect(fixture.receivedCount == 2)
    }

    @Test func staleFollowReadCannotOverwriteMutationAndDuplicateIsRejected() async throws {
        let fixture = HTTPFixture()
        defer { fixture.close() }
        let model = RelationModel(mid: 1, client: fixture.client)
        let read = Task { await model.refresh() }
        let oldRead = try await fixture.next()
        let write = Task { try await model.toggle() }
        let mutation = try await fixture.next()
        do {
            try await model.toggle()
            Issue.record("关注请求应互斥")
        } catch BiliError.operationInProgress {
        }
        mutation.respond(data: "null")
        try await write.value
        oldRead.respond(data: #"{"attribute":0}"#)
        await read.value
        #expect(model.isFollowing)
        #expect(model.followerDelta == 1)
        #expect(model.followFeedback == 1)
        let unfollow = Task { try await model.toggle() }
        try await fixture.next().respond(code: -400, data: "null")
        do { try await unfollow.value; Issue.record("失败响应应抛错") } catch {}
        #expect(model.isFollowing)
        #expect(model.followerDelta == 1)
        #expect(!model.isUpdating)
    }

    @Test func refreshDuringPaginationRestartsAtPageOne() async throws {
        let fixture = HTTPFixture()
        defer { fixture.close() }
        let model = FolderModel(id: 1, client: fixture.client)
        let initial = Task { await model.refresh() }
        try await fixture.next().respond(data: Self.page(id: 10))
        await initial.value
        let firstItem = try #require(model.medias.first)
        let pagination = Task { await model.loadMore(after: firstItem) }
        let oldPage = try await fixture.next()
        #expect(oldPage.query("pn") == "2")
        let refresh = Task { await model.refresh() }
        let newPage = try await fixture.next()
        #expect(newPage.query("pn") == "1")
        // 旧分页被取消后结束，不能结束仍在等待的首页 loading。
        await pagination.value
        oldPage.respond(data: Self.page(id: 20))
        #expect(model.isLoading)
        newPage.respond(data: Self.page(id: 30))
        await refresh.value
        #expect(model.medias.map(\.id) == [30])
        let newItem = try #require(model.medias.first)
        let next = Task { await model.loadMore(after: newItem) }
        let request = try await fixture.next()
        #expect(request.query("pn") == "2")
        request.respond(data: Self.page(id: 40, hasMore: false))
        await next.value
        #expect(model.medias.map(\.id) == [30, 40])
        #expect(!model.hasMore)
    }

    @Test func sortABAOnlyAcceptsLatestPage() async throws {
        let fixture = HTTPFixture()
        defer { fixture.close() }
        let model = FolderModel(id: 1, client: fixture.client)
        let initial = Task { await model.refresh() }
        let first = try await fixture.next()
        model.order = .view
        let second = try await fixture.next()
        model.order = .mtime
        let third = try await fixture.next()
        first.respond(data: Self.page(id: 1))
        second.respond(data: Self.page(id: 2))
        await initial.value
        #expect(model.isLoading)
        third.respond(data: Self.page(id: 3, hasMore: false))
        try await fixture.waitUntil { !model.isLoading }
        #expect(model.medias.map(\.id) == [3])
    }

    @Test func clearWatchLaterDiscardsOlderRead() async throws {
        let fixture = HTTPFixture()
        defer { fixture.close() }
        let model = WatchLaterModel(client: fixture.client)
        let read = Task { await model.refresh() }
        let old = try await fixture.next()
        let clear = Task { try await model.clear() }
        let mutation = try await fixture.next()
        mutation.respond(data: "null")
        try await clear.value
        old.respond(data: #"{"list":[{"aid":1,"bvid":"BVfixture","title":"old","pic":"","duration":10}]}"#)
        await read.value
        #expect(model.items.isEmpty)
        #expect(!model.isLoading)
        let fresh = Task { await model.refresh() }
        try await fixture.next().respond(data: #"{"list":[]}"#)
        await fresh.value
        #expect(model.error == nil)
    }

    private static func page(id: Int, hasMore: Bool = true) -> String {
        #"{"medias":[{"id":\#(id),"title":"fixture","cover":"","duration":1}],"has_more":\#(hasMore)}"#
    }
}

@MainActor
private final class HTTPFixture {
    let client: BiliClient
    private struct Inbox {
        var requests: [ControlledProtocol] = []
        var receivedCount = 0
    }
    private let inbox = OSAllocatedUnfairLock(initialState: Inbox())
    var receivedCount: Int { inbox.withLock { $0.receivedCount } }
    private let savedCSRF: [HTTPCookie]
    private let csrf: HTTPCookie

    init() {
        savedCSRF = (HTTPCookieStorage.shared.cookies ?? []).filter { $0.name == "bili_jct" }
        savedCSRF.forEach { HTTPCookieStorage.shared.deleteCookie($0) }
        csrf = HTTPCookie(properties: [.domain: ".bilibili.com", .path: "/", .name: "bili_jct", .value: "regression-csrf"])!
        HTTPCookieStorage.shared.setCookie(csrf)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ControlledProtocol.self]
        client = BiliClient(isolatedCookies: [], configuration: config)
        ControlledProtocol.handler.withLock { handler in
            handler = { [inbox] request in
                inbox.withLock { state in
                    state.receivedCount += 1
                    state.requests.append(request)
                }
            }
        }
    }

    func next() async throws -> ControlledProtocol {
        try await waitUntil { self.inbox.withLock { !$0.requests.isEmpty } }
        return inbox.withLock { $0.requests.removeFirst() }
    }

    func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition() {
            guard ContinuousClock.now < deadline else { throw FixtureError.timeout }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func close() {
        ControlledProtocol.handler.withLock { $0 = nil }
        HTTPCookieStorage.shared.deleteCookie(csrf)
        savedCSRF.forEach { HTTPCookieStorage.shared.setCookie($0) }
        let client = client
        Task { await client.invalidate() }
    }
}

private enum FixtureError: Error { case timeout }

/// URLSession 在后台调用，唯一共享字段由锁保护；响应由测试显式释放。
private final class ControlledProtocol: URLProtocol, @unchecked Sendable {
    static let handler = OSAllocatedUnfairLock<(@Sendable (ControlledProtocol) -> Void)?>(initialState: nil)
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if let callback = Self.handler.withLock({ $0 }) { callback(self) }
        else { client?.urlProtocol(self, didFailWithError: URLError(.cancelled)) }
    }
    override func stopLoading() { stopped.withLock { $0 = true } }

    func query(_ key: String) -> String? {
        URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == key }?.value
    }

    func respond(code: Int = 0, data: String) {
        guard !stopped.withLock({ $0 }) else { return }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"code":\#(code),"message":"fixture","data":\#(data)}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
