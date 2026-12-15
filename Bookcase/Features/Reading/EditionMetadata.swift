import Foundation
import SwiftUI
import Supabase

// Exact-edition matching, including ISBN-10/ISBN-13 equivalence.
enum EditionISBN {
    static func canonical(_ raw:String?) -> String? {
        guard let raw else{return nil}
        var s=raw.filter{!$0.isWhitespace && $0 != "-"}.uppercased()
        let bytes=Array(s.utf8)
        if bytes.count==10 {
            var sum=0
            for (i,b) in bytes.enumerated(){
                guard (48...57).contains(b) || (i==9 && b==88) else{return nil}
                sum += (b==88 ? 10 : Int(b-48))*(10-i)
            }
            guard sum%11==0 else{return nil}
            s="978"+s.prefix(9)
            let sum13=s.utf8.enumerated().reduce(0){$0+Int($1.element-48)*($1.offset.isMultiple(of:2) ? 1:3)}
            return s+String((10-sum13%10)%10)
        }
        guard bytes.count==13,(s.hasPrefix("978") || s.hasPrefix("979")),bytes.allSatisfy({(48...57).contains($0)}) else{return nil}
        let sum=bytes.enumerated().reduce(0){$0+Int($1.element-48)*($1.offset.isMultiple(of:2) ? 1:3)}
        return sum%10==0 ? s:nil
    }
}
private struct EditionCacheRPC:Encodable,Sendable {let p_expected_user:UUID;let p_isbn:String}
private struct EditionLookupBody:Encodable,Sendable {let expected_user:UUID;let isbn:String}
struct EditionChoice:Identifiable,Sendable {
    var id:String{isbn}
    let isbn:String
    let title:String
    let publisher:String?
    let publicationDate:String?
    let format:String?
    let pages:Int?
}
enum EditionLookupError:LocalizedError {
    case invalidISBN,badResponse,wrongEdition,unavailable,invalidWork
    var errorDescription:String? {
        switch self {
        case .invalidISBN: "Enter a valid ISBN-10 or ISBN-13."
        case .badResponse: "Edition metadata is temporarily unavailable. You can enter totals manually."
        case .wrongEdition: "Open Library did not confirm the requested edition."
        case .unavailable: "Edition metadata could not be fetched. Try again later or enter totals manually."
        case .invalidWork: "This search result does not have a valid Open Library work ID."
        }
    }
}
@MainActor enum EditionMetadataService {
    // Limit direct guest/edition-list requests. Signed-in ISBN requests have a
    // server-side throttle and shared cache; no service-role secret ships in iOS.
    private static var nextDirectRequest=Date.distantPast
    static func lookup(_ raw:String,scope:LibraryScope)async throws->EditionMetadata {
        guard let isbn=EditionISBN.canonical(raw) else{throw EditionLookupError.invalidISBN}
        if let user=scope.userID {
            let client=try await ReviewCommunity.client(user)
            let cached:EditionMetadata?=try await client.rpc("bookcase_cached_edition",params:EditionCacheRPC(p_expected_user:user,p_isbn:isbn)).execute().value
            guard SupabaseManager.shared.client.auth.currentSession?.user.id==user else{throw ReadingTrackerError.account}
            if let cached,cached.cache_fresh==true {return cached}
            do {
                let result:EditionMetadata=try await client.functions.invoke("bookcase-edition-metadata",options:FunctionInvokeOptions(body:EditionLookupBody(expected_user:user,isbn:isbn)))
                try Task.checkCancellation()
                guard SupabaseManager.shared.client.auth.currentSession?.user.id==user else{throw ReadingTrackerError.account}
                guard result.isbn==isbn else{throw EditionLookupError.wrongEdition}
                // The server may preserve a known catalog value over Open Library's
                // latest record; re-read that canonical projection when available.
                let saved:EditionMetadata?=try? await client.rpc("bookcase_cached_edition",params:EditionCacheRPC(p_expected_user:user,p_isbn:isbn)).execute().value
                guard SupabaseManager.shared.client.auth.currentSession?.user.id==user else{throw ReadingTrackerError.account}
                return saved ?? result
            }catch {
                try Task.checkCancellation()
                guard SupabaseManager.shared.client.auth.currentSession?.user.id==user else{throw ReadingTrackerError.account}
                if let cached,cached.found{return cached}
                throw EditionLookupError.unavailable
            }
        }
        let (data,code)=try await direct("https://openlibrary.org/isbn/\(isbn).json")
        if code==404{return EditionMetadata(isbn:isbn)}
        guard code==200,let raw=try JSONSerialization.jsonObject(with:data) as? [String:Any] else{throw EditionLookupError.badResponse}
        return try parse(raw,isbn:isbn)
    }
    private static func direct(_ address:String)async throws->(Data,Int){
        guard let url=URL(string:address) else{throw EditionLookupError.badResponse}
        let reserved=max(Date(),nextDirectRequest);nextDirectRequest=reserved.addingTimeInterval(1.2)
        let delay=reserved.timeIntervalSinceNow
        if delay>0{try await Task.sleep(for:.seconds(delay))}
        try Task.checkCancellation()
        var req=URLRequest(url:url,cachePolicy:.useProtocolCachePolicy,timeoutInterval:15)
        req.setValue("application/json",forHTTPHeaderField:"Accept")
        let contact=Bundle.main.object(forInfoDictionaryKey:"OpenLibraryContactEmail") as? String
        req.setValue(contact.map{"Bookcase/0.5.9.3 (\($0))"} ?? "Bookcase/0.5.9.3",forHTTPHeaderField:"User-Agent")
        let (data,response)=try await URLSession.shared.data(for:req)
        guard let http=response as? HTTPURLResponse,data.count<=2_000_000 else{throw EditionLookupError.badResponse}
        return(data,http.statusCode)
    }
    private static func clean(_ value:Any?,limit:Int=500)->String?{
        guard let value=value as? String else{return nil}
        let s=value.replacingOccurrences(of:"\u{0}",with:"").trimmingCharacters(in:.whitespacesAndNewlines)
        return s.isEmpty ? nil:String(s.prefix(limit))
    }
    private static func identifiers(_ raw:[String:Any])->[String]{
        ((raw["isbn_13"] as? [String] ?? [])+(raw["isbn_10"] as? [String] ?? [])).compactMap{EditionISBN.canonical($0)}
    }
    static func chapterCount(_ items:[EditionTOCItem],truncated:Bool=false)->Int?{
        guard !truncated,let regex=try? NSRegularExpression(pattern:"^chapter\\s+(\\d+)(?=$|[\\s.:-])",options:.caseInsensitive) else{return nil}
        var numbers:[Int]=[]
        for item in items {
            let fields=[item.label,item.title].compactMap{$0}
            let values=fields.compactMap { s -> Int? in
                let range=NSRange(s.startIndex..<s.endIndex,in:s)
                guard let m=regex.firstMatch(in:s,range:range),let number=Range(m.range(at:1),in:s) else{return nil}
                return Int(s[number])
            }
            if values.isEmpty {
                if fields.contains(where:{$0.range(of:"^chapter\\b",options:[.regularExpression,.caseInsensitive]) != nil}){return nil}
                continue
            }
            guard let n=values.first,values.allSatisfy({$0==n}) else{return nil}
            numbers.append(n)
        }
        return numbers.count>=2 && numbers.enumerated().allSatisfy{$0.element==$0.offset+1} ? numbers.count:nil
    }
    private static func parse(_ raw:[String:Any],isbn:String)throws->EditionMetadata {
        guard identifiers(raw).contains(isbn),let key=raw["key"] as? String,
              key.range(of:"^/(books|b)/OL[0-9]+M$",options:.regularExpression) != nil,let id=key.split(separator:"/").last else{throw EditionLookupError.wrongEdition}
        let list=raw["table_of_contents"] as? [Any] ?? []
        let toc=list.prefix(300).compactMap{ item -> EditionTOCItem? in
            let d=item as? [String:Any] ?? [:]
            let title=clean(item is String ? item:d["title"]),label=clean(d["label"],limit:150)
            guard title != nil || label != nil else{return nil}
            return EditionTOCItem(title:title,label:label,level:d["level"] as? Int,pagenum:clean(d["pagenum"],limit:50))
        }
        let pages=(raw["number_of_pages"] as? Int).flatMap{(1...100000).contains($0) ? $0:nil}
        return EditionMetadata(isbn:isbn,found:true,title:clean(raw["title"]),page_count:pages,chapter_count:chapterCount(toc,truncated:list.count>300),table_of_contents:toc.isEmpty ? nil:toc,open_library_edition_id:String(id),publisher:clean((raw["publishers"] as? [String] ?? []).joined(separator:", ")),publication_date:clean(raw["publish_date"],limit:150),physical_format:clean(raw["physical_format"],limit:150),metadata_source:"Open Library",metadata_updated_at:ISO8601DateFormatter().string(from:Date()))
    }
    static func editions(workKey:String)async throws->[EditionChoice]{
        let id=workKey.split(separator:"/").last.map(String.init) ?? ""
        guard id.range(of:"^OL[0-9]+W$",options:.regularExpression) != nil else{throw EditionLookupError.invalidWork}
        let (data,code)=try await direct("https://openlibrary.org/works/\(id)/editions.json?limit=30")
        guard code==200,let root=try JSONSerialization.jsonObject(with:data) as? [String:Any],let list=root["entries"] as? [[String:Any]] else{throw EditionLookupError.badResponse}
        var seen=Set<String>()
        return list.compactMap{raw in
            guard let isbn=identifiers(raw).first,seen.insert(isbn).inserted,let title=clean(raw["title"]) else{return nil}
            let pages=(raw["number_of_pages"] as? Int).flatMap{(1...100000).contains($0) ? $0:nil}
            return EditionChoice(isbn:isbn,title:title,publisher:clean((raw["publishers"] as? [String] ?? []).joined(separator:", ")),publicationDate:clean(raw["publish_date"],limit:150),format:clean(raw["physical_format"],limit:150),pages:pages)
        }
    }
}

