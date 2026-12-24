import SwiftUI

@MainActor final class Curator: ObservableObject {
    static let shared = Curator()
    private struct Session: Codable {
        var email,access,refresh,origin: String
        var expires: Date
        var groups: [String]
    }
    @Published private var session: Session?
    @Published private(set) var busy = false
    @Published private(set) var revision = 0
    var email: String? { session?.email }
    var groups: [String] { session?.groups ?? [] }
    private init() {
        if Cloud.enabled, let data = AccountSecrets.read("curator"),
           let saved = try? JSONDecoder().decode(Session.self,from:data), saved.origin == Cloud.base?.absoluteString { session = saved }
    }
    private func persist(_ value:Session) throws {
        try AccountSecrets.write(JSONEncoder().encode(value),name:"curator")
        session = value
    }
    private func auth(_ grant:String, _ body:Fields, email:String) async throws -> Session {
        let reply = try await Cloud.call("auth/v1/token",body:body,query:["grant_type":grant])
        guard let fields = reply as? Fields, let token = fields["access_token"] as? String, let refresh = fields["refresh_token"] as? String,
              let base = Cloud.base else { throw URLError(.cannotParseResponse) }
        let seconds = min(86400,max(0,fields["expires_in"] as? Double ?? 3600))
        return Session(email:email,access:token,refresh:refresh,origin:base.absoluteString,expires:Date().addingTimeInterval(seconds),groups:groups)
    }
    private func token() async throws -> Session {
        guard let current = session else { throw ServiceError("Войдите как куратор") }
        guard current.expires.timeIntervalSinceNow < 60 else { return current }
        do {
            let value = try await auth("refresh_token",["refresh_token":current.refresh],email:current.email)
            try persist(value)
            return value
        } catch let error as ServiceError where [400,401,403].contains(error.status) {
            clear()
            throw ServiceError("Сессия закончилась. Войдите снова.")
        }
    }
    private func clear() { session = nil; AccountSecrets.remove("curator") }
    func logout() {
        guard !busy, let current = session else { return }
        clear()
        Task { _ = try? await Cloud.call("auth/v1/logout",token:current.access,query:["scope":"local"]) }
    }
    func connect(email:String = "",password:String = "") async throws {
        guard !busy else { throw ServiceError("Дождитесь окончания запроса") }
        busy = true; defer { busy = false }
        let address = email.trimmingCharacters(in:.whitespacesAndNewlines)
        var value:Session
        if session == nil { value = try await auth("password",["email":address,"password":password],email:address) }
        else { value = try await token() }
        guard let rows = try await Cloud.call("rest/v1/curator_groups",token:value.access,method:"GET",query:["select":"group_name"]) as? [Fields] else { throw URLError(.cannotParseResponse) }
        value.groups = Set(rows.compactMap { $0["group_name"] as? String }).sorted()
        try persist(value)
    }
    func write(_ group:String, body:Fields? = nil, revert:String? = nil) async throws {
        guard groups.contains(group), !busy else { throw ServiceError("Нет доступа к редактированию") }
        busy = true; defer { busy = false }
        let value = try await token()
        if let revert, !revert.isEmpty {
            _ = try await Cloud.call("rest/v1/schedule_overrides",token:value.access,method:"DELETE",query:["id":"eq."+revert,"group_name":"eq."+group])
        } else if let body, body["group_name"] as? String == group {
            _ = try await Cloud.call("rest/v1/schedule_overrides",body:body,token:value.access)
        } else { throw ServiceError("Проверьте выбранную группу") }
        revision += 1
    }
}

