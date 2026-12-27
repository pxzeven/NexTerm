import Foundation

// Standalone test harness for Sources/ScriptInterpreter.swift.
// Run on macOS via ./Tests/run-tests.sh (compiles
// ScriptInterpreter.swift with this file; Foundation only).
//
// Fixture table: extension x {executable, non-executable} x
// {no shebang, direct shebang, env shebang, foreign shebang}.
// Each row asserts the exact command string typed into the pane,
// so quoting and the cd prefix are covered too. Scripts are
// synthetic files in a temporary directory; nothing is executed.
// The login shell is injected, so results do not depend on the
// test machine's $SHELL. Only /bin/sh, /bin/bash and /bin/zsh
// are asserted as resolved interpreters (all ship with macOS).

@main
struct ScriptInterpreterTests {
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

    struct Case {
        let name: String
        let file: String          // file name inside the temp dir
        let contents: String
        let isExecutable: Bool
        let loginShell: String?
        /// Expected interpreter, or nil for direct execution.
        let interpreter: String?
    }

    static func main() {
        let fm = FileManager.default
        let dir = NSTemporaryDirectory()
            + "nexterm-script-interpreter-tests-\(UUID().uuidString)"
        try! fm.createDirectory(atPath: dir,
                                withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: dir) }

        let plain = "echo hello\n"
        let cases: [Case] = [
            // Extension map, non-executable, no shebang.
            Case(name: "non-exec .bash, no shebang -> /bin/bash",
                 file: "a.bash", contents: plain,
                 isExecutable: false, loginShell: "/bin/zsh",
                 interpreter: "/bin/bash"),
            Case(name: "non-exec .sh, no shebang -> /bin/sh",
                 file: "a.sh", contents: plain,
                 isExecutable: false, loginShell: "/bin/zsh",
                 interpreter: "/bin/sh"),
            Case(name: "non-exec .zsh, no shebang -> /bin/zsh",
                 file: "a.zsh", contents: plain,
                 isExecutable: false, loginShell: "/bin/bash",
                 interpreter: "/bin/zsh"),
            Case(name: "non-exec .command, no shebang -> login shell",
                 file: "a.command", contents: plain,
                 isExecutable: false, loginShell: "/bin/bash",
                 interpreter: "/bin/bash"),
            Case(name: "non-exec .command, no login shell -> /bin/zsh",
                 file: "b.command", contents: plain,
                 isExecutable: false, loginShell: nil,
                 interpreter: "/bin/zsh"),
            Case(name: "non-exec .command, bogus login shell -> /bin/zsh",
                 file: "c.command", contents: plain,
                 isExecutable: false, loginShell: "/no/such/shell",
                 interpreter: "/bin/zsh"),
            Case(name: "non-exec unknown extension -> /bin/zsh fallback",
                 file: "a.txt", contents: plain,
                 isExecutable: false, loginShell: "/bin/bash",
                 interpreter: "/bin/zsh"),
            Case(name: "non-exec uppercase .BASH -> /bin/bash",
                 file: "UPPER.BASH", contents: plain,
                 isExecutable: false, loginShell: "/bin/zsh",
                 interpreter: "/bin/bash"),
            Case(name: "non-exec empty .bash -> /bin/bash",
                 file: "empty.bash", contents: "",
                 isExecutable: false, loginShell: "/bin/zsh",
                 interpreter: "/bin/bash"),

            // Executable scripts run directly; shebang decides.
            Case(name: "exec .bash, no shebang -> direct",
                 file: "x.bash", contents: plain,
                 isExecutable: true, loginShell: "/bin/zsh",
                 interpreter: nil),
            Case(name: "exec .sh with bash shebang -> direct",
                 file: "x.sh", contents: "#!/bin/bash\n" + plain,
                 isExecutable: true, loginShell: "/bin/zsh",
                 interpreter: nil),
            Case(name: "exec .command with foreign shebang -> direct",
                 file: "x.command",
                 contents: "#!/usr/bin/python3\nprint(1)\n",
                 isExecutable: true, loginShell: "/bin/zsh",
                 interpreter: nil),

            // Allowlisted shebang wins over the extension map.
            Case(name: "non-exec .sh, #!/bin/bash -> /bin/bash",
                 file: "s1.sh", contents: "#!/bin/bash\n" + plain,
                 isExecutable: false, loginShell: "/bin/zsh",
                 interpreter: "/bin/bash"),
            Case(name: "non-exec .bash, #!/bin/sh -> /bin/sh",
                 file: "s2.bash", contents: "#!/bin/sh\n" + plain,
                 isExecutable: false, loginShell: "/bin/zsh",
                 interpreter: "/bin/sh"),
            Case(name: "non-exec .command, #!/bin/zsh beats login shell",
                 file: "s3.command", contents: "#!/bin/zsh\n" + plain,
                 isExecutable: false, loginShell: "/bin/bash",
                 interpreter: "/bin/zsh"),
            Case(name: "non-exec .sh, shebang args ignored (#!/bin/bash -e)",
                 file: "s4.sh", contents: "#!/bin/bash -e\n" + plain,
                 isExecutable: false, loginShell: "/bin/zsh",
                 interpreter: "/bin/bash"),
            Case(name: "non-exec .sh, CRLF bash shebang -> /bin/bash",
                 file: "s5.sh", contents: "#!/bin/bash\r\n" + plain,
                 isExecutable: false, loginShell: "/bin/zsh",
                 interpreter: "/bin/bash"),
            Case(name: "non-exec .sh, space after #! -> /bin/bash",
                 file: "s6.sh", contents: "#! /bin/bash\n" + plain,
                 isExecutable: false, loginShell: "/bin/zsh",
                 interpreter: "/bin/bash"),

            // env-style shebangs resolve to /bin/<shell>.
            Case(name: "non-exec .sh, #!/usr/bin/env bash -> /bin/bash",
                 file: "e1.sh",
                 contents: "#!/usr/bin/env bash\n" + plain,
                 isExecutable: false, loginShell: "/bin/zsh",
                 interpreter: "/bin/bash"),
            Case(name: "non-exec .bash, env -S zsh -> /bin/zsh",
                 file: "e2.bash",
                 contents: "#!/usr/bin/env -S zsh\n" + plain,
                 isExecutable: false, loginShell: "/bin/bash",
                 interpreter: "/bin/zsh"),
            Case(name: "non-exec .zsh, env VAR=1 sh -> /bin/sh",
                 file: "e3.zsh",
                 contents: "#!/usr/bin/env FOO=1 sh\n" + plain,
                 isExecutable: false, loginShell: "/bin/bash",
                 interpreter: "/bin/sh"),

            // Foreign shebangs are ignored; extension map decides,
            // so a script cannot smuggle an arbitrary interpreter.
            Case(name: "non-exec .bash, python3 shebang -> /bin/bash",
                 file: "f1.bash",
                 contents: "#!/usr/bin/python3\nprint(1)\n",
                 isExecutable: false, loginShell: "/bin/zsh",
                 interpreter: "/bin/bash"),
            Case(name: "non-exec .sh, env python3 -> /bin/sh",
                 file: "f2.sh",
                 contents: "#!/usr/bin/env python3\nprint(1)\n",
                 isExecutable: false, loginShell: "/bin/zsh",
                 interpreter: "/bin/sh"),
            Case(name: "non-exec .command, env node -> login shell",
                 file: "f3.command",
                 contents: "#!/usr/bin/env node\nconsole.log(1)\n",
                 isExecutable: false, loginShell: "/bin/bash",
                 interpreter: "/bin/bash"),
            Case(name: "non-exec .sh, relative shebang #!bash -> /bin/sh",
                 file: "f4.sh", contents: "#!bash\n" + plain,
                 isExecutable: false, loginShell: "/bin/zsh",
                 interpreter: "/bin/sh"),
            Case(name: "non-exec .sh, missing allowlisted path -> /bin/sh",
                 file: "f5.sh",
                 contents: "#!/no/such/dir/bash\n" + plain,
                 isExecutable: false, loginShell: "/bin/zsh",
                 interpreter: "/bin/sh"),
            Case(name: "non-exec .bash, bare #! -> /bin/bash",
                 file: "f6.bash", contents: "#!\n" + plain,
                 isExecutable: false, loginShell: "/bin/zsh",
                 interpreter: "/bin/bash"),
            Case(name: "non-exec .bash, bare env shebang -> /bin/bash",
                 file: "f7.bash",
                 contents: "#!/usr/bin/env\n" + plain,
                 isExecutable: false, loginShell: "/bin/zsh",
                 interpreter: "/bin/bash"),
        ]

