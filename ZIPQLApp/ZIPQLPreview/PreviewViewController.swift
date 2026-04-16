import Cocoa
import Quartz

class PreviewViewController: NSViewController, QLPreviewingController {

    private var scrollView: NSScrollView!
    private var tableView: NSTableView!
    private var archive: ZipArchive?

    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false
        return f
    }()

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    override var nibName: NSNib.Name? {
        return NSNib.Name("PreviewViewController")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
    }

    func preparePreviewOfFile(at url: URL) async throws {
        let parser = ZipParser()
        let result: ZipArchive
        do {
            result = try parser.parse(contentsOf: url)
        } catch {
            await MainActor.run {
                showError("Failed to parse ZIP: \(error.localizedDescription)")
            }
            return
        }

        await MainActor.run {
            archive = result
            setupUI()
            tableView.reloadData()
        }
    }

    private func showError(_ message: String) {
        let label = NSTextField(wrappingLabelWithString: message)
        label.textColor = .systemRed
        label.font = .systemFont(ofSize: 14)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 20),
            label.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -20),
        ])
    }

    // MARK: - UI Setup

    private func setupUI() {
        let container = NSView(frame: view.bounds)
        container.autoresizingMask = [.width, .height]
        view.addSubview(container)

        // Summary header
        let header = NSTextField(labelWithString: summaryText())
        header.font = .systemFont(ofSize: 11)
        header.textColor = .secondaryLabelColor
        header.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(header)

        scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(scrollView)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            header.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            header.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -12),

            scrollView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])

        tableView = NSTableView()
        tableView.style = .plain
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsColumnResizing = true
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.selectionHighlightStyle = .none
        tableView.rowHeight = 18

        addColumn(id: "name",    title: "Name",       width: 280, min: 120, max: 800)
        addColumn(id: "size",    title: "Size",       width: 90,  min: 60,  max: 160)
        addColumn(id: "comp",    title: "Compressed", width: 90,  min: 60,  max: 160)
        addColumn(id: "method",  title: "Method",     width: 80,  min: 60,  max: 140)
        addColumn(id: "date",    title: "Modified",   width: 140, min: 100, max: 220)

        tableView.delegate = self
        tableView.dataSource = self
        scrollView.documentView = tableView
    }

    private func addColumn(id: String, title: String, width: CGFloat, min: CGFloat, max: CGFloat) {
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        col.title = title
        col.width = width
        col.minWidth = min
        col.maxWidth = max
        tableView.addTableColumn(col)
    }

    private func summaryText() -> String {
        guard let a = archive else { return "" }
        let total = Self.byteFormatter.string(fromByteCount: Int64(clamping:a.totalUncompressedSize))
        let compressed = Self.byteFormatter.string(fromByteCount: Int64(clamping:a.totalCompressedSize))
        let fileEntries = a.entries.filter { !$0.isDirectory }.count
        let dirEntries = a.entries.count - fileEntries
        var parts = ["\(fileEntries) files", "\(dirEntries) folders", "\(total) uncompressed", "\(compressed) compressed"]
        if a.isZip64 { parts.append("ZIP64") }
        if !a.comment.isEmpty { parts.append("comment: \(a.comment)") }
        return parts.joined(separator: "  •  ")
    }

    fileprivate func methodName(_ method: UInt16) -> String {
        switch method {
        case 0:  return "Store"
        case 8:  return "Deflate"
        case 9:  return "Deflate64"
        case 12: return "BZIP2"
        case 14: return "LZMA"
        case 93: return "Zstd"
        case 95: return "XZ"
        case 98: return "PPMd"
        default: return "m\(method)"
        }
    }
}

// MARK: - NSTableViewDataSource & Delegate

extension PreviewViewController: NSTableViewDataSource, NSTableViewDelegate {

    func numberOfRows(in tableView: NSTableView) -> Int {
        return archive?.entries.count ?? 0
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        return false
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let entries = archive?.entries, let columnId = tableColumn?.identifier else { return nil }
        let entry = entries[row]

        let cellId = NSUserInterfaceItemIdentifier("Cell_\(columnId.rawValue)")
        let cell: NSTextField

        if let existing = tableView.makeView(withIdentifier: cellId, owner: nil) as? NSTextField {
            cell = existing
        } else {
            cell = NSTextField(labelWithString: "")
            cell.identifier = cellId
            cell.lineBreakMode = .byTruncatingMiddle
            cell.isSelectable = true
        }

        switch columnId.rawValue {
        case "name":
            cell.stringValue = entry.name
            cell.font = .systemFont(ofSize: 12)
            cell.textColor = entry.isDirectory ? .secondaryLabelColor : .labelColor
            if entry.isEncrypted {
                cell.stringValue = "🔒 " + entry.name
            }
        case "size":
            cell.stringValue = entry.isDirectory ? "—" : Self.byteFormatter.string(fromByteCount: Int64(clamping:entry.uncompressedSize))
            cell.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            cell.alignment = .right
            cell.textColor = .labelColor
        case "comp":
            cell.stringValue = entry.isDirectory ? "—" : Self.byteFormatter.string(fromByteCount: Int64(clamping:entry.compressedSize))
            cell.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            cell.alignment = .right
            cell.textColor = .secondaryLabelColor
        case "method":
            cell.stringValue = entry.isDirectory ? "—" : methodName(entry.compressionMethod)
            cell.font = .systemFont(ofSize: 11)
            cell.textColor = .secondaryLabelColor
        case "date":
            if let d = entry.modificationDate {
                cell.stringValue = Self.dateFormatter.string(from: d)
            } else {
                cell.stringValue = "—"
            }
            cell.font = .systemFont(ofSize: 11)
            cell.textColor = .secondaryLabelColor
        default:
            cell.stringValue = ""
        }

        return cell
    }
}
