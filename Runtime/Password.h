#include "SambaProcess.h"
#include <unistd.h>
#include <grp.h>
#include <sys/wait.h>
#include <pwd.h>
#include <stdlib.h>
#include <sys/stat.h>

static inline uid_t startBootWorker(const char *executable, pid_t *worker) {
    struct stat info;
    if (geteuid() != 0 || stat(executable, &info) != 0 || info.st_uid < 501) return 0;
    struct passwd *owner = getpwuid(info.st_uid);
    if (!owner) return 0;
    gid_t group = owner->pw_gid;
    if (initgroups(owner->pw_name, group) != 0) return 0;
    pid_t child = fork();
    if (child == 0) {
        if (setgid(group) || setuid(info.st_uid)) _exit(1);
        char *args[] = {(char *)executable, "--boot", NULL};
        char *environment[] = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin", NULL};
        execve(executable, args, environment);
        _exit(1);
    }
    *worker = child;
    if (setgroups(0, NULL) != 0) return 0;
    return info.st_uid;
}