struct PairDraft: Identifiable,Equatable {
    let id = UUID()
    let group, date: String
    let original: String?
    var start, end, title, room, teachers, comment: String
    init(_ group:String,_ date:String,_ lesson:Lesson? = nil) {
        self.group = group; self.date = date
        original = WeekFormat.clock(lesson?.start)
        start = original ?? "09:00"; end = WeekFormat.clock(lesson?.end) ?? "10:20"
        title = lesson?.title ?? ""; room = lesson?.room ?? ""
        teachers = lesson?.teacher ?? ""; comment = lesson?.comment ?? ""
    }
    var valid: Bool {
        guard let a = WeekFormat.clock(start), let b = WeekFormat.clock(end) else { return false }
        return a < b && !title.trimmingCharacters(in:.whitespaces).isEmpty
    }
    func body(initial:PairDraft,cancel:Bool) -> Fields {
        let adding = original == nil
        var data:Fields = ["group_name":group,"date":date,"start_time":original ?? WeekFormat.clock(start) ?? start,
                           "action":cancel ? "cancel" : (adding ? "add":"change")]
        if cancel { return data }
        if !adding && start != initial.start { data["new_start_time"] = WeekFormat.clock(start) }
        if adding || end != initial.end { data["end_time"] = WeekFormat.clock(end) }
        if adding || title != initial.title { data["discipline"] = title.trimmingCharacters(in:.whitespacesAndNewlines) }
        if room != initial.room { data["classroom"] = room.trimmingCharacters(in:.whitespacesAndNewlines) }
        if teachers != initial.teachers { data["teachers"] = teachers.split(separator:",").map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty } }
        if comment != initial.comment { data["comment"] = comment.trimmingCharacters(in:.whitespacesAndNewlines) }
        return data
    }
}

struct PairEditor: View {
    @ObservedObject private var account = Curator.shared
    @Environment(\.dismiss) var dismiss
    let initial: PairDraft
    @State private var draft: PairDraft
    @State private var discard = false
    @State private var cancel = false
    @State private var errorText = ""
    init(_ draft:PairDraft) { initial = draft; _draft = State(initialValue:draft) }
    private func save(cancel:Bool = false) {
        Task {
            do { try await account.write(draft.group,body:draft.body(initial:initial,cancel:cancel)); dismiss() }
            catch { errorText = error.localizedDescription }
        }
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    Text(draft.group + " · " + WeekFormat.day(draft.date)).font(.headline).foregroundStyle(Color.accentColor)
                    HStack { TextField("Начало",text:$draft.start); TextField("Конец",text:$draft.end) }
                    TextField("Предмет",text:$draft.title,axis:.vertical)
                    TextField("Аудитория",text:$draft.room)
                    TextField("Преподаватели через запятую",text:$draft.teachers,axis:.vertical)
                    TextField("Комментарий",text:$draft.comment,axis:.vertical).lineLimit(3...8)
                    Text("Изменения будут видны всей группе. Укажите время в формате 09:00.").font(.footnote).foregroundStyle(.secondary)
                    if initial.original != nil { Button("Отменить пару",role:.destructive) { cancel = true } }
                    if account.busy { ProgressView() }
                    Text(errorText).foregroundStyle(.red)
                }.textFieldStyle(.roundedBorder).frame(maxWidth:640).padding(24)
            }.navigationTitle(initial.original == nil ? "Новая пара":"Изменить пару").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Закрыть") { if draft != initial { discard = true } else { dismiss() } } }
                ToolbarItem(placement:.confirmationAction) { Button("Сохранить") { save() }.disabled(!draft.valid || draft == initial) }
            }.disabled(account.busy)
            .confirmationDialog("Не сохранять изменения?",isPresented:$discard,titleVisibility:.visible) { Button("Не сохранять",role:.destructive) { dismiss() } }
            .confirmationDialog("Отменить пару для всей группы?",isPresented:$cancel,titleVisibility:.visible) { Button("Отменить пару",role:.destructive) { save(cancel:true) } }
        }.interactiveDismissDisabled()
    }
}

