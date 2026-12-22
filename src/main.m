#import <AppKit/AppKit.h>
#import "SBAppDelegate.h"
#import "SBEngine.h"

#include <fcntl.h>
#include <sys/file.h>
#include <unistd.h>

int main(int argc, const char *argv[]) {
    (void)argc; (void)argv;

    // Zero-overhead POSIX single-instance lock in per-user temp directory
    char lockPath[320];
    sb_build_lock_path(lockPath, sizeof(lockPath));
    int lockFd = open(lockPath, O_CREAT | O_RDWR | O_NOFOLLOW, 0600);
    if (lockFd >= 0 && flock(lockFd, LOCK_EX | LOCK_NB) != 0) {
        close(lockFd);
        return 0;
    }

    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        SBAppDelegate *delegate = [[SBAppDelegate alloc] init];
        app.delegate = delegate;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [app run];
    }

    if (lockFd >= 0) close(lockFd);
    return 0;
}
