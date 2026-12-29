// TableLayout.swift — column order & width persistence (v0.15.0)
//
// NSTableView lets the user drag-reorder columns and resize them, but
// forgets everything at quit. Every table that supports reordering (folder
// tree, message list, log panel) saves its column order and widths into
// `uiLayout.tables[key]` and restores them on the next launch.

import AppKit

extension NSTableView {

    /// Restore a saved layout: columns in the saved order first (unknown ids
    /// ignored), then any columns the save did not know about; widths from
    /// the save.
    func applyTableLayout(key: String, _ layout: TableLayoutSettings?) {
        guard var layout, !layout.order.isEmpty else { return }
        if key == "messages", !layout.order.contains("to"), let from = layout.order.firstIndex(of: "from") {
            layout.order.insert("to", at: from + 1)
        }
        // One immutable id→column map for the whole function: the order loop
        // and the width loop must both be able to resolve every id.
        let allById = Dictionary(uniqueKeysWithValues:
            tableColumns.map { ($0.identifier.rawValue, $0) })
        // Saved order first; columns the save does not know about follow, in
        // their current order.
        var ordered: [NSTableColumn] = []
        for id in layout.order { if let c = allById[id] { ordered.append(c) } }
        for c in tableColumns where !layout.order.contains(c.identifier.rawValue) {
            ordered.append(c)
        }
        // Removing every column detaches the table's header view (and the
        // rows stop drawing); reattach it after the reorder.
        let hv = headerView
        for c in tableColumns { removeTableColumn(c) }
        for c in ordered { addTableColumn(c) }
        if let hv { headerView = hv }
        // Widths are clamped to a sane band: a save captured mid-layout
        // (or a hand-edited settings file) must not collapse or explode a
        // column (v0.15.1).
        for (id, w) in layout.widths where w >= 24 && w <= 800 { allById[id]?.width = CGFloat(w) }
        _ = key
    }

    /// Capture the current order + widths for saving.
    func tableLayoutSave(key: String, into store: SettingsStore) {
        var order: [String] = []
        var widths: [String: Double] = [:]
        for c in tableColumns {
            order.append(c.identifier.rawValue)
            widths[c.identifier.rawValue] = Double(c.width)
        }
        try? store.update { $0.uiLayout.tables[key] = TableLayoutSettings(order: order, widths: widths) }
    }
}
/// Table cell that draws a thin grey line at its trailing border when the
/// text overflows the field: the cut stays visible without an ellipsis
/// (v0.20.0 request). The line appears only while the content is wider
/// than the available width; a fitting string shows plain padding.
extension AccountSettings {
    var displayColor: NSColor {
        let rgb = UInt32(mailboxColor.dropFirst(), radix: 16) ?? 0x818DA0
        return NSColor(srgbRed: CGFloat(rgb >> 16 & 255) / 255,
                       green: CGFloat(rgb >> 8 & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

final class ClipLineCellView: NSTableCellView {
    var mailboxTint: NSColor? { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if let mailboxTint {
            mailboxTint.setFill()
            bounds.fill()
        }
        guard let tf = textField, !tf.isHidden, tf.stringValue.isEmpty == false else { return }
        let avail = bounds.width - 4
        guard avail > 8, bounds.height > 4 else { return }
        // Full text width: the attributed string's natural size ignores the
        // clipping line break mode of the label.
        let textW = tf.attributedStringValue.size().width
        guard textW > avail + 0.5 else { return }
        NSColor.systemGray.withAlphaComponent(0.75).setFill()
        NSRect(x: bounds.maxX - 2.5, y: 2,
               width: 1, height: max(6, bounds.height - 4)).fill()
    }
}
