// Loaded into qemu-io by tools/test-vhdx.py: writes down every change of the file IOLOG_FILE in IOLOG_OUT, so that the test can
// build the file that a power cut leaves behind. IOLOG_FAIL=N: the N-th change fails once, as on a full drive.
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <sys/uio.h>
#include <time.h>
#include <unistd.h>

enum { WRITE = 1, SIZE, HOLE, BARRIER, FAILED };
struct record { uint64_t begin, end, offset, length; uint32_t type, unused; }; // after a WRITE come its bytes

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static int out = -1, fail_at = -1;
static struct stat file;
static atomic_int count;

static uint64_t now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

__attribute__((constructor)) static void start(void) {
    const char *name = getenv("IOLOG_FILE"), *log = getenv("IOLOG_OUT"), *fail = getenv("IOLOG_FAIL");
    if (name && log && !stat(name, &file)) out = open(log, O_CREAT | O_TRUNC | O_WRONLY, 0644);
    if (fail) fail_at = atoi(fail);
}

static void put(uint32_t type, uint64_t begin, uint64_t offset, uint64_t length, const struct iovec *v) {
    struct record r = { begin, now(), offset, length, type, 0 };
    pthread_mutex_lock(&lock);
    write(out, &r, sizeof r);
    for (uint64_t left = type == WRITE ? length : 0; left; v++) {
        size_t n = v->iov_len < left ? v->iov_len : left;
        write(out, v->iov_base, n);
        left -= n;
    }
    pthread_mutex_unlock(&lock);
}

// Is it our file? Then -1 means that this change has to fail.
static int ours(int fd, uint32_t type) {
    struct stat s;
    if (out < 0 || fd == out || fstat(fd, &s) || s.st_dev != file.st_dev || s.st_ino != file.st_ino) return 0;
    if (atomic_fetch_add(&count, 1) != fail_at) return 1;
    put(FAILED, now(), type, 0, NULL);
    errno = ENOSPC;
    return -1;
}

static ssize_t my_pwritev(int fd, const struct iovec *v, int n, off_t offset) {
    int us = ours(fd, WRITE);
    if (us < 0) return -1;
    uint64_t begin = now();
    ssize_t r = pwritev(fd, v, n, offset);
    if (us && r > 0) put(WRITE, begin, offset, r, v);
    return r;
}
static ssize_t my_pwrite(int fd, const void *data, size_t n, off_t offset) {
    struct iovec v = { (void *)data, n };
    return my_pwritev(fd, &v, 1, offset);
}
static int my_ftruncate(int fd, off_t size) {
    int us = ours(fd, SIZE);
    if (us < 0) return -1;
    uint64_t begin = now();
    int r = ftruncate(fd, size);
    if (us && !r) put(SIZE, begin, size, 0, NULL);
    return r;
}
static int my_fsync(int fd) {
    int us = ours(fd, BARRIER);
    if (us < 0) return -1;
    uint64_t begin = now();
    int r = fsync(fd);
    if (us && !r) put(BARRIER, begin, 0, 0, NULL);
    return r;
}
static int my_fcntl(int fd, int command, ...) {
    va_list a;
    va_start(a, command);
    void *p = va_arg(a, void *);
    va_end(a);
    uint32_t type = command == F_PUNCHHOLE ? HOLE : command == F_BARRIERFSYNC || command == F_FULLFSYNC ? BARRIER : 0;
    int us = type ? ours(fd, type) : 0;
    if (us < 0) return -1;
    if (us && type == HOLE) usleep(atomic_load(&count) % 4 * 1000); // so that other requests overtake it
    uint64_t begin = now();
    int r = fcntl(fd, command, p);
    fpunchhole_t *hole = p;
    if (us && r != -1) put(type, begin, type == HOLE ? hole->fp_offset : 0, type == HOLE ? hole->fp_length : 0, NULL);
    return r;
}

#define INTERPOSE(name) __attribute__((used, section("__DATA,__interpose"))) \
    static struct { const void *ours, *theirs; } interpose_##name = { (const void *)my_##name, (const void *)name }
INTERPOSE(pwrite);
INTERPOSE(pwritev);
INTERPOSE(ftruncate);
INTERPOSE(fsync);
INTERPOSE(fcntl);
