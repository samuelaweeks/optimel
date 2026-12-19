#import "ImageOptimController.h"
#import "FilesController.h"
#import "RevealButtonCell.h"
#import "Backend/Job.h"
#import "JobProxy.h"
#import "File.h"
#import "Backend/Workers/Worker.h"
#import "PrefsController.h"
#import "MyTableView.h"
#import "SharedPrefs.h"
#import "Backend/OutputLocation.h"
#import "Optimel-Swift.h"
#import "CommandLine.h"
#include <mach/mach_host.h>
#include <mach/host_info.h>
#import <Quartz/Quartz.h>

@interface ImageOptimController () <NSToolbarDelegate>
@end

static NSToolbarIdentifier const kMainToolbarIdentifier = @"OptimelMainToolbar";
static NSToolbarItemIdentifier const kPauseItem = @"OptimelPause";
static NSToolbarItemIdentifier const kClearItem = @"OptimelClear";

/// The status bar hint shown before anything has been optimized, so it's
/// always clear where results will go.
static NSString *outputHint(NSUserDefaults *defs) {
    OutputSettings *s = [OutputSettings settingsFromDefaults:defs];
    switch (s.mode) {
        case IOOutputModeReplace:
            return NSLocalizedString(@"Drop images to optimize. Originals will be replaced (they go to the Trash).", @"status bar");
        case IOOutputModeAlongside:
            return [NSString stringWithFormat:NSLocalizedString(@"Drop images to optimize. Copies are saved next to them, ending in “%@”.", @"status bar"), s.effectiveSuffix];
        case IOOutputModeFolder:
            break;
    }
    switch (s.folderLocation) {
        case IOOutputFolderLocationCustom:
            if (s.customFolder) {
                return [NSString stringWithFormat:NSLocalizedString(@"Drop images to optimize. Copies are saved in “%@”.", @"status bar"), s.customFolder.lastPathComponent];
            }
            break;
        case IOOutputFolderLocationAsk:
            return NSLocalizedString(@"Drop images to optimize. You'll choose where the copies go.", @"status bar");
        case IOOutputFolderLocationSubfolder:
            break;
    }
    return [NSString stringWithFormat:NSLocalizedString(@"Drop images to optimize. Copies are saved in an “%@” folder next to them.", @"status bar"), s.subfolderName];
}

@implementation ImageOptimController {
    NSSplitViewController *splitController;
    NSSplitViewItem *inspectorItem;
    InspectorActions *inspectorActions;
}

extern int quitWhenDone;

static const char *kIMPreviewPanelContext = "preview";

@synthesize filesController;

- (void)applicationWillFinishLaunching:(NSNotification *)unused {
    if (quitWhenDone && !IOCommandLineShowWindow) {
        // Command-line runs work in the background: no Dock icon, no window.
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp hide:self];
    }

    NSMutableDictionary *defs = [NSMutableDictionary dictionaryWithContentsOfFile:[[NSBundle mainBundle] pathForResource:@"defaults" ofType:@"plist"]];

    NSUInteger maxTasks = [[NSProcessInfo processInfo] activeProcessorCount];

    defs[@"RunConcurrentFiles"] = @(maxTasks);
    defs[@"RunConcurrentDirscans"] = @((int)ceil((double)maxTasks / 3.9));

    // Use lighter defaults on slower machines
    if (maxTasks <= 4) {
        defs[@"OxiPngZopfliEnabled"] = @(NO);
        if (maxTasks <= 2) {
            defs[@"PngCrush2Enabled"] = @(NO);
        }
    }

    NSUserDefaults *userDefaults = [NSUserDefaults standardUserDefaults];
    [userDefaults registerDefaults:defs];

    [self initStatusbarWithDefaults:userDefaults];

    IOSharedPrefsCopy(userDefaults);

    [filesController configureWithTableView:tableView];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(observeNotification:) name:kJobQueueFinished object:filesController];

    NSArray *monospaceFontColumns = @[
        fileColumn,
        sizeColumn,
        originalSizeColumn,
        savingsColumn,
        bestToolColumn,
    ];
    for (NSTableColumn *column in monospaceFontColumns) {
        NSFont *font = [NSFont systemFontOfSize:13];
        if ([NSFont respondsToSelector:@selector(monospacedDigitSystemFontOfSize:weight:)]) {
            if (@available(macOS 10.11, *)) {
                font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightRegular];
            } else {
                // Fallback on earlier versions
            }
        }
        [column.dataCell setFont:font];
    }

    [NSApp setServicesProvider:self];

    if (IOCommandLineFiles.count) {
        if (!IOCommandLineShowWindow) {
            [tableView.window orderOut:nil];
        }
        [filesController setRow:-1];
        BOOL allFound = [filesController addPaths:IOCommandLineFiles];
        if (!allFound) {
            fputs("Optimel: some files couldn't be found\n", stderr);
        }
        // If nothing could be queued, "finished" never fires: exit now.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (!self->filesController.isBusy && !self->filesController.hasFiles) {
                exit(allFound ? 0 : 1);
            }
        });
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self name:kJobQueueFinished object:filesController];
    [credits removeObserver:self forKeyPath:@"effectiveAppearance"];
}

