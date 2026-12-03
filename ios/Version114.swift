import SwiftUI
import CryptoKit
import CommonCrypto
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
        let before = Set(old.map(\.id)),after = Set(new.map(\.id)); let added = after.subtracting(before).count,removed = before.subtracting(after).count
        guard added + removed > 0 else { return }
        var history = UserDefaults.standard.data(forKey:"scheduleChanges").flatMap { try? JSONDecoder().decode([ScheduleChange].self,from:$0) } ?? []
        let text = "Добавлено: \(added), удалено или изменено: \(removed)"; history.insert(ScheduleChange(group:group,text:text),at:0); UserDefaults.standard.set(try? JSONEncoder().encode(Array(history.prefix(100))),forKey:"scheduleChanges")
        if UserDefaults.standard.bool(forKey:"scheduleChangeAlerts") { let content = UNMutableNotificationContent(); content.title = "Изменения расписания · " + group; content.body = text; try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:UUID().uuidString,content:content,trigger:nil)) }
    }
}
enum TutorCode {
    static func check(_ code: String) -> Bool {
        let mask = Array(SHA256.hash(data:Data("Lecturial 2 / tutors".utf8)))
        let maskedHash = [44,-123,-91,48,-124,-94,-92,17,18,-122,72,-6,-67,-26,-97,-24,-1,84,16,-21,100,-87,-41,20,104,-7,-51,-28,25,86,27,65]
        let maskedSalt = [2,-82,-39,-49,-47,22,-99,44,-38,-70,78,103,125,-73,-83,-11]
        let expected = maskedHash.enumerated().map { UInt8(truncatingIfNeeded:$0.element) ^ mask[$0.offset] }
        let salt = maskedSalt.enumerated().map { UInt8(truncatingIfNeeded:$0.element) ^ mask[16+$0.offset] }
        let bytes = Array(code.trimmingCharacters(in:.whitespacesAndNewlines).utf8); var derived = [UInt8](repeating:0,count:32)
        let result = bytes.withUnsafeBytes { password in salt.withUnsafeBytes { salt in CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),password.baseAddress?.assumingMemoryBound(to:CChar.self),bytes.count,salt.baseAddress?.assumingMemoryBound(to:UInt8.self),salt.count,CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),210000,&derived,32) } }
        return result == kCCSuccess && zip(derived,expected).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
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
        if tutorID != "t1" { SecureField("Личный код тьютора",text:$code); Button("Открыть режим") { busy = true; let value = code; Task { let valid = await Task.detached { TutorCode.check(value) }.value; if valid { tutorID = "t1"; code = "" } else { message = "Код не подходит" }; busy = false } }.disabled(busy) }
        else {
            TextField("Группы через запятую",text:$groups).autocorrectionDisabled(); Toggle("Уведомления об изменениях",isOn:$alerts)
            Button("Обновить группы") { Task { busy = true; defer { busy = false }; let week = Calendar(identifier:.iso8601).dateInterval(of:.weekOfYear,for:Date())!.start; for raw in groups.split(separator:",") { let group = raw.trimmingCharacters(in:.whitespaces); do { let lessons = try await ScheduleAPI().fetch(group:group,week:week); let key = "tutorCache-"+group; let old = UserDefaults.standard.data(forKey:key).flatMap { try? JSONDecoder().decode([Lesson].self,from:$0) } ?? []; await ScheduleChanges.record(old:old,new:lessons,group:group); UserDefaults.standard.set(try JSONEncoder().encode(lessons),forKey:key); loaded[group] = lessons } catch { message = error.localizedDescription } } } }.disabled(busy)
            ForEach(loaded.keys.sorted(),id:\.self) { group in Section(group) { Text("Занятий: \(loaded[group]?.count ?? 0)"); Text("Предметов: \(Set((loaded[group] ?? []).map(\.title)).count)") } }
            NavigationLink("История изменений") { ChangesView() }
            Button("Выйти из режима",role:.destructive) { tutorID = "" }
        }
        if busy { ProgressView() }; Text(message).font(.caption)
    }.navigationTitle("Тьюторский режим") }
}
struct ChangesView: View {
    var history: [ScheduleChange] { UserDefaults.standard.data(forKey:"scheduleChanges").flatMap { try? JSONDecoder().decode([ScheduleChange].self,from:$0) } ?? [] }
    var body: some View { List(history) { item in VStack(alignment:.leading) { Text(item.group).font(.headline); Text(item.text); Text(item.date,style:.date).font(.caption) } }.navigationTitle("Изменения расписания") }
}

