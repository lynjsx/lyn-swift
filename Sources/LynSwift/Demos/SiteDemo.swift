import Foundation

/// Exact 1:1 port of `phpeir/examples/site` (Tea Shop):
/// - `Layout` island: dark/light toggle persisting across SPA navigations + shared `context('cart')` sum
/// - `Index` (`/`): search box calling `navigate('/products?q=' + encodeURIComponent(s.query))`
/// - `About` (`/about`): 0-byte JS static page + broken link to `/nowhere` -> 404 `NotFound`
/// - `ProductsIndex` (`/products?sort=price&q=tea`): By name / By price tabs, filter, sort, empty state
/// - `Product` (`/products/{sku}`): `/products/tea` -> 302 `/products/green-tea`, unknown SKU -> 404, qty stepper & Add to cart
/// - `NotFound`: 404 page showing `Page.path()` and link home
public enum SiteDemo {
    public struct ProductItem: Sendable {
        public let sku: String
        public let name: String
        public let priceCents: Int
        public let about: String
    }

    public static let catalog: [ProductItem] = [
        ProductItem(sku: "green-tea", name: "Green tea", priceCents: 450, about: "Sencha from Shizuoka."),
        ProductItem(sku: "black-tea", name: "Black tea", priceCents: 390, about: "Assam, strong and malty."),
        ProductItem(sku: "mug", name: "Mug", priceCents: 1200, about: "Stoneware, 350 ml."),
        ProductItem(sku: "teapot", name: "Teapot", priceCents: 3400, about: "Cast iron, 0.8 l.")
    ]

    public static func money(_ cents: Int) -> String {
        "$" + DemoBootstrap.formatMoney2(Double(cents) / 100.0)
    }

