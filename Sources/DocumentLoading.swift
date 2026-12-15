import Foundation

extension DocumentFile {
    static func shouldIndex(bytes: Int, language: Language) -> Bool {
        if case .light = language { return true }
        return bytes >= indexedSize && (language == .plain || language == .code(.json) || bytes >= plainSize)
    }

    /// Files larger than this are shown in two steps: their start at once, the whole a moment later.
    static let stagedSize = 1 << 20

    /// The text the editor shows first: the whole file, or a large one's first megabyte (the rest follows, loadRest).
    /// UTF-16 and UTF-32 come whole: a megabyte cut at a newline byte would cut through their characters. nil: not text.
    static func first(of data: Data, as forced: FileEncoding? = nil, prefer: FileEncoding? = nil) -> (text: DecodedText, staged: Bool)? {
        guard FileEncoding.isText(data) else { return nil }
        let wide = (forced ?? FileEncoding.bom(of: data) ?? FileEncoding.wideWithoutBOM(data))?.isWide == true
        let staged = data.count > stagedSize && !wide
        guard let text = TextBuffer.decode(staged ? start(of: data) : data, as: forced, prefer: prefer) else { return nil }
        return (text, staged)
    }

    /// The first megabyte of a file's bytes, up to the last whole line in it.
    static func start(of data: Data) -> Data {
        let head = data.prefix(stagedSize)
        guard let end = head.lastIndex(of: 10) else { return head }
        return head[..<end]
    }
}
