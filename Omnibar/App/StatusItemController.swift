import AppKit

final class StatusItemController {
    private var item: NSStatusItem?

    func setup() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = BrandIcon.menuBarImage(pointSize: 18)
            button.image?.isTemplate = true
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleProportionallyDown
            button.image?.accessibilityDescription = "Omnibar"
            button.toolTip = "Omnibar"
        }
        let menu = NSMenu()
        menu.delegate = Target.shared
        Target.shared.populate(menu)
        item.menu = menu
        self.item = item
    }

    final class Target: NSObject, NSMenuDelegate {
        static let shared = Target()

        func menuNeedsUpdate(_ menu: NSMenu) {
            populate(menu)
        }

        func populate(_ menu: NSMenu) {
            menu.removeAllItems()
            if !PermissionsManager.shared.accessibilityTrusted {
                let permissions = NSMenuItem(
                    title: "Permissions Setup…",
                    action: #selector(showOnboarding),
                    keyEquivalent: ""
                )
                permissions.target = self
                menu.addItem(permissions)
                menu.addItem(.separator())
            } else if PermissionsManager.shared.screenRecordingNeedsRestart {
                let restart = NSMenuItem(
                    title: "Restart to Enable Thumbnails",
                    action: #selector(relaunch),
                    keyEquivalent: ""
                )
                restart.target = self
                menu.addItem(restart)
                menu.addItem(.separator())
            }
            let settings = NSMenuItem(title: "Settings…", action: #selector(settings), keyEquivalent: ",")
            settings.target = self
            menu.addItem(settings)
            let tip = NSMenuItem(title: "Tip Omnibar…", action: #selector(tip), keyEquivalent: "")
            tip.target = self
            menu.addItem(tip)
            menu.addItem(.separator())
            let quit = NSMenuItem(title: "Quit Omnibar", action: #selector(quit), keyEquivalent: "q")
            quit.target = self
            menu.addItem(quit)
        }

        @objc func showOnboarding() {
            OnboardingWindow.show()
        }

        @objc func relaunch() {
            AppRelaunch.perform()
        }

        @objc func settings() {
            SettingsWindow.show()
        }

        @objc func tip() {
            SupportLinks.openKoFi()
        }

        @objc func quit() {
            NSApp.terminate(nil)
        }
    }
}
