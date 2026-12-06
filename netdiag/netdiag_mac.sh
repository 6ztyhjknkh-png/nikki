#!/bin/bash
# 自宅ネットワーク診断（macOS / 読み取り専用）
# - 設定は一切変更しない（読む・測るだけ）。sudo も不要。
# - 結果はデスクトップの netdiag_YYYYMMDD_HHMM.txt に保存
# - 実行: ターミナルで  bash ./netdiag_mac.sh
# - 外部への通信: speed.cloudflare.com, api.ipify.org / api6.ipify.org / ipinfo.io, 8.8.8.8 / 1.1.1.1

PING_COUNT=30
SPEED_BYTES=50000000
SPEED_RUNS=3
OUT="$HOME/Desktop/netdiag_$(date +%Y%m%d_%H%M).txt"
TMP="$(mktemp -d)"
exec > >(tee -a "$OUT") 2>&1

sec(){ echo; printf '=%.0s' $(seq 72); echo; echo "■ $1"; printf '=%.0s' $(seq 72); echo; }
sub(){ echo; echo "--- $1 ---"; }
SUMMARY="$TMP/summary"; : > "$SUMMARY"
sum(){ printf '%-22s: %s\n' "$1" "$2" >> "$SUMMARY"; }

ping_stats(){ # $1=target $2=count $3=ping or ping6
  local cmd=${3:-ping}
  $cmd -c "${2:-$PING_COUNT}" "$1" > "$TMP/ping_$1.txt" 2>&1
  local loss rt
  loss=$(grep -Eo '[0-9.]+% packet loss' "$TMP/ping_$1.txt")
  rt=$(grep -E 'round-trip|rtt' "$TMP/ping_$1.txt" | awk -F'= ' '{print $2}')
  echo "$1 : $loss / min/avg/max/stddev = $rt"
}

df_ok(){ # $1=target $2=payload
  for _ in 1 2 3; do
    ping -D -c 1 -W 2000 -s "$2" "$1" >/dev/null 2>&1 && return 0
  done; return 1
}
path_mtu(){
  local t=$1 lo=1000 hi=1472 mid
  if df_ok "$t" $hi; then echo $((hi+28)); return; fi
  if ! df_ok "$t" $lo; then echo "測定不可"; return; fi
  while [ $((hi-lo)) -gt 1 ]; do mid=$(((lo+hi)/2)); if df_ok "$t" $mid; then lo=$mid; else hi=$mid; fi; done
  echo $((lo+28))
}

echo "自宅ネットワーク診断  $(date '+%Y-%m-%d %H:%M:%S')"
sw_vers; sysctl -n hw.model

# =========================================================================
sec '1. ネットワークアダプタ一覧（リンク速度・ドライバ/ファームウェア版）'
networksetup -listallhardwareports
for dev in $(networksetup -listallhardwareports | awk '/Device:/{print $2}'); do
  st=$(ifconfig "$dev" 2>/dev/null | awk '/status:/{print $2}')
  md=$(ifconfig "$dev" 2>/dev/null | awk -F'media: ' '/media:/{print $2}')
  [ -n "$st" ] && echo "$dev  status=$st  media=$md"
done
sub 'Ethernet ドライバ情報'
system_profiler SPEthernetDataType 2>/dev/null | grep -Ei 'Type|BSD|Driver|Version|Vendor|Link' | sed 's/^ */  /'
sub 'Wi-Fi カード/ファームウェア'
system_profiler SPAirPortDataType 2>/dev/null | sed -n '/Interfaces:/,/Current Network Information:/p' | grep -Ei 'Card Type|Firmware|Locale|Supported PHY|MAC|Status' | sed 's/^ */  /'

