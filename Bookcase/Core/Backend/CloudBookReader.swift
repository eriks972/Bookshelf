import Foundation
import SwiftData
import Supabase
import SwiftUI

struct SyncMetadata: Codable, Equatable, Sendable {
    let title: String
    let author: String
    let isbn: String
    let status: String
    @MainActor init(_ book: Book) { title=book.title; author=book.author; isbn=book.isbn ?? ""; status=book.status.rawValue }
    init(title: String, author: String, isbn: String, status: String) { self.title=title; self.author=author; self.isbn=isbn; self.status=status }
    @MainActor func apply(to book: Book) {
        book.title=title; book.author=author; book.isbn=isbn.isEmpty ? nil : isbn; book.statusRaw=status
    }
}
struct SyncRow: Codable, Identifiable, Sendable {
    let id: UUID
    let title: String
    let author: String
    let isbn: String?
    let status: String
    let date_added: String
    let revision: Int64
    var metadata: SyncMetadata { .init(title:title,author:author,isbn:isbn ?? "",status:status) }
}
private struct SyncSnapshot: Decodable, Sendable { let rows:[SyncRow]; let deleted:[UUID] }
private struct SyncAccount: Encodable, Sendable { let p_expected_user:UUID }
struct SyncMutation: Codable, Identifiable, Sendable {
    let id:UUID
    let item:UUID
    let revision:Int64
    let deleting:Bool
    let metadata:SyncMetadata
    init(item:UUID,revision:Int64,deleting:Bool,metadata:SyncMetadata) { id=UUID(); self.item=item; self.revision=revision; self.deleting=deleting; self.metadata=metadata }
}
private struct SyncRPC: Encodable, Sendable {
    let p_expected_user:UUID; let p_operation_id:UUID; let p_item_id:UUID; let p_revision:Int64
    let p_delete:Bool; let p_title:String; let p_author:String; let p_isbn:String; let p_status:String
    init(_ m:SyncMutation,user:UUID) { p_expected_user=user; p_operation_id=m.id; p_item_id=m.item; p_revision=m.revision; p_delete=m.deleting; p_title=m.metadata.title; p_author=m.metadata.author; p_isbn=m.metadata.isbn; p_status=m.metadata.status }
}
private struct SyncDisk: Codable {
    var baseline:[UUID:SyncRow]=[:]
    var pending:[SyncMutation]=[]
    var attempted:Set<UUID>=[] // cancellation is safe only before the first send
    var accepted:Set<UUID>=[] // server-confirmed operations awaiting local commit
    var conflicts:Set<UUID>=[]
    var knownMissing:Set<UUID>=[]
    var last:Date?
}
struct SyncDifference: Identifiable {
    let id:UUID; let local:SyncMetadata; let remote:SyncRow?; let pending:SyncMutation?
}
private enum SyncFailure: LocalizedError {
    case busy, unknown, invalid, account, pending, importPending
    var errorDescription:String? {
        switch self {
        case .busy: "Synchronization is running. Try again shortly."
        case .unknown: "Check the cloud collection before editing or deleting this book."
        case .invalid: "Cloud synchronization returned invalid data. No further changes were applied."
        case .account: "The account session changed."
        case .pending: "This book has a pending change or conflict. Resolve it in Sync first."
        case .importPending: "This book has a pending import. Finish or cancel it in Sync first."
        }
    }
}
@MainActor final class CollectionMutationStore: ObservableObject {
    static let shared=CollectionMutationStore()
    @Published private(set) var running:Set<UUID>=[]
    @Published private(set) var pending:[UUID:[SyncMutation]]=[:]
    @Published private(set) var cancellable:[UUID:Set<UUID>]=[:]
    @Published private(set) var differences:[UUID:[SyncDifference]]=[:]
    @Published private(set) var errors:[UUID:String]=[:]
    @Published private(set) var last:[UUID:Date]=[:]
    private var remote:[UUID:[UUID:SyncRow]]=[:]
    private var deleted:[UUID:Set<UUID>]=[:]
    private func url(_ user:UUID) throws -> URL {
        let folder=LibraryScope(userID:user).directory
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        return folder.appendingPathComponent("CollectionMutations-v1.json")
    }
    private func load(_ user:UUID) throws -> SyncDisk {
        let path=try url(user)
        guard FileManager.default.fileExists(atPath:path.path) else { return SyncDisk() }
        return try JSONDecoder().decode(SyncDisk.self,from:Data(contentsOf:path))
    }
    private func save(_ disk:SyncDisk,_ user:UUID) throws {
        try JSONEncoder().encode(disk).write(to:url(user),options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        publish(disk,user)
    }
    private func publish(_ disk:SyncDisk,_ user:UUID) {
        pending[user]=disk.pending; last[user]=disk.last
        cancellable[user]=Set(disk.pending.filter{!disk.attempted.contains($0.id)}.map(\.id))
    }
    func cancelUnsent(_ id:UUID,user:UUID,context:ModelContext) throws {
        guard !running.contains(user) else { throw SyncFailure.busy }
        var disk=try load(user)
        guard disk.pending.contains(where:{$0.id==id}),!disk.attempted.contains(id) else { throw SyncFailure.pending }
        if let m=disk.pending.first(where:{$0.id==id}), !m.deleting,
           let baseline=disk.baseline[m.item],
           let book=try context.fetch(FetchDescriptor<Book>()).first(where:{$0.id==m.item}) {
            guard !context.hasChanges else { throw SyncFailure.busy }
            baseline.metadata.apply(to:book)
            do { try context.save() } catch { context.rollback(); throw error }
        }
        disk.pending.removeAll{$0.id==id}; try save(disk,user)
    }
    func hiddenIDs(_ user:UUID?) -> Set<UUID> {
        guard let user else { return [] }
        return Set((pending[user] ?? []).filter{$0.deleting}.map(\.item))
    }
    // Local effects are recoverable from the durable queue after a process restart.
    func restoreOptimistic(scope:LibraryScope,context:ModelContext) throws {
        guard let user=scope.userID,!running.contains(user),!context.hasChanges, SupabaseManager.shared.client.auth.currentSession?.user.id==user else { return }
        let disk=try load(user); publish(disk,user)
        let books=try context.fetch(FetchDescriptor<Book>())
        for m in disk.pending where !m.deleting {
            if let b=books.first(where:{$0.id==m.item}), SyncMetadata(b) != m.metadata { m.metadata.apply(to:b) }
        }
        do { if context.hasChanges { try context.save() } } catch { context.rollback(); throw error }
    }
    func mayImport(_ id:UUID,user:UUID) throws -> Bool {
        let disk=try load(user)
        return !disk.pending.contains(where:{$0.item==id}) && !disk.conflicts.contains(id) && deleted[user]?.contains(id) != true
    }
    func enqueueEdit(_ book:Book,metadata:SyncMetadata,user:UUID) throws -> Bool {
        guard !running.contains(user) else { throw SyncFailure.busy }
        var disk=try load(user)
        guard !disk.pending.contains(where:{$0.item==book.id}), !disk.conflicts.contains(book.id) else { throw SyncFailure.pending }
        guard try !CollectionSyncSection.hasPendingImport(book.id,user:user) else { throw SyncFailure.importPending }
        if let row=disk.baseline[book.id] {
            guard row.metadata==SyncMetadata(book) else { throw SyncFailure.pending }
            if row.metadata==metadata { return true }
            disk.pending.append(.init(item:book.id,revision:row.revision,deleting:false,metadata:metadata)); try save(disk,user); return true
        }
        guard disk.knownMissing.contains(book.id) else { throw SyncFailure.unknown }
        return false // explicitly local-only; edit locally, import remains opt-in
    }
    func enqueueDeletes(_ books:[Book],user:UUID) throws {
        guard !running.contains(user) else { throw SyncFailure.busy }
        var disk=try load(user)
        for book in books {
            guard !disk.pending.contains(where:{$0.item==book.id}), !disk.conflicts.contains(book.id) else { throw SyncFailure.pending }
            guard try !CollectionSyncSection.hasPendingImport(book.id,user:user) else { throw SyncFailure.importPending }
            let rev:Int64
            if let row=disk.baseline[book.id] { guard row.metadata==SyncMetadata(book) else { throw SyncFailure.pending }; rev=row.revision }
            else { guard disk.knownMissing.contains(book.id) else { throw SyncFailure.unknown }; rev = -1 }
            disk.pending.append(.init(item:book.id,revision:rev,deleting:true,metadata:SyncMetadata(book)))
        }
        try save(disk,user)
    }
    private func snapshot(_ user:UUID) async throws -> SyncSnapshot {
        let c=try await ReviewCommunity.client(user)
        let s:SyncSnapshot=try await c.rpc("bookcase_sync_snapshot",params:SyncAccount(p_expected_user:user)).execute().value
        _=try await ReviewCommunity.client(user); try Task.checkCancellation()
        let ids=Set(s.rows.map(\.id))
        guard ids.count==s.rows.count,ids.isDisjoint(with:s.deleted),s.rows.allSatisfy({ !$0.title.isEmpty && ReadingStatus(rawValue:$0.status) != nil && Self.date($0.date_added) != nil && $0.revision>=0 }) else { throw SyncFailure.invalid }
        return s
    }
    private static func date(_ value:String)->Date? {
        let f=ISO8601DateFormatter(); f.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
        return f.date(from:value) ?? ISO8601DateFormatter().date(from:value)
    }
    func sync(scope:LibraryScope,container:ModelContainer,stillActive:@MainActor ()->Bool) async throws -> Int {
        guard let user=scope.userID,!running.contains(user) else { return 0 }
        try restoreOptimistic(scope:scope,context:container.mainContext)
        running.insert(user); defer { running.remove(user) }
        do {
            var disk=try load(user); publish(disk,user)
            func verify() throws { try Task.checkCancellation(); guard stillActive(),SupabaseManager.shared.client.auth.currentSession?.user.id==user else { throw SyncFailure.account } }
            try verify()
            // One snapshot for idle reconciliation; verify connectivity before marking a new request sent.
            let initial = try await snapshot(user); try verify()
            var sent = false
            for m in disk.pending where !disk.accepted.contains(m.id) && !disk.conflicts.contains(m.item) {
                let c=try await ReviewCommunity.client(user); try verify()
                disk.attempted.insert(m.id); try save(disk,user); sent = true
                let result:String=try await c.rpc("bookcase_mutate_collection",params:SyncRPC(m,user:user)).execute().value
                try verify()
                switch result {
                case "applied": disk.accepted.insert(m.id)
                case "conflict", "missing": disk.conflicts.insert(m.item)
                default: throw SyncFailure.invalid
                }
                try save(disk,user)
            }
            let snap = sent ? try await snapshot(user) : initial; try verify()
            let rows=Dictionary(uniqueKeysWithValues:snap.rows.map{($0.id,$0)})
            let tombstones=Set(snap.deleted); remote[user]=rows; deleted[user]=tombstones
            let context=container.mainContext
            guard !context.hasChanges else { return 0 }
            let locals=try context.fetch(FetchDescriptor<Book>())
            guard Set(locals.map(\.id)).count==locals.count else { throw SyncFailure.invalid }
            var changes=0; var removeCovers:[UUID]=[]; var found:[SyncDifference]=[]
            let localIDs=Set(locals.map(\.id))
            var handled:Set<UUID>=[]
            for book in locals {
                let id=book.id; let local=SyncMetadata(book); let row=rows[id]
                let mutation=disk.pending.first{$0.item==id}
                let accepted=mutation.map{disk.accepted.contains($0.id)} ?? false
                if disk.conflicts.contains(id) && !accepted {
                    found.append(.init(id:id,local:local,remote:row,pending:mutation)); continue
                }
                if tombstones.contains(id) {
                    // Explicit tombstones only. A pending edit conflicting with deletion is retained for review.
                    if let mutation,!accepted && !mutation.deleting { disk.conflicts.insert(id); found.append(.init(id:id,local:local,remote:nil,pending:mutation)); continue }
                    context.delete(book); removeCovers.append(id); changes+=1; handled.insert(id); continue
                }
                if let row {
                    if accepted || (mutation==nil && (local==row.metadata || disk.baseline[id]?.metadata==local)) {
                        if local != row.metadata { row.metadata.apply(to:book); changes+=1 }
                        disk.baseline[id]=row; disk.knownMissing.remove(id); handled.insert(id)
                    } else if mutation==nil {
                        disk.conflicts.insert(id); found.append(.init(id:id,local:local,remote:row,pending:nil))
                    }
                } else if mutation==nil { disk.knownMissing.insert(id); disk.baseline.removeValue(forKey:id) }
            }
            for row in snap.rows where !localIDs.contains(row.id) {
                // A queued delete must not briefly reinsert a book.
                if disk.pending.contains(where:{$0.item==row.id && $0.deleting}) { continue }
                guard let date=Self.date(row.date_added) else { throw SyncFailure.invalid }
                let book=Book(title:row.title,author:row.author,isbn:row.isbn); book.id=row.id; book.dateAdded=date; row.metadata.apply(to:book)
                context.insert(book); disk.baseline[row.id]=row; handled.insert(row.id); changes+=1
            }
            // Only clear acknowledged operations after their local effect has been handled.
            let completed=disk.pending.filter{m in disk.accepted.contains(m.id) && (handled.contains(m.item) || (tombstones.contains(m.item) && !localIDs.contains(m.item)))}
            for m in completed { disk.attempted.remove(m.id); disk.accepted.remove(m.id); disk.conflicts.remove(m.item) }
            let completedIDs=Set(completed.map(\.id))
            disk.pending.removeAll{completedIDs.contains($0.id)}
            for id in tombstones { disk.baseline.removeValue(forKey:id); disk.knownMissing.remove(id) }
            // Commit SwiftData first. A crash before sidecar commit safely replays receipts.
            do { if context.hasChanges { try context.save() } } catch { context.rollback(); throw error }
            removeCovers.forEach{CoverStore.remove($0,scope:scope)}
            disk.last=Date(); try save(disk,user); differences[user]=found; errors[user]=nil
            return changes
        } catch { if !Task.isCancelled { errors[user]=error.localizedDescription }; throw error }
    }
    func resolve(_ difference:SyncDifference,keepLocal:Bool,scope:LibraryScope,context:ModelContext) throws {
        guard let user=scope.userID,!running.contains(user) else { throw SyncFailure.busy }
        guard SupabaseManager.shared.client.auth.currentSession?.user.id==user else { throw SyncFailure.account }
        var disk=try load(user)
        guard disk.conflicts.contains(difference.id),let current=remote[user] else { throw SyncFailure.unknown }
        let row=current[difference.id]
        let old=disk.pending.filter{$0.item==difference.id}; disk.pending.removeAll{$0.item==difference.id}; old.forEach{disk.attempted.remove($0.id); disk.accepted.remove($0.id)}
        disk.conflicts.remove(difference.id)
        if keepLocal {
            guard let row else { throw SyncFailure.unknown }
            let m=difference.pending
            disk.pending.append(.init(item:difference.id,revision:row.revision,deleting:m?.deleting ?? false,metadata:m?.metadata ?? difference.local))
        } else {
            guard !context.hasChanges else { throw SyncFailure.busy }
            if let book=try context.fetch(FetchDescriptor<Book>()).first(where:{$0.id==difference.id}) {
                let id=book.id
                if let row { row.metadata.apply(to:book); disk.baseline[id]=row }
                else if deleted[user]?.contains(id)==true { context.delete(book); disk.baseline.removeValue(forKey:id); disk.knownMissing.remove(id) }
                else { throw SyncFailure.unknown }
                do { try context.save() } catch { context.rollback(); throw error }
                if row==nil { CoverStore.remove(id,scope:scope) }
            }
        }
        try save(disk,user); differences[user]?.removeAll{$0.id==difference.id}
        if keepLocal { try restoreOptimistic(scope:scope,context:context) }
    }
}

@MainActor enum CloudBookReader {
    static func download(scope:LibraryScope,container:ModelContainer,stillActive:@MainActor ()->Bool) async throws -> Int {
        try await CollectionMutationStore.shared.sync(scope:scope,container:container,stillActive:stillActive)
    }
}
