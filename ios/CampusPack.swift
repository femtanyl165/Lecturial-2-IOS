import SwiftUI
import CryptoKit

struct CampusSession {
    private(set) var id = UUID()
    private var expires = Date.distantPast
    func allows(_ attempt:UUID, at now:Date = Date()) -> Bool { attempt == id && now < expires }
    mutating func revoke() { id = UUID(); expires = .distantPast }
    mutating func verify(_ attempt:UUID, at now:Date = Date()) {
        if attempt == id { expires = now.addingTimeInterval(300) }
    }
    static func authenticated(_ doc:LksHTML) -> Bool {
        !doc.all { node in
            if node.tag == "form", let action = node.attributes["action"],
               action == "/logout" || action == "https://lks.siriusuniversity.ru/logout" { return true }
            guard let raw = node.attributes["wire:initial-data"],
                  let json = try? JSONSerialization.jsonObject(with:Data(raw.utf8)) as? Fields,
                  let fingerprint = json["fingerprint"] as? Fields else { return false }
            return fingerprint["name"] as? String == "user-notifications-menu"
        }.isEmpty
    }
}

@MainActor final class CampusAccess: ObservableObject {
    static let shared = CampusAccess()
    @Published private(set) var map:CampusPack?
    @Published private(set) var busy = false
    @Published var message = ""
    static let endpoint = Cloud.https(Cloud.config["NAVI_ACCESS_URL"])
    private let file = URL.applicationSupportDirectory.appendingPathComponent("Campus.bin")
    @Published private var session = CampusSession()
    var authorized:Bool { session.allows(session.id) && Agreement.accepted }
    func lock() {
        session.revoke()
        busy = false
        map = nil
        message = ""
    }
    private struct Record:Codable { let key:Data; let url:URL; let etag,modified:String?; var checked:Date }
    func forget() {
        lock()
        UserDefaults.standard.removeObject(forKey:"campusHistory")
        AccountSecrets.remove("campusRecord")
        try? FileManager.default.removeItem(at:file)
    }
    private func request(_ req:URLRequest) async throws -> (Data,HTTPURLResponse) {
        let (data,response) = try await Cloud.session.data(for:req)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200...299).contains(http.statusCode) else { throw ServiceError("Сервис карты вернул ошибку \(http.statusCode)",http.statusCode) }
        return (data,http)
    }
    func load(download:Bool) async {
        guard !busy, Agreement.accepted else { return }
        guard AccountSecrets.read("cookies") != nil else { forget(); return }
        let id = session.id, path = file
        busy = true
        defer { if session.id == id { busy = false } }
        message = ""
        var verified = false
        do {
            // Never open the encrypted file on the strength of a stored cookie alone.
            let cookies = try await LksNetwork.shortSession()
            try Task.checkCancellation()
            guard id == session.id, Agreement.accepted else { return }
            verified = true
            session.verify(id)
            guard let endpoint = Self.endpoint else { return }
            if let saved = AccountSecrets.read("campusRecord"), var record = try? JSONDecoder().decode(Record.self,from:saved),
               Cloud.https(record.url.absoluteString) != nil {
                if map == nil {
                    let key = record.key
                    let cached = await Task.detached { try? CampusPack(zip:PackCodec.decrypt(Data(contentsOf:path),key:key)) }.value
                    guard session.allows(id) else { return }
                    map = cached
                }
                if map != nil, !download {
                    guard record.checked.timeIntervalSinceNow < -86400 else { return }
                    var head = URLRequest(url:record.url,timeoutInterval:5); head.httpMethod = "HEAD"
                    let response = try await request(head).1
                    guard session.allows(id) else { return }
                    record.checked = Date()
                    try AccountSecrets.write(JSONEncoder().encode(record),name:"campusRecord")
                    let changed = record.etag.map { $0 != response.value(forHTTPHeaderField:"ETag") } ?? (record.modified != response.value(forHTTPHeaderField:"Last-Modified"))
                    if changed { message = "Доступно обновление карты" }
                    return
                }
            }
            guard download else { return }
            guard session.allows(id) else { return }
            var ask = URLRequest(url:endpoint,timeoutInterval:20); ask.httpMethod = "POST"
            ask.setValue("application/json",forHTTPHeaderField:"Content-Type")
            ask.httpBody = try JSONSerialization.data(withJSONObject:["lks":cookies])
            let (response,_) = try await request(ask)
            guard session.allows(id) else { return }
            guard let fields = try JSONSerialization.jsonObject(with:response) as? Fields, let url = Cloud.https(fields["url"] as? String),
                  let encoded = fields["key"] as? String, let key = Data(base64Encoded:encoded), key.count == 32 else { throw URLError(.cannotParseResponse) }
            let (blob,headers) = try await request(URLRequest(url:url,timeoutInterval:90))
            guard session.allows(id) else { return }
            let result = try await Task.detached { try CampusPack(zip:PackCodec.decrypt(blob,key:key)) }.value
            guard session.allows(id) else { return }
            let entry = Record(key:key,url:url,etag:headers.value(forHTTPHeaderField:"ETag"),modified:headers.value(forHTTPHeaderField:"Last-Modified"),checked:Date())
            try FileManager.default.createDirectory(at:path.deletingLastPathComponent(),withIntermediateDirectories:true)
            try blob.write(to:path,options:[.atomic,.completeFileProtection])
            var values = URLResourceValues(), target = path; values.isExcludedFromBackup = true; try target.setResourceValues(values)
            try AccountSecrets.write(JSONEncoder().encode(entry),name:"campusRecord")
            map = result
        } catch {
            guard id == session.id else { return }
            if [401,403,419].contains((error as? ServiceError)?.status ?? 0) || (error as? URLError)?.code == .userAuthenticationRequired {
                forget()
                message = "Войдите в личный кабинет повторно"
            } else if !verified || !session.allows(id) || error is CancellationError {
                lock()
                message = "Не удалось подтвердить вход в ЛК. Проверьте подключение и повторите попытку."
            } else { message = map == nil ? error.localizedDescription : "Обновление недоступно. Открыта сохранённая карта." }
        }
    }
}

