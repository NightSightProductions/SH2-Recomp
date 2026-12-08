// SILENT HILL 2 (2024) settings for the game-agnostic runtime (see framework/runtime/game.h).
#include "game.h"
#include <sys/resource.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <CoreFoundation/CoreFoundation.h>

// An app started from Finder gets 256 file descriptors; Unreal keeps its pak and IoStore containers open.
__attribute__((constructor)) static void raise_file_limit(void) {
    struct rlimit rl;
    if (getrlimit(RLIMIT_NOFILE, &rl)) return;
    rlim_t want = rl.rlim_max == RLIM_INFINITY || rl.rlim_max > 10240 ? 10240 : rl.rlim_max;
    if (rl.rlim_cur >= want) return;
    rl.rlim_cur = want;
    setrlimit(RLIMIT_NOFILE, &rl);
}

// Started by Steam (NightSight Recomp, framework/tools/nsr.py), the game keeps its Saved folder where Steam's
// Auto-Cloud looks for the Windows release's: the user folder of the prefix Steam made for the game,
// steamapps/compatdata/<app>/pfx/drive_c/users/steamuser. The runtime's C:\users\Player becomes a link to it, in a
// data folder of its own (sh2-recomp/steam), so what a run outside Steam saved stays apart in sh2-recomp/c.
__attribute__((constructor)) static void steam_prefix(void) {
    const char *compat = getenv("STEAM_COMPAT_DATA_PATH"), *home = getenv("HOME");
    if (!compat || !*compat || !home || getenv("SH2_DATA_DIR")) return;
    char user[2048], data[1024], users[1100], link[1200], now[2048];
    snprintf(user, sizeof user, "%s/pfx/drive_c/users/steamuser", compat);
    struct stat st;
    if (stat(user, &st) || !S_ISDIR(st.st_mode)) return;
    snprintf(data, sizeof data, "%s/Library/Application Support/sh2-recomp", home); mkdir(data, 0755);
    snprintf(data, sizeof data, "%s/Library/Application Support/sh2-recomp/steam", home); mkdir(data, 0755);
    snprintf(users, sizeof users, "%s/c", data); mkdir(users, 0755);
    snprintf(users, sizeof users, "%s/c/users", data); mkdir(users, 0755);
    snprintf(link, sizeof link, "%s/Player", users);
    ssize_t n = readlink(link, now, sizeof now - 1);
    if (n >= 0) { now[n] = 0; if (strcmp(now, user)) { unlink(link); n = -1; } }
    if (n < 0 && symlink(user, link)) return;          // (something else is there: the usual data folder stays)
    setenv("SH2_DATA_DIR", data, 1);
}

// After the app was stopped the hard way (Steam's Stop button, a crash), macOS asks at the next start whether to
// reopen its windows, in a modal alert on the main thread: the game waits for the answer before it draws anything.
// A game has no windows to restore, so the question is never asked.
__attribute__((constructor)) static void no_window_restoring(void) {
    CFPreferencesSetAppValue(CFSTR("ApplePersistenceIgnoreState"), kCFBooleanTrue, kCFPreferencesCurrentApplication);
    CFPreferencesSetAppValue(CFSTR("NSQuitAlwaysKeepsWindows"), kCFBooleanFalse, kCFPreferencesCurrentApplication);
}

// Unreal's Windows splash screen decodes its image with WIC (COM) on a thread of its own and does not check that the
// imaging factory exists. The runtime has no WIC: no splash.
static const char *const extra_args[] = { "-nosplash", NULL };

const RtGame rt_game = {
    .name = "SILENT HILL 2",
    // The engine's executable. SHProto.exe in the game folder's root is Unreal's 329 KB bootstrap launcher, which
    // only starts this one.
    .exe = "SHProto/Binaries/Win64/SHProto-Win64-Shipping.exe",
    .win_dir = "C:\\Program Files (x86)\\Steam\\steamapps\\common\\SILENT HILL 2",
    .data_name = "sh2-recomp",
    .log_name = "SH2-recomp",
    .env_prefix = "SH2",
    .steam_folder = "SILENT HILL 2",
    .steam_app_id = 2124490,
    .relaunch_prefix = "SHProto",
    .extra_args = extra_args,
    .cloud_save_dir = NULL,
    .cloud_prefix = NULL,
    .computer_name = "MAC",
    .pick_folder_msg = "Choose your SILENT HILL 2 game folder: the one that contains SHProto.exe.",
    // Unreal reads LOCALAPPDATA and friends for its Saved folder, and drives the cursor itself
    .windows_env = 1,
    .win32_cursors = 1,
    // Unreal moves to SHProto\Binaries\Win64 at startup and names its files relative to that folder
    .guest_cwd = 1,
    .steam_offline_logged_off = 1,
    .offline_no_http = 1,
    // The one build the translated code is made from (SHA_STEAM in the Makefile), and only for who owns the game
    .exe_sha256 = "c21ae87cdd186ca22760ad7aa66973eaac2a4d9a4e437a3b42daaab08eb729bc",
    .steam_require_ownership = 1,
};
