import Foundation
import XCTest
@testable import ManpingApp

final class ExternalMpvIPCTests: XCTestCase {
  @discardableResult
  private func apply(_ json: String, to state: inout M7ExternalMpvState,
    awaitingLoad: Bool = false, file: StaticString = #filePath, line: UInt = #line) throws -> Bool {
    let data = Data(json.utf8)
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any],
      file: file, line: line)
    let name = try XCTUnwrap(object["name"] as? String, file: file, line: line)
    return M7ExternalMpv.applyPropertyChange(object, name: name, awaitingLoad: awaitingLoad, to: &state)
  }

  func testPropertyChangeMirrorsPlaybackAndSharedSettings() throws {
    var state = M7ExternalMpvState()
    XCTAssertTrue(try apply(#"{"event":"property-change","name":"time-pos","data":12.5}"#, to: &state))
    XCTAssertTrue(try apply(#"{"event":"property-change","name":"duration","data":100}"#, to: &state))
    XCTAssertTrue(try apply(#"{"event":"property-change","name":"speed","data":1.5}"#, to: &state))
    XCTAssertTrue(try apply(#"{"event":"property-change","name":"volume","data":70}"#, to: &state))
    XCTAssertTrue(try apply(#"{"event":"property-change","name":"sub-delay","data":0.36}"#, to: &state))
    XCTAssertTrue(try apply(#"{"event":"property-change","name":"aid","data":2}"#, to: &state))
    XCTAssertTrue(try apply(#"{"event":"property-change","name":"sid","data":3}"#, to: &state))
    XCTAssertTrue(try apply(#"{"event":"property-change","name":"af","data":"dynaudnorm"}"#, to: &state))
    XCTAssertTrue(try apply(#"{"event":"property-change","name":"glsl-shaders","data":["a.glsl"]}"#, to: &state))
    XCTAssertTrue(try apply(#"{"event":"property-change","name":"pause","data":true}"#, to: &state))
    XCTAssertEqual(state.time, 12.5)
    XCTAssertEqual(state.duration, 100)
    XCTAssertEqual(state.speed, 1.5)
    XCTAssertEqual(state.volume, 70)
    XCTAssertEqual(state.subtitleDelay, 0.4)
    XCTAssertEqual(state.audioTrack, 2)
    XCTAssertEqual(state.subtitleTrack, 3)
    XCTAssertEqual(state.audioFilter, "dynaudnorm")
    XCTAssertEqual(state.shaders, ["a.glsl"])
    XCTAssertTrue(state.paused)
  }

  func testObserveCommandCarriesNumericID() throws {
    let command = M7ExternalMpv.observeCommand(id: 9, name: "sub-delay")
    XCTAssertEqual(command.count, 3)
    XCTAssertEqual(command[0] as? String, "observe_property")
    XCTAssertEqual(command[1] as? Int, 9)
    XCTAssertEqual(command[2] as? String, "sub-delay")
    let data = try JSONSerialization.data(withJSONObject: command)
    let json = try XCTUnwrap(String(data: data, encoding: .utf8))
    XCTAssertFalse(json.contains("\"9\""))
  }

  func testAudioFilterAcceptsMPV042FilterArray() throws {
    var state = M7ExternalMpvState()
    XCTAssertTrue(try apply(#"{"event":"property-change","name":"af","data":[{"name":"loudnorm","enabled":true,"params":{"I":"-16"}}]}"#, to: &state))
    XCTAssertEqual(state.audioFilter, "loudnorm")
    XCTAssertTrue(try apply(#"{"event":"property-change","name":"af","data":[{"name":"loudnorm","enabled":true,"params":{}},{"name":"dynaudnorm","enabled":true,"params":{}}]}"#, to: &state))
    XCTAssertEqual(state.audioFilter, "loudnorm,dynaudnorm")
  }

  func testAwaitingLoadSuppressesStaleIdleAndEOFChanges() throws {
    var state = M7ExternalMpvState()
    state.idle = false
    state.eof = false
    XCTAssertTrue(try apply(#"{"event":"property-change","name":"idle-active","data":true}"#,
      to: &state, awaitingLoad: true))
    XCTAssertTrue(try apply(#"{"event":"property-change","name":"eof-reached","data":true}"#,
      to: &state, awaitingLoad: true))
    XCTAssertFalse(state.idle)
    XCTAssertFalse(state.eof)
    XCTAssertTrue(try apply(#"{"event":"property-change","name":"idle-active","data":true}"#, to: &state))
    XCTAssertTrue(try apply(#"{"event":"property-change","name":"eof-reached","data":true}"#, to: &state))
    XCTAssertTrue(state.idle)
    XCTAssertTrue(state.eof)
  }

  func testUnknownAndMalformedPayloadsLeaveStateAlone() throws {
    var state = M7ExternalMpvState()
    XCTAssertFalse(try apply(#"{"event":"property-change","name":"not-observed","data":1}"#, to: &state))
    XCTAssertTrue(try apply(#"{"event":"property-change","name":"sub-delay","data":"later"}"#, to: &state))
    XCTAssertEqual(state.subtitleDelay, 0)
  }
}
