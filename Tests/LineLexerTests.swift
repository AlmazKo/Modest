import XCTest
@testable import Modest

@MainActor
final class LineLexerTests: XCTestCase {
    private func colors(_ index: LineLexer, _ lines: TextLines, _ row: Int) -> [UInt8] {
        let text = lines[row]
        var result = [UInt8](repeating: 0, count: max(1, text.count))
        result.withUnsafeMutableBufferPointer {
            index.color(row, text, validThrough: lines.count, into: $0.baseAddress!)
        }
        return result
    }

    func testMetalUsesCppEditingRulesWithoutAParser() {
        for name in ["Program.metal", "header.MSL"] {
            let url = URL(fileURLWithPath: name)
            let language = Language(url: url)
            XCTAssertEqual(language, .lexical(.metal))
            XCTAssertEqual(language.lineComment, "//")
            XCTAssertEqual(language.indent, 4)
            XCTAssertTrue(language.usesBraces)
            XCTAssertEqual(FileIcon.kind(of: url), "metal")
            XCTAssertEqual(Language(url: url, bytes: DocumentFile.plainSize), .plain)
        }
        XCTAssertEqual(Language(url: URL(fileURLWithPath: "a.cpp")), .code(.cpp))
        XCTAssertEqual(Language(url: URL(fileURLWithPath: "a.h")), .code(.c))
    }

