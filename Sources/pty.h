#ifndef NEX_PTY_H
#define NEX_PTY_H

#include <sys/types.h>

// Spawn `shell` as a login shell attached to a new PTY sized cols x rows,
// starting in `cwd` (NULL/empty = home). If `zdotdir` is non-empty it is
// exported as ZDOTDIR for the child (zsh shell-integration hooks).
// Returns the master fd, or -1 on failure. Child pid goes to *pid_out.
int nex_spawn_pty(const char *shell, int cols, int rows,
                  const char *cwd, const char *zdotdir, pid_t *pid_out);

// Tell the PTY (and the foreground program) the window changed size.
void nex_set_winsize(int fd, int cols, int rows);

#endif
