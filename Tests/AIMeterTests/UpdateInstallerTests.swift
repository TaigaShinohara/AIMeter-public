import Foundation
import XCTest
@testable import AIMeter

/// Runs the shipping handoff script against synthetic directories. System
/// inspection, signalling, verification and launch commands are fixture tools;
/// the only real renames are restricted to this test's private directory.
final class UpdateInstallerTests: XCTestCase {
    private final class Fixture {
        let root: URL
        let destination: URL
        let retained: URL
        let candidate: URL

        init() throws {
            let fixtureRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("AIMeter-installer-\(UUID().uuidString)", isDirectory: true)
            let fixtureDestination = fixtureRoot.appendingPathComponent("Apps with spaces $literal ; 'quoted' $(echo harmless)")
                .appendingPathComponent("AIMeter.app", isDirectory: true)
            let fixtureRetained = fixtureRoot.appendingPathComponent(".AIMeter-update $literal 'quoted'", isDirectory: true)
            root = fixtureRoot
            destination = fixtureDestination
            retained = fixtureRetained
            candidate = fixtureRetained.appendingPathComponent("expanded/AIMeter.app", isDirectory: true)
            for directory in [destination, candidate] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                         attributes: [.posixPermissions: 0o700])
            }
            try write("old", to: destination.appendingPathComponent("generation"))
            try write("new", to: candidate.appendingPathComponent("generation"))
            try write("keep", to: root.appendingPathComponent("unrelated-sentinel"))
        }

        var resultPath: String { retained.lastPathComponent + "/result" }

        func cleanup() { try? FileManager.default.removeItem(at: root) }

        func contents(_ relative: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
        }

        func generation(at app: URL) throws -> String {
            try String(contentsOf: app.appendingPathComponent("generation"), encoding: .utf8)
        }

        private func write(_ value: String, to url: URL) throws {
            try value.write(to: url, atomically: true, encoding: .utf8)
        }

        private func shellQuote(_ value: String) -> String {
            "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }

        func run(fault: String = "", parentMode: String = "gone") throws -> Int32 {
            let commands = ["/usr/bin/codesign": "codesign", "/usr/sbin/spctl": "spctl",
                            "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister": "register",
                            "/usr/bin/pluginkit": "pluginkit",
                            "/usr/bin/open": "open", "/bin/ps": "ps", "/bin/kill": "kill",
                            "/bin/sleep": "sleep", "/bin/mv": "mv", "/bin/echo": "echo", "/bin/rm": "rm"]
            var script = UpdateInstallation.installerScript
            for (command, name) in commands {
                script = script.replacingOccurrences(of: command, with: "fixture " + name)
            }
            // Fail closed if a fixture replacement stops matching the shipping
            // script; this test must never inspect or signal actual apps.
            for command in commands.keys {
                guard !script.contains(command) else {
                    throw NSError(domain: "UpdateInstallerFixture", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Unreplaced command: \(command)"])
                }
            }
            let scriptURL = retained.appendingPathComponent("fixture-install.sh")
            // The stubs are a shell function, not a child program, so hundreds
            // of polling steps do not depend on how fast processes can start.
            try write(Self.commandStub + "\n" + script, to: scriptURL)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [scriptURL.path, "987654", destination.path, candidate.path, retained.path]
            process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "LC_ALL": "C",
                                   "FIXTURE_ROOT": root.path, "FIXTURE_DESTINATION": destination.path,
                                   "FIXTURE_CANDIDATE": candidate.path, "FIXTURE_FAULT": fault,
                                   "FIXTURE_PARENT_MODE": parentMode]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let finished = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in finished.signal() }
            try process.run()
            // Only a guard against a hang; every wait inside the script is stubbed.
            if finished.wait(timeout: .now() + 120) == .timedOut {
                process.terminate()
                XCTFail("Synthetic installer did not finish")
            }
            process.waitUntilExit()
            return process.terminationStatus
        }

        private static let commandStub = #"""
        fixture() {
        local command="$1" last="" argument generation checks
        shift
        for argument in "$@"; do last="$argument"; done
        case "$command" in
          codesign)
            [[ "$FIXTURE_FAULT" == "signature" && "$last" == "$FIXTURE_CANDIDATE" ]] && return 12
            return 0
            ;;
          spctl) return 0 ;;
          register)
            [[ "$last" == "$FIXTURE_DESTINATION" && -f "$last/generation" ]] || return 125
            generation="$(<"$last/generation")"
            [[ "$FIXTURE_FAULT" == "registration" && "$generation" == "new" ]] && return 15
            return 0
            ;;
          pluginkit)
            [[ "$last" == "$FIXTURE_DESTINATION/Contents/PlugIns/AIMeterWidget.appex" ]] || return 125
            return 0
            ;;
          ps)
            if [[ -f "$FIXTURE_ROOT/running" && "$(<"$FIXTURE_ROOT/running")" == "1" ]]; then
                printf '4242 %s/Contents/MacOS/AIMeter\n' "$FIXTURE_DESTINATION"
            fi
            return 0
            ;;
          kill)
            if [[ "$1" == "-0" && "$2" == "987654" ]]; then
                checks=0
                [[ -f "$FIXTURE_ROOT/parent-checks" ]] && checks="$(<"$FIXTURE_ROOT/parent-checks")"
                checks=$((checks + 1))
                printf '%s' "$checks" >"$FIXTURE_ROOT/parent-checks"
                [[ "$FIXTURE_PARENT_MODE" == "alive" ]] && return 0
                [[ "$FIXTURE_PARENT_MODE" == "wait-then-exit" && "$checks" -le 3 ]] && return 0
                return 1
            fi
            if [[ "$1" == "-0" && "$2" == "4242" ]]; then
                [[ -f "$FIXTURE_ROOT/running" && "$(<"$FIXTURE_ROOT/running")" == "1" ]]
                return $?
            fi
            if [[ "$1" == "-TERM" && "$2" == "4242" ]]; then
                printf '0' >"$FIXTURE_ROOT/running"
                return 0
            fi
            return 125
            ;;
          sleep)
            printf '%s\n' "$1" >>"$FIXTURE_ROOT/sleeps"
            return 0
            ;;
          open)
            [[ "$last" == "$FIXTURE_DESTINATION" && -f "$last/generation" ]] || return 125
            generation="$(<"$last/generation")"
            printf '%s\n' "$generation" >>"$FIXTURE_ROOT/launches"
            [[ ( "$FIXTURE_FAULT" == "open" || "$FIXTURE_FAULT" == restore* ) && "$generation" == "new" ]] && return 13
            printf '1' >"$FIXTURE_ROOT/running"
            return 0
            ;;
          mv)
            [[ "$#" -eq 2 ]] || return 125
            case "$1" in "$FIXTURE_ROOT"/*) ;; *) return 125 ;; esac
            case "$2" in "$FIXTURE_ROOT"/*) ;; *) return 125 ;; esac
            if [[ "$FIXTURE_FAULT" == "rename" && "$1" == "$FIXTURE_CANDIDATE" ]]; then return 14; fi
            if [[ "$FIXTURE_FAULT" == restore* && "$1" == */previous.app ]]; then return 14; fi
            if [[ "$FIXTURE_FAULT" == "restore-broken" && "$1" == */failed.app ]]; then return 14; fi
            /bin/mv "$@"
            ;;
          rm)
            [[ "$1" == "-rf" ]] || return 125
            shift
            for argument in "$@"; do
              case "$argument" in "$FIXTURE_ROOT"/*) ;; *) return 125 ;; esac
              /bin/rm -rf "$argument"
            done
            ;;
          echo) printf '%s\n' "$*" ;;
          *) return 125 ;;
        esac
        }
        """#
    }

    /// The handoff fixtures stub codesign, so check the shipping requirement
    /// argument against the real tool. /bin/ls is valid but is not AIMeter:
    /// exit 3 means codesign parsed the requirement and it was not satisfied.
    func testInstallerRequirementIsAcceptedByRealCodesign() throws {
        let script = UpdateInstallation.installerScript
        let start = try XCTUnwrap(script.range(of: "-R '"))
        let end = try XCTUnwrap(script.range(of: "'", range: start.upperBound..<script.endIndex))
        let argument = String(script[start.upperBound..<end.lowerBound])
        XCTAssertEqual(argument, "=" + UpdateInstallation.requirement(identifier: "com.local.AIMeter"))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["--verify", "--strict", "-R", argument, "/bin/ls"]
        process.environment = UpdateInstallation.environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 3)
    }

    func testSuccessfulHandoffWaitsForParentAndPreservesPreviousWithLiteralPaths() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        XCTAssertEqual(try fixture.run(parentMode: "wait-then-exit"), 0)
        XCTAssertEqual(try fixture.generation(at: fixture.destination), "new")
        XCTAssertEqual(try fixture.generation(at: fixture.retained.appendingPathComponent("previous.app")), "old")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.candidate.path))
        XCTAssertEqual(try String(contentsOf: fixture.retained.appendingPathComponent("result"), encoding: .utf8), "installed")
        XCTAssertEqual(try fixture.contents("launches"), "new\n")
        XCTAssertEqual(try fixture.contents("unrelated-sentinel"), "keep")
        XCTAssertGreaterThanOrEqual(Int(try fixture.contents("parent-checks")) ?? 0, 5)
    }

    func testCandidateVerificationFailureLeavesCurrentAppInPlace() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        XCTAssertNotEqual(try fixture.run(fault: "signature"), 0)
        XCTAssertEqual(try fixture.generation(at: fixture.destination), "old")
        XCTAssertEqual(try fixture.generation(at: fixture.candidate), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.retained.appendingPathComponent("previous.app").path))
        XCTAssertEqual(try String(contentsOf: fixture.retained.appendingPathComponent("result"), encoding: .utf8), "failed")
        XCTAssertEqual(try fixture.contents("launches"), "old\n")
    }

    func testCandidateRenameFailureRestoresThePreviousApp() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        XCTAssertNotEqual(try fixture.run(fault: "rename"), 0)
        XCTAssertEqual(try fixture.generation(at: fixture.destination), "old")
        XCTAssertEqual(try fixture.generation(at: fixture.candidate), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.retained.appendingPathComponent("previous.app").path))
        XCTAssertEqual(try fixture.contents("launches"), "old\n")
    }

    func testNewAppLaunchFailureRollsBackAndRetainsFailedCandidate() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        XCTAssertNotEqual(try fixture.run(fault: "open"), 0)
        XCTAssertEqual(try fixture.generation(at: fixture.destination), "old")
        XCTAssertEqual(try fixture.generation(at: fixture.retained.appendingPathComponent("failed.app")), "new")
        XCTAssertEqual(try String(contentsOf: fixture.retained.appendingPathComponent("result"), encoding: .utf8), "restored")
        XCTAssertEqual(try fixture.contents("launches"), "new\nold\n")
    }

    func testParentTimeoutLeavesBothBundlesUntouched() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        XCTAssertNotEqual(try fixture.run(parentMode: "alive"), 0)
        XCTAssertEqual(try fixture.generation(at: fixture.destination), "old")
        XCTAssertEqual(try fixture.generation(at: fixture.candidate), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.retained.appendingPathComponent("previous.app").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("launches").path))
        XCTAssertEqual(try fixture.contents("parent-checks"), "151")
        XCTAssertEqual(try String(contentsOf: fixture.retained.appendingPathComponent("result"), encoding: .utf8), "failed")
    }

    func testRegistrationFailureKeepsTheWorkingNewApp() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        XCTAssertEqual(try fixture.run(fault: "registration"), 0)
        XCTAssertEqual(try fixture.generation(at: fixture.destination), "new")
        XCTAssertEqual(try fixture.contents(fixture.resultPath), "installed-unregistered")
        XCTAssertEqual(try fixture.contents("launches"), "new\n")
    }

    func testFailedRestoreNeverReportsSuccess() throws {
        for (fault, result) in [("restore", "unconfirmed"), ("restore-broken", "broken")] {
            let fixture = try Fixture()
            defer { fixture.cleanup() }
            XCTAssertNotEqual(try fixture.run(fault: fault), 0)
            XCTAssertEqual(try fixture.contents(fixture.resultPath), result, fault)
            XCTAssertEqual(try fixture.generation(at: fixture.retained.appendingPathComponent("previous.app")), "old")
        }
    }

    func testOnlyOneGenerationOfPreviousAppsRemainsAfterSuccess() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let old = fixture.root.appendingPathComponent(".AIMeter-update-aB3dE9", isDirectory: true)
        let unrelated = fixture.root.appendingPathComponent(".AIMeter-update-notes-kept", isDirectory: true)
        let linkTarget = fixture.root.appendingPathComponent("link-target", isDirectory: true)
        for directory in [old.appendingPathComponent("previous.app"), unrelated, linkTarget] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let link = fixture.root.appendingPathComponent(".AIMeter-update-LiNk12")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: linkTarget)
        XCTAssertEqual(try fixture.run(), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        for kept in [unrelated, linkTarget, link, fixture.retained.appendingPathComponent("previous.app")] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path), kept.lastPathComponent)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.retained.appendingPathComponent("expanded").path))
    }

    func testResultMessageIsShownOnceAndPendingIsKept() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let suite = "AIMeter-result-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = fixture.root.appendingPathComponent("AIMeter.app", isDirectory: true)
        let work = fixture.root.appendingPathComponent(".AIMeter-update-aB3dE9", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defaults.set(work.path, forKey: "AIMeterUpdateResultDirectory")
        func read() -> UpdateInstallation.PreviousResult {
            UpdateInstallation.consumeResult(defaults: defaults, bundle: app)
        }
        try "pending".write(to: work.appendingPathComponent("result"), atomically: true, encoding: .utf8)
        XCTAssertEqual(read(), .pending)
        try "installed".write(to: work.appendingPathComponent("result"), atomically: true, encoding: .utf8)
        guard case .message = read() else { return XCTFail("Expected a completion message") }
        XCTAssertEqual(read(), .none)
        XCTAssertNil(defaults.string(forKey: "AIMeterUpdateResultDirectory"))
    }
}
