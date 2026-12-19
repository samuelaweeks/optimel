//
//  OutputLocation.m
//  Optimel
//

#import "OutputLocation.h"
#import <sys/xattr.h>

NSString *const IOOutputModeKey = @"OutputMode";
NSString *const IOOutputFolderLocationKey = @"OutputFolderLocation";
NSString *const IOOutputSubfolderNameKey = @"OutputSubfolderName";
NSString *const IOOutputCustomFolderKey = @"OutputCustomFolder";
NSString *const IOOutputRecentFoldersKey = @"OutputRecentFolders";
NSString *const IOOutputSuffixKey = @"OutputSuffix";
NSString *const IOOutputSuffixHistoryKey = @"OutputSuffixHistory";
NSString *const IOOutputCopyUnoptimizedKey = @"CopyUnoptimizedToOutput";
NSString *const IOOutputDefaultAlongsideSuffix = @"-min";
const char *const IOOutputXattrName = "com.optimel.output";

static const NSUInteger kRecentLimit = 5;

@implementation OutputBatch
+ (instancetype)batchWithRoot:(NSURL *)root folder:(NSURL *)folder {
    OutputBatch *b = [self new];
    b.sourceRoot = root;
    b.folderOverride = folder;
    return b;
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<OutputBatch root=%@ folder=%@>", self.sourceRoot.path, self.folderOverride.path];
}
@end

@implementation OutputSettings

+ (instancetype)settingsFromDefaults:(NSUserDefaults *)defaults {
    return [[self alloc] initWithDefaults:defaults];
}

