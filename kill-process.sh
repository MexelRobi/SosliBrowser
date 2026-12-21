#!/bin/zsh
# kill-process.sh – Kills all instances of a process BY NAME via pymobiledevice3
#
# CORRECT ORDER (for cfprefsd / preference workflows):
#   1. Edit the plist in SosliBrowser -> SAVE   (write your value to disk)
#   2. Run this script                          (kill -> respawn reads YOUR value)
#   3. In SosliBrowser: NOTIFY ALL
#   4. Reboot -> flush writes your value
#
# Usage:
#   ./kill-process.sh cfprefsd
#   ./kill-process.sh biomesyncd
#   ./kill-process.sh            (asks for the name interactively)
set -e

PROCESS="$1"

if [ -z "$PROCESS" ]; then
    read "?Process name to kill: " PROCESS
fi

if [ -z "$PROCESS" ]; then
    echo "ERROR: no process name given"
    echo "Usage: $0 <process-name>"
    exit 1
fi

echo "[0] Target: $PROCESS"
echo "    (if this is cfprefsd: edit the plist in SosliBrowser -> SAVE BEFORE continuing)"
read -q "?         Press y to continue: " || { echo; echo "Aborted."; exit 0; }
echo

echo "[1] Finding '$PROCESS' PIDs..."
PIDS=$(pymobiledevice3 processes ps | python3 -c "
import sys, json
target = '$PROCESS'
data = json.load(sys.stdin)
for pid, info in data.items():
    if info.get('ProcessName') == target:
        print(pid)
")

if [ -z "$PIDS" ]; then
    echo "ERROR: no process named '$PROCESS' found"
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
target = '$PROCESS'
data = json.load(sys.stdin)
new = [pid for pid, info in data.items() if info.get('ProcessName') == target]
print('New PIDs:', ', '.join(new) if new else 'NOT RESPAWNED (or not KeepAlive-managed)')
"

echo "[5] Done. '$PROCESS' killed."
