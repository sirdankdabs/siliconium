import Darwin
import Foundation

// One sleeping kqueue for the app, its game windows and existing Wine streams.
// No timer or process enumeration when idle. No handler in the crashing process.
final class Monitor {
    let queue = kqueue()
    let parent: pid_t
    let reports: Reports
    var subjects = [pid_t: String]()
    var directories = [Int32: URL]()
    var streams = [Int32: Stream]()
    var watched = Set<URL>()
    var input = Data()

    init(parent: pid_t, reports: Reports) {
        self.parent = parent
        self.reports = reports
    }

    func register(_ id: Int32, _ filter: Int32, _ notes: UInt32, once: Bool = false) -> Bool {
        var event = kevent64_s(ident: UInt64(id), filter: Int16(filter),
            flags: UInt16(EV_ADD | (once ? EV_ONESHOT : EV_CLEAR)), fflags: notes,
            data: 0, udata: 0, ext: (0,0))
        return kevent64(queue, &event, 1, nil, 0, 0, nil) == 0
    }

    func watch(_ pid: pid_t, subject: String) {
        if pid > 1, subjects[pid] == nil, register(pid, EVFILT_PROC, NOTE_EXIT | UInt32(NOTE_EXITSTATUS), once: true) {
            subjects[pid] = subject
            reports.newGame(subject)
        }
    }

    func acceptTargets() {
        var bytes = [UInt8](repeating: 0, count: 4096)
        let n = read(STDIN_FILENO, &bytes, bytes.count)
        guard n > 0 else { return }
        input.append(contentsOf: bytes.prefix(n))
        while let end = input.firstIndex(of: 10) {
            let fields = String(decoding: input[..<end], as: UTF8.self).split(separator: " ", maxSplits: 1)
            input.removeSubrange(...end)
            if fields.count == 2, let pid = pid_t(fields[0]), pid != parent,
               let image = Games.image(String(fields[1])) {
                watch(pid, subject: image)
            }
        }
        if input.count > 4096 { input.removeAll() }
    }

