import SwiftUI
import UserNotifications
import WidgetKit

struct StudyTask: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var due: Date
    var completed = false
    var note: String?
    var recurrence: String?
    var kind: String?
    var allDay: Bool?
    var durationMinutes: Int?
    var noDate: Bool?
    var noTime: Bool?
    var reminder: Int?
    var color: UInt32?
    var anchor: Date?
    static let colors:[UInt32] = [0x8AABFF,0x62D5E8,0x67D391,0xFF897D,0xB69DF8,0xE8B84A]
    static let types = [("task","✓ Задача"),("deadline","! Дедлайн"),("goal","◎ Цель"),("event","● Событие")]
    var repeating: Bool { recurrence != nil && recurrence != "none" && noDate != true }
    var dayOnly: Bool { allDay == true || noTime == true }
    var overdue: Bool { !completed && !repeating && noDate != true && due < Calendar.current.startOfDay(for:Date()) }
    var today: Bool { next(onOrAfter:Date()).map { Calendar.current.isDateInToday($0) } ?? false }
    var tint: Color { Color(hex:color ?? Self.colors[0]) }
    var label: String {
        guard let next = next(onOrAfter:Date()) else { return "Без даты" }
        let day = Calendar.current.isDateInToday(next) ? "Сегодня" : next.formatted(.dateTime.day().month().locale(Locale(identifier:"ru_RU")))
        return day + (dayOnly ? "" : " · "+next.formatted(date:.omitted,time:.shortened))
    }
    func next(onOrAfter date: Date) -> Date? {
        guard noDate != true else { return nil }
        guard repeating else { return due }
        let cal = Calendar.current
        let first = anchor ?? due, target = max(cal.startOfDay(for:date),cal.startOfDay(for:due))
        let unit:Calendar.Component
        switch recurrence {
        case "daily": unit = .day
        case "weekly": unit = .weekOfYear
        case "monthly": unit = .month
        case "yearly": unit = .year
        default: return due
        }
        let n = max(0,cal.dateComponents([unit],from:first,to:target).value(for:unit) ?? 0)
        for i in n...n+2 {
            if let result = cal.date(byAdding:unit,value:i,to:first), result >= target { return result }
        }
        return nil
    }
    func finish(_ start:Date) -> Date {
        if dayOnly { return Calendar.current.date(byAdding:.day,value:max(1,(durationMinutes ?? 1440)/1440),to:Calendar.current.startOfDay(for:start)) ?? start }
        return start.addingTimeInterval(Double(durationMinutes ?? 30)*60)
    }
}

@MainActor final class PlansStore:ObservableObject {
    @Published var tasks = UpdateData.plans()
    @Published var error = ""
    func save(_ item:StudyTask) {
        tasks.removeAll { $0.id == item.id }; tasks.append(item)
        tasks.sort { ($0.noDate == true ? Date.distantFuture:$0.due) < ($1.noDate == true ? Date.distantFuture:$1.due) }
        persist()
        Task { await reschedule(item) }
    }
    func toggle(_ original:StudyTask) {
        var item = original
        if !item.completed, item.repeating, let next = item.next(onOrAfter:WeekFormat.offset(max(Date(),item.due),1)) {
            item.anchor = item.anchor ?? item.due
            item.due = next
        } else { item.completed.toggle() }
        save(item)
    }
    func remove(_ item:StudyTask) {
        tasks.removeAll { $0.id == item.id }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers:identifiers(item))
        persist()
    }
    private func persist() {
        do {
            let data = try JSONEncoder().encode(tasks)
            UserDefaults.standard.set(data,forKey:"plans")
            WidgetStore.defaults?.set(data,forKey:"plans"); WidgetCenter.shared.reloadAllTimelines()
            Task {
                await PhoneCalendar.shared.sync()
                let week = WeekFormat.monday(Date())
                let current = UpdateData.lessons().filter { $0.begin.map { WeekFormat.monday($0) == week } == true }
                await OutlookSync.shared.automatic(lessons:current,group:UserDefaults.standard.string(forKey:"group") ?? "",week:week)
            }
        } catch { self.error = error.localizedDescription }
    }
    private func identifiers(_ item:StudyTask) -> [String] {
        [item.id.uuidString] + (1...7).map { item.id.uuidString+"-"+String($0) }
    }
    private func reschedule(_ item:StudyTask) async {
        let center = UNUserNotificationCenter.current()
        let ids = identifiers(item)
        center.removePendingNotificationRequests(withIdentifiers:ids)
        guard !item.completed, item.noDate != true, let minutes = item.reminder, minutes >= 0 else { return }
        do {
            guard try await center.requestAuthorization(options:[.alert,.sound]) else { error = "Разрешите уведомления в настройках iOS"; return }
            var date = item.next(onOrAfter:Date())
            for id in ids {
                guard let start = date, tasks.contains(item) else { break }
                let time = (item.dayOnly ? Calendar.current.startOfDay(for:start):start).addingTimeInterval(-Double(minutes)*60)
                if time > Date() {
                    let content = UNMutableNotificationContent()
                    content.title = item.title; content.body = item.note ?? ""; content.sound = .default
                    let trigger = UNCalendarNotificationTrigger(dateMatching:Calendar.current.dateComponents([.year,.month,.day,.hour,.minute],from:time),repeats:false)
                    try await center.add(UNNotificationRequest(identifier:id,content:content,trigger:trigger))
                }
                if !item.repeating { break }
                date = item.next(onOrAfter:WeekFormat.offset(start,1))
            }
        } catch { self.error = error.localizedDescription }
    }
}

