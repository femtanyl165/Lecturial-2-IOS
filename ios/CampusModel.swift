import SwiftUI

struct FloorMesh {
    struct Layer {
        let name:String, xy:Data, indices:Data?, colors:Data?
    }
    let layers:[Layer]
    private struct Header:Decodable { let k:String; let off,len:Int }
    init(_ file:Data) throws {
        let bad = URLError(.cannotParseResponse)
        guard file.count >= 4 else { throw bad }
        let count = file.withUnsafeBytes { Int($0.loadUnaligned(as:UInt32.self).littleEndian) }
        guard count+4 <= file.count else { throw bad }
        let header = try JSONDecoder().decode([Header].self,from:file.subdata(in:4..<4+count))
        let base = (count+7)/4*4
        func array(_ name:String) throws -> Data? {
            guard let h = header.first(where:{ $0.k == name }), h.len != 0 else { return nil }
            guard h.off >= 0, h.len > 0, h.off <= file.count-base, h.len <= file.count-base-h.off else { throw bad }
            return file.subdata(in:base+h.off..<base+h.off+h.len)
        }
        var result:[Layer] = []
        for name in ["room","path","stair","door","furn","wall","fence","edit","roof"] {
            guard let xy = try array(name+"_xy") ?? (name == "furn" ? array("furn_lines") : nil) else { continue }
            let triangles = name == "room" || name == "wall"
            guard xy.count % (triangles ? 8:16) == 0,
                  xy.withUnsafeBytes({ $0.bindMemory(to:Float.self).allSatisfy { abs($0) < 10000 } }) else { throw bad }
            let indices = triangles ? try array(name+"_idx") : nil
            if triangles {
                guard let indices, indices.count%12 == 0,
                      indices.withUnsafeBytes({ $0.bindMemory(to:UInt32.self).allSatisfy { Int($0) < xy.count/8 } }) else { throw bad }
            }
            let colors = name == "room" ? try array("room_rgb") : nil
            if name == "room" && colors?.count != xy.count/8*3 { throw bad }
            result.append(Layer(name:name,xy:xy,indices:indices,colors:colors))
        }
        guard result.contains(where:{ $0.name == "wall" }) else { throw bad }
        layers = result
    }
}

