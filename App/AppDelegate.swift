import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    let shell = ShellViewController()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        Garmin.shared.start(events: shell)
        window = UIWindow(frame: UIScreen.main.bounds)
        window?.rootViewController = shell
        window?.makeKeyAndVisible()
        return true
    }

    // Garmin Connect returns here after the user picked a watch
    func application(_ app: UIApplication, open url: URL,
                     options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        return Garmin.shared.handle(url: url)
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        Rest.shared.tidy()
        shell.emit("app.state", ["state": "active"])
    }
    func applicationDidEnterBackground(_ application: UIApplication) { shell.emit("app.state", ["state": "background"]) }
}
