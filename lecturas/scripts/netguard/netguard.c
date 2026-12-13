// netguard (docs/SPEC.md D51): loaded with DYLD_INSERT_LIBRARIES into the CLI (and debug app builds), it aborts the
// process on any attempt to open a network connection and writes $NETGUARD_MARKER from its constructor so a guarded
// run can prove the guard was loaded. Unix-domain sockets are allowed (local IPC).
#include <dlfcn.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

__attribute__((constructor)) static void netguard_loaded(void) {
    const char *marker = getenv("NETGUARD_MARKER");
    if (marker && *marker) {
        int fd = open(marker, O_WRONLY | O_CREAT | O_APPEND, 0644);
        if (fd >= 0) { char line[64]; int n = snprintf(line, sizeof line, "%d\n", getpid()); write(fd, line, n); close(fd); }
    }
}

static int guarded(const struct sockaddr *addr) {
    return addr && (addr->sa_family == AF_INET || addr->sa_family == AF_INET6);
}

static void refuse(const char *what) {
    fprintf(stderr, "netguard: conexión de red bloqueada (%s)\n", what);
    abort();
}

int netguard_connect(int fd, const struct sockaddr *addr, socklen_t len) {
    if (guarded(addr)) refuse("connect");
    return connect(fd, addr, len);
}

ssize_t netguard_sendto(int fd, const void *buf, size_t n, int flags, const struct sockaddr *addr, socklen_t len) {
    if (guarded(addr)) refuse("sendto");
    return sendto(fd, buf, n, flags, addr, len);
}

#define INTERPOSE(replacement, original) \
    __attribute__((used)) static struct { const void *r; const void *o; } interpose_##original \
    __attribute__((section("__DATA,__interpose"))) = { (const void *)(unsigned long)&replacement, (const void *)(unsigned long)&original };
INTERPOSE(netguard_connect, connect)
INTERPOSE(netguard_sendto, sendto)
