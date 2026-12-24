import SwiftUI
import CryptoKit

struct CampusPack {
    let places:[CampusPlace]
    let walls:[Int:Path]
    let labels:[Int:[(CGPoint,String)]]
    let routes:RouteData
    private struct Room:Decodable {
        let id,floor:Int
        let nums,names:[String]
        let pole:[Double]
        let anchor:[Int]?
        let void,reach:Bool?
    }
    private struct Restriction:Decodable { let level,floor:Int; let room:Int?; let pts:[[Double]]? }
    private struct Building:Decodable {
        let grid:RouteGrid
        let rooms:[Room]
        let access_rooms,access:[Restriction]?
        let conn:[RouteConnection]
    }
    private struct ArrayHeader:Decodable { let k:String; let off,len:Int }
    private static func geometry(_ file:Data) throws -> Path {
        let bad = URLError(.cannotParseResponse)
        guard file.count >= 4 else { throw bad }
        let count = file.withUnsafeBytes { Int($0.loadUnaligned(as:UInt32.self).littleEndian) }
        guard count+4 <= file.count else { throw bad }
        let header = try JSONDecoder().decode([ArrayHeader].self,from:file.subdata(in:4..<4+count))
        let base = (count+7)/4*4
        func array(_ name:String) throws -> [UInt32] {
            guard let h = header.first(where:{ $0.k == name }), h.off >= 0, h.len > 0, h.len % 4 == 0,
                  h.off <= file.count-base, h.len <= file.count-base-h.off else { throw bad }
            return file.withUnsafeBytes { buf in
                stride(from:base+h.off,to:base+h.off+h.len,by:4).map { buf.loadUnaligned(fromByteOffset:$0,as:UInt32.self).littleEndian }
            }
        }
        let xy = try array("wall_xy").map { Double(Float(bitPattern:$0)) }, idx = try array("wall_idx")
        guard idx.count%3 == 0, xy.allSatisfy({ abs($0) < 10000 }) else { throw bad }
        var path = Path()
        for (i,index) in idx.enumerated() {
            let at = Int(index)*2
            guard at+1 < xy.count else { throw bad }
            let point = CGPoint(x:(xy[at]+350)/700,y:(360-xy[at+1])/720)
            if i%3 == 0 { path.move(to:point) } else { path.addLine(to:point) }
            if i%3 == 2 { path.closeSubpath() }
        }
        return path
    }
    init(zip:Data) throws {
        let files = try PackCodec.mapFiles(zip), invalid = URLError(.cannotParseResponse)
        guard let meta = try JSONSerialization.jsonObject(with:files["meta.json"]!) as? Fields,
              let floorInfo = meta["floors"] as? [Fields] else { throw invalid }
        let model = try JSONDecoder().decode(Building.self,from:files["places.json"]!)
        let grid = model.grid
        guard (1...4000).contains(grid.cols), (1...4000).contains(grid.rows), (0.05...5).contains(grid.res),
              abs(grid.x0)<10000, abs(grid.y1)<10000, grid.rows*grid.cols <= 8000000 else { throw invalid }
        var names:[Int:[(CGPoint,String)]] = [:], paths:[Int:Path] = [:], directory:[CampusPlace] = []
        var grids:[String:Data] = [:]
        for floor in 1...3 {
            guard let info = floorInfo.first(where:{ $0["n"] as? Int == floor }),
                  let file = files["nav\(floor).u16"], file.count == grid.rows*grid.cols*2 else { throw invalid }
            paths[floor] = try Self.geometry(files["floor\(floor).bin"]!)
            for (i,row) in (info["labels"] as? [[Any]] ?? []).enumerated() {
                guard row.count >= 4, let x = row[0] as? Double, let y = row[1] as? Double, let room = row[2] as? String else { continue }
                let title = row[3] as? String ?? ""
                names[floor,default:[]].append((CGPoint(x:(x+350)/700,y:(360-y)/720),room.isEmpty ? title:room))
                directory.append(CampusPlace(id:"\(floor)-\(i)",floor:floor,x:x,y:y,number:room,title:title))
            }
            var allowed = [UInt8](repeating:1,count:65536)
            allowed[0] = 0
            for item in model.access_rooms ?? [] where item.floor == floor && item.level > 1 {
                if let room = item.room, allowed.indices.contains(room) { allowed[room] = 0 }
            }
            var cells = Data(count:grid.cols*grid.rows)
            cells.withUnsafeMutableBytes { output in
                file.withUnsafeBytes { raw in
                    let input = raw.bindMemory(to:UInt16.self), out = output.bindMemory(to:UInt8.self)
                    for i in out.indices { out[i] = allowed[Int(input[i].littleEndian)] }
                }
            }
            for line in model.access ?? [] where line.floor == floor && line.level > 1 {
                let pts = line.pts ?? []
                for (p,q) in Swift.zip(pts,pts.dropFirst()) {
                    guard p.count >= 2, q.count >= 2, (p+q).allSatisfy({ abs($0)<10000 }) else { throw invalid }
                    let n = max(1,Int(ceil(hypot(q[0]-p[0],q[1]-p[1])/grid.res*2)))
                    for i in 0...n {
                        let t = Double(i)/Double(n)
                        let x = Int((p[0]+t*(q[0]-p[0])-grid.x0)/grid.res), y = Int((grid.y1-p[1]-t*(q[1]-p[1]))/grid.res)
                        for yy in y-1...y+1 where yy >= 0 && yy < grid.rows {
                            for xx in x-1...x+1 where xx >= 0 && xx < grid.cols { cells[yy*grid.cols+xx] = 0 }
                        }
                    }
                }
            }
            grids[String(floor)] = cells
        }
        let rooms = model.rooms.compactMap { room -> RouteRoom? in
            guard room.void != true, room.reach != false, room.pole.count >= 2, !room.nums.isEmpty,
                  !(model.access_rooms ?? []).contains(where:{ $0.room == room.id && $0.floor == room.floor && $0.level > 1 }) else { return nil }
            let title = [room.nums.joined(separator:" / "), room.names.joined(separator:" / ")].filter { !$0.isEmpty }.joined(separator:" · ")
            var x = room.pole[0], y = room.pole[1]
            if let a = room.anchor, a.count >= 2, a[0] >= 0, a[0]<grid.rows, a[1] >= 0, a[1]<grid.cols {
                x = grid.x0+(Double(a[1])+0.5)*grid.res; y = grid.y1-(Double(a[0])+0.5)*grid.res
            }
            return RouteRoom(id:String(room.id),floor:room.floor,title:title,x:x,y:y)
        }
        guard !rooms.isEmpty, !directory.isEmpty else { throw invalid }
        places = directory; labels = names; walls = paths
        routes = RouteData(grid:grid,floors:grids,rooms:rooms,connections:model.conn)
    }
}

