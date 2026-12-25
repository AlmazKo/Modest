/// Languages that only need colours. The base language supplies editing conventions.
enum LexicalLanguage: String {
    case metal, glsl, hlsl, usda, mtl, gitignore

    init?(name: String) {
        switch name {
        case "metal", "msl": self = .metal
        case "glsl", "vert", "frag", "vsh", "fsh", "vs", "fs": self = .glsl
        case "hlsl", "hlsli", "fx", "fxh": self = .hlsl
        case "usd", "usda": self = .usda
        case "mtl": self = .mtl
        case "gitignore", "npmignore", "dockerignore", ".gitignore", ".npmignore", ".dockerignore": self = .gitignore
        default: return nil
        }
    }

    var needsIndex: Bool { self != .gitignore && self != .mtl }

    enum Attributes { case doubleBrackets, layout, none }
    var attributes: Attributes {
        switch self {
        case .metal: return .doubleBrackets
        case .glsl: return .layout
        default: return .none
        }
    }

    var base: CodeLanguage {
        switch self {
        case .metal, .hlsl: return .cpp
        case .usda, .mtl, .gitignore: return .properties
        case .glsl: return .c
        }
    }

    private static let cppKeywords: Set<String> = {
        let grammar = CodeLanguage.cpp.grammar
        var words: Set<String> = ["auto", "bool", "char", "double", "float", "int", "void", "true", "false", "this"]
        for id in 0..<ts_language_symbol_count(grammar) {
            let symbol = TSSymbol(id)
            guard ts_language_symbol_type(grammar, symbol) == TSSymbolTypeAnonymous,
                  let name = ts_language_symbol_name(grammar, symbol), name.pointee > 0 else { continue }
            let word = String(cString: name)
            if word.first?.isLetter == true { words.insert(word) }
        }
        return words
    }()

    private static let metalKeywords: Set<String> = [
        "vertex", "fragment", "kernel", "mesh", "object", "visible", "intersection",
        "constant", "device", "thread", "threadgroup", "threadgroup_imageblock",
        "ray_data", "object_data", "imageblock", "patch_control_point", "patch_control_point_out"
    ]

    private static let metalTypes: Set<String> = {
        var types: Set<String> = [
            "metal", "array", "array_ref", "sampler", "sampler_compare", "size_t", "ptrdiff_t", "access",
            "atomic_bool", "atomic_int", "atomic_uint", "atomic_ulong", "atomic_float",
            "texture1d", "texture1d_array", "texture2d", "texture2d_array", "texture2d_ms", "texture2d_ms_array",
            "texture3d", "texturecube", "texturecube_array", "texture_buffer", "depth2d", "depth2d_array",
            "depth2d_ms", "depth2d_ms_array", "depthcube", "depthcube_array"
        ]
        for scalar in ["bool", "char", "uchar", "short", "ushort", "int", "uint", "long", "ulong", "half", "float", "bfloat"] {
            types.insert(scalar)
            for n in 2...4 {
                types.insert("\(scalar)\(n)")
                types.insert("packed_\(scalar)\(n)")
                if scalar == "half" || scalar == "float" {
                    for m in 2...4 { types.insert("\(scalar)\(n)x\(m)") }
                }
            }
        }
        return types
    }()

    private static let hlslKeywords: Set<String> = [
        "cbuffer", "tbuffer", "register", "packoffset", "groupshared", "globallycoherent",
        "in", "out", "inout", "uniform", "precise", "row_major", "column_major", "discard",
        "linear", "centroid", "nointerpolation", "noperspective", "sample", "snorm", "unorm",
        "technique", "technique10", "technique11", "pass", "compile", "sampler_state"
    ]

