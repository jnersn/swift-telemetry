import SwiftUI

/// Standard Settings row: a toggle bound to ``Telemetry/isEnabled`` with a footnote.
/// Use it inside a `Form`/`List` section in every app.
public struct TelemetrySettingsRow: View {
    // Same key/store as `Telemetry.isEnabled` (UserDefaults.standard), so the row tracks external changes.
    @AppStorage(TelemetryCore.enabledKey) private var isOn = true

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: $isOn) {
                Text("telemetry.toggle.title", bundle: .module)
            }
            Text("telemetry.toggle.footnote", bundle: .module)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .onChange(of: isOn) { _, newValue in
            Telemetry.isEnabled = newValue
        }
    }
}

#Preview {
    Form { TelemetrySettingsRow() }
}
