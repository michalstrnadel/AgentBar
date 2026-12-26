import Foundation

/// Waits for a program to end without `waitUntilExit`, which runs a run loop on the calling
/// thread. On a dispatch queue that thread is only borrowed, and its events are dispatch's own.
/// Made before the program is started; waited for only once it was.
struct ProcessEnd {
    private let over = DispatchSemaphore(value: 0)
    init(_ p: Process) { p.terminationHandler = { [over] _ in over.signal() } }
    func wait() { over.wait() }
}
