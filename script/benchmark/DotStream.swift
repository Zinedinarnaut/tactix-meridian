import Foundation

let lines = (0..<2048).map { i in
    #"data: {"id":"synthetic","object":"chat.completion.chunk","choices":[{"index":0,"delta":{"content":"word \#(i) 🌏\n"},"finish_reason":null}]}"#
} + [
    #"data: {"choices":[{"delta":{},"finish_reason":"stop"}],"x_groq":{"usage":{"total_tokens":2577}}}"#,
    #"data: {"choices":[],"usage":{"total_tokens":2577,"prompt_tokens_details":{"cached_tokens":100}}}"#,
    "data: [DONE]"
]
func decodeSwift() throws -> (String, Int?) {
    var stream = SwiftChatStream()
    for line in lines { try stream.accept(line) }
    try stream.finish()
    return (stream.content, stream.countedTokens)
}
func decodeRust() throws -> (String, Int?) {
    var stream = GroqChatStream()
    for line in lines { try stream.accept(line) }
    try stream.finish()
    return (stream.content, stream.countedTokens)
}
let expected = try decodeSwift()
let actual = try decodeRust()
precondition(actual.0.utf8.elementsEqual(expected.0.utf8) && expected.1 == 2477 && actual.1 == 2477)
print("Matched \(actual.0.utf8.count) bytes and \(actual.1!) tokens")
func measure(_ call: () throws -> (String, Int?)) throws -> Double {
    let start = ContinuousClock.now
    let response = try call()
    let elapsed = start.duration(to: .now).components
    precondition(response.0.utf8.elementsEqual(expected.0.utf8) && response.1 == expected.1)
    return Double(elapsed.seconds)*1e3 + Double(elapsed.attoseconds)/1e15
}
var swift = [Double](), rust = [Double]()
for n in 0..<41 {
    if n % 2 == 0 { swift.append(try measure(decodeSwift)); rust.append(try measure(decodeRust)) }
    else { rust.append(try measure(decodeRust)); swift.append(try measure(decodeSwift)) }
}
print("Swift median ms", swift.sorted()[20], "Rust median ms", rust.sorted()[20], "ratio", swift.sorted()[20]/rust.sorted()[20])
