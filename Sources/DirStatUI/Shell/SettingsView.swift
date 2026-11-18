import SwiftUI

/// The Settings window (Command-Comma). Minimal for now: size units, applied live everywhere
/// (P1-52). Milestone 15 completes it.
public struct SettingsView: View {
    @Environment(AppState.self) private var app

    public init() {}

    public var body: some View {
        @Bindable var prefs = app.preferences
        Form {
            Section {
                Picker("Size units:", selection: $prefs.units) {
                    ForEach(SizeUnits.allCases) { u in
                        Text(u.title).tag(u)
                    }
                }
                .pickerStyle(.radioGroup)
                Text(example)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .padding(.leading, 2)
            }
        }
        .formStyle(.columns)
        .padding(24)
        .frame(width: 460)
    }

    private var example: String {
        let f = app.formatter
        return "A 1,500,000,000-byte file shows as \(f.string(1_500_000_000))."
    }
}
