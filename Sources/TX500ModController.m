#import "TX500ModController.h"
#import "TX500ModEngine.h"
#import "TX500CATTest.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#pragma mark - Custom Stepper Rail View

@interface TX500ModStepRailView : NSView
@property(nonatomic) NSInteger completedMask; // bits 0..4
@property(nonatomic) NSInteger activeStep;    // 0..4
@end

@implementation TX500ModStepRailView

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect bounds = self.bounds;
    NSArray<NSString *> *steps = @[
        @"1. Connect",
        @"2. Read & Back Up",
        @"3. Choose Settings",
        @"4. Apply & Check",
        @"5. Save Changes"
    ];
    CGFloat count = (CGFloat)steps.count;
    CGFloat gap = 8.0;
    CGFloat pillW = floor((bounds.size.width - gap * (count - 1.0)) / count);
    CGFloat pillH = bounds.size.height - 4.0;

    for (NSInteger i = 0; i < (NSInteger)steps.count; i++) {
        NSRect pillRect = NSMakeRect(i * (pillW + gap), 2.0, pillW, pillH);
        BOOL done = (self.completedMask & (1 << i)) != 0;
        BOOL active = (self.activeStep == i) && !done;

        NSColor *bg = done ? [NSColor colorWithCalibratedRed:0.27 green:0.035 blue:0.055 alpha:1.0]
                           : (active ? [NSColor colorWithCalibratedRed:0.48 green:0.045 blue:0.075 alpha:1.0]
                                     : [NSColor colorWithCalibratedRed:0.075 green:0.065 blue:0.075 alpha:1.0]);
        NSColor *border = done ? [NSColor colorWithCalibratedRed:0.92 green:0.16 blue:0.24 alpha:0.92]
                               : (active ? [NSColor colorWithCalibratedRed:1.0 green:0.30 blue:0.36 alpha:1.0]
                                         : [NSColor colorWithCalibratedRed:0.48 green:0.19 blue:0.23 alpha:0.72]);
        NSColor *fg = done ? [NSColor colorWithCalibratedRed:1.0 green:0.68 blue:0.71 alpha:1.0]
                           : (active ? [NSColor whiteColor]
                                     : [NSColor colorWithCalibratedRed:0.86 green:0.81 blue:0.82 alpha:1.0]);

        NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:pillRect xRadius:7.0 yRadius:7.0];
        [bg setFill];
        [path fill];
        path.lineWidth = 1.0;
        [border setStroke];
        [path stroke];

        NSString *prefix = done ? @"✓ " : (active ? @"● " : @"");
        NSString *text = [prefix stringByAppendingString:steps[(NSUInteger)i]];
        NSDictionary *attrs = @{
            NSFontAttributeName: [NSFont systemFontOfSize:10.5 weight:(done || active) ? NSFontWeightSemibold : NSFontWeightMedium],
            NSForegroundColorAttributeName: fg
        };
        NSSize sz = [text sizeWithAttributes:attrs];
        NSPoint pt = NSMakePoint(NSMidX(pillRect) - sz.width * 0.5, NSMidY(pillRect) - sz.height * 0.5);
        [text drawAtPoint:pt withAttributes:attrs];
    }
}

@end

#pragma mark - Custom Spectrum Bar Canvas

static void TX500DrawBandEdge(CGFloat x, CGFloat y, CGFloat height, NSColor *color) {
    NSBezierPath *edge = [NSBezierPath bezierPath];
    [edge moveToPoint:NSMakePoint(x, y)];
    [edge lineToPoint:NSMakePoint(x, y + height)];
    edge.lineWidth = 1.6;
    [color setStroke];
    [edge stroke];

    NSBezierPath *caps = [NSBezierPath bezierPath];
    [caps moveToPoint:NSMakePoint(x - 2.0, y)];
    [caps lineToPoint:NSMakePoint(x + 2.0, y)];
    [caps moveToPoint:NSMakePoint(x - 2.0, y + height)];
    [caps lineToPoint:NSMakePoint(x + 2.0, y + height)];
    caps.lineWidth = 1.2;
    [caps stroke];
}

@interface TX500ModSpectrumView : NSView
@property(nonatomic, copy) NSArray<TX500ModBandSlot *> *slots;
@property(nonatomic) NSInteger selectedSlotIndex;
@property(nonatomic, copy, nullable) void (^onSelectSlot)(NSInteger slotIndex);
@end

@implementation TX500ModSpectrumView

