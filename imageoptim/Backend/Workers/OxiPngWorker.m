//
//  OxiPngWorker.m
//
//  Created by porneL on 30.wrz.07.
//

#import "OxiPngWorker.h"
#import "../Job.h"
#import "../File.h"
#import "../TempFile.h"

@implementation OxiPngWorker

- (instancetype)initWithLevel:(NSInteger)level keepColorProfile:(BOOL)aKeepProfile optimizeAlpha:(BOOL)anAlpha file:(Job *)aJob {
    if (self = [super initWithFile:aJob]) {
        // Fast (0-1) uses OxiPNG's quicker -o1; Normal and up map directly.
        optlevel = MAX(1, MIN(level, 6));
        keepProfile = aKeepProfile;
        alpha = anAlpha;
        zopfli = NO;
    }
    return self;
}

- (instancetype)initZopfliWithLevel:(NSInteger)level keepColorProfile:(BOOL)aKeepProfile optimizeAlpha:(BOOL)anAlpha file:(Job *)aJob {
    if (self = [self initWithLevel:level keepColorProfile:aKeepProfile optimizeAlpha:anAlpha file:aJob]) {
        zopfli = YES;
        // Effort scales with the "Optimization level" setting. Zopfli is
        // exhaustive, so large files get fewer iterations to keep batches sane.
        zopfliIterations = level >= 6 ? 60 : (level >= 5 ? 30 : 15);
        if ([aJob.wipInput isLarge]) {
            zopfliIterations = MAX(5, zopfliIterations / 3);
        }
        timelimit = [self timelimitForLevel:level];
    }
    return self;
}

- (NSInteger)settingsIdentifier {
    return (((optlevel * 2 + keepProfile) * 2 + alpha) * 2 + zopfli) * 256 + (zopfli ? zopfliIterations : 0);
}

- (BOOL)optimizeFile:(File *)file toTempPath:(NSURL *)temp {
    NSMutableArray *args = [NSMutableArray new];

    if (zopfli) {
        // Recommended by OxiPNG for Zopfli: max reductions, fast filter
        // evaluation, Zopfli for the final compression trials.
        [args addObjectsFromArray:@[ @"-o", @"max", @"--fast", @"--zopfli",
                                     @"--zi", [NSString stringWithFormat:@"%d", (int)zopfliIterations],
                                     @"--timeout", [NSString stringWithFormat:@"%d", (int)timelimit] ]];
    } else {
        [args addObjectsFromArray:@[ @"-o", [NSString stringWithFormat:@"%d", (int)optlevel] ]];
    }

    [args addObjectsFromArray:@[ @"--interlace", @"off" ]];

    // Rewriting the colour of fully transparent pixels is technically lossy:
    // it destroys data in sprite sheets, texture atlases and masks. Only do it
    // when the user has opted into lossy minification.
    if (alpha) {
        [args addObject:@"--alpha"];
    }

    // Metadata always comes off here; MetadataWorker puts back what the user
    // chose to keep. Chunks that affect display stay, including APNG frames.
    if (keepProfile) {
        [args addObjectsFromArray:@[ @"--strip", @"safe" ]];
    } else {
        [args addObjectsFromArray:@[ @"--keep", @"sRGB,cICP,pHYs,acTL,fcTL,fdAT" ]];
    }

    [args addObjectsFromArray:@[ @"--out", temp.path, @"--", file.path ]];

    if (![self taskForKey:@"OxiPNG" bundleName:@"oxipng" arguments:args]) {
        return NO;
    }

    NSFileHandle *devnull = [NSFileHandle fileHandleWithNullDevice];

    [task setStandardInput:devnull];
    [task setStandardError:devnull];
    [task setStandardOutput:devnull];

    [self launchTask];

    if (zopfli) {
        // OxiPNG's own --timeout is only checked between trials, and a single
        // Zopfli trial on a large image can run for minutes. Enforce a hard
        // limit; the normal OxiPNG pass's result is kept if this one is cut off.
        NSTask *zopfliTask = task;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timelimit + 5) * NSEC_PER_SEC),
                       dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                           if (zopfliTask.isRunning) {
                               [zopfliTask terminate];
                           }
                       });
    }

    BOOL ok = [self waitUntilTaskExit];

    if (!ok) return NO;

    return [job setFileOptimized:[file tempCopyOfPath:temp] toolName:zopfli ? @"OxiPNG Zopfli" : @"OxiPNG"];
}

@end
