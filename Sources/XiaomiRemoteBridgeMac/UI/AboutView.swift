import AppKit
import SwiftUI

/// 关于 Vibe Remote: what it is, which version, where it comes from, and the
/// people it thanks.
struct AboutView: View {
    /// Sponsors thanked under 致敬 RESPECT.
    static let sponsors = ["Zihao Tian"]

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 96, height: 96)
                Text("Vibe Remote")
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .foregroundColor(Palette.ink)
                Text("版本 \(UpdatePolicy.displayVersion())")
                    .font(.system(size: 13))
                    .foregroundColor(Palette.muted)
                Text("用小米蓝牙语音遥控器驱动 Claude Code")
                    .font(.system(size: 14))
                    .foregroundColor(Palette.ink)
            }

            VStack(spacing: 10) {
                Text("致敬 RESPECT")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .tracking(1.5)
                    .foregroundColor(Palette.accent)
                ForEach(Self.sponsors, id: \.self) { name in
                    Text(name)
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .foregroundColor(Palette.ink)
                }
                Text("感谢赞助商对 Vibe Remote 的支持")
                    .font(.system(size: 13))
                    .foregroundColor(Palette.muted)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .card(tint: Palette.accent)

            VStack(spacing: 6) {
                HStack(spacing: 16) {
                    link("GitHub", "https://github.com/RunzhouLi/vibe-remote")
                    link("更新说明", "https://github.com/RunzhouLi/vibe-remote/releases")
                    link("许可证 GPL-3.0", "https://github.com/RunzhouLi/vibe-remote/blob/main/LICENSE")
                }
                Text("分叉自 Open Voice Bridge · © 2026 Vibe Remote contributors")
                    .font(.system(size: 11))
                    .foregroundColor(Palette.muted)
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 36)
        .padding(.bottom, 24)
        // Fill the whole window, so the glass is behind all of it.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WindowBackdrop().ignoresSafeArea())
        .noFocusRing()
    }

    private func link(_ title: String, _ url: String) -> some View {
        Button(title) { URL(string: url).map { NSWorkspace.shared.open($0) } }
            .buttonStyle(QuietButtonStyle())
    }
}
