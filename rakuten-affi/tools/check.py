#!/usr/bin/env python3
"""記事の下書きを guide.md のルールで機械チェックする。

使い方:
    python3 rakuten-affi/tools/check.py rakuten-affi/drafts/001-hot-drinks.md

NG があれば終了コード 1。人の確認（本人OK）の代わりにはならない。
"""
import re
import sys
from pathlib import Path

# 景表法・薬機法・健康増進法で引っかかりやすい言い回し（guide.md 3章）
NG_WORDS = [
    "絶対", "必ず", "最安", "日本一", "世界一", "No.1", "No1", "ナンバーワン", "業界初",
    "効く", "効果", "効能", "治る", "治す", "予防", "防ぐ", "痩せる", "やせる", "脂肪が落ち",
    "シミが消え", "若返", "免疫", "デトックス", "医師も", "薬剤師", "飲むだけで", "食べるだけで",
    "クリックして", "クリックお願い", "応援で買", "買ってください",
]
# 楽天公式以外の短縮URL（guide.md 2章）
SHORTENERS = ["bit.ly", "tinyurl.com", "t.co/", "goo.gl", "ow.ly", "is.gd", "cutt.ly"]
ALLOWED_IMG_SIZES = {"400", "300", "240", "128", "80", "64"}
# 買わずに書く方針（design.md 0章）なので、体験したように見える言い回しは虚偽表示になる
EXPERIENCE_WORDS = [
    "食べてみ", "飲んでみ", "食べた", "飲んだ", "食べ比べ", "飲み比べ", "買ってみ", "買った",
    "使ってみ", "実際に使", "試してみ", "レシート", "リピ買い", "おいしかった", "美味しかった",
]
PR_LINE ="この記事には広告（楽天アフィリエイト）を含みます"
MAX_RAKUTEN_LINKS = 5
MAX_INTERNAL_LINKS = 3
PLACEHOLDER = re.compile(r"\{\{楽天:([^}]+)\}\}")
TODO = re.compile(r"【要記入[^】]*】")


def strip_comments(text: str) -> str:
    return re.sub(r"<!--.*?-->", "", text, flags=re.S)


def check(text: str) -> tuple[list[str], list[str]]:
    errors, warnings = [], []
    body = strip_comments(text)

    rakuten_links = re.findall(r"https?://hb\.afl\.rakuten\.co\.jp/[^\s\"')]+", body)
    placeholders = PLACEHOLDER.findall(body)
    has_affi = bool(rakuten_links or placeholders)

    # PR表記
    if has_affi:
        first_lines = "\n".join(body.strip().splitlines()[:8])
        if PR_LINE not in first_lines:
            errors.append(f"楽天リンクがあるのに冒頭にPR表記「{PR_LINE}」が無い")

    # リンク数
    n_affi = len(rakuten_links) + len(placeholders)
    if n_affi > MAX_RAKUTEN_LINKS:
        errors.append(f"楽天リンクが{n_affi}個。{MAX_RAKUTEN_LINKS}個以下にする")
    internal = re.findall(r"renssidehustlelog\.blogspot\.com/\d{4}/", body)
    if len(internal) > MAX_INTERNAL_LINKS:
        warnings.append(f"内部リンクが{len(internal)}本。{MAX_INTERNAL_LINKS}本までの方針")

    # NGワード（リンクのHTML内は楽天の商品名なので除く）
    plain = re.sub(r"<a [^>]*hb\.afl\.rakuten[^>]*>.*?</a>", "", body, flags=re.S)
    for word in NG_WORDS:
        for m in re.finditer(re.escape(word), plain):
            line_no = plain[: m.start()].count("\n") + 1
            errors.append(f"{line_no}行目: NG表現「{word}」")

    for word in EXPERIENCE_WORDS:
        for m in re.finditer(re.escape(word), plain):
            line_no = plain[: m.start()].count("\n") + 1
            errors.append(f"{line_no}行目: 体験表現「{word}」（買っていない商品の体験は書かない）")

    # 短縮URL
    for s in SHORTENERS:
        if s in body:
            errors.append(f"短縮URL（{s}）は禁止。楽天のリンクをそのまま貼る")

    # 画像リンクのサイズ
    for m in re.finditer(r"<img [^>]*thumbnail\.image\.rakuten\.co\.jp[^>]*>", body):
        tag = m.group(0)
        for attr in ("width", "height"):
            v = re.search(rf'{attr}="(\d+)"', tag)
            if v and v.group(1) not in ALLOWED_IMG_SIZES:
                errors.append(f"楽天画像の{attr}={v.group(1)}。使えるのは400/300/240/128/80/64だけ")

    # 「こちら」だけのリンク文字
    for m in re.finditer(r"<a [^>]*hb\.afl\.rakuten[^>]*>\s*(こちら|ここ|購入はこちら|セール会場はこちら)\s*</a>", body):
        errors.append(f"リンク文字が「{m.group(1)}」だけ。商品名が分かる文字にする")

    # 未解決のもの
    for p in placeholders:
        warnings.append(f"楽天リンク待ち：{{{{楽天:{p}}}}}（ID取得後にAPIで差し替え）")
    for t in TODO.findall(body):
        warnings.append(f"本人の記入待ち：{t}")

    return errors, warnings


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__)
        return 2
    path = Path(sys.argv[1])
    errors, warnings = check(path.read_text(encoding="utf-8"))
    print(f"== {path}")
    for e in errors:
        print(f"  NG   {e}")
    for w in warnings:
        print(f"  待ち {w}")
    if not errors:
        print("  OK   機械チェックは通過（公開前に本人の確認が要る）")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
