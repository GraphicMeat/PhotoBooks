import Foundation

/// v1 analysis pipeline: chronological ordering, time-gap clustering, and
/// orientation classification. Pure and deterministic — no I/O, no clock.
public enum PhotoAnalyzer {

    /// A gap of MORE than 3 hours between consecutive capture dates starts a
    /// new cluster. Three hours separates "same outing" from "next event"
    /// (morning hike vs evening dinner) without splitting long lunches.
    static let clusterGapSeconds: TimeInterval = 3 * 60 * 60

    /// |aspectRatio − 1| < 0.05 → square. Matches `PrintPreset.aspectClass`.
    static let squareTolerance = 0.05

    /// Sorts by `captureDate` in `order`'s direction (equal dates keep their
    /// library order in both directions). Photos with nil dates keep their library order and go
    /// to the END of the sequence, forming their own trailing cluster.
    /// Chapters come first: each is sorted like that on its own, in folder
    /// order ("2 Rides" before "10 Stalls"), photos without a chapter leading.
    public static func analyze(_ photos: [PhotoRef],
                               order: PhotoOrder = .oldestFirst) -> [AnalyzedPhoto] {
        let indexed = Array(photos.enumerated())
        let dated = indexed
            .filter { $0.element.captureDate != nil }
            .sorted { a, b in
                let dateA = a.element.captureDate!
                let dateB = b.element.captureDate!
                if dateA != dateB { return order == .oldestFirst ? dateA < dateB : dateA > dateB }
                return a.offset < b.offset             // stable tie-break: library order
            }
        let undated = indexed.filter { $0.element.captureDate == nil }
        let chapters = Dictionary(grouping: dated.map(\.element) + undated.map(\.element)) { $0.chapter ?? "" }
        let ordered = chapters.sorted { folderPrecedes($0.key, $1.key) }.flatMap(\.value)

        var result: [AnalyzedPhoto] = []
        var clusterIndex = 0
        var previousDate: Date?
        for (position, ref) in ordered.enumerated() {
            if position > 0 {
                if ref.chapter != ordered[position - 1].chapter {
                    clusterIndex += 1
                } else if let previous = previousDate, let current = ref.captureDate {
                    if abs(current.timeIntervalSince(previous)) > clusterGapSeconds {
                        clusterIndex += 1
                    }
                } else if previousDate != nil && ref.captureDate == nil {
                    // First undated photo after the dated run: new trailing
                    // cluster. Consecutive undated photos then share it.
                    clusterIndex += 1
                }
            }
            result.append(AnalyzedPhoto(ref: ref,
                                        orientation: orientation(of: ref),
                                        clusterIndex: clusterIndex,
                                        weight: ref.userWeight.map { min(max($0, 1), ImportanceWeight.maxWeight) }
                                            ?? ImportanceWeight.weight(forImportance: ref.importance)))
            previousDate = ref.captureDate
        }
        return result
    }

    /// Folder order, compared name by name so a subfolder always stays next to
    /// its parent. Locale-independent, so a book lays out the same everywhere.
    public static func folderPrecedes(_ a: String, _ b: String) -> Bool {
        for (x, y) in zip(a.split(separator: "/"), b.split(separator: "/")) {
            let order = String(x).compare(String(y), options: [.numeric, .caseInsensitive])
            if order != .orderedSame { return order == .orderedAscending }
            if x != y { return x < y }
        }
        return a.count < b.count
    }

    static func orientation(of ref: PhotoRef) -> Orientation {
        let aspect = ref.aspectRatio
        if abs(aspect - 1) < squareTolerance { return .square }
        return aspect > 1 ? .landscape : .portrait
    }
}
