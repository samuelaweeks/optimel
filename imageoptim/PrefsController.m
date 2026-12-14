//
//  PrefsController.m
//
//  Created by porneL on 24.wrz.07.
//

#import "PrefsController.h"
#import "ImageOptimController.h"
#import "Transformers.h"

@implementation PrefsController

- (instancetype)init {
    if ((self = [super initWithWindowNibName:@"PrefsController"])) {
        CeilFormatter *cf = [CeilFormatter new];
        [NSValueTransformer setValueTransformer:cf forName:@"CeilFormatter"];

        DisabledColor *dc = [DisabledColor new];
        [NSValueTransformer setValueTransformer:dc forName:@"DisabledColor"];
    }
    return self;
}

- (void)windowDidLoad {
    [super windowDidLoad];
    // Quality and optimization effort moved to the main window's sidebar,
    // where they can be changed while working. Preferences keeps the rest.
    while (self.tabs.numberOfTabViewItems > 1) {
        [self.tabs removeTabViewItem:[self.tabs tabViewItemAtIndex:1]];
    }
    // Metadata is chosen per category in the sidebar now.
    // Found by binding, since the box title is localised.
    for (NSView *view in [self.tabs tabViewItemAtIndex:0].view.subviews) {
        if (![view isKindOfClass:[NSBox class]]) continue;
        for (NSView *control in [(NSBox *)view contentView].subviews) {
            NSString *keyPath = [control infoForBinding:NSValueBinding][NSObservedKeyPathKey];
            if ([keyPath isEqualToString:@"values.JpegTranStripAll"]) {
                view.hidden = YES;
            }
        }
    }
}

- (IBAction)showLossySettings:(id)sender {
    [self showWindow:sender];
}

- (IBAction)showHelp:(id)sender {
    NSInteger tag = [sender tag];

    [[self window] setHidesOnDeactivate:NO];

    NSString *locBookName = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleHelpBookName"];
    NSString *anchors[] = { @"general", @"jpegoptim", @"optipng", @"optipng", @"pngcrush", @"zopfli" };
    NSString *anchor = @"main";

    if (tag >= 1 && tag <= 6) {
        anchor = anchors[tag - 1];
    }
    [[NSHelpManager sharedHelpManager] openHelpAnchor:anchor inBook:locBookName];
}

// This doesn't belong here :(
- (BOOL)svgSupported {
    NSFileManager *fm = [NSFileManager defaultManager];
    return [fm isExecutableFileAtPath:@"/usr/local/bin/node"] || [fm isExecutableFileAtPath:@"/opt/homebrew/bin/node"];
}
@end
