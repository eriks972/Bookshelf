import Foundation
import SwiftUI
import SwiftData
import Supabase

private struct CollectionSnapshotRow: Decodable, Identifiable, Sendable {
    let id: UUID
    let book_id: UUID
    let title: String?
    let author: String?
    let isbn: String?
    let status: String?
}
private struct CollectionSnapshotParams: Encodable, Sendable { let p_expected_user: UUID }
private struct CollectionImport: Codable, Identifiable, Sendable {
    let p_expected_user: UUID
    let p_item_id: UUID
    let p_title: String
    let p_author: String
    let p_isbn: String?
    let p_status: String
    let p_date_added: String
    var id: UUID { p_item_id }
    enum CodingKeys: String, CodingKey { case p_expected_user,p_item_id,p_title,p_author,p_isbn,p_status,p_date_added }
    @MainActor init(book: Book, user: UUID) {
        p_expected_user=user; p_item_id=book.id; p_title=book.title; p_author=book.author
        p_isbn=book.isbn; p_status=String(describing: book.status); p_date_added=ISO8601DateFormatter().string(from:book.dateAdded)
    }
    func encode(to encoder: Encoder) throws {
        var c=encoder.container(keyedBy: CodingKeys.self)
        try c.encode(p_expected_user,forKey:.p_expected_user); try c.encode(p_item_id,forKey:.p_item_id)
        try c.encode(p_title,forKey:.p_title); try c.encode(p_author,forKey:.p_author)
        try c.encode(p_isbn,forKey:.p_isbn); try c.encode(p_status,forKey:.p_status); try c.encode(p_date_added,forKey:.p_date_added)
    }
}
private enum CollectionSyncFailure: LocalizedError {
    case unavailable, invalidQueue, missingConfirmation
    var errorDescription: String? {
        switch self {
        case .unavailable: "Cloud collection could not be verified. Refresh before importing."
        case .invalidQueue: "Pending imports could not be read safely. No records were uploaded."
        case .missingConfirmation: "Cloud did not confirm this collection UUID. Import remains pending."
        }
    }
}
@MainActor private final class CollectionSyncStore: ObservableObject {
    static let shared = CollectionSyncStore()
    @Published private(set) var rows: [UUID:[CollectionSnapshotRow]] = [:]
    @Published private(set) var pending: [UUID:[CollectionImport]] = [:]
    @Published private(set) var last: [UUID:Date] = [:]
    @Published private(set) var errors: [UUID:String] = [:]
    @Published private(set) var running: Set<UUID> = []
    private func file(_ user: UUID) throws -> URL {
        let root=try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
        let dir=root.appendingPathComponent("BookcaseCollectionImports",isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        return dir.appendingPathComponent(user.uuidString).appendingPathExtension("json")
    }
    private func load(_ user: UUID) throws -> [CollectionImport] {
        let url=try file(user)
        guard FileManager.default.fileExists(atPath:url.path) else { return [] }
        let result=try JSONDecoder().decode([CollectionImport].self,from:Data(contentsOf:url))
        guard result.allSatisfy({$0.p_expected_user==user}), Set(result.map(\.id)).count==result.count else { throw CollectionSyncFailure.invalidQueue }
        return result
    }
    private func save(_ items:[CollectionImport],user:UUID) throws {
        try JSONEncoder().encode(items).write(to:file(user),options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        pending[user]=items
    }
    func hasPendingImport(_ id:UUID,user:UUID) throws -> Bool { try load(user).contains{$0.id==id} }
    func enqueue(_ book:Book,user:UUID) {
        guard !running.contains(user),let snapshot=rows[user],!snapshot.contains(where:{$0.id==book.id}) else { errors[user]=CollectionSyncFailure.unavailable.localizedDescription; return }
        do {
            guard try CollectionMutationStore.shared.mayImport(book.id,user:user) else { errors[user]="This book has a pending change, conflict or cloud deletion. Finish synchronization first."; return }
            var items=try load(user)
            if !items.contains(where:{$0.id==book.id}) { items.append(CollectionImport(book:book,user:user)); try save(items,user:user) }
            errors[user]=nil
        } catch { errors[user]=error.localizedDescription }
    }
    func cancel(_ id:UUID,user:UUID) {
        guard !running.contains(user) else { return }
        do { try save(load(user).filter{$0.id != id},user:user); errors[user]=nil } catch { errors[user]=error.localizedDescription }
    }
    private func snapshot(_ user:UUID) async throws -> [CollectionSnapshotRow] {
        let c=try await ReviewCommunity.client(user)
        let result:[CollectionSnapshotRow]=try await c.rpc("bookcase_collection_snapshot",params:CollectionSnapshotParams(p_expected_user:user)).execute().value
        _=try await ReviewCommunity.client(user); try Task.checkCancellation()
        return result
    }
    func refresh(user:UUID,localIDs:Set<UUID>) async {
        guard !running.contains(user) else { return }
        running.insert(user); defer { running.remove(user) }
        do {
            var queue=try load(user); pending[user]=queue
            var remote=try await snapshot(user); rows[user]=remote
            // Never upload a record removed locally after being queued. Do not infer a deletion.
            for item in queue {
                try Task.checkCancellation()
                if !remote.contains(where:{$0.id==item.id}) {
                    guard localIDs.contains(item.id) else { continue }
                    guard try CollectionMutationStore.shared.mayImport(item.id,user:user) else { continue }
                    let c=try await ReviewCommunity.client(user)
                    let accepted:Bool=try await c.rpc("bookcase_import_local_book",params:item).execute().value
                    guard accepted else { throw CollectionSyncFailure.missingConfirmation }
                    remote=try await snapshot(user); rows[user]=remote
                    guard remote.contains(where:{$0.id==item.id}) else { throw CollectionSyncFailure.missingConfirmation }
                }
                queue.removeAll{$0.id==item.id}; try save(queue,user:user)
            }
            let now=Date(); last[user]=now; UserDefaults.standard.set(now,forKey:"BookcaseCollectionSync.last.\(user.uuidString)"); errors[user]=nil
        } catch is CancellationError { return }
        catch { errors[user]=error.localizedDescription }
    }
}

/// Add inside the existing More List or Form; no changes to account routing.
@MainActor struct CollectionSyncSection: View {
    @Environment(\.libraryScope) private var scope
    static func hasPendingImport(_ id:UUID,user:UUID) throws -> Bool { try CollectionSyncStore.shared.hasPendingImport(id,user:user) }
    var body: some View {
        if let user=scope.userID {
            Section("Cloud synchronization") {
                NavigationLink { CollectionSyncView(user:user) } label: { Label("Collection synchronization",systemImage:"arrow.triangle.2.circlepath") }
            }
        }
    }
}

/// Optional: attach once to the authenticated root, alongside the existing downloader.
/// The old download service stays responsible for inserting missing cloud books.
@MainActor struct CollectionImportWorker: View {
    @Environment(\.libraryScope) private var scope
    @Environment(\.scenePhase) private var phase
    @Query private var books:[Book]
    var body: some View {
        Color.clear.frame(width:0,height:0).accessibilityHidden(true)
            .task(id:scope.userID) {
                guard let user=scope.userID else { return }
                while !Task.isCancelled {
                    if phase == .active {
                        await CollectionSyncStore.shared.refresh(user:user,localIDs:Set(books.map(\.id)))
                        if !Task.isCancelled,phase == .active { await CoverSyncStore.shared.sync(scope:scope,ids:Set(books.map(\.id))) }
                    }
                    do { try await Task.sleep(for:.seconds(30)) } catch { return }
                }
            }
    }
}

@MainActor private struct CollectionSyncView: View {
    let user:UUID
    @Environment(\.libraryScope) private var scope
    @Query(sort:\Book.dateAdded,order:.reverse) private var books:[Book]
    @ObservedObject private var store=CollectionSyncStore.shared
    @ObservedObject private var mutations=CollectionMutationStore.shared
    @ObservedObject private var covers=CoverSyncStore.shared
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var phase
    @State private var mutationError:String?
    @State private var decision:SyncDifference?
    @State private var candidate:Book?
    private var remote:[CollectionSnapshotRow]? { store.rows[user] }
    private var localOnly:[Book] { guard let remote else { return [] }; let ids=Set(remote.map(\.id)); return books.filter{!ids.contains($0.id)} }
    private var cloudOnly:[CollectionSnapshotRow] { let ids=Set(books.map(\.id)); return (remote ?? []).filter{!ids.contains($0.id)} }
    private var queue:[CollectionImport] { store.pending[user] ?? [] }
    private var busy:Bool { store.running.contains(user) || mutations.running.contains(user) }
    var body:some View {
        List {
            ReadingSyncSection()
            Section("Collection") {
                LabeledContent("Local books",value:String(books.count))
                LabeledContent("Cloud books",value:remote.map{String($0.count)} ?? "Not verified")
                LabeledContent("Local-only books",value:remote == nil ? "—" : String(localOnly.count))
                LabeledContent("Awaiting download",value:remote == nil ? "—" : String(cloudOnly.count))
                LabeledContent("Pending imports",value:String(queue.count))
                LabeledContent("Pending edits/deletes",value:String(mutations.pending[user]?.count ?? 0))
                LabeledContent("Conflicts",value:String(mutations.differences[user]?.count ?? 0))
                if let date=mutations.last[user] { LabeledContent("Last full sync",value:date.formatted(date:.abbreviated,time:.shortened)) }
                if let error=mutations.errors[user] { Text(error).foregroundStyle(.secondary) }
                if let mutationError { Text(mutationError).foregroundStyle(.red) }
                if let date=store.last[user] ?? (UserDefaults.standard.object(forKey:"BookcaseCollectionSync.last.\(user.uuidString)") as? Date) { LabeledContent("Last successful check",value:date.formatted(date:.abbreviated,time:.shortened)) }
                Button { Task { await refresh() } } label:{ Label("Sync Now",systemImage:"arrow.clockwise") }.disabled(busy)
                if busy { ProgressView("Checking cloud collection…") }
                if let error=store.errors[user] { Text(error).foregroundStyle(.secondary) }
                Text("Edits appear immediately. Pending deletions are hidden, but retained until confirmed. Imports preserve your local book ID, shelf and cover; guest books are never imported.").font(.footnote).foregroundStyle(.secondary)
            }
            Section("Cover synchronization") {
                LabeledContent("Pending cover changes",value:String(covers.pending[user] ?? 0))
                LabeledContent("Cover downloads in progress or failed",value:String(covers.downloads[user] ?? 0))
                if let error=covers.errors[user] { Text(error).foregroundStyle(.secondary) }
                Button("Sync covers now") { Task { await CoverSyncStore.shared.sync(scope:scope,ids:Set(books.map(\.id))) } }.disabled(covers.running.contains(user))
                if covers.running.contains(user) { ProgressView("Checking covers…") }
                ForEach(books.filter{covers.conflicts[user]?.contains($0.id)==true}) { book in
                    VStack(alignment:.leading) {
                        Text(book.title).font(.headline)
                        Button("Keep my local cover") { resolveCover(book.id,keepLocal:true) }.disabled(covers.running.contains(user))
                        Button("Use cloud cover",role:.destructive) { resolveCover(book.id,keepLocal:false) }.disabled(covers.running.contains(user))
                    }
                }
            }
            if remote != nil {
                Section("Local-only books") {
                    if localOnly.isEmpty { Text("No unmatched local books.").foregroundStyle(.secondary) }
                    ForEach(localOnly) { book in
                        VStack(alignment:.leading,spacing:6) {
                            Text(book.title).font(.headline)
                            Text(book.author).font(.caption).foregroundStyle(.secondary)
                            Text(book.id.uuidString).font(.caption2).textSelection(.enabled)
                            if queue.contains(where:{$0.id==book.id}) { Text("Import pending").font(.caption) }
                            else { Button("Upload this book") { candidate=book }.disabled(busy) }
                        }
                    }
                    Text("Only upload books you intend to keep. Older releases cannot distinguish an unsynced book from one deleted in the cloud.").font(.footnote).foregroundStyle(.secondary)
                }
                Section("Cloud-only books") {
                    if cloudOnly.isEmpty { Text("No missing downloads.").foregroundStyle(.secondary) }
                    ForEach(cloudOnly) { row in Text(row.title ?? "Catalog record unavailable") }
                }
                Section("Matching IDs with different metadata") {
                    let differences=books.filter { book in remote?.contains(where:{$0.id==book.id && ($0.title != book.title || $0.author != book.author || ($0.isbn ?? "") != (book.isbn ?? "") || $0.status != String(describing:book.status))}) == true }
                    if differences.isEmpty { Text("No differences detected.").foregroundStyle(.secondary) }
                    ForEach(differences) { book in Text(book.title) }
                    Text("Unresolved differences require a choice below. Personal metadata never changes the shared catalog.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let pending=mutations.pending[user],!pending.isEmpty {
                Section("Pending collection changes") {
                    ForEach(pending) { item in
                        VStack(alignment:.leading) {
                            Text(item.metadata.title)
                            Text(item.deleting ? "Pending deletion" : "Pending edit · \(item.metadata.status)").font(.caption).foregroundStyle(.secondary)
                            if mutations.cancellable[user]?.contains(item.id) == true {
                                Button("Cancel unsent change",role:.destructive) {
                                    do { try mutations.cancelUnsent(item.id,user:user,context:context); mutationError=nil }
                                    catch { mutationError=error.localizedDescription }
                                }.disabled(busy)
                            }
                        }
                    }
                }
            }
            if let conflicts=mutations.differences[user],!conflicts.isEmpty {
                Section("Resolve conflicts") {
                    ForEach(conflicts) { conflict in
                        VStack(alignment:.leading,spacing:6) {
                            Text(conflict.local.title).font(.headline)
                            Text("Local: \(conflict.local.author) · \(conflict.local.isbn) · \(conflict.local.status)").font(.caption)
                            if let pending=conflict.pending { Text(pending.deleting ? "Pending deletion" : "Pending edit: \(pending.metadata.title) · \(pending.metadata.author) · \(pending.metadata.isbn) · \(pending.metadata.status)").font(.caption) }
                            if let cloud=conflict.remote { Text("Cloud: \(cloud.title) · \(cloud.author) · \(cloud.isbn ?? "") · \(cloud.status)").font(.caption) }
                            else { Text("Cloud record missing or deleted").font(.caption) }
                            Button("Resolve…") { decision=conflict }.disabled(busy)
                        }
                    }
                }
            }
            if !queue.isEmpty {
                Section("Pending uploads") {
                    ForEach(queue) { item in
                        VStack(alignment:.leading) {
                            Text(item.p_title)
                            if !books.contains(where:{$0.id==item.id}) { Text("Local record missing; upload suspended.").font(.caption) }
                            Button("Cancel pending upload",role:.destructive) { store.cancel(item.id,user:user) }.disabled(busy)
                        }
                    }
                }
            }
        }
        .navigationTitle("Cloud synchronization")
        .confirmationDialog("Resolve collection conflict?",isPresented:Binding(get:{decision != nil},set:{if !$0 { decision=nil }}),titleVisibility:.visible,presenting:decision) { conflict in
            if conflict.remote != nil { Button(conflict.pending?.deleting == true ? "Confirm deletion" : "Keep local / pending version") { resolve(conflict,keepLocal:true) } }
            Button(conflict.remote == nil ? "Accept cloud deletion" : "Use cloud version",role:conflict.remote == nil ? .destructive : nil) { resolve(conflict,keepLocal:false) }
            Button("Cancel",role:.cancel) { decision=nil }
        } message:{ _ in Text("This choice replaces the conflicting version. A deleted collection UUID cannot be restored.") }
        .task { await refresh() }
        .refreshable { await refresh() }
        .confirmationDialog("Upload selected local book?",isPresented:Binding(get:{candidate != nil},set:{if !$0 { candidate=nil }}),titleVisibility:.visible,presenting:candidate) { book in
            Button("Upload \(book.title)") {
                guard scope.userID==user else { return }
                store.enqueue(book,user:user); candidate=nil
                Task { await refresh() }
            }
            Button("Cancel",role:.cancel) { candidate=nil }
        } message:{ _ in Text("This adds the existing collection UUID to your account, not a second local copy.") }
    }
    private func resolve(_ conflict:SyncDifference,keepLocal:Bool) {
        decision=nil
        do { try mutations.resolve(conflict,keepLocal:keepLocal,scope:scope,context:context); mutationError=nil; Task { await refresh() } }
        catch { mutationError=error.localizedDescription }
    }
    private func resolveCover(_ id:UUID,keepLocal:Bool) {
        do { try covers.resolve(id,keepLocal:keepLocal,scope:scope); mutationError=nil; Task { await covers.sync(scope:scope,ids:Set(books.map(\.id))) } }
        catch { mutationError=error.localizedDescription }
    }
    private func refresh() async {
        guard scope.userID==user else { return }
        do { _ = try await CloudBookReader.download(scope:scope,container:context.container) { !Task.isCancelled && scope.userID==user && phase == .active }; mutationError=nil }
        catch { mutationError=error.localizedDescription }
        await store.refresh(user:user,localIDs:Set(books.map(\.id)))
        await covers.sync(scope:scope,ids:Set(books.map(\.id)))
    }
}
