import PulseApp

@main
struct PulseBarLauncher {
    @MainActor
    static func main() {
        PulseBarMain.main()
    }
}
