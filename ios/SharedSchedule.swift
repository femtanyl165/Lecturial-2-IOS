import Foundation
import CryptoKit

typealias Fields = [String:Any]

struct ServiceError: LocalizedError {
    var errorDescription: String?
    var status: Int
    init(_ text: String, _ status: Int = 0) { errorDescription = text; self.status = status }
}

final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

enum Cloud {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 90
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()
    static let config = APIConfig.values
    static let key = config["SUPABASE_PUBLISHABLE_KEY"] ?? ""
    static let signingKey = config["SNAPSHOT_PUBLIC_KEY"].flatMap { Data(base64Encoded: $0) }.flatMap { try? P256.Signing.PublicKey(derRepresentation: $0) }
    static let base = https(config["SUPABASE_URL"])
    static var enabled: Bool { base != nil && key.hasPrefix("sb_publishable_") && Agreement.accepted }
    static func https(_ raw: String?) -> URL? {
        guard let raw, let url = URL(string: raw), url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false, url.user == nil, url.password == nil, url.fragment == nil else { return nil }
        return url
    }
    static func call(_ path: String, body: Fields? = nil, token: String? = nil,
                     method: String = "POST", query: [String:String] = [:]) async throws -> Any {
        guard enabled, let base, var parts = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        else { throw ServiceError("Сервис не настроен в этой сборке") }
        if !query.isEmpty { parts.queryItems = query.map { URLQueryItem(name:$0.key,value:$0.value) } }
        guard let url = parts.url else { throw URLError(.badURL) }
        var request = URLRequest(url:url,timeoutInterval:10)
        request.httpMethod = method
        request.setValue(key,forHTTPHeaderField:"apikey")
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        if let token { request.setValue("Bearer " + token,forHTTPHeaderField:"Authorization") }
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject:body) }
        let (data,response) = try await session.data(for:request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else {
            if code == 429 || data.prefix(2048).range(of: Data("too many attempts".utf8)) != nil { throw ServiceError("Слишком много попыток. Попробуйте через 10 минут.",code) }
            if code == 400 && query["grant_type"] == "password" { throw ServiceError("Неверная почта или пароль",code) }
            if code == 401 || code == 403 { throw ServiceError("Нет доступа к группе или истекла сессия",code) }
            throw ServiceError("Сервис вернул ошибку \(code)",code)
        }
        if data.isEmpty { return NSNull() }
        return try JSONSerialization.jsonObject(with:data,options:.fragmentsAllowed)
    }
}

enum WeekFormat {
    static func string(_ date: Date, _ style:String = "yyyy-MM-dd") -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.dateFormat = style
        return formatter.string(from: date)
    }
    static func day(_ iso:String) -> String { iso.split(separator:"-").reversed().joined(separator:".") }
    static func monday(_ date:Date) -> Date { Calendar(identifier:.iso8601).dateInterval(of:.weekOfYear,for:date)!.start }
    static func offset(_ date:Date,_ days:Int) -> Date { Calendar.current.date(byAdding:.day,value:days,to:date)! }
    static func clock(_ value:String?) -> String? {
        guard let parts = value?.split(separator:":",omittingEmptySubsequences:false), parts.count >= 2,
              let hour = Int(parts[0]), let minute = Int(parts[1]), (0...23).contains(hour), (0...59).contains(minute)
        else { return nil }
        return String(format:"%02d:%02d",hour,minute)
    }
}

