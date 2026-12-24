import Foundation
import Darwin

@main struct CoreTests {
    static func main() throws {
        var checks = 0
        func check(_ value: Bool, _ message: String) {
            checks += 1
            guard value else { fatalError(message) }
        }
        func rejects(_ action: () throws -> Void) -> Bool { do { try action(); return false } catch { return true } }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Copenhagen")!
        func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
        var settings = ScheduleSettings()
        settings.minutes = [180, 900]
        let morning = date("2026-10-23T01:00:00Z")
        let afternoon = date("2026-10-23T13:00:00Z")
        check(settings.summary == "Hver dag kl. 03.00 og 15.00", "Multiple daily times")
        check(settings.upgradeDue(at: afternoon, lastAttempt: morning, installedAt: morning, calendar: calendar), "Afternoon run is due")
        check(!settings.upgradeDue(at: afternoon, lastAttempt: afternoon, installedAt: morning, calendar: calendar), "An occurrence runs only once")
        check(settings.upgradeDue(at: date("2026-10-24T08:00:00Z"), lastAttempt: morning, installedAt: morning, calendar: calendar), "A sleeping Mac catches up")
        check(!settings.upgradeDue(at: afternoon, lastAttempt: nil, installedAt: afternoon, calendar: calendar), "A new install does not immediately upgrade")
        settings.mode = "weekly"; settings.weekday = 2; settings.minutes = [180]
        check(settings.summary == "Hver mandag kl. 03.00", "Weekly label")
        check(settings.upgradeDue(at: date("2026-10-26T08:00:00Z"), lastAttempt: morning, installedAt: morning, calendar: calendar), "Weekly schedule crosses DST")
        check(!settings.upgradeDue(at: date("2026-10-25T08:00:00Z"), lastAttempt: morning, installedAt: morning, calendar: calendar), "No premature weekly run")
        settings.mode = "interval"
        check(settings.upgradeDue(at: morning.addingTimeInterval(3600), lastAttempt: morning, installedAt: morning), "Hourly interval")
        check(!settings.upgradeDue(at: morning.addingTimeInterval(3599), lastAttempt: morning, installedAt: morning), "Not before interval")
        settings.autoUpgrade = false
        check(!settings.upgradeDue(at: afternoon, lastAttempt: morning, installedAt: morning), "Disabled stays disabled")

        // --- a changed schedule starts from the change ---------------------------------
        // Last run at 04:00; at 15:00 the time is moved to 14:00.
        var changed = ScheduleSettings()
        changed.minutes = [840]
        let lastRun = date("2026-10-22T02:00:00Z"), savedAt = date("2026-10-22T13:00:00Z")
        func due(_ now: String, last: Date? = lastRun, changedAt: Date?) -> Bool {
            changed.upgradeDue(at: date(now), lastAttempt: last, installedAt: lastRun, changedAt: changedAt, calendar: calendar)
        }
        check(!due("2026-10-22T13:01:00Z", changedAt: savedAt), "A time before the change was not missed")
        check(!due("2026-10-23T11:59:00Z", changedAt: savedAt), "nor later that night")
        check(due("2026-10-23T12:00:00Z", changedAt: savedAt), "The new time runs the next day")
        check(due("2026-10-24T06:00:00Z", changedAt: savedAt), "A run missed during sleep still happens on wake")
        check(!due("2026-10-22T13:01:00Z", last: nil, changedAt: savedAt), "The same before the first run")
        check(due("2026-10-22T12:00:00Z", changedAt: date("2026-10-22T12:00:00Z")), "A change at the planned time still runs")
        check(due("2026-10-22T13:01:00Z", changedAt: nil), "Without a known change the last run decides")
        changed.mode = "weekly"; changed.weekday = 5
        check(!due("2026-10-22T13:01:00Z", changedAt: savedAt), "Weekly: the day of the change was not missed")
        check(due("2026-10-30T06:00:00Z", changedAt: savedAt), "Weekly: next week's run is caught up on wake")
        changed.mode = "interval"; changed.intervalHours = 4
        check(!due("2026-10-22T13:01:00Z", changedAt: savedAt), "Interval: a change does not start a run at once")
        check(!due("2026-10-22T13:59:00Z", changedAt: savedAt), "Interval: not before the next step")
        check(due("2026-10-22T14:00:00Z", changedAt: savedAt), "Interval: steps still count from the last run")
        check(due("2026-10-23T06:00:00Z", changedAt: savedAt), "Interval: a run missed during sleep happens on wake")

        // --- when the schedule changed, as the scheduler records it ---------------------
        let before = ScheduleSettings() // daily at 04:00
        var after = before
        after.minutes = [840]
        let noticed = date("2026-10-22T13:40:00Z"), longAgo = date("2026-10-01T00:00:00Z")
        let first = ScheduleRecord.next(after: nil, settings: before, configuredAt: savedAt, now: noticed)
        check(first.changedAt == nil, "The first tick does not know of a change, so a run missed during sleep still happens")
        check(ScheduleRecord.next(after: first, settings: before, configuredAt: noticed, now: noticed) == first, "Rewriting the file or an unrelated edit is no change")
        let known = ScheduleRecord.next(after: first, settings: before, configuredAt: longAgo, now: noticed)
        let late = ScheduleRecord.next(after: known, settings: after, configuredAt: savedAt, now: noticed)
        check(late.changedAt == savedAt.timeIntervalSince1970, "A save noticed after a long run counts from the save")
        check(!after.upgradeDue(at: noticed, lastAttempt: lastRun, installedAt: longAgo, changedAt: savedAt, calendar: calendar), "so it does not start an upgrade at once")
        check(ScheduleRecord.next(after: late, settings: after, configuredAt: noticed, now: noticed) == late, "and is noticed only once")
        for (label, modified) in [("in the future", date("2027-10-22T13:00:00Z")), ("missing", nil)] as [(String, Date?)] {
            check(ScheduleRecord.next(after: first, settings: after, configuredAt: modified, now: noticed).changedAt == noticed.timeIntervalSince1970,
                  "A modification time \(label): the change counts from when it is noticed")
        }
        var ahead = late
        ahead.changedAt = date("2027-10-22T13:00:00Z").timeIntervalSince1970
        let corrected = ScheduleRecord.next(after: ahead, settings: after, configuredAt: savedAt, now: noticed)
        check(corrected.changedAt == noticed.timeIntervalSince1970, "A recorded time in the future is set to now")
        check(ScheduleRecord.next(after: corrected, settings: after, configuredAt: savedAt, now: noticed.addingTimeInterval(60)) == corrected, "once, so upgrades go on")
        var other = before
        other.scanMinutes = 15; other.greedy = false; other.updateHomebrew = false; other.weekday = 6; other.intervalHours = 12
        check(ScheduleRecord.next(after: first, settings: other, configuredAt: savedAt, now: noticed) == first, "Values that do not decide when upgrades run are no change")
        other = before; other.minutes = [900, 180]
        var sorted = before; sorted.minutes = [180, 900]
        check(ScheduleRecord.key(other) == ScheduleRecord.key(sorted), "nor is the order of the times")
        var variants = [before, after]
        for change in [{ $0.autoUpgrade = false }, { $0.mode = "weekly" }, { $0.mode = "weekly"; $0.weekday = 6 },
                       { $0.mode = "interval" }, { $0.mode = "interval"; $0.intervalHours = 12 }] as [(inout ScheduleSettings) -> Void] {
            var variant = before
            change(&variant)
            variants.append(variant)
        }
        check(Set(variants.map(ScheduleRecord.key)).count == variants.count, "Every value that decides when upgrades run is a change")

        // The state file around that decision.
        let recordFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: recordFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: recordFolder) }
        let recordFile = recordFolder.appendingPathComponent("schedule.json")
        func changeTime(_ settings: ScheduleSettings, in file: URL, configuredAt: Date? = savedAt) -> Date? {
            scheduleChangedAt(file, settings: settings, configuredAt: configuredAt, now: noticed)
        }
        check(changeTime(before, in: recordFile) == nil, "No state file: no known change")
        check(changeTime(before, in: recordFile, configuredAt: noticed) == nil, "The next tick reads it back")
        let precise = savedAt.addingTimeInterval(0.5)
        check(changeTime(after, in: recordFile, configuredAt: precise) == precise, "A save is found by comparing with the file")
        check(changeTime(after, in: recordFile, configuredAt: noticed) == precise, "and its exact time is kept")
        try Data("damaged".utf8).write(to: recordFile)
        check(changeTime(after, in: recordFile) == nil, "A damaged state file is no known change")
        check(changeTime(before, in: recordFile) == savedAt, "and is replaced, so the next save is found")
        // An existing record of another schedule, in a folder that cannot be written to.
        let readOnly = recordFolder.appendingPathComponent("read-only")
        let unwritable = readOnly.appendingPathComponent("schedule.json")
        try FileManager.default.createDirectory(at: readOnly, withIntermediateDirectories: true)
        check(changeTime(before, in: unwritable) == nil, "The first schedule is recorded")
        let recorded = try Data(contentsOf: unwritable)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnly.path)
        let unsaved = changeTime(after, in: unwritable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnly.path)
        check(try Data(contentsOf: unwritable) == recorded, "The changed schedule could not be saved")
        check(unsaved == nil, "When the state cannot be saved the last run decides")
        check(!after.upgradeDue(at: noticed.addingTimeInterval(60), lastAttempt: noticed, installedAt: longAgo, changedAt: nil, calendar: calendar), "which still allows one upgrade per planned time")

        // 14 days of ticks at :40 past the minute, over the end of summer time. `modified` is
        // what the config file's modification time is at a tick; returns the upgrades started.
        func simulate(_ settings: ScheduleSettings, awake: (Int) -> Bool = { _ in true }, modified: (Date) -> Date) -> Int {
            let start = date("2026-10-22T10:00:00Z")
            var record: ScheduleRecord?, last = lastRun, upgrades = 0
            for minute in 0..<(14 * 1440) {
                let now = start.addingTimeInterval(Double(minute * 60 + 40))
                guard awake(calendar.component(.hour, from: now)) else { continue }
                let next = ScheduleRecord.next(after: record, settings: settings, configuredAt: modified(now), now: now)
                record = next
                if settings.upgradeDue(at: now, lastAttempt: last, installedAt: longAgo,
                                       changedAt: next.changedAt.map { Date(timeIntervalSince1970: $0) }, calendar: calendar) { last = now; upgrades += 1 }
            }
            return upgrades
        }
        let hourly = { (now: Date) in Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 3600).rounded(.down) * 3600 + 2) }
        var weekly = before; weekly.mode = "weekly"
        var interval = before; interval.mode = "interval"; interval.intervalHours = 4
        for (label, schedule, expected) in [("daily", before, 14), ("weekly", weekly, 2), ("interval", interval, 84)] {
            let upgrades = simulate(schedule, modified: hourly)
            check(upgrades == expected, "14 days with an hourly rewrite, \(label): \(upgrades) upgrades, not \(expected)")
        }
        // Asleep at 04:00 and rewritten at every wake, two seconds past 08:00.
        let onWake = simulate(before, awake: { (8..<23).contains($0) }) { now in calendar.date(bySettingHour: 8, minute: 0, second: 2, of: now)! }
        check(onWake == 14, "14 days with a rewrite at every wake: \(onWake) upgrades, not 14")
        settings.minutes = [60, 60]
        check(rejects { try settings.validate() }, "Duplicate times rejected")
        settings.minutes = [1440]
        check(rejects { try settings.validate() }, "Out of range times rejected")
        settings = ScheduleSettings()
        let data = try JSONEncoder().encode(settings)
        check(try ScheduleSettings.decodeRequest(data) == settings, "JSON round trip")
        var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        object["ALLOWED_TAPS"] = "evil/tap"
        let injected = try JSONSerialization.data(withJSONObject: object)
        check(rejects { _ = try ScheduleSettings.decodeRequest(injected) }, "Policy injection rejected")
        check(rejects { _ = try ScheduleSettings.decodeRequest(Data(repeating: 32, count: 8193)) }, "Request size bounded")
        let config = "# Keep me\nALLOWED_TAPS=\"acme/tools\"\nUPGRADE_HOUR=\"08\"\nUPGRADE_MINUTE=\"30\"\n"
        check(ScheduleSettings.readConfig(config).minutes == [510], "Legacy schedule migration")
        let replaced = settings.replacingConfig(config)
        check(replaced.contains("ALLOWED_TAPS=\"acme/tools\""), "Policy preserved")
        check(ScheduleSettings.readConfig(replaced) == settings, "Config round trip")
        // One bad value must not stop every scheduled job: the shell layer warns and falls back,
        // so the scheduler has to land on the same settings. The expected values are the ones
        // common.sh itself reads from the same text.
        let common = FileManager.default.currentDirectoryPath + "/payload/opt/brewau/libexec/common.sh"
        // One bash process for all texts, each read in a subshell of its own.
        func shellSettings(_ texts: [String]) throws -> [ScheduleSettings] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            for (index, text) in texts.enumerated() { try Data(text.utf8).write(to: folder.appendingPathComponent("\(index)")) }
            let script = """
                source "$1" || exit 1
                for ((i = 0; i < $3; i++)); do
                  (brewau_load_config "$2/$i" 2>/dev/null
                  printf '%s|' "$AUTO_UPGRADE" "$SCAN_MINUTES" "$UPGRADE_MODE" "$UPGRADE_INTERVAL_HOURS" "$UPGRADE_WEEKDAY" \\
                    "${UPGRADE_TIMES:-$((10#$UPGRADE_HOUR * 60 + 10#$UPGRADE_MINUTE))}" "$UPDATE_HOMEBREW" "$UPGRADE_GREEDY") || exit 1
                  echo
                done
                """
            let output = try runCommand("/bin/bash", ["-c", script, "brewau-test", common, folder.path, "\(texts.count)"])
            return output.split(separator: "\n").map { line in
                let fields = line.components(separatedBy: "|")
                return ScheduleSettings(autoUpgrade: fields[0] == "1", scanMinutes: Int(fields[1])!, mode: fields[2], intervalHours: Int(fields[3])!,
                                        weekday: Int(fields[4])!, minutes: fields[5].split(separator: " ").map { Int($0)! },
                                        updateHomebrew: fields[6] == "1", greedy: fields[7] == "1")
            }
        }
        let tooManyTimes = (0..<25).map(String.init).joined(separator: " ")
        let configTexts = ["", "UPGRADE_HOUR=\"24\"", "UPGRADE_HOUR=\"24\"\nUPGRADE_MINUTE=\"30\"", "UPGRADE_HOUR=\"8\"\nUPGRADE_MINUTE=\"60\"",
                     "UPGRADE_HOUR=\"008\"", "UPGRADE_HOUR=\"+8\"", "UPGRADE_HOUR=\"-1\"", "UPGRADE_HOUR=\"\"", "UPGRADE_HOUR=\"08\"\nUPGRADE_MINUTE=\"09\"",
                     "SCAN_MINUTES=\"45\"", "SCAN_MINUTES=\"030\"", "SCAN_MINUTES=\"\"", "SCAN_MINUTES=\"30\"",
                     "UPGRADE_MODE=\"Weekly\"", "UPGRADE_MODE=\"\"", "UPGRADE_MODE=\"monthly\"\nAUTO_UPGRADE=\"1\"", "UPGRADE_MODE=\"weekly\"\nUPGRADE_WEEKDAY=\"8\"",
                     "UPGRADE_WEEKDAY=\"02\"", "UPGRADE_WEEKDAY=\"0\"", "UPGRADE_WEEKDAY=\"7\"",
                     "UPGRADE_MODE=\"interval\"\nUPGRADE_INTERVAL_HOURS=\"3\"", "UPGRADE_MODE=\"interval\"", "UPGRADE_INTERVAL_HOURS=\"\"",
                     "UPGRADE_TIMES=\"180 nonsense\"", "UPGRADE_TIMES=\"nonsense\"\nUPGRADE_HOUR=\"6\"", "UPGRADE_TIMES=\"1440\"", "UPGRADE_TIMES=\"180 0180\"",
                     "UPGRADE_TIMES=\"0180 900\"", "UPGRADE_TIMES=\"00180\"", "UPGRADE_TIMES=\"180 +5\"", "UPGRADE_TIMES=\"180\t900\"", "UPGRADE_TIMES=\"  \"\nUPGRADE_HOUR=\"6\"",
                     "UPGRADE_TIMES=\"\(tooManyTimes)\"", "UPGRADE_TIMES=\"180\"\nUPGRADE_HOUR=\"24\"",
                     "AUTO_UPGRADE=\"\"", "AUTO_UPGRADE=\"maybe\"", "AUTO_UPGRADE=\"0\"", "AUTO_UPGRADE=\"Off\"", "AUTO_UPGRADE=\"YES\"",
                     "UPGRADE_GREEDY=\"2\"", "UPGRADE_GREEDY=\"no\"", "UPDATE_HOMEBREW=\"sometimes\"", "UPDATE_HOMEBREW=\"false\""]
        let shellValues = try shellSettings(configTexts)
        check(shellValues.count == configTexts.count, "common.sh read every config")
        for (text, expected) in zip(configTexts, shellValues) {
            let settings = ScheduleSettings.readConfig(text)
            check(settings == expected, "Config read as in common.sh: \(text.debugDescription) gave \(settings), not \(expected)")
        }
        // Saving writes every value the user sees, so both parsers read back exactly that.
        let savedTexts = zip(configTexts, shellValues).map { $1.replacingConfig($0) }
        check(savedTexts.map(ScheduleSettings.readConfig) == shellValues, "Saving after a fallback keeps what the app shows")
        check(try shellSettings(savedTexts) == shellValues, "and the shell layer reads the same")
        check(!ScheduleSettings.readConfig("UPGRADE_MODE=\"Weekly\"").autoUpgrade, "An unknown mode disables upgrades")
        var enabledAgain = ScheduleSettings.readConfig("AUTO_UPGRADE=\"1\"\nUPGRADE_TIMES=\"180 nonsense\"")
        check(!enabledAgain.autoUpgrade && enabledAgain.minutes == [180], "Invalid times disable upgrades and keep the valid ones")
        enabledAgain.autoUpgrade = true
        let enabledText = enabledAgain.replacingConfig("AUTO_UPGRADE=\"1\"\nUPGRADE_TIMES=\"180 nonsense\"\n")
        check(try ScheduleSettings.readConfig(enabledText).autoUpgrade && shellSettings([enabledText])[0].autoUpgrade, "Switching upgrades on in the app lasts")
        let latin = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try (Data("# p".utf8) + Data([0xE5]) + Data(" Mac\nUPGRADE_HOUR=\"6\"\nAUTO_UPGRADE=\"1\"\n".utf8)).write(to: latin)
        defer { try? FileManager.default.removeItem(at: latin) }
        check((try? readConfigText(latin)).map { ScheduleSettings.readConfig($0).minutes } == [360], "A comment that is not UTF-8 does not stop the scheduler")
        object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        for (key, value) in ["scanMinutes": 45, "mode": "Weekly", "minutes": [180, 1440], "intervalHours": 3, "weekday": 8] as [String: Any] {
            var request = object
            request[key] = value
            let bytes = try JSONSerialization.data(withJSONObject: request)
            check(rejects { _ = try ScheduleSettings.decodeRequest(bytes) }, "A request with an invalid \(key) is still refused")
        }
        let outdated = Data(#"{"formulae":[{"name":"git","installed_versions":["2.50.0"],"current_version":"2.51.0","pinned":true}],"casks":[{"name":"postman","installed_versions":["12.33.3"],"current_version":"12.33.4"}]}"#.utf8)
        let updates = try BrewData.updates(outdated)
        check(updates.count == 2 && updates.first?.blocked == true, "Pinned packages remain visible")
        check(updates.last?.available == "12.33.4", "New cask version")
        check(try BrewData.updates(outdated, exclusions: ["postman"]).allSatisfy(\.blocked), "Exclusions remain visible")
        check(rejects { _ = try BrewData.updates(Data("{}".utf8)) }, "Malformed snapshot rejected")
        let pinned = updates[0], ready = updates[1]
        check(updatesHeadline([]) == "Alt er opdateret", "No updates")
        check(updatesHeadline([ready]) == "1 opdatering klar", "One update in the singular")
        check(updatesHeadline([ready, ready, ready]) == "3 opdateringer klar", "Several updates")
        check(updatesHeadline([pinned, ready]) == "1 opdatering klar", "Pinned packages are not counted")
        check(updatesHeadline([pinned]) == "Alt er opdateret", "Only pinned packages leave nothing to install")
        let catalog = Data(#"{"casks":[{"token":"postman","installed":"12.33.4","installed_time":1792717200,"artifacts":[{"app":["Postman.app"]}]},{"token":"rename","installed":"2","artifacts":[{"app":["Source.app",{"target":"Renamed.app"}]}]},{"token":"bad","artifacts":[{"app":["Bad.app",{"target":"../../Bad.app"}]}]}]}"#.utf8)
        let apps = try BrewData.apps(catalog)
        check(apps.count == 2, "Paths outside Applications rejected")
        check(apps.contains { $0.path == "/Applications/Renamed.app" }, "Artifact target respected")
        check(apps.first?.installedAt != nil, "Installation timestamp retained")
        let pkgCatalog = Data(#"{"casks":[{"token":"pkg-app","installed":"2","artifacts":[{"pkg":["Installer.pkg"]},{"uninstall":[{"quit":["com.example.app","com.example.app"]}]}]}]}"#.utf8)
        let pkgApps = try BrewData.apps(pkgCatalog, applicationURL: { _ in URL(fileURLWithPath: "/Applications/Pkg App.app") })
        check(pkgApps.count == 1 && pkgApps.first?.name == "Pkg App", "pkg casks resolve app identities without duplicates")
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let lock = work.appendingPathComponent("lock").path
        try withFileLock(lock) {
            let other = open(lock, O_RDWR)
            defer { close(other) }
            check(flock(other, LOCK_EX | LOCK_NB) != 0, "Concurrent worker excluded")
        }
        check(FileManager.default.fileExists(atPath: lock), "Lock inode is retained")
        check(try withFileLock(lock, nonblocking: true) { true } == true, "Lock released after completion")
        let event = OperationState(kind: "scan", started: morning, finished: afternoon, succeeded: false, message: "Offline")
        let eventFile = work.appendingPathComponent("event.json")
        try writeJSON(event, to: eventFile)
        check(try readOperation(eventFile).message == "Offline", "Operation state round trip")
        check(try runCommand("/bin/echo", ["safe argument"]) == "safe argument\n", "Process arguments preserved")
        check(rejects { _ = try runCommand("/usr/bin/false", []) }, "Process errors propagate")
        let prefix = work.appendingPathComponent("prefix")
        let source = prefix.appendingPathComponent("share/zsh/site-functions")
        let destination = work.appendingPathComponent("trusted")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let real = prefix.appendingPathComponent("real")
        let outside = work.appendingPathComponent("outside")
        try Data("#compdef demo\n".utf8).write(to: real)
        try Data("outside".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: source.appendingPathComponent("_demo"), withDestinationURL: real)
        try FileManager.default.createSymbolicLink(at: source.appendingPathComponent("_escape"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: source.appendingPathComponent("_missing"), withDestinationURL: prefix.appendingPathComponent("missing"))
        try FileManager.default.createSymbolicLink(at: destination.appendingPathComponent("_demo"), withDestinationURL: outside)
        try Data("stale".utf8).write(to: destination.appendingPathComponent("_stale"))
        let count = try copyCompletions(from: source, into: destination, prefix: prefix, owner: getuid(), group: getgid())
        check(count == 1, "Only valid completions are copied")
        check(try String(contentsOf: outside, encoding: .utf8) == "outside", "Destination symlink does not change its target")
        check(try FileManager.default.attributesOfItem(atPath: destination.appendingPathComponent("_demo").path)[.type] as? FileAttributeType == .typeRegular, "Snapshot contains regular files")
        check(!FileManager.default.fileExists(atPath: destination.appendingPathComponent("_stale").path), "Removed completions are pruned")
        check(!FileManager.default.fileExists(atPath: destination.appendingPathComponent("_escape").path), "Source symlinks cannot escape Homebrew")
        check(try FileManager.default.attributesOfItem(atPath: destination.appendingPathComponent("_demo").path)[.posixPermissions] as? Int == 0o644, "Copied completions are not writable by other users")
        let audit = try runCommand("/bin/zsh", ["-dfc", "fpath=(\"$1\" ${fpath:#/opt/homebrew/*}); autoload -Uz compaudit; _compdir='' compaudit", "brewau-test", destination.path])
        check(audit.isEmpty, "zsh compaudit accepts the completion snapshot")

        // --- run results from brewau-upgrade ------------------------------------------
        // A discovered App Management block is a block, not a job error: the job records no
        // failed step for it and exits 0.
        let blockedRun = Data(#"""
        {"upgraded":[{"name":"firefox","kind":"cask","version":"145.0","reason":"ok","installed":"[\"144.0\"]"}],
         "failed":[{"name":"kastruppro/tap/parallels","kind":"cask","version":"26.2.1","reason":"app-management","installed":"[\"26.1.0\"]"}],
         "blocked":[{"name":"kastruppro/tap/parallels","kind":"cask","version":"26.2.1","reason":"app-management","installed":"[\"26.1.0\"]"}],
         "errors":[],
         "finished":"2026-11-09T02:00:11Z","job":"upgrade","status":"blocked","reason":"app-management"}
        """#.utf8)
        let blocked = try RunResult.decode(blockedRun)
        check(blocked.job == "upgrade" && blocked.status == "blocked" && blocked.reason == "app-management", "Run result header read")
        check(blocked.hasErrorList && blocked.errors.isEmpty && !blocked.isFailure, "A discovered block records no failed step")
        check(blocked.finished == date("2026-11-09T02:00:11Z"), "Run result timestamp read")
        check(blocked.upgraded.map(\.name) == ["firefox"] && blocked.upgraded.first?.isCask == true, "Successful package kept next to the failure")
        check(blocked.appManagementBlocks.count == 1 && blocked.appManagementBlocks.first?.token == "parallels", "Block is attributed to the cask")
        check(blocked.otherFailures.isEmpty, "A newly blocked cask is not reported twice")
        check(blocked.danishHeadline == "1 app er blokeret af macOS", "A block is not presented as a plain failure")
        check(blocked.danishSummary { $0.token.capitalized } == "Parallels kunne ikke opdateres, fordi macOS App Management blokerer baggrundstjenesten. Opdater den manuelt (fx fra appen selv eller med brew upgrade --cask kastruppro/tap/parallels i Terminal), eller få IT til at installere brewau-MDM-profilen. Den springes over, indtil der kommer en nyere version.", "Block explains itself with the app's name")
        check(blocked.logSummary == "kastruppro/tap/parallels 26.2.1: blocked by macOS App Management, skipped until a newer version or a manual upgrade", "Log line names package and version in English")
        check(blocked.hasSomethingToReport, "A blocked run is reported")
        // App Management is granted to brewau.app; the menu bar app redoes refused protection.
        check(AppManagementGuide.instruction == "Slå brewau til under Anonymitet og sikkerhed › App-administration.", "Guide names the brewau app")
        check(!AppManagementGuide.settingsFallback.contains("brewau-agent"), "Fallback no longer sends the user to the agent binary")
        check(ProtectOutcome(exitCode: 0) == .protected && ProtectOutcome(exitCode: 3) == .refused, "Protect exit 0 and 3")
        check(ProtectOutcome(exitCode: 75) == .busy && ProtectOutcome(exitCode: 1) == .failed && ProtectOutcome(exitCode: 2) == .failed, "Busy and every other code")

        // The `unprotected` list: post-upgrade (deferred absent) and pre-upgrade (deferred true).
        let unprotectedRun = try RunResult.decode(Data(#"{"status":"ok","reason":"unprotected","errors":[],"failed":[],"blocked":[],"finished":"2026-11-25T12:00:00Z","job":"upgrade","upgraded":[{"kind":"cask","reason":"ok","name":"paseo","installed":"","version":"0.17.4"}],"unprotected":[{"kind":"cask","name":"paseo","version":"0.17.4","installed":"[\"0.17.4\"]","reason":"app-management","protection":"\/Applications\/Paseo.app\tpin"},{"kind":"cask","name":"kastruppro/tap/parallels","version":"26.2.1","installed":"[\"26.1.0\"]","reason":"app-management","protection":"\/Applications\/Parallels Desktop.app\tlock","deferred":true}]}"#.utf8))
        check(unprotectedRun.hasUnprotectedList && unprotectedRun.unprotected.map(\.token) == ["paseo", "parallels"], "Unprotected list is read")
        check(unprotectedRun.unprotected.map(\.deferred) == [false, true], "Deferred flag is read, absent means false")
        check(unprotectedRun.appManagementBlocks.isEmpty && unprotectedRun.protectionWarnings.count == 2, "Unprotected items are not blocks")
        check(!unprotectedRun.isFailure && unprotectedRun.danishHeadline == nil && unprotectedRun.danishSummary() == nil, "The live banner, not the result, reports them")
        check(unprotectedRun.logSummary == "paseo 0.17.4: up to date, but macOS App Management refused to let brewau protect it; kastruppro/tap/parallels 26.2.1: upgrade deferred until the app can be protected (macOS App Management)", "Log names both kinds")
        // With the list present, the version heuristic no longer turns a block into a warning.
        let newBlock = try RunResult.decode(Data(#"{"unprotected":[],"blocked":[{"version":"0.17.4","kind":"cask","reason":"app-management","name":"paseo","installed":"[\"0.17.4\"]"}],"job":"upgrade","status":"blocked","reason":"app-management"}"#.utf8))
        check(newBlock.appManagementBlocks.count == 1 && newBlock.protectionWarnings.isEmpty, "A new file's block stays a block")

        // The pending list is the live state; the result only adds the deferred flag.
        let pendingData = Data(#"{"items":[{"token":"paseo","version":"0.17.4","app":"/Applications/Paseo.app","operation":"pin","since":"2026-11-25T12:00:00Z"},{"token":"parallels","version":"26.2.1","app":"/tmp/evil.app","operation":"lock","since":"2026-11-25T12:00:00Z"},{"version":"1"},{"token":"paseo","version":"0.17.4"}]}"#.utf8)
        let pendingApps = UnprotectedApp.decodePending(pendingData)
        check(pendingApps?.map(\.token) == ["paseo", "parallels", "paseo"], "Pending items without a token are skipped")
        check(UnprotectedApp.decodePending(Data("nonsense".utf8)) == nil, "An unreadable pending file is nil")
        check(UnprotectedApp.decodePending(Data("{}".utf8)) == [], "An empty pending file is empty")
        let merged = UnprotectedApp.merge(pending: pendingApps, results: [unprotectedRun])
        check(merged == [UnprotectedApp(token: "paseo", version: "0.17.4"), UnprotectedApp(token: "parallels", version: "26.2.1", deferred: true)], "Merged, deduplicated, deferred from the result")
        check(UnprotectedApp.merge(pending: [], results: [unprotectedRun]).isEmpty, "Once protected, the stale result shows nothing")
        check(UnprotectedApp.merge(pending: nil, results: [unprotectedRun]).count == 2, "Without the pending file the result is used")

        // Notice text before and after the helper was refused.
        let names: (UnprotectedApp) -> String = { $0.token.capitalized }
        check(UnprotectedApp.danishNotice([], refused: true, displayName: names) == nil, "No apps, no notice")
        check(UnprotectedApp.danishNotice([merged[0]], refused: false, displayName: names) == "Paseo er opdateret, men endnu ikke beskyttet.", "Not yet tried")
        check(UnprotectedApp.danishNotice([merged[0]], refused: true, displayName: names) == "Paseo er opdateret, men ikke beskyttet: slå brewau til under App-administration.", "Refused, updated app")
        check(UnprotectedApp.danishNotice([merged[1]], refused: true, displayName: names) == "Parallels 26.2.1 venter på at blive beskyttet, før den kan opdateres: slå brewau til under App-administration.", "Refused, deferred upgrade")
        check(UnprotectedApp.danishNotice([merged[1]], refused: false, displayName: names) == "Parallels 26.2.1 venter på at blive beskyttet, før den kan opdateres.", "Deferred, not yet tried")

        // 0.10.1: brewau no longer pins; an old pin the daemon could not remove is an unpin item.
        let unpinData = Data(#"{"items":[{"token":"paseo","version":"0.18.0","app":"/Applications/Paseo.app","operation":"unpin","since":"2026-12-01T03:00:00Z"},{"token":"discord","version":"0.0.120","operation":"lock"},{"token":"discord","version":"0.0.120","operation":"unpin"},{"token":"spotify","version":"1.2","operation":"pin"},{"token":"docker-desktop","version":"4.50","operation":"wipe"}]}"#.utf8)
        let unpinPending = UnprotectedApp.decodePending(unpinData)
        check(unpinPending?.map(\.unpin) == [true, false, true, false, false], "Only 'unpin' is an unpin; pin, lock and unknown words stay as before")
        let unpinRun = try RunResult.decode(Data(#"{"status":"ok","reason":"unprotected","job":"upgrade","finished":"2026-12-01T03:00:00Z","unprotected":[{"kind":"cask","name":"paseo","version":"0.18.0","installed":"[\"0.17.4\"]","reason":"app-management","protection":"\/Applications\/Paseo.app\tunpin","deferred":true}]}"#.utf8))
        check(unpinRun.unprotected.first?.operation == "unpin" && unpinRun.unprotected.first?.deferred == true, "The result's protection field names the operation")
        let unpinMerged = UnprotectedApp.merge(pending: unpinPending, results: [unpinRun])
        check(unpinMerged.map(\.token) == ["paseo", "discord", "spotify", "docker-desktop"], "One entry per app and version")
        check(unpinMerged[0].unpin && unpinMerged[0].deferred && unpinMerged[1].unpin, "An unpin among an app's items decides its wording")
        check(UnprotectedApp.merge(pending: nil, results: [unpinRun]) == [UnprotectedApp(token: "paseo", version: "0.18.0", deferred: true, unpin: true)], "Without the pending file the result's operation is used")
        let oldPin = [unpinMerged[0]]
        check(UnprotectedApp.danishNotice(oldPin, refused: true, displayName: names) == "Paseo kan ikke opdateres, før brewau har fjernet sin gamle lås: slå brewau til under App-administration.", "Refused unpin holding back an upgrade")
        check(UnprotectedApp.danishNotice(oldPin, refused: false, displayName: names) == "Paseo kan ikke opdateres, før brewau har fjernet sin gamle lås.", "Deferred unpin, not yet tried")
        check(UnprotectedApp.danishNotice(oldPin, refused: false, running: true, displayName: names) == "Fjerner brewaus gamle lås fra Paseo…", "Unpin while the helper runs")
        let currentPin = [UnprotectedApp(token: "discord", version: "0.0.120", unpin: true)]
        check(UnprotectedApp.danishNotice(currentPin, refused: true, displayName: names) == "brewau kunne ikke fjerne sin gamle lås fra Discord: slå brewau til under App-administration.", "Refused unpin of an up-to-date app")
        check(UnprotectedApp.danishNotice(currentPin, refused: false, displayName: names) == "brewau fjerner sin gamle lås fra Discord.", "Unpin of an up-to-date app, not yet tried")
        check(UnprotectedApp.danishNotice([merged[0]], refused: false, running: true, displayName: names) == "Paseo er opdateret, men endnu ikke beskyttet.", "Lock items keep their wording while running")
        check(UnprotectedApp.danishTitle(oldPin) == "brewau skal fjerne en gammel lås" && UnprotectedApp.danishTitle(unpinMerged) == "Apps er ikke beskyttet", "Banner title")
        check(UnprotectedApp.danishAction(oldPin, running: false, waiting: false, refused: false) == "Fjern lås nu", "Unpin-only button")
        check(UnprotectedApp.danishAction(oldPin, running: true, waiting: false, refused: false) == "Fjerner lås…", "Unpin-only button while running")
        check(UnprotectedApp.danishAction(unpinMerged, running: false, waiting: false, refused: false) == "Beskyt nu" && UnprotectedApp.danishAction(unpinMerged, running: true, waiting: false, refused: false) == "Beskytter…", "Mixed queue keeps the protect labels")
        check(UnprotectedApp.danishAction(oldPin, running: false, waiting: true, refused: true) == "Venter på brewau…" && UnprotectedApp.danishAction(oldPin, running: false, waiting: false, refused: true) == "Prøv igen", "Waiting and retry labels")
        check(oldPin[0].danishRowLabel == "Venter på at brewaus gamle lås fjernes" && merged[1].danishRowLabel == "Venter på at blive beskyttet", "Update row label")
        check(oldPin[0].danishRefusedTitle("Paseo") == "brewau kunne ikke fjerne sin gamle lås fra Paseo" && merged[0].danishRefusedTitle("Paseo") == "Paseo kunne ikke beskyttes", "Notification title")
        var unpinTrigger = ProtectTrigger()
        check(unpinTrigger.shouldRun(pending: oldPin, finishedRuns: [nil, nil], busy: false), "The automatic trigger runs for unpin items")
        unpinTrigger.record(ProtectTrigger.key(pending: oldPin, finishedRuns: [nil, nil]), outcome: .refused)
        check(!unpinTrigger.shouldRun(pending: oldPin, finishedRuns: [nil, nil], busy: false), "and dedupes them like other items")

        // Automatic protection: once per state, never while busy, never without items.
        var trigger = ProtectTrigger()
        let finishedAt = [date("2026-11-25T12:00:00Z") as Date?, nil]
        let later = [date("2026-11-25T14:00:00Z") as Date?, nil]
        let start = date("2026-11-25T12:00:05Z")
        let firstKey = ProtectTrigger.key(pending: merged, finishedRuns: finishedAt)
        check(!trigger.shouldRun(pending: [], finishedRuns: finishedAt, busy: false, now: start), "Nothing pending, nothing to run")
        check(!trigger.shouldRun(pending: merged, finishedRuns: finishedAt, busy: true, now: start), "Not while a run is busy")
        check(trigger.shouldRun(pending: merged, finishedRuns: finishedAt, busy: false, now: start), "Runs on launch")
        // L1: the helper found the lock held (self-update, say) and ran nothing.
        trigger.record(firstKey, outcome: .busy, now: start)
        check(!trigger.shouldRun(pending: merged, finishedRuns: finishedAt, busy: false, now: start.addingTimeInterval(5)), "A busy answer is not retried on every poll")
        check(trigger.shouldRun(pending: merged, finishedRuns: finishedAt, busy: false, now: start.addingTimeInterval(ProtectTrigger.busyRetry)), "A busy answer keeps the same state eligible")
        for outcome in [ProtectOutcome.protected, .refused, .failed] {
            var done = ProtectTrigger()
            done.record(firstKey, outcome: outcome, now: start)
            check(!done.shouldRun(pending: merged, finishedRuns: finishedAt, busy: false, now: start.addingTimeInterval(3600)), "A completed attempt (\(outcome)) is not repeated")
            check(!done.shouldRun(pending: Array(merged.reversed()), finishedRuns: finishedAt, busy: false, now: start.addingTimeInterval(3600)), "Order does not count as a change")
            check(done.shouldRun(pending: merged, finishedRuns: later, busy: false, now: start), "Runs again after a finished run")
            check(done.shouldRun(pending: [merged[0]], finishedRuns: finishedAt, busy: false, now: start), "Runs again when the pending list changes")
        }
        trigger.record(firstKey, outcome: .refused, now: start.addingTimeInterval(40))
        check(!trigger.shouldRun(pending: merged, finishedRuns: finishedAt, busy: false, now: start.addingTimeInterval(80)), "A retry that completes is deduplicated")
        // Round 3: after that refusal the user grants access and clicks Prøv igen during a
        // self-update. The busy answer must not leave the refused state marked as done.
        trigger.record(firstKey, outcome: .busy, now: start.addingTimeInterval(100))
        check(!trigger.shouldRun(pending: merged, finishedRuns: finishedAt, busy: false, now: start.addingTimeInterval(110)), "The manual retry backs off while busy")
        check(trigger.shouldRun(pending: merged, finishedRuns: finishedAt, busy: false, now: start.addingTimeInterval(100 + ProtectTrigger.busyRetry)), "and then runs again for the refused state")

        // The protect child runs in its own session with default signals, and the agent waits
        // for it to exit, so the operation lock is held for the whole run.
        check(try runDetached("/bin/sh", ["-c", "exit 3"]) == 3, "Exit status is passed on")
        check(try runDetached("/bin/sh", ["-c", "kill -TERM $$"]) == 1, "A child killed by a signal counts as failed")
        check(try runDetached("/bin/sh", ["-c", #"[ "$(/bin/ps -o pgid= -p $$ | tr -d ' ')" = "$$" ] && [ "$PWD" = / ]"#]) == 0, "Child leads its own session and process group, in /")
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("brewau-detached-\(getpid())")
        try? FileManager.default.removeItem(at: marker)
        let begun = Date()
        check(try runDetached("/bin/sh", ["-c", "sleep 1; /usr/bin/touch '\(marker.path)'"]) == 0, "A slow child is waited for")
        check(Date().timeIntervalSince(begun) >= 0.9 && FileManager.default.fileExists(atPath: marker.path), "Only returns once the child has finished")
        try? FileManager.default.removeItem(at: marker)
        signal(SIGINT, SIG_IGN)
        check(try runDetached("/bin/sh", ["-c", "kill -INT $$; exit 0"]) == 1, "Ignored signals are reset to default in the child")
        signal(SIGINT, SIG_DFL)

        // --- sudo brewau self-update: the agent stays until brewau-setup has exited -----
        // Everything readable now, without waiting for the writer to close.
        func available(_ descriptor: Int32) -> String {
            var text = Data(), bytes = [UInt8](repeating: 0, count: 65536)
            var waiting = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            while poll(&waiting, 1, 100) > 0 {
                let count = read(descriptor, &bytes, bytes.count)
                guard count > 0 else { break }
                text.append(contentsOf: bytes[0..<count])
            }
            return String(decoding: text, as: UTF8.self)
        }
        func terminal() -> (screen: Int32, tty: Int32) {
            var screen: Int32 = -1, tty: Int32 = -1
            check(openpty(&screen, &tty, nil, nil, nil) == 0, "A test terminal")
            return (screen, tty)
        }
        let finishedMark = work.appendingPathComponent("self-update-finished")
        func finished() -> Bool {
            defer { try? FileManager.default.removeItem(at: finishedMark) }
            return FileManager.default.fileExists(atPath: finishedMark.path)
        }
        // Prints like brewau-setup, which also ends at the first write that fails.
        let steps = "set -e; for i in 1 2 3; do echo \"step $i\"; echo \"warning $i\" >&2; done; "

        let closed = terminal()
        close(closed.screen)
        let bashStatus = try runUninterrupted("/bin/bash", ["-c", steps + "touch '\(finishedMark.path)'"], output: closed.tty, errors: closed.tty)
        check(bashStatus == 0 && finished(), "A closed terminal does not stop brewau-setup half-way (\(bashStatus))")
        let rubyStatus = try runUninterrupted("/usr/bin/ruby", ["-e", "3.times { |i| puts i; $stdout.flush }; File.write('\(finishedMark.path)', '')"], output: closed.tty, errors: closed.tty)
        check(rubyStatus == 0 && finished(), "nor brew, which is Ruby (\(rubyStatus))")
        close(closed.tty)
        var gone: [Int32] = [-1, -1]
        check(pipe(&gone) == 0, "A test pipe")
        close(gone[0])
        let pipeStatus = try runUninterrupted("/bin/bash", ["-c", steps + "touch '\(finishedMark.path)'"], output: gone[1], errors: gone[1])
        check(pipeStatus == 0 && finished(), "nor does a reader that went away (\(pipeStatus))")
        close(gone[1])

        let window = terminal()
        check(try runUninterrupted("/bin/bash", ["-c", "[ -t 1 ] && [ -t 2 ] && " + steps], output: window.tty, errors: window.tty) == 0, "In a terminal the update still writes to one, for colors and progress")
        let shown = available(window.screen)
        check(shown == (1...3).map { "step \($0)\r\nwarning \($0)\r\n" }.joined(), "The output is shown as before, in order: \(shown.debugDescription)")
        var out: [Int32] = [-1, -1], err: [Int32] = [-1, -1]
        check(pipe(&out) == 0 && pipe(&err) == 0, "Two test pipes")
        check(try runUninterrupted("/bin/bash", ["-c", "[ ! -t 1 ] && " + steps + "exit 7"], output: out[1], errors: err[1]) == 7, "The exit status is passed on")
        let redirected = (available(out[0]), available(err[0]))
        check(redirected == ("step 1\nstep 2\nstep 3\n", "warning 1\nwarning 2\nwarning 3\n"), "Redirected output and errors stay apart: \(redirected)")

        // The child sends its parent what a terminal sends; this process is that parent.
        let interrupted = try runUninterrupted("/bin/bash", ["-c", "for s in HUP QUIT TSTP TTIN TTOU TERM INT; do kill -$s $PPID; done; sleep 0.5; touch '\(finishedMark.path)'"],
                                               output: out[1], errors: err[1])
        check(interrupted == 0 && finished(), "Ctrl-C, Ctrl-Z, a closed window and TERM do not end the agent before the update")
        let explained = available(err[0])
        check(explained == "\n" + selfUpdateInterruptNotice + "\n", "Ctrl-C is answered with one line: \(explained.debugDescription)")
        check(try runUninterrupted("/usr/bin/perl", ["-e", "exit scalar grep { ($SIG{$_} || '') eq 'IGNORE' } qw(INT TERM HUP QUIT TSTP TTIN TTOU PIPE)"], output: out[1], errors: err[1]) == 0,
              "The update itself runs with default signal handling")
        for signal in terminalSignals + [SIGPIPE] { Darwin.signal(signal, SIG_DFL) }
        for descriptor in [window.screen, window.tty] + out + err { close(descriptor) }

        let standingBlock = try RunResult.decode(Data(#"{"upgraded":[],"failed":[],"blocked":[{"name":"parallels","kind":"cask","version":"26.2.1","reason":"app-management","installed":"x"}],"errors":[],"finished":"2026-11-09T04:00:00Z","job":"upgrade","status":"blocked","reason":"app-management"}"#.utf8))
        check(!standingBlock.isFailure, "A standing block is not a failure")
        check(standingBlock.danishHeadline == "1 app er blokeret af macOS", "A standing block keeps its headline")

        let offline = try RunResult.decode(Data(#"{"upgraded":[],"failed":[],"blocked":[],"errors":[],"finished":"2026-11-09T06:00:00Z","job":"scan","status":"skipped","reason":"offline"}"#.utf8))
        check(offline.isOffline && !offline.isFailure, "An offline run is not a failure")
        check(offline.danishHeadline == "Sprunget over – ingen forbindelse", "Offline headline")
        check(offline.danishSummary() == "Ingen forbindelse til Homebrew. brewau prøver igen ved næste kørsel.", "Offline explains itself")
        check(offline.logSummary == "offline, nothing was changed", "Offline log line")

        let brewError = try RunResult.decode(Data(#"{"upgraded":[],"failed":[{"name":"ffmpeg","kind":"formula","version":"8.0","reason":"brew-error","installed":""}],"blocked":[],"errors":[{"stage":"upgrade","reason":"brew-error"}],"finished":"2026-11-09T07:00:00Z","job":"upgrade","status":"upgrade-failed","reason":"brew-error"}"#.utf8))
        check(brewError.isFailure && brewError.danishHeadline == "Opdateringen mislykkedes", "An ordinary failure is still a failure")
        check(brewError.danishSummary() == "ffmpeg kunne ikke opdateres, fordi Homebrew meldte en fejl. Se loggen for detaljer.", "Ordinary failure names the package")
        check(brewError.logSummary == "ffmpeg: brew-error", "Ordinary failure log line")

        let protectFailed = try RunResult.decode(Data(#"{"failed":[{"name":"vlc","kind":"cask","version":"4.0","reason":"protect-failed","installed":""}],"job":"upgrade","status":"upgrade-failed","reason":"protect-failed"}"#.utf8))
        check(protectFailed.danishSummary() == "vlc blev ikke opdateret, fordi appens filer i /Applications ikke kunne sikres. Se loggen for detaljer.", "Protection failure has its own wording")
        check(try RunResult.decode(Data(#"{"job":"scan","status":"update-failed","reason":"brew-error"}"#.utf8)).danishSummary() == "Homebrew kunne ikke opdatere sig selv. Se loggen for detaljer.", "A failure without packages falls back to its status")

        let twoBlocks = try RunResult.decode(Data(#"{"blocked":[{"name":"parallels","kind":"cask","version":"1","reason":"app-management","installed":""},{"name":"docker","kind":"cask","version":"2","reason":"app-management","installed":""}],"job":"upgrade","status":"blocked","reason":"app-management"}"#.utf8))
        check(twoBlocks.danishSummary()?.hasPrefix("parallels og docker kunne ikke opdateres") == true, "Several blocks are listed in one sentence")
        check(twoBlocks.danishSummary()?.contains("Opdater dem manuelt (fx fra apperne selv eller med brew upgrade --cask parallels docker i Terminal), eller få IT til at installere brewau-MDM-profilen. De springes over, indtil der kommer nyere versioner.") == true, "Several blocks share one way out")
        check(twoBlocks.danishSummary()?.contains("App-administration") == false, "A real block does not send the user to System Settings")
        check(twoBlocks.danishHeadline == "2 apps er blokeret af macOS", "Several blocks are counted")

        // Live result from 2026-11-25: Paseo was upgraded, only pinning it afterwards was refused.
        let pinRefused = try RunResult.decode(Data(#"{"status":"blocked","failed":[],"finished":"2026-11-25T10:42:39Z","errors":[],"upgraded":[{"kind":"cask","reason":"ok","name":"paseo","installed":"","version":"0.17.4"}],"reason":"app-management","blocked":[{"version":"0.17.4","kind":"cask","reason":"app-management","name":"paseo","installed":"[\"0.17.4\"]","protection":"\/Applications\/Paseo.app\tpin"}],"job":"upgrade"}"#.utf8))
        check(UnprotectedApp.merge(pending: nil, results: [pinRefused]).isEmpty, "An older result has no unprotected list")
        check(pinRefused.blocked.first?.installedVersions == ["0.17.4"], "JSON-encoded installed versions are read")
        check(pinRefused.appManagementBlocks.isEmpty && pinRefused.protectionWarnings.map(\.token) == ["paseo"], "An upgraded app is a protection warning, not a block")
        check(!pinRefused.isFailure && pinRefused.isBlockOnly && pinRefused.hasSomethingToReport, "A protection warning is reported, not as a failure")
        check(pinRefused.danishHeadline == "1 app kunne ikke beskyttes", "A protection warning is not counted as blocked")
        check(pinRefused.danishSummary { $0.token.capitalized } == "Paseo er opdateret, men brewau kunne ikke beskytte appen, fordi macOS App Management afviste baggrundstjenesten.", "Protection warning says the app was updated")
        check(pinRefused.logSummary == "paseo 0.17.4: up to date, but macOS App Management refused to let brewau protect it", "Protection warning log line")
        check(runNotice(job: "upgrade", succeeded: true, result: pinRefused) == .upgradeFinished, "The upgrade itself is still announced")
        // The same item as a literal array, and an up-to-date app that was not part of this run.
        let literalArray = try RunResult.decode(Data(#"{"blocked":[{"version":"0.17.4","kind":"cask","reason":"app-management","name":"paseo","installed":["0.17.4"]}],"job":"upgrade","status":"blocked","reason":"app-management"}"#.utf8))
        check(literalArray.protectionWarnings.count == 1 && literalArray.appManagementBlocks.isEmpty, "A literal installed array is read too")
        // A real block keeps the old version installed and stays a block, also beside a warning.
        let mixedBlock = try RunResult.decode(Data(#"{"upgraded":[{"name":"paseo","kind":"cask","version":"0.17.4","reason":"ok","installed":""}],"blocked":[{"version":"0.17.4","kind":"cask","reason":"app-management","name":"paseo","installed":"[\"0.17.3\"]"},{"version":"26.2.1","kind":"cask","reason":"app-management","name":"parallels","installed":"[\"26.1.0\"]"}],"job":"upgrade","status":"blocked","reason":"app-management"}"#.utf8))
        check(mixedBlock.protectionWarnings.map(\.token) == ["paseo"], "Upgraded in this run counts even if installed lags")
        check(mixedBlock.appManagementBlocks.map(\.token) == ["parallels"] && mixedBlock.danishHeadline == "1 app er blokeret af macOS", "Only real blocks are counted as blocked")
        check(mixedBlock.danishSummary()?.hasSuffix("paseo er opdateret, men brewau kunne ikke beskytte appen, fordi macOS App Management afviste baggrundstjenesten.") == true, "Block and warning are both explained")

        // Blocked packages are logged once per change, not on every refresh.
        var gate = ChangeGate()
        check(gate.changed(["paseo 0.17.4"]) && !gate.changed(["paseo 0.17.4"]), "An unchanged set is logged once")
        check(gate.changed([]) && gate.changed(["paseo 0.17.5"]), "Every change is logged")
        var emptyGate = ChangeGate()
        check(emptyGate.changed([]) && !emptyGate.changed([]), "An empty first set counts once")

        // Restart: a slow quit is waited on, forcing needs consent, a relaunch is not doubled.
        check(RestartTiming.step(elapsed: 20, terminated: false, forceAllowed: false, forced: false) == .wait, "A slow app is not given up on after 15 s")
        check(RestartTiming.step(elapsed: 179, terminated: false, forceAllowed: false, forced: false) == .wait, "Waits for minutes")
        check(RestartTiming.step(elapsed: 180, terminated: false, forceAllowed: false, forced: false) == .giveUp, "Gives up at the end")
        check(RestartTiming.step(elapsed: 90, terminated: true, forceAllowed: false, forced: false) == .reopen, "Reopens as soon as it quits")
        check(RestartTiming.step(elapsed: 14, terminated: false, forceAllowed: true, forced: false) == .wait, "No force before the grace period")
        check(RestartTiming.step(elapsed: 15, terminated: false, forceAllowed: true, forced: false) == .force, "Force after the grace period with consent")
        check(RestartTiming.step(elapsed: 16, terminated: false, forceAllowed: true, forced: true) == .wait, "Force is sent once")
        check(RestartTiming.step(elapsed: 200, terminated: false, forceAllowed: true, forced: true) == .giveUp, "A forced app that never quits is given up on")
        let paseoPath = "/Applications/Paseo.app"
        check(RestartTiming.shouldReopen(oldPID: 10, running: [(pid: 10, path: paseoPath), (pid: 11, path: "/Applications/Other.app"), (pid: 12, path: nil)], appPath: paseoPath), "Reopens when nothing else runs the app")
        check(!RestartTiming.shouldReopen(oldPID: 10, running: [(pid: 42, path: paseoPath)], appPath: paseoPath), "Does not reopen an app the user already started")

        // Files from an older brewau, or a half-written one, must not keep the GUI from starting.
        let sparse = try RunResult.decode(Data("{}".utf8))
        check(!sparse.isFailure && !sparse.hasSomethingToReport && sparse.danishSummary() == nil, "An empty result reports nothing")
        let wrongTypes = try RunResult.decode(Data(#"{"status":7,"blocked":"none","failed":[{"kind":"cask"},{"name":"ok","kind":"cask"}]}"#.utf8))
        check(wrongTypes.status.isEmpty && wrongTypes.blocked.isEmpty && wrongTypes.failed.map(\.name) == ["ok"], "Unexpected types are skipped, not fatal")
        check(rejects { _ = try RunResult.decode(Data("not json".utf8)) }, "Malformed result rejected")
        check(readRunResult(work.appendingPathComponent("absent.json")) == nil, "A missing result file is not an error")
        let resultFile = work.appendingPathComponent("last-result.json")
        try blockedRun.write(to: resultFile)
        check(readRunResult(resultFile)?.appManagementBlocks.count == 1, "Result files are read from disk")
        check(brewauLogLine("upgrade", "done", at: morning).hasSuffix(" [upgrade] done"), "Log lines carry the shell layer's job tag")
        check(brewauLogLine("scan", "x", at: morning).range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{4} ", options: .regularExpression) != nil, "Log stamp matches date +%Y-%m-%dT%H:%M:%S%z")

        // --- a result file cannot forge a log line or exhaust memory ------------------
        let forged = try RunResult.decode(Data(#"""
        {"failed":[{"name":"evil\n2026-11-09T03:00:00+0100 [upgrade] everything is up to date","kind":"cask","version":"1\u00072","reason":"brew-error","installed":""}],
         "blocked":[],"job":"upgrade","status":"upgrade\u2028-failed","reason":"brew-error"}
        """#.utf8))
        check(!forged.failed[0].name.contains("\n") && !forged.failed[0].version.contains("\u{07}"),
              "Control characters in a result are flattened at ingest")
        check(!forged.status.contains("\u{2028}"), "Line separators cannot split a status")
        check(brewauLogLine("upgrade", forged.logSummary, at: morning).components(separatedBy: "\n").count == 1,
              "A forged name cannot produce a second log line")
        check(brewauLogLine("up\ngrade", "x", at: morning).components(separatedBy: "\n").count == 1,
              "Nor can a forged job tag")
        check(brewauSingleLine(String(repeating: "a", count: 500), limit: 64).count == 65, "Long strings are capped")
        check(try RunResult.decode(Data(#"{"job":"upgrade","status":"ok","reason":"ok","upgraded":[]}"#.utf8)).upgraded.isEmpty, "Normal results still decode")
        let manyItems = "{\"job\":\"upgrade\",\"status\":\"ok\",\"reason\":\"ok\",\"upgraded\":["
            + (0..<600).map { "{\"name\":\"p\($0)\",\"kind\":\"cask\",\"version\":\"1\",\"reason\":\"ok\",\"installed\":\"\"}" }.joined(separator: ",") + "]}"
        check(try RunResult.decode(Data(manyItems.utf8)).upgraded.count == RunResult.itemLimit, "Item count is bounded")
        check(rejects { _ = try RunResult.decode(Data(repeating: 32, count: RunResult.sizeLimit + 1)) }, "Oversized results are refused")
        let oversized = work.appendingPathComponent("oversized.json")
        try Data(repeating: 0x20, count: RunResult.sizeLimit + 64).write(to: oversized)
        check(readRunResult(oversized) == nil, "An oversized result file is not loaded whole")

        // --- a result only explains the run that published it -------------------------
        let runStart = date("2026-11-09T05:00:00Z")
        let staleOffline = try RunResult.decode(Data(#"{"job":"scan","status":"skipped","reason":"offline","finished":"2026-11-09T04:00:00Z"}"#.utf8))
        check(correlatedResult(staleOffline, job: "scan", startedAt: runStart) == nil, "A result from an earlier run is not reused")
        check(correlatedResult(staleOffline, job: "scan", startedAt: date("2026-11-09T04:00:00Z")) != nil, "Its own run still matches it")
        // The shell layer truncates finished to whole seconds, so a sub-second run must match.
        check(correlatedResult(staleOffline, job: "scan", startedAt: date("2026-11-09T04:00:00Z").addingTimeInterval(0.8)) != nil,
              "A run shorter than a second still matches its result")
        check(correlatedResult(staleOffline, job: "upgrade", startedAt: date("2026-11-09T04:00:00Z")) == nil, "The other job's result does not match")
        check(correlatedResult(try RunResult.decode(Data(#"{"job":"scan","status":"skipped","reason":"offline"}"#.utf8)), job: "scan", startedAt: runStart) == nil,
              "A result without a timestamp cannot be correlated")
        // A crashed worker leaves no new result: the failure must be reported as a failure.
        check(runNotice(job: "scan", succeeded: false, result: correlatedResult(staleOffline, job: "scan", startedAt: runStart)) == .failure,
              "A stale offline result does not excuse a new failure")
        check(runNotice(job: "scan", succeeded: false, result: staleOffline) == .silent, "while its own offline run stays quiet")

        // --- the per-run channel leaves standing blocks to the per-package channel ----
        check(blocked.isBlockOnly && runNotice(job: "upgrade", succeeded: true, result: blocked) == .upgradeFinished,
              "The run that discovers a block reports the package it did upgrade, and nothing else")
        check(runNotice(job: "upgrade", succeeded: true, result: standingBlock) == .silent,
              "A standing block does not announce a finished upgrade")
        check(runNotice(job: "upgrade", succeeded: false, result: brewError) == .failure, "An unrelated failure is still notified")
        let mixed = try RunResult.decode(Data(#"{"upgraded":[],"failed":[{"name":"parallels","kind":"cask","version":"1","reason":"app-management","installed":""},{"name":"ffmpeg","kind":"formula","version":"8.0","reason":"brew-error","installed":""}],"blocked":[{"name":"parallels","kind":"cask","version":"1","reason":"app-management","installed":""}],"errors":[{"stage":"upgrade","reason":"brew-error"}],"job":"upgrade","status":"upgrade-failed","reason":"brew-error"}"#.utf8))
        check(!mixed.isBlockOnly && runNotice(job: "upgrade", succeeded: false, result: mixed) == .failure, "A failure next to a block is notified")
        check(mixed.danishSummary(includingBlocks: false) == "ffmpeg kunne ikke opdateres, fordi Homebrew meldte en fejl. Se loggen for detaljer.",
              "and its banner leaves the block to the block banner")
        check(mixed.danishSummary()?.contains("App Management") == true, "while the menu still explains both")
        let didUpgrade = try RunResult.decode(Data(#"{"upgraded":[{"name":"firefox","kind":"cask","version":"145.0","reason":"ok","installed":""}],"job":"upgrade","status":"ok","reason":"ok"}"#.utf8))
        check(runNotice(job: "upgrade", succeeded: true, result: didUpgrade) == .upgradeFinished, "A real upgrade is announced")
        check(runNotice(job: "upgrade", succeeded: true, result: sparse) == .silent, "An upgrade that installed nothing is not news")
        check(runNotice(job: "upgrade", succeeded: true, result: nil) == .upgradeFinished, "Without a result file the old behaviour stands")
        check(runNotice(job: "scan", succeeded: true, result: didUpgrade) == .updatesAvailable, "A finished scan reports what it found")
        check(runNotice(job: "scan", succeeded: true, result: offline) == .silent, "An offline scan reports nothing")

        // --- every failed step of a run is reported, also next to a standing block ---
        let standingItem = #"{"name":"parallels","kind":"cask","version":"26.2.1","reason":"app-management","installed":"x"}"#
        let formulaUpgraded = #"{"name":"tailscale","kind":"formula","version":"1.90","reason":"ok","installed":""}"#
        /// A result in the job's own shape: the first failed step decides status and reason.
        func run(_ errors: [(String, String)], upgraded: String = "", failed: String = "", blocked: String = "") throws -> RunResult {
            let steps = errors.map { #"{"stage":""# + $0.0 + #"","reason":""# + $0.1 + #""}"# }.joined(separator: ",")
            let status = errors.first.map { $0.0 + "-failed" } ?? (blocked.isEmpty ? "ok" : "blocked")
            let reason = errors.first?.1 ?? (blocked.isEmpty ? "ok" : "app-management")
            var json = #"{"upgraded":["# + upgraded + #"],"failed":["# + failed + #"],"#
            json += #""blocked":["# + blocked + #"],"errors":["# + steps + #"],"#
            json += #""finished":"2026-11-09T09:00:00Z","job":"upgrade","status":""# + status + #"","reason":""# + reason + #""}"#
            return try RunResult.decode(Data(json.utf8))
        }
        let restartBeside = try run([("restart", "brew-error")], upgraded: formulaUpgraded, blocked: standingItem)
        check(restartBeside.status == "restart-failed" && !restartBeside.isBlockOnly, "A failed step beside a block is not block-only")
        check(runNotice(job: "upgrade", succeeded: false, result: restartBeside) == .failure, "A failed service restart beside a block is notified")
        check(restartBeside.danishHeadline == "Opdateringen mislykkedes", "and keeps the failure headline")
        check(restartBeside.danishSummary { $0.token.capitalized } == "En systemtjeneste kunne ikke genstartes efter opdateringen. Se loggen for detaljer. Parallels kunne ikke opdateres, fordi macOS App Management blokerer baggrundstjenesten. Opdater den manuelt (fx fra appen selv eller med brew upgrade --cask parallels i Terminal), eller få IT til at installere brewau-MDM-profilen. Den springes over, indtil der kommer en nyere version.",
              "and is named before the block, which is still explained")
        check(restartBeside.danishSummary(includingBlocks: false) == "En systemtjeneste kunne ikke genstartes efter opdateringen. Se loggen for detaljer.",
              "while its banner leaves the block to the block banner")
        check(restartBeside.logSummary == "restart stage failed (brew-error); parallels 26.2.1: blocked by macOS App Management, skipped until a newer version or a manual upgrade",
              "and upgrade.log names the step in English")

        let protectBeside = try run([("protect", "protect-failed")], blocked: standingItem)
        check(runNotice(job: "upgrade", succeeded: false, result: protectBeside) == .failure, "A protection failure beside a block is notified")
        check(protectBeside.status == "protect-failed" && protectBeside.reason == "protect-failed", "with the reason the step reported")
        check(protectBeside.danishSummary(includingBlocks: false) == "Apps i /Applications kunne ikke sikres, så casks blev ikke opdateret. Se loggen for detaljer.", "and its own wording")
        // Several steps can fail independently in one run; all of them are named, in order.
        let pinAndUpgrade = try run([("pin", "brew-error"), ("upgrade", "brew-error")],
                                    failed: #"{"name":"ffmpeg","kind":"formula","version":"8.0","reason":"brew-error","installed":""}"#)
        check(pinAndUpgrade.status == "pin-failed", "The first failed step decides the status")
        check(pinAndUpgrade.errors.map(\.stage) == ["pin", "upgrade"], "and every step is kept in order")
        check(pinAndUpgrade.danishSummary() == "brewau kunne ikke bekræfte, at udelukkede pakker er fastlåst, og sprang formulae over. ffmpeg kunne ikke opdateres, fordi Homebrew meldte en fejl. Se loggen for detaljer.",
              "The pin failure is named next to the package the upgrade step could not install")
        check(pinAndUpgrade.logSummary == "pin stage failed (brew-error); ffmpeg: brew-error", "and the log names the step and the package it could not install")
        let everyStage = ["tap-check", "update", "protect", "pin", "outdated", "restart", "upgrade", "cleanup", "snapshot"]
        check(everyStage.allSatisfy { RunResult.danishStage($0) != RunResult.danishStage("unknown-stage") }, "Every stage the job records has its own wording")
        check(RunResult.danishStage("future").contains("future"), "and an unknown one still names itself")
        check(try run([("cleanup", "brew-error")]).danishSummary() == "Homebrews oprydning af hentede filer mislykkedes. Se loggen for detaljer.", "A failed cleanup is reported")
        check(try run([("tap-check", "brew-error")]).danishHeadline == "Opdateringen mislykkedes", "A refused tap check is a failed run")
        // A cask can be both blocked and left unprotected; the protection failure is its own.
        let blockedAndUnprotected = try run([("protect", "protect-failed")],
                                            failed: #"{"name":"parallels","kind":"cask","version":"26.2.1","reason":"protect-failed","installed":""}"#,
                                            blocked: standingItem)
        check(blockedAndUnprotected.otherFailures.count == 1, "A protection failure is not filtered out with the block of the same cask")
        check(blockedAndUnprotected.danishSummary()?.contains("ikke kunne sikres") == true, "and is explained")
        // Offline: the job stops before any step, and a standing block is still carried over.
        let offlineWithBlock = try RunResult.decode(Data((#"{"upgraded":[],"failed":[],"blocked":["# + standingItem + #"],"errors":[],"finished":"2026-11-09T09:00:00Z","job":"upgrade","status":"skipped","reason":"offline"}"#).utf8))
        check(!offlineWithBlock.isFailure && !offlineWithBlock.isBlockOnly, "An offline run is neither a failure nor block-only")
        check(runNotice(job: "upgrade", succeeded: true, result: offlineWithBlock) == .silent, "and is not notified")
        check(offlineWithBlock.danishSummary()?.hasPrefix("Ingen forbindelse") == true, "but still says why nothing happened")

        // --- result files from a brewau before this contract --------------------------
        // No step list: the status is the only signal, and that version published
        // upgrade-failed for the run that discovered a block.
        let legacyBlock = try RunResult.decode(Data((#"{"upgraded":[],"failed":[{"name":"parallels","kind":"cask","version":"26.2.1","reason":"app-management","installed":"x"}],"blocked":["# + standingItem + #"],"finished":"2026-11-09T02:00:00Z","job":"upgrade","status":"upgrade-failed","reason":"app-management"}"#).utf8))
        check(!legacyBlock.hasErrorList && legacyBlock.isBlockOnly, "An old discovered block is still block-only")
        check(runNotice(job: "upgrade", succeeded: false, result: legacyBlock) == .silent, "so its failed run raises no second banner")
        check(legacyBlock.danishHeadline == "1 app er blokeret af macOS", "and it is presented as blocked")
        let legacyRestart = try RunResult.decode(Data((#"{"upgraded":[],"failed":[],"blocked":["# + standingItem + #"],"finished":"2026-11-09T02:00:00Z","job":"upgrade","status":"restart-failed","reason":"app-management"}"#).utf8))
        check(!legacyRestart.isBlockOnly, "An old failure the block cannot explain is still a failure")
        check(runNotice(job: "upgrade", succeeded: false, result: legacyRestart) == .failure, "and is notified")
        check(legacyRestart.danishSummary(includingBlocks: false) == "En systemtjeneste kunne ikke genstartes efter opdateringen. Se loggen for detaljer.", "from its status alone")
        check(legacyRestart.logSummary.contains("status restart-failed"), "which upgrade.log records")

        // --- the step list is bounded and single-line like the other arrays ----------
        let manyErrors = #"{"job":"upgrade","status":"restart-failed","reason":"brew-error","errors":["#
            + (0..<600).map { _ in #"{"stage":"restart","reason":"brew-error"}"# }.joined(separator: ",") + "]}"
        check(try RunResult.decode(Data(manyErrors.utf8)).errors.count == RunResult.itemLimit, "The step count is bounded")
        let forgedStage = try RunResult.decode(Data(#"{"job":"upgrade","status":"restart-failed","reason":"brew-error","errors":[{"stage":"rest\nart","reason":"brew\u0007error"},{"reason":"brew-error"}]}"#.utf8))
        check(forgedStage.errors.count == 1 && !forgedStage.errors[0].stage.contains("\n"), "A step without a stage is skipped and control characters are flattened")
        check(brewauLogLine("upgrade", forgedStage.logSummary, at: morning).components(separatedBy: "\n").count == 1, "so a step cannot forge a log line")
        check(try RunResult.decode(Data(#"{"job":"upgrade","status":"ok","reason":"ok","errors":"none"}"#.utf8)).hasErrorList == false, "A step list of the wrong type is treated as absent")

        // --- a scheduler failure after a clean script is still reported ---------------
        // The script exits 0 for a block-only run; the privileged completions refresh that
        // follows it can still fail, and that is news the result cannot describe.
        check(standingBlock.hasErrorList && !standingBlock.explainsFailure, "A block-only result does not account for a failed run")
        check(runNotice(job: "upgrade", succeeded: false, result: standingBlock) == .failure,
              "so a scheduler failure after it is notified")
        check(standingBlock.danishSummary(includingBlocks: false) == nil,
              "with the scheduler's own message, not the block text")
        check(runHeadline(job: "upgrade", succeeded: false, result: standingBlock) == "Opdateringen mislykkedes",
              "and the menu says the run failed")
        check(runNotice(job: "upgrade", succeeded: false, result: blocked) == .failure, "The same holds for the run that discovered the block")
        // A result file from before the step list reported the discovering run as a failure.
        check(legacyBlock.isLegacyBlockOnly && legacyBlock.explainsFailure, "An old block-only result accounts for its failed run")
        check(runNotice(job: "upgrade", succeeded: false, result: legacyBlock) == .silent, "so it still raises no second banner")
        check(runHeadline(job: "upgrade", succeeded: false, result: legacyBlock) == "1 app er blokeret af macOS", "and still reads as blocked")
        check(runHeadline(job: "upgrade", succeeded: true, result: standingBlock) == "1 app er blokeret af macOS", "A successful block-only run reads as blocked")
        check(runHeadline(job: "upgrade", succeeded: false, result: restartBeside) == "Opdateringen mislykkedes", "A recorded failure keeps its headline")
        check(restartBeside.explainsFailure, "because the result accounts for it")
        check(runHeadline(job: "scan", succeeded: false, result: nil) == "Scanningen mislykkedes", "A failure without a result names the job")
        check(runHeadline(job: "upgrade", succeeded: true, result: didUpgrade) == nil, "A clean run needs no headline of its own")
        check(runHeadline(job: "scan", succeeded: false, result: offline) == "Sprunget over – ingen forbindelse", "An offline run stays a skip")
        check(runNotice(job: "scan", succeeded: false, result: offline) == .silent, "and is not notified")

        // --- a request that finds the operation lock busy -----------------------------
        let busyUpgrade = busyLogLine("upgrade"), busyScan = busyLogLine("scan")
        check(busyUpgrade?.hasSuffix(" [upgrade] not started: another brewau job is already running") == true, "A manual upgrade that cannot start is logged")
        check(busyScan?.contains(" [scan] not started: ") == true, "and so is a manual scan")
        check(busyLogLine("scheduled") == nil, "The every-minute scheduler stays silent")

        // --- a one-shot notification survives a permission granted later -------------
        var ledger = OneShotNotice()
        let blockKey = "blocked-parallels-26.2.1"
        check(ledger.shouldSubmit(blockKey, delivered: false), "A new block is submitted")
        check(!ledger.shouldSubmit(blockKey, delivered: false), "but not twice while the first submission runs")
        check(!ledger.finish(blockKey, delivered: false), "A refused delivery is not remembered")
        check(ledger.shouldSubmit(blockKey, delivered: false), "so it is tried again once permission is granted")
        check(ledger.finish(blockKey, delivered: true), "A delivered banner is remembered")
        check(!ledger.shouldSubmit(blockKey, delivered: true), "and never repeats")
        check(ledger.inFlight.isEmpty, "No key is left in flight")
        print("\(checks) native checks passed")
    }
}
