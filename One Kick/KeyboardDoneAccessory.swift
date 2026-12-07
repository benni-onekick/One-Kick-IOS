//
//  KeyboardDoneAccessory.swift
//  One Kick
//
//  Hängt app-weit eine „Fertig"-Leiste über jede Tastatur, damit sich die Tastatur nach dem
//  Tippen überall einklappen lässt — auch in Sheets, ohne jede View einzeln anzupassen.
//

import SwiftUI
import UIKit

@MainActor
enum KeyboardDoneAccessory {
    private static var observers: [NSObjectProtocol] = []

    static func install() {
        guard observers.isEmpty else { return }
        observers = [
            NotificationCenter.default.addObserver(
                forName: UITextField.textDidBeginEditingNotification, object: nil, queue: .main
            ) { note in
                MainActor.assumeIsolated { attach(to: note.object as? UITextField) }
            },
            NotificationCenter.default.addObserver(
                forName: UITextView.textDidBeginEditingNotification, object: nil, queue: .main
            ) { note in
                MainActor.assumeIsolated { attach(to: note.object as? UITextView) }
            }
        ]
    }

    private static func attach(to field: UITextField?) {
        guard let field, field.inputAccessoryView == nil else { return }
        field.inputAccessoryView = makeToolbar()
        field.reloadInputViews()
    }

    private static func attach(to view: UITextView?) {
        guard let view, view.inputAccessoryView == nil else { return }
        view.inputAccessoryView = makeToolbar()
        view.reloadInputViews()
    }

    private static func makeToolbar() -> UIToolbar {
        let toolbar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        toolbar.barStyle = .black
        let done = UIBarButtonItem(
            title: LanguageManager.shared.t("action.done"),
            primaryAction: UIAction { _ in
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                to: nil, from: nil, for: nil)
            }
        )
        done.tintColor = UIColor(Color.oneKickNeon)
        done.style = .done
        toolbar.items = [UIBarButtonItem(systemItem: .flexibleSpace), done]
        toolbar.sizeToFit()
        return toolbar
    }
}
