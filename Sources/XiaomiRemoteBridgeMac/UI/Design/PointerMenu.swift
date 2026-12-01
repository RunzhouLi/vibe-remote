import AppKit

/// A native menu popped at the pointer. SwiftUI's `Menu` only reacts to clicks
/// on its own title, so a full-width row opens this instead.
enum PointerMenu {
    struct Item {
        let title: String
        var isOn = false
        let run: () -> Void
    }

    /// Blocks until the menu closes; the chosen item has run by then.
    static func show(_ sections: [[Item]]) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (index, section) in sections.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for item in section {
                let handler = Handler(item.run)
                let menuItem = NSMenuItem(title: item.title, action: #selector(Handler.run), keyEquivalent: "")
                menuItem.target = handler
                // NSMenuItem holds its target weakly.
                menuItem.representedObject = handler
                menuItem.state = item.isOn ? .on : .off
                menu.addItem(menuItem)
            }
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private final class Handler: NSObject {
        private let action: () -> Void

        init(_ action: @escaping () -> Void) {
            self.action = action
        }

        @objc func run() {
            action()
        }
    }
}