- (CGFloat)xForFrequencyHz:(double)hz width:(CGFloat)w padLeft:(CGFloat)padL padRight:(CGFloat)padR {
    double clamped = MAX(500000.0, MIN(56000000.0, hz));
    // Smooth power-0.42 compression gives generous spacing across both HF (1.8-29.7 MHz) and 6m (50-54 MHz).
    double minP = pow(500000.0, 0.42);
    double maxP = pow(56000000.0, 0.42);
    double norm = (pow(clamped, 0.42) - minP) / (maxP - minP);
    return padL + (CGFloat)norm * (w - padL - padR);
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = self.bounds;

    // Deep instrument glass background
    NSBezierPath *frame = [NSBezierPath bezierPathWithRoundedRect:b xRadius:10.0 yRadius:10.0];
    NSGradient *bgGrad = [[NSGradient alloc] initWithColors:@[
        [NSColor colorWithCalibratedRed:0.055 green:0.045 blue:0.052 alpha:1.0],
        [NSColor colorWithCalibratedRed:0.12 green:0.055 blue:0.068 alpha:1.0]
    ]];
    [bgGrad drawInBezierPath:frame angle:90.0];
    [[NSColor colorWithCalibratedRed:0.72 green:0.18 blue:0.24 alpha:0.72] setStroke];
    frame.lineWidth = 1.0;
    [frame stroke];

    CGFloat padL = 14.0, padR = 14.0;
    CGFloat trackY = 26.0, trackH = 26.0;
    NSRect trackRect = NSMakeRect(padL, trackY, b.size.width - padL - padR, trackH);
    NSBezierPath *trackPath = [NSBezierPath bezierPathWithRoundedRect:trackRect xRadius:5.0 yRadius:5.0];
    [[NSColor colorWithCalibratedRed:0.018 green:0.016 blue:0.020 alpha:1.0] setFill];
    [trackPath fill];

    // Grid ticks at key frequencies
    struct { double hz; const char *lbl; } ticks[] = {
        {   500000.0, "0.5" }, {  1800000.0, "1.8" }, {  3500000.0, "3.5" },
        {  5300000.0, "5.3" }, {  7000000.0, "7" },   { 10100000.0, "10" },
        { 14000000.0, "14" },  { 18100000.0, "18" },  { 21000000.0, "21" },
        { 24900000.0, "24.9" },{ 28000000.0, "28" },  { 50000000.0, "50" },
        { 56000000.0, "56 MHz" }
    };
    NSDictionary *tickAttrs = @{
        NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:9.0 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: [NSColor colorWithCalibratedRed:0.82 green:0.72 blue:0.74 alpha:0.92]
    };
    for (size_t i = 0; i < sizeof(ticks) / sizeof(ticks[0]); i++) {
        CGFloat x = [self xForFrequencyHz:ticks[i].hz width:b.size.width padLeft:padL padRight:padR];
        [[NSColor colorWithCalibratedRed:0.82 green:0.24 blue:0.30 alpha:0.20] setStroke];
        NSBezierPath *grid = [NSBezierPath bezierPath];
        [grid moveToPoint:NSMakePoint(x, trackY)];
        [grid lineToPoint:NSMakePoint(x, trackY + trackH)];
        grid.lineWidth = 1.0;
        [grid stroke];

        NSString *lbl = @(ticks[i].lbl);
        NSSize sz = [lbl sizeWithAttributes:tickAttrs];
        CGFloat tx = MAX(4.0, MIN(b.size.width - sz.width - 4.0, x - sz.width * 0.5));
        [lbl drawAtPoint:NSMakePoint(tx, 7.0) withAttributes:tickAttrs];
    }

    // Draw Band[11] Wide-TX overlay first (background ribbon)
    if (self.slots.count > 11 && self.slots[11].isEnabled) {
        TX500ModBandSlot *wide = self.slots[11];
        CGFloat x0 = [self xForFrequencyHz:wide.lowHz width:b.size.width padLeft:padL padRight:padR];
        CGFloat x1 = [self xForFrequencyHz:wide.highHz width:b.size.width padLeft:padL padRight:padR];
        NSRect wideRect = NSMakeRect(x0, trackY + 2.0, MAX(0.0, x1 - x0), trackH - 4.0);
        NSBezierPath *widePath = [NSBezierPath bezierPathWithRect:wideRect];
        [[NSColor colorWithCalibratedRed:0.95 green:0.12 blue:0.20 alpha:0.36] setFill];
        [widePath fill];
        [[NSColor colorWithCalibratedRed:1.0 green:0.31 blue:0.37 alpha:0.95] setStroke];
        widePath.lineWidth = (self.selectedSlotIndex == 11) ? 2.0 : 1.0;
        [widePath stroke];
        TX500DrawBandEdge(x0, trackY + 2.0, trackH - 4.0, [NSColor colorWithCalibratedRed:1.0 green:0.94 blue:0.95 alpha:1.0]);
        TX500DrawBandEdge(x1, trackY + 2.0, trackH - 4.0, [NSColor colorWithCalibratedRed:1.0 green:0.62 blue:0.67 alpha:1.0]);
    }

    // Draw LPF-matched slots (Band[0..10]) foreground bars
    NSDictionary *badgeAttrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:9.5 weight:NSFontWeightBold],
        NSForegroundColorAttributeName: [NSColor colorWithCalibratedRed:1.0 green:0.87 blue:0.89 alpha:0.96]
    };
    for (NSUInteger i = 0; i < MIN((NSUInteger)11, self.slots.count); i++) {
        TX500ModBandSlot *slot = self.slots[i];
        if (!slot.isEnabled) continue;
        CGFloat x0 = [self xForFrequencyHz:slot.lowHz width:b.size.width padLeft:padL padRight:padR];
        CGFloat x1 = [self xForFrequencyHz:slot.highHz width:b.size.width padLeft:padL padRight:padR];
        CGFloat barW = MAX(0.0, x1 - x0);
        NSRect r = NSMakeRect(x0, trackY + 4.0, barW, trackH - 8.0);
        NSBezierPath *p = [NSBezierPath bezierPathWithRect:r];

        BOOL selected = ((NSInteger)i == self.selectedSlotIndex);
        NSColor *fill = slot.modifiedFromBaseline
            ? [NSColor colorWithCalibratedRed:1.0 green:0.55 blue:0.61 alpha:(selected ? 1.0 : 0.92)]
            : [NSColor colorWithCalibratedRed:0.96 green:0.16 blue:0.25 alpha:(selected ? 1.0 : 0.88)];
        [fill setFill];
        [p fill];
        if (selected) {
            [[NSColor whiteColor] setStroke];
            p.lineWidth = 1.6;
            [p stroke];
        }
        TX500DrawBandEdge(x0, trackY + 2.0, trackH - 4.0, [NSColor colorWithCalibratedRed:1.0 green:0.96 blue:0.96 alpha:1.0]);
        TX500DrawBandEdge(x1, trackY + 2.0, trackH - 4.0, [NSColor colorWithCalibratedRed:1.0 green:0.62 blue:0.67 alpha:1.0]);
    }

    // Header legend inside spectrum bar
    NSString *legend = (self.slots.count > 11 && self.slots[11].isEnabled)
        ? @"TX COVERAGE   ·   WHITE EDGE = START   ·   PALE RED EDGE = END   ·   WIDE RANGE"
        : @"TX COVERAGE   ·   WHITE EDGE = START   ·   PALE RED EDGE = END";
    [legend drawAtPoint:NSMakePoint(padL, b.size.height - 19.0) withAttributes:badgeAttrs];
}

- (void)mouseDown:(NSEvent *)event {
    if (!self.onSelectSlot || !self.slots.count) return;
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    CGFloat padL = 14.0, padR = 14.0;
    NSInteger best = -1;
    CGFloat bestDist = 20.0;
    for (NSUInteger i = 0; i < MIN((NSUInteger)11, self.slots.count); i++) {
        TX500ModBandSlot *slot = self.slots[i];
        if (!slot.isEnabled) continue;
        CGFloat x0 = [self xForFrequencyHz:slot.lowHz width:self.bounds.size.width padLeft:padL padRight:padR];
        CGFloat x1 = [self xForFrequencyHz:slot.highHz width:self.bounds.size.width padLeft:padL padRight:padR];
        CGFloat center = 0.5 * (x0 + x1);
        CGFloat dist = fabs(pt.x - center);
        if (pt.x >= x0 - 4.0 && pt.x <= x1 + 4.0) {
            best = (NSInteger)i;
            break;
        }
        if (dist < bestDist) {
            bestDist = dist;
            best = (NSInteger)i;
        }
    }
    if (best < 0 && self.slots.count > 11 && self.slots[11].isEnabled) best = 11;
    if (best >= 0) {
        self.selectedSlotIndex = best;
        self.needsDisplay = YES;
        self.onSelectSlot(best);
    }
}

@end

#pragma mark - TX500ModController

@interface TX500ModController ()
@property(nonatomic, strong, readwrite) NSView *view;
@property(nonatomic, readwrite) BOOL busy;
@property(nonatomic) BOOL hasPorts;

@property(nonatomic, strong) TX500ModStepRailView *stepRail;
@property(nonatomic, strong) TX500ModSpectrumView *spectrumView;

@property(nonatomic, strong) NSTextField *identityPill;
@property(nonatomic, strong) NSTextField *unlockPill;
@property(nonatomic, strong) NSTextField *calibrationPill;
@property(nonatomic, strong) NSTextField *backupLabel;
@property(nonatomic, strong) NSTextField *diffSummaryLabel;
@property(nonatomic, strong) NSTextField *warningBanner;

@property(nonatomic, strong) NSSegmentedControl *presetControl;
@property(nonatomic, strong) NSPopUpButton *setTXPinPopup;
@property(nonatomic, strong) NSButton *showAuxCheck;
@property(nonatomic, strong) NSButton *safetyAckCheck;
@property(nonatomic, strong) NSButton *rebootAfterFlashCheck;

@property(nonatomic, strong) NSTableView *bandTable;
@property(nonatomic, strong) NSProgressIndicator *progressBar;
@property(nonatomic, strong) NSTextField *statusLabel;

@property(nonatomic, strong) NSButton *readUnlockBtn;
@property(nonatomic, strong) NSButton *demoBtn;
@property(nonatomic, strong) NSButton *exportBackupBtn;
@property(nonatomic, strong) NSButton *restoreBackupBtn;
@property(nonatomic, strong) NSButton *writeVerifyBtn;
@property(nonatomic, strong) NSButton *commitFlashBtn;
@property(nonatomic, strong) NSButton *cancelBtn;

