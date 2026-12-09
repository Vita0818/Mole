// Each GUI job owns a supervisor until its descendants have stopped.
// kqueue wakes on forks, exit and signals; there is no idle polling.
#include <sys/event.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <libproc.h>
#include <unistd.h>
#include <util.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <math.h>
#include <time.h>

typedef struct { pid_t pid; uint64_t sec, usec; } owned_process;
static owned_process *owned;
static size_t owned_count, owned_capacity;
static int queue_fd;
static pid_t supervisor;
static volatile sig_atomic_t interrupted;
static void on_signal(int value) { if (!interrupted) interrupted = value; }
static double now(void) {
    struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1000000000.0;
}
static int information(pid_t pid, struct proc_bsdinfo *value) {
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, value, sizeof(*value)) == sizeof(*value);
}
static int same_process(owned_process p) {
    struct proc_bsdinfo value;
    return information(p.pid, &value) && value.pbi_start_tvsec == p.sec && value.pbi_start_tvusec == p.usec;
}
static void watch(pid_t pid) {
    struct kevent event;
    EV_SET(&event, pid, EVFILT_PROC, EV_ADD | EV_CLEAR, NOTE_EXIT | NOTE_FORK, 0, NULL);
    kevent(queue_fd, &event, 1, NULL, 0, NULL);
}
static void remember(pid_t pid) {
    if (pid <= 1 || pid == supervisor) return;
    struct proc_bsdinfo value;
    if (!information(pid, &value)) return;
    for (size_t i = 0; i < owned_count; ++i) {
        if (owned[i].pid != pid) continue;
        if (owned[i].sec == value.pbi_start_tvsec && owned[i].usec == value.pbi_start_tvusec) return;
        owned[i] = (owned_process){pid, value.pbi_start_tvsec, value.pbi_start_tvusec};
        watch(pid); return;
    }
    if (owned_count == owned_capacity) {
        size_t capacity = owned_capacity ? owned_capacity * 2 : 32;
        owned_process *next = realloc(owned, capacity * sizeof(*owned));
        if (!next) { interrupted = SIGTERM; return; }
        owned = next; owned_capacity = capacity;
    }
    owned[owned_count++] = (owned_process){pid, value.pbi_start_tvsec, value.pbi_start_tvusec};
    watch(pid);
}
static void list(uint32_t type, pid_t value) {
    int bytes = proc_listpids(type, (uint32_t)value, NULL, 0);
    if (bytes <= 0) return;
    bytes += 32 * sizeof(pid_t);
    pid_t *pids = calloc(1, (size_t)bytes);
    if (!pids) { interrupted = SIGTERM; return; }
    int count = proc_listpids(type, (uint32_t)value, pids, bytes) / (int)sizeof(pid_t);
    for (int i = 0; i < count; ++i) remember(pids[i]);
    free(pids);
}
static void collect(void) {
    for (size_t i = 0; i < owned_count;) {
        if (!same_process(owned[i])) owned[i] = owned[--owned_count];
        else ++i;
    }
    // Keeping the group leader alive reserves its ID and exposes disowned
    // children even after their original shell has exited.
    list(PROC_PGRP_ONLY, supervisor);
    list(PROC_PPID_ONLY, supervisor);
    for (size_t i = 0; i < owned_count; ++i)
        if (same_process(owned[i])) list(PROC_PPID_ONLY, owned[i].pid);
}
static int living(void) {
    int count = 0;
    for (size_t i = 0; i < owned_count; ++i) {
        struct proc_bsdinfo value;
        if (information(owned[i].pid, &value) && value.pbi_start_tvsec == owned[i].sec &&
            value.pbi_start_tvusec == owned[i].usec && value.pbi_status != 5 /* SZOMB */) ++count;
    }
    return count;
}
static void await_reaping(void) {
    double deadline = now() + 0.35;
    while (now() < deadline) {
        int present = 0;
        for (size_t i = 0; i < owned_count; ++i) if (same_process(owned[i])) ++present;
        if (!present) return;
        struct timespec pause = {0, 10000000}; nanosleep(&pause, NULL);
    }
}
static void signal_owned(int signal) {
    for (size_t i = owned_count; i > 0; --i)
        if (same_process(owned[i - 1])) kill(owned[i - 1].pid, signal);
}
static void cleanup(pid_t child, int *status, int *reaped) {
    collect();
    if (!living()) {
        if (!*reaped) { while (waitpid(child, status, 0) < 0 && errno == EINTR) {} *reaped = 1; }
        await_reaping();
        return;
    }
    // Freeze first, capture any racing forks, then permit graceful teardown.
    // Birth times are checked on every signal, including escalation.
    for (int i = 0; i < 3; ++i) { signal_owned(SIGSTOP); collect(); }
    signal_owned(SIGTERM); signal_owned(SIGCONT);
    double deadline = now() + 0.35;
    while (living() && now() < deadline) {
        collect();
        if (!*reaped && waitpid(child, status, WNOHANG) == child) *reaped = 1;
        struct timespec pause = {0, 10000000}; nanosleep(&pause, NULL);
    }
    collect(); signal_owned(SIGSTOP); collect(); signal_owned(SIGKILL); signal_owned(SIGCONT);
    if (!*reaped) { while (waitpid(child, status, 0) < 0 && errno == EINTR) {} *reaped = 1; }
    deadline = now() + 0.35;
    while (living() && now() < deadline) {
        collect(); signal_owned(SIGKILL);
        struct timespec pause = {0, 10000000}; nanosleep(&pause, NULL);
    }
    await_reaping();
}
int main(int argc, char **argv) {
    int offset = 1, master = -1, slave = -1, saved_foreground = -1;
    double duration = 0;
    int session_tty = argc > 2 && strcmp(argv[1], "--session-tty") == 0;
    int tty_input = argc > 2 && strcmp(argv[1], "--tty-input") == 0;
    int timed = argc > 3 && strcmp(argv[1], "--timeout") == 0;
    pid_t owner = getppid();
    if (timed) {
        char *end;
        duration = strtod(argv[2], &end);
        if (*end || !isfinite(duration) || duration <= 0) return 64;
        offset = 3;
    }
    if (session_tty || tty_input) {
        if (session_tty && getsid(0) != getpid()) {
            if (setsid() < 0 && (errno != EPERM || setpgid(0, getpgid(owner)) < 0 || setsid() < 0)) {
                perror("setsid"); return 70;
            }
        }
        if (openpty(&master, &slave, NULL, NULL, NULL) != 0) { perror("openpty"); return 70; }
        if (session_tty) {
            if (ioctl(slave, TIOCSCTTY, 0) < 0) { perror("controlling terminal"); return 70; }
            tcsetpgrp(slave, getpgrp());
        } else if (dup2(slave, STDIN_FILENO) < 0) return 70;
        offset = 2;
    }
    if (argc <= offset || (!timed && argv[offset][0] != '/')) return 64;
    if (isatty(STDIN_FILENO) && tcgetpgrp(STDIN_FILENO) == getpgrp()) saved_foreground = getpgrp();
    if (getpgrp() != getpid() && setpgid(0, 0) != 0) { perror("process group"); return 70; }
    supervisor = getpid();
    queue_fd = kqueue();
    if (queue_fd < 0) { perror("kqueue"); return 70; }
    fcntl(queue_fd, F_SETFD, FD_CLOEXEC);
    struct sigaction action = {0}; action.sa_handler = on_signal; sigemptyset(&action.sa_mask);
    for (int i = 0; i < 3; ++i) sigaction((int[]){SIGTERM, SIGINT, SIGHUP}[i], &action, NULL);
    signal(SIGTTOU, SIG_IGN);
    if (saved_foreground >= 0) tcsetpgrp(STDIN_FILENO, supervisor);
    struct kevent owner_event;
    EV_SET(&owner_event, owner, EVFILT_PROC, EV_ADD | EV_CLEAR, NOTE_EXIT, 0, NULL);
    if (kevent(queue_fd, &owner_event, 1, NULL, 0, NULL) < 0) { perror("watch owner"); return 70; }
    int gate[2];
    if (pipe(gate) != 0) return 70;
    pid_t child = fork();
    if (child < 0) return 70;
    if (child == 0) {
        close(gate[1]); char start;
        if (read(gate[0], &start, 1) != 1) _exit(143);
        close(gate[0]); close(queue_fd);
        signal(SIGTERM, SIG_DFL); signal(SIGINT, SIG_DFL); signal(SIGHUP, SIG_DFL); signal(SIGTTOU, SIG_DFL);
        if (master >= 0) close(master);
        if (slave >= 0 && slave != STDIN_FILENO) close(slave);
        execvp(argv[offset], &argv[offset]);
        perror("exec"); _exit(127);
    }
    close(gate[0]); remember(child); watch(child);
    if (!interrupted && getppid() == owner) write(gate[1], "1", 1);
    close(gate[1]);
    int status = 0, reaped = 0, expired = 0;
    double deadline = duration > 0 ? now() + duration : 0;
    while (!interrupted && !reaped) {
        struct kevent events[64]; struct timespec wait, *wait_ptr = NULL;
        if (deadline > 0) {
            double left = deadline - now();
            if (left <= 0) { expired = 1; break; }
            wait.tv_sec = (time_t)left; wait.tv_nsec = (long)((left - wait.tv_sec) * 1000000000); wait_ptr = &wait;
        }
        int count = kevent(queue_fd, NULL, 0, events, 64, wait_ptr);
        if (count < 0 && errno != EINTR) { interrupted = SIGTERM; break; }
        if (count < 0) continue;
        for (int i = 0; i < count; ++i)
            if (events[i].filter == EVFILT_PROC && events[i].ident == (uintptr_t)owner && (events[i].fflags & NOTE_EXIT)) interrupted = SIGTERM;
        collect();
        if (waitpid(child, &status, WNOHANG) == child) reaped = 1;
    }
    cleanup(child, &status, &reaped);
    // Closing our own PTY generates SIGHUP for its foreground group. It is
    // transport cleanup, not a new interruption of an already completed job.
    signal(SIGHUP, SIG_IGN);
    if (saved_foreground >= 0 && tcgetpgrp(STDIN_FILENO) == supervisor) tcsetpgrp(STDIN_FILENO, saved_foreground);
    if (master >= 0) close(master);
    if (slave >= 0 && slave != STDIN_FILENO) close(slave);
    close(queue_fd);
    if (living()) { fprintf(stderr, "Some task processes could not be stopped.\n"); return 75; }
    free(owned);
    if (expired) return 124;
    if (interrupted) return 128 + interrupted;
    return WIFEXITED(status) ? WEXITSTATUS(status) : WIFSIGNALED(status) ? 128 + WTERMSIG(status) : 1;
}
