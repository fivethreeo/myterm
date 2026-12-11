import ActivityKit
import SwiftUI
import WidgetKit

@main
struct SSHActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SSHActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 4) {
                Label("MyTerm SSH", systemImage: "terminal")
                    .font(.headline)
                address(context.attributes)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("MyTerm SSH", systemImage: "terminal")
                }
                DynamicIslandExpandedRegion(.bottom) {
                    address(context.attributes)
                }
            } compactLeading: {
                terminalIcon
            } compactTrailing: {
                Text("SSH")
            } minimal: {
                terminalIcon
            }
        }
    }

    private var terminalIcon: some View {
        Image(systemName: "terminal")
            .accessibilityLabel("MyTerm SSH")
    }

    private func address(_ attributes: SSHActivityAttributes) -> some View {
        Text(verbatim: attributes.address)
            .font(.body.monospaced())
            .lineLimit(2)
            .truncationMode(.middle)
            .privacySensitive()
    }
}
