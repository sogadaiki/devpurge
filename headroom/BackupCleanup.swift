import Foundation

struct LocalCleanupReceipt: Codable, Equatable {
    let source: UUID
    let external: UUID
    let destination: String
    let completed: Date
    let cleaned: Date
}

enum LocalCleanupOutcome {
    case clear, waiting(String), removed(LocalCleanupReceipt)
}

/// Only a completed backupd attempt can associate a Data snapshot with an external generation.
/// Disk names and the relative ages of two snapshots do not establish that association.
struct BackupCleanup {
    typealias Command = (String, [String], Int) -> Data?
    let command: Command
    init(command: @escaping Command = BackupProbe.output) { self.command = command }

    static let dataVolume = "/System/Volumes/Data"
    static let prefix = "com.apple.TimeMachine."
    private static let diskutil = "/usr/sbin/diskutil"
    private static let tmutil = "/usr/bin/tmutil"
    private static let created = "Created Time Machine local snapshot with name '"
    private static let onData = "' on disk '/System/Volumes/Data'"
    private static let declared = "Declared stable snapshot: "

    struct Pair {
        let localName: String
        let sourceVolume: UUID
        let externalVolume: UUID
        let generation: String
        let completed: Date
    }

    private struct Attempt {
        let boot: UUID
        let pid: Int
        let start: Date
        var created = Set<String>()
        var declared = Set<String>()
        var copiedDataVolumes = Set<UUID>()
    }