- (instancetype)initWithDefaults:(NSUserDefaults *)defaults {
    if ((self = [super init])) {
        NSString *mode = [defaults stringForKey:IOOutputModeKey];
        if ([mode isEqualToString:@"replace"]) {
            _mode = IOOutputModeReplace;
        } else if ([mode isEqualToString:@"alongside"]) {
            _mode = IOOutputModeAlongside;
        } else {
            _mode = IOOutputModeFolder;
        }

        NSString *location = [defaults stringForKey:IOOutputFolderLocationKey];
        if ([location isEqualToString:@"custom"]) {
            _folderLocation = IOOutputFolderLocationCustom;
        } else if ([location isEqualToString:@"ask"]) {
            _folderLocation = IOOutputFolderLocationAsk;
        } else {
            _folderLocation = IOOutputFolderLocationSubfolder;
        }

        NSString *subfolder = [[defaults stringForKey:IOOutputSubfolderNameKey] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        subfolder = [subfolder stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
        _subfolderName = subfolder.length && ![subfolder hasPrefix:@"."] ? subfolder : @"Optimized";

        NSString *custom = [defaults stringForKey:IOOutputCustomFolderKey];
        _customFolder = custom.length ? [NSURL fileURLWithPath:custom.stringByExpandingTildeInPath isDirectory:YES] : nil;

        _suffix = [OutputSettings sanitizedSuffix:[defaults stringForKey:IOOutputSuffixKey] ?: @""];
        _copyUnoptimized = [defaults objectForKey:IOOutputCopyUnoptimizedKey] ? [defaults boolForKey:IOOutputCopyUnoptimizedKey] : YES;
    }
    return self;
}

- (BOOL)replacesOriginals {
    return self.mode == IOOutputModeReplace;
}

- (NSString *)effectiveSuffix {
    if (self.mode == IOOutputModeAlongside && !self.suffix.length) {
        return IOOutputDefaultAlongsideSuffix;
    }
    return self.mode == IOOutputModeReplace ? @"" : self.suffix;
}

/// Path components of `dir` below `root`, or nil if `dir` isn't inside `root`.
static NSArray<NSString *> *relativeComponents(NSURL *dir, NSURL *root) {
    NSArray<NSString *> *d = dir.URLByStandardizingPath.pathComponents;
    NSArray<NSString *> *r = root.URLByStandardizingPath.pathComponents;
    if (d.count < r.count) return nil;
    for (NSUInteger i = 0; i < r.count; i++) {
        if (![d[i] isEqualToString:r[i]]) return nil;
    }
    return [d subarrayWithRange:NSMakeRange(r.count, d.count - r.count)];
}

static NSURL *appendComponents(NSURL *base, NSArray<NSString *> *components) {
    NSURL *url = base;
    for (NSString *c in components) {
        url = [url URLByAppendingPathComponent:c isDirectory:YES];
    }
    return url;
}

- (NSURL *)outputURLForSource:(NSURL *)source batch:(OutputBatch *)batch {
    if (self.mode == IOOutputModeReplace) {
        return source;
    }

    NSURL *sourceDir = [source URLByDeletingLastPathComponent];
    NSString *name = [OutputSettings fileName:source.lastPathComponent withSuffix:self.effectiveSuffix];

    if (self.mode == IOOutputModeAlongside) {
        return [sourceDir URLByAppendingPathComponent:name isDirectory:NO];
    }

    // Subfolders of a dropped folder are mirrored inside the output folder.
    NSURL *root = batch.sourceRoot;
    NSArray<NSString *> *relative = root ? relativeComponents(sourceDir, root) : nil;
    if (!relative) {
        root = nil;
        relative = @[];
    }

    NSURL *base = batch.folderOverride;
    if (!base && self.folderLocation == IOOutputFolderLocationCustom) {
        base = self.customFolder;
    }

    if (!base) {
        // The default: an "Optimized" folder inside the images' own folder.
        NSURL *parent = root ?: sourceDir;
        if ([parent.lastPathComponent isEqualToString:self.subfolderName]) {
            // Re-optimizing files that are already in an output folder: write
            // back into the same folder rather than nesting Optimized/Optimized.
            base = parent;
        } else {
            base = [parent URLByAppendingPathComponent:self.subfolderName isDirectory:YES];
        }
    }

    return [appendComponents(base, relative) URLByAppendingPathComponent:name isDirectory:NO];
}

- (BOOL)isOutputDirectory:(NSURL *)dir batch:(OutputBatch *)batch {
    if (self.mode != IOOutputModeFolder) {
        return NO;
    }
    NSString *path = dir.URLByStandardizingPath.path;
    if (batch.folderOverride && [path isEqualToString:batch.folderOverride.URLByStandardizingPath.path]) {
        return YES;
    }
    if (self.folderLocation == IOOutputFolderLocationCustom && self.customFolder &&
        [path isEqualToString:self.customFolder.URLByStandardizingPath.path]) {
        return YES;
    }
    // Optimized folders are skipped whichever location is selected, so
    // switching settings never makes earlier outputs get optimized again.
    return [dir.lastPathComponent isEqualToString:self.subfolderName];
}

+ (NSString *)sanitizedSuffix:(NSString *)suffix {
    NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:@"/:\\\0"];
    NSString *clean = [[suffix componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:@""];
    clean = [clean stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    // A leading dot would hide the file; a trailing one would double up with the extension.
    while ([clean hasSuffix:@"."]) clean = [clean substringToIndex:clean.length - 1];
    return clean;
}

+ (NSString *)fileName:(NSString *)name withSuffix:(NSString *)suffix {
    suffix = [self sanitizedSuffix:suffix ?: @""];
    if (!suffix.length) {
        return name;
    }

    NSString *ext = name.pathExtension;
    NSString *base = name.stringByDeletingPathExtension;
    NSString *tail = @"";

    // Android 9-patch images: "button.9.png"
    if ([[base pathExtension] isEqualToString:@"9"]) {
        tail = @".9";
        base = base.stringByDeletingPathExtension;
    }

    // Retina and density markers: "icon@2x", "icon@1.5x"
    NSRegularExpression *retina = [NSRegularExpression regularExpressionWithPattern:@"@[0-9]+(\\.[0-9]+)?x$" options:NSRegularExpressionCaseInsensitive error:nil];
    NSTextCheckingResult *m = [retina firstMatchInString:base options:0 range:NSMakeRange(0, base.length)];
    if (m) {
        tail = [[base substringFromIndex:m.range.location] stringByAppendingString:tail];
        base = [base substringToIndex:m.range.location];
    }

    if (!base.length) {
        // Names like ".png" or "@2x.png" have nothing to put the suffix after.
        base = @"";
    }

    NSString *result = [NSString stringWithFormat:@"%@%@%@", base, suffix, tail];
    return ext.length ? [result stringByAppendingPathExtension:ext] : result;
}

static void pushRecent(NSUserDefaults *defaults, NSString *key, NSString *value) {
    NSMutableArray *list = [[defaults arrayForKey:key] mutableCopy] ?: [NSMutableArray new];
    [list removeObject:value];
    [list insertObject:value atIndex:0];
    while (list.count > kRecentLimit) [list removeLastObject];
    [defaults setObject:list forKey:key];
}

+ (void)rememberSuffix:(NSString *)suffix inDefaults:(NSUserDefaults *)defaults {
    suffix = [self sanitizedSuffix:suffix ?: @""];
    [defaults setObject:suffix forKey:IOOutputSuffixKey];
    if (suffix.length) {
        pushRecent(defaults, IOOutputSuffixHistoryKey, suffix);
    }
}

+ (void)rememberFolder:(NSURL *)folder inDefaults:(NSUserDefaults *)defaults {
    if (folder.path.length) {
        pushRecent(defaults, IOOutputRecentFoldersKey, folder.path);
    }
}

@end

#pragma mark - Output tagging

static NSString *outputTag(NSURL *file) {
    const char *path = file.fileSystemRepresentation;
    ssize_t len = getxattr(path, IOOutputXattrName, NULL, 0, 0, 0);
    if (len <= 0 || len > 16 * 1024) return nil;
    NSMutableData *buf = [NSMutableData dataWithLength:(NSUInteger)len];
    len = getxattr(path, IOOutputXattrName, buf.mutableBytes, buf.length, 0, 0);
    if (len <= 0) return nil;
    return [[NSString alloc] initWithBytes:buf.bytes length:(NSUInteger)len encoding:NSUTF8StringEncoding];
}

BOOL IOIsOptimelOutput(NSURL *file) {
    return outputTag(file) != nil;
}

BOOL IOIsOutputOfSource(NSURL *file, NSURL *source) {
    NSString *tag = outputTag(file);
    return tag && [tag isEqualToString:source.URLByStandardizingPath.path];
}

BOOL IOMarkAsOutput(NSURL *file, NSURL *source) {
    NSData *value = [source.URLByStandardizingPath.path dataUsingEncoding:NSUTF8StringEncoding];
    return 0 == setxattr(file.fileSystemRepresentation, IOOutputXattrName, value.bytes, value.length, 0, 0);
}

NSURL *IOAvailableOutputURL(NSURL *desired, NSURL *source) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *desiredPath = desired.URLByStandardizingPath.path;

    // Re-optimizing one of Optimel's own outputs in place.
    if ([desiredPath isEqualToString:source.URLByStandardizingPath.path]) {
        if (IOIsOptimelOutput(desired)) return desired;
    } else if (![fm fileExistsAtPath:desiredPath] || IOIsOutputOfSource(desired, source)) {
        return desired;
    }

    NSURL *dir = [desired URLByDeletingLastPathComponent];
    NSString *ext = desired.pathExtension;
    NSString *base = desired.lastPathComponent.stringByDeletingPathExtension;
    for (NSUInteger n = 2; n < 10000; n++) {
        NSString *name = [NSString stringWithFormat:@"%@ %lu", base, (unsigned long)n];
        if (ext.length) name = [name stringByAppendingPathExtension:ext];
        NSURL *candidate = [dir URLByAppendingPathComponent:name isDirectory:NO];
        if (![fm fileExistsAtPath:candidate.path] || IOIsOutputOfSource(candidate, source)) {
            return candidate;
        }
    }
    // Practically unreachable; a UUID name can't clash.
    NSString *name = [NSString stringWithFormat:@"%@ %@", base, [NSUUID UUID].UUIDString];
    if (ext.length) name = [name stringByAppendingPathExtension:ext];
    return [dir URLByAppendingPathComponent:name isDirectory:NO];
}