- (void)handleServices:(NSPasteboard *)pboard
              userData:(NSString *)userData
                 error:(NSString **)error {
    NSArray *paths = [pboard propertyListForType:NSFilenamesPboardType];
    if (paths && [paths count] > 0) {
        [filesController performSelectorInBackground:@selector(addPaths:) withObject:paths];
        return;
    }

    NSURL *url = [pboard propertyListForType:NSPasteboardTypeFileURL];
    if (url) {
        NSArray *urls = @[url];
        [filesController performSelectorInBackground:@selector(addURLs:) withObject:urls];
    }
}

static void appendFormatNameIfLossyEnabled(NSUserDefaults *defs, NSString *name, NSString *key, NSMutableArray *arr) {
    NSInteger q = [defs integerForKey:key];
    if (q > 0 && q < 100) {
        [arr addObject:[NSString stringWithFormat:@"%@ %ld%%", name, q]];
    }
}

- (void)initStatusbarWithDefaults:(NSUserDefaults *)defs {
    [[statusBarLabel cell] setBackgroundStyle:NSBackgroundStyleRaised];

    static BOOL overallAvg = NO;
    static NSString *defaultText;
    defaultText = statusBarLabel.stringValue;
    NSByteCountFormatter *sizeFormatter = [[NSByteCountFormatter alloc] init];

    static NSNumberFormatter *percFormatter;
    percFormatter = [NSNumberFormatter new];

    if (quitWhenDone) {
        defaultText = NSLocalizedString(@"ImageOptim will quit when optimizations are complete", @"status bar");
    }

    [percFormatter setMaximumFractionDigits:1];
    [percFormatter setNumberStyle:NSNumberFormatterPercentStyle];

    statusBarUpdateQueue = dispatch_source_create(DISPATCH_SOURCE_TYPE_DATA_OR, 0, 0,
                                                  dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0));
    dispatch_source_set_event_handler(statusBarUpdateQueue, ^{
        NSString *str = quitWhenDone ? defaultText : outputHint(defs);
        BOOL selectable = NO;
        @synchronized(self->filesController) {
            long long bytesTotal = 0, optimizedTotal = 0;
            double optimizedFractionTotal = 0, maxOptimizedFraction = 0;
            NSUInteger optimizedFileCount = 0;
            BOOL anyBusyFiles = false;

            NSArray *content = [self->filesController content];
            for (JobProxy *f in content) {
                assert([f isKindOfClass:[JobProxy class]]);

                if (!anyBusyFiles && [f isBusy]) {
                    anyBusyFiles = YES;
                }

                const NSUInteger bytes = [f.byteSizeOriginal unsignedIntegerValue];
                const NSUInteger optimized = [f.byteSizeOptimized unsignedIntegerValue];
                if (bytes && optimized && (bytes != optimized || [f isDone])) {
                    const double optimizedFraction = 1.0 - (double)optimized / (double)bytes;
                    if (optimizedFraction > maxOptimizedFraction) {
                        maxOptimizedFraction = optimizedFraction;
                    }
                    optimizedFractionTotal += optimizedFraction;
                    bytesTotal += bytes;
                    optimizedTotal += optimized;
                    optimizedFileCount++;
                }
            }

            if (optimizedFileCount > 1 && bytesTotal) {
                const double savedTotal = 1.0 - (double)optimizedTotal / (double)bytesTotal;
                const double savedAvg = optimizedFractionTotal / (double)optimizedFileCount;
                if (savedTotal > 0.001) {
                    if (savedTotal * 0.8 > savedAvg) {
                        overallAvg = YES;
                    } else if (savedAvg * 0.8 > savedTotal) {
                        overallAvg = NO;
                    }

                    NSString *fmtStr;
                    double avgNum;
                    if (overallAvg) {
                        fmtStr = NSLocalizedString(@"Saved %@ out of %@. %@ overall (up to %@ per file)", "total ratio, status bar");
                        avgNum = savedTotal;
                    } else {
                        fmtStr = NSLocalizedString(@"Saved %@ out of %@. %@ per file on average (up to %@)", "per file avg, status bar");
                        avgNum = savedAvg;
                    }

                    const long long bytesSaved = bytesTotal - optimizedTotal;

                    str = [NSString stringWithFormat:fmtStr,
                                                     [sizeFormatter stringFromByteCount:bytesSaved],
                                                     [sizeFormatter stringFromByteCount:bytesTotal],
                                                     [percFormatter stringFromNumber:@(avgNum)],
                                                     [percFormatter stringFromNumber:@(maxOptimizedFraction)]];
                    selectable = YES;
                }
            } else if ([defs boolForKey:@"LossyEnabled"]) {
                NSMutableArray *arr = [NSMutableArray new];
                appendFormatNameIfLossyEnabled(defs, @"JPEG", @"JpegOptimMaxQuality", arr);
                appendFormatNameIfLossyEnabled(defs, @"PNG", @"PngMinQuality", arr);
                appendFormatNameIfLossyEnabled(defs, @"GIF", @"GifQuality", arr);
                appendFormatNameIfLossyEnabled(defs, @"AVIF", @"AvifQuality", arr);
                appendFormatNameIfLossyEnabled(defs, @"JPEG XL", @"JxlQuality", arr);
                if ([arr count]) {
                    str = [NSString stringWithFormat:@"%@ (%@)",
                                                     NSLocalizedString(@"Lossy minification enabled", @"status bar"),
                                                     [arr componentsJoinedByString:@", "]];
                }
            }
            if (anyBusyFiles || self->filesController.paused) {
                // Overall progress while working (the savings summary takes over once done).
                NSUInteger total = content.count, done = 0;
                for (JobProxy *f in content) {
                    if (f.isDone || f.isFailed) done++;
                }
                NSString *progress = self->filesController.paused
                    ? [NSString stringWithFormat:NSLocalizedString(@"Paused — %lu of %lu done", @"status bar"), (unsigned long)done, (unsigned long)total]
                    : [NSString stringWithFormat:NSLocalizedString(@"Optimizing… %lu of %lu done", @"status bar"), (unsigned long)done, (unsigned long)total];
                str = (optimizedFileCount > 1 && selectable) ? [NSString stringWithFormat:@"%@ · %@", progress, str] : progress;
                dispatch_async(dispatch_get_main_queue(), ^{
                    NSUInteger remaining = total - done;
                    NSApp.dockTile.badgeLabel = remaining ? [NSString stringWithFormat:@"%lu", (unsigned long)remaining] : nil;
                });
            } else {
                dispatch_async(dispatch_get_main_queue(), ^{
                    NSApp.dockTile.badgeLabel = nil;
                });
            }

            // that was also in KVO, but caused deadlocks there. Here it's deferred.
            [self->filesController updateStoppableState];
        }

        dispatch_async(dispatch_get_main_queue(), ^() {
            [self->statusBarLabel setStringValue:str];
            [self->statusBarLabel setSelectable:selectable];
        });
        usleep(100000); // 1/10th of a sec to avoid updating statusbar as fast as possible (100% cpu on the statusbar alone is ridiculous)
    });
    dispatch_resume(statusBarUpdateQueue);

    [filesController addObserver:self forKeyPath:@"isBusy" options:0 context:nil];
    [filesController addObserver:self forKeyPath:@"arrangedObjects.@count" options:0 context:nil];
    [filesController addObserver:self forKeyPath:@"arrangedObjects.@sum.byteSizeOptimized" options:0 context:nil];
    [filesController addObserver:self forKeyPath:@"selectionIndexes" options:0 context:(void *)kIMPreviewPanelContext];

    [self updateStatusBar]; // Initial display

    [[NSNotificationCenter defaultCenter] addObserverForName:NSUserDefaultsDidChangeNotification
                                                      object:defs
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
                                                      [self updateStatusBar];
                                                  }];
}

