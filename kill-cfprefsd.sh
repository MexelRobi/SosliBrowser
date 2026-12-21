#!/bin/zsh
# kill-cfprefsd.sh – Kills both cfprefsd instances via pymobiledevice3
#
# CORRECT ORDER:
#   1. Edit the plist in SosliBrowser -> SAVE   (write your value to disk)
#   2. Run this script                          (kill cfprefsd -> respawn
#                                                reads YOUR value from disk)
#   3. In SosliBrowser: NOTIFY ALL
#   4. Reboot -> flush writes your value
#
# Usage: ./kill-cfprefsd.sh
set -e

echo "[0] IMPORTANT: edit the plist in SosliBrowser -> SAVE BEFORE running this."
echo "    (kill makes cfprefsd respawn and re-read your saved value)"
read -q "?         Press y to continue (or edit the plist first): " || { echo; echo "Aborted."; exit 0; }
echo

echo "[1] Finding cfprefsd PIDs..."
PIDS=$(pymobiledevice3 processes ps | python3 -c "
import sys, json
data = json.load(sys.stdin)
for pid, info in data.items():
    if info.get('ProcessName') == 'cfprefsd':
        print(pid)
")

if [ -z "$PIDS" ]; then
    echo "ERROR: no cfprefsd process found"
    exit 1
fi

echo "[2] Found PIDs: $(echo $PIDS | tr '\n' ' ')"

for PID in ${(f)PIDS}; do
    echo "[3] Killing PID $PID..."
    pymobiledevice3 developer dvt kill "$PID" 2>&1 | grep -v WARNING || true
    sleep 1
done

echo "[4] Verifying respawn..."
sleep 2
pymobiledevice3 processes ps | python3 -c "
import sys, json
data = json.load(sys.stdin)
new = [pid for pid, info in data.items() if info.get('ProcessName') == 'cfprefsd']
print('New PIDs (cold cache):', ', '.join(new) if new else 'NOT RESPAWNED YET')
"

echo "[5] Done. cfprefsd has a cold cache and re-read your saved value."
echo "    -> Next: NOTIFY ALL in SosliBrowser -> Reboot"
