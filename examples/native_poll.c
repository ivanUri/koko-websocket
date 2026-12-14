/* Level-triggered POSIX adapter. Socket ownership remains with caller. */
#include <poll.h>
#include <sys/socket.h>
#include <sys/uio.h>
#include <fcntl.h>
#include <errno.h>
#include <stdint.h>
#include <stddef.h>
#include <limits.h>
#include <unistd.h>

int koko_nonblock(int fd) {
    int flags = fcntl(fd, F_GETFL);
    if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0) return -1;
#ifdef SO_NOSIGPIPE
    int yes = 1;
    if (setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof yes) < 0) return -1;
#endif
    return 0;
}

/* -2 means would block, -1 means fatal error. */
ptrdiff_t koko_read(int fd, void *buf, size_t len) {
    ssize_t n;
    do { n = recv(fd, buf, len, 0); } while (n < 0 && errno == EINTR);
    if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return -2;
    return n;
}

ptrdiff_t koko_writev(int fd, const void *a, size_t an, const void *b, size_t bn) {
    struct iovec v[2] = {{(void *)a, an}, {(void *)b, bn}};
    struct msghdr msg = {0};
    msg.msg_iov = v;
    msg.msg_iovlen = 2;
    ssize_t n;
    int flags = 0;
#ifdef MSG_NOSIGNAL
    flags = MSG_NOSIGNAL;
#endif
    do { n = sendmsg(fd, &msg, flags); } while (n < 0 && errno == EINTR);
    if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return -2;
    return n;
}

/* Caller supplies pollfd storage. No allocation or hidden socket ownership. */
int koko_wait(struct pollfd *fds, size_t count, int timeout_ms) {
    int n;
    do { n = poll(fds, count, timeout_ms); } while (n < 0 && errno == EINTR);
    return n;
}
