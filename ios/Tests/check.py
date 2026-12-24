from pathlib import Path
import zipfile, subprocess
p=Path(__file__).resolve().parents[1]
def portion(f,a='',b=''):
 s=(p/(f+'.swift')).read_text()
 if a:s=s[s.index(a):]
 if b:s=s[:s.index(b)]
 return s+'\n'
import json, tempfile, struct
tmp = tempfile.TemporaryDirectory()
scratch = Path(tmp.name)
with zipfile.ZipFile(scratch / 'mock-map.zip','w',zipfile.ZIP_DEFLATED) as z:
    info = {"floors":[{"n":i,"labels":[[0,0,"A","B"]]} for i in range(1,4)]}
    model = {"grid":{"cols":5,"rows":5,"x0":0,"y1":5,"res":1},
             "rooms":[{"id":1,"floor":1,"nums":["1"],"names":["A"],"pole":[1,1]}],"conn":[]}
    z.writestr('map/meta.json',json.dumps(info))
    z.writestr('map/places.json',json.dumps(model))
    header = json.dumps([{"k":"wall_xy","off":0,"len":24},{"k":"wall_idx","off":24,"len":12}]).encode()
    for i in range(1,4):
        z.writestr(f'map/nav{i}.u16',struct.pack('<25H',*([1]*25)))
        z.writestr(f'map/floor{i}.bin',struct.pack('<I',len(header))+header+b'\0'*(-len(header)%4)+struct.pack('<6f3I',0,0,1,1,2,2,0,1,2))
