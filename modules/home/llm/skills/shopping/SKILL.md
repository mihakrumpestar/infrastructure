---
name: shopping
description: Find products, compare prices, verify listings and estimate delivered costs, including 1688, Taobao/Tmall, Xianyu.
---

Check with user for specs, quantity, budget and known models. Verify single listings directly.

## Public search first

Use Keenable freely here and `cdp` for JavaScript. Stay signed out; switch sources at access challenges.

For China, compare 1688 and Taobao/Tmall unless specified otherwise. Try model number, Chinese category, then Chinese brand + specs. Check seller catalogs and flagship stores.

- **1688:** `https://www.1688.com/chanpin/-{hex}.html?beginPage=1&sortType=SALES&sortDirection=DESC&pageSize=60` with `hex = keyword.encode("gbk").hex().upper()`. Add `minPrice`/`maxPrice`, increment `beginPage`, collect `/offer/{id}.html`. Fallback: BopoBuy.
- **Taobao/Tmall:** `https://jtlgo.com/shopping/?q={query}&platform=taobao`. Read `article.shopping-product-card` → `onclick` for original URLs and CNY prices. Paginate with **Next**. Fallback: ParcelUp.
- **Xianyu:** `https://goofly.shop/search?q={query}` → `/item/{id}`. Wait for stock and shipping. Check Chinese descriptions, dates and photos for damage or duplicates. Direct check: `https://www.goofish.com/item?id={id}`.

For Slovenia:

- **Bolha:** `https://www.bolha.com/` largest local marketplace for used/private goods.

Keep filters and sales order across pages. Deduplicate by marketplace and original ID. Broad search targets per market: at least 100 in-budget listings, 20 SKU checks, five descriptions with photos. Report gaps.

## Paid fallback

Only for unresolved searches or SKUs. **Get a spending cap per task**, including retries.

- **1688/general:** `apish`. Check free `get_log` before repeating calls.
- **Taobao/Tmall:** `agentapigate`. Ask before filtering prices locally. Starting prices don't verify variants.

## Rank verified offers

Link originals. Verify SKU, condition, stock, minimum order and price tier. Exclude accessories, deposits and repairs. Compare **quantity × unit price + domestic shipping**. Separate agent fees, forwarding, taxes and unverified leads.
