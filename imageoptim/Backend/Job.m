//
//  Created by porneL on 8.wrz.07.
//

#import "Job.h"
#import "TempFile.h"
#import "ImageOptimController.h"
#import "Workers/Save.h"
#import "Workers/AdvCompWorker.h"
#import "Workers/PngquantWorker.h"
#import "Workers/OxiPngWorker.h"
#import "Workers/PngCrushWorker.h"
#import "Workers/JpegoptimWorker.h"
#import "Workers/JpegtranWorker.h"
#import "Workers/GifsicleWorker.h"
#import "Workers/SvgoWorker.h"
#import "Workers/AVIFWorker.h"
#import "Workers/JXLWorker.h"
#import "Workers/WebpWorker.h"
#import "Workers/MetadataWorker.h"
#import "MetadataFilter.h"
#import "OutputLocation.h"
#import <ImageIO/ImageIO.h>
#import <sys/xattr.h>
#import "log.h"
#include "ResultsDb.h"
#include <CommonCrypto/CommonDigest.h>

@interface ToolStats : NSObject {
@public
    NSString *name;
    NSUInteger fileSize;
    double ratio;
}
@end

@implementation ToolStats
- (instancetype)initWithName:(NSString *)aName oldSize:(NSUInteger)oldSize newSize:(NSUInteger)size {
    if ((self = [super init])) {
        name = aName;
        fileSize = size;
        ratio = (double)oldSize / (double)size;
    }
    return self;
}
@end

@interface Job ()
@property (assign) BOOL isDone;
@property (assign) BOOL isFailed;
@property (readwrite, nullable) File *initialInput, *unoptimizedInput, *wipInput, *savedOutput, *revertFile;
@property (readwrite, nullable) OutputSettings *outputSettings;
@property (readwrite, nullable) NSURL *outputPath;
@end

@implementation Job {
    BOOL isCMYK;
    BOOL preservePermissions;
    BOOL preserveDates;
}

@synthesize batch, outputSettings, outputPath, discardsReplacedOriginal, metadataChanges;
@synthesize workersPreviousResults, filePath, displayName, statusText, statusOrder, statusImageName, bestToolName, isFailed, isDone;

- (instancetype)initWithFilePath:(nonnull NSURL *)aPath resultsDatabase:(nullable ResultsDb *)aDb {
    if (self = [self init]) {
        workersPreviousResults = [NSMutableDictionary new];
        bestTools = [NSMutableDictionary new];
        filePath = aPath;
        db = aDb;
        self.displayName = [[NSFileManager defaultManager] displayNameAtPath:filePath.path];
        [self setStatus:@"wait" order:0 text:NSLocalizedString(@"Waiting to be optimized", @"tooltip")];
    }
    return self;
}

- (nonnull NSString *)fileName {
    if (displayName) return displayName;
    return [filePath lastPathComponent];
}

- (nullable File *)optimizedFileWithFallback:(BOOL)fallback {
    File *optimizedFile = self.wipInput;
    if (optimizedFile) {
        return optimizedFile;
    }
    optimizedFile = self.savedOutput;
    if (optimizedFile) {
        return optimizedFile;
    }
    if (fallback) {
        return self.unoptimizedInput;
    } else {
        return nil;
    }
}

- (NSNumber *)percentOptimized {
    File *optimizedFile = self.wipInput;
    if (optimizedFile == self.unoptimizedInput && !self.savedOutput) {
        return nil; // early work in progress, don't display anything
    }

    optimizedFile = [self optimizedFileWithFallback:false];
    if (!optimizedFile && self.isDone && !self.isFailed) {
        return [NSNumber numberWithInteger:0];
    }

    NSUInteger byteSizeOptimized = [self optimizedFileWithFallback:false].byteSize;
    NSUInteger byteSizeOriginal = self.initialInput.byteSize;

    if (!byteSizeOptimized) {
        return nil;
    }
    double p = 100.0 - 100.0 * (double)byteSizeOptimized / (double)byteSizeOriginal;
    if (p < 0) return [NSNumber numberWithInteger:0];
    return [NSNumber numberWithDouble:p];
}

- (BOOL)isOptimized {
    File *unoptimizedInput = self.unoptimizedInput;
    File *optimizedFile = [self optimizedFileWithFallback:false];

    if (!optimizedFile || unoptimizedInput == optimizedFile) {
        return NO;
    }

    // Removing location data is worth saving even in the rare case where
    // re-inserted metadata makes the file no smaller.
    return optimizedFile.byteSize < unoptimizedInput.byteSize || (self.metadataChanges & IOMetadataRemovedLocation);
}

- (NSNumber *)byteSizeOptimized {
    File *input = [self optimizedFileWithFallback:true];

    return [NSNumber numberWithUnsignedInteger:input.byteSize];
}

- (NSNumber *)byteSizeOriginal {
    File *input = self.initialInput;
    if (!input) {
        return nil;
    }
    return [NSNumber numberWithUnsignedInteger:input.byteSize];
}