    public static func install(routes: RouteTable, projectDir: String) {
        routes.clear()
        routes.navigationMode = "spa"
        routes.setRootLayout("SiteLayout")
        routes.setNotFound("SiteNotFound")

        // 1. Layout (interactive island: dark theme + shared cart context)
        let layoutJs = """
        window.__lyn&&window.__lyn.register("SiteLayout",{
          context:{cart:"cart"},
          events:[{el:1,event:"click",fn:(s)=>{s.dark=!s.dark;}}],
          attrs:[{el:0,attr:"class",fn:(s)=>s.dark?"site dark":"site"}],
          texts:{
            0:(s)=>{const c=s.cart||{};return Object.values(c).reduce((a,b)=>a+(Number(b)||0),0);},
            1:(s)=>s.dark?"Light":"Dark"
          }
        });
        """
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "SiteLayout",
            renderer: { props, ctx in
                Page.title("Tea shop")
                Page.head("<link rel=\"stylesheet\" href=\"/site.css\">")
                _ = ctx.state("dark", initial: .bool(false))
                let cart = try ctx.context("cart", key: "cart", defaultValue: .object([:]))
                var total = 0
                if case .object(let map) = cart {
                    for (_, v) in map { total += v.intValue ?? 0 }
                }
                let children = props["children"]?.stringValue ?? ""
                return """
                <div class="site" data-pe-e="0">
                  <nav>
                    <a href="/">Home</a>
                    <a href="/products">Products</a>
                    <a href="/about">About</a>
                    <span class="spacer"></span>
                    <span class="cart">Cart: \(ctx.reactiveText(0, .int(Int64(total))))</span>
                    <button data-pe-e="1">\(ctx.reactiveText(1, .string("Dark")))</button>
                  </nav>
                  <main>\(children)</main>
                </div>
                """
            },
            minifiedJs: layoutJs,
            isInteractive: true,
            sourceFile: "ui/pages/layout.lyns"
        ))

        // 2. Index (`/`) — reactive search box with `navigate()`
        let indexJs = """
        window.__lyn&&window.__lyn.register("SiteIndex",{
          events:[
            {el:0,event:"input",fn:(s,p,e)=>{s.query=e.target.value;}},
            {el:0,event:"keydown",fn:(s,p,e)=>{if(e.key==="Enter"){window.__lyn.navigate("/products?q="+encodeURIComponent(s.query||""));}}},
            {el:1,event:"click",fn:(s)=>{window.__lyn.navigate("/products?q="+encodeURIComponent(s.query||""));}}
          ],
          attrs:[{el:0,attr:"value",fn:(s)=>s.query||""}]
        });
        """
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "SiteIndex",
            renderer: { _, ctx in
                Page.title("Tea shop")
                _ = ctx.state("query", initial: .string(""))
                return """
                <section>
                  <h1>Welcome</h1>
                  <p>Tea, and things to make it in.</p>
                  <input value="" placeholder="Search products" data-pe-e="0" />
                  <button data-pe-e="1">Search</button>
                </section>
                """
            },
            minifiedJs: indexJs,
            isInteractive: true,
            sourceFile: "ui/pages/index.lyns"
        ))

        // 3. About (`/about`) — 0-byte JS static page!
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "SiteAbout",
            renderer: { _, _ in
                Page.title("About us")
                Page.head("<meta name=\"description\" content=\"Who sells the tea\">")
                return """
                <section>
                  <h1>About us</h1>
                  <p>A small shop. This page has no interactive parts, so it ships no JavaScript of its own.</p>
                  <p><a href="/nowhere">A broken link</a> shows the NotFound page.</p>
                </section>
                """
            },
            minifiedJs: "",
            isInteractive: false,
            sourceFile: "ui/pages/about.lyns"
        ))

        // 4. Products Index (`/products?sort=price&q=tea`) — 0-byte JS server-rendered list + tabs
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "SiteProductsIndex",
            renderer: { props, _ in
                let sort = props["sort"]?.stringValue ?? "name"
                let q = props["q"]?.stringValue ?? ""
                Page.title(q.isEmpty ? "Products" : "Products matching \(q)")
                var items = catalog.filter { q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) }
                if sort == "price" {
                    items.sort { $0.priceCents < $1.priceCents }
                } else {
                    items.sort { $0.name < $1.name }
                }
                let encQ = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q
                let byNameHref = q.isEmpty ? "/products" : "/products?q=\(encQ)"
                let byPriceHref = q.isEmpty ? "/products?sort=price" : "/products?sort=price&q=\(encQ)"
                let listHtml = items.map { item in
                    "<li><a href=\"/products/\(Html.escape(item.sku))\">\(Html.escape(item.name))</a><span>\(Html.escape(money(item.priceCents)))</span></li>"
                }.joined()
                let emptyHtml = items.isEmpty ? "<p>No products match \u{201C}\(Html.escape(q))\u{201D}.</p>" : ""
                return """
                <section>
                  <h1>Products</h1>
                  <div class="tabs">
                    <a href="\(Html.escape(byNameHref))">By name</a>
                    <a href="\(Html.escape(byPriceHref))">By price</a>
                  </div>
                  <ul class="products">\(listHtml)</ul>
                  \(emptyHtml)
                </section>
                """
            },
            minifiedJs: "",
            isInteractive: false,
            sourceFile: "ui/pages/products/index.lyns"
        ))

        // 5. Product Detail (`/products/{sku}`) — redirect `/products/tea`, 404 unknown, stepper + shared cart
        let productJs = """
        window.__lyn&&window.__lyn.register("SiteProduct",{
          context:{cart:"cart"},
          events:[
            {el:0,event:"click",fn:(s)=>{s.qty=Math.max(1,(Number(s.qty)||1)-1);}},
            {el:1,event:"click",fn:(s)=>{s.qty=(Number(s.qty)||1)+1;}},
            {el:2,event:"click",fn:(s,p)=>{const c=Object.assign({},s.cart||{});c[p.sku]=(Number(c[p.sku])||0)+(Number(s.qty)||1);s.cart=c;}}
          ],
          texts:{
            0:(s)=>s.qty,
            1:(s,p)=>{const n=Number((s.cart||{})[p.sku])||0;return n>0?(n+" in your cart"):"";}
          }
        });
        """
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "SiteProduct",
            renderer: { props, ctx in
                let sku = props["sku"]?.stringValue ?? ""
                if sku == "tea" {
                    try Page.redirect("/products/green-tea")
                }
                guard let product = catalog.first(where: { $0.sku == sku }) else {
                    try Page.notFound()
                }
                Page.title(product.name)
                ctx.setProp("sku", .string(sku))
                _ = ctx.state("qty", initial: .int(1))
                let cart = try ctx.context("cart", key: "cart", defaultValue: .object([:]))
                let inCart = cart[sku]?.intValue ?? 0
                let inCartText = inCart > 0 ? "\(inCart) in your cart" : ""
                return """
                <article>
                  <h1>\(Html.escape(product.name))</h1>
                  <p>\(Html.escape(product.about))</p>
                  <p>
                    <button data-pe-e="0">-</button>
                    \(ctx.reactiveText(0, .int(1)))
                    <button data-pe-e="1">+</button>
                    \(Html.escape(money(product.priceCents))) each
                    <button class="add" data-pe-e="2">Add to cart</button>
                  </p>
                  <p class="in-cart">\(ctx.reactiveText(1, .string(inCartText)))</p>
                  <p><a href="/products">Back to products</a></p>
                </article>
                """
            },
            minifiedJs: productJs,
            isInteractive: true,
            sourceFile: "ui/pages/products/product.lyns"
        ))

        // 6. NotFound
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "SiteNotFound",
            renderer: { _, _ in
                Page.title("Not found")
                return """
                <section>
                  <h1>Nothing here</h1>
                  <p>There is no page at \(Html.escape(Page.path())). <a href="/">Go home</a></p>
                </section>
                """
            },
            minifiedJs: "",
            isInteractive: false,
            sourceFile: "ui/pages/not_found.lyns"
        ))

        routes.addPage(PageRoute(pattern: "/", componentName: "SiteIndex", layouts: ["SiteLayout"], sourceFile: "ui/pages/index.lyns"))
        routes.addPage(PageRoute(pattern: "/about", componentName: "SiteAbout", layouts: ["SiteLayout"], sourceFile: "ui/pages/about.lyns"))
        routes.addPage(PageRoute(
            pattern: "/products",
            componentName: "SiteProductsIndex",
            layouts: ["SiteLayout"],
            sourceFile: "ui/pages/products/index.lyns",
            queryParams: [
                RpcParamSpec("sort", type: .string, optional: true, defaultValue: .string("name")),
                RpcParamSpec("q", type: .string, optional: true, defaultValue: .string(""))
            ]
        ))
        routes.addPage(PageRoute(pattern: "/products/{sku}", componentName: "SiteProduct", layouts: ["SiteLayout"], sourceFile: "ui/pages/products/product.lyns"))
    }
}
