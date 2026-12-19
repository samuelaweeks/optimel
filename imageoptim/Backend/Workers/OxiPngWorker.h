//
//  OxiPngWorker.h
//
//  Created by porneL on 30.wrz.07.
//

@import Cocoa;
#import "CommandWorker.h"

@interface OxiPngWorker : CommandWorker {
    NSInteger optlevel;
    BOOL keepProfile;
    BOOL alpha;
    BOOL zopfli;
    NSInteger zopfliIterations;
    NSInteger timelimit;
}

/// Standard OxiPNG pass using its built-in libdeflate compressor.
- (instancetype)initWithLevel:(NSInteger)level keepColorProfile:(BOOL)aKeepProfile optimizeAlpha:(BOOL)anAlpha file:(Job *)aFile;

/// Slow, exhaustive pass using OxiPNG's Zopfli deflater. Replaces the
/// closed-source, x86_64-only PNGOUT binary that ImageOptim used to bundle.
- (instancetype)initZopfliWithLevel:(NSInteger)level keepColorProfile:(BOOL)aKeepProfile optimizeAlpha:(BOOL)anAlpha file:(Job *)aFile;
@end
