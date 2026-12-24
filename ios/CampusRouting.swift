import SwiftUI

struct RouteRoom:Identifiable {
    let id:String, floor:Int, title:String, x,y:Double
    var room:Int?, zone:String?, area:Double?, connection:Int?
    var kind = "room"
    var point:CGPoint { CGPoint(x:x,y:y) }
    func distance(_ other:Self) -> Double { hypot(x-other.x,y-other.y) }
    static func key(_ text:String) -> String {
        var s = text.lowercased().replacingOccurrences(of:"ё",with:"е")
        for (word,letter) in [("альфа","α"),("бета","β"),("гамма","γ"),("дельта","δ"),("эта","η")] {
            s = s.replacingOccurrences(of:word,with:letter)
        }
        let aliases:[Character:Character] = ["a":"α","а":"α","b":"β","б":"β","g":"γ","г":"γ","d":"δ","д":"δ","h":"η","э":"η"]
        var result = s.filter { $0.isLetter || $0.isNumber }
        if let c = result.first, let greek = aliases[c], result.dropFirst().first?.isNumber == true {
            result = String(greek)+result.dropFirst()
        }
        return result
    }
    func category(_ filter:String) -> Bool {
        if filter.isEmpty || kind == filter { return true }
        let words = ["wc":["туалет","санузел","уборная","с/у"],"food":["буфет","столов","кафе","кофе","питан","ресторан"],
                     "hall":["зал","аудитори"],"meet":["переговор","совещан"]]
        return words[filter]?.contains(where:{ title.localizedCaseInsensitiveContains($0) }) == true
    }
}
struct RouteGrid:Decodable { let cols,rows:Int; let res,x0,y1:Double }
struct RouteConnection:Decodable { let id:Int; let kind,name:String; let floors:[Int]; let pos:[String:[Double]] }
struct RouteData {
    let grid:RouteGrid, floors:[String:Data], rooms:[RouteRoom], connections:[RouteConnection]
    var heights:[Int:Double] = [:]
}
struct RoutePoint {
    let floor:Int, x,y:Double
    var point:CGPoint { CGPoint(x:x,y:y) }
}
struct Maneuver {
    let index:Int, text:String, icon:String
}
struct RouteResult {
    let points:[RoutePoint], moves:[Maneuver], meters,seconds:Double, connections:[Int]
    var label = "Быстрее"
    var minutes:Int { max(1,Int(ceil(seconds/60))) }
}

extension CampusPack {
    func routingData(level:Int,blocks:[CampusBlock],date:Date) -> RouteData? {
        let grid = routes.grid
        var grids:[String:Data] = [:]
        let shut = rules.filter { $0.required(date)>level }
        for floor in 1...3 {
            guard let file = roomCells[floor], !Task.isCancelled else { return nil }
            var allowed = [UInt8](repeating:1,count:65536)
            allowed[0] = 0
            // 2 = restricted. A blocked endpoint may not snap to a neighbouring room.
            for item in shut where item.floor == floor {
                if let room = item.room, allowed.indices.contains(room) { allowed[room] = 2 }
            }
            var cells = Data(count:grid.cols*grid.rows)
            cells.withUnsafeMutableBytes { output in
                file.withUnsafeBytes { raw in
                    let input = raw.bindMemory(to:UInt16.self), out = output.bindMemory(to:UInt8.self)
                    for i in out.indices { out[i] = allowed[Int(input[i].littleEndian)] }
                }
            }
            func close(_ x:Double,_ y:Double,_ radius:Double) {
                guard abs(x)<10000, abs(y)<10000, radius<100 else { return }
                let c = Int((x-grid.x0)/grid.res), r = Int((grid.y1-y)/grid.res), n = Int(ceil(radius/grid.res))
                for i in -n...n where (0..<grid.rows).contains(r+i) {
                    for j in -n...n where (0..<grid.cols).contains(c+j) && i*i+j*j<=n*n {
                        cells[(r+i)*grid.cols+c+j] = 2
                    }
                }
            }
            for line in shut where line.floor == floor {
                let pts = line.pts ?? []
                for (p,q) in zip(pts,pts.dropFirst()) {
                    guard p.count >= 2, q.count >= 2, (p+q).allSatisfy({ abs($0)<10000 }) else { return nil }
                    let n = max(1,Int(ceil(hypot(q[0]-p[0],q[1]-p[1])/grid.res*2)))
                    for i in 0...n {
                        let t = Double(i)/Double(n)
                        close(p[0]+t*(q[0]-p[0]),p[1]+t*(q[1]-p[1]),grid.res*1.1)
                    }
                }
            }
            for block in blocks where block.place.floor == floor && block.connection == nil {
                close(block.place.x,block.place.y,block.radius)
            }
            grids[String(floor)] = cells
        }
        let closed = Set(blocks.compactMap(\.connection))
        return RouteData(grid:grid,floors:grids,rooms:routes.rooms,connections:routes.connections.filter { !closed.contains($0.id) },heights:elevation)
    }
}

