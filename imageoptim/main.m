//
//  Created by porneL on 7.wrz.07.
//

int quitWhenDone = 0;

#import "log.h"
#import <Foundation/Foundation.h>
@import Cocoa;
#import <objc/runtime.h>
#import "CommandLine.h"

NSArray<NSString *> *IOCommandLineFiles = nil;
BOOL IOCommandLineShowWindow = NO;

static void printUsage(void) {
    fputs("Usage: Optimel [options] <file or folder>...\n"
          "\n"
          "Optimizes images. By default copies are saved in an \"Optimized\" folder\n"
          "inside each image's folder and the originals are left untouched.\n"
          "Options apply to this run only; they don't change the app's settings.\n"
          "\n"
          "Where to save:\n"
          "  --output DIR         save copies in DIR (subfolders of dropped folders are mirrored)\n"
          "  --subfolder NAME     name of the folder created next to the images (default \"Optimized\")\n"
          "  --suffix TEXT        add TEXT to file names, e.g. --suffix -web\n"
          "  --alongside          save next to the originals (with a suffix, default \"-min\")\n"
          "  --replace            replace the originals (they're moved to the Trash)\n"
          "\n"
          "Quality:\n"
          "  --lossy              enable lossy compression\n"
          "  --lossless           disable lossy compression\n"
          "  --quality N          lossy quality for every format (40-100)\n"
          "  --jpeg-quality N, --png-quality N, --gif-quality N, --avif-quality N, --jxl-quality N\n"
          "\n"
          "Speed:\n"
          "  --effort LEVEL       fast, normal, extra (default) or insane\n"
          "\n"
          "Metadata (JPEG and PNG):\n"
          "  --metadata LIST      what to keep: any of profile, copyright, camera, location,\n"
          "                       or all / none. Default: profile,copyright\n"
          "                       Orientation, resolution and HDR gain maps are always kept.\n"
          "\n"
          "Other:\n"
          "  --show-window        show the app window while working\n"
          "  --help               show this help\n"
          "\n"
          "Prints one line per file and exits with status 1 if any file failed.\n",
          stdout);
}

static int parseQuality(const char *s, const char *flag) {
    int q = atoi(s ?: "");
    if (q < 1 || q > 100) {
        fprintf(stderr, "Optimel: %s needs a number from 1 to 100\n", flag);
        exit(2);
    }
    return q;
}

