import Foundation
import SwiftUI
import SwiftData
import Charts
import UserNotifications
import Supabase

private enum ReadingDisplay {
    static func duration(_ seconds:Int) -> String {
        if seconds < 60 { return "\(seconds) sec" }
        let h=seconds/3600, m=(seconds/60)%60
        return h == 0 ? "\(m) min" : "\(h)h \(m)m"
    }
    static func clock(_ seconds:Int) -> String { String(format:"%02d:%02d:%02d",seconds/3600,(seconds/60)%60,seconds%60) }
    static func progress(_ value:Double) -> String { value.formatted(.percent.precision(.fractionLength(0))) }
}

// Reuse the collection's existing durable optimistic-edit path. Reading history
// has its own queue: a status update failure never discards a saved reading log.
@MainActor private enum ReadingBookStatus {
    static func set(_ status:ReadingStatus,item:UUID,scope:LibraryScope,context:ModelContext) throws {
        guard let book=try context.fetch(FetchDescriptor<Book>()).first(where:{$0.id==item}), !CollectionMutationStore.shared.hiddenIDs(scope.userID).contains(item) else { throw ReadingTrackerError.missingBook }
        guard book.status != status else { return }
        guard !context.hasChanges else { throw ReadingTrackerError.busy }
        var queued=false
        if let user=scope.userID {
            guard SupabaseManager.shared.client.auth.currentSession?.user.id == user else { throw ReadingTrackerError.account }
            queued=try CollectionMutationStore.shared.enqueueEdit(book,metadata:SyncMetadata(title:book.title,author:book.author,isbn:book.isbn ?? "",status:status.rawValue),user:user)
        }
        do { book.status=status; try context.save() } catch { context.rollback(); throw error }
        if queued, let user=scope.userID {
            let container=context.container
            Task { _=try? await CloudBookReader.download(scope:scope,container:container) { !Task.isCancelled && SupabaseManager.shared.client.auth.currentSession?.user.id == user } }
        }
    }
}

