import Foundation
struct PortCalendarEntry { var key: String; var title: String; var start: Date; var end: Date; var location: String; var note: String; var allDay: Bool = false }
@MainActor enum PortCalendarEntries {
    static func plans(from: Date,to: Date) -> [PortCalendarEntry] {
        let calendar=Calendar.current
        return UpdateData.plans().filter { !$0.completed }.flatMap { plan -> [PortCalendarEntry] in
            guard plan.kind != "goal" else { return [] }
            var entries:[PortCalendarEntry]=[]
            guard var date = plan.next(onOrAfter:from) else { return [] }
            for _ in 0..<3660 {
                if date > to { break }
                let start = plan.dayOnly ? calendar.startOfDay(for:date) : date
                let end = plan.finish(start)
                if end > from { entries.append(PortCalendarEntry(key:"plan-"+plan.id.uuidString+"-"+String(Int(date.timeIntervalSince1970)),title:plan.title,start:start,end:end,location:"",note:plan.note ?? "",allDay:plan.dayOnly)) }
                guard plan.repeating, let next = plan.next(onOrAfter:WeekFormat.offset(date,1)), next > date else { break }
                date = next
            }
            return entries
        }
    }
}