@MainActor final class CampusAccess: ObservableObject {
    static let shared = CampusAccess()
    @Published private(set) var map:CampusPack?
    @Published private(set) var busy = false
    @Published var message = ""
    static let endpoint = Cloud.https(Cloud.config["NAVI_ACCESS_URL"])
    private let file = URL.applicationSupportDirectory.appendingPathComponent("Campus.bin")
    private var generation = UUID()
    private struct Record:Codable { let key:Data; let url:URL; let etag,modified:String?; var checked:Date }
    func forget() {
        generation = UUID(); map = nil; message = ""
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
        guard !busy, let endpoint = Self.endpoint, Agreement.accepted else { return }
        guard AccountSecrets.read("cookies") != nil else { forget(); return }
        busy = true; defer { busy = false }
        let id = generation, path = file
        message = ""
        do {
            if let saved = AccountSecrets.read("campusRecord"), var record = try? JSONDecoder().decode(Record.self,from:saved),
               Cloud.https(record.url.absoluteString) != nil {
                if map == nil {
                    let key = record.key
                    let cached = await Task.detached { try? CampusPack(zip:PackCodec.decrypt(Data(contentsOf:path),key:key)) }.value
                    guard id == generation else { return }
                    map = cached
                }
                if map != nil, !download {
                    guard record.checked.timeIntervalSinceNow < -86400 else { return }
                    var head = URLRequest(url:record.url,timeoutInterval:5); head.httpMethod = "HEAD"
                    let response = try await request(head).1
                    guard id == generation else { return }
                    record.checked = Date()
                    try AccountSecrets.write(JSONEncoder().encode(record),name:"campusRecord")
                    let changed = record.etag.map { $0 != response.value(forHTTPHeaderField:"ETag") } ?? (record.modified != response.value(forHTTPHeaderField:"Last-Modified"))
                    if changed { message = "Доступно обновление карты" }
                    return
                }
            }
            guard download else { return }
            let cookies = try await LksNetwork.shortSession()
            guard id == generation else { return }
            var ask = URLRequest(url:endpoint,timeoutInterval:20); ask.httpMethod = "POST"
            ask.setValue("application/json",forHTTPHeaderField:"Content-Type")
            ask.httpBody = try JSONSerialization.data(withJSONObject:["lks":cookies])
            let (response,_) = try await request(ask)
            guard let fields = try JSONSerialization.jsonObject(with:response) as? Fields, let url = Cloud.https(fields["url"] as? String),
                  let encoded = fields["key"] as? String, let key = Data(base64Encoded:encoded), key.count == 32 else { throw URLError(.cannotParseResponse) }
            let (blob,headers) = try await request(URLRequest(url:url,timeoutInterval:90))
            let result = try await Task.detached { try CampusPack(zip:PackCodec.decrypt(blob,key:key)) }.value
            guard id == generation else { return }
            let entry = Record(key:key,url:url,etag:headers.value(forHTTPHeaderField:"ETag"),modified:headers.value(forHTTPHeaderField:"Last-Modified"),checked:Date())
            try FileManager.default.createDirectory(at:path.deletingLastPathComponent(),withIntermediateDirectories:true)
            try blob.write(to:path,options:[.atomic,.completeFileProtection])
            var values = URLResourceValues(), target = path; values.isExcludedFromBackup = true; try target.setResourceValues(values)
            try AccountSecrets.write(JSONEncoder().encode(entry),name:"campusRecord")
            map = result
        } catch {
            guard id == generation else { return }
            if (error as? ServiceError)?.status == 403 || (error as? URLError)?.code == .userAuthenticationRequired {
                forget(); message = "Войдите в личный кабинет повторно"
            } else { message = map == nil ? error.localizedDescription : "Обновление недоступно. Открыта сохранённая карта." }
        }
    }
}