private enum ReadingPeriod:String,CaseIterable,Identifiable {
    case day="Day",week="Week",month="Month",year="Year"
    var id:String { rawValue }
    var unit:Calendar.Component { switch self { case .day: .day; case .week: .weekOfYear; case .month: .month; case .year: .year } }
    var chartUnit:Calendar.Component { self == .year ? .month : (self == .day ? .hour : .day) }
}
private struct ReadingChartBin:Identifiable {
    let id:Date
    let seconds:Int
    let pages:Int
}
@MainActor struct ReadingView:View {
    @Query(sort:\Book.dateAdded,order:.reverse) private var allBooks:[Book]
    @Environment(\.libraryScope) private var scope
    @Environment(\.modelContext) private var context
    @ObservedObject private var mutations=CollectionMutationStore.shared
    @ObservedObject private var tracker=ReadingTracker.shared
    @State private var editor:ReadingEditorRequest?
    @State private var message:String?
    @State private var period:ReadingPeriod = .week
    @State private var goals=false
    @State private var allHistory=false
    private var books:[Book] { let hidden=mutations.hiddenIDs(scope.userID); return allBooks.filter{!hidden.contains($0.id)} }
    private var logs:[ReadingLog] { tracker.logs(scope) }
    private var selectedLogs:[ReadingLog] {
        guard let interval=Calendar.current.dateInterval(of:period.unit,for:Date()) else { return [] }
        return logs.filter{interval.contains($0.date)}
    }
    private var bins:[ReadingChartBin] {
        let cal=Calendar.current
        let grouped=Dictionary(grouping:selectedLogs){cal.dateInterval(of:period.chartUnit,for:$0.date)?.start ?? cal.startOfDay(for:$0.date)}
        return grouped.map{day,values in ReadingChartBin(id:day,seconds:values.reduce(0){$0+$1.seconds},pages:values.reduce(0){$0+$1.pages})}.sorted{$0.id<$1.id}
    }
    var body:some View {
        List {
            if let timer=tracker.timer(scope) { Section("Active session") { ReadingActiveSession(timer:timer) { editor=$0 } } }
            activitySection
            goalSection
            Section("Currently reading") {
                let current=books.filter{$0.status == .reading}
                if current.isEmpty { Text("Choose a book below to start your reading journey.").foregroundStyle(.secondary) }
                ForEach(current) { book in
                    NavigationLink { ReadingBookView(book:book) } label: { ReadingBookRow(book:book) }
                    Button { start(book) } label: { Label("Start reading",systemImage:"play.circle") }.disabled(tracker.timer(scope) != nil).accessibilityLabel("Start reading \(book.title)")
                    Button { openNew(book) } label: { Label("Log reading manually",systemImage:"square.and.pencil") }.accessibilityLabel("Log reading for \(book.title)")
                }
            }
            ForEach(ReadingStatus.allCases.filter{$0 != .reading}) { status in
                let matching=books.filter{$0.status == status}
                if !matching.isEmpty { Section(status.title) { ForEach(matching) { book in NavigationLink { ReadingBookView(book:book) } label: { ReadingBookRow(book:book) } } } }
            }
            Section("Recent sessions") {
                if logs.isEmpty { Text("No sessions logged yet.").foregroundStyle(.secondary) }
                ForEach(Array(logs.prefix(allHistory ? logs.count : 10))) { log in
                    Button { editor=tracker.request(log,scope) } label: { ReadingLogRow(log:log) }
                }
                if logs.count>10 { Button(allHistory ? "Show recent 10" : "Show all \(logs.count) sessions") { allHistory.toggle() } }
            }
            ReadingSyncSection()
            if let message { Text(message).foregroundStyle(.red).font(.footnote) }
        }
        .navigationTitle("Reading")
        .onAppear{tracker.load(scope)}
        .refreshable{await tracker.sync(scope)}
        .sheet(item:$editor){ request in NavigationStack { ReadingLogEditor(request:request) } }
        .sheet(isPresented:$goals){NavigationStack { ReadingGoalsView() }}
    }
    private var activitySection:some View {
        Section("Reading activity") {
            Picker("Period",selection:$period){ForEach(ReadingPeriod.allCases){Text($0.rawValue).tag($0)}}.pickerStyle(.segmented)
            LabeledContent("Time read",value:ReadingDisplay.duration(selectedLogs.reduce(0){$0+$1.seconds}))
            LabeledContent("Pages read",value:String(selectedLogs.reduce(0){$0+$1.pages}))
            LabeledContent("Sessions",value:String(selectedLogs.count))
            LabeledContent("Current streak",value:"\(ReadingMetrics.streak(logs)) days")
            if bins.isEmpty { Text("Reading activity will appear here after your first session.").foregroundStyle(.secondary) }
            else {
                VStack(alignment:.leading,spacing:8) {
                    Text("Reading time · minutes").font(.caption.weight(.medium))
                    Chart(bins){bin in BarMark(x:.value("Date",bin.id,unit:period.chartUnit),y:.value("Minutes",Double(bin.seconds)/60))}.frame(height:145).accessibilityLabel("Reading time by \(period == .year ? "month" : period == .day ? "hour" : "day")")
                }
                VStack(alignment:.leading,spacing:8) {
                    Text("Pages read").font(.caption.weight(.medium))
                    Chart(bins){bin in BarMark(x:.value("Date",bin.id,unit:period.chartUnit),y:.value("Pages",bin.pages)).foregroundStyle(Color.teal)}.frame(height:145).accessibilityLabel("Pages read over selected period")
                }
            }
            NavigationLink("Activity calendar"){ReadingCalendar()}
        }
    }
    private var goalSection:some View {
        Section("Reading goals") {
            let today=logs.filter{Calendar.current.isDateInToday($0.date)}
            let settings=tracker.goals(scope)
            if settings.minutes>0 { let elapsed=today.reduce(0){$0+$1.seconds}; ProgressView("Daily minutes: \(elapsed/60)/\(settings.minutes)",value:min(1,Double(elapsed)/60/Double(settings.minutes))) }
            if settings.pages>0 { let pages=today.reduce(0){$0+$1.pages}; ProgressView("Daily pages: \(pages)/\(settings.pages)",value:min(1,Double(pages)/Double(settings.pages))) }
            if settings.annual>0 { let count=ReadingMetrics.completed(logs); ProgressView("Annual completions: \(count)/\(settings.annual)",value:min(1,Double(count)/Double(settings.annual))) }
            if settings.minutes==0 && settings.pages==0 && settings.annual==0 { Text("Set a goal at your own pace.").foregroundStyle(.secondary) }
            Button("Goals & reminders"){goals=true}
        }
    }
    private func openNew(_ book:Book) { editor=tracker.request(tracker.newLog(item:book.id,title:book.title,scope:scope),scope) }
    private func start(_ book:Book) {
        do { try tracker.start(tracker.newLog(item:book.id,title:book.title,scope:scope),scope); message=nil }
        catch { message=error.localizedDescription; return }
        do { try ReadingBookStatus.set(.reading,item:book.id,scope:scope,context:context) }
        catch { message="Timer started. Book status could not be changed: \(error.localizedDescription)" }
    }
}

