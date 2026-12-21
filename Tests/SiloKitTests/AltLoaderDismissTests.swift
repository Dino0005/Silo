import Foundation
import Testing
@testable import SiloKit

/// `AltLoaderSession.dismissWaitingHost` — a host still listening on a launch's socket is made to quit
/// (connect + hang up, so it reads no request) before a new start removes the file under it.
struct AltLoaderDismissTests {
    /// Short root under `/tmp`: the socket path has to fit `sun_path` (see `AltLoaderSessionTests`).
    private func tempDir() throws -> URL {
        let url = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("ad-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A listening `AF_UNIX` socket at `url`, like the host's `bind` + `listen`; returns its fd.
    private func listen(at url: URL) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = Array(url.path.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: path) }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, Darwin.listen(fd, 5) == 0 else { close(fd); return -1 }
        return fd
    }

    @Test func waitingHostIsDismissed() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sock = dir.appendingPathComponent("h.sock")
        let srv = listen(at: sock)
        #expect(srv >= 0)
        defer { close(srv) }

        let dismissed = AltLoaderSession.dismissWaitingHost(at: sock)
        #expect(dismissed)

        // What the host sees: a connection that carries no request type — its read hits end of file.
        let c = accept(srv, nil, nil)
        #expect(c >= 0)
        defer { close(c) }
        var type: UInt32 = 0
        let n = read(c, &type, MemoryLayout<UInt32>.size)
        #expect(n == 0)
    }

    @Test func staleOrMissingSocketIsLeftAlone() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sock = dir.appendingPathComponent("h.sock")
        #expect(!AltLoaderSession.dismissWaitingHost(at: sock))   // no file

        // A file left by a host that is gone: nobody listens on it.
        let srv = listen(at: sock)
        close(srv)
        #expect(FileManager.default.fileExists(atPath: sock.path))
        #expect(!AltLoaderSession.dismissWaitingHost(at: sock))
    }
}
