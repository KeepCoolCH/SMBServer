#include <spawn.h>
#include <fcntl.h>
#include <errno.h>
#include <stdio.h>
#include <unistd.h>

static inline int spawnSamba(const char *binary, const char *config, const char *logFile,
                             const int *listeners, int count, int input, char **environment, pid_t *pid) {
    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attributes;
    int result = posix_spawn_file_actions_init(&actions);
    if (result) return result;
    result = posix_spawnattr_init(&attributes);
    if (result) {
        posix_spawn_file_actions_destroy(&actions);
        return result;
    }
    result = posix_spawnattr_setflags(&attributes, POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP);
    if (!result) result = posix_spawnattr_setpgroup(&attributes, 0);
    if (!result) result = posix_spawn_file_actions_adddup2(&actions, input, STDIN_FILENO);
    if (!result) result = posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, logFile, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (!result) result = posix_spawn_file_actions_adddup2(&actions, STDOUT_FILENO, STDERR_FILENO);
    int high[count];
    int copied = 0;
    while (!result && copied < count) {
        int fd = fcntl(listeners[copied], F_DUPFD_CLOEXEC, 3 + count);
        if (fd < 0) {
            result = errno;
            break;
        }
        high[copied] = fd;
        result = posix_spawn_file_actions_adddup2(&actions, fd, 3 + copied);
        copied++;
    }
    char *args[] = {(char *)binary, "-F", "--no-process-group", "--debug-stdout", "-s", (char *)config, NULL};
    if (!result) result = posix_spawn(pid, binary, &actions, &attributes, args, environment);
    for (int i = 0; i < copied; i++) close(high[i]);
    posix_spawnattr_destroy(&attributes);
    posix_spawn_file_actions_destroy(&actions);
    return result;
}