@MainActor private struct ReadingBookRow:View {
    let book:Book
    @Environment(\.libraryScope) private var scope
    @ObservedObject private var tracker=ReadingTracker.shared
    var body:some View {
        HStack(alignment:.top,spacing:12){
            StoredCoverView(book:book).frame(width:48,height:70).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:4){
                Text(book.title).font(.headline)
                if !book.author.isEmpty { Text(book.author).font(.caption).foregroundStyle(.secondary) }
                if let progress=tracker.progress(item:book.id,scope:scope,isbn:book.isbn){ProgressView(value:progress){Text(ReadingDisplay.progress(progress)).font(.caption)}.accessibilityLabel("Reading progress")}
                let current=ReadingMetrics.current(tracker.logs(scope),item:book.id)
                if let page=current.compactMap(\.endPage).first { Text("Page \(page)").font(.caption).foregroundStyle(.secondary) }
            }
        }.accessibilityElement(children:.combine)
    }
}
@MainActor private struct ReadingLogRow:View {
    let log:ReadingLog
    var body:some View {
        VStack(alignment:.leading,spacing:4){
            Text(log.title).font(.subheadline.weight(.medium))
            Text("Read \(log.journey) · \(log.date.formatted(date:.abbreviated,time:.omitted))").font(.caption).foregroundStyle(.secondary)
            Text("\(ReadingDisplay.duration(log.seconds)) · \(log.pages) pages" + (log.finished ? " · Finished" : "")).font(.caption).foregroundStyle(.secondary)
        }.accessibilityElement(children:.combine)
    }
}
@MainActor private struct ReadingActiveSession:View {
    let timer:ReadingTimerState
    let openEditor:(ReadingEditorRequest)->Void
    @Environment(\.libraryScope) private var scope
    @ObservedObject private var tracker=ReadingTracker.shared
    @State private var discard=false
    @State private var message:String?
    var body:some View {
        Text(timer.log.title).font(.headline)
        TimelineView(.periodic(from:Date(),by:1)){timeline in
            let elapsed=timer.elapsed(timeline.date)
            Text(ReadingDisplay.clock(elapsed)).font(.system(.largeTitle,design:.monospaced)).accessibilityLabel("Elapsed reading time").accessibilityValue(ReadingDisplay.duration(elapsed))
        }
        Text(timer.runningSince == nil ? "Paused · saved on this device" : "Reading · time continues while locked").font(.caption).foregroundStyle(.secondary)
        Button(timer.runningSince == nil ? "Resume" : "Pause"){attempt{try tracker.toggle(scope)}}
        Button("Finish session"){attempt{if timer.runningSince != nil {try tracker.toggle(scope)}; if let t=tracker.timer(scope){openEditor(tracker.request(t.log,scope,finishTimer:true))}}}
        Button("Discard session",role:.destructive){discard=true}.confirmationDialog("Discard this reading timer? Unsaved time will be lost.",isPresented:$discard,titleVisibility:.visible){Button("Discard",role:.destructive){attempt{try tracker.discard(scope)}}}
        if let message {Text(message).foregroundStyle(.red).font(.footnote)}
    }
    private func attempt(_ work:() throws -> Void){do{try work();message=nil}catch{message=error.localizedDescription}}
}