    func scan(_ folder: URL, initial: Bool) {
        if !watched.contains(folder) {
            let fd = open(folder.path, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { return }
            guard register(fd, EVFILT_VNODE, UInt32(NOTE_WRITE | NOTE_DELETE | NOTE_RENAME)) else {
                close(fd)
                return
            }
            watched.insert(folder)
            directories[fd] = folder
        }
        guard let urls = try? FileManager.default.contentsOfDirectory(at: folder,
                includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { return }
        for url in urls where !watched.contains(url) {
            if folder == reports.logs && Games.folders.contains(url.lastPathComponent) {
                scan(url, initial: initial)
                continue
            }
            guard let route = Games.route(url) else { continue }
            // Historical timestamped sessions never receive new writes, but Cold War
            // truncates and reuses latest.log in place across launches.
            if folder != reports.logs && initial && url.lastPathComponent != "latest.log" {
                watched.insert(url)
                continue
            }
            guard let stream = Stream(url: url, route: route, initial: initial) else { continue }
            guard register(stream.fd, EVFILT_VNODE, UInt32(NOTE_WRITE | NOTE_EXTEND | NOTE_DELETE | NOTE_RENAME)) else { continue }
            streams[stream.fd] = stream
            watched.insert(url)
            stream.consume(reports)
            if folder != reports.logs {
                // Timestamped session files are never reused. Keep only the
                // latest few handles for overlapping launches of this title.
                let sessions = streams.values.filter { $0.url.deletingLastPathComponent() == folder }
                    .sorted { $0.url.lastPathComponent > $1.url.lastPathComponent }
                for old in sessions.dropFirst(3) {
                    old.consume(reports)
                    streams.removeValue(forKey: old.fd)
                }
            }
        }
    }

    func handle(_ event: kevent64_s) -> Bool {
        let id = Int32(event.ident)
        switch Int32(event.filter) {
        case EVFILT_PROC:
            if let subject = subjects.removeValue(forKey: id), event.fflags & UInt32(NOTE_EXITSTATUS) != 0 {
                reports.exited(subject, waitStatus: event.data)
            }
            if id == parent {
                // The process-exit event can arrive before the last directory
                // notification, particularly when a shortcut closes the app.
                for folder in Array(directories.values) { scan(folder, initial: false) }
                for stream in streams.values {
                    stream.consume(reports)
                }
                return false
            }
        case EVFILT_READ:
            acceptTargets()
        case EVFILT_VNODE:
            let removed = event.fflags & UInt32(NOTE_DELETE | NOTE_RENAME) != 0
            if let folder = directories[id] {
                if removed {
                    close(id)
                    directories.removeValue(forKey: id)
                    watched.remove(folder)
                }
                scan(folder, initial: false)
            } else if let stream = streams[id] {
                stream.consume(reports, extended: event.fflags & UInt32(NOTE_EXTEND) != 0)
                if removed {
                    streams.removeValue(forKey: id)
                    watched.remove(stream.url)
                    scan(stream.url.deletingLastPathComponent(), initial: false)
                }
            }
        default: break
        }
        return true
    }

    func run() {
        guard queue >= 0, getppid() == parent else { return }
        watch(parent, subject: "Siliconium")
        guard subjects[parent] != nil else { return }
        _ = register(STDIN_FILENO, EVFILT_READ, 0)
        try? FileManager.default.createDirectory(at: reports.logs, withIntermediateDirectories: true)
        scan(reports.logs, initial: true)
        // The caller can synchronize with the end of the historical scan.
        // The app directs this pipe to /dev/null and never blocks its UI.
        print("Ready")
        fflush(stdout)
        var event = kevent64_s()
        while true {
            let count = kevent64(queue, nil, 0, &event, 1, 0, nil)
            if count < 0 && errno != EINTR { return }
            if count > 0 && !handle(event) { return }
        }
    }
}

final class Stream {
    let url: URL
    let fd: Int32
    var position: off_t
    private var anchor = Data()
    private var modified: timespec
    private var wine: Wine
    init?(url: URL, route: String, initial: Bool) {
        let handle = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard handle >= 0 else { return nil }
        var info = stat()
        guard fstat(handle, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(handle)
            return nil
        }
        self.url = url
        fd = handle
        modified = info.st_mtimespec
        position = initial ? info.st_size : 0
        wine = Wine(route: route)
        anchor = tail()
    }
    deinit { close(fd) }

    // A launcher can truncate and refill a log between two vnode events.
    // An offset alone misses this when the replacement is already larger.
    private func tail() -> Data {
        guard position > 0 else { return Data() }
        let count = min(64, Int(position))
        var bytes = [UInt8](repeating: 0, count: count)
        guard pread(fd, &bytes, count, position - off_t(count)) == count else { return Data() }
        return Data(bytes)
    }

    func consume(_ reports: Reports, extended: Bool = false) {
        var info = stat()
        guard fstat(fd, &info) == 0 else { return }
        let changed = info.st_mtimespec.tv_sec != modified.tv_sec || info.st_mtimespec.tv_nsec != modified.tv_nsec
        modified = info.st_mtimespec
        // A fresh, identical dump can end at exactly the previous length.
        if info.st_size < position || (extended && changed && info.st_size == position) || tail() != anchor {
            position = 0
            wine = Wine(route: wine.route)
        }
        guard info.st_size > position else { return }
        // Bound work if verbose Wine debugging is enabled.
        if info.st_size - position > 2 * 1024 * 1024 {
            position = info.st_size - 2 * 1024 * 1024
            wine = Wine(route: wine.route)
        }
        var buffer = [UInt8](repeating: 0, count: min(Int(info.st_size - position), 65536))
        while position < info.st_size {
            let n = pread(fd, &buffer, min(buffer.count, Int(info.st_size - position)), position)
            if n <= 0 { break }
            position += off_t(n)
            wine.receive(Data(buffer.prefix(n)), reports: reports)
        }
        anchor = tail()
    }
}

let args = CommandLine.arguments
guard args.count == 4, let parent = pid_t(args[1]), parent > 1 else { exit(1) }
umask(0o077)
let reports = Reports(logs: URL(fileURLWithPath: args[2], isDirectory: true), version: args[3])
Monitor(parent: parent, reports: reports).run()