- (void)updateStatusBar {
    dispatch_source_merge_data(statusBarUpdateQueue, 1);
}

- (void)awakeFromNib {
    if (quitWhenDone) {
        [NSApp hide:self];
    }

    RevealButtonCell *cell = [[tableView tableColumnWithIdentifier:@"filename"] dataCell];
    [cell setInfoButtonAction:@selector(openInFinder:)];
    [cell setTarget:tableView];

    [credits setString:@""];

    [self installInspector];

    // this creates and sets the text for textview
    [self performSelectorInBackground:@selector(loadCreditsHTML:) withObject:nil];
    [credits addObserver:self forKeyPath:@"effectiveAppearance" options:0 context:nil];
}

#pragma mark - Settings sidebar

/// Puts the window's content in a split view with the settings sidebar
/// (quality, effort, output) on the right, plus a toolbar button and
/// View menu item to show and hide it.
- (void)installInspector {
    NSWindow *window = tableView.window;
    if (!window || splitController) return;
    if (quitWhenDone && !IOCommandLineShowWindow) return; // background command-line run

    NSRect frame = window.frame;
    NSView *content = window.contentView;
    window.contentView = [[NSView alloc] initWithFrame:content.frame];

    NSViewController *mainController = [NSViewController new];
    mainController.view = content;

    __weak ImageOptimController *weakSelf = self;
    inspectorActions = [InspectorActions new];
    inspectorActions.reoptimizeAll = ^{
        [weakSelf.filesController startAgainOptimized:NO];
    };
    inspectorActions.hasFinishedFiles = ^BOOL {
        return weakSelf.filesController.canClearComplete;
    };

    splitController = [NSSplitViewController new];
    NSSplitViewItem *mainItem = [NSSplitViewItem splitViewItemWithViewController:mainController];
    mainItem.minimumThickness = 360;
    inspectorItem = [NSSplitViewItem inspectorWithViewController:[InspectorFactory makeInspectorWithActions:inspectorActions]];
    inspectorItem.minimumThickness = 260;
    inspectorItem.maximumThickness = 420;
    inspectorItem.canCollapse = YES;
    // Start below the toolbar rather than underneath it, like the file list.
    inspectorItem.allowsFullHeightLayout = NO;
    mainItem.allowsFullHeightLayout = NO;
    [splitController addSplitViewItem:mainItem];
    [splitController addSplitViewItem:inspectorItem];
    splitController.splitView.autosaveName = @"OptimelMainSplit";

    window.contentViewController = splitController;
    [window setFrame:frame display:NO];
    window.contentMinSize = NSMakeSize(620, 300);

    NSToolbar *toolbar = [[NSToolbar alloc] initWithIdentifier:kMainToolbarIdentifier];
    toolbar.delegate = self;
    toolbar.displayMode = NSToolbarDisplayModeIconOnly;
    toolbar.allowsUserCustomization = NO;
    window.toolbar = toolbar;
    window.toolbarStyle = NSWindowToolbarStyleUnified;

    [self installViewMenu];
    [self installQueueMenuItems];
}

