import SwiftUI
import UIKit

struct ExportShareSheet: UIViewControllerRepresentable {
    let urls: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        // File URLs let the receiving activity stream the completed files;
        // sharing does not recreate every export as a UIImage or Data.
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