- (void)updateBestToolName:(ToolStats *)newTool {
    bestTools[newTool->name] = newTool;

    NSString *smallestFileToolName = nil;
    NSUInteger smallestFile = self.unoptimizedInput.byteSize;
    NSString *bestRatioToolName = nil; float bestRatio = 0;
    for (NSString *name in bestTools) {
        ToolStats *t = bestTools[name];
        if (t->ratio > bestRatio) {bestRatioToolName = name; bestRatio = t->ratio;}
        if (t->fileSize < smallestFile) {smallestFileToolName = name; smallestFile = t->fileSize;}
    }
    NSString *newBestToolName;
    if (smallestFileToolName && bestRatioToolName && ![bestRatioToolName isEqualToString:smallestFileToolName]) {
        newBestToolName = [NSString stringWithFormat:NSLocalizedString(@"%@+%@", "toolname+toolname in Best Tool column"), bestRatioToolName, smallestFileToolName];
    } else {
        newBestToolName = smallestFileToolName ? smallestFileToolName : bestRatioToolName;
    }
    if (![newBestToolName isEqualToString:self.bestToolName]) {
        self.bestToolName = newBestToolName;
    }
}

- (void)setNewFileInitial:(nullable File *)initial {
    @synchronized(self) {
        [self willChangeValueForKey:@"byteSizeOriginal"];
        self.initialInput = initial;
        self.unoptimizedInput = initial;
        self.revertFile = nil;
        self.savedOutput = nil;
        self.bestToolName = nil;
        [self didChangeValueForKey:@"byteSizeOriginal"];
        lossyConverted = NO;
        [bestTools removeAllObjects];
    }
    [self setFileOptimized:initial];
}

- (void)setFileOptimized:(nullable File *)newFile {
    [self willChangeValueForKey:@"byteSizeOptimized"];
    [self willChangeValueForKey:@"percentOptimized"];
    self.wipInput = newFile;
    [self didChangeValueForKey:@"percentOptimized"];
    [self didChangeValueForKey:@"byteSizeOptimized"];
}

- (BOOL)setFileOptimized:(TempFile *)newFile toolName:(NSString *)toolname {
    if (!newFile) {
        return NO;
    }

    NSUInteger newSize = newFile.byteSize;
    BOOL changed = NO;
    @synchronized(self) {
        File *oldFile = self.wipInput;
        NSUInteger oldSize = oldFile.byteSize;

        BOOL isSmaller = newSize && newSize < oldSize;
        IODebug("%@ %@ file %@ from %lu to %lu in %@",
                toolname,
                isSmaller ? @"optimized" : @"did not optimize",
                _unoptimizedInput.path.path,
                (unsigned long)oldSize, (unsigned long)newSize,
                newFile.path.path);
        if (isSmaller) {
            [self setFileOptimized:newFile];
            [self performSelectorOnMainThread:@selector(updateBestToolName:) withObject:[[ToolStats alloc] initWithName:toolname oldSize:oldSize newSize:newSize] waitUntilDone:NO];
            changed = YES;
        }
    }
    return changed;
}

- (void)setFileWithMetadata:(TempFile *)newFile changes:(NSUInteger)changes {
    @synchronized(self) {
        File *oldFile = self.wipInput;
        BOOL toolsFoundNothing = oldFile == self.unoptimizedInput;
        self.metadataChanges = changes;
        [self setFileOptimized:newFile];
        if (toolsFoundNothing && newFile.byteSize < oldFile.byteSize) {
            // Only metadata came off; credit it so the status isn't blank.
            ToolStats *stats = [[ToolStats alloc] initWithName:NSLocalizedString(@"Metadata removal", @"tool name") oldSize:oldFile.byteSize newSize:newFile.byteSize];
            [self performSelectorOnMainThread:@selector(updateBestToolName:) withObject:stats waitUntilDone:NO];
        }
    }
}

-(BOOL)removeExtendedAttrAtURL:(NSURL *)path
{
    NSDictionary *extAttrToRemove = @{ @"com.apple.FinderInfo"  : @1,
                                       @"com.apple.ResourceFork": @1,
                                       @"com.apple.quarantine"  : @1,
                                       @"com.apple.metadata:kMDItemWhereFroms": @1,
                                    };

    const char *fileSystemPath = [path.path fileSystemRepresentation];

    // call with NULL for the char *namebuf param first
    // in this case the method returns the size of the attributes buffer
    ssize_t size = listxattr(fileSystemPath, NULL, 0, 0);

    if (size <= 0) {
        return YES; // no attributes to remove
    }

    char nameBuf[size];
    memset(nameBuf, 0, size);

    size = listxattr(fileSystemPath, nameBuf, size, 0);
    if (size <= 0) {
        return NO; // failed to read promised attrs
    }

    int i = 0;
    while (i < size) {
        char *utf8name = &nameBuf[i];
        i += strlen(utf8name) + 1; // attrs are 0-terminated one after another

        NSString *name = @(utf8name);
        if (extAttrToRemove[name]) {
            if (removexattr(fileSystemPath, utf8name, 0) == 0) {
                IODebug("Removed %s from %@", utf8name, path.path);
            } else {
                IOWarn("Can't remove %s from %@", utf8name, path.path);
                return NO;
            }
        }
    }

    return YES;
}

- (BOOL)trashFileAtURL:(NSURL *)path resultingItemURL:(NSURL **)returning error:(NSError **)err {
    NSFileManager *fm = [NSFileManager defaultManager];
    if (returning) *returning = nil;

    if ([fm trashItemAtURL:path resultingItemURL:returning error:err]) {
        return YES;
    }
    IOWarn("Recovering trashing error %@", *err); // may fail on network drives
    sleep(1); // network drives lag?

    if (![fm fileExistsAtPath:path.path]) {
        // the file got deleted anyway?
        return YES;
    }

    NSURL *trashedPath = [[[NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES] URLByAppendingPathComponent:@".Trash"] URLByAppendingPathComponent:[path lastPathComponent]];
    [fm removeItemAtURL:trashedPath error:nil];

    if ([fm moveItemAtURL:path toURL:trashedPath error:err]) {
        if (returning) *returning = trashedPath;
        return YES;
    }
    return NO;
}

