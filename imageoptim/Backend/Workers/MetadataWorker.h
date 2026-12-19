//
//  MetadataWorker.h
//  Optimel
//
//  Runs after every optimiser: strips whatever metadata the tools left, then
//  puts back the parts the user chose to keep (see MetadataFilter.h).
//

@import Foundation;
#import "Worker.h"

@class IOMetadataPolicy;

@interface MetadataWorker : Worker
- (instancetype)initWithPolicy:(IOMetadataPolicy *)policy file:(Job *)aJob;
@end