struct PairOverride: Identifiable {
    let id, group, date, start, action: String
    let fields: Fields
    init?(_ row:Fields) {
        guard let raw = row["id"], raw is String || raw is NSNumber, let name = row["group_name"] as? String,
              let day = row["date"] as? String, day.count == 10, let time = WeekFormat.clock(row["start_time"] as? String),
              let kind = row["action"] as? String, ["add","change","cancel"].contains(kind) else { return nil }
        id = String(describing:raw); group = name; date = day; start = time; action = kind; fields = row
    }
    func applying(to old: Lesson?) -> Lesson? {
        func text(_ key:String) -> String? {
            guard let s = (fields[key] as? String)?.trimmingCharacters(in:.whitespacesAndNewlines), !s.isEmpty else { return nil }
            return s
        }
        guard let end = WeekFormat.clock(text("end_time")) ?? old?.end,
              let title = text("discipline") ?? old?.title else { return old }
        let begin = WeekFormat.clock(text("new_start_time")) ?? old?.start ?? start
        return Lesson(date:WeekFormat.day(date), start:begin, end:end, title:title,
                      room:text("classroom") ?? old?.room ?? "",
                      teacher:(fields["teachers"] as? [String])?.joined(separator:", ") ?? old?.teacher ?? "",
                      type:text("type") ?? old?.type ?? "Занятие", address:old?.address,
                      comment:fields["comment"] as? String ?? old?.comment,
                      onlineURL:Cloud.https(text("online_url"))?.absoluteString ?? old?.onlineURL,
                      studentGroup:old?.studentGroup, overrideID:old?.overrideID ?? (action == "add" ? id : nil))
    }
    static func apply(_ changes:[PairOverride], to source:[Lesson], group:String, week:Date) -> [Lesson] {
        let teacher = group.hasPrefix("teacher:")
        let days = Set((0..<7).map { WeekFormat.string(WeekFormat.offset(week,$0)) })
        let siteDays = Set(days.map(WeekFormat.day))
        var lessons = source.filter { siteDays.contains($0.date) }
        for change in changes where days.contains(change.date) && (teacher || change.group == group) {
            func matches(_ item: Lesson) -> Bool {
                item.date == WeekFormat.day(change.date) && WeekFormat.clock(item.start) == change.start &&
                    (!teacher || item.studentGroup == change.group)
            }
            switch change.action {
            case "cancel": lessons.removeAll(where:matches)
            case "change": lessons = lessons.compactMap { matches($0) ? change.applying(to:$0) : $0 }
            default: if !teacher, let added = change.applying(to:nil) { lessons.append(added) }
            }
        }
        return lessons.filter { teacher || group.hasPrefix("classroom:") || !isExtracurricular($0) }
            .sorted { ($0.date,$0.start,$0.title) < ($1.date,$1.start,$1.title) }
    }
}

struct WeekEnvelope: Codable {
    let payload, signature: String
    func open(group:String, start:String, key:P256.Signing.PublicKey? = Cloud.signingKey) -> VerifiedWeek? {
        let bytes = Data(payload.utf8)
        guard bytes.count <= 1_048_576, let key, let raw = Data(base64Encoded:signature), raw.count == 64,
              let sig = try? P256.Signing.ECDSASignature(rawRepresentation:raw), key.isValidSignature(sig,for:bytes),
              let obj = try? JSONSerialization.jsonObject(with:bytes) as? Fields, obj["v"] as? Int == 1,
              obj["group"] as? String == group, obj["weekStart"] as? String == start,
              let value = obj["fetchedAt"] as? String, let data = obj["data"] as? Fields,
              let events = data["events"] as? Fields else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        guard let time = iso.date(from:value) ?? ISO8601DateFormatter().date(from:value), time.timeIntervalSinceNow < 300 else { return nil }
        return VerifiedWeek(envelope:self,time:time,events:events,changes:(obj["overrides"] as? [Fields] ?? []).compactMap(PairOverride.init))
    }
}
struct VerifiedWeek {
    let envelope: WeekEnvelope
    let time: Date
    let events: Fields
    let changes: [PairOverride]
}

