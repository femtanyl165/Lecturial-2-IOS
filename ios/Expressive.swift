import UserNotifications
import SwiftUI

enum Agreement {
    static let version = 2
    static var accepted: Bool { UserDefaults.standard.integer(forKey:"termsVersion") >= version }
    static let topics = [
        ("Что это за приложение", "Lecturial 2 — бесплатное студенческое приложение без рекламы для личных учебных целей. Это официальный порт Lecturial для iOS. Университет «Сириус» приложение не выпускает и за него не отвечает."),
        ("Расписание может ошибаться", "Занятия загружаются с schedule.siriusuniversity.ru и из общего кэша Lecturial. Переносы, экзамены и другие важные события сверяйте с официальными источниками университета."),
        ("Общее расписание", "Когда общий кэш подключён, в Supabase передаются группа, даты недели и случайный номер установки. По запросу сервера приложение отправляет публичные занятия с сайта. Кураторы могут менять расписание назначенных им групп."),
        ("Ваши данные", "Настройки, планы и данные личного кабинета сохраняются на устройстве. Пароль от кабинета вводится на сайте университета. Для загрузки карты с вашего разрешения приложение передаёт сервису навигатора краткосрочные cookie сессии. Геопозиция используется на устройстве."),
        ("По вашему выбору", "При синхронизации занятия и планы попадают в выбранный календарь или Outlook. При включённом Bluetooth телефоны рядом могут получить подписанную неделю вашей группы. Сервис не передаёт по Bluetooth оценки, планы или данные входа."),
        ("Учётные записи", "Используйте собственную учётную запись в соответствии с правилами университета. Не передавайте доступ другим людям."),
        ("Без гарантий", "Приложение может работать с перебоями. Навигация в здании и обмен расписанием по Bluetooth экспериментальные. Сверяйте маршрут с указателями."),
        ("Обновления и отказ", "Новые версии публикуются на GitHub. При существенном изменении соглашения мы попросим принять его снова. Если вы не согласны, прекратите использование. Удаление приложения не отменяет записи, уже добавленные в сторонние календари.")
    ]
}

struct PressCard: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .spring(duration:0.22,bounce:0.24),value:configuration.isPressed)
    }
}

struct AgreementView: View {
    var required = false
    @State private var checked = false
    @AppStorage("termsVersion") private var version = 0
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                Text("Пользовательское соглашение").font(.largeTitle.bold())
                ForEach(Agreement.topics.indices,id:\.self) { i in
                    VStack(alignment:.leading,spacing:6) {
                        Text(Agreement.topics[i].0).font(.headline).foregroundStyle(Color.accentColor)
                        Text(Agreement.topics[i].1).fixedSize(horizontal:false,vertical:true)
                    }
                }
                Link("Вопросы и ошибки на GitHub",destination:URL(string:"https://github.com/femtanyl165/Lecturial-2-IOS/issues")!)
            }.frame(maxWidth:640,alignment:.leading).padding(24).frame(maxWidth:.infinity)
        }.safeAreaInset(edge:.bottom,spacing:0) {
            if required {
                VStack(spacing:12) {
                    Button { checked.toggle() } label: {
                        Label("Я прочитал(а) соглашение и принимаю его",systemImage:checked ? "checkmark.square.fill":"square").frame(maxWidth:.infinity,alignment:.leading)
                    }.accessibilityValue(checked ? "Принято":"Не принято")
                    Button { version = Agreement.version } label: {
                        Text("Принять и продолжить").frame(maxWidth:.infinity)
                    }.buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule).disabled(!checked)
                }.frame(maxWidth:640).padding().frame(maxWidth:.infinity).background(.regularMaterial)
            }
        }
    }
}

struct RootGate: View {
    @AppStorage("termsVersion") var version = 0
    @AppStorage("setupFinished") var setup = false
    @AppStorage("theme") var theme = "sirius"
    @AppStorage("customAccent") var custom = "B7C7FF"
    @AppStorage("dark") var dark = true
    var body: some View {
        Group {
            if !setup { SetupFlow() }
            else if version < Agreement.version { AgreementView(required:true) }
            else { AppRootView() }
        }.tint(themeColor(theme,custom:custom)).preferredColorScheme(isPaperTheme(theme) || !dark ? .light:.dark)
            .environment(\.locale,Locale(identifier:"ru_RU"))
    }
}
enum TutorService {
    static func unlock(_ code:String) async throws -> String {
        guard Cloud.enabled else { throw ServiceError("Вход тьютора недоступен в этой сборке") }
        guard let id = try await Cloud.call("rest/v1/rpc/tutor_unlock",body:["p_code":code.trimmingCharacters(in:.whitespacesAndNewlines)]) as? String, !id.isEmpty else { throw ServiceError("Код не подходит") }
        return id
    }
    static func validate() async {
        let defaults = UserDefaults.standard
        guard let id = defaults.string(forKey:"tutorID"), !id.isEmpty else { return }
        let active: Bool?
        if ["t1","shared"].contains(id) { active = false }
        else { active = try? await Cloud.call("rest/v1/rpc/tutor_active",body:["p_id":id]) as? Bool }
        if active == false && defaults.string(forKey:"tutorID") == id { defaults.removeObject(forKey:"tutorID") }
    }
}

