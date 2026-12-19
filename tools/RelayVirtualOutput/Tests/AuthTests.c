#include "RelayVirtualOutputBridge.h"
#include <stdio.h>
#include <stdlib.h>
#include <signal.h>
#include <poll.h>
#include <unistd.h>
#include <sys/wait.h>

static int check(const char *path, bool expected) {
    int ready[2];
    if (pipe(ready) != 0) return 1;
    pid_t child = fork();
    if (child == -1) { close(ready[0]); close(ready[1]); return 1; }
    if (child == 0) {
        close(ready[0]);
        if (dup2(ready[1], STDOUT_FILENO) == -1) _exit(126);
        close(ready[1]);
        execl(path, path, (char *)NULL);
        _exit(127);
    }
    close(ready[1]);
    struct pollfd fd = { .fd = ready[0], .events = POLLIN };
    char marker = 0;
    bool running = poll(&fd, 1, 3000) > 0 && read(ready[0], &marker, 1) == 1;
    close(ready[0]);
    bool allowed = running && RelayVirtualOutputAuthorizeClient(child);
    kill(child, SIGTERM);
    (void)waitpid(child, NULL, 0);
    if (!running || allowed != expected) {
        fprintf(stderr, "Client auth test failed: expected %s for %s\n", expected ? "allow" : "deny", path);
        return 1;
    }
    return 0;
}
int main(int argc, char **argv) {
    if (argc != 3) return 2;
    if (RelayVirtualOutputAuthorizeClient(0) || RelayVirtualOutputAuthorizeClient(-1)) return 1;
    if (check(argv[1], true) || check(argv[2], false)) return 1;
    puts("Client authentication: signed exact build allowed; same-identifier different code denied; invalid PIDs denied.");
    return 0;
}
