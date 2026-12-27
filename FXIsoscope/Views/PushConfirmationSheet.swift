import SwiftUI

/// The question before a nanoagent pushes: the repo, the last commit message when known, and
/// Allow or Cancel.
struct PushConfirmationSheet: View {
  let question: PushConfirmation.Question
  let answer: (Bool) -> Void

  var body: some View {
    VStack(spacing: 16) {
      Image(systemName: "arrow.up.circle")
        .font(.system(size: 40))
        .foregroundStyle(.tint)
      Text("Push \(question.repo)?")
        .font(.title3.bold())
      if let message = question.message {
        VStack(alignment: .leading, spacing: 4) {
          Text("Last commit").font(.caption).foregroundStyle(.secondary)
          Text(message).font(.body).lineLimit(6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
      } else {
        Text("The agent wants Working Copy to push this repo's commits to its remote.")
          .multilineTextAlignment(.center)
          .foregroundStyle(.secondary)
      }
      HStack(spacing: 12) {
        Button("Cancel", role: .cancel) { answer(false) }
          .buttonStyle(.bordered)
          .frame(maxWidth: .infinity)
          .accessibilityIdentifier("nano-push-cancel")
        Button("Allow") { answer(true) }
          .buttonStyle(.borderedProminent)
          .frame(maxWidth: .infinity)
          .accessibilityIdentifier("nano-push-allow")
      }
      .controlSize(.large)
    }
    .padding(24)
    .presentationDetents([.medium])
    .accessibilityIdentifier("nano-push-confirmation")
  }
}
