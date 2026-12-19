//
//  WebpWorker.h
//
//  Recompresses losslessly-compressed WebP images with a higher effort setting.
//

@import Cocoa;
#import "CommandWorker.h"

@class IOMetadataPolicy;

@interface WebpWorker : CommandWorker {
    NSInteger effort;
    NSString *metadata;
}

- (instancetype)initWithLevel:(NSInteger)level policy:(IOMetadataPolicy *)policy file:(Job *)aFile;
@end
