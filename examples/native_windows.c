#ifdef _WIN32
#include <winsock2.h>
#include <stdint.h>
#include <stddef.h>
#include <limits.h>

int koko_win_startup(void) {
    WSADATA data;
    return WSAStartup(MAKEWORD(2, 2), &data);
}
int koko_win_cleanup(void) { return WSACleanup(); }

int koko_win_nonblock(SOCKET s) {
    u_long enabled = 1;
    return ioctlsocket(s, FIONBIO, &enabled);
}
ptrdiff_t koko_win_read(SOCKET s, void *buf, size_t len) {
    int n = recv(s, (char *)buf, len > INT_MAX ? INT_MAX : (int)len, 0);
    if (n == SOCKET_ERROR && WSAGetLastError() == WSAEWOULDBLOCK) return -2;
    return n;
}
ptrdiff_t koko_win_writev(SOCKET s, const void *a, size_t an, const void *b, size_t bn) {
    WSABUF v[2];
    DWORD sent = 0;
    v[0].buf = (char *)a;
    v[0].len = an > INT_MAX ? INT_MAX : (ULONG)an;
    v[1].buf = (char *)b;
    v[1].len = bn > INT_MAX ? INT_MAX : (ULONG)bn;
    if (WSASend(s, v, 2, &sent, 0, NULL, NULL) == 0) return (ptrdiff_t)sent;
    return WSAGetLastError() == WSAEWOULDBLOCK ? -2 : -1;
}
int koko_win_wait(WSAPOLLFD *fds, ULONG count, int timeout_ms) {
    return WSAPoll(fds, count, timeout_ms);
}
#endif
