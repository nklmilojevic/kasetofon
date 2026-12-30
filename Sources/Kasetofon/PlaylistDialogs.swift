import AppKit
import SpotifyWebAPI

@MainActor
enum PlaylistDialogs {
    static func promptCreate() -> (name: String, description: String, isPublic: Bool)? {
        let alert = NSAlert()
        alert.messageText = "New Playlist"
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")

        let nameField = NSTextField(string: "")
        nameField.placeholderString = "Playlist name"
        let descriptionField = NSTextField(string: "")
        descriptionField.placeholderString = "Description (optional)"
        let publicToggle = NSButton(checkboxWithTitle: "Public playlist", target: nil, action: nil)
        publicToggle.state = .off

        alert.accessoryView = makeForm([nameField, descriptionField, publicToggle])
        alert.window.initialFirstResponder = nameField

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let description = descriptionField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return (name, description, publicToggle.state == .on)
    }

    static func promptEdit(_ playlist: Playlist) -> (name: String, description: String)? {
        let alert = NSAlert()
        alert.messageText = "Edit Playlist Details"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")

        let nameField = NSTextField(string: playlist.name)
        nameField.placeholderString = "Playlist name"
        let descriptionField = NSTextField(string: playlist.description ?? "")
        descriptionField.placeholderString = "Description (optional)"

        alert.accessoryView = makeForm([nameField, descriptionField])
        alert.window.initialFirstResponder = nameField

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let description = descriptionField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return (name, description)
    }

    static func confirmDelete(_ playlist: Playlist, isOwned: Bool) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        if isOwned {
            alert.messageText = "Delete “\(playlist.name)”?"
            alert.informativeText = "This removes the playlist from your library."
            alert.addButton(withTitle: "Delete")
        } else {
            alert.messageText = "Remove “\(playlist.name)” from Library?"
            alert.informativeText = "You can add it back to your library later."
            alert.addButton(withTitle: "Remove")
        }
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func confirmDelete(_ playlists: [Playlist], ownedCount: Int) -> Bool {
        guard !playlists.isEmpty else { return false }
        if playlists.count == 1 {
            return confirmDelete(playlists[0], isOwned: ownedCount > 0)
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        if ownedCount == playlists.count {
            alert.messageText = "Delete \(playlists.count) Playlists?"
            alert.informativeText = "This removes the selected playlists from your library."
            alert.addButton(withTitle: "Delete")
        } else if ownedCount == 0 {
            alert.messageText = "Remove \(playlists.count) Playlists from Library?"
            alert.informativeText = "You can add them back to your library later."
            alert.addButton(withTitle: "Remove")
        } else {
            alert.messageText = "Remove \(playlists.count) Playlists?"
            alert.informativeText = "This deletes \(ownedCount) owned and removes \(playlists.count - ownedCount) saved playlists from your library."
            alert.addButton(withTitle: "Remove")
        }
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func promptOpenLink(initial: String? = nil) -> String? {
        let alert = NSAlert()
        alert.messageText = "Open Spotify Link"
        alert.informativeText = "Paste an open.spotify.com, spotify.link, or spotify: URL."
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")

        let field = NSTextField(string: initial ?? "")
        field.placeholderString = "https://open.spotify.com/..."
        alert.accessoryView = makeForm([field], width: 360)
        alert.window.initialFirstResponder = field

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private static func makeForm(_ fields: [NSView], width: CGFloat = 300) -> NSView {
        let stack = NSStackView(views: fields)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        for field in fields where field is NSTextField {
            field.widthAnchor.constraint(equalToConstant: width).isActive = true
        }
        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 1))
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        container.layoutSubtreeIfNeeded()
        container.frame.size = container.fittingSize
        return container
    }
}
