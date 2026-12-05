import Foundation

extension ControlLayout {
    /// The file name (without extension) of a device's bundled layout: `<device id>-layout`, by convention. The Envision's is
    /// `envision-pro-layout`, which is also its device id plus "-layout".
    static func bundledLayoutName(forDevice id: String) -> String { "\(id)-layout" }

    /// The bundled drawing of a device by its id, or nil when the app has none for it (or it cannot be decoded). Read-only and never
    /// merged with any lights description: what the file holds is what is drawn. Nothing here knows which devices have one.
    static func loadBundled(forDevice id: String, bundle: Bundle = .module) -> ControlLayout? {
        guard let url = bundle.url(forResource: bundledLayoutName(forDevice: id), withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ControlLayout.self, from: data)
    }
}
