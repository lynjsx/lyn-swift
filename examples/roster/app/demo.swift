import Foundation
import LynSwift

/// On a developer's computer the app is a demo: a visitor starts as the operations manager, and may become anyone with one click.
/// With LYN_ENV=production nobody is signed in until they say who they are, and the demo's accounts open nothing. DEMO_LOGIN=on lets
/// visitors sign in with them there too: for a public demo with nothing real in it.
var isDemo: Bool { !Env.isProduction() || Env.get("DEMO_LOGIN") == "on" }

/// Everybody's password in the demo. It is in this file for all to read, so it opens nothing in production without DEMO_LOGIN=on.
let demoPassword = "demo1234"

/// A secret that production needs, with DEMO_LOGIN too. In development there is one already.
func secret(_ name: String, inDemo value: String) throws -> String {
    if let set = Env.get(name), !set.isEmpty { return set }
    guard !Env.isProduction() else { throw RpcError("\(name) is missing. Set it in the environment or in .env") }
    return value
}

/// The password of people that the app itself adds: FIRST_PASSWORD, or the demo's.
func firstPassword() throws -> String {
    isDemo && (Env.get("FIRST_PASSWORD") ?? "").isEmpty ? demoPassword : try secret("FIRST_PASSWORD", inDemo: demoPassword)
}

func passwordFits(_ password: String, _ hash: String?) -> Bool {
    Auth.verify(password, against: hash ?? "") && (isDemo || password != demoPassword)
}