        for c in cases {
            let path = dir + "/" + c.file
            try! c.contents.write(toFile: path, atomically: true,
                                  encoding: .utf8)
            let got = ScriptInterpreter.command(
                for: path, isExecutable: c.isExecutable,
                loginShell: c.loginShell)
            let expected: String
            if let interpreter = c.interpreter {
                expected = "cd '\(dir)' && '\(interpreter)' '\(path)'"
            } else {
                expected = "cd '\(dir)' && '\(path)'"
            }
            check(c.name, got == expected)
            if got != expected {
                print("      expected: \(expected)")
                print("      got:      \(got)")
            }
        }

        // Quoting: spaces and a single quote in the file name
        // stay inside the quoted path.
        let tricky = dir + "/my script's.bash"
        try! plain.write(toFile: tricky, atomically: true,
                         encoding: .utf8)
        let trickyCmd = ScriptInterpreter.command(
            for: tricky, isExecutable: false, loginShell: "/bin/zsh")
        check("space+quote in file name is shell-escaped",
              trickyCmd == "cd '\(dir)' && '/bin/bash' "
                  + "'\(dir)/my script'\\''s.bash'")
        check("shellQuoted escapes embedded quote",
              shellQuoted("/tmp/o'clock") == "'/tmp/o'\\''clock'")
        check("shellQuoted leaves plain path wrapped",
              shellQuoted("/tmp/a b") == "'/tmp/a b'")
        check("dragged folder inserts quoted path and trailing space",
              draggedPathInsertion(["/Users/test/My Folder"])
                  == "'/Users/test/My Folder' ")
        check("dragged paths are space-separated and quoted",
              draggedPathInsertion(["/tmp/a b", "/tmp/o'clock"])
                  == "'/tmp/a b' '/tmp/o'\\''clock' ")
        check("dragged path insertion never adds a newline",
              draggedPathInsertion(["/tmp/file"])?.contains("\n") == false)
        check("empty dragged path list inserts nothing",
              draggedPathInsertion([]) == nil)

        // Login-shell resolution from the environment.
        check("loginShell accepts absolute executable $SHELL",
              ScriptInterpreter.loginShell(
                  environment: ["SHELL": "/bin/zsh"]) == "/bin/zsh")
        check("loginShell rejects relative $SHELL",
              ScriptInterpreter.loginShell(
                  environment: ["SHELL": "zsh"]) == nil)
        check("loginShell rejects missing $SHELL",
              ScriptInterpreter.loginShell(environment: [:]) == nil)
        check("loginShell rejects nonexistent $SHELL",
              ScriptInterpreter.loginShell(
                  environment: ["SHELL": "/no/such/shell"]) == nil)

        print("\n\(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
