import SwiftUI
import AVFoundation
struct RouteRoom: Decodable,Identifiable { let id: String; let floor: Int; let title: String; let x: Double; let y: Double }
struct RouteGrid: Decodable { let cols: Int; let rows: Int; let res: Double; let x0: Double; let y1: Double }
struct RouteConnection: Decodable { let id: Int; let kind: String; let name: String; let floors: [Int]; let pos: [String:[Double]] }
struct RouteData: Decodable { let grid: RouteGrid; let floors: [String:String]; let rooms: [RouteRoom]; let connections: [RouteConnection] }
struct RoutePoint { let floor: Int; let x: Double; let y: Double }
struct RouteResult { var points: [RoutePoint]; var instructions: [String]; var meters: Double }
enum CampusRouter {
    static func load() throws -> RouteData { try JSONDecoder().decode(RouteData.self,from:Data(contentsOf:Bundle.main.url(forResource:"CampusRouting",withExtension:"json")!)) }
    static func path(_ data: RouteData,floor: Int,from: CGPoint,to: CGPoint) -> [RoutePoint]? {
        let g = data.grid; guard let grid = data.floors[String(floor)].flatMap({ Data(base64Encoded:$0) }) else { return nil }
        func nearest(_ p: CGPoint) -> Int? {
            let x = Int((p.x-g.x0)/g.res),y = Int((g.y1-p.y)/g.res)
            for radius in 0...12 { for dy in -radius...radius { for dx in -radius...radius where abs(dx)==radius || abs(dy)==radius { let xx=x+dx,yy=y+dy; if xx>=0 && yy>=0 && xx<g.cols && yy<g.rows && grid[yy*g.cols+xx] != 0 { return yy*g.cols+xx } } } };return nil
        }
        guard let start=nearest(from),let end=nearest(to) else { return nil }
        var previous=[Int32](repeating:-1,count:grid.count),queue=[start],head=0;previous[start]=Int32(start)
        while head<queue.count {
            let at=queue[head];head+=1;if at==end { break }
            let x=at%g.cols,y=at/g.cols
            for (dx,dy) in [(1,0),(-1,0),(0,1),(0,-1)] { let xx=x+dx,yy=y+dy; guard xx>=0,yy>=0,xx<g.cols,yy<g.rows else { continue };let next=yy*g.cols+xx;if grid[next] != 0 && previous[next] == -1 { previous[next]=Int32(at);queue.append(next) } }
        }
        guard previous[end] != -1 else { return nil };var result:[RoutePoint]=[],at=end
        while true { result.append(RoutePoint(floor:floor,x:g.x0+Double(at%g.cols)*g.res,y:g.y1-Double(at/g.cols)*g.res));if at==start { break };at=Int(previous[at]) }
        return result.reversed()
    }
    static func route(_ data: RouteData,from: RouteRoom,to: RouteRoom,accessible: Bool) -> RouteResult? {
        let a=CGPoint(x:from.x,y:from.y),b=CGPoint(x:to.x,y:to.y)
        func length(_ points:[RoutePoint]) -> Double { zip(points,points.dropFirst()).reduce(0) { $0 + hypot($1.0.x-$1.1.x,$1.0.y-$1.1.y) } }
        if from.floor==to.floor,let points=path(data,floor:from.floor,from:a,to:b) { return RouteResult(points:points,instructions:["Пройдите по отмеченному пути к " + to.title],meters:length(points)) }
        var best:RouteResult?
        // Explore connector sequences, including changing staircases on an intermediate floor.
        func search(floor:Int,at:CGPoint,visited:Set<Int>,points:[RoutePoint],instructions:[String],meters:Double) {
            if meters >= (best?.meters ?? .infinity) { return }
            if floor==to.floor,let end=path(data,floor:floor,from:at,to:b) {
                let total=meters+length(end)
                if total < (best?.meters ?? .infinity) { best=RouteResult(points:points+end,instructions:instructions+["Следуйте к " + to.title],meters:total) };return
            }
            guard visited.count<3 else { return }
            for connector in data.connections where connector.floors.contains(floor) && (!accessible || connector.kind=="lift") {
                guard let start=connector.pos[String(floor)],start.count>=2,let segment=path(data,floor:floor,from:at,to:CGPoint(x:start[0],y:start[1])) else { continue }
                for next in connector.floors where next != floor && !visited.contains(next) {
                    guard let end=connector.pos[String(next)],end.count>=2 else { continue }
                    search(floor:next,at:CGPoint(x:end[0],y:end[1]),visited:visited.union([next]),points:points+segment,instructions:instructions+["Дойдите до: " + connector.name,"Перейдите на этаж \(next)"],meters:meters+length(segment)+Double(abs(floor-next))*5)
                }
            }
        }
        search(floor:from.floor,at:a,visited:[from.floor],points:[],instructions:[],meters:0)
        return best
    }
}
struct CampusRouteView: View {
    @State private var data: RouteData?
    @State private var from=""
    @State private var to=""
    @State private var floor=1
    @State private var accessible=false
    @State private var result:RouteResult?
    @State private var message=""
    @State private var busy=false
    @State private var zoom=1.0
    private let speaker=AVSpeechSynthesizer()
    var body: some View { List {
        Text("Экспериментальная схема: проходы с расширенным доступом исключены. Временное открытие СКУД не предполагается. Следуйте указателям здания; это не маршрут эвакуации.").font(.caption).foregroundStyle(.secondary)
        if let data {
            RouteRoomInput(title:"Откуда",rooms:data.rooms,selection:$from)
            RouteRoomInput(title:"Куда",rooms:data.rooms,selection:$to)
            Toggle("Между этажами только лифтом",isOn:$accessible)
            Button("Построить маршрут") { guard let a=data.rooms.first(where:{$0.id==from}),let b=data.rooms.first(where:{$0.id==to}) else { return };busy=true;Task { let route=await Task.detached { CampusRouter.route(data,from:a,to:b,accessible:accessible) }.value;result=route;floor=a.floor;message=route == nil ? "Путь не найден. Попробуйте другое начальное помещение." : "";busy=false } }.disabled(busy)
            if busy { ProgressView() };Text(message)
            Picker("Этаж",selection:$floor) { ForEach(1...3,id:\.self) { Text("\($0)").tag($0) } }.pickerStyle(.segmented)
            ScrollView([.horizontal,.vertical]) { ZStack { CampusGeometryLayer(floor:floor);Canvas { context,size in
                guard let result else { return };var path=Path(),started=false
                for p in result.points { guard p.floor==floor else { started=false;continue };let point=CGPoint(x:(p.x-200+350)/700*size.width,y:(360-(p.y-110))/720*size.height);if !started { path.move(to:point);started=true } else { path.addLine(to:point) } };context.stroke(path,with:.color(.blue),style:StrokeStyle(lineWidth:3,lineCap:.round,lineJoin:.round))
            } }.frame(width:650*zoom,height:670*zoom) }.frame(height:400)
            Slider(value:$zoom,in:0.6...3)
            if let result { Text("Около \(Int(result.meters)) м");ForEach(Array(result.instructions.enumerated()),id:\.offset) { _,text in Text(text) };Button("Озвучить маршрут") { for text in result.instructions { let utterance=AVSpeechUtterance(string:text);utterance.voice=AVSpeechSynthesisVoice(language:"ru-RU");speaker.speak(utterance) } } }
        }
    }.navigationTitle("Маршрут по зданию").task { do { data=try CampusRouter.load() } catch { message=error.localizedDescription } }.onDisappear { speaker.stopSpeaking(at:.immediate) } }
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