- (void)installViewMenu {
    NSMenu *mainMenu = [NSApp mainMenu];
    if ([mainMenu indexOfItemWithTitle:NSLocalizedString(@"View", @"menu")] >= 0) return;
    NSMenuItem *viewItem = [[NSMenuItem alloc] initWithTitle:NSLocalizedString(@"View", @"menu") action:nil keyEquivalent:@""];
    NSMenu *viewMenu = [[NSMenu alloc] initWithTitle:NSLocalizedString(@"View", @"menu")];
    NSMenuItem *toggle = [[NSMenuItem alloc] initWithTitle:NSLocalizedString(@"Show Settings Sidebar", @"menu")
                                                    action:@selector(toggleInspector:)
                                             keyEquivalent:@"i"];
    toggle.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
    [viewMenu addItem:toggle];
    viewItem.submenu = viewMenu;
    NSInteger windowIndex = [mainMenu indexOfItemWithSubmenu:[NSApp windowsMenu]];
    [mainMenu insertItem:viewItem atIndex:windowIndex >= 0 ? windowIndex : (NSInteger)mainMenu.numberOfItems];
}

- (NSArray<NSToolbarItemIdentifier> *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar {
    return @[ NSToolbarFlexibleSpaceItemIdentifier, kPauseItem, kClearItem, NSToolbarInspectorTrackingSeparatorItemIdentifier, NSToolbarFlexibleSpaceItemIdentifier, NSToolbarToggleInspectorItemIdentifier ];
}

- (NSArray<NSToolbarItemIdentifier> *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar {
    return [self toolbarDefaultItemIdentifiers:toolbar];
}

- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar itemForItemIdentifier:(NSToolbarItemIdentifier)itemIdentifier willBeInsertedIntoToolbar:(BOOL)flag {
    NSToolbarItem *item = [[NSToolbarItem alloc] initWithItemIdentifier:itemIdentifier];
    item.target = self;
    item.bordered = YES;
    if ([itemIdentifier isEqualToString:kPauseItem]) {
        item.label = NSLocalizedString(@"Pause", @"toolbar");
        item.toolTip = NSLocalizedString(@"Pause or resume optimizing", @"toolbar");
        item.image = [NSImage imageWithSystemSymbolName:@"pause.fill" accessibilityDescription:item.label];
        item.action = @selector(togglePause:);
    } else if ([itemIdentifier isEqualToString:kClearItem]) {
        item.label = NSLocalizedString(@"Clear List", @"toolbar");
        item.toolTip = NSLocalizedString(@"Stop and remove all files from the list. Files on disk aren't touched.", @"toolbar");
        item.image = [NSImage imageWithSystemSymbolName:@"xmark.bin" accessibilityDescription:item.label];
        item.action = @selector(clearList:);
    } else {
        return nil;
    }
    return item;
}

- (BOOL)validateToolbarItem:(NSToolbarItem *)item {
    if (item.action == @selector(togglePause:)) {
        BOOL paused = filesController.paused;
        item.image = [NSImage imageWithSystemSymbolName:paused ? @"play.fill" : @"pause.fill" accessibilityDescription:nil];
        item.label = paused ? NSLocalizedString(@"Resume", @"toolbar") : NSLocalizedString(@"Pause", @"toolbar");
        return filesController.isBusy || paused;
    }
    if (item.action == @selector(clearList:)) {
        return filesController.hasFiles;
    }
    return YES;
}

- (IBAction)togglePause:(id)sender {
    filesController.paused = !filesController.paused;
    [self updateStatusBar];
}

- (IBAction)stopAll:(id)sender {
    [filesController stopAll];
}

- (IBAction)clearList:(id)sender {
    [filesController clearAll];
    [self updateStatusBar];
}

/// Adds Pause, Stop All and Clear List to the File menu.
- (void)installQueueMenuItems {
    NSMenu *mainMenu = [NSApp mainMenu];
    if (mainMenu.numberOfItems < 2) return;
    NSMenu *fileMenu = [mainMenu itemAtIndex:1].submenu;
    if (!fileMenu || [fileMenu indexOfItemWithTarget:self andAction:@selector(clearList:)] >= 0) return;
    [fileMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *pause = [fileMenu addItemWithTitle:NSLocalizedString(@"Pause", @"menu") action:@selector(togglePause:) keyEquivalent:@"p"];
    pause.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
    pause.target = self;
    NSMenuItem *stopAll = [fileMenu addItemWithTitle:NSLocalizedString(@"Stop All", @"menu") action:@selector(stopAll:) keyEquivalent:@"."];
    stopAll.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
    stopAll.target = self;
    NSMenuItem *clear = [fileMenu addItemWithTitle:NSLocalizedString(@"Clear List", @"menu") action:@selector(clearList:) keyEquivalent:@"\b"];
    clear.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    clear.target = self;
}

/// Developer aid: `Optimel.app/Contents/MacOS/Optimel -OptimelSnapshotPath /tmp/x.png`
/// renders the main window (and any open sheet/panel named by
/// -OptimelSnapshotWindow) to a PNG and quits. Used to check UI changes
/// without screen-recording permission.
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    NSString *snapshotPath = [[NSUserDefaults standardUserDefaults] stringForKey:@"OptimelSnapshotPath"];
    if (!snapshotPath.length) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        NSString *which = [[NSUserDefaults standardUserDefaults] stringForKey:@"OptimelSnapshotWindow"];
        NSWindow *window = self->tableView.window;
        if ([which isEqualToString:@"prefs"]) {
            [self showPrefs:nil];
            window = self->prefsController.window;
        }
        NSView *frameView = window.contentView.superview ?: window.contentView;
        NSBitmapImageRep *rep = [frameView bitmapImageRepForCachingDisplayInRect:frameView.bounds];
        [frameView cacheDisplayInRect:frameView.bounds toBitmapImageRep:rep];
        [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:snapshotPath atomically:YES];
        [NSApp terminate:nil];
    });
}

