import AppKit
import SwiftUI
import Combine

// MARK: - AppSettings（全ウインドウ共有の設定ストア）

/// アプリ全体で共有する設定。**単一インスタンス**を設定ウインドウ（`SettingsView`）と
/// 各リストウインドウ（`ContentView`）の両方が `@ObservedObject` で監視する。
///
/// `@AppStorage` を別ウインドウ間で使うと、手動ホストした `NSHostingController`（設定ウインドウ）の
/// 書き込みが `ContentView` 側の `@AppStorage` 監視を発火させず**伝播しない**ことがある（実機で確認）。
/// 同一オブジェクトの `@Published` なら全 `ContentView` へ確実にライブ反映される。値は `didSet` で
/// UserDefaults に永続化する（次回起動時に復元）。
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    /// 4.0.0 で廃止した設定「フォルダのダブルクリック」の保存キー（起動時に削除するだけ）。
    /// ダブルクリックは常に展開／閉じる。新規ウインドウはコンテキストメニュー「新規ウインドウで表示」で開く。
    private static let obsoleteDoubleClickKey = "folderDoubleClickAction"
    private static let stripeKey = "listBackgroundStripe"
    private static let kindMismatchRedTextKey = "kindMismatchRedText"
    private static let showStatusBarKey = "showStatusBar"
    private static let detectPhotoshopVersionKey = "detectPhotoshopVersion"
    private static let autoAdjustColumnWidthsKey = "autoAdjustColumnWidths"
    private static let showVersionColumnKey = "showVersionColumn"
    private static let versionDetailKey = "versionDetail"
    private static let quitWhenAllWindowsClosedKey = "quitWhenAllWindowsClosed"

    /// ウインドウがすべて閉じたら終了するか（既定 true＝従来の動作。2026-12-05 追加）。
    /// `AppDelegate.applicationShouldTerminateAfterLastWindowClosed` がこの値を返す。
    @Published var quitWhenAllWindowsClosed: Bool {
        didSet { UserDefaults.standard.set(quitWhenAllWindowsClosed, forKey: Self.quitWhenAllWindowsClosedKey) }
    }

    /// 「バージョン」列を表示するか（既定 false。4.0.0 で File List Print に改名し、ニッチな機能として設定の中に移した）。
    /// 全ウインドウ共通。各 `ContentView` が監視して `FileListModel.setShowVersion` へ流す。
    @Published var showVersionColumn: Bool {
        didSet { UserDefaults.standard.set(showVersionColumn, forKey: Self.showVersionColumnKey) }
    }
    /// バージョン取得の精度（詳細=xref / 簡易=ヘッダのみ。既定 .full）。全ウインドウ共通。
    /// 光学ディスク・ネットワークのウインドウは開いたときだけ自動で簡易になる（`FileListModel` 側）。
    @Published var versionDetail: VersionDetail {
        didSet { UserDefaults.standard.set(versionDetail.rawValue, forKey: Self.versionDetailKey) }
    }

    /// ウインドウ下部のステータスバー（項目数・アプリ別ドット集計）を表示するか（既定 true＝Finder 同様）。
    /// 全ウインドウ共通。「表示」メニューのトグルで切り替え、終了後も保持する。
    @Published var showStatusBar: Bool {
        didSet { UserDefaults.standard.set(showStatusBar, forKey: Self.showStatusBarKey) }
    }
    @Published var listBackgroundStripe: Bool {
        didSet { UserDefaults.standard.set(listBackgroundStripe, forKey: Self.stripeKey) }
    }
    /// 拡張子偽装の行で、種類名も赤文字にするか（既定 true）。
    /// ON（既定）＝先頭の警告記号 ⚠ ＋種類名の両方を赤／OFF＝⚠ だけ赤・種類名は通常色。
    @Published var kindMismatchRedText: Bool {
        didSet { UserDefaults.standard.set(kindMismatchRedText, forKey: Self.kindMismatchRedTextKey) }
    }
    /// Photoshop ネイティブ版（PSD/PSB の cinf・編集機能保持PDF の埋め込み cinf）を検出するか（既定 true＝ON）。
    /// cinf 走査は重い（PSD は最悪 Layer&Mask 全走査、編集PDF は inflate）ため既定で省く。種類判定は常に行う。
    /// ※ fast モードでは本設定に関わらず常にスキップ（実効判定は ContentView 側で `full かつ ON` に合成）。
    /// 切替時は全ウインドウの取得済みリストを再取得して即時反映する（`AppDelegate.refetchVersionsAllWindows`）。
    @Published var detectPhotoshopVersion: Bool {
        didSet {
            UserDefaults.standard.set(detectPhotoshopVersion, forKey: Self.detectPhotoshopVersionKey)
            AppDelegate.shared?.refetchVersionsAllWindows()
        }
    }

    /// 列幅を自動的に調整するか（既定 true）。ON の間はリストの内容が変わるたび（読み込み・展開/折りたたみ・
    /// バージョン取得の進行）に「列幅を調整」を自動で実行する。ツールバーの［列幅を調整］ボタンは本設定に関わらず常に表示（2026-12-01）。
    /// ※バージョン列の表示切替時の調整は本設定に関わらず常に行う。
    @Published var autoAdjustColumnWidths: Bool {
        didSet { UserDefaults.standard.set(autoAdjustColumnWidths, forKey: Self.autoAdjustColumnWidthsKey) }
    }

    private init() {
        UserDefaults.standard.removeObject(forKey: Self.obsoleteDoubleClickKey)
        // 未設定（初回起動）は true＝既定 ON（従来どおり最後のウインドウを閉じると終了）。
        quitWhenAllWindowsClosed = (UserDefaults.standard.object(forKey: Self.quitWhenAllWindowsClosedKey) as? Bool) ?? true
        listBackgroundStripe = UserDefaults.standard.bool(forKey: Self.stripeKey)   // 未設定は false（既定 OFF）
        // 未設定（初回起動）は true＝既定で種類名も赤。object(forKey:) が nil のときだけ既定 true を採る。
        kindMismatchRedText = (UserDefaults.standard.object(forKey: Self.kindMismatchRedTextKey) as? Bool) ?? true
        // 未設定（初回起動）は true＝既定で表示。object(forKey:) が nil のときだけ既定 true を採る。
        showStatusBar = (UserDefaults.standard.object(forKey: Self.showStatusBarKey) as? Bool) ?? true
        // 未設定（初回起動）は true＝既定 ON。object(forKey:) が nil のときだけ既定 true を採る。
        detectPhotoshopVersion = (UserDefaults.standard.object(forKey: Self.detectPhotoshopVersionKey) as? Bool) ?? true
        // 未設定（初回起動）は true＝既定 ON。
        autoAdjustColumnWidths = (UserDefaults.standard.object(forKey: Self.autoAdjustColumnWidthsKey) as? Bool) ?? true
        // 未設定（初回起動）は false＝既定 OFF（バージョン列は使う人だけがオンにする）。
        showVersionColumn = UserDefaults.standard.bool(forKey: Self.showVersionColumnKey)
        versionDetail = VersionDetail(
            rawValue: UserDefaults.standard.string(forKey: Self.versionDetailKey) ?? "") ?? .full
    }
}