- (BOOL)writesSeparateOutput {
    OutputSettings *settings = self.outputSettings;
    return settings && !settings.replacesOriginals;
}

- (BOOL)canRevert {
    if (!self.isDone || stopping) return NO;
    if ([self writesSeparateOutput]) {
        // "Revert" removes the separate output; the original was never touched.
        NSURL *output = self.outputPath;
        return output && IOIsOutputOfSource(output, filePath);
    }
    return self.revertFile != nil;
}

- (BOOL)revert {
    if (![self canRevert]) {
        return NO;
    }
    [self cleanup];

    if ([self writesSeparateOutput]) {
        NSURL *output = self.outputPath;
        NSError *err = nil;
        if (![self trashFileAtURL:output resultingItemURL:nil error:&err]) {
            IOWarn(@"Can't remove output %@: %@", output.path, err);
            return NO;
        }
        self.outputPath = nil;
        [self setNewFileInitial:[[File alloc] initWithData:[NSData dataWithContentsOfURL:filePath] fromPath:filePath]];
        [self setStatus:@"noopt" order:6 text:NSLocalizedString(@"Optimized copy moved to the Trash", @"tooltip")];
        return YES;
    }

    File *revertFile = self.revertFile;

    NSUInteger byteSizeOriginal = revertFile.byteSize;
    if (byteSizeOriginal != [File byteSize:revertFile.path]) {
        IOWarn(@"Revert path '%@' has wrong size, %ld expected", revertFile.path, (long)byteSizeOriginal);
        return NO;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *err = nil;
    NSURL *newFilePath = nil;
    if (![fm replaceItemAtURL:filePath withItemAtURL:revertFile.path backupItemName:nil options:NSFileManagerItemReplacementUsingNewMetadataOnly resultingItemURL:&newFilePath error:&err]) {
        IOWarn(@"Can't revert: %@ due to %@", revertFile.path, err);
        return NO;
    }

    if (newFilePath) {
        filePath = [newFilePath copy];
    }
    [filePath removeAllCachedResourceValues];
    [self setNewFileInitial:[self.revertFile copyOfPath:filePath]];
    [self setStatus:@"noopt" order:6 text:NSLocalizedString(@"Reverted to original", @"tooltip")];
    return YES;
}

/// Checks a file that is about to replace or accompany the original: right
/// size, and (for formats ImageIO reads) a decodable image.
static BOOL IOVerifyWrittenFile(NSURL *url, NSUInteger expectedSize) {
    NSUInteger size = (NSUInteger)[File byteSize:url];
    if (size != expectedSize || size == 0) {
        IOWarn("Written file %@ is %lu bytes, %lu expected", url.path, (unsigned long)size, (unsigned long)expectedSize);
        return NO;
    }
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!src) {
        return YES; // not a format ImageIO handles (e.g. SVG)
    }
    BOOL ok = YES;
    if (CGImageSourceGetType(src)) {
        ok = CGImageSourceGetCount(src) > 0 && CGImageSourceGetStatusAtIndex(src, 0) == kCGImageStatusComplete;
        if (!ok) IOWarn("Written file %@ doesn't decode", url.path);
    }
    CFRelease(src);
    return ok;
}

/// A temporary path next to `target`, on the same volume, so the final step
/// can be an atomic rename.
static NSURL *IOSiblingTempURL(NSURL *target) {
    NSString *name = [NSString stringWithFormat:@".%@.optimel-%@.tmp", target.lastPathComponent, [NSUUID UUID].UUIDString];
    return [[target URLByDeletingLastPathComponent] URLByAppendingPathComponent:name isDirectory:NO];
}

- (void)copyAttributesFrom:(NSURL *)from to:(NSURL *)to {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *attrs = [fm attributesOfItemAtPath:from.path error:nil];
    if (!attrs) return;
    NSMutableDictionary *transfer = [NSMutableDictionary new];
    if (preserveDates) {
        if (attrs.fileCreationDate) transfer[NSFileCreationDate] = attrs.fileCreationDate;
        if (attrs.fileModificationDate) transfer[NSFileModificationDate] = attrs.fileModificationDate;
    }
    if (preservePermissions && attrs[NSFilePosixPermissions]) {
        transfer[NSFilePosixPermissions] = attrs[NSFilePosixPermissions];
    }
    if (transfer.count) {
        NSError *err = nil;
        if (![fm setAttributes:transfer ofItemAtPath:to.path error:&err]) {
            IOWarn("Could not copy attributes to %@ %@", to.path, err);
        }
    }
}