@MainActor struct EditionPickerView:View {
    let workKey:String
    let select:(EditionChoice)->Void
    @Environment(\.dismiss) private var dismiss
    @State private var choices:[EditionChoice]=[]
    @State private var loading=true
    @State private var error:String?
    var body:some View {
        List {
            Section{Text("Choose the edition matching your copy. Page counts can differ by edition. If it is not listed, enter its ISBN manually.").font(.caption).foregroundStyle(.secondary)}
            if loading{ProgressView("Finding editions…")}
            if let error{Text(error).foregroundStyle(.secondary)}
            if !loading && error==nil && choices.isEmpty{Text("No ISBN editions were found in the first 30 results.")}
            ForEach(choices){choice in
                Button{select(choice);dismiss()}label:{
                    VStack(alignment:.leading,spacing:4){
                        Text(choice.title).foregroundStyle(.primary)
                        Text([choice.publisher,choice.publicationDate,choice.format,choice.pages.map{"\($0) pages"}].compactMap{$0}.joined(separator:" · ")).font(.caption).foregroundStyle(.secondary)
                        Text(choice.isbn).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
        }.navigationTitle("Choose edition")
        .toolbar{ToolbarItem(placement:.cancellationAction){Button("Cancel"){dismiss()}}}
        .task{do{choices=try await EditionMetadataService.editions(workKey:workKey)}catch{if !Task.isCancelled{self.error=error.localizedDescription}};loading=false}
    }
}