- (void)showInspector {
    if (inspectorItem.isCollapsed) {
        inspectorItem.animator.collapsed = NO;
    }
}

- (void)loadCreditsHTML:(id)_unused {
    static const char header[] = "<!DOCTYPE html>\
    <meta charset=utf-8>\
    <style>\
    html,body {font:11px/1.5 'Lucida Grande', sans-serif; color: #000; background: transparent; margin:0;}\
    </style>\
    <title>Credits</title>";

    NSMutableData *html = [NSMutableData dataWithBytesNoCopy:(void *)header length:sizeof(header) freeWhenDone:NO];
    NSString*creditsPath = [[NSBundle mainBundle] pathForResource:@"Credits" ofType:@"html"];
    NSData *credits = [NSData dataWithContentsOfFile:creditsPath];
    if (!credits) {
        return;
    }
    [html appendData:credits];
    NSAttributedString *tmpStr = [[NSAttributedString alloc]
              initWithHTML:html
        documentAttributes:nil];

    if (!tmpStr) return;
    dispatch_async(dispatch_get_main_queue(), ^() {
        @try {
            [self->credits setEditable:YES];
            [self->credits insertText:tmpStr replacementRange:NSMakeRange(0, 0)];
            [self->credits setEditable:NO];
            [self adaptCreditsAppearance];
        } @catch (id) { /*nothing*/
        }
    });
}