@property(nonatomic, copy, nullable) NSData *baselineNVMData;
@property(nonatomic, strong, nullable) TX500ModNVMState *baselineState;
@property(nonatomic, strong) NSMutableArray<TX500ModBandSlot *> *editedSlots;
@property(nonatomic) uint8_t editedRegion;
@property(nonatomic) uint8_t editedPinMode;
@property(nonatomic, copy, nullable) NSString *connectedModelID;
@property(nonatomic, copy, nullable) NSString *connectedRawIDReply;
@property(nonatomic) NSUInteger bandBaseOffset;
@property(nonatomic, copy, nullable) NSString *lastAutoBackupPath;
@property(nonatomic) BOOL ramMatchesStaged;
@property(nonatomic) BOOL flashCommitted;
@property(nonatomic, strong, nullable) Lab599Cancellation *cancelToken;

@end

@implementation TX500ModController

- (instancetype)init {
    if ((self = [super init])) {
        _editedSlots = [NSMutableArray array];
        [self buildUI];
        [self loadSyntheticPreviewState:NO];
    }
    return self;
}

- (void)buildUI {
    self.view = [NSView new];
    self.view.translatesAutoresizingMaskIntoConstraints = NO;

    // 1. Top Step Pipeline Rail
    self.stepRail = [[TX500ModStepRailView alloc] initWithFrame:NSMakeRect(0, 0, 640, 28)];
    self.stepRail.translatesAutoresizingMaskIntoConstraints = NO;
    [self.stepRail.heightAnchor constraintEqualToConstant:28].active = YES;

    // 2. Hardware Telemetry & Service Lock Header Card
    NSBox *headerCard = [NSBox new];
    headerCard.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    headerCard.titlePosition = NSNoTitle;
    headerCard.boxType = NSBoxCustom;
    headerCard.cornerRadius = 8.0;
    headerCard.borderWidth = 1.0;
    headerCard.borderColor = [NSColor colorWithCalibratedRed:0.74 green:0.18 blue:0.25 alpha:0.78];
    headerCard.fillColor = [NSColor colorWithCalibratedRed:0.065 green:0.052 blue:0.060 alpha:1.0];
    headerCard.translatesAutoresizingMaskIntoConstraints = NO;

    self.identityPill = [NSTextField labelWithString:@"RADIO: NOT CONNECTED"];
    self.identityPill.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightBold];
    self.identityPill.textColor = [NSColor colorWithCalibratedWhite:0.85 alpha:1.0];

    self.unlockPill = [NSTextField labelWithString:@"● SET LOCKED"];
    self.unlockPill.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightHeavy];
    self.unlockPill.textColor = [NSColor colorWithCalibratedRed:1.0 green:0.34 blue:0.40 alpha:1.0];

    self.calibrationPill = [NSTextField labelWithString:@"Radio settings are protected"];
    self.calibrationPill.font = [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium];
    self.calibrationPill.textColor = [NSColor colorWithCalibratedRed:1.0 green:0.68 blue:0.72 alpha:1.0];

    self.backupLabel = [NSTextField labelWithString:@"Backup will be created before changes are applied"];
    self.backupLabel.font = [NSFont systemFontOfSize:10.5 weight:NSFontWeightRegular];
    self.backupLabel.textColor = [NSColor colorWithCalibratedRed:0.88 green:0.82 blue:0.83 alpha:1.0];
    self.backupLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;

    self.demoBtn = [NSButton buttonWithTitle:@"Try a Safe Preview" target:self action:@selector(demoButtonClicked:)];
    self.demoBtn.controlSize = NSControlSizeSmall;
    self.demoBtn.toolTip = @"Explore a sample setup without connecting to or changing a radio.";

    self.exportBackupBtn = [NSButton buttonWithTitle:@"Save Backup…" target:self action:@selector(exportBackup:)];
    self.exportBackupBtn.controlSize = NSControlSizeSmall;

    self.restoreBackupBtn = [NSButton buttonWithTitle:@"Load Backup…" target:self action:@selector(importBackup:)];
    self.restoreBackupBtn.controlSize = NSControlSizeSmall;

    NSView *topSpacer = [NSView new];
    topSpacer.translatesAutoresizingMaskIntoConstraints = NO;
    [topSpacer setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

    NSStackView *pillsRow = [NSStackView stackViewWithViews:@[
        self.identityPill, self.unlockPill, topSpacer, self.demoBtn, self.exportBackupBtn, self.restoreBackupBtn
    ]];
    pillsRow.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    pillsRow.alignment = NSLayoutAttributeCenterY;
    pillsRow.spacing = 8;

    NSView *subSpacer = [NSView new];
    subSpacer.translatesAutoresizingMaskIntoConstraints = NO;
    [subSpacer setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

    NSStackView *calRow = [NSStackView stackViewWithViews:@[self.calibrationPill, subSpacer, self.backupLabel]];
    calRow.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    calRow.alignment = NSLayoutAttributeCenterY;
    calRow.spacing = 10;

    NSStackView *headerInner = [NSStackView stackViewWithViews:@[pillsRow, calRow]];
    headerInner.translatesAutoresizingMaskIntoConstraints = NO;
    headerInner.orientation = NSUserInterfaceLayoutOrientationVertical;
    headerInner.alignment = NSLayoutAttributeLeading;
    headerInner.spacing = 5;
    [headerCard.contentView addSubview:headerInner];
    [NSLayoutConstraint activateConstraints:@[
        [headerInner.topAnchor constraintEqualToAnchor:headerCard.contentView.topAnchor constant:8],
        [headerInner.bottomAnchor constraintEqualToAnchor:headerCard.contentView.bottomAnchor constant:-8],
        [headerInner.leadingAnchor constraintEqualToAnchor:headerCard.contentView.leadingAnchor constant:12],
        [headerInner.trailingAnchor constraintEqualToAnchor:headerCard.contentView.trailingAnchor constant:-12],
        [pillsRow.widthAnchor constraintEqualToAnchor:headerInner.widthAnchor],
        [calRow.widthAnchor constraintEqualToAnchor:headerInner.widthAnchor]
    ]];

    // 3. Spectrum Coverage Visualizer
    self.spectrumView = [[TX500ModSpectrumView alloc] initWithFrame:NSMakeRect(0, 0, 640, 74)];
    self.spectrumView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.spectrumView.heightAnchor constraintEqualToConstant:74].active = YES;
    __weak typeof(self) weakSelf = self;
    self.spectrumView.onSelectSlot = ^(NSInteger slotIndex) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (slotIndex >= 0 && slotIndex < strongSelf.bandTable.numberOfRows) {
            [strongSelf.bandTable selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)slotIndex] byExtendingSelection:NO];
            [strongSelf.bandTable scrollRowToVisible:slotIndex];
        }
    };

    // 4. Presets & Region Controls Row
    NSTextField *presetLbl = [NSTextField labelWithString:@"Preset:"];
    presetLbl.font = [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];

    self.presetControl = [NSSegmentedControl segmentedControlWithLabels:@[
        @"Wide Range", @"Extended HF", @"Region 1", @"Region 2", @"Region 3"
    ] trackingMode:NSSegmentSwitchTrackingMomentary target:self action:@selector(applyPresetClicked:)];
    self.presetControl.controlSize = NSControlSizeSmall;
    self.presetControl.toolTip = @"Choose the coverage profile that matches your operating region. Wide Range needs extra filtering and a dummy load before use.";

    NSTextField *pinLbl = [NSTextField labelWithString:@"Region lock:"];
    pinLbl.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    self.setTXPinPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self.setTXPinPopup addItemsWithTitles:@[@"HW Pin 0 (Menu)", @"HW Pin 1 (Locked)", @"HW Pin 2 (Locked)", @"HW Pin 3 (Locked)"]];
    self.setTXPinPopup.controlSize = NSControlSizeSmall;
    self.setTXPinPopup.enabled = NO;
    self.setTXPinPopup.toolTip = @"Hardware SetTX pin state (PD0/PD2) read from the radio and preserved automatically so boot verification never resets your mod.";

    self.showAuxCheck = [NSButton checkboxWithTitle:@"Additional bands" target:self action:@selector(auxToggleChanged:)];
    self.showAuxCheck.controlSize = NSControlSizeSmall;

    NSView *presetSpacer = [NSView new];
    presetSpacer.translatesAutoresizingMaskIntoConstraints = NO;
    [presetSpacer setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

    NSStackView *presetRow = [NSStackView stackViewWithViews:@[
        presetLbl, self.presetControl, pinLbl, self.setTXPinPopup, presetSpacer, self.showAuxCheck
    ]];
    presetRow.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    presetRow.alignment = NSLayoutAttributeCenterY;
    presetRow.spacing = 8;

    // 5. Band Limits Table
    NSScrollView *tableScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    tableScroll.translatesAutoresizingMaskIntoConstraints = NO;
    tableScroll.hasVerticalScroller = YES;
    tableScroll.borderType = NSBezelBorder;
    [tableScroll.heightAnchor constraintEqualToConstant:274].active = YES;

    self.bandTable = [[NSTableView alloc] initWithFrame:NSZeroRect];
    self.bandTable.dataSource = self;
    self.bandTable.delegate = self;
    self.bandTable.rowHeight = 22.0;
    self.bandTable.usesAlternatingRowBackgroundColors = YES;

    struct { NSString *ident; NSString *title; CGFloat w; } cols[] = {
        { @"slot",   @"#",            36.0 },
        { @"name",   @"Band Slot",   148.0 },
        { @"lpf",    @"Filter",    170.0 },
        { @"low",    @"TX Start (MHz)", 98.0 },
        { @"high",   @"TX End (MHz)",   98.0 },
        { @"state",  @"Status",      110.0 },
    };
    for (size_t i = 0; i < sizeof(cols) / sizeof(cols[0]); i++) {
        NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:cols[i].ident];
        col.title = cols[i].title;
        col.width = cols[i].w;
        [self.bandTable addTableColumn:col];
    }
    tableScroll.documentView = self.bandTable;

    // 6. Safety Warning Card (Amber LPF=7 / Dummy Load Notice)
    NSBox *safetyBox = [NSBox new];
    safetyBox.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    safetyBox.titlePosition = NSNoTitle;
    safetyBox.boxType = NSBoxCustom;
    safetyBox.cornerRadius = 7.0;
    safetyBox.borderWidth = 1.0;
    safetyBox.borderColor = [NSColor colorWithCalibratedRed:1.0 green:0.22 blue:0.31 alpha:0.84];
    safetyBox.fillColor = [NSColor colorWithCalibratedRed:0.22 green:0.045 blue:0.060 alpha:0.96];
    safetyBox.translatesAutoresizingMaskIntoConstraints = NO;

    self.warningBanner = [NSTextField wrappingLabelWithString:@"Wide-range transmit settings can bypass the radio’s normal harmonic filtering below 50 MHz. Before applying them, connect a 50 Ω dummy load and a suitable external low-pass filter. Do not transmit into an antenna until the setup has been checked."];
    self.warningBanner.font = [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium];
    self.warningBanner.textColor = [NSColor colorWithCalibratedRed:1.0 green:0.80 blue:0.82 alpha:1.0];

    self.safetyAckCheck = [NSButton checkboxWithTitle:@"I have connected a 50 Ω dummy load and the required external filter" target:self action:@selector(ackChanged:)];
    self.safetyAckCheck.controlSize = NSControlSizeSmall;

    self.rebootAfterFlashCheck = [NSButton checkboxWithTitle:@"Restart the radio after saving" target:nil action:NULL];
    self.rebootAfterFlashCheck.controlSize = NSControlSizeSmall;
    self.rebootAfterFlashCheck.state = NSControlStateValueOff;

    NSStackView *safetyInner = [NSStackView stackViewWithViews:@[self.warningBanner, self.safetyAckCheck, self.rebootAfterFlashCheck]];
    safetyInner.translatesAutoresizingMaskIntoConstraints = NO;
    safetyInner.orientation = NSUserInterfaceLayoutOrientationVertical;
    safetyInner.alignment = NSLayoutAttributeLeading;
    safetyInner.spacing = 4;
    [safetyBox.contentView addSubview:safetyInner];
    [NSLayoutConstraint activateConstraints:@[
        [safetyInner.topAnchor constraintEqualToAnchor:safetyBox.contentView.topAnchor constant:7],
        [safetyInner.bottomAnchor constraintEqualToAnchor:safetyBox.contentView.bottomAnchor constant:-7],
        [safetyInner.leadingAnchor constraintEqualToAnchor:safetyBox.contentView.leadingAnchor constant:10],
        [safetyInner.trailingAnchor constraintEqualToAnchor:safetyBox.contentView.trailingAnchor constant:-10],
        [self.warningBanner.widthAnchor constraintEqualToAnchor:safetyInner.widthAnchor]
    ]];

    // 7. Action Bar & Progress
    self.diffSummaryLabel = [NSTextField labelWithString:@"No radio snapshot loaded yet."];
    self.diffSummaryLabel.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
    self.diffSummaryLabel.textColor = [NSColor secondaryLabelColor];

    self.progressBar = [[NSProgressIndicator alloc] initWithFrame:NSZeroRect];
    self.progressBar.indeterminate = NO;
    self.progressBar.minValue = 0.0;
    self.progressBar.maxValue = 1.0;
    self.progressBar.style = NSProgressIndicatorStyleBar;
    self.progressBar.hidden = YES;

    self.statusLabel = [NSTextField labelWithString:@"Step 1 of 5 · Connect the radio, then read its current settings and create a backup."];
    self.statusLabel.font = [NSFont systemFontOfSize:11 weight:NSFontWeightRegular];
    self.statusLabel.textColor = [NSColor secondaryLabelColor];

    self.readUnlockBtn = [NSButton buttonWithTitle:@"2. Read Radio & Back Up" target:self action:@selector(readAndUnlockClicked:)];
    self.readUnlockBtn.bezelStyle = NSBezelStyleRounded;

    self.writeVerifyBtn = [NSButton buttonWithTitle:@"4. Apply & Check" target:self action:@selector(writeVerifyClicked:)];
    self.writeVerifyBtn.bezelStyle = NSBezelStyleRounded;

    self.commitFlashBtn = [NSButton buttonWithTitle:@"5. Save Changes" target:self action:@selector(commitFlashClicked:)];
    self.commitFlashBtn.bezelStyle = NSBezelStyleRounded;
    if (@available(macOS 11.0, *)) {
        self.commitFlashBtn.hasDestructiveAction = NO;
    }

    self.cancelBtn = [NSButton buttonWithTitle:@"Stop" target:self action:@selector(cancelClicked:)];
    self.cancelBtn.bezelStyle = NSBezelStyleRounded;
    self.cancelBtn.hidden = YES;

    NSView *actSpacer = [NSView new];
    actSpacer.translatesAutoresizingMaskIntoConstraints = NO;
    [actSpacer setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

    NSStackView *actionBar = [NSStackView stackViewWithViews:@[
        self.readUnlockBtn, self.writeVerifyBtn, self.commitFlashBtn, self.cancelBtn, actSpacer, self.diffSummaryLabel
    ]];
    actionBar.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    actionBar.alignment = NSLayoutAttributeCenterY;
    actionBar.spacing = 8;

    NSStackView *master = [NSStackView stackViewWithViews:@[
        self.stepRail, headerCard, self.spectrumView, presetRow, tableScroll, safetyBox, actionBar, self.progressBar, self.statusLabel
    ]];
    master.translatesAutoresizingMaskIntoConstraints = NO;
    master.orientation = NSUserInterfaceLayoutOrientationVertical;
    master.alignment = NSLayoutAttributeLeading;
    master.spacing = 9;
    [self.view addSubview:master];

    [NSLayoutConstraint activateConstraints:@[
        [master.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [master.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [master.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [master.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [self.stepRail.widthAnchor constraintEqualToAnchor:master.widthAnchor],
        [headerCard.widthAnchor constraintEqualToAnchor:master.widthAnchor],
        [self.spectrumView.widthAnchor constraintEqualToAnchor:master.widthAnchor],
        [presetRow.widthAnchor constraintEqualToAnchor:master.widthAnchor],
        [tableScroll.widthAnchor constraintEqualToAnchor:master.widthAnchor],
        [safetyBox.widthAnchor constraintEqualToAnchor:master.widthAnchor],
        [actionBar.widthAnchor constraintEqualToAnchor:master.widthAnchor],
        [self.progressBar.widthAnchor constraintEqualToAnchor:master.widthAnchor],
        [self.statusLabel.widthAnchor constraintEqualToAnchor:master.widthAnchor]
    ]];
}

#pragma mark - Helpers & State Refresh

- (void)loadSyntheticPreviewState:(BOOL)withLog {
    NSMutableData *demo = [NSMutableData dataWithLength:1024];
    uint8_t *b = demo.mutableBytes;
    b[0] = 0x00; b[1] = 0x01;
    // Corr Volt = 775, PWR scale = 453, MIC scale = 1000
    b[2] = 0x07; b[3] = 0x03;
    b[1016] = 0xC5; b[1017] = 0x01;
    b[1018] = 0xE8; b[1019] = 0x03;

    uint8_t region = 1;
    NSArray<TX500ModBandSlot *> *slots = [TX500ModEngine bandSlotsForPreset:TX500ModPresetRegion1ITU setTXRegionOut:&region];
    NSData *populated = [TX500ModEngine dataApplyingBandSlots:slots setTXRegion:region setTXPinMode:0 toBaseNVMData:demo error:nil];

    self.connectedRawIDReply = nil;
    self.bandBaseOffset = 60;
    self.connectedModelID = @"Offline Preview (Region 1 Sample)";
    [self applyBaselineNVMData:populated autoBackupPath:nil];
    self.stepRail.completedMask = 0;
    self.stepRail.activeStep = 0;
    self.stepRail.needsDisplay = YES;
    self.unlockPill.stringValue = @"● PREVIEW / READ-ONLY";
    self.unlockPill.textColor = [NSColor colorWithCalibratedRed:1.0 green:0.35 blue:0.42 alpha:1.0];
    if (withLog && self.logHandler) {
        self.logHandler(@"[Radio Mod] Loaded offline 1024-byte Region 1 NVM preview snapshot.");
    }
}

- (void)applyBaselineNVMData:(NSData *)data autoBackupPath:(nullable NSString *)backupPath {
    NSError *err = nil;
    NSUInteger resolvedBase = [TX500ModEngine bandBaseOffsetForModelID:self.connectedRawIDReply nvmData:data];
    self.bandBaseOffset = resolvedBase;
    TX500ModNVMState *parsed = resolvedBase > 0
        ? [TX500ModEngine parseUnlockedNVMData:data bandBaseOffset:resolvedBase error:&err]
        : [TX500ModEngine parseUnlockedNVMData:data error:&err];
    if (!parsed) {
        self.baselineNVMData = data;
        self.baselineState = nil;
        self.lastAutoBackupPath = backupPath;
        self.statusLabel.stringValue = err.localizedDescription ?: @"Could not verify band table layout for this radio model (Backup preserved).";
        [self refreshUIState];
        return;
    }

    self.baselineNVMData = data;
    self.baselineState = parsed;
    self.lastAutoBackupPath = backupPath;
    self.ramMatchesStaged = NO;
    self.flashCommitted = NO;

    self.editedRegion = parsed.setTXRegion;
    self.editedPinMode = parsed.setTXPinMode;
    self.editedSlots = [[NSMutableArray alloc] initWithArray:parsed.bandSlots copyItems:YES];

    [self.setTXPinPopup selectItemAtIndex:MIN(3, (NSInteger)self.editedPinMode)];
    [self refreshUIState];
}

- (nullable NSData *)stagedNVMData:(NSError **)error {
    if (!self.baselineNVMData) return nil;
    NSUInteger base = self.bandBaseOffset > 0 ? self.bandBaseOffset : 60;
    return [TX500ModEngine dataApplyingBandSlots:self.editedSlots
                                     setTXRegion:self.editedRegion
                                  bandBaseOffset:base
                                   toBaseNVMData:self.baselineNVMData
                                           error:error];
}

- (void)refreshUIState {
    if (!self.baselineState) return;

    for (NSUInteger i = 0; i < self.editedSlots.count && i < self.baselineState.bandSlots.count; i++) {
        TX500ModBandSlot *ed = self.editedSlots[i];
        TX500ModBandSlot *orig = self.baselineState.bandSlots[i];
        ed.modifiedFromBaseline = (ed.lowHz != orig.lowHz || ed.highHz != orig.highHz);
    }

    self.identityPill.stringValue = [NSString stringWithFormat:@"RADIO: %@", self.connectedModelID ?: @"Connected"];
    self.calibrationPill.stringValue = @"Calibration and power settings stay unchanged";

    if (self.lastAutoBackupPath.length) {
        self.backupLabel.stringValue = @"Backup saved automatically ✓";
        self.backupLabel.toolTip = self.lastAutoBackupPath;
        self.backupLabel.textColor = [NSColor colorWithCalibratedRed:0.35 green:0.92 blue:0.70 alpha:1.0];
    } else {
        self.backupLabel.stringValue = @"A backup is created before changes are applied";
        self.backupLabel.textColor = [NSColor colorWithCalibratedWhite:0.70 alpha:1.0];
    }

    NSError *stageErr = nil;
    NSData *staged = [self stagedNVMData:&stageErr];
    NSArray<NSNumber *> *diffs = (staged && self.baselineNVMData)
        ? [TX500ModEngine changedByteOffsetsFromData:self.baselineNVMData toData:staged]
        : @[];

    BOOL wideStaged = (self.editedSlots.count > 11 && self.editedSlots[11].usesWideHarmonicBypass);
    BOOL wideBelow50 = wideStaged && self.editedSlots[11].lowHz < 50000000.0;
    if (!wideBelow50) self.safetyAckCheck.state = NSControlStateValueOff;
    self.warningBanner.hidden = !wideBelow50;
    self.safetyAckCheck.hidden = !wideBelow50;
    if (stageErr) {
        self.diffSummaryLabel.stringValue = stageErr.localizedDescription;
        self.diffSummaryLabel.textColor = [NSColor systemRedColor];
    } else if (diffs.count == 0) {
        self.diffSummaryLabel.stringValue = @"No changes to apply";
        self.diffSummaryLabel.textColor = [NSColor secondaryLabelColor];
    } else {
        self.diffSummaryLabel.stringValue = wideBelow50
            ? @"Settings ready · extra RF safety setup required"
            : @"Settings ready to review";
        self.diffSummaryLabel.textColor = [NSColor colorWithCalibratedRed:0.88 green:0.16 blue:0.24 alpha:1.0];
    }

    BOOL isLiveConnected = self.baselineState.headerMagicValid &&
                           self.baselineState.bandTableVerified &&
                           self.bandBaseOffset > 0 &&
                           ![self.connectedRawIDReply isEqualToString:@"ID502;"] &&
                           ![self.connectedModelID hasPrefix:@"Offline"];
    self.readUnlockBtn.enabled = !self.busy && self.hasPorts;
    self.exportBackupBtn.enabled = !self.busy && (self.baselineNVMData != nil);
    self.restoreBackupBtn.enabled = !self.busy;
    self.demoBtn.enabled = !self.busy;
    BOOL ackOK = !wideBelow50 || (self.safetyAckCheck.state == NSControlStateValueOn);
    self.writeVerifyBtn.enabled = !self.busy && isLiveConnected && self.hasPorts && self.lastAutoBackupPath.length > 0 && !stageErr && diffs.count > 0 && ackOK;
    self.commitFlashBtn.enabled = !self.busy && isLiveConnected && self.hasPorts && self.ramMatchesStaged && !self.flashCommitted;
    self.cancelBtn.hidden = !self.busy;

    self.spectrumView.slots = self.editedSlots;
    self.spectrumView.needsDisplay = YES;
    [self.bandTable reloadData];
}

- (void)setPortsAvailable:(BOOL)hasPorts {
    self.hasPorts = hasPorts;
    [self refreshUIState];
}

- (void)setBusyState:(BOOL)busy {
    self.busy = busy;
    if (self.busyStateChangedHandler) self.busyStateChangedHandler(busy);
    [self refreshUIState];
}

#pragma mark - Actions

- (void)demoButtonClicked:(id)sender {
    (void)sender;
    if (self.busy) return;
    [self loadSyntheticPreviewState:YES];
    self.statusLabel.stringValue = @"Preview only · Explore the example settings safely. No radio is changed.";
}

- (void)applyPresetClicked:(NSSegmentedControl *)sender {
    NSInteger seg = sender.selectedSegment;
    TX500ModPreset preset = TX500ModPresetRegion1ITU;
    if (seg == 0) preset = TX500ModPresetWideTXRegion0;
    else if (seg == 1) preset = TX500ModPresetSafeHFMatched;
    else if (seg == 2) preset = TX500ModPresetRegion1ITU;
    else if (seg == 3) preset = TX500ModPresetRegion2ITU;
    else if (seg == 4) preset = TX500ModPresetRegion3ITU;

    uint8_t region = 1;
    NSArray<TX500ModBandSlot *> *slots = [TX500ModEngine bandSlotsForPreset:preset setTXRegionOut:&region];
    self.editedRegion = region;
    self.editedSlots = [slots mutableCopy];
    self.ramMatchesStaged = NO;
    if (self.stepRail.completedMask & (1 << 1)) {
        self.stepRail.completedMask |= (1 << 2);
        self.stepRail.activeStep = 3;
        self.stepRail.needsDisplay = YES;
    }
    [self refreshUIState];
    if (self.baselineNVMData && ![self.connectedModelID hasPrefix:@"Offline"]) {
        self.statusLabel.stringValue = @"Step 4 of 5 · Profile selected. Review the coverage and safety note before applying.";
    }
}

- (void)pinModeChanged:(id)sender {
    (void)sender;
    self.editedPinMode = (uint8_t)MAX(0, MIN(3, self.setTXPinPopup.indexOfSelectedItem));
    self.ramMatchesStaged = NO;
    [self refreshUIState];
}

- (void)auxToggleChanged:(id)sender {
    (void)sender;
    [self.bandTable reloadData];
}

- (void)ackChanged:(id)sender {
    (void)sender;
    [self refreshUIState];
}

- (void)exportBackup:(id)sender {
    (void)sender;
    if (!self.baselineNVMData) return;
    NSSavePanel *panel = [NSSavePanel savePanel];
    panel.allowedContentTypes = @[[UTType typeWithFilenameExtension:@"nvm1024" conformingToType:UTTypeData]];
    panel.nameFieldStringValue = @"TX500-Settings-Backup.nvm1024";
    [panel beginSheetModalForWindow:self.view.window completionHandler:^(NSModalResponse result) {
        if (result != NSModalResponseOK || !panel.URL) return;
        NSError *err = nil;
        if ([self.baselineNVMData writeToURL:panel.URL options:NSDataWritingAtomic error:&err]) {
            self.lastAutoBackupPath = panel.URL.path;
            [self refreshUIState];
            self.statusLabel.stringValue = @"Backup saved successfully.";
        } else {
            self.statusLabel.stringValue = err.localizedDescription ?: @"Export failed.";
        }
    }];
}

- (void)importBackup:(id)sender {
    (void)sender;
    if (self.busy) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.allowedContentTypes = @[[UTType typeWithFilenameExtension:@"nvm1024" conformingToType:UTTypeData], UTTypeData];
    panel.allowsMultipleSelection = NO;
    [panel beginSheetModalForWindow:self.view.window completionHandler:^(NSModalResponse result) {
        if (result != NSModalResponseOK || !panel.URL) return;
        NSError *err = nil;
        NSData *data = [NSData dataWithContentsOfURL:panel.URL options:0 error:&err];
        TX500ModNVMState *parsed = data ? [TX500ModEngine parseUnlockedNVMData:data error:&err] : nil;
        if (!parsed) {
            NSAlert *a = [NSAlert new];
            a.alertStyle = NSAlertStyleWarning;
            a.messageText = @"This backup can’t be loaded";
            a.informativeText = @"Choose a valid settings backup created for a TX-500 radio.";
            [a runModal];
            return;
        }
        // Apply restored band + region table onto current live radio baseline (if connected), or inspect offline
        if (self.baselineState && ![self.connectedModelID hasPrefix:@"Offline"]) {
            self.editedRegion = parsed.setTXRegion;
            self.editedPinMode = parsed.setTXPinMode;
            self.editedSlots = [[NSMutableArray alloc] initWithArray:parsed.bandSlots copyItems:YES];
            [self.setTXPinPopup selectItemAtIndex:MIN(3, (NSInteger)self.editedPinMode)];
            self.ramMatchesStaged = NO;
            [self refreshUIState];
            self.statusLabel.stringValue = @"Backup loaded. Review the selected settings, then choose Apply & Check.";
        } else {
            self.connectedModelID = [NSString stringWithFormat:@"Loaded File (%@)", panel.URL.lastPathComponent];
            [self applyBaselineNVMData:data autoBackupPath:panel.URL.path];
            self.unlockPill.stringValue = @"● BACKUP LOADED";
            self.unlockPill.textColor = [NSColor colorWithCalibratedRed:1.0 green:0.35 blue:0.42 alpha:1.0];
        }
    }];
}

- (void)readAndUnlockClicked:(id)sender {
    (void)sender;
    NSString *port = self.selectedPortProvider ? self.selectedPortProvider() : nil;
    if (self.busy || !port.length) return;

    self.cancelToken = [Lab599Cancellation new];
    [self setBusyState:YES];
    self.progressBar.hidden = NO;
    self.progressBar.doubleValue = 0.0;
    self.stepRail.completedMask = 1 << 0;
    self.stepRail.activeStep = 1;
    self.stepRail.needsDisplay = YES;
    self.statusLabel.stringValue = @"Step 2 of 5 · Reading the radio and creating a backup…";

    __weak typeof(self) weakSelf = self;
    Lab599Cancellation *token = self.cancelToken;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *modelID = nil;
        NSString *challenge = nil;
        NSError *err = nil;
        NSData *nvm = [TX500ModEngine unlockAndReadNVMOnPort:port
                                                 modelIDOut:&modelID
                                               challengeOut:&challenge
                                               cancellation:token
                                                   progress:^(NSString *stage, NSUInteger done, NSUInteger total) {
            dispatch_async(dispatch_get_main_queue(), ^{
                weakSelf.statusLabel.stringValue = @"Step 2 of 5 · Reading the radio and creating a backup…";
                weakSelf.progressBar.doubleValue = total > 0 ? (double)done / (double)total : 0.0;
                if (done > 0) {
                    weakSelf.stepRail.completedMask = (1 << 0);
                    weakSelf.stepRail.activeStep = 1;
                    weakSelf.stepRail.needsDisplay = YES;
                }
            });
        } error:&err];

        NSString *backupPath = nil;
        if (nvm) {
            NSString *pretty = TXModelNameForIDReply(modelID) ?: modelID;
            backupPath = [TX500ModEngine saveAutomaticBackupData:nvm modelLabel:pretty error:nil];
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            strongSelf.progressBar.hidden = YES;
            if (nvm) {
                strongSelf.connectedRawIDReply = modelID;
                strongSelf.connectedModelID = TXModelNameForIDReply(modelID) ?: (modelID ?: @"Lab599 Radio");
                NSUInteger detectedBase = [TX500ModEngine bandBaseOffsetForModelID:modelID nvmData:nvm];
                strongSelf.bandBaseOffset = detectedBase;
                BOOL supportedForMod = (detectedBase == 52 || detectedBase == 60) && ![modelID isEqualToString:@"ID502;"];
                strongSelf.unlockPill.stringValue = supportedForMod ? @"● READY" : @"● BACKUP ONLY (UNSUPPORTED MODEL)";
                strongSelf.unlockPill.textColor = supportedForMod
                    ? [NSColor colorWithCalibratedRed:1.0 green:0.55 blue:0.61 alpha:1.0]
                    : [NSColor systemOrangeColor];
                BOOL backupSaved = backupPath.length > 0;
                strongSelf.stepRail.completedMask = backupSaved ? ((1 << 0) | (1 << 1)) : (1 << 0);
                strongSelf.stepRail.activeStep = backupSaved ? 2 : 1;
                strongSelf.stepRail.needsDisplay = YES;
                [strongSelf applyBaselineNVMData:nvm autoBackupPath:backupPath];
                if (!supportedForMod) {
                    strongSelf.statusLabel.stringValue = @"1024-byte backup saved, but TX-band modification is disabled for this radio variant (e.g. ALTAI channelized OS or unverified table layout).";
                } else {
                    strongSelf.statusLabel.stringValue = backupSaved
                        ? [NSString stringWithFormat:@"Step 3 of 5 · Layout +%lu verified. Review coverage, then choose a profile.", (unsigned long)detectedBase]
                        : @"The radio was read, but its backup could not be saved. Save a backup before applying any changes.";
                }
                if (strongSelf.logHandler) {
                    strongSelf.logHandler([NSString stringWithFormat:@"[Radio Mod] Unlocked %@ (challenge %@). Full 1024B NVM backed up to %@",
                                           strongSelf.connectedModelID, challenge ?: @"", backupPath ?: @"memory"]);
                }
            } else {
                NSString *detail = err.localizedDescription.length ? err.localizedDescription : @"Check the connection, CAT Protocol (LAB599, 9600 baud), and radio power.";
                strongSelf.statusLabel.stringValue = [NSString stringWithFormat:@"Could not read the radio: %@", detail];
                if (strongSelf.logHandler) {
                    strongSelf.logHandler([NSString stringWithFormat:@"[Radio Mod Error] %@", detail]);
                }
            }
            [strongSelf setBusyState:NO];
        });
    });
}

- (void)writeVerifyClicked:(id)sender {
    (void)sender;
    NSString *port = self.selectedPortProvider ? self.selectedPortProvider() : nil;
    if (self.busy || !port.length || !self.baselineNVMData) return;
    if (!self.lastAutoBackupPath.length) {
        self.statusLabel.stringValue = @"Save a backup before applying changes.";
        return;
    }

    NSError *stageErr = nil;
    NSData *target = [self stagedNVMData:&stageErr];
    if (!target) {
        self.statusLabel.stringValue = stageErr.localizedDescription ?: @"Invalid band settings.";
        return;
    }

    NSArray<NSNumber *> *diffs = [TX500ModEngine changedByteOffsetsFromData:self.baselineNVMData toData:target];
    if (!diffs.count) return;

    NSAlert *confirm = [NSAlert new];
    confirm.alertStyle = NSAlertStyleInformational;
    confirm.messageText = @"Apply these transmit settings?";
    confirm.informativeText = [NSString stringWithFormat:
        @"Your selected coverage settings will be applied and checked. Calibration and power settings will stay unchanged.\n\n"
        @"A backup has been saved. Keep the radio powered and connected until the check finishes."];
    [confirm addButtonWithTitle:@"Apply & Check"];
    [confirm addButtonWithTitle:@"Cancel"];
    if ([confirm runModal] != NSAlertFirstButtonReturn) return;

    self.cancelToken = [Lab599Cancellation new];
    [self setBusyState:YES];
    self.progressBar.hidden = NO;
    self.progressBar.doubleValue = 0.0;

    NSData *baseline = [self.baselineNVMData copy];
    NSUInteger bandBase = self.bandBaseOffset > 0 ? self.bandBaseOffset : 60;
    __weak typeof(self) weakSelf = self;
    Lab599Cancellation *token = self.cancelToken;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *err = nil;
        BOOL ok = [TX500ModEngine writeAndVerifyModifiedNVMOnPort:port
                                                     baselineData:baseline
                                                       targetData:target
                                                   bandBaseOffset:bandBase
                                         allowFullNonMagicRestore:NO
                                                    commitToFlash:NO
                                                rebootAfterCommit:NO
                                                     cancellation:token
                                                         progress:^(NSString *stage, NSUInteger done, NSUInteger total) {
            dispatch_async(dispatch_get_main_queue(), ^{
                weakSelf.statusLabel.stringValue = @"Step 4 of 5 · Applying your settings and checking the result…";
                weakSelf.progressBar.doubleValue = total > 0 ? (double)done / (double)total : 1.0;
            });
        } error:&err];

        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            strongSelf.progressBar.hidden = YES;
            if (ok) {
                [strongSelf applyBaselineNVMData:target autoBackupPath:strongSelf.lastAutoBackupPath];
                strongSelf.ramMatchesStaged = YES;
                strongSelf.stepRail.completedMask = (1 << 0) | (1 << 1) | (1 << 2) | (1 << 3);
                strongSelf.stepRail.activeStep = 4;
                strongSelf.stepRail.needsDisplay = YES;
                strongSelf.statusLabel.stringValue = @"Step 4 complete · Settings checked. Review them, then choose Save Changes to keep them.";
                if (strongSelf.logHandler) {
                    strongSelf.logHandler([NSString stringWithFormat:@"[Radio Mod] RAM write & XL readback verified (%lu bytes).", (unsigned long)diffs.count]);
                }
            } else {
                NSString *detail = err.localizedDescription.length ? err.localizedDescription : @"Apply and check failed.";
                strongSelf.statusLabel.stringValue = [NSString stringWithFormat:@"Apply failed: %@ Keep the radio powered and connected.", detail];
                if (strongSelf.logHandler) strongSelf.logHandler([NSString stringWithFormat:@"[Radio Mod Error] %@", detail]);
            }
            [strongSelf setBusyState:NO];
        });
    });
}