# =========================================================================
sec '2. 実際の通信経路（有線/無線の同時有効・どちらを通っているか）'
route -n get 8.8.8.8 2>/dev/null | grep -E 'gateway|interface'
IF=$(route -n get 8.8.8.8 2>/dev/null | awk '/interface:/{print $2}')
GW=$(route -n get default 2>/dev/null | awk '/gateway:/{print $2}')
echo "サービス優先順:"; networksetup -listnetworkserviceorder | grep -E '^\('
UPS=$(for d in $(networksetup -listallhardwareports | awk '/Device:/{print $2}'); do ifconfig "$d" 2>/dev/null | grep -q 'status: active' && echo -n "$d "; done)
echo "active な物理IF: $UPS"
sum '実経路' "IF=$IF GW=$GW"; sum 'activeな物理IF' "$UPS"
sub 'ルーティングテーブル(default)'; netstat -rn | grep -E '^default'
sub 'プロキシ'; scutil --proxy | grep -E 'Enable|Proxy|URL'
sub 'VPN等'; scutil --nc list 2>/dev/null

# =========================================================================
sec '3. Wi-Fi 接続状態 / 4. 周囲のチャネル混雑度'
system_profiler SPAirPortDataType > "$TMP/air.txt" 2>/dev/null
sed -n '/Current Network Information:/,/Other Local Wi-Fi Networks:/p' "$TMP/air.txt"
MYCH=$(sed -n '/Current Network Information:/,/Other Local Wi-Fi Networks:/p' "$TMP/air.txt" | awk '/Channel:/{print $2; exit}')
SIG=$(sed -n '/Current Network Information:/,/Other Local Wi-Fi Networks:/p' "$TMP/air.txt" | awk -F': ' '/Signal \/ Noise/{print $2; exit}')
TXR=$(sed -n '/Current Network Information:/,/Other Local Wi-Fi Networks:/p' "$TMP/air.txt" | awk -F': ' '/Transmit Rate/{print $2; exit}')
sum 'Wi-Fiチャネル' "$MYCH"; sum 'Wi-Fi Signal/Noise' "$SIG"; sum 'Wi-Fi送信レート' "$TXR Mbps"
sub '周囲のAP（チャネル別件数）'
sed -n '/Other Local Wi-Fi Networks:/,$p' "$TMP/air.txt" | awk '/Channel:/{print $2}' | sort -n | uniq -c | awk -v me="$MYCH" '{m=($2==me)?" ★自分":""; printf "  ch%-4s %3d 件%s\n",$2,$1,m}'
if [ -n "$MYCH" ]; then
  SAME=$(sed -n '/Other Local Wi-Fi Networks:/,$p' "$TMP/air.txt" | awk -v me="$MYCH" '/Channel:/{if($2==me)c++}END{print c+0}')
  sum 'チャネル混雑' "ch$MYCH 同一チャネルの他AP=$SAME"
fi
echo "（macOS 14以降はSSIDが <redacted> になることがある。位置情報の許可が必要）"

# =========================================================================
sec '5. TCP統計（測定前）'
netstat -s -p tcp > "$TMP/tcp_a.txt"
grep -Ei 'packets sent|retransmitted|connection requests|connections established|bad connection|embryonic|dropped|duplicate' "$TMP/tcp_a.txt"

# =========================================================================
sec "6. 実効ダウンロード速度（$SPEED_RUNS 回 × $((SPEED_BYTES/1000000))MB, speed.cloudflare.com, 単一TCP）"
: > "$TMP/speeds"
for i in $(seq $SPEED_RUNS); do
  r=$(curl -s -o /dev/null -w '%{speed_download} %{time_total} %{http_code} %{time_connect} %{time_starttransfer}' --max-time 90 "https://speed.cloudflare.com/__down?bytes=$SPEED_BYTES")
  set -- $r
  if [ "$3" = "200" ]; then
    mbps=$(awk -v b="$1" 'BEGIN{printf "%.1f", b*8/1e6}'); echo "$mbps" >> "$TMP/speeds"
    echo "  ${i}回目: $mbps Mbps （$2 秒, 接続 $4 s, 最初の1バイト $5 s）"
  else echo "  ${i}回目: 失敗 ($r)"; fi
  sleep 2
