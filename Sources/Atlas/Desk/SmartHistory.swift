import SwiftUI
#if ATLAS_RUST_DOT
import AtlasDotCore
#endif

/// A query is evaluated against the current profile's history snapshot.
/// Calendar arithmetic follows local day boundaries, including DST changes.
struct SmartHistorySearch {
    private let calendar: Calendar
    private var earliest = Date.distantPast
    private var latest = Date.distantFuture
    private var startMinute = 0
    private var endMinute = 24 * 60
    private var domain: String?
    private var words: [String] = []
    private var phrases: [String] = []
    private static let filler: Set<String> = [
        "a", "an", "the", "i", "my", "me", "that", "and", "for", "from", "on", "in",
        "show", "find", "visited", "opened", "viewed", "saw", "pages", "sites", "websites"
    ]
    private static let weekdays = ["sunday","monday","tuesday","wednesday","thursday","friday","saturday"]
    fileprivate static func fold(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
    }

    init(_ query: String, now: Date = Date(), calendar: Calendar = .current) {
        self.calendar = calendar
        let today = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today) ?? today }
        func date(_ value: String) -> Date? {
            let parts = value.split(whereSeparator: { $0 == "-" || $0 == "/" })
            guard parts.count == 3, let a = Int(parts[0]), let m = Int(parts[1]), let b = Int(parts[2]) else { return nil }
            let (year, d) = parts[0].count == 4 ? (a,b) : (b,a)
            let components = DateComponents(year: year, month: m, day: d)
            guard (1000...9999).contains(year), components.isValidDate(in: calendar) else { return nil }
            return calendar.date(from: components)
        }
        var tokens = [String]()
        let normalized = Self.fold(String(query.prefix(1024)))
            .replacingOccurrences(of: "“", with: "\"").replacingOccurrences(of: "”", with: "\"")
        for (index, part) in normalized.components(separatedBy: "\"").enumerated() {
            if index % 2 == 1 { if !part.isEmpty { phrases.append(part) } }
            else { tokens += part.split(whereSeparator: \.isWhitespace).map {
                $0.trimmingCharacters(in: CharacterSet(charactersIn: ",?!"))
            } }
        }
        var i = 0
        while i < tokens.count {
            let token = tokens[i]
            i += 1
            let next = i < tokens.count ? tokens[i] : ""
            if token.hasPrefix("site:") {
                let host = String(token.dropFirst(5)).trimmingCharacters(in: CharacterSet(charactersIn: "./"))
                if !host.isEmpty { domain = host }
                continue
            }
            if (token == "last" || token == "this") && (next == "week" || next == "month") {
                i += 1
                let unit: Calendar.Component = next == "week" ? .weekOfYear : .month
                if let pivot = calendar.date(byAdding: unit, value: token == "last" ? -1 : 0, to: today),
                   let range = calendar.dateInterval(of: unit, for: pivot) {
                    earliest = range.start; latest = range.end
                }
                continue
            }
            if token == "last", next == "7" || next == "30", i + 1 < tokens.count, tokens[i+1] == "days" {
                earliest = day(next == "7" ? -6 : -29); latest = day(1); i += 2; continue
            }
            var target: Date?
            if token == "today" { target = today }
            else if token == "yesterday" { target = day(-1) }
            else if let index = Self.weekdays.firstIndex(of: token == "last" ? next : token) {
                let distance = (calendar.component(.weekday, from: now) - index - 1 + 7) % 7
                target = day(-(distance == 0 && token == "last" ? 7 : distance))
                if token == "last" { i += 1 }
            } else { target = date(token) }
            if let target, let range = calendar.dateInterval(of: .day, for: target) {
                earliest = range.start; latest = range.end; continue
            }
            if let hours = ["morning": 5..<12, "afternoon": 12..<17, "evening": 17..<21, "night": 21..<24][token] {
                startMinute = hours.lowerBound * 60; endMinute = hours.upperBound * 60
                if token == "night" && i > 1 && tokens[i-2] == "last" { earliest = day(-1); latest = today }
                continue
            }
            if token == "last" && next == "night" || token == "this" && ["morning","afternoon","evening"].contains(next) {
                if token == "this" { earliest = today; latest = day(1) }
                continue
            }
            let qualifier = ["after", "before", "at"].first { token == $0 || token.hasPrefix($0 + ":") }
            var value = qualifier == nil ? token : (token == qualifier ? next : String(token.dropFirst((qualifier?.count ?? 0)+1)))
            let consumed = token == qualifier ? 1 : 0
            let suffix = i + consumed < tokens.count ? tokens[i + consumed] : ""
            if let date = date(value), qualifier == "after" || qualifier == "before" {
                if qualifier == "after" { earliest = date } else { latest = date }
                i += consumed; continue
            }
            let hasSuffix = suffix == "am" || suffix == "pm"
            if hasSuffix { value += suffix }
            if let minute = Self.clock(value, explicit: qualifier != nil) {
                i += consumed + (hasSuffix ? 1 : 0)
                if qualifier == "before" { endMinute = minute }
                else if qualifier == "after" { startMinute = minute }
                else { startMinute = minute; endMinute = minute + (value.contains(":") ? 1 : 60) }
                continue
            }
            if !token.isEmpty && !Self.filler.contains(token) { words.append(token) }
        }
    }

    private static func clock(_ value: String, explicit: Bool) -> Int? {
        let am = value.hasSuffix("am"), pm = value.hasSuffix("pm")
        guard explicit || am || pm || value.contains(":") else { return nil }
        let parts = value.dropLast(am || pm ? 2 : 0).split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), var hour = Int(parts[0]), (0...23).contains(hour),
              let minute = Int(parts.count == 2 ? parts[1] : "0"), (0...59).contains(minute) else { return nil }
        if am || pm {
            guard (1...12).contains(hour) else { return nil }
            hour = hour % 12 + (pm ? 12 : 0)
        }
        return hour * 60 + minute
    }

    fileprivate var indexTerms: (String, Int)? {
        let terms = phrases + words
        guard !terms.isEmpty, terms.allSatisfy({ !$0.utf8.contains(0) }) else { return nil }
        return (terms.joined(separator: "\0"), phrases.count)
    }

    fileprivate func matchesScope(_ entry: LibraryEntry) -> Bool {
        guard entry.date >= earliest, entry.date < latest else { return false }
        if startMinute != 0 || endMinute != 1440 {
            let minute = calendar.component(.hour, from: entry.date) * 60 + calendar.component(.minute, from: entry.date)
            guard minute >= startMinute && minute < endMinute else { return false }
        }
        if let domain {
            let host = entry.host.lowercased()
            guard host == domain || host.hasSuffix("." + domain) else { return false }
        }
        return true
    }

    func matches(_ entry: LibraryEntry) -> Bool {
        guard matchesScope(entry) else { return false }
        if words.isEmpty && phrases.isEmpty { return true }
        let text = Self.fold(entry.title + " " + (entry.url.removingPercentEncoding ?? entry.url))
        guard phrases.allSatisfy({ text.contains($0) }) else { return false }
        let missing = words.filter { !text.contains($0) }
        guard !missing.isEmpty else { return true }
        guard missing.allSatisfy({ (5...32).contains($0.utf8.count) }) else { return false }
        let parts = text.split { !$0.isLetter && !$0.isNumber }
        return missing.allSatisfy { term in parts.contains { Self.nearMatch(term, $0) } }
    }

    // One omitted, extra, replaced or transposed letter, with bounded work
    // per word. Long paths and short identifiers require exact matches.
    private static func nearMatch(_ word: String, _ other: Substring) -> Bool {
        guard abs(word.utf8.count - other.utf8.count) <= 1 else { return false }
        let a = Array(word.utf8), b = Array(other.utf8)
        let common = zip(a,b).prefix(while: { $0 == $1 }).count
        if a.count > b.count { return a.dropFirst(common+1).elementsEqual(b.dropFirst(common)) }
        if b.count > a.count { return b.dropFirst(common+1).elementsEqual(a.dropFirst(common)) }
        if a.dropFirst(common+1).elementsEqual(b.dropFirst(common+1)) { return true }
        return common+1 < a.count && a[common] == b[common+1] && a[common+1] == b[common] &&
            a.dropFirst(common+2).elementsEqual(b.dropFirst(common+2))
    }

    struct Day: Identifiable {
        let id: Date
        let entries: [LibraryEntry]
    }
    func grouped(_ entries: [LibraryEntry]) -> [Day] {
        groupMatches(entries.filter(matches))
    }

    fileprivate func groupMatches(_ entries: [LibraryEntry]) -> [Day] {
        let groups = Dictionary(grouping: entries) { calendar.startOfDay(for: $0.date) }
        return groups.map { Day(id: $0.key, entries: $0.value.sorted { $0.date > $1.date }) }.sorted { $0.id > $1.id }
    }
}