    func testMetalTokensAndCallContext() throws {
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        vertex Raster draw(uint id [[vertex_id]], constant float4 *p [[buffer(0)]]) {
            float length = metal::length(p[id].xy);
            return float4(input.position, 1.25e-3f); // 🚀
        }
        kernel void fill(texture2d<half> color, device packed_float3 *out) {}
        """
        try check(.metal, source, [
            (0, "#include", .meta), (0, "<metal_stdlib>", .string),
            (1, "namespace", .keyword), (2, "vertex", .keyword), (2, "draw", .function),
            (2, "vertex_id", .meta), (2, "constant", .keyword), (2, "float4", .builtinType),
            (2, "buffer", .meta), (2, "0", .number), (3, "length", .plain),
            (3, "xy", .plain), (4, "float4", .type), (4, "position", .key),
            (4, "1.25e-3f", .number), (4, "// 🚀", .comment),
            (6, "texture2d", .builtinType), (6, "packed_float3", .builtinType)
        ])
    }

    private func check(_ language: LexicalLanguage, _ source: String, _ tokens: [(Int, String, Kind)]) throws {
        let lines = TextBuffer(string: source).lines
        let index = try XCTUnwrap(LineLexer(language).updated(lines, from: 0, through: .max))
        for (row, token, kind) in tokens {
            let text = String(decoding: lines[row], as: UTF16.self) as NSString
            let range = text.range(of: token)
            let span = try XCTUnwrap(Range(range), token)
            XCTAssertTrue(colors(index, lines, row)[span].allSatisfy { $0 == kind.rawValue }, token)
        }
    }

    func testGLSLStagesAndFences() {
        for ext in ["glsl", "vert", "frag", "vs", "fs", "vsh", "fsh"] {
            let url = URL(fileURLWithPath: "stage." + ext.uppercased())
            let language = Language(url: url)
            XCTAssertEqual(language, .lexical(.glsl))
            XCTAssertEqual(language.lineComment, "//")
            XCTAssertTrue(language.usesBraces)
            XCTAssertEqual(FileIcon.kind(of: url), "glsl")
            XCTAssertEqual(Language(url: url, bytes: DocumentFile.plainSize), .plain)
            let lines = TextBuffer(string: "```\(ext)\nuniform mat4 model;\n```").lines
            let highlighter = Highlighter()
            highlighter.setLanguage(.markdown, lines: lines)
            var kinds = [UInt8]()
            XCTAssertTrue(highlighter.tokenize(1, lines, &kinds))
            XCTAssertEqual(kinds[0], Kind.keyword.rawValue)
            XCTAssertEqual(highlighter.codeLanguage(at: 1, lines), .c)
        }
    }

    func testVertexAndFragmentTokens() throws {
        try check(.glsl, """
        #version 330 core
        layout(location = 0) in vec3 position;
        uniform mat4 projection;
        void main() { gl_Position = projection * vec4(position, 1.0); }
        int index = gl_VertexID;
        """, [
            (0, "#version", .meta), (0, "330", .number), (1, "layout", .keyword),
            (1, "location", .meta), (1, "in", .keyword), (1, "vec3", .builtinType),
            (2, "uniform", .keyword), (2, "mat4", .builtinType), (3, "main", .function),
            (3, "gl_Position", .constant), (3, "vec4", .builtinType), (4, "gl_VertexID", .constant)
        ])
        try check(.glsl, """
        precision mediump float;
        varying vec2 uv;
        uniform sampler2D albedo;
        if (gl_FragCoord.x < 1e-4) discard;
        gl_FragColor = texture2D(albedo, uv.st); // gl_Position
        bool vertex = true;
        vec4 fragment = vec4(0.0);
        """, [
            (0, "precision", .keyword), (0, "mediump", .keyword), (1, "varying", .keyword),
            (2, "sampler2D", .builtinType), (3, "gl_FragCoord", .constant), (3, "1e-4", .number),
            (3, "discard", .keyword), (4, "gl_FragColor", .constant), (4, "texture2D", .function),
            (4, "st", .plain), (4, "gl_Position", .comment), (5, "vertex", .plain),
            (5, "true", .constant), (6, "fragment", .plain)
        ])
        try check(.metal, "float uniform = length(v);", [(0, "uniform", .plain), (0, "length", .function)])
    }

    func testGLSLLayoutContextAcrossEdits() throws {
        let buffer = TextBuffer(string: "layout /* input */\n(location = (2 + 1),\nbinding = 2) uniform samplerCubeShadow sky;\nfloat binding;")
        var index = try XCTUnwrap(LineLexer(.glsl).updated(buffer.lines, from: 0, through: .max))
        XCTAssertEqual(colors(index, buffer.lines, 2)[0], Kind.meta.rawValue)
        XCTAssertEqual(colors(index, buffer.lines, 3)[6], Kind.plain.rawValue)
        for (word, expected) in [("call", Kind.plain), ("layout", .meta)] {
            _ = buffer.replace(Pos(0, 0), Pos(0, buffer.lines.length(0)), with: Array(word.utf16))
            index = try XCTUnwrap(index.updated(buffer.lines, from: 0, through: 0))
            XCTAssertEqual(colors(index, buffer.lines, 2)[0], expected.rawValue)
        }
    }

    func testEditsCarryOnlyOpenCommentsAndAttributes() throws {
        let buffer = TextBuffer(string: "// note\nfloat4 color;\n*/\nfloat x;\n[[\nposition\n]]")
        var index = try XCTUnwrap(LineLexer(.metal).updated(buffer.lines, from: 0, through: .max))
        for (replacement, expected) in [("/*", Kind.comment), ("// /*", .builtinType), (#""/*""#, .builtinType), ("\n/*", .comment)] {
            let end = buffer.replace(Pos(0, 0), Pos(0, buffer.lines.length(0)), with: Array(replacement.utf16)).end
            let lines = buffer.lines
            index = try XCTUnwrap(index.updated(lines, from: 0, through: end.line == 0 ? 0 : .max))
            XCTAssertEqual(colors(index, lines, end.line + 1)[0], expected.rawValue)
            XCTAssertEqual(colors(index, lines, end.line + 3)[0], Kind.keyword.rawValue)
            XCTAssertEqual(colors(index, lines, end.line + 5)[0], Kind.meta.rawValue)
        }
    }

    func testMarkdownAndBothDiffSidesUseMetal() throws {
        let lines = TextBuffer(string: "```msl\nfragment float4 main() {}\n```").lines
        let highlighter = Highlighter()
        highlighter.setLanguage(.markdown, lines: lines)
        var kinds = [UInt8]()
        XCTAssertTrue(highlighter.tokenize(1, lines, &kinds))
        XCTAssertEqual(kinds[0], Kind.keyword.rawValue)
        XCTAssertEqual(highlighter.codeLanguage(at: 1, lines), .cpp)
        try checkDiff("a.metal", before: "vertex float4 a();", after: "fragment half4 b();")
    }

    func testGLSLDiffHighlightsBothRevisions() throws {
        try checkDiff("shader.frag", before: "varying vec2 uv;", after: "in vec2 uv;")
    }

    func testHLSLResourcesSemanticsAndAttributes() throws {
        try check(.hlsl, """
        cbuffer Scene : register(b0) { float4x4 projection; }
        Texture2D<float4> diffuse;
        float4 draw(float2 uv : TEXCOORD0) : SV_Target {
            return diffuse.Sample(samp, uv.xy);
        }
        [numthreads(8, 8, 1)]
        """, [
            (0, "cbuffer", .keyword), (0, "register", .keyword), (0, "float4x4", .builtinType),
            (1, "Texture2D", .builtinType), (2, "TEXCOORD0", .meta), (2, "SV_Target", .meta),
            (3, "Sample", .function), (3, "xy", .plain), (5, "numthreads", .meta)
        ])
        try checkDiff("shader.hlsl", before: "cbuffer A {}", after: "cbuffer B {}")
    }

    func testSceneAndMaterialTokens() throws {
        try check(.usda, """
        #usda 1.0
        def Mesh "Car" (prepend references = @car.usd@</Root>) {
            point3f[] points = [(1.0e-3, 0, 0)] # position
            token inputs:label = "car#1"
        }
        """, [
            (0, "#usda", .meta), (1, "def", .keyword), (1, "Mesh", .builtinType), (1, "@car.usd@", .string),
            (1, "</Root>", .meta), (2, "point3f", .builtinType), (2, "points", .key),
            (2, "1.0e-3", .number), (2, "# position", .comment), (3, "inputs:label", .key), (3, "car#1", .string)
        ])
        try check(.mtl, "newmtl Brass\nKd 0.9 1 1\nmap_Kd -s 1 1 1 base.png # note", [
            (0, "newmtl", .keyword), (0, "Brass", .key), (1, "0.9", .number),
            (2, "-s", .meta), (2, "base.png", .string), (2, "# note", .comment)
        ])
    }

    func testSceneEditsAcrossTripleQuotes() throws {
        let buffer = TextBuffer(string: "doc = '''test\n# inside\n'''\n# outside")
        var index = try XCTUnwrap(LineLexer(.usda).updated(buffer.lines, from: 0, through: .max))
        XCTAssertEqual(colors(index, buffer.lines, 1)[0], Kind.string.rawValue)
        XCTAssertEqual(colors(index, buffer.lines, 3)[0], Kind.comment.rawValue)
        _ = buffer.replace(Pos(0, 0), Pos(0, 13), with: [])
        index = try XCTUnwrap(index.updated(buffer.lines, from: 0, through: 0))
        XCTAssertEqual(colors(index, buffer.lines, 1)[0], Kind.comment.rawValue)
        XCTAssertEqual(colors(index, buffer.lines, 3)[0], Kind.string.rawValue)
    }

    func testIgnoreGlobsAndEscapes() throws {
        try check(.gitignore, "# note\n!src/**/[a-z]?.log\n\\#file\n\\!important", [
            (0, "# note", .comment), (1, "!", .keyword), (1, "**", .constant), (1, "[a-z]?", .constant),
            (2, "\\#", .meta), (3, "\\!", .meta), (3, "important", .plain)
        ])
    }

    func testLexicalFileNamesAndIcons() {
        for (file, dialect, icon) in [
            ("view.usda", LexicalLanguage.usda, "model"), ("view.usd", .usda, "model"),
            ("car.mtl", .mtl, "mtl"), ("app.HLSLI", .hlsl, "hlsl"), ("scene.hlsl", .hlsl, "hlsl"),
            (".gitignore", .gitignore, "ignore"), (".dockerignore", .gitignore, "ignore")
        ] {
            let url = URL(fileURLWithPath: file)
            XCTAssertEqual(Language(url: url), .lexical(dialect), file)
            XCTAssertEqual(FileIcon.kind(of: url), icon, file)
            XCTAssertEqual(Language(url: url, bytes: DocumentFile.plainSize), .plain, file)
        }
    }

    private func checkDiff(_ path: String, before: String, after: String) throws {
        var patch = CommitDiff(lines: TextBuffer(string: "@@ -1 +1 @@\n-\(before)\n+\(after)").lines)
        patch.prepareSyntax(path: path, previous: nil) { _ in nil }
        for (row, source) in [patch.before, patch.after].enumerated() {
            let colors = CommitDiff.Colors(try XCTUnwrap(source)) {}
            var kinds = [UInt8]()
            XCTAssertTrue(colors.color(row, number: 1, length: patch.lines.length(row), into: &kinds))
            XCTAssertEqual(kinds[0], Kind.keyword.rawValue)
        }
    }
}
