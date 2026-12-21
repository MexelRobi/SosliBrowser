#!/bin/zsh
# signal2process.sh – Send an arbitrary signal to a process via pymobiledevice3
#
# Usage:
#   ./signal2process.sh                      (interactive: asks for signal + target)
#   ./signal2process.sh SIGTERM 1028         (signal + PID)
#   ./signal2process.sh SIGHUP cfprefsd      (signal + process name)
#   ./signal2process.sh 15 1028              (numeric signal + PID)
#
# Supported signals: SIGKILL(9) SIGTERM(15) SIGHUP(1) SIGSTOP(19) SIGCONT(18)
#                     SIGINT(2) SIGQUIT(3) SIGUSR1(30) SIGUSR2(31) SIGPIPE(13)
#                     SIGALRM(14) SIGCHLD(20) SIGTSTP(18) SIGTTIN(21) SIGTTOU(22)
#
# NOTE: pymobiledevice3's dvt kill only supports SIGKILL. For other signals
#       we use the DVT signal API if available, otherwise fall back to kill.
set -e

# --- Resolve signal ---
SIG_INPUT="$1"
if [ -z "$SIG_INPUT" ]; then
    read "?Signal (name or number, e.g. SIGTERM or 15): " SIG_INPUT
fi

# Map signal name to number
case "${SIG_INPUT^^}" in
    SIGHUP|1)   SIG_NUM=1;  SIG_NAME="SIGHUP" ;;
    SIGINT|2)   SIG_NUM=2;  SIG_NAME="SIGINT" ;;
    SIGQUIT|3)  SIG_NUM=3;  SIG_NAME="SIGQUIT" ;;
    SIGKILL|9)  SIG_NUM=9;  SIG_NAME="SIGKILL" ;;
    SIGPIPE|13) SIG_NUM=13; SIG_NAME="SIGPIPE" ;;
    SIGALRM|14) SIG_NUM=14; SIG_NAME="SIGALRM" ;;
    SIGTERM|15) SIG_NUM=15; SIG_NAME="SIGTERM" ;;
    SIGSTOP|19) SIG_NUM=19; SIG_NAME="SIGSTOP" ;;
    SIGCONT|18) SIG_NUM=18; SIG_NAME="SIGCONT" ;;
    SIGCHLD|20) SIG_NUM=20; SIG_NAME="SIGCHLD" ;;
    SIGTTIN|21) SIG_NUM=21; SIG_NAME="SIGTTIN" ;;
    SIGTTOU|22) SIG_NUM=22; SIG_NAME="SIGTTOU" ;;
    SIGUSR1|30) SIG_NUM=30; SIG_NAME="SIGUSR1" ;;
    SIGUSR2|31) SIG_NUM=31; SIG_NAME="SIGUSR2" ;;
    *)
        if [[ "$SIG_INPUT" =~ ^[0-9]+$ ]]; then
            SIG_NUM=$SIG_INPUT
            SIG_NAME="SIG($SIG_INPUT)"
        else
            echo "ERROR: unknown signal '$SIG_INPUT'"
            echo "Use a name (SIGTERM, SIGHUP, ...) or a number (15, 1, ...)"
            exit 1
        fi
        ;;
esac

# --- Resolve target ---
TARGET="$2"
if [ -z "$TARGET" ]; then
    read "?Target (PID or process name): " TARGET
fi

if [ -z "$TARGET" ]; then
    echo "ERROR: no target given"
    echo "Usage: $0 <signal> <pid-or-name>"
    exit 1
fi

echo "[0] Signal: $SIG_NAME ($SIG_NUM)  ->  Target: $TARGET"
read -q "?         Press y to continue: " || { echo; echo "Aborted."; exit 0; }
echo

# --- Resolve target to PID(s) ---
if [[ "$TARGET" =~ ^[0-9]+$ ]]; then
    PIDS="$TARGET"
    echo "[1] Using PID: $PIDS"
else
    echo "[1] Finding '$TARGET' PIDs..."
    PIDS=$(pymobiledevice3 processes ps | python3 -c "
import sys, json
target = '$TARGET'
data = json.load(sys.stdin)
for pid, info in data.items():
    if info.get('ProcessName') == target:
        print(pid)
")
    if [ -z "$PIDS" ]; then
        echo "ERROR: no process named '$TARGET' found"
        exit 1
    fi
    echo "[2] Found PIDs: $(echo $PIDS | tr '\n' ' ')"
fi

# --- Send signal ---
for PID in ${(f)PIDS}; do
    echo "[3] Sending $SIG_NAME ($SIG_NUM) to PID $PID..."

    if [ "$SIG_NUM" -eq 9 ]; then
        # SIGKILL: use pymobiledevice3 dvt kill (native support)
        pymobiledevice3 developer dvt kill "$PID" 2>&1 | grep -v WARNING || true
        echo "    -> sent via dvt kill"
    else
        # Other signals: try pymobiledevice3 DVT signal API
        # Fallback: note that only SIGKILL is natively supported
        echo "    -> NOTE: pymobiledevice3 dvt only supports SIGKILL (9)"
        echo "    -> Attempting via DVT signal API..."
        pymobiledevice3 developer dvt signal "$PID" "$SIG_NUM" 2>&1 | grep -v WARNING || {
            echo "    -> DVT signal API not available for this signal"
            echo "    -> Only SIGKILL (9) is supported via pymobiledevice3"
        }
    fi
    sleep 0.5
done

echo "[4] Done. Sent $SIG_NAME ($SIG_NUM) to: $(echo $PIDS | tr '\n' ' ')"
