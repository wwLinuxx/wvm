import CEngine
import Foundation

/// All vCPUs publish into one code cache, in critical sections of a few microseconds. A waiter spins for about that long, then
/// blocks, so that no host core burns while the owner has been descheduled. See translation_lock.h.
final class TranslationLock: @unchecked Sendable {
    private let word: UnsafeMutablePointer<os_unfair_lock>

    init() throws {
        word = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        word.initialize(to: os_unfair_lock())
    }

    @inline(__always) func tryLock() -> Bool { translation_lock_try(word) }
    @inline(__always) func lock() { if !translation_lock_try(word) { translation_lock_wait(word) } }
    @inline(__always) func unlock() { translation_lock_release(word) }

    deinit {
        word.deinitialize(count: 1)
        word.deallocate()
    }
}
