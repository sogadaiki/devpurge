import Foundation

@main
struct BackupCleanupTests {
    static let data = BackupCleanup.dataVolume
    static let mount = "/Volumes/Test Time Machine"
    static let localID = UUID(), externalID = UUID(), internalVolume = UUID(), backupVolume = UUID(), boot = UUID()
    static let stamp = BackupProbe.formatter("yyyy-MM-dd-HHmmss")
    static let logTime = BackupProbe.formatter("yyyy-MM-dd HH:mm:ss.SSSSSSZ")
    static let start = stamp.date(from: "2026-11-30-102748")!
    static let local = BackupCleanup.prefix + stamp.string(from: start.addingTimeInterval(4)) + ".local"
    static let generation = stamp.string(from: start.addingTimeInterval(120)) + ".backup"
    static let backup = BackupCleanup.prefix + generation
    static let begin = "Attempting backup with mode \"manual backup\""
    static let created = "Created Time Machine local snapshot with name '\(local)' on disk '\(data)'"
    static let declared = "Declared stable snapshot: \(local)"
    static let copying = "Copying from source Data (device: /dev/disk3s5 mount: '/System/Volumes/Data' fsUUID: \(internalVolume) eventDBUUID: example)"
    static let saved = "Successfully completed backing up 1 GB to '/Volumes/.timemachine/\(backupVolume)/\(generation)/\(generation)'"
    static let normal = [begin, created, declared, copying, saved]

    static func events(_ messages: [String]) -> Data {
        var data = Data()
        for (index, message) in messages.enumerated() {
            let offset = (message.hasPrefix("Successfully completed")) ? 125 : index * 4
            let row: [String: Any] = ["processImagePath": "/System/Library/CoreServices/TimeMachine/backupd",
                "bootUUID": boot.uuidString, "processID": 25, "subsystem": "com.apple.TimeMachine",
                "category": message == begin ? "BackupJob" : (message.hasPrefix("Copying from source") ? "CopyProgress" : "General"), "eventMessage": message,
                "timestamp": logTime.string(from: start.addingTimeInterval(Double(offset)))]
            data.append(try! JSONSerialization.data(withJSONObject: row))
            data.append(10)
        }
        return data
    }

    final class Disk {
        var connected = true
        var internalDestination = false
        var running: Bool? = false
        var localRows = [local: localID, "com.apple.os.update-test": UUID()]
        var externalRows = [backup: externalID]
        var messages = normal
        var removed = [UUID]()
        var uponSecondLookup: (() -> Void)?
        var lookups = 0
        var enabled = true

        func plist(_ value: [String: Any]) -> Data? {
            try? PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
        }
        func run(_ executable: String, _ args: [String], _ timeout: Int) -> Data? {
            switch (executable, args.first) {
            case ("/usr/bin/log", "show"): return events(messages)
            case ("/usr/bin/tmutil", "destinationinfo"):
                lookups += 1
                if lookups == 2 { uponSecondLookup?() }
                let rows = connected ? [["Kind": "Local", "MountPoint": mount, "ID": "configured"]] : []
                return plist(["Destinations": rows])
            case ("/usr/bin/tmutil", "status"):
                guard let running else { return nil }
                return Data("{ Running = \(running ? 1 : 0); }".utf8)
            case ("/usr/sbin/diskutil", "info"):
                if args.last == data { return plist(["VolumeUUID": internalVolume.uuidString,
                    "MountPoint": data, "FilesystemType": "apfs", "Internal": true]) }
                if args.last == mount, connected { return plist(["VolumeUUID": backupVolume.uuidString,
                    "MountPoint": mount, "FilesystemType": "apfs", "Internal": internalDestination]) }
            case ("/usr/sbin/diskutil", "apfs"):
                if args[1] == "listSnapshots" {
                    guard args[2] == data || (args[2] == mount && connected) else { return nil }
                    let rows = args[2] == data ? localRows : externalRows
                    return plist(["Snapshots": rows.map { ["SnapshotName": $0.key, "SnapshotUUID": $0.value.uuidString] }])
                }
                precondition(args == ["apfs", "deleteSnapshot", data, "-uuid", localID.uuidString])
                removed.append(localID)
                localRows.removeValue(forKey: local)
                return Data()
            default: break
            }
            return nil
        }

        func check(since: Date = start.addingTimeInterval(-5)) -> LocalCleanupOutcome {
            BackupCleanup(command: run).reconcile(since: since, now: start.addingTimeInterval(200)) { self.enabled }
        }
    }

    static func main() {
        let d = Disk()
        guard case .removed(let receipt) = d.check() else { fatalError("verified save should clean one snapshot") }
        precondition(receipt.source == localID && receipt.external == externalID)
        precondition(d.localRows.count == 1 && d.externalRows == [backup: externalID])
        _ = d.check()
        precondition(d.removed == [localID])

        var interrupted = events([begin, created, declared, copying])
        interrupted.append(Data("truncated log record\n".utf8))
        interrupted.append(events([saved]))
        precondition(BackupCleanup.pairs(interrupted, since: start, until: start.addingTimeInterval(200)).isEmpty)

        for messages in [
            [created, declared, copying, saved], [begin, declared, copying, saved], [begin, created, copying, saved],
            [begin, created, declared, copying], [begin, created, declared, copying, begin, saved],
            [begin, created, declared, saved],
            [begin, created, declared, copying.replacingOccurrences(of: internalVolume.uuidString, with: UUID().uuidString), saved],
            [begin, created, declared, copying, "Backup canceled", saved],
            [begin, created, declared, copying, "Successfully completed backing up 1 GB to '/Volumes/Other'", saved],
            [begin, created.replacingOccurrences(of: data, with: "/Volumes/Other"), declared, copying, saved],
            [begin, created, declared, created.replacingOccurrences(of: "102752", with: "102753"), copying, saved],
            [begin, created, declared, copying, saved.replacingOccurrences(of: backupVolume.uuidString, with: UUID().uuidString)],
        ] {
            let disk = Disk(); disk.messages = messages
            _ = disk.check()
            precondition(disk.removed.isEmpty)
        }
        let beforeActivation = Disk()
        _ = beforeActivation.check(since: start.addingTimeInterval(2))
        precondition(beforeActivation.removed.isEmpty)

        for change in [0, 1, 2, 3, 4, 5, 6, 7] {
            let disk = Disk()
            switch change {
            case 0: disk.internalDestination = true
            case 1: disk.externalRows = [:]
            case 2: disk.running = true
            case 3: disk.running = nil
            case 4: disk.uponSecondLookup = { disk.connected = false }
            case 5: disk.uponSecondLookup = { disk.externalRows[backup] = UUID() }
            case 6: disk.enabled = false
            default: disk.connected = false
            }
            _ = disk.check()
            precondition(disk.removed.isEmpty && disk.localRows[local] == localID)
            if change == 7 {
                disk.connected = true
                _ = disk.check()
                precondition(disk.removed == [localID])
            }
        }
        print("PASS exact external save, cancelled and mixed attempts, opt-in boundary, disconnection and idempotence")
    }
}