// MARK: - SettingsView（設定ウィンドウの中身）

/// 設定ウィンドウの内容。共有 `AppSettings` 直結で即時反映する（OK/キャンセルは設けない＝macOS の設定標準）。
/// システム設定と同じ見た目（`Form` ＋ `.grouped` の角丸グループ・右端スイッチ）にする（2026-11-20）。
/// 2026-12-01（4.0.0）：ツールバーのタブ「リスト」「バージョン」に分けた（`SettingsWindowController`）。
/// 補足文（2つ目の `Text`）はすべて外した。

/// タブ「一般」：アプリ全体の動作（2026-12-05 追加）
struct GeneralSettingsView: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section("General") {
                // ウインドウがすべて閉じたら終了する（既定 ON）
                Toggle("Quit when all windows are closed", isOn: $settings.quitWhenAllWindowsClosed)
            }
        }
        .settingsFormStyle()
    }
}

/// タブ「リスト」：リストの操作と見た目
struct ListSettingsView: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section("List") {
                // 列幅を自動的に調整する（既定 ON。ツールバーの［列幅を調整］ボタンは ON/OFF に関わらず表示）
                Toggle("Adjust column widths automatically", isOn: $settings.autoAdjustColumnWidths)

                // リストの背景をストライプにする
                Toggle("Stripe list background", isOn: $settings.listBackgroundStripe)
            }
        }
        .settingsFormStyle()
    }
}

/// タブ「バージョン」：Adobe 書類の作成バージョン（バージョン列）
struct VersionSettingsView: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section("Adobe Document Version") {
                // バージョン列を表示する（既定 OFF。ツールバー・メニューには出さず、ここだけで切り替える）
                Toggle("Show Version Column", isOn: $settings.showVersionColumn)

                // バージョンの精度（詳細＝x.x.x／簡易＝x.x）
                Picker("Version Detail", selection: $settings.versionDetail) {
                    Text("Detailed (x.x.x)").tag(VersionDetail.full)
                    Text("Simple (x.x)").tag(VersionDetail.fast)
                }
                .pickerStyle(.radioGroup)
                .disabled(!settings.showVersionColumn)

                // Photoshop ネイティブ版（PSD/PSB・編集機能保持PDF）を検出する（既定 ON）
                Toggle("Detect Photoshop version", isOn: $settings.detectPhotoshopVersion)
                    .disabled(!settings.showVersionColumn)

                // 拡張子偽装・非Ai/PsのEPSで種類名も赤文字にする（種類の差し替えはバージョン列の表示中だけ）
                Toggle("Show kind in red for disguised extensions", isOn: $settings.kindMismatchRedText)
                    .disabled(!settings.showVersionColumn)
            }
        }
        .settingsFormStyle()
    }
}

