import SwiftUI

struct RootTabView: View {
    var body: some View {
        TabView {
            NavigationStack { LibraryView() }
                .tabItem { Label("Bookcase", systemImage: "books.vertical") }
            NavigationStack{RecommendView()}
                .tabItem{Label("Recommend",systemImage:"books.vertical")}
            NavigationStack { ReadingView() }
                .tabItem { Label("Reading", systemImage: "book") }
            NavigationStack {
                DiscoveryView()
            }.tabItem { Label("Scan", systemImage: "barcode.viewfinder") }
            NavigationStack { StatisticsView() }
                .tabItem { Label("Stats", systemImage: "chart.bar") }
            NavigationStack {
                PlaceholderView(title: "Profile", symbol: "person.crop.circle", detail: "Preferences and data management will appear here.")
            }.tabItem { Label("Profile", systemImage: "person.crop.circle") }
            NavigationStack{CollectionSyncSection()}.tabItem{Label("Sync", systemImage: "cloud")}
            NavigationStack{
                AccountSection()
            }.tabItem{Label("Log Out",systemImage: "person.crop.circle")}
        }.background {
            CollectionImportWorker()
            ReadingTrackerWorker()
        }
    }
}

// Phase 2 discovery types are kept in this existing target member to avoid
// modifying project references or signing. Split into feature files later.
import VisionKit
import AVFoundation
import Vision
import UIKit

struct DiscoveryBook: Identifiable, Sendable {
    let id: String
    let title: String
    let author: String
    let isbn: String?
    let cover: URL?
}

private struct SearchResponse: Decodable {
    let docs: [SearchDocument]
}
private struct SearchDocument: Decodable {
    let key: String
    let title: String
    let author_name: [String]?
    let isbn: [String]?
    let cover_i: Int?
}

enum BookISBN {
    static func normalized(_ value: String) -> String {
        value.filter { !$0.isWhitespace && $0 != "-" }.uppercased()
    }
    static func valid(_ value: String) -> Bool {
        let s = normalized(value)
        let bytes = Array(s.utf8)
        guard bytes.count == 10 || bytes.count == 13 else { return false }
        if bytes.count == 13 && !s.hasPrefix("978") && !s.hasPrefix("979") { return false }
        var sum = 0
        for (i, c) in bytes.enumerated() {
            let n: Int
            if (48...57).contains(c) { n = Int(c - 48) }
            else if bytes.count == 10 && i == 9 && c == 88 { n = 10 }
            else { return false }
            sum += n * (bytes.count == 10 ? 10-i : (i.isMultiple(of: 2) ? 1 : 3))
        }
        return sum % (bytes.count == 10 ? 11 : 10) == 0
    }
}

private enum DiscoveryError: LocalizedError {
    case badResponse, http(Int)
    var errorDescription: String? {
        switch self {
        case .badResponse: return "The book service returned an unexpected response."
        case .http(let code): return code == 429 ? "Too many requests. Please try again shortly." : "Book service unavailable (HTTP \(code)). Try again later."
        }
    }
}

private enum OpenLibraryService {
    static func search(_ term: String) async throws -> [DiscoveryBook] {
        let normalized = BookISBN.normalized(term)
        let exact = BookISBN.valid(normalized)
        var components = URLComponents(string: "https://openlibrary.org/search.json")!
        components.queryItems = [URLQueryItem(name: "q", value: exact ? "isbn:\(normalized)" : term),
                                 URLQueryItem(name: "fields", value: "key,title,author_name,isbn,cover_i"),
                                 URLQueryItem(name: "limit", value: "20")]
        var request = URLRequest(url: components.url!, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw DiscoveryError.badResponse }
        guard (200...299).contains(http.statusCode) else { throw DiscoveryError.http(http.statusCode) }
        let decoded = try JSONDecoder().decode(SearchResponse.self, from: data)
        // Work-level search results can contain many editions. Never guess an ISBN
        // from a title search; only retain the exact ISBN the user supplied.
        var seen = Set<String>()
        return decoded.docs.compactMap { doc in
            guard seen.insert(doc.key).inserted else { return nil }
            let cover = doc.cover_i.flatMap { URL(string: "https://covers.openlibrary.org/b/id/\($0)-M.jpg?default=false") }
            return DiscoveryBook(id: doc.key, title: doc.title, author: doc.author_name?.joined(separator: ", ") ?? "", isbn: exact ? normalized : nil, cover: cover)
        }
    }
}

