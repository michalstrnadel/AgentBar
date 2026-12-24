import Foundation

/// Says when something was put into a folder, and sleeps until then. The folder may be
/// deleted under the watch: the kernel tells of that too, and it is made and watched again.
/// Once a minute it speaks anyway, for whatever has to grow old.
/// Main queue only.
final class FolderWatch {
    static let anyway: TimeInterval = 60
    private let dir: URL
    private let make: (URL) -> Bool
    private let tell: () -> Void
    private var source: DispatchSourceFileSystemObject?
    private var timer: Timer?

    /// `make` creates the folder the way its owner wants it, and says whether it is there.
    init(_ dir: URL, anyway: TimeInterval = FolderWatch.anyway, make: @escaping (URL) -> Bool, tell: @escaping () -> Void) {
        self.dir = dir; self.make = make; self.tell = tell
        open()
        let t = Timer.scheduledTimer(withTimeInterval: anyway, repeats: true) { [weak self] _ in
            guard let self else { return }
            if !self.isThere { self.open() }
            self.tell()
        }
        t.tolerance = anyway / 3
        timer = t
    }
    deinit { timer?.invalidate(); source?.cancel() }

    /// Still the folder at that path. One renamed further up says nothing, and the watch
    /// would go on looking at the old one.
    var isThere: Bool {
        guard let source else { return false }
        var a = stat(), b = stat()
        return fstat(Int32(source.handle), &a) == 0 && stat(dir.path, &b) == 0 && a.st_dev == b.st_dev && a.st_ino == b.st_ino
    }

    private func open() {
        source?.cancel(); source = nil
        guard make(dir) else { return }
        let fd = Darwin.open(dir.path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename, .revoke], queue: .main)
        s.setEventHandler { [weak self, weak s] in
            guard let self, let s else { return }
            if !s.data.isDisjoint(with: [.delete, .rename, .revoke]) { self.open() }
            self.tell()
        }
        s.setCancelHandler { Darwin.close(fd) }
        s.resume()
        source = s
    }
}