struct CampusPlace: Identifiable { var id: String; var floor: Int; var x: Double; var y: Double; var number: String; var title: String }
struct CampusDirectoryView: View {
    @StateObject private var position = CampusPosition()
    @State private var floor = 1
    @State private var query = ""
    @State private var selected: CampusPlace?
    @State private var mapZoom=1.0
    @State private var pinchBase=1.0
    var places: [CampusPlace] {
        guard let url = Bundle.main.url(forResource:"CampusMeta",withExtension:"json"),let data = try? Data(contentsOf:url),let root = try? JSONSerialization.jsonObject(with:data) as? [String:Any] else { return [] }
        return (root["floors"] as? [[String:Any]] ?? []).flatMap { item -> [CampusPlace] in let floor = item["n"] as? Int ?? 1; return (item["labels"] as? [[Any]] ?? []).enumerated().compactMap { index,row in guard row.count >= 4,let x = row[0] as? Double,let y = row[1] as? Double else { return nil }; return CampusPlace(id:"\(floor)-\(index)",floor:floor,x:x,y:y,number:String(describing:row[2]),title:String(describing:row[3])) } }
    }
    var body: some View { List {
        Section { Text("НТУ «Сириус» · Олимпийский проспект, 1").font(.headline); Text("Схема помещений доступна без интернета. Маршрут до кампуса открывается в Яндекс Картах; маршрут внутри здания доступен отдельной кнопкой.").font(.caption).foregroundStyle(.secondary); NavigationLink("Маршрут внутри здания") { CampusRouteView() }; Link("До кампуса · Яндекс Карты",destination:yandexCampusURL()); Picker("Этаж",selection:$floor) { ForEach(1...3,id:\.self) { Text("\($0) этаж").tag($0) } }.pickerStyle(.segmented) }
        Text(position.message).font(.caption); Button("Моё местоположение") { position.start() }
        ScrollView([.horizontal,.vertical]) { ZStack { CampusGeometryLayer(floor:floor); Canvas { context,size in
            for place in places where place.floor == floor { let point = CGPoint(x:(place.x+350)/700*size.width,y:(360-place.y)/720*size.height); context.fill(Path(ellipseIn:CGRect(x:point.x-2,y:point.y-2,width:4,height:4)),with:.color(place.id == selected?.id ? .red : .accentColor.opacity(0.6))) }
            if let point = position.point { let x = (point.x+350)/700*size.width,y = (360-point.y)/720*size.height; if x >= 0 && x <= size.width && y >= 0 && y <= size.height { context.fill(Path(ellipseIn:CGRect(x:x-4,y:y-4,width:8,height:8)),with:.color(.blue)) } }
        } }.frame(width:650*mapZoom,height:670*mapZoom)
            .simultaneousGesture(MagnificationGesture().onChanged { value in mapZoom=min(4,max(0.5,pinchBase*value)) }.onEnded { _ in pinchBase=mapZoom })
        }.frame(height:420).background(.quaternary,in:RoundedRectangle(cornerRadius:20)).clipShape(RoundedRectangle(cornerRadius:20))
        HStack {
            Button { mapZoom=max(0.5,mapZoom/1.3);pinchBase=mapZoom } label: { Image(systemName:"minus.magnifyingglass") }.accessibilityLabel("Уменьшить карту")
            Slider(value:$mapZoom,in:0.5...4,onEditingChanged:{ editing in if !editing { pinchBase=mapZoom } })
            Button { mapZoom=min(4,mapZoom*1.3);pinchBase=mapZoom } label: { Image(systemName:"plus.magnifyingglass") }.accessibilityLabel("Увеличить карту")
            Button("Сброс") { mapZoom=1;pinchBase=1 }
        }.buttonStyle(.borderless)
        if let place = selected { Section("Выбрано") { Text(place.number + " · " + place.title); Text("Этаж \(place.floor)") } }
        ForEach(places.filter { $0.floor == floor && (query.isEmpty || targetMatches($0.number + " " + $0.title,query)) }) { place in Button { selected = place } label: { VStack(alignment:.leading) { Text(place.number).font(.headline); Text(place.title).font(.caption).foregroundStyle(.secondary) } } }
    }.searchable(text:$query,prompt:"Номер или название помещения").navigationTitle("Кампус").onDisappear { position.stop() } }
}

func yandexCampusURL() -> URL {
    var components = URLComponents(string:"https://yandex.ru/maps/")!
    components.queryItems = [URLQueryItem(name:"text",value:"Университет Сириус Олимпийский проспект 1")]
    return components.url!
}
