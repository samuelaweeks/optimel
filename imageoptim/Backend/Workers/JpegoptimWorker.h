//
//  JpegoptimWorker.h
//
//  Created by porneL on 7.paź.07.
//

@import Cocoa;
#import "CommandWorker.h"

@interface JpegoptimWorker : CommandWorker {
    NSInteger maxquality;
    NSInteger fileSizeOptimized;
}

- (instancetype)initWithDefaults:(NSUserDefaults *)defaults file:(Job *)aFile;
@end
