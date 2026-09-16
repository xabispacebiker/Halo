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
// Claude's desktop app runs sessions in git worktrees with generated names
// (…/helpdesk/sweet-hopper-04b2a6), which say nothing about the project: a path in
// one is first read as the same path in the repository its `.git` file points to.
final class ProjectResolver: @unchecked Sendable {
    static let markers = [".git", "Package.swift", "package.json", "pyproject.toml", "setup.py",
                          "Cargo.toml", "go.mod", "__manifest__.py", "composer.json", "Gemfile"]
    private let home: String
    private let fm = FileManager.default
    private let lock = NSLock()           // transcripts are parsed in parallel
    private var byDir: [String: String?] = [:]
    private var marked: [String: Bool] = [:]
    private var containers: [String: Bool] = [:]
    private var worktreeParents: [String: String?] = [:]   // folder of worktrees → their repository

    init(home: String = FileManager.default.homeDirectoryForCurrentUser.path) {
        self.home = home.hasSuffix("/") ? String(home.dropLast()) : home
    }

    func project(forFile path: String) -> String? {
        guard path.hasPrefix(home + "/"),
              !path.contains("/.claude/"), !path.contains("/Library/"), !path.contains("/.Trash/") else { return nil }
        let dir = (path as NSString).deletingLastPathComponent
        lock.lock(); defer { lock.unlock() }
        if let known = byDir[dir] { return known }
        let mapped = unworktree(dir)
        let found = mapped.folder ?? resolve(mapped.dir)
        byDir[dir] = found
        return found
    }

    // `dir` as the same folder in the main repository when it's inside a worktree.
    // A worktree that's gone can still be mapped through a sibling that isn't; if
    // none is left, `folder` is the folder that held it — readable, if coarser.
    private func unworktree(_ dir: String) -> (dir: String, folder: String?) {
        var cur = dir
        while cur.hasPrefix(home + "/") {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: cur + "/.git", isDirectory: &isDir) {
                if !isDir.boolValue, let main = Self.mainRepo(gitFile: cur + "/.git") {
                    return (main + String(dir.dropFirst(cur.count)), nil)
                }
                return (dir, nil)
            }
            cur = (cur as NSString).deletingLastPathComponent
        }
        let parts = dir.components(separatedBy: "/")
        if let i = parts.lastIndex(where: { Self.isGeneratedName($0) }) {
            let tree = parts[...i].joined(separator: "/")
            if !fm.fileExists(atPath: tree) {
                let parent = parts[..<i].joined(separator: "/")
                if let main = mainRepo(ofWorktreesIn: parent) { return (main + String(dir.dropFirst(tree.count)), nil) }
                return (dir, parent)
            }
        }
        return (dir, nil)
    }

    // "gitdir: /repo/.git/worktrees/name" → "/repo". Submodules and plain repos → nil.
    private static func mainRepo(gitFile: String) -> String? {
        guard let text = try? String(contentsOfFile: gitFile, encoding: .utf8),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }),
              let r = line.range(of: "/.git/worktrees/") else { return nil }
        return String(line[line.index(line.startIndex, offsetBy: 7)..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
    }

    private func mainRepo(ofWorktreesIn parent: String) -> String? {
        if let known = worktreeParents[parent] { return known }
        var main: String?
        for kid in (try? fm.contentsOfDirectory(atPath: parent)) ?? [] where Self.isGeneratedName(kid) {
            if let m = Self.mainRepo(gitFile: parent + "/" + kid + "/.git") { main = m; break }
        }
        worktreeParents[parent] = main
        return main
    }

    // Claude's generated worktree names: two lowercase words and a 6-character hex
    // tag with at least one digit, like "sweet-hopper-04b2a6".
    static func isGeneratedName<S: StringProtocol>(_ s: S) -> Bool {
        let p = s.split(separator: "-", omittingEmptySubsequences: false)
        guard p.count == 3, !p[0].isEmpty, !p[1].isEmpty, p[2].count == 6 else { return false }
        return p[0].allSatisfy { $0.isLowercase } && p[1].allSatisfy { $0.isLowercase }
            && p[2].allSatisfy { $0.isNumber || ("a"..."f").contains($0) } && p[2].contains { $0.isNumber }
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

// A project is a real path when its edits named it (see ProjectResolver): show its
// folder. Otherwise it's the launch folder under ~/.claude/projects, which encodes
// the cwd ("/" → "-"): show a readable tail — without "Users/<user>", and without a
// worktree's generated name ("…-debian-odoo-pos-peaceful-lalande-2b67da" → "debian-odoo-pos").
func prettyProjectName(_ raw: String) -> String {
    if raw.hasPrefix("/") { return (raw as NSString).lastPathComponent }
    var parts = raw.split(separator: "-").map(String.init).filter { !$0.isEmpty }
    if parts.first == "Users" { parts.removeFirst(); if !parts.isEmpty { parts.removeFirst() } }
    if parts.count > 3, ProjectResolver.isGeneratedName(parts.suffix(3).joined(separator: "-")) { parts.removeLast(3) }
    return parts.isEmpty ? raw : parts.suffix(3).joined(separator: "-")
}
