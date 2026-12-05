//
// 印刷プレビュー（2026-12-02 追加）
//
// - ウインドウの表示を「リスト表示」と「プレビュー」で切り替える（`FileListModel.viewMode`）。
// - プレビューは、印刷と同じ `PrintLayoutView` を PDF にして PDFKit の `PDFView` で表示する
//   （＝印刷結果とずれない。プレビュー用の別の描画は持たない）。
// - 用紙・向き・列（変更日／サイズ／色ドット／折り返し）・マージンは `PrintPageSettings` に持ち、
//   アプリを終了しても覚えておく。［プリント］のダイアログにも引き継ぐ。
//

import SwiftUI
import AppKit
import Combine
import PDFKit

// MARK: - PaperChoice

/// プレビューで選べる用紙（縦向きの寸法、pt）。
enum PaperChoice: String, CaseIterable, Identifiable {
    case a3, a4, a5, b4, b5, letter, legal, tabloid

    var id: String { rawValue }

    /// 表示名（用紙の規格名なので訳さない）
    var title: String {
        switch self {
        case .a3: return "A3"
        case .a4: return "A4"
        case .a5: return "A5"
        case .b4: return "B4 (JIS)"
        case .b5: return "B5 (JIS)"
        case .letter: return "Letter"
        case .legal: return "Legal"
        case .tabloid: return "Tabloid"
        }
    }

    /// 縦向きの寸法（pt）
    var portraitSize: NSSize {
        func mm(_ w: CGFloat, _ h: CGFloat) -> NSSize { NSSize(width: w * 72 / 25.4, height: h * 72 / 25.4) }
        switch self {
        case .a3: return mm(297, 420)
        case .a4: return mm(210, 297)
        case .a5: return mm(148, 210)
        case .b4: return mm(257, 364)
        case .b5: return mm(182, 257)
        case .letter: return NSSize(width: 612, height: 792)
        case .legal: return NSSize(width: 612, height: 1008)
        case .tabloid: return NSSize(width: 792, height: 1224)
        }
    }

    /// 用紙の寸法（向きは問わない）に一致するものを返す（±2pt）。
    static func matching(_ size: NSSize) -> PaperChoice? {
        let short = min(size.width, size.height), long = max(size.width, size.height)
        return allCases.first {
            abs($0.portraitSize.width - short) < 2 && abs($0.portraitSize.height - long) < 2
        }
    }
}

// MARK: - PrintPageSettings

/// 印刷とプレビューで共有する用紙・向き・マージン・列の設定（全ウインドウ共通・終了後も保持）。
/// 列の4項目は `PrintColumnOptions` と同じ UserDefaults のキーを使う（印刷パネルのアクセサリで
/// 変えたときは、ダイアログを閉じたあと `reloadColumnOptions()` で読み直す）。
@MainActor
final class PrintPageSettings: ObservableObject {
    static let shared = PrintPageSettings()

    private static let paperKey = "printPaper"
    private static let printerKey = "printPrinterName"
    private static let landscapeKey = "printLandscape"
    private static let scaleKey = "printScale"
    private static let marginTopKey = "printMarginTopMM"
    private static let marginLeftKey = "printMarginLeftMM"
    private static let marginRightKey = "printMarginRightMM"
    private static let pageNumberGapKey = "printPageNumberGapMM"
    private static let pageNumberBottomKey = "printPageNumberBottomMM"
    // PrintColumnOptions と同じキー
    private static let showDateKey = "printShowDate"
    private static let showSizeKey = "printShowSize"
    private static let wrapKey     = "printWrapText"
    private static let showDotsKey = "printShowColorDots"

    /// マージンの初期値（mm。2026-12-03 ユーザー指定）
    enum Default {
        static let top: Double = 12
        static let left: Double = 10
        static let right: Double = 10
        static let pageNumberGap: Double = 5
        static let pageNumberBottom: Double = 8
    }
    /// 入力できるマージンの範囲（mm）
    static let marginRange: ClosedRange<Double> = 0...50
    /// 拡大縮小の範囲（1 = 100%）
    nonisolated static let scaleRange: ClosedRange<Double> = 0.5...2

    /// 拡大縮小を範囲に収め、1%単位に丸める（不正な値は100%）
    nonisolated static func clampedScale(_ v: Double) -> Double {
        guard v.isFinite, v > 0 else { return 1 }
        return min(max((v * 100).rounded() / 100, scaleRange.lowerBound), scaleRange.upperBound)
    }

