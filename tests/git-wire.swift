import Foundation

@main enum GitWireCheck {
static func main() throws {
for argument in CommandLine.arguments.dropFirst() {
    let data=try Data(contentsOf:URL(fileURLWithPath:argument))
    let text=String(decoding:data,as:UTF8.self)
    guard let report=GitReport.parse(text) else {fatalError("Real Git wire contract rejected by Swift parser")}
    precondition(report.kind=="status" || report.kind=="history")
    if report.kind=="status" {precondition(report.branch != nil)}else{precondition(report.commits?.isEmpty == false)}
    print("Real Git \(report.kind) Rust → JSON → Swift contract passed")
}

}
}