/// A single view's current history. Array equality short-circuits for an
/// unchanged snapshot and detects same-length edits, not just additions.
struct HistoryQueryCache {
    #if ATLAS_RUST_DOT
    private var index: HistoryIndex?
    #endif

    mutating func grouped(_ search: SmartHistorySearch, in visits: [LibraryEntry]) -> [SmartHistorySearch.Day] {
        #if ATLAS_RUST_DOT
        if index?.visits != visits { index = nil }
        if visits.count >= 64, let terms = search.indexTerms {
            if index == nil { index = HistoryIndex(visits) }
            guard !Task.isCancelled else { return [] }
            if let result = index?.matching(search, terms: terms) {
                return search.groupMatches(result)
            }
        }
        #endif
        return search.grouped(visits)
    }
}

#if ATLAS_RUST_DOT
private final class HistoryIndex {
    let visits: [LibraryEntry]
    private let handle: OpaquePointer

    init?(_ visits: [LibraryEntry]) {
        guard let pointer = atlas_history_new(visits.count) else { return nil }
        self.visits = visits
        self.handle = pointer
        for visit in visits {
            guard !Task.isCancelled else { return nil }
            var text = visit.title + " " + (visit.url.removingPercentEncoding ?? visit.url)
            // The core lowercases ASCII. Preserve Foundation's POSIX folding
            // for accents, width, and scripts outside its ASCII fast path.
            if !text.utf8.allSatisfy({ $0 < 128 }) { text = SmartHistorySearch.fold(text) }
            guard text.withUTF8({ atlas_history_append(pointer, $0.baseAddress, $0.count) }) else { return nil }
        }
    }