// Resolve the live SwiftData object by UUID so a remote deletion cannot leave a
// reading screen holding an invalid model. History remains accessible in Reading.
@MainActor struct ReadingBookView:View {
    let item:UUID
    @Environment(\.libraryScope) private var scope
    @ObservedObject private var mutations=CollectionMutationStore.shared
    @Query private var matching:[Book]
    init(book:Book){let id=book.id;item=id;_matching=Query(filter:#Predicate<Book>{$0.id==id})}
    var body:some View {
        if let book=matching.first,!mutations.hiddenIDs(scope.userID).contains(item){ReadingBookContent(book:book)}
        else{ContentUnavailableView("Book unavailable",systemImage:"book.closed",description:Text("Its saved reading history is still available in the Reading tab.")).navigationTitle("Reading progress")}
    }
}
@MainActor private struct ReadingBookContent:View {
    @Bindable var book:Book
    @Environment(\.libraryScope) private var scope
    @Environment(\.modelContext) private var context
    @ObservedObject private var tracker=ReadingTracker.shared
    @State private var editor:ReadingEditorRequest?
    @State private var showTotals=false
    @State private var message:String?
    private var logs:[ReadingLog]{tracker.logs(scope).filter{$0.item==book.id}}
    private var current:[ReadingLog]{ReadingMetrics.current(logs,item:book.id)}
    var body:some View {
        List {
            Section { ReadingBookRow(book:book) }
            if let timer=tracker.timer(scope),timer.log.item==book.id {Section("Active session"){ReadingActiveSession(timer:timer){editor=$0}}}
            progressSection
            Section("Reading journey") {
                Picker("Book status",selection:Binding(get:{book.status},set:{status in attempt{try ReadingBookStatus.set(status,item:book.id,scope:scope,context:context)}})){ForEach(ReadingStatus.allCases){Text($0.title).tag($0)}}
                Button("Start timer"){start(false)}.disabled(tracker.timer(scope) != nil)
                Button("Log session"){openNew(false)}
                if !logs.isEmpty {
                    Button("Start reread timer"){start(true)}.disabled(tracker.timer(scope) != nil)
                    Button("Log a new reread"){openNew(true)}
                }
                // Return via the navigation stack instead of recursively linking
                // ReadingBookView back to its BookDetailView parent.
                if let message{Text(message).font(.footnote).foregroundStyle(.red)}
            }
            Section("Lifetime reading statistics") {
                LabeledContent("Sessions",value:String(logs.count))
                LabeledContent("Total time",value:ReadingDisplay.duration(logs.reduce(0){$0+$1.seconds}))
                LabeledContent("Pages read",value:String(logs.reduce(0){$0+$1.pages}))
                LabeledContent("Completed reads",value:String(Set(logs.filter(\.finished).map(\.journey)).count))
                if let speed=ReadingMetrics.speed(logs){LabeledContent("Average pages/hour",value:speed.formatted(.number.precision(.fractionLength(1))))}
            }
            Section("Session history") {
                if logs.isEmpty{Text("No reading sessions yet.").foregroundStyle(.secondary)}
                ForEach(logs){log in Button{editor=tracker.request(log,scope)}label:{ReadingLogRow(log:log)}}
            }
        }.navigationTitle("Reading progress")
        .onAppear{tracker.load(scope)}
        .sheet(item:$editor){request in NavigationStack{ReadingLogEditor(request:request)}}
        .sheet(isPresented:$showTotals){NavigationStack{ReadingTotalsView(item:book.id,isbn:book.isbn)}}
    }
    private var progressSection:some View {
        Section("Current read · \(tracker.journey(book.id,scope))") {
            let totals=tracker.totals(book.id,scope,isbn:book.isbn)
            LabeledContent("Current page",value:current.compactMap(\.endPage).first.map{String($0)} ?? "Unknown")
            LabeledContent("Current chapter",value:current.compactMap(\.endChapter).first.map{String($0)} ?? "Unknown")
            LabeledContent("Total pages",value:totals.pages>0 ? String(totals.pages):"Not set")
            LabeledContent("Total chapters",value:totals.chapters>0 ? String(totals.chapters):"Not set")
            Button("Configure page & chapter totals"){showTotals=true}
            if let pending=tracker.pendingTotals(scope).first(where:{$0.item==book.id}) {
                Label(pending.conflicted ? "Totals conflict – configure totals to resolve":"Totals sync pending",systemImage:pending.conflicted ? "exclamationmark.triangle":"icloud.and.arrow.up").font(.caption).foregroundStyle(.secondary)
            }
            if let progress=ReadingMetrics.progress(current,totals:totals){ProgressView(ReadingDisplay.progress(progress),value:progress).accessibilityLabel("Current reading progress")}
            LabeledContent("Time this read",value:ReadingDisplay.duration(current.reduce(0){$0+$1.seconds}))
            if let speed=ReadingMetrics.speed(current){
                LabeledContent("Pages/hour",value:speed.formatted(.number.precision(.fractionLength(1))))
                if totals.pages>0,let page=current.compactMap(\.endPage).first{LabeledContent("Estimated hours remaining",value:(current.contains(where:{$0.finished}) ? 0:Double(max(0,totals.pages-page))/speed).formatted(.number.precision(.fractionLength(1))))}
            }
            if let start=current.last?.date{LabeledContent("Started",value:start.formatted(date:.abbreviated,time:.omitted))}
            if let end=current.filter(\.finished).last?.date{LabeledContent("Finished",value:end.formatted(date:.abbreviated,time:.omitted))}
        }
    }
    private func openNew(_ reread:Bool){editor=tracker.request(tracker.newLog(item:book.id,title:book.title,scope:scope,reread:reread),scope)}
    private func start(_ reread:Bool){
        do{try tracker.start(tracker.newLog(item:book.id,title:book.title,scope:scope,reread:reread),scope);message=nil}
        catch{message=error.localizedDescription;return}
        do{try ReadingBookStatus.set(.reading,item:book.id,scope:scope,context:context)}catch{message="Timer started. Status update failed: \(error.localizedDescription)"}
    }
    private func attempt(_ work:() throws -> Void){do{try work();message=nil}catch{message=error.localizedDescription}}
}

@MainActor struct ReadingLogEditor:View {
    let request:ReadingEditorRequest
    @Environment(\.libraryScope) private var scope
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var tracker=ReadingTracker.shared
    @State private var log:ReadingLog
    @State private var hours:String
    @State private var minutes:String
    @State private var seconds:String
    @State private var startPage:String
    @State private var endPage:String
    @State private var startChapter:String
    @State private var endChapter:String
    @State private var updateStatus:Bool
    @State private var message:String?
    @State private var deleteConfirm=false
    @State private var saved=false
    init(request:ReadingEditorRequest){
        self.request=request
        let l=request.log
        _log=State(initialValue:l)
        _hours=State(initialValue:String(l.seconds/3600));_minutes=State(initialValue:String((l.seconds/60)%60));_seconds=State(initialValue:String(l.seconds%60))
        _startPage=State(initialValue:l.startPage.map{String($0)} ?? "");_endPage=State(initialValue:l.endPage.map{String($0)} ?? "")
        _startChapter=State(initialValue:l.startChapter.map{String($0)} ?? "");_endChapter=State(initialValue:l.endChapter.map{String($0)} ?? "")
        _updateStatus=State(initialValue:request.finishTimer)
    }
    var body:some View {
        Form {
            Section(log.title){
                DatePicker("Reading date",selection:$log.date,in:Date(timeIntervalSince1970:0)...max(Date(),log.date),displayedComponents:.date)
                Stepper("Reading journey: \(log.journey)",value:$log.journey,in:1...100000)
                number("Hours",$hours);number("Minutes",$minutes);number("Seconds",$seconds)
                Text("Set the time to zero to log only pages or chapters.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Optional progress"){
                number("Start page",$startPage);number("End page",$endPage);number("Start chapter",$startChapter);number("End chapter",$endChapter)
                Text("Pages are progress positions: 20 to 45 means 25 pages. If you know only your ending page, leave the starting page blank; the position will be saved without adding an estimated page count.").font(.caption).foregroundStyle(.secondary)
                Toggle("Finished this reading journey",isOn:$log.finished)
                Toggle("Update book status on save",isOn:$updateStatus)
                Text("Only the latest journey can update the book to Reading or Finished. Historical sessions do not automatically change status.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Private notes") {TextEditor(text:$log.notes).frame(minHeight:100).accessibilityLabel("Private session notes")}
            if request.existing && !request.finishTimer && !saved {Button("Delete session",role:.destructive){deleteConfirm=true}}
            if let message{Text(message).font(.footnote).foregroundStyle(.red)}
        }.navigationTitle("Reading session")
        .toolbar{ToolbarItem(placement:.cancellationAction){Button(saved ? "Done":"Cancel"){dismiss()}};ToolbarItem(placement:.confirmationAction){Button("Save"){save(false)}.disabled(saved)}}
        .confirmationDialog("Delete this reading session?",isPresented:$deleteConfirm,titleVisibility:.visible){Button("Delete",role:.destructive){save(true)}}
    }
    private func number(_ title:String,_ binding:Binding<String>)->some View{LabeledContent(title){TextField("Optional",text:binding).keyboardType(.numberPad).multilineTextAlignment(.trailing).accessibilityLabel(title)}}
    private func optional(_ text:String)throws->Int?{let v=text.trimmingCharacters(in:.whitespacesAndNewlines);if v.isEmpty{return nil};guard let n=Int(v),(0...1_000_000).contains(n)else{throw ReadingTrackerError.invalid};return n}
    private func save(_ deleting:Bool){
        guard !saved else{return}
        do{
            var value=deleting ? request.log:log
            if !deleting{
                let h=try optional(hours) ?? 0,m=try optional(minutes) ?? 0,s=try optional(seconds) ?? 0
                guard h<=8760,m<60,s<60 else{throw ReadingTrackerError.invalid}
                value.seconds=h*3600+m*60+s
                value.startPage=try optional(startPage);value.endPage=try optional(endPage);value.startChapter=try optional(startChapter);value.endChapter=try optional(endChapter)
            }
            try tracker.save(value,request:request,deleted:deleting,scope:scope)
            saved=true
            Task{await tracker.sync(scope)}
            if !deleting,updateStatus,value.journey==tracker.journey(value.item,scope){
                do{try ReadingBookStatus.set(value.finished ? .finished:.reading,item:value.item,scope:scope,context:context)}
                catch{message="Session saved. The book status could not be changed: \(error.localizedDescription). You can update it separately.";return}
            }
            dismiss()
        }catch{message=error.localizedDescription}
    }
}

@MainActor private struct ReadingTotalsView:View {
    let item:UUID
    let isbn:String?
    @Environment(\.libraryScope) private var scope
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var tracker=ReadingTracker.shared
    @State private var pages=""
    @State private var chapters=""
    @State private var baseline:ReadingTotalsOverride?
    @State private var message:String?
    private var pending:ReadingTotalsPending?{tracker.pendingTotals(scope).first{$0.item==item}}
    private var defaults:ReadingTotals{tracker.edition(item,scope,isbn:isbn)?.defaults ?? ReadingTotals()}
    var body:some View{
        Form{
            Section("Edition defaults"){
                LabeledContent("Pages",value:defaults.pages>0 ? String(defaults.pages):"Not available")
                LabeledContent("Chapters",value:defaults.chapters>0 ? String(defaults.chapters):"Not available")
            }
            Section("Personal totals"){
                TextField("Pages (blank = edition default)",text:$pages).keyboardType(.numberPad)
                TextField("Chapters (blank = edition default)",text:$chapters).keyboardType(.numberPad)
                Text("Leave a field blank or enter 0 to use the edition default. Personal corrections never change another reader’s book. "+(scope.userID==nil ? "Guest totals remain on this device.":"Account totals synchronize across devices.")).font(.caption).foregroundStyle(.secondary)
            }.disabled(pending?.conflicted==true || pending?.attempted==true)
            if let pending {Section("Synchronization"){ReadingTotalsPendingRow(pending:pending,title:"This book",onResolved:loadFields)}}
            if let message{Text(message).foregroundStyle(.red)}
        }.navigationTitle("Book totals").onAppear{tracker.load(scope);loadFields()}
        .toolbar{
            ToolbarItem(placement:.cancellationAction){Button("Cancel"){dismiss()}}
            ToolbarItem(placement:.confirmationAction){Button("Save"){save()}.disabled(pending?.conflicted==true || pending?.attempted==true)}
        }
    }
    private func loadFields(){let v=tracker.overrideTotals(item,scope);baseline=v;pages=v.pages.map(String.init) ?? "";chapters=v.chapters.map(String.init) ?? ""}
    private func save(){
        do {
            guard let p=Int(pages.isEmpty ? "0":pages),let c=Int(chapters.isEmpty ? "0":chapters),(0...100000).contains(p),(0...10000).contains(c) else{throw ReadingTrackerError.invalid}
            guard baseline==tracker.overrideTotals(item,scope) else{throw ReadingTrackerError.stale}
            try tracker.setTotals(ReadingTotals(pages:p,chapters:c),item:item,scope:scope)
            dismiss();let s=scope;Task{await tracker.sync(s)}
        }catch{message=error.localizedDescription}
    }
}

@MainActor private struct ReadingTotalsPendingRow:View {
    let pending:ReadingTotalsPending
    let title:String
    var onResolved:@MainActor ()->Void = {}
    @Environment(\.libraryScope) private var scope
    @ObservedObject private var tracker=ReadingTracker.shared
    @State private var message:String?
    @State private var confirmAction:String?
    @State private var confirming=false
    var body:some View {
        VStack(alignment:.leading,spacing:6){
            Text(title).font(.subheadline.weight(.medium))
            Text(pending.conflicted ? "Totals conflict":pending.baseRevision==nil ? "Waiting for collection import or first sync":"Pending totals update").font(.caption).foregroundStyle(.secondary)
            Text("Local: \(description(pending.overrides))").font(.caption)
            if pending.conflicted {
                if let cloud=tracker.remoteTotals(pending.item,scope){
                    Text("Cloud: \(description(cloud.overrides))").font(.caption)
                    Button("Keep local totals"){confirmAction="local";confirming=true}.buttonStyle(.borderless)
                }else{Text("This collection item is no longer available in the cloud.").font(.caption)}
                Button("Use cloud totals",role:.destructive){confirmAction="cloud";confirming=true}.buttonStyle(.borderless)
            }else if !pending.attempted{
                Button("Cancel unsent totals change",role:.destructive){confirmAction="cancel";confirming=true}.buttonStyle(.borderless)
            }else{Text("An upload was attempted. Retry synchronization before editing again.").font(.caption).foregroundStyle(.secondary)}
            if let message{Text(message).font(.caption).foregroundStyle(.red)}
        }.disabled(tracker.busy.contains(scope.key))
        .confirmationDialog("Apply this totals decision?",isPresented:$confirming,titleVisibility:.visible){
            Button("Confirm",role:confirmAction=="local" ? nil:.destructive){resolve()}
            Button("Cancel",role:.cancel){confirmAction=nil}
        }
    }
    private func description(_ v:ReadingTotalsOverride)->String{"\(v.pages.map(String.init) ?? "edition default") pages · \(v.chapters.map(String.init) ?? "edition default") chapters"}
    private func resolve(){
        guard let action=confirmAction else{return};confirmAction=nil
        do{if action=="cancel"{try tracker.cancelTotals(pending.item,scope:scope)}else{try tracker.resolveTotals(pending.item,keepLocal:action=="local",scope:scope)};onResolved();let s=scope;Task{await tracker.sync(s)}}catch{message=error.localizedDescription}
    }
}

@MainActor struct ReadingCalendar:View {
    @Environment(\.libraryScope) private var scope
    @ObservedObject private var tracker=ReadingTracker.shared
    @State private var month=Date()
    @State private var selected=Date()
    private let columns=Array(repeating:GridItem(.flexible(),spacing:3),count:7)
    var body:some View {
        let cal=Calendar.current
        let start=cal.dateInterval(of:.month,for:month)?.start ?? month
        let count=cal.range(of:.day,in:.month,for:month)?.count ?? 0
        let offset=(cal.component(.weekday,from:start)-cal.firstWeekday+7)%7
        let grouped=Dictionary(grouping:tracker.logs(scope)){cal.startOfDay(for:$0.date)}
        let dayLogs=grouped[cal.startOfDay(for:selected)] ?? []
        List {
            Section {
                HStack{Button{move(-1)}label:{Image(systemName:"chevron.left")}.buttonStyle(.borderless).accessibilityLabel("Previous month");Spacer();Text(month.formatted(.dateTime.month(.wide).year())).font(.headline);Spacer();Button{move(1)}label:{Image(systemName:"chevron.right")}.buttonStyle(.borderless).accessibilityLabel("Next month")}
                LazyVGrid(columns:columns,spacing:4){
                    ForEach(0..<7,id:\.self){i in Text(cal.veryShortStandaloneWeekdaySymbols[(i+cal.firstWeekday-1)%7]).font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)}
                    ForEach(0..<offset,id:\.self){_ in Color.clear.frame(height:44).accessibilityHidden(true)}
                    ForEach(0..<count,id:\.self){i in
                        let day=cal.date(byAdding:.day,value:i,to:start) ?? start
                        let sessions=grouped[day] ?? []
                        Button{selected=day}label:{VStack(spacing:3){Text("\(i+1)").font(.subheadline);Circle().fill(sessions.isEmpty ? Color.clear:Color.accentColor).frame(width:5,height:5)}.frame(maxWidth:.infinity,minHeight:44).background(cal.isDate(day,inSameDayAs:selected) ? Color.accentColor.opacity(0.16):Color.clear,in:RoundedRectangle(cornerRadius:8))}.buttonStyle(.plain).accessibilityLabel(day.formatted(date:.complete,time:.omitted)).accessibilityValue("\(sessions.count) sessions, \(ReadingDisplay.duration(sessions.reduce(0){$0+$1.seconds}))")
                    }
                }
                Text("Dots indicate days with reading activity.").font(.caption).foregroundStyle(.secondary)
            }
            Section(selected.formatted(date:.abbreviated,time:.omitted)){
                LabeledContent("Time read",value:ReadingDisplay.duration(dayLogs.reduce(0){$0+$1.seconds}))
                LabeledContent("Pages",value:String(dayLogs.reduce(0){$0+$1.pages}))
                ForEach(dayLogs){ReadingLogRow(log:$0)}
                if dayLogs.isEmpty{Text("No sessions on this day.").foregroundStyle(.secondary)}
            }
        }.navigationTitle("Activity calendar")
    }
    private func move(_ direction:Int){if let next=Calendar.current.date(byAdding:.month,value:direction,to:month){month=next;selected=Calendar.current.dateInterval(of:.month,for:next)?.start ?? next}}
}

@MainActor enum ReadingReminder {
    private static var activeScope:String?
    private static func id(_ scope:LibraryScope)->String{"bookcase.reading.\(scope.key)"}
    static func deactivate(_ scope:LibraryScope){if activeScope==scope.key{activeScope=nil};cancel(scope)}
    static func cancel(_ scope:LibraryScope){UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers:[id(scope)])}
    static func schedule(_ time:Date,scope:LibraryScope) async throws {
        let content=UNMutableNotificationContent();content.title="Time to read";content.body="Make a little time for your next chapter.";content.sound = .default
        let trigger=UNCalendarNotificationTrigger(dateMatching:Calendar.current.dateComponents([.hour,.minute],from:time),repeats:true)
        try Task.checkCancellation()
        guard activeScope==scope.key else{throw ReadingTrackerError.account}
        if let user=scope.userID, SupabaseManager.shared.client.auth.currentSession?.user.id != user{throw ReadingTrackerError.account}
        try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:id(scope),content:content,trigger:trigger))
        // A scene-phase cancellation is not a logout: reminders must survive locking.
        if activeScope != scope.key{cancel(scope)}
    }
    static func restore(_ scope:LibraryScope) async {
        activeScope=scope.key
        guard scope.defaults.bool(forKey:"reading.reminder"),let time=scope.defaults.object(forKey:"reading.reminder.time") as? Date else{cancel(scope);return}
        let settings=await UNUserNotificationCenter.current().notificationSettings()
        guard !Task.isCancelled,activeScope==scope.key,settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional || settings.authorizationStatus == .ephemeral else{return}
        let requests=await UNUserNotificationCenter.current().pendingNotificationRequests()
        guard !Task.isCancelled,activeScope==scope.key,!requests.contains(where:{$0.identifier==id(scope)})else{return}
        try? await schedule(time,scope:scope)
    }
}
@MainActor private struct ReadingGoalsView:View {
    @Environment(\.libraryScope) private var scope
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var tracker=ReadingTracker.shared
    @State private var minutes="0"
    @State private var pages="0"
    @State private var annual="0"
    @State private var reminder=false
    @State private var time=Date()
    @State private var message:String?
    @State private var saving=false
    var body:some View{
        Form{
            Section("Goals · zero disables a goal"){
                TextField("Daily minutes",text:$minutes).keyboardType(.numberPad).accessibilityLabel("Daily reading minutes")
                TextField("Daily pages",text:$pages).keyboardType(.numberPad).accessibilityLabel("Daily reading pages")
                TextField("Annual completed reads",text:$annual).keyboardType(.numberPad).accessibilityLabel("Annual completed reads")
                Text("Each completed reading journey counts once. Goals and reminders are saved for this account on this device.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Reminder") {Toggle("Daily reminder",isOn:$reminder);if reminder{DatePicker("Reminder time",selection:$time,displayedComponents:.hourAndMinute)}}
            if let message{Text(message).font(.footnote).foregroundStyle(.red)}
        }.navigationTitle("Reading goals")
        .onAppear{let g=tracker.goals(scope);minutes=String(g.minutes);pages=String(g.pages);annual=String(g.annual);reminder=scope.defaults.bool(forKey:"reading.reminder");time=scope.defaults.object(forKey:"reading.reminder.time") as? Date ?? Date()}
        .toolbar{ToolbarItem(placement:.cancellationAction){Button("Cancel"){dismiss()}.disabled(saving)};ToolbarItem(placement:.confirmationAction){Button(saving ? "Saving…":"Save"){Task{await save()}}.disabled(saving)}}
    }
    private func save()async{
        guard !saving else{return};saving=true;defer{saving=false}
        do{
            guard let m=Int(minutes.isEmpty ? "0":minutes),let p=Int(pages.isEmpty ? "0":pages),let a=Int(annual.isEmpty ? "0":annual)else{throw ReadingTrackerError.invalid}
            try tracker.setGoals(ReadingGoals(minutes:m,pages:p,annual:a),scope)
            if reminder {
                guard try await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])else{message="Goals saved. Notifications are disabled in Settings.";return}
                try await ReadingReminder.schedule(time,scope:scope)
            }else{ReadingReminder.cancel(scope)}
            scope.defaults.set(reminder,forKey:"reading.reminder");scope.defaults.set(time,forKey:"reading.reminder.time");dismiss()
        }catch{message=error.localizedDescription}
    }
}

