#ifdef __linux__
#include <sys/epoll.h>
#include <stdint.h>
#include <unistd.h>
#include <errno.h>

int koko_epoll_open(void) { return epoll_create1(EPOLL_CLOEXEC); }
int koko_epoll_set(int ep, int fd, uint64_t token, int read_on, int write_on, int add) {
    struct epoll_event e = {0};
    e.events = EPOLLRDHUP | (read_on ? EPOLLIN : 0) | (write_on ? EPOLLOUT : 0);
    e.data.u64 = token;
    return epoll_ctl(ep, add ? EPOLL_CTL_ADD : EPOLL_CTL_MOD, fd, &e);
}
int koko_epoll_remove(int ep, int fd) { return epoll_ctl(ep, EPOLL_CTL_DEL, fd, 0); }
int koko_epoll_wait(int ep, struct epoll_event *events, int cap, int timeout) {
    int n;
    do { n = epoll_wait(ep, events, cap, timeout); } while (n < 0 && errno == EINTR);
    return n;
}
#endif