    deinit { atlas_history_free(handle) }

    func matching(_ search: SmartHistorySearch, terms: (String, Int)) -> [LibraryEntry]? {
        var text = terms.0
        var hits = [AtlasHistoryHit](repeating: AtlasHistoryHit(), count: visits.count)
        let count = hits.withUnsafeMutableBufferPointer { output in
            text.withUTF8 { atlas_history_query(handle, $0.baseAddress, $0.count, terms.1,
                                                  output.baseAddress, output.count) }
        }
        guard (0...visits.count).contains(count) else { return nil }
        var result: [LibraryEntry] = []
        result.reserveCapacity(count)
        var previous = -1
        for hit in hits.prefix(count) {
            guard !Task.isCancelled else { return [] }
            guard visits.indices.contains(hit.offset), hit.offset > previous else { return nil }
            previous = hit.offset
            let entry = visits[hit.offset]
            if hit.verify_text ? search.matches(entry) : search.matchesScope(entry) { result.append(entry) }
        }
        return result
    }
}
#endif

/// Keep the snapshot and native handle off the main actor, local to this
/// presentation. A cancelled request cannot publish into a new search.
private actor HistoryWorker {
    private var cache = HistoryQueryCache()

    func lookup(_ text: String, day: Date, calendar: Calendar, visits: [LibraryEntry]) -> [SmartHistorySearch.Day] {
        guard !Task.isCancelled else { return [] }
        return cache.grouped(SmartHistorySearch(text, now: day, calendar: calendar), in: visits)
    }
}

@MainActor struct SmartHistoryView: View {
    let store: BrowserStore
    var didRemove: (LibraryEntry) -> Void = { _ in }
    @FocusState private var focused: Bool
    @State private var days: [SmartHistorySearch.Day] = []
    @State private var worker = HistoryWorker()
    @State private var loading = true
    @State private var pendingRemoval: LibraryEntry?

    private struct Request: Equatable {
        let text: String
        let visits: [LibraryEntry]
        let day: Date
        let calendar: Calendar
    }