    private static let hlslTypes: Set<String> = {
        var types: Set<String> = [
            "vector", "matrix", "sampler", "sampler2D", "samplerCUBE", "SamplerState",
            "SamplerComparisonState", "AppendStructuredBuffer", "ConsumeStructuredBuffer",
            "TextureCube", "TextureCubeArray", "Texture2DMS", "Texture2DMSArray", "RayDesc",
            "RaytracingAccelerationStructure", "InputPatch", "OutputPatch", "TriangleStream"
        ]
        for scalar in ["bool", "int", "uint", "dword", "half", "float", "double", "min16float",
                       "min10float", "min16int", "min12int", "min16uint", "int16_t", "uint16_t", "float16_t"] {
            types.insert(scalar)
            for n in 1...4 {
                types.insert("\(scalar)\(n)")
                for m in 1...4 { types.insert("\(scalar)\(n)x\(m)") }
            }
        }
        for resource in ["Buffer", "StructuredBuffer", "ByteAddressBuffer", "Texture1D", "Texture2D",
                         "Texture3D", "Texture1DArray", "Texture2DArray"] {
            types.insert(resource)
            types.insert("RW" + resource)
        }
        return types
    }()

    private static let glslKeywords: Set<String> = [
        "if", "else", "switch", "case", "default", "for", "while", "do", "continue", "break",
        "return", "discard", "struct", "const", "in", "out", "inout", "uniform", "buffer",
        "attribute", "varying", "layout", "precision", "lowp", "mediump", "highp", "invariant",
        "precise", "smooth", "flat", "noperspective", "centroid", "sample", "patch", "subroutine",
        "shared", "coherent", "volatile", "restrict", "readonly", "writeonly"
    ]

    private static let glslTypes: Set<String> = {
        var types: Set<String> = [
            "void", "bool", "int", "uint", "float", "double", "atomic_uint", "samplerExternalOES"
        ]
        for n in 2...4 {
            for prefix in ["", "b", "i", "u", "d"] { types.insert("\(prefix)vec\(n)") }
            for prefix in ["mat", "dmat"] {
                types.insert("\(prefix)\(n)")
                for m in 2...4 { types.insert("\(prefix)\(n)x\(m)") }
            }
        }
        for shape in ["1D", "2D", "3D", "Cube", "1DArray", "2DArray", "CubeArray",
                      "2DRect", "2DMS", "2DMSArray", "Buffer"] {
            for prefix in ["", "i", "u"] {
                types.insert(prefix + "sampler" + shape)
                types.insert(prefix + "image" + shape)
            }
            if !["3D", "2DMS", "2DMSArray", "Buffer"].contains(shape) {
                types.insert("sampler" + shape + "Shadow")
            }
        }
        return types
    }()

    func word(_ name: String, call: Bool, previous: UInt16) -> Kind {
        if previous == 46 {
            if call { return .function }
            if name.utf8.count <= 4 && (name.allSatisfy("xyzw".contains) || name.allSatisfy("rgba".contains)
                || (self == .glsl && name.allSatisfy("stpq".contains))) {
                return .plain
            }
            return .key
        }
        switch self {
        case .usda, .mtl, .gitignore: return .plain
        case .hlsl:
            if previous == 91 && call { return .meta }
            if name.hasPrefix("SV_") || (previous == 58 && name == name.uppercased()) { return .meta }
            if Self.hlslTypes.contains(name) { return .builtinType }
            if Self.cppKeywords.contains(name) || Self.hlslKeywords.contains(name) { return .keyword }
        case .metal:
            if Self.cppKeywords.contains(name) || Self.metalKeywords.contains(name) { return .keyword }
            if Self.metalTypes.contains(name) { return call ? .type : .builtinType }
        case .glsl:
            if name.hasPrefix("gl_") || name == "true" || name == "false" { return .constant }
            if Self.glslKeywords.contains(name) { return .keyword }
            if Self.glslTypes.contains(name) { return .builtinType }
        }
        if call { return .function }
        if let first = name.utf8.first, (65...90).contains(first) {
            return name == name.uppercased() ? .constant : .builtinType
        }
        return .plain
    }
}
