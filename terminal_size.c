// 修复macos的崩溃报错, 很可能是zig 0.17.1的标准库声明在macos上有问题
#include <errno.h>
#include <sys/ioctl.h>

int ebony_get_screen_size(int fd, struct winsize *size) {
    int rc;
    do {
        rc = ioctl(fd, TIOCGWINSZ, size);
    } while (rc == -1 && errno == EINTR);
    return rc == -1 ? errno : 0;
}
