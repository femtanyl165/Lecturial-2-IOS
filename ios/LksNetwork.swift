import Foundation

// A small HTML tree for the read-only server-rendered LKS contract. Scripts are never executed.
final class LksHTML {
    var tag: String; var attributes: [String:String]; var children: [LksHTML] = []; var text = ""
    init(_ tag: String, _ attributes: [String:String] = [:]) { self.tag=tag;self.attributes=attributes }
    var content: String { LksHTML.decode(text + " " + children.map(\.content).joined(separator:" ")).replacingOccurrences(of:#"\s+"#,with:" ",options:.regularExpression).trimmingCharacters(in:.whitespacesAndNewlines) }
    func all(_ predicate:(LksHTML)->Bool)->[LksHTML] { (predicate(self) ? [self] : []) + children.flatMap { $0.all(predicate) } }
    static func decode(_ value:String)->String {
        var result=value
        for (a,b) in [("&quot;","\""),("&#039;","'"),("&apos;","'"),("&lt;","<"),("&gt;",">"),("&nbsp;"," "),("&amp;","&")] { result=result.replacingOccurrences(of:a,with:b) }
        if let regex=try? NSRegularExpression(pattern:#"&#(x[0-9a-fA-F]+|[0-9]+);"#) { for match in regex.matches(in:result,range:NSRange(result.startIndex...,in:result)).reversed() { guard let r=Range(match.range,in:result),let n=Range(match.range(at:1),in:result) else { continue };let raw=String(result[n]);if let code=UInt32(raw.hasPrefix("x") ? String(raw.dropFirst()):raw,radix:raw.hasPrefix("x") ? 16:10),let scalar=UnicodeScalar(code) { result.replaceSubrange(r,with:String(scalar)) } } }
        return result
    }
    static func parse(_ html:String)throws->LksHTML {
        let root=LksHTML("root");var stack=[root]
        let tokens=try NSRegularExpression(pattern:#"<!--[\s\S]*?-->|<[^>]+>|[^<]+"#)
        let attrs=try NSRegularExpression(pattern:#"([^\s=/>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?"#)
        let voids:Set<String>=["area","base","br","col","embed","hr","img","input","link","meta","param","source","track","wbr"]
        for match in tokens.matches(in:html,range:NSRange(html.startIndex...,in:html)) {
            guard let range=Range(match.range,in:html) else { continue };let token=String(html[range])
            if token.hasPrefix("<!--") || token.hasPrefix("<!") { continue }
            if token.hasPrefix("</") { let name=token.dropFirst(2).dropLast().trimmingCharacters(in:.whitespaces).lowercased();if let index=stack.lastIndex(where:{$0.tag==name}),index>0 { stack.removeSubrange(index...) };continue }
            if token.hasPrefix("<") {
                let body=String(token.dropFirst().dropLast());let matches=attrs.matches(in:body,range:NSRange(body.startIndex...,in:body));guard let first=matches.first,let nameRange=Range(first.range(at:1),in:body) else { continue };let name=body[nameRange].lowercased();var values:[String:String]=[:]
                for attr in matches.dropFirst() { guard let key=Range(attr.range(at:1),in:body) else { continue };let value=(2...4).compactMap { Range(attr.range(at:$0),in:body).map { String(body[$0]) } }.first ?? "";values[String(body[key])]=decode(value) }
                let node=LksHTML(name,values);stack.last?.children.append(node);if !voids.contains(name) && !token.hasSuffix("/>") { stack.append(node) }
            } else if stack.last?.tag != "script" && stack.last?.tag != "style" { stack.last?.text += token }
        }
        return root
    }
}
@MainActor enum LksNetwork {
    static func load() async throws -> [String:Any] {
        guard let stored=AccountSecrets.read("cookies"),let fields=try? JSONDecoder().decode([[String:String]].self,from:stored) else { throw URLError(.userAuthenticationRequired) }
        let config=URLSessionConfiguration.ephemeral;config.timeoutIntervalForRequest=20
        let session=URLSession(configuration:config);defer { session.finishTasksAndInvalidate() }
        let base=URL(string:"https://lks.siriusuniversity.ru")!
        for field in fields { let props=Dictionary(uniqueKeysWithValues:field.map { (HTTPCookiePropertyKey($0.key),$0.value) });if let cookie=HTTPCookie(properties:props) { config.httpCookieStorage?.setCookie(cookie) } }
        // Explicit header also restores cookies whose original expiry was a session-only value.
        var cookies=fields.compactMap { field -> String? in guard let name=field["Name"],let value=field["Value"] else { return nil };return name+"="+value }.joined(separator:"; ")
        func page(_ path:String) async throws -> LksHTML {
            try Task.checkCancellation();var req=URLRequest(url:base.appendingPathComponent(path));req.setValue(cookies,forHTTPHeaderField:"Cookie");req.setValue("Lecturial/1.14 (iOS)",forHTTPHeaderField:"User-Agent")
            let (data,response)=try await session.data(for:req)
            guard let http=response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if http.url?.path.hasPrefix("/login") == true || http.statusCode==401 || http.statusCode==419 { throw URLError(.userAuthenticationRequired) }
            guard (200..<300).contains(http.statusCode),http.url?.host==base.host else { throw URLError(.badServerResponse) }
            if let fresh=config.httpCookieStorage?.cookies(for:base),!fresh.isEmpty { cookies=HTTPCookie.requestHeaderFields(with:fresh)["Cookie"] ?? cookies }
            return try LksHTML.parse(String(decoding:data,as:UTF8.self))
        }
        func component(_ doc:LksHTML,_ name:String)throws->[String:Any] {
            for node in doc.all({ $0.attributes["wire:initial-data"] != nil }) { guard let raw=node.attributes["wire:initial-data"],let object=try? JSONSerialization.jsonObject(with:Data(raw.utf8)) as? [String:Any],let fp=object["fingerprint"] as? [String:Any],fp["name"] as? String==name,let memo=object["serverMemo"] as? [String:Any],let data=memo["data"] as? [String:Any] else { continue };return data }
            throw URLError(.cannotParseResponse)
        }
        let journal=try component(await page("journal/list"),"journal-list")
        let trajectory=try component(await page("student/trajectory"),"trajectory")
        let dashboard=try await page("dashboard")
        let menu=dashboard.all { ($0.attributes["wire:initial-data"] ?? "").contains("user-notifications-menu") }.first
        var notices:[[String:Any]]=[],news:[[String:Any]]=[];var seen=Set<String>()
        for node in menu?.all({ ($0.attributes["wire:click"] ?? "").hasPrefix("openNotification") }) ?? [] {
            let click=node.attributes["wire:click"] ?? "";let pieces=click.split(separator:"'");guard pieces.count>1 else { continue };let id=String(pieces[1]);guard seen.insert(id).inserted else { continue }
            let parts=node.all { $0.tag=="div" && $0.children.isEmpty }.map(\.content).filter { !$0.isEmpty }
            notices.append(["id":id,"title":parts.first ?? node.content,"text":parts.count>1 ? parts[1]:"","time":parts.count>2 ? parts[2]:""])
        }
        let noticeNodes=Set((menu?.all { _ in true } ?? []).map(ObjectIdentifier.init));seen=[]
        for node in dashboard.all({$0.tag=="a"}) where !noticeNodes.contains(ObjectIdentifier(node)) {
            guard let href=node.attributes["href"],let url=URL(string:href,relativeTo:base)?.absoluteURL,url.host==base.host,url.path.hasPrefix("/news/show/"),let id=url.path.split(separator:"/").last,id.allSatisfy(\.isNumber),seen.insert(String(id)).inserted else { continue }
            let text=node.content.replacingOccurrences(of:"Подробнее",with:"");let regex=try NSRegularExpression(pattern:#"\d{4}-\d{2}-\d{2}(?: \d{2}:\d{2}(?::\d{2})?)?"#);let match=regex.firstMatch(in:text,range:NSRange(text.startIndex...,in:text));let date=match.flatMap { Range($0.range,in:text).map { String(text[$0]) } } ?? ""
            news.append(["id":String(id),"title":text.replacingOccurrences(of:date,with:"").trimmingCharacters(in:.whitespaces),"date":date])
        }
        if let fresh=config.httpCookieStorage?.cookies(for:base),!fresh.isEmpty { let values=fresh.map { cookie in Dictionary(uniqueKeysWithValues:(cookie.properties ?? [:]).map { ($0.key.rawValue,String(describing:$0.value)) }) };try AccountSecrets.write(JSONEncoder().encode(values),name:"cookies") }
        return ["journal":journal,"trajectory":trajectory,"noticeItems":notices,"newsItems":news,"notifications":notices.map {$0["title"] ?? ""},"news":news.map {$0["title"] ?? ""},"unread":0]
    }
}
