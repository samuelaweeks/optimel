
#import <Foundation/Foundation.h>

@class Job, DirScanner;

NS_ASSUME_NONNULL_BEGIN
@interface JobQueue : NSObject

- (void)addJob:(Job *)f;
- (void)addDirScanner:(DirScanner *)d;
- (void)wait;
- (void)cleanup;
- (NSNumber *)queueCount;
@property (assign, atomic) BOOL isBusy;
/// Pausing lets running tools finish but starts nothing new until resumed.
@property (assign, nonatomic) BOOL paused;

- (nullable instancetype)initWithCPUs:(NSInteger)cpus dirs:(NSInteger)dirs files:(NSInteger)fileops defaults:(NSUserDefaults *)defaults;
@end
NS_ASSUME_NONNULL_END
