import SwiftUI
import CoreLocation
@MainActor final class CampusPosition: NSObject,ObservableObject,@preconcurrency CLLocationManagerDelegate {
    @Published var point: CGPoint?
    @Published var accuracy: Double?
    @Published var message = "Геопозиция выключена"
    private var requested = false
    private let manager = CLLocationManager()
    override init() { super.init(); manager.delegate = self; manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation; manager.distanceFilter = 2 }
    func start() { requested = true; manager.requestWhenInUseAuthorization(); if manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways { manager.startUpdatingLocation(); message = "Определяем местоположение…" } }
    func stop() { requested = false; manager.stopUpdatingLocation() }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { guard requested else { return }; if manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways { manager.startUpdatingLocation() } else if manager.authorizationStatus == .denied { message = "Разрешите геопозицию в настройках iPhone" } }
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
struct CampusGeometryLayer: View {
    let floor: Int
    let cache:CampusPack
    var body: some View { Canvas(rendersAsynchronously:true) { context,size in
        if let path=cache.walls[floor] { context.fill(path.applying(CGAffineTransform(scaleX:size.width,y:size.height)),with:.color(.secondary.opacity(0.7))) }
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
