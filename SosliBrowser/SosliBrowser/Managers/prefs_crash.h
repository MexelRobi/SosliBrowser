//
//  prefs_crash.h
//  SosliBrowser — cfprefsd crash test
//

#ifndef prefs_crash_h
#define prefs_crash_h

#include <stdio.h>

/// Snapshots the PIDs of all running cfprefsd instances.
/// Returns a pointer to an internal static array (valid until the next call).
const int *prefs_crash_snapshot_pids(void);

/// Number of PIDs in the last snapshot.
int prefs_crash_pid_count(void);

/// Writes a malicious plist into our OWN container (bundle-id domain),
/// triggers cfprefsd to parse it via CFPreferencesCopyAppValue, then
/// restores the original file immediately. Hard dispatch timers guarantee
/// cleanup at 1s and 3s even if the trigger hangs.
/// Returns a short status string (static buffer).
const char *prefs_crash_run(void);

#endif /* prefs_crash_h */
