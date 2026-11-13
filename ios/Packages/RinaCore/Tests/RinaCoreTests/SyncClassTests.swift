import XCTest
@testable import RinaCore

/// Asserts `RinaCommand.syncClass` for every case. The switch below is
/// exhaustive (no `default`) so a newly added `RinaCommand` case fails to
/// compile here until its class is decided.
final class SyncClassTests: XCTestCase {
    func testClassForEveryCommand() {
        let sample: [RinaCommand] = [
            .setColor(hex: "#000000"),
            .setBrightness(raw: 128),
            .setHintLED(led: 5),
            .setMode(mode: "idle"),
            .setAutoInterval(ms: 500),
            .setScrollInterval(intervalMs: 100, fps: nil),
            .startScroll(intervalMs: 100, fps: nil, sourceText: nil),
            .scrollStep(direction: 1),
            .scrollSeek(frameIndex: 0),
            .setScrollLoop(loop: true),
            .pauseScroll,
            .resumeScroll,
            .stopScroll(restoreAuto: nil, clear: nil),
            .pause,
            .resume,
            .applySavedFace(index: 0, id: nil, reason: nil, playback: nil),
            .button(button: "B1"),
            .button(button: "B2"),
            .button(button: "B3"),
            .terminateOtherActivities(targetMode: nil),
            .resetBatteryMin,
            .resetBatteryMax,
            .batteryOverlay(singleShot: nil),
            .reboot,
            .getInfo,
            .subscribe(preview: nil, status: nil, power: nil, log: nil),
            .logSubscribe(on: true),
            .wifiStatus,
            .wifiScan,
            .wifiScanResult,
            .wifiSetCredentials(ssid: "s", password: "p"),
            .wifiClearCredentials,
            .wifiSetMode(mode: "sta"),
            .wifiConnect,
            .wifiSetAp(ssid: "s", password: "p"),
            .wifiSetHotspotCredentials(ssid: "s", password: "p"),
            .wifiClearHotspotCredentials,
            .faceRename(id: "1", name: "n"),
            .faceReorder(ids: ["1"]),
            .faceDelete(id: "1"),
            .faceUpsert(face: FaceUpsertPayload(name: "n", type: "custom", frameHex: String(repeating: "0", count: 94))),
            .facesClearUser,
            .setDeviceName(name: "n"),
            .identify(number: 1, ttlMs: nil),
            .clockSample,
            .groupStart(atUs: 0, bootId: "b", intervalMs: 100, startFrame: nil, loop: nil),
        ]

        for cmd in sample {
            XCTAssertEqual(cmd.syncClass, expectedClass(for: cmd), "\(cmd.name)")
        }
    }

    /// Exhaustive switch (no `default`): a new `RinaCommand` case must be
    /// added here, and its class decided, before it compiles.
    private func expectedClass(for cmd: RinaCommand) -> SyncClass {
        switch cmd {
        case .setColor, .setBrightness, .setAutoInterval, .setHintLED, .identify, .batteryOverlay:
            return .setting
        case .setMode, .pause, .resume, .terminateOtherActivities, .button, .applySavedFace:
            return .content
        case .setScrollInterval, .startScroll, .scrollStep, .scrollSeek, .setScrollLoop,
             .pauseScroll, .resumeScroll, .stopScroll, .groupStart:
            return .content
        case .faceUpsert, .faceDelete, .faceReorder, .faceRename, .facesClearUser, .setDeviceName:
            return .perBoardOnly
        case .clockSample, .getInfo, .subscribe, .logSubscribe:
            return .maintenance
        case .reboot, .resetBatteryMin, .resetBatteryMax:
            return .maintenance
        case .wifiStatus, .wifiScan, .wifiScanResult, .wifiSetCredentials, .wifiClearCredentials,
             .wifiSetMode, .wifiConnect, .wifiSetAp, .wifiSetHotspotCredentials, .wifiClearHotspotCredentials:
            return .maintenance
        }
    }
}
