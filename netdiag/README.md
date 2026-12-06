# 自宅ネットワーク診断スクリプト（読み取り専用）

設定は一切変えない。測った結果はデスクトップの `netdiag_YYYYMMDD_HHMM.txt` に保存される。所要時間は5〜10分くらい。

## Windows
1. `netdiag_windows.ps1` をダウンロードする
2. スタートメニューで「PowerShell」を右クリックして「管理者として実行」を選ぶ（管理者でなくても動くけど、一部の項目が取れない）
3. 次を実行する
   ```
   cd $HOME\Downloads
   powershell -NoProfile -ExecutionPolicy Bypass -File .\netdiag_windows.ps1
   ```
   `-ExecutionPolicy Bypass` はこの1回だけに効く指定で、PCの設定は変えない。

## Mac
```
bash ~/Downloads/netdiag_mac.sh
```

## 測る項目
アダプタ一覧とドライバ / 実際に通信が通る経路 / Wi-Fiの状態とチャネル混雑 / 下り速度×3回 / ping 30回（ゲートウェイ・8.8.8.8・1.1.1.1）/ pathping（Macは traceroute）/ 経路MTU / IPv6 / グローバルIPと逆引きとISP / DNSの応答時間 / TCPの再送 / 7日分のログ / ルーターの機種（HTTPのGETとUPnPだけ）/ 電源と省電力の設定

結果ファイルにはグローバルIP・MACアドレス・SSIDが入るので、渡す相手に注意。
