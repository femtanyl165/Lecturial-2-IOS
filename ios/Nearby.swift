import SwiftUI
import CoreBluetooth
import CryptoKit

enum WeekWire {
    static func tag(_ group:String,_ start:String,now:Date = Date()) -> Data {
        let fmt = DateFormatter(); fmt.locale = Locale(identifier:"en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT:0); fmt.dateFormat = "yyyy-MM-dd"
        let text = "lecturial-ble-v1|\(fmt.string(from:now))|\(start)"
        return Data(HMAC<SHA256>.authenticationCode(for:Data(text.utf8),using:SymmetricKey(data:Data(group.utf8))).prefix(8))
    }
    static func parts(_ week:WeekEnvelope) throws -> [Data] {
        let raw = try JSONEncoder().encode(week)
        guard raw.count <= 1048576 else { throw URLError(.dataLengthExceedsMaximum) }
        let bytes = try PackCodec.transform(raw,limit:65536,encode:true)
        let count = UInt8((bytes.count+499)/500)
        return stride(from:0,to:bytes.count,by:500).map { Data([0,count]) + bytes[$0..<min(bytes.count,$0+500)] }
    }
    static func unpack(_ bytes:Data) throws -> WeekEnvelope {
        guard bytes.count <= 65536 else { throw URLError(.dataLengthExceedsMaximum) }
        return try JSONDecoder().decode(WeekEnvelope.self,from:PackCodec.transform(bytes,limit:1048576,gzip:true))
    }
}

@MainActor final class Nearby: NSObject,ObservableObject,@preconcurrency CBCentralManagerDelegate,@preconcurrency CBPeripheralDelegate,@preconcurrency CBPeripheralManagerDelegate {
    static let shared = Nearby()
    static let characteristic = CBUUID(string:"6c32b1e1-5d1c-4a8e-9a57-1ec7c0a1b2e1")
    static let android = CBUUID(string:"6c32b1e0-5d1c-4a8e-9a57-1ec7c0a1b2e1")
    @Published var status = ""
    @Published private(set) var received = 0
    private var central:CBCentralManager?
    private var server:CBPeripheralManager?
    private var peer:CBPeripheral?
    private var service = Nearby.android
    private var tag = Data()
    private var group = ""
    private var start = ""
    private var monday = Date()
    private var newerThan = Date.distantPast
    private var packets:[Data] = []
    private var requests:[UUID:Int] = [:]
    private var seen = Set<UUID>()
    private var bytes = Data()
    private var count = 0
    private var index = 0
    private var generation = UUID()
    private var timeout:Task<Void,Never>?
    private var cacheKey:String { "week-"+group+"-"+String(Int(monday.timeIntervalSince1970/86400)) }
    func stop() {
        generation = UUID(); timeout?.cancel(); timeout = nil
        central?.stopScan()
        if let peer { central?.cancelPeripheralConnection(peer) }
        server?.stopAdvertising(); server?.removeAllServices()
        peer = nil; packets = []; requests = [:]; seen = []; group = ""; status = ""
    }
    func startIfEnabled() async {
        stop()
        let defaults = UserDefaults.standard
        guard Agreement.accepted, defaults.bool(forKey:"nearby"), Cloud.signingKey != nil,
              let name = defaults.string(forKey:"group"), !name.isEmpty, !name.contains(":") else { return }
        let id = generation
        monday = WeekFormat.monday(Date()); start = WeekFormat.string(monday); group = name
        tag = WeekWire.tag(name,start)
        // iOS permits service UUID advertisements. Use a daily group-specific UUID for iOS peers.
        service = CBUUID(data:Data([0x6c,0x32,0xb1,0xe0,0x5d,0x1c,0x4a,0x8e])+tag)
        let kept = await WeekCache.shared.kept(name,start)
        guard id == generation else { return }
        newerThan = max(kept?.time ?? .distantPast,defaults.object(forKey:"updated-"+cacheKey) as? Date ?? .distantPast)
        if let kept, let parts = try? WeekWire.parts(kept.envelope) {
            packets = parts
            if server == nil { server = CBPeripheralManager(delegate:self,queue:.main) }
            else { advertise() }
        }
        guard newerThan.timeIntervalSinceNow < -3600 else { status = "Неделя актуальна"; return }
        if central == nil { central = CBCentralManager(delegate:self,queue:.main) }
        else { scan() }
    }
    private func scan() {
        guard !group.isEmpty, let central else { return }
        guard central.state == .poweredOn else { status = "Проверьте Bluetooth и разрешение в настройках iOS"; return }
        if timeout != nil || newerThan.timeIntervalSinceNow >= -3600 { return }
        status = "Ищем расписание рядом…"
        central.scanForPeripherals(withServices:nil)
        timeout = Task {
            do { try await Task.sleep(for:.seconds(12)) } catch { return }
            self.central?.stopScan()
            if let peer = self.peer { self.central?.cancelPeripheralConnection(peer) }
            self.peer = nil; self.status = "Более свежей недели рядом нет"
        }
    }
    private func advertise() {
        guard !packets.isEmpty, let server, server.state == .poweredOn else { return }
        let entry = CBMutableService(type:service,primary:true)
        entry.characteristics = [CBMutableCharacteristic(type:Self.characteristic,properties:[.read,.write],value:nil,permissions:[.readable,.writeable])]
        server.add(entry)
    }
    func peripheralManagerDidUpdateState(_ peripheral:CBPeripheralManager) { advertise() }
    func peripheralManager(_ peripheral:CBPeripheralManager,didAdd item:CBService,error:Error?) {
        guard error == nil, !packets.isEmpty, item.uuid == service else { return }
        peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey:[service]])
    }
    func peripheralManager(_ peripheral:CBPeripheralManager,didReceiveWrite writes:[CBATTRequest]) {
        guard let request = writes.first else { return }
        let key = request.central.identifier
        guard writes.count == 1, request.characteristic.uuid == Self.characteristic, request.offset == 0,
              let data = request.value, data.count == 2, data[0] == 0, packets.indices.contains(Int(data[1])),
              requests[key] != nil || requests.count < 64 else { peripheral.respond(to:request,withResult:.invalidAttributeValueLength); return }
        requests[key] = Int(data[1]); peripheral.respond(to:request,withResult:.success)
    }
    func peripheralManager(_ peripheral:CBPeripheralManager,didReceiveRead request:CBATTRequest) {
        guard request.characteristic.uuid == Self.characteristic, let n = requests[request.central.identifier],
              packets.indices.contains(n), request.offset <= packets[n].count else { peripheral.respond(to:request,withResult:.invalidOffset); return }
        request.value = Data(packets[n].dropFirst(request.offset)); peripheral.respond(to:request,withResult:.success)
    }
    func centralManagerDidUpdateState(_ central:CBCentralManager) { scan() }
    func centralManager(_ central:CBCentralManager,didDiscover candidate:CBPeripheral,advertisementData advert:[String:Any],rssi:NSNumber) {
        guard peer == nil, !group.isEmpty, !seen.contains(candidate.identifier), seen.count < 20 else { return }
        let services = advert[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        if !services.contains(service) {
            guard let data = advert[CBAdvertisementDataManufacturerDataKey] as? Data, data.count == 16,
                  data.prefix(12) == Data([255,255,0x4c,0x32])+tag else { return }
            let seconds = data.suffix(4).reduce(0) { $0*256+Int($1) }
            guard Double(seconds) > newerThan.timeIntervalSince1970 else { return }
        }
        seen.insert(candidate.identifier); peer = candidate; candidate.delegate = self
        bytes = Data(); index = 0; count = 0; central.connect(candidate)
    }
    func centralManager(_ central:CBCentralManager,didConnect item:CBPeripheral) {
        if item == peer { item.discoverServices([service,Self.android]) }
    }
    func centralManager(_ central:CBCentralManager,didFailToConnect item:CBPeripheral,error:Error?) { if item == peer { peer = nil } }
    func centralManager(_ central:CBCentralManager,didDisconnectPeripheral item:CBPeripheral,error:Error?) { if item == peer { peer = nil } }
    private func reject(_ item:CBPeripheral) { central?.cancelPeripheralConnection(item); if peer == item { peer = nil } }
    func peripheral(_ item:CBPeripheral,didDiscoverServices error:Error?) {
        guard item == peer, error == nil, let match = item.services?.first(where:{ $0.uuid == service || $0.uuid == Self.android }) else { reject(item); return }
        item.discoverCharacteristics([Self.characteristic],for:match)
    }
    func peripheral(_ item:CBPeripheral,didDiscoverCharacteristicsFor entry:CBService,error:Error?) {
        guard item == peer, error == nil, let characteristic = entry.characteristics?.first(where:{ $0.uuid == Self.characteristic }) else { reject(item); return }
        item.writeValue(Data([0,0]),for:characteristic,type:.withResponse)
    }
    func peripheral(_ item:CBPeripheral,didWriteValueFor characteristic:CBCharacteristic,error:Error?) {
        guard item == peer, error == nil else { reject(item); return }
        item.readValue(for:characteristic)
    }
    func peripheral(_ item:CBPeripheral,didUpdateValueFor characteristic:CBCharacteristic,error:Error?) {
        guard item == peer, error == nil, let part = characteristic.value, (3...502).contains(part.count), part[0] == 0,
              (1...132).contains(Int(part[1])), count == 0 || count == Int(part[1]), bytes.count+part.count-2 <= 65536 else { reject(item); return }
        count = Int(part[1]); index += 1; bytes.append(contentsOf:part.dropFirst(2))
        if index < count { item.writeValue(Data([0,UInt8(index)]),for:characteristic,type:.withResponse); return }
        guard let envelope = try? WeekWire.unpack(bytes), let signed = envelope.open(group:group,start:start), signed.time > newerThan else { reject(item); return }
        let id = generation, name = group, day = start
        Task {
            guard let verified = await WeekCache.shared.keep(envelope,name,day), generation == id,
                  verified.time > (UserDefaults.standard.object(forKey:"updated-"+cacheKey) as? Date ?? .distantPast) else { reject(item); return }
            let lessons = PairOverride.apply(verified.changes,to:ScheduleAPI.parse(verified.events,group:name),group:name,week:monday)
            UserDefaults.standard.set(try? JSONEncoder().encode(lessons),forKey:cacheKey)
            UserDefaults.standard.set(verified.time,forKey:"updated-"+cacheKey)
            stop(); received += 1
            await SystemFeatures.update(lessons,group:name)
            await LessonAlertService.update(lessons.filter { matchesLanguageTeacher($0,group:name) })
            await startIfEnabled(); status = "Расписание получено по Bluetooth"
        }
    }
}

struct NearbySettings: View {
    @AppStorage("nearby") var enabled = false
    @ObservedObject var exchange = Nearby.shared
    var body: some View {
        Section("Расписание по Bluetooth · Бета") {
            Toggle("Обмен рядом",isOn:$enabled).disabled(Cloud.signingKey == nil)
            Text(Cloud.signingKey == nil ? "Для обмена нужен открытый ключ расписания." : "Пока приложение открыто, телефоны одной группы могут делиться подписанной неделей. Личные данные и планы не передаются.").font(.footnote).foregroundStyle(.secondary)
            if enabled && Cloud.signingKey != nil {
                Button("Проверить сейчас") { Task { await exchange.startIfEnabled() } }
                Text(exchange.status).font(.footnote)
            }
        }
    }
}
