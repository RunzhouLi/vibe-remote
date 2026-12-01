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

    private var tabs: [Tab] {
        settings.selectedDeviceProfile == .xiaomiRC003 ? Tab.allCases : [.home, .settings]
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach(tabs, id: \.self) { item in
                    Button { tab = item } label: {
                        Text(item.title)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(tab == item ? .white : Palette.ink)
                            .frame(width: 96, height: 36)
                            .background(Capsule().fill(tab == item ? Palette.ink : Color.clear))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .background(Capsule().fill(Palette.line.opacity(0.6)))
            .padding(.top, 8)
            .padding(.bottom, 20)

            Group {
                switch tabs.contains(tab) ? tab : .home {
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
        .background(Palette.background)
        .onReceive(ticker) { _ in model.refreshPermissionGrants() }
    }
}
