import Foundation

/// Pro Tools-style effect categories.
public enum Categories {
    public static let all = [
        "Dynamics", "EQ", "Reverb", "Delay", "Modulation", "Harmonic", "Pitch Shift",
        "Sound Field", "Noise Reduction", "DeEss", "Meter", "Effect",
    ]
    public static let fallback = "Effect"
}

public enum Classifier {
    // MARK: Manufacturer

    private static let vendorAliases: [String: String] = [
        "analogobsession": "Analog Obsession",
        "universal audio (uadx)": "Universal Audio",
        "uadx": "Universal Audio",
        "pspaudioware": "PSP Audioware",
        "chowdsp": "Chowdhury DSP",
        "valhalla dsp": "Valhalla DSP",
        "fabfilter software instruments": "FabFilter",
        "native instruments gmbh": "Native Instruments",
        "image line": "Image-Line",
        "imageline": "Image-Line",
        "izotope, inc.": "iZotope",
        "soundtoys, inc.": "Soundtoys",
    ]

    /// Tidies a vendor string from FL Studio's scan ("Valhalla DSP, LLC" -> "Valhalla DSP").
    public static func normalizeVendor(_ raw: String) -> String {
        var v = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let alias = vendorAliases[v.lowercased()] { return alias }
        v = v.replacingOccurrences(
            of: #",?\s+(LLC|L\.L\.C\.|Inc\.?|Ltd\.?|GmbH|Limited|Corp\.?|S\.?A\.?S\.?|AB|Oy|Co\.)$"#,
            with: "", options: [.regularExpression, .caseInsensitive])
        if let alias = vendorAliases[v.lowercased()] { return alias }
        return v.isEmpty ? "Unknown" : v
    }

    /// Drops channel-layout suffixes so "C4 Mono" and "C4 Stereo" both match "C4".
    public static func baseName(_ name: String) -> String {
        var n = name
        let suffix = #"\s*\(?\b(mono-stereo|mono|stereo|live|5\.0-5\.1|5\.1|5\.0)\)?$"#
        while let r = n.range(of: suffix, options: [.regularExpression, .caseInsensitive]), r.lowerBound > n.startIndex {
            n.removeSubrange(r)
        }
        return n.trimmingCharacters(in: .whitespaces)
    }

    /// Known plugins, also reachable by base name ("sslchannel" finds "SSLChannel Stereo").
    static let knownByBase: [String: KnownPlugin] = {
        var out: [String: KnownPlugin] = [:]
        for (key, value) in KnownPlugins.table { out[baseName(key)] = out[baseName(key)] ?? value }
        return out
    }()

    static func known(_ name: String) -> KnownPlugin? {
        let key = name.lowercased()
        return KnownPlugins.table[key] ?? knownByBase[baseName(key)]
    }

    private static let prefixVendors: [(String, String)] = [
        ("uaudio_", "Universal Audio"), ("uadx ", "Universal Audio"), ("bx_", "Plugin Alliance"),
        ("khs ", "Kilohearts"), ("fruity ", "Image-Line"), ("vfx ", "Image-Line"),
        ("valhalla", "Valhalla DSP"), ("fabfilter ", "FabFilter"), ("ozone ", "iZotope"),
        ("neutron ", "iZotope"), ("nectar ", "iZotope"), ("rx ", "iZotope"), ("tdr ", "Tokyo Dawn Labs"),
        ("cla", "Waves"), ("ssl", "SSL"),
    ]

    /// Last-resort manufacturer from well-known name prefixes.
    static func vendorFromName(_ name: String) -> String? {
        let lower = name.lowercased()
        return prefixVendors.first { lower.hasPrefix($0.0) }?.1
    }

    /// Makes a string safe to use as a folder name.
    public static func folderName(_ s: String) -> String {
        let cleaned = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty || cleaned.hasPrefix(".") ? "Unknown" : cleaned
    }

    // MARK: Category from plugin metadata

    private static let vst3Map: [(String, String)] = [
        ("eq", "EQ"), ("filter", "EQ"), ("dynamics", "Dynamics"), ("reverb", "Reverb"),
        ("delay", "Delay"), ("modulation", "Modulation"), ("distortion", "Harmonic"),
        ("pitch shift", "Pitch Shift"), ("spatial", "Sound Field"), ("surround", "Sound Field"),
        ("restoration", "Noise Reduction"), ("analyzer", "Meter"),
    ]

    /// Maps VST3 sub-categories / AU tags ("Fx|Dynamics", "EQ") to our categories.
    static func categories(fromTags tags: [String]) -> [String] {
        var out: [String] = []
        for tag in tags {
            for part in tag.split(separator: "|") {
                let p = part.trimmingCharacters(in: .whitespaces).lowercased()
                if let hit = vst3Map.first(where: { $0.0 == p }), !out.contains(hit.1) { out.append(hit.1) }
            }
        }
        // "Fx|Filter|EQ" should be one category, not two.
        return Array(out.prefix(1))
    }