done
SPD=$(awk '{s+=$1;q+=$1*$1;if(min==""||$1<min)min=$1;if($1>max)max=$1;n++}END{if(n){a=s/n;sd=sqrt(q/n-a*a);printf "平均 %.1f / 最小 %s / 最大 %s / 標準偏差 %.1f Mbps（ばらつき %.0f%%）",a,min,max,sd,(a?sd/a*100:0)}}' "$TMP/speeds")
echo "$SPD"; sum '下り速度' "$SPD"

sec '7. TCP統計（測定後）'
netstat -s -p tcp > "$TMP/tcp_b.txt"
grep -Ei 'packets sent|retransmitted|connection requests|connections established|bad connection|embryonic|dropped|duplicate' "$TMP/tcp_b.txt"
ra=$(awk '/data packets .* retransmitted/{print $1; exit}' "$TMP/tcp_a.txt"); rb=$(awk '/data packets .* retransmitted/{print $1; exit}' "$TMP/tcp_b.txt")
sa=$(awk '/packets sent/{print $1; exit}' "$TMP/tcp_a.txt"); sb=$(awk '/packets sent/{print $1; exit}' "$TMP/tcp_b.txt")
TCPD="測定中の差分: 再送 $((rb-ra)) / 送信 $((sb-sa))  | 起動以来: 再送 $rb / 送信 $sb"
echo "$TCPD"; sum 'TCP再送' "$TCPD"

# =========================================================================
sec "8. ping $PING_COUNT 回（宅内=ゲートウェイ / 宅外=8.8.8.8, 1.1.1.1）※並列で約30秒"
for t in "$GW" 8.8.8.8 1.1.1.1; do [ -n "$t" ] && ping_stats "$t" > "$TMP/ps_$t" & done; wait
for t in "$GW" 8.8.8.8 1.1.1.1; do [ -n "$t" ] && { cat "$TMP/ps_$t"; sum "ping $t" "$(cut -d: -f2- < "$TMP/ps_$t")"; }; done

# =========================================================================
sec '9. traceroute（各ホップ5回。* が出始めたホップ＝ロスの起点候補）'
traceroute -n -q 5 -w 2 -m 20 8.8.8.8 2>&1

# =========================================================================
sec '10. 経路MTU（二分探索, DFビット付きping）'
echo "IFのMTU: $(ifconfig "$IF" | awk '/mtu/{print $NF; exit}')"
for t in 8.8.8.8 1.1.1.1; do m=$(path_mtu $t); echo "  IPv4 経路MTU → $t : $m"; sum "経路MTU v4 ($t)" "$m"; done
echo '  目安: 1454=PPPoE(フレッツ系) / 1460=IPoE(MAP-E/DS-Lite等) / 1500=直結・ケーブル等'

