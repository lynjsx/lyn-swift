import Foundation
import LynSwift

/// On a developer's computer the app is a demo: a visitor starts as the chair of the board, and may become anyone with one click.
/// With LYN_ENV=production nobody is signed in until they say who they are.
var isDemo: Bool { !Env.isProduction() }

/// Everybody's password in the demo. It is in this file for all to read, so it opens nothing in production.
let demoPassword = "coop1234"

/// A secret that production needs. In the demo there is one already.
func secret(_ name: String, inDemo value: String) throws -> String {
    if let set = Env.get(name), !set.isEmpty { return set }
    guard isDemo else { throw RpcError("\(name) is missing. Set it in the environment or in .env") }
    return value
}

/// The password of people that the app itself adds: FIRST_PASSWORD in production.
func firstPassword() throws -> String { try secret("FIRST_PASSWORD", inDemo: demoPassword) }

func passwordFits(_ password: String, _ hash: String?) -> Bool {
    Auth.verify(password, against: hash ?? "") && (isDemo || password != demoPassword)
}