func staffMode(_ group:String) -> Bool {
    let tutor = UserDefaults.standard.string(forKey:"tutorID") ?? ""
    return group.hasPrefix("teacher:") || !["","t1","shared"].contains(tutor)
}

struct SetupFlow:View {
    @AppStorage("setupFinished") private var finished = false
    @AppStorage("group") private var group = ""
    @AppStorage("scheduleLayout") private var layout = "feed"
    @AppStorage("dark") private var dark = true
    @AppStorage("theme") private var theme = "sirius"
    @AppStorage("termsVersion") private var terms = 0
    @Environment(\.dismiss) private var dismiss
    @State private var step = 0
    @State private var alerts = ""
    private let titles = ["Добро пожаловать","Соглашение","Ваше расписание","Личный кабинет","Уведомления","Оформление","Вид расписания","Всё готово"]
    private func advance() {
        if step == 7 { if finished { dismiss() } else { finished = true }; return }
        if step == 0 && Agreement.accepted { step = 2 }
        else { step += step == 2 && staffMode(group) ? 2:1 }
    }
    var body:some View {
        NavigationStack {
            if step == 1 {
                AgreementView(required:true).onChange(of:terms) { if Agreement.accepted { advance() } }
            } else {
                ScrollView {
                    VStack(alignment:.leading,spacing:22) {
                        if step > 0 { ProgressView(value:Double(step),total:7) }
                        if step == 0 { Image("LecturialAvatar").resizable().frame(width:112,height:112).clipShape(RoundedRectangle(cornerRadius:34)) }
                        Text(titles[step]).font(.largeTitle.bold())
                        content
                    }.frame(maxWidth:640,alignment:.leading).padding(24).frame(maxWidth:.infinity)
                }.safeAreaInset(edge:.bottom) {
                    HStack {
                        if step >= 2 { Button("Назад") { step -= (step == 2 || (step == 4 && staffMode(group))) ? 2:1 } }
                        Spacer()
                        Button { advance() } label: { Text(step == 0 ? "Начать" : step == 7 ? "Открыть приложение":"Далее").frame(minWidth:110) }
                            .buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
                            .disabled(step == 2 && group.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                    }.frame(maxWidth:640).padding().frame(maxWidth:.infinity).background(.regularMaterial)
                }
            }
        }
    }
    @ViewBuilder private var content:some View {
        switch step {
        case 0:
            Text("Расписание, оценки, планы и календари — в одном приложении.").font(.title2)
            Label("Расписание доступно и без интернета после первой загрузки",systemImage:"calendar")
            Label("Уведомления можно настроить позже",systemImage:"bell")
        case 2:
            GroupAutocomplete(group:$group)
            NavigationLink("Найти преподавателя или аудиторию") { TargetSearchView() }
            if !group.isEmpty {
                Label(group,systemImage:"checkmark.circle.fill").foregroundStyle(Color.accentColor)
                if !group.contains(":") { LanguageTeacherPicker() }
            }
            DisclosureGroup("Ввести группу вручную") { TextField("Название группы",text:$group).textFieldStyle(.roundedBorder).autocorrectionDisabled() }
        case 3:
            Text("Оценки, посещаемость, домашние задания и новости. Войти можно позже во вкладке «Учёба».")
            NavigationLink("Подключить личный кабинет") { ExpressiveStudyView() }
        case 4:
            Text("Получайте напоминания о занятиях и дедлайнах.")
            Button("Разрешить уведомления") {
                Task {
                    let allowed = try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound,.badge])
                    alerts = allowed == true ? "Уведомления разрешены":"Разрешение можно изменить в настройках iOS"
                }
            }.buttonStyle(.bordered)
            Text(alerts).font(.footnote)
        case 5:
            Toggle("Тёмная тема",isOn:$dark)
            LazyVGrid(columns:[GridItem(.adaptive(minimum:64))],spacing:16) {
                ForEach(["sirius","sunset","amethyst","ocean","forest","sakura","amber","neon"],id:\.self) { name in
                    Button { theme = name } label: {
                        Circle().fill(themeColor(name)).frame(width:54,height:54).overlay { if theme == name { Image(systemName:"checkmark").bold().foregroundStyle(.black) } }
                    }.buttonStyle(PressCard()).accessibilityLabel(name)
                }
            }
            NavigationLink("Все настройки оформления") { AppearanceView() }
        case 6: LayoutChooser(layout:$layout)
        default:
            Label(group,systemImage:"checkmark.circle.fill").font(.title2)
            Text(staffMode(group) ? "Откройте статистику по расписанию и настройте календари." : "Добавьте виджет, подключите календарь и откройте план дня во вкладке «Планы».")
        }
    }
}
