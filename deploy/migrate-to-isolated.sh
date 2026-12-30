#!/bin/bash
# 防災ダッシュボードの Web 画面と収集を、専用ユーザーの隔離した環境に移す（1回だけ、root で実行）。
# データベースは複製し、元の data/ と .venv/ は残す。失敗したら元の設定で起動し直す。
#
# 先に venv を作っておくこと: python3 -m venv venv && venv/bin/python -m pip install -r requirements.txt
set -euo pipefail

WEB=${WEB:-bousai-web}
COLLECT=${COLLECT:-bousai-collect}
STATE_NAME=${STATE_NAME:-bousai}
APP=${APP:-/root/bousai-dashboard}
URL=${URL:-http://127.0.0.1:5001}
UNITS=${UNITS:-/etc/systemd/system}
STATE=/var/lib/private/$STATE_NAME
BAK=$APP/data/before-isolation

die() { echo "❌ $1（変更なし）"; exit 1; }
counts() {  # 全部の表の件数
  python3 - "$1" <<'PY'
import sqlite3, sys
db = sqlite3.connect(f"file:{sys.argv[1]}?mode=ro", uri=True)
assert db.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
names = [r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table' ORDER BY name")]
print(" ".join(f'{n}={db.execute(f"SELECT COUNT(*) FROM {n}").fetchone()[0]}' for n in names))
PY
}

echo "== 1. 事前確認"
[ -f "$APP/data/disaster.db" ] || die "元のデータベースがありません"
[ "$(grep -c '^DB_PATH=' "$APP/.env")" = 1 ] || die ".env に DB_PATH の行が1つ必要です"
grep -qx "DB_PATH=$APP/data/disaster.db" "$APP/.env" || die ".env の DB_PATH が想定と違います"
[ ! -e "$BAK" ] || die "前回の控えがあります: $BAK"
[ ! -e "$STATE" ] || die "移行先がすでにあります: $STATE"
[ ! -e "/var/lib/$STATE_NAME" ] && [ ! -L "/var/lib/$STATE_NAME" ] || die "別のフォルダがあります: /var/lib/$STATE_NAME"
"$APP/venv/bin/python" -c "import flask, gunicorn, lxml, requests, dotenv" || die "venv がないか、部品が足りません"
[ -f "$UNITS/$WEB.service" ] || die "$WEB.service がありません"
[ ! -e "$UNITS/$COLLECT.service" ] || die "$COLLECT.service がすでにあります"
for f in "$WEB" "$COLLECT"; do grep -q '^DynamicUser=yes' "$APP/deploy/$f.service" || die "deploy/$f.service が正しくありません"; done
if pgrep -f 'scheduler/collect_all.py' >/dev/null; then die "収集の途中です。1分ほどおいてください"; fi
case "$(date +%M)" in 58|59|00|01) die "毎時0分の収集と重なります。2分過ぎに実行してください" ;; esac

echo "== 2. 停止して複製"
mkdir -m 700 "$BAK"
cp -p "$UNITS/$WEB.service" "$BAK/web.service"
cp -p "$APP/.env" "$BAK/env"
restore() {
  trap - ERR; trap '' INT TERM HUP PIPE; set +e
  echo "❌ $1 元の設定に戻します（元のデータは無事です）"
  systemctl stop "$WEB" "$COLLECT"
  rm -f "$UNITS/$COLLECT.service"
  cat "$BAK/web.service" > "$UNITS/$WEB.service"; cat "$BAK/env" > "$APP/.env"
  systemctl daemon-reload; systemctl start "$WEB"
  [ ! -e "$STATE" ] || mv "$STATE" "$STATE.failed-$(date +%Y%m%d-%H%M%S)"
  rm -f "/var/lib/$STATE_NAME"
  if cmp -s "$BAK/web.service" "$UNITS/$WEB.service" && cmp -s "$BAK/env" "$APP/.env"; then rm -rf "$BAK"
  else echo "❌ 設定を書き戻せませんでした。控えは $BAK に残しています"; fi
  exit 1
}
trap 'restore "途中で失敗しました。"' ERR INT TERM HUP PIPE
systemctl stop "$WEB"
before=$(counts "$APP/data/disaster.db")
mkdir -p /var/lib/private; chmod 700 /var/lib/private
install -d -m 700 "$STATE"
cp -p "$APP/data/disaster.db" "$STATE/"
cmp "$APP/data/disaster.db" "$STATE/disaster.db"

echo "== 3. 切り替え"
cat "$APP/deploy/$WEB.service" > "$UNITS/$WEB.service"
cat "$APP/deploy/$COLLECT.service" > "$UNITS/$COLLECT.service"
sed -i "s#^DB_PATH=.*#DB_PATH=/var/lib/$STATE_NAME/disaster.db#" "$APP/.env"
chmod 600 "$APP/.env"
systemctl daemon-reload
systemctl start "$WEB"
ok=
for _ in $(seq 30); do
  if curl -sf -m 2 "$URL/api/status" | grep -q '"ok":true'; then ok=1; break; fi
  sleep 0.5
done
[ -n "$ok" ] || restore "起動を確認できません。"

echo "== 4. 確認"
after=$(counts "$STATE/disaster.db")
echo "  移行前: $before"
echo "  移行後: $after"
[ "$after" = "$before" ] || restore "件数が一致しません。"
for p in / /quake /warning /typhoon /heatstroke /volcano /river /tsunami /environment /areas; do
  curl -sf -o /dev/null -m 10 "$URL$p" || restore "$p を開けません。"
done
echo "  収集を1回実行します"
since=$(date "+%Y-%m-%d %H:%M:%S")
systemctl start "$COLLECT" || restore "収集に失敗しました。"
latest=$(curl -sf -m 10 "$URL/api/status")
python3 -c 'import json,sys; s=json.loads(sys.argv[1])["sources"]; s=[x for x in s if x["source"] in ("atom","air")]; print("  収集:", *(x["source"]+"="+x["status"] for x in s)); sys.exit({x["source"] for x in s if x["status"]=="ok"} != {"atom","air"})' "$latest" || restore "収集の結果が正常ではありません。"
# 情報を取れなくても 0 件として正常に終わるため、記録も確かめる
journalctl --sync
log=$(journalctl -u "$COLLECT" --since "$since" --no-pager -o cat)
[[ "$log" == *"エントリ数: "* ]] || restore "収集の記録を確認できません。"
if grep -E 'エントリが取得できませんでした|\[ERROR\]' <<< "$log"; then restore "情報を取得できませんでした。"; fi
pid=$(systemctl show -p MainPID --value "$WEB")
[ "$pid" != 0 ] && systemctl is-active -q "$WEB" || restore "サービスが動いていません。"
[ "$(stat -c %u "/proc/$pid")" != 0 ] || restore "root のまま動いています。"
owner=$(stat -c %u "$STATE")
[ "$owner" != 0 ] && [ "$(stat -c %u "$STATE/disaster.db")" = "$owner" ] || restore "データベースの所有者が正しくありません。"
trap - ERR INT TERM HUP PIPE
echo "✅ 移行しました（実行ユーザー: $(ps -o user= -p "$pid")）。元の data/・.venv/ は、問題がないことを確かめてから消してください"