    /// 使うプリンタの名前（nil＝システムの既定のプリンタ。2026-12-02）。印刷できない範囲はプリンタで違う。
    @Published var printerName: String? {
        didSet {
            if let printerName { save(printerName, Self.printerKey) }
            else { UserDefaults.standard.removeObject(forKey: Self.printerKey) }
            refreshUnprintable()
        }
    }
    @Published var paper: PaperChoice { didSet { save(paper.rawValue, Self.paperKey); refreshUnprintable() } }
    @Published var landscape: Bool { didSet { save(landscape, Self.landscapeKey); refreshUnprintable() } }
    /// 全体の拡大縮小（1 = 100%。「ページ設定…」と印刷ダイアログで変える。マージンには掛けない。2026-12-03）
    @Published var scale: Double { didSet { save(scale, Self.scaleKey) } }
    /// 今のプリンタ・用紙・向きで印刷できない端の幅（mm）。分からないとき（プリンタが無い等）は nil。
    @Published private(set) var unprintable: EdgeMM?
    @Published var marginTop: Double { didSet { save(marginTop, Self.marginTopKey) } }
    @Published var marginLeft: Double { didSet { save(marginLeft, Self.marginLeftKey) } }
    @Published var marginRight: Double { didSet { save(marginRight, Self.marginRightKey) } }
    /// リストとページ番号の間隔（最低の間隔。ページ番号の位置は固定）
    @Published var pageNumberGap: Double { didSet { save(pageNumberGap, Self.pageNumberGapKey) } }
    /// ページ番号の下（＝下マージン）
    @Published var pageNumberBottom: Double { didSet { save(pageNumberBottom, Self.pageNumberBottomKey) } }
    @Published var showDate: Bool { didSet { save(showDate, Self.showDateKey) } }
    @Published var showSize: Bool { didSet { save(showSize, Self.showSizeKey) } }
    @Published var showDots: Bool { didSet { save(showDots, Self.showDotsKey) } }
    @Published var wrap: Bool { didSet { save(wrap, Self.wrapKey) } }

    private init() {
        let ud = UserDefaults.standard
        func double(_ key: String, _ def: Double) -> Double {
            guard let v = ud.object(forKey: key) as? Double, v.isFinite else { return def }
            return min(max(v, Self.marginRange.lowerBound), Self.marginRange.upperBound)
        }
        printerName = ud.string(forKey: Self.printerKey)
        if let raw = ud.string(forKey: Self.paperKey), let p = PaperChoice(rawValue: raw) {
            paper = p
        } else {
            // 初回はシステムの既定の用紙（日本なら A4）。一覧に無ければ A4。
            paper = PaperChoice.matching(NSPrintInfo.shared.paperSize) ?? .a4
        }
        landscape = ud.bool(forKey: Self.landscapeKey)
        scale = Self.clampedScale((ud.object(forKey: Self.scaleKey) as? Double) ?? 1)
        marginTop = double(Self.marginTopKey, Default.top)
        marginLeft = double(Self.marginLeftKey, Default.left)
        marginRight = double(Self.marginRightKey, Default.right)
        pageNumberGap = double(Self.pageNumberGapKey, Default.pageNumberGap)
        pageNumberBottom = double(Self.pageNumberBottomKey, Default.pageNumberBottom)
        showDate = (ud.object(forKey: Self.showDateKey) as? Bool) ?? true
        showSize = (ud.object(forKey: Self.showSizeKey) as? Bool) ?? true
        wrap     = (ud.object(forKey: Self.wrapKey)     as? Bool) ?? false
        showDots = (ud.object(forKey: Self.showDotsKey) as? Bool) ?? false
        refreshUnprintable()
    }

    /// 上下左右の幅（mm）
    struct EdgeMM: Equatable {
        var top: Double, left: Double, bottom: Double, right: Double
    }

    /// 選べるプリンタの名前（システムに登録されている順）
    var availablePrinterNames: [String] { NSPrinter.printerNames }

    /// 今使うプリンタ（選んだものが無くなっていたら既定のプリンタ）
    var effectivePrinter: NSPrinter? {
        if let printerName, let p = NSPrinter(name: printerName) { return p }
        return NSPrintInfo.defaultPrinter
    }

    /// プリンタ・用紙・向きだけを入れた NSPrintInfo（マージンはまだ入れない）
    private func basePrintInfo() -> NSPrintInfo {
        let printInfo = NSPrintInfo()
        if let printer = effectivePrinter { printInfo.printer = printer }
        printInfo.paperSize = paper.portraitSize
        printInfo.orientation = landscape ? .landscape : .portrait
        return printInfo
    }

    /// プリンタが印刷できない端の幅（pt）。値が不正（負・NaN・用紙をはみ出す）なら nil。
    private static func hardwareInsets(of printInfo: NSPrintInfo) -> (top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat)? {
        let paperSize = printInfo.paperSize
        let imageable = printInfo.imageablePageBounds  // 原点は用紙左下
        let left = imageable.minX, bottom = imageable.minY
        let right = paperSize.width - imageable.maxX
        let top = paperSize.height - imageable.maxY
        let valid = [left, right, top, bottom].allSatisfy { $0.isFinite && $0 >= 0 }
            && (left + right) < paperSize.width
            && (top + bottom) < paperSize.height
        return valid ? (top, left, bottom, right) : nil
    }

    private func refreshUnprintable() {
        let value: EdgeMM?
        if effectivePrinter != nil, let hw = Self.hardwareInsets(of: basePrintInfo()) {
            func mm(_ pt: CGFloat) -> Double { Double(pt) * 25.4 / 72 }
            value = EdgeMM(top: mm(hw.top), left: mm(hw.left), bottom: mm(hw.bottom), right: mm(hw.right))
        } else {
            value = nil
        }
        if unprintable != value { unprintable = value }
    }

    private func save(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }

    /// マージンを初期値に戻す
    func resetMargins() {
        marginTop = Default.top
        marginLeft = Default.left
        marginRight = Default.right
        pageNumberGap = Default.pageNumberGap
        pageNumberBottom = Default.pageNumberBottom
    }

    var marginsAreDefault: Bool {
        marginTop == Default.top && marginLeft == Default.left && marginRight == Default.right
            && pageNumberGap == Default.pageNumberGap && pageNumberBottom == Default.pageNumberBottom
    }

