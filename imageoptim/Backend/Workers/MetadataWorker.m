//
//  MetadataWorker.m
//  Optimel
//

#import "MetadataWorker.h"
#import "../MetadataFilter.h"
#import "../Job.h"
#import "../File.h"
#import "../TempFile.h"
#import "../../log.h"

@implementation MetadataWorker {
    IOMetadataPolicy *policy;
}

- (instancetype)initWithPolicy:(IOMetadataPolicy *)aPolicy file:(Job *)aJob {
    if (self = [super initWithFile:aJob]) {
        policy = aPolicy;
    }
    return self;
}

- (NSInteger)settingsIdentifier {
    return policy.settingsIdentifier;
}

// Always runs: its input is whatever the optimisers produced this time.
- (BOOL)isIdempotent {
    return NO;
}

- (void)run {
    File *best = job.wipInput;
    File *original = job.unoptimizedInput;
    if (!best || !original) return;

    NSData *bestData = [NSData dataWithContentsOfURL:best.path options:NSDataReadingMappedIfSafe error:nil];
    NSData *originalData = [NSData dataWithContentsOfURL:original.path options:NSDataReadingMappedIfSafe error:nil];
    if (!bestData || !originalData) return;

    IOMetadataChanges changes = 0;
    NSData *result = nil;
    switch (original->fileType) {
        case FILETYPE_JPEG:
            result = IOApplyJPEGMetadata(bestData, originalData, policy, &changes);
            break;
        case FILETYPE_PNG:
            result = IOApplyPNGMetadata(bestData, originalData, policy, &changes);
            break;
        default:
            return;
    }
    if (!result) {
        IOWarn("Couldn't rewrite metadata of %@; keeping the tools' output", original.path.path);
        return;
    }
    if ([self isCancelled] || [result isEqualToData:bestData]) {
        [job setMetadataChanges:changes];
        return;
    }

    static int counter = 0;
    NSString *name = [NSString stringWithFormat:@"Optimel.metadata.%d.%x.%d.temp", getpid(), (unsigned int)[self hash], counter++];
    NSURL *temp = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:name]];
    if (![result writeToURL:temp options:NSDataWritingAtomic error:nil]) {
        return;
    }
    TempFile *output = [best tempCopyOfPath:temp size:result.length];
    if (output) {
        [job setFileWithMetadata:output changes:changes];
    } else {
        [[NSFileManager defaultManager] removeItemAtURL:temp error:nil];
    }
}

@end