- (BOOL)isDarkMode {
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 101400
    if (@available(macOS 10.14, *)) {
        NSAppearanceName bestAppearance = [credits.effectiveAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]];
        return [bestAppearance isEqualToString:NSAppearanceNameDarkAqua];
    }
#endif
    return false;
}

- (void)adaptCreditsAppearance {
    credits.textColor = [self isDarkMode] ? [NSColor whiteColor] : [NSColor blackColor];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    // Defer and coalesce statusbar updates
    dispatch_source_merge_data(statusBarUpdateQueue, 1);

    if (object == credits && [keyPath isEqualToString:@"effectiveAppearance"]) {
        [self adaptCreditsAppearance];
    }

    if (context == kIMPreviewPanelContext) {
        [previewPanel reloadData];
    }
}

/// After a command-line run: one line per file on stdout, and exit status 1
/// if anything failed.
- (int)printCommandLineSummary {
    static BOOL printed = NO;
    if (printed) return 0;
    printed = YES;
    int failures = 0;
    NSByteCountFormatter *fmt = [NSByteCountFormatter new];
    for (JobProxy *f in [filesController content]) {
        Job *job = f.job;
        NSString *name = job.filePath.path;
        if (job.isFailed) {
            failures++;
            fprintf(stderr, "%s: error: %s\n", name.fileSystemRepresentation, (job.statusText ?: @"failed").UTF8String);
            continue;
        }
        long long before = job.byteSizeOriginal.longLongValue, after = job.byteSizeOptimized.longLongValue;
        NSString *dest = job.outputPath && ![job.outputPath isEqual:job.filePath] ? [@" -> " stringByAppendingString:job.outputPath.path] : @"";
        double saved = before > 0 ? 100.0 * (double)(before - after) / (double)before : 0;
        printf("%s: %s -> %s (%.1f%% smaller)%s\n", name.fileSystemRepresentation,
               [fmt stringFromByteCount:before].UTF8String, [fmt stringFromByteCount:after].UTF8String,
               saved > 0 ? saved : 0, dest.UTF8String);
        // Extra lines in the status are notes (CMYK, kept gain map, ...).
        NSArray<NSString *> *lines = [job.statusText componentsSeparatedByString:@"\n"];
        for (NSUInteger i = 1; i < lines.count; i++) {
            printf("  note: %s\n", lines[i].UTF8String);
        }
    }
    fflush(stdout);
    return failures ? 1 : 0;
}