/// Writes `data` (a file on disk) as the separate output of this job, without
/// touching the original. The write is atomic: a temporary file next to the
/// destination is checked and then renamed into place.
- (nullable NSURL *)writeOutputFrom:(File *)data {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *error = nil;

    NSURL *desired = [self.outputSettings outputURLForSource:filePath batch:self.batch];
    NSURL *outputDir = [desired URLByDeletingLastPathComponent];
    if (![fm createDirectoryAtURL:outputDir withIntermediateDirectories:YES attributes:nil error:&error]) {
        IOWarn("Can't create output folder %@ %@", outputDir.path, error);
        return nil;
    }

    NSURL *dest = IOAvailableOutputURL(desired, filePath);
    NSURL *tmp = IOSiblingTempURL(dest);

    if (![fm copyItemAtURL:data.path toURL:tmp error:&error]) {
        IOWarn("Can't write %@ %@", tmp.path, error);
        return nil;
    }
    if (!IOVerifyWrittenFile(tmp, data.byteSize)) {
        [fm removeItemAtURL:tmp error:nil];
        return nil;
    }

    [self copyAttributesFrom:filePath to:tmp];
    [self removeExtendedAttrAtURL:tmp];
    IOMarkAsOutput(tmp, filePath);

    if (0 != rename(tmp.fileSystemRepresentation, dest.fileSystemRepresentation)) {
        IOWarn("Can't move %@ to %@: %s", tmp.path, dest.path, strerror(errno));
        [fm removeItemAtURL:tmp error:nil];
        return nil;
    }
    [dest removeAllCachedResourceValues];
    return dest;
}

/// Replaces the original with the optimized file. The original is swapped
/// out atomically (it's never missing, even briefly), and only moved to the
/// Trash once the new file is in place.
- (BOOL)saveResultReplacingOriginal:(File *)fileToSave {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *error = nil;
    NSURL *enclosingDir = [filePath URLByDeletingLastPathComponent];

    if (![fm isWritableFileAtPath:enclosingDir.path]) {
        IOWarn("The file %@ is in non-writeable directory %@", filePath.path, enclosingDir.path);
        return NO;
    }

    NSURL *tmp = IOSiblingTempURL(filePath);
    if (![fm copyItemAtURL:fileToSave.path toURL:tmp error:&error]) {
        IOWarn("Can't write %@ %@", tmp.path, error);
        return NO;
    }
    if (!IOVerifyWrittenFile(tmp, fileToSave.byteSize)) {
        [fm removeItemAtURL:tmp error:nil];
        return NO;
    }
    if (preserveDates) {
        NSDictionary *attrs = [fm attributesOfItemAtPath:filePath.path error:nil];
        if (attrs.fileModificationDate) {
            [fm setAttributes:@{NSFileModificationDate: attrs.fileModificationDate} ofItemAtPath:tmp.path error:nil];
        }
    }

    // The original keeps existing under this name until it's safely in the Trash.
    NSString *ext = filePath.pathExtension;
    NSString *backupName = [NSString stringWithFormat:@"%@ (original)", filePath.lastPathComponent.stringByDeletingPathExtension];
    if (ext.length) backupName = [backupName stringByAppendingPathExtension:ext];
    NSURL *backupURL = [enclosingDir URLByAppendingPathComponent:backupName isDirectory:NO];
    if ([fm fileExistsAtPath:backupURL.path]) {
        backupName = [NSString stringWithFormat:@".%@.optimel-original-%@", filePath.lastPathComponent, [NSUUID UUID].UUIDString];
        backupURL = [enclosingDir URLByAppendingPathComponent:backupName isDirectory:NO];
    }

    NSURL *resulting = nil;
    if (![fm replaceItemAtURL:filePath withItemAtURL:tmp backupItemName:backupName
                      options:NSFileManagerItemReplacementWithoutDeletingBackupItem
             resultingItemURL:&resulting error:&error]) {
        IOWarn("Can't replace %@ %@", filePath.path, error);
        NSURL *displaced = error.userInfo[@"NSFileOriginalItemLocationKey"];
        if (displaced && ![fm fileExistsAtPath:filePath.path]) {
            [fm moveItemAtURL:displaced toURL:filePath error:nil];
        }
        [fm removeItemAtURL:tmp error:nil];
        return NO;
    }
    if (resulting) {
        filePath = [resulting copy];
    }

    if (self.discardsReplacedOriginal && [fm fileExistsAtPath:backupURL.path]) {
        // e.g. the share extension's private copy: nothing for the Trash.
        [fm removeItemAtURL:backupURL error:nil];
    } else if ([fm fileExistsAtPath:backupURL.path]) {
        NSURL *trashed = nil;
        NSURL *revertURL = backupURL;
        if ([self trashFileAtURL:backupURL resultingItemURL:&trashed error:&error] && trashed) {
            revertURL = trashed;
        } else {
            // Some network volumes have no Trash. Keep the original next to
            // the file rather than deleting it.
            IOWarn("Can't trash %@, leaving it in place: %@", backupURL.path, error);
        }
        if (!self.revertFile) {
            self.revertFile = [self.unoptimizedInput copyOfPath:revertURL size:self.unoptimizedInput.byteSize];
        }
    }

    [filePath removeAllCachedResourceValues];
    [self removeExtendedAttrAtURL:filePath];
    return YES;
}

- (BOOL)saveResult {
    File *fileToSave = self.wipInput;
    @try {
        if ([self writesSeparateOutput]) {
            NSURL *dest = [self writeOutputFrom:fileToSave];
            if (!dest) return NO;
            self.outputPath = dest;
            self.savedOutput = [fileToSave copyOfPath:dest size:fileToSave.byteSize];
        } else {
            if (![self saveResultReplacingOriginal:fileToSave]) return NO;
            self.outputPath = filePath;
            self.savedOutput = [fileToSave copyOfPath:filePath size:fileToSave.byteSize];
        }
        [self setFileOptimized:nil];
    }
    @catch (NSException *e) {
        IOWarn("Exception thrown %@ while saving %@", e, filePath.path);
        return NO;
    }
    return YES;
}

