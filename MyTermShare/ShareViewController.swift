import SwiftUI
import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private var started = false
    private var content: UIViewController?

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        guard providers.count == 1, let provider = providers.first else {
            showFailure(UploadInputError.invalidFile)
            return
        }

        show(ProgressView("Opening shared file…").padding())
        let finish: @Sendable (Result<SharedUploadFile, Error>) -> Void = { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch result {
                case .success(let file):
                    show(SharedUploadView(file: file, settings: ShareSettings.read(), close: { [weak self] in
                        self?.extensionContext?.completeRequest(returningItems: nil)
                    }))
                case .failure(let error):
                    showFailure(error)
                }
            }
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
                if let error {
                    finish(.failure(error))
                } else if let url = item as? URL {
                    finish(Result { try SharedUploadFile(source: url) })
                } else {
                    finish(.failure(UploadInputError.invalidFile))
                }
            }
        } else if let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .data) == true }) {
            provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                if let url {
                    // The provider removes its temporary file when this callback returns.
                    finish(Result { try SharedUploadFile(source: url) })
                } else {
                    finish(.failure(error ?? UploadInputError.invalidFile))
                }
            }
        } else {
            finish(.failure(UploadInputError.invalidFile))
        }
    }

    private func showFailure(_ error: Error) {
        show(NavigationStack {
            Form { Text(error.localizedDescription) }
                .navigationTitle("Cannot Open File")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) }
                    }
                }
        })
    }

    private func show<V: View>(_ rootView: V) {
        if let content {
            content.willMove(toParent: nil)
            content.view.removeFromSuperview()
            content.removeFromParent()
        }
        let child = UIHostingController(rootView: rootView)
        view.backgroundColor = .systemBackground
        addChild(child)
        child.view.frame = view.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(child.view)
        child.didMove(toParent: self)
        content = child
    }
}