// Also included on the existing Sync tab, so users can see and resolve every
// reading-history operation without exposing notes in unrelated screens.
@MainActor struct ReadingSyncSection:View {
    @Environment(\.libraryScope) private var scope
    @ObservedObject private var tracker=ReadingTracker.shared
    @Query private var totalsBooks:[Book]
    @State private var choice:ReadingPending?
    @State private var chosenRemote:ReadingRecord?
    @State private var action:ReadingResolution = .cloud
    @State private var confirming=false
    @State private var message:String?
    private enum ReadingResolution {case cloud,local,copy,cancel}
    var body:some View {
        Section("Reading history sync") {
            if scope.userID == nil {Text("Guest reading history stays on this device.").font(.caption).foregroundStyle(.secondary)}
            else{
                LabeledContent("Pending sessions",value:String(tracker.pending(scope)))
                LabeledContent("Conflicts",value:String(tracker.pendingChanges(scope).filter(\.conflicted).count))
                if let last=tracker.lastSync(scope){LabeledContent("Last history check",value:last.formatted(date:.abbreviated,time:.shortened))}
                Button(tracker.busy.contains(scope.key) ? "Synchronizing…":"Sync reading history"){Task{await tracker.sync(scope)}}.disabled(tracker.busy.contains(scope.key))
                if let error=tracker.errors[scope.key]{Text(error).font(.footnote).foregroundStyle(.secondary)}
                ForEach(tracker.pendingChanges(scope)){pending in pendingRow(pending)}
                LabeledContent("Pending book totals",value:String(tracker.pendingTotals(scope).count))
                LabeledContent("Totals conflicts",value:String(tracker.pendingTotals(scope).filter(\.conflicted).count))
                if let error=tracker.totalsErrors[scope.key]{Text("Book totals: \(error)").font(.footnote).foregroundStyle(.secondary)}
                ForEach(tracker.pendingTotals(scope)){p in
                    ReadingTotalsPendingRow(pending:p,title:totalsBooks.first(where:{$0.id==p.item})?.title ?? p.item.uuidString)
                }
            }
            if let message{Text(message).font(.footnote).foregroundStyle(.red)}
        }.onAppear{tracker.load(scope)}
        .confirmationDialog("Apply this reading history decision?",isPresented:$confirming,titleVisibility:.visible){Button("Confirm",role:action == .cloud || action == .cancel ? .destructive:nil){resolve()};Button("Cancel",role:.cancel){}}
    }
    private func pendingRow(_ p:ReadingPending)->some View{
        VStack(alignment:.leading,spacing:6){
            Text(p.visible.log.title).font(.subheadline.weight(.medium))
            Text(p.conflicted ? "Conflict · choose a version":p.visible.deleted ? "Pending deletion":p.followUp != nil ? "Pending upload and newer local edit":"Pending upload").font(.caption).foregroundStyle(.secondary)
            if p.conflicted {
                DisclosureGroup("Local version"){conflictDetails(p.visible)}.font(.caption)
                if let r=tracker.remoteRecord(p.record.id,scope),!r.deleted{
                    DisclosureGroup("Cloud version"){conflictDetails(r)}.font(.caption)
                    Button("Keep local version"){select(p,.local)}.buttonStyle(.borderless)
                }else if !p.visible.deleted{Text("The cloud session was removed.").font(.caption);Button("Save local as a new session"){select(p,.copy)}.buttonStyle(.borderless)}
                Button("Use cloud version",role:.destructive){select(p,.cloud)}.buttonStyle(.borderless)
            }else if !p.attempted{Button("Cancel unsent change",role:.destructive){select(p,.cancel)}.buttonStyle(.borderless)}
        }.disabled(tracker.busy.contains(scope.key))
    }
    @ViewBuilder private func conflictDetails(_ r:ReadingRecord)->some View{
        if r.deleted{Text("Delete session")}
        else{
            let l=r.log
            Text("Read \(l.journey) · \(l.date.formatted(date:.abbreviated,time:.omitted))")
            Text(ReadingDisplay.duration(l.seconds))
            Text("Pages: \(l.startPage.map{String($0)} ?? "—") to \(l.endPage.map{String($0)} ?? "—")")
            Text("Chapters: \(l.startChapter.map{String($0)} ?? "—") to \(l.endChapter.map{String($0)} ?? "—")")
            Text(l.finished ? "Finished journey":"Not marked finished")
            Text(l.notes.isEmpty ? "No private notes":l.notes)
        }
    }
    private func select(_ p:ReadingPending,_ a:ReadingResolution){choice=p;chosenRemote=tracker.remoteRecord(p.record.id,scope);action=a;confirming=true}
    private func resolve(){guard let p=choice else{return};do{
        guard tracker.pendingChanges(scope).first(where:{$0.id==p.id})==p,tracker.remoteRecord(p.record.id,scope)==chosenRemote else{throw ReadingTrackerError.stale}
        switch action{case .cloud:try tracker.resolve(p.id,keepLocal:false,scope:scope);case .local:try tracker.resolve(p.id,keepLocal:true,scope:scope);case .copy:try tracker.recoverAsNew(p.id,scope:scope);case .cancel:try tracker.cancelUnsent(p.id,scope:scope)};message=nil;Task{await tracker.sync(scope)}}catch{message=error.localizedDescription}}
}
