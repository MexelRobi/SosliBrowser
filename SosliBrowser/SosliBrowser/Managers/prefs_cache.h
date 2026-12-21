//
//  prefs_cache.h
//  SosliBrowser — manual cfprefsd cache refresh
//

#ifndef prefs_cache_h
#define prefs_cache_h

#include <stdio.h>

/// Kills all cfprefsd instances we can reach; launchd restarts them
/// immediately (KeepAlive) with an empty cache.
/// Returns the number of successfully killed instances.
int refresh_cfprefsd(void);

#endif /* prefs_cache_h */