    /// 印刷パネルのアクセサリで変わった列の設定を読み直す（変わったものだけ書く）
    func reloadColumnOptions() {
        let o = PrintColumnOptions()
        if showDate != o.showDate { showDate = o.showDate }
        if showSize != o.showSize { showSize = o.showSize }
        if showDots != o.showDots { showDots = o.showDots }
        if wrap != o.wrap { wrap = o.wrap }
    }

    /// 印刷ダイアログ・ページ設定で選び直したプリンタ・用紙・向き・拡大縮小を覚える
    /// （一覧に無い用紙なら用紙は変えない。ページ設定の「すべてのプリンタ」は登録されたプリンタでは
    /// ないので、プリンタは変えない）
    func adopt(printInfo: NSPrintInfo) {
        let chosen = printInfo.printer.name
        if availablePrinterNames.contains(chosen), chosen != effectivePrinter?.name {
            printerName = chosen
        }
        let isLandscape = printInfo.orientation == .landscape
        if landscape != isLandscape { landscape = isLandscape }
        if let p = PaperChoice.matching(printInfo.paperSize), p != paper { paper = p }
        let newScale = Self.clampedScale(Double(printInfo.scalingFactor))
        if scale != newScale { scale = newScale }
    }

    static func points(_ mm: Double) -> CGFloat { CGFloat(mm * 72 / 25.4) }

    /// 設定どおりの NSPrintInfo を作る。マージンはプリンタが印刷できない範囲を下限にする。
    func makePrintInfo() -> NSPrintInfo {
        // プリンタ・用紙・向きを入れたあと（横向きなら幅と高さが入れ替わる）で印刷できる範囲を読む
        let printInfo = basePrintInfo()
        // 値が不正な場合は下限を付けない
        let hw = Self.hardwareInsets(of: printInfo)
        let top = Self.points(marginTop), left = Self.points(marginLeft)
        let right = Self.points(marginRight), bottom = Self.points(pageNumberBottom)
        printInfo.leftMargin   = max(left, hw?.left ?? 0)
        printInfo.rightMargin  = max(right, hw?.right ?? 0)
        printInfo.topMargin    = max(top, hw?.top ?? 0)
        printInfo.bottomMargin = max(bottom, hw?.bottom ?? 0)
        printInfo.scalingFactor = CGFloat(scale)
        printInfo.horizontalPagination = .clip
        printInfo.verticalPagination = .clip
        printInfo.isHorizontallyCentered = false
        printInfo.isVerticallyCentered = false
        return printInfo
    }
}

// MARK: - PrintPreviewRenderer

enum PrintPreviewRenderer {
    /// 「プリンタ印刷領域」の破線の注釈の目印
    static let printableAreaGuideName = "FileListPrint.printableArea"

    /// 「プリンタ印刷領域」の破線を出すか消すか（作り直さずに注釈の表示だけ切り替える）
    @MainActor
    static func setPrintableAreaVisible(_ visible: Bool, in document: PDFDocument) {
        for i in 0..<document.pageCount {
            guard let page = document.page(at: i) else { continue }
            for a in page.annotations where a.userName == printableAreaGuideName {
                a.shouldDisplay = visible
            }
        }
    }

    /// プレビュー用の PDF（印刷できない端の破線を重ねる）。
    @MainActor
    static func makePDF(view: PrintLayoutView, printInfo: NSPrintInfo) -> PDFDocument? {
        guard let data = makePDFData(view: view, printInfo: printInfo),
              let document = PDFDocument(data: data) else { return nil }
        addUnprintableGuides(to: document, printInfo: printInfo)
        return document
    }

    /// 印刷と同じビュー・同じ NSPrintInfo で PDF を作る（メインスレッドで呼ぶ）。破線は入らない。
    /// プレビューと「PDFとして書き出す」で共通。
    /// `NSPrintOperation.pdfOperation` は `knowsPageRange` の改ページを使わず1枚の PDF になるため、
    /// 普通の印刷の出力先を「PDF に保存」にして一時ファイルへ書き、読み込む（2026-12-02 確認）。
    @MainActor
    static func makePDFData(view: PrintLayoutView, printInfo: NSPrintInfo,
                            title: String? = nil) -> Data? {
        let info = printInfo.copy() as! NSPrintInfo
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileListPrintPreview-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        let op = NSPrintOperation(view: view, printInfo: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        if let title { op.jobTitle = title }
        guard op.run() else { return nil }
        return try? Data(contentsOf: url)
    }

    /// プリンタが印刷できる範囲の境目を、薄いグレーの破線の矩形で用紙に重ねる（2026-12-02）。
    /// PDF の注釈として足すので、画面のプレビューにだけ出る（印刷は PrintLayoutView から別に作る）。
    /// 印刷できる範囲が用紙いっぱい（プリンタが無い等）なら描かない。
    @MainActor
    private static func addUnprintableGuides(to document: PDFDocument, printInfo: NSPrintInfo) {
        let imageable = printInfo.imageablePageBounds   // 原点は用紙左下＝PDF の座標と同じ
        for i in 0..<document.pageCount {
            guard let page = document.page(at: i) else { continue }
            let media = page.bounds(for: .mediaBox)
            let rect = imageable.intersection(media)
            // 0.5pt より狭い端しか無い（＝用紙いっぱいに印刷できる）なら描かない
            let coversWholePage = rect.minX - media.minX < 0.5 && rect.minY - media.minY < 0.5
                && media.maxX - rect.maxX < 0.5 && media.maxY - rect.maxY < 0.5
            guard !rect.isEmpty, !coversWholePage else { continue }
            let guide = PDFAnnotation(bounds: rect, forType: .square, withProperties: nil)
            guide.color = NSColor(white: 0.62, alpha: 1)
            let border = PDFBorder()
            border.lineWidth = 0.5
            border.style = .dashed
            border.dashPattern = [6, 4]   // 線と間隔（pt）。[3, 2] は細かすぎた（2026-12-02 ユーザー指定で長く）
            guide.border = border
            guide.isReadOnly = true
            guide.userName = printableAreaGuideName   // 表示／非表示の切り替えで見分ける
            page.addAnnotation(guide)
        }
    }
}

// MARK: - PrintPreviewView

/// プレビューの画面：上に設定の帯、中に用紙、下にページ数と拡大率。
struct PrintPreviewView: View {
    @ObservedObject var model: FileListModel
    @ObservedObject private var page = PrintPageSettings.shared
    @State private var showMargins = false
    @State private var showItems = false
    /// 「プリンタ印刷領域」の破線を出すか（全ウインドウ共通・終了後も保持。既定 ON）。
    /// PrintPageSettings に入れるとプレビューの作り直しが走るため、別に持って注釈の表示だけ切り替える。
    @AppStorage("printShowPrintableArea") private var showPrintableArea = true