struct CampusGate: View {
    @ObservedObject private var access = CampusAccess.shared
    @ObservedObject private var account = AccountStore.shared
    @State private var consent = false
    var body: some View {
        Group {
            if let map = access.map {
                CampusDirectoryView(map:map).toolbar { Button { consent = true } label: { Label("Обновить карту",systemImage:"arrow.clockwise") }.disabled(access.busy) }
                    .safeAreaInset(edge:.bottom) { if !access.message.isEmpty { Text(access.message).font(.footnote).padding().background(.regularMaterial) } }
            } else {
                ScrollView {
                    VStack(alignment:.leading,spacing:20) {
                        Image(systemName:"map.fill").font(.system(size:44)).foregroundStyle(Color.accentColor).padding(24).background(Color.accentColor.opacity(0.14),in:RoundedRectangle(cornerRadius:28))
                        Text("Навигатор по зданию").font(.title.bold())
                        if CampusAccess.endpoint == nil { Text("Загрузка карты пока не настроена в этой сборке.") }
                        else if access.busy { ProgressView("Загрузка карты…") }
                        else if AccountSecrets.read("cookies") == nil || access.message.contains("Войдите") {
                            Text("Для доступа к карте войдите в личный кабинет университета.")
                            NavigationLink("Личный кабинет") { ExpressiveStudyView() }
                        } else { Button("Загрузить карту") { consent = true }.buttonStyle(.borderedProminent).controlSize(.large) }
                        if !access.message.isEmpty { Text(access.message).font(.footnote) }
                        Link("До кампуса · Яндекс Карты",destination:yandexCampusURL())
                    }.frame(maxWidth:640,alignment:.leading).padding(24)
                }.navigationTitle("Навигация")
            }
        }.task(id:account.message) { await access.load(download:false) }
        .alert("Проверить вход в ЛК?",isPresented:$consent) {
            Button("Загрузить") { Task { await access.load(download:true) } }
            Button("Отмена",role:.cancel) {}
        } message: { Text("Для выдачи карты сервис Lecturial (\(CampusAccess.endpoint?.host ?? "")) получит краткосрочные cookie сессии ЛК. Карта хранится в зашифрованном виде до выхода из ЛК.") }
    }
}
