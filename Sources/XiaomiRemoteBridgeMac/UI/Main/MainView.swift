import SwiftUI

/// The window behind the menu bar: three tabs at most.
struct MainView: View {
    @ObservedObject var model: BridgeAppModel
    @ObservedObject var settings: AppSettings
    let openSetup: () -> Void

    @State private var tab = Tab.home
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    enum Tab: CaseIterable {
        case home
        case keys
        case settings

        var symbol: String {
            switch self {
            case .home: return "house.fill"
            case .keys: return "circle.grid.cross.fill"
            case .settings: return "gearshape.fill"
            }
        }

        var title: String {
            switch self {
            case .home: return "主页"
            case .keys: return "按键"
            case .settings: return "设置"
            }
        }
    }

    init(model: BridgeAppModel, openSetup: @escaping () -> Void) {
        RemoteImageCatalog.prewarm()
        self.model = model
        settings = model.settings
        self.openSetup = openSetup
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(Tab.allCases, id: \.self) { item in
                    Button { tab = item } label: {
                        HStack(spacing: 7) {
                            Image(systemName: item.symbol)
                                .font(.system(size: 13, weight: .bold))
                            Text(item.title)
                        }
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundColor(tab == item ? Palette.background : Palette.muted)
                        .frame(width: 104, height: 38)
                        .background(Capsule().fill(tab == item ? Palette.ink : Color.clear))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .noFocusRing()
                }
            }
            .padding(4)
            .liquidGlass(tint: nil, in: Pill()) {
                Pill().fill(Palette.well).overlay(Pill().strokeBorder(Palette.line, lineWidth: 1))
            }
            .animation(.easeOut(duration: 0.15), value: tab)
            .padding(.top, 8)
            .padding(.bottom, 22)

            Group {
                switch tab {
                case .home: HomeView(model: model, openSetup: openSetup)
                case .keys: KeysView(model: model)
                case .settings: SettingsTab(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 24)
        .frame(minWidth: 720, minHeight: 640)
        .background(DesktopMaterial().ignoresSafeArea())
        .onReceive(ticker) { _ in model.refreshPermissionGrants() }
    }
}

private extension View {
    /// The tab pills show selection themselves; the system focus ring around the
    /// first pill just looks like a stray outline.
    @ViewBuilder
    func noFocusRing() -> some View {
        if #available(macOS 14.0, *) {
            focusEffectDisabled()
        } else {
            self
        }
    }
}
