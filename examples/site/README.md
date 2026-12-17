# Example: a site with pages (Tea Shop)

```bash
./bin/lyns serve examples/site     # http://127.0.0.1:8080
./bin/lyns list examples/site      # the URLs
```

- `ui/pages/layout.lyns` wraps every page. Its theme switch is an island: switch to dark, follow links, and it stays dark because only the page inside `<main>` is swapped. Its cart count reads `context("cart")`, which the product pages' "Add to cart" buttons change.
- `ui/pages/index.lyns` is `/`. Its search box calls `navigate()` from an event handler.
- `ui/pages/products/index.lyns` is `/products`; `?sort=price&q=tea` fill its optional parameters.
- `ui/pages/products/product.lyns` picks its own URL with `@Route("/products/{sku}")`, redirects `/products/tea`, and shows the 404 page for unknown products with `Page.notFound()`.
- `ui/pages/about.lyns` has no interactive parts, so it ships 0 bytes of component JS.
- `ui/pages/not_found.lyns` renders for URLs no page matches.
