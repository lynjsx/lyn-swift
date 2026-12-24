import XCTest
@testable import LynSwift

/// examples/site, compiled and served.
final class SiteAppTests: LynTestCase {
    func testTheTeaShop() throws {
        let app = try RunningApp.example("site")
        defer { app.stop() }
        let tester = app.visitor()

        // Home page & static stylesheet
        let home = tester.get("/")
        try home.assertOk()
        try home.assertSee("Welcome")
        try home.assertSee("Tea, and things to make it in.")
        try home.assertSee("/site.css")
        try home.assertSee("Cart:")

        let css = tester.get("/site.css")
        try css.assertOk()
        try css.assertSee(".site.dark")

        // Static About page (0-byte component JS)
        let about = tester.get("/about")
        try about.assertOk()
        try about.assertSee("About us")
        try about.assertSee("ships no JavaScript")
        try about.assertDontSee("register(\"About\"")

        // Products index, sort, filter, empty state
        let products = tester.get("/products")
        try products.assertOk()
        try products.assertSee("Green tea")
        try products.assertSee("Teapot")

        let sorted = tester.get("/products?sort=price")
        try sorted.assertOk()
        let blackIdx = sorted.body.range(of: "Black tea")!.lowerBound
        let teapotIdx = sorted.body.range(of: "Teapot")!.lowerBound
        XCTAssertLessThan(blackIdx, teapotIdx, "sort=price should order Black tea ($3.90) before Teapot ($34.00)")

        let filtered = tester.get("/products?q=mug")
        try filtered.assertOk()
        try filtered.assertSee("Mug")
        try filtered.assertDontSee("Teapot")

        let empty = tester.get("/products?q=doesnotexist")
        try empty.assertOk()
        try empty.assertSee("No products match")

        // Redirect `/products/tea` -> `/products/green-tea`
        let redir = tester.get("/products/tea")
        try redir.assertRedirect("/products/green-tea")

        // Product detail & 404
        let greenTea = tester.get("/products/green-tea")
        try greenTea.assertOk()
        try greenTea.assertSee("Sencha from Shizuoka.")
        try greenTea.assertSee("$4.50 each")

        let missing = tester.get("/products/nope")
        try missing.assertStatus(404)
        try missing.assertSee("Nothing here")

        let nowhere = tester.get("/nowhere")
        try nowhere.assertStatus(404)
        try nowhere.assertSee("/nowhere")

        // Real lyn.js browser hydration + shared context('cart') + dark mode toggle
        let br = try tester.browser("/products/green-tea")
            .assertSee("Green tea")
            .assertSee("Cart: 0")
            .clickText("+")
            .click("button.add")
            .assertSee("2 in your cart")
            .assertSee("Cart: 2")
            .clickText("Dark")
            .assertSee("Light")
            .assertNoErrors()
            .run(repoRoot: RunningApp.repo)
        XCTAssertTrue(br.errors.isEmpty, "Site browser errors: \(br.errors)")
    }
}
