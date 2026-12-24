import SwiftUI
import AVFoundation
struct RouteRoom: Decodable,Identifiable { let id: String; let floor: Int; let title: String; let x: Double; let y: Double }
struct RouteGrid: Decodable { let cols: Int; let rows: Int; let res: Double; let x0: Double; let y1: Double }
struct RouteConnection: Decodable { let id: Int; let kind: String; let name: String; let floors: [Int]; let pos: [String:[Double]] }
struct RouteData: Decodable { let grid: RouteGrid; let floors: [String:Data]; let rooms: [RouteRoom]; let connections: [RouteConnection] }
struct RoutePoint { let floor: Int; let x: Double; let y: Double }
struct RouteResult { var points: [RoutePoint]; var instructions: [String]; var meters: Double }
enum CampusRouter {
    // All floors form a single graph. Each visited cell stores the direction back to the previous cell.
    static func route(_ data:RouteData,from:RouteRoom,to:RouteRoom,accessible:Bool) -> RouteResult? {
        let g = data.grid, count = g.cols*g.rows
        guard count > 0, count <= 8000000 else { return nil }
        var cells = [UInt8]()
        cells.reserveCapacity(count*3)
        for floor in 1...3 {
            guard let grid = data.floors[String(floor)], grid.count == count else { return nil }
            cells.append(contentsOf:grid)
        }
        func cell(_ floor:Int,_ x:Double,_ y:Double) -> Int? {
            guard (1...3).contains(floor), abs(x)<10000, abs(y)<10000 else { return nil }
            let col = Int((x-g.x0)/g.res), row = Int((g.y1-y)/g.res)
            for radius in 0...4 {
                for r in row-radius...row+radius where r >= 0 && r < g.rows {
                    for c in col-radius...col+radius where c >= 0 && c < g.cols {
                        let i = (floor-1)*count+r*g.cols+c
                        if cells[i] == 1 { return i }
                    }
                }
            }
            return nil
        }
        guard let start = cell(from.floor,from.x,from.y), let end = cell(to.floor,to.x,to.y) else { return nil }
        var jumps:[Int:[(Int,String)]] = [:], previous:[Int:(Int,String)] = [:]
        for connection in data.connections where !accessible || connection.kind == "lift" {
            let stops = connection.floors.compactMap { floor -> Int? in
                guard let pos = connection.pos[String(floor)], pos.count >= 2 else { return nil }
                return cell(floor,pos[0],pos[1])
            }
            for a in stops { for b in stops where a != b { jumps[a,default:[]].append((b,connection.name)) } }
        }
        let delta = [-1,1,-g.cols,g.cols]
        var queue:[Int32] = [Int32(start)], head = 0
        cells[start] = 7
        while head < queue.count {
            if head%16384 == 0 && Task.isCancelled { return nil }
            let at = Int(queue[head]); head += 1
            if at == end { break }
            let local = at%count, column = local%g.cols
            for i in 0..<4 {
                if (i == 0 && column == 0) || (i == 1 && column == g.cols-1) || (i == 2 && local < g.cols) || (i == 3 && local >= count-g.cols) { continue }
                let next = at+delta[i]
                if cells[next] == 1 { cells[next] = UInt8(i+2); queue.append(Int32(next)) }
            }
            if let edges = jumps[at] {
                for (next,name) in edges where cells[next] == 1 {
                    cells[next] = 6; previous[next] = (at,name); queue.append(Int32(next))
                }
            }
        }
        guard cells[end] > 1 else { return nil }
        var points:[RoutePoint] = [], steps:[String] = [], at = end, distance = 0.0, last:UInt8 = 0
        while true {
            let local = at%count, floor = at/count+1, direction = cells[at]
            if direction != last || direction == 6 {
                points.append(RoutePoint(floor:floor,x:g.x0+(Double(local%g.cols)+0.5)*g.res,y:g.y1-(Double(local/g.cols)+0.5)*g.res))
            }
            if at == start { break }
            if let (before,name) = previous[at] {
                steps.append(name+" · перейдите на этаж \(floor)")
                distance += Double(abs(at/count-before/count))*5; at = before
            } else {
                at -= delta[Int(direction)-2]; distance += g.res
            }
            last = direction
        }
        return RouteResult(points:points.reversed(),instructions:steps.reversed()+["Следуйте к "+to.title],meters:distance)
    }
}
struct CampusRouteView: View {
    let map:CampusPack
    @State private var worker:Task<RouteResult?,Never>?
    @State private var from=""
    @State private var to=""
    @State private var floor=1
    @State private var accessible=false
    @State private var result:RouteResult?
    @State private var message=""
    @State private var busy=false
    @State private var zoom=1.0
    func reset() { worker?.cancel(); busy=false;result=nil;message="";speaker.stopSpeaking(at:.immediate) }
    private let speaker=AVSpeechSynthesizer()
    var body: some View { List {
        Text("Экспериментальная схема: проходы с расширенным доступом исключены. Временное открытие СКУД не предполагается. Следуйте указателям здания; это не маршрут эвакуации.").font(.caption).foregroundStyle(.secondary)
        let data = map.routes
        Group {
            RouteRoomInput(title:"Откуда",rooms:data.rooms,selection:$from)
            RouteRoomInput(title:"Куда",rooms:data.rooms,selection:$to)
            Toggle("Между этажами только лифтом",isOn:$accessible)
            Button("Построить маршрут") { guard let a=data.rooms.first(where:{$0.id==from}),let b=data.rooms.first(where:{$0.id==to}) else { return };busy=true;let lift=accessible
                let job = Task.detached { CampusRouter.route(data,from:a,to:b,accessible:lift) }
                worker = job
                Task { let route = await job.value; if job.isCancelled { return }; result=route;floor=a.floor;message=route == nil ? "Путь не найден. Попробуйте другое начальное помещение." : "";busy=false } }.disabled(busy)
            if busy { ProgressView() };Text(message)
            Picker("Этаж",selection:$floor) { ForEach(1...3,id:\.self) { Text("\($0)").tag($0) } }.pickerStyle(.segmented)
            ScrollView([.horizontal,.vertical]) { ZStack { CampusGeometryLayer(floor:floor,cache:map);Canvas { context,size in
                guard let result else { return };var path=Path(),started=false
                for p in result.points { guard p.floor==floor else { started=false;continue };let point=CGPoint(x:(p.x-200+350)/700*size.width,y:(360-(p.y-110))/720*size.height);if !started { path.move(to:point);started=true } else { path.addLine(to:point) } };context.stroke(path,with:.color(.blue),style:StrokeStyle(lineWidth:3,lineCap:.round,lineJoin:.round))
            } }.frame(width:650*zoom,height:670*zoom) }.frame(height:400)
            Slider(value:$zoom,in:0.6...3)
            if let result { Text("Около \(Int(result.meters)) м");ForEach(Array(result.instructions.enumerated()),id:\.offset) { _,text in Text(text) };Button("Озвучить маршрут") { for text in result.instructions { let utterance=AVSpeechUtterance(string:text);utterance.voice=AVSpeechSynthesisVoice(language:"ru-RU");speaker.speak(utterance) } } }
        }
    }.navigationTitle("Маршрут по зданию").onChange(of:from) { reset() }.onChange(of:to) { reset() }.onChange(of:accessible) { reset() }.onDisappear { worker?.cancel(); speaker.stopSpeaking(at:.immediate) } }
}

