import Foundation
import SwiftUI
import Supabase

// A timestamp is encoded as an integer so PostgREST and the local JSON store
// use the same representation, independently of SDK date-format settings.
struct ReadingLog: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var item: UUID
    var title: String
    var journey: Int = 1
    var timestamp: Int64 = Int64(Date().timeIntervalSince1970)
    var seconds = 0
    var startPage: Int?; var endPage: Int?
    var startChapter: Int?; var endChapter: Int?
    var notes = ""
    var finished = false
    var date: Date {
        get { Date(timeIntervalSince1970: Double(timestamp)) }
        set { timestamp = Int64(newValue.timeIntervalSince1970) }
    }
    // Page positions are boundaries, not inclusive page labels.
    var pages: Int { max(0, (endPage ?? 0) - (startPage ?? endPage ?? 0)) }
    var isValid: Bool {
        let positions = [startPage,endPage,startChapter,endChapter].compactMap{$0}
        return !title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && title.unicodeScalars.count <= 2000 && (1...100000).contains(journey)
            && (0...31_536_000).contains(seconds) && timestamp >= 0
            && timestamp <= Int64(Date().timeIntervalSince1970) + 300
            && positions.allSatisfy{(0...1_000_000).contains($0)}
            && (startPage ?? 0) <= (endPage ?? Int.max)
            && (startChapter ?? 0) <= (endChapter ?? Int.max)
            && notes.unicodeScalars.count <= 10000 && notes.utf8.count <= 40000
            && !title.utf8.contains(0) && !notes.utf8.contains(0)
            && (seconds > 0 || endPage != nil || endChapter != nil || finished)
    }
}
struct ReadingTimerState: Codable, Equatable, Sendable {
    var log: ReadingLog
    var runningSince: Date? = Date()
    func elapsed(_ now: Date = Date()) -> Int {
        min(31_536_000,log.seconds + Int(max(0,min(31_536_000,runningSince.map{now.timeIntervalSince($0)} ?? 0))))
    }
    mutating func pause(at now: Date = Date()) { log.seconds = elapsed(now); runningSince = nil }
    mutating func resume(at now: Date = Date()) { if runningSince == nil { runningSince = now } }
}
struct ReadingRecord: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var revision: Int64 = 0
    var deleted = false
    var log: ReadingLog
}
struct ReadingPending: Codable, Identifiable, Equatable, Sendable {
    var id = UUID() // immutable operation UUID once a send has been attempted
    var record: ReadingRecord
    var attempted = false
    var conflicted = false
    var followUp: ReadingRecord? // further local edits made while a response is outstanding
    var generation = UUID() // changes whenever the visible draft changes
    var visible: ReadingRecord { followUp ?? record }
}
struct ReadingMutationResult: Codable, Sendable {
    let outcome: String
    let record: ReadingRecord?
    let applied_revision: Int64?
}
struct ReadingEditorRequest: Identifiable {
    var id: UUID { log.id }
    let log: ReadingLog
    let revision: Int64
    let generation: UUID?
    let existing: Bool
    let finishTimer: Bool
}
struct ReadingTotals: Codable, Equatable, Sendable {
    var pages = 0
    var chapters = 0
}
// Edition defaults are shared catalog facts; overrides belong to one collection copy.
struct EditionTOCItem: Codable, Equatable, Sendable {
    var title: String?; var label: String?; var level: Int?; var pagenum: String?
}
struct EditionMetadata: Codable, Equatable, Sendable {
    var isbn: String?
    var found = false
    var title: String?
    var page_count: Int?
    var chapter_count: Int?
    var table_of_contents: [EditionTOCItem]?
    var open_library_edition_id: String?
    var publisher: String?
    var publication_date: String?
    var physical_format: String?
    var metadata_source: String?
    var metadata_updated_at: String?
    var cache_fresh: Bool?
    var defaults: ReadingTotals {
        ReadingTotals(pages: page_count.flatMap{ (1...100000).contains($0) ? $0 : nil } ?? 0,
                      chapters: chapter_count.flatMap{ (1...10000).contains($0) ? $0 : nil } ?? 0)
    }
}
struct ReadingTotalsOverride: Codable, Equatable, Sendable {
    var pages: Int?
    var chapters: Int?
    var valid: Bool { (pages.map{(1...100000).contains($0)} ?? true) && (chapters.map{(1...10000).contains($0)} ?? true) }
    func effective(_ edition: EditionMetadata?) -> ReadingTotals {
        ReadingTotals(pages:pages ?? edition?.defaults.pages ?? 0, chapters:chapters ?? edition?.defaults.chapters ?? 0)
    }
    init(pages:Int?=nil, chapters:Int?=nil){self.pages=pages;self.chapters=chapters}
    init(_ old:ReadingTotals){pages=old.pages>0 ? old.pages:nil;chapters=old.chapters>0 ? old.chapters:nil}
}
struct EditionTotalsRow: Codable, Equatable, Sendable {
    var item: UUID
    var revision: Int64
    var overrides: ReadingTotalsOverride
    var isbn: String?
    var edition: EditionMetadata
}
struct ReadingTotalsPending: Codable, Equatable, Identifiable, Sendable {
    var id=UUID()
    var item: UUID
    var overrides: ReadingTotalsOverride
    var baseRevision: Int64?
    var attempted=false
    var conflicted=false
}
struct ReadingTotalsResult: Codable, Sendable {
    var outcome: String
    var row: EditionTotalsRow?
    var applied_revision: Int64?
}
private struct ReadingTotalsRPC: Encodable, Sendable {
    let p_expected_user: UUID; let p_item_id: UUID; let p_operation_id: UUID
    let p_revision: Int64; let p_overrides: ReadingTotalsOverride
}
struct ReadingGoals: Codable, Equatable, Sendable {
    var minutes = 0
    var pages = 0
    var annual = 0
}
enum ReadingMetrics {
    static func sorted(_ logs:[ReadingLog]) -> [ReadingLog] {
        logs.sorted { $0.timestamp == $1.timestamp ? $0.id.uuidString > $1.id.uuidString : $0.timestamp > $1.timestamp }
    }
    static func current(_ logs:[ReadingLog], item:UUID) -> [ReadingLog] {
        let matching = logs.filter{$0.item == item}
        let latest = matching.map(\.journey).max() ?? 1
        return sorted(matching.filter{$0.journey == latest})
    }
    static func speed(_ logs:[ReadingLog]) -> Double? {
        let measured = logs.filter{$0.pages > 0 && $0.seconds > 0}
        let seconds = measured.reduce(0){$0+$1.seconds}
        guard seconds > 0 else { return nil }
        return Double(measured.reduce(0){$0+$1.pages})*3600/Double(seconds)
    }
    static func progress(_ logs:[ReadingLog], totals:ReadingTotals) -> Double? {
        if logs.contains(where:{$0.finished}) { return 1 }
        if totals.pages > 0, let page = logs.compactMap(\.endPage).first { return min(1,Double(page)/Double(totals.pages)) }
        if totals.chapters > 0, let chapter = logs.compactMap(\.endChapter).first { return min(1,Double(chapter)/Double(totals.chapters)) }
        return nil
    }
    static func streak(_ logs:[ReadingLog], now:Date = Date(), calendar:Calendar = .current) -> Int {
        let days = Set(logs.map{calendar.startOfDay(for:$0.date)})
        var day = calendar.startOfDay(for:now); var count = 0
        if !days.contains(day) { day = calendar.date(byAdding:.day,value:-1,to:day) ?? day }
        while days.contains(day) {
            count += 1
            guard let prev = calendar.date(byAdding:.day,value:-1,to:day), prev < day else { break }
            day = prev
        }
        return count
    }
    static func completed(_ logs:[ReadingLog], now:Date = Date(), calendar:Calendar = .current) -> Int {
        let journeys = Dictionary(grouping:logs.filter(\.finished),by:{"\($0.item)-\($0.journey)"})
        return journeys.values.compactMap{$0.map(\.date).min()}.filter{calendar.isDate($0,equalTo:now,toGranularity:.year)}.count
    }
}
private struct ReadingDisk: Codable {
    var records: [ReadingRecord] = []
    var pending: [ReadingPending] = []
    var timer: ReadingTimerState?
    // Legacy v0.5.9 local totals remain readable; migrate one item at a time only
    // after the server confirms it belongs to this account.
    var totals: [UUID:ReadingTotals] = [:]
    var editionRows: [UUID:EditionTotalsRow]?
    var localEditions: [UUID:EditionMetadata]?
    var totalsQueue: [UUID:ReadingTotalsPending]?
    var goals = ReadingGoals()
    var lastSync: Date?
}
private struct ReadingAccountRPC: Encodable, Sendable { let p_expected_user: UUID }
private struct ReadingMutationRPC: Encodable, Sendable {
    let p_expected_user: UUID; let p_operation_id: UUID; let p_record: ReadingRecord
}
enum ReadingTrackerError: LocalizedError {
    case storage, active, stale, invalid, attempted, busy, missing, deleted, noConflict, conflicted, account, missingBook
    var errorDescription: String? {
        switch self {
        case .storage: "Reading history could not be opened. Existing files have not been replaced."
        case .active: "Finish or discard your active reading timer first."
        case .stale: "This session changed while the editor was open. Close and reopen it."
        case .invalid: "Enter a valid time or progress range."
        case .attempted: "This operation may already have reached the cloud. Retry synchronization before canceling it."
        case .busy: "Reading history is synchronizing. Try again shortly."
        case .missing: "The reading session could not be found."
        case .deleted: "This session was deleted. Create a new session if you want to log it again."
        case .noConflict: "Refresh reading history before resolving this conflict."
        case .conflicted: "Resolve this session’s conflict in Reading or Sync before editing it again."
        case .account: "The active account changed. Reopen Reading."
        case .missingBook: "Import this local-only book using Sync before uploading its reading history."
        }
    }
}
@MainActor final class ReadingTracker: ObservableObject {
    static let shared = ReadingTracker()
    @Published private var disks: [String:ReadingDisk] = [:]
    @Published private(set) var errors: [String:String] = [:]
    @Published private(set) var busy: Set<String> = []
    @Published private(set) var totalsErrors: [String:String] = [:]
    private func path(_ scope: LibraryScope) -> URL { scope.directory.appendingPathComponent("ReadingTracker-v1.json") }
    func load(_ scope: LibraryScope) {
        guard disks[scope.key] == nil else { return }
        do {
            let url = path(scope)
            let d = FileManager.default.fileExists(atPath:url.path) ? try JSONDecoder().decode(ReadingDisk.self,from:Data(contentsOf:url)) : ReadingDisk()
            guard Set(d.records.map(\.id)).count == d.records.count, Set(d.pending.map{$0.record.id}).count == d.pending.count else { throw ReadingTrackerError.storage }
            disks[scope.key] = d
        } catch { errors[scope.key] = error.localizedDescription }
    }
    private func commit(_ d: ReadingDisk, _ scope: LibraryScope) throws {
        try FileManager.default.createDirectory(at:scope.directory,withIntermediateDirectories:true)
        try JSONEncoder().encode(d).write(to:path(scope),options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        disks[scope.key] = d
    }
    private func disk(_ scope: LibraryScope) throws -> ReadingDisk {
        load(scope); guard let d = disks[scope.key] else { throw ReadingTrackerError.storage }; return d
    }
    func logs(_ scope: LibraryScope) -> [ReadingLog] {
        guard let d = disks[scope.key] else { return [] }
        var merged = Dictionary(uniqueKeysWithValues:d.records.map{($0.id,$0)})
        for p in d.pending { merged[p.record.id] = p.visible }
        return ReadingMetrics.sorted(merged.values.filter{ !$0.deleted }.map(\.log))
    }
    func timer(_ scope: LibraryScope) -> ReadingTimerState? { disks[scope.key]?.timer }
    func pending(_ scope: LibraryScope) -> Int { disks[scope.key]?.pending.count ?? 0 }
    func pendingChanges(_ scope: LibraryScope) -> [ReadingPending] { disks[scope.key]?.pending ?? [] }
    func lastSync(_ scope: LibraryScope) -> Date? { disks[scope.key]?.lastSync }
    func journey(_ item: UUID, _ scope: LibraryScope) -> Int { logs(scope).filter{$0.item == item}.map(\.journey).max() ?? 1 }
    func edition(_ item:UUID,_ scope:LibraryScope) -> EditionMetadata? {
        guard let d=disks[scope.key] else{return nil}
        let remote=d.editionRows?[item]?.edition, local=d.localEditions?[item]
        // Prefer the synchronized edition. A fresh local lookup for the same ISBN
        // can fill fields until the next server snapshot arrives.
        if var remote {
            if let local, remote.isbn == local.isbn {
                remote.page_count=remote.page_count ?? local.page_count
                remote.chapter_count=remote.chapter_count ?? local.chapter_count
                remote.publisher=remote.publisher ?? local.publisher
                remote.publication_date=remote.publication_date ?? local.publication_date
                remote.physical_format=remote.physical_format ?? local.physical_format
                remote.open_library_edition_id=remote.open_library_edition_id ?? local.open_library_edition_id
                remote.table_of_contents=remote.table_of_contents ?? local.table_of_contents
                remote.metadata_source=remote.metadata_source ?? local.metadata_source
                remote.metadata_updated_at=remote.metadata_updated_at ?? local.metadata_updated_at
                remote.found=remote.found || local.found
            }
            return remote
        }
        return local
    }
    // Views with a live Book use its current ISBN, so an optimistic ISBN edit
    // cannot display the previous edition's defaults while waiting for sync.
    func edition(_ item:UUID,_ scope:LibraryScope,isbn:String?)->EditionMetadata? {
        let expected=EditionISBN.canonical(isbn)
        if let remote=edition(item,scope),remote.isbn==expected{return remote}
        if let local=disks[scope.key]?.localEditions?[item],local.isbn==expected{return local}
        return nil
    }
    func totals(_ item:UUID,_ scope:LibraryScope,isbn:String?)->ReadingTotals {
        overrideTotals(item,scope).effective(edition(item,scope,isbn:isbn))
    }
    func remoteTotals(_ item:UUID,_ scope:LibraryScope)->EditionTotalsRow? {disks[scope.key]?.editionRows?[item]}
    func pendingTotals(_ scope:LibraryScope)->[ReadingTotalsPending] {(disks[scope.key]?.totalsQueue ?? [:]).values.sorted{$0.item.uuidString<$1.item.uuidString}}
    func overrideTotals(_ item:UUID,_ scope:LibraryScope)->ReadingTotalsOverride {
        guard let d=disks[scope.key] else{return ReadingTotalsOverride()}
        if let p=d.totalsQueue?[item]{return p.overrides}
        // Before the first cloud snapshot, retain local manual values.
        if let old=d.totals[item]{return ReadingTotalsOverride(old)}
        return d.editionRows?[item]?.overrides ?? ReadingTotalsOverride()
    }
    func totals(_ item:UUID,_ scope:LibraryScope) -> ReadingTotals { overrideTotals(item,scope).effective(edition(item,scope)) }
    func recordEdition(_ metadata:EditionMetadata,item:UUID,scope:LibraryScope)throws {
        var d=try disk(scope)
        if let user=scope.userID {try checkAccount(user)}
        var map=d.localEditions ?? [:];map[item]=metadata;d.localEditions=map
        try commit(d,scope)
    }
    func setTotals(_ totals:ReadingTotals,item:UUID,scope:LibraryScope) throws {
        guard (0...100000).contains(totals.pages),(0...10000).contains(totals.chapters) else { throw ReadingTrackerError.invalid }
        try setOverrides(ReadingTotalsOverride(totals),item:item,scope:scope)
    }
    func setOverrides(_ values:ReadingTotalsOverride,item:UUID,scope:LibraryScope)throws {
        guard values.valid else{throw ReadingTrackerError.invalid}
        var d=try disk(scope)
        if let user=scope.userID {
            try checkAccount(user)
            var queue=d.totalsQueue ?? [:]
            if let prior=queue[item] {
                guard !prior.conflicted else{throw ReadingTrackerError.conflicted}
                guard !prior.attempted else{throw ReadingTrackerError.attempted}
            }
            let remote=d.editionRows?[item]
            let revision=queue[item]?.baseRevision ?? remote?.revision
            if queue[item] == nil && d.totals[item] == nil && remote?.overrides == values {return}
            if let remote,remote.overrides==values,queue[item]?.attempted != true {queue.removeValue(forKey:item)}
            else {queue[item]=ReadingTotalsPending(item:item,overrides:values,baseRevision:revision)}
            d.totalsQueue=queue;d.totals.removeValue(forKey:item)
        }else{
            d.totals[item]=ReadingTotals(pages:values.pages ?? 0,chapters:values.chapters ?? 0)
        }
        try commit(d,scope)
    }
    func resolveTotals(_ item:UUID,keepLocal:Bool,scope:LibraryScope)throws {
        guard let user=scope.userID else{throw ReadingTrackerError.account};try checkAccount(user)
        guard !busy.contains(scope.key) else{throw ReadingTrackerError.busy}
        var d=try disk(scope);var queue=d.totalsQueue ?? [:]
        guard let p=queue[item],p.conflicted else{throw ReadingTrackerError.noConflict}
        if keepLocal {
            guard let row=d.editionRows?[item] else{throw ReadingTrackerError.missingBook}
            queue[item]=ReadingTotalsPending(item:item,overrides:p.overrides,baseRevision:row.revision)
        } else {queue.removeValue(forKey:item)}
        d.totalsQueue=queue;try commit(d,scope)
    }
    func cancelTotals(_ item:UUID,scope:LibraryScope)throws {
        guard let user=scope.userID else{throw ReadingTrackerError.account};try checkAccount(user)
        guard !busy.contains(scope.key) else{throw ReadingTrackerError.busy}
        var d=try disk(scope);var queue=d.totalsQueue ?? [:]
        guard let p=queue[item],!p.conflicted else{throw ReadingTrackerError.noConflict}
        guard !p.attempted else{throw ReadingTrackerError.attempted}
        queue.removeValue(forKey:item);d.totalsQueue=queue;try commit(d,scope)
    }
    func goals(_ scope:LibraryScope) -> ReadingGoals { disks[scope.key]?.goals ?? ReadingGoals() }
    func setGoals(_ goals:ReadingGoals,_ scope:LibraryScope) throws {
        guard (0...1440).contains(goals.minutes),(0...10000).contains(goals.pages),(0...10000).contains(goals.annual) else { throw ReadingTrackerError.invalid }
        var d = try disk(scope); d.goals = goals; try commit(d,scope)
    }
    func revision(_ id:UUID,_ scope:LibraryScope) -> Int64 { disks[scope.key]?.records.first{$0.id == id}?.revision ?? 0 }
    func remoteRecord(_ id:UUID,_ scope:LibraryScope) -> ReadingRecord? { disks[scope.key]?.records.first{$0.id == id} }
    func isConflict(_ p:ReadingPending,_ scope:LibraryScope) -> Bool { p.conflicted }
    func request(_ log:ReadingLog, _ scope:LibraryScope, finishTimer:Bool = false) -> ReadingEditorRequest {
        let p = disks[scope.key]?.pending.first{$0.record.id == log.id}
        let r = remoteRecord(log.id,scope)
        return ReadingEditorRequest(log:log,revision:r?.revision ?? 0,generation:p?.generation,existing:r != nil || p != nil,finishTimer:finishTimer)
    }
    func progress(item:UUID,scope:LibraryScope,isbn:String?)->Double? {
        ReadingMetrics.progress(ReadingMetrics.current(logs(scope),item:item),totals:totals(item,scope,isbn:isbn))
    }
    func progress(item:UUID, scope:LibraryScope) -> Double? {
        ReadingMetrics.progress(ReadingMetrics.current(logs(scope),item:item),totals:totals(item,scope))
    }
    func newLog(item:UUID,title:String,scope:LibraryScope,reread:Bool = false) -> ReadingLog {
        let current = ReadingMetrics.current(logs(scope),item:item)
        let number = journey(item,scope) + (reread && !current.isEmpty ? 1 : 0)
        var log = ReadingLog(item:item,title:title,journey:number)
        if !reread { log.startPage = current.compactMap(\.endPage).first; log.startChapter = current.compactMap(\.endChapter).first }
        return log
    }
    func start(_ log: ReadingLog, _ scope: LibraryScope) throws {
        var d = try disk(scope); guard d.timer == nil else { throw ReadingTrackerError.active }
        guard !log.title.isEmpty, log.seconds == 0 else { throw ReadingTrackerError.invalid }
        // Only one running timer on this device. Switching accounts pauses the old scope.
        for key in disks.keys where key != scope.key {
            guard disks[key]?.timer?.runningSince == nil else { throw ReadingTrackerError.active }
        }
        d.timer = ReadingTimerState(log:log); try commit(d,scope)
    }
    func toggle(_ scope: LibraryScope) throws {
        var d = try disk(scope); guard var t = d.timer else { return }
        if t.runningSince != nil { t.pause() } else {
            for key in disks.keys where key != scope.key { guard disks[key]?.timer?.runningSince == nil else { throw ReadingTrackerError.active } }
            t.resume()
        }; d.timer = t; try commit(d,scope)
    }
    func pauseForScopeExit(_ scope:LibraryScope) {
        if timer(scope)?.runningSince != nil { do { try toggle(scope) } catch { errors[scope.key] = error.localizedDescription } }
    }
    func discard(_ scope: LibraryScope) throws { var d = try disk(scope); d.timer = nil; try commit(d,scope) }
    func save(_ log: ReadingLog, request:ReadingEditorRequest, deleted:Bool = false, scope:LibraryScope) throws {
        var d = try disk(scope)
        guard deleted || log.isValid else { throw ReadingTrackerError.invalid }
        guard log.id == request.log.id, log.item == request.log.item else { throw ReadingTrackerError.stale }
        if request.finishTimer {
            guard !deleted, d.timer?.log.id == log.id, d.timer?.runningSince == nil else { throw ReadingTrackerError.stale }
        }
        let base = d.records.first{$0.id == log.id}
        let prior = d.pending.first{$0.record.id == log.id}
        guard prior?.conflicted != true else { throw ReadingTrackerError.conflicted }
        guard base?.deleted != true else { throw ReadingTrackerError.deleted }
        // An editor captures both the cloud revision and local pending generation at opening.
        // If the exact pending edit has just been acknowledged while the editor was open,
        // accept it only when the acknowledged content is identical to the opening draft.
        let identicalAcknowledgment = request.generation != nil && prior == nil && base?.log == request.log && base?.deleted == false
        guard identicalAcknowledgment || ((base?.revision ?? 0) == request.revision && prior?.generation == request.generation) else { throw ReadingTrackerError.stale }
        guard !deleted || base != nil || prior != nil else { throw ReadingTrackerError.missing }
        if let existing = prior?.visible.log ?? base?.log { guard existing.item == log.item else { throw ReadingTrackerError.stale } }
        var r = ReadingRecord(id:log.id,revision:base?.revision ?? 0,deleted:deleted,log:log)
        if scope.userID == nil {
            d.records.removeAll{$0.id == r.id}
            if !deleted { r.revision += 1; d.records.append(r) }
        } else if var p = prior, p.attempted {
            // Do not modify the original request UUID or payload: its response may be lost.
            // The newest draft stays visible and durable until the first request is resolved.
            p.followUp = r; p.generation = UUID()
            d.pending.removeAll{$0.record.id == r.id}; d.pending.append(p)
        } else {
            d.pending.removeAll{$0.record.id == r.id}
            // A never-sent new session can be deleted entirely locally.
            if !(deleted && base == nil) { d.pending.append(ReadingPending(record:r)) }
        }
        if request.finishTimer { d.timer = nil }; try commit(d,scope)
    }
    func cancelUnsent(_ operation:UUID, scope:LibraryScope) throws {
        var d = try disk(scope)
        guard let p = d.pending.first(where:{$0.id == operation}) else { throw ReadingTrackerError.missing }
        guard !p.attempted, !p.conflicted else { throw ReadingTrackerError.attempted }
        d.pending.removeAll{$0.id == operation}; try commit(d,scope)
    }
    func resolve(_ operation: UUID, keepLocal:Bool, scope: LibraryScope) throws {
        guard !busy.contains(scope.key) else { throw ReadingTrackerError.busy }
        var d = try disk(scope)
        guard let p = d.pending.first(where:{$0.id == operation}), p.conflicted else { throw ReadingTrackerError.noConflict }
        d.pending.removeAll{$0.id == operation}
        if keepLocal {
            guard let remote = d.records.first(where:{$0.id == p.record.id}), !remote.deleted else { throw ReadingTrackerError.deleted }
            var updated = p.visible; updated.revision = remote.revision
            d.pending.append(ReadingPending(record:updated))
        }
        try commit(d,scope)
    }
    func recoverAsNew(_ operation:UUID, scope:LibraryScope) throws {
        guard !busy.contains(scope.key) else { throw ReadingTrackerError.busy }
        var d = try disk(scope)
        guard let p = d.pending.first(where:{$0.id == operation}),p.conflicted,!p.visible.deleted else { throw ReadingTrackerError.noConflict }
        guard d.records.first(where:{$0.id == p.record.id})?.deleted != false else { throw ReadingTrackerError.noConflict }
        var log=p.visible.log; log.id=UUID()
        d.pending.removeAll{$0.id == operation}; d.pending.append(ReadingPending(record:ReadingRecord(id:log.id,log:log)))
        try commit(d,scope)
    }
    private func checkAccount(_ user:UUID) throws {
        try Task.checkCancellation()
        guard SupabaseManager.shared.client.auth.currentSession?.user.id == user else { throw ReadingTrackerError.account }
    }
    private func replace(_ r:ReadingRecord, in d:inout ReadingDisk) {
        d.records.removeAll{$0.id == r.id}; d.records.append(r)
    }
    func sync(_ scope: LibraryScope) async {
        load(scope)
        guard let user = scope.userID, !busy.contains(scope.key), SupabaseManager.shared.client.auth.currentSession?.user.id == user else { return }
        busy.insert(scope.key); defer { busy.remove(scope.key) }
        do {
            let c = try await ReviewCommunity.client(user)
            try checkAccount(user)
            var problems:[String] = []
            var processed=Set<UUID>()
            // Bound the work per pass. A newly queued follow-up can be sent in the same pass.
            while processed.count < 50 {
                try checkAccount(user)
                var d = try disk(scope)
                guard let i=d.pending.firstIndex(where:{!$0.conflicted && !processed.contains($0.id)}) else { break }
                d.pending[i].attempted=true; let p=d.pending[i]; processed.insert(p.id); try commit(d,scope)
                let result:ReadingMutationResult
                do {
                    result = try await c.rpc("bookcase_save_reading_record",params:ReadingMutationRPC(p_expected_user:user,p_operation_id:p.id,p_record:p.record)).execute().value
                } catch {
                    try checkAccount(user); problems.append("\(p.record.log.title): \(error.localizedDescription)"); break
                }
                try checkAccount(user)
                d = try disk(scope)
                guard let latest=d.pending.first(where:{$0.id==p.id}) else { throw ReadingTrackerError.stale }
                // Re-read the disk after await so a newer local edit is not lost.
                if let r=result.record {
                    guard r.id==p.record.id,r.log.id==r.id,r.log.item==p.record.log.item,r.revision>0 else { throw ReadingTrackerError.storage }
                    replace(r,in:&d)
                }
                switch result.outcome {
                case "applied":
                    guard let r=result.record,let applied=result.applied_revision,applied==p.record.revision+1,r.revision>=applied else { throw ReadingTrackerError.storage }
                    d.pending.removeAll{$0.id==p.id}
                    if var next=latest.followUp, !(r.deleted && next.deleted), (next.deleted != r.deleted || next.log != r.log) {
                        // The next edit is based on OUR acknowledged revision, not an unrelated later remote change.
                        next.revision=applied
                        var queued=ReadingPending(record:next)
                        queued.conflicted=r.deleted || r.revision != applied
                        d.pending.append(queued)
                    }
                case "conflict":
                    if result.record == nil { d.records.removeAll{$0.id==p.record.id} }
                    if let index=d.pending.firstIndex(where:{$0.id==p.id}) { d.pending[index].conflicted=true }
                case "missingBook":
                    // The server explicitly refused the operation; it is safe to coalesce or cancel it.
                    guard result.record == nil else { throw ReadingTrackerError.storage }
                    d.pending.removeAll{$0.id==p.id}
                    let desired=latest.visible
                    if !desired.deleted { d.pending.append(ReadingPending(id:p.id,record:desired,generation:latest.generation)) }
                    problems.append("\(p.record.log.title): \(ReadingTrackerError.missingBook.localizedDescription)")
                default: throw ReadingTrackerError.storage
                }
                try commit(d,scope)
            }
            let records: [ReadingRecord] = try await c.rpc("bookcase_reading_records",params:ReadingAccountRPC(p_expected_user:user)).execute().value
            try checkAccount(user)
            guard Set(records.map(\.id)).count == records.count, records.allSatisfy({$0.id == $0.log.id && $0.revision > 0}) else { throw ReadingTrackerError.storage }
            var d = try disk(scope); d.records = records; d.lastSync = Date(); try commit(d,scope)
            errors[scope.key] = problems.isEmpty ? nil : problems.joined(separator:"\n")
        } catch { if !Task.isCancelled { errors[scope.key] = error.localizedDescription } }
        // A metadata failure must not block reading-history synchronization, or vice versa.
        if !Task.isCancelled {
            do { try await syncEditionTotals(scope,user:user);totalsErrors[scope.key]=nil }
            catch {if !Task.isCancelled{totalsErrors[scope.key]=error.localizedDescription}}
        }
    }
    private func syncEditionTotals(_ scope:LibraryScope,user:UUID) async throws {
        try checkAccount(user)
        let c=try await ReviewCommunity.client(user)
        let rows:[EditionTotalsRow]=try await c.rpc("bookcase_edition_totals_snapshot",params:ReadingAccountRPC(p_expected_user:user)).execute().value
        try checkAccount(user)
        guard Set(rows.map(\.item)).count==rows.count,rows.allSatisfy({$0.revision>=0 && $0.overrides.valid}) else{throw ReadingTrackerError.storage}
        var d=try disk(scope)
        let previous=d.editionRows ?? [:]
        let map=Dictionary(uniqueKeysWithValues:rows.map{($0.item,$0)})
        var queue=d.totalsQueue ?? [:]
        let initialQueue=queue,initialLegacy=d.totals
        // Migrate existing manually configured totals. A difference between two
        // manually configured devices becomes a visible conflict, never a silent overwrite.
        for row in rows {
            if let old=d.totals[row.item] {
                let oldValues=ReadingTotalsOverride(old)
                if queue[row.item] == nil {
                    let combined=ReadingTotalsOverride(pages:oldValues.pages ?? row.overrides.pages,chapters:oldValues.chapters ?? row.overrides.chapters)
                    let conflict=row.revision>0 && ((oldValues.pages != nil && oldValues.pages != row.overrides.pages) || (oldValues.chapters != nil && oldValues.chapters != row.overrides.chapters))
                    if combined != row.overrides {queue[row.item]=ReadingTotalsPending(item:row.item,overrides:combined,baseRevision:row.revision,conflicted:conflict)}
                }
                d.totals.removeValue(forKey:row.item)
            }
            if var pending=queue[row.item],pending.baseRevision==nil {
                if pending.overrides==row.overrides {queue.removeValue(forKey:row.item)}
                else {pending.baseRevision=row.revision;pending.conflicted=row.revision>0;queue[row.item]=pending}
            }
        }
        for (id,var pending) in queue where map[id]==nil && pending.baseRevision != nil {
            pending.conflicted=true;queue[id]=pending
        }
        if d.editionRows==nil || previous != map || queue != initialQueue || d.totals != initialLegacy {
            d.editionRows=map;d.totalsQueue=queue;try commit(d,scope)
        }
        var processed=Set<UUID>()
        while processed.count<50 {
            try checkAccount(user)
            d=try disk(scope);queue=d.totalsQueue ?? [:]
            guard var p=queue.values.first(where:{!$0.conflicted && $0.baseRevision != nil && !processed.contains($0.id)}),let base=p.baseRevision else{break}
            // The operation UUID and payload remain immutable after the first attempt.
            // A lost response is resolved through the server receipt on retry.
            p.attempted=true;queue[p.item]=p;d.totalsQueue=queue;try commit(d,scope);processed.insert(p.id)
            let result:ReadingTotalsResult=try await c.rpc("bookcase_save_reading_totals",params:ReadingTotalsRPC(p_expected_user:user,p_item_id:p.item,p_operation_id:p.id,p_revision:base,p_overrides:p.overrides)).execute().value
            try checkAccount(user)
            d=try disk(scope);queue=d.totalsQueue ?? [:]
            guard queue[p.item]?.id==p.id else{throw ReadingTrackerError.stale}
            var remote=d.editionRows ?? [:]
            if let row=result.row {guard row.item==p.item,row.revision>=0,row.overrides.valid else{throw ReadingTrackerError.storage};remote[row.item]=row}
            switch result.outcome {
            case "applied":
                guard let row=result.row,result.applied_revision==base+1,row.revision>=base+1 else{throw ReadingTrackerError.storage}
                queue.removeValue(forKey:p.item)
            case "conflict":
                guard result.row != nil else{throw ReadingTrackerError.storage}
                p.conflicted=true;queue[p.item]=p
            case "missing":
                remote.removeValue(forKey:p.item);p.conflicted=true;queue[p.item]=p
            default: throw ReadingTrackerError.storage
            }
            d.editionRows=remote;d.totalsQueue=queue;try commit(d,scope)
        }
    }
}

@MainActor struct ReadingTrackerWorker: View {
    @Environment(\.libraryScope) private var scope
    @Environment(\.scenePhase) private var phase
    var body: some View {
        Color.clear.frame(width:0,height:0).accessibilityHidden(true)
            .task(id:scope.key + String(describing:phase)) {
                ReadingTracker.shared.load(scope)
                guard phase == .active else { return }
                await ReadingReminder.restore(scope)
                while !Task.isCancelled {
                    await ReadingTracker.shared.sync(scope)
                    do { try await Task.sleep(for:.seconds(30)) } catch { break }
                }
            }
            .onDisappear { ReadingTracker.shared.pauseForScopeExit(scope); ReadingReminder.deactivate(scope) }
    }
}