/// Short, human-readable location of an output, e.g. "Optimized/photo.png".
- (NSString *)displayPathOfOutput:(NSURL *)output {
    NSURL *sourceDir = [filePath URLByDeletingLastPathComponent];
    NSArray *o = output.pathComponents, *d = sourceDir.pathComponents;
    if (o.count > d.count && [[o subarrayWithRange:NSMakeRange(0, d.count)] isEqualToArray:d]) {
        return [[o subarrayWithRange:NSMakeRange(d.count, o.count - d.count)] componentsJoinedByString:@"/"];
    }
    return [output.path stringByAbbreviatingWithTildeInPath];
}

/// When a file can't be made any smaller, a separate-output run still copies
/// it, so the output folder is a complete set.
- (void)copyUnoptimizedToOutput {
    if (stopping || ![self writesSeparateOutput] || !self.outputSettings.copyUnoptimized) {
        return;
    }
    File *source = self.unoptimizedInput;
    if (!source) return;
    NSURL *dest = [self writeOutputFrom:source];
    if (dest) {
        self.outputPath = dest;
        self.savedOutput = [source copyOfPath:dest size:source.byteSize];
        [self setStatus:@"noopt" order:5 text:[self withNotes:[NSString stringWithFormat:NSLocalizedString(@"Already optimal — copied unchanged to %@", @"tooltip"), [self displayPathOfOutput:dest]]]];
    } else {
        [self setError:NSLocalizedString(@"Couldn't copy the file to the output folder", @"tooltip")];
    }
}

/// Adds things worth knowing about the file to its status tooltip.
- (NSString *)withNotes:(NSString *)status {
    NSMutableArray *notes = [NSMutableArray arrayWithObject:status];
    if (self.metadataChanges & IOMetadataKeptGainMap) {
        [notes addObject:NSLocalizedString(@"HDR gain map kept.", @"tooltip note")];
    }
    if (isCMYK) {
        [notes addObject:NSLocalizedString(@"This is a CMYK image: fine for print, but some browsers and apps show it with wrong colors. Convert it to RGB for the web.", @"tooltip note")];
    }
    return [notes componentsJoinedByString:@"\n"];
}

- (void)setNooptStatus {
    [self setFileOptimized:nil]; // Needed to update 0% optimized display
    [self setStatus:@"noopt" order:5 text:[self withNotes:NSLocalizedString(@"File cannot be optimized any further", @"tooltip")]];
    [self copyUnoptimizedToOutput];
    self.isDone = YES;
    [self stopAllWorkers];
}

- (void)saveResultAndUpdateStatus {
    assert([self isBusy]);
    if ([self isOptimized]) {
        BOOL saved = [self saveResult];
        self.isDone = YES;
        [self stopAllWorkers];
        if (saved && [self writesSeparateOutput]) {
            [self setStatus:@"ok" order:7 text:[self withNotes:[NSString stringWithFormat:NSLocalizedString(@"Optimized with %@ — saved to %@", @"tooltip"), bestToolName, [self displayPathOfOutput:self.outputPath]]]];
        } else if (saved) {
            [self setStatus:@"ok" order:7 text:[self withNotes:[NSString stringWithFormat:NSLocalizedString(@"Optimized successfully with %@", @"tooltip"), bestToolName]]];
        } else {
            [self setError:NSLocalizedString(@"Optimized file could not be saved", @"tooltip")];
        }
    } else {
        [self setNooptStatus];
        if (!stopping && !self.isFailed) {
            [db setUnoptimizableFileHash:inputFileHash size:self.unoptimizedInput.byteSize];
        }
    }
}

- (void)enqueueWorkersInCPUQueue:(nonnull NSOperationQueue *)queue fileIOQueue:(nonnull NSOperationQueue *)aFileIOQueue serialQueue:(dispatch_queue_t)serialQueue defaults:(nonnull NSUserDefaults *)defaults {
    [self willChangeValueForKey:@"isBusy"];
    NSOperation *actualEnqueue = [NSBlockOperation blockOperationWithBlock:^{
        @synchronized(self) {
            [self doEnqueueWorkersInCPUQueue:queue serialQueue:serialQueue defaults:defaults];
        }
    }];
    @synchronized(self) {
        self.isDone = NO;
        self.isFailed = NO;
        stopping = NO;
        fileIOQueue = aFileIOQueue; // will be used for saving
        workers = [[NSMutableArray alloc] initWithCapacity:10];
        preservePermissions = [defaults boolForKey:@"PreservePermissions"];
        preserveDates = [defaults boolForKey:@"PreserveDates"];
        self.outputSettings = [OutputSettings settingsFromDefaults:defaults];

        BOOL isQueueUnderUtilized = queue.operationCount < queue.maxConcurrentOperationCount;
        if (isQueueUnderUtilized) {
            actualEnqueue.queuePriority = NSOperationQueuePriorityVeryHigh;
        }

        [workers addObject:actualEnqueue];
        [fileIOQueue addOperation:actualEnqueue];
    }
    [self didChangeValueForKey:@"isBusy"];
}
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wdeprecated-declarations"
- (void)setSettingsHash:(NSArray *)allWorkers {
    CC_MD5_CTX md5ctx = {};
    CC_MD5_Init(&md5ctx);
    CC_MD5_Update(&md5ctx, "5", 1); // to update when programs change
    for (Worker *w in allWorkers) {
        NSInteger tmp = [w settingsIdentifier];
        CC_MD5_Update(&md5ctx, &tmp, sizeof(tmp));
    }
    CC_MD5_Final((unsigned char *)settingsHash, &md5ctx);
}
#pragma GCC diagnostic pop