    static func pairs(_ events: Data, since: Date, until: Date) -> [Pair] {
        let dates = BackupProbe.formatter("yyyy-MM-dd HH:mm:ss.SSSSSSZ")
        let names = BackupProbe.formatter("yyyy-MM-dd-HHmmss")
        var attempt: Attempt?
        var pairs: [Pair] = []
        var previous: Date?
        for line in events.split(separator: 10) {
            guard let row = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return [] }
            guard let message = row["eventMessage"] as? String else {
                if row["finished"] != nil { continue }
                return []
            }
            guard row["subsystem"] as? String == "com.apple.TimeMachine",
                  let path = row["processImagePath"] as? String,
                  ["/System/Library/CoreServices/TimeMachine/backupd",
                   "/System/Library/CoreServices/backupd.bundle/Contents/Resources/backupd"].contains(path),
                  let bootText = row["bootUUID"] as? String, let boot = UUID(uuidString: bootText),
                  let pid = row["processID"] as? Int, let text = row["timestamp"] as? String,
                  let time = dates.date(from: text) else { attempt = nil; continue }
            guard time >= since && time <= until else { continue }
            if let previous, time < previous { return [] }
            previous = time
            if row["category"] as? String == "BackupJob", message.hasPrefix("Attempting backup with mode ") {
                attempt = Attempt(boot: boot, pid: pid, start: time)
                continue
            }
            guard let current = attempt, current.boot == boot, current.pid == pid else { attempt = nil; continue }
            if message.hasPrefix(created), message.hasSuffix(onData) {
                let name = String(message.dropFirst(created.count).dropLast(onData.count))
                attempt?.created.insert(name)
            } else if message.hasPrefix(declared) {
                attempt?.declared.insert(String(message.dropFirst(declared.count)))
            } else if row["category"] as? String == "CopyProgress", message.hasPrefix("Copying from source "),
                      let marker = message.range(of: " mount: '/System/Volumes/Data' fsUUID: "),
                      let word = message[marker.upperBound...].split(separator: " ").first,
                      let id = UUID(uuidString: String(word)) {
                attempt?.copiedDataVolumes.insert(id)
            } else if message.hasPrefix("Successfully completed backing up ") {
                defer { attempt = nil }
                guard let save = BackupProbe.savedGeneration(message),
                      current.created.count == 1, current.declared == current.created,
                      current.copiedDataVolumes.count == 1, let sourceVolume = current.copiedDataVolumes.first,
                      let name = current.created.first, let local = localDate(name, using: names),
                      let external = names.date(from: String(save.name.dropLast(".backup".count))),
                      local >= Date(timeIntervalSince1970: floor(current.start.timeIntervalSince1970)),
                      local <= external, external <= time else { continue }
                pairs.append(Pair(localName: name, sourceVolume: sourceVolume, externalVolume: save.volume,
                                  generation: prefix + save.name, completed: time))
            } else if message.lowercased().hasPrefix("backup failed") || message.lowercased().hasPrefix("backup cancel") {
                attempt = nil
            }
        }
        return pairs
    }

    private static func localDate(_ name: String, using formatter: DateFormatter) -> Date? {
        guard name.hasPrefix(prefix), name.hasSuffix(".local") else { return nil }
        let stamp = String(name.dropFirst(prefix.count).dropLast(".local".count))
        guard stamp.count == 17, let date = formatter.date(from: stamp),
              formatter.string(from: date) == stamp else { return nil }
        return date
    }

    private func plist(_ executable: String, _ args: [String]) -> [String: Any]? {
        guard let bytes = command(executable, args, 12) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: bytes, format: nil)) as? [String: Any]
    }

    private func volume(_ mount: String, internalDisk: Bool) -> UUID? {
        guard let info = plist(Self.diskutil, ["info", "-plist", mount]),
              info["Internal"] as? Bool == internalDisk, info["FilesystemType"] as? String == "apfs",
              info["MountPoint"] as? String == mount, let id = info["VolumeUUID"] as? String else { return nil }
        return UUID(uuidString: id)
    }

    private func snapshots(_ mount: String) -> [String: UUID]? {
        guard let list = plist(Self.diskutil, ["apfs", "listSnapshots", mount, "-plist"])?["Snapshots"] as? [[String: Any]]
        else { return nil }
        var result: [String: UUID] = [:]
        for entry in list {
            guard let name = entry["SnapshotName"] as? String, let id = entry["SnapshotUUID"] as? String,
                  let uuid = UUID(uuidString: id), result.updateValue(uuid, forKey: name) == nil else { return nil }
        }
        return result
    }

    private func externalDestinations() -> [UUID: String] {
        let rows = plist(Self.tmutil, ["destinationinfo", "-X"])?["Destinations"] as? [[String: Any]] ?? []
        var mounted: [UUID: String] = [:]
        for row in rows {
            guard row["Kind"] as? String == "Local", let mount = row["MountPoint"] as? String,
                  mount.hasPrefix("/Volumes/"), let uuid = volume(mount, internalDisk: false) else { continue }
            mounted[uuid] = mount
        }
        return mounted
    }

    func reconcile(since: Date, now: Date = Date(), stillEnabled: () -> Bool) -> LocalCleanupOutcome {
        let data = Self.dataVolume
        guard let internalID = volume(data, internalDisk: true), let local = snapshots(data) else {
            return .waiting("内蔵の復元点を確認できません")
        }
        let names = BackupProbe.formatter("yyyy-MM-dd-HHmmss")
        let eligible = local.compactMap { Self.localDate($0.key, using: names) }
            .filter { $0.timeIntervalSince1970 >= floor(since.timeIntervalSince1970) && $0 <= now }
        guard let oldest = eligible.min() else { return .clear }
        let mounted = externalDestinations()
        guard !mounted.isEmpty else { return .waiting("外付けの再接続を待っています") }

        let predicate = #"process == "backupd" AND subsystem == "com.apple.TimeMachine" AND (eventMessage BEGINSWITH "Attempting backup with mode " OR eventMessage BEGINSWITH "Created Time Machine local snapshot with name " OR eventMessage BEGINSWITH "Declared stable snapshot: " OR eventMessage BEGINSWITH "Copying from source " OR eventMessage BEGINSWITH "Successfully completed backing up " OR eventMessage BEGINSWITH[c] "Backup failed" OR eventMessage BEGINSWITH[c] "Backup cancel")"#
        let from = max(since, oldest.addingTimeInterval(-86400))
        guard let logs = command("/usr/bin/log", ["show", "--info", "--style", "ndjson",
            "--start", "@\(Int(from.timeIntervalSince1970))", "--predicate", predicate], 30) else {
            return .waiting("Time Machineの完了記録を確認できません")
        }
        let pairs = Self.pairs(logs, since: since, until: Date(timeIntervalSince1970: ceil(now.timeIntervalSince1970)))
        let bySource = Dictionary(grouping: pairs, by: \.localName)
        for pair in pairs {
            guard bySource[pair.localName]?.count == 1, pair.sourceVolume == internalID, let target = local[pair.localName],
                  let mount = mounted[pair.externalVolume], let external = snapshots(mount)?[pair.generation] else { continue }
            // Re-read both UUIDs, the registered external device and the idle state at the commit point.
            guard volume(data, internalDisk: true) == internalID, snapshots(data)?[pair.localName] == target,
                  externalDestinations()[pair.externalVolume] == mount, snapshots(mount)?[pair.generation] == external,
                  BackupProbe.parseStatus(command(Self.tmutil, ["status"], 5)).running == false,
                  stillEnabled() else { return .waiting("保存先とバックアップの状態を再確認します") }
            let output = command(Self.diskutil, ["apfs", "deleteSnapshot", data, "-uuid", target.uuidString], 90)
            guard let after = snapshots(data), !after.values.contains(target), output != nil else {
                return .waiting("内蔵の復元点の整理結果を確認できません")
            }
            return .removed(LocalCleanupReceipt(source: target, external: external,
                destination: URL(fileURLWithPath: mount).lastPathComponent, completed: pair.completed, cleaned: Date()))
        }
        return .waiting("同じ回の外付け復元点を確認待ち")
    }
}