private extension View {
    /// 設定の各タブ共通の見た目（幅は固定・高さは内容に合わせる）
    func settingsFormStyle() -> some View {
        self
            .formStyle(.grouped)
            .toggleStyle(.switch)
            .frame(width: 460)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - SettingsTabViewController

/// 設定ウインドウのタブ。選ばれたタブの番号を UserDefaults に保存し、次に開いたときに同じタブを選ぶ。
/// 復元のための選び直しで保存が走らないよう、`startSavingSelection()` を呼ぶまでは保存しない。
final class SettingsTabViewController: NSTabViewController {
    static let selectedTabKey = "settingsSelectedTab"
    private var savesSelection = false

    func startSavingSelection() { savesSelection = true }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        guard savesSelection else { return }
        UserDefaults.standard.set(selectedTabViewItemIndex, forKey: Self.selectedTabKey)
    }
}

// MARK: - SettingsWindowController

/// 設定ウィンドウを表示する。Help と同じく `AppDelegate` が保持し、
/// アプリメニュー「設定…」と Dock メニュー「設定…」の両方から `openSettings()` 経由で開く。
/// macOS 標準の設定ウインドウと同じく、ツールバーのタブ（`NSTabViewController` の `.toolbar` スタイル）で
/// 「一般」「リスト」「バージョン」を切り替える。各タブの中身は SwiftUI を `NSHostingController` で載せる。
/// ウインドウの大きさはタブの内容に合わせて変わる（タイトルは選択中のタブ名）。
final class SettingsWindowController: NSObject, NSWindowDelegate {

    private var window: NSWindow?

    /// ウインドウの左上の位置（スクリーン座標）を保存するキー。大きさはタブの内容で決まるので位置だけ覚える。
    private static let topLeftKey = "settingsWindowTopLeft"

    func show() {
        // すでに表示中なら前面に出すだけ
        if let existing = window, existing.isVisible {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let tabs = SettingsTabViewController()
        tabs.tabStyle = .toolbar
        tabs.addTabViewItem(Self.makeTab(GeneralSettingsView(),
                                         label: String(localized: "General"), symbol: "gearshape"))
        tabs.addTabViewItem(Self.makeTab(ListSettingsView(),
                                         label: String(localized: "List"), symbol: "list.bullet"))
        tabs.addTabViewItem(Self.makeTab(VersionSettingsView(),
                                         label: String(localized: "Version"), symbol: "plus.circle"))

        // 前回閉じたときに選んでいたタブを選び直す（ウインドウは閉じるたびに作り直すため、UserDefaults に保存して復元する）
        let saved = UserDefaults.standard.integer(forKey: SettingsTabViewController.selectedTabKey)
        if tabs.tabViewItems.indices.contains(saved) {
            tabs.selectedTabViewItemIndex = saved
        }
        tabs.startSavingSelection()

        let win = NSWindow(contentViewController: tabs)
        win.styleMask = [.titled, .closable]                 // リサイズ不可・最小化不可
        win.toolbarStyle = .preference                       // 設定ウインドウ標準（アイコンの下にラベル・中央寄せ）
        win.isReleasedWhenClosed = false
        win.delegate = self
        placeWindow(win)

        window = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    // MARK: 位置の記憶

    /// 前回の位置（左上）に置く。保存が無いとき、または今の画面構成でタイトルバーが
    /// どの画面にも入らないとき（外部ディスプレイを外した等）は中央に置く。
    private func placeWindow(_ win: NSWindow) {
        guard let str = UserDefaults.standard.string(forKey: Self.topLeftKey) else {
            win.center()
            return
        }
        let topLeft = NSPointFromString(str)
        win.setFrameTopLeftPoint(topLeft)
        // タイトルバー付近（左上から下へ 20pt・幅いっぱい）がいずれかの画面の表示域に入っているか
        let titleBar = NSRect(x: win.frame.minX, y: win.frame.maxY - 20, width: win.frame.width, height: 20)
        let visible = NSScreen.screens.contains { $0.visibleFrame.intersects(titleBar) }
        if !visible { win.center() }
    }

    private func saveTopLeft(of win: NSWindow) {
        let topLeft = NSPoint(x: win.frame.minX, y: win.frame.maxY)
        UserDefaults.standard.set(NSStringFromPoint(topLeft), forKey: Self.topLeftKey)
    }

    func windowDidMove(_ notification: Notification) {
        if let win = notification.object as? NSWindow { saveTopLeft(of: win) }
    }

    func windowWillClose(_ notification: Notification) {
        if let win = notification.object as? NSWindow { saveTopLeft(of: win) }
    }

    private static func makeTab<V: View>(_ view: V, label: String, symbol: String) -> NSTabViewItem {
        let hosting = NSHostingController(rootView: view)
        // タブ切り替えでウインドウを内容の大きさに合わせる（fittingSize＝従来の単一ウインドウと同じ大きさ）。
        hosting.preferredContentSize = hosting.view.fittingSize
        hosting.title = label                                // ウインドウのタイトル＝選択中のタブ名（標準の設定ウインドウと同じ）
        let item = NSTabViewItem(viewController: hosting)
        item.label = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        return item
    }
}