    var body: some View {
        VStack(spacing: 0) {
            optionBar
            Divider()
            ZStack {
                PDFPreviewRepresentable(document: model.previewDocument,
                                        scale: $model.previewScale,
                                        fitRequest: model.previewFitRequest,
                                        needsInitialFit: model.previewNeedsInitialFit,
                                        onInitialFit: { [weak model] in model?.previewNeedsInitialFit = false },
                                        showPrintableArea: showPrintableArea)
                if model.previewDocument == nil {
                    ProgressView().controlSize(.small)
                }
            }
            Divider()
            bottomBar
        }
        // プレビューはリストの上に重ねている（ContentView）。Divider は半透明の線で下地が無いため、
        // 後ろのリストの行が線の幅だけ透けて「汚れ」に見えた（2026-12-05）。不透明な下地を敷いて隠す。
        .background(Color(nsColor: .windowBackgroundColor))
    }

    /// 上の帯。幅が足りないときは、まず「用紙」の見出しと［マージン］の文字を外し、
    /// それでも入らなければ2段にする（文字が折り返して2行になるのを防ぐ。2026-12-02）。
    private var optionBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                pageControls(compact: false)
                Spacer(minLength: 0)
                guideAndMargins(compact: false)
            }
            HStack(spacing: 12) {
                pageControls(compact: true)
                Spacer(minLength: 0)
                guideAndMargins(compact: true)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) { pageControls(compact: true) }
                HStack(spacing: 12) {
                    Spacer(minLength: 0)
                    guideAndMargins(compact: false)
                }
            }
            .padding(.vertical, 6)
        }
        .toggleStyle(.checkbox)
        .controlSize(.small)
        .font(.system(size: 12))
        .padding(.horizontal, 12)
        .frame(minHeight: 34)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    /// 用紙・縦横・拡大縮小・［表示項目］
    @ViewBuilder
    private func pageControls(compact: Bool) -> some View {
        Picker(String(localized: "Paper"), selection: $page.paper) {
            ForEach(PaperChoice.allCases) { p in
                Text(verbatim: p.title).tag(p)
            }
        }
        .labelsHidden(compact)
        .help(String(localized: "Paper"))
        .fixedSize()
        Picker("", selection: $page.landscape) {
            Text("Portrait").tag(false)
            Text("Landscape").tag(true)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .fixedSize()
        ScaleField(scale: $page.scale)
        Button(String(localized: "Items")) {
            showItems.toggle()
        }
        .help(String(localized: "Choose what to print"))
        .fixedSize()
        .popover(isPresented: $showItems, arrowEdge: .bottom) {
            itemsPopover
        }
    }

    /// 変更日・サイズ・折り返す・色ドット（外をクリックするまで閉じない）
    private var itemsPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(String(localized: "Date Modified"), isOn: $page.showDate)
            Toggle(String(localized: "Size"), isOn: $page.showSize)
            Toggle(String(localized: "Wrap Text"), isOn: $page.wrap)
            Toggle(String(localized: "Color Dots"), isOn: $page.showDots)
                .disabled(!model.showVersionColumn)   // バージョン列が無いときはドットも無い
        }
        .toggleStyle(.checkbox)
        .controlSize(.small)
        .font(.system(size: 12))
        .fixedSize()
        .padding(14)
    }

    /// ［マージン］のアイコン。squareshape.dotted.squareshape は macOS 14 以降なので、13 では代わりを使う
    private static var marginsSymbol: String {
        if #available(macOS 14.0, *) { return "squareshape.dotted.squareshape" }
        return "square.dashed"
    }

    /// 「プリンタ印刷領域」と［マージン］
    @ViewBuilder
    private func guideAndMargins(compact: Bool) -> some View {
        Toggle(String(localized: "Printer Printable Area"), isOn: $showPrintableArea)
            .help(String(localized: "Show the edge of the area your printer can print on (not printed)"))
            .fixedSize()
        Button {
            showMargins.toggle()
        } label: {
            if compact {
                Image(systemName: Self.marginsSymbol)
            } else {
                Label(String(localized: "Margins"), systemImage: Self.marginsSymbol)
            }
        }
        .help(String(localized: "Margins"))
        .fixedSize()
        .popover(isPresented: $showMargins, arrowEdge: .bottom) {
            MarginsPopover(page: page)
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            Spacer()
            if let doc = model.previewDocument {
                Text(String(format: String(localized: "%lld pages"), Int64(doc.pageCount)))
            }
            Divider().frame(height: 14)
            Button { model.zoomPreview(by: 1 / 1.25) } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .buttonStyle(.borderless)
            .help(String(localized: "Zoom Out"))
            Text("\(Int((model.previewScale * 100).rounded()))%")
                .monospacedDigit()
                .frame(minWidth: 40)
            Button { model.zoomPreview(by: 1.25) } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .buttonStyle(.borderless)
            .help(String(localized: "Zoom In"))
            Spacer()
        }
        .font(.system(size: 12))
        .foregroundColor(.secondary)
        .frame(height: 27)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

// MARK: - ScaleField

/// 拡大縮小（%）の入力欄と上下ボタン。入力は1%単位、上下ボタンは5%刻み。範囲外は50〜200%に収める。
private struct ScaleField: View {
    @Binding var scale: Double
    private static let formatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .none
        f.maximumFractionDigits = 0
        return f
    }()

    private var percent: Binding<Double> {
        Binding(get: { (scale * 100).rounded() }, set: { set($0) })
    }

    private func set(_ percent: Double) {
        // 値が同じでも代入する（範囲外の入力を、欄の表示でも収めた値に戻させる）
        scale = PrintPageSettings.clampedScale(percent / 100)
    }

    var body: some View {
        HStack(spacing: 4) {
            TextField("", value: percent, formatter: Self.formatter)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 42)
                .accessibilityLabel(Text("Scale"))
            Stepper("", onIncrement: { set((scale * 100).rounded() + 5) },
                    onDecrement: { set((scale * 100).rounded() - 5) })
                .labelsHidden()
            Text(verbatim: "%").foregroundColor(.secondary)
        }
        .help(String(localized: "Scale"))
        .fixedSize()
    }
}