- (void)commitFlashClicked:(id)sender {
    (void)sender;
    NSString *port = self.selectedPortProvider ? self.selectedPortProvider() : nil;
    if (self.busy || !port.length || !self.baselineNVMData) return;

    BOOL reboot = (self.rebootAfterFlashCheck.state == NSControlStateValueOn);
    NSAlert *confirm = [NSAlert new];
    confirm.alertStyle = NSAlertStyleWarning;
    confirm.messageText = @"Save these settings permanently?";
    confirm.informativeText = reboot
        ? @"The checked settings will be saved to the radio, then the radio will restart. Keep power and the cable connected until it is ready again."
        : @"The checked settings will be saved to the radio. Keep power and the cable connected until the operation finishes.";
    [confirm addButtonWithTitle:@"Save Changes"];
    [confirm addButtonWithTitle:@"Cancel"];
    if ([confirm runModal] != NSAlertFirstButtonReturn) return;

    self.cancelToken = [Lab599Cancellation new];
    [self setBusyState:YES];
    self.statusLabel.stringValue = @"Step 5 of 5 · Saving your checked settings…";

    NSData *nvm = [self.baselineNVMData copy];
    NSUInteger bandBase = self.bandBaseOffset > 0 ? self.bandBaseOffset : 60;
    __weak typeof(self) weakSelf = self;
    Lab599Cancellation *token = self.cancelToken;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *err = nil;
        BOOL ok = [TX500ModEngine writeAndVerifyModifiedNVMOnPort:port
                                                     baselineData:nvm
                                                       targetData:nvm
                                                   bandBaseOffset:bandBase
                                         allowFullNonMagicRestore:NO
                                                    commitToFlash:YES
                                                rebootAfterCommit:reboot
                                                     cancellation:token
                                                         progress:nil
                                                            error:&err];
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            if (ok) {
                strongSelf.flashCommitted = YES;
                strongSelf.stepRail.completedMask = 0x1F;
                strongSelf.stepRail.activeStep = 4;
                strongSelf.stepRail.needsDisplay = YES;
                strongSelf.statusLabel.stringValue = reboot
                    ? @"Done · Settings saved. The radio is restarting; wait until it is ready before disconnecting."
                    : @"Done · Settings saved. They will take effect after the radio restarts.";
                if (strongSelf.logHandler) {
                    strongSelf.logHandler(@"[Radio Mod] NVM committed to Flash Sector 1 (ZS000000000001;) successfully.");
                }
            } else {
                NSString *detail = err.localizedDescription.length ? err.localizedDescription : @"Save failed.";
                strongSelf.statusLabel.stringValue = [NSString stringWithFormat:@"Save failed: %@ Keep the radio powered and connected.", detail];
                if (strongSelf.logHandler) strongSelf.logHandler([NSString stringWithFormat:@"[Radio Mod Error] %@", detail]);
            }
            [strongSelf setBusyState:NO];
        });
    });
}

