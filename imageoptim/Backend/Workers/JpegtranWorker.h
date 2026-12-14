//
//  JpegoptimWorker.h
//
//  Created by porneL on 7.paź.07.
//

@import Cocoa;
#import "CommandWorker.h"

@interface JpegtranWorker : CommandWorker {
}

- (instancetype)initWithDefaults:(NSUserDefaults *)defaults file:(Job *)aFile;
@end
