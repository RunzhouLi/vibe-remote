import SwiftUI

/// 「检查一下」 runs the checklist; each failed row carries its one fix.
struct DiagnosticsSection: View {
    @ObservedObject var model: BridgeAppModel
    @ObservedObject var settings: AppSettings
    @State private var checked = false

    init(model: BridgeAppModel) {
        self.model = model
        settings = model.settings
    }

    var body: some View {
        VStack(spacing: 16) {
            Button("检查一下") {
                model.refreshDiagnostics()
                checked = true
            }
            .buttonStyle(PrimaryButtonStyle())

            if checked {
                VStack(spacing: 0) {
                    ForEach(Array(model.diagnosticChecks.enumerated()), id: \.offset) { index, item in
                        if index > 0 { Divider().padding(.leading, 18) }
                        checkRow(item.0, passed: item.1)
                    }
                }
                .card()
            }

            Button("导出诊断信息") { model.exportDiagnostics() }
                .buttonStyle(QuietButtonStyle())
        }
    }

    private func checkRow(_ check: DiagnosticCheck, passed: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.system(size: 20))
                .foregroundColor(passed ? Palette.ok : Palette.broken)
            Text(check.title)
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(Palette.ink)
            Spacer()
            if !passed {
                Button(check.fixTitle(model.snapshot)) { model.fix(check) }
                    .buttonStyle(QuietButtonStyle())
            }
        }
        .padding(.horizontal, 18)
        .frame(minHeight: 56)
    }
}