// MARK: - MarginsPopover

/// マージンの入力（mm）。上・左・右、リストとページ番号の間隔、ページ番号の下。
private struct MarginsPopover: View {
    @ObservedObject var page: PrintPageSettings

    private static let formatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.minimumFractionDigits = 0
        f.maximumFractionDigits = 1
        f.minimum = NSNumber(value: PrintPageSettings.marginRange.lowerBound)
        f.maximum = NSNumber(value: PrintPageSettings.marginRange.upperBound)
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            printerPicker
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                row(String(localized: "Top"), $page.marginTop, limit: page.unprintable?.top)
                row(String(localized: "Left"), $page.marginLeft, limit: page.unprintable?.left)
                row(String(localized: "Right"), $page.marginRight, limit: page.unprintable?.right)
                Divider().gridCellColumns(3)
                row(String(localized: "Space Between List and Page Number"), $page.pageNumberGap, limit: nil)
                row(String(localized: "Below Page Number"), $page.pageNumberBottom,
                    limit: page.unprintable?.bottom)
            }
            if let u = page.unprintable {
                Text(String(format: String(localized: "This printer can’t print near the edges of the paper: top %1$@, bottom %2$@, left %3$@, right %4$@ mm."),
                            Self.mm(u.top), Self.mm(u.bottom), Self.mm(u.left), Self.mm(u.right)))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(String(localized: "Reset to Defaults")) { page.resetMargins() }
                    .disabled(page.marginsAreDefault)
            }
        }
        .font(.system(size: 12))
        .controlSize(.small)
        .padding(14)
        .frame(width: 360)
    }

    /// プリンタのメニュー（選んだプリンタの印刷できない範囲でプレビュー・注意を出す。印刷ダイアログもこれで開く）
    @ViewBuilder
    private var printerPicker: some View {
        let names = page.availablePrinterNames
        if names.isEmpty {
            Text("No Printer").foregroundColor(.secondary)
        } else {
            Picker(String(localized: "Printer"), selection: Binding(
                get: { page.effectivePrinter?.name ?? names[0] },
                set: { page.printerName = $0 })) {
                ForEach(names, id: \.self) { Text(verbatim: $0).tag($0) }
            }
            .fixedSize()
        }
    }

    /// 1項目。`limit`（印刷できない端の幅）より小さい値なら、欄をオレンジにし、実際に印刷される値を添える。
    @ViewBuilder
    private func row(_ title: String, _ value: Binding<Double>, limit: Double?) -> some View {
        // 表示の丸め（小数1桁）で同じになる差は注意しない
        let clamped = limit.map { (value.wrappedValue * 10).rounded() < ($0 * 10).rounded() } ?? false
        GridRow {
            Text(title)
            TextField("", value: value, formatter: Self.formatter)
                .multilineTextAlignment(.trailing)
                .foregroundColor(clamped ? .orange : nil)
                .frame(width: 56)
            Text(verbatim: "mm").foregroundColor(.secondary)
        }
        if clamped, let limit {
            // 3列ぶんにまたがせて右に寄せる（1列に入れるとその列が広がって「mm」がずれる）
            GridRow {
                Text(String(format: String(localized: "Prints at %@ mm"), Self.mm(limit)))
                    .font(.system(size: 11))
                    .foregroundColor(.orange)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .gridCellColumns(3)
            }
        }
    }

    /// mm の値を小数1桁の文字列にする（4.2 など）
    private static func mm(_ v: Double) -> String {
        formatter.string(from: NSNumber(value: (v * 10).rounded() / 10)) ?? String(format: "%.1f", v)
    }
}

