import SwiftUI
struct FreeInterval: Identifiable { var id: String { start.description }; var start: Date; var end: Date }
enum Availability {
    static func windows(from:Date,to:Date,lessons:[Lesson],minimum:TimeInterval=1800)->[FreeInterval] {
        let busy=lessons.compactMap { lesson -> (Date,Date)? in guard let start=lesson.begin,let end=lesson.finish,end>from,start<to,end>start else { return nil };return (max(start,from),min(end,to)) }.sorted { $0.0<$1.0 }
        var cursor=from,result:[FreeInterval]=[]
        for (start,end) in busy { if start.timeIntervalSince(cursor)>=minimum { result.append(FreeInterval(start:cursor,end:start)) };cursor=max(cursor,end) }
        if to.timeIntervalSince(cursor)>=minimum { result.append(FreeInterval(start:cursor,end:to)) };return result
    }
}
struct CommonWindowsView: View {
    @State private var keys=""
    @State private var day=Date()
    @State private var hours=8
    @State private var endHours=22
    @State private var results:[FreeInterval]=[]
    @State private var message=""
    @State private var busy=false
    @State private var generation=UUID()
    var body: some View { List {
        Section("Участники") { Text("Укажите точные группы через запятую. Для преподавателя используйте ключ teacher:UUID из выбора расписания.").font(.caption);TextField("ИОП-ИТ-26/1, ИОП-ИТ-26/2",text:$keys).autocorrectionDisabled();DatePicker("Дата",selection:$day,displayedComponents:.date);Stepper("С: \(hours):00",value:$hours,in:0...20);Stepper("До: \(endHours):00",value:$endHours,in:(hours+1)...24) }
        Button("Найти общие окна") {
            let id=UUID();generation=id;busy=true;message="";results=[]
            let targets=Array(Set(keys.split(separator:",").map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }.filter { !$0.isEmpty }))
            let date=day,fromHour=hours,toHour=endHours
            Task { do {
                guard !targets.isEmpty else { throw NSError(domain:"Analytics",code:1,userInfo:[NSLocalizedDescriptionKey:"Добавьте хотя бы одну группу"]) }
                let week=Calendar(identifier:.iso8601).dateInterval(of:.weekOfYear,for:date)!.start
                var lessons:[Lesson]=[]
                for target in targets { lessons += try await ScheduleAPI().fetch(group:target,week:week) }
                guard generation==id else { return }
                let start=Calendar.current.startOfDay(for:date)
                results=Availability.windows(from:start.addingTimeInterval(Double(fromHour)*3600),to:start.addingTimeInterval(Double(toHour)*3600),lessons:lessons)
                message="Проверено расписаний: \(targets.count) · общих окон: \(results.count)"
            } catch { if generation==id { message=error.localizedDescription } };if generation==id { busy=false } }
        }.disabled(busy)
        if busy { ProgressView("Загрузка всех расписаний…") };Text(message).font(.caption)
        ForEach(results) { interval in HStack { Text(interval.start,style:.time);Text("–");Text(interval.end,style:.time);Spacer();Text("\(Int(interval.end.timeIntervalSince(interval.start)/60)) мин").font(.caption) } }
    }.navigationTitle("Общие окна").onDisappear { generation=UUID();busy=false } }
}
struct RoomAvailabilityView: View {
    @State private var rooms:[TargetChoice]=[]
    @State private var selected=""
    @State private var date=Date()
    @State private var result:[FreeInterval]=[]
    @State private var message=""
    @State private var busy=false
    var body: some View { List {
        Text("Занятость проверяется по полному расписанию выбранной аудитории на сайте университета. Внеучебные занятия тоже учитываются.").font(.caption).foregroundStyle(.secondary)
        Picker("Аудитория",selection:$selected) { Text("Выберите аудиторию").tag("");ForEach(rooms) { Text($0.title).tag($0.id) } }
        DatePicker("День",selection:$date,displayedComponents:.date)
        Button("Проверить свободное время") { busy=true;result=[];Task { do { let week=Calendar(identifier:.iso8601).dateInterval(of:.weekOfYear,for:date)!.start;let lessons=try await ScheduleAPI().fetch(group:selected,week:week);let start=Calendar.current.startOfDay(for:date);result=Availability.windows(from:start.addingTimeInterval(8*3600),to:start.addingTimeInterval(22*3600),lessons:lessons);message=result.isEmpty ? "Свободных окон от 30 минут нет" : "Расписание аудитории обновлено" } catch { message=error.localizedDescription };busy=false } }.disabled(selected.isEmpty || busy)
        if busy { ProgressView() };Text(message).font(.caption)
        ForEach(result) { interval in HStack { Text(interval.start,style:.time);Text("–");Text(interval.end,style:.time) } }
    }.navigationTitle("Свободные аудитории").task { do { rooms=try await TargetDirectory().load(mode:"classroom") } catch { message=error.localizedDescription } } }
}
