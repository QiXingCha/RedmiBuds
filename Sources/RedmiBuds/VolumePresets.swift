import Foundation

/// Match what is visible on the buttons, but keep the original device
/// values so restoring a preset doesn't round a hardware step twice.
struct VolumePresets: Equatable {
    static let capacity = 3
    private static let key = "headphoneVolumePresets"
    private static let legacyKey = "favoriteHeadphoneVolume"
    private(set) var values: [Float] = []

    init(_ levels: [Float] = []) {
        for level in levels where (0...1).contains(level) && index(matching: level) == nil {
            values.append(level)
            if values.count == Self.capacity { break }
        }
        values.sort()
    }

    init(preferences: UserDefaults?) {
        func level(_ raw: Any?) -> Float? {
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  (0...1).contains(number.doubleValue) else { return nil }
            return number.floatValue
        }
        if let levels = preferences?.array(forKey: Self.key) {
            self.init(levels.compactMap(level))
        } else if let legacy = level(preferences?.object(forKey: Self.legacyKey)) {
            self.init([legacy])
        } else {
            self.init()
        }
    }

    func save(to preferences: UserDefaults?) {
        preferences?.set(values, forKey: Self.key)
        preferences?.removeObject(forKey: Self.legacyKey)
    }

    func index(matching level: Float) -> Int? {
        let percent = (level * 100).rounded()
        return values.firstIndex { ($0 * 100).rounded() == percent }
    }

    func adding(_ level: Float, replacing old: Float?) -> Self {
        guard (0...1).contains(level), index(matching: level) == nil else { return self }
        if let old, !values.contains(old) { return self }
        let kept = values.filter { $0 != old }
        guard kept.count < Self.capacity else { return self }
        return Self(kept + [level])
    }

    func removing(_ level: Float) -> Self {
        Self(values.filter { $0 != level })
    }
}