- (void)doEnqueueWorkersInCPUQueue:(nonnull NSOperationQueue *)queue serialQueue:(dispatch_queue_t)serialQueue defaults:(nonnull NSUserDefaults *)defs {
    [self setStatus:@"progress" order:3 text:NSLocalizedString(@"Inspecting file", @"tooltip")];

    NSError *err = nil;
    NSData *fileData = [NSData dataWithContentsOfURL:filePath options:NSDataReadingMappedIfSafe error:&err];
    NSUInteger length = [fileData length];

    File *input = [[File alloc] initWithData:fileData fromPath:filePath];

    if (!input || !length) {
        IOWarn(@"Can't open the file %@ %@", filePath.path, err);
        [self setNewFileInitial:nil];
        [self setError:NSLocalizedString(@"Can't open the file", @"tooltip, generic loading error")];
        return;
    }

    BOOL hasChangedSinceLastSave = self.savedOutput && self.savedOutput.byteSize != input.byteSize;
    BOOL hasBeenRunBefore = self.initialInput && !hasChangedSinceLastSave;
    if ([self writesSeparateOutput]) {
        // Separate outputs always start again from the untouched original, so
        // trying new settings never compounds lossy re-compression.
        hasBeenRunBefore = NO;
        hasChangedSinceLastSave = YES;
    }

    // if file hasn't changed since last optimization, keep previous byteSizeOriginal, etc.
    if (!hasBeenRunBefore || hasChangedSinceLastSave) {
        [self setNewFileInitial:input];
    } else {
        self.unoptimizedInput = input;
        [self setFileOptimized:input];
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    if (![self writesSeparateOutput] && ![fm isWritableFileAtPath:filePath.path]) {
        [self setError:NSLocalizedString(@"Optimized file could not be saved", @"tooltip")];
        return;
    }

    NSMutableArray *runFirst = [NSMutableArray new];
    NSMutableArray *runLater = [NSMutableArray new];

    NSMutableArray *worker_list = [NSMutableArray new];
    NSInteger level = [defs integerForKey:@"AdvPngLevel"]; // AdvPNG setting is reused for all tools now
    BOOL lossyEnabled = [defs boolForKey:@"LossyEnabled"];
    IOMetadataPolicy *metadataPolicy = [IOMetadataPolicy policyFromDefaults:defs];
    self.metadataChanges = 0;
    if (lossyEnabled) {
        dispatch_async(dispatch_get_main_queue(), ^() {
            [defs setBool:YES forKey:@"LossyUsed"];
        });
    }

    switch (input->fileType) {
    case FILETYPE_PNG:
        if (hasBeenRunBefore) {
            level++;
        }

        // APNG: anything but OxiPNG would flatten it to its first frame.
        BOOL animatedPNG = input->isAnimated;

        if (lossyEnabled && !animatedPNG) {
            NSInteger pngQuality = [defs integerForKey:@"PngMinQuality"];
            if (!lossyConverted && pngQuality < 100 && pngQuality > 30) {
                Worker *w = [[PngquantWorker alloc] initWithLevel:level minQuality:pngQuality file:self];
                [runFirst addObject:w];
                lossyConverted = YES;
            }
        }

        BOOL pngcrushEnabled = [defs boolForKey:@"PngCrush2Enabled"];
        BOOL oxipngEnabled = [defs boolForKey:@"OptiPngEnabled"];
        BOOL zopfliEnabled = [defs boolForKey:@"OxiPngZopfliEnabled"];
        BOOL advpngEnabled = [defs boolForKey:@"AdvPngEnabled"];
        BOOL keepProfile = metadataPolicy.keepColorProfile;

        if ((level < 2 && oxipngEnabled) || animatedPNG) {
            pngcrushEnabled = NO;
        }
        // AdvPNG and Pngcrush drop the colour profile. They'd "win" by its
        // size alone, and the metadata pass would then put it back on top of
        // their (often worse) compression, so they sit out when it's kept.
        BOOL profileToKeep = keepProfile && IOPNGHasChunk(fileData, "iCCP");
        if (animatedPNG || profileToKeep) {
            advpngEnabled = NO;
            pngcrushEnabled = NO;
        }

        if (pngcrushEnabled) [worker_list addObject:[[PngCrushWorker alloc] initWithLevel:level defaults:defs file:self]];
        if (oxipngEnabled) {
            [worker_list addObject:[[OxiPngWorker alloc] initWithLevel:level keepColorProfile:keepProfile optimizeAlpha:lossyEnabled file:self]];
            // Zopfli takes over PNGOUT's old role: the slow, strongest pass.
            // "Extra" runs it on PNGs up to 1 MB, where it pays off (typically
            // 2-4% smaller); on bigger images it takes minutes for ~0.01%.
            // "Insane" runs it on everything, under a hard time limit.
            BOOL zopfliWorthIt = level >= 6 || (level >= 4 && input.byteSize <= 1024 * 1024);
            if (zopfliEnabled && zopfliWorthIt) {
                [worker_list addObject:[[OxiPngWorker alloc] initZopfliWithLevel:level keepColorProfile:keepProfile optimizeAlpha:lossyEnabled file:self]];
            }
        }
        // AdvPNG drops every ancillary chunk; the metadata pass puts back
        // the colour profile and resolution.
        if (advpngEnabled) {
            [worker_list addObject:[[AdvCompWorker alloc] initWithLevel:level file:self]];
        }
        break;
    case FILETYPE_JPEG:
        isCMYK = IOJPEGComponentCount(fileData) == 4;
        if ([defs boolForKey:@"JpegOptimEnabled"]) [worker_list addObject:[[JpegoptimWorker alloc] initWithDefaults:defs file:self]];
        if ([defs boolForKey:@"JpegTranEnabled"]) [worker_list addObject:[[JpegtranWorker alloc] initWithDefaults:defs file:self]];
        break;
    case FILETYPE_GIF:
        if ([defs boolForKey:@"GifsicleEnabled"]) {
            NSInteger gifQuality = [defs integerForKey:@"GifQuality"];
            if (lossyEnabled && !lossyConverted && gifQuality < 100 && gifQuality > 30) {
                Worker *w = [[GifsicleWorker alloc] initWithInterlace:NO quality:gifQuality file:self];
                [runFirst addObject:w];
                lossyConverted = YES;
            } else {
                [worker_list addObject:[[GifsicleWorker alloc] initWithInterlace:NO quality:100 file:self]];
                if (level > 1) {
                    [worker_list addObject:[[GifsicleWorker alloc] initWithInterlace:YES quality:100 file:self]];
                }
            }
        }
        break;
        case FILETYPE_WEBP_LOSSLESS:
            if ([defs boolForKey:@"WebPEnabled"]) {
                [worker_list addObject:[[WebpWorker alloc] initWithLevel:level
                                                                 policy:metadataPolicy
                                                                   file:self]];
            }
            break;
        case FILETYPE_SVG:
            if ([defs boolForKey:@"SvgoEnabled"]) {
                [worker_list addObject:[[SvgoWorker alloc] initWithLossy:lossyEnabled job:self]];
            }
            break;
        case FILETYPE_AVIF:
            if ([defs boolForKey:@"AvifEnabled"]) {
                // re-running lossy encoding on an already-lossy result would compound generation loss
                AVIFWorker *w = [[AVIFWorker alloc] initWithLossy:(lossyEnabled && !lossyConverted) defaults:defs file:self];
                if ([w makesNonOptimizingModifications]) {
                    lossyConverted = YES;
                }
                [worker_list addObject:w];
            }
            break;
        case FILETYPE_JXL:
            if ([defs boolForKey:@"JxlEnabled"]) {
                NSInteger jxlQuality = [defs integerForKey:@"JxlQuality"];
                if (lossyEnabled && !lossyConverted && jxlQuality < 100 && jxlQuality > 30) {
                    [runFirst addObject:[[JXLWorker alloc] initWithQuality:jxlQuality file:self]];
                    lossyConverted = YES;
                } else {
                    [worker_list addObject:[[JXLWorker alloc] initWithQuality:100 file:self]];
                }
            }
            break;
        default:
            [self setError:NSLocalizedString(@"File is neither PNG, GIF nor JPEG", @"tooltip")];
            [self cleanup];
            return;
    }

    BOOL isQueueUnderUtilized = queue.operationCount < queue.maxConcurrentOperationCount;

    for (Worker *w in worker_list) {
        // generally optimizers that have side effects should always be run first, one at a time
        // unfortunately that makes whole process single-core serial when there are very few files
        // so for small queues rely on nextOperation to give some order when possible
        if ([w makesNonOptimizingModifications]) {
            if (!isQueueUnderUtilized || [input isSmall]) {
                [runFirst addObject:w];
            } else {
                [w setQueuePriority:[runLater count] ? NSOperationQueuePriorityHigh : NSOperationQueuePriorityVeryHigh];
                [runLater addObject:w];
            }
        } else {
            [runLater addObject:w];
        }
    }

    // Runs last, on whichever result won.
    MetadataWorker *metadataWorker = nil;
    if ((input->fileType == FILETYPE_JPEG || input->fileType == FILETYPE_PNG) && (runFirst.count || runLater.count)) {
        metadataWorker = [[MetadataWorker alloc] initWithPolicy:metadataPolicy file:self];
    }

    // Create a hash that includes all optimization settings to invalidate file caches on settings changes
    NSArray *allWorkers = [runFirst arrayByAddingObjectsFromArray:runLater];
    [self setSettingsHash:metadataWorker ? [allWorkers arrayByAddingObject:metadataWorker] : allWorkers];

    // Can't check only file size, because then hash won't be available on save! if ([db hasResultWithFileSize:byteSizeOnDisk]) {
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wdeprecated-declarations"
    CC_MD5_CTX md5ctx = {}, *md5ctxp = &md5ctx;
    CC_MD5_Init(md5ctxp);
    CC_MD5_Update(md5ctxp, settingsHash, 16);
    CC_MD5_Update(md5ctxp, [fileData bytes], (CC_LONG)[fileData length]);
    CC_MD5_Final((unsigned char *)inputFileHash, md5ctxp);
    if ([db getResultWithHash:inputFileHash]) { // FIXME: check for lossy
        NSLog(@"Skipping %@, because it has been optimized before", filePath.path);
        [self setNooptStatus];
        return;
    }
#pragma GCC diagnostic pop
    NSOperation *saveOp = [[Save alloc] initWithTarget:self selector:@selector(saveResultAndUpdateStatus) object:nil];

    Worker *previousWorker = nil;
    for (Worker *w in runFirst) {
        if (previousWorker) {
            [w addDependency:previousWorker];
            previousWorker.nextOperation = w;
        } else if ([input isSmall]) {
            [w setQueuePriority:NSOperationQueuePriorityVeryLow];
        } else if (![input isLarge]) {
            [w setQueuePriority:NSOperationQueuePriorityLow];
        }
        [saveOp addDependency:w];
        [queue addOperation:w];
        previousWorker = w;
    }

    Worker *runFirstDependency = previousWorker;
    for (Worker *w in runLater) {
        if (runFirstDependency) {
            [w addDependency:runFirstDependency];
        }
        if (previousWorker) {
            previousWorker.nextOperation = w;
        }
        [saveOp addDependency:w];
        [queue addOperation:w];
        previousWorker = w;
    }

    if (metadataWorker) {
        for (Worker *w in allWorkers) {
            [metadataWorker addDependency:w];
        }
        if (previousWorker) {
            previousWorker.nextOperation = metadataWorker;
        }
        [saveOp addDependency:metadataWorker];
        [queue addOperation:metadataWorker];
    }

    [self willChangeValueForKey:@"isBusy"];
    [workers addObjectsFromArray:runFirst];
    [workers addObjectsFromArray:runLater];
    if (metadataWorker) [workers addObject:metadataWorker];
    [self didChangeValueForKey:@"isBusy"];

    if (![workers count]) {
        self.isDone = YES;
        [self setError:NSLocalizedString(@"All neccessary tools have been disabled in Preferences", @"tooltip")];
        [self cleanup];
    } else {
        [self updateStatusOfWorker:nil running:NO];
        [workers addObject:saveOp];
        [fileIOQueue addOperation:saveOp];
    }
}

- (void)stopAllWorkers {
    @synchronized(self) {
        [self willChangeValueForKey:@"isBusy"];
        [workers makeObjectsPerformSelector:@selector(cancel)];
        [workers removeAllObjects];
        [self didChangeValueForKey:@"isBusy"];
        stopping = NO;
    }
}

- (void)cleanup {
    [self stopAllWorkers];
    [self setFileOptimized:nil];
}

- (BOOL)isBusy {
    return [workers count] > 0;
}

- (BOOL)stop {
    if (![self isStoppable]) {
        return NO;
    }
    @synchronized(self) {
        if (!self.isDone) {
            stopping = YES;
            [self willChangeValueForKey:@"isBusy"];
            for (Worker *w in workers) {
                if (![w isKindOfClass:[Save class]]) {
                    [w cancel];
                }
            }
            [self didChangeValueForKey:@"isBusy"];
        }
    }
    return YES;
}

- (BOOL)isStoppable {
    return stopping || (!self.isDone && [self isBusy]);
}

- (void)updateStatusOfWorker:(nullable Worker *)currentWorker running:(BOOL)started {
    NSOperation *running = nil;

    [self willChangeValueForKey:@"isBusy"];
    @synchronized(self) {
        if (currentWorker && started) {
            running = currentWorker;
        } else {
            // technically I should pause all queues before that loop, but I'm going to allow some false "wait" icons instead
            for (NSOperation *op in workers) {
                // worker sets started:NO when it's ending, but isExecuting still shows true for it
                // Worker class is limited to user-visible workers (there are other for enqueuing, saving, etc.)
                if (op != currentWorker && [op isExecuting] && [op isKindOfClass:[Worker class]]) {
                    running = op;
                    break;
                }
            }
        }
    }
    [self didChangeValueForKey:@"isBusy"];

    if (running) {
        NSString *name = [[running className] stringByReplacingOccurrencesOfString:@"Worker" withString:@""];
        [self setStatus:@"progress" order:4 text:[NSString stringWithFormat:NSLocalizedString(@"Started %@", @"command name, tooltip"), name]];
    } else {
        [self setStatus:@"wait" order:1 text:NSLocalizedString(@"Waiting to be optimized", @"tooltip")];
    }
}

- (void)setError:(nonnull NSString *)text {
    self.isFailed = YES;
    [self setStatus:@"err" order:9 text:text];
}

- (void)setStatus:(nonnull NSString *)imageName order:(NSInteger)order text:(nonnull NSString *)text {
    // Keep failed status visible instead of replacing with progress/noopt/etc
    if (self.isFailed && ![imageName isEqualToString:@"ok"] && ![imageName isEqualToString:@"err"]) {
        return;
    }

    self->statusOrder = order;
    self.statusText = text;
    self.statusImageName = imageName;
}

- (nonnull NSString *)description {
    return [NSString stringWithFormat:@"%@ %ld/%ld/%ld (workers %ld) s=%d d=%d/%d %@", self.filePath,
            [self.byteSizeOriginal longValue],(long)self.wipInput.byteSize,(long)self.savedOutput.byteSize,
            [workers count], stopping, isDone, isFailed, self.statusText];
}

#pragma mark QL

- (NSURL *)previewItemURL {
    return [self optimizedFileWithFallback:true].path;
}

- (NSString *)previewItemTitle {
    return displayName;
}

@end
