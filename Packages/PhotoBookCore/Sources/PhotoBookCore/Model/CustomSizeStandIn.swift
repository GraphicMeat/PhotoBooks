extension Book {
    /// Stand-in until the custom size picker, which brings its own, is on main.
    public var isCustomSize: Bool { presetID.hasPrefix("custom-") }
}
