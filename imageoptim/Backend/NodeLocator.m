//
//  NodeLocator.m
//  Optimel
//

#import "NodeLocator.h"

NSString *const IONodePathKey = @"NodePath";

static NSString *cachedPath;
static BOOL cached;

static BOOL IOIsExecutable(NSString *path) {
    return path.length && [[NSFileManager defaultManager] isExecutableFileAtPath:path];
}

/// Highest-versioned `bin/node` under a directory of per-version installs.
static NSString *_Nullable IONewestInstall(NSString *versionsDir) {
    NSArray *versions = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:versionsDir error:nil];
    versions = [versions sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return [b compare:a options:NSNumericSearch];
    }];
    for (NSString *v in versions) {
        NSString *candidate = [[versionsDir stringByAppendingPathComponent:v] stringByAppendingPathComponent:@"bin/node"];
        if (IOIsExecutable(candidate)) return candidate;
    }
    return nil;
}

static NSString *_Nullable IONodeFromLoginShell(void) {
    NSString *shell = NSProcessInfo.processInfo.environment[@"SHELL"];
    if (!IOIsExecutable(shell)) shell = @"/bin/zsh";
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:shell];
    task.arguments = @[@"-l", @"-c", @"command -v node"];
    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    task.standardError = [NSFileHandle fileHandleWithNullDevice];
    task.standardInput = [NSFileHandle fileHandleWithNullDevice];
    if (![task launchAndReturnError:nil]) return nil;
    // A broken shell profile must not hang the app.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        if (task.isRunning) [task terminate];
    });
    NSData *output = [pipe.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    NSString *path = [[[NSString alloc] initWithData:output encoding:NSUTF8StringEncoding]
                      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    path = [path componentsSeparatedByString:@"\n"].lastObject; // profiles may print banners first
    return IOIsExecutable(path) ? path : nil;
}

static NSString *_Nullable IOFindNode(void) {
    NSString *custom = [[NSUserDefaults standardUserDefaults] stringForKey:IONodePathKey];
    if (IOIsExecutable(custom.stringByExpandingTildeInPath)) return custom.stringByExpandingTildeInPath;

    NSString *home = NSHomeDirectory();
    NSArray<NSString *> *fixed = @[
        @"/opt/homebrew/bin/node",
        @"/usr/local/bin/node",
        @"/opt/local/bin/node", // MacPorts
        [home stringByAppendingPathComponent:@".volta/bin/node"],
        [home stringByAppendingPathComponent:@".local/share/fnm/aliases/default/bin/node"],
        [home stringByAppendingPathComponent:@"Library/Application Support/fnm/aliases/default/bin/node"],
        [home stringByAppendingPathComponent:@".local/share/mise/shims/node"],
        [home stringByAppendingPathComponent:@".asdf/shims/node"],
        [home stringByAppendingPathComponent:@".nodenv/shims/node"],
    ];
    for (NSString *path in fixed) {
        if (IOIsExecutable(path)) return path;
    }
    NSString *nvm = IONewestInstall([home stringByAppendingPathComponent:@".nvm/versions/node"]);
    if (nvm) return nvm;
    return IONodeFromLoginShell();
}

NSString *IONodePath(void) {
    @synchronized([NSUserDefaults class]) {
        if (!cached || (cachedPath && !IOIsExecutable(cachedPath))) {
            cachedPath = IOFindNode();
            cached = YES;
        }
        return cachedPath;
    }
}

void IONodePathReset(void) {
    @synchronized([NSUserDefaults class]) {
        cached = NO;
        cachedPath = nil;
    }
}
