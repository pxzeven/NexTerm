import Foundation
import Darwin

// Standalone test harness for Sources/pty.c, driven through the
// real spawn path (nex_spawn_pty / nex_set_winsize via the
// bridging header). Run on macOS via ./Tests/run-tests.sh.
//
// No interactive-shell dependence beyond /bin/sh itself: commands
// are written to the PTY and output is polled with deadlines
// (never fixed sleeps). Markers are built by shell arithmetic so
// the PTY's echo of the typed command cannot satisfy a check.

@main
struct PTYTests {
    static var passed = 0
    static var failed = 0

    static func check(_ name: String, _ condition: Bool) {
        if condition {
            passed += 1
            print("PASS  \(name)")
        } else {
            failed += 1
            print("FAIL  \(name)")
        }
    }

    /// A spawned PTY child. The test owns the master fd and closes
    /// it exactly once, mirroring TerminalView's read thread.
    final class Child {
        let fd: Int32
        let pid: pid_t
        private var closed = false
        private(set) var output = ""

        init?(shell: String, cols: Int32 = 80, rows: Int32 = 24,
              cwd: String = "/tmp") {
            var childPid: pid_t = 0
            let master = nex_spawn_pty(shell, cols, rows, cwd, "",
                                       &childPid)
            guard master >= 0, childPid > 0 else { return nil }
            fd = master
            pid = childPid
            // Non-blocking reads; waitFor polls with a deadline.
            let flags = fcntl(fd, F_GETFL)
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        /// Write all bytes; false if the write was refused. The
        /// first send happens immediately after spawn on purpose:
        /// it must queue, not race the child's slave open (EIO).
        @discardableResult
        func send(_ text: String) -> Bool {
            let bytes = Array(text.utf8)
            return bytes.withUnsafeBufferPointer { ptr in
                var sent = 0
                while sent < bytes.count {
                    let n = write(fd, ptr.baseAddress! + sent,
                                  bytes.count - sent)
                    if n < 0 && errno == EINTR { continue }
                    if n <= 0 { return false }
                    sent += n
                }
                return true
            }
        }

        /// Read whatever is available right now. Returns false on
        /// EOF (child closed the slave side).
        @discardableResult
        func drain() -> Bool {
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = read(fd, &buffer, buffer.count)
                if n > 0 {
                    output += String(bytes: Array(buffer[0..<n]),
                                     encoding: .utf8) ?? ""
                } else if n == 0 {
                    return false // EOF
                } else {
                    // EAGAIN: nothing more right now. EIO: the
                    // slave side is gone (child exited).
                    return errno == EAGAIN || errno == EWOULDBLOCK
                }
            }
        }

        /// Poll until `marker` appears in output or deadline hits.
        func waitFor(_ marker: String, timeout: TimeInterval = 10) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if output.contains(marker) { return true }
                var pfd = pollfd(fd: fd, events: Int16(POLLIN),
                                 revents: 0)
                _ = poll(&pfd, 1, 100)
                if !drain() { break }
            }
            return output.contains(marker)
        }

        /// Poll until EOF (read returns 0/EIO) or deadline hits.
        func waitForEOF(timeout: TimeInterval = 10) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                var pfd = pollfd(fd: fd, events: Int16(POLLIN),
                                 revents: 0)
                _ = poll(&pfd, 1, 100)
                if !drain() { return true }
            }
            return false
        }

        /// Reap with a deadline; returns the wait status, or nil
        /// if the child is still running (no zombie left either
        /// way once this succeeds).
        func reap(timeout: TimeInterval = 10) -> Int32? {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                var status: Int32 = 0
                let result = waitpid(pid, &status, WNOHANG)
                if result == pid { return status }
                if result < 0 && errno == ECHILD { return -1 }
                usleep(20_000)
            }
            return nil
        }

        func closeOnce() {
            if !closed {
                closed = true
                close(fd)
            }
        }

        deinit { closeOnce() }
    }

    static func exitCode(_ status: Int32) -> Int32 {
        (status >> 8) & 0xFF
    }

    static func termSignal(_ status: Int32) -> Int32 {
        status & 0x7F
    }

    static func main() {
        echoAndCwd()
        resize()
        eofAndReap()
        sighupShutdown()
        spawnFailure()
        print("\n\(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }

    static func echoAndCwd() {
        guard let child = Child(shell: "/bin/sh") else {
            check("spawn /bin/sh", false)
            return
        }
        check("spawn /bin/sh returns fd and pid", true)
        // Marker built by arithmetic: the echoed input line
        // contains the expression, only real output has PTY42OK.
        check("first write right after spawn is accepted",
              child.send("echo PTY$((40+2))OK\n"))
        check("shell output arrives over PTY",
              child.waitFor("PTY42OK"))
        child.send("pwd\n")
        check("child starts in requested cwd",
              child.waitFor("tmp"))
        child.send("exit\n")
        _ = child.waitForEOF()
        _ = child.reap()
        child.closeOnce()
    }

    static func resize() {
        guard let child = Child(shell: "/bin/sh", cols: 80, rows: 24)
        else {
            check("spawn for resize", false)
            return
        }
        child.send("stty size\n")
        check("initial winsize 24x80", child.waitFor("24 80"))
        nex_set_winsize(child.fd, 100, 40)
        child.send("stty size\n")
        check("TIOCSWINSZ resize propagates (40x100)",
              child.waitFor("40 100"))
        child.send("exit\n")
        _ = child.waitForEOF()
        _ = child.reap()
        child.closeOnce()
    }

    static func eofAndReap() {
        guard let child = Child(shell: "/bin/sh") else {
            check("spawn for EOF", false)
            return
        }
        child.send("echo BYE$((1+1))\nexit 7\n")
        check("output before exit arrives", child.waitFor("BYE2"))
        check("EOF after child exits", child.waitForEOF())
        let status = child.reap()
        check("child reaped with its exit code",
              status != nil && termSignal(status!) == 0
              && exitCode(status!) == 7)
        // Already reaped: a second waitpid finds no child, so no
        // zombie is left behind.
        var again: Int32 = 0
        check("no zombie after reap",
              waitpid(child.pid, &again, WNOHANG) == -1
              && errno == ECHILD)
        // fd ownership: the reader closes exactly once; after
        // that the descriptor is gone (no double-close needed).
        child.closeOnce()
        check("master fd closed exactly once",
              fcntl(child.fd, F_GETFD) == -1 && errno == EBADF)
    }

    static func sighupShutdown() {
        // Mirrors TerminalView.shutdown(): SIGHUP the child, reap
        // in the background, read thread sees EOF and closes.
        guard let child = Child(shell: "/bin/sh") else {
            check("spawn for SIGHUP", false)
            return
        }
        child.send("echo READY$((3+3))\n")
        check("child ready before SIGHUP", child.waitFor("READY6"))
        kill(child.pid, SIGHUP)
        check("EOF after SIGHUP", child.waitForEOF())
        let status = child.reap()
        check("SIGHUP terminates and reaps child",
              status != nil
              && (termSignal(status!) == SIGHUP
                  || termSignal(status!) == 0))
        child.closeOnce()
    }

    static func spawnFailure() {
        // A nonexistent shell: fork succeeds, exec fails, child
        // exits 127 and the master sees EOF. Never a hang.
        guard let child = Child(shell: "/nonexistent/nexterm-shell")
        else {
            check("spawn failure still returns a child to reap", false)
            return
        }
        check("exec failure reaches EOF", child.waitForEOF())
        let status = child.reap()
        check("exec failure exits 127",
              status != nil && exitCode(status!) == 127)
        child.closeOnce()
    }
}