// MARK: - PDFPreviewRepresentable

/// PDFKit の PDFView（用紙を縦1列に並べる）。差し替えても今のページと拡大率を保つ。
private struct PDFPreviewRepresentable: NSViewRepresentable {
    let document: PDFDocument?
    @Binding var scale: CGFloat
    /// 「全体表示」（⌘0）の合図
    let fitRequest: PassthroughSubject<Void, Never>
    /// 最初に出すときは全体表示にする（ウインドウごとに1回）
    let needsInitialFit: Bool
    let onInitialFit: () -> Void
    /// 「プリンタ印刷領域」の破線を出すか
    let showPrintableArea: Bool

    func makeCoordinator() -> Coordinator { Coordinator(scale: $scale) }

    func makeNSView(context: Context) -> HandToolPDFView {
        let view = HandToolPDFView()
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.pageShadowsEnabled = true
        view.autoScales = false
        view.backgroundColor = .underPageBackgroundColor
        view.setActualScale(scale)
        context.coordinator.appliedScale = scale
        if needsInitialFit {
            view.pendingInitialFit = onInitialFit
        }
        context.coordinator.observe(view)
        context.coordinator.fitToken = fitRequest.sink { [weak view] in view?.fitCurrentPage() }
        return view
    }

    func updateNSView(_ view: HandToolPDFView, context: Context) {
        context.coordinator.scale = $scale
        if view.document !== document {
            // 差し替えの前の位置（ページ番号）を覚えておき、新しい文書で同じページへ戻る
            let pageIndex = view.currentPage.flatMap { view.document?.index(for: $0) } ?? 0
            if let document {
                PrintPreviewRenderer.setPrintableAreaVisible(showPrintableArea, in: document)
            }
            context.coordinator.guidesVisible = showPrintableArea
            let keep = view.actualScale   // 下の帯へまだ返していない拡大率もあるため、ビューの値を保つ
            view.document = document
            view.setActualScale(keep)
            if let document, document.pageCount > 0,
               let p = document.page(at: min(pageIndex, document.pageCount - 1)) {
                view.go(to: p)
            }
            view.performInitialFitIfReady()
        }
        // 下の帯・メニューで変えられたときだけ反映する（PDFView 側で変わった拡大率は、下の帯に返るのを
        // 待っている間に古い値で打ち消さない）
        if abs(context.coordinator.appliedScale - scale) > 0.001 {
            context.coordinator.appliedScale = scale
            view.setActualScale(scale)
        }
        // 破線の表示の切り替え（作り直さず、注釈の表示だけ変えて描き直す）
        if context.coordinator.guidesVisible != showPrintableArea, let document {
            context.coordinator.guidesVisible = showPrintableArea
            PrintPreviewRenderer.setPrintableAreaVisible(showPrintableArea, in: document)
            for i in 0..<document.pageCount {
                if let p = document.page(at: i) { view.annotationsChanged(on: p) }
            }
        }
    }

    final class Coordinator: NSObject {
        var scale: Binding<CGFloat>
        /// 今の文書に入れてある破線の表示（nil＝まだ入れていない）
        var guidesVisible: Bool?
        private var token: NSObjectProtocol?
        /// PDFView と下の帯とで最後に揃えた拡大率
        var appliedScale: CGFloat = 1
        var fitToken: AnyCancellable?

        init(scale: Binding<CGFloat>) { self.scale = scale }

        /// ピンチなどで PDFView 側の拡大率が変わったら、下の帯の表示に返す（ビューの更新の外で書く）
        func observe(_ view: HandToolPDFView) {
            token = NotificationCenter.default.addObserver(
                forName: .PDFViewScaleChanged, object: view, queue: .main
            ) { [weak self, weak view] _ in
                guard let self, let view else { return }
                DispatchQueue.main.async {
                    // 画面を移して倍率を求め直した直後の途中の値を拾わないよう、ここで読む
                    let s = view.actualScale
                    if abs(self.scale.wrappedValue - s) > 0.001 {
                        self.appliedScale = s
                        self.scale.wrappedValue = s
                    }
                }
            }
        }

        deinit {
            if let token { NotificationCenter.default.removeObserver(token) }
        }
    }
}

// MARK: - HandToolPDFView

/// 手のひらツールでドラッグしてスクロールできる PDFView（2026-12-02）。
/// プレビューでは文字の選択や注釈の操作は要らないので、クリック・ドラッグはすべてスクロールに使う。
/// カーソルは開いた手、ドラッグ中は握った手。
final class HandToolPDFView: PDFView {
    /// ドラッグを始めたときにカーソルの下にあった、文書の上の点（クリップビューの座標）。
    /// ドラッグ中はこの点がカーソルの下に留まるようにスクロールする（拡大率や座標の向きに左右されない）。
    private var dragAnchor: NSPoint?

    // MARK: 実寸（2026-12-02）

    /// 用紙の 1pt（1/72インチ）を実寸で出すための、画面のポイント数。
    /// PDFView の scaleFactor 1 は「用紙の 1pt ＝ 画面の 1 ポイント」なので、これを掛ける。
    private var screenFactor: CGFloat = 1
    /// 実寸を 1（100%）とした拡大率
    private(set) var actualScale: CGFloat {
        get { scaleFactor / screenFactor }
        set { scaleFactor = newValue * screenFactor }
    }

