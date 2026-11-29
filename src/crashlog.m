// Minimal crash logger: records fatal signals and Objective-C exceptions in
// Documents/spotifill.log, because iOS
// stops writing crash reports for an app after a number of crashes per day.
//
// Signal handlers run on their own stack, log the faulting context and a
// backtrace as image+offset, then restore the previous handler and re-raise so
// any other crash reporter (and the system) still sees the crash.

#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <fcntl.h>
#import <stdarg.h>
#import <unistd.h>
#import <execinfo.h>
#import <objc/objc-exception.h>
#import <signal.h>
#import <sys/ucontext.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>

// Append-only, fsync'd log in the app's Documents folder (cleared at each launch).
static int gLogFd = -2;

static void spotifill_log(const char *fmt, ...) {
    if (gLogFd == -2) {
        char path[1024];
        const char *home = getenv("HOME");
        snprintf(path, sizeof path, "%s/Documents/spotifill.log", home ? home : "/tmp");
        gLogFd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    }
    if (gLogFd < 0) return;
    char line[1024];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(line, sizeof line - 1, fmt, ap);
    va_end(ap);
    if (n < 0) return;
    if (n > (int)sizeof line - 2) n = sizeof line - 2;
    line[n++] = '\n';
    write(gLogFd, line, (size_t)n);
    fsync(gLogFd);
}

// Name/reason of the last Objective-C exception thrown (see on_objc_exception).
static char gLastException[768];

static const int kSignals[] = {SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE};
static struct sigaction gPrevious[sizeof kSignals / sizeof *kSignals];

static void log_frame(const char *label, uintptr_t addr) {
    Dl_info info;
    if (addr && dladdr((const void *)addr, &info) && info.dli_fname) {
        const char *name = strrchr(info.dli_fname, '/');
        spotifill_log("  %s %s +0x%lx %s", label, name ? name + 1 : info.dli_fname,
                      (unsigned long)(addr - (uintptr_t)info.dli_fbase), info.dli_sname ? info.dli_sname : "");
    } else {
        spotifill_log("  %s 0x%lx", label, (unsigned long)addr);
    }
}

static void log_backtrace(void) {
    void *frames[64];
    int n = backtrace(frames, 64);
    for (int i = 0; i < n; i++) {
        char label[8];
        snprintf(label, sizeof label, "#%d", i);
        log_frame(label, (uintptr_t)frames[i]);
    }
}

// Walk the crashed thread's frame-pointer chain: [fp] = caller's fp, [fp+8] = return address.
static void log_fp_chain(uintptr_t fp) {
    for (int i = 0; i < 48 && fp && !(fp & 7); i++) {
        uintptr_t next = ((uintptr_t *)fp)[0], ret = ((uintptr_t *)fp)[1];
        if (!ret) break;
        char label[8];
        snprintf(label, sizeof label, "#%d", i);
        log_frame(label, ret);
        if (next <= fp) break;  // stacks grow down; callers are at higher addresses
        fp = next;
    }
}

// Messages other libraries left for the crash reporter (e.g. the Swift runtime's
// "Fatal error: ..." text) in their __DATA,__crash_info sections.
typedef struct {
    uint64_t version, message, signature_string, backtrace, message2, thread, dialog_mode, abort_cause;
} CRAnnotations;

static void log_crash_messages(void) {
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        unsigned long size = 0;
        const struct mach_header_64 *mh = (const struct mach_header_64 *)_dyld_get_image_header(i);
        CRAnnotations *cr = (CRAnnotations *)getsectiondata(mh, "__DATA", "__crash_info", &size);
        if (!cr || size < sizeof(uint64_t) * 5) continue;
        const char *name = strrchr(_dyld_get_image_name(i), '/');
        if (cr->message) spotifill_log("crash message [%s]: %s", name ? name + 1 : "?", (const char *)cr->message);
        if (cr->message2) spotifill_log("crash message2 [%s]: %s", name ? name + 1 : "?", (const char *)cr->message2);
    }
}

static void on_signal(int sig, siginfo_t *info, void *context) {
    spotifill_log("CRASH: signal %d (%s) fault address %p", sig, strsignal(sig), info ? info->si_addr : NULL);
    if (gLastException[0]) spotifill_log("last objc exception thrown: %s", gLastException);
    ucontext_t *uc = context;
    if (uc && uc->uc_mcontext) {
        _STRUCT_ARM_THREAD_STATE64 *ts = &uc->uc_mcontext->__ss;
        log_frame("pc", (uintptr_t)__darwin_arm_thread_state64_get_pc(*ts));
        log_frame("lr", (uintptr_t)__darwin_arm_thread_state64_get_lr(*ts));
        for (int r = 0; r < 8; r++) spotifill_log("  x%d = 0x%llx", r, ts->__x[r]);
        log_crash_messages();
        spotifill_log("backtrace (frame pointers):");
        log_fp_chain((uintptr_t)__darwin_arm_thread_state64_get_fp(*ts));
    } else {
        log_crash_messages();
        spotifill_log("backtrace:");
        log_backtrace();
    }

    // Hand the crash on unchanged.
    for (size_t i = 0; i < sizeof kSignals / sizeof *kSignals; i++) {
        if (kSignals[i] == sig) {
            sigaction(sig, &gPrevious[i], NULL);
            break;
        }
    }
    raise(sig);
}

static objc_exception_preprocessor gPreviousPreprocessor;

// Every Objective-C exception passes through here when thrown, including ones
// that are caught, so only remember it (no file I/O); the signal handler logs
// the last one if the process then dies (an uncaught exception ends in abort).
static id on_objc_exception(id exception) {
    @try {
        if ([exception isKindOfClass:[NSException class]]) {
            NSException *e = exception;
            snprintf(gLastException, sizeof gLastException, "%s: %s", e.name.UTF8String ?: "?",
                     e.reason.UTF8String ?: "(no reason)");
        } else {
            snprintf(gLastException, sizeof gLastException, "%s", object_getClassName(exception));
        }
    } @catch (__unused id ignored) {
    }
    return gPreviousPreprocessor ? gPreviousPreprocessor(exception) : exception;
}

__attribute__((constructor)) static void spotifill_install_crash_logger(void) {
    static char altstack[64 * 1024];
    stack_t ss = {.ss_sp = altstack, .ss_size = sizeof altstack, .ss_flags = 0};
    sigaltstack(&ss, NULL);
    for (size_t i = 0; i < sizeof kSignals / sizeof *kSignals; i++) {
        struct sigaction sa = {0};
        sa.sa_sigaction = on_signal;
        sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
        sigemptyset(&sa.sa_mask);
        sigaction(kSignals[i], &sa, &gPrevious[i]);
    }
    gPreviousPreprocessor = objc_setExceptionPreprocessor(on_objc_exception);
    spotifill_log("spotifill loaded, crash logger installed");
}