    var body: some View {
        if store.isPrivate || !store.library.storageAvailable {
            ContentUnavailableView("History unavailable", systemImage: "lock",
                description: Text("Open an unlocked, regular window to search this profile."))
        } else {
            TimelineView(.everyMinute) { context in
                let calendar = Calendar.current
                let request = Request(text: store.desk.historyQuery, visits: store.library.history,
                                      day: calendar.startOfDay(for: context.date), calendar: calendar)
                VStack(alignment: .leading, spacing: 0) {
                    header
                    Divider()
                    results(request)
                }
                .frame(maxWidth: 850, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, 26).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AtlasTheme.canvas)
                .task(id: request) { await search(request) }
            }
            .onAppear { focused = true }
            .onDisappear {
                worker = HistoryWorker()
                days = []
                pendingRemoval = nil
            }
            .alert("Remove this visit?", isPresented: Binding(get: { pendingRemoval != nil }, set: {
                if !$0 { pendingRemoval = nil }
            }), presenting: pendingRemoval) { entry in
                Button("Cancel", role: .cancel) {}
                Button("Remove", role: .destructive) {
                    store.library.removeHistory(entry.id)
                    if !store.library.history.contains(where: { $0.id == entry.id }) { didRemove(entry) }
                }
            } message: { entry in
                Text("“\(String(entry.title.prefix(100)))” will be removed from this profile’s history and synced devices.")
            }
        }
    }

    private func search(_ request: Request) async {
        loading = true
        if !request.text.isEmpty { try? await Task.sleep(for: .milliseconds(90)) }
        guard !Task.isCancelled else { return }
        let result = await worker.lookup(request.text, day: request.day, calendar: request.calendar, visits: request.visits)
        guard !Task.isCancelled else { return }
        days = result
        loading = false
    }

    private var header: some View {
        @Bindable var desk = store.desk
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Smart History", systemImage: "clock.arrow.circlepath")
                    .font(.system(size: 23, weight: .semibold)).lineLimit(1)
                Spacer()
                ViewThatFits {
                    Label("Search stays on this Mac", systemImage: "lock").fixedSize()
                    Image(systemName: "lock")
                }.font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Try “github last Thursday” or “yesterday after 3pm”", text: $desk.historyQuery)
                    .textFieldStyle(.plain).font(.system(size: 14)).focused($focused)
                    .accessibilityLabel("Search this profile’s browsing history")
                    .onSubmit {
                        guard !loading, let first = days.first?.entries.first, let url = URL(string: first.url) else { return }
                        store.openDeskLink(url)
                    }
                if !desk.historyQuery.isEmpty {
                    ChromeButton(icon: "xmark.circle.fill", label: "Clear search") { desk.historyQuery = ""; focused = true }
                }
            }
            .padding(.horizontal, 13).frame(height: 44)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11)
                .strokeBorder(focused ? Color.accentColor.opacity(0.6) : AtlasTheme.line, lineWidth: 1))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(["All", "Today", "Yesterday", "Last week", "Last 30 days", "This morning"], id: \.self) { label in
                        let query = label == "All" ? "" : label
                        let selected = query.lowercased() == desk.historyQuery.lowercased()
                        Button { desk.historyQuery = query } label: {
                            Text(label).font(.system(size: 12, weight: .medium))
                                .foregroundStyle(selected ? Color.accentColor : .secondary)
                                .padding(.horizontal, 12).frame(height: 27)
                                .background(selected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.045), in: Capsule())
                        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }.padding(.top, 28).padding(.bottom, 17)
    }

    @ViewBuilder private func results(_ request: Request) -> some View {
        if days.isEmpty {
            if loading { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            else {
                let empty = request.visits.isEmpty
                ContentUnavailableView(empty ? "No visits yet" : "No matching visits",
                    systemImage: empty ? "clock" : "magnifyingglass",
                    description: Text(empty ? "Pages you visit in regular tabs will appear here." :
                        "Try fewer words, a date like 2026-12-12, or a filter like site:github.com."))
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                    ForEach(days) { day in
                        Section {
                            ForEach(day.entries) { entry in
                                SmartHistoryRow(entry: entry, open: {
                                    if let url = URL(string: entry.url) { store.openDeskLink(url) }
                                }, filter: {
                                    store.desk.historyQuery = "site:" + entry.host
                                    focused = true
                                }, remove: { pendingRemoval = entry })
                            }
                        } header: {
                            HStack(spacing: 7) {
                                Text(dayTitle(day.id, today: request.day)).font(.system(size: 13, weight: .semibold))
                                Text("\(day.entries.count)").font(.system(size: 11.5)).foregroundStyle(.secondary)
                                Spacer()
                            }.padding(.vertical, 12).padding(.horizontal, 8).background(AtlasTheme.canvas)
                        }
                    }
                }.padding(.bottom, 30)
            }.disabled(loading).id(request.text)
        }
    }

    private func dayTitle(_ date: Date, today: Date) -> String {
        if date == today { return "Today" }
        if date == Calendar.current.date(byAdding: .day, value: -1, to: today) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
    }
}

private struct SmartHistoryRow: View {
    let entry: LibraryEntry
    let open: () -> Void
    let filter: () -> Void
    let remove: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: open) {
                HStack(spacing: 12) {
                    Text(entry.date, style: .time).font(.system(size: 11.5)).monospacedDigit()
                        .foregroundStyle(.secondary).frame(width: 74, alignment: .leading)
                    Text(String(entry.host.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression).prefix(1)).uppercased())
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .frame(width: 30, height: 30).foregroundStyle(Color.accentColor)
                        .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        Text(entry.host).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(AddressResolver.display(entry.url))
            Menu {
                Button("Open in New Tab", action: open)
                Button("Show Visits to \(entry.host)", action: filter)
                Divider()
                Button("Remove Visit…", role: .destructive, action: remove)
            } label: { Image(systemName: "ellipsis").frame(width: 24, height: 25) }
                .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Visit options")
        }.padding(.horizontal, 9).frame(height: 52)
            .background(hover ? Color.primary.opacity(0.045) : .clear, in: RoundedRectangle(cornerRadius: 9))
            .onHover { hover = $0 }
    }
}
