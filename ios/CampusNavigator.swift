import SwiftUI
import AVFoundation

private enum NavPanel:String,Identifiable {
    case search = "Маршрут", history = "История", blocks = "Перекрытия", settings = "Настройки"
    var id:String { rawValue }
}
private func glyph(_ name:String,_ size:CGFloat = 24) -> some View {
    Image("ya_"+name).resizable().scaledToFit().frame(width:size,height:size)
}
private extension View {
    func floating(_ radius:CGFloat = 28) -> some View {
        background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:radius))
            .shadow(color:.black.opacity(0.16),radius:5,y:2)
    }
}
struct CampusDirectoryView:View {
    let map:CampusPack, update:()->Void
    @Environment(\.colorScheme) private var scheme
    @AppStorage("theme") private var theme = "sirius"
    @AppStorage("customAccent") private var custom = "B7C7FF"
    @AppStorage("campusAccess") private var level = 1
    @AppStorage("campusLocks") private var locks = false
    @AppStorage("campusAccessible") private var accessible = false
    @AppStorage("campusVoice") private var voice = 0
    @AppStorage("campusHistory") private var history = ""
    @AppStorage("campusDestination") private var destination = ""
    @StateObject private var gps = CampusPosition()
    @State private var camera = CampusCamera()
    @State private var floor = 1
    @State private var panel:NavPanel?
    @State private var start:RouteRoom?
    @State private var end:RouteRoom?
    @State private var focus:RouteRoom?
    @State private var blocks:[CampusBlock] = []
    @State private var paths:[RouteResult] = []
    @State private var selected = 0
    @State private var progress = 0
    @State private var step = 0
    @State private var guiding = false
    @State private var expanded = false
    @State private var editingStart = false
    @State private var loading = false
    @State private var query = ""
    @State private var category = ""
    @State private var status = ""
    @State private var pendingUpdate = false
    @State private var resumeGuidance = false
    @State private var deviationSince:Date?
    @State private var revision = UUID()
    @State private var viewport = CGSize.zero
    @State private var speech = AVSpeechSynthesizer()
    private var accent:Color { themeColor(theme,custom:custom) }
    private var route:RouteResult? { paths.indices.contains(selected) ? paths[selected]:nil }
    private var wide:Bool { viewport.width>650 && viewport.width>viewport.height }
    private var planning:Bool { start != nil || end != nil }
    private var recent:[String] { history.split(separator:",").map(String.init) }
    private var north:Double {
        let m = map.geo
        guard m.count == 3,m.allSatisfy({ $0.count == 2 }) else { return 0 }
        let det = m[0][0]*m[1][1]-m[0][1]*m[1][0]
        return det == 0 ? 0 : -atan2(-m[1][0]/det,m[0][0]/det)
    }
    var body:some View {
        GeometryReader { geo in
            ZStack {
                CampusSurface(map:map,floor:floor,dark:scheme == .dark,camera:$camera) { p,precise in
                    if !guiding { focus = map.pick(p,floor:floor,precise:precise) }
                }
                CampusOverlay(map:map,camera:camera,floor:floor,accent:accent,paths:paths,selected:selected,progress:progress,start:start,end:end,focus:focus,blocks:blocks,locks:locks,level:level,location:gps.point,accuracy:gps.accuracy)
                VStack(spacing:6) {
                    if guiding, let route, route.moves.indices.contains(step) {
                        let move = route.moves[step]
                        HStack { glyph(move.icon,34); VStack(alignment:.leading) {
                            Text(move.text).bold().lineLimit(2)
                            Text("Через \(Int(remaining(route,until:move.index))) м").font(.caption)
                            if step+1 < route.moves.count && viewport.height>550 {
                                Text("Затем · "+route.moves[step+1].text).font(.caption).lineLimit(1)
                            }
                        }; Spacer(); Button { voice = (voice+1)%3 } label:{ glyph(["sound_off","sound_important","sound_on"][voice]) } }
                            .padding(12).floating(20)
                    } else {
                        Text(status.isEmpty ? "НТУ «Сириус» · \(floor) этаж":status).font(.caption.bold()).lineLimit(2).padding(.horizontal,14).padding(.vertical,7).floating(18)
                    }
                    HStack(alignment:.bottom) {
                        if wide { bottom.frame(width:320) }
                        Spacer()
                        controls
                    }
                    if !wide { bottom }
                }.padding(10)
            }.clipped().onChange(of:geo.size,initial:true) { _,size in
                viewport = size
                anchor()
                if camera.scale == 1 { reset() }
                consume()
            }
        }
        .font(.custom("Manrope",size:16)).buttonStyle(.plain).tint(accent)
        .onAppear { gps.geo = map.geo }
        .onDisappear { gps.stop(); speech.stopSpeaking(at:.immediate) }
        .onChange(of:destination) { consume() }
        .onChange(of:planning) { anchor() }
        .onChange(of:level) { recalculate() }
        .onChange(of:accessible) { recalculate() }
        .onChange(of:gps.message) { status = gps.message }
        .onChange(of:gps.point) { follow() }
        .sheet(item:$panel,onDismiss:{ if pendingUpdate { pendingUpdate = false; update() } }) { item in
            NavigationStack {
                Group {
                    switch item {
                    case .settings: settings
                    case .blocks: closures
                    case .history,.search: search(item)
                    }
                }.navigationTitle(item.rawValue).navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement:.cancellationAction) { Button("Закрыть") { panel = nil } } }
            }.presentationCornerRadius(28).tint(accent)
        }
        .task(id:revision) { await calculate() }
    }
    private func anchor() {
        camera.anchor = CGPoint(x:viewport.width/2+(wide ? 132:-24),y:max(50,viewport.height/2-(wide ? 0:planning ? 90:54)))
    }
    private func reset() {
        camera.fit(map.places.filter { $0.floor == floor && $0.priority>=1 }.map { CGPoint(x:$0.x,y:$0.y) },available)
        if camera.scale == 24 { camera.center = map.origin; camera.scale = 1 }
    }
    private var available:CGSize { CGSize(width:max(80,viewport.width-(wide ? 430:100)),height:max(70,viewport.height-(wide ? 90:planning ? 345:220))) }
    private func fit(_ path:RouteResult) { camera.fit(path.points.map(\.point),available) }
    private func control(_ image:String,_ text:String,_ action:@escaping ()->Void) -> some View {
        Button(action:action) { glyph(image,26).frame(width:52,height:48).contentShape(Rectangle()) }.floating(16).accessibilityLabel(text)
    }
    private var controls:some View {
        ScrollView(showsIndicators:false) {
            VStack(spacing:8) {
                VStack(spacing:0) {
                    ForEach([3,2,1],id:\.self) { n in
                        Button { floor = n } label:{
                            Text(String(n)).bold().frame(width:46,height:44)
                                .foregroundStyle(floor == n ? Color.black:Color.primary)
                                .background(floor == n ? accent:.clear,in:RoundedRectangle(cornerRadius:13))
                        }.accessibilityLabel("Этаж \(n)")
                    }
                }.padding(3).floating(16)
                control("plus","Приблизить") { camera.transform(at:camera.anchor,zoom:1.6) }
                control("minus","Отдалить") { camera.transform(at:camera.anchor,zoom:1/1.6) }
                control("compass","На север") { camera.rotation = north }
                control("cat_home","Показать весь этаж") { reset() }
                control("nav_arrow","Моё местоположение") { gps.start(); follow() }
            }.padding(.vertical,5)
        }.frame(width:58).scrollBounceBehavior(.basedOnSize)
    }
    @ViewBuilder private var bottom:some View {
        if let room = focus {
            VStack(alignment:.leading,spacing:10) {
                HStack { Text(room.title).bold().lineLimit(2); Spacer(); Button { focus = nil } label:{ glyph("close") } }
                Text(["\(room.floor) этаж",room.zone.map{"Зона "+$0},room.area.map{"\(Int($0)) м²"}].compactMap{$0}.joined(separator:" · ")).font(.caption)
                HStack {
                    Button("Отсюда") { choose(room,true) }
                    Button("Сюда") { choose(room,false) }
                    Spacer()
                    Button { blocks.append(map.block(room)); focus = nil; recalculate() } label:{ glyph("warning") }.accessibilityLabel("Перекрыто здесь")
                }.buttonStyle(.bordered).foregroundStyle(accent)
            }.padding(16).floating()
        } else if planning { plan }
        else {
            VStack(spacing:12) {
                HStack {
                    control("warning","Перекрытие в центре") {
                        focus = map.pick(camera.center,floor:floor,precise:true)
                    }
                    Spacer()
                }
                Button { open(false) } label:{
                    HStack(spacing:16) { glyph("search"); Text("Найти аудиторию").foregroundStyle(.secondary); Spacer() }
                        .padding(.horizontal,20).frame(height:56).floating()
                }
                HStack(spacing:0) {
                    tab("search","Поиск",.search)
                    tab("bookmark","История",.history)
                    tab("warning","Перекрытия",.blocks)
                    tab("gear","Настройки",.settings)
                }.padding(.vertical,9).floating()
            }
        }
    }
    private func tab(_ image:String,_ title:String,_ item:NavPanel) -> some View {
        Button { open(false,item) } label:{
            VStack(spacing:3) { glyph(image,28); Text(title).font(.caption).lineLimit(1).minimumScaleFactor(0.7) }.frame(maxWidth:.infinity)
        }
    }
    private func open(_ from:Bool,_ item:NavPanel = .search) {
        editingStart = from; query = ""; category = ""; panel = item
    }
    private var endpoints:some View {
        VStack(spacing:6) {
            ForEach([true,false],id:\.self) { from in
                Button {
                    if panel == nil { open(from) } else { editingStart = from; query = ""; category = "" }
                } label:{
                    HStack {
                        glyph(from ? "dot_from":"dot_to",18)
                        Text((from ? start:end)?.title ?? (from ? "Откуда":"Куда")).lineLimit(1)
                        Spacer()
                    }.padding(8).background(.quaternary,in:Capsule())
                }.buttonStyle(.plain)
            }
        }
    }
    private var plan:some View {
        VStack(spacing:9) {
            if guiding, let r = route {
                let fraction = min(1,remaining(r,until:r.points.count-1)/max(0.01,r.meters))
                HStack {
                    Text("\(Int(r.meters*fraction)) м · \(max(1,Int(ceil(r.seconds*fraction/60)))) мин").bold()
                    Spacer()
                    Text(Date().addingTimeInterval(r.seconds*fraction),style:.time)
                }
                HStack {
                    Button("Завершить") { clear() }; Spacer()
                    Button(step+1 == r.moves.count ? "Прибыл":"Дальше") { advance() }.buttonStyle(.borderedProminent)
                }
            } else {
                Capsule().fill(.secondary.opacity(0.45)).frame(width:38,height:4)
                HStack {
                    endpoints
                    VStack { Button { clear() } label:{ glyph("close") }; Button { panel = .settings } label:{ glyph("gear") } }
                }
                if loading { ProgressView() }
                if let r = route {
                    ScrollView(.horizontal,showsIndicators:false) {
                        HStack {
                            ForEach(paths.indices,id:\.self) { i in
                                Button { selected = i; fit(paths[i]) } label:{
                                    VStack(alignment:.leading) {
                                        Text(paths[i].label).font(.caption)
                                        Text("\(paths[i].minutes) мин · \(Int(paths[i].meters)) м").bold()
                                    }.padding(10).background(accent.opacity(i == selected ? 0.32:0.08),in:RoundedRectangle(cornerRadius:18))
                                }
                            }
                        }
                    }
                    if expanded {
                        ScrollView {
                            ForEach(r.moves.indices,id:\.self) { i in
                                let m = r.moves[i]
                                Button { show(r.points[m.index]) } label:{ HStack { glyph(m.icon); Text(m.text); Spacer() }.padding(6) }
                            }
                        }.frame(height:min(130,viewport.height*0.18))
                    }
                }
                HStack {
                    Button { accessible.toggle() } label:{ glyph("accessible").foregroundStyle(accessible ? accent:Color.secondary) }.accessibilityLabel("Без лестниц и эскалаторов")
                    Button(expanded ? "Свернуть":"Шаги") { expanded.toggle() }.disabled(route == nil)
                    Spacer()
                    Button("Поехали") { begin() }
                        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).disabled(route == nil)
                }
            }
        }.padding(14).floating()
        .simultaneousGesture(DragGesture(minimumDistance:30).onEnded { value in
            guard !guiding, route != nil, abs(value.translation.height)>abs(value.translation.width) else { return }
            withAnimation(.snappy) { expanded = value.translation.height < 0 }
        })
    }
    private var settings:some View {
        Form {
            Section("Объект") {
                Text("НТУ «Сириус»")
                Link("До кампуса · Яндекс Карты",destination:yandexCampusURL())
                Button("Обновить карту") { pendingUpdate = true; panel = nil }
            }
            Section("Голосовые подсказки") {
                Picker("Голос",selection:$voice) { Text("Выкл").tag(0); Text("Важные").tag(1); Text("Все").tag(2) }.pickerStyle(.segmented)
            }
            Section("Мой пропуск СКУД") {
                Picker("Пропуск",selection:$level) { Text("Нет (гость)").tag(0); Text("Базовый").tag(1); Text("Расширенный").tag(2) }.pickerStyle(.segmented)
                Toggle("Показывать проходы СКУД на карте",isOn:$locks)
                Toggle("Без лестниц и эскалаторов",isOn:$accessible)
            }
            Button(gps.message) { gps.start() }
        }
    }
    private var closures:some View {
        List {
            if blocks.isEmpty { Text("Удерживайте точку на карте и нажмите на значок предупреждения.") }
            ForEach(blocks) { b in
                Button("\(b.place.title) · \(b.place.floor) этаж") { panel = nil; center(b.place) }
            }.onDelete { blocks.remove(atOffsets:$0); recalculate() }
            if !blocks.isEmpty { Button("Убрать все",role:.destructive) { blocks = []; recalculate() } }
        }
    }
    private let categories = [("wc","cat_wc","Туалеты"),("lift","elevator_small","Лифты"),("stair","stairs_glyph","Лестницы"),("escalator","escalator_small","Эскалаторы"),("entrance","cat_door","Входы"),("food","cat_food","Питание"),("hall","cat_hall","Залы"),("meet","cat_meet","Переговорные")]
    private var results:[RouteRoom] {
        let q = RouteRoom.key(query), ids = recent
        let ref = editingStart ? end:start
        var hits:[(RouteRoom,Int,Double)] = []
        for r in map.routes.rooms where r.category(category) {
            let index = ids.firstIndex(of:r.id)
            if panel == .history && index == nil { continue }
            let keys = r.title.components(separatedBy:" · ").map(RouteRoom.key)
            if !q.isEmpty && !keys.joined().contains(q) { continue }
            let rank = q.isEmpty ? index ?? 11 : keys.contains(q) ? 0 : keys.contains(where:{ $0.hasPrefix(q) }) ? 1:2
            let distance = ref.map { r.distance($0)+Double(abs(r.floor-$0.floor))*10 } ?? hypot(r.x-camera.center.x,r.y-camera.center.y)
            hits.append((r,rank,distance))
        }
        hits.sort { a,b in a.1 == b.1 ? a.2<b.2 : a.1<b.1 }
        return hits.map { $0.0 }
    }
    private func search(_ item:NavPanel) -> some View {
        let list = results
        return List {
            endpoints
            TextField(editingStart ? "Откуда: номер, название, лифт…":"Куда: номер, название, лифт…",text:$query).autocorrectionDisabled()
            if item == .search {
                Button("Моё местоположение") {
                    gps.start()
                    if let p = gps.point, map.pick(p,floor:floor,precise:true) != nil {
                        choose(RouteRoom(id:"gps",floor:floor,title:"Моё местоположение",x:p.x,y:p.y),editingStart)
                    }
                }
                Text(gps.message).font(.caption)
                LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:4)) {
                    ForEach(categories.indices,id:\.self) { i in
                        let c = categories[i]
                        Button { category = category == c.0 ? "":c.0 } label:{
                            VStack { glyph(c.1); Text(c.2).font(.caption2).lineLimit(1).minimumScaleFactor(0.6) }
                                .frame(maxWidth:.infinity).padding(.vertical,8).background(accent.opacity(category == c.0 ? 0.4:0.08),in:RoundedRectangle(cornerRadius:16))
                        }.buttonStyle(.plain)
                    }
                }
            } else { Button("Очистить историю",role:.destructive) { history = "" } }
            if list.isEmpty { Text(item == .history ? "История пуста":"Ничего не найдено") }
            ForEach(list) { r in
                Button { choose(r,editingStart) } label:{
                    HStack { Text(r.title); Spacer(); Text("\(r.floor) эт.").foregroundStyle(.secondary) }
                }.buttonStyle(.plain)
            }
        }.scrollDismissesKeyboard(.interactively)
    }
    private func consume() {
        guard !destination.isEmpty else { return }
        open(false); query = destination; destination = ""
    }
    private func center(_ r:RouteRoom) { floor = r.floor; camera.center = r.point; camera.scale = 17 }
    private func choose(_ room:RouteRoom,_ from:Bool) {
        history = ([room.id]+recent.filter{$0 != room.id}).prefix(10).joined(separator:",")
        if from { start = room } else { end = room }
        panel = nil; focus = nil; center(room); recalculate()
    }
    private func clear() { start = nil; end = nil; focus = nil; recalculate() }
    private func recalculate() {
        revision = UUID(); paths = []; selected = 0; progress = 0; step = 0; status = ""
        guiding = false; resumeGuidance = false; deviationSince = nil; expanded = false; loading = false; speech.stopSpeaking(at:.immediate)
    }
    private func calculate() async {
        guard let start, let end else { return }
        let id = revision
        loading = true
        let work = Task.detached(priority:.userInitiated) { [map,level,blocks,accessible] () -> [RouteResult] in
            guard let data = map.routingData(level:level,blocks:blocks,date:Date()) else { return [] }
            return CampusRouter.variants(data,from:start,to:end,accessible:accessible)
        }
        let result = await withTaskCancellationHandler(operation:{ await work.value },onCancel:{ work.cancel() })
        guard id == revision, !Task.isCancelled else { return }
        loading = false; paths = result
        if let first = paths.first {
            status = ""; floor = start.floor; fit(first)
            if resumeGuidance { begin() }
        }
        else { status = "Нет пути с выбранными ограничениями" }
    }
    private func begin() {
        guiding = true; resumeGuidance = false
        if let p = route?.points.first { show(p) }
        gps.start()
        announce()
    }
    private func remaining(_ r:RouteResult,until index:Int) -> Double {
        guard progress<index else { return 0 }
        var meters = 0.0
        for i in progress..<index {
            let a = r.points[i], b = r.points[i+1]
            if a.floor == b.floor { meters += hypot(a.x-b.x,a.y-b.y) }
            else { meters += abs((map.elevation[a.floor] ?? 0)-(map.elevation[b.floor] ?? 0)) }
        }
        return meters
    }
    private func show(_ p:RoutePoint) { floor = p.floor; camera.center = p.point; camera.scale = 14 }
    private func announce() {
        guard let r = route, r.moves.indices.contains(step), voice>0 else { return }
        let m = r.moves[step]
        if voice == 1 && m.icon.hasPrefix("turn") { return }
        let line = AVSpeechUtterance(string:m.text)
        line.voice = AVSpeechSynthesisVoice(language:"ru-RU")
        speech.stopSpeaking(at:.immediate); speech.speak(line)
    }
    private func advance() {
        guard let r = route, step+1<r.moves.count else { clear(); return }
        let i = r.moves[step].index
        progress = min(i+1,r.points.count-1); show(r.points[progress]); step += 1; announce()
    }
    private func follow() {
        guard let p = gps.point else { return }
        guard map.pick(p,floor:floor,precise:true) != nil else { status = "Вы за пределами карты"; return }
        camera.center = p; camera.scale = max(camera.scale,12)
        guard guiding, let r = route, (gps.accuracy ?? 100)<15 else { return }
        let limit = r.moves[step].index
        guard progress<=limit else { return }
        func distance(_ i:Int) -> Double { hypot(p.x-r.points[i].x,p.y-r.points[i].y) }
        if let next = (progress...limit).filter({ r.points[$0].floor == floor }).min(by:{distance($0)<distance($1)}), distance(next)<8 {
            deviationSince = nil; progress = next
            if next == limit && step+1<r.moves.count { advance() }
        } else if (gps.accuracy ?? 100)<8 {
            let nearest = r.points.dropFirst(progress).filter { $0.floor == floor }.map { hypot(p.x-$0.x,p.y-$0.y) }.min() ?? 0
            guard nearest>15 else { deviationSince = nil; return }
            if deviationSince == nil { deviationSince = Date() }
            if let since = deviationSince, Date().timeIntervalSince(since)>8 {
                start = RouteRoom(id:"gps",floor:floor,title:"Моё местоположение",x:p.x,y:p.y)
                recalculate(); resumeGuidance = true; status = "Перестраиваем маршрут"
            }
        }
    }
}
