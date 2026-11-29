#!/usr/bin/env python3
"""コンビニ3社の公式サイトから、鹿児島で買える新商品を集める。

使い方:
    python3 rakuten-affi/tools/fetch_new.py > rakuten-affi/data/new-YYYYMMDD.json

- セブン‐イレブン：今週の新商品（九州）。商品ページの販売地域に「鹿児島県」がある物だけ。
- ファミリーマート：新商品ページ（今週・来週）。発売地域に「九州」がある物だけ。
- ローソン：新商品ページ。「九州」「鹿児島」で取り扱いなしと書かれた物は外す。
出力は公式の事実だけ（名前・税込価格・発売日・地域・出典URL・取得日）。
"""
import datetime as dt
import html
import json
import re
import sys
import time
import urllib.request

UA = {"User-Agent": "Mozilla/5.0 (compatible; blog-research)"}


def get(url: str) -> str:
    req = urllib.request.Request(url, headers=UA)
    with urllib.request.urlopen(req, timeout=30) as r:
        return r.read().decode("utf-8", errors="ignore")


def text(s: str) -> str:
    return re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", " ", s))).strip()


def seven() -> list[dict]:
    base = "https://www.sej.co.jp"
    page = get(f"{base}/products/a/thisweek/area/kyushu/")
    items = []
    for href, name, price in re.findall(
        r'<div class="item_ttl">.*?<a href="([^"]+)">(.*?)</a>.*?<div class="item_price"><p>(.*?)</p>',
        page, re.S,
    ):
        url = base + href
        detail = get(url)
        time.sleep(1)
        flat = text(re.sub(r"(?is)<(script|style)[^>]*>.*?</\1>", "", detail))
        launch = re.search(r"(\d{4}年\d{1,2}月\d{1,2}日[^ ]*?)(?:以降)?順次発売|(\d{4}年\d{1,2}月\d{1,2}日)", flat)
        area = re.search(r"販売地域：\s*(.+?)\s+掲載商品は", flat)
        area_s = area.group(1) if area else ""
        if area_s and "鹿児島" not in area_s and "九州" not in area_s:
            continue
        m = re.search(r"税込([\d.,]+)円", text(price))
        items.append({
            "chain": "セブン‐イレブン", "name": text(name),
            "price_tax_in": round(float(m.group(1).replace(",", ""))) if m else None,
            "launch": (launch.group(1) or launch.group(2)) if launch else "",
            "area": area_s, "url": url,
        })
    return items


def family() -> list[dict]:
    url = "https://www.family.co.jp/goods/newgoods.html"
    page = get(url)
    items = []
    for block in page.split('<div class="ly-mod-infoset3 ')[1:]:
        name = re.search(r'<h3 class="ly-mod-infoset3-ttl">(.*?)</h3>', block, re.S)
        price = re.search(r"税込([\d,]+)円", block)
        area = re.search(r"発売地域：([^<]+)", block)
        link = re.search(r'href="(https://www\.family\.co\.jp/goods/[^"]+)"', block)
        if not (name and area) or "九州" not in area.group(1):
            continue
        items.append({
            "chain": "ファミリーマート", "name": text(name.group(1)),
            "price_tax_in": int(price.group(1).replace(",", "")) if price else None,
            "launch": "", "area": area.group(1).strip(),
            "url": link.group(1) if link else url,
        })
    return items


def lawson() -> list[dict]:
    base = "https://www.lawson.co.jp"
    top = get(f"{base}/recommend/new/")
    m = re.search(r"URL=(/recommend/new/list/[^\"]+)", top)
    url = base + (m.group(1) if m else "/recommend/new/")
    page = get(url)
    items = []
    for li in re.findall(r"<li>\s*<a href=\"(/recommend/[^\"]+)\">(.*?)</a>\s*</li>", page, re.S):
        href, body = li
        name = re.search(r'<p class="ttl">(.*?)</p>', body, re.S)
        price = re.search(r'<p class="price"><span>([\d,]+)</span>', body)
        date = re.search(r'<p class="date">発売日<span>([\d.]+)</span>', body)
        notes = text(" ".join(re.findall(r"<li>(.*?)</li>", body, re.S)))
        if not name:
            continue
        if re.search(r"(九州|鹿児島)[^。]*取り?扱いしておりません", notes):
            continue
        items.append({
            "chain": "ローソン", "name": text(name.group(1)),
            "price_tax_in": int(price.group(1).replace(",", "")) if price else None,
            "launch": date.group(1).replace(".", "-") if date else "",
            "area": "全国（注記: " + notes + "）" if notes else "全国",
            "url": base + href,
        })
    return items


def main() -> int:
    out = {"fetched_at": dt.datetime.now(dt.timezone(dt.timedelta(hours=9))).isoformat(timespec="minutes"), "items": []}
    for fn in (seven, family, lawson):
        try:
            out["items"] += fn()
        except Exception as e:  # 1社が落ちても他は出す
            print(f"{fn.__name__}: 取得失敗 {e}", file=sys.stderr)
    json.dump(out, sys.stdout, ensure_ascii=False, indent=1)
    return 0


if __name__ == "__main__":
    sys.exit(main())
