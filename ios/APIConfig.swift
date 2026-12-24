import Foundation

enum APIConfig {
    static var values: [String:String] {
        guard let url=Bundle.main.url(forResource:"APIConfig",withExtension:"plist"),let data=try? Data(contentsOf:url),let plist=try? PropertyListSerialization.propertyList(from:data,format:nil) as? [String:String] else { return [:] }
        return plist.mapValues { $0.trimmingCharacters(in:.whitespacesAndNewlines) }
    }
    static func validated() throws -> [String:String] {
        let fields=values
        for key in ["SUPABASE_URL","NAVI_ACCESS_URL"] {
            guard let raw=fields[key],let url=URL(string:raw),url.scheme=="https",url.host != nil,url.user==nil,url.password==nil else { throw NSError(domain:"APIConfig",code:1,userInfo:[NSLocalizedDescriptionKey:"Укажите HTTPS-адрес " + key + " в APIConfig.plist"]) }
        }
        let key=fields["SUPABASE_PUBLISHABLE_KEY"] ?? ""
        guard key.hasPrefix("sb_publishable_") else { throw NSError(domain:"APIConfig",code:2,userInfo:[NSLocalizedDescriptionKey:"Нужен публичный ключ sb_publishable_. Секретный ключ использовать нельзя."]) }
        guard !(fields["SNAPSHOT_PUBLIC_KEY"] ?? "").isEmpty else { throw NSError(domain:"APIConfig",code:3,userInfo:[NSLocalizedDescriptionKey:"Укажите SNAPSHOT_PUBLIC_KEY"]) }
        return fields
    }
}
