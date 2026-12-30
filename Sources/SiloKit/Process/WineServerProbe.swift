import Foundation

/// PID-free liveness for a Wine bottle: whether a `wineserver` is currently serving a given prefix.
///
/// Wine keeps one `wineserver` per prefix and exposes it as a Unix-domain socket in a per-user temp dir,
/// under a directory named from the prefix's `(st_dev, st_ino)` — the exact identity `wineserver` itself
/// uses to locate its socket. So "is this bottle live?" == "does that socket exist?", answerable with a
/// `stat` and NO tracked PID. This is how Silo guards a bottle move / self-update after dropping the PID
/// ledger: a launched game or Steam client — even one orphaned by a hard crash — leaves its wineserver
/// socket behind, so the gate still refuses to move a prefix out from under a live server (which corrupts it).
/// It's also how Silo can now QUIT while leaving Steam running — it no longer needs to own the PID to reason
/// about the bottle.
///
/// Fail-open: any failure to resolve the path reports NOT live, so a probe glitch can never wedge the user
/// out of moving bottles or updating. The temp root Wine uses is build-dependent (upstream `/tmp`, some
/// builds honor `$TMPDIR`/`$XDG_RUNTIME_DIR`), so every plausible root is probed — verify on-device which one
/// this runtime actually uses (see STATUS).
public enum WineServerProbe {
    /// Whether a `wineserver` is live for `prefix` right now.
    public static func isLive(prefix: URL, fileManager: FileManager = .default) -> Bool {
        guard let dirName = serverDirName(for: prefix) else { return false }
        let uid = getuid()
        for root in candidateRoots() {
            let dir = root
                .appendingPathComponent(".wine-\(uid)", isDirectory: true)
                .appendingPathComponent(dirName, isDirectory: true)
            // The FILES are not the answer: they outlive the process — nothing unlinks them — so after a
            // `kill -9`, a crash or an incomplete shutdown the bottle read live forever and every launch
            // was refused with no explanation. Observed in /tmp: one directory with lock + socket and a
            // live wineserver holding the lock, and another with only a leftover lock and nobody home.
            //
            // Both are required: a server that lost its socket isn't reachable anyway.
            guard fileManager.fileExists(atPath: dir.appendingPathComponent("socket").path) else {
                continue
            }
            if isLockHeld(at: dir.appendingPathComponent("lock").path) { return true }
        }
        return false
    }

    /// Whether a `wineserver` currently holds the write lock on its `lock` file.
    ///
    /// `F_GETLK` ASKS who holds the lock without taking it — no write, no connection, nothing the running
    /// server can notice. `F_UNLCK` in the reply means nobody holds it, which is the definitive proof that
    /// the files left in the directory are leftovers.
    ///
    /// Only a definite answer downgrades to "not live": if the file can't be opened or `fcntl` fails, the
    /// answer stays "live". The two mistakes don't cost the same — refusing a launch is an annoyance,
    /// moving a prefix out from under a live server corrupts it.
    static func isLockHeld(at path: String) -> Bool {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return true }        // can't ask → assume live
        defer { close(fd) }

