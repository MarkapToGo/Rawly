import SwiftUI

struct SettingsView: View {
    @AppStorage("expirationReminder") private var reminds = false
    private var measurements: Measurements { .shared }

    var body: some View {
        Form {
            if let expiration = Provisioning.expiration {
                Section("Installation") {
                    LabeledContent("Expires", value: expiration, format: .dateTime.weekday().day().month().hour().minute())
                    Toggle("Remind me 2 days before", isOn: $reminds)
                        .onChange(of: reminds) { _, isOn in Task { if await !Provisioning.updateReminder(isOn: isOn) { reminds = false } } }
                }
            }
            if measurements.open != nil || measurements.export != nil {
                Section("Last Measurement") {
                    if let open = measurements.open { LabeledContent("Photo opened", value: text(open)) }
                    if let export = measurements.export { LabeledContent("Photo exported", value: text(export)) }
                }
            }
            IconSection()
            Section("About") {
                LabeledContent("Version", value: AppInfo.version)
            }
        }
        .formStyle(.grouped)
        .task { if reminds { _ = await Provisioning.updateReminder(isOn: true) } }
    }

    private func text(_ duration: Duration) -> String { duration.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 2))) }
}
