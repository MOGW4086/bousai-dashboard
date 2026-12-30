#!/bin/bash
# 専用ユーザーの環境（deploy/bousai-collect.service）で収集する。記録は journalctl -u bousai-collect で見る
if systemctl cat bousai-collect.service >/dev/null 2>&1; then
  exec systemctl start bousai-collect.service
fi
# まだ切り替えていない環境
cd /root/bousai-dashboard
. .venv/bin/activate
python scheduler/collect_all.py >> /root/bousai-dashboard/logs/collect.log 2>&1
