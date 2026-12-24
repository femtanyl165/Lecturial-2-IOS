import SwiftUI
import CryptoKit
import UserNotifications

struct WikiArticle: Codable, Identifiable { var id: String { day + slug }; var day: String; var subject: String; var title: String; var slug: String }
@MainActor final class WikiStore: ObservableObject {
    static let shared = WikiStore()
    @Published var articles: [WikiArticle] = []
    init() { if let data = UserDefaults.standard.data(forKey:"wikiIndex") { articles = (try? JSONDecoder().decode([WikiArticle].self,from:data)) ?? [] } }
    func refresh() async {
        if let date = UserDefaults.standard.object(forKey:"wikiUpdated") as? Date,Date().timeIntervalSince(date) < 86400 { return }
        do { let (data,response) = try await URLSession.shared.data(from:URL(string:"https://arduradiokot.github.io/sirius-it-wiki/content-index.json")!); guard (response as? HTTPURLResponse)?.statusCode == 200 else { return }; let root = try JSONSerialization.jsonObject(with:data) as? [String:Any] ?? [:]; articles = (root["articles"] as? [[String:Any]] ?? []).compactMap { item in guard let day = item["day"] as? String,let subject = item["subject"] as? String,let slug = item["slug"] as? String,slug.range(of:#"^[A-Za-z0-9_-]+$"#,options:.regularExpression) != nil else { return nil }; return WikiArticle(day:day,subject:subject,title:item["title"] as? String ?? subject,slug:slug) }; UserDefaults.standard.set(try JSONEncoder().encode(articles),forKey:"wikiIndex"); UserDefaults.standard.set(Date(),forKey:"wikiUpdated") } catch { }
    }
    func notes(_ lesson: Lesson) -> [WikiArticle] { articles.filter { $0.day == isoDate(lesson) && sameSubject($0.subject,lesson.title) } }
}
struct ScheduleChange: Codable, Identifiable { var id = UUID(); var date = Date(); var group: String; var text: String }
@MainActor enum ScheduleChanges {
    static func record(old: [Lesson],new: [Lesson],group: String) async {
        guard !old.isEmpty else { return }
        func stamp(_ item:Lesson) -> [String] {
            [item.date,item.start,item.end,item.title,item.type ?? "",item.room,item.teacher].map {
                $0.split(whereSeparator:{ $0.isWhitespace }).joined(separator:" ")
            }
        }
        let before = Set(old.map(stamp)), after = Set(new.map(stamp))
        var removed = Array(before.subtracting(after)), added = Array(after.subtracting(before))
        var changed = 0
        for exact in [true,false] {
            for i in removed.indices.reversed() {
                let row = removed[i]
                if let j = added.firstIndex(where:{ $0[3] == row[3] && (exact ? ($0[0] == row[0] && $0[1] == row[1]):$0[4] == row[4]) }) {
                    added.remove(at:j); removed.remove(at:i); changed += 1
                }
            }
        }
        guard changed + removed.count + added.count > 0 else { return }
        var history = UserDefaults.standard.data(forKey:"scheduleChanges").flatMap { try? JSONDecoder().decode([ScheduleChange].self,from:$0) } ?? []
        let text = "Добавлено: \(added.count) · изменено: \(changed) · отменено: \(removed.count)"; history.insert(ScheduleChange(group:group,text:text),at:0); UserDefaults.standard.set(try? JSONEncoder().encode(Array(history.prefix(100))),forKey:"scheduleChanges")
        if UserDefaults.standard.bool(forKey:"scheduleChangeAlerts") { let content = UNMutableNotificationContent(); content.title = "Изменения расписания · " + group; content.body = text; try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:UUID().uuidString,content:content,trigger:nil)) }
    }
}
struct TutorView: View {
    @AppStorage("tutorID") private var tutorID = ""
    @AppStorage("tutorGroups") private var groups = ""
    @AppStorage("scheduleChangeAlerts") private var alerts = false
    @State private var code = ""
    @State private var message = ""
    @State private var busy = false
    @State private var loaded: [String:[Lesson]] = [:]
    var body: some View { List {
        if ["","t1","shared"].contains(tutorID) {
            SecureField("Личный код тьютора",text:$code)
            Button("Открыть режим") {
                busy = true
                Task {
                    defer { busy = false; code = "" }
                    do { tutorID = try await TutorService.unlock(code); message = "" }
                    catch { message = error.localizedDescription }
                }
            }.disabled(busy || code.isEmpty || !Cloud.enabled)
            if !Cloud.enabled { Text("Вход тьютора недоступен в этой сборке").foregroundStyle(.secondary) }
        }
        else {
            TextField("Группы через запятую",text:$groups).autocorrectionDisabled(); Toggle("Уведомления об изменениях",isOn:$alerts)
            Button("Обновить группы") { Task { busy = true; defer { busy = false }; let week = Calendar(identifier:.iso8601).dateInterval(of:.weekOfYear,for:Date())!.start; for raw in groups.split(separator:",") { let group = raw.trimmingCharacters(in:.whitespaces); do { let lessons = try await ScheduleAPI().fetch(group:group,week:week); let key = "tutorCache-"+group; let old = UserDefaults.standard.data(forKey:key).flatMap { try? JSONDecoder().decode([Lesson].self,from:$0) } ?? []; await ScheduleChanges.record(old:old,new:lessons,group:group); UserDefaults.standard.set(try JSONEncoder().encode(lessons),forKey:key); loaded[group] = lessons } catch { message = error.localizedDescription } } } }.disabled(busy)
            ForEach(loaded.keys.sorted(),id:\.self) { group in Section(group) { Text("Занятий: \(loaded[group]?.count ?? 0)"); Text("Предметов: \(Set((loaded[group] ?? []).map(\.title)).count)") } }
            NavigationLink("История изменений") { ChangesView() }
            Button("Выйти из режима",role:.destructive) { tutorID = "" }
        }
        if busy { ProgressView() }; Text(message).font(.caption)
    }.navigationTitle("Тьюторский режим").task { await TutorService.validate() } }
}
struct ChangesView: View {
    var history: [ScheduleChange] { UserDefaults.standard.data(forKey:"scheduleChanges").flatMap { try? JSONDecoder().decode([ScheduleChange].self,from:$0) } ?? [] }
    var body: some View { List(history) { item in VStack(alignment:.leading) { Text(item.group).font(.headline); Text(item.text); Text(item.date,style:.date).font(.caption) } }.navigationTitle("Изменения расписания") }
}

func yandexCampusURL() -> URL {
    var components = URLComponents(string:"https://yandex.ru/maps/")!
    components.queryItems = [URLQueryItem(name:"text",value:"Университет Сириус Олимпийский проспект 1")]
    return components.url!
}
