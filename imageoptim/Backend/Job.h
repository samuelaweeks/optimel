//
//  File.h
//
//  Created by porneL on 8.wrz.07.
//

@import Cocoa;
#import "Workers/Worker.h"

@class ResultsDb, File, TempFile, OutputBatch, OutputSettings;

NS_ASSUME_NONNULL_BEGIN
@interface Job : NSObject {
    NSURL *filePath;
    NSString *displayName;

    NSString *bestToolName;
    NSMutableDictionary *bestTools;

    NSString *statusImageName;
    NSString *statusText;
    NSInteger statusOrder;

    NSMutableArray *workers;
    NSMutableDictionary *workersPreviousResults;

    NSOperationQueue *fileIOQueue;
    ResultsDb *db;
    uint32_t settingsHash[4];
    uint32_t inputFileHash[4];

    BOOL stopping, lossyConverted;
}

- (BOOL)isBusy;
- (BOOL)isStoppable;
- (BOOL)isOptimized;

- (BOOL)stop;
- (BOOL)revert;

- (NSURL *)previewItemURL;
- (NSString *)previewItemTitle;

@property (readonly) BOOL canRevert;
@property (readonly) BOOL isDone, isFailed;

- (void)enqueueWorkersInCPUQueue:(NSOperationQueue *)queue fileIOQueue:(NSOperationQueue *)fileIOQueue serialQueue:(dispatch_queue_t)serialQueue defaults:(NSUserDefaults *)defaults;

- (BOOL)setFileOptimized:(nullable TempFile *)f toolName:(NSString *)s;

/// The metadata pass's result. Replaces the current best file even if it is
/// bigger (it may have put back metadata the tools stripped).
- (void)setFileWithMetadata:(TempFile *)f changes:(NSUInteger)changes;
/// IOMetadataChanges from the last run's metadata pass.
@property (assign) NSUInteger metadataChanges;

- (nullable instancetype)initWithFilePath:(NSURL *)aPath resultsDatabase:(nullable ResultsDb *)aDb;
- (void)updateStatusOfWorker:(nullable Worker *)currentWorker running:(BOOL)started;

- (void)setFilePath:(NSURL *)s;

/// Where this file's output should go (which dropped folder it came from,
/// and any folder chosen for its batch). Set before enqueueing.
@property (strong, nullable) OutputBatch *batch;
/// The output preferences in effect for the current/last run.
@property (readonly, nullable) OutputSettings *outputSettings;
/// The file the last successful run wrote. In "replace" mode this is the
/// original's path; otherwise a separate file, and the original is untouched.
@property (readonly, nullable) NSURL *outputPath;
/// In "replace" mode, delete the replaced original instead of moving it to
/// the Trash. For callers that work on their own private copy (the share
/// extension), never for the user's files.
@property (assign) BOOL discardsReplacedOriginal;

@property (readonly, nullable) File *initialInput, *unoptimizedInput, *wipInput, *savedOutput, *revertFile;
@property (readonly, copy) NSString *fileName;

@property (strong, nullable) NSString *statusText, *bestToolName;
@property (strong) NSString *displayName;
@property (strong, nonatomic) NSURL *filePath;
@property (strong) NSString *statusImageName;
@property (readonly, nonatomic) NSNumber *byteSizeOriginal;
@property (readonly, nonatomic) NSNumber *byteSizeOptimized;
@property (readonly, nonatomic) NSNumber *percentOptimized;
@property (assign, readonly) NSInteger statusOrder;
@property (strong, readonly) NSMutableDictionary *workersPreviousResults;

- (void)setStatus:(NSString *)name order:(NSInteger)order text:(NSString *)text;
- (void)setError:(NSString *)text;
- (void)cleanup;

- (void)doEnqueueWorkersInCPUQueue:(NSOperationQueue *)queue serialQueue:(dispatch_queue_t)serialQueue defaults:(NSUserDefaults *)defaults;
@end
NS_ASSUME_NONNULL_END
