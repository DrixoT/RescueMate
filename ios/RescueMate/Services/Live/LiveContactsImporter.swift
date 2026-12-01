import ContactsUI
import Foundation
import RescueMateCore
import UIKit

final class LiveContactsImporter: NSObject, ContactsImporter, CNContactPickerDelegate {
    private var picker: CNContactPickerViewController?
    private var pending: CheckedContinuation<PickedContact?, any Error>?
    private var requestID: UUID?

    /// The system sends the chosen phone property or cancellation to this main-actor delegate.
    /// No address-book permission is required for this picker.
    func pick() async throws -> PickedContact? {
        try Task.checkCancellation()
        guard pending == nil else { throw LiveServiceError.pickerBusy }
        guard let presenter = Self.presenter(), !presenter.isBeingDismissed, !presenter.isBeingPresented else {
            throw LiveServiceError.pickerUnavailable
        }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reply in
                let picker = CNContactPickerViewController()
                picker.displayedPropertyKeys = [CNContactPhoneNumbersKey]
                picker.predicateForEnablingContact = NSPredicate(format: "phoneNumbers.@count > 0")
                picker.predicateForSelectionOfContact = NSPredicate(format: "phoneNumbers.@count == 1")
                picker.predicateForSelectionOfProperty = NSPredicate(format: "key == %@", CNContactPhoneNumbersKey)
                picker.delegate = self
                self.picker = picker
                pending = reply
                requestID = id
                presenter.present(picker, animated: true)
            }
        } onCancel: {
            Task { @MainActor in
                guard self.requestID == id, let picker = self.picker else { return }
                picker.dismiss(animated: true)
                self.finish(picker, .failure(CancellationError()))
            }
        }
    }

    func contactPickerDidCancel(_ picker: CNContactPickerViewController) {
        finish(picker, .success(nil))
    }

    func contactPicker(_ picker: CNContactPickerViewController, didSelect contact: CNContact) {
        let number = contact.isKeyAvailable(CNContactPhoneNumbersKey) ? contact.phoneNumbers.first?.value : nil
        finish(picker, selection(contact, phone: number))
    }

    func contactPicker(_ picker: CNContactPickerViewController, didSelect property: CNContactProperty) {
        finish(picker, selection(property.contact, phone: property.value as? CNPhoneNumber))
    }

    private func selection(_ contact: CNContact, phone: CNPhoneNumber?) -> Result<PickedContact?, any Error> {
        guard let phone else { return .failure(LiveServiceError.invalidContact("Choose a phone number.")) }
        let keys = CNContactFormatter.descriptorForRequiredKeys(for: .fullName)
        let fullName = contact.areKeysAvailable([keys]) ? CNContactFormatter.string(from: contact, style: .fullName) : nil
        do {
            let name = try Validation.name(fullName ?? "")
            let number = try Validation.phone(phone.stringValue)
            return .success(PickedContact(name: name, phoneNumbers: [number]))
        } catch {
            return .failure(LiveServiceError.invalidContact(error.message))
        }
    }

    private func finish(_ picker: CNContactPickerViewController, _ result: Result<PickedContact?, any Error>) {
        guard self.picker === picker, let pending else { return }
        picker.delegate = nil
        self.picker = nil
        self.pending = nil
        requestID = nil
        pending.resume(with: result)
    }

    private static func presenter() -> UIViewController? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }.compactMap(\.keyWindow)
        guard windows.count == 1, var controller = windows.first?.rootViewController else { return nil }
        while let presented = controller.presentedViewController { controller = presented }
        return controller.viewIfLoaded?.window != nil ? controller : nil
    }
}
