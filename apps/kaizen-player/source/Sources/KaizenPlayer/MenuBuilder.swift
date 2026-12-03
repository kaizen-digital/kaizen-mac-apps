import AppKit

enum MenuBuilder {
    static func build(target: AppDelegate) -> NSMenu {
        let main = NSMenu()

        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command,
                  tag: Int = 0) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = action.map { sel in
                NSStringFromSelector(sel).hasPrefix("menu") ? target as AnyObject : nil
            } ?? nil
            i.tag = tag
            return i
        }

        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            top.submenu = m
            return top
        }

        // App
        main.addItem(submenu("Kaizen Player", [
            item("About Kaizen Player", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            .separator(),
            {
                let i = item("Resume Where I Left Off", #selector(AppDelegate.menuResume(_:)))
                i.state = (UserDefaults.standard.object(forKey: "resume") as? Bool ?? true) ? .on : .off
                return i
            }(),
            .separator(),
            item("Hide Kaizen Player", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit Kaizen Player", #selector(NSApplication.terminate(_:)), "q"),
        ]))

        // File
        let recent = NSMenu(title: "Open Recent")
        recent.addItem(item("Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:))))
        let recentItem = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recentItem.submenu = recent
        main.addItem(submenu("File", [
            item("Open…", #selector(AppDelegate.menuOpen(_:)), "o"),
            item("Open Link…", #selector(AppDelegate.menuOpenURL(_:)), "u"),
            item("Add to Playlist…", #selector(AppDelegate.menuAdd(_:)), "o", [.command, .option]),
            recentItem,
            .separator(),
            item("Load Subtitle File…", #selector(AppDelegate.menuSubtitle(_:)), "l", [.command, .shift]),
            .separator(),
            item("Close", #selector(AppDelegate.menuClose(_:)), "w"),
        ]))

        // Edit (so copy/paste works in the link field)
        main.addItem(submenu("Edit", [
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ]))

        // Playback
        main.addItem(submenu("Playback", [
            item("Play / Pause", #selector(AppDelegate.menuPlay(_:))),
            item("Next", #selector(AppDelegate.menuNext(_:)), "\u{F703}"),
            item("Previous", #selector(AppDelegate.menuPrev(_:)), "\u{F702}"),
            .separator(),
            item("Forward 10 Seconds", #selector(AppDelegate.menuFwd(_:)), "\u{F703}", [.command, .option]),
            item("Back 10 Seconds", #selector(AppDelegate.menuBack(_:)), "\u{F702}", [.command, .option]),
            .separator(),
            item("Faster", #selector(AppDelegate.menuFaster(_:)), "]"),
            item("Slower", #selector(AppDelegate.menuSlower(_:)), "["),
            item("Normal Speed", #selector(AppDelegate.menuNormalSpeed(_:)), "0"),
            .separator(),
            item("A-B Loop", #selector(AppDelegate.menuLoop(_:))),
            item("Show Playlist", #selector(AppDelegate.menuPlaylist(_:)), "p", [.command, .shift]),
        ]))

        // Audio
        main.addItem(submenu("Audio", [
            item("Volume Up", #selector(AppDelegate.menuVolUp(_:)), "\u{F700}"),
            item("Volume Down", #selector(AppDelegate.menuVolDown(_:)), "\u{F701}"),
            item("Mute", #selector(AppDelegate.menuMute(_:)), "m", [.command, .shift]),
            .separator(),
            item("Equalizer…", #selector(AppDelegate.menuEQ(_:)), "e", [.command, .option]),
            item("Night Mode", #selector(AppDelegate.menuNight(_:))),
            item("Next Audio Track", #selector(AppDelegate.menuCycleAudio(_:)), "b", [.command, .shift]),
        ]))

        // Streaming
        main.addItem(submenu("Streaming", [
            item("Apple Music", #selector(AppDelegate.menuAppleMusic(_:)), "1", [.command, .option]),
            item("Spotify", #selector(AppDelegate.menuSpotify(_:)), "2", [.command, .option]),
            item("Play a Spotify or Apple Music Link…", #selector(AppDelegate.menuStreamLink(_:)), "k", [.command, .shift]),
        ]))

        // Video
        main.addItem(submenu("Video", [
            item("Enter Full Screen", #selector(AppDelegate.menuFullscreen(_:)), "f", [.command, .control]),
            item("Picture in Picture", #selector(AppDelegate.menuPiP(_:)), "p", [.command, .option]),
            item("Float on Top", #selector(AppDelegate.menuFloat(_:)), "t", [.command, .shift]),
            item("Zoom to Fill", #selector(AppDelegate.menuZoom(_:)), "z", [.command, .shift]),
            .separator(),
            item("Save Screenshot", #selector(AppDelegate.menuShot(_:)), "s", [.command, .shift]),
            item("Next Subtitle Track", #selector(AppDelegate.menuCycleSubs(_:)), "v", [.command, .shift]),
            item("Media Info", #selector(AppDelegate.menuInfo(_:)), "i"),
        ]))

        // Window
        let windowMenu = submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
        ])
        main.addItem(windowMenu)
        NSApp.windowsMenu = windowMenu.submenu

        main.addItem(submenu("Help", [
            item("Keyboard Shortcuts", #selector(AppDelegate.menuHelp(_:)), "/"),
        ]))
        return main
    }
}
