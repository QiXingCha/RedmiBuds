import XCTest
@testable import RedmiBuds

final class LaunchCommandTests: XCTestCase {
    func testAppFlagsAndSystemPreferencesStillLaunchNormally() {
        XCTAssertEqual(LaunchCommand([]), .run)
        XCTAssertEqual(LaunchCommand(["--diagnose", "--preview"]), .run)
        XCTAssertEqual(LaunchCommand(["-NSDocumentRevisionsDebugMode", "YES"]), .run)
        XCTAssertEqual(LaunchCommand(["-psn_0_42"]), .run)
    }

    func testInvalidOfflineRequestNeverStartsBluetooth() {
        XCTAssertEqual(LaunchCommand(["--help"]), .help)
        XCTAssertEqual(LaunchCommand(["-h"]), .help)
        XCTAssertEqual(LaunchCommand(["--check-resources"]), .checkResources)
        for request in [["--render"], ["--render-panels", ""], ["--render", "--preview"],
                        ["--check-product", "--diagnose"], ["--check-panel-toggle", "--preview"],
                        ["--check-unknown"], ["--check-volume", "--preview"], ["--render-card", "work"],
                        ["--render-controls", "work", "other"], ["--check-resources", "unused"]] {
            XCTAssertEqual(LaunchCommand(request), .invalid, String(describing: request))
        }
    }

    func testDebugExportsAreUnavailableInThePackagedBuild() {
        let export = LaunchCommand(["--render-panels", "work/离线 预览"])
        let check = LaunchCommand(["--check-motion"])
        let toggle = LaunchCommand(["--check-panel-toggle"])
        let volume = LaunchCommand(["--check-volume"])
        #if DEBUG
        XCTAssertEqual(export, .render(.panels, "work/离线 预览"))
        XCTAssertEqual(check, .check(.motion))
        XCTAssertEqual(toggle, .check(.toggle))
        XCTAssertEqual(volume, .check(.volume))
        XCTAssertTrue(ProductResource.validate())
        #else
        XCTAssertEqual(export, .invalid)
        XCTAssertEqual(check, .invalid)
        XCTAssertEqual(toggle, .invalid)
        XCTAssertEqual(volume, .invalid)
        #endif
    }
}
