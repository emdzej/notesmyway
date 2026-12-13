//
//  ReadingPositions.swift
//  NmwUI
//
//  Where each note was scrolled to when it was last open (setting-driven, off by default). Kept on this
//  device, in the app's settings: a position isn't part of the notebook, and shouldn't sync or show up in git.
//

import Foundation

enum ReadingPositions {
    static let settingKey = "nmw.remembersReadingPosition"
    private static let storeKey = "nmw.readingPositions"
    private static let limit = 300

    private struct Entry: Codable { var path: String; var character: Int }

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: settingKey) }

    /// The UTF-16 offset of the line that was at the top, or nil when none is stored.
    static func position(for url: URL) -> Int? {
        entries().first { $0.path == url.path }?.character
    }

    /// Stores `character` for `url`; the top of the note (or nil) forgets the entry. Newest entries last.
    static func set(_ character: Int?, for url: URL) {
        var all = entries().filter { $0.path != url.path }
        if let character, character > 0 { all.append(Entry(path: url.path, character: character)) }
        if all.count > limit { all.removeFirst(all.count - limit) }
        UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: storeKey)
    }

    private static func entries() -> [Entry] {
        guard let data = UserDefaults.standard.data(forKey: storeKey) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }
}
