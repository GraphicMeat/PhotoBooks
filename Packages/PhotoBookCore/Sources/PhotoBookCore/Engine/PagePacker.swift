/// Cuts the analyzed photo sequence into pages. Every page is a run of
/// CONSECUTIVE photos: the sequence is the book's chronology, so a photo is
/// never moved to another page because its orientation would fit better there.
/// Heroes (a single importance-weighted photo that fills a page) and panoramas
/// stay solo; the stretch between two solos is split where its pages come out
/// best: covered to `targetCoverage`, no page under `minFillPhotos`, and
/// otherwise as few photos per page as possible. A page crosses into the next
/// event only when its own event's photos leave it under `targetCoverage`. A
/// photo the user raised (`userWeight`) caps the page it lands on. Pure and
/// deterministic given a deterministic `coverage` closure.
enum PagePacker {

    static let targetCoverage = 0.80
    static let maxFillPhotos = 8
    /// A page with fewer photos looks stranded, even though a single landscape
    /// covers ~94% of it. Only a stretch shorter than this gets such a page.
    static let minFillPhotos = 3
    /// Cost of a page under `minFillPhotos`, in photos-times-missing-coverage.
    private static let lonelyCost = 1.0
    /// Cost per photo squared: keeps pages small and even, so a crowded page
    /// needs clearly better coverage than two calmer ones.
    private static let sizeCost = 0.01

    /// Page groups as photo-index lists; joined, they are `0..<photos.count`.
    static func pack(photos: [AnalyzedPhoto],
                     coverage: ([AnalyzedPhoto]) -> Double) -> [[Int]] {
        var pages: [[Int]] = []
        var start = 0
        while start < photos.count {
            if isSolo(photos[start]) {
                pages.append([start])
                start += 1
            } else {
                let end = photos[start...].firstIndex(where: isSolo) ?? photos.count
                pages += split(start..<end, photos: photos, coverage: coverage)
                start = end
            }
        }
        return pages
    }

    /// Cheapest split of a solo-free stretch into consecutive pages.
    private static func split(_ stretch: Range<Int>, photos: [AnalyzedPhoto],
                              coverage: ([AnalyzedPhoto]) -> Double) -> [[Int]] {
        // best[i]: cost of the photos from i on, and where the page at i ends.
        var best = [(cost: Double, end: Int)](repeating: (0, stretch.upperBound),
                                              count: stretch.count + 1)
        for start in stretch.reversed() {
            var choice = (cost: Double.infinity, end: start + 1)
            var capacity = maxFillPhotos
            var covered = 0.0
            for end in (start + 1)...min(start + maxFillPhotos, stretch.upperBound) {
                let last = photos[end - 1]
                capacity = min(capacity, pageCapacity(of: last))
                // A lone photo always gets a page, whatever its capacity.
                if end - start > max(1, capacity) { break }
                // `covered` is still the page without `last`: a page its own
                // event already covers never takes the next event's photos.
                if end - start > 1, last.clusterIndex != photos[end - 2].clusterIndex,
                   covered >= targetCoverage { break }
                covered = coverage(Array(photos[start..<end]))
                let size = Double(end - start)
                let cost = size * max(0, targetCoverage - covered)
                    + (end - start < minFillPhotos ? lonelyCost : 0)
                    + sizeCost * size * size
                    + best[end - stretch.lowerBound].cost
                if cost < choice.cost - 1e-9 { choice = (cost, end) }
            }
            best[start - stretch.lowerBound] = choice
        }
        var pages: [[Int]] = []
        var start = stretch.lowerBound
        while start < stretch.upperBound {
            let end = best[start - stretch.lowerBound].end
            pages.append(Array(start..<end))
            start = end
        }
        return pages
    }

    /// Most photos a page may hold with this photo on it. Only a user's raised
    /// weight caps a page: importance-derived weights leave packing untouched.
    static func pageCapacity(of photo: AnalyzedPhoto) -> Int {
        guard let weight = photo.ref.userWeight, weight > 1 else { return maxFillPhotos }
        return ImportanceWeight.pageCapacity(forUserWeight: weight)
    }

    private static func isSolo(_ photo: AnalyzedPhoto) -> Bool {
        photo.weight >= Paginator.maxWeightPerPage
            || photo.ref.aspectRatio >= BookEngine.panoramaAspectThreshold
    }
}
