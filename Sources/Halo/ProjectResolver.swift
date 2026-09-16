// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import Foundation

// Which project an edited file belongs to, for the "by project" stats. Claude Code
// files a session under the folder it was launched from, and one folder (say
// ~/claudeai) can host work on many projects — so Halo goes by what each message
// actually edits:
//  1. the nearest folder with a project marker (.git, Package.swift, *.xcodeproj,
//     __manifest__.py…), widened to its git repository — a Swift package inside an
//     app counts as the app — except Odoo modules, which stand on their own;
//  2. for a project gone from disk, the folder right under a "container" — one that
//     holds at least two projects (…/XCode/SL8AudioPlayer);
//  3. otherwise nil: the message keeps its launch folder rather than a guess.
final class ProjectResolver: @unchecked Sendable {
    static let markers = [".git", "Package.swift", "package.json", "pyproject.toml", "setup.py",
                          "Cargo.toml", "go.mod", "__manifest__.py", "composer.json", "Gemfile"]
    private let home: String
    private let fm = FileManager.default
    private let lock = NSLock()           // transcripts are parsed in parallel
    private var byDir: [String: String?] = [:]
    private var marked: [String: Bool] = [:]
    private var containers: [String: Bool] = [:]

    init(home: String = FileManager.default.homeDirectoryForCurrentUser.path) {
        self.home = home.hasSuffix("/") ? String(home.dropLast()) : home
    }

    func project(forFile path: String) -> String? {
        guard path.hasPrefix(home + "/"),
              !path.contains("/.claude/"), !path.contains("/Library/"), !path.contains("/.Trash/") else { return nil }
        let dir = (path as NSString).deletingLastPathComponent
        lock.lock(); defer { lock.unlock() }
        if let known = byDir[dir] { return known }
        let found = resolve(dir)
        byDir[dir] = found
        return found
    }

    private func resolve(_ dir: String) -> String? {
        var cur = dir
        while cur.hasPrefix(home + "/") {
            if isMarked(cur) {
                if fm.fileExists(atPath: cur + "/__manifest__.py") { return cur }
                var up = cur
                while up.hasPrefix(home + "/") {
                    if fm.fileExists(atPath: up + "/.git") { return up }
                    up = (up as NSString).deletingLastPathComponent
                }
                return cur
            }
            cur = (cur as NSString).deletingLastPathComponent
        }
        cur = dir
        while cur.hasPrefix(home + "/") {
            let parent = (cur as NSString).deletingLastPathComponent
            if parent != home, isContainer(parent) { return cur }
            cur = parent
        }
        return nil
    }

    private func isMarked(_ dir: String) -> Bool {
        if let m = marked[dir] { return m }
        var isDir: ObjCBool = false
        var m = false
        if fm.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue {
            m = Self.markers.contains { fm.fileExists(atPath: dir + "/" + $0) }
                || ((try? fm.contentsOfDirectory(atPath: dir))?.contains { $0.hasSuffix(".xcodeproj") } ?? false)
        }
        marked[dir] = m
        return m
    }

    private func isContainer(_ dir: String) -> Bool {
        if let c = containers[dir] { return c }
        var found = 0
        for kid in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where !kid.hasPrefix(".") {
            if isMarked(dir + "/" + kid) { found += 1; if found == 2 { break } }
        }
        containers[dir] = found == 2
        return found == 2
    }
}
