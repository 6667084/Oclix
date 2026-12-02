import Foundation

/// Minimal geometry representation of an OCR bounding box in Vision normalized coordinates
/// (bottom-left origin, [0, 1] x [0, 1]).
public struct OCRBoxItem<Payload> {
    public let minX: Double
    public let maxX: Double
    public let minY: Double
    public let maxY: Double
    public let payload: Payload

    public var midY: Double { (minY + maxY) * 0.5 }
    public var height: Double { max(0.0001, maxY - minY) }

    public init(minX: Double, maxX: Double, minY: Double, maxY: Double, payload: Payload) {
        self.minX = minX
        self.maxX = maxX
        self.minY = minY
        self.maxY = maxY
        self.payload = payload
    }
}

/// Strictly transitive, row-clustering OCR reading-order sorter.
/// Groups observations into visual rows using actual vertical overlap ratio rather than
/// a non-transitive fixed epsilon, preventing Swift sort crashes and dense-text inversions.
public enum OCRObservationSorter {
    private struct RowCluster<Payload> {
        var minY: Double
        var maxY: Double
        var anchorMidY: Double
        var items: [OCRBoxItem<Payload>]
    }

    public static func sort<Payload>(_ items: [OCRBoxItem<Payload>]) -> [OCRBoxItem<Payload>] {
        guard items.count > 1 else { return items }

        // Step 1: Strict total order top-to-bottom by midY descending, tie-breaking by minX ascending.
        let topDown = items.sorted { a, b in
            if a.midY != b.midY { return a.midY > b.midY }
            return a.minX < b.minX
        }

        // Step 2: Cluster consecutive items into visual rows based on vertical overlap relative to item height.
        var rows: [RowCluster<Payload>] = []
        for item in topDown {
            if let lastIdx = rows.indices.last {
                let row = rows[lastIdx]
                let overlap = min(row.maxY, item.maxY) - max(row.minY, item.minY)
                let minHeight = min(max(0.0001, row.maxY - row.minY), item.height)
                let overlapRatio = overlap / minHeight
                let centerDelta = abs(row.anchorMidY - item.midY)

                if overlapRatio >= 0.45 || centerDelta <= minHeight * 0.35 {
                    rows[lastIdx].items.append(item)
                    rows[lastIdx].minY = min(row.minY, item.minY)
                    rows[lastIdx].maxY = max(row.maxY, item.maxY)
                    let count = Double(rows[lastIdx].items.count)
                    rows[lastIdx].anchorMidY = (row.anchorMidY * (count - 1) + item.midY) / count
                    continue
                }
            }
            rows.append(RowCluster(minY: item.minY, maxY: item.maxY, anchorMidY: item.midY, items: [item]))
        }

        // Step 3: Sort rows strictly top-to-bottom and items inside each row strictly left-to-right.
        rows.sort { $0.anchorMidY > $1.anchorMidY }
        var ordered: [OCRBoxItem<Payload>] = []
        ordered.reserveCapacity(items.count)
        for row in rows {
            ordered.append(contentsOf: row.items.sorted { a, b in
                if a.minX != b.minX { return a.minX < b.minX }
                return a.midY > b.midY
            })
        }
        return ordered
    }
}