actor WeekCache {
    static let shared = WeekCache()
    private let folder = URL.cachesDirectory.appendingPathComponent("SharedSchedule",isDirectory:true)
    private let install: String
    init() {
        let defaults = UserDefaults.standard
        install = defaults.string(forKey:"scheduleInstall") ?? UUID().uuidString
        defaults.set(install,forKey:"scheduleInstall")
    }
    private func file(_ groups:[String],_ week:String,_ kind:String) -> URL {
        let hash = SHA256.hash(data:Data(groups.joined(separator:"\n").utf8)).map { String(format:"%02x",$0) }.joined()
        return folder.appendingPathComponent(hash + "-" + week + "." + kind)
    }
    private func store(_ data:Data, at url:URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at:folder,withIntermediateDirectories:true)
        try? data.write(to:url,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        for item in (try? fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.contentModificationDateKey])) ?? [] {
            if let date = try? item.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate, date.timeIntervalSinceNow < -14*86400 { try? fm.removeItem(at:item) }
        }
    }
    func kept(_ group:String,_ start:String) -> VerifiedWeek? {
        guard let data = try? Data(contentsOf:file([group],start,"week")),
              let envelope = try? JSONDecoder().decode(WeekEnvelope.self,from:data),
              let week = envelope.open(group:group,start:start), week.time.timeIntervalSinceNow > -14*86400 else { return nil }
        return week
    }
    func keep(_ envelope:WeekEnvelope,_ group:String,_ start:String) -> VerifiedWeek? {
        guard let week = envelope.open(group:group,start:start), week.time > (kept(group,start)?.time ?? .distantPast),
              let data = try? JSONEncoder().encode(envelope) else { return nil }
        store(data,at:file([group],start,"week"))
        return week
    }
    func changes(_ groups:[String],week:Date,requireFresh:Bool = false) async throws -> [PairOverride] {
        let names = Array(Set(groups).sorted().prefix(20))
        guard !names.isEmpty, Cloud.enabled else { return [] }
        let start = WeekFormat.string(week), url = file(names,WeekFormat.string(week),"changes")
        let rows:[Fields]
        do {
            let body:Fields = ["p_groups":names,"p_from":start,"p_to":WeekFormat.string(WeekFormat.offset(week,6))]
            guard let result = try await Cloud.call("rest/v1/rpc/schedule_changes",body:body) as? [Fields] else { throw URLError(.cannotParseResponse) }
            rows = result
            if let data = try? JSONSerialization.data(withJSONObject:result) { store(data,at:url) }
        } catch {
            guard !requireFresh, let data = try? Data(contentsOf:url), let old = try? JSONSerialization.jsonObject(with:data) as? [Fields] else { throw error }
            rows = old
        }
        return rows.compactMap(PairOverride.init).filter { names.contains($0.group) }
    }
    func want(_ group:String,week:Date) async -> (VerifiedWeek?,String?) {
        guard Cloud.enabled, Cloud.signingKey != nil else { return (nil,nil) }
        let start = WeekFormat.string(week)
        let body:Fields = ["p_group":group,"p_from":start,"p_to":WeekFormat.string(WeekFormat.offset(week,6)),"p_install":install]
        let reply = try? await Cloud.call("rest/v1/rpc/want_schedule",body:body) as? Fields
        for row in reply?["snapshots"] as? [Fields] ?? [] {
            if let payload = row["payload"] as? String, let sig = row["signature"] as? String {
                _ = keep(WeekEnvelope(payload:payload,signature:sig),group,start)
            }
        }
        return (kept(group,start),reply?["lease"] as? String)
    }
    func submit(_ group:String, start:String, lease:String, events:Fields) async {
        let body:Fields = ["group":group,"lease":lease,"install":install,"weeks":[["weekStart":start,"events":events]]]
        _ = try? await Cloud.call("functions/v1/submit-schedule",body:body)
    }
}

extension ScheduleAPI {
    func fetch(group raw:String,week date:Date) async throws -> [Lesson] {
        updatedAt = nil
        let group = raw.trimmingCharacters(in:.whitespacesAndNewlines), week = WeekFormat.monday(date)
        guard !group.isEmpty else { throw URLError(.badURL) }
        if !Cloud.enabled || group.hasPrefix("classroom:") || group.hasPrefix("teacher:") {
            let lessons = Self.parse(try await fetchSite(group:group,week:week),group:group)
            let names = group.hasPrefix("teacher:") ? lessons.compactMap(\.studentGroup).flatMap { $0.components(separatedBy:", ") } : []
            let changes = (try? await WeekCache.shared.changes(names,week:week)) ?? []
            return PairOverride.apply(changes,to:lessons,group:group,week:week)
        }
        async let pending = try? WeekCache.shared.changes([group],week:week)
        let (signed,lease) = await WeekCache.shared.want(group,week:week)
        try Task.checkCancellation()
        let events:Fields
        if let signed, lease == nil, signed.time.timeIntervalSinceNow > -21600 {
            events = signed.events
            updatedAt = signed.time
        } else {
            events = try await fetchSite(group:group,week:week)
            if let lease { Task { await WeekCache.shared.submit(group,start:WeekFormat.string(week),lease:lease,events:events) } }
        }
        let changes = await pending ?? signed?.changes ?? []
        return PairOverride.apply(changes,to:Self.parse(events,group:group),group:group,week:week)
    }
}
