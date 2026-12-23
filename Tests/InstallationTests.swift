import Foundation

func checkDiskImageInstall() throws {
    try fixture("drag install prepares the Chrome extension without modifying browser data") { p, _ in
        let before = try chromeHashes(p)
        let source = p.library.appendingPathComponent("BundledExtension")
        try fm.copyItem(at: URL(fileURLWithPath: "Extension"), to: source)
        try fm.copyItem(at: URL(fileURLWithPath: "LICENSE"), to: source.appendingPathComponent("LICENSE"))
        let manifest = p.ext.appendingPathComponent("manifest.json")
        let script = p.ext.appendingPathComponent("bridge.js")
        let icon = p.ext.appendingPathComponent("icon.png")
        let license = source.appendingPathComponent("LICENSE")
        let licenseBytes = try Data(contentsOf: license)
        try fm.removeItem(at: license)
        try fails("incomplete bundle") { try prepareExtension(p, from: source) }
        try require(!exists(manifest), "no incomplete extension")
        try writeData(licenseBytes, to: license)
        try prepareExtension(p, from: source)
        for file in [
            "manifest.json", "bridge.js", "icon.png", "LICENSE", "popup.css", "popup.js", "popup.html",
        ] {
            try require(
                try Data(contentsOf: p.ext.appendingPathComponent(file))
                    == Data(contentsOf: source.appendingPathComponent(file)), "installed extension file")
        }
        let stamp = SeenFiles(manifest)
        try fm.removeItem(at: icon)
        try prepareExtension(p, from: source)
        try require(
            exists(icon) && stamp == SeenFiles(manifest), "repair missing resource without rewriting manifest")
        try require(try chromeHashes(p) == before && !exists(p.state), "no browser or sync changes")
        try fm.removeItem(at: script)
        try fm.createSymbolicLink(at: script, withDestinationURL: license)
        try fails("symlink") { try prepareExtension(p, from: source) }
        try require(try Data(contentsOf: license) == licenseBytes, "symlink target preserved")
    }
}