struct CuratorView: View {
    @ObservedObject private var account = Curator.shared
    @State private var email = ""
    @State private var password = ""
    @State private var selected = ""
    @State private var message = ""
    @State private var week = WeekFormat.monday(Date())
    @State private var lessons:[Lesson] = []
    @State private var changes:[PairOverride] = []
    @State private var draft:PairDraft?
    @State private var revert:PairOverride?
    @State private var loading = false
    var group:String { account.groups.contains(selected) ? selected : account.groups.first ?? "" }
    private func signIn() {
        Task {
            do { try await account.connect(email:email,password:password); message = "" }
            catch { message = error.localizedDescription }
            password = ""
        }
    }
    private func reload() async {
        lessons = []; changes = []
        guard !group.isEmpty else { return }
        loading = true; message = ""
        defer { if !Task.isCancelled { loading = false } }
        do {
            let target = group, date = week
            async let items = ScheduleAPI().fetchSite(group:target,week:date)
            let updates = try await WeekCache.shared.changes([target],week:date,requireFresh:true)
            try Task.checkCancellation()
            changes = updates
            let raw = try await items
            try Task.checkCancellation()
            lessons = PairOverride.apply(updates,to:ScheduleAPI.parse(raw,group:target),group:target,week:date)
        } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }
    var body: some View {
        List {
            if !Cloud.enabled { Text("Вход куратора недоступен в этой сборке.") }
            else if let address = account.email {
                Section("Мои группы") {
                    Text(address)
                    if group.isEmpty { Text("Пока группы не назначены. Обратитесь к администратору Lecturial.") }
                    else { Picker("Группа",selection:Binding(get:{ group },set:{ selected = $0 })) { ForEach(account.groups,id:\.self) { Text($0) } } }
                    Button("Обновить группы") { signIn() }
                    Button("Выйти",role:.destructive) { account.logout(); selected = ""; message = "" }
                }
                if !group.isEmpty { panel }
            } else {
                Section("Учётная запись куратора") {
                    TextField("Почта",text:$email).textInputAutocapitalization(.never).keyboardType(.emailAddress).autocorrectionDisabled()
                    SecureField("Пароль",text:$password)
                    Button("Войти") { signIn() }.disabled(email.isEmpty || password.isEmpty)
                }
            }
            if account.busy || loading { ProgressView() }
            if !message.isEmpty { Text(message).foregroundStyle(.red) }
        }.navigationTitle("Куратор").disabled(account.busy)
        .task(id:group + WeekFormat.string(week) + String(account.revision)) { await reload() }
        .refreshable { await reload() }
        .fullScreenCover(item:$draft) { PairEditor($0) }
        .alert("Вернуть расписание без этой правки?",isPresented:Binding(get:{ revert != nil },set:{ if !$0 { revert = nil } }),presenting:revert) { item in
            Button("Вернуть",role:.destructive) { Task { do { try await account.write(item.group,revert:item.id) } catch { message = error.localizedDescription } } }
            Button("Закрыть",role:.cancel) {}
        }
    }
    @ViewBuilder private var panel:some View {
        HStack {
            Button { week = WeekFormat.offset(week,-7) } label: { Image(systemName:"chevron.left") }
            Spacer(); Text(week,format:.dateTime.day().month().year()); Spacer()
            Button { week = WeekFormat.offset(week,7) } label: { Image(systemName:"chevron.right") }
        }.buttonStyle(.borderless)
        ForEach(0..<7,id:\.self) { i in
            let date = WeekFormat.string(WeekFormat.offset(week,i))
            let events = lessons.filter { $0.date == WeekFormat.day(date) }
            Section(WeekFormat.day(date)) {
                ForEach(events) { lesson in
                    Button(lesson.start+"–"+lesson.end+" · "+lesson.title) { draft = PairDraft(group,date,lesson) }
                }
                if events.isEmpty && !loading && message.isEmpty { Text("Свободный день").foregroundStyle(.secondary) }
                Button("Добавить пару") { draft = PairDraft(group,date) }.disabled(loading || !message.isEmpty)
            }
        }
        Section("Изменения на этой неделе") {
            if changes.isEmpty { Text("Изменений нет") }
            ForEach(changes) { change in
                let label = change.action == "cancel" ? "Отмена" : change.action == "add" ? "Добавление":"Правка"
                HStack { Text(label+" · "+WeekFormat.day(change.date)+" · "+change.start); Spacer(); Button("Вернуть") { revert = change } }
            }
        }
    }
}