    /// ピンチも含めた範囲（下の帯・⌘＋／⌘－ の 25〜400% と同じ）
    func setActualScale(_ scale: CGFloat) {
        minScaleFactor = 0.25 * screenFactor
        maxScaleFactor = 4 * screenFactor
        actualScale = scale
    }

    /// 最初の全体表示がまだのとき、済んだら呼ぶもの。済んだら nil
    var pendingInitialFit: (() -> Void)?

    /// 文書とウインドウと大きさが揃っていれば、最初の全体表示をする
    func performInitialFitIfReady() {
        guard let done = pendingInitialFit, window != nil, currentPage != nil,
              let clip = clipView, clip.frame.width > 50, clip.frame.height > 50 else { return }
        pendingInitialFit = nil
        fitCurrentPage()
        done()
    }

    override func layout() {
        super.layout()
        performInitialFitIfReady()
    }

    /// 今のページ全体（周りの余白も含む）が収まる拡大率にして、そのページを表示範囲の中央に置く。
    /// 変わった拡大率は PDFViewScaleChanged で下の帯に返る。
    func fitCurrentPage() {
        guard let page = currentPage, let clip = clipView, let docView = documentView else { return }
        var size = page.bounds(for: displayBox).size
        if page.rotation % 180 != 0 { size = NSSize(width: size.height, height: size.width) }
        let m = pageBreakMargins
        let width = size.width + m.left + m.right
        let height = size.height + m.top + m.bottom
        // 常に出るスクロールバーは拡大率によって出たり消えたりして表示範囲が変わるため、求め直す
        // （消えて広がった分は2回目で使い、それでまた出て狭くなったら3回目で収める）
        var used = NSSize.zero
        for pass in 0..<3 {
            let area = clip.frame.size
            if pass == 2, area.width >= used.width, area.height >= used.height { break }
            used = area
            guard width > 0, height > 0, area.width > 0, area.height > 0 else { return }
            let fit = min(area.width / width, area.height / height)
            setActualScale(min(max(fit / screenFactor, 0.25), 4))
            layoutDocumentView()
        }

        let rect = docView.convert(convert(page.bounds(for: displayBox), from: page), from: self)
        let target = clip.convert(rect, from: docView)
        let origin = NSPoint(x: target.midX - clip.bounds.width / 2,
                             y: target.midY - clip.bounds.height / 2)
        scrollClip(clip, to: origin)
    }

    /// 画面の実際の寸法（macOS が伝える mm）から倍率を求める。
    /// 寸法が取れない・おかしい画面（プロジェクタなど）は 1（1pt ＝ 1 ポイント）。
    static func screenFactor(for screen: NSScreen?) -> CGFloat {
        guard let screen,
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        else { return 1 }
        var mm = CGDisplayScreenSize(id)
        // 縦置きで寸法が横置きのまま返る場合に備えて、向きを揃える
        if (mm.width > mm.height) != (screen.frame.width > screen.frame.height) {
            mm = CGSize(width: mm.height, height: mm.width)
        }
        guard mm.width > 0, mm.height > 0 else { return 1 }
        let pointsPerInch = screen.frame.width / (mm.width / 25.4)
        guard pointsPerInch.isFinite, (30...300).contains(pointsPerInch) else { return 1 }
        return pointsPerInch / 72
    }

    private func updateScreenFactor() {
        guard let screen = window?.screen else { return }
        let factor = Self.screenFactor(for: screen)
        guard abs(factor - screenFactor) > 0.0001 else { return }
        let scale = actualScale   // 「%」を保ったまま倍率だけ替える
        screenFactor = factor
        setActualScale(scale)
    }

    @objc private func screenDidChange(_ note: Notification) { updateScreenFactor() }