/// Parses Optimel's own --flags. Returns NO when the arguments aren't a
/// command-line run (e.g. a normal launch, which may carry -Key value pairs).
static BOOL parseCommandLine(int argc, char *argv[]) {
    if (argc < 2) return NO;

    NSMutableDictionary *overrides = [NSMutableDictionary new];
    NSMutableArray<NSString *> *files = [NSMutableArray new];
    BOOL sawLongFlag = NO;

    for (int i = 1; i < argc; i++) {
        const char *a = argv[i];
        #define NEXT() ((i + 1 < argc) ? argv[++i] : (fprintf(stderr, "Optimel: %s needs a value\n", a), exit(2), (char *)NULL))
        if (0 == strncmp(a, "--", 2)) {
            sawLongFlag = YES;
            if (!strcmp(a, "--help") || !strcmp(a, "-h")) { printUsage(); exit(0); }
            else if (!strcmp(a, "--lossy")) overrides[@"LossyEnabled"] = @YES;
            else if (!strcmp(a, "--lossless")) overrides[@"LossyEnabled"] = @NO;
            else if (!strcmp(a, "--quality")) {
                int q = parseQuality(NEXT(), a);
                for (NSString *k in @[@"JpegOptimMaxQuality", @"PngMinQuality", @"GifQuality", @"AvifQuality", @"JxlQuality"]) overrides[k] = @(q);
                overrides[@"LossyEnabled"] = @(q < 100);
            }
            else if (!strcmp(a, "--jpeg-quality")) overrides[@"JpegOptimMaxQuality"] = @(parseQuality(NEXT(), a));
            else if (!strcmp(a, "--png-quality")) overrides[@"PngMinQuality"] = @(parseQuality(NEXT(), a));
            else if (!strcmp(a, "--gif-quality")) overrides[@"GifQuality"] = @(parseQuality(NEXT(), a));
            else if (!strcmp(a, "--avif-quality")) overrides[@"AvifQuality"] = @(parseQuality(NEXT(), a));
            else if (!strcmp(a, "--jxl-quality")) overrides[@"JxlQuality"] = @(parseQuality(NEXT(), a));
            else if (!strcmp(a, "--effort")) {
                NSDictionary *levels = @{@"fast": @0, @"normal": @2, @"extra": @4, @"insane": @6};
                NSNumber *level = levels[[@(NEXT()) lowercaseString]];
                if (!level) { fputs("Optimel: --effort is fast, normal, extra or insane\n", stderr); exit(2); }
                overrides[@"AdvPngLevel"] = level;
            }
            else if (!strcmp(a, "--metadata")) {
                NSString *list = [@(NEXT()) lowercaseString];
                NSDictionary<NSString *, NSString *> *keys = @{@"profile": @"MetadataKeepColorProfile", @"copyright": @"MetadataKeepCopyright",
                                                               @"camera": @"MetadataKeepCamera", @"location": @"MetadataKeepLocation"};
                for (NSString *key in keys.allValues) overrides[key] = @NO;
                for (NSString *raw in [list componentsSeparatedByString:@","]) {
                    NSString *item = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                    if ([item isEqualToString:@"all"]) {
                        for (NSString *key in keys.allValues) overrides[key] = @YES;
                    } else if ([item isEqualToString:@"none"] || !item.length) {
                        continue;
                    } else if (keys[item]) {
                        overrides[keys[item]] = @YES;
                    } else {
                        fprintf(stderr, "Optimel: --metadata takes profile, copyright, camera, location, all or none (not \"%s\")\n", item.UTF8String);
                        exit(2);
                    }
                }
            }
            else if (!strcmp(a, "--output")) {
                NSString *dir = [@(NEXT()) stringByExpandingTildeInPath];
                if (![dir isAbsolutePath]) dir = [[[NSFileManager defaultManager] currentDirectoryPath] stringByAppendingPathComponent:dir];
                overrides[@"OutputMode"] = @"folder";
                overrides[@"OutputFolderLocation"] = @"custom";
                overrides[@"OutputCustomFolder"] = dir.stringByStandardizingPath;
            }
            else if (!strcmp(a, "--subfolder")) {
                overrides[@"OutputMode"] = @"folder";
                overrides[@"OutputFolderLocation"] = @"subfolder";
                overrides[@"OutputSubfolderName"] = @(NEXT());
            }
            else if (!strcmp(a, "--suffix")) overrides[@"OutputSuffix"] = @(NEXT());
            else if (!strcmp(a, "--alongside")) overrides[@"OutputMode"] = @"alongside";
            else if (!strcmp(a, "--replace")) overrides[@"OutputMode"] = @"replace";
            else if (!strcmp(a, "--show-window")) IOCommandLineShowWindow = YES;
            else { fprintf(stderr, "Optimel: unknown option %s (see --help)\n", a); exit(2); }
        } else if (a[0] == '-') {
            // Cocoa's own -Key value arguments: not a command-line run.
            if (!sawLongFlag && files.count == 0) return NO;
            i++; // skip its value
        } else {
            NSString *path = @(a);
            if (![path isAbsolutePath]) path = [[[NSFileManager defaultManager] currentDirectoryPath] stringByAppendingPathComponent:path];
            [files addObject:path.stringByStandardizingPath];
        }
        #undef NEXT
    }

    if (!files.count) {
        if (sawLongFlag) { fputs("Optimel: no files given (see --help)\n", stderr); exit(2); }
        return NO;
    }

    // NSArgumentDomain is searched first and never saved, so these settings
    // apply to this run only.
    NSUserDefaults *defs = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *argDomain = [[defs volatileDomainForName:NSArgumentDomain] mutableCopy] ?: [NSMutableDictionary new];
    [argDomain addEntriesFromDictionary:overrides];
    [defs setVolatileDomain:argDomain forName:NSArgumentDomain];

    IOCommandLineFiles = files;
    return YES;
}

int main(int argc, char *argv[]) {
    if (parseCommandLine(argc, argv)) {
        quitWhenDone = hideLogs = 1;
        // AppKit would also try to open the arguments itself (and read the
        // --flags as files), so hand it only the program name; the files are
        // added by ImageOptimController from IOCommandLineFiles.
        char *bare[] = { argv[0], NULL };
        return NSApplicationMain(1, (const char **)bare);
    }
    return NSApplicationMain(argc, (const char **)argv);
}