struct DiscoveryView: View {
    @State private var query = ""
    @State private var results: [DiscoveryBook] = []
    @State private var selected: DiscoveryBook?
    @State private var manual = false
    @State private var scanning = false
    @State private var loading = false
    @State private var searched = false
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    @State private var lastRequest: Date?
    @State private var requestID = UUID()
    var body: some View {
        List {
            Section("Find a book") {
                TextField("Title, author or ISBN", text: $query)
                    .submitLabel(.search).onSubmit { search() }
                    .autocorrectionDisabled()
                Button { search() } label: { Label("Search Open Library", systemImage: "magnifyingglass") }
                    .disabled(loading || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button { Task { await openCamera() } } label: { Label("Scan ISBN barcode", systemImage: "barcode.viewfinder") }
                Button { manual = true } label: { Label("Add manually", systemImage: "plus") }
            }
            if loading { Section { ProgressView("Searching…") } }
            if let error { Section { Text(error).foregroundStyle(.secondary) } }
            if searched && !loading && results.isEmpty && error == nil {
                Section { Text("No books found. Try another search or add manually.") }
            }
            if !results.isEmpty {
                Section("Results from Open Library") {
                    ForEach(results) { book in
                        Button { selected = book } label: {
                            HStack(alignment: .top, spacing: 12) {
                                AsyncImage(url: book.cover) { phase in
                                    if case .success(let image) = phase { image.resizable().scaledToFit() }
                                    else { Image(systemName: "book.closed").foregroundStyle(.secondary) }
                                }.frame(width: 48, height: 70)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(book.title).font(.headline).foregroundStyle(.primary)
                                    Text(book.author).font(.subheadline).foregroundStyle(.secondary)
                                    if let isbn = book.isbn { Text(isbn).font(.caption).foregroundStyle(.secondary) }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain)
                    }
                }
            }
            Section { Text("Search terms and ISBNs are sent to Open Library. Camera images stay on your device.").font(.footnote).foregroundStyle(.secondary) }
        }
        .navigationTitle("Discover")
        .sheet(item: $selected) { book in NavigationStack { AddBookView(discovery: book) } }
        .sheet(isPresented: $manual) { NavigationStack { AddBookView(discovery: BookISBN.valid(query) ? DiscoveryBook(id: "manual", title: "", author: "", isbn: BookISBN.normalized(query), cover: nil) : nil) } }
        .sheet(isPresented: $scanning) {
            NavigationStack {
                BarcodeScanner(onCode: { code in scanning = false; query = code; search() }, onFailure: { message in scanning = false; error = message })
                    .ignoresSafeArea(edges: .bottom)
                    .navigationTitle("Scan ISBN")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { scanning = false } } }
            }
        }
        .onDisappear { task?.cancel(); requestID = UUID(); loading = false }
    }
    @MainActor private func openCamera() async {
        error = nil
        guard DataScannerViewController.isSupported else { error = "Camera scanning is not supported on this device. Use search or manual entry."; return }
        let allowed: Bool
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: allowed = true
        case .notDetermined: allowed = await AVCaptureDevice.requestAccess(for: .video)
        default: allowed = false
        }
        guard allowed else { error = "Camera access is disabled. Enable it in Settings for Bookcase, or use search."; return }
        guard DataScannerViewController.isAvailable else { error = "The camera is currently unavailable. Try again or enter the ISBN manually."; return }
        scanning = true
    }
    private func search() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        task?.cancel()
        let id = UUID(); requestID = id
        loading = true; searched = true; error = nil; results = []
        task = Task { @MainActor in
            do {
                if let lastRequest {
                    let delay = max(0, 1.1 - Date().timeIntervalSince(lastRequest))
                    if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                }
                try Task.checkCancellation()
                self.lastRequest = Date()
                let found = try await OpenLibraryService.search(term)
                try Task.checkCancellation()
                guard requestID == id else { return }
                results = found; loading = false
            } catch {
                guard !Task.isCancelled, requestID == id else { return }
                self.error = error.localizedDescription; loading = false
            }
        }
    }
}

private struct BarcodeScanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    let onFailure: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.ean13])], qualityLevel: .balanced, recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: true, isPinchToZoomEnabled: true, isGuidanceEnabled: true, isHighlightingEnabled: true)
        controller.delegate = context.coordinator
        do { try controller.startScanning() }
        catch { DispatchQueue.main.async { onFailure(error.localizedDescription) } }
        return controller
    }
    func updateUIViewController(_ uiViewController: DataScannerViewController, context: Context) { context.coordinator.parent = self }
    static func dismantleUIViewController(_ uiViewController: DataScannerViewController, coordinator: Coordinator) { uiViewController.stopScanning() }
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var parent: BarcodeScanner
        private var delivered = false
        init(_ parent: BarcodeScanner) { self.parent = parent }
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !delivered else { return }
            for item in addedItems {
                if case .barcode(let barcode) = item, let raw = barcode.payloadStringValue, BookISBN.valid(raw), BookISBN.normalized(raw).count == 13 {
                    delivered = true; dataScanner.stopScanning(); parent.onCode(BookISBN.normalized(raw)); return
                }
            }
        }
        func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            guard !delivered else { return }
            delivered = true; parent.onFailure(error.localizedDescription)
        }
    }
}