code='import SwiftUI\nimport CryptoKit\n'+portion('PackCodec')+portion('Lecturial','struct Lesson:','actor ScheduleAPI')+portion('Lecturial','func isExtracurricular','func timeMinutes')+portion('SharedSchedule','typealias Fields','actor WeekCache')+portion('APIConfig')+'enum Agreement { static let accepted = false }\n'+portion('LksNetwork','final class LksHTML','final class LksRedirectPolicy')+portion('CampusModel')+portion('CampusRouting')+portion('CampusPack','struct CampusSession','@MainActor final class CampusAccess')+portion('Curator','struct PairDraft','struct PairEditor')
code += portion('Lecturial','extension Color {','func themeColor')
code += portion('Nearby','enum WeekWire','@MainActor final class Nearby')
code += portion('Plans','struct StudyTask','@MainActor final class PlansStore')
code += portion('Update','func normalizedSubject','@MainActor final class AccountStore')
code += portion('Releases','struct PortRelease','struct ReleaseView')
code+=r'''
let key = P256.Signing.PrivateKey()
let group = "ИОП-ИТ-26/2"
let week = "2026-10-26"
let payload = #"{"v":1,"group":"ИОП-ИТ-26/2","weekStart":"2026-10-26","fetchedAt":"2026-10-26T14:00:00.111Z","data":{"events":{}}}"#
let signature = try key.signature(for:Data(payload.utf8)).rawRepresentation.base64EncodedString()
let snapshot = WeekEnvelope(payload:payload,signature:signature)
assert(snapshot.open(group:group,start:week,key:key.publicKey) != nil)
assert(snapshot.open(group:"другая",start:week,key:key.publicKey) == nil)
assert(WeekEnvelope(payload:payload+" ",signature:signature).open(group:group,start:week,key:key.publicKey) == nil)
let testDate = ISO8601DateFormatter().date(from:week+"T12:00:00Z")!
let original = Lesson(date:"26.10.2026",start:"09:00",end:"10:20",title:"Алгебра",room:"Бета 4.1",teacher:"И.И.",comment:"старый")
let draft = PairDraft(group,week,original)
var newer = draft
newer.room = "Альфа 5.2"; newer.comment = ""; newer.start = "9:05"
var body = newer.body(initial:draft,cancel:false); body["id"] = 1
let edit = PairOverride(body)!
let edited = PairOverride.apply([edit],to:[original],group:group,week:testDate)
assert(edited.count==1 && edited.first?.room==newer.room && edited.first?.start=="09:05" && edited.first?.comment=="")
var cancel = body; cancel["action"]="cancel"
let drop = PairOverride(cancel)!
assert(PairOverride.apply([drop],to:[original],group:group,week:testDate).isEmpty)
var classroom = original; classroom.studentGroup = group+", xyz"
assert(PairOverride.apply([drop],to:[classroom],group:"teacher:1",week:testDate).count==1)
var add = body; add["action"]="add"; add["discipline"]="Физика"; add["end_time"]="10:00"
assert(PairOverride.apply([PairOverride(add)!],to:[],group:group,week:testDate).first?.title=="Физика")
let extra = Lesson(date:"26.10.2026",start:"09:00",end:"10:20",title:"Тьюторский час",room:"",teacher:"",pairNumber:1)
func after(_ time:String,_ n:Int) -> Lesson { Lesson(date:extra.date,start:time,end:"13:00",title:"Организация мероприятий",room:"",teacher:"",pairNumber:n) }
assert(restHint(extra,after("11:00",2))=="Перерыв 10:20 – 11:00")
assert(restHint(extra,after("10:59",2))==nil && restHint(extra,after("10:59",3)) != nil)
assert(restHint(extra,after("10:10",3))==nil)
let suite = UUID().uuidString
let prefs = UserDefaults(suiteName:suite)!
assert(allowsEvent(extra,group:group,defaults:prefs))
prefs.set([extra.title],forKey:"hiddenExtras")
assert(!allowsEvent(extra,group:group,defaults:prefs))
prefs.set(false,forKey:"showExtras")
assert(allowsEvent(extra,group:"teacher:1",defaults:prefs) && allowsEvent(after("11:00",2),group:group,defaults:prefs))
prefs.removePersistentDomain(forName:suite)
assert(PairOverride.apply([],to:[extra],group:group,week:testDate).count==1)
print("Breaks and extracurricular choices passed")
let plain = try JSONEncoder().encode(snapshot)
let gzip = try PackCodec.transform(plain,limit:65536,encode:true)
let restored = try PackCodec.transform(gzip,limit:1048576,gzip:true)
assert(restored==plain)
assert((try? PackCodec.transform(gzip,limit:10,gzip:true)) == nil)
print("Signed weeks, invalid signature, groups, edit, cancel, add, shared teacher, gzip limits passed")
let zipData = try Data(contentsOf:URL(fileURLWithPath:"mock-map.zip"))
let sym = SymmetricKey(size:.bits256)
let sealed = try AES.GCM.seal(zipData,using:sym,authenticating:Data("lecturial-navi-pack-v1".utf8)).combined!
let opened = try PackCodec.decrypt(sealed,key:sym.withUnsafeBytes { Data($0) })
assert(opened == zipData)
assert((try? PackCodec.decrypt(sealed,key:Data(count:32))) == nil)
var session = CampusSession()
let oldID = session.id
assert(!session.allows(oldID))
let loginDoc = try LksHTML.parse("<html><form action='/login'></form></html>")
let dashboardDoc = try LksHTML.parse("<html><form action='/logout'></form></html>")
assert(!CampusSession.authenticated(loginDoc) && CampusSession.authenticated(dashboardDoc))
session.verify(oldID)
assert(session.allows(oldID) && !session.allows(oldID,at:Date().addingTimeInterval(301)))
session.revoke()
session.verify(oldID)
assert(!session.allows(oldID) && !session.allows(session.id))
assert(RouteRoom.key("Бета 4.1")==RouteRoom.key("b4.1"))
assert(RouteRoom.key("Альфа 5.2")==RouteRoom.key("α52"))
let window = AccessRule.Window(days:[1,2],start:"11:00",end:"13:00")
assert(window.contains(1,660) && !window.contains(1,780) && !window.contains(3,660))
print("Login, expiry, logout race, search and access windows passed")
let campus = try CampusPack(zip:opened)
print("Offline map",campus.places.count,campus.routes.rooms.count,campus.meshes.count)
let g = RouteGrid(cols:5,rows:5,res:1,x0:0,y1:5)
var grid = Data(repeating:1,count:25);grid[12]=0
let rooms = [RouteRoom(id:"a",floor:1,title:"a",x:0,y:5),RouteRoom(id:"b",floor:2,title:"b",x:4,y:1)]
let conn = RouteConnection(id:1,kind:"stair",name:"Лестница",floors:[1,2],pos:["1":[4,1],"2":[4,1]])
let data = RouteData(grid:g,floors:["1":grid,"2":grid,"3":grid],rooms:rooms,connections:[conn])
assert(CampusRouter.route(data,from:rooms[0],to:rooms[1],accessible:true)==nil)
assert(CampusRouter.route(data,from:rooms[0],to:rooms[1],accessible:false)?.meters.rounded()==12)
let closure = CampusBlock(place:rooms[0],radius:2.5,connection:nil)
let closed = campus.routingData(level:1,blocks:[closure],date:Date())!
assert(closed.floors["1"]![0]==2)
assert(CampusRouter.route(data,from:rooms[0],to:rooms[1],accessible:false,exclude:[1])==nil)
print("Interfloor route, closures and lift-only restriction passed")
'''
code+=r'''
let parts = try WeekWire.parts(snapshot)
assert(parts.count > 0 && parts.allSatisfy { $0.count <= 502 && $0[0] == 0 && $0[1] == parts.count })
let joined = parts.reduce(Data()) { $0 + $1.dropFirst(2) }
let decoded = try WeekWire.unpack(joined)
assert(decoded.payload == payload && decoded.signature == signature)
assert(WeekWire.tag(group,week,now:testDate) != WeekWire.tag(group,week,now:testDate.addingTimeInterval(86400)))
assert(WeekFormat.clock("09:90")==nil && WeekFormat.clock("25:10")==nil)
assert(!sameSubject("право","правоведение") && sameSubject("право","Право и общество"))
let dateFmt = DateFormatter(); dateFmt.dateFormat="yyyy-MM-dd HH:mm"
let jan = dateFmt.date(from:"2027-01-31 10:00")!
var plan = StudyTask(title:"test",due:jan,recurrence:"monthly")
let feb = plan.next(onOrAfter:WeekFormat.offset(jan,1))!
assert(WeekFormat.string(feb)=="2027-02-28")
plan.anchor = jan; plan.due = feb
assert(WeekFormat.string(plan.next(onOrAfter:WeekFormat.offset(feb,1))!)=="2027-03-31")
plan.noDate = true; assert(plan.next(onOrAfter:jan)==nil)
let old = Data(#"{"id":"89FC60C4-5AB6-4D14-976D-6BF0C607C813","title":"test","due":0,"completed":false}"#.utf8)
let legacy = try JSONDecoder().decode(StudyTask.self,from:old)
assert(!legacy.repeating && legacy.noDate == nil)
assert(PortRelease.version("v1.15.3") == [1,15,3,0])
assert(PortRelease.version("v1.x") == nil)
assert(PortRelease.Asset(name:"a.ipa",browser_download_url:"https://github.com/other/releases/download/v1/a.ipa",digest:nil).url == nil)
assert(PortRelease.Asset(name:"a.ipa",browser_download_url:"https://github.com/femtanyl165/Lecturial-2-IOS/releases/download/v1/a.ipa",digest:nil).url != nil)
print("Bluetooth framing, dates, subject matching, legacy, month-end, release URL passed")
'''
(scratch/'Tests.swift').write_text(code)
subprocess.run(['xcrun','swift','Tests.swift'],cwd=scratch,check=True)
