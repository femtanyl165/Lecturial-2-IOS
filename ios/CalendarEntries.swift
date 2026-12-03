import Foundation
struct PortCalendarEntry { var key: String; var title: String; var start: Date; var end: Date; var location: String; var note: String; var allDay: Bool = false }
@MainActor enum PortCalendarEntries {
    static func plans(from: Date,to: Date) -> [PortCalendarEntry] {
        let calendar=Calendar.current
        return UpdateData.plans().filter { !$0.completed }.flatMap { plan -> [PortCalendarEntry] in
            guard plan.kind != "goal" else { return [] }
            var entries:[PortCalendarEntry]=[]
            let recurrence=plan.recurrence ?? "none"
            var date=plan.due
            for index in 0..<3660 {
                if date>to { break }
                let start = plan.allDay == true ? calendar.startOfDay(for:date) : date
                let end = plan.allDay == true ? (calendar.date(byAdding:.day,value:1,to:start) ?? start.addingTimeInterval(86400)) : start.addingTimeInterval(Double(plan.durationMinutes ?? 30)*60)
                if date>=from { entries.append(PortCalendarEntry(key:"plan-"+plan.id.uuidString+"-"+String(Int(date.timeIntervalSince1970)),title:plan.title,start:start,end:end,location:"",note:plan.note ?? "",allDay:plan.allDay ?? false)) }
                let components: [String:Calendar.Component] = ["daily":.day,"weekly":.weekOfYear,"monthly":.month,"yearly":.year]
                guard let unit=components[recurrence] else { break }
                // Calculate each occurrence from its original date, avoiding Jan 31 -> Feb 28 -> Mar 28 drift.
                let next=calendar.date(byAdding:unit,value:index+1,to:plan.due) ?? date
                if next<=date { break };date=next
            }
            return entries
        }
    }
}