struct RouteRoomInput: View {
    let title: String
    let rooms: [RouteRoom]
    @Binding var selection: String
    @State private var query=""
    @State private var editing=false
    var matches:[RouteRoom] { rooms.filter { targetMatches($0.title,query) }.sorted { $0.title<$1.title } }
    var body: some View { VStack(alignment:.leading,spacing:10) {
        Text(title).font(.headline)
        TextField("Введите кабинет: Бета 4.1 или номер",text:$query).autocorrectionDisabled().textInputAutocapitalization(.never)
            .onChange(of:query) { _,_ in editing=true }
        if editing && !query.trimmingCharacters(in:.whitespaces).isEmpty {
            if matches.isEmpty { Text("Кабинет не найден").font(.caption).foregroundStyle(.secondary) }
            ForEach(matches.prefix(8)) { room in Button { selection=room.id;editing=false } label: { HStack { Text(room.title).lineLimit(2);Spacer();Text("\(room.floor) эт.").font(.caption) } }.buttonStyle(.borderless) }
            if matches.count>8 { Text("Найдено: \(matches.count). Уточните ввод или выберите из списка.").font(.caption).foregroundStyle(.secondary) }
        }
        Picker("Выбрать из списка",selection:$selection) { Text("Не выбрано").tag("");ForEach(rooms) { Text("\($0.floor) эт. · " + $0.title).tag($0.id) } }
        if let room=rooms.first(where:{$0.id==selection}) { Label(room.title,systemImage:"checkmark.circle.fill").font(.caption).foregroundStyle(.secondary) }
    } }
}