    /// 載っているウインドウ。`viewWillMove(toWindow:)` はウインドウの dealloc の途中にも呼ばれ、
    /// そこで `window` の弱参照を新しく作ると強制終了するため、生きているうちに作っておく（破棄中は nil になる）。
    private weak var hostWindow: NSWindow?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let nc = NotificationCenter.default
        nc.removeObserver(self, name: NSWindow.didChangeScreenNotification, object: nil)
        nc.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        guard let window else { return }
        hostWindow = window
        takeKeyFocus()
        // 別のディスプレイへ移したとき／解像度を変えたとき
        nc.addObserver(self, selector: #selector(screenDidChange(_:)),
                       name: NSWindow.didChangeScreenNotification, object: window)
        nc.addObserver(self, selector: #selector(screenDidChange(_:)),
                       name: NSApplication.didChangeScreenParametersNotification, object: nil)
        updateScreenFactor()
    }

    private var clipView: NSClipView? { documentView?.enclosingScrollView?.contentView }

    // MARK: キー操作（2026-12-02）

    override var acceptsFirstResponder: Bool { true }

    /// プレビューを開いたら、キー入力の届き先を（下に隠れた）リストからプレビューへ移す
    private func takeKeyFocus() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
        }
    }

    /// リスト表示に戻るとき、届き先がプレビューにあればリストへ戻す
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow == nil, let host = hostWindow else { return }
        DispatchQueue.main.async { [weak host] in
            guard let window = host,
                  // 取り除かれたあと、ほかのビューに移っていれば触らない
                  window.firstResponder === window,
                  let root = window.contentView,
                  let list = Self.findList(in: root) else { return }
            window.makeFirstResponder(list)
        }
    }

    private static func findList(in view: NSView) -> NSOutlineView? {
        if let list = view as? NSOutlineView { return list }
        for sub in view.subviews {
            if let list = findList(in: sub) { return list }
        }
        return nil
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 121: scrollByPage(1)          // Page Down
        case 116: scrollByPage(-1)         // Page Up
        case 115: scrollToTop(ofPage: 0)   // Home
        case 119: scrollToTop(ofPage: (document?.pageCount ?? 0) - 1)   // End
        case 125: scrollBy(dx: 0, dy: 40)  // ↓
        case 126: scrollBy(dx: 0, dy: -40) // ↑
        case 124: scrollBy(dx: 40, dy: 0)  // →
        case 123: scrollBy(dx: -40, dy: 0) // ←
        default: super.keyDown(with: event)
        }
    }

    // プレビューでは文字を選択しない
    override func selectAll(_ sender: Any?) {}

    /// 編集メニュー「すべてを選択」をプレビュー中は無効にする（selectAll を空にしただけでは有効のまま）。
    /// PDFView の validateMenuItem はヘッダに公開されていないため override を付けず、
    /// ほかの項目は PDFView 本来の実装（あれば）をランタイム経由で呼んで判定を任せる。
    @objc func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(selectAll(_:)) { return false }
        let sel = #selector(NSMenuItemValidation.validateMenuItem(_:))
        guard PDFView.instancesRespond(to: sel),
              let imp = class_getMethodImplementation(PDFView.self, sel) else {
            if let action = menuItem.action { return responds(to: action) }
            return true
        }
        typealias Validate = @convention(c) (AnyObject, Selector, NSMenuItem) -> Bool
        return unsafeBitCast(imp, to: Validate.self)(self, sel, menuItem)
    }

    /// ページの枠（クリップビューの座標。周りの余白は含まない）
    private func frameInClip(of page: PDFPage, _ clip: NSClipView) -> NSRect {
        clip.convert(convert(page.bounds(for: displayBox), from: page), from: self)
    }

    /// 用紙1枚分（高さ＋ページの間隔）スクロールする
    private func scrollByPage(_ direction: CGFloat) {
        guard let clip = clipView, let document, let first = document.page(at: 0) else { return }
        let a = frameInClip(of: first, clip)
        let step: CGFloat
        if let second = document.page(at: 1) {
            step = abs(frameInClip(of: second, clip).minY - a.minY)
        } else {
            step = a.height
        }
        // スクロール位置は画素の位置に丸められるので、続けて押したときにずれが溜まらないよう、
        // 丸める前の位置を覚えておき、そこから数える
        let current = clip.bounds.origin
        var origin = current
        if let last = lastPageScroll, abs(last.actual.y - current.y) < 0.01 { origin.y = last.exact.y }
        origin.y += (clip.isFlipped ? step : -step) * direction
        scrollClip(clip, to: origin)
        let actual = clip.bounds.origin
        // 端で止まったときは、止まった位置から数える
        lastPageScroll = abs(actual.y - origin.y) < 2 ? (origin, actual) : nil
    }

    /// Page Down／Page Up で動かした先（丸める前の位置と、実際の位置）
    private var lastPageScroll: (exact: NSPoint, actual: NSPoint)?

    /// dy は下向きが正
    private func scrollBy(dx: CGFloat, dy: CGFloat) {
        guard let clip = clipView else { return }
        let origin = clip.bounds.origin
        scrollClip(clip, to: NSPoint(x: origin.x + dx, y: origin.y + (clip.isFlipped ? dy : -dy)))
    }

    /// ページの上端を表示範囲の上端に合わせる（文書の終わりより先へは動かない）
    private func scrollToTop(ofPage index: Int) {
        guard let clip = clipView, index >= 0, let page = document?.page(at: index) else { return }
        let rect = frameInClip(of: page, clip)
        let gap = pageBreakMargins.top * scaleFactor
        let y = clip.isFlipped ? rect.minY - gap : rect.maxY + gap - clip.bounds.height
        scrollClip(clip, to: NSPoint(x: clip.bounds.origin.x, y: y))
    }

    private func scrollClip(_ clip: NSClipView, to origin: NSPoint) {
        let constrained = clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size))
        clip.scroll(to: constrained.origin)
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let clip = clipView else { return }
        dragAnchor = clip.convert(event.locationInWindow, from: nil)
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let clip = clipView, let anchor = dragAnchor,
              let scrollView = clip.enclosingScrollView else { return }
        let current = clip.convert(event.locationInWindow, from: nil)
        var origin = clip.bounds.origin
        origin.x += anchor.x - current.x
        origin.y += anchor.y - current.y
        let constrained = clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size))
        clip.scroll(to: constrained.origin)
        scrollView.reflectScrolledClipView(clip)
        NSCursor.closedHand.set()
    }

    override func mouseUp(with event: NSEvent) {
        dragAnchor = nil
        NSCursor.openHand.set()
    }

    // PDFView は文字の上でIビームに変えるため、カーソルの更新を横取りして手にする
    override func mouseMoved(with event: NSEvent) {
        (dragAnchor == nil ? NSCursor.openHand : NSCursor.closedHand).set()
    }

    override func cursorUpdate(with event: NSEvent) {
        (dragAnchor == nil ? NSCursor.openHand : NSCursor.closedHand).set()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }
}

private extension View {
    /// 条件つきで見出しを隠す（狭い帯で「用紙」の見出しを外すため）
    @ViewBuilder
    func labelsHidden(_ hidden: Bool) -> some View {
        if hidden { self.labelsHidden() } else { self }
    }
}