    /// Reads categories from a plugin bundle: VST3 moduleinfo.json, AU Info.plist tags,
    /// or a single unambiguous "Fx|..." string inside a VST3 binary.
    static func metadataCategories(bundlePath: String, kind: PluginKind = .effects) -> [String] {
        let categories: ([String]) -> [String] = kind == .effects
            ? { Classifier.categories(fromTags: $0) } : { InstrumentCategories.categories(fromTags: $0) }
        let marker = kind == .effects ? "Fx" : "Instrument"
        let fm = FileManager.default
        let bundle = URL(fileURLWithPath: bundlePath)
        guard fm.fileExists(atPath: bundle.path) else { return [] }
        let contents = bundle.appendingPathComponent("Contents")

        if bundle.pathExtension.lowercased() == "vst3" {
            let moduleInfo = contents.appendingPathComponent("Resources/moduleinfo.json")
            if let data = try? Data(contentsOf: moduleInfo),
               let json = try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed]) as? [String: Any],
               let classes = json["Classes"] as? [[String: Any]] {
                let tags = classes.compactMap { $0["Sub Categories"] as? [String] }.flatMap { $0 }
                let cats = categories(tags.filter { $0 != "Fx" && $0 != "Instrument" })
                if !cats.isEmpty { return cats }
            }
            let macos = contents.appendingPathComponent("MacOS")
            if let bin = (try? fm.contentsOfDirectory(at: macos, includingPropertiesForKeys: [.fileSizeKey]))?.first,
               let size = try? bin.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 80_000_000,
               let data = try? Data(contentsOf: bin, options: .mappedIfSafe) {
                let runs = subcategoryStrings(in: data, prefix: marker)
                // Several strings means a shared vendor library: not trustworthy.
                if runs.count == 1 { return categories(Array(runs)) }
            }
        }
        if bundle.pathExtension.lowercased() == "component" {
            let plist = contents.appendingPathComponent("Info.plist")
            if let data = try? Data(contentsOf: plist),
               let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
               let comps = dict["AudioComponents"] as? [[String: Any]] {
                let tags = comps.compactMap { $0["tags"] as? [String] }.flatMap { $0 }
                return categories(tags)
            }
        }
        return []
    }

    /// Finds null-terminated "Fx|..." strings in a binary without walking every byte.
    static func subcategoryStrings(in data: Data, prefix: String = "Fx") -> Set<String> {
        let marker = Data("\0\(prefix)|".utf8)
        var found = Set<String>()
        var searchStart = data.startIndex
        while found.count < 8, let hit = data.range(of: marker, in: searchStart..<data.endIndex) {
            let start = hit.lowerBound + 1
            var end = start
            while end < data.endIndex, end - start < 64, data[end] != 0 { end += 1 }
            searchStart = hit.upperBound
            guard end < data.endIndex, data[end] == 0 else { continue }
            let s = String(decoding: data[start..<end], as: UTF8.self)
            if s.range(of: "^\(prefix)(\\|[A-Za-z ]+)+$", options: .regularExpression) != nil { found.insert(s) }
        }
        return found
    }

    // MARK: Category from name

    private static let keywordRules: [(pattern: String, categories: [String])] = [
        (#"channel ?strip|\bchannel\b|console|\bstrip\b"#, ["Dynamics", "EQ"]),
        (#"de-?ess|sibilan|s-?tamer"#, ["DeEss"]),
        (#"de-?noise|denois|de-?reverb|de-?click|de-?hum|de-?crackl|clarity vx|\brx\b|restor|unveil"#, ["Noise Reduction"]),
        (#"auto-?tune|auto-?key|pitch|tune real|vocal bender|alterboy|harmoniz|melodyne|formant|\bnewtone\b"#, ["Pitch Shift"]),
        (#"meter|analy[sz]|insight|mastercheck|\btuner\b|loudness|scope|spectro|\bspan\b|wave candy|\bclock\b"#, ["Meter"]),
        (#"reverb|verb\b|verb|plate|\broom|\bhall\b|chamber|convol|shimmer|space ?blender|\bspring"#, ["Reverb"]),
        (#"delay|echo|doubler|\bdly\b"#, ["Delay"]),
        (#"chorus|flang|phaser|phasis|ensemble|microshift|modulat|ubermod|tremolo|vibrato|rotary|leslie|dimension"#, ["Modulation"]),
        (#"\beq|eq\b|equali|filter|kirchhoff|pultec|pro-q"#, ["EQ"]),
        (#"compress|\bcomp\b|limit|\bgate\b|transient|clip|expander|level(l)?er|maximi|dynamic|multiband|squash|kickstart|duck|sidechain|1176|la-?2a|fairchild|opto|\bvca\b|\bbus\b|glue|god particle"#, ["Dynamics"]),
        (#"saturat|exciter|tape|decapitator|drive|distort|radiator|tube|valve|crush|lo-?fi|vhs|fuzz|preamp|\bpre\b|\bamp\b|warm|colou?r|waveshap|distructor|hardcore"#, ["Harmonic"]),
        (#"imager|\bpan|stereo ?(width|shaper|enhanc|imag)|wider|\bwide\b|headphone|binaural|\b3d\b|spatial|surround|mid ?side|haas|\bbalance\b|\bcenter\b"#, ["Sound Field"]),
    ]

    static func keywordCategories(for name: String) -> [String]? {
        for rule in keywordRules where name.range(of: rule.pattern, options: [.regularExpression, .caseInsensitive]) != nil {
            return rule.categories
        }
        return nil
    }
}
