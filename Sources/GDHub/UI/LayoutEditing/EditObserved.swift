import SwiftUI

/// A drawn view that reads an `EditableLayout` it does not own (the page of a listed controller hands one to its drawing, or nil): while the layout
/// or what the editor shows (Edit layout on or off, Labels or Zones, the zoom, a zone being dragged) changes, `content` is made again. The views
/// of the Envision's page observe its device for the same changes; a drawing that takes the edit as a plain value would be skipped by SwiftUI when
/// only the editor changed, because none of its other inputs did.
struct EditObserved<Content: View>: View {
    @ObservedObject var edit: EditableLayout
    let content: () -> Content

    init(_ edit: EditableLayout, @ViewBuilder content: @escaping () -> Content) {
        self.edit = edit
        self.content = content
    }

    var body: some View { content() }
}

/// The same for the editor's own state, which changes much more often (every selection, every update of a drag): only the label layer of a view
/// takes it, as the Envision's `CalloutLayer` does.
struct EditorObserved<Content: View>: View {
    @ObservedObject var editor: LayoutEditor
    let content: () -> Content

    init(_ editor: LayoutEditor, @ViewBuilder content: @escaping () -> Content) {
        self.editor = editor
        self.content = content
    }

    var body: some View { content() }
}
