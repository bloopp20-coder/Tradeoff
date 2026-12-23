import SwiftData
import SwiftUI

/// "Time to leave" alerts: on or off, minutes to spare, and Home (where drives start when location is off).
struct LeaveBySettings: View {
    @Environment(\.modelContext) private var context
    @AppStorage(TravelService.settingKey) private var on = true
    @AppStorage(TravelService.bufferKey) private var buffer = 10
    @State private var home = TravelService.home
    @State private var pickingHome = false

    var body: some View {
        Section {
            Toggle("Time to leave", isOn: $on)
            if on {
                Stepper("\(buffer) min to spare", value: $buffer, in: 0...60, step: 5)
                Button {
                    pickingHome = true
                } label: {
                    LabeledContent("Home") {
                        Text(home?.name ?? "Not set").foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(.primary)
                NavigationLink("Learned drive times") { DriveTimesScreen() }
            }
        } header: {
            Text("Driving")
        } footer: {
            Text("Give a task a location and Tradeoff says when to leave, with Start drive opening Waze (or Apple Maps). Drive times come from Apple Maps, which has no live traffic in Israel, so Tradeoff learns how long your drives really take: it follows your location only from Start drive until you arrive. Home is used when location is off.")
        }
        .onChange(of: on) { NotificationScheduler.reschedule(in: context) }
        .onChange(of: buffer) { NotificationScheduler.reschedule(in: context) }
        .sheet(isPresented: $pickingHome) {
            PlaceSearchSheet { place in
                TravelService.home = place
                home = place
            }
        }
    }
}
