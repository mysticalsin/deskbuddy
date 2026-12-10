// Pure logic tests for DrawingProgramExtractor.liveSpokenText, which feeds the
// notch while a classic (Claude) reply is still streaming. Every prefix of a
// reply must render without raw tags, fences or program code.

import Foundation

var passedCheckCount = 0
var failedCheckCount = 0
func check(_ condition: Bool, _ description: String) {
    if condition {
        passedCheckCount += 1
        print("  PASS  \(description)")
    } else {
        failedCheckCount += 1
        print("  FAIL  \(description)")
    }
}

func live(_ text: String) -> String {
    DrawingProgramExtractor.liveSpokenText(fromStreamingResponse: text)
}

check(live("open the file menu") == "open the file menu", "plain text passes through")
check(live("click save [POINT:120,40:save button]") == "click save", "complete POINT tag is removed")
check(live("click save [POINT:none]") == "click save", "POINT:none is removed")
check(live("click save [PO") == "click save", "partial tag is held back")
check(live("click save [") == "click save", "lone opening bracket is held back")
check(live("see this [CIRCLE:400,300,40:terminal:screen2] and that") == "see this and that"
      || live("see this [CIRCLE:400,300,40:terminal:screen2] and that") == "see this  and that",
      "inline drawing tag is removed mid-sentence")
check(live("first, `").isEmpty == false && !live("first, `").contains("`"), "a single trailing backtick is held back")
check(live("here we go ``") == "here we go", "partial fence is held back")
check(live("here we go ```dr") == "here we go", "fence header still arriving is held back")
check(live("here we go\n```draw\nsay(\"open\");\ncir") == "here we go", "unterminated program body is hidden")
check(live("here we go\n```draw\nsay(\"open\");\n```") == "here we go", "just-closed program is hidden")
check(live("here we go\n```draw\nsay(\"open\");\n```\nand that's it") .contains("and that's it")
      && !live("here we go\n```draw\nsay(\"open\");\n```\nand that's it").contains("say("),
      "text after a closed program is shown, program code is not")

// Every prefix of a realistic reply is free of markup.
let fullReply = "the export option lives in the file menu [CIRCLE:32,11,18:File] then pick export\n```draw\nsay(\"right here\");\narrow(260, 300, 120, 245, {label: \"Export\"});\n```\n[POINT:120,245:export]"
var everyPrefixIsClean = true
var prefixEndIndex = fullReply.startIndex
while prefixEndIndex < fullReply.endIndex {
    prefixEndIndex = fullReply.index(after: prefixEndIndex)
    let shown = live(String(fullReply[..<prefixEndIndex]))
    if shown.contains("[") || shown.contains("`") || shown.contains("arrow(") || shown.contains("say(") {
        everyPrefixIsClean = false
        print("    dirty prefix output: \(shown)")
        break
    }
}
check(everyPrefixIsClean, "every streaming prefix renders without markup")

print("streaming-reply logic tests: \(passedCheckCount)/\(passedCheckCount + failedCheckCount) passed")
exit(failedCheckCount == 0 ? 0 : 1)
