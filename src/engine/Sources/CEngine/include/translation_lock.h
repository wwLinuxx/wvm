// The lock around the shared code cache. It is held for a few microseconds at a time and taken over a hundred thousand times a second while programs start, so a
// waiter spins briefly before it lets the kernel put it to sleep. A sleeping waiter costs far more than the wait: every hand-off then goes through the scheduler.
#pragma once
#include <os/lock.h>
#include <stdbool.h>
#include <stdint.h>

static inline bool translation_lock_try(os_unfair_lock_t lock) { return os_unfair_lock_trylock(lock); }

static inline void translation_lock_wait(os_unfair_lock_t lock) {
    for (uint32_t tries = 0; tries < 96; tries++) {
        if (__atomic_load_n(&lock->_os_unfair_lock_opaque, __ATOMIC_RELAXED) == 0 && os_unfair_lock_trylock(lock))
            return;
#if defined(__aarch64__)
        __asm__ volatile("isb"); // a pause of some tens of nanoseconds, which also keeps the line quiet for the owner
#endif
    }
    if (__builtin_available(macOS 15.0, *))
        os_unfair_lock_lock_with_flags(lock, OS_UNFAIR_LOCK_FLAG_ADAPTIVE_SPIN); // goes on spinning only while the owner is on a core
    else
        os_unfair_lock_lock(lock);
}

static inline void translation_lock_release(os_unfair_lock_t lock) { os_unfair_lock_unlock(lock); }
