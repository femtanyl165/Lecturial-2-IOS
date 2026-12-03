import SwiftUI
import CoreLocation
@MainActor final class CampusPosition: NSObject,ObservableObject,CLLocationManagerDelegate {
    @Published var point: CGPoint?
    @Published var accuracy: Double?
    @Published var message = "Геопозиция выключена"
    private let manager = CLLocationManager()
    override init() { super.init(); manager.delegate = self; manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation; manager.distanceFilter = 2 }
    func start() { manager.requestWhenInUseAuthorization(); if manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways { manager.startUpdatingLocation(); message = "Определяем местоположение…" } }
    func stop() { manager.stopUpdatingLocation() }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { if manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways { manager.startUpdatingLocation() } else if manager.authorizationStatus == .denied { message = "Разрешите геопозицию в настройках iPhone" } }
    func locationManager(_ manager: CLLocationManager,didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last,location.horizontalAccuracy >= 0,abs(location.timestamp.timeIntervalSinceNow)<15 else { return }
        // Original [x,y,1] @ plan_to_lonlat; convert absolute plan coordinates to local drawing coordinates.
        let a = -1.6824394723616594e-7,b = -9.049277067792833e-6,c = 1.2413493919230392e-5,d = -1.2264766953600358e-7
        let lon = location.coordinate.longitude-39.94832412550591,lat = location.coordinate.latitude-43.41606470827674,det = a*d-b*c
        point = CGPoint(x:(d*lon-c*lat)/det-200,y:(a*lat-b*lon)/det-110)
        accuracy = location.horizontalAccuracy; message = "Точность системы: ±\(Int(location.horizontalAccuracy.rounded())) м · этаж выберите вручную"
    }
    func locationManager(_ manager: CLLocationManager,didFailWithError error: Error) { message = error.localizedDescription }
}
// Parse once and retain unit-coordinate paths; zoom no longer reparses megabytes of JSON.
final class CampusRenderCache: @unchecked Sendable {
    static let shared = CampusRenderCache()
    let walls: [Int:Path]
    let labels: [Int:[(CGPoint,String)]]
    init() {
        var paths:[Int:Path]=[:],names:[Int:[(CGPoint,String)]]=[:]
        if let url=Bundle.main.url(forResource:"CampusGeometry",withExtension:"json"),let data=try? Data(contentsOf:url),let json=try? JSONSerialization.jsonObject(with:data) as? [String:[String:Any]] {
            for (key,value) in json { var path=Path();for edge in value["walls"] as? [[Double]] ?? [] where edge.count==4 { path.move(to:CGPoint(x:(edge[0]+350)/700,y:(360-edge[1])/720));path.addLine(to:CGPoint(x:(edge[2]+350)/700,y:(360-edge[3])/720)) };paths[Int(key) ?? 1]=path }
        }
        if let url=Bundle.main.url(forResource:"CampusMeta",withExtension:"json"),let data=try? Data(contentsOf:url),let json=try? JSONSerialization.jsonObject(with:data) as? [String:Any] {
            for floor in json["floors"] as? [[String:Any]] ?? [] { let number=floor["n"] as? Int ?? 1;names[number]=(floor["labels"] as? [[Any]] ?? []).compactMap { row in guard row.count>=4,let x=row[0] as? Double,let y=row[1] as? Double,let title=row[2] as? String,!title.isEmpty else { return nil };return (CGPoint(x:(x+350)/700,y:(360-y)/720),title) } }
        }
        walls=paths;labels=names
    }
}
struct CampusGeometryLayer: View {
    let floor: Int
    var body: some View { Canvas(rendersAsynchronously:true) { context,size in
        let cache=CampusRenderCache.shared
        if let path=cache.walls[floor] { context.stroke(path.applying(CGAffineTransform(scaleX:size.width,y:size.height)),with:.color(.secondary.opacity(0.7)),lineWidth:0.6) }
        var occupied:[CGRect]=[]
        for (point,title) in cache.labels[floor] ?? [] {
            let at=CGPoint(x:point.x*size.width,y:point.y*size.height)
            let text=Text(title).font(.system(size:10,weight:.medium)).foregroundStyle(Color.primary)
            let resolved=context.resolve(text),bounds=resolved.measure(in:CGSize(width:110,height:30))
            let rect=CGRect(x:at.x-bounds.width/2-2,y:at.y-bounds.height/2-2,width:bounds.width+4,height:bounds.height+4)
            if occupied.contains(where:{$0.intersects(rect)}) { continue }
            occupied.append(rect);context.fill(Path(roundedRect:rect,cornerRadius:3),with:.color(Color(uiColor:.systemBackground).opacity(0.85)));context.draw(resolved,at:at)
        }
    } }
}
