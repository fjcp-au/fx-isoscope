import EditorCore
import Testing
import UIKit

@testable import FXIsoscope

/// Every language the editor colours opens without aborting the app. Neon's Markdown grammar
/// raised an Objective-C exception in `addTemporaryAttribute` (19 Nov) and took the app down;
/// a grammar that does the same fails this run by ending it, and the last `grammar:` line in
/// the log names it. Markdown has the editor's own colours instead
/// (`EditorMarkdownColours`, `EditorTextController.paintMarkdown`), never Neon's.
@MainActor
struct EditorGrammarTests {
  /// A few lines each, with the constructs that bring in other grammars (embedded code in
  /// HTML and PHP, strings, comments, numbers), and a non-ASCII character.
  static let fixtures: [EditorLanguage: String] = [
    .bash: "#!/bin/bash\n# café\nfor f in *.txt; do\n  echo \"$f\" | wc -l\ndone\n",
    .c: "#include <stdio.h>\n/* é */\nint main(void) {\n  printf(\"hi %d\\n\", 42);\n  return 0;\n}\n",
    .cpp: "#include <vector>\n// é\ntemplate <class T> struct Box { T value; };\nint main() { Box<int> b{1}; }\n",
    .csharp: "using System;\n// é\nclass Program {\n  static void Main() { Console.WriteLine(\"hi\"); }\n}\n",
    .css: "/* é */\nbody { color: #fff; margin: 0 auto; }\n.a > .b:hover { content: \"x\"; }\n",
    .go: "package main\n\n// é\nfunc main() {\n\tfmt.Println(\"hi\", 42)\n}\n",
    .html: "<!doctype html>\n<html>\n<style>p { color: red; }</style>\n<body>\n<p class=\"a\">é &amp; b</p>\n<script>let x = 1;</script>\n</body>\n</html>\n",
    .java: "package a;\n// é\npublic class A {\n  public static void main(String[] a) { System.out.println(\"hi\"); }\n}\n",
    .javascript: "// é\nconst f = (a, b) => `${a}${b}`;\nclass A { get x() { return 1; } }\n",
    .json: "{\n  \"a\": [1, 2.5, null, true],\n  \"b\": {\"c\": \"é\"}\n}\n",
    .php: "<?php\n// é\nfunction f($a) { return \"x$a\"; }\n?>\n<p>html</p>\n",
    .markdown: "# Design\n\nA small file.\n\n- first\n\n```swift\nlet answer = 42\n```\n",
    .python: "# é\ndef f(a, b=2):\n    return f\"{a}{b}\"\n\nclass A:\n    pass\n",
    .ruby: "# é\nclass A\n  def f(x) = \"#{x}\"\nend\nputs A.new.f(1)\n",
    .rust: "// é\nfn main() {\n    let x: u32 = 42;\n    println!(\"{x}\");\n}\n",
    .sql: "-- é\nSELECT a, count(*) FROM t WHERE b = 'x' GROUP BY a;\n",
    .swift: "// é\nstruct A { var x = 1 }\nfunc f() -> String { \"hi \\(A().x)\" }\n",
    .toml: "# é\n[package]\nname = \"a\"\nversion = \"1.0\"\nitems = [1, 2]\n",
    .typescript: "// é\ninterface A { x: number }\nconst a: A = { x: 1 };\nenum E { One }\n",
    .yaml: "# é\na: 1\nb:\n  - \"x\"\n  - y: [1, 2]\n",
  ]

  @Test func everyColouredLanguageHasAFixture() {
    for language in EditorLanguage.allCases where EditorTextController.hasColours(for: language) {
      #expect(Self.fixtures[language] != nil, "\(language) has no fixture")
    }
  }

  @Test func markdownHasTheEditorsOwnColoursNotNeons() {
    #expect(EditorTextController.hasColours(for: .markdown))
    #expect(EditorTextController.colourPlugin(for: .markdown) == nil, "never Neon's")
    #expect(EditorTextController.hasColours(for: .swift))
  }

  /// A Markdown file (the demo's kind of `design.md`) in a text view: coloured, an edit and
  /// drawn again, with no abort.
  @Test func aMarkdownFileOpensColoured() async throws {
    let scene = try HostedScene.scene()
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
    window.rootViewController = UIViewController()
    window.makeKeyAndVisible()
    let text =
      "# Notes\n\nThe demo's notes, **in Markdown**, with `code` and a [link](https://example.com).\n\n"
      + "- One\n- [x] Done\n> quoted é\n\n```swift\nlet answer = 42\n```\n"
    let drawn = try await EditorTextController.exercise(.markdown, text: text, in: window)
    #expect((drawn ?? 0) >= 7, "the spans drawn: \(String(describing: drawn))")
  }

  /// Each language's fixture in a text view in a window with the editor's own plugin, then a
  /// moment for Neon's background highlighting to run, and an edit, as a refresh makes
  /// (`EditorTextController.exercise`, in the app's module).
  @Test func everyColouredLanguageHighlightsWithoutAborting() async throws {
    let scene = try HostedScene.scene()
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
    window.rootViewController = UIViewController()
    window.makeKeyAndVisible()
    for language in EditorLanguage.allCases {
      guard EditorTextController.hasColours(for: language) else { continue }
      print("grammar:", language.rawValue)
      let text = try #require(Self.fixtures[language])
      try await EditorTextController.exercise(language, text: text, in: window)
    }
  }
}