- (void)observeNotification:(NSNotification *)notif {
    if (!filesController.isBusy) {
        if (quitWhenDone) {
            if (IOCommandLineFiles) {
                // Let rows queued from background folder scans land first,
                // then make sure nothing restarted in the meantime.
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    if (!self->filesController.isBusy) {
                        exit([self printCommandLineSummary]);
                    }
                });
                return;
            }
            [NSApp terminate:self];
        } else if ([[NSUserDefaults standardUserDefaults] boolForKey:@"BounceDock"]) {
            [NSApp requestUserAttention:NSInformationalRequest];
        }
    }
}

// invoked by Dock
- (void)application:(NSApplication *)sender openFiles:(NSArray *)paths {
    if (IOCommandLineFiles) {
        // Command-line files are added in applicationWillFinishLaunching.
        // AppKit also reads the process arguments (including --flags and
        // relative paths) as files to open; ignore those.
        [sender replyToOpenOrPrint:NSApplicationDelegateReplySuccess];
        return;
    }
    [filesController setRow:-1];
    [sender replyToOpenOrPrint:[filesController addPaths:paths] ? NSApplicationDelegateReplySuccess : NSApplicationDelegateReplyFailure];
}

- (IBAction)quickLookAction:(id)sender {
    [tableView performSelector:@selector(quickLook)];
}

- (IBAction)revert:(id)sender {
    [filesController revert];
}

- (IBAction)stop:(id)sender {
    [filesController stopSelected];
}

- (IBAction)startAgain:(id)sender {
    // alt-click on a button (this is used from menu too, but alternative menu item covers that anyway
    BOOL onlyOptimized = !!([[NSApp currentEvent] modifierFlags] & NSEventModifierFlagOption);
    [filesController startAgainOptimized:onlyOptimized];
}

- (IBAction)startAgainOptimized:(id)sender {
    [filesController startAgainOptimized:YES];
}

- (IBAction)clearComplete:(id)sender {
    [filesController clearComplete];
}

- (IBAction)showPrefs:(id)sender {
    if (!prefsController) {
        prefsController = [PrefsController new];
    }
    [prefsController showWindow:self];
}

- (IBAction)showLossyPrefs:(id)sender {
    // Quality settings live in the sidebar now.
    if (inspectorItem) {
        [self showInspector];
        return;
    }
    if (!prefsController) {
        prefsController = [PrefsController new];
    }
    [prefsController showLossySettings:sender];
}

- (IBAction)openApiHomepage:(id)sender {
    [self openURL:@"https://imageoptim.com/app-api"];
}

- (IBAction)openHomepage:(id)sender {
    [self openURL:@"https://optimel.netlify.app"];
}

- (IBAction)viewSource:(id)sender {
    [self openURL:@"https://github.com/samuelaweeks/optimel"];
}

- (IBAction)openDonationPage:(id)sender {
    [self openURL:@"https://imageoptim.com/donate.html"];
}

- (void)openURL:(NSString *)stringURL {
    [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:stringURL]];
}

