//
// ウインドウのタイトル（標準のタイトルバー）を、表示中のフォルダに合わせる
//
// 4.0.0（2026-12-01）：File List Print に改名し、一般的な macOS アプリの UI にした。
// ・タイトル：フォルダ名＋標準のプロキシアイコン（representedURL）。⌘クリックでパスのメニュー、ドラッグも可
// ・ツールバー：SwiftUI 標準の .toolbar（ContentView）。［すべて展開］［すべて閉じる］（［列幅を調整］）［プリント］
// ・バージョン列のスイッチ／詳細｜簡易：ツールバーには出さず、設定ウインドウへ移した
// 経緯：3.2.0 以前の NSToolbar はスイッチ等の独自部品が macOS 26/27 で崩れた。3.3.0 はタイトルバー下の
// 「ボタンバー」にしたが、標準のボタンだけならツールバーに置いても崩れないため、標準のツールバーへ戻した。
//

import SwiftUI
import AppKit

// MARK: - WindowTitleConfigurator (NSViewRepresentable)

/// ウインドウのタイトルとプロキシアイコンを、表示中のフォルダに合わせる。
/// `WindowSizeMatcher` と同じく、不可視の補助ビューを `background` に置いて使う。
struct WindowTitleConfigurator: NSViewRepresentable {
    /// タイトルに出すルートフォルダ（未ドロップ、またはファイル等のフラット表示なら nil）
    let folderURL: URL?
    /// ファイル等のフラット表示か（true のときタイトルを「ファイル一覧」にする）
    let isFlatList: Bool

    func makeNSView(context: Context) -> NSView {
        let view = TitleHostView()
        view.folderURL = folderURL
        view.isFlatList = isFlatList
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? TitleHostView else { return }
        view.folderURL = folderURL
        view.isFlatList = isFlatList
        view.apply()
    }
}

// MARK: - TitleHostView

/// ウインドウに載った時点と値が変わった時点で、タイトルを反映する不可視ビュー。
final class TitleHostView: NSView {
    var folderURL: URL?
    var isFlatList = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        apply()
    }

    func apply() {
        guard let window else { return }
        window.titleVisibility = .visible
        if let url = folderURL {
            window.title = FileManager.default.displayName(atPath: url.path)
            // 標準のプロキシアイコン（⌘クリックでパスのメニュー＝Finder と同じ）
            if window.representedURL != url { window.representedURL = url }
        } else {
            window.representedURL = nil
            // ファイル等のフラット表示は単一の親が無いので「ファイル一覧」。空のウインドウはアプリ名。
            window.title = isFlatList
                ? String(localized: "File List")
                : (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                   ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "")
        }
    }
}
