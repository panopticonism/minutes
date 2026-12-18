import Foundation
import Testing
@testable import MinutesCore

@Suite struct LogFileTests {
    private func log(limit: Int = 1_000_000) -> LogFile {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("minutes-log-\(UUID().uuidString)/Logs")
        return LogFile(url: dir.appendingPathComponent("minutes.log"), limit: limit)
    }

    @Test func writesOneLinePerEventForTheUserOnly() throws {
        let log = log()
        #expect(log.lastLine == nil)
        log.write("opened", area: "app", at: Date(timeIntervalSince1970: 0))
        log.write("two\nlines", area: "audio")
        log.flush()
        let lines = try String(contentsOf: log.url, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines[0].hasSuffix(" [app] opened"))
        #expect(log.lastLine?.hasSuffix(" [audio] two lines") == true)
        func mode(_ path: String) throws -> Int? { try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int }
        #expect(try mode(log.url.path) == 0o600)
        #expect(try mode(log.url.deletingLastPathComponent().path) == 0o700)
    }

    @Test func neverGrowsWithoutEnd() throws {
        let log = log(limit: 500)
        for i in 0..<100 { log.write("event \(i)", area: "app") }
        log.flush()
        let files = try FileManager.default.contentsOfDirectory(atPath: log.url.deletingLastPathComponent().path).sorted()
        #expect(files == ["minutes-older.log", "minutes.log"])
        for url in [log.url, log.olderURL] { #expect(try Data(contentsOf: url).count < 600) }
        #expect(log.lastLine?.hasSuffix("event 99") == true)
    }

    @Test func carriesOnWhenTheFileIsDeleted() throws {
        let log = log()
        log.write("one", area: "app")
        log.flush()
        try FileManager.default.removeItem(at: log.url)
        log.write("two", area: "app")
        #expect(log.lastLine?.hasSuffix("two") == true)
    }

    @Test func errorsLeaveOutNames() {
        // macOS's own words name the disk: 'the volume "Dana's Disk" is out of space'.
        let full = NSError(domain: NSPOSIXErrorDomain, code: 28)
        let e = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError,
                        userInfo: [NSLocalizedDescriptionKey: "The volume “Dana's Disk” is out of space.", NSUnderlyingErrorKey: full])
        #expect(LogFile.describe(e) == "NSCocoaErrorDomain 640, from NSPOSIXErrorDomain 28")
        struct Ours: LoggableError { var errorDescription: String? { "No microphone is available." } }
        #expect(LogFile.describe(Ours()) == "No microphone is available.")
        #expect(LogFile.describe(FolderError.duplicate("Dana 1:1s")) == "FolderError")
        #expect(LogFile.describe(AgentError("Dana said no")) == "AgentError")
    }
}