struct CampusGate: View {
    @ObservedObject private var access = CampusAccess.shared
    @ObservedObject private var account = AccountStore.shared
    @Environment(\.scenePhase) private var phase
    @State private var consent = false
    @State private var login = false
    @State private var retry = UUID()
    @State private var visible = false

    var body: some View {
        Group {
            if phase == .background || !visible {
                Color.clear
            } else if access.authorized, let map = access.map {
                CampusDirectoryView(map:map,update:{ consent = true }).id(map.id)
                    .safeAreaInset(edge:.top) {
                        if !access.message.isEmpty {
                            Button(access.message) { consent = true }.font(.footnote).padding(8)
                        }
                    }
            } else {
                ScrollView {
                    VStack(alignment:.leading,spacing:20) {
                        Image(systemName:access.authorized ? "map.fill":"lock.fill")
                            .font(.system(size:40)).foregroundStyle(Color.accentColor)
                            .padding(24).background(Color.accentColor.opacity(0.14),in:RoundedRectangle(cornerRadius:28))
                        Text("Навигатор по зданию").font(.title.bold())
                        if access.busy || account.disconnecting {
                            ProgressView(access.authorized ? "Загрузка карты…" : "Проверка входа…")
                        } else if !access.authorized {
                            Text("Карта корпуса открывается после входа в личный кабинет студента (ЛКС).")
                            Button("Войти в личный кабинет") { account.open(); login = true }
                                .buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
                            if AccountSecrets.read("cookies") != nil {
                                Button("Проверить вход ещё раз") { retry = UUID() }
                            }
                        } else {
                            if CampusAccess.endpoint == nil { Text("Загрузка карты пока не настроена в этой сборке.") }
                            else { Button("Загрузить карту") { consent = true }.buttonStyle(.borderedProminent).controlSize(.large) }
                            Link("До кампуса · Яндекс Карты",destination:yandexCampusURL())
                        }
                        if !access.message.isEmpty { Text(access.message).font(.footnote) }
                    }.frame(maxWidth:640,alignment:.leading).padding(24)
                }.navigationTitle("Навигация")
            }
        }
        .onAppear { visible = true }
        .onDisappear { visible = false; access.lock(); consent = false }
        .onChange(of:phase) { _, value in
            if value == .background { access.lock(); consent = false }
        }
        .task(id:[String(visible),String(phase == .background),retry.uuidString]) {
            guard visible, phase != .background else { return }
            while !Task.isCancelled {
                await access.load(download:false)
                do { try await Task.sleep(for:.seconds(240)) } catch { return }
            }
        }
        .sheet(isPresented:$login,onDismiss:{
            Task {
                await account.refresh()
                retry = UUID()
            }
        }) {
            NavigationStack {
                AccountBrowser(web:account.browser)
                    .navigationTitle("Личный кабинет").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Готово") { login = false } }
            }
        }
        .alert("Загрузить карту?",isPresented:$consent) {
            Button("Загрузить") { if access.authorized { Task { await access.load(download:true) } } }
            Button("Отмена",role:.cancel) {}
        } message: { Text("Для выдачи карты сервис Lecturial (\(CampusAccess.endpoint?.host ?? "")) получит краткосрочные cookie сессии ЛК. Карта хранится в зашифрованном виде до выхода из ЛК.") }
    }
}
