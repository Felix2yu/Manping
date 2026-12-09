import Foundation
import ManpingCore
import XCTest

@testable import ManpingApp

private final class RelationTestStore: AuthCredentialStore, @unchecked Sendable {
  private let token: AppToken?
  init(authenticated: Bool) {
    token = authenticated ? AppToken(mid: 123, accessToken: "fixture-relation-access",
      refreshToken: "fixture-relation-refresh", expiresAt: 9_999_999_999) : nil
  }
  func load() -> [HTTPCookie] {
    guard token != nil else { return [] }
    return ["SESSDATA": "fixture-relation-session", "bili_jct": "fixture-relation-csrf"]
      .compactMap {
        HTTPCookie(properties: [.name: $0.key, .value: $0.value, .domain: ".bilibili.com",
          .path: "/"])
      }
  }
  func save(_ cookies: [HTTPCookie]) {}
  func loadToken() -> AppToken? { token }
  func saveToken(_ value: AppToken?) {}
  func clear() {}
}

private actor RelationTestTransport: AuthTransport {
  private(set) var requests: [URLRequest] = []
  func send(_ request: URLRequest) async throws -> AuthHTTPResponse {
    requests.append(request)
    let body = request.url?.path == "/x/relation/tags"
      ? #"{"code":0,"data":[{"tagid":0,"name":"默认分组","count":1},{"tagid":5,"name":"技术","count":2}]}"#
      : #"{"code":0,"data":{"attribute":2}}"#
    return AuthHTTPResponse(body: Data(body.utf8),
      response: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
  }
}

private func relationFields(_ request: URLRequest) -> [String: String] {
  let text = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
  let components = URLComponents(string: "https://fixture.invalid/?\(text)")
  return Dictionary(uniqueKeysWithValues: (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
}

@MainActor final class UserRelationsModelTests: XCTestCase {
  private func service(_ transport: RelationTestTransport, authenticated: Bool) async throws -> BiliService {
    let service = BiliService(transport: transport, credentials: RelationTestStore(authenticated: authenticated),
      now: { Date(timeIntervalSince1970: 1000) })
    try await service.restoreCookies()
    return service
  }

  func testUnknownSignedOutRelationOpensLoginInsteadOfDisablingTheButton() async throws {
    let transport = RelationTestTransport()
    let model = UserRelationsModel(service: try await service(transport, authenticated: false))
    defer { model.cancel() }
    var requestedLogin = false
    XCTAssertTrue(model.canToggle(42))
    await model.toggle(mid: 42) { requestedLogin = true }
    XCTAssertTrue(requestedLogin)
    XCTAssertTrue(model.canToggle(42))
    XCTAssertEqual(model.relations[42], .unknown)
    XCTAssertTrue(model.busy.isEmpty)
    let requests = await transport.requests
    XCTAssertTrue(requests.isEmpty)
  }

  func testUnknownSignedInRelationLoadsBeforeTheNextClickMutates() async throws {
    let transport = RelationTestTransport()
    let model = UserRelationsModel(service: try await service(transport, authenticated: true))
    defer { model.cancel() }
    var requestedLogin = false
    await model.toggle(mid: 42) { requestedLogin = true }
    XCTAssertFalse(requestedLogin)
    XCTAssertEqual(model.relations[42], .following)
    var requests = await transport.requests
    XCTAssertEqual(requests.map { $0.url?.path }, ["/x/relation"])

    await model.toggle(mid: 42) { requestedLogin = true }
    requests = await transport.requests
    XCTAssertEqual(requests.map { $0.url?.path }, ["/x/relation", "/x/relation/modify"])
    XCTAssertEqual(model.relations[42], .unfollowed)
  }

  func testFollowWithGroupsKeepsExistingFollowAndSendsTagIDs() async throws {
    let transport = RelationTestTransport()
    let model = UserRelationsModel(service: try await service(transport, authenticated: true))
    defer { model.cancel() }
    await model.load(mid: 42)
    XCTAssertEqual(model.relations[42], .following)

    await model.loadGroups()
    XCTAssertEqual(model.groups.map(\.title), ["默认分组", "技术"])

    await model.follow(mid: 42, groupIDs: [5]) { }
    XCTAssertEqual(model.relations[42], .following)
    let requests = await transport.requests
    let modify = try XCTUnwrap(requests.first { $0.url?.path == "/x/relation/modify" })
    let fields = relationFields(modify)
    XCTAssertEqual(fields["act"], "1")
    XCTAssertEqual(fields["tagids"], "5")
    XCTAssertEqual(fields["fid"], "42")
  }
}
