import AppKit

@main
enum MiezeApp {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }

        // Developer modes that draw or test without putting anything on screen.
        if let path = value(after: "--render-sheet") { exit(Preview.renderSheet(to: path) ? 0 : 1) }
        if let path = value(after: "--render-closeup") { exit(Preview.renderCloseup(to: path) ? 0 : 1) }
        if let path = value(after: "--render-demo") { exit(Demo.render(to: path) ? 0 : 1) }
        if let path = value(after: "--render-icon") { exit(Preview.renderIconSet(to: path) ? 0 : 1) }
        if arguments.contains("--self-test") { exit(SelfTest.run() ? 0 : 1) }
        if let question = value(after: "--ask") {
            // Ask the agent once and print what the cat would say and do (nothing is carried out).
            let agent = CatAgent()
            print("claude: \(agent.executable?.path ?? "not found")")
            agent.ask(question, context: "Saved notes: none.\nUpcoming reminders: none.") { result in
                switch result {
                case .success(let reply):
                    print("say: \(reply.say)")
                    for action in reply.actions { print("action: \(action)") }
                    exit(0)
                case .failure(let failure):
                    print("failed: \(failure.message)")
                    exit(1)
                }
            }
            RunLoop.main.run()
        }

        Upgrade.fromScreenPet()
        let app = NSApplication.shared
        let delegate = AppDelegate(verbose: arguments.contains("--verbose"))
        app.delegate = delegate
        app.setActivationPolicy(.accessory)      // no Dock icon; it lives in the menu bar
        withExtendedLifetime(delegate) { app.run() }
    }
}
