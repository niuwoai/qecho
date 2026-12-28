import Foundation
import Testing
@testable import musetype

@MainActor
struct InputMethodPackageTests {
    private enum RegistrationFailure: Error { case rejected }

    private func fixture(_ test: (URL, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: root) }
            catch { Issue.record("无法删除输入法临时测试目录") }
        }
        let source = root.appendingPathComponent("Embedded.app")
        try writeBundle(source, build: "91")
        try test(source, root.appendingPathComponent("Input Methods/QechoIME.app"))
    }

    private func writeBundle(_ url: URL, build: String, id: String = InputMethodBridgeContract.inputMethodBundleID) throws {
        let contents = url.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist = ["CFBundleVersion": build, "CFBundleIdentifier": id,
                     "TISInputSourceID": InputMethodBridgeContract.inputSourceID]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
    }

    private func build(_ url: URL) throws -> String? {
        let data = try Data(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        return try PropertyListDecoder().decode([String: String].self, from: data)["CFBundleVersion"]
    }

    @Test func neverInstallsAutomatically() throws {
        try fixture { source, target in
            let result = try InputMethodPackage.prepare(source: source, target: target, automatic: true)
            #expect(result == nil)
            #expect(!FileManager.default.fileExists(atPath: target.deletingLastPathComponent().path))
        }
    }

    @Test(arguments: ["91", "100"])
    func skipsSameAndNewerBuilds(_ installed: String) throws {
        try fixture { source, target in
            try writeBundle(target, build: installed)
            let result = try InputMethodPackage.prepare(source: source, target: target, automatic: true)
            #expect(result == nil)
            #expect(try build(target) == installed)
        }
    }

    @Test func onlyUpgradesAnOlderBundleAndDoesNotRepeat() throws {
        try fixture { source, target in
            try writeBundle(target, build: "9")
            let prepared = try InputMethodPackage.prepare(source: source, target: target, automatic: true, verify: { _ in })
            let package = try #require(prepared)
            #expect(try build(target) == "9")
            try package.install {
                let registeredBuild = try build(target)
                #expect(registeredBuild == "91")
            }
            let again = try InputMethodPackage.prepare(source: source, target: target, automatic: true)
            #expect(again == nil)
        }
    }

    @Test func rejectsUnsignedUpdateAndKeepsOriginal() throws {
        try fixture { source, target in
            try writeBundle(target, build: "90")
            #expect(throws: InputMethodPackage.Failure.invalidSignature) {
                try InputMethodPackage.prepare(source: source, target: target, automatic: true)
            }
            #expect(try build(target) == "90")
        }
    }

    @Test func rejectsNonQEchoOrUnknownBuild() throws {
        try fixture { source, target in
            try writeBundle(target, build: "1", id: "example.other")
            #expect(throws: InputMethodPackage.Failure.invalidBundle) {
                try InputMethodPackage.prepare(source: source, target: target, automatic: true)
            }
            try writeBundle(target, build: "unversioned")
            #expect(throws: InputMethodPackage.Failure.invalidBundle) {
                try InputMethodPackage.prepare(source: source, target: target, automatic: true)
            }
        }
    }

    @Test func leavesSymlinkAlone() throws {
        try fixture { source, target in
            let files = FileManager.default
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.createSymbolicLink(at: target, withDestinationURL: source)
            #expect(throws: InputMethodPackage.Failure.invalidBundle) {
                try InputMethodPackage.prepare(source: source, target: target, automatic: true)
            }
        }
    }

    @Test func leavesConcurrentNewerInstallationAlone() throws {
        try fixture { source, target in
            try writeBundle(target, build: "90")
            let prepared = try InputMethodPackage.prepare(source: source, target: target, automatic: true, verify: { _ in })
            let package = try #require(prepared)
            try writeBundle(target, build: "92")
            #expect(throws: InputMethodPackage.Failure.targetChanged) {
                try package.install { Issue.record("不能注册过期的更新") }
            }
            #expect(try build(target) == "92")
        }
    }

    @Test func restoresOldBundleOnRegistryFailure() throws {
        try fixture { source, target in
            try writeBundle(target, build: "90")
            let prepared = try InputMethodPackage.prepare(source: source, target: target, automatic: true, verify: { _ in })
            let package = try #require(prepared)
            #expect(throws: RegistrationFailure.rejected) {
                try package.install { throw RegistrationFailure.rejected }
            }
            #expect(try build(target) == "90")
        }
    }

    @Test func manualInstallCanRetryAfterFailure() throws {
        try fixture { source, target in
            let prepared = try InputMethodPackage.prepare(source: source, target: target, automatic: false, verify: { _ in })
            let package = try #require(prepared)
            #expect(throws: RegistrationFailure.rejected) {
                try package.install { throw RegistrationFailure.rejected }
            }
            #expect(!FileManager.default.fileExists(atPath: target.path))
            let retry = try InputMethodPackage.prepare(source: source, target: target, automatic: false, verify: { _ in })
            try #require(retry).install {}
            #expect(try build(target) == "91")
        }
    }

    @Test func preservesSourceChoiceOnAutomaticUpdate() {
        typealias State = InputMethodInstaller.Activation
        for state in [State.disabled, .enabled, .selected] {
            #expect(state.desired(automatic: true) == state)
        }
        #expect(State.disabled.desired(automatic: false) == .enabled)
        #expect(State.selected.desired(automatic: false) == .selected)
    }
}
