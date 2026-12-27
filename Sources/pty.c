#include "pty.h"

#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <termios.h>
#include <unistd.h>

void nex_set_winsize(int fd, int cols, int rows) {
    struct winsize ws;
    memset(&ws, 0, sizeof(ws));
    ws.ws_col = (unsigned short)(cols > 0 ? cols : 80);
    ws.ws_row = (unsigned short)(rows > 0 ? rows : 24);
    ioctl(fd, TIOCSWINSZ, &ws);
}

int nex_spawn_pty(const char *shell, int cols, int rows,
                  const char *cwd, const char *zdotdir, pid_t *pid_out) {
    int master = posix_openpt(O_RDWR | O_NOCTTY);
    if (master < 0) return -1;
    if (grantpt(master) != 0 || unlockpt(master) != 0) {
        close(master);
        return -1;
    }
    char slave_name[256];
    if (ptsname_r(master, slave_name, sizeof(slave_name)) != 0) {
        close(master);
        return -1;
    }
    // Open the slave in the parent, before fork. If the slave is
    // only opened by the child, input written to the master right
    // after spawn races the child's open(): on macOS that write
    // fails with EIO and the first command (a script to run, an
    // agent session to resume) is silently lost. With the slave
    // already open, early input queues in the line discipline
    // until the shell reads it. The parent closes its slave fd
    // after fork so EOF still arrives when the child exits.
    int slave = open(slave_name, O_RDWR | O_NOCTTY);
    if (slave < 0) {
        close(master);
        return -1;
    }

    // Set the initial size on the slave, after opening it and
    // before fork, so the child sees cols x rows from its first
    // moment. Setting it on the master before the slave is first
    // opened does not survive on macOS: the first slave open
    // initializes the tty and the size resets to 0x0, so the
    // shell starts believing the window has no size until the
    // first resize.
    nex_set_winsize(slave, cols, rows);

    pid_t pid = fork();
    if (pid < 0) {
        close(slave);
        close(master);
        return -1;
    }
    if (pid == 0) {
        // Child: new session, slave becomes controlling terminal.
        setsid();
        ioctl(slave, TIOCSCTTY, 0);
        dup2(slave, STDIN_FILENO);
        dup2(slave, STDOUT_FILENO);
        dup2(slave, STDERR_FILENO);
        if (slave > STDERR_FILENO) close(slave);
        close(master);
        signal(SIGPIPE, SIG_DFL);

        // Start in the requested folder; fall back to home, never "/".
        if (cwd && cwd[0] && chdir(cwd) != 0) {
            const char *home = getenv("HOME");
            if (home) chdir(home);
        } else if (!cwd || !cwd[0]) {
            const char *home = getenv("HOME");
            if (home) chdir(home);
        }
        if (zdotdir && zdotdir[0]) setenv("ZDOTDIR", zdotdir, 1);

        setenv("TERM", "xterm-256color", 1);
        setenv("COLORTERM", "truecolor", 1);
        setenv("TERM_PROGRAM", "NexTerm", 1);
        if (getenv("LANG") == NULL) setenv("LANG", "en_US.UTF-8", 1);

        // Login shell: argv[0] is "-zsh" style.
        const char *base = strrchr(shell, '/');
        base = base ? base + 1 : shell;
        char argv0[128];
        snprintf(argv0, sizeof(argv0), "-%s", base);
        execl(shell, argv0, (char *)NULL);
        _exit(127);
    }
    close(slave);
    if (pid_out) *pid_out = pid;
    return master;
}
