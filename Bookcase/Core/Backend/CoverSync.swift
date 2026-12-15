import Foundation
import SwiftUI
import SwiftData
import UIKit
import CryptoKit
import Supabase

private struct CoverRef: Codable, Sendable { let id:UUID; let revision:Int64; let path:String?; let checksum:String? }
private struct CoverSnapshot: Decodable, Sendable { let rows:[CoverRef]; let garbage:[String] }
private struct CoverRetire: Encodable, Sendable { let p_expected_user:UUID; let p_path:String }
private struct CoverAccount: Encodable, Sendable { let p_expected_user:UUID }
private struct CoverWrite: Encodable, Sendable {
    let p_expected_user:UUID; let p_item_id:UUID; let p_revision:Int64; let p_path:String?; let p_checksum:String?
    enum CodingKeys:String,CodingKey { case p_expected_user,p_item_id,p_revision,p_path,p_checksum }
    func encode(to encoder:Encoder) throws {
        var c=encoder.container(keyedBy:CodingKeys.self)
        try c.encode(p_expected_user,forKey:.p_expected_user); try c.encode(p_item_id,forKey:.p_item_id); try c.encode(p_revision,forKey:.p_revision); try c.encode(p_path,forKey:.p_path); try c.encode(p_checksum,forKey:.p_checksum)
    }
}
private struct CoverBaseline: Codable { let revision:Int64; let localHash:String? }
private struct CoverIntent: Codable { let revision:Int64; let localHash:String?; let path:String?; let checksum:String? }
private struct CoverDisk: Codable { var baseline:[UUID:CoverBaseline]=[:]; var intents:[UUID:CoverIntent]=[:]; var abandoned:Set<String>=[] }
private enum CoverFailure:LocalizedError { case invalid, conflict, account
    var errorDescription:String? { switch self { case .invalid: "Invalid cover data or reference."; case .conflict: "Cover changed on both devices. Local file retained; resolve in Sync."; case .account: "Account changed." } }
}
@MainActor final class CoverImageChanges:ObservableObject {
    static let shared=CoverImageChanges()
    @Published private(set) var imageRevisions:[String:Int]=[:]
    func didChangeImage(scope:LibraryScope,revision:Int) { imageRevisions[scope.key]=revision }
}
@MainActor final class CoverSyncStore:ObservableObject {
    static let shared=CoverSyncStore()
    @Published private(set) var running:Set<UUID>=[]
    @Published private(set) var errors:[UUID:String]=[:]
    @Published private(set) var pending:[UUID:Int]=[:]
    @Published private(set) var downloads:[UUID:Int]=[:]
    @Published private(set) var conflicts:[UUID:Set<UUID>]=[:]
    private var remote:[UUID:[UUID:CoverRef]]=[:]
    private static func hash(_ data:Data)->String { SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined() }
    private func stateURL(_ scope:LibraryScope)->URL { scope.directory.appendingPathComponent("CoverSync-v1.json") }
    private func load(_ scope:LibraryScope)throws->CoverDisk {
        let url=stateURL(scope); guard FileManager.default.fileExists(atPath:url.path) else { return .init() }
        return try JSONDecoder().decode(CoverDisk.self,from:Data(contentsOf:url))
    }
    private func save(_ disk:CoverDisk,_ scope:LibraryScope)throws {
        try FileManager.default.createDirectory(at:scope.directory,withIntermediateDirectories:true)
        try JSONEncoder().encode(disk).write(to:stateURL(scope),options:.atomic)
        if let user=scope.userID { pending[user]=disk.intents.count }
    }
    static func removalMarker(_ id:UUID,_ scope:LibraryScope)->URL { scope.coversDirectory.appendingPathComponent(id.uuidString+".removed") }
    static func markRemoval(_ id:UUID,_ scope:LibraryScope)throws {
        guard scope.userID != nil else { return }
        try FileManager.default.createDirectory(at:scope.coversDirectory,withIntermediateDirectories:true)
        try Data(UUID().uuidString.utf8).write(to:removalMarker(id,scope),options:.atomic)
    }
    static func clearRemoval(_ id:UUID,_ scope:LibraryScope) { try? FileManager.default.removeItem(at:removalMarker(id,scope)) }
    private func marker(_ id:UUID,_ scope:LibraryScope)->Data? { try? Data(contentsOf:Self.removalMarker(id,scope)) }
    private func bytes(_ id:UUID,_ scope:LibraryScope)throws->Data? {
        let url=CoverStore.file(id,scope:scope); guard FileManager.default.fileExists(atPath:url.path) else { return nil }
        return try Data(contentsOf:url)
    }
    private func localHash(_ id:UUID,_ scope:LibraryScope)throws->String? { try bytes(id,scope).map(Self.hash) }
    private func validPath(_ path:String,_ user:UUID,_ id:UUID)->Bool {
        let prefix=user.uuidString.lowercased()+"/"+id.uuidString.lowercased()+"/"
        return path.hasPrefix(prefix) && path.hasSuffix(".jpg") && UUID(uuidString:String(path.dropFirst(prefix.count).dropLast(4))) != nil
    }
    private func compressed(_ data:Data)throws->Data {
        guard let image=UIImage(data:data),image.size.width>1,image.size.height>1 else { throw CoverFailure.invalid }
        let ratio=min(1,800/max(image.size.width,image.size.height)); let size=CGSize(width:image.size.width*ratio,height:image.size.height*ratio)
        let fmt=UIGraphicsImageRendererFormat(); fmt.scale=1; fmt.opaque=true
        let resized=UIGraphicsImageRenderer(size:size,format:fmt).image { ctx in UIColor.white.setFill(); ctx.cgContext.fill(CGRect(origin:.zero,size:size)); image.draw(in:CGRect(origin:.zero,size:size)) }
        guard let jpeg=resized.jpegData(compressionQuality:0.8),jpeg.count<=2_000_000 else { throw CoverFailure.invalid }; return jpeg
    }
    private func verify(_ user:UUID)throws { try Task.checkCancellation(); guard SupabaseManager.shared.client.auth.currentSession?.user.id==user else { throw CoverFailure.account } }
    func resolve(_ id:UUID,keepLocal:Bool,scope:LibraryScope)throws {
        guard let user=scope.userID,!running.contains(user),conflicts[user]?.contains(id)==true,let row=remote[user]?[id] else { throw CoverFailure.conflict }
        try verify(user)
        var disk=try load(scope)
        let hash=try localHash(id,scope)
        if keepLocal {
            disk.baseline[id] = .init(revision:row.revision,localHash:nil)
        } else {
            // Keep the current image until the verified cloud image arrives.
            disk.baseline[id] = .init(revision:-1,localHash:hash)
            Self.clearRemoval(id,scope)
        }
        if let path=disk.intents[id]?.path { disk.abandoned.insert(path) }; disk.intents[id]=nil; try save(disk,scope); conflicts[user]?.remove(id)
    }
    func sync(scope:LibraryScope,ids:Set<UUID>) async {
        guard let user=scope.userID,!running.contains(user) else { return }
        running.insert(user); defer { running.remove(user) }
        do {
            var disk=try load(scope)
            var dirty=Set(disk.intents.keys)
            for id in ids {
                let hash=try localHash(id,scope)
                if marker(id,scope) != nil || (hash != nil && hash != disk.baseline[id]?.localHash) { dirty.insert(id) }
            }
            pending[user]=dirty.count
            let c=try await ReviewCommunity.client(user); try verify(user)
            let snapshot:CoverSnapshot=try await c.rpc("bookcase_cover_snapshot",params:CoverAccount(p_expected_user:user)).execute().value
            try verify(user)
            guard Set(snapshot.rows.map(\.id)).count==snapshot.rows.count else { throw CoverFailure.invalid }
            remote[user]=Dictionary(uniqueKeysWithValues:snapshot.rows.map{($0.id,$0)})
            let bucket=c.storage.from("book-covers")
            let obsolete=disk.intents.filter{!ids.contains($0.key) && remote[user]?[$0.key]==nil}
            for (id,intent) in obsolete {
                if let path=intent.path { disk.abandoned.insert(path) }
                disk.intents[id]=nil; disk.baseline[id]=nil
            }
            if !obsolete.isEmpty { try save(disk,scope) }
            var problems:Set<UUID>=[]; var failed:[String]=[]
            downloads[user]=0
            for row in snapshot.rows where ids.contains(row.id) {
                do {
                    try verify(user)
                    let id=row.id; let local=try bytes(id,scope); let hash=local.map(Self.hash); let removal=marker(id,scope); let explicitRemoval=removal != nil
                    if let path=row.path { guard validPath(path,user,id),row.checksum != nil else { throw CoverFailure.invalid } }
                    let base=disk.baseline[id]
                    if let intent=disk.intents[id],row.path==intent.path,row.checksum==intent.checksum,row.revision>intent.revision {
                        disk.baseline[id] = .init(revision:row.revision,localHash:intent.localHash); disk.intents[id]=nil
                        if intent.path==nil,explicitRemoval,hash==intent.localHash { CoverStore.remove(id,scope:scope); Self.clearRemoval(id,scope) }
                        try save(disk,scope); continue
                    }
                    let changed = explicitRemoval || (hash != nil && hash != base?.localHash)
                    let remoteChanged = row.revision != (base?.revision ?? 0)
                    if !explicitRemoval, let hash, hash==row.checksum, remoteChanged {
                        if let old=disk.intents[id]?.path,old != row.path { disk.abandoned.insert(old) }
                        disk.baseline[id] = .init(revision:row.revision,localHash:hash); disk.intents[id]=nil; try save(disk,scope); continue
                    }
                    if explicitRemoval && row.path==nil {
                        CoverStore.remove(id,scope:scope); Self.clearRemoval(id,scope)
                        if let old=disk.intents[id]?.path { disk.abandoned.insert(old) }
                        disk.baseline[id] = .init(revision:row.revision,localHash:nil); disk.intents[id]=nil; try save(disk,scope); continue
                    }
                    // First installation: prefer existing local file only if remote is empty.
                    if changed && remoteChanged && (hash != row.checksum || explicitRemoval) {
                        problems.insert(id); continue
                    }
                    if changed && !remoteChanged {
                        let jpeg:Data? = explicitRemoval ? nil : try local.map { try compressed($0) }
                        let checksum=jpeg.map(Self.hash)
                        var intent=disk.intents[id]
                        if intent?.localHash != hash || intent?.checksum != checksum || intent?.revision != row.revision || intent == nil {
                            if let old=intent?.path { disk.abandoned.insert(old) }
                            let path=jpeg.map{_ in user.uuidString.lowercased()+"/"+id.uuidString.lowercased()+"/"+UUID().uuidString.lowercased()+".jpg"}
                            intent = .init(revision:row.revision,localHash:hash,path:path,checksum:checksum)
                            disk.intents[id]=intent; try save(disk,scope)
                        }
                        guard let intent else { throw CoverFailure.invalid }
                        if let jpeg,let path=intent.path {
                            do { _ = try await bucket.upload(path:path,file:jpeg,options:FileOptions(contentType:"image/jpeg",upsert:false)) }
                            catch { let existing=try await bucket.download(path:path); guard Self.hash(existing)==checksum else { throw error } }
                        }
                        try verify(user)
                        guard try localHash(id,scope)==hash,marker(id,scope)==removal else { continue }
                        let result:String=try await c.rpc("bookcase_set_cover",params:CoverWrite(p_expected_user:user,p_item_id:id,p_revision:row.revision,p_path:intent.path,p_checksum:intent.checksum)).execute().value
                        try verify(user)
                        guard result=="applied" else { problems.insert(id); continue }
                        disk.baseline[id] = .init(revision:row.revision+1,localHash:hash); disk.intents[id]=nil
                        if explicitRemoval,marker(id,scope)==removal,try localHash(id,scope)==hash { CoverStore.remove(id,scope:scope); Self.clearRemoval(id,scope); disk.baseline[id] = .init(revision:row.revision+1,localHash:nil) }
                        try save(disk,scope)
                    } else if let path=row.path,let checksum=row.checksum,(remoteChanged || hash==nil) {
                        downloads[user,default:0]+=1
                        let data=try await bucket.download(path:path); try verify(user)
                        guard data.count<=2_000_000,Self.hash(data)==checksum,UIImage(data:data) != nil else { throw CoverFailure.invalid }
                        guard try localHash(id,scope)==hash,marker(id,scope)==removal else { continue }
                        let destination=CoverStore.file(id,scope:scope)
                        try FileManager.default.createDirectory(at:destination.deletingLastPathComponent(),withIntermediateDirectories:true)
                        try data.write(to:destination,options:.atomic); CoverStore.notify(scope)
                        if let old=disk.intents[id]?.path,old != row.path { disk.abandoned.insert(old) }
                        disk.baseline[id] = .init(revision:row.revision,localHash:checksum); disk.intents[id]=nil; try save(disk,scope)
                        downloads[user,default:0]-=1
                    } else if row.path==nil && remoteChanged && !changed {
                        CoverStore.remove(id,scope:scope); Self.clearRemoval(id,scope)
                        if let old=disk.intents[id]?.path { disk.abandoned.insert(old) }
                        disk.baseline[id] = .init(revision:row.revision,localHash:nil); disk.intents[id]=nil; try save(disk,scope)
                    }
                } catch is CancellationError { return }
                catch { failed.append("\(row.id.uuidString.prefix(8)): \(error.localizedDescription)") }
            }
            // A superseded upload may have reached Storage before publication. Retire only unreferenced paths.
            for path in Array(disk.abandoned) {
                try verify(user)
                do {
                    let _:Bool=try await c.rpc("bookcase_retire_unpublished_cover",params:CoverRetire(p_expected_user:user,p_path:path)).execute().value
                    try verify(user); disk.abandoned.remove(path); try save(disk,scope)
                } catch { failed.append("Cover retirement: \(error.localizedDescription)") }
            }
            for path in snapshot.garbage {
                try verify(user)
                do { _ = try await bucket.remove(paths:[path]) } catch { failed.append("Cover cleanup: \(error.localizedDescription)") }
            }
            conflicts[user]=problems
            var remaining=Set(disk.intents.keys)
            for id in ids { let hash=try localHash(id,scope); if marker(id,scope) != nil || (hash != nil && hash != disk.baseline[id]?.localHash) { remaining.insert(id) } }
            pending[user]=remaining.count
            errors[user]=(failed + (problems.isEmpty ? [] : ["\(problems.count) cover conflict(s); local images preserved."])).isEmpty ? nil : (failed + (problems.isEmpty ? [] : ["\(problems.count) cover conflict(s); local images preserved."])).joined(separator:"\n")
        } catch is CancellationError { return }
        catch { errors[user]=error.localizedDescription }
    }
}
