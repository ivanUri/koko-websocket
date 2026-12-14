#if defined(__APPLE__) || defined(__FreeBSD__)
#include <sys/types.h>
#include <sys/event.h>
#include <sys/time.h>
#include <stdint.h>
#include <unistd.h>
#include <errno.h>

int koko_kqueue_open(void) { return kqueue(); }
int koko_kqueue_set(int q, int fd, uintptr_t token, int read_on, int write_on) {
    struct kevent changes[2];
    EV_SET(&changes[0], fd, EVFILT_READ, EV_ADD | (read_on ? EV_ENABLE : EV_DISABLE), 0, 0, (void *)token);
    EV_SET(&changes[1], fd, EVFILT_WRITE, EV_ADD | (write_on ? EV_ENABLE : EV_DISABLE), 0, 0, (void *)token);
    return kevent(q, changes, 2, 0, 0, 0);
}
int koko_kqueue_remove(int q, int fd) {
    struct kevent changes[2];
    EV_SET(&changes[0], fd, EVFILT_READ, EV_DELETE, 0, 0, 0);
    EV_SET(&changes[1], fd, EVFILT_WRITE, EV_DELETE, 0, 0, 0);
    return kevent(q, changes, 2, 0, 0, 0);
}
int koko_kqueue_wait(int q, struct kevent *events, int cap, int timeout_ms) {
    struct timespec ts = { timeout_ms / 1000, (timeout_ms % 1000) * 1000000L };
    int n;
    do { n = kevent(q, 0, 0, events, cap, timeout_ms < 0 ? NULL : &ts); } while (n < 0 && errno == EINTR);
    return n;
}
#endif
