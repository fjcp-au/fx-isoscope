/// A composer's text, and the field it's drawn in. iOS's multi-line `TextField` doesn't
/// always take its binding being reset to "" while its keyboard session is live (dictation
/// or autocorrect still composing): the sent text stayed on screen, looking editable, until
/// something else redrew the field (8 Nov). So sending also gives the field a new
/// identity (`field`, the view's `.id`): a fresh, empty field, focused again for the next
/// message.
struct ComposerDraft: Equatable {
  var text: String
  /// The field's identity; a new one on every send.
  private(set) var field = 0

  init(text: String = "") { self.text = text }

  /// The text, with nothing but whitespace.
  var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  /// Takes the text to send, leaving the composer empty, in a new field.
  mutating func take() -> String {
    let sent = text
    text = ""
    field += 1
    return sent
  }

  /// Text coming back (refused, or taken off the queue): after anything typed meanwhile.
  mutating func restore(_ returned: String) {
    text = text.isEmpty ? returned : text + "\n" + returned
  }

  /// Text dictated with FXDictate (`DictateButton`): after the draft, a space between them
  /// unless the draft is empty or already ends in whitespace.
  mutating func insertDictated(_ dictated: String) {
    guard !dictated.isEmpty else { return }
    if text.isEmpty || text.last?.isWhitespace == true {
      text += dictated
    } else {
      text += " " + dictated
    }
  }
}
