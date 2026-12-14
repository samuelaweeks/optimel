//
//  PrefsController.m
//
//  Created by porneL on 24.wrz.07.
//

#import "PrefsController.h"
#import "ImageOptimController.h"
#import "Transformers.h"
#import "Optimel-Swift.h"
#import "Backend/NodeLocator.h"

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
    // The nib's tabs are replaced by a SwiftUI form. Quality, effort, output
    // and metadata live in the main window's sidebar.
    NSViewController *content = [InspectorFactory makePreferences];
    self.window.contentViewController = content;
    self.window.title = NSLocalizedString(@"Optimel Settings", @"window title");
    [self.window setContentSize:NSMakeSize(480, 640)];
    [self.window center];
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
    return IONodePath() != nil;
}
@end