enum CampusRouter {
    private struct Queue {
        struct Item { let cell:Int, cost,rank:Float }
        var values:[Item] = []
        mutating func push(_ item:Item) {
            var n = values.count
            values.append(item)
            while n>0 {
                let parent = (n-1)/2
                if values[parent].rank <= item.rank { break }
                values[n] = values[parent]; n = parent
            }
            values[n] = item
        }
        mutating func pop() -> Item? {
            guard let first = values.first else { return nil }
            let last = values.removeLast()
            if !values.isEmpty {
                var i = 0
                while i*2+1 < values.count {
                    var child = i*2+1
                    if child+1 < values.count && values[child+1].rank < values[child].rank { child += 1 }
                    if values[child].rank >= last.rank { break }
                    values[i] = values[child]; i = child
                }
                values[i] = last
            }
            return first
        }
    }
    private struct Jump {
        let cell:Int, via:RouteConnection, height,time:Double
    }
    static func route(_ data:RouteData,from:RouteRoom,to:RouteRoom,accessible:Bool,exclude:Set<Int> = [],avoid:[RoutePoint] = []) -> RouteResult? {
        let g = data.grid, count = g.cols*g.rows
        guard count > 0, count <= 8000000, !Task.isCancelled else { return nil }
        var cells = [UInt8]()
        cells.reserveCapacity(count*3)
        for floor in 1...3 {
            guard let grid = data.floors[String(floor)], grid.count == count else { return nil }
            cells.append(contentsOf:grid)
        }
        func cell(_ floor:Int,_ x:Double,_ y:Double) -> Int? {
            guard (1...3).contains(floor), abs(x)<10000, abs(y)<10000 else { return nil }
            let col = Int((x-g.x0)/g.res), row = Int((g.y1-y)/g.res)
            guard (0..<g.cols).contains(col), (0..<g.rows).contains(row), cells[(floor-1)*count+row*g.cols+col] != 2 else { return nil }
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
        var jumps:[Int:[Jump]] = [:], previous:[Int:Jump] = [:]
        for c in data.connections where (!accessible || c.kind == "lift") && !exclude.contains(c.id) {
            let stops = c.floors.compactMap { floor -> Int? in
                guard let pos = c.pos[String(floor)], pos.count >= 2 else { return nil }
                return cell(floor,pos[0],pos[1])
            }
            for a in stops { for b in stops where a != b {
                let f = a/count+1, t = b/count+1
                let h = abs((data.heights[f] ?? Double(f)*5)-(data.heights[t] ?? Double(t)*5))
                let stairs = h/(t>f ? 0.30:0.45)+2*max(1,(h/3).rounded())/1.2+8
                let seconds = c.kind == "lift" ? 36+h : c.kind == "escalator" ? h/0.25+11 : stairs
                jumps[a,default:[]].append(Jump(cell:b,via:c,height:h,time:seconds))
            } }
        }
        for p in avoid {
            if let i = cell(p.floor,p.x,p.y) {
                for j in -3...3 { for k in -3...3 {
                    let v = i+j*g.cols+k
                    if cells.indices.contains(v) && cells[v] == 1 { cells[v] = 3 }
                } }
            }
        }
        let delta = [-1,1,-g.cols,g.cols,-g.cols-1,-g.cols+1,g.cols-1,g.cols+1]
        var queue = Queue(), costs = [Float](repeating:.infinity,count:cells.count)
        let er = end%count/g.cols, ec = end%g.cols
        func offer(_ next:Int,_ cost:Float,_ back:UInt8) {
            let x = Float(next%g.cols-ec), y = Float(next%count/g.cols-er)
            costs[next] = cost; cells[next] = back
            queue.push(.init(cell:next,cost:cost,rank:cost+sqrt(x*x+y*y)))
        }
        offer(start,0,4)
        var iterations = 0
        while let item = queue.pop() {
            iterations += 1
            if iterations%4096 == 0 && Task.isCancelled { return nil }
            let at = item.cell
            if item.cost>costs[at] { continue }
            if at == end { break }
            let local = at%count, column = local%g.cols
            for i in 0..<8 {
                if (column == 0 && (i == 0 || i == 4 || i == 6)) || (column == g.cols-1 && (i == 1 || i == 5 || i == 7)) { continue }
                if (local < g.cols && (i == 2 || i == 4 || i == 5)) || (local >= count-g.cols && (i == 3 || i >= 6)) { continue }
                let next = at+delta[i], v = cells[next]
                if v == 0 || v == 2 { continue }
                if i>=4 {
                    let a = cells[at+delta[i%2]], b = cells[at+delta[i/2]]
                    if a == 0 || a == 2 || b == 0 || b == 2 { continue }
                }
                let penalty = v == 3 || (v & 128) != 0
                let cost = item.cost+(i<4 ? 1:Float(1.414214))*(penalty ? 3:1)
                if cost < costs[next] { offer(next,cost,UInt8(i+5) | (penalty ? 128:0)) }
            }
            for edge in jumps[at] ?? [] {
                let cost = item.cost+Float(edge.time*1.2/g.res)
                if cost < costs[edge.cell] {
                    previous[edge.cell] = Jump(cell:at,via:edge.via,height:edge.height,time:edge.time)
                    offer(edge.cell,cost,13)
                }
            }
        }
        guard costs[end].isFinite else { return nil }
        var path:[RoutePoint] = [], transitions:[Int:Jump] = [:], at = end, distance = 0.0, seconds = 0.0
        while true {
            let local = at%count
            path.append(RoutePoint(floor:at/count+1,x:g.x0+(Double(local%g.cols)+0.5)*g.res,y:g.y1-(Double(local/g.cols)+0.5)*g.res))
            if at == start { break }
            let direction = Int(cells[at] & 127)
            if direction == 13, let jump = previous[at] {
                transitions[path.count] = jump
                distance += jump.height; seconds += jump.time; at = jump.cell
            } else {
                let step = g.res*(direction>=9 ? sqrt(2):1)
                at -= delta[direction-5]; distance += step; seconds += step/1.2
            }
        }
        let points = Array(path.reversed())
        var moves:[Maneuver] = [], used:[Int] = []
        let gap = max(1,Int(3/g.res))
        for (i,p) in points.enumerated() {
            if let jump = transitions[points.count-1-i] {
                let target = points[i+1].floor
                let icon = (jump.via.kind == "stair" ? "stairs":jump.via.kind)+(target>p.floor ? "_up":"_down")
                moves.append(Maneuver(index:i,text:jump.via.name+" · на \(target) этаж",icon:icon))
                used.append(jump.via.id)
            } else if i>=gap, i+gap<points.count, points[i-gap].floor == p.floor, points[i+gap].floor == p.floor,
                      i-(moves.last?.index ?? -gap)>gap {
                let a = points[i-gap], b = points[i+gap]
                let angle = atan2(b.y-p.y,b.x-p.x)-atan2(p.y-a.y,p.x-a.x)
                if cos(angle)<0.56 {
                    let left = sin(angle)>0
                    moves.append(Maneuver(index:i,text:left ? "Поверните налево":"Поверните направо",icon:left ? "turn_left":"turn_right"))
                }
            }
        }
        moves.append(Maneuver(index:points.count-1,text:to.title,icon:"finish_small"))
        return RouteResult(points:points,moves:moves,meters:distance,seconds:seconds,connections:used)
    }

    static func variants(_ data:RouteData,from:RouteRoom,to:RouteRoom,accessible:Bool) -> [RouteResult] {
        guard let first = route(data,from:from,to:to,accessible:accessible) else { return [] }
        var result = [first]
        func add(_ r:RouteResult?,_ title:String) {
            guard var r, !result.contains(where:{ $0.connections == r.connections && abs($0.meters-r.meters)<1 }) else { return }
            r.label = title; result.append(r)
        }
        if !first.connections.isEmpty {
            if !accessible {
                let lift = Set(data.connections.filter { $0.kind == "lift" }.map(\.id))
                if lift.isDisjoint(with:first.connections) {
                    add(route(data,from:from,to:to,accessible:true),"На лифте")
                } else {
                    add(route(data,from:from,to:to,accessible:false,exclude:lift),"Без лифта")
                }
            }
            add(route(data,from:from,to:to,accessible:accessible,exclude:Set(first.connections)),"Другой переход")
        }
        if first.meters>12 {
            add(route(data,from:from,to:to,accessible:accessible,avoid:first.points),"Другой путь")
        }
        return result
    }
}
