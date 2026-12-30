# 防災ダッシュボード

日本の災害・防災情報を一元表示するWebダッシュボード。

## スタック
- Python + Flask（gunicorn）+ SQLite + cron + systemd
- ポート: 5001（5000はhealth-dashboardが使用中）

## セットアップ

```bash
cd /root/bousai-dashboard

# 仮想環境作成 & パッケージインストール
python3 -m venv venv
venv/bin/python -m pip install --upgrade pip
venv/bin/python -m pip install -r requirements.txt

# 環境変数設定
cp .env.example .env
# .env を編集してSECRET_KEYを変更する

# DB初期化
venv/bin/python db/init_db.py

# データ収集（初回）
venv/bin/python scheduler/collect_all.py

# Webサーバー起動（開発用）
venv/bin/python web/app.py
```

## 本番の実行環境

Web 画面（`bousai-web`）と収集（`bousai-collect`）は、専用ユーザー `bousai` の隔離した環境で動かす。設定は `deploy/` にある。

- 書き込めるのは `/var/lib/bousai`（データベース）だけ。`/root` などのほかのファイルは見えない
- 見せているのは `config.py`・`db`・`fetchers`・`scheduler`・`web`・`venv` だけ。**ほかのファイルを読み込む変更をしたら、両方の service の `BindReadOnlyPaths` に追加する**
- `git pull` のあとは `systemctl restart bousai-web` で反映する
- 収集の記録は `journalctl -u bousai-collect` で見る

以前の環境からの切り替え（1回だけ。失敗したら元に戻る。毎時0分の前後は避ける）:

```bash
cd /root/bousai-dashboard
git pull
python3 -m venv venv
venv/bin/python -m pip install --upgrade pip
venv/bin/python -m pip install -r requirements.txt
bash deploy/migrate-to-isolated.sh
```

あとで元に戻すとき（`.env` も切り替え前に戻る。切り替え後に集めた情報と登録した地域は引き継がれず、`/var/lib/private/bousai.old` に残る）:

```bash
cd /root/bousai-dashboard &&
ls data/before-isolation/web.service data/before-isolation/env &&
systemctl stop bousai-web bousai-collect &&
cp data/before-isolation/web.service /etc/systemd/system/bousai-web.service &&
cp data/before-isolation/env .env &&
rm -f /etc/systemd/system/bousai-collect.service /var/lib/bousai &&
mv /var/lib/private/bousai /var/lib/private/bousai.old &&
systemctl daemon-reload && systemctl start bousai-web
```

新しいサーバーでは、`.env` の `DB_PATH` を `/var/lib/bousai/disaster.db` にし、`deploy/` の service 2つを `/etc/systemd/system/` に複製して、`systemctl enable --now bousai-web` と `systemctl start bousai-collect` を実行する。

## データソース

| ソース | URL | 備考 |
|---|---|---|
| 地震情報 | P2P地震情報v2 API | code=551のみ |
| 警報・注意報 | 気象庁警報JSON | 都道府県単位 |
| 台風情報 | 気象庁情報一覧JSON | 発生中のみ |
| 熱中症アラート | 気象庁 VPFT50 XML | 名前空間対応 |
| 噴火警報 | 気象庁情報一覧JSON | スケルトン実装 |
| 津波警報・注意報 | 気象庁 VTSE41 / VTWW53 XML | 遠地地震はVTSE41、近地地震はVTWW53 |
| 河川洪水予報 | (後続フェーズ) | スケルトン実装 |
| 環境情報 | 気象庁情報一覧JSON | スケルトン実装 |
| 大気汚染 | そらまめ君 (Phase2) | APIキー必要 |

## cronセットアップ

```bash
chmod +x cron/setup_cron.sh cron/run_collect.sh
./cron/setup_cron.sh
```

毎時0分にデータ収集が実行される（`bousai-collect` を起動する）。

## 津波電文について

気象庁の津波電文には近地地震と遠地地震で異なる電文種別コードが使用される。

| 電文種別 | 対象 | フィード |
|---|---|---|
| `VTWW53` | 近地地震の津波警報・注意報 | eqvol ATOMフィード |
| `VTSE41` | 遠地地震の津波警報・注意報・予報 | eqvol ATOMフィード |

遠地地震（例：フィリピン沖・チリ沖等の海外震源）の場合は `VTSE41` として配信される。
`fetchers/atom.py` の `HANDLERS` に両方を登録することで、どちらの震源の津波情報も受信・表示できる。
