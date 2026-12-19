/// Direction of the book's capture-date photo sequence. Undated photos always
/// come last, in library order, whichever direction is chosen.
public enum PhotoOrder: String, Codable, Sendable, CaseIterable, Equatable {
    case oldestFirst
    case newestFirst
}
