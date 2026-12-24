import SwiftUI
import CryptoKit

struct PortRelease: Decodable {
    let tag_name: String
    let body: String?
    let draft, prerelease: Bool
    let assets: [Asset]
    static let project = "femtanyl165/Lecturial-2-IOS"
    struct Asset: Decodable {
        let name, browser_download_url: String
        let digest: String?
        var url: URL? {
            guard name.lowercased().hasSuffix(".ipa"), !name.contains("/"), !name.contains("\\"),
                  let url = Cloud.https(browser_download_url), url.host == "github.com", url.port == nil,
                  url.path.hasPrefix("/"+PortRelease.project+"/releases/download/"),
                  url.lastPathComponent == name, !url.path.contains("\\"),
                  !url.path.split(separator:"/").contains(where:{ $0 == "." || $0 == ".." }) else { return nil }
            return url
        }
    }
    static func version(_ raw:String) -> [Int]? {
        let value = raw.hasPrefix("v") ? String(raw.dropFirst()):raw
        let numbers = value.split(separator:".",omittingEmptySubsequences:false)
        guard (1...4).contains(numbers.count), numbers.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) && Int($0) != nil }) else { return nil }
        return numbers.compactMap { Int($0) } + Array(repeating:0,count:4-numbers.count)
    }
    var minimum:[Int]? {
        guard let body, let match = body.range(of:#"lecturial-min-version:\s*v?[0-9]+(?:\.[0-9]+)*(?=\s*(?:-->|$))"#,options:.regularExpression),
              let value = body[match].split(separator:":").last else { return nil }
        return Self.version(value.trimmingCharacters(in:.whitespaces))
    }
    static func latest() async throws -> PortRelease {
        let url = URL(string:"https://api.github.com/repos/"+project+"/releases/latest")!
        var request = URLRequest(url:url,timeoutInterval:15)
        request.setValue("application/vnd.github+json",forHTTPHeaderField:"Accept")
        let (data,response) = try await Cloud.session.data(for:request)
        let code = (response as? HTTPURLResponse)?.statusCode
        if code == 404 { throw ServiceError("Стабильных релизов iOS пока нет") }
        guard code == 200 else { throw ServiceError("Не удалось проверить релизы. Повторите позже.") }
        let release = try JSONDecoder().decode(Self.self,from:data)
        guard !release.draft, !release.prerelease else { throw ServiceError("Стабильных релизов iOS пока нет") }
        return release
    }
    static func download(_ asset:Asset) async throws -> URL {
        guard let url = asset.url, let digest = asset.digest?.lowercased(), digest.hasPrefix("sha256:"), digest.count == 71 else {
            throw ServiceError("Для этого файла нет контрольной суммы GitHub. Откройте страницу релиза.")
        }
        let (file,response) = try await URLSession.shared.download(from:url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https",
              let host = response.url?.host, host == "github.com" || host.hasSuffix(".githubusercontent.com") else { throw URLError(.badServerResponse) }
        let data = try Data(contentsOf:file,options:.mappedIfSafe)
        let actual = SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
        guard digest == "sha256:"+actual else { throw ServiceError("Контрольная сумма файла не совпала. Повторите загрузку.") }
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let destination = folder.appendingPathComponent(asset.name)
        try FileManager.default.moveItem(at:file,to:destination)
        return destination
    }
}

struct ReleaseView:View {
    @State private var message = ""
    @State private var asset:PortRelease.Asset?
    @State private var file:URL?
    @State private var busy = false
    private let current = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "1.15.3"
    private func run(_ action:@escaping () async throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do { try await action() } catch { message = error.localizedDescription }
        }
    }
    var body:some View {
        List {
            Label("Lecturial для iOS · "+current,systemImage:"app.badge")
            Button("Проверить обновления") {
                run {
                    asset = nil; file = nil; message = ""
                    let latest = try await PortRelease.latest()
                    guard let version = PortRelease.version(latest.tag_name), let installed = PortRelease.version(current) else { throw ServiceError("Не удалось сравнить версии") }
                    if installed.lexicographicallyPrecedes(version) {
                        let required = latest.minimum.map { installed.lexicographicallyPrecedes($0) && !version.lexicographicallyPrecedes($0) } ?? false
                        message = (required ? "Требуется обновление до ":"Доступна версия ")+latest.tag_name
                        asset = latest.assets.first { $0.url != nil && $0.digest != nil }
                    } else { message = "Установлена актуальная версия" }
                }
            }.disabled(busy)
            if busy { ProgressView() }
            if !message.isEmpty { Text(message) }
            if let file { ShareLink(item:file) { Label("Открыть IPA в AltStore",systemImage:"square.and.arrow.up") } }
            else if let asset {
                Button("Скачать и проверить IPA") { run { file = try await PortRelease.download(asset); message = "Контрольная сумма совпала. Выберите AltStore в меню импорта." } }.disabled(busy)
            }
            Link("Релизы на GitHub",destination:URL(string:"https://github.com/"+PortRelease.project+"/releases")!)
        }.navigationTitle("Обновления")
    }
}
