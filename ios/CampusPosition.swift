import SwiftUI
import CoreLocation
@MainActor final class CampusPosition: NSObject,ObservableObject,@preconcurrency CLLocationManagerDelegate {
    @Published var point: CGPoint?
    @Published var accuracy: Double?
    @Published var message = "Геопозиция выключена"
    var geo:[[Double]] = []
    private var requested = false
    private let manager = CLLocationManager()
    override init() { super.init(); manager.delegate = self; manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation; manager.distanceFilter = 2 }
    func start() { requested = true; manager.requestWhenInUseAuthorization(); if manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways { manager.startUpdatingLocation(); message = "Определяем местоположение…" } }
    func stop() { requested = false; manager.stopUpdatingLocation() }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { guard requested else { return }; if manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways { manager.startUpdatingLocation() } else if manager.authorizationStatus == .denied { message = "Разрешите геопозицию в настройках iPhone" } }
    func locationManager(_ manager: CLLocationManager,didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last,location.horizontalAccuracy >= 0,abs(location.timestamp.timeIntervalSinceNow)<15 else { return }
        guard geo.count == 3, geo.allSatisfy({ $0.count == 2 }) else { message = "Карта без геопривязки"; return }
        let a = geo[0][0], b = geo[0][1], c = geo[1][0], d = geo[1][1]
        let lon = location.coordinate.longitude-geo[2][0], lat = location.coordinate.latitude-geo[2][1], det = a*d-b*c
        guard abs(det)>1e-16 else { return }
        point = CGPoint(x:(d*lon-c*lat)/det,y:(a*lat-b*lon)/det)
        accuracy = location.horizontalAccuracy; message = "Точность системы: ±\(Int(location.horizontalAccuracy.rounded())) м · этаж выберите вручную"
    }
    func locationManager(_ manager: CLLocationManager,didFailWithError error: Error) { message = error.localizedDescription }
}