# =========================================================================
sec '11. IPv6（グローバルアドレス・外部到達性）'
V6=$(ifconfig "$IF" | awk '/inet6 [23]/{print $2}')
echo "$IF のIPv6グローバル: ${V6:-なし}"
if [ -n "$V6" ]; then sum 'IPv6グローバル' "$(echo $V6 | awk '{print $1}') (計$(echo $V6 | wc -w | tr -d ' ')件)"; else sum 'IPv6グローバル' 'なし'; fi
ping_stats 2001:4860:4860::8888 10 ping6
IP6=$(curl -6 -s --max-time 10 https://api6.ipify.org)
echo "IPv6で外部HTTPS到達: ${IP6:-NG}"; sum 'IPv6 HTTPS到達' "${IP6:+OK}${IP6:-NG}"
echo "デュアルスタックで優先される側: $(curl -s --max-time 10 https://api64.ipify.org)"

# =========================================================================
sec '12. グローバルIP・逆引き・ISP'
IP4=$(curl -4 -s --max-time 10 https://api.ipify.org)
PTR=$(dig +short -x "$IP4" 2>/dev/null | head -1)
echo "IPv4グローバル: $IP4"; echo "逆引き        : ${PTR:-(なし)}"
echo "ipinfo(v4)    : $(curl -s --max-time 10 https://ipinfo.io/$IP4/json | tr -s ' \n' ' ')"
[ -n "$IP6" ] && echo "ipinfo(v6)    : $(curl -s --max-time 10 https://ipinfo.io/$IP6/json | tr -s ' \n' ' ')"
sum 'グローバルIP/逆引き' "$IP4 / ${PTR:-なし}"

# =========================================================================
sec '13. DNS解決時間（設定DNS/ルーター vs 1.1.1.1 vs 8.8.8.8, dig の Query time）'
SYSDNS=$(scutil --dns | awk '/nameserver\[[0-9]+\]/{print $3}' | grep -v ':' | sort -u | tr '\n' ' ')
echo "設定DNS: $SYSDNS"
DOMAINS="www.google.com www.yahoo.co.jp www.amazon.co.jp www.youtube.com ja.wikipedia.org www.nhk.or.jp www.rakuten.co.jp www.apple.com"
for srv in $(echo $SYSDNS $GW 1.1.1.1 8.8.8.8 | tr ' ' '\n' | awk 'NF && !s[$0]++'); do
  for round in 1 2; do
    : > "$TMP/dns"
    for d in $DOMAINS; do
      q=$(dig @"$srv" "$d" A +tries=1 +time=2 2>/dev/null | awk '/Query time/{print $4}')
      echo "${q:--1}" >> "$TMP/dns"
    done
    res=$(sort -n "$TMP/dns" | awk '$1>=0{a[n++]=$1}END{if(n)printf "成功 %d/8  中央値 %d ms  最大 %d ms", n, a[int(n/2)], a[n-1]; else print "全失敗"}')
    echo "  $srv  ${round}回目: $res"
    [ $round = 1 ] && sum "DNS $srv" "$res"
  done
done

# =========================================================================
sec '14. 直近7日のログ（リンク断・Wi-Fi切断）※数分かかることがある'
log show --last 7d --style compact --predicate 'eventMessage CONTAINS[c] "link down" OR eventMessage CONTAINS[c] "linkdown" OR eventMessage CONTAINS[c] "Disassoc" OR eventMessage CONTAINS[c] "deauth"' > "$TMP/log.txt" 2>/dev/null
echo "該当行数: $(wc -l < "$TMP/log.txt")"
echo "日別件数:"; awk '{print $1}' "$TMP/log.txt" | grep -E '^[0-9]{4}-' | sort | uniq -c
sub '直近30行'; tail -n 30 "$TMP/log.txt"
sum 'リンク断等ログ(7日)' "$(wc -l < "$TMP/log.txt" | tr -d ' ') 行"

# =========================================================================
sec '15. ルーター機種の特定（HTTP GET のみ・ログインはしない）'
echo "ゲートウェイ $GW のMAC: $(arp -n "$GW" | awk '{print $4}')（先頭6桁=メーカーOUI）"
curl -s -m 6 -A 'Mozilla/5.0' -D "$TMP/hdr" -o "$TMP/body" "http://$GW/"
grep -Ei '^(HTTP|Server|WWW-Authenticate|Location|X-Powered-By)' "$TMP/hdr"
grep -Eio '<title[^>]*>[^<]*</title>' "$TMP/body" | head -1
grep -Eio '[^<>"]{0,40}(model|product|WSR-|WXR-|WN-|Aterm|Archer|RT-|NVR|PR-|RV-|HGW|Deco|ASUS|NETGEAR|BUFFALO|ELECOM|TP-Link|YAMAHA|NEC)[^<>"]{0,40}' "$TMP/body" | sort -u | head -12

# =========================================================================
sec '16. 電源設定'
pmset -g
sub 'AC/バッテリー別'; pmset -g custom
echo '（macOSはWi-Fi/有線アダプタの省電力を個別に切り替える設定は基本的に無い）'

# =========================================================================
sec '要約（この部分だけでも共有してくれたら分析できる）'
cat "$SUMMARY"
echo; echo "結果ファイル: $OUT"
echo '※ ファイルにはグローバルIP・MACアドレス・SSIDが含まれるので、共有先に注意。'
rm -rf "$TMP"
