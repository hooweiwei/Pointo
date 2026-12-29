#include <sys/mman.h>
#include <fcntl.h>

// Swift cannot directly import the variadic shm_open.
static inline int pointoCreateFrame(const char *name) {
    return shm_open(name, O_CREAT | O_EXCL | O_RDWR, 0600);
}
