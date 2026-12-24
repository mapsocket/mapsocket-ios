import Foundation
import XCTest
@testable import MapSocketCore

final class FixSignalsTests: XCTestCase {
    func testSpeedKeepsValidValues() {
        XCTAssertEqual(FixSignals.speed(0), 0)
        XCTAssertEqual(FixSignals.speed(4.2), 4.2)
        XCTAssertEqual(FixSignals.speed(4.2, accuracy: 0.5), 4.2)
    }

    func testSpeedDropsUnknownValues() {
        XCTAssertNil(FixSignals.speed(-1), "CoreLocation reports unknown speed as -1")
        XCTAssertNil(FixSignals.speed(3, accuracy: -1), "a negative speedAccuracy means the speed is invalid")
        XCTAssertNil(FixSignals.speed(.nan))
        XCTAssertNil(FixSignals.speed(.infinity))
        XCTAssertNil(FixSignals.speed(3, accuracy: .nan))
    }

    func testCourseKeepsValidValues() {
        XCTAssertEqual(FixSignals.course(0), 0)
        XCTAssertEqual(FixSignals.course(271.5), 271.5)
        XCTAssertEqual(FixSignals.course(360), 360)
        XCTAssertEqual(FixSignals.course(90, accuracy: 10), 90)
    }

    func testCourseDropsUnknownValues() {
        XCTAssertNil(FixSignals.course(-1), "CoreLocation reports unknown course as -1")
        XCTAssertNil(FixSignals.course(90, accuracy: -1), "a negative courseAccuracy means the course is invalid")
        XCTAssertNil(FixSignals.course(360.5))
        XCTAssertNil(FixSignals.course(.nan))
    }
}

final class JailbreakCheckTests: XCTestCase {
    func testStockDeviceIsNotJailbroken() {
        XCTAssertFalse(JailbreakCheck.isJailbroken(fileExists: { _ in false }, canWriteOutsideSandbox: { false }))
    }

    func testAnyJailbreakFileCounts() {
        for path in ["/Applications/Cydia.app", "/bin/bash", "/var/jb"] {
            XCTAssertTrue(
                JailbreakCheck.isJailbroken(fileExists: { $0 == path }, canWriteOutsideSandbox: { false }),
                path
            )
        }
    }

    func testWritingOutsideTheSandboxCounts() {
        XCTAssertTrue(JailbreakCheck.isJailbroken(fileExists: { _ in false }, canWriteOutsideSandbox: { true }))
    }

    func testSignalsOffIOSAreUnknown() {
        #if !os(iOS)
        XCTAssertNil(DeviceSignals.isSimulator)
        XCTAssertNil(DeviceSignals.isJailbroken(), "macOS has /bin/bash; the check must not run there")
        XCTAssertNil(DeviceInfo.current.emulator)
        XCTAssertNil(DeviceInfo.current.rooted)
        #elseif targetEnvironment(simulator)
        XCTAssertEqual(DeviceSignals.isSimulator, true)
        XCTAssertNil(DeviceSignals.isJailbroken(), "the Simulator sees the Mac's file system")
        #endif
    }
}

final class DeviceFieldsInBodyTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func encoded(_ fix: LocationFix, device: DeviceInfo = testDevice) throws -> [String: Any] {
        let body = TrackRequest.make(
            fix: fix,
            userId: "u1",
            stopped: false,
            foreground: true,
            deviceId: "d1",
            description: nil,
            metadata: nil,
            device: device
        )
        let data = try JSONEncoder().encode(body)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testSpeedCourseAndSignalsAreSent() throws {
        var device = testDevice
        device.emulator = false
        device.rooted = true
        let json = try encoded(fix(at: now, speed: 3.5, course: 182), device: device)
        XCTAssertEqual(json["speed"] as? Double, 3.5)
        XCTAssertEqual(json["course"] as? Double, 182)
        XCTAssertEqual(json["emulator"] as? Bool, false)
        XCTAssertEqual(json["rooted"] as? Bool, true)
        XCTAssertNil(json["webdriver"], "webdriver is browser-only")
    }

    func testUnknownValuesAreOmitted() throws {
        let json = try encoded(fix(at: now))
        XCTAssertNil(json["speed"])
        XCTAssertNil(json["course"])
        XCTAssertNil(json["emulator"])
        XCTAssertNil(json["rooted"])
    }

    func testNegativeValuesInAFixAreNeverSent() throws {
        let json = try encoded(fix(at: now, speed: -1, course: -1))
        XCTAssertNil(json["speed"])
        XCTAssertNil(json["course"])
    }

    func testQueuedBodiesFromOlderVersionsStillDecode() throws {
        let old = #"{"userId":"u1","latitude":38.7,"longitude":-9.1,"recordedAt":"2027-01-15T07:59:55.000Z"}"#
        let body = try JSONDecoder().decode(TrackRequest.self, from: Data(old.utf8))
        XCTAssertNil(body.speed)
        XCTAssertNil(body.course)
        XCTAssertNil(body.emulator)
        XCTAssertNil(body.rooted)
    }

    func testIdleFixDropsStaleSpeedAndCourse() throws {
        var decider = TrackingDecider(options: .responsive)
        _ = decider.evaluate(fix(at: now, speed: 5, course: 90), now: now)
        let idle = try XCTUnwrap(decider.idleFix(now: now.addingTimeInterval(600)))
        XCTAssertNil(idle.speed)
        XCTAssertNil(idle.course)
    }
}
