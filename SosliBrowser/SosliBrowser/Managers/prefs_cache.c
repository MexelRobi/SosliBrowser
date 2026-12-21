//
//  prefs_cache.c
//  SosliBrowser — manual cfprefsd cache refresh
//
//  cfprefsd is a KeepAlive launchd daemon: killing it is safe,
//  launchd restarts it immediately with an empty cache.
//  There are two instances (mobile + root); only the mobile one
//  is killable from our sandbox (root returns EPERM — harmless).
//

#include "prefs_cache.h"
#include <signal.h>
#include <string.h>
#include <stdint.h>

// libproc.h is macOS-only; the functions live in libproc.dylib on iOS too,
// so we declare the two prototypes we need ourselves.
extern int proc_listallpids(void *buffer, int buffersize);
extern int proc_pidpath(int pid, void *buffer, uint32_t buffersize);

#define SOSLI_PROC_PIDPATHINFO_MAXSIZE (4 * 4 * 1024) // 16 KB, same as PROC_PIDPATHINFO_MAXSIZE

int refresh_cfprefsd(void) {
    pid_t pids[1024];
    int bytes = proc_listallpids(pids, sizeof(pids));
    int count = bytes / (int)sizeof(pid_t);
    int killed = 0;

    for (int i = 0; i < count; i++) {
        char path[SOSLI_PROC_PIDPATHINFO_MAXSIZE];
        if (proc_pidpath(pids[i], path, sizeof(path)) <= 0) continue;
        if (strstr(path, "cfprefsd")) {
            if (kill(pids[i], SIGKILL) == 0) killed++;
        }
    }
    return killed;
}