        var probe = flock()
        probe.l_type = Int16(F_WRLCK)             // "could I write-lock it?" — conflicts with the holder
        probe.l_whence = Int16(SEEK_SET)
        probe.l_start = 0
        probe.l_len = 0                           // whole file
        guard fcntl(fd, F_GETLK, &probe) != -1 else { return true }
        return probe.l_type != Int16(F_UNLCK)     // F_UNLCK ⇒ nobody holds it ⇒ leftover
    }

    /// Whether ANY Silo bottle (the shared Steam bottle or any manual bottle) has a live wineserver — the
    /// relocation/update gate, since a move relocates them all together.
    public static func isAnyBottleLive(paths: AppPaths, fileManager: FileManager = .default) -> Bool {
        if isLive(prefix: paths.steamBottle, fileManager: fileManager) { return true }
        let manual = (try? fileManager.contentsOfDirectory(
            at: paths.manualBottlesDir, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return manual.contains { isLive(prefix: $0, fileManager: fileManager) }
    }

    /// `server-<dev>-<ino>` (lowercase hex, matching Wine's own `%llx-%llx` naming) for the prefix dir, or
    /// nil if it can't be `stat`'d (a not-yet-created bottle → never live).
    static func serverDirName(for prefix: URL) -> String? {
        var info = stat()
        guard stat(prefix.path, &info) == 0 else { return nil }
        // Wine formats `(unsigned long long)st_dev` / `st_ino`; match that bit-for-bit.
        let dev = UInt64(bitPattern: Int64(info.st_dev))
        return "server-\(String(dev, radix: 16))-\(String(info.st_ino, radix: 16))"
    }

    /// The temp roots to probe for the wineserver socket, most-specific first, de-duplicated.
    /// Remove the `server-*` directories left by Silo's own bottles, and report how many went.
    ///
    /// A server that dies badly leaves its directory behind with the socket and lock still in it. Since
    /// `isLive` reads the lock rather than the files, those leftovers no longer block a launch — but they
    /// pile up, and anyone reading /tmp to work out what's running has to tell them from the real thing.
    ///
    /// Two conditions, and the first is ownership. The directory name derives from a prefix's device and
    /// inode, so which bottle a leftover belongs to is a calculation, not a guess: anything that doesn't
    /// match one of `prefixes` is not ours and is never considered. That matters — measured on-device,
    /// /tmp held seven `server-*` directories of which SIX were CrossOver bottles, and an earlier version
    /// of this swept them all.
    ///
    /// The second is the one that answers "not live": if nobody holds the lock, there is nothing alive in
    /// there to protect.
    ///
    /// - Note: the leftover of a bottle that has since been DELETED stays, because without the prefix its
    ///   name can't be computed. That's the right trade — better one stale directory than reaching into
    ///   someone else's.
    ///
    /// Call at startup, never at exit: Silo deliberately lets a game outlive it, and sweeping on the way
    /// out would pull the socket from under one still playing.
    ///
    /// Best-effort throughout — an unreadable root or a directory that vanishes mid-sweep skips that entry
    /// and no more. Cleaning up is not a precondition for launching.
    /// - Parameter gracePeriod: how recently a directory may have been touched and still be spared. There
    ///   is a window between a server creating its directory and taking the lock, and during it the lock
    ///   reads as free — sweeping then would delete the directory out from under a bottle that is starting
    ///   up. A leftover comes from an earlier session by definition, so waiting a minute costs it nothing
    ///   and closes that window.
    /// - Parameter sparing: `server-*` names to keep although no server holds them — directories whose files
    ///   processes still have open (orphans of a server that died, see `AppEnvironment.stopBottleProcesses`).
    @discardableResult
    public static func sweepLeftovers(prefixes: [URL],
                                      sparing: Set<String> = [],
                                      fileManager: FileManager = .default,
                                      gracePeriod: TimeInterval = 60,
                                      now: Date = Date()) -> Int {
        let ours = Set(prefixes.compactMap { serverDirName(for: $0) })
        guard !ours.isEmpty else { return 0 }
        let uid = getuid()
        var removed = 0
        for root in candidateRoots() {
            let wineDir = root.appendingPathComponent(".wine-\(uid)", isDirectory: true)
            let entries = (try? fileManager.contentsOfDirectory(
                at: wineDir, includingPropertiesForKeys: nil)) ?? []
            for dir in entries where ours.contains(dir.lastPathComponent) && !sparing.contains(dir.lastPathComponent) {
                let lock = dir.appendingPathComponent("lock").path
                // No lock file at all is a leftover too — a live server always has one.
                if fileManager.fileExists(atPath: lock), isLockHeld(at: lock) { continue }
                // Too young to be from a previous session: it may be mid-startup, lock not taken yet.
                if let touched = try? fileManager.attributesOfItem(atPath: dir.path)[.modificationDate]
                    as? Date, now.timeIntervalSince(touched) < gracePeriod { continue }
                if (try? fileManager.removeItem(at: dir)) != nil { removed += 1 }
            }
        }
        return removed
    }

    /// The live `server-<dev>-<ino>` directory for `prefix`, or nil if none of the candidate roots has
    /// one with a socket in it. `LaunchLeftovers` uses it as the *identity of the bottle*: every process
    /// attached to a prefix holds files in this directory, which is the only reliable way to attribute a
    /// Windows process to a prefix (its command line names no prefix).
    public static func serverDirectory(for prefix: URL, fileManager: FileManager = .default) -> URL? {
        guard let dirName = serverDirName(for: prefix) else { return nil }
        let uid = getuid()
        for root in candidateRoots() {
            let dir = root
                .appendingPathComponent(".wine-\(uid)", isDirectory: true)
                .appendingPathComponent(dirName, isDirectory: true)
            if fileManager.fileExists(atPath: dir.appendingPathComponent("socket").path) { return dir }
        }
        return nil
    }

    private static func candidateRoots() -> [URL] {
        let env = ProcessInfo.processInfo.environment
        var raw: [String] = []
        if let x = env["XDG_RUNTIME_DIR"], !x.isEmpty { raw.append(x) }
        if let t = env["TMPDIR"], !t.isEmpty { raw.append(t) }
        raw.append("/tmp")
        var seen = Set<String>()
        return raw.compactMap { path in
            let norm = (path as NSString).standardizingPath
            guard seen.insert(norm).inserted else { return nil }
            return URL(fileURLWithPath: norm, isDirectory: true)
        }
    }
}