struct PlansView:View {
    @StateObject private var store = PlansStore()
    @State private var filter = 0
    @State private var draft:StudyTask?
    @State private var deleting:StudyTask?
    @AppStorage("group") var group = ""
    private let filters = ["Активные","Сегодня","Готовые","Все"]
    private var active:[StudyTask] { store.tasks.filter { !$0.completed } }
    private var visible:[StudyTask] {
        switch filter { case 0:return active; case 1:return active.filter(\.today); case 2:return store.tasks.filter(\.completed); default:return store.tasks }
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment:.leading,spacing:14) {
                    if !staffMode(group) {
                        NavigationLink { DayPlannerView() } label: {
                            HStack {
                                VStack(alignment:.leading,spacing:6) {
                                    Label("План дня",systemImage:"calendar.day.timeline.left").font(.title3.bold())
                                    Text("Пары, задания из личного кабинета, дедлайны и свободное время").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                                }
                                Spacer(); Image(systemName:"arrow.up.right")
                            }.padding(20).background(Color.accentColor.opacity(0.13),in:RoundedRectangle(cornerRadius:26))
                        }.buttonStyle(PressCard())
                    }
                    Text("Мои планы").font(.title2.bold())
                    HStack(spacing:8) {
                        total(active.count,"активных",.accentColor)
                        total(active.filter(\.today).count,"на сегодня",.teal)
                        total(active.filter(\.overdue).count,"просрочено",.red)
                    }
                    HStack(spacing:3) {
                        ForEach(filters.indices,id:\.self) { i in
                            Button { withAnimation(.snappy) { filter = i } } label: {
                                Text(filters[i]).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                                    .frame(maxWidth:.infinity,minHeight:44)
                                    .foregroundStyle(filter == i ? Color.accentColor:.primary)
                                    .background(filter == i ? Color.accentColor.opacity(0.22):Color.secondary.opacity(0.09),in:RoundedRectangle(cornerRadius:filter == i ? 22:6))
                            }.buttonStyle(PressCard()).accessibilityAddTraits(filter == i ? .isSelected:[])
                        }
                    }.clipShape(Capsule())
                    if !store.error.isEmpty { Text(store.error).foregroundStyle(.red) }
                    if visible.isEmpty {
                        ContentUnavailableView(filter == 1 ? "На сегодня планов нет":"Здесь пока пусто",systemImage:"checklist",description:Text("Добавьте задачу, цель или событие"))
                    }
                    ForEach(visible) { task in card(task) }
                }.frame(maxWidth:640,alignment:.leading).padding(16).frame(maxWidth:.infinity)
            }.navigationTitle("Планы")
            .safeAreaInset(edge:.bottom,spacing:0) {
                HStack { Spacer()
                    Button { draft = StudyTask(title:"",due:Date().addingTimeInterval(3600),kind:"task",noDate:true,reminder:-1) } label: {
                        Label("Новый план",systemImage:"plus").font(.headline).padding(6)
                    }.buttonStyle(.borderedProminent).buttonBorderShape(.roundedRectangle(radius:20)).controlSize(.large)
                }.frame(maxWidth:640).padding(.horizontal,18).padding(.vertical,8)
            }
            .fullScreenCover(item:$draft) { item in
                PlanEditor(initial:item,isNew:!store.tasks.contains(where:{ $0.id == item.id })) { updated in
                    store.save(updated); draft = nil
                } delete: { store.remove(item); draft = nil }
            }
            .alert("Удалить план?",isPresented:Binding(get:{ deleting != nil },set:{ if !$0 { deleting = nil } }),presenting:deleting) { task in
                Button("Удалить",role:.destructive) { store.remove(task) }; Button("Отмена",role:.cancel) {}
            } message: { Text($0.title) }
        }
    }
    private func total(_ count:Int,_ name:String,_ tint:Color) -> some View {
        VStack(spacing:4) {
            Text(count.formatted()).font(.title.bold()).foregroundStyle(tint)
            Text(name).font(.caption).lineLimit(1).minimumScaleFactor(0.75)
        }.padding(.vertical,14).frame(maxWidth:.infinity).background(tint.opacity(0.12),in:RoundedRectangle(cornerRadius:22))
    }
    private func card(_ task:StudyTask) -> some View {
        HStack(spacing:12) {
            Button { store.toggle(task) } label: {
                Image(systemName:task.completed ? "checkmark.circle.fill":"circle").font(.title2).frame(width:40,height:48).foregroundStyle(task.tint)
            }.accessibilityLabel("Отметить выполнение")
            Button { draft = task } label: {
                VStack(alignment:.leading,spacing:6) {
                    Text((StudyTask.types.first { $0.0 == (task.kind ?? "task") }?.1 ?? "")+"  ·  "+task.label).font(.caption.bold()).foregroundStyle(task.overdue ? Color.red:task.tint)
                    Text(task.title).font(.headline).strikethrough(task.completed)
                    if let note = task.note, !note.isEmpty { Text(note).lineLimit(3).font(.subheadline).foregroundStyle(.secondary) }
                    if task.repeating { Label("Повторяется",systemImage:"repeat").font(.caption) }
                }.multilineTextAlignment(.leading).frame(maxWidth:.infinity,alignment:.leading)
            }
            Menu {
                Button("Изменить") { draft = task }
                Button("Удалить",role:.destructive) { deleting = task }
            } label: { Image(systemName:"ellipsis").frame(width:36,height:44) }
        }.buttonStyle(PressCard()).padding(.horizontal,12).padding(.vertical,16)
            .background(task.tint.opacity(0.11),in:RoundedRectangle(cornerRadius:24))
    }
}