- (IBAction)browseForFiles:(id)sender {
    NSOpenPanel *oPanel = [NSOpenPanel openPanel];

    [oPanel setAllowsMultipleSelection:YES];
    [oPanel setCanChooseDirectories:YES];
    [oPanel setResolvesAliases:YES];
    [oPanel setAllowedFileTypes:[filesController fileTypes]];

    [oPanel beginSheetModalForWindow:[tableView window]
                   completionHandler:^(NSInteger returnCode) {
                       if (returnCode == NSModalResponseOK) {
                           NSWindow *myWindow = [self->tableView window];
                           [myWindow setStyleMask:[myWindow styleMask] | NSWindowStyleMaskResizable];
                           [self->filesController setRow:-1];
                           [self->filesController addURLs:oPanel.URLs];
                       }
                   }];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)theApplication {
    return YES;
}

- (void)applicationWillTerminate:(NSNotification *)n {
    [filesController cleanup];
}

- (NSString *)version {
    return [[NSBundle mainBundle] infoDictionary][@"CFBundleShortVersionString"];
}

// Quick Look panel support
- (BOOL)acceptsPreviewPanelControl:(QLPreviewPanel *)panel;
{
    return YES;
}

- (void)beginPreviewPanelControl:(QLPreviewPanel *)panel {
    // This document is now responsible of the preview panel
    // It is allowed to set the delegate, data source and refresh panel.
    previewPanel = panel;
    panel.delegate = self;
    panel.dataSource = self;
}

- (void)endPreviewPanelControl:(QLPreviewPanel *)panel {
    // This document loses its responsisibility on the preview panel
    // Until the next call to -beginPreviewPanelControl: it must not
    // change the panel's delegate, data source or refresh it.
    previewPanel = nil;
}

// Quick Look panel data source
- (NSInteger)numberOfPreviewItemsInPreviewPanel:(QLPreviewPanel *)panel {
    return [[filesController selectedObjects] count];
}

- (id<QLPreviewItem>)previewPanel:(QLPreviewPanel *)panel previewItemAtIndex:(NSInteger)index {
    return [filesController selectedObjects][index];
}

// Quick Look panel delegate
- (BOOL)previewPanel:(QLPreviewPanel *)panel handleEvent:(NSEvent *)event {
    // redirect all key down events to the table view
    if ([event type] == NSEventTypeKeyDown) {
        [tableView keyDown:event];
        return YES;
    }
    return NO;
}

- (BOOL)validateMenuItem:(NSMenuItem *)menuItem {
    SEL action = [menuItem action];
    if (action == @selector(startAgain:)) {
        return [filesController canStartAgainOptimized:NO];
    } else if (action == @selector(startAgainOptimized:)) {
        return [filesController canStartAgainOptimized:YES];
    } else if (action == @selector(clearComplete:)) {
        return [filesController canClearComplete];
    } else if (action == @selector(revert:)) {
        return [filesController canRevert];
    } else if (action == @selector(stop:)) {
        return [filesController isStoppable];
    } else if (action == @selector(togglePause:)) {
        menuItem.title = filesController.paused ? NSLocalizedString(@"Resume", @"menu") : NSLocalizedString(@"Pause", @"menu");
        return filesController.isBusy || filesController.paused;
    } else if (action == @selector(stopAll:)) {
        return filesController.isBusy;
    } else if (action == @selector(clearList:)) {
        return filesController.hasFiles;
    } else if (action == @selector(toggleInspector:)) {
        menuItem.title = inspectorItem.isCollapsed ? NSLocalizedString(@"Show Settings Sidebar", @"menu") : NSLocalizedString(@"Hide Settings Sidebar", @"menu");
        return YES;
    }

    return [menuItem isEnabled];
}

// This delegate method provides the rect on screen from which the panel will zoom.
- (NSRect)previewPanel:(QLPreviewPanel *)panel sourceFrameOnScreenForPreviewItem:(id<QLPreviewItem>)item {
    NSInteger index = [[filesController arrangedObjects] indexOfObject:item];
    if (index == NSNotFound) {
        return NSZeroRect;
    }

    NSRect iconRect = [tableView frameOfCellAtColumn:0 row:index];

    // check that the icon rect is visible on screen
    NSRect visibleRect = [tableView visibleRect];

    if (!NSIntersectsRect(visibleRect, iconRect)) {
        return NSZeroRect;
    }

    // convert icon rect to screen coordinates
    iconRect.origin = [tableView convertPoint:iconRect.origin toView:nil];
    iconRect = [tableView.window convertRectToScreen:iconRect];

    return iconRect;
}

@end