struct AccessRule:Decodable {
    struct Window:Decodable {
        let days:[Int], start:String, end:String
        func contains(_ day:Int,_ minute:Int) -> Bool {
            func minutes(_ value:String) -> Int? {
                let v = value.split(separator:":").compactMap { Int($0) }
                guard v.count == 2, (0...24).contains(v[0]), (0...59).contains(v[1]) else { return nil }
                return v[0]*60+v[1]
            }
            guard let a = minutes(start), let b = minutes(end) else { return false }
            return days.contains(day) && minute >= a && minute < b
        }
    }
    let level,floor:Int
    let room:Int?, pts:[[Double]]?, schedule:[Window]?
    func required(_ date:Date) -> Int {
        guard let schedule, !schedule.isEmpty else { return level }
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = TimeZone(identifier:"Europe/Moscow")!
        let c = calendar.dateComponents([.weekday,.hour,.minute],from:date)
        let day = (c.weekday!+5)%7+1, minute = c.hour!*60+c.minute!
        return schedule.contains { $0.contains(day,minute) } ? 0 : level
    }
}
struct CampusDoor:Decodable { let floor:Int, x,y,size:Double, ext:Bool }
struct CampusBlock:Identifiable {
    let id = UUID()
    let place:RouteRoom, radius:Double, connection:Int?
}
struct CampusPlace:Identifiable {
    let id:String, floor:Int, x,y:Double, number,title:String, priority:Int
}
struct CampusPack {
    let id = UUID()
    let places:[CampusPlace], meshes:[Int:FloorMesh], routes:RouteData
    let origin:CGPoint, geo:[[Double]], rules:[AccessRule], doors:[CampusDoor]
    let roomCells:[Int:Data], elevation:[Int:Double]
    private struct Room:Decodable {
        let id,floor:Int
        let nums,names:[String]
        let pole:[Double], labels:[[Double]]?, area:Double?, zone:String?
        let anchor:[Int]?
        let void,reach:Bool?
    }
    private struct Building:Decodable {
        let grid:RouteGrid, rooms:[Room], access_rooms,access:[AccessRule]?
        let conn:[RouteConnection], doors:[CampusDoor]?, center:[Double]?
    }
    init(zip:Data) throws {
        let files = try PackCodec.mapFiles(zip), invalid = URLError(.cannotParseResponse)
        guard let meta = try JSONSerialization.jsonObject(with:files["meta.json"]!) as? Fields,
              let floorInfo = meta["floors"] as? [Fields] else { throw invalid }
        let model = try JSONDecoder().decode(Building.self,from:files["places.json"]!)
        let grid = model.grid, center = model.center ?? [200,110]
        guard center.count == 2, center.allSatisfy({ abs($0)<10000 }),
              (1...4000).contains(grid.cols), (1...4000).contains(grid.rows), (0.05...5).contains(grid.res),
              abs(grid.x0)<10000, abs(grid.y1)<10000, grid.rows*grid.cols <= 8000000 else { throw invalid }
        origin = CGPoint(x:center[0],y:center[1])
        geo = (meta["geo"] as? Fields)?["plan_to_lonlat"] as? [[Double]] ?? []
        doors = model.doors ?? []
        rules = (model.access ?? []) + (model.access_rooms ?? [])
        var paths:[Int:FloorMesh] = [:], directory:[CampusPlace] = [], ids:[Int:Data] = [:], heights:[Int:Double] = [:]
        for floor in 1...3 {
            guard let info = floorInfo.first(where:{ $0["n"] as? Int == floor }),
                  let file = files["nav\(floor).u16"], file.count == grid.rows*grid.cols*2 else { throw invalid }
            ids[floor] = file
            heights[floor] = info["elev"] as? Double ?? Double(floor-1)*5
            paths[floor] = try FloorMesh(files["floor\(floor).bin"]!)
            for (i,row) in (info["labels"] as? [[Any]] ?? []).enumerated() {
                guard row.count >= 4, let x = row[0] as? Double, let y = row[1] as? Double, let room = row[2] as? String else { continue }
                let priority = row.count > 4 ? row[4] as? Int ?? 0 : 0
                directory.append(CampusPlace(id:"\(floor)-\(i)",floor:floor,x:x+center[0],y:y+center[1],number:room,title:row[3] as? String ?? "",priority:priority))
            }
        }
        var rooms:[RouteRoom] = []
        for room in model.rooms where room.void != true && room.reach != false && room.pole.count >= 2 {
            for (i,num) in room.nums.enumerated() {
                let name = room.names.indices.contains(i) ? room.names[i] : room.names.first ?? ""
                let title = [num,name].filter { !$0.isEmpty }.joined(separator:" · ")
                var x = room.pole[0], y = room.pole[1]
                if room.nums.count > 1, let labels = room.labels, labels.indices.contains(i), labels[i].count >= 2 {
                    x = labels[i][0]; y = labels[i][1]
                } else if let a = room.anchor, a.count >= 2, a[0] >= 0, a[0]<grid.rows, a[1] >= 0, a[1]<grid.cols {
                    x = grid.x0+(Double(a[1])+0.5)*grid.res; y = grid.y1-(Double(a[0])+0.5)*grid.res
                }
                var item = RouteRoom(id:"\(room.id):\(i)",floor:room.floor,title:title,x:x,y:y)
                item.room = room.id; item.zone = room.zone; item.area = room.area
                rooms.append(item)
            }
        }
        guard !rooms.isEmpty, !directory.isEmpty else { throw invalid }
        for c in model.conn {
            for floor in c.floors {
                guard let p = c.pos[String(floor)], p.count >= 2, (1...3).contains(floor) else { throw invalid }
                var item = RouteRoom(id:"c\(c.id):\(floor)",floor:floor,title:c.name,x:p[0],y:p[1])
                item.kind = c.kind; item.connection = c.id; rooms.append(item)
            }
        }
        var entrances:[CampusDoor] = []
        for d in doors where d.ext {
            if entrances.contains(where:{ $0.floor == d.floor && hypot($0.x-d.x,$0.y-d.y)<8 }) { continue }
            entrances.append(d)
            var item = RouteRoom(id:"e\(entrances.count)",floor:d.floor,title:"Вход \(entrances.count)",x:d.x,y:d.y)
            item.kind = "entrance"; rooms.append(item)
        }
        places = directory.sorted { $0.priority > $1.priority }; meshes = paths; roomCells = ids; elevation = heights
        routes = RouteData(grid:grid,floors:[:],rooms:rooms,connections:model.conn)
    }

    func pick(_ p:CGPoint, floor:Int, precise:Bool) -> RouteRoom? {
        let g = routes.grid
        guard let file = roomCells[floor], abs(p.x)<10000, abs(p.y)<10000 else { return nil }
        let col = Int(((p.x-g.x0)/g.res).rounded(.down)), row = Int(((g.y1-p.y)/g.res).rounded(.down))
        guard (0..<g.cols).contains(col),(0..<g.rows).contains(row) else { return nil }
        let id = file.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset:(row*g.cols+col)*2,as:UInt16.self).littleEndian) }
        func distance(_ r:RouteRoom) -> Double { hypot(r.x-p.x,r.y-p.y) }
        let candidates = routes.rooms.filter { $0.floor == floor }
        if let c = candidates.filter({ $0.connection != nil && distance($0)<3 }).min(by:{ distance($0)<distance($1) }) { return c }
        let room = candidates.filter { $0.room == id }.min { distance($0)<distance($1) }
        if !precise, let room, distance(room)<35 { return room }
        if id == 0 && !precise { return candidates.filter { distance($0)<5 }.min { distance($0)<distance($1) } }
        return RouteRoom(id:UUID().uuidString,floor:floor,title:room?.title ?? "Точка на карте",x:p.x,y:p.y)
    }
    func block(_ place:RouteRoom) -> CampusBlock {
        let p = routes.rooms.filter { $0.floor == place.floor && $0.connection != nil }.min { $0.distance(place)<$1.distance(place) }
        if let p, p.distance(place)<4 { return CampusBlock(place:p,radius:0,connection:p.connection) }
        let door = doors.filter { $0.floor == place.floor }.min { hypot($0.x-place.x,$0.y-place.y)<hypot($1.x-place.x,$1.y-place.y) }
        if let d = door, hypot(d.x-place.x,d.y-place.y)<2.5 {
            let at = RouteRoom(id:place.id,floor:d.floor,title:"Дверь · "+place.title,x:d.x,y:d.y)
            return CampusBlock(place:at,radius:max(1.8,d.size*0.75),connection:nil)
        }
        return CampusBlock(place:place,radius:2.5,connection:nil)
    }
}