struct PlanEditor:View {
    @Environment(\.dismiss) var dismiss
    let initial:StudyTask
    let isNew:Bool
    let save:(StudyTask)->Void
    let delete:()->Void
    @State private var task:StudyTask
    @State private var discard = false
    @State private var removing = false
    init(initial:StudyTask,isNew:Bool,save:@escaping (StudyTask)->Void,delete:@escaping ()->Void) {
        self.initial = initial; self.isNew = isNew; self.save = save; self.delete = delete; _task = State(initialValue:initial)
    }
    var event:Bool { task.kind == "event" }
    var valid:Bool { !task.title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && (!event || task.noDate != true) }
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:120))],alignment:.leading,spacing:8) {
                        ForEach(StudyTask.types,id:\.0) { type in
                            Button {
                                task.kind = type.0
                                if event { task.noDate = false; task.noTime = false }
                            } label: {
                                Text(type.1).font(.headline).frame(maxWidth:.infinity,minHeight:46)
                                    .background(Color.accentColor.opacity((task.kind ?? "task") == type.0 ? 0.26:0.08),in:Capsule())
                            }.buttonStyle(PressCard())
                        }
                    }
                    TextField("Название",text:$task.title,axis:.vertical).font(.title2.bold())
                    TextField("Заметка (необязательно)",text:Binding(get:{ task.note ?? "" },set:{ task.note = $0 }),axis:.vertical).lineLimit(3...8)
                    dates
                    if task.noDate != true {
                        Picker("Повтор",selection:Binding(get:{ task.recurrence ?? "none" },set:{ task.recurrence = $0 })) {
                            Text("Не повторять").tag("none"); Text("Каждый день").tag("daily"); Text("Каждую неделю").tag("weekly"); Text("Каждый месяц").tag("monthly"); Text("Каждый год").tag("yearly")
                        }.pickerStyle(.menu)
                        Picker("Локальное уведомление",selection:Binding(get:{ task.reminder ?? -1 },set:{ task.reminder = $0 })) {
                            Text("Нет").tag(-1); Text("В момент").tag(0); Text("За 10 мин").tag(10); Text("За 30 мин").tag(30); Text("За час").tag(60); Text("За день").tag(1440)
                        }.pickerStyle(.menu)
                    }
                    Text("Цвет").font(.headline)
                    HStack {
                        ForEach(StudyTask.colors,id:\.self) { color in
                            Button { task.color = color } label: {
                                Circle().fill(Color(hex:color)).frame(width:34,height:34)
                                    .overlay { if (task.color ?? StudyTask.colors[0]) == color { Image(systemName:"checkmark").bold().foregroundStyle(.black) } }
                            }.frame(maxWidth:.infinity,minHeight:44).accessibilityLabel("Цвет \((StudyTask.colors.firstIndex(of:color) ?? 0)+1)")
                        }
                    }
                    if !isNew { Toggle("Выполнено",isOn:$task.completed); Button("Удалить план",role:.destructive) { removing = true } }
                }.textFieldStyle(.roundedBorder).padding(22).frame(maxWidth:640)
            }.navigationTitle(isNew ? "Новый план":"Изменить план").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Закрыть") { if initial == task { dismiss() } else { discard = true } } }
                ToolbarItem(placement:.confirmationAction) { Button("Сохранить") {
                    task.title = task.title.trimmingCharacters(in:.whitespacesAndNewlines)
                    if task.due != initial.due || task.recurrence != initial.recurrence { task.anchor = nil }
                    if task.noDate == true { task.reminder = -1; task.recurrence = "none" }
                    save(task)
                }.disabled(!valid) }
            }
            .confirmationDialog("Не сохранять изменения?",isPresented:$discard,titleVisibility:.visible) {
                Button("Не сохранять",role:.destructive) { dismiss() }; Button("Продолжить",role:.cancel) {}
            }
            .confirmationDialog("Удалить план?",isPresented:$removing,titleVisibility:.visible) { Button("Удалить",role:.destructive,action:delete) }
        }.interactiveDismissDisabled()
    }
    @ViewBuilder private var dates:some View {
        if !event { Toggle("Указать дату",isOn:Binding(get:{ task.noDate != true },set:{ task.noDate = !$0 })) }
        if task.noDate != true {
            if event {
                Toggle("Весь день",isOn:Binding(get:{ task.allDay == true },set:{ task.allDay = $0; task.durationMinutes = $0 ? 1440:30 }))
            } else {
                Toggle("Указать время",isOn:Binding(get:{ !task.dayOnly },set:{ task.noTime = !$0; task.allDay = false }))
            }
            DatePicker(event ? "Начало":"Срок",selection:$task.due,displayedComponents:task.dayOnly ? [.date]:[.date,.hourAndMinute])
            if event {
                if task.dayOnly {
                    Stepper("Дней: \(max(1,(task.durationMinutes ?? 1440)/1440))",value:Binding(get:{ max(1,(task.durationMinutes ?? 1440)/1440) },set:{ task.durationMinutes = $0*1440 }),in:1...366)
                } else {
                    DatePicker("Окончание",selection:Binding(get:{ task.finish(task.due) },set:{ task.durationMinutes = max(1,Int(($0.timeIntervalSince(task.due)/60).rounded())) }),in:task.due.addingTimeInterval(60)...)
                }
            }
        }
    }
}