- (void)cancelClicked:(id)sender {
    (void)sender;
    self.cancelToken.cancelled = YES;
    self.statusLabel.stringValue = @"Cancelling operation…";
}

#pragma mark - NSTableViewDataSource & Delegate

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    (void)tableView;
    BOOL showAux = (self.showAuxCheck.state == NSControlStateValueOn);
    NSUInteger maxCount = showAux ? 16 : 12;
    return (NSInteger)MIN(maxCount, self.editedSlots.count);
}

- (nullable NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(nullable NSTableColumn *)tableColumn row:(NSInteger)row {
    if (!tableColumn || row < 0 || (NSUInteger)row >= self.editedSlots.count) return nil;
    TX500ModBandSlot *slot = self.editedSlots[(NSUInteger)row];
    NSString *ident = tableColumn.identifier;

    NSTableCellView *cell = [tableView makeViewWithIdentifier:ident owner:self];
    if (!cell) {
        cell = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, tableColumn.width, 20)];
        cell.identifier = ident;
        NSTextField *tf = [NSTextField labelWithString:@""];
        tf.translatesAutoresizingMaskIntoConstraints = NO;
        tf.lineBreakMode = NSLineBreakByTruncatingTail;
        cell.textField = tf;
        [cell addSubview:tf];
        [NSLayoutConstraint activateConstraints:@[
            [tf.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:4],
            [tf.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-4],
            [tf.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor]
        ]];
    }

    NSTextField *tf = cell.textField;
    BOOL editableFreq = ([ident isEqualToString:@"low"] || [ident isEqualToString:@"high"]) && !self.busy;
    tf.editable = editableFreq;
    tf.selectable = YES;
    tf.bordered = NO;
    tf.drawsBackground = NO;
    tf.target = editableFreq ? self : nil;
    tf.action = editableFreq ? @selector(tableFrequencyEdited:) : NULL;
    tf.tag = row * 2 + ([ident isEqualToString:@"high"] ? 1 : 0);

    if ([ident isEqualToString:@"slot"]) {
        tf.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
        tf.textColor = [NSColor secondaryLabelColor];
        tf.stringValue = [NSString stringWithFormat:@"%ld", (long)slot.slotIndex];
    } else if ([ident isEqualToString:@"name"]) {
        tf.font = [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
        tf.textColor = slot.isEnabled ? [NSColor labelColor] : [NSColor tertiaryLabelColor];
        tf.stringValue = slot.slotName ?: @"";
    } else if ([ident isEqualToString:@"lpf"]) {
        tf.font = [NSFont systemFontOfSize:10.5 weight:NSFontWeightRegular];
        tf.textColor = slot.usesWideHarmonicBypass ? [NSColor systemOrangeColor] : [NSColor secondaryLabelColor];
        tf.stringValue = slot.usesWideHarmonicBypass ? @"External filter required" : @"Standard filter";
    } else if ([ident isEqualToString:@"low"]) {
        tf.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
        tf.textColor = slot.modifiedFromBaseline ? [NSColor systemCyanColor] : (slot.isEnabled ? [NSColor labelColor] : [NSColor tertiaryLabelColor]);
        tf.stringValue = slot.isEnabled ? [NSString stringWithFormat:@"%.4f", slot.lowHz / 1e6] : @"0.0000";
    } else if ([ident isEqualToString:@"high"]) {
        tf.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
        tf.textColor = slot.modifiedFromBaseline ? [NSColor systemCyanColor] : (slot.isEnabled ? [NSColor labelColor] : [NSColor tertiaryLabelColor]);
        tf.stringValue = slot.isEnabled ? [NSString stringWithFormat:@"%.4f", slot.highHz / 1e6] : @"0.0000";
    } else if ([ident isEqualToString:@"state"]) {
        tf.font = [NSFont systemFontOfSize:10.5 weight:NSFontWeightBold];
        if (slot.modifiedFromBaseline) {
            tf.stringValue = slot.usesWideHarmonicBypass ? @"Review safety" : @"Changed";
            tf.textColor = slot.usesWideHarmonicBypass ? [NSColor systemOrangeColor] : [NSColor systemCyanColor];
        } else if (!slot.isEnabled) {
            tf.stringValue = @"Disabled";
            tf.textColor = [NSColor tertiaryLabelColor];
        } else {
            tf.stringValue = slot.usesWideHarmonicBypass ? @"Wide range" : @"Active";
            tf.textColor = slot.usesWideHarmonicBypass ? [NSColor systemOrangeColor] : [NSColor systemGreenColor];
        }
    }
    return cell;
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    (void)notification;
    self.spectrumView.selectedSlotIndex = self.bandTable.selectedRow;
    self.spectrumView.needsDisplay = YES;
}

- (void)tableFrequencyEdited:(NSTextField *)sender {
    NSInteger row = sender.tag / 2;
    BOOL isHigh = (sender.tag % 2) == 1;
    if (row < 0 || (NSUInteger)row >= self.editedSlots.count) return;

    double mhz = MAX(0.0, MIN(60.0, sender.doubleValue));
    uint32_t hz = (uint32_t)llround(mhz * 1000000.0);
    TX500ModBandSlot *slot = self.editedSlots[(NSUInteger)row];
    if (isHigh) slot.highHz = hz;
    else slot.lowHz = hz;

    self.ramMatchesStaged = NO;
    [self refreshUIState];
}

@end

@implementation NSColor (TX500ModHelpers)
@end
