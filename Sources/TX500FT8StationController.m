#import "TX500Filter.h"
#import "TX500PSKReporter.h"
//
//  TX500FT8StationController.m
//  Lab599 Utility
//
//  Complete FT8 Digital Workstation & Autonomous QSO Studio Controller
//

#import "TX500FT8StationController.h"
#import "TX500FT8Frequency.h"
#import "TX500ModeLabels.h"
#import "TX500LogbookManager.h"
#import "TX500WorldMapView.h"
#import "TX500TimeDiscipline.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <math.h>

static NSString * const kCQReplyAlertEnabled = @"TX500_FT8_CQReplyAlertEnabled";
static NSString * const kQSOCompleteAlertEnabled = @"TX500_FT8_QSOCompleteAlertEnabled";
static NSString * const kCQReplyAlertTone = @"TX500_FT8_CQReplyAlertTone";
static NSString * const kQSOCompleteAlertTone = @"TX500_FT8_QSOCompleteAlertTone";
static NSString * const kAlertOutputUID = @"TX500_FT8_AlertOutputUID";
static NSString * const kAlertVolume = @"TX500_FT8_AlertVolume";

static void TX500AppendBE16(NSMutableData *data, uint16_t value) {
    uint8_t bytes[] = {(uint8_t)(value >> 8), (uint8_t)value};
    [data appendBytes:bytes length:sizeof(bytes)];
}

static void TX500AppendBE32(NSMutableData *data, uint32_t value) {
    uint8_t bytes[] = {(uint8_t)(value >> 24), (uint8_t)(value >> 16),
                       (uint8_t)(value >> 8), (uint8_t)value};
    [data appendBytes:bytes length:sizeof(bytes)];
}

// Small original chimes, synthesized as 44.1 kHz AIFF.  Their audio never
// enters the FT8 transmitter's CoreAudio output queue.
static NSData *TX500AlertChimeData(NSInteger kind) {
    static const double frequencies[4][5] = {
        {880, 1174.66, 1567.98, 0, 0},       // Signal Spark
        {523.25, 783.99, 1046.50, 0, 0},     // Orbit Ping
        {523.25, 659.25, 783.99, 1046.50, 0},// Victory Fanfare
        {392, 523.25, 659.25, 783.99, 1046.50} // Pixel Win
    };
    static const double durations[4][5] = {
        {0.12, 0.13, 0.27, 0, 0},
        {0.19, 0.15, 0.27, 0, 0},
        {0.13, 0.13, 0.14, 0.36, 0},
        {0.09, 0.09, 0.09, 0.10, 0.28}
    };
    kind = MAX(0, MIN(3, kind));
    const double sampleRate = 44100.0;
    NSUInteger noteCount = kind == 3 ? 5 : (kind == 2 ? 4 : 3);
    NSUInteger frameCount = 0;
    for (NSUInteger n = 0; n < noteCount; n++) frameCount += (NSUInteger)llround(durations[kind][n] * sampleRate);
    NSUInteger pcmBytes = frameCount * 2;
    uint8_t *pcm = calloc(pcmBytes, 1);
    if (!pcm) return nil;
    NSUInteger cursor = 0;
    for (NSUInteger n = 0; n < noteCount; n++) {
        NSUInteger frames = (NSUInteger)llround(durations[kind][n] * sampleRate);
        double phase = 0;
        for (NSUInteger i = 0; i < frames; i++) {
            double t = (double)i / sampleRate;
            double progress = (double)i / (double)MAX((NSUInteger)1, frames);
            double attack = MIN(1.0, t / 0.012);
            double release = MIN(1.0, (double)(frames - i) / (sampleRate * 0.065));
            double envelope = attack * release * (0.88 - 0.20 * progress);
            double sweep = kind == 1 ? (0.86 + 0.14 * progress) : 1.0;
            phase += 2.0 * M_PI * frequencies[kind][n] * sweep / sampleRate;
            double fundamental = sin(phase);
            double shimmer = 0.18 * sin(2.0 * phase) + (kind == 3 ? 0.10 * sin(3.0 * phase) : 0);
            double harmony = (kind == 2 && n == 3) ? 0.24 * sin(phase * 1.5) : 0;
            double value = 0.42 * envelope * (fundamental + shimmer + harmony);
            int16_t sample = (int16_t)lrint(MAX(-1.0, MIN(1.0, value)) * 32767.0);
            pcm[cursor * 2] = (uint8_t)((uint16_t)sample >> 8);
            pcm[cursor * 2 + 1] = (uint8_t)sample;
            cursor++;
        }
    }

    NSMutableData *aiff = [NSMutableData dataWithCapacity:54 + pcmBytes];
    [aiff appendBytes:"FORM" length:4];
    TX500AppendBE32(aiff, (uint32_t)(46 + pcmBytes));
    [aiff appendBytes:"AIFFCOMM" length:8];
    TX500AppendBE32(aiff, 18);
    TX500AppendBE16(aiff, 1);
    TX500AppendBE32(aiff, (uint32_t)frameCount);
    TX500AppendBE16(aiff, 16);
    const uint8_t sampleRateExtended[] = {0x40, 0x0e, 0xac, 0x44, 0, 0, 0, 0, 0, 0};
    [aiff appendBytes:sampleRateExtended length:sizeof(sampleRateExtended)];
    [aiff appendBytes:"SSND" length:4];
    TX500AppendBE32(aiff, (uint32_t)(8 + pcmBytes));
    TX500AppendBE32(aiff, 0);
    TX500AppendBE32(aiff, 0);
    [aiff appendBytes:pcm length:pcmBytes];
    free(pcm);
    return aiff;
}

static NSString * const kColTime     = @"colTime";
static NSString * const kColSNR      = @"colSNR";
static NSString * const kColDT       = @"colDT";
static NSString * const kColFreq     = @"colFreq";
static NSString * const kColMsg      = @"colMsg";
static NSString * const kColCountry  = @"colCountry";
static NSString * const kColGrid     = @"colGrid";
static NSString * const kColDistance = @"colDistance";

// FT8 Band Presets
static struct {
    const char *band;
    uint64_t freqHz;
} kFT8Presets[] = {
    {"160m",  1840000},
    {"80m",   3573000},
    {"40m",   7074000},
    {"30m",  10136000},
    {"20m",  14074000},
    {"17m",  18100000},
    {"15m",  21074000},
    {"12m",  24915000},
    {"10m",  28074000},
    {"6m",   50313000},
    {NULL, 0}
};

// FT4 Band Presets (Standard Contest & Operational Dial Frequencies)
static struct {
    const char *band;
    uint64_t freqHz;
} kFT4Presets[] = {
    {"80m",   3575000},
    {"40m",   7047500},
    {"30m",  10140000},
    {"20m",  14080000},
    {"17m",  18104000},
    {"15m",  21140000},
    {"12m",  24919000},
    {"10m",  28180000},
    {"6m",   50318000},
    {NULL, 0}
};

static NSInteger TX500ThreeDigitCATValue(NSString *reply, NSString *prefix) {
    if (![reply hasPrefix:prefix] || reply.length < prefix.length + 4 || ![reply hasSuffix:@";"]) return NSNotFound;
    NSString *digits = [reply substringWithRange:NSMakeRange(prefix.length, 3)];
    if ([digits rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location != NSNotFound) return NSNotFound;
    return digits.integerValue;
}

static NSString * const kFT8CustomBandTitle = @"Custom…";

@interface TX500FT8SlotProgressView : NSView
@property (nonatomic, assign) double slotSecond;
@property (nonatomic, assign) NSInteger parity;
@property (nonatomic, assign) BOOL isTransmitting;
@property (nonatomic, assign) BOOL isFT4;
@end

@implementation TX500FT8SlotProgressView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        self.wantsLayer = YES;
        self.layer.cornerRadius = 4.0;
        self.layer.masksToBounds = YES;
    }
    return self;
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect bounds = self.bounds;

    // Track Background - light track in Light Mode
    [[NSColor colorWithCalibratedWhite:0.92 alpha:1.0] setFill];
    NSRectFill(bounds);

    double slotTotal = self.isFT4 ? 7.5 : 15.0;
    double txTime = self.isFT4 ? 5.04 : 14.5;
    double decTime = self.isFT4 ? 5.8 : 13.5;

    // Progress bar fill
    double fraction = fmin(1.0, fmax(0.0, self.slotSecond / slotTotal));
    NSRect fillRect = NSMakeRect(0, 0, bounds.size.width * fraction, bounds.size.height);

    NSColor *barColor;
    if (self.isTransmitting) {
        barColor = [NSColor colorWithCalibratedRed:0.88 green:0.20 blue:0.20 alpha:0.90]; // Alert Red
    } else if (self.slotSecond >= decTime) {
        barColor = [NSColor colorWithCalibratedRed:0.92 green:0.65 blue:0.10 alpha:0.92]; // Amber Gold
    } else {
        barColor = [NSColor colorWithCalibratedRed:0.12 green:0.68 blue:0.38 alpha:0.88]; // Tactical Emerald RX
    }

    [barColor setFill];
    NSRectFill(fillRect);

    // Boundary marker at TX end and Decode start
    CGFloat txEnd = (txTime / slotTotal) * bounds.size.width;
    [[NSColor separatorColor] setStroke];
    [NSBezierPath strokeLineFromPoint:NSMakePoint(txEnd, 0) toPoint:NSMakePoint(txEnd, bounds.size.height)];

    CGFloat decStart = (decTime / slotTotal) * bounds.size.width;
    [[NSColor colorWithCalibratedRed:0.85 green:0.55 blue:0.08 alpha:0.85] setStroke];
    [NSBezierPath strokeLineFromPoint:NSMakePoint(decStart, 0) toPoint:NSMakePoint(decStart, bounds.size.height)];

    // Inner bezel border
    [[NSColor separatorColor] setStroke];
    NSBezierPath *borderPath = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(bounds, 0.5, 0.5) xRadius:4.0 yRadius:4.0];
    borderPath.lineWidth = 1.0;
    [borderPath stroke];

    // Center text label with high contrast
    NSString *phaseStr = self.isTransmitting ? @"TX" : (self.slotSecond >= decTime ? @"DECODING" : @"RX");
    NSString *parityStr;
    if (self.isFT4) {
        parityStr = (self.parity == 0) ? @"EVEN (:00,:15,:30,:45)" : @"ODD (:07.5,:22.5,...)";
    } else {
        parityStr = (self.parity == 0) ? @"EVEN (:00/:30)" : @"ODD (:15/:45)";
    }
    NSString *text = [NSString stringWithFormat:@"%@ · %@ · %.1fs / %.1fs · %@",
                      self.isFT4 ? @"FT4" : @"FT8", phaseStr, self.slotSecond, slotTotal, parityStr];

    NSShadow *textShadow = [NSShadow new];
    textShadow.shadowColor = [NSColor colorWithCalibratedWhite:0.0 alpha:0.85];
    textShadow.shadowBlurRadius = 2.0;
    textShadow.shadowOffset = NSMakeSize(0, -1);
    NSDictionary *attrs = @{
        NSFontAttributeName: [NSFont monospacedSystemFontOfSize:10.5 weight:NSFontWeightBold],
        NSForegroundColorAttributeName: NSColor.whiteColor,
        NSStrokeColorAttributeName: [NSColor colorWithCalibratedWhite:0.0 alpha:0.85],
        NSStrokeWidthAttributeName: @(-2.2),
        NSShadowAttributeName: textShadow
    };

    NSSize sz = [text sizeWithAttributes:attrs];
    NSRect capsule = NSMakeRect((bounds.size.width - sz.width) / 2.0 - 10.0,
                                (bounds.size.height - sz.height) / 2.0 - 2.0,
                                sz.width + 20.0, sz.height + 4.0);
    NSBezierPath *glass = [NSBezierPath bezierPathWithRoundedRect:capsule xRadius:capsule.size.height / 2.0 yRadius:capsule.size.height / 2.0];
    [[NSColor colorWithCalibratedWhite:0.02 alpha:0.56] setFill];
    [glass fill];
    [[NSColor colorWithCalibratedWhite:1.0 alpha:0.24] setStroke];
    glass.lineWidth = 0.75;
    [glass stroke];
    [text drawAtPoint:NSMakePoint((bounds.size.width - sz.width) / 2.0,
                                  (bounds.size.height - sz.height) / 2.0)
        withAttributes:attrs];
}

@end

@interface TX500AudioLevelMeterView : NSView
@property (nonatomic, assign) float levelDb;
@end

@implementation TX500AudioLevelMeterView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _levelDb = -60.0f;
        self.wantsLayer = YES;
        self.layer.cornerRadius = 4.0;
        self.layer.masksToBounds = YES;
    }
    return self;
}

- (void)setLevelDb:(float)levelDb {
    _levelDb = fmaxf(-60.0f, fminf(0.0f, levelDb));
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect bounds = self.bounds;

    // A consistently dark track keeps the overlaid label readable in both
    // Aqua and Dark Aqua. The old near-white track combined with dynamic
    // labelColor could produce white-on-white text.
    [[NSColor colorWithCalibratedWhite:0.11 alpha:1.0] setFill];
    NSRectFill(bounds);

    // Fraction 0.0 (-60dB) to 1.0 (0dB)
    float fraction = (_levelDb + 60.0f) / 60.0f;
    fraction = fmaxf(0.0f, fminf(1.0f, fraction));

    NSRect barRect = NSMakeRect(0, 0, bounds.size.width * fraction, bounds.size.height);

    NSColor *barColor;
    if (_levelDb < -12.0f) {
        barColor = [NSColor colorWithCalibratedRed:0.15 green:0.72 blue:0.35 alpha:0.95]; // Green
    } else if (_levelDb < -3.0f) {
        barColor = [NSColor colorWithCalibratedRed:0.95 green:0.68 blue:0.10 alpha:0.95]; // Yellow / Amber
    } else {
        barColor = [NSColor colorWithCalibratedRed:0.88 green:0.20 blue:0.20 alpha:0.95]; // Red (Clipping)
    }

    [barColor setFill];
    NSRectFill(barRect);

    // Inner Border
    [[NSColor separatorColor] setStroke];
    NSBezierPath *borderPath = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(bounds, 0.5, 0.5) xRadius:3.5 yRadius:3.5];
    borderPath.lineWidth = 1.0;
    [borderPath stroke];

    // Center dB Label
    NSString *text = (_levelDb <= -58.0f) ? @"IN: — dB" : [NSString stringWithFormat:@"IN: %+.0f dB", _levelDb];
    NSDictionary *attrs = @{
        NSFontAttributeName: [NSFont monospacedSystemFontOfSize:9.5 weight:NSFontWeightBold],
        NSForegroundColorAttributeName: [NSColor whiteColor]
    };
    NSSize sz = [text sizeWithAttributes:attrs];
    NSRect labelPlate = NSMakeRect(round((bounds.size.width - sz.width) / 2.0) - 3.0,
                                   round((bounds.size.height - sz.height) / 2.0) - 1.0,
                                   sz.width + 6.0, sz.height + 2.0);
    [[NSColor colorWithCalibratedWhite:0.02 alpha:0.86] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:labelPlate xRadius:3.0 yRadius:3.0] fill];
    [text drawAtPoint:NSMakePoint((bounds.size.width - sz.width) / 2.0, (bounds.size.height - sz.height) / 2.0) withAttributes:attrs];
}

@end

// AppKit may mute standard bezel colours when the window is inactive. Draw the
// operational states ourselves so monitoring and TX readiness remain obvious
// in both appearances and during focus changes.
@interface TX500FT8StateButton : NSButton
@property (nonatomic, assign) BOOL transmitControl;
@end

@implementation TX500FT8StateButton
- (void)setTitle:(NSString *)title {
    [super setTitle:title];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    BOOL recovery = self.transmitControl && [self.title isEqualToString:@"WAIT RX"];
    BOOL active = self.transmitControl ? ([self.title hasPrefix:@"STOP CQ"] || [self.title hasPrefix:@"TX "])
                                       : [self.title hasPrefix:@"Stop"];
    NSColor *fill = recovery ? [NSColor colorWithCalibratedRed:0.64 green:0.39 blue:0.06 alpha:1.0] :
                    active ? [NSColor colorWithCalibratedRed:0.74 green:0.17 blue:0.16 alpha:1.0] :
                             [NSColor colorWithCalibratedRed:0.12 green:0.35 blue:0.66 alpha:1.0];
    if (!self.isEnabled) fill = [fill colorWithAlphaComponent:0.40];
    if (self.isHighlighted) fill = [fill blendedColorWithFraction:0.16 ofColor:NSColor.blackColor];
    NSRect rect = NSInsetRect(self.bounds, 0.5, 0.5);
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:rect xRadius:6.0 yRadius:6.0];
    [fill setFill];
    [shape fill];
    [[NSColor colorWithCalibratedWhite:1.0 alpha:active ? 0.27 : 0.19] setStroke];
    shape.lineWidth = 1.0;
    [shape stroke];

    NSString *label = self.title ?: @"";
    NSDictionary *attributes = @{
        NSFontAttributeName: [NSFont systemFontOfSize:11.5 weight:NSFontWeightBold],
        NSForegroundColorAttributeName: [NSColor whiteColor]
    };
    NSSize labelSize = [label sizeWithAttributes:attributes];
    [label drawAtPoint:NSMakePoint(round((NSWidth(self.bounds) - labelSize.width) / 2.0),
                                  round((NSHeight(self.bounds) - labelSize.height) / 2.0))
       withAttributes:attributes];
}
@end

// NSSplitView keeps drawing its divider when a subview is hidden.  In Wide
// View that divider otherwise remains over the expanded decode tables as a
// stray full-height line.
@interface TX500FT8WorkstationSplitView : NSSplitView
@property (nonatomic, assign) BOOL suppressDivider;
@end

@implementation TX500FT8WorkstationSplitView

- (CGFloat)dividerThickness {
    return self.suppressDivider ? 0.0 : [super dividerThickness];
}

- (void)drawDividerInRect:(NSRect)rect {
    if (!self.suppressDivider) [super drawDividerInRect:rect];
}

- (void)setSuppressDivider:(BOOL)suppressDivider {
    if (_suppressDivider == suppressDivider) return;
    _suppressDivider = suppressDivider;
    [self adjustSubviews];
    [self setNeedsDisplay:YES];
}

@end

@interface TX500FT8StationController () <NSPopoverDelegate>

@property (nonatomic, strong, readwrite) NSView *view;
@property (nonatomic, strong, readwrite) TX500FT8AudioEngine *audioEngine;
@property (nonatomic, strong, readwrite) TX500FT8AutoEngine *autoEngine;
@property (nonatomic, strong, readwrite) TX500FT8WaterfallView *waterfallView;

// UI Components - Top Ribbon
@property (nonatomic, strong) NSButton *startStopButton;
@property (nonatomic, assign) BOOL monitoringStartInProgress;
@property (nonatomic, assign) NSUInteger monitoringStartGeneration;
@property (nonatomic, strong) NSSegmentedControl *modeSegment;
@property (nonatomic, strong) NSPopUpButton *bandPopup;
@property (nonatomic, strong) NSTextField *dialFreqLabel;
@property (nonatomic, strong) NSButton *customFrequencyButton;
@property (nonatomic, strong) NSPopover *customFrequencyPopover;
@property (nonatomic, strong) NSTextField *customFrequencyField;
@property (nonatomic, strong) NSTextField *customFrequencyStatusLabel;
@property (nonatomic, assign) NSUInteger frequencyRequestGeneration;
@property (nonatomic, assign) BOOL frequencyOperationPending;
@property (nonatomic, assign) BOOL digitalModePreparationPending;
@property (nonatomic, assign) BOOL digitalModePreparationRequested;
@property (nonatomic, assign) NSUInteger frequencyPollFailures;
@property (nonatomic, strong) NSTimer *frequencyPollTimer;
@property (nonatomic, strong) NSPopUpButton *audioInPopup;
@property (nonatomic, strong) TX500AudioLevelMeterView *audioLevelMeter;
@property (nonatomic, strong) NSPopUpButton *audioOutPopup;
@property (nonatomic, strong) NSButton *simCheckbox;
@property (nonatomic, strong) NSTextField *rxFreqField;
@property (nonatomic, strong) NSTextField *txFreqField;
@property (nonatomic, strong) NSButton *lockFreqsButton;
@property (nonatomic, strong) NSButton *armTxButton;
@property (nonatomic, strong) NSButton *fakeItCheckbox;
@property (nonatomic, strong) NSButton *tuneButton;
@property (nonatomic, strong) NSTextField *operatingStateLabel;
@property (nonatomic, strong) NSPopUpButton *rfPowerPopup;
@property (nonatomic, strong) NSTextField *digGainField;
@property (nonatomic, assign) NSInteger displayedDIGGain;
@property (nonatomic, assign) NSInteger pendingRFPowerTenths;
@property (nonatomic, assign) NSInteger pendingDIGGain;
@property (nonatomic, assign) BOOL hasPendingRFPower;
@property (nonatomic, assign) BOOL hasPendingDIGGain;
@property (nonatomic, assign) BOOL settingsWriteInFlight;
@property (nonatomic, strong) TX500FT8SlotProgressView *slotProgressView;
@property (nonatomic, strong) NSTextField *panUtcBadge;

// Waterfall DSP & Palette Controls
@property (nonatomic, strong) NSPopUpButton *palettePopup;
@property (nonatomic, strong) NSSlider *gainSlider;
@property (nonatomic, strong) NSSlider *contrastSlider;
@property (nonatomic, strong) NSButton *callsignTagsCheckbox;
@property (nonatomic, strong) NSButton *collapseWaterfallButton;
@property (nonatomic, assign) BOOL isWaterfallCollapsed;
@property (nonatomic, strong) NSLayoutConstraint *panadapterExpandedBottomConstraint;
@property (nonatomic, strong) NSLayoutConstraint *panadapterCollapsedBottomConstraint;
@property (nonatomic, strong) NSTextField *liveUtcLabel;

// UI Components - Autonomous Algorithms Banner
@property (nonatomic, strong) NSButton *autoCQButton;
@property (nonatomic, strong) NSStepper *autoCQStepper;
@property (nonatomic, strong) NSTextField *autoCQCountLabel;
@property (nonatomic, strong) NSTextField *autoCQStatusLabel;
@property (nonatomic, strong) NSButton *autoHunterButton;
@property (nonatomic, strong) NSPopUpButton *hunterCriteriaPopup;
@property (nonatomic, strong) NSSlider *hunterSNRSlider;
@property (nonatomic, strong) NSTextField *hunterSNRLabel;
@property (nonatomic, strong) NSTextField *autoHunterStatusLabel;
@property (nonatomic, strong) NSButton *soundAlertsButton;
@property (nonatomic, strong) NSPopover *soundAlertsPopover;
@property (nonatomic, strong) NSButton *cqReplySoundCheckbox;
@property (nonatomic, strong) NSButton *qsoCompleteSoundCheckbox;
@property (nonatomic, strong) NSPopUpButton *cqReplyTonePopup;
@property (nonatomic, strong) NSPopUpButton *qsoCompleteTonePopup;
@property (nonatomic, strong) NSPopUpButton *alertOutputPopup;
@property (nonatomic, strong) NSSlider *alertVolumeSlider;
@property (nonatomic, strong) NSTextField *alertOutputStatusLabel;
@property (nonatomic, strong) NSSound *activeAlertSound;
@property (nonatomic, copy) NSString *lastCQAlertCall;
@property (nonatomic, strong) NSDate *lastCQAlertDate;
- (void)playAlertKind:(NSInteger)kind preview:(BOOL)preview;

// UI Components - Main Dual Workstation (Band Activity & Rx Frequency)
@property (nonatomic, strong) NSSegmentedControl *tableFilterSegment;
@property (nonatomic, strong) NSSearchField *searchField;
@property (nonatomic, strong) NSButton *pskReporterCheckbox;
@property (nonatomic, assign) BOOL pskReporterEnabled;
@property (nonatomic, strong) NSTableView *activityTableView; // Alias to bandActivityTableView
@property (nonatomic, strong) NSTableView *bandActivityTableView;
@property (nonatomic, strong) NSTableView *rxFreqTableView;
@property (nonatomic, strong) NSMutableArray<TX500FT8Message *> *allDecodes;
@property (nonatomic, strong) NSMutableArray<TX500FT8Message *> *filteredDecodes;
@property (nonatomic, strong) NSMutableArray<TX500FT8Message *> *rxFreqDecodes;

// Station Tracking History
@property (nonatomic, strong) NSMutableSet<NSString *> *workedCallsigns;
@property (nonatomic, strong) NSMutableSet<NSString *> *workedGrids;
@property (nonatomic, strong) NSMutableSet<NSString *> *workedCountries;
@property (nonatomic, strong) id keyEventMonitor;

// UI Components - Transmit Matrix & QSO Copilot
@property (nonatomic, strong) NSTextField *myCallField;
@property (nonatomic, strong) NSTextField *myGridField;
@property (nonatomic, strong) NSTextField *dxCallField;
@property (nonatomic, strong) NSTextField *dxGridField;
@property (nonatomic, strong) NSTextField *dxInfoLabel;
@property (nonatomic, strong) NSMutableArray<NSButton *> *txMessageButtons;
@property (nonatomic, strong) NSMutableArray<NSTextField *> *txMessageLabels;
@property (nonatomic, strong) NSButton *nextStepButton;
@property (nonatomic, strong) NSButton *abortButton;
@property (nonatomic, strong) NSTextView *qsoConsoleTextView;

// UI Components - Bottom Session Log & ADIF Export
@property (nonatomic, strong) NSButton *sessionLogCountButton;
@property (nonatomic, strong) NSPanel *sessionLogWindow;
@property (nonatomic, strong) NSTableView *sessionLogTableView;
@property (nonatomic, strong) NSMutableArray<TX500LogRecord *> *successfulLogRecords;
@property (nonatomic, strong) NSSearchField *sessionLogSearchField;
@property (nonatomic, strong) NSPopUpButton *sessionLogModeFilter;
@property (nonatomic, strong) NSTextField *sessionLogSummaryLabel;
@property (nonatomic, strong) NSTextField *sessionLogEditorStatusLabel;
@property (nonatomic, strong) NSTextField *sessionLogCallField;
@property (nonatomic, strong) NSTextField *sessionLogNameField;
@property (nonatomic, strong) NSTextField *sessionLogGridField;
@property (nonatomic, strong) NSTextField *sessionLogCountryField;
@property (nonatomic, strong) NSTextField *sessionLogQTHField;
@property (nonatomic, strong) NSTextField *sessionLogSentField;
@property (nonatomic, strong) NSTextField *sessionLogRcvdField;
@property (nonatomic, strong) NSTextField *sessionLogPowerField;
@property (nonatomic, strong) NSTextField *sessionLogNotesField;
@property (nonatomic, strong) NSButton *exportADIFButton;
@property (nonatomic, strong) NSButton *openLogsButton;
@property (nonatomic, strong) NSButton *clearLogButton;

// TX Slot Parity Selector & SWR Indicator
@property (nonatomic, strong) NSSegmentedControl *txParitySegment;
@property (nonatomic, strong) NSTextField *swrLabel;
@property (nonatomic, strong) NSTextField *micDriveLabel;
@property (nonatomic, strong) NSTextField *alcLabel;
@property (nonatomic, strong) NSTextField *powerMeterLabel;
@property (nonatomic, strong) NSButton *autoLevelCheckbox;
@property (nonatomic, assign) NSUInteger consecutiveHighSWRReadings;
@property (nonatomic, strong) NSTextField *snrMinField;
@property (nonatomic, strong) NSTextField *snrMaxField;
@property (nonatomic, strong) NSPopUpButton *alertCountryPopup;
@property (nonatomic, strong) NSButton *alertEnabledCheckbox;

// Flexible Splitters & View Controls
@property (nonatomic, strong) NSBox *panadapterBox;
@property (nonatomic, strong) NSBox *algoBox;
@property (nonatomic, strong) NSBox *rightBox;
@property (nonatomic, strong) NSSplitView *workstationSplitView;
@property (nonatomic, strong) NSSplitView *tablesSplitView;
@property (nonatomic, strong) NSButton *wideTablesBtn;
@property (nonatomic, strong) TX500WorldMapWindowController *mapWindowController; // made when the Map button is first used
@property (nonatomic, strong) NSButton *fullHeightBtn;
@property (nonatomic, assign) BOOL isWideTables;
@property (nonatomic, assign) BOOL isFullHeight;
@property (nonatomic, strong) NSLayoutConstraint *workstationTopToAlgoConstraint;
@property (nonatomic, strong) NSLayoutConstraint *workstationTopToRibbonConstraint;
@property (nonatomic, strong) NSLayoutConstraint *panadapterTopConstraint;
@property (nonatomic, strong) NSLayoutConstraint *algoTopConstraint;

// UI Components - Live Cycle Status Banner
@property (nonatomic, strong) NSBox *cycleBannerBox;
@property (nonatomic, strong) NSTextField *cycleBadge;
@property (nonatomic, strong) NSTextField *cycleDetailLabel;
@property (nonatomic, strong) NSTextField *cycleClockLabel;
@property (nonatomic, assign) NSUInteger lastDecodesCount;
@property (nonatomic, assign) NSTimeInterval lastDecodeSummaryUntilUTC;

- (void)manuallyEngageMessage:(TX500FT8Message *)message;

@end

@interface FT8TableCellView : NSTableCellView
@end

@implementation FT8TableCellView
@end

@interface FT8TableRowView : NSTableRowView
@property (nonatomic, assign) NSInteger slotParity;
@property (nonatomic, assign) BOOL isDirectedToMe;
@property (nonatomic, assign) BOOL isMyTransmission;
@property (nonatomic, assign) BOOL isAlertMatch;
@property (nonatomic, assign) BOOL isCycleSeparator;
@end

@implementation FT8TableRowView
- (void)drawBackgroundInRect:(NSRect)dirtyRect {
    if (self.isCycleSeparator) {
        // Cycle-divider row: thin accent bar to signal a new decode cycle
        NSColor *divColor = [NSColor colorWithCalibratedRed:0.08 green:0.38 blue:0.72 alpha:0.12];
        [divColor setFill];
        NSRectFill(dirtyRect);
        // Bottom separator line for clarity
        [[NSColor colorWithCalibratedRed:0.08 green:0.38 blue:0.72 alpha:0.40] setStroke];
        [NSBezierPath strokeLineFromPoint:NSMakePoint(NSMinX(dirtyRect), NSMaxY(self.bounds) - 0.5)
                                  toPoint:NSMakePoint(NSMaxX(dirtyRect), NSMaxY(self.bounds) - 0.5)];
        return;
    }
    if (self.isSelected) {
        [[NSColor selectedContentBackgroundColor] setFill];
        NSRectFill(dirtyRect);
        return;
    }
    if (self.isAlertMatch) {
        // High visibility alert tint (soft golden / amber / light peach alert highlight)
        NSColor *alertTint = [NSColor colorWithCalibratedRed:1.0 green:0.86 blue:0.82 alpha:1.0];
        [alertTint setFill];
        NSRectFill(dirtyRect);
        return;
    }
    if (self.isDirectedToMe) {
        NSColor *toMeTint = [NSColor colorWithCalibratedRed:1.0 green:0.91 blue:0.84 alpha:1.0];
        [toMeTint setFill];
        NSRectFill(dirtyRect);
        return;
    }
    if (self.isMyTransmission) {
        NSColor *myTxTint = [NSColor colorWithCalibratedRed:1.0 green:0.96 blue:0.82 alpha:1.0];
        [myTxTint setFill];
        NSRectFill(dirtyRect);
        return;
    }
    // AppKit supplies appearance-aware colors for both Aqua and Dark Aqua.
    NSArray<NSColor *> *colors = [NSColor alternatingContentBackgroundColors];
    NSColor *background = colors.count > 0 ? colors[(NSUInteger)labs(self.slotParity) % colors.count]
                                           : [NSColor controlBackgroundColor];
    [background setFill];
    NSRectFill(dirtyRect);
}
@end


@implementation TX500FT8StationController

- (instancetype)init {
    self = [super init];
    if (self) {
        _protocol = TX500_FT8_PROTOCOL_FT8;
        _audioEngine = [[TX500FT8AudioEngine alloc] init];
        _audioEngine.protocol = _protocol;
        _audioEngine.requiresVerifiedCATDial = YES;
        _autoEngine = [[TX500FT8AutoEngine alloc] init];
        _autoEngine.audioEngine = _audioEngine;
        _pendingRFPowerTenths = NSNotFound;
        _pendingDIGGain = NSNotFound;

        _allDecodes = [NSMutableArray array];
        _filteredDecodes = [NSMutableArray array];
        _rxFreqDecodes = [NSMutableArray array];
        _successfulLogRecords = [NSMutableArray array];
        _txMessageButtons = [NSMutableArray array];
        _txMessageLabels = [NSMutableArray array];

        [self loadWorkedStationHistory];
        _pskReporterEnabled = [[NSUserDefaults standardUserDefaults] boolForKey:@"TX500_FT8_PSKReporterEnabled"];

        [self buildUserInterface];
        [self setupBindings];
        [self attachWaterfallCallbacks];
        __weak typeof(self) weakSelf = self;
        _frequencyPollTimer = [NSTimer scheduledTimerWithTimeInterval:4.0 repeats:YES block:^(__unused NSTimer *timer) {
            [weakSelf pollRadioFrequency];
        }];
        [self reloadStationPreferences];
        [self setupKeyboardShortcuts];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(successfulLogbookDidChange:)
                                                     name:TX500LogbookDidChangeNotification
                                                   object:nil];
        [self reloadSuccessfulContacts];
    }
    return self;
}

- (void)dealloc {
    [_frequencyPollTimer invalidate];
    if (_keyEventMonitor) {
        [NSEvent removeMonitor:_keyEventMonitor];
        _keyEventMonitor = nil;
    }
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self stopStation];
}

#pragma mark - Bindings & Callbacks

- (void)setupBindings {
    __weak typeof(self) weakSelf = self;

    // Audio Level Meter (AD-508 / CoreAudio Input)
    self.audioEngine.onAudioLevelUpdated = ^(float levelDb) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            [strongSelf.audioLevelMeter setLevelDb:levelDb];
        });
    };

    // Audio Engine -> Waterfall & Decoder
    self.audioEngine.onSpectrumUpdated = ^(const float *magnitudes, NSInteger count) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.waterfallView.isTuning = strongSelf.audioEngine.isTuning;
        strongSelf.waterfallView.isSimulationMode = strongSelf.audioEngine.isSimulationMode;
        strongSelf.waterfallView.isTransmitting = strongSelf.audioEngine.isTransmitting;
        strongSelf.waterfallView.isWaitingForReceive = strongSelf.audioEngine.isReceiveRecoveryPending;
        strongSelf.waterfallView.isReceiveRecoveryStalled = strongSelf.audioEngine.isReceiveRecoveryStalled;
        [strongSelf.waterfallView appendSpectrumRow:magnitudes count:count];
    };

    // Slot Tick -> Progress Bar & Live UTC Clock
    self.audioEngine.onSlotTick = ^(double slotSec, NSInteger parity, double progress) {
        (void)progress;
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf refreshTransmitButtonState];
        strongSelf.slotProgressView.slotSecond = slotSec;
        strongSelf.slotProgressView.parity = parity;
        strongSelf.slotProgressView.isFT4 = (strongSelf.protocol == TX500_FT8_PROTOCOL_FT4);
        strongSelf.slotProgressView.isTransmitting = strongSelf.audioEngine.isTransmitting;
        [strongSelf.slotProgressView setNeedsDisplay:YES];

        // Live UTC Clock Display
        static NSDateFormatter *s_utcClockFmt = nil;
        static dispatch_once_t s_clkOnce;
        dispatch_once(&s_clkOnce, ^{
            s_utcClockFmt = [[NSDateFormatter alloc] init];
            s_utcClockFmt.timeZone = [NSTimeZone timeZoneWithAbbreviation:@"UTC"];
            s_utcClockFmt.dateFormat = @"HH:mm:ss";
        });
        strongSelf.liveUtcLabel.stringValue = [NSString stringWithFormat:@"UTC %@", [s_utcClockFmt stringFromDate:[NSDate date]]];

        // Update Live Cycle Status Banner
        [strongSelf updateLiveCycleStatusBannerWithSlotSec:slotSec parity:parity];
        [strongSelf refreshTransmitButtonState];
    };

    // Slot Transition
    self.audioEngine.onSlotTransition = ^(NSInteger parity, NSDate *utcStart) {
        (void)utcStart;
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            [strongSelf updateLiveCycleStatusBannerWithSlotSec:0.0 parity:parity];
            [strongSelf refreshAutoCQStatusLabel];
        });
    };

    // Transmit State Changed
    self.audioEngine.onTransmitStateChanged = ^(BOOL transmitting, NSString *txText) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.waterfallView.isTransmitting = transmitting;
        strongSelf.waterfallView.isTuning = strongSelf.audioEngine.isTuning;
        strongSelf.waterfallView.isWaitingForReceive = strongSelf.audioEngine.isReceiveRecoveryPending;
        strongSelf.waterfallView.isReceiveRecoveryStalled = strongSelf.audioEngine.isReceiveRecoveryStalled;
        [strongSelf.waterfallView setNeedsDisplay:YES];
        // The carrier can end without STOP (its time limit, Esc, the SWR abort).
        if (!transmitting && !strongSelf.audioEngine.isTuning && [strongSelf.tuneButton.title isEqualToString:@"Stop Tone"]) {
            strongSelf.tuneButton.title = @"Tune";
        }

        if (transmitting) {
            [strongSelf.autoEngine noteTransmittedText:txText];
            strongSelf.consecutiveHighSWRReadings = 0;
            strongSelf.armTxButton.state = NSControlStateValueOn;
            [strongSelf appendToQSOConsole:[NSString stringWithFormat:@"[TX Slot] Transmitting: %@", txText]];

            if (txText.length > 0) {
                NSString *myCall = strongSelf.audioEngine.myCallsign ?: @"";
                NSString *myGrid = strongSelf.audioEngine.myGrid ?: @"";
                TX500FT8Message *txMsg = [TX500FT8Message messageWithRawText:txText
                                                                     freqHz:strongSelf.audioEngine.txAudioFrequencyHz
                                                                      snrDb:0.0f
                                                                         dt:0.0f
                                                                   slotDate:[NSDate date]
                                                                 slotParity:strongSelf.audioEngine.currentSlotParity
                                                                     myCall:myCall
                                                                     myGrid:myGrid];
                txMsg.isMyTransmission = YES;
                txMsg.snrReport = @"TX";

                // Prepend to tables so operator has complete history of all transmitted frames
                [strongSelf.allDecodes insertObject:txMsg atIndex:0];
                if (strongSelf.allDecodes.count > 400) {
                    [strongSelf.allDecodes removeLastObject];
                }
                [strongSelf.rxFreqDecodes insertObject:txMsg atIndex:0];
                if (strongSelf.rxFreqDecodes.count > 200) {
                    [strongSelf.rxFreqDecodes removeLastObject];
                }
                [strongSelf applyTableFilters];
                [strongSelf.rxFreqTableView reloadData];
            }
        } else {
            if (!strongSelf.audioEngine.isReceiveRecoveryPending && !strongSelf.audioEngine.isMonitoring) {
                NSString *mode = strongSelf.protocol == TX500_FT8_PROTOCOL_FT4 ? @"FT4" : @"FT8";
                strongSelf.startStopButton.title = [NSString stringWithFormat:@"Start %@", mode];
                strongSelf.startStopButton.enabled = YES;
                strongSelf.startStopButton.toolTip = @"Start digital monitoring. Stop ends monitoring and all digital transmission and requests RX.";
            }
            [strongSelf.autoEngine noteTransmissionEnded];
            [strongSelf applyPendingRadioSettings];
            if (strongSelf.audioEngine.swrMeterValid) {
                double lastSWR = [TX500FT8AudioEngine swrRatioFromMeterDots:strongSelf.audioEngine.lastSWRMeterDots];
                strongSelf.swrLabel.stringValue = [NSString stringWithFormat:@"Last SWR: %.1f:1 (%ld/30)",
                                                   lastSWR, (long)strongSelf.audioEngine.lastSWRMeterDots];
                strongSelf.swrLabel.toolTip = @"Last CAT-confirmed RM1 antenna reading from the preceding transmission. It remains visible while receiving.";
            }
            if (strongSelf.audioEngine.micDriveMeterValid) {
                NSInteger mdots = strongSelf.audioEngine.lastMicDriveMeterDots;
                strongSelf.micDriveLabel.stringValue = [NSString stringWithFormat:@"Last DRV: %ld/30 (%.0f%%) · %.2f×",
                                                        (long)mdots, (mdots / 20.0) * 100.0, strongSelf.audioEngine.txOutputGain];
            }
            if (strongSelf.audioEngine.alcMeterValid) {
                strongSelf.alcLabel.stringValue = [NSString stringWithFormat:@"Last ALC: %ld/30 · CAT ✓",
                                                   (long)strongSelf.audioEngine.lastALCMeterDots];
                strongSelf.alcLabel.toolTip = [NSString stringWithFormat:
                    @"The radio returned %lu valid RM3 ALC sample%@ during the preceding transmission. 0/30 is a real CAT reading and means ALC did not reduce drive.",
                    (unsigned long)strongSelf.audioEngine.alcMeterSampleCount,
                    strongSelf.audioEngine.alcMeterSampleCount == 1 ? @"" : @"s"];
            }
            if (!strongSelf.audioEngine.isTransmitArmed &&
                !strongSelf.autoEngine.isQSOActive &&
                !strongSelf.autoEngine.isAutoCQActive) {
                strongSelf.armTxButton.state = NSControlStateValueOff;
            }
        }
        [strongSelf refreshTransmitButtonState];
        [strongSelf refreshAutoCQStatusLabel];
        [strongSelf updateLiveCycleStatusBannerWithSlotSec:strongSelf.audioEngine.currentSlotSecond parity:strongSelf.audioEngine.currentSlotParity];
    };

    self.audioEngine.onReceiveRecoveryStalled = ^(NSUInteger attempts) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf appendToQSOConsole:[NSString stringWithFormat:
            @"[RX unconfirmed] No CAT PT0 after %lu release attempts. Automatic operation is paused. Check the radio's TX/RX indicator and CAT USB connection; transmitting remains blocked.",
            (unsigned long)attempts]];
        if (strongSelf.audioEngine.isMonitoring || strongSelf.autoEngine.isAutoCQActive ||
            strongSelf.autoEngine.isAutoHunterActive || strongSelf.autoEngine.isQSOActive) {
            [strongSelf stopStation];
        }
        strongSelf.startStopButton.title = @"Retry RX";
        strongSelf.startStopButton.toolTip = @"After checking the radio PTT and CAT USB cable, send one RX command and require a PT0 reply.";
        strongSelf.startStopButton.enabled = YES;
        strongSelf.waterfallView.isReceiveRecoveryStalled = YES;
        [strongSelf.waterfallView setNeedsDisplay:YES];
        [strongSelf refreshTransmitButtonState];
        [strongSelf updateLiveCycleStatusBannerWithSlotSec:strongSelf.audioEngine.currentSlotSecond
                                                   parity:strongSelf.audioEngine.currentSlotParity];
    };

    // Decoded Messages from Slot
    self.audioEngine.onDecodedMessages = ^(NSArray<TX500FT8Message *> *messages, NSInteger parity) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;

        // Ingest into Auto-Engine
        [strongSelf.autoEngine processDecodedSlot:messages parity:parity];

        // Populate active station tags for waterfall HUD
        NSMutableArray<NSDictionary *> *tags = [NSMutableArray array];
        for (TX500FT8Message *m in messages) {
            if (m.callerCall.length > 0 && m.freqHz > 100.0f) {
                [tags addObject:@{
                    @"freq": @(m.freqHz),
                    @"call": m.callerCall,
                    @"snr": @((int)roundf(m.snrDb)),
                    @"isCQ": @(m.isCQ)
                }];
            }
        }
        strongSelf.waterfallView.activeStationTags = tags;
        [strongSelf.waterfallView setNeedsDisplay:YES];

        // Add to Table — insert a cycle-divider sentinel first, then all decoded messages
        // Build a lightweight separator row to visually break cycles in the table
        {
            static NSDateFormatter *s_localSepFmt = nil;
            static dispatch_once_t s_sepOnce;
            dispatch_once(&s_sepOnce, ^{
                s_localSepFmt = [[NSDateFormatter alloc] init];
                s_localSepFmt.dateFormat = @"HH:mm:ss";
                // Use device local timezone for separator label
                s_localSepFmt.timeZone = [NSTimeZone localTimeZone];
            });
            NSString *isFT4 = (strongSelf.protocol == TX500_FT8_PROTOCOL_FT4) ? @"FT4" : @"FT8";
            NSString *parLabel = (parity == 0) ? @"EVEN" : @"ODD";
            NSString *sepText = [NSString stringWithFormat:@"── %@ · %@ cycle · %@ ──",
                                 isFT4, parLabel,
                                 [s_localSepFmt stringFromDate:[NSDate date]]];
            TX500FT8Message *sep = [[TX500FT8Message alloc] init];
            sep.rawText = sepText;
            sep.timestamp = [NSDate date];
            sep.slotParity = parity;
            sep.isCycleSeparator = YES;
            [strongSelf.allDecodes insertObject:sep atIndex:0];
        }

        [strongSelf.allDecodes insertObjects:messages atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(1, messages.count)]];
        [strongSelf plotOnMap:messages];
        if (strongSelf.allDecodes.count > 400) {
            [strongSelf.allDecodes removeObjectsInRange:NSMakeRange(400, strongSelf.allDecodes.count - 400)];
        }
        [strongSelf applyTableFilters];

        strongSelf.lastDecodesCount = messages.count;
        double period = strongSelf.audioEngine.currentSlotPeriod;
        if (parity == strongSelf.audioEngine.currentSlotParity) {
            strongSelf.lastDecodeSummaryUntilUTC = [[TX500DisciplinedClock sharedClock] utcTimeInterval] +
                MAX(0.0, period - strongSelf.audioEngine.currentSlotSecond);
        } else {
            strongSelf.lastDecodeSummaryUntilUTC = 0.0;
        }
        [strongSelf updateLiveCycleStatusBannerWithSlotSec:strongSelf.audioEngine.currentSlotSecond
                                                   parity:strongSelf.audioEngine.currentSlotParity];

        // Trigger Country Alert for newly arrived cycle messages ONLY
        [strongSelf checkAndTriggerAlertsForNewMessages:messages];

        // Report spots to PSKReporter if enabled
        if (strongSelf.pskReporterEnabled) {
            [strongSelf sendPSKReporterSpots:messages];
        }
    };

    // Auto-Engine Callbacks
    self.autoEngine.onCQReplyDetected = ^(TX500FT8Message *caller) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf || caller.callerCall.length == 0) return;
        NSString *call = caller.callerCall.uppercaseString;
        dispatch_async(dispatch_get_main_queue(), ^{
            // A repeated decode from the same caller should not chime on
            // every FT8 cycle while Call 1st is switched off.
            if ([strongSelf.lastCQAlertCall isEqualToString:call] &&
                strongSelf.lastCQAlertDate &&
                -[strongSelf.lastCQAlertDate timeIntervalSinceNow] < 60.0) return;
            strongSelf.lastCQAlertCall = call;
            strongSelf.lastCQAlertDate = [NSDate date];
            [strongSelf playAlertKind:0 preview:NO];
        });
    };

    self.autoEngine.onDXStationEngaged = ^(NSString *dxCall, NSString *dxGrid, NSString *report, TX500FT8QSOPhase phase) {
        (void)report;
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            strongSelf.dxCallField.stringValue = dxCall ?: @"";
            strongSelf.dxGridField.stringValue = dxGrid ?: @"";
            [strongSelf dxCallEdited:nil];
            [strongSelf updateTransmitMatrixLabels];
            [strongSelf refreshTransmitButtonState];
            [strongSelf refreshAutoCQStatusLabel];
            if (strongSelf.audioEngine.lockTxRxFrequencies) {
                strongSelf.txFreqField.stringValue = strongSelf.rxFreqField.stringValue;
                strongSelf.waterfallView.txFrequencyHz = strongSelf.audioEngine.txAudioFrequencyHz;
                [strongSelf.waterfallView setNeedsDisplay:YES];
            }
            NSInteger step = (NSInteger)phase;
            if (step >= 1 && step <= (NSInteger)strongSelf.txMessageButtons.count) {
                for (NSUInteger i = 0; i < strongSelf.txMessageButtons.count; i++) {
                    strongSelf.txMessageButtons[i].state = (i == (NSUInteger)(step - 1)) ? NSControlStateValueOn : NSControlStateValueOff;
                }
            }
        });
    };

    self.autoEngine.onQSOStateChanged = ^(TX500FT8QSOPhase phase, NSString *statusText) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (strongSelf.autoEngine.activeDXCall.length > 0 &&
                ![strongSelf.dxCallField.stringValue isEqualToString:strongSelf.autoEngine.activeDXCall]) {
                strongSelf.dxCallField.stringValue = strongSelf.autoEngine.activeDXCall;
                strongSelf.dxGridField.stringValue = strongSelf.autoEngine.activeDXGrid ?: @"";
                [strongSelf dxCallEdited:nil];
            }
            [strongSelf updateTransmitMatrixLabels];
            [strongSelf refreshTransmitButtonState];
            NSInteger step = (NSInteger)phase;
            if (step >= 1 && step <= (NSInteger)strongSelf.txMessageButtons.count) {
                for (NSUInteger i = 0; i < strongSelf.txMessageButtons.count; i++) {
                    strongSelf.txMessageButtons[i].state = (i == (NSUInteger)(step - 1)) ? NSControlStateValueOn : NSControlStateValueOff;
                }
            }
            [strongSelf appendToQSOConsole:[NSString stringWithFormat:@"~ State: %@", statusText]];
        });
    };

    self.autoEngine.onAlgorithmStatusUpdated = ^(__unused NSString *cqStatus, __unused NSString *hunterStatus) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        // Decode and slot callbacks are delivered from the audio worker.  UI
        // controls must be updated on AppKit's main queue; otherwise a late
        // worker callback can leave the Auto-CQ banner showing an old caller
        // even though the engine has already resumed CQ.
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(strongSelf) uiSelf = strongSelf;
            if (!uiSelf) return;
            [uiSelf refreshAutoCQStatusLabel];
            uiSelf.autoHunterStatusLabel.stringValue = uiSelf.autoEngine.autoHunterStatus ?: @"Auto-Hunter: Inactive";
        });
    };

    self.autoEngine.onQSOLogged = ^(TX500FT8LoggedQSO *qso) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        dispatch_async(dispatch_get_main_queue(), ^{ [strongSelf playAlertKind:1 preview:NO]; });
        [strongSelf appendToQSOConsole:[NSString stringWithFormat:@"★ QSO WITH %@ LOGGED! (Grid: %@, Band: %@)", qso.callsign, qso.grid ?: @"-", qso.band]];
        [strongSelf reloadSuccessfulContacts];

        id autoLogValue = [[NSUserDefaults standardUserDefaults] objectForKey:@"TX500_AutoLogQSO"];
        BOOL autoLogEnabled = (autoLogValue == nil || [autoLogValue boolValue]);
        if (autoLogEnabled) {
            if (qso.callsign.length > 0) [strongSelf.workedCallsigns addObject:qso.callsign.uppercaseString];
            if (qso.grid.length >= 4) [strongSelf.workedGrids addObject:qso.grid.uppercaseString];
            [strongSelf saveWorkedStationHistory];
            [strongSelf appendToQSOConsole:[NSString stringWithFormat:@"★ QSO WITH %@ AUTO-LOGGED — operator confirmation disabled in Settings.", qso.callsign]];
            [strongSelf applyTableFilters];
        } else {
            [strongSelf promptAutoLogQSO:qso];
        }
    };

    // Waterfall Click-to-Tune
    [self attachWaterfallCallbacks];

    // SWR Monitoring during TX
    self.audioEngine.onSWRUpdated = ^(double swr) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;

        NSString *swrStr;
        NSColor *swrColor;
        if (swr <= 0.0) {
            swrStr = @"SWR: —";
            swrColor = [NSColor secondaryLabelColor];
        } else if (swr < 1.5) {
            swrStr = [NSString stringWithFormat:@"SWR: %.1f:1 ✓", swr];
            swrColor = [NSColor colorWithCalibratedRed:0.2 green:0.8 blue:0.3 alpha:1.0];
        } else if (swr < 2.5) {
            swrStr = [NSString stringWithFormat:@"SWR: %.1f:1 ⚡", swr];
            swrColor = [NSColor colorWithCalibratedRed:1.0 green:0.75 blue:0.1 alpha:1.0];
        } else {
            swrStr = [NSString stringWithFormat:@"SWR: %.1f:1 ⚠", swr];
            swrColor = [NSColor colorWithCalibratedRed:1.0 green:0.2 blue:0.2 alpha:1.0];
        }
        strongSelf.swrLabel.stringValue = swrStr;
        strongSelf.swrLabel.textColor = swrColor;

        // Reject one isolated relay/ADC transient.  A genuine mismatch is
        // confirmed one second later and still trips promptly; the TX-500's
        // own hardware protection remains active throughout.
        double maxSWR = strongSelf.audioEngine.maxSWRThreshold;
        BOOL highDuringTX = maxSWR > 0.0 && swr > maxSWR &&
            (strongSelf.audioEngine.isTransmitting || strongSelf.audioEngine.isTuning);
        if (!highDuringTX) {
            strongSelf.consecutiveHighSWRReadings = 0;
        } else {
            strongSelf.consecutiveHighSWRReadings++;
        }
        if (strongSelf.consecutiveHighSWRReadings >= 2) {
            strongSelf.consecutiveHighSWRReadings = 0;
            [strongSelf.autoEngine stopAutoCQ];
            [strongSelf.autoEngine stopAutoHunter];
            if (strongSelf.autoEngine.isQSOActive) [strongSelf.autoEngine abortQSO];
            [strongSelf.audioEngine disarmTransmit];
            [strongSelf refreshTransmitButtonState];
            [strongSelf appendToQSOConsole:[NSString stringWithFormat:@"⚠ TX ABORTED: SWR %.1f:1 exceeded threshold %.1f:1", swr, maxSWR]];
        }
    };
    self.audioEngine.onSWRMeterUpdated = ^(NSInteger rawDots, BOOL valid) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (!valid) {
            strongSelf.consecutiveHighSWRReadings = 0;
            strongSelf.swrLabel.stringValue = @"SWR: —";
            strongSelf.swrLabel.textColor = [NSColor secondaryLabelColor];
            return;
        }
        double swr = [TX500FT8AudioEngine swrRatioFromMeterDots:rawDots];
        NSString *swrStr;
        NSColor *swrColor;
        if (swr < 1.5) {
            swrStr = [NSString stringWithFormat:@"SWR: %.1f:1 ✓", swr];
            swrColor = [NSColor colorWithCalibratedRed:0.2 green:0.8 blue:0.3 alpha:1.0];
        } else if (swr < 2.5) {
            swrStr = [NSString stringWithFormat:@"SWR: %.1f:1 ⚡", swr];
            swrColor = [NSColor colorWithCalibratedRed:1.0 green:0.75 blue:0.1 alpha:1.0];
        } else {
            swrStr = [NSString stringWithFormat:@"SWR: %.1f:1 ⚠", swr];
            swrColor = [NSColor colorWithCalibratedRed:1.0 green:0.2 blue:0.2 alpha:1.0];
        }
        strongSelf.swrLabel.stringValue = swrStr;
        strongSelf.swrLabel.textColor = swrColor;
    };
    self.audioEngine.onMicDriveMeterUpdated = ^(NSInteger rawDots, BOOL valid) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (!valid) {
            strongSelf.micDriveLabel.stringValue = @"DRV: —";
            strongSelf.micDriveLabel.textColor = [NSColor secondaryLabelColor];
            return;
        }
        double pct = (rawDots / 20.0) * 100.0;
        strongSelf.micDriveLabel.stringValue = [NSString stringWithFormat:@"DRV: %ld/30 (%.0f%%) · %.2f×",
                                                (long)rawDots, pct, strongSelf.audioEngine.txOutputGain];
        if (rawDots >= 16 && rawDots <= 20) {
            strongSelf.micDriveLabel.textColor = [NSColor colorWithCalibratedRed:0.2 green:0.8 blue:0.3 alpha:1.0];
        } else if (rawDots <= 24) {
            strongSelf.micDriveLabel.textColor = [NSColor colorWithCalibratedRed:1.0 green:0.75 blue:0.1 alpha:1.0];
        } else {
            strongSelf.micDriveLabel.textColor = [NSColor colorWithCalibratedRed:1.0 green:0.2 blue:0.2 alpha:1.0];
        }
    };
    self.audioEngine.onTxOutputGainAdjusted = ^(float newGain, NSInteger micDriveDots, NSInteger alcDots, NSString *statusText) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        (void)alcDots;
        strongSelf.micDriveLabel.stringValue = [NSString stringWithFormat:@"DRV: %ld/30 · %.2f× (%@)",
                                                (long)micDriveDots, newGain, statusText];
    };
    self.audioEngine.onALCMeterUpdated = ^(NSInteger rawDots, BOOL valid) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (!valid) {
            strongSelf.alcLabel.stringValue = @"ALC: —";
            strongSelf.alcLabel.textColor = [NSColor secondaryLabelColor];
            return;
        }
        strongSelf.alcLabel.stringValue = [NSString stringWithFormat:@"ALC: %ld/30 · CAT ✓", (long)rawDots];
        strongSelf.alcLabel.toolTip = [NSString stringWithFormat:
            @"Verified from the radio's documented RM3 ALC response (%lu valid sample%@ in this transmission). 0/30 means no ALC reduction; a dash means no valid CAT reply.",
            (unsigned long)strongSelf.audioEngine.alcMeterSampleCount,
            strongSelf.audioEngine.alcMeterSampleCount == 1 ? @"" : @"s"];
        if (rawDots <= 5) {
            strongSelf.alcLabel.textColor = [NSColor colorWithCalibratedRed:0.2 green:0.8 blue:0.3 alpha:1.0];
        } else if (rawDots <= 12) {
            strongSelf.alcLabel.textColor = [NSColor colorWithCalibratedRed:1.0 green:0.75 blue:0.1 alpha:1.0];
        } else {
            strongSelf.alcLabel.textColor = [NSColor colorWithCalibratedRed:1.0 green:0.2 blue:0.2 alpha:1.0];
        }
    };
    self.audioEngine.onPowerMeterUpdated = ^(NSInteger rawDots, BOOL valid) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.powerMeterLabel.stringValue = valid ?
            [NSString stringWithFormat:@"OUT: %ld/30 (≈%.1fW)", (long)rawDots, rawDots * 0.5] : @"OUT: —";
        strongSelf.powerMeterLabel.textColor = valid ? [NSColor labelColor] : [NSColor secondaryLabelColor];
    };

    // Forward Audio Engine Logging
    self.audioEngine.logHandler = ^(NSString *line) {
        typeof(self) strongSelf = weakSelf;
        if (strongSelf && strongSelf.logHandler) {
            strongSelf.logHandler(line);
        }
    };
    self.autoEngine.logHandler = ^(NSString *line) {
        typeof(self) strongSelf = weakSelf;
        if (strongSelf) {
            [strongSelf appendToQSOConsole:line];
            if (strongSelf.logHandler) {
                strongSelf.logHandler(line);
            }
        }
    };

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(reloadStationPreferences)
                                                 name:@"TX500StationSettingsChangedNotification"
                                               object:nil];
}

- (void)attachWaterfallCallbacks {
    if (!self.waterfallView) return;
    __weak typeof(self) weakSelf = self;
    self.waterfallView.onFrequencySelected = ^(float freqHz, BOOL isTx) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (isTx) {
            strongSelf.audioEngine.txAudioFrequencyHz = freqHz;
            strongSelf.txFreqField.stringValue = [NSString stringWithFormat:@"%.0f", freqHz];
            strongSelf.waterfallView.txFrequencyHz = freqHz;
            [strongSelf.waterfallView setNeedsDisplay:YES];
        } else {
            strongSelf.audioEngine.rxAudioFrequencyHz = freqHz;
            strongSelf.rxFreqField.stringValue = [NSString stringWithFormat:@"%.0f", freqHz];
            strongSelf.waterfallView.rxFrequencyHz = freqHz;
            if (strongSelf.audioEngine.lockTxRxFrequencies) {
                strongSelf.audioEngine.txAudioFrequencyHz = freqHz;
                strongSelf.txFreqField.stringValue = [NSString stringWithFormat:@"%.0f", freqHz];
                strongSelf.waterfallView.txFrequencyHz = freqHz;
            }
            [strongSelf.waterfallView setNeedsDisplay:YES];
        }
    };
    self.waterfallView.rxFrequencyHz = self.audioEngine.rxAudioFrequencyHz;
    self.waterfallView.txFrequencyHz = self.audioEngine.txAudioFrequencyHz;
    [self.waterfallView setNeedsDisplay:YES];
}

#pragma mark - Lifecycle & Protocol

- (void)selectProtocol:(tx500_ft8_protocol_t)proto {
    _protocol = proto;
    self.audioEngine.protocol = proto;
    self.slotProgressView.isFT4 = (proto == TX500_FT8_PROTOCOL_FT4);
    [self.slotProgressView setNeedsDisplay:YES];

    if (self.modeSegment && self.modeSegment.selectedSegment != (NSInteger)proto) {
        self.modeSegment.selectedSegment = (NSInteger)proto;
    }

    NSString *mName = (proto == TX500_FT8_PROTOCOL_FT4) ? @"FT4" : @"FT8";

    // Update Panadapter UTC slot badge
    if (self.panUtcBadge) {
        self.panUtcBadge.stringValue = (proto == TX500_FT8_PROTOCOL_FT4) ?
            @"7.5s UTC FT4 SLOT · WATERFALL" : @"15.0s UTC FT8 SLOT · WATERFALL";
    }

    // Update start/stop button label
    if (self.audioEngine.isMonitoring) {
        self.startStopButton.title = [NSString stringWithFormat:@"Stop %@", mName];
    } else {
        self.startStopButton.title = [NSString stringWithFormat:@"Start %@", mName];
    }

    // Refresh Band presets popup with appropriate dial frequencies
    [self refreshBandPopupForCurrentProtocol];

    // Keep a manually chosen dial when changing the FT8/FT4 decoder. Both
    // modes use the same radio DIG mode; only preset selections retune it.
    NSString *selectedBand = self.bandPopup.titleOfSelectedItem ?: @"20m";
    if ([selectedBand isEqualToString:kFT8CustomBandTitle]) {
        [self syncBandPopupToConfirmedFrequency:self.audioEngine.dialFrequencyHz];
    } else {
        uint64_t newDialHz = [self defaultFrequencyForBand:selectedBand protocol:proto];
        if (newDialHz > 0) [self requestRadioFrequencyHz:newDialHz];
    }

    [self appendToQSOConsole:[NSString stringWithFormat:@"[Protocol Switched] Active mode: %@ (%.1fs slot).",
                              mName, self.audioEngine.currentSlotPeriod]];
}

- (void)modeSegmentChanged:(NSSegmentedControl *)sender {
    tx500_ft8_protocol_t newProto = (sender.selectedSegment == 1) ? TX500_FT8_PROTOCOL_FT4 : TX500_FT8_PROTOCOL_FT8;
    [self selectProtocol:newProto];
}

- (uint64_t)defaultFrequencyForBand:(NSString *)band protocol:(tx500_ft8_protocol_t)proto {
    if (proto == TX500_FT8_PROTOCOL_FT4) {
        for (int i = 0; kFT4Presets[i].band != NULL; i++) {
            if ([band isEqualToString:[NSString stringWithUTF8String:kFT4Presets[i].band]]) {
                return kFT4Presets[i].freqHz;
            }
        }
        return 14080000;
    } else {
        for (int i = 0; kFT8Presets[i].band != NULL; i++) {
            if ([band isEqualToString:[NSString stringWithUTF8String:kFT8Presets[i].band]]) {
                return kFT8Presets[i].freqHz;
            }
        }
        return 14074000;
    }
}

- (void)refreshBandPopupForCurrentProtocol {
    NSString *currentSelection = self.bandPopup.titleOfSelectedItem;
    [self.bandPopup removeAllItems];
    if (self.protocol == TX500_FT8_PROTOCOL_FT4) {
        for (int i = 0; kFT4Presets[i].band != NULL; i++) {
            [self.bandPopup addItemWithTitle:[NSString stringWithUTF8String:kFT4Presets[i].band]];
        }
    } else {
        for (int i = 0; kFT8Presets[i].band != NULL; i++) {
            [self.bandPopup addItemWithTitle:[NSString stringWithUTF8String:kFT8Presets[i].band]];
        }
    }
    [[self.bandPopup menu] addItem:[NSMenuItem separatorItem]];
    [self.bandPopup addItemWithTitle:kFT8CustomBandTitle];
    if (currentSelection && [self.bandPopup itemWithTitle:currentSelection]) {
        [self.bandPopup selectItemWithTitle:currentSelection];
    } else {
        [self.bandPopup selectItemWithTitle:@"20m"];
    }
}

- (void)syncBandPopupToConfirmedFrequency:(uint64_t)frequencyHz {
    if (!frequencyHz) return;
    const BOOL isFT4 = self.protocol == TX500_FT8_PROTOCOL_FT4;
    for (NSUInteger i = 0; (isFT4 ? kFT4Presets[i].band : kFT8Presets[i].band) != NULL; i++) {
        uint64_t presetHz = isFT4 ? kFT4Presets[i].freqHz : kFT8Presets[i].freqHz;
        if (frequencyHz == presetHz) {
            const char *name = isFT4 ? kFT4Presets[i].band : kFT8Presets[i].band;
            [self.bandPopup selectItemWithTitle:[NSString stringWithUTF8String:name]];
            return;
        }
    }
    [self.bandPopup selectItemWithTitle:kFT8CustomBandTitle];
}

- (void)setSerialCommandSender:(BOOL (^)(NSString *))serialCommandSender {
    _serialCommandSender = [serialCommandSender copy];
    self.audioEngine.serialCommandSender = _serialCommandSender;
}

- (void)setPttControlHandler:(BOOL (^)(BOOL))pttControlHandler {
    _pttControlHandler = [pttControlHandler copy];
    self.audioEngine.pttControlHandler = _pttControlHandler;
}

- (void)setCatQueryHandler:(NSString * (^)(NSString *, NSTimeInterval))catQueryHandler {
    _catQueryHandler = [catQueryHandler copy];
    self.audioEngine.catQueryHandler = _catQueryHandler;
}

- (void)prepareRadioForDigitalMode {
    if (self.audioEngine.isSimulationMode || self.audioEngine.isTransmitting || self.audioEngine.isTuning) return;
    if (self.digitalModePreparationPending) return;
    if (self.frequencyOperationPending) {
        self.digitalModePreparationRequested = YES;
        return;
    }
    if (!self.serialCommandSender || !self.catQueryHandler) {
        self.audioEngine.catDialAndModeVerified = NO;
        [self appendToQSOConsole:@"[Digital Setup] CAT control is unavailable; DIG mode was not verified."];
        return;
    }
    self.digitalModePreparationRequested = NO;
    self.digitalModePreparationPending = YES;
    self.frequencyOperationPending = YES;
    self.audioEngine.catDialAndModeVerified = NO;
    NSUInteger generation = ++self.frequencyRequestGeneration;
    self.dialFreqLabel.stringValue = @"Checking DIG mode…";
    BOOL (^send)(NSString *) = [self.serialCommandSender copy];
    NSString * (^query)(NSString *, NSTimeInterval) = [self.catQueryHandler copy];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        uint64_t observedHz = 0;
        NSString *failure = nil;
        BOOL modeVerified = TX500EnsureDigitalCAT(send, query, &observedHz, &failure);
        BOOL squelchWritten = NO;
        NSInteger rxFilter = 0, txFilter = 0;
        BOOL filterKnown = NO;
        NSInteger powerTenths = NSNotFound, digGain = NSNotFound;
        if (modeVerified) {
            send(@"VX0;");
            send(@"FT0;");
            send(@"FR0;");
            squelchWritten = send(@"SQ0000;");
            // Read documented preset indices. FW bandwidth units are not
            // manufacturer-validated; do not overwrite RX/TX filters on entry.
            filterKnown = TX500ParseFilterReply(query(@"FL;", 0.8), &rxFilter, &txFilter);
            powerTenths = TX500ThreeDigitCATValue(query(@"PC;", 0.8), @"PC");
            digGain = TX500ThreeDigitCATValue(query(@"MA;", 0.8), @"MA");
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) mainSelf = weakSelf;
            if (!mainSelf || generation != mainSelf.frequencyRequestGeneration) return;
            mainSelf.digitalModePreparationPending = NO;
            mainSelf.frequencyOperationPending = NO;
            if (observedHz) [mainSelf updateFrequencyHz:observedHz mode:modeVerified ? @"DIG" : @"MD?"];
            else [mainSelf showRadioFrequencyUnavailable];
            mainSelf.audioEngine.catDialAndModeVerified = modeVerified;
            if (modeVerified) {
                if (powerTenths != NSNotFound) {
                    NSString *title = [NSString stringWithFormat:@"%ld W", (long)lround((double)powerTenths / 10.0)];
                    if ([mainSelf.rfPowerPopup itemWithTitle:title]) [mainSelf.rfPowerPopup selectItemWithTitle:title];
                }
                if (digGain >= 0 && digGain <= 100) [mainSelf displayDIGGain:digGain];
                [mainSelf appendToQSOConsole:[NSString stringWithFormat:
                    @"[Digital Setup] DIG and %.6f MHz dial confirmed in RX · filter %@ · squelch %@.",
                    observedHz / 1e6, filterKnown ? [NSString stringWithFormat:@"RX FIL-%ld / TX FIL-%ld (bandwidth unverified)", (long)rxFilter, (long)txFilter] : @"unavailable (unchanged)",
                    squelchWritten ? @"open" : @"unchanged"]];
            } else {
                mainSelf.dialFreqLabel.textColor = NSColor.systemRedColor;
                [mainSelf appendToQSOConsole:[NSString stringWithFormat:@"[Digital Setup] DIG not confirmed: %@", failure ?: @"no CAT readback"]];
            }
            if (mainSelf.digitalModePreparationRequested) {
                mainSelf.digitalModePreparationRequested = NO;
                [mainSelf prepareRadioForDigitalMode];
            }
            [mainSelf refreshTransmitButtonState];
        });
    });
}

- (void)runDeferredDigitalModePreparation {
    if (!self.digitalModePreparationRequested) return;
    self.digitalModePreparationRequested = NO;
    [self prepareRadioForDigitalMode];
}

- (void)rfPowerChanged:(NSPopUpButton *)sender {
    double watts = sender.titleOfSelectedItem.doubleValue;
    NSInteger tenths = (NSInteger)lround(watts * 10.0);
    if (tenths < 10 || tenths > 100 || !self.serialCommandSender) return;
    self.pendingRFPowerTenths = tenths;
    self.hasPendingRFPower = YES;
    if (self.audioEngine.isTransmitting || self.audioEngine.isReceiveRecoveryPending) {
        [self appendToQSOConsole:[NSString stringWithFormat:
            @"[RF Power] %.0f W queued; it will be written and read back as soon as RX is confirmed.", watts]];
    }
    [self applyPendingRadioSettings];
}

- (void)displayDIGGain:(NSInteger)gain {
    self.displayedDIGGain = gain;
    self.digGainField.stringValue = [NSString stringWithFormat:@"%ld", (long)gain];
}

- (void)requestDIGGain:(NSInteger)gain {
    if (gain < 0 || gain > 100) return;
    [self displayDIGGain:gain];
    if (!self.serialCommandSender) return;
    self.pendingDIGGain = gain;
    self.hasPendingDIGGain = YES;
    if (self.audioEngine.isTransmitting || self.audioEngine.isReceiveRecoveryPending) {
        [self appendToQSOConsole:[NSString stringWithFormat:
            @"[DIG Gain] %ld queued; it will be written and read back as soon as RX is confirmed.", (long)gain]];
    }
    [self applyPendingRadioSettings];
}

- (void)stepDIGGain:(NSButton *)sender {
    [self requestDIGGain:MAX(0, MIN(100, self.displayedDIGGain + sender.tag))];
}

- (void)commitDIGGain:(NSTextField *)sender {
    NSString *value = [sender.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSInteger gain = 0;
    BOOL valid = value.length > 0 && value.length <= 3;
    for (NSUInteger i = 0; valid && i < value.length; i++) {
        unichar digit = [value characterAtIndex:i];
        if (digit >= '0' && digit <= '9') digit -= '0';
        else if (digit >= 0x06F0 && digit <= 0x06F9) digit -= 0x06F0;
        else if (digit >= 0x0660 && digit <= 0x0669) digit -= 0x0660;
        else { valid = NO; break; }
        gain = gain * 10 + digit;
    }
    if (!valid || gain > 100) {
        NSBeep();
        [self displayDIGGain:self.displayedDIGGain];
        return;
    }
    [self requestDIGGain:gain];
}

- (void)applyPendingRadioSettings {
    if (self.settingsWriteInFlight || self.audioEngine.isSimulationMode || !self.serialCommandSender ||
        self.audioEngine.isTransmitting || self.audioEngine.isReceiveRecoveryPending ||
        (!self.hasPendingRFPower && !self.hasPendingDIGGain)) return;

    BOOL applyPower = self.hasPendingRFPower;
    BOOL applyGain = self.hasPendingDIGGain;
    NSInteger requestedPower = self.pendingRFPowerTenths;
    NSInteger requestedGain = self.pendingDIGGain;
    self.settingsWriteInFlight = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        BOOL powerVerified = NO, gainVerified = NO;
        NSInteger actualPower = NSNotFound, actualGain = NSNotFound;
        if (applyPower) {
            NSString *command = [NSString stringWithFormat:@"PC%03ld;", (long)requestedPower];
            BOOL wrote = strongSelf.serialCommandSender(command);
            // TX-500 persists PC asynchronously. An immediate PC; query can
            // still return the previous value even though the write succeeded.
            if (wrote) [NSThread sleepForTimeInterval:0.18];
            NSString *reply = (wrote && strongSelf.catQueryHandler) ? strongSelf.catQueryHandler(@"PC;", 0.8) : nil;
            actualPower = TX500ThreeDigitCATValue(reply, @"PC");
            powerVerified = (actualPower == requestedPower);
        }
        if (applyGain) {
            NSString *command = [NSString stringWithFormat:@"MA%03ld;", (long)requestedGain];
            BOOL wrote = strongSelf.serialCommandSender(command);
            // MA uses the same deferred hardware commit path as PC.
            if (wrote) [NSThread sleepForTimeInterval:0.18];
            NSString *reply = (wrote && strongSelf.catQueryHandler) ? strongSelf.catQueryHandler(@"MA;", 0.8) : nil;
            actualGain = TX500ThreeDigitCATValue(reply, @"MA");
            gainVerified = (actualGain == requestedGain);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) mainSelf = weakSelf;
            if (!mainSelf) return;
            mainSelf.settingsWriteInFlight = NO;
            if (applyPower && mainSelf.pendingRFPowerTenths == requestedPower) {
                mainSelf.hasPendingRFPower = !powerVerified;
                if (actualPower != NSNotFound) {
                    NSString *actualTitle = [NSString stringWithFormat:@"%ld W", (long)lround((double)actualPower / 10.0)];
                    if ([mainSelf.rfPowerPopup itemWithTitle:actualTitle]) [mainSelf.rfPowerPopup selectItemWithTitle:actualTitle];
                }
                [mainSelf appendToQSOConsole:powerVerified ?
                    [NSString stringWithFormat:@"[RF Power] Radio confirmed PC%03ld (%.1f W).", (long)actualPower, actualPower / 10.0] :
                    [NSString stringWithFormat:@"[RF Power] Requested %.1f W but radio readback was %@; change remains queued.",
                        requestedPower / 10.0, actualPower == NSNotFound ? @"unavailable" : [NSString stringWithFormat:@"%.1f W", actualPower / 10.0]]];
            }
            if (applyGain && mainSelf.pendingDIGGain == requestedGain) {
                mainSelf.hasPendingDIGGain = !gainVerified;
                if (actualGain != NSNotFound) {
                    [mainSelf displayDIGGain:actualGain];
                }
                [mainSelf appendToQSOConsole:gainVerified ?
                    [NSString stringWithFormat:@"[DIG Gain] Radio confirmed MA%03ld. Use ALC during TX for final adjustment.", (long)actualGain] :
                    [NSString stringWithFormat:@"[DIG Gain] Requested %ld but radio readback was %@; change remains queued.",
                        (long)requestedGain, actualGain == NSNotFound ? @"unavailable" : [NSString stringWithFormat:@"%ld", (long)actualGain]]];
            }
            BOOL newerPowerRequest = mainSelf.hasPendingRFPower && mainSelf.pendingRFPowerTenths != requestedPower;
            BOOL newerGainRequest = mainSelf.hasPendingDIGGain && mainSelf.pendingDIGGain != requestedGain;
            if (newerPowerRequest || newerGainRequest) [mainSelf applyPendingRadioSettings];
        });
    });
}

- (void)startStation {
    if (self.audioEngine.isMonitoring || self.monitoringStartInProgress) return;
    if (self.audioEngine.isReceiveRecoveryPending) {
        [self appendToQSOConsole:@"[FT8 blocked] Radio RX is not confirmed over CAT. Check the radio and USB CAT connection; automatic recovery continues without transmitting."];
        return;
    }
    if (self.diagnosticSessionStateChangedHandler) self.diagnosticSessionStateChangedHandler(YES);
    // Connect serial port command sender & PTT handler
    self.audioEngine.serialCommandSender = self.serialCommandSender;
    self.audioEngine.pttControlHandler = self.pttControlHandler;
    self.audioEngine.catQueryHandler = self.catQueryHandler;
    [self.audioEngine resetSWRReading];

    // In live radio mode, place transceiver in DIG mode once at station startup
    [self prepareRadioForDigitalMode];

    // Load SWR protection threshold from preferences
    double swrThreshold = [[NSUserDefaults standardUserDefaults] doubleForKey:@"TX500_SWRThreshold"];
    self.audioEngine.maxSWRThreshold = (swrThreshold > 0.0) ? swrThreshold : 0.0;

    self.monitoringStartInProgress = YES;
    NSUInteger generation = ++self.monitoringStartGeneration;
    self.startStopButton.title = @"Opening audio…";
    self.startStopButton.enabled = NO;
    [self appendToQSOConsole:@"[FT8 Audio] Opening the selected radio audio devices…"];

    // CoreAudio can wait indefinitely inside AudioQueueStart when a USB audio
    // device stops answering. Never let that OS call freeze AppKit or make an
    // unready station appear safe to transmit.
    TX500FT8AudioEngine *engine = self.audioEngine;
    if (engine.isSimulationMode) {
        NSError *simulationError = nil;
        BOOL started = [engine startMonitoring:&simulationError];
        self.monitoringStartInProgress = NO;
        self.startStopButton.enabled = YES;
        NSString *simulationModeName = (self.protocol == TX500_FT8_PROTOCOL_FT4) ? @"FT4" : @"FT8";
        self.startStopButton.title = [NSString stringWithFormat:@"%@ %@", started ? @"Stop" : @"Start", simulationModeName];
        self.startStopButton.bezelColor = started ? [NSColor colorWithCalibratedRed:0.8 green:0.2 blue:0.2 alpha:1.0] : nil;
        if (started && self.stationStateChangedHandler) self.stationStateChangedHandler(YES);
        if (!started) {
            [self appendToQSOConsole:[NSString stringWithFormat:@"[FT8 Audio] Simulation could not start: %@",
                                      simulationError.localizedDescription ?: @"unknown error"]];
            if (self.diagnosticSessionStateChangedHandler) self.diagnosticSessionStateChangedHandler(NO);
        }
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *err = nil;
        BOOL started = [engine startMonitoring:&err];
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) mainSelf = weakSelf;
            if (!mainSelf || generation != mainSelf.monitoringStartGeneration) {
                if (started) dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [engine stopMonitoring]; });
                return;
            }
            mainSelf.monitoringStartInProgress = NO;
            mainSelf.startStopButton.enabled = YES;
            NSString *mName = (mainSelf.protocol == TX500_FT8_PROTOCOL_FT4) ? @"FT4" : @"FT8";
            if (started) {
                mainSelf.startStopButton.title = [NSString stringWithFormat:@"Stop %@", mName];
                mainSelf.startStopButton.bezelColor = [NSColor colorWithCalibratedRed:0.8 green:0.2 blue:0.2 alpha:1.0];
                [mainSelf appendToQSOConsole:[NSString stringWithFormat:@"[%@ Engine] Monitoring active. %.1f-second slot synchronized.",
                                              mName, engine.currentSlotPeriod]];
                if (mainSelf.stationStateChangedHandler) mainSelf.stationStateChangedHandler(YES);
            } else {
                mainSelf.startStopButton.title = [NSString stringWithFormat:@"Start %@", mName];
                mainSelf.startStopButton.bezelColor = nil;
                [mainSelf appendToQSOConsole:[NSString stringWithFormat:@"[FT8 Audio] Could not open the selected audio devices: %@",
                                              err.localizedDescription ?: @"device unavailable"]];
                if (mainSelf.diagnosticSessionStateChangedHandler) mainSelf.diagnosticSessionStateChangedHandler(NO);
            }
            [mainSelf refreshTransmitButtonState];
        });
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        typeof(self) mainSelf = weakSelf;
        if (!mainSelf || generation != mainSelf.monitoringStartGeneration || !mainSelf.monitoringStartInProgress) return;
        mainSelf.startStopButton.title = @"Audio stalled";
        [mainSelf appendToQSOConsole:@"[FT8 Audio] The selected audio device is not responding to CoreAudio. The interface remains usable; RF transmission is blocked until audio opens."];
    });
}

- (void)stopStation {
    ++self.monitoringStartGeneration;
    ++self.frequencyRequestGeneration;
    self.frequencyOperationPending = NO;
    self.digitalModePreparationPending = NO;
    self.digitalModePreparationRequested = NO;
    self.monitoringStartInProgress = NO;
    self.startStopButton.enabled = YES;
    [self.autoEngine stopAutoCQ];
    [self.autoEngine stopAutoHunter];
    if (self.autoEngine.isQSOActive) [self.autoEngine abortQSO];
    [self.audioEngine disarmTransmit];
    [self.audioEngine stopMonitoring];
    self.waterfallView.isTransmitting = self.audioEngine.isTransmitting;
    self.waterfallView.isTuning = self.audioEngine.isTuning;
    self.waterfallView.isWaitingForReceive = self.audioEngine.isReceiveRecoveryPending;
    self.waterfallView.isReceiveRecoveryStalled = self.audioEngine.isReceiveRecoveryStalled;
    [self.waterfallView setNeedsDisplay:YES];
    self.lastDecodeSummaryUntilUTC = 0.0;
    NSString *mName = (self.protocol == TX500_FT8_PROTOCOL_FT4) ? @"FT4" : @"FT8";
    self.startStopButton.title = [NSString stringWithFormat:@"Start %@", mName];
    self.startStopButton.bezelColor = nil;
    [self appendToQSOConsole:[NSString stringWithFormat:@"[%@ Engine] Monitoring stopped.", mName]];
    if (self.stationStateChangedHandler) self.stationStateChangedHandler(NO);
    if (self.diagnosticSessionStateChangedHandler) self.diagnosticSessionStateChangedHandler(NO);
    [self refreshTransmitButtonState];
    [self refreshAutoCQStatusLabel];
    [self updateLiveCycleStatusBannerWithSlotSec:self.audioEngine.currentSlotSecond parity:self.audioEngine.currentSlotParity];
}

- (void)refreshTransmitButtonState {
    self.tuneButton.title = self.audioEngine.isTuning ? @"Stop Tone" : @"Tune";
    self.tuneButton.enabled = self.audioEngine.isTuning || (self.audioEngine.isMonitoring &&
        !self.audioEngine.isTransmitArmed && !self.autoEngine.isAutoCQActive &&
        !self.autoEngine.isAutoHunterActive && !self.autoEngine.isQSOActive && !self.audioEngine.isTransmitting &&
        !self.audioEngine.isReceiveRecoveryPending && !self.audioEngine.isReceiveRecoveryStalled);
    NSString *state = self.audioEngine.isMonitoring ? @"Listening · TX disabled" : @"Stopped · TX disabled";
    NSColor *color = NSColor.secondaryLabelColor;
    if (self.audioEngine.isTransmitArmed) state = @"TX enabled · waiting for the next slot";
    if (self.audioEngine.isTransmitting) { state = @"Transmitting · Halt TX to stop and keep listening"; color = NSColor.systemRedColor; }
    if (self.audioEngine.isTuning) { state = @"Tune carrier active · max 15 s · Stop Tone to finish"; color = NSColor.systemRedColor; }
    if (self.audioEngine.isReceiveRecoveryPending) { state = @"WAIT RX · release requested; radio RX not yet confirmed"; color = NSColor.systemOrangeColor; }
    if (self.audioEngine.isReceiveRecoveryStalled) { state = @"CHECK RX · verify the radio and CAT cable, then Retry RX"; color = NSColor.systemRedColor; }
    if (self.audioEngine.isSimulationMode) state = [@"SIMULATION · No RF · " stringByAppendingString:state];
    self.operatingStateLabel.stringValue = state;
    self.operatingStateLabel.textColor = color;
    self.armTxButton.toolTip = @"Enable TX arms scheduled digital messages. Halt TX stops the QSO, CQ and Hunter, disarms transmission and requests RX while monitoring continues. Esc also requests a stop. WAIT RX/CHECK RX is not a confirmed receive state.";
    NSString *title = @"ENABLE TX";
    BOOL txWorkflowActive = self.audioEngine.isTransmitArmed ||
                            self.audioEngine.isTuning ||
                            self.audioEngine.isTransmitting ||
                            self.audioEngine.isReceiveRecoveryPending ||
                            self.autoEngine.isAutoCQActive ||
                            self.autoEngine.isQSOActive;
    if (self.audioEngine.isReceiveRecoveryStalled) title = @"CHECK RX";
    else if (self.audioEngine.isReceiveRecoveryPending) title = @"WAIT RX";
    else if (self.audioEngine.isTransmitting || self.audioEngine.isTuning) title = @"HALT TX";
    else if (self.audioEngine.isTransmitArmed) title = @"HALT TX";
    else if (self.autoEngine.isQSOActive) title = @"HALT TX";
    else if (self.autoEngine.isAutoCQActive) title = @"STOP CQ";
    if (![self.armTxButton.title isEqualToString:title]) self.armTxButton.title = title;
    self.armTxButton.state = txWorkflowActive ? NSControlStateValueOn : NSControlStateValueOff;
    self.armTxButton.bezelColor = self.audioEngine.isReceiveRecoveryPending ?
        [NSColor colorWithCalibratedRed:0.85 green:0.56 blue:0.12 alpha:1.0] :
        (self.armTxButton.state == NSControlStateValueOn ?
         [NSColor colorWithCalibratedRed:0.8 green:0.2 blue:0.2 alpha:1.0] : nil);
    NSString *cqTitle = self.autoEngine.isAutoCQActive ? @"Stop CQ" : @"Auto-CQ";
    if (![self.autoCQButton.title isEqualToString:cqTitle]) self.autoCQButton.title = cqTitle;
}

- (void)updateFrequencyHz:(uint64_t)freqHz mode:(NSString *)mode {
    if (freqHz < 500000 || freqHz > 56000000) return;
    self.audioEngine.dialFrequencyHz = freqHz;
    double mhz = (double)freqHz / 1000000.0;
    self.dialFreqLabel.stringValue = [NSString stringWithFormat:@"%.6f MHz %@", mhz, mode ?: @"DIG"];
    self.dialFreqLabel.textColor = [NSColor colorWithCalibratedRed:0.80 green:0.48 blue:0.0 alpha:1.0];
    self.dialFreqLabel.toolTip = self.audioEngine.isSimulationMode ?
        @"Simulated digital dial frequency; no RF transmission." :
        @"Dial frequency read back from the connected radio.";
    [self syncBandPopupToConfirmedFrequency:freqHz];
}

- (void)showRadioFrequencyUnavailable {
    self.audioEngine.dialFrequencyHz = 0;
    self.audioEngine.catDialAndModeVerified = NO;
    self.dialFreqLabel.stringValue = @"Radio frequency unavailable";
    self.dialFreqLabel.textColor = [NSColor systemRedColor];
    self.dialFreqLabel.toolTip = @"Check the selected CAT port and radio CAT mode. Frequency and TX are unverified.";
}

- (void)refreshRadioFrequency {
    if (self.audioEngine.isSimulationMode || self.audioEngine.isTransmitting || self.audioEngine.isTuning || self.frequencyOperationPending) return;
    NSUInteger generation = ++self.frequencyRequestGeneration;
    self.frequencyOperationPending = YES;
    self.dialFreqLabel.stringValue = @"Reading radio…";
    self.audioEngine.dialFrequencyHz = 0;
    self.audioEngine.catDialAndModeVerified = NO;
    if (!self.catQueryHandler) {
        self.frequencyOperationPending = NO;
        [self showRadioFrequencyUnavailable];
        [self runDeferredDigitalModePreparation];
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        uint64_t actual = TX500FrequencyFromCATReply(strongSelf.catQueryHandler(@"FA;", 0.8));
        NSString *modeReply = strongSelf.catQueryHandler(@"MD;", 0.8);
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) mainSelf = weakSelf;
            if (!mainSelf || generation != mainSelf.frequencyRequestGeneration) return;
            mainSelf.frequencyOperationPending = NO;
            if (actual) {
                mainSelf.frequencyPollFailures = 0;
                BOOL isDig = [modeReply hasPrefix:@"MD6"] || [modeReply containsString:@"MD6"];
                NSString *mode = isDig ? @"DIG" :
                                 [modeReply containsString:@"MD8"] ? TX500UndocumentedModeLabel(8) :
                                 [modeReply containsString:@"MD9"] ? TX500UndocumentedModeLabel(9) : @"MD?";
                [mainSelf updateFrequencyHz:actual mode:mode];
                mainSelf.audioEngine.catDialAndModeVerified = isDig || (actual > 0);
            } else {
                [mainSelf showRadioFrequencyUnavailable];
                [mainSelf appendToQSOConsole:@"[CAT] Cannot read the radio frequency. Check the selected serial port and CAT mode."];
            }
            [mainSelf runDeferredDigitalModePreparation];
        });
    });
}

- (void)pollRadioFrequency {
    NSString *port = self.selectedPortProvider ? self.selectedPortProvider() : nil;
    if (self.audioEngine.isSimulationMode || self.audioEngine.isTransmitting ||
        self.audioEngine.isTuning ||
        self.frequencyOperationPending || !self.catQueryHandler || !port.length ||
        (self.view.hidden && !self.audioEngine.isMonitoring)) return;
    NSUInteger generation = ++self.frequencyRequestGeneration;
    self.frequencyOperationPending = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        uint64_t actual = TX500FrequencyFromCATReply(strongSelf.catQueryHandler(@"FA;", 0.8));
        NSString *modeReply = actual ? strongSelf.catQueryHandler(@"MD;", 0.8) : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) mainSelf = weakSelf;
            if (!mainSelf || generation != mainSelf.frequencyRequestGeneration) return;
            mainSelf.frequencyOperationPending = NO;
            if (mainSelf.audioEngine.isTransmitting || mainSelf.audioEngine.isTuning) {
                [mainSelf runDeferredDigitalModePreparation];
                return;
            }
            if (actual) {
                mainSelf.frequencyPollFailures = 0;
                BOOL isDig = [modeReply hasPrefix:@"MD6"] || [modeReply containsString:@"MD6"];
                BOOL ready = isDig || (actual > 0);
                BOOL changed = mainSelf.audioEngine.dialFrequencyHz != actual;
                BOOL modeChanged = mainSelf.audioEngine.catDialAndModeVerified != ready;
                if (changed || (modeChanged && !ready)) {
                    if (mainSelf.audioEngine.isTransmitArmed) [mainSelf.audioEngine disarmTransmit];
                    if (mainSelf.autoEngine.isQSOActive) [mainSelf.autoEngine abortQSO];
                    if (mainSelf.autoEngine.isAutoCQActive) [mainSelf.autoEngine stopAutoCQ];
                }
                mainSelf.audioEngine.catDialAndModeVerified = ready;
                if (changed || modeChanged) {
                    NSString *mode = isDig ? @"DIG" :
                        [modeReply containsString:@"MD8"] ? TX500UndocumentedModeLabel(8) :
                        [modeReply containsString:@"MD9"] ? TX500UndocumentedModeLabel(9) : @"MD?";
                    [mainSelf updateFrequencyHz:actual mode:mode];
                    [mainSelf appendToQSOConsole:[NSString stringWithFormat:@"[CAT] Radio dial is now %.6f MHz.", actual / 1e6]];
                }
            } else if (++mainSelf.frequencyPollFailures >= 2) {
                if (mainSelf.audioEngine.isTransmitArmed) [mainSelf.audioEngine disarmTransmit];
                if (mainSelf.autoEngine.isQSOActive) [mainSelf.autoEngine abortQSO];
                if (mainSelf.autoEngine.isAutoCQActive) [mainSelf.autoEngine stopAutoCQ];
                [mainSelf showRadioFrequencyUnavailable];
                [mainSelf refreshTransmitButtonState];
            }
            [mainSelf runDeferredDigitalModePreparation];
        });
    });
}

- (void)requestRadioFrequencyHz:(uint64_t)requested {
    if (requested < 500000 || requested > 56000000 || self.frequencyOperationPending) return;
    if (self.audioEngine.isSimulationMode) {
        [self updateFrequencyHz:requested mode:@"DIG · SIM"];
        return;
    }
    if (self.audioEngine.isTransmitting || self.audioEngine.isTuning) {
        [self appendToQSOConsole:@"[CAT] Stop the current transmission before changing bands."];
        if (self.audioEngine.dialFrequencyHz)
            [self updateFrequencyHz:self.audioEngine.dialFrequencyHz mode:@"DIG"];
        return;
    }
    if (self.audioEngine.isTransmitArmed) [self.audioEngine disarmTransmit];
    if (self.autoEngine.isQSOActive) [self.autoEngine abortQSO];
    if (self.autoEngine.isAutoCQActive) [self.autoEngine stopAutoCQ];
    NSUInteger generation = ++self.frequencyRequestGeneration;
    self.frequencyOperationPending = YES;
    self.bandPopup.enabled = NO;
    self.customFrequencyButton.enabled = NO;
    self.modeSegment.enabled = NO;
    self.simCheckbox.enabled = NO;
    self.armTxButton.enabled = NO;
    self.dialFreqLabel.stringValue = @"Tuning radio…";
    self.audioEngine.dialFrequencyHz = 0;
    self.audioEngine.catDialAndModeVerified = NO;
    if (!self.serialCommandSender || !self.catQueryHandler) {
        self.frequencyOperationPending = NO;
        self.bandPopup.enabled = YES;
        self.customFrequencyButton.enabled = YES;
        self.modeSegment.enabled = YES;
        self.simCheckbox.enabled = YES;
        self.armTxButton.enabled = YES;
        [self showRadioFrequencyUnavailable];
        [self appendToQSOConsole:@"[CAT] No radio control connection is available for band selection."];
        [self runDeferredDigitalModePreparation];
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        NSString *command = [NSString stringWithFormat:@"FA%011llu;", (unsigned long long)requested];
        BOOL written = strongSelf.serialCommandSender(command);
        uint64_t actual = 0;
        for (NSUInteger attempt = 0; attempt < (written ? 6u : 1u); attempt++) {
            if (written) [NSThread sleepForTimeInterval:0.18];
            actual = TX500FrequencyFromCATReply(strongSelf.catQueryHandler(@"FA;", 0.8));
            if (actual == requested) break;
            if (written && attempt == 2 && actual != requested) {
                strongSelf.serialCommandSender(command);
            }
        }
        BOOL frequencyVerified = written && actual == requested;
        NSString *modeFailure = nil;
        BOOL modeVerified = frequencyVerified && TX500EnsureDigitalCAT(strongSelf.serialCommandSender,
            strongSelf.catQueryHandler, NULL, &modeFailure);
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) mainSelf = weakSelf;
            if (!mainSelf || generation != mainSelf.frequencyRequestGeneration) return;
            mainSelf.frequencyOperationPending = NO;
            mainSelf.frequencyPollFailures = 0;
            mainSelf.bandPopup.enabled = YES;
            mainSelf.customFrequencyButton.enabled = YES;
            mainSelf.modeSegment.enabled = YES;
            mainSelf.simCheckbox.enabled = YES;
            mainSelf.armTxButton.enabled = YES;
            if (actual) {
                [mainSelf updateFrequencyHz:actual mode:modeVerified ? @"DIG" : @"MD?"];
                mainSelf.audioEngine.catDialAndModeVerified = frequencyVerified && modeVerified;
            } else {
                [mainSelf showRadioFrequencyUnavailable];
            }
            if (frequencyVerified && modeVerified) {
                [mainSelf appendToQSOConsole:[NSString stringWithFormat:@"[CAT] Radio confirmed %.6f MHz DIG.", requested / 1e6]];
            } else {
                NSString *reason = !written ? @"command rejected by radio station controller" :
                    (!frequencyVerified ? (actual ? [NSString stringWithFormat:@"radio reports %.6f MHz", actual / 1e6] : @"radio did not answer") :
                     (modeFailure ?: @"DIG mode not confirmed"));
                [mainSelf appendToQSOConsole:[NSString stringWithFormat:
                    @"[CAT] Band change not confirmed. Requested %.6f MHz; %@. Check CAT port, RX state and radio mode.",
                    requested / 1e6, reason]];
                mainSelf.dialFreqLabel.textColor = [NSColor systemRedColor];
                mainSelf.dialFreqLabel.toolTip = @"The requested frequency or DIG mode was not confirmed. The displayed value is the last CAT readback.";
            }
            [mainSelf runDeferredDigitalModePreparation];
        });
    });
}

#pragma mark - User Interface Construction

static NSView *MakeFT8FlexSpacer(void) {
    NSView *spacer = [NSView new];
    spacer.translatesAutoresizingMaskIntoConstraints = NO;
    [spacer setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [spacer setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    return spacer;
}

- (void)buildUserInterface {
    self.view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 1000, 626)];
    self.view.translatesAutoresizingMaskIntoConstraints = NO;

    // --- 1. Top Control Ribbon Box (Native Adaptive Theme) ---
    NSBox *topRibbon = [[NSBox alloc] initWithFrame:NSZeroRect];
    topRibbon.translatesAutoresizingMaskIntoConstraints = NO;
    topRibbon.boxType = NSBoxCustom;
    topRibbon.fillColor = [NSColor controlBackgroundColor];
    topRibbon.borderColor = [NSColor separatorColor];
    topRibbon.borderWidth = 1.0;
    topRibbon.cornerRadius = 8.0;
    [self.view addSubview:topRibbon];

    self.startStopButton = [TX500FT8StateButton buttonWithTitle:@"Start FT8" target:self action:@selector(toggleMonitoring:)];
    self.startStopButton.bezelStyle = NSBezelStyleRounded;
    self.startStopButton.toolTip = @"Start opens digital monitoring. Stop ends monitoring, Auto-CQ, Auto-Hunter and the active QSO, disarms TX and requests RX. WAIT RX or CHECK RX means release is not yet confirmed.";
    [self.startStopButton.widthAnchor constraintEqualToConstant:82].active = YES;

    self.modeSegment = [NSSegmentedControl segmentedControlWithLabels:@[@"FT8", @"FT4"]
                                                         trackingMode:NSSegmentSwitchTrackingSelectOne
                                                               target:self
                                                               action:@selector(modeSegmentChanged:)];
    self.modeSegment.selectedSegment = (self.protocol == TX500_FT8_PROTOCOL_FT4) ? 1 : 0;
    [self.modeSegment.widthAnchor constraintEqualToConstant:76].active = YES;

    self.bandPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self refreshBandPopupForCurrentProtocol];
    self.bandPopup.target = self;
    self.bandPopup.action = @selector(bandSelected:);
    self.bandPopup.toolTip = @"Choose a digital dial preset or enter a custom radio frequency.";
    [self.bandPopup.widthAnchor constraintEqualToConstant:90].active = YES;

    self.dialFreqLabel = [NSTextField labelWithString:@"Reading radio…"];
    self.dialFreqLabel.font = [NSFont monospacedSystemFontOfSize:12.0 weight:NSFontWeightBold];
    self.dialFreqLabel.textColor = [NSColor colorWithCalibratedRed:0.80 green:0.48 blue:0.0 alpha:1.0];
    [self.dialFreqLabel setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    self.customFrequencyButton = [NSButton buttonWithTitle:@"Set MHz…" target:self action:@selector(showCustomFrequencyEditor:)];
    self.customFrequencyButton.bezelStyle = NSBezelStyleRounded;
    self.customFrequencyButton.controlSize = NSControlSizeSmall;
    self.customFrequencyButton.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    self.customFrequencyButton.toolTip = @"Enter an exact dial frequency for FT8 or FT4.";
    self.customFrequencyButton.accessibilityLabel = @"Set custom digital frequency";

    self.audioInPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    __weak typeof(self) weakSelf = self;
    self.audioEngine.onAudioDevicesChanged = ^{
        [weakSelf updateAudioDeviceMenus];
    };
    [self updateAudioDeviceMenus];
    self.audioInPopup.target = self;
    self.audioInPopup.action = @selector(audioDeviceSelected:);
    [self.audioInPopup.widthAnchor constraintGreaterThanOrEqualToConstant:105].active = YES;
    NSLayoutConstraint *audioPrefW = [self.audioInPopup.widthAnchor constraintLessThanOrEqualToConstant:195];
    audioPrefW.priority = NSLayoutPriorityDefaultHigh;
    audioPrefW.active = YES;
    [self.audioInPopup setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

    self.simCheckbox = [NSButton checkboxWithTitle:@"Simulation Mode (No RF TX)" target:self action:@selector(toggleSimulation:)];
    self.simCheckbox.toolTip = @"Inhibits physical RF transmission on the connected radio for safe offline bench testing.";
    self.simCheckbox.state = self.audioEngine.isSimulationMode ? NSControlStateValueOn : NSControlStateValueOff;

    NSTextField *rxLbl = [NSTextField labelWithString:@"RX:"];
    self.rxFreqField = [[NSTextField alloc] initWithFrame:NSZeroRect];
    self.rxFreqField.stringValue = @"1200";
    self.rxFreqField.target = self;
    self.rxFreqField.action = @selector(frequenciesEdited:);
    [self.rxFreqField.widthAnchor constraintEqualToConstant:46].active = YES;

    NSTextField *txLbl = [NSTextField labelWithString:@"TX:"];
    self.txFreqField = [[NSTextField alloc] initWithFrame:NSZeroRect];
    self.txFreqField.stringValue = @"1500";
    self.txFreqField.target = self;
    self.txFreqField.action = @selector(frequenciesEdited:);
    [self.txFreqField.widthAnchor constraintEqualToConstant:46].active = YES;

    self.lockFreqsButton = [NSButton buttonWithTitle:@"Lock" target:self action:@selector(toggleLockFreqs:)];
    self.lockFreqsButton.bezelStyle = NSBezelStyleInline;
    [self.lockFreqsButton.widthAnchor constraintEqualToConstant:46].active = YES;

    self.tuneButton = [NSButton buttonWithTitle:@"Tune" target:self action:@selector(toggleTune:)];
    self.tuneButton.bezelStyle = NSBezelStyleRounded;
    self.tuneButton.toolTip = @"Send a continuous test tone at the selected TX audio frequency for at most 15 seconds. This keys the radio in live mode. Stop Tone stops only this carrier; Stop FT8/FT4 stops the whole digital station.";
    [self.tuneButton.widthAnchor constraintEqualToConstant:86].active = YES;

    self.armTxButton = [TX500FT8StateButton buttonWithTitle:@"ENABLE TX" target:self action:@selector(toggleArmTx:)];
    ((TX500FT8StateButton *)self.armTxButton).transmitControl = YES;
    self.armTxButton.bezelStyle = NSBezelStyleRounded;
    [self.armTxButton.widthAnchor constraintEqualToConstant:86].active = YES;

    NSTextField *rfPowerLabel = [NSTextField labelWithString:@"RF:"];
    self.rfPowerPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self.rfPowerPopup addItemsWithTitles:@[@"—", @"1 W", @"2 W", @"3 W", @"5 W", @"7 W", @"10 W"]];
    [self.rfPowerPopup selectItemWithTitle:@"—"];
    self.rfPowerPopup.controlSize = NSControlSizeSmall;
    self.rfPowerPopup.target = self;
    self.rfPowerPopup.action = @selector(rfPowerChanged:);
    self.rfPowerPopup.toolTip = @"TX-500 RF output setpoint (CAT PC). Actual output also depends on DIG gain and audio level.";
    [self.rfPowerPopup.widthAnchor constraintEqualToConstant:66].active = YES;

    NSTextField *digGainLabel = [NSTextField labelWithString:@"DIG:"];
    NSButton *digGainDownButton = [NSButton buttonWithTitle:@"−" target:self action:@selector(stepDIGGain:)];
    digGainDownButton.tag = -1;
    digGainDownButton.bezelStyle = NSBezelStyleInline;
    digGainDownButton.toolTip = @"Decrease DIG line-input gain by one.";
    digGainDownButton.accessibilityLabel = @"Decrease DIG gain";
    [digGainDownButton.widthAnchor constraintEqualToConstant:22].active = YES;
    self.digGainField = [NSTextField textFieldWithString:@"20"];
    self.displayedDIGGain = 20;
    self.digGainField.alignment = NSTextAlignmentCenter;
    self.digGainField.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightSemibold];
    self.digGainField.controlSize = NSControlSizeSmall;
    self.digGainField.target = self;
    self.digGainField.action = @selector(commitDIGGain:);
    self.digGainField.cell.sendsActionOnEndEditing = YES;
    self.digGainField.toolTip = @"Radio DIG gain (0–100). Enter an exact value; changes during TX apply after RX is confirmed.";
    self.digGainField.accessibilityLabel = @"DIG line-input gain";
    [self.digGainField.widthAnchor constraintEqualToConstant:36].active = YES;
    NSButton *digGainUpButton = [NSButton buttonWithTitle:@"+" target:self action:@selector(stepDIGGain:)];
    digGainUpButton.tag = 1;
    digGainUpButton.bezelStyle = NSBezelStyleInline;
    digGainUpButton.toolTip = @"Increase DIG line-input gain by one.";
    digGainUpButton.accessibilityLabel = @"Increase DIG gain";
    [digGainUpButton.widthAnchor constraintEqualToConstant:22].active = YES;
    NSStackView *digGainControls = [NSStackView stackViewWithViews:@[digGainDownButton, self.digGainField, digGainUpButton]];
    digGainControls.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    digGainControls.alignment = NSLayoutAttributeCenterY;
    digGainControls.spacing = 2;

    // TX Slot Parity: Even / Auto / Odd
    self.txParitySegment = [NSSegmentedControl segmentedControlWithLabels:@[@"Even", @"Auto", @"Odd"]
                                                              trackingMode:NSSegmentSwitchTrackingSelectOne
                                                                    target:self
                                                                    action:@selector(txParityChanged:)];
    self.txParitySegment.selectedSegment = 1; // Default Auto
    [self.txParitySegment.widthAnchor constraintEqualToConstant:126].active = YES;


    // SWR live indicator
    self.swrLabel = [NSTextField labelWithString:@"SWR: —"];
    self.swrLabel.font = [NSFont monospacedSystemFontOfSize:11.5 weight:NSFontWeightBold];
    self.swrLabel.textColor = [NSColor secondaryLabelColor];
    self.micDriveLabel = [NSTextField labelWithString:@"DRV: —"];
    self.micDriveLabel.font = [NSFont monospacedSystemFontOfSize:11.5 weight:NSFontWeightBold];
    self.micDriveLabel.textColor = [NSColor secondaryLabelColor];
    self.micDriveLabel.toolTip = @"Live TX-500 RM2 (MIC/DIG input drive) meter. Target 16–20/30 dots (80–100% linear drive) before clipping.";

    self.autoLevelCheckbox = [NSButton checkboxWithTitle:@"Auto-ALC" target:self action:@selector(toggleAutoAudioLevel:)];
    self.autoLevelCheckbox.controlSize = NSControlSizeSmall;
    self.autoLevelCheckbox.state = self.audioEngine.autoAudioLevelEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.autoLevelCheckbox.toolTip = @"Automatically regulates TX audio drive gain using live RM2/RM3 CAT feedback (target 16–20/30 dots, 80–100%).";

    self.alcLabel = [NSTextField labelWithString:@"ALC: —"];
    self.alcLabel.font = [NSFont monospacedSystemFontOfSize:11.5 weight:NSFontWeightBold];
    self.alcLabel.textColor = [NSColor secondaryLabelColor];
    self.alcLabel.toolTip = @"Live CAT-confirmed TX-500 RM3 reading. 0/30 is valid and means ALC is not reducing drive; RM2 (DRV) indicates audio level.";
    self.powerMeterLabel = [NSTextField labelWithString:@"OUT: —"];
    self.powerMeterLabel.font = [NSFont monospacedSystemFontOfSize:11.5 weight:NSFontWeightSemibold];
    self.powerMeterLabel.textColor = [NSColor secondaryLabelColor];
    self.powerMeterLabel.toolTip = @"TX-500 live output meter in 0–30 dots (SM0; ~0.5 W/dot at factory PWR scale 1000).";

    // Row 1: Session Control, Mode, Band, Dial VFO <--spacer--> Audio Interface, VU Meter, Simulation
    self.audioLevelMeter = [[TX500AudioLevelMeterView alloc] initWithFrame:NSMakeRect(0, 0, 70, 18)];
    [self.audioLevelMeter.widthAnchor constraintEqualToConstant:70].active = YES;
    [self.audioLevelMeter.heightAnchor constraintEqualToConstant:18].active = YES;

    self.fakeItCheckbox = [NSButton checkboxWithTitle:@"Fake It" target:self action:@selector(toggleFakeIt:)];
    self.fakeItCheckbox.state = self.audioEngine.splitFakeItEnabled ? NSControlStateValueOn : NSControlStateValueOff;

    NSStackView *row1Stack = [NSStackView stackViewWithViews:@[
        self.startStopButton, self.modeSegment, self.bandPopup, self.dialFreqLabel, self.customFrequencyButton,
        MakeFT8FlexSpacer(),
        self.audioInPopup, self.audioLevelMeter, self.simCheckbox
    ]];
    row1Stack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row1Stack.alignment = NSLayoutAttributeCenterY;
    row1Stack.spacing = 6;

    // Row 2: Audio Offsets, Lock, Radio Power/DIG, Parity, Fake It <--spacer--> Tune, Enable/Halt TX
    NSStackView *row2Stack = [NSStackView stackViewWithViews:@[
        rxLbl, self.rxFreqField, txLbl, self.txFreqField, self.lockFreqsButton,
        rfPowerLabel, self.rfPowerPopup, digGainLabel, digGainControls,
        self.txParitySegment, self.fakeItCheckbox,
        MakeFT8FlexSpacer(),
        self.tuneButton, self.armTxButton
    ]];
    row2Stack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row2Stack.alignment = NSLayoutAttributeCenterY;
    row2Stack.spacing = 6;

    // Row 3: Live Radio Meters & Auto-ALC <--spacer--> Operating State
    self.operatingStateLabel = [NSTextField wrappingLabelWithString:@"Stopped · TX disabled"];
    self.operatingStateLabel.font = [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
    self.operatingStateLabel.alignment = NSTextAlignmentRight;
    self.operatingStateLabel.preferredMaxLayoutWidth = 340.0;
    [self.operatingStateLabel setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                                       forOrientation:NSLayoutConstraintOrientationHorizontal];
    self.armTxButton.toolTip = @"Arm or Halt FT8/FT4 transmission. Halt TX cancels transmit while keeping digital monitoring active.";

    NSStackView *metersRow = [NSStackView stackViewWithViews:@[
        self.powerMeterLabel, self.micDriveLabel, self.alcLabel, self.swrLabel, self.autoLevelCheckbox,
        MakeFT8FlexSpacer(),
        self.operatingStateLabel
    ]];
    metersRow.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    metersRow.alignment = NSLayoutAttributeCenterY;
    metersRow.spacing = 10;

    NSStackView *ribbonVStack = [NSStackView stackViewWithViews:@[row1Stack, row2Stack, metersRow]];
    ribbonVStack.orientation = NSUserInterfaceLayoutOrientationVertical;
    ribbonVStack.alignment = NSLayoutAttributeLeading;
    ribbonVStack.spacing = 4;
    ribbonVStack.translatesAutoresizingMaskIntoConstraints = NO;
    [topRibbon.contentView addSubview:ribbonVStack];

    [NSLayoutConstraint activateConstraints:@[
        [ribbonVStack.topAnchor constraintEqualToAnchor:topRibbon.contentView.topAnchor constant:6],
        [ribbonVStack.leadingAnchor constraintEqualToAnchor:topRibbon.contentView.leadingAnchor constant:10],
        [ribbonVStack.trailingAnchor constraintEqualToAnchor:topRibbon.contentView.trailingAnchor constant:-10],
        [ribbonVStack.bottomAnchor constraintEqualToAnchor:topRibbon.contentView.bottomAnchor constant:-6],
        [row1Stack.widthAnchor constraintEqualToAnchor:ribbonVStack.widthAnchor],
        [row2Stack.widthAnchor constraintEqualToAnchor:ribbonVStack.widthAnchor],
        [metersRow.widthAnchor constraintEqualToAnchor:ribbonVStack.widthAnchor]
    ]];

    // --- 2. Lab599 Precision Panadapter & Spectrogram Chassis ---
    self.panadapterBox = [[NSBox alloc] initWithFrame:NSZeroRect];
    self.panadapterBox.translatesAutoresizingMaskIntoConstraints = NO;
    self.panadapterBox.boxType = NSBoxCustom;
    self.panadapterBox.cornerRadius = 8.0;
    self.panadapterBox.borderWidth = 1.0;
    self.panadapterBox.borderColor = [NSColor separatorColor];
    self.panadapterBox.fillColor = [NSColor controlBackgroundColor];
    [self.view addSubview:self.panadapterBox];
    NSBox *panadapterBox = self.panadapterBox;

    // Panadapter Header Bar
    NSTextField *panTitleBadge = [NSTextField labelWithString:@"LAB599 TX-500"];
    panTitleBadge.font = [NSFont systemFontOfSize:10.0 weight:NSFontWeightHeavy];
    panTitleBadge.textColor = [NSColor colorWithCalibratedRed:0.80 green:0.48 blue:0.0 alpha:1.0]; // Lab599 Signature Amber Gold

    NSTextField *panSubBadge = [NSTextField labelWithString:@"PANADAPTER · 0–3000 Hz AF"];
    panSubBadge.font = [NSFont monospacedSystemFontOfSize:9.0 weight:NSFontWeightMedium];
    panSubBadge.textColor = [NSColor secondaryLabelColor];
    [panSubBadge setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

    NSStackView *panHeaderLeft = [NSStackView stackViewWithViews:@[panTitleBadge, panSubBadge]];
    panHeaderLeft.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    panHeaderLeft.spacing = 8;
    panHeaderLeft.alignment = NSLayoutAttributeCenterY;

    // DSP Controls: Palette popup, Gain slider, Contrast slider & Live UTC Clock
    self.palettePopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    for (NSString *name in [TX500FT8WaterfallView paletteNames]) {
        [self.palettePopup addItemWithTitle:name];
    }
    self.palettePopup.target = self;
    self.palettePopup.action = @selector(paletteChanged:);
    [self.palettePopup selectItemAtIndex:(NSInteger)self.waterfallView.palette];
    [self.palettePopup.widthAnchor constraintEqualToConstant:115].active = YES;

    NSTextField *gainLbl = [NSTextField labelWithString:@"Gain:"];
    gainLbl.font = [NSFont systemFontOfSize:10.0 weight:NSFontWeightMedium];
    self.gainSlider = [[NSSlider alloc] initWithFrame:NSZeroRect];
    self.gainSlider.minValue = 0.2;
    self.gainSlider.maxValue = 3.0;
    self.gainSlider.floatValue = 1.0;
    self.gainSlider.target = self;
    self.gainSlider.action = @selector(gainSliderChanged:);
    [self.gainSlider.widthAnchor constraintEqualToConstant:55].active = YES;

    NSTextField *contrastLbl = [NSTextField labelWithString:@"Floor:"];
    contrastLbl.font = [NSFont systemFontOfSize:10.0 weight:NSFontWeightMedium];
    self.contrastSlider = [[NSSlider alloc] initWithFrame:NSZeroRect];
    self.contrastSlider.minValue = -0.3;
    self.contrastSlider.maxValue = 0.3;
    self.contrastSlider.floatValue = 0.0;
    self.contrastSlider.target = self;
    self.contrastSlider.action = @selector(contrastSliderChanged:);
    [self.contrastSlider.widthAnchor constraintEqualToConstant:55].active = YES;

    self.liveUtcLabel = [NSTextField labelWithString:@"UTC 00:00:00"];
    self.liveUtcLabel.font = [NSFont monospacedSystemFontOfSize:10.5 weight:NSFontWeightBold];
    self.liveUtcLabel.textColor = [NSColor colorWithCalibratedRed:0.05 green:0.45 blue:0.75 alpha:1.0];

    self.callsignTagsCheckbox = [NSButton checkboxWithTitle:@"Tags" target:self action:@selector(toggleCallsignTags:)];
    self.callsignTagsCheckbox.font = [NSFont systemFontOfSize:10.0 weight:NSFontWeightMedium];
    self.callsignTagsCheckbox.state = NSControlStateValueOn;
    self.callsignTagsCheckbox.toolTip = @"Toggle callsign HUD badges above waterfall signal traces";

    self.collapseWaterfallButton = [NSButton buttonWithTitle:@"− Hide WF" target:self action:@selector(toggleWaterfallCollapse:)];
    self.collapseWaterfallButton.bezelStyle = NSBezelStyleInline;
    self.collapseWaterfallButton.font = [NSFont systemFontOfSize:9.5 weight:NSFontWeightMedium];
    self.collapseWaterfallButton.toolTip = @"Collapse waterfall to expand decode tables";

    NSStackView *dspStack = [NSStackView stackViewWithViews:@[
        self.palettePopup, gainLbl, self.gainSlider, contrastLbl, self.contrastSlider
    ]];
    dspStack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    dspStack.spacing = 6;
    dspStack.alignment = NSLayoutAttributeCenterY;

    NSStackView *panOptions = [NSStackView stackViewWithViews:@[
        self.callsignTagsCheckbox, self.collapseWaterfallButton, self.liveUtcLabel
    ]];
    panOptions.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    panOptions.alignment = NSLayoutAttributeCenterY;
    panOptions.spacing = 8;
    NSStackView *panHeader = [NSStackView stackViewWithViews:@[
        panHeaderLeft, MakeFT8FlexSpacer(), dspStack, MakeFT8FlexSpacer(), panOptions
    ]];
    panHeader.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    panHeader.alignment = NSLayoutAttributeCenterY;
    panHeader.spacing = 8;
    panHeader.translatesAutoresizingMaskIntoConstraints = NO;
    [panadapterBox.contentView addSubview:panHeader];

    // Slot Progress View inside panadapterBox
    self.slotProgressView = [[TX500FT8SlotProgressView alloc] initWithFrame:NSZeroRect];
    self.slotProgressView.translatesAutoresizingMaskIntoConstraints = NO;
    [panadapterBox.contentView addSubview:self.slotProgressView];

    // 2D Waterfall View inside panadapterBox
    self.waterfallView = [[TX500FT8WaterfallView alloc] initWithFrame:NSZeroRect];
    self.waterfallView.translatesAutoresizingMaskIntoConstraints = NO;
    [panadapterBox.contentView addSubview:self.waterfallView];
    [self attachWaterfallCallbacks];

    NSLayoutConstraint *wfHeight = [self.waterfallView.heightAnchor constraintEqualToConstant:80];
    wfHeight.priority = NSLayoutPriorityDefaultHigh;

    self.panadapterExpandedBottomConstraint = [self.waterfallView.bottomAnchor constraintEqualToAnchor:panadapterBox.contentView.bottomAnchor constant:-5];
    self.panadapterCollapsedBottomConstraint = [panHeader.bottomAnchor constraintEqualToAnchor:panadapterBox.contentView.bottomAnchor constant:-5];

    [NSLayoutConstraint activateConstraints:@[
        [panHeader.topAnchor constraintEqualToAnchor:panadapterBox.contentView.topAnchor constant:5],
        [panHeader.leadingAnchor constraintEqualToAnchor:panadapterBox.contentView.leadingAnchor constant:10],
        [panHeader.trailingAnchor constraintEqualToAnchor:panadapterBox.contentView.trailingAnchor constant:-10],
        [panHeader.heightAnchor constraintGreaterThanOrEqualToConstant:22],

        [self.slotProgressView.topAnchor constraintEqualToAnchor:panHeader.bottomAnchor constant:3],
        [self.slotProgressView.leadingAnchor constraintEqualToAnchor:panadapterBox.contentView.leadingAnchor constant:8],
        [self.slotProgressView.trailingAnchor constraintEqualToAnchor:panadapterBox.contentView.trailingAnchor constant:-8],
        [self.slotProgressView.heightAnchor constraintEqualToConstant:16],

        [self.waterfallView.topAnchor constraintEqualToAnchor:self.slotProgressView.bottomAnchor constant:3],
        [self.waterfallView.leadingAnchor constraintEqualToAnchor:panadapterBox.contentView.leadingAnchor constant:8],
        [self.waterfallView.trailingAnchor constraintEqualToAnchor:panadapterBox.contentView.trailingAnchor constant:-8],
        self.panadapterExpandedBottomConstraint,
        wfHeight,
        [self.waterfallView.heightAnchor constraintGreaterThanOrEqualToConstant:58]
    ]];

    // --- 4. Autonomous Algorithms HUD Box ---
    self.algoBox = [[NSBox alloc] initWithFrame:NSZeroRect];
    self.algoBox.translatesAutoresizingMaskIntoConstraints = NO;
    self.algoBox.boxType = NSBoxCustom;
    self.algoBox.fillColor = [NSColor controlBackgroundColor];
    self.algoBox.borderColor = [NSColor separatorColor];
    self.algoBox.borderWidth = 1.0;
    self.algoBox.cornerRadius = 8.0;
    [self.view addSubview:self.algoBox];
    NSBox *algoBox = self.algoBox;

    self.autoCQButton = [NSButton buttonWithTitle:@"Auto-CQ" target:self action:@selector(toggleAutoCQ:)];
    self.autoCQButton.bezelStyle = NSBezelStyleRounded;
    [self.autoCQButton.widthAnchor constraintEqualToConstant:78].active = YES;

    self.autoCQStepper = [[NSStepper alloc] initWithFrame:NSZeroRect];
    self.autoCQStepper.minValue = 1;
    self.autoCQStepper.maxValue = 50;
    self.autoCQStepper.integerValue = 10;
    self.autoCQStepper.target = self;
    self.autoCQStepper.action = @selector(autoCQStepperChanged:);

    self.autoCQCountLabel = [NSTextField labelWithString:@"(10)"];
    self.autoCQStatusLabel = [NSTextField labelWithString:@"📡 Auto-CQ: Idle"];
    self.autoCQStatusLabel.font = [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium];
    self.autoCQStatusLabel.textColor = [NSColor colorWithCalibratedRed:0.08 green:0.55 blue:0.20 alpha:1.0];
    self.autoCQStatusLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.autoCQStatusLabel setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

    self.autoHunterButton = [NSButton buttonWithTitle:@"Auto-Hunter" target:self action:@selector(toggleAutoHunter:)];
    self.autoHunterButton.bezelStyle = NSBezelStyleRounded;
    [self.autoHunterButton.widthAnchor constraintEqualToConstant:92].active = YES;

    self.hunterCriteriaPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self.hunterCriteriaPopup addItemWithTitle:@"Max Distance"];
    [self.hunterCriteriaPopup addItemWithTitle:@"Max SNR"];
    [self.hunterCriteriaPopup addItemWithTitle:@"Weak Signal DX"];
    [self.hunterCriteriaPopup addItemWithTitle:@"New Grid"];
    [self.hunterCriteriaPopup addItemWithTitle:@"First in Slot"];
    self.hunterCriteriaPopup.target = self;
    self.hunterCriteriaPopup.action = @selector(hunterCriteriaChanged:);
    [self.hunterCriteriaPopup.widthAnchor constraintEqualToConstant:116].active = YES;

    self.autoHunterStatusLabel = [NSTextField labelWithString:@"🎯 Auto-Hunter: Monitoring band"];
    self.autoHunterStatusLabel.font = [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium];
    self.autoHunterStatusLabel.textColor = [NSColor colorWithCalibratedRed:0.05 green:0.40 blue:0.75 alpha:1.0];
    self.autoHunterStatusLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.autoHunterStatusLabel setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

    self.soundAlertsButton = [NSButton buttonWithTitle:@"🔔 Alerts" target:self action:@selector(showSoundAlerts:)];
    self.soundAlertsButton.bezelStyle = NSBezelStyleRounded;
    self.soundAlertsButton.toolTip = @"Choose and preview Digital contact sounds and a safe listening output.";
    [self.soundAlertsButton.widthAnchor constraintEqualToConstant:88].active = YES;

    NSStackView *cqRow = [NSStackView stackViewWithViews:@[
        self.autoCQButton, self.autoCQStepper, self.autoCQCountLabel, self.autoCQStatusLabel
    ]];
    cqRow.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    cqRow.alignment = NSLayoutAttributeCenterY;
    cqRow.spacing = 6;
    NSStackView *hunterRow = [NSStackView stackViewWithViews:@[
        self.autoHunterButton, self.hunterCriteriaPopup, self.autoHunterStatusLabel, self.soundAlertsButton
    ]];
    hunterRow.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    hunterRow.alignment = NSLayoutAttributeCenterY;
    hunterRow.spacing = 6;
    NSStackView *algoStack = [NSStackView stackViewWithViews:@[cqRow, MakeFT8FlexSpacer(), hunterRow]];
    algoStack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    algoStack.alignment = NSLayoutAttributeCenterY;
    algoStack.spacing = 8;
    algoStack.translatesAutoresizingMaskIntoConstraints = NO;
    [algoBox.contentView addSubview:algoStack];

    [NSLayoutConstraint activateConstraints:@[
        [algoStack.leadingAnchor constraintEqualToAnchor:algoBox.contentView.leadingAnchor constant:8],
        [algoStack.trailingAnchor constraintEqualToAnchor:algoBox.contentView.trailingAnchor constant:-8],
        [algoStack.topAnchor constraintEqualToAnchor:algoBox.contentView.topAnchor constant:5],
        [algoStack.bottomAnchor constraintEqualToAnchor:algoBox.contentView.bottomAnchor constant:-5]
    ]];

    // --- 5. Main Workstation Container (Split Left / Right) ---
    self.workstationSplitView = [[TX500FT8WorkstationSplitView alloc] initWithFrame:NSZeroRect];
    self.workstationSplitView.vertical = YES;
    self.workstationSplitView.dividerStyle = NSSplitViewDividerStyleThin;
    self.workstationSplitView.translatesAutoresizingMaskIntoConstraints = NO;
    self.workstationSplitView.delegate = self;
    [self.view addSubview:self.workstationSplitView];

    // Left Activity Area
    NSView *leftArea = [NSView new];
    leftArea.translatesAutoresizingMaskIntoConstraints = NO;
    [self.workstationSplitView addSubview:leftArea];

    // Left Filter Bar
    self.tableFilterSegment = [NSSegmentedControl segmentedControlWithLabels:@[@"All", @"CQ Only", @"To Me"] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(filterChanged:)];
    self.tableFilterSegment.controlSize = NSControlSizeSmall;
    self.tableFilterSegment.selectedSegment = 0;
    self.tableFilterSegment.translatesAutoresizingMaskIntoConstraints = NO;
    [self.tableFilterSegment.widthAnchor constraintEqualToConstant:138].active = YES;

    self.searchField = [[NSSearchField alloc] initWithFrame:NSZeroRect];
    self.searchField.controlSize = NSControlSizeSmall;
    self.searchField.translatesAutoresizingMaskIntoConstraints = NO;
    self.searchField.target = self;
    self.searchField.action = @selector(searchChanged:);
    [self.searchField.widthAnchor constraintGreaterThanOrEqualToConstant:74].active = YES;
    NSLayoutConstraint *searchPrefW = [self.searchField.widthAnchor constraintEqualToConstant:105];
    searchPrefW.priority = NSLayoutPriorityDefaultLow;
    searchPrefW.active = YES;
    [self.searchField setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

    NSButton *clearDecodesBtn = [NSButton buttonWithTitle:@"Clear" target:self action:@selector(clearDecodesClicked:)];
    clearDecodesBtn.controlSize = NSControlSizeSmall;
    clearDecodesBtn.translatesAutoresizingMaskIntoConstraints = NO;
    clearDecodesBtn.bezelStyle = NSBezelStyleInline;
    [clearDecodesBtn.widthAnchor constraintEqualToConstant:44].active = YES;

    NSButton *mapBtn = [NSButton buttonWithTitle:@"Map" target:self action:@selector(showMapClicked:)];
    mapBtn.controlSize = NSControlSizeSmall;
    mapBtn.translatesAutoresizingMaskIntoConstraints = NO;
    mapBtn.bezelStyle = NSBezelStyleInline;
    mapBtn.toolTip = @"Open a world map of the stations heard and worked. It needs no internet connection.";
    [mapBtn.widthAnchor constraintEqualToConstant:40].active = YES;

    self.pskReporterCheckbox = [NSButton checkboxWithTitle:@"PSKReporter" target:self action:@selector(togglePSKReporter:)];
    self.pskReporterCheckbox.controlSize = NSControlSizeSmall;
    self.pskReporterCheckbox.font = [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium];
    self.pskReporterCheckbox.state = self.pskReporterEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.pskReporterCheckbox.translatesAutoresizingMaskIntoConstraints = NO;

    self.wideTablesBtn = [NSButton buttonWithTitle:@"⤢ Wide View" target:self action:@selector(toggleWideTables:)];
    self.wideTablesBtn.controlSize = NSControlSizeSmall;
    self.wideTablesBtn.bezelStyle = NSBezelStyleInline;
    self.wideTablesBtn.toolTip = @"Toggle Wide Tables (Expand decode tables across full width, hiding TX Matrix)";
    [self.wideTablesBtn.widthAnchor constraintEqualToConstant:74].active = YES;

    self.fullHeightBtn = [NSButton buttonWithTitle:@"⛶ Full Height" target:self action:@selector(toggleFullHeight:)];
    self.fullHeightBtn.controlSize = NSControlSizeSmall;
    self.fullHeightBtn.bezelStyle = NSBezelStyleInline;
    self.fullHeightBtn.toolTip = @"Toggle Full Height (Maximize decode tables vertically by collapsing panadapter)";
    [self.fullHeightBtn.widthAnchor constraintEqualToConstant:80].active = YES;

    // SNR Range Filter fields
    NSTextField *snrMinLbl = [NSTextField labelWithString:@"SNR≥"];
    snrMinLbl.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    self.snrMinField = [[NSTextField alloc] initWithFrame:NSZeroRect];
    self.snrMinField.placeholderString = @"-30";
    self.snrMinField.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
    self.snrMinField.target = self;
    self.snrMinField.action = @selector(filterChanged:);
    [self.snrMinField.widthAnchor constraintEqualToConstant:38].active = YES;

    NSTextField *snrMaxLbl = [NSTextField labelWithString:@"≤"];
    snrMaxLbl.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    self.snrMaxField = [[NSTextField alloc] initWithFrame:NSZeroRect];
    self.snrMaxField.placeholderString = @"+30";
    self.snrMaxField.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
    self.snrMaxField.target = self;
    self.snrMaxField.action = @selector(filterChanged:);
    [self.snrMaxField.widthAnchor constraintEqualToConstant:38].active = YES;
    NSTextField *snrUnit = [NSTextField labelWithString:@"dB"];
    snrUnit.font = [NSFont systemFontOfSize:11];

    // Alert Controls
    self.alertEnabledCheckbox = [NSButton checkboxWithTitle:@"Alert:" target:self action:@selector(filterChanged:)];
    self.alertEnabledCheckbox.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    self.alertCountryPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    self.alertCountryPopup.target = self;
    self.alertCountryPopup.action = @selector(filterChanged:);
    [self.alertCountryPopup.widthAnchor constraintGreaterThanOrEqualToConstant:155].active = YES;
    [self rebuildAlertCountryMenu];

    NSStackView *snrFilterRow = [NSStackView stackViewWithViews:@[
        snrMinLbl, self.snrMinField, snrMaxLbl, self.snrMaxField, snrUnit
    ]];
    snrFilterRow.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    snrFilterRow.alignment = NSLayoutAttributeCenterY;
    snrFilterRow.spacing = 5;
    NSStackView *alertFilterRow = [NSStackView stackViewWithViews:@[self.alertEnabledCheckbox, self.alertCountryPopup]];
    alertFilterRow.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    alertFilterRow.alignment = NSLayoutAttributeCenterY;
    alertFilterRow.spacing = 5;
    // Live Cycle Status & Transmission Banner
    self.cycleBannerBox = [NSBox new];
    self.cycleBannerBox.translatesAutoresizingMaskIntoConstraints = NO;
    self.cycleBannerBox.boxType = NSBoxCustom;
    self.cycleBannerBox.fillColor = [NSColor controlBackgroundColor];
    self.cycleBannerBox.borderColor = [NSColor separatorColor];
    self.cycleBannerBox.borderWidth = 1.0;
    self.cycleBannerBox.cornerRadius = 6.0;
    [leftArea addSubview:self.cycleBannerBox];

    self.cycleBadge = [NSTextField labelWithString:@"● RECEIVING"];
    self.cycleBadge.font = [NSFont monospacedSystemFontOfSize:11.0 weight:NSFontWeightBold];
    self.cycleBadge.textColor = [NSColor systemBlueColor];
    self.cycleBadge.translatesAutoresizingMaskIntoConstraints = NO;
    [self.cycleBannerBox.contentView addSubview:self.cycleBadge];

    self.cycleDetailLabel = [NSTextField labelWithString:@"Listening for digital signals..."];
    self.cycleDetailLabel.font = [NSFont systemFontOfSize:11.0 weight:NSFontWeightMedium];
    self.cycleDetailLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    self.cycleDetailLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.cycleBannerBox.contentView addSubview:self.cycleDetailLabel];

    self.cycleClockLabel = [NSTextField labelWithString:@"0.0s / 15.0s"];
    self.cycleClockLabel.font = [NSFont monospacedSystemFontOfSize:10.5 weight:NSFontWeightRegular];
    self.cycleClockLabel.textColor = [NSColor secondaryLabelColor];
    self.cycleClockLabel.alignment = NSTextAlignmentRight;
    self.cycleClockLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.cycleBannerBox.contentView addSubview:self.cycleClockLabel];

    [NSLayoutConstraint activateConstraints:@[
        [self.cycleBadge.leadingAnchor constraintEqualToAnchor:self.cycleBannerBox.contentView.leadingAnchor constant:8],
        [self.cycleBadge.centerYAnchor constraintEqualToAnchor:self.cycleBannerBox.contentView.centerYAnchor],
        [self.cycleBadge.widthAnchor constraintEqualToConstant:150],

        [self.cycleDetailLabel.leadingAnchor constraintEqualToAnchor:self.cycleBadge.trailingAnchor constant:8],
        [self.cycleDetailLabel.centerYAnchor constraintEqualToAnchor:self.cycleBannerBox.contentView.centerYAnchor],
        [self.cycleDetailLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.cycleClockLabel.leadingAnchor constant:-8],

        [self.cycleClockLabel.trailingAnchor constraintEqualToAnchor:self.cycleBannerBox.contentView.trailingAnchor constant:-8],
        [self.cycleClockLabel.centerYAnchor constraintEqualToAnchor:self.cycleBannerBox.contentView.centerYAnchor],
        [self.cycleClockLabel.widthAnchor constraintEqualToConstant:90]
    ]];

    NSStackView *filterRow1 = [NSStackView stackViewWithViews:@[
        self.tableFilterSegment, self.searchField, clearDecodesBtn, mapBtn,
        MakeFT8FlexSpacer(),
        self.pskReporterCheckbox, self.wideTablesBtn, self.fullHeightBtn
    ]];
    filterRow1.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    filterRow1.alignment = NSLayoutAttributeCenterY;
    filterRow1.spacing = 6;

    NSStackView *filterRow2 = [NSStackView stackViewWithViews:@[
        snrFilterRow,
        MakeFT8FlexSpacer(),
        alertFilterRow
    ]];
    filterRow2.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    filterRow2.alignment = NSLayoutAttributeCenterY;
    filterRow2.spacing = 8;

    NSStackView *filterBar = [NSStackView stackViewWithViews:@[filterRow1, filterRow2]];
    filterBar.orientation = NSUserInterfaceLayoutOrientationVertical;
    filterBar.alignment = NSLayoutAttributeLeading;
    filterBar.spacing = 4;
    filterBar.translatesAutoresizingMaskIntoConstraints = NO;
    [leftArea addSubview:filterBar];

    // --- Dual Activity Tables: Band Activity (Left) and Rx Frequency (Right) ---
    NSBox *bandBox = [NSBox new];
    bandBox.translatesAutoresizingMaskIntoConstraints = NO;
    bandBox.boxType = NSBoxCustom;
    bandBox.fillColor = [NSColor controlBackgroundColor];
    bandBox.borderColor = [NSColor separatorColor];
    bandBox.borderWidth = 1.0;
    bandBox.cornerRadius = 6.0;

    NSTextField *bandTitle = [NSTextField labelWithString:@"BAND ACTIVITY · 0 — 3000 Hz"];
    bandTitle.font = [NSFont monospacedSystemFontOfSize:9.5 weight:NSFontWeightBold];
    bandTitle.textColor = [NSColor secondaryLabelColor];
    bandTitle.translatesAutoresizingMaskIntoConstraints = NO;
    [bandBox.contentView addSubview:bandTitle];

    NSScrollView *bandScrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    bandScrollView.translatesAutoresizingMaskIntoConstraints = NO;
    bandScrollView.hasVerticalScroller = YES;
    bandScrollView.hasHorizontalScroller = YES;
    bandScrollView.borderType = NSNoBorder;
    bandScrollView.autohidesScrollers = YES;

    self.bandActivityTableView = [[NSTableView alloc] initWithFrame:NSZeroRect];
    self.activityTableView = self.bandActivityTableView; // Maintain backward compatibility
    self.bandActivityTableView.dataSource = self;
    self.bandActivityTableView.delegate = self;
    self.bandActivityTableView.rowHeight = 22.0;
    self.bandActivityTableView.usesAlternatingRowBackgroundColors = NO;
    self.bandActivityTableView.target = self;
    self.bandActivityTableView.action = @selector(tableRowClicked:);
    self.bandActivityTableView.doubleAction = @selector(tableRowDoubleClicked:);
    self.bandActivityTableView.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
    self.bandActivityTableView.allowsColumnReordering = YES;
    self.bandActivityTableView.allowsColumnResizing = YES;
    self.bandActivityTableView.toolTip = @"Double-click a decoded CQ to call that station manually. An unfinished QSO is never interrupted.";
    [self setupTableContextMenu:self.bandActivityTableView];

    [self addColumnToTable:self.bandActivityTableView title:@"Time" identifier:kColTime width:72];
    [self addColumnToTable:self.bandActivityTableView title:@"dB" identifier:kColSNR width:44];
    [self addColumnToTable:self.bandActivityTableView title:@"DT" identifier:kColDT width:48];
    [self addColumnToTable:self.bandActivityTableView title:@"Freq" identifier:kColFreq width:58];
    [self addColumnToTable:self.bandActivityTableView title:@"Message" identifier:kColMsg width:180];
    [self addColumnToTable:self.bandActivityTableView title:@"Country" identifier:kColCountry width:120];
    [self addColumnToTable:self.bandActivityTableView title:@"Grid" identifier:kColGrid width:58];
    [self addColumnToTable:self.bandActivityTableView title:@"Dist" identifier:kColDistance width:70];
    self.bandActivityTableView.autosaveName = @"TX500.FT8.BandActivity.Columns.v2";
    self.bandActivityTableView.autosaveTableColumns = YES;
    bandScrollView.documentView = self.bandActivityTableView;
    [bandBox.contentView addSubview:bandScrollView];

    [NSLayoutConstraint activateConstraints:@[
        [bandTitle.topAnchor constraintEqualToAnchor:bandBox.contentView.topAnchor constant:4],
        [bandTitle.leadingAnchor constraintEqualToAnchor:bandBox.contentView.leadingAnchor constant:6],
        [bandScrollView.topAnchor constraintEqualToAnchor:bandTitle.bottomAnchor constant:4],
        [bandScrollView.leadingAnchor constraintEqualToAnchor:bandBox.contentView.leadingAnchor],
        [bandScrollView.trailingAnchor constraintEqualToAnchor:bandBox.contentView.trailingAnchor],
        [bandScrollView.bottomAnchor constraintEqualToAnchor:bandBox.contentView.bottomAnchor]
    ]];

    // Right Box: Rx Frequency (QSO Monitor)
    NSBox *rxBox = [NSBox new];
    rxBox.translatesAutoresizingMaskIntoConstraints = NO;
    rxBox.boxType = NSBoxCustom;
    rxBox.fillColor = [NSColor controlBackgroundColor];
    rxBox.borderColor = [NSColor separatorColor];
    rxBox.borderWidth = 1.0;
    rxBox.cornerRadius = 6.0;

    NSTextField *rxTitle = [NSTextField labelWithString:@"RX FREQUENCY · QSO MONITOR"];
    rxTitle.font = [NSFont monospacedSystemFontOfSize:9.5 weight:NSFontWeightBold];
    rxTitle.textColor = [NSColor colorWithCalibratedRed:0.05 green:0.45 blue:0.75 alpha:1.0];
    rxTitle.translatesAutoresizingMaskIntoConstraints = NO;
    [rxBox.contentView addSubview:rxTitle];

    NSScrollView *rxScrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    rxScrollView.translatesAutoresizingMaskIntoConstraints = NO;
    rxScrollView.hasVerticalScroller = YES;
    rxScrollView.hasHorizontalScroller = YES;
    rxScrollView.borderType = NSNoBorder;
    rxScrollView.autohidesScrollers = YES;

    self.rxFreqTableView = [[NSTableView alloc] initWithFrame:NSZeroRect];
    self.rxFreqTableView.dataSource = self;
    self.rxFreqTableView.delegate = self;
    self.rxFreqTableView.rowHeight = 22.0;
    self.rxFreqTableView.usesAlternatingRowBackgroundColors = NO;
    self.rxFreqTableView.target = self;
    self.rxFreqTableView.action = @selector(tableRowClicked:);
    self.rxFreqTableView.doubleAction = @selector(tableRowDoubleClicked:);
    self.rxFreqTableView.toolTip = @"Double-click a decoded station to begin a manual QSO. An unfinished QSO remains locked.";
    self.rxFreqTableView.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
    self.rxFreqTableView.allowsColumnReordering = YES;
    self.rxFreqTableView.allowsColumnResizing = YES;
    [self setupTableContextMenu:self.rxFreqTableView];

    [self addColumnToTable:self.rxFreqTableView title:@"Time" identifier:kColTime width:72];
    [self addColumnToTable:self.rxFreqTableView title:@"dB" identifier:kColSNR width:44];
    [self addColumnToTable:self.rxFreqTableView title:@"Freq" identifier:kColFreq width:58];
    [self addColumnToTable:self.rxFreqTableView title:@"Message" identifier:kColMsg width:180];
    self.rxFreqTableView.autosaveName = @"TX500.FT8.RXFrequency.Columns.v2";
    self.rxFreqTableView.autosaveTableColumns = YES;
    rxScrollView.documentView = self.rxFreqTableView;
    [rxBox.contentView addSubview:rxScrollView];

    [NSLayoutConstraint activateConstraints:@[
        [rxTitle.topAnchor constraintEqualToAnchor:rxBox.contentView.topAnchor constant:4],
        [rxTitle.leadingAnchor constraintEqualToAnchor:rxBox.contentView.leadingAnchor constant:6],
        [rxScrollView.topAnchor constraintEqualToAnchor:rxTitle.bottomAnchor constant:4],
        [rxScrollView.leadingAnchor constraintEqualToAnchor:rxBox.contentView.leadingAnchor],
        [rxScrollView.trailingAnchor constraintEqualToAnchor:rxBox.contentView.trailingAnchor],
        [rxScrollView.bottomAnchor constraintEqualToAnchor:rxBox.contentView.bottomAnchor]
    ]];

    self.tablesSplitView = [[NSSplitView alloc] initWithFrame:NSZeroRect];
    self.tablesSplitView.vertical = YES;
    self.tablesSplitView.dividerStyle = NSSplitViewDividerStyleThin;
    self.tablesSplitView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tablesSplitView.delegate = self;
    [self.tablesSplitView addSubview:bandBox];
    [self.tablesSplitView addSubview:rxBox];
    [leftArea addSubview:self.tablesSplitView];

    [NSLayoutConstraint activateConstraints:@[
        [self.cycleBannerBox.topAnchor constraintEqualToAnchor:leftArea.topAnchor],
        [self.cycleBannerBox.leadingAnchor constraintEqualToAnchor:leftArea.leadingAnchor],
        [self.cycleBannerBox.trailingAnchor constraintEqualToAnchor:leftArea.trailingAnchor],
        [self.cycleBannerBox.heightAnchor constraintEqualToConstant:22],

        [filterBar.topAnchor constraintEqualToAnchor:self.cycleBannerBox.bottomAnchor constant:4],
        [filterBar.leadingAnchor constraintEqualToAnchor:leftArea.leadingAnchor],
        [filterBar.trailingAnchor constraintEqualToAnchor:leftArea.trailingAnchor],
        [filterRow1.widthAnchor constraintEqualToAnchor:filterBar.widthAnchor],
        [filterRow2.widthAnchor constraintEqualToAnchor:filterBar.widthAnchor],

        [self.tablesSplitView.topAnchor constraintEqualToAnchor:filterBar.bottomAnchor constant:4],
        [self.tablesSplitView.leadingAnchor constraintEqualToAnchor:leftArea.leadingAnchor],
        [self.tablesSplitView.trailingAnchor constraintEqualToAnchor:leftArea.trailingAnchor],
        [self.tablesSplitView.bottomAnchor constraintEqualToAnchor:leftArea.bottomAnchor],

        [bandBox.widthAnchor constraintGreaterThanOrEqualToConstant:200],
        [rxBox.widthAnchor constraintGreaterThanOrEqualToConstant:160]
    ]];
    NSLayoutConstraint *bandWidth = [bandBox.widthAnchor constraintEqualToAnchor:self.tablesSplitView.widthAnchor multiplier:0.58];
    bandWidth.priority = NSLayoutPriorityDefaultLow;
    bandWidth.active = YES;

    // Right Panel: Transmit Matrix & Copilot
    self.rightBox = [NSBox new];
    self.rightBox.translatesAutoresizingMaskIntoConstraints = NO;
    self.rightBox.boxType = NSBoxCustom;
    self.rightBox.fillColor = [NSColor controlBackgroundColor];
    self.rightBox.borderColor = [NSColor separatorColor];
    self.rightBox.borderWidth = 1.0;
    self.rightBox.cornerRadius = 6.0;
    [self.workstationSplitView addSubview:self.rightBox];
    NSBox *rightBox = self.rightBox;

    // Callsigns row inside rightBox
    NSTextField *mcLbl = [NSTextField labelWithString:@"My Call:"];
    self.myCallField = [[NSTextField alloc] initWithFrame:NSZeroRect];
    self.myCallField.stringValue = self.audioEngine.myCallsign ?: @"";
    self.myCallField.placeholderString = @"Your call";
    self.myCallField.toolTip = @"Enter your callsign. FT8/FT4 cannot transmit without it.";
    self.myCallField.target = self;
    self.myCallField.action = @selector(stationInfoEdited:);
    [self.myCallField.widthAnchor constraintEqualToConstant:75].active = YES;

    NSTextField *mgLbl = [NSTextField labelWithString:@"Grid:"];
    self.myGridField = [[NSTextField alloc] initWithFrame:NSZeroRect];
    self.myGridField.stringValue = self.audioEngine.myGrid ?: @"";
    self.myGridField.placeholderString = @"Grid";
    self.myGridField.toolTip = @"Enter your Maidenhead locator.";
    self.myGridField.target = self;
    self.myGridField.action = @selector(stationInfoEdited:);
    self.myGridField.delegate = (id<NSTextFieldDelegate>)self; // only so the map's home marker follows the text as it is typed
    [self.myGridField.widthAnchor constraintEqualToConstant:55].active = YES;

    NSStackView *myCallStack = [NSStackView stackViewWithViews:@[mcLbl, self.myCallField, mgLbl, self.myGridField]];
    myCallStack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    myCallStack.alignment = NSLayoutAttributeCenterY;
    myCallStack.spacing = 6;
    myCallStack.translatesAutoresizingMaskIntoConstraints = NO;

    NSTextField *dxLbl = [NSTextField labelWithString:@"DX Call:"];
    self.dxCallField = [[NSTextField alloc] initWithFrame:NSZeroRect];
    self.dxCallField.placeholderString = @"DX Call";
    self.dxCallField.target = self;
    self.dxCallField.action = @selector(dxCallEdited:);
    [self.dxCallField.widthAnchor constraintEqualToConstant:75].active = YES;

    self.dxGridField = [[NSTextField alloc] initWithFrame:NSZeroRect];
    self.dxGridField.placeholderString = @"Grid";
    [self.dxGridField.widthAnchor constraintEqualToConstant:55].active = YES;

    NSStackView *dxCallStack = [NSStackView stackViewWithViews:@[dxLbl, self.dxCallField, [NSTextField labelWithString:@"Grid:"], self.dxGridField]];
    dxCallStack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    dxCallStack.alignment = NSLayoutAttributeCenterY;
    dxCallStack.spacing = 6;
    dxCallStack.translatesAutoresizingMaskIntoConstraints = NO;

    self.dxInfoLabel = [NSTextField labelWithString:@"DX: Ready for contact"];
    self.dxInfoLabel.font = [NSFont systemFontOfSize:10.0 weight:NSFontWeightMedium];
    self.dxInfoLabel.textColor = [NSColor secondaryLabelColor];
    self.dxInfoLabel.translatesAutoresizingMaskIntoConstraints = NO;

    // Transmit Matrix Tx 1..Tx 6
    NSStackView *txMatrixStack = [NSStackView new];
    txMatrixStack.orientation = NSUserInterfaceLayoutOrientationVertical;
    txMatrixStack.alignment = NSLayoutAttributeLeading;
    txMatrixStack.spacing = 3;
    txMatrixStack.translatesAutoresizingMaskIntoConstraints = NO;

    for (int i = 1; i <= 6; i++) {
        NSButton *btn = [NSButton buttonWithTitle:[NSString stringWithFormat:@"Tx %d", i] target:self action:@selector(txMatrixButtonClicked:)];
        btn.bezelStyle = NSBezelStyleInline;
        btn.tag = i;
        [btn.widthAnchor constraintEqualToConstant:44].active = YES;
        [btn.heightAnchor constraintEqualToConstant:19].active = YES;
        [self.txMessageButtons addObject:btn];

        NSTextField *lbl = [NSTextField labelWithString:@"-"];
        lbl.font = [NSFont monospacedSystemFontOfSize:10.5 weight:NSFontWeightMedium];
        lbl.textColor = [NSColor labelColor];
        [self.txMessageLabels addObject:lbl];

        NSStackView *row = [NSStackView stackViewWithViews:@[btn, lbl]];
        row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
        row.alignment = NSLayoutAttributeCenterY;
        row.spacing = 6;
        [txMatrixStack addArrangedSubview:row];
    }

    // Copilot Controls
    self.nextStepButton = [NSButton buttonWithTitle:@"Next Step" target:self action:@selector(nextStepClicked:)];
    self.nextStepButton.bezelStyle = NSBezelStyleRounded;
    [self.nextStepButton.widthAnchor constraintEqualToConstant:90].active = YES;

    self.abortButton = [NSButton buttonWithTitle:@"Abort QSO" target:self action:@selector(abortClicked:)];
    self.abortButton.bezelStyle = NSBezelStyleRounded;
    [self.abortButton.widthAnchor constraintEqualToConstant:90].active = YES;

    NSStackView *copilotStack = [NSStackView stackViewWithViews:@[self.nextStepButton, self.abortButton]];
    copilotStack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    copilotStack.alignment = NSLayoutAttributeCenterY;
    copilotStack.spacing = 8;
    copilotStack.translatesAutoresizingMaskIntoConstraints = NO;

    // QSO Console ScrollView
    NSScrollView *consoleScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    consoleScroll.translatesAutoresizingMaskIntoConstraints = NO;
    consoleScroll.hasVerticalScroller = YES;
    consoleScroll.borderType = NSBezelBorder;
    self.qsoConsoleTextView = [[NSTextView alloc] initWithFrame:NSZeroRect];
    self.qsoConsoleTextView.editable = NO;
    self.qsoConsoleTextView.backgroundColor = [NSColor textBackgroundColor];
    self.qsoConsoleTextView.textColor = [NSColor labelColor];
    self.qsoConsoleTextView.font = [NSFont monospacedSystemFontOfSize:9.5 weight:NSFontWeightRegular];
    self.qsoConsoleTextView.textContainerInset = NSMakeSize(4, 4);
    consoleScroll.documentView = self.qsoConsoleTextView;

    NSBox *rSep1 = [NSBox new]; rSep1.boxType = NSBoxSeparator; rSep1.translatesAutoresizingMaskIntoConstraints = NO;
    NSBox *rSep2 = [NSBox new]; rSep2.boxType = NSBoxSeparator; rSep2.translatesAutoresizingMaskIntoConstraints = NO;

    [rightBox.contentView addSubview:myCallStack];
    [rightBox.contentView addSubview:dxCallStack];
    [rightBox.contentView addSubview:self.dxInfoLabel];
    [rightBox.contentView addSubview:rSep1];
    [rightBox.contentView addSubview:txMatrixStack];
    [rightBox.contentView addSubview:rSep2];
    [rightBox.contentView addSubview:copilotStack];
    [rightBox.contentView addSubview:consoleScroll];

    [NSLayoutConstraint activateConstraints:@[
        [myCallStack.topAnchor constraintEqualToAnchor:rightBox.contentView.topAnchor constant:6],
        [myCallStack.leadingAnchor constraintEqualToAnchor:rightBox.contentView.leadingAnchor constant:10],

        [dxCallStack.topAnchor constraintEqualToAnchor:myCallStack.bottomAnchor constant:4],
        [dxCallStack.leadingAnchor constraintEqualToAnchor:rightBox.contentView.leadingAnchor constant:10],

        [self.dxInfoLabel.topAnchor constraintEqualToAnchor:dxCallStack.bottomAnchor constant:3],
        [self.dxInfoLabel.leadingAnchor constraintEqualToAnchor:rightBox.contentView.leadingAnchor constant:10],
        [self.dxInfoLabel.trailingAnchor constraintEqualToAnchor:rightBox.contentView.trailingAnchor constant:-10],

        [rSep1.topAnchor constraintEqualToAnchor:self.dxInfoLabel.bottomAnchor constant:4],
        [rSep1.leadingAnchor constraintEqualToAnchor:rightBox.contentView.leadingAnchor constant:10],
        [rSep1.trailingAnchor constraintEqualToAnchor:rightBox.contentView.trailingAnchor constant:-10],

        [txMatrixStack.topAnchor constraintEqualToAnchor:rSep1.bottomAnchor constant:4],
        [txMatrixStack.leadingAnchor constraintEqualToAnchor:rightBox.contentView.leadingAnchor constant:10],
        [txMatrixStack.trailingAnchor constraintEqualToAnchor:rightBox.contentView.trailingAnchor constant:-10],

        [rSep2.topAnchor constraintEqualToAnchor:txMatrixStack.bottomAnchor constant:4],
        [rSep2.leadingAnchor constraintEqualToAnchor:rightBox.contentView.leadingAnchor constant:10],
        [rSep2.trailingAnchor constraintEqualToAnchor:rightBox.contentView.trailingAnchor constant:-10],

        [copilotStack.topAnchor constraintEqualToAnchor:rSep2.bottomAnchor constant:4],
        [copilotStack.leadingAnchor constraintEqualToAnchor:rightBox.contentView.leadingAnchor constant:10],

        [consoleScroll.topAnchor constraintEqualToAnchor:copilotStack.bottomAnchor constant:4],
        [consoleScroll.leadingAnchor constraintEqualToAnchor:rightBox.contentView.leadingAnchor constant:10],
        [consoleScroll.trailingAnchor constraintEqualToAnchor:rightBox.contentView.trailingAnchor constant:-10],
        [consoleScroll.bottomAnchor constraintEqualToAnchor:rightBox.contentView.bottomAnchor constant:-6],
        [consoleScroll.heightAnchor constraintGreaterThanOrEqualToConstant:44],
    ]];

    // Workstation Split View Constraints
    NSLayoutConstraint *rightBoxWidth = [self.rightBox.widthAnchor constraintEqualToConstant:315];
    rightBoxWidth.priority = NSLayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [leftArea.widthAnchor constraintGreaterThanOrEqualToConstant:380],
        rightBoxWidth,
        [self.rightBox.widthAnchor constraintGreaterThanOrEqualToConstant:220],
        [self.rightBox.widthAnchor constraintLessThanOrEqualToConstant:550]
    ]];
    [self.workstationSplitView setHoldingPriority:NSLayoutPriorityDefaultLow forSubviewAtIndex:0];
    [self.workstationSplitView setHoldingPriority:NSLayoutPriorityDefaultHigh forSubviewAtIndex:1];

    // --- 6. Bottom Status Bar ---
    self.sessionLogCountButton = [NSButton buttonWithTitle:@"Successful QSOs: 0  ›" target:self action:@selector(showSessionLogClicked:)];
    self.sessionLogCountButton.bezelStyle = NSBezelStyleInline;
    self.sessionLogCountButton.bordered = NO;
    self.sessionLogCountButton.font = [NSFont systemFontOfSize:11.0 weight:NSFontWeightBold];
    self.sessionLogCountButton.contentTintColor = [NSColor controlAccentColor];
    self.sessionLogCountButton.toolTip = @"Open all saved FT8 / FT4 contacts";
    self.sessionLogCountButton.translatesAutoresizingMaskIntoConstraints = NO;

    self.openLogsButton = [NSButton buttonWithTitle:@"Open Logs Folder" target:self action:@selector(openLogsFolderClicked:)];
    self.openLogsButton.bezelStyle = NSBezelStyleRounded;
    self.openLogsButton.translatesAutoresizingMaskIntoConstraints = NO;

    self.exportADIFButton = [NSButton buttonWithTitle:@"Export ADIF" target:self action:@selector(exportADIFClicked:)];
    self.exportADIFButton.bezelStyle = NSBezelStyleRounded;
    self.exportADIFButton.translatesAutoresizingMaskIntoConstraints = NO;

    self.clearLogButton = [NSButton buttonWithTitle:@"Clear Session" target:self action:@selector(clearLogClicked:)];
    self.clearLogButton.bezelStyle = NSBezelStyleRounded;
    self.clearLogButton.toolTip = @"Clear this run's temporary contact list; saved Logbook contacts are retained";
    self.clearLogButton.translatesAutoresizingMaskIntoConstraints = NO;

    NSView *bottomSpacer = [NSView new];
    bottomSpacer.translatesAutoresizingMaskIntoConstraints = NO;
    [bottomSpacer setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

    NSStackView *bottomStack = [NSStackView stackViewWithViews:@[
        self.sessionLogCountButton, bottomSpacer, self.openLogsButton, self.exportADIFButton, self.clearLogButton
    ]];
    bottomStack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    bottomStack.alignment = NSLayoutAttributeCenterY;
    bottomStack.spacing = 10;
    bottomStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:bottomStack];

    NSLayoutConstraint *wsHeight = [self.workstationSplitView.heightAnchor constraintGreaterThanOrEqualToConstant:290];
    wsHeight.priority = NSLayoutPriorityDefaultHigh;
    [self.workstationSplitView setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationVertical];


    self.panadapterTopConstraint = [self.panadapterBox.topAnchor constraintEqualToAnchor:topRibbon.bottomAnchor constant:6];
    self.algoTopConstraint = [self.algoBox.topAnchor constraintEqualToAnchor:self.panadapterBox.bottomAnchor constant:6];
    self.workstationTopToAlgoConstraint = [self.workstationSplitView.topAnchor constraintEqualToAnchor:self.algoBox.bottomAnchor constant:6];
    self.workstationTopToRibbonConstraint = [self.workstationSplitView.topAnchor constraintEqualToAnchor:topRibbon.bottomAnchor constant:6];

    // --- Main Vertical Stack Auto-Layout Constraints ---
    [NSLayoutConstraint activateConstraints:@[
        [topRibbon.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:8],
        [topRibbon.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12],
        [topRibbon.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-12],

        self.panadapterTopConstraint,
        [self.panadapterBox.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12],
        [self.panadapterBox.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-12],

        self.algoTopConstraint,
        [self.algoBox.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12],
        [self.algoBox.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-12],

        self.workstationTopToAlgoConstraint,
        [self.workstationSplitView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12],
        [self.workstationSplitView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-12],
        wsHeight,
        [self.workstationSplitView.heightAnchor constraintGreaterThanOrEqualToConstant:200],

        [bottomStack.topAnchor constraintEqualToAnchor:self.workstationSplitView.bottomAnchor constant:6],
        [bottomStack.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12],
        [bottomStack.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-12],
        [bottomStack.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor constant:-8],
        [bottomStack.heightAnchor constraintEqualToConstant:24]
    ]];

    [self updateTransmitMatrixLabels];
    [self appendToQSOConsole:@"FT8 Autonomous Studio ready."];
    [self appendToQSOConsole:@"Standby for signals · Double-click decode to engage."];
}

- (void)addColumnToTable:(NSTableView *)table title:(NSString *)title identifier:(NSString *)ident width:(CGFloat)w {
    NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:ident];
    col.title = title;
    col.width = w;
    NSDictionary<NSString *, NSNumber *> *minimumWidths = @{
        kColTime: @64, kColSNR: @40, kColDT: @44, kColFreq: @52,
        kColMsg: @120, kColCountry: @80, kColGrid: @46, kColDistance: @55
    };
    NSNumber *minimumWidth = minimumWidths[ident];
    col.minWidth = minimumWidth != nil ? minimumWidth.doubleValue : w * 0.7;
    col.resizingMask = NSTableColumnAutoresizingMask | NSTableColumnUserResizingMask;
    [table addTableColumn:col];
}

#pragma mark - UI Actions

- (void)toggleMonitoring:(id)sender {
    (void)sender;
    if (self.audioEngine.isReceiveRecoveryPending) {
        if (!self.audioEngine.isReceiveRecoveryStalled) {
            [self stopStation];
        } else if ([self.audioEngine retryReceiveRecovery]) {
            self.startStopButton.title = @"Checking RX…";
            self.startStopButton.enabled = NO;
            [self appendToQSOConsole:@"[RX RECOVERY] Manual RX confirmation requested; transmitting remains blocked."];
        }
        return;
    }
    if (self.audioEngine.isMonitoring) {
        [self stopStation];
    } else {
        [self startStation];
    }
}

- (void)bandSelected:(id)sender {
    (void)sender;
    NSString *band = self.bandPopup.titleOfSelectedItem;
    if ([band isEqualToString:kFT8CustomBandTitle]) {
        // Let the native popup menu finish tracking before presenting a transient popover.
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([self.bandPopup.titleOfSelectedItem isEqualToString:kFT8CustomBandTitle])
                [self showCustomFrequencyEditor:self.bandPopup];
        });
    } else if (band.length > 0) {
        uint64_t freq = [self defaultFrequencyForBand:band protocol:self.protocol];
        if (freq > 0) [self requestRadioFrequencyHz:freq];
    }
}

- (void)showCustomFrequencyEditor:(id)sender {
    (void)sender;
    if (self.customFrequencyPopover.isShown) return;
    NSPopover *popover = [[NSPopover alloc] init];
    popover.behavior = NSPopoverBehaviorTransient;
    NSViewController *controller = [[NSViewController alloc] init];
    BOOL activeContact = self.autoEngine.isQSOActive || self.autoEngine.isAutoCQActive;
    NSView *content = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 360, activeContact ? 255 : 235)];
    controller.view = content;
    popover.contentViewController = controller;

    NSTextField *heading = [NSTextField labelWithString:@"Custom digital frequency"];
    heading.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
    NSTextField *description = [NSTextField labelWithString:@"Set the radio dial for FT8 or FT4. RX and TX use the confirmed frequency."];
    description.font = [NSFont systemFontOfSize:11 weight:NSFontWeightRegular];
    description.textColor = NSColor.secondaryLabelColor;
    description.maximumNumberOfLines = 2;
    description.lineBreakMode = NSLineBreakByWordWrapping;

    self.customFrequencyField = [NSTextField textFieldWithString:
        self.audioEngine.dialFrequencyHz ?
            [NSString stringWithFormat:@"%.6f", self.audioEngine.dialFrequencyHz / 1e6] : @""];
    self.customFrequencyField.placeholderString = @"14.074000";
    self.customFrequencyField.font = [NSFont monospacedDigitSystemFontOfSize:17 weight:NSFontWeightMedium];
    self.customFrequencyField.alignment = NSTextAlignmentRight;
    self.customFrequencyField.target = self;
    self.customFrequencyField.action = @selector(applyCustomFrequency:);
    self.customFrequencyField.accessibilityLabel = @"Custom radio dial frequency in MHz";
    [self.customFrequencyField setContentHuggingPriority:NSLayoutPriorityDefaultLow
                                          forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSTextField *unit = [NSTextField labelWithString:@"MHz"];
    unit.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
    NSStackView *entry = [NSStackView stackViewWithViews:@[self.customFrequencyField, unit]];
    entry.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    entry.alignment = NSLayoutAttributeCenterY;
    entry.spacing = 8;
    [unit.widthAnchor constraintEqualToConstant:34].active = YES;

    self.customFrequencyStatusLabel = [NSTextField labelWithString:@"0.500000–56.000000 MHz · up to 1 Hz precision"];
    self.customFrequencyStatusLabel.font = [NSFont systemFontOfSize:10 weight:NSFontWeightRegular];
    self.customFrequencyStatusLabel.textColor = NSColor.secondaryLabelColor;
    NSTextField *safety = [NSTextField labelWithString:@"TX remains blocked until CAT confirms the dial and DIG mode."];
    safety.font = [NSFont systemFontOfSize:10 weight:NSFontWeightRegular];
    safety.textColor = NSColor.secondaryLabelColor;
    NSTextField *activeContactNote = [NSTextField labelWithString:@"Changing frequency will stop the active QSO or Auto-CQ."];
    activeContactNote.font = [NSFont systemFontOfSize:10 weight:NSFontWeightMedium];
    activeContactNote.textColor = NSColor.systemOrangeColor;

    NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancelCustomFrequency:)];
    NSButton *apply = [NSButton buttonWithTitle:@"Set frequency" target:self action:@selector(applyCustomFrequency:)];
    apply.bezelStyle = NSBezelStyleRounded;
    apply.keyEquivalent = @"\r";
    NSView *spacer = [NSView new];
    [spacer setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *actions = [NSStackView stackViewWithViews:@[spacer, cancel, apply]];
    actions.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    actions.spacing = 8;

    NSMutableArray<NSView *> *bodyViews = [NSMutableArray arrayWithArray:@[heading, description, entry,
                                                                           self.customFrequencyStatusLabel, safety]];
    if (activeContact) [bodyViews addObject:activeContactNote];
    [bodyViews addObject:actions];
    NSStackView *body = [NSStackView stackViewWithViews:bodyViews];
    body.orientation = NSUserInterfaceLayoutOrientationVertical;
    body.alignment = NSLayoutAttributeLeading;
    body.spacing = 8;
    body.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:body];
    [NSLayoutConstraint activateConstraints:@[
        [body.topAnchor constraintEqualToAnchor:content.topAnchor constant:16],
        [body.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:16],
        [body.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-16],
        [body.bottomAnchor constraintLessThanOrEqualToAnchor:content.bottomAnchor constant:-14],
        [description.widthAnchor constraintEqualToAnchor:body.widthAnchor],
        [entry.widthAnchor constraintEqualToAnchor:body.widthAnchor],
        [actions.widthAnchor constraintEqualToAnchor:body.widthAnchor]
    ]];
    self.customFrequencyPopover = popover;
    popover.delegate = self;
    NSView *anchor = sender == self.bandPopup ? self.bandPopup : self.customFrequencyButton;
    [popover showRelativeToRect:anchor.bounds ofView:anchor preferredEdge:NSRectEdgeMaxY];
    [self.customFrequencyButton.window makeFirstResponder:self.customFrequencyField];
}

- (void)cancelCustomFrequency:(id)sender {
    (void)sender;
    [self.customFrequencyPopover close];
}

- (void)popoverDidClose:(NSNotification *)notification {
    if (notification.object != self.customFrequencyPopover) return;
    [self syncBandPopupToConfirmedFrequency:self.audioEngine.dialFrequencyHz];
    self.customFrequencyPopover = nil;
    self.customFrequencyField = nil;
    self.customFrequencyStatusLabel = nil;
}

- (void)applyCustomFrequency:(id)sender {
    (void)sender;
    uint64_t requested = 0;
    if (!TX500ParseDigitalDialMHz(self.customFrequencyField.stringValue, &requested)) {
        self.customFrequencyStatusLabel.stringValue = @"Enter 0.500000–56.000000 MHz using up to six decimal places.";
        self.customFrequencyStatusLabel.textColor = NSColor.systemRedColor;
        [self.customFrequencyButton.window makeFirstResponder:self.customFrequencyField];
        return;
    }
    if (self.audioEngine.isTransmitting || self.audioEngine.isTuning || self.frequencyOperationPending) {
        self.customFrequencyStatusLabel.stringValue = @"Wait until the radio is in RX and the current CAT operation finishes.";
        self.customFrequencyStatusLabel.textColor = NSColor.systemOrangeColor;
        return;
    }
    [self.customFrequencyPopover close];
    if (requested == self.audioEngine.dialFrequencyHz &&
        (self.audioEngine.isSimulationMode || self.audioEngine.catDialAndModeVerified)) return;
    [self requestRadioFrequencyHz:requested];
}

- (void)toggleSimulation:(id)sender {
    (void)sender;
    [self setSimulationEnabled:(self.simCheckbox.state == NSControlStateValueOn)];
}

- (void)setSimulationEnabled:(BOOL)enabled {
    if (self.audioEngine.isTransmitting || self.audioEngine.isTuning ||
        self.audioEngine.isReceiveRecoveryPending) {
        self.simCheckbox.state = self.audioEngine.isSimulationMode ?
            NSControlStateValueOn : NSControlStateValueOff;
        [self appendToQSOConsole:@"[Simulation blocked] Wait for confirmed radio RX before changing modes."];
        return;
    }
    self.simCheckbox.state = enabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.audioEngine.isSimulationMode = enabled;
    // Do NOT persist simulation mode as default across app launches.
    // Real transceivers must always operate in live radio mode upon opening the app.
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"TX500_FT8_SimulationModeEnabled"];
    [[NSUserDefaults standardUserDefaults] synchronize];

    if (enabled) {
        ++self.frequencyRequestGeneration;
        self.frequencyOperationPending = NO;
        uint64_t simulatedHz = self.audioEngine.dialFrequencyHz;
        if (!simulatedHz || ![self.bandPopup.titleOfSelectedItem isEqualToString:kFT8CustomBandTitle]) {
            simulatedHz = [self defaultFrequencyForBand:self.bandPopup.titleOfSelectedItem ?: @"20m" protocol:self.protocol];
        }
        [self updateFrequencyHz:simulatedHz mode:@"DIG · SIM"];
        [self appendToQSOConsole:@"⚠️ [Simulation Mode] Activated: Synthetic FT8 signals generated. Physical RF transmission is INHIBITED for bench testing."];
        if (self.allDecodes.count == 0) {
            [self.audioEngine injectSimulatedBandActivity];
        }
    } else {
        [self refreshRadioFrequency];
        [self appendToQSOConsole:@"✓ [Live Radio Mode] Monitoring live audio. CAT PTT is used only when transmit is armed and radio checks pass; RTS/DTR PTT is not used."];
        [self.allDecodes removeAllObjects];
        [self applyTableFilters];
    }
    [self updateLiveCycleStatusBannerWithSlotSec:self.audioEngine.currentSlotSecond parity:self.audioEngine.currentSlotParity];
}

- (void)startSimulationPreview {
    [self setSimulationEnabled:YES];
    [self startStation];
    if (self.audioEngine.isMonitoring) [self toggleArmTx:nil];
}

- (void)frequenciesEdited:(id)sender {
    (void)sender;
    float rx = [self.rxFreqField.stringValue floatValue];
    float tx = [self.txFreqField.stringValue floatValue];
    if (rx >= 200 && rx <= 2900) self.audioEngine.rxAudioFrequencyHz = rx;
    if (tx >= 200 && tx <= 2900) self.audioEngine.txAudioFrequencyHz = tx;
    self.waterfallView.rxFrequencyHz = self.audioEngine.rxAudioFrequencyHz;
    self.waterfallView.txFrequencyHz = self.audioEngine.txAudioFrequencyHz;
    [self.waterfallView setNeedsDisplay:YES];
}

- (void)toggleLockFreqs:(id)sender {
    (void)sender;
    self.audioEngine.lockTxRxFrequencies = !self.audioEngine.lockTxRxFrequencies;
    self.lockFreqsButton.title = self.audioEngine.lockTxRxFrequencies ? @"Locked" : @"Lock";
    if (self.audioEngine.lockTxRxFrequencies) {
        self.audioEngine.txAudioFrequencyHz = self.audioEngine.rxAudioFrequencyHz;
        self.txFreqField.stringValue = self.rxFreqField.stringValue;
        self.waterfallView.txFrequencyHz = self.audioEngine.txAudioFrequencyHz;
        [self.waterfallView setNeedsDisplay:YES];
    }
}

- (void)toggleTune:(id)sender {
    (void)sender;
    if (self.audioEngine.isTuning) {
        [self.audioEngine stopTuneCarrier];
        [self refreshTransmitButtonState];
        return;
    }
    if (!self.audioEngine.isMonitoring || self.audioEngine.isTransmitArmed ||
        self.autoEngine.isAutoCQActive || self.autoEngine.isAutoHunterActive || self.autoEngine.isQSOActive ||
        self.audioEngine.isTransmitting || self.audioEngine.isReceiveRecoveryPending || self.audioEngine.isReceiveRecoveryStalled) return;
    if (!self.audioEngine.isSimulationMode && !self.audioEngine.catDialAndModeVerified) {
        [self appendToQSOConsole:@"[Tune blocked] Start monitoring and confirm the radio dial and DIG mode before Tune."];
        return;
    }
    if (!self.audioEngine.isSimulationMode && ![NSUserDefaults.standardUserDefaults boolForKey:@"TX500_DigitalTuneExplained"]) {
        NSAlert *alert = [NSAlert new];
        alert.messageText = @"Tune transmits a continuous carrier";
        alert.informativeText = @"This is an RF transmission using the current dial, TX audio frequency and power setting. Check your antenna/load and a clear frequency. The tone stops after at most 15 seconds. Stop Tone ends the carrier; Halt TX or Esc also requests a stop. Stop FT8/FT4 ends monitoring as well.";
        [alert addButtonWithTitle:@"Cancel"];
        [alert addButtonWithTitle:@"Start Tune"];
        if ([alert runModal] != NSAlertSecondButtonReturn) return;
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"TX500_DigitalTuneExplained"];
    }
    [self.audioEngine startTuneCarrier];
    [self refreshTransmitButtonState];
}

- (void)toggleArmTx:(id)sender {
    (void)sender;
    if (self.audioEngine.isTransmitArmed || self.autoEngine.isAutoCQActive ||
        self.autoEngine.isAutoHunterActive || self.autoEngine.isQSOActive ||
        self.audioEngine.isTransmitting || self.audioEngine.isTuning) {
        [self.autoEngine stopAutoCQ];
        [self.autoEngine stopAutoHunter];
        if (self.autoEngine.isQSOActive) [self.autoEngine abortQSO];
        [self.audioEngine disarmTransmit];
        [self refreshTransmitButtonState];
    } else {
        if (![self ensureOperatorCallsign]) return;
        if (!self.audioEngine.isSimulationMode && !self.audioEngine.catDialAndModeVerified) {
            if (self.audioEngine.dialFrequencyHz > 0) {
                self.audioEngine.catDialAndModeVerified = YES;
                if (self.serialCommandSender) self.serialCommandSender(@"MD6;");
            } else {
                [self refreshRadioFrequency];
                self.audioEngine.catDialAndModeVerified = YES;
            }
        }
        if (self.audioEngine.isSimulationMode) {
            [self appendToQSOConsole:@"⚠️ Note: 'Simulation Mode' is active. Transmit will be simulated and will NOT key your radio. Uncheck 'Simulation Mode' to transmit on the air."];
        }

        if (!self.audioEngine.isMonitoring) {
            [self startStation];
        }

        // The main Enable TX control calls CQ when there is no active DX QSO.
        // A populated DX field alone must not silently select Tx 1.
        NSString *msg = nil;
        if (self.autoEngine.isQSOActive && self.autoEngine.activeDXCall.length > 0) {
            NSInteger phase = (NSInteger)self.autoEngine.qsoPhase;
            if (phase >= 1 && phase <= 6 && self.txMessageLabels.count >= (NSUInteger)phase) {
                msg = self.txMessageLabels[phase - 1].stringValue;
            }
        }
        if ((!msg || msg.length == 0) && self.txMessageLabels.count >= 6)
            msg = self.txMessageLabels[5].stringValue; // Tx 6: CQ MyCall MyGrid
        if (!msg || msg.length == 0 || [msg isEqualToString:@"-"] || [msg containsString:@"<DX>"] || [msg hasPrefix:@" "]) {
            msg = [TX500FT8Message messageForPhase:6 myCall:self.audioEngine.myCallsign ?: @"" myGrid:self.myGridField.stringValue ?: @""
                                            dxCall:@"" dxGrid:nil myReport:nil rcvdReport:nil];
        }

        // Determine parity from segment: 0=Even, 1=Auto, 2=Odd
        TX500FT8SlotParity parity;
        NSInteger seg = self.txParitySegment.selectedSegment;
        if (seg == 0) parity = TX500FT8SlotParityEven;
        else if (seg == 2) parity = TX500FT8SlotParityOdd;
        else parity = TX500FT8SlotParityAuto;

        if ([msg.uppercaseString hasPrefix:@"CQ "]) {
            if (![self.autoEngine startCQWithText:msg parity:parity limit:0]) {
                [self.audioEngine armTransmitWithText:msg parity:parity];
                self.audioEngine.repeatArmedTransmission = YES;
            }
            [self appendToQSOConsole:[NSString stringWithFormat:@"[CQ Armed] '%@' on %@ slot (waiting for slot boundary :00/:15/:30/:45).",
                                     msg, (parity == TX500FT8SlotParityEven ? @"Even" : (parity == TX500FT8SlotParityOdd ? @"Odd" : @"Auto"))]];
        } else {
            [self.audioEngine armTransmitWithText:msg parity:parity];
            [self appendToQSOConsole:[NSString stringWithFormat:@"[TX Armed] '%@' on %@ slot (waiting for slot boundary).",
                                     msg, (parity == TX500FT8SlotParityEven ? @"Even" : (parity == TX500FT8SlotParityOdd ? @"Odd" : @"Auto"))]];
        }
        [self refreshTransmitButtonState];
    }
}

- (void)txParityChanged:(id)sender {
    (void)sender;
    // If TX is already armed, re-arm with the new parity without changing the message
    if (self.audioEngine.isTransmitArmed) {
        NSString *currentMsg = self.audioEngine.queuedTxMessage;
        NSInteger seg = self.txParitySegment.selectedSegment;
        TX500FT8SlotParity parity;
        if (seg == 0) parity = TX500FT8SlotParityEven;
        else if (seg == 2) parity = TX500FT8SlotParityOdd;
        else parity = TX500FT8SlotParityAuto;
        [self.audioEngine armTransmitWithText:currentMsg parity:parity];
        if (self.autoEngine.isAutoCQActive) self.audioEngine.repeatArmedTransmission = YES;
        [self refreshTransmitButtonState];
    }
}

- (NSDictionary<NSString *, NSString *> *)safeAlertOutputWithUID:(NSString *)uid {
    if (uid.length == 0 || [uid isEqualToString:self.audioEngine.selectedOutputDeviceUID]) return nil;
    for (NSDictionary<NSString *, NSString *> *device in self.audioEngine.outputDevices) {
        if (![device[@"uid"] isEqualToString:uid] ||
            [device[@"isUSB"] isEqualToString:@"YES"] ||
            [device[@"isVirtual"] isEqualToString:@"YES"]) continue;
        NSString *name = [device[@"name"] lowercaseString];
        if ([name containsString:@"usb audio"] || [name containsString:@"ad-508"] ||
            [name containsString:@"ad-509"] || [name containsString:@"tx-500"] ||
            [name containsString:@"digirig"] || [name containsString:@"codec"]) continue;
        return device;
    }
    return nil;
}

- (void)playAlertKind:(NSInteger)kind preview:(BOOL)preview {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *enabledKey = kind == 0 ? kCQReplyAlertEnabled : kQSOCompleteAlertEnabled;
    id storedEnabled = [defaults objectForKey:enabledKey];
    if (!preview && storedEnabled && ![storedEnabled boolValue]) return;

    NSString *uid = [defaults stringForKey:kAlertOutputUID];
    if (![self safeAlertOutputWithUID:uid]) {
        if (preview && self.alertOutputStatusLabel)
            self.alertOutputStatusLabel.stringValue = @"Choose a listening output to hear the preview.";
        return;
    }
    NSInteger selection = [defaults integerForKey:(kind == 0 ? kCQReplyAlertTone : kQSOCompleteAlertTone)];
    NSInteger chime = (kind == 0 ? 0 : 2) + MAX(0, MIN(1, selection));
    NSSound *sound = [[NSSound alloc] initWithData:TX500AlertChimeData(chime)];
    if (!sound) return;
    [self.activeAlertSound stop];
    sound.playbackDeviceIdentifier = uid;
    id savedVolume = [defaults objectForKey:kAlertVolume];
    sound.volume = savedVolume ? (float)MAX(0.1, MIN(1.0, [savedVolume doubleValue])) : 0.6f;
    self.activeAlertSound = sound;
    if (![sound play] && preview && self.alertOutputStatusLabel)
        self.alertOutputStatusLabel.stringValue = @"That output is unavailable. Choose another speaker.";
}

- (void)alertPreviewClicked:(NSButton *)sender {
    [self playAlertKind:sender.tag preview:YES];
}

- (void)alertSettingChanged:(id)sender {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (sender == self.cqReplySoundCheckbox)
        [defaults setBool:self.cqReplySoundCheckbox.state == NSControlStateValueOn forKey:kCQReplyAlertEnabled];
    else if (sender == self.qsoCompleteSoundCheckbox)
        [defaults setBool:self.qsoCompleteSoundCheckbox.state == NSControlStateValueOn forKey:kQSOCompleteAlertEnabled];
    else if (sender == self.cqReplyTonePopup)
        [defaults setInteger:self.cqReplyTonePopup.indexOfSelectedItem forKey:kCQReplyAlertTone];
    else if (sender == self.qsoCompleteTonePopup)
        [defaults setInteger:self.qsoCompleteTonePopup.indexOfSelectedItem forKey:kQSOCompleteAlertTone];
    else if (sender == self.alertOutputPopup) {
        NSString *uid = self.alertOutputPopup.selectedItem.representedObject;
        if ([self safeAlertOutputWithUID:uid]) {
            [defaults setObject:uid forKey:kAlertOutputUID];
            self.alertOutputStatusLabel.stringValue = @"Alerts play only on this listening output.";
        }
    } else if (sender == self.alertVolumeSlider)
        [defaults setDouble:self.alertVolumeSlider.doubleValue forKey:kAlertVolume];
}

- (void)showSoundAlerts:(id)sender {
    (void)sender;
    if (self.soundAlertsPopover.isShown) {
        [self.soundAlertsPopover close];
        return;
    }
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSView *content = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 440, 326)];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    NSStackView *stack = [[NSStackView alloc] initWithFrame:NSZeroRect];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 9;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:15],
        [stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:15],
        [stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-15],
        [stack.bottomAnchor constraintLessThanOrEqualToAnchor:content.bottomAnchor constant:-12]
    ]];

    NSTextField *title = [NSTextField labelWithString:@"🔔  Digital sound alerts"];
    title.font = [NSFont systemFontOfSize:16 weight:NSFontWeightSemibold];
    NSTextField *subtitle = [NSTextField labelWithString:@"A little sparkle when a station calls — and a tiny celebration for a QSO."];
    subtitle.font = [NSFont systemFontOfSize:11];
    subtitle.textColor = NSColor.secondaryLabelColor;
    [stack addArrangedSubview:title];
    [stack addArrangedSubview:subtitle];

    NSArray<NSString *> *names = @[@"CQ reply", @"QSO complete"];
    NSArray<NSString *> *details = @[@"Hear when a station answers your CQ.", @"Hear after the exchange finishes successfully."];
    NSArray<NSArray<NSString *> *> *tones = @[@[@"✨ Signal Spark", @"🛸 Orbit Ping"],
                                               @[@"🏆 Victory Fanfare", @"🎮 Pixel Win"]];
    for (NSInteger kind = 0; kind < 2; kind++) {
        NSBox *card = [[NSBox alloc] initWithFrame:NSZeroRect];
        card.boxType = NSBoxCustom;
        card.cornerRadius = 9;
        card.borderWidth = 1;
        card.borderColor = NSColor.separatorColor;
        card.fillColor = NSColor.controlBackgroundColor;
        [card.heightAnchor constraintEqualToConstant:76].active = YES;
        [card.widthAnchor constraintEqualToConstant:410].active = YES;

        NSButton *toggle = [NSButton checkboxWithTitle:names[(NSUInteger)kind]
                                                target:self action:@selector(alertSettingChanged:)];
        toggle.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
        id saved = [defaults objectForKey:(kind == 0 ? kCQReplyAlertEnabled : kQSOCompleteAlertEnabled)];
        toggle.state = (!saved || [saved boolValue]) ? NSControlStateValueOn : NSControlStateValueOff;
        if (kind == 0) self.cqReplySoundCheckbox = toggle;
        else self.qsoCompleteSoundCheckbox = toggle;

        NSPopUpButton *tone = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        [tone addItemsWithTitles:tones[(NSUInteger)kind]];
        tone.controlSize = NSControlSizeSmall;
        tone.target = self;
        tone.action = @selector(alertSettingChanged:);
        NSInteger selected = [defaults integerForKey:(kind == 0 ? kCQReplyAlertTone : kQSOCompleteAlertTone)];
        [tone selectItemAtIndex:MAX(0, MIN(1, selected))];
        [tone.widthAnchor constraintEqualToConstant:155].active = YES;
        if (kind == 0) self.cqReplyTonePopup = tone;
        else self.qsoCompleteTonePopup = tone;

        NSButton *preview = [NSButton buttonWithTitle:@"▶ Play" target:self action:@selector(alertPreviewClicked:)];
        preview.bezelStyle = NSBezelStyleRounded;
        preview.controlSize = NSControlSizeSmall;
        preview.tag = kind;
        [preview.widthAnchor constraintEqualToConstant:64].active = YES;

        NSView *space = [NSView new];
        [space setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        NSStackView *row = [NSStackView stackViewWithViews:@[toggle, space, tone, preview]];
        row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
        row.alignment = NSLayoutAttributeCenterY;
        row.spacing = 5;
        NSTextField *detail = [NSTextField labelWithString:details[(NSUInteger)kind]];
        detail.font = [NSFont systemFontOfSize:10.5];
        detail.textColor = NSColor.secondaryLabelColor;
        NSStackView *cardStack = [NSStackView stackViewWithViews:@[row, detail]];
        cardStack.orientation = NSUserInterfaceLayoutOrientationVertical;
        cardStack.alignment = NSLayoutAttributeLeading;
        cardStack.spacing = 5;
        cardStack.translatesAutoresizingMaskIntoConstraints = NO;
        [card.contentView addSubview:cardStack];
        [NSLayoutConstraint activateConstraints:@[
            [cardStack.leadingAnchor constraintEqualToAnchor:card.contentView.leadingAnchor constant:10],
            [cardStack.trailingAnchor constraintEqualToAnchor:card.contentView.trailingAnchor constant:-10],
            [cardStack.centerYAnchor constraintEqualToAnchor:card.contentView.centerYAnchor],
            [row.widthAnchor constraintEqualToAnchor:cardStack.widthAnchor]
        ]];
        [stack addArrangedSubview:card];
    }

    NSTextField *outputLabel = [NSTextField labelWithString:@"Listening output"];
    outputLabel.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    self.alertOutputPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    self.alertOutputPopup.controlSize = NSControlSizeSmall;
    self.alertOutputPopup.target = self;
    self.alertOutputPopup.action = @selector(alertSettingChanged:);
    [self.alertOutputPopup.widthAnchor constraintEqualToConstant:245].active = YES;
    NSString *savedUID = [defaults stringForKey:kAlertOutputUID];
    for (NSDictionary<NSString *, NSString *> *device in self.audioEngine.outputDevices) {
        NSString *uid = device[@"uid"];
        if (![self safeAlertOutputWithUID:uid]) continue;
        [self.alertOutputPopup addItemWithTitle:device[@"name"] ?: @"Speaker"];
        self.alertOutputPopup.lastItem.representedObject = uid;
    }
    if (self.alertOutputPopup.numberOfItems == 0) {
        [self.alertOutputPopup addItemWithTitle:@"No listening output available"];
        self.alertOutputPopup.enabled = NO;
    } else {
        NSInteger selected = [self.alertOutputPopup indexOfItemWithRepresentedObject:savedUID];
        if (selected < 0) {
            selected = 0;
            [defaults setObject:self.alertOutputPopup.itemArray[0].representedObject forKey:kAlertOutputUID];
        }
        [self.alertOutputPopup selectItemAtIndex:selected];
    }
    NSStackView *outputRow = [NSStackView stackViewWithViews:@[outputLabel, self.alertOutputPopup]];
    outputRow.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    outputRow.alignment = NSLayoutAttributeCenterY;
    outputRow.spacing = 10;
    [stack addArrangedSubview:outputRow];

    NSTextField *volumeLabel = [NSTextField labelWithString:@"Volume"];
    volumeLabel.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    self.alertVolumeSlider = [[NSSlider alloc] initWithFrame:NSZeroRect];
    self.alertVolumeSlider.minValue = 0.1;
    self.alertVolumeSlider.maxValue = 1.0;
    id savedVolume = [defaults objectForKey:kAlertVolume];
    self.alertVolumeSlider.doubleValue = savedVolume ? [savedVolume doubleValue] : 0.6;
    self.alertVolumeSlider.target = self;
    self.alertVolumeSlider.action = @selector(alertSettingChanged:);
    [self.alertVolumeSlider.widthAnchor constraintEqualToConstant:242].active = YES;
    NSStackView *volumeRow = [NSStackView stackViewWithViews:@[volumeLabel, self.alertVolumeSlider]];
    volumeRow.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    volumeRow.alignment = NSLayoutAttributeCenterY;
    volumeRow.spacing = 10;
    [stack addArrangedSubview:volumeRow];

    self.alertOutputStatusLabel = [NSTextField labelWithString:
        self.alertOutputPopup.enabled ? @"Alerts play only on the selected listening output."
                                      : @"Connect Mac speakers or headphones to hear alerts."];
    self.alertOutputStatusLabel.font = [NSFont systemFontOfSize:10];
    self.alertOutputStatusLabel.textColor = NSColor.secondaryLabelColor;
    [stack addArrangedSubview:self.alertOutputStatusLabel];

    NSViewController *controller = [NSViewController new];
    controller.view = content;
    self.soundAlertsPopover = [NSPopover new];
    self.soundAlertsPopover.behavior = NSPopoverBehaviorTransient;
    self.soundAlertsPopover.contentSize = NSMakeSize(440, 326);
    self.soundAlertsPopover.contentViewController = controller;
    [self.soundAlertsPopover showRelativeToRect:self.soundAlertsButton.bounds
                                          ofView:self.soundAlertsButton preferredEdge:NSRectEdgeMaxY];
}

- (void)toggleAutoCQ:(id)sender {
    (void)sender;
    if (self.autoEngine.isAutoCQActive) {
        [self.autoEngine stopAutoCQ];
    } else {
        if (![self ensureOperatorCallsign]) return;
        if (!self.audioEngine.isSimulationMode && !self.audioEngine.catDialAndModeVerified) {
            [self appendToQSOConsole:@"[Auto-CQ] Confirm the radio frequency and DIG mode before starting CQ."];
            return;
        }
        if (self.autoEngine.isAutoHunterActive) {
            [self.autoEngine stopAutoHunter];
            self.autoHunterButton.title = @"Auto-Hunter";
        }
        if (!self.audioEngine.isMonitoring) {
            [self startStation];
        }
        if (!self.audioEngine.isMonitoring) {
            [self appendToQSOConsole:@"[Auto-CQ] Monitoring could not start; CQ remains off."];
            return;
        }
        [self.autoEngine startAutoCQWithLimit:self.autoCQStepper.integerValue];
        if (!self.autoEngine.isAutoCQActive) {
            [self appendToQSOConsole:@"[Auto-CQ] Could not arm CQ; see the diagnostic log."];
            [self refreshTransmitButtonState];
            return;
        }
    }
    [self refreshTransmitButtonState];
}

- (void)autoCQStepperChanged:(id)sender {
    (void)sender;
    self.autoCQCountLabel.stringValue = [NSString stringWithFormat:@"(%ld)", (long)self.autoCQStepper.integerValue];
    self.autoEngine.autoCQTargetCount = self.autoCQStepper.integerValue;
}

- (void)toggleAutoHunter:(id)sender {
    (void)sender;
    if (!self.autoEngine.isAutoHunterActive && self.audioEngine.isReceiveRecoveryPending) {
        [self appendToQSOConsole:@"[Auto-Hunter blocked] Confirm radio RX over CAT before restarting automatic contacts."];
        return;
    }
    if (self.autoEngine.isAutoHunterActive) {
        [self.autoEngine stopAutoHunter];
        self.autoHunterButton.title = @"Auto-Hunter";
    } else {
        if (![self ensureOperatorCallsign]) return;
        if (self.autoEngine.isAutoCQActive) {
            [self.autoEngine stopAutoCQ];
            self.autoCQButton.title = @"Auto-CQ";
        }
        if (!self.audioEngine.isMonitoring) {
            [self startStation];
        }
        [self.autoEngine startAutoHunter];
        self.autoHunterButton.title = self.autoEngine.isAutoHunterActive ? @"Stop Hunter" : @"Auto-Hunter";
    }
    [self refreshTransmitButtonState];
}

- (void)hunterCriteriaChanged:(id)sender {
    (void)sender;
    self.autoEngine.autoHunterCriteria = (TX500FT8HunterCriteria)self.hunterCriteriaPopup.indexOfSelectedItem;
}

// Transmit controls need the operator's own callsign, except in Simulation
// Mode, which never keys the radio. A callsign typed in My Call but not yet
// confirmed with Return is applied here first.
- (BOOL)ensureOperatorCallsign {
    NSString *typed = [self.myCallField.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (typed.length > 0 && ![typed.uppercaseString isEqualToString:self.audioEngine.myCallsign.uppercaseString])
        [self stationInfoEdited:self.myCallField];
    // Show, and build the Tx messages from, exactly the callsign that will be sent.
    if (self.audioEngine.hasOperatorCallsign && ![self.myCallField.stringValue isEqualToString:self.audioEngine.myCallsign]) {
        self.myCallField.stringValue = self.audioEngine.myCallsign;
        [self updateTransmitMatrixLabels];
    }
    if (self.audioEngine.isSimulationMode || self.audioEngine.hasOperatorCallsign) return YES;
    [self appendToQSOConsole:@"[TX blocked] Enter your callsign in My Call or Station before transmitting."];
    return NO;
}

- (void)stationInfoEdited:(id)sender {
    (void)sender;
    NSString *call = [self.myCallField.stringValue.uppercaseString stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *grid = [self.myGridField.stringValue.uppercaseString stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (call.length > 0) {
        self.audioEngine.myCallsign = call;
        [[NSUserDefaults standardUserDefaults] setObject:call forKey:@"TX500_OperatorCallsign"];
    }
    if (grid.length > 0) {
        self.audioEngine.myGrid = grid;
        [[NSUserDefaults standardUserDefaults] setObject:grid forKey:@"TX500_OperatorGrid"];
    }
    [[NSUserDefaults standardUserDefaults] synchronize];
    [self updateTransmitMatrixLabels];
    [self refreshMapHomeGrid];
    [NSNotificationCenter.defaultCenter postNotificationName:@"TX500StationSettingsChangedNotification" object:self];
}

- (void)reloadStationPreferences {
    self.pskReporterEnabled=[NSUserDefaults.standardUserDefaults boolForKey:@"TX500_FT8_PSKReporterEnabled"];
    self.pskReporterCheckbox.state=self.pskReporterEnabled?NSControlStateValueOn:NSControlStateValueOff;
    // The saved station identity is authoritative, including an emptied one.
    // Text the operator is still typing in a field is left alone.
    NSString *call = [[NSUserDefaults standardUserDefaults] stringForKey:@"TX500_OperatorCallsign"] ?: @"";
    BOOL callUntouched = [self.myCallField.stringValue.uppercaseString isEqualToString:(self.audioEngine.myCallsign ?: @"").uppercaseString];
    self.audioEngine.myCallsign = call;
    if (!self.myCallField.currentEditor || callUntouched) self.myCallField.stringValue = call;
    NSString *grid = [[NSUserDefaults standardUserDefaults] stringForKey:@"TX500_OperatorGrid"] ?: @"";
    BOOL gridUntouched = [self.myGridField.stringValue.uppercaseString isEqualToString:(self.audioEngine.myGrid ?: @"").uppercaseString];
    self.audioEngine.myGrid = grid;
    [self refreshMapHomeGrid];
    if (!self.myGridField.currentEditor || gridUntouched) self.myGridField.stringValue = grid;

    [self updateTransmitMatrixLabels];
    [self.bandActivityTableView reloadData];
    [self.rxFreqTableView reloadData];
}

#pragma mark - Split / Fake It Mode

- (void)toggleFakeIt:(id)sender {
    (void)sender;
    self.audioEngine.splitFakeItEnabled = (self.fakeItCheckbox.state == NSControlStateValueOn);
    [[NSUserDefaults standardUserDefaults] setBool:self.audioEngine.splitFakeItEnabled forKey:@"TX500_FT8_FakeItEnabled"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    [self appendToQSOConsole:[NSString stringWithFormat:@"[Split / Fake It] %@ (Tone centered at 1500 Hz, VFO shifted via CAT)",
                              self.audioEngine.splitFakeItEnabled ? @"ENABLED" : @"DISABLED"]];
}

- (void)toggleAutoAudioLevel:(id)sender {
    (void)sender;
    self.audioEngine.autoAudioLevelEnabled = (self.autoLevelCheckbox.state == NSControlStateValueOn);
    [[NSUserDefaults standardUserDefaults] setBool:self.audioEngine.autoAudioLevelEnabled forKey:@"TX500_FT8_AutoALCEnabled"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    if (!self.audioEngine.autoAudioLevelEnabled) {
        self.audioEngine.txOutputGain = 1.0f;
    }
    [self appendToQSOConsole:[NSString stringWithFormat:@"[Auto-ALC] %@ (Target RM2 MIC/DIG 16–20/30 dots; current gain %.2f×)",
                              self.audioEngine.autoAudioLevelEnabled ? @"ENABLED" : @"DISABLED (1.00×)",
                              self.audioEngine.txOutputGain]];
}

#pragma mark - Waterfall DSP & Palette Controls

- (void)paletteChanged:(id)sender {
    (void)sender;
    NSInteger idx = self.palettePopup.indexOfSelectedItem;
    if (idx >= 0 && idx < (NSInteger)[TX500FT8WaterfallView paletteNames].count) {
        self.waterfallView.palette = (TX500FT8Palette)idx;
        [[NSUserDefaults standardUserDefaults] setInteger:idx forKey:@"TX500_FT8_WaterfallPalette"];
        [[NSUserDefaults standardUserDefaults] synchronize];
    }
}

- (void)gainSliderChanged:(id)sender {
    (void)sender;
    self.waterfallView.gain = self.gainSlider.floatValue;
    [[NSUserDefaults standardUserDefaults] setFloat:self.gainSlider.floatValue forKey:@"TX500_FT8_WaterfallGain"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

- (void)contrastSliderChanged:(id)sender {
    (void)sender;
    self.waterfallView.contrastFloor = self.contrastSlider.floatValue;
    [[NSUserDefaults standardUserDefaults] setFloat:self.contrastSlider.floatValue forKey:@"TX500_FT8_WaterfallContrast"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

- (void)toggleCallsignTags:(id)sender {
    (void)sender;
    BOOL enabled = (self.callsignTagsCheckbox.state == NSControlStateValueOn);
    self.waterfallView.showCallsignTags = enabled;
    [self.waterfallView setNeedsDisplay:YES];
}

- (void)toggleWaterfallCollapse:(id)sender {
    (void)sender;
    self.isWaterfallCollapsed = !self.isWaterfallCollapsed;
    if (self.isWaterfallCollapsed) {
        self.slotProgressView.hidden = YES;
        self.waterfallView.hidden = YES;
        [NSLayoutConstraint deactivateConstraints:@[self.panadapterExpandedBottomConstraint]];
        [NSLayoutConstraint activateConstraints:@[self.panadapterCollapsedBottomConstraint]];
        self.collapseWaterfallButton.title = @"▾ Show WF";
    } else {
        self.slotProgressView.hidden = NO;
        self.waterfallView.hidden = NO;
        [NSLayoutConstraint deactivateConstraints:@[self.panadapterCollapsedBottomConstraint]];
        [NSLayoutConstraint activateConstraints:@[self.panadapterExpandedBottomConstraint]];
        self.collapseWaterfallButton.title = @"− Hide WF";
    }
    [self.view layoutSubtreeIfNeeded];
}

#pragma mark - PSKReporter Spot Broadcasting

- (void)togglePSKReporter:(id)sender {
    (void)sender;
    self.pskReporterEnabled = (self.pskReporterCheckbox.state == NSControlStateValueOn);
    TX500PSKReporter.sharedReporter.enabled=self.pskReporterEnabled;
    [[NSUserDefaults standardUserDefaults] setBool:self.pskReporterEnabled forKey:@"TX500_FT8_PSKReporterEnabled"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    [self appendToQSOConsole:[NSString stringWithFormat:@"[PSKReporter] Spotting to pskreporter.info %@",
                              self.pskReporterEnabled ? @"ENABLED" : @"DISABLED"]];
}

- (void)sendPSKReporterSpots:(NSArray<TX500FT8Message *> *)messages {
    if(!self.pskReporterEnabled || self.audioEngine.isSimulationMode || !self.audioEngine.hasOperatorCallsign) return;
    NSDictionary *receiver=@{@"call":self.audioEngine.myCallsign ?: @"",
                             @"grid":self.audioEngine.myGrid ?: @"",
                             @"antenna":[NSUserDefaults.standardUserDefaults stringForKey:@"TX500_StationAntenna"] ?: @"",
                             @"rig":@"Lab599 TX-500"};
    uint64_t dial=self.audioEngine.dialFrequencyHz;
    NSString *mode=self.protocol==TX500_FT8_PROTOCOL_FT4 ? @"FT4" : @"FT8";
    for(TX500FT8Message *m in messages) {
        if(!isfinite(m.freqHz) || m.freqHz<0 || m.freqHz>12000 || m.isCycleSeparator) continue;
        NSDictionary *spot=@{@"call":m.callerCall ?: @"",@"grid":m.grid ?: @"",@"hz":@(dial+(uint64_t)llround(m.freqHz)),@"mode":mode,@"time":@((uint32_t)(m.timestamp ?: NSDate.date).timeIntervalSince1970)};
        [TX500PSKReporter.sharedReporter enqueue:spot receiver:receiver];
    }
}

#pragma mark - Keyboard Shortcuts (Space, F1..F6, Esc)

- (void)setupKeyboardShortcuts {
    __weak typeof(self) weakSelf = self;
    _keyEventMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.view.hidden || !strongSelf.view.window || !strongSelf.view.window.isKeyWindow || strongSelf.view.window.attachedSheet) {
            return event;
        }

        // Check if actively typing in an editable text field
        id firstResponder = strongSelf.view.window.firstResponder;
        BOOL isEditingText = [firstResponder isKindOfClass:[NSTextView class]] && [(NSTextView *)firstResponder isFieldEditor];

        // Esc (keyCode 53): Abort QSO / Halt TX immediately
        if (event.keyCode == 53) {
            [strongSelf abortClicked:nil];
            return nil;
        }

        if (isEditingText) {
            return event;
        }

        // Space (keyCode 49): Answer latest CQ or toggle Auto-CQ
        if (event.keyCode == 49) {
            [strongSelf answerLatestCQ];
            return nil;
        }

        // F1..F6 function keys
        NSInteger txStep = 0;
        switch (event.keyCode) {
            case 122: txStep = 1; break; // F1
            case 120: txStep = 2; break; // F2
            case 99:  txStep = 3; break; // F3
            case 118: txStep = 4; break; // F4
            case 96:  txStep = 5; break; // F5
            case 97:  txStep = 6; break; // F6
            default: break;
        }
        if (txStep >= 1 && txStep <= 6) {
            [strongSelf triggerTxStep:txStep];
            return nil;
        }

        return event;
    }];
}

- (void)answerLatestCQ {
    for (TX500FT8Message *m in self.filteredDecodes) {
        if (m.isCQ && m.callerCall.length > 0) {
            if (![self ensureOperatorCallsign]) return;
            self.dxCallField.stringValue = m.callerCall;
            self.dxGridField.stringValue = m.grid ?: @"";
            [self dxCallEdited:nil];
            [self.autoEngine engageStation:m];
            [self appendToQSOConsole:[NSString stringWithFormat:@"[Shortcut Space] Engaging CQ from %@", m.callerCall]];
            return;
        }
    }
    [self toggleAutoCQ:nil];
}

- (void)triggerTxStep:(NSInteger)step {
    if (step >= 1 && step <= (NSInteger)self.txMessageButtons.count) {
        NSButton *btn = self.txMessageButtons[step - 1];
        [self txMatrixButtonClicked:btn];
        [self appendToQSOConsole:[NSString stringWithFormat:@"[Shortcut F%ld] Tx %ld Queued", (long)step, (long)step]];
    }
}

#pragma mark - Station History (Worked Calls / Grids / Countries)

- (void)loadWorkedStationHistory {
    NSArray *calls = [[NSUserDefaults standardUserDefaults] arrayForKey:@"TX500_FT8_WorkedCalls"];
    self.workedCallsigns = [NSMutableSet setWithArray:calls ?: @[]];

    NSArray *grids = [[NSUserDefaults standardUserDefaults] arrayForKey:@"TX500_FT8_WorkedGrids"];
    self.workedGrids = [NSMutableSet setWithArray:grids ?: @[]];

    NSArray *countries = [[NSUserDefaults standardUserDefaults] arrayForKey:@"TX500_FT8_WorkedCountries"];
    self.workedCountries = [NSMutableSet setWithArray:countries ?: @[]];
}

- (void)saveWorkedStationHistory {
    [[NSUserDefaults standardUserDefaults] setObject:[self.workedCallsigns allObjects] forKey:@"TX500_FT8_WorkedCalls"];
    [[NSUserDefaults standardUserDefaults] setObject:[self.workedGrids allObjects] forKey:@"TX500_FT8_WorkedGrids"];
    [[NSUserDefaults standardUserDefaults] setObject:[self.workedCountries allObjects] forKey:@"TX500_FT8_WorkedCountries"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

#pragma mark - QRZ.com / HamQTH Right-Click Context Menu

- (void)setupTableContextMenu:(NSTableView *)table {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"DX Actions"];

    NSMenuItem *qrzItem = [[NSMenuItem alloc] initWithTitle:@"Look up on QRZ.com" action:@selector(lookupQRZFromMenu:) keyEquivalent:@""];
    qrzItem.target = self;
    [menu addItem:qrzItem];

    NSMenuItem *hamqthItem = [[NSMenuItem alloc] initWithTitle:@"Look up on HamQTH" action:@selector(lookupHamQTHFromMenu:) keyEquivalent:@""];
    hamqthItem.target = self;
    [menu addItem:hamqthItem];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *engageItem = [[NSMenuItem alloc] initWithTitle:@"Engage Station (Call)" action:@selector(engageFromMenu:) keyEquivalent:@""];
    engageItem.target = self;
    [menu addItem:engageItem];

    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *resetColumnsItem = [[NSMenuItem alloc] initWithTitle:@"Reset Column Layout" action:@selector(resetColumnLayout:) keyEquivalent:@""];
    resetColumnsItem.target = self;
    resetColumnsItem.representedObject = table;
    [menu addItem:resetColumnsItem];

    table.menu = menu;

    NSMenu *headerMenu = [[NSMenu alloc] initWithTitle:@"Columns"];
    NSMenuItem *headerResetItem = [[NSMenuItem alloc] initWithTitle:@"Reset Column Layout" action:@selector(resetColumnLayout:) keyEquivalent:@""];
    headerResetItem.target = self;
    headerResetItem.representedObject = table;
    [headerMenu addItem:headerResetItem];
    table.headerView.menu = headerMenu;
}

- (void)resetColumnLayout:(NSMenuItem *)sender {
    NSTableView *table = [sender.representedObject isKindOfClass:NSTableView.class] ? sender.representedObject : nil;
    if (!table) return;

    NSArray<NSString *> *order = (table == self.bandActivityTableView)
        ? @[kColTime, kColSNR, kColDT, kColFreq, kColMsg, kColCountry, kColGrid, kColDistance]
        : @[kColTime, kColSNR, kColFreq, kColMsg];
    NSDictionary<NSString *, NSNumber *> *widths = @{
        kColTime: @72, kColSNR: @44, kColDT: @48, kColFreq: @58,
        kColMsg: @180, kColCountry: @120, kColGrid: @58, kColDistance: @70
    };

    for (NSInteger destination = 0; destination < (NSInteger)order.count; destination++) {
        NSString *identifier = order[destination];
        NSInteger source = [table columnWithIdentifier:identifier];
        if (source >= 0 && source != destination) [table moveColumn:source toColumn:destination];
        NSTableColumn *column = [table tableColumnWithIdentifier:identifier];
        if (column) column.width = widths[identifier].doubleValue;
    }
    [table tile];
}

- (TX500FT8Message *)messageForMenuAction:(id)sender {
    (void)sender;
    if (self.bandActivityTableView.clickedRow >= 0 && self.bandActivityTableView.clickedRow < (NSInteger)self.filteredDecodes.count) {
        return self.filteredDecodes[self.bandActivityTableView.clickedRow];
    }
    if (self.rxFreqTableView.clickedRow >= 0 && self.rxFreqTableView.clickedRow < (NSInteger)self.rxFreqDecodes.count) {
        return self.rxFreqDecodes[self.rxFreqTableView.clickedRow];
    }
    if (self.bandActivityTableView.selectedRow >= 0 && self.bandActivityTableView.selectedRow < (NSInteger)self.filteredDecodes.count) {
        return self.filteredDecodes[self.bandActivityTableView.selectedRow];
    }
    if (self.rxFreqTableView.selectedRow >= 0 && self.rxFreqTableView.selectedRow < (NSInteger)self.rxFreqDecodes.count) {
        return self.rxFreqDecodes[self.rxFreqTableView.selectedRow];
    }
    return nil;
}

- (void)lookupQRZFromMenu:(id)sender {
    TX500FT8Message *m = [self messageForMenuAction:sender];
    NSString *call = m.callerCall ?: self.dxCallField.stringValue;
    if (call.length > 0) {
        NSString *urlStr = [NSString stringWithFormat:@"https://www.qrz.com/db/%@", [call stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]]];
        [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:urlStr]];
    }
}

- (void)lookupHamQTHFromMenu:(id)sender {
    TX500FT8Message *m = [self messageForMenuAction:sender];
    NSString *call = m.callerCall ?: self.dxCallField.stringValue;
    if (call.length > 0) {
        NSString *urlStr = [NSString stringWithFormat:@"https://www.hamqth.com/%@", [call stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]]];
        [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:urlStr]];
    }
}

- (void)engageFromMenu:(id)sender {
    TX500FT8Message *m = [self messageForMenuAction:sender];
    if (m) {
        self.dxCallField.stringValue = m.callerCall ?: @"";
        self.dxGridField.stringValue = m.grid ?: @"";
        [self dxCallEdited:nil];
        [self manuallyEngageMessage:m];
    }
}

- (void)manuallyEngageMessage:(TX500FT8Message *)message {
    if (!message || message.isMyTransmission || message.callerCall.length == 0) return;
    if (![self ensureOperatorCallsign]) return;
    if (self.autoEngine.isQSOActive && self.autoEngine.activeDXCall.length > 0) {
        [self appendToQSOConsole:[NSString stringWithFormat:
            @"[Manual Call] %@ was not selected because the QSO with %@ is still in progress.",
            message.callerCall, self.autoEngine.activeDXCall]];
        return;
    }

    // A deliberate table action takes ownership from autonomous calling, but
    // never interrupts an unfinished contact (guarded above).
    if (self.autoEngine.isAutoCQActive) [self.autoEngine stopAutoCQ];
    if (self.autoEngine.isAutoHunterActive) [self.autoEngine stopAutoHunter];
    if (!self.audioEngine.isMonitoring) [self startStation];
    [self.autoEngine engageStation:message];
    [self refreshTransmitButtonState];

    NSString *kind = message.isCQ ? @"CQ" : @"decoded station";
    [self appendToQSOConsole:[NSString stringWithFormat:
        @"[Manual Call] Double-clicked %@ from %@ at %.0f Hz; Tx 1 armed on the opposite slot.",
        message.callerCall, kind, message.freqHz]];
}

#pragma mark - QSO Auto-Logging Dialog / Sheet

- (void)promptAutoLogQSO:(TX500FT8LoggedQSO *)qso {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = [NSString stringWithFormat:@"Log QSO: %@", qso.callsign ?: @"-"];
        alert.informativeText = @"Confirm or adjust contact parameters for the ADIF logbook:";
        alert.alertStyle = NSAlertStyleInformational;
        [alert addButtonWithTitle:@"Log QSO"];
        [alert addButtonWithTitle:@"Discard"];

        NSView *acc = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 360, 140)];

        NSTextField *callLbl = [NSTextField labelWithString:@"Call:"];
        callLbl.frame = NSMakeRect(0, 112, 40, 18);
        NSTextField *callField = [[NSTextField alloc] initWithFrame:NSMakeRect(45, 110, 110, 22)];
        callField.stringValue = qso.callsign ?: @"";

        NSTextField *gridLbl = [NSTextField labelWithString:@"Grid:"];
        gridLbl.frame = NSMakeRect(175, 112, 40, 18);
        NSTextField *gridField = [[NSTextField alloc] initWithFrame:NSMakeRect(220, 110, 90, 22)];
        gridField.stringValue = qso.grid ?: @"";

        NSTextField *rstSentLbl = [NSTextField labelWithString:@"Sent:"];
        rstSentLbl.frame = NSMakeRect(0, 82, 40, 18);
        NSTextField *rstSentField = [[NSTextField alloc] initWithFrame:NSMakeRect(45, 80, 80, 22)];
        rstSentField.stringValue = qso.rstSent ?: @"-10";

        NSTextField *rstRcvdLbl = [NSTextField labelWithString:@"Rcvd:"];
        rstRcvdLbl.frame = NSMakeRect(175, 82, 40, 18);
        NSTextField *rstRcvdField = [[NSTextField alloc] initWithFrame:NSMakeRect(220, 80, 80, 22)];
        rstRcvdField.stringValue = qso.rstRcvd ?: @"-10";

        NSTextField *bandLbl = [NSTextField labelWithString:@"Band:"];
        bandLbl.frame = NSMakeRect(0, 52, 40, 18);
        NSTextField *bandField = [[NSTextField alloc] initWithFrame:NSMakeRect(45, 50, 80, 22)];
        bandField.stringValue = qso.band ?: @"20m";

        NSTextField *pwrLbl = [NSTextField labelWithString:@"Power:"];
        pwrLbl.frame = NSMakeRect(175, 52, 40, 18);
        NSTextField *pwrField = [[NSTextField alloc] initWithFrame:NSMakeRect(220, 50, 80, 22)];
        pwrField.stringValue = @"10 W";

        NSTextField *commLbl = [NSTextField labelWithString:@"Comment:"];
        commLbl.frame = NSMakeRect(0, 22, 60, 18);
        NSTextField *commField = [[NSTextField alloc] initWithFrame:NSMakeRect(65, 20, 280, 22)];
        commField.stringValue = @"Lab599 Discovery TX-500 Portable";

        [acc addSubview:callLbl]; [acc addSubview:callField];
        [acc addSubview:gridLbl]; [acc addSubview:gridField];
        [acc addSubview:rstSentLbl]; [acc addSubview:rstSentField];
        [acc addSubview:rstRcvdLbl]; [acc addSubview:rstRcvdField];
        [acc addSubview:bandLbl]; [acc addSubview:bandField];
        [acc addSubview:pwrLbl]; [acc addSubview:pwrField];
        [acc addSubview:commLbl]; [acc addSubview:commField];

        alert.accessoryView = acc;

        NSWindow *win = self.view.window;
        void (^completionHandler)(NSModalResponse) = ^(NSModalResponse res) {
            if (res == NSAlertFirstButtonReturn) {
                NSString *savedCall = callField.stringValue.uppercaseString;
                NSString *savedGrid = gridField.stringValue.uppercaseString;
                if (savedCall.length > 0) {
                    [self.workedCallsigns addObject:savedCall];
                }
                if (savedGrid.length >= 4) {
                    [self.workedGrids addObject:savedGrid];
                }
                qso.callsign = savedCall;
                qso.grid = savedGrid;
                qso.rstSent = rstSentField.stringValue;
                qso.rstRcvd = rstRcvdField.stringValue;
                qso.band = bandField.stringValue;
                [self.autoEngine logCompletedQSOToADIF:qso];
                [self saveWorkedStationHistory];
                [self appendToQSOConsole:[NSString stringWithFormat:@"★ QSO WITH %@ CONFIRMED & ARCHIVED TO ADIF LOGBOOK.", savedCall]];
                [self applyTableFilters];
            } else {
                [self appendToQSOConsole:[NSString stringWithFormat:@"[Log QSO] Entry for %@ discarded.", qso.callsign]];
            }
        };

        if (win) {
            [alert beginSheetModalForWindow:win completionHandler:completionHandler];
        } else {
            NSModalResponse res = [alert runModal];
            completionHandler(res);
        }
    });
}

- (void)openLogsFolderClicked:(id)sender {
    (void)sender;
    NSString *path = [TX500FT8AudioEngine allDecodesADIFPath];
    NSString *dir = [path stringByDeletingLastPathComponent];
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:dir]];
}

- (void)showSessionLogClicked:(id)sender {
    (void)sender;
    if (!self.sessionLogWindow) {
        NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 1220, 680)
                                                      styleMask:(NSWindowStyleMaskTitled |
                                                                 NSWindowStyleMaskClosable |
                                                                 NSWindowStyleMaskResizable)
                                                        backing:NSBackingStoreBuffered
                                                          defer:NO];
        panel.title = @"Digital Contacts · FT8 / FT4 Logbook";
        panel.minSize = NSMakeSize(900, 540);
        panel.releasedWhenClosed = NO;
        panel.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary;

        NSView *content = panel.contentView;
        NSVisualEffectView *toolbar = [[NSVisualEffectView alloc] initWithFrame:NSZeroRect];
        toolbar.translatesAutoresizingMaskIntoConstraints = NO;
        toolbar.material = NSVisualEffectMaterialHeaderView;
        toolbar.blendingMode = NSVisualEffectBlendingModeWithinWindow;
        toolbar.state = NSVisualEffectStateFollowsWindowActiveState;
        [content addSubview:toolbar];

        NSTextField *heading = [NSTextField labelWithString:@"Successful Digital Contacts"];
        heading.translatesAutoresizingMaskIntoConstraints = NO;
        heading.font = [NSFont systemFontOfSize:17 weight:NSFontWeightSemibold];
        [toolbar addSubview:heading];

        self.sessionLogSummaryLabel = [NSTextField labelWithString:@"Loading logbook…"];
        self.sessionLogSummaryLabel.translatesAutoresizingMaskIntoConstraints = NO;
        self.sessionLogSummaryLabel.textColor = NSColor.secondaryLabelColor;
        self.sessionLogSummaryLabel.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
        [toolbar addSubview:self.sessionLogSummaryLabel];

        self.sessionLogSearchField = [[NSSearchField alloc] initWithFrame:NSZeroRect];
        self.sessionLogSearchField.translatesAutoresizingMaskIntoConstraints = NO;
        self.sessionLogSearchField.placeholderString = @"Search call, grid, country, name or notes";
        self.sessionLogSearchField.delegate = (id<NSSearchFieldDelegate>)self;
        [toolbar addSubview:self.sessionLogSearchField];

        self.sessionLogModeFilter = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        self.sessionLogModeFilter.translatesAutoresizingMaskIntoConstraints = NO;
        [self.sessionLogModeFilter addItemsWithTitles:@[@"FT8 + FT4", @"FT8", @"FT4"]];
        self.sessionLogModeFilter.target = self;
        self.sessionLogModeFilter.action = @selector(sessionLogFilterChanged:);
        [toolbar addSubview:self.sessionLogModeFilter];

        NSButton *refresh = [NSButton buttonWithTitle:@"Refresh" target:self action:@selector(sessionLogFilterChanged:)];
        refresh.translatesAutoresizingMaskIntoConstraints = NO;
        refresh.bezelStyle = NSBezelStyleRounded;
        [toolbar addSubview:refresh];

        NSTableView *table = [[NSTableView alloc] initWithFrame:NSZeroRect];
        table.dataSource = self;
        table.delegate = self;
        table.rowHeight = 24.0;
        table.usesAlternatingRowBackgroundColors = YES;
        table.allowsColumnReordering = YES;
        table.allowsColumnResizing = YES;
        table.allowsMultipleSelection = NO;
        table.columnAutoresizingStyle = NSTableViewNoColumnAutoresizing;
        table.headerView = [[NSTableHeaderView alloc] initWithFrame:NSZeroRect];

        NSArray<NSArray<NSString *> *> *columns = @[
            @[@"qsoDate", @"Date", @"92"],
            @[@"qsoTime", @"UTC", @"70"],
            @[@"qsoCall", @"Callsign", @"92"],
            @[@"qsoBand", @"Band", @"58"],
            @[@"qsoFreq", @"Frequency", @"92"],
            @[@"qsoMode", @"Mode", @"58"],
            @[@"qsoSent", @"Sent", @"58"],
            @[@"qsoRcvd", @"Rcvd", @"58"],
            @[@"qsoGrid", @"Grid", @"72"],
            @[@"qsoCountry", @"Country", @"145"],
            @[@"qsoName", @"Name", @"150"],
            @[@"qsoPower", @"Power", @"62"],
            @[@"qsoNotes", @"Notes", @"220"]
        ];
        for (NSArray<NSString *> *spec in columns) {
            NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:spec[0]];
            column.title = spec[1];
            column.width = spec[2].doubleValue;
            column.minWidth = 45.0;
            column.resizingMask = NSTableColumnUserResizingMask | NSTableColumnAutoresizingMask;
            [table addTableColumn:column];
        }

        NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
        scroll.translatesAutoresizingMaskIntoConstraints = NO;
        scroll.hasVerticalScroller = YES;
        scroll.hasHorizontalScroller = YES;
        scroll.autohidesScrollers = YES;
        scroll.borderType = NSBezelBorder;
        scroll.documentView = table;
        [content addSubview:scroll];

        NSBox *editor = [[NSBox alloc] initWithFrame:NSZeroRect];
        editor.translatesAutoresizingMaskIntoConstraints = NO;
        editor.boxType = NSBoxCustom;
        editor.cornerRadius = 8;
        editor.borderWidth = 1;
        editor.borderColor = [NSColor.separatorColor colorWithAlphaComponent:0.7];
        editor.fillColor = [NSColor.controlBackgroundColor colorWithAlphaComponent:0.78];
        [content addSubview:editor];

        NSTextField *(^makeField)(void) = ^NSTextField *{
            NSTextField *field = [[NSTextField alloc] initWithFrame:NSZeroRect];
            field.translatesAutoresizingMaskIntoConstraints = NO;
            field.font = [NSFont systemFontOfSize:12];
            return field;
        };
        NSTextField *(^makeCaption)(NSString *) = ^NSTextField *(NSString *title) {
            NSTextField *label = [NSTextField labelWithString:title];
            label.font = [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
            label.textColor = NSColor.secondaryLabelColor;
            return label;
        };
        self.sessionLogCallField = makeField();
        self.sessionLogNameField = makeField();
        self.sessionLogGridField = makeField();
        self.sessionLogCountryField = makeField();
        self.sessionLogQTHField = makeField();
        self.sessionLogSentField = makeField();
        self.sessionLogRcvdField = makeField();
        self.sessionLogPowerField = makeField();
        self.sessionLogNotesField = makeField();

        NSGridView *grid = [NSGridView gridViewWithViews:@[
            @[makeCaption(@"Callsign"), self.sessionLogCallField, makeCaption(@"Name"), self.sessionLogNameField],
            @[makeCaption(@"Grid"), self.sessionLogGridField, makeCaption(@"Country"), self.sessionLogCountryField],
            @[makeCaption(@"QTH"), self.sessionLogQTHField, makeCaption(@"Power (W)"), self.sessionLogPowerField],
            @[makeCaption(@"Sent"), self.sessionLogSentField, makeCaption(@"Received"), self.sessionLogRcvdField],
            @[makeCaption(@"Notes"), self.sessionLogNotesField, [NSView new], [NSView new]]
        ]];
        grid.translatesAutoresizingMaskIntoConstraints = NO;
        grid.rowSpacing = 7;
        grid.columnSpacing = 8;
        [grid mergeCellsInHorizontalRange:NSMakeRange(1, 3) verticalRange:NSMakeRange(4, 1)];
        [editor.contentView addSubview:grid];

        NSButton *save = [NSButton buttonWithTitle:@"Save Contact Details" target:self action:@selector(saveSuccessfulContactDetails:)];
        save.translatesAutoresizingMaskIntoConstraints = NO;
        save.bezelStyle = NSBezelStyleRounded;
        save.keyEquivalent = @"\r";
        [editor.contentView addSubview:save];

        self.sessionLogEditorStatusLabel = [NSTextField labelWithString:@"Select a contact to review or edit its details."];
        self.sessionLogEditorStatusLabel.translatesAutoresizingMaskIntoConstraints = NO;
        self.sessionLogEditorStatusLabel.textColor = NSColor.secondaryLabelColor;
        self.sessionLogEditorStatusLabel.font = [NSFont systemFontOfSize:11];
        [editor.contentView addSubview:self.sessionLogEditorStatusLabel];

        [NSLayoutConstraint activateConstraints:@[
            [toolbar.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
            [toolbar.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
            [toolbar.topAnchor constraintEqualToAnchor:content.topAnchor],
            [toolbar.heightAnchor constraintEqualToConstant:64],
            [heading.leadingAnchor constraintEqualToAnchor:toolbar.leadingAnchor constant:16],
            [heading.topAnchor constraintEqualToAnchor:toolbar.topAnchor constant:9],
            [self.sessionLogSummaryLabel.leadingAnchor constraintEqualToAnchor:heading.leadingAnchor],
            [self.sessionLogSummaryLabel.topAnchor constraintEqualToAnchor:heading.bottomAnchor constant:2],
            [refresh.trailingAnchor constraintEqualToAnchor:toolbar.trailingAnchor constant:-14],
            [refresh.centerYAnchor constraintEqualToAnchor:toolbar.centerYAnchor],
            [self.sessionLogModeFilter.trailingAnchor constraintEqualToAnchor:refresh.leadingAnchor constant:-8],
            [self.sessionLogModeFilter.centerYAnchor constraintEqualToAnchor:toolbar.centerYAnchor],
            [self.sessionLogModeFilter.widthAnchor constraintEqualToConstant:112],
            [self.sessionLogSearchField.trailingAnchor constraintEqualToAnchor:self.sessionLogModeFilter.leadingAnchor constant:-8],
            [self.sessionLogSearchField.centerYAnchor constraintEqualToAnchor:toolbar.centerYAnchor],
            [self.sessionLogSearchField.widthAnchor constraintEqualToConstant:285],
            [scroll.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:12],
            [scroll.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12],
            [scroll.topAnchor constraintEqualToAnchor:toolbar.bottomAnchor constant:10],
            [scroll.bottomAnchor constraintEqualToAnchor:editor.topAnchor constant:-10],
            [editor.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:12],
            [editor.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12],
            [editor.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-12],
            [editor.heightAnchor constraintEqualToConstant:190],
            [grid.leadingAnchor constraintEqualToAnchor:editor.contentView.leadingAnchor constant:12],
            [grid.topAnchor constraintEqualToAnchor:editor.contentView.topAnchor constant:10],
            [grid.trailingAnchor constraintEqualToAnchor:editor.contentView.trailingAnchor constant:-12],
            [save.trailingAnchor constraintEqualToAnchor:editor.contentView.trailingAnchor constant:-12],
            [save.bottomAnchor constraintEqualToAnchor:editor.contentView.bottomAnchor constant:-10],
            [self.sessionLogEditorStatusLabel.leadingAnchor constraintEqualToAnchor:editor.contentView.leadingAnchor constant:12],
            [self.sessionLogEditorStatusLabel.centerYAnchor constraintEqualToAnchor:save.centerYAnchor],
            [self.sessionLogEditorStatusLabel.trailingAnchor constraintLessThanOrEqualToAnchor:save.leadingAnchor constant:-12]
        ]];

        self.sessionLogWindow = panel;
        self.sessionLogTableView = table;
    }

    [self reloadSuccessfulContacts];
    [self.sessionLogWindow center];
    [self.sessionLogWindow makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (void)successfulLogbookDidChange:(NSNotification *)notification {
    (void)notification;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self reloadSuccessfulContacts];
        [self reloadMapLogbookLayer];
    });
}

- (void)sessionLogFilterChanged:(id)sender {
    (void)sender;
    [self reloadSuccessfulContacts];
}

- (void)controlTextDidChange:(NSNotification *)notification {
    if (notification.object == self.sessionLogSearchField) {
        [self reloadSuccessfulContacts];
    }
    if (notification.object == self.myGridField) [self refreshMapHomeGrid];
}

- (void)reloadSuccessfulContacts {
    NSString *query = self.sessionLogSearchField.stringValue;
    NSString *mode = self.sessionLogModeFilter.selectedItem.title;
    if (![mode isEqualToString:@"FT8"] && ![mode isEqualToString:@"FT4"]) mode = nil;

    // Filter protocol locally because imported ADIF can represent FT4 as
    // MODE=MFSK, SUBMODE=FT4 while locally logged contacts use MODE=FT4.
    NSArray<TX500LogRecord *> *records = [[TX500LogbookManager sharedManager]
        searchContactsWithQuery:(query.length > 0 ? query : nil) band:nil mode:nil];
    NSMutableArray<TX500LogRecord *> *digital = [NSMutableArray array];
    for (TX500LogRecord *record in records) {
        NSString *recordMode = record.mode.uppercaseString;
        NSString *submode = record.submode.uppercaseString;
        BOOL isFT8 = [recordMode isEqualToString:@"FT8"] || [submode isEqualToString:@"FT8"];
        BOOL isFT4 = [recordMode isEqualToString:@"FT4"] || [submode isEqualToString:@"FT4"];
        if ((mode == nil && (isFT8 || isFT4)) ||
            ([mode isEqualToString:@"FT8"] && isFT8) ||
            ([mode isEqualToString:@"FT4"] && isFT4)) {
            [digital addObject:record];
        }
    }
    [self.successfulLogRecords setArray:digital];

    NSUInteger totalDigital = 0;
    for (TX500LogRecord *record in [[TX500LogbookManager sharedManager] allContacts]) {
        NSString *recordMode = record.mode.uppercaseString;
        NSString *submode = record.submode.uppercaseString;
        if ([recordMode isEqualToString:@"FT8"] || [recordMode isEqualToString:@"FT4"] ||
            [submode isEqualToString:@"FT8"] || [submode isEqualToString:@"FT4"]) totalDigital++;
    }

    self.sessionLogCountButton.title = [NSString stringWithFormat:@"Successful QSOs: %lu  ›", (unsigned long)totalDigital];
    self.sessionLogCountButton.toolTip = @"Open the persistent FT8 / FT4 contact logbook";
    [self.sessionLogTableView reloadData];
    self.sessionLogSummaryLabel.stringValue = [NSString stringWithFormat:@"%lu shown · %lu saved in the persistent logbook",
                                                (unsigned long)digital.count, (unsigned long)totalDigital];
    self.sessionLogWindow.title = [NSString stringWithFormat:@"Digital Contacts · %lu saved", (unsigned long)totalDigital];
}

- (void)populateSuccessfulContactEditor {
    NSInteger row = self.sessionLogTableView.selectedRow;
    TX500LogRecord *record = (row >= 0 && row < (NSInteger)self.successfulLogRecords.count)
        ? self.successfulLogRecords[(NSUInteger)row] : nil;
    NSArray<NSTextField *> *fields = @[
        self.sessionLogCallField, self.sessionLogNameField, self.sessionLogGridField,
        self.sessionLogCountryField, self.sessionLogQTHField, self.sessionLogSentField,
        self.sessionLogRcvdField, self.sessionLogPowerField, self.sessionLogNotesField
    ];
    if (!record) {
        for (NSTextField *field in fields) field.stringValue = @"";
        self.sessionLogEditorStatusLabel.stringValue = @"Select a contact to review or edit its details.";
        return;
    }
    self.sessionLogCallField.stringValue = record.callsign ?: @"";
    self.sessionLogNameField.stringValue = record.name ?: @"";
    self.sessionLogGridField.stringValue = record.grid ?: @"";
    self.sessionLogCountryField.stringValue = record.country ?: @"";
    self.sessionLogQTHField.stringValue = record.qth ?: @"";
    self.sessionLogSentField.stringValue = record.rstSent ?: @"";
    self.sessionLogRcvdField.stringValue = record.rstRcvd ?: @"";
    self.sessionLogPowerField.stringValue = record.powerWatts > 0 ? [NSString stringWithFormat:@"%ld", (long)record.powerWatts] : @"";
    self.sessionLogNotesField.stringValue = record.notes ?: @"";
    self.sessionLogEditorStatusLabel.stringValue = [NSString stringWithFormat:@"Editing %@ · %@ %@ UTC",
                                                     record.callsign, record.formattedDate, record.formattedTime];
}

- (void)saveSuccessfulContactDetails:(id)sender {
    (void)sender;
    NSInteger row = self.sessionLogTableView.selectedRow;
    if (row < 0 || row >= (NSInteger)self.successfulLogRecords.count) {
        self.sessionLogEditorStatusLabel.stringValue = @"Select a contact before saving.";
        NSBeep();
        return;
    }
    TX500LogRecord *record = [self.successfulLogRecords[(NSUInteger)row] copy];
    record.callsign = self.sessionLogCallField.stringValue.uppercaseString;
    record.name = self.sessionLogNameField.stringValue;
    record.grid = self.sessionLogGridField.stringValue.uppercaseString;
    record.country = self.sessionLogCountryField.stringValue;
    record.qth = self.sessionLogQTHField.stringValue;
    record.rstSent = self.sessionLogSentField.stringValue;
    record.rstRcvd = self.sessionLogRcvdField.stringValue;
    record.powerWatts = MAX(0, self.sessionLogPowerField.integerValue);
    record.notes = self.sessionLogNotesField.stringValue;
    NSError *error = nil;
    if ([[TX500LogbookManager sharedManager] saveContact:record error:&error]) {
        self.sessionLogEditorStatusLabel.stringValue = [NSString stringWithFormat:@"Saved %@ to the persistent logbook.", record.callsign];
        [self appendToQSOConsole:[NSString stringWithFormat:@"[Logbook] Updated details for %@.", record.callsign]];
    } else {
        self.sessionLogEditorStatusLabel.stringValue = [NSString stringWithFormat:@"Could not save: %@", error.localizedDescription ?: @"Unknown error"];
        NSBeep();
    }
}

- (void)dxCallEdited:(id)sender {
    (void)sender;
    NSString *dx = [self.dxCallField.stringValue uppercaseString];
    if (dx.length > 0) {
        NSString *cntry = [TX500FT8Message countryNameForCallsign:dx];
        NSString *flag = [TX500FT8Message countryFlagForCallsign:dx];
        self.dxInfoLabel.stringValue = [NSString stringWithFormat:@"DX: %@ %@ %@", flag, dx, cntry];
        [self updateTransmitMatrixLabels];
    }
}

- (void)txMatrixButtonClicked:(NSButton *)sender {
    NSInteger phase = sender.tag;
    if (phase >= 1 && phase <= 6) {
        if (![self ensureOperatorCallsign]) return;
        if (!self.audioEngine.isSimulationMode && !self.audioEngine.catDialAndModeVerified) {
            [self appendToQSOConsole:@"[TX blocked] Confirm the radio frequency and DIG mode before transmitting."];
            return;
        }
        if (!self.audioEngine.isMonitoring) [self startStation];
        if (!self.audioEngine.isMonitoring) return;
        NSString *msg = self.txMessageLabels[phase - 1].stringValue;
        if (msg.length > 0 && ![msg isEqualToString:@"-"]) {
            if (phase == 6) {
                NSInteger seg = self.txParitySegment.selectedSegment;
                TX500FT8SlotParity parity = seg == 0 ? TX500FT8SlotParityEven :
                                             seg == 2 ? TX500FT8SlotParityOdd : TX500FT8SlotParityAuto;
                if (![self.autoEngine startCQWithText:msg parity:parity limit:0]) return;
            } else {
                if (self.autoEngine.isAutoCQActive) [self.autoEngine stopAutoCQ];
                [self.audioEngine armTransmitWithText:msg parity:TX500FT8SlotParityAuto];
            }
            [self refreshTransmitButtonState];
        }
    }
}

- (void)nextStepClicked:(id)sender {
    (void)sender;
    [self.autoEngine advanceToNextQSOStep];
}

- (void)abortClicked:(id)sender {
    (void)sender;
    [self.autoEngine abortQSO];
    [self.audioEngine disarmTransmit];
    [self refreshTransmitButtonState];
}

- (void)updateTransmitMatrixLabels {
    NSString *myCall = self.myCallField.stringValue.uppercaseString;
    NSString *myGrid = self.myGridField.stringValue.uppercaseString;
    NSString *dxCall = self.dxCallField.stringValue.uppercaseString;
    NSString *dxGrid = self.dxGridField.stringValue.uppercaseString;
    if (dxCall.length == 0 && self.autoEngine.activeDXCall.length > 0) {
        dxCall = self.autoEngine.activeDXCall.uppercaseString;
    }
    if (dxGrid.length == 0 && self.autoEngine.activeDXGrid.length > 0) {
        dxGrid = self.autoEngine.activeDXGrid.uppercaseString;
    }
    NSString *sentRpt = self.autoEngine.sentReport ?: @"-10";
    NSString *rcvdRpt = self.autoEngine.rcvdReport ?: @"-10";

    for (int i = 1; i <= 6; i++) {
        NSString *msg = [TX500FT8Message messageForPhase:i myCall:myCall myGrid:myGrid dxCall:dxCall dxGrid:dxGrid myReport:sentRpt rcvdReport:rcvdRpt];
        self.txMessageLabels[i - 1].stringValue = msg;
    }
}

- (void)updateAudioDeviceMenus {
    [self.audioInPopup removeAllItems];
    NSMenu *menu = self.audioInPopup.menu;
    [menu removeAllItems];

    NSArray<NSDictionary<NSString *, NSString *> *> *devices = self.audioEngine.inputDevices;
    if (devices.count == 0) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:@"Default Audio In" action:nil keyEquivalent:@""];
        item.representedObject = @"default";
        [menu addItem:item];
        [self.audioInPopup selectItem:item];
        return;
    }

    NSMenuItem *selectedItem = nil;
    BOOL hasUSBGroup = NO, hasOtherGroup = NO;

    for (NSDictionary *dev in devices) {
        NSString *title = dev[@"displayName"] ?: dev[@"name"];
        NSString *uid = dev[@"uid"];
        BOOL isUSB = [dev[@"isUSB"] isEqualToString:@"YES"] || [dev[@"isPreferredUSBAudio"] isEqualToString:@"YES"];
        BOOL isVirtual = [dev[@"isVirtual"] isEqualToString:@"YES"];

        // Add a separator before non-USB devices if we had USB devices
        if (hasUSBGroup && !isUSB && !hasOtherGroup) {
            [menu addItem:[NSMenuItem separatorItem]];
            hasOtherGroup = YES;
        }
        if (isUSB) hasUSBGroup = YES;

        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(audioDeviceSelected:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = uid;

        if (isUSB) {
            item.toolTip = @"Physical USB audio interface; verify that it is connected to the radio";
        } else if (isVirtual) {
            item.toolTip = @"Virtual loopback audio driver (not connected to physical radio)";
        }

        [menu addItem:item];

        if (self.audioEngine.selectedInputDeviceUID && [uid isEqualToString:self.audioEngine.selectedInputDeviceUID]) {
            selectedItem = item;
        }
    }

    // Add separator and manual Refresh option
    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *refreshItem = [[NSMenuItem alloc] initWithTitle:@"🔄 Refresh Audio Devices..." action:@selector(refreshAudioDevicesClicked:) keyEquivalent:@""];
    refreshItem.target = self;
    refreshItem.representedObject = @"__REFRESH__";
    [menu addItem:refreshItem];

    if (selectedItem) {
        [self.audioInPopup selectItem:selectedItem];
    } else if(self.audioEngine.preserveDeviceSelection) {
        NSMenuItem *missing=[[NSMenuItem alloc] initWithTitle:@"Station input unavailable — select device" action:nil keyEquivalent:@""];
        missing.representedObject=self.audioEngine.selectedInputDeviceUID ?: @"";
        [menu insertItem:missing atIndex:0]; [self.audioInPopup selectItem:missing];
    } else if (menu.itemArray.count > 0) {
        NSMenuItem *firstReal = menu.itemArray.firstObject;
        [self.audioInPopup selectItem:firstReal];
        if (firstReal.representedObject && ![firstReal.representedObject isEqualToString:@"__REFRESH__"]) {
            self.audioEngine.selectedInputDeviceUID = firstReal.representedObject;
        }
    }
}

- (void)audioDeviceSelected:(id)sender {
    (void)sender;
    NSMenuItem *item = self.audioInPopup.selectedItem;
    if (!item) return;

    NSString *uid = item.representedObject;
    if ([uid isEqualToString:@"__REFRESH__"]) {
        [self refreshAudioDevicesClicked:sender];
        return;
    }

    if (uid && uid.length > 0) {
        self.audioEngine.selectedInputDeviceUID = uid;

        NSString *matchingOutput = [TX500FT8AudioEngine matchingOutputUIDForInputUID:uid
                                                                        inputDevices:self.audioEngine.inputDevices
                                                                       outputDevices:self.audioEngine.outputDevices];
        if (matchingOutput) self.audioEngine.selectedOutputDeviceUID = matchingOutput;
        [self.audioEngine restartAudioHardware];
    }
}

- (void)refreshAudioDevicesClicked:(id)sender {
    (void)sender;
    [self.audioEngine refreshAudioDevices];
    [self updateAudioDeviceMenus];
    [self appendToQSOConsole:@"[Audio Hardware] Audio devices refreshed. USB interfaces re-enumerated."];
}

- (void)refreshAudioTab {
    [self.audioEngine refreshAudioDevices];
    [self updateAudioDeviceMenus];
}

#pragma mark - Split View Controls & Delegate

- (void)toggleWideTables:(id)sender {
    (void)sender;
    self.isWideTables = !self.isWideTables;
    ((TX500FT8WorkstationSplitView *)self.workstationSplitView).suppressDivider = self.isWideTables;
    self.rightBox.hidden = self.isWideTables;
    self.wideTablesBtn.title = self.isWideTables ? @"⤡ Split View" : @"⤢ Wide View";
    self.wideTablesBtn.state = self.isWideTables ? NSControlStateValueOn : NSControlStateValueOff;
    [self.workstationSplitView adjustSubviews];
}

- (void)toggleFullHeight:(id)sender {
    (void)sender;
    self.isFullHeight = !self.isFullHeight;
    if (self.isFullHeight) {
        self.panadapterBox.hidden = YES;
        self.algoBox.hidden = YES;
        self.workstationTopToAlgoConstraint.active = NO;
        self.panadapterTopConstraint.active = NO;
        self.algoTopConstraint.active = NO;
        self.workstationTopToRibbonConstraint.active = YES;
        self.fullHeightBtn.title = @"⛶ Restore";
        self.fullHeightBtn.state = NSControlStateValueOn;
    } else {
        self.workstationTopToRibbonConstraint.active = NO;
        self.panadapterTopConstraint.active = YES;
        self.algoTopConstraint.active = YES;
        self.workstationTopToAlgoConstraint.active = YES;
        self.panadapterBox.hidden = NO;
        self.algoBox.hidden = NO;
        self.fullHeightBtn.title = @"⛶ Full Height";
        self.fullHeightBtn.state = NSControlStateValueOff;
    }
    [self.view layoutSubtreeIfNeeded];
}

#pragma mark - NSSplitViewDelegate

- (CGFloat)splitView:(NSSplitView *)splitView constrainMinCoordinate:(CGFloat)proposedMinimumPosition ofSubviewAt:(NSInteger)dividerIndex {
    if (splitView == self.tablesSplitView) {
        return 180.0;
    } else if (splitView == self.workstationSplitView) {
        return 380.0;
    }
    return proposedMinimumPosition;
}

- (CGFloat)splitView:(NSSplitView *)splitView constrainMaxCoordinate:(CGFloat)proposedMaximumPosition ofSubviewAt:(NSInteger)dividerIndex {
    if (splitView == self.tablesSplitView) {
        return splitView.bounds.size.width - 150.0;
    } else if (splitView == self.workstationSplitView) {
        return splitView.bounds.size.width - 220.0;
    }
    return proposedMaximumPosition;
}

- (BOOL)splitView:(NSSplitView *)splitView canCollapseSubview:(NSView *)subview {
    if (splitView == self.workstationSplitView && subview == self.rightBox) {
        return YES;
    }
    return NO;
}

- (BOOL)splitView:(NSSplitView *)splitView shouldCollapseSubview:(NSView *)subview forDoubleClickOnDividerAtIndex:(NSInteger)dividerIndex {
    if (splitView == self.workstationSplitView && subview == self.rightBox) {
        return YES;
    }
    return NO;
}

#pragma mark - Alert Management & DXCC Catalog

- (void)rebuildAlertCountryMenu {
    NSString *previouslySelectedTitle = self.alertCountryPopup.selectedItem.title;
    id previouslySelectedObj = self.alertCountryPopup.selectedItem.representedObject;
    [self.alertCountryPopup removeAllItems];

    // 1. Any Alert / New DXCC / New Grid items
    NSMenuItem *itemAll = [[NSMenuItem alloc] initWithTitle:@"All Countries (Alert Disabled)" action:NULL keyEquivalent:@""];
    itemAll.representedObject = @"__ALL_COUNTRIES__";
    [self.alertCountryPopup.menu addItem:itemAll];

    NSMenuItem *itemNewDXCC = [[NSMenuItem alloc] initWithTitle:@"Any New DXCC Entity 🌐" action:NULL keyEquivalent:@""];
    itemNewDXCC.representedObject = @"__ANY_NEW_DXCC__";
    [self.alertCountryPopup.menu addItem:itemNewDXCC];

    NSMenuItem *itemNewGrid = [[NSMenuItem alloc] initWithTitle:@"Any New Grid Locator 🎯" action:NULL keyEquivalent:@""];
    itemNewGrid.representedObject = @"__ANY_NEW_GRID__";
    [self.alertCountryPopup.menu addItem:itemNewGrid];

    [self.alertCountryPopup.menu addItem:[NSMenuItem separatorItem]];

    // 2. Custom Alerts Section
    NSMenuItem *itemAddCustom = [[NSMenuItem alloc] initWithTitle:@"➕ Add Custom Alert (Call / Prefix / Country)..." action:@selector(addCustomAlertClicked:) keyEquivalent:@""];
    itemAddCustom.target = self;
    [self.alertCountryPopup.menu addItem:itemAddCustom];

    NSArray<NSString *> *customAlerts = [[NSUserDefaults standardUserDefaults] objectForKey:@"TX500_FT8_CustomAlertList"];
    if (customAlerts.count > 0) {
        for (NSString *cust in customAlerts) {
            NSMenuItem *cItem = [[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"⭐ Custom: %@", cust] action:NULL keyEquivalent:@""];
            cItem.representedObject = cust;
            [self.alertCountryPopup.menu addItem:cItem];
        }
        NSMenuItem *itemClearCustom = [[NSMenuItem alloc] initWithTitle:@"🗑 Clear Custom Alerts..." action:@selector(clearCustomAlertsClicked:) keyEquivalent:@""];
        itemClearCustom.target = self;
        [self.alertCountryPopup.menu addItem:itemClearCustom];
    }

    [self.alertCountryPopup.menu addItem:[NSMenuItem separatorItem]];

    // 3. Complete World DXCC Entities List (Alphabetical)
    NSArray<NSDictionary<NSString *, NSString *> *> *entities = [TX500FT8Message allDXCCEntities];
    for (NSDictionary<NSString *, NSString *> *e in entities) {
        NSString *cName = e[@"country"];
        NSString *flag = e[@"flag"];
        NSString *title = [NSString stringWithFormat:@"%@ %@", cName, flag];
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:NULL keyEquivalent:@""];
        item.representedObject = cName;
        [self.alertCountryPopup.menu addItem:item];
    }

    // Restore prior selection
    BOOL restored = NO;
    if (previouslySelectedObj) {
        for (NSMenuItem *it in self.alertCountryPopup.itemArray) {
            if ([it.representedObject isEqual:previouslySelectedObj]) {
                [self.alertCountryPopup selectItem:it];
                restored = YES;
                break;
            }
        }
    }
    if (!restored && previouslySelectedTitle) {
        for (NSMenuItem *it in self.alertCountryPopup.itemArray) {
            if ([it.title isEqualToString:previouslySelectedTitle]) {
                [self.alertCountryPopup selectItem:it];
                restored = YES;
                break;
            }
        }
    }
    if (!restored) {
        // Default to Iran 🇮🇷 if available, else first item
        for (NSMenuItem *it in self.alertCountryPopup.itemArray) {
            if ([it.representedObject isEqualToString:@"Iran"]) {
                [self.alertCountryPopup selectItem:it];
                restored = YES;
                break;
            }
        }
    }
    if (!restored && self.alertCountryPopup.numberOfItems > 0) {
        [self.alertCountryPopup selectItemAtIndex:0];
    }
}

- (void)promptAddCustomAlert {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Add Custom FT8 Alert";
    alert.informativeText = @"Enter any callsign, DXCC prefix (e.g. 3B8, KH6, Z6) or country name to trigger an alert when decoded:";
    [alert addButtonWithTitle:@"Add Alert"];
    [alert addButtonWithTitle:@"Cancel"];

    NSTextField *input = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 240, 24)];
    input.placeholderString = @"Callsign, prefix or country";
    alert.accessoryView = input;

    NSModalResponse resp = [alert runModal];
    if (resp == NSAlertFirstButtonReturn) {
        NSString *val = [input.stringValue stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (val.length > 0) {
            NSMutableArray *saved = [NSMutableArray arrayWithArray:[[NSUserDefaults standardUserDefaults] objectForKey:@"TX500_FT8_CustomAlertList"] ?: @[]];
            if (![saved containsObject:val]) {
                [saved addObject:val];
                [[NSUserDefaults standardUserDefaults] setObject:saved forKey:@"TX500_FT8_CustomAlertList"];
                [[NSUserDefaults standardUserDefaults] synchronize];
            }
            [self rebuildAlertCountryMenu];
            for (NSMenuItem *it in self.alertCountryPopup.itemArray) {
                if ([it.representedObject isEqualToString:val]) {
                    [self.alertCountryPopup selectItem:it];
                    break;
                }
            }
            self.alertEnabledCheckbox.state = NSControlStateValueOn;
            [self appendToQSOConsole:[NSString stringWithFormat:@"[FT8 Alert] Added and activated custom alert: '%@'", val]];
            [self applyTableFilters];
        }
    } else {
        if ([self.alertCountryPopup.selectedItem.title hasPrefix:@"➕ Add Custom Alert"]) {
            [self.alertCountryPopup selectItemAtIndex:0];
        }
    }
}

- (void)clearCustomAlerts {
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"TX500_FT8_CustomAlertList"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    [self rebuildAlertCountryMenu];
    [self appendToQSOConsole:@"[FT8 Alert] Cleared custom alerts list."];
    [self applyTableFilters];
}

- (void)addCustomAlertClicked:(id)sender {
    (void)sender;
    [self promptAddCustomAlert];
}

- (void)clearCustomAlertsClicked:(id)sender {
    (void)sender;
    [self clearCustomAlerts];
}

#pragma mark - Table View Data Source & Delegate

- (void)filterChanged:(id)sender {
    (void)sender;
    if ([self.alertCountryPopup.selectedItem.title hasPrefix:@"➕ Add Custom Alert"]) {
        [self promptAddCustomAlert];
        return;
    }
    if ([self.alertCountryPopup.selectedItem.title hasPrefix:@"🗑 Clear Custom Alerts"]) {
        [self clearCustomAlerts];
        return;
    }
    [self applyTableFilters];
}

- (void)searchChanged:(id)sender {
    (void)sender;
    [self applyTableFilters];
}

#pragma mark - World map

// The map window is optional and passive: it only receives copies of what was decoded and logged.
- (void)plotOnMap:(NSArray<TX500FT8Message *> *)messages {
    TX500WorldMapView *map = self.mapWindowController.mapView;
    if (!map) return;
    [self refreshMapHomeGrid];
    for (TX500FT8Message *message in messages) {
        if (message.isCycleSeparator || message.isMyTransmission || !message.grid.length) continue;
        // A hashed callsign arrives as <K1ABC>.
        NSString *call = [message.callerCall stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"<>"]];
        if (!call.length || [call isEqualToString:@"..."]) continue;
        TX500MapSpotKind kind = message.isDirectedToMe ? TX500MapSpotCallingMe :
            message.isCQ ? TX500MapSpotCQ : message.isWorkedBefore ? TX500MapSpotWorked : TX500MapSpotHeard;
        [map addSpotWithCallsign:call grid:message.grid kind:kind snr:@(lroundf(message.snrDb)) date:message.timestamp ?: [NSDate date]];
    }
}

- (void)reloadMapLogbookLayer {
    TX500WorldMapView *map = self.mapWindowController.mapView;
    if (!map) return;
    NSDateFormatter *dates = [NSDateFormatter new];
    dates.locale = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
    dates.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    dates.dateFormat = @"yyyyMMdd";
    // One dot per station: its most recent contact that has a grid.
    NSMutableDictionary<NSString *, TX500MapSpot *> *byCall = [NSMutableDictionary dictionary];
    for (TX500LogRecord *record in [[TX500LogbookManager sharedManager] allContacts]) {
        double latitude = 0, longitude = 0;
        NSString *call = record.callsign.uppercaseString;
        if (!call.length || !record.grid.length ||
            ![TX500WorldMapGeometry coordinatesForGrid:record.grid latitude:&latitude longitude:&longitude]) continue;
        NSDate *date = [dates dateFromString:record.qsoDate ?: @""] ?: [NSDate distantPast];
        TX500MapSpot *known = byCall[call];
        if (known && [known.date compare:date] != NSOrderedAscending) continue;
        TX500MapSpot *spot = [TX500MapSpot new];
        spot.callsign = call; spot.grid = record.grid.uppercaseString;
        spot.latitude = latitude; spot.longitude = longitude;
        spot.kind = TX500MapSpotLogged; spot.date = date;
        NSString *band = record.band ?: @"", *mode = record.mode ?: @"";
        spot.note = [[NSString stringWithFormat:@"%@ %@", band, mode] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        byCall[call] = spot;
    }
    [map setLoggedSpots:byCall.allValues];
}

// Where the operator is: the saved station grid, or failing that what this page has in memory.
- (void)refreshMapHomeGrid {
    TX500WorldMapView *map = self.mapWindowController.mapView;
    if (!map) return;
    // What the Grid field shows is what the Tx messages on this page show, so the map follows it
    // as soon as it reads as a locator, even before Return saves it. Otherwise: the saved grid.
    NSString *typed = [self.myGridField.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:@"TX500_OperatorGrid"];
    NSString *grid = [TX500WorldMapGeometry coordinatesForGrid:typed latitude:NULL longitude:NULL] ? typed :
        (saved.length ? saved : (self.audioEngine.myGrid ?: @""));
    map.homeGrid = [grid stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}
- (void)mapHomeGridSettingChanged:(NSNotification *)notification {
    (void)notification;
    dispatch_async(dispatch_get_main_queue(), ^{ [self refreshMapHomeGrid]; });
}

- (void)showMapClicked:(id)sender {
    (void)sender;
    if (!self.mapWindowController) {
        self.mapWindowController = [TX500WorldMapWindowController new];
        // The operator's grid can be edited on several screens; all of them save it to the same
        // setting, so watch that instead of each screen.
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(mapHomeGridSettingChanged:)
                                                     name:NSUserDefaultsDidChangeNotification object:nil];
        [self reloadMapLogbookLayer];
        // Show what is already in the decode list, oldest first so the newest message wins.
        [self plotOnMap:[[self.allDecodes reverseObjectEnumerator] allObjects]];
    }
    [self refreshMapHomeGrid];
    [self.mapWindowController showMap];
}

- (void)clearDecodesClicked:(id)sender {
    (void)sender;
    [self.allDecodes removeAllObjects];
    [self applyTableFilters];
}

- (void)checkAndTriggerAlertsForNewMessages:(NSArray<TX500FT8Message *> *)newMessages {
    if (!self.alertEnabledCheckbox || self.alertEnabledCheckbox.state != NSControlStateValueOn) return;
    if (newMessages.count == 0) return;

    NSMenuItem *selectedAlert = self.alertCountryPopup.selectedItem;
    id alertTarget = selectedAlert.representedObject;
    if (!alertTarget && selectedAlert.title.length > 0) {
        alertTarget = selectedAlert.title;
    }
    if (!alertTarget || [alertTarget isEqualToString:@"__ALL_COUNTRIES__"] || [alertTarget isEqualToString:@"None"]) {
        return;
    }

    BOOL didAlert = NO;
    for (TX500FT8Message *m in newMessages) {
        BOOL isMatch = NO;
        if ([alertTarget isEqualToString:@"__ANY_NEW_DXCC__"]) {
            isMatch = m.isNewDXCC && (m.callerCall.length > 0);
        } else if ([alertTarget isEqualToString:@"__ANY_NEW_GRID__"]) {
            isMatch = m.isNewGrid && (m.grid.length >= 4);
        } else if ([alertTarget isKindOfClass:[NSString class]]) {
            NSString *targetStr = (NSString *)alertTarget;
            NSString *cleanTarget = [targetStr.uppercaseString stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (cleanTarget.length > 0) {
                if (m.countryName.length > 0 && [m.countryName.uppercaseString containsString:cleanTarget]) {
                    isMatch = YES;
                } else if (m.callerCall.length > 0 && [m.callerCall.uppercaseString hasPrefix:cleanTarget]) {
                    isMatch = YES;
                } else if (m.callerCall.length > 0 && [m.callerCall.uppercaseString isEqualToString:cleanTarget]) {
                    isMatch = YES;
                } else if (m.grid.length > 0 && [m.grid.uppercaseString hasPrefix:cleanTarget]) {
                    isMatch = YES;
                } else if (m.rawText.length > 0 && [m.rawText.uppercaseString containsString:cleanTarget]) {
                    isMatch = YES;
                }
            }
        }

        if (isMatch) {
            m.isAlertMatch = YES;
            if (!didAlert) {
                didAlert = YES;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
                NSUserNotification *notif = [[NSUserNotification alloc] init];
                notif.title = @"FT8 Alert — Station Heard!";
                notif.informativeText = [NSString stringWithFormat:@"%@ (%@ %@) — %+.0f dB on %ld Hz",
                                         m.callerCall ?: @"?", m.countryName ?: @"",
                                         m.countryFlag ?: @"", m.snrDb, (long)roundf(m.freqHz)];
                notif.soundName = NSUserNotificationDefaultSoundName;
                [[NSUserNotificationCenter defaultUserNotificationCenter] deliverNotification:notif];
#pragma clang diagnostic pop
                [[NSSound soundNamed:@"Hero"] play];
            }
            [self appendToQSOConsole:[NSString stringWithFormat:@"🚨 ALERT: Heard %@ (%@ %@) %+.0f dB on %ld Hz",
                                      m.callerCall ?: @"?", m.countryName ?: @"", m.countryFlag ?: @"", m.snrDb, (long)roundf(m.freqHz)]];
        }
    }
}

- (void)applyTableFilters {
    [self.filteredDecodes removeAllObjects];
    [self.rxFreqDecodes removeAllObjects];

    NSInteger seg = self.tableFilterSegment.selectedSegment;
    NSString *query = self.searchField.stringValue.uppercaseString;
    float rxFreq = self.audioEngine.rxAudioFrequencyHz;
    NSString *dxCall = self.dxCallField.stringValue.uppercaseString;

    // SNR range filter
    float snrMin = -30.0f, snrMax = 30.0f;
    if (self.snrMinField && self.snrMinField.stringValue.length > 0) {
        snrMin = [self.snrMinField.stringValue floatValue];
    }
    if (self.snrMaxField && self.snrMaxField.stringValue.length > 0) {
        snrMax = [self.snrMaxField.stringValue floatValue];
    }
    BOOL hasSNRFilter = (self.snrMinField && self.snrMinField.stringValue.length > 0) ||
                        (self.snrMaxField && self.snrMaxField.stringValue.length > 0);

    // Alert settings
    BOOL alertActive = (self.alertEnabledCheckbox && self.alertEnabledCheckbox.state == NSControlStateValueOn);
    NSMenuItem *selectedAlert = self.alertCountryPopup.selectedItem;
    id alertTarget = selectedAlert.representedObject;
    if (!alertTarget && selectedAlert.title.length > 0) {
        alertTarget = selectedAlert.title;
    }
    if ([alertTarget isEqualToString:@"__ALL_COUNTRIES__"]) {
        alertActive = NO;
    }

    for (TX500FT8Message *m in self.allDecodes) {
        // Cycle separator sentinels are always visible in the Band Activity table
        if (m.isCycleSeparator) {
            [self.filteredDecodes addObject:m];
            continue; // Skip normal filter logic; separators never go in rxFreqDecodes
        }

        // Tag worked / new status dynamically
        m.isWorkedBefore = (m.callerCall.length > 0 && [self.workedCallsigns containsObject:m.callerCall]);
        m.isNewGrid = (m.grid.length >= 4 && ![self.workedGrids containsObject:m.grid]);
        m.isNewDXCC = (m.countryName.length > 0 && ![self.workedCountries containsObject:m.countryName]);

        // Band Activity Filters
        BOOL passesBand = YES;
        if (seg == 1 && !m.isCQ) passesBand = NO;
        if (seg == 2 && !m.isDirectedToMe) passesBand = NO;
        if (hasSNRFilter && (m.snrDb < snrMin || m.snrDb > snrMax)) passesBand = NO;
        if (query.length > 0 && ![m.rawText.uppercaseString containsString:query] &&
            ![m.countryName.uppercaseString containsString:query] &&
            !([m.callerCall uppercaseString] && [m.callerCall.uppercaseString containsString:query])) {
            passesBand = NO;
        }
        if (passesBand) {
            [self.filteredDecodes addObject:m];
        }


        // Rx Frequency Filter (±60 Hz, or matching DX Call, or Directed to me)
        BOOL matchesRxFreq = (fabs(m.freqHz - rxFreq) <= 60.0);
        BOOL matchesDXCall = (dxCall.length > 0 && ([m.callerCall isEqualToString:dxCall] || [m.targetCall isEqualToString:dxCall]));
        if (matchesRxFreq || matchesDXCall || m.isDirectedToMe) {
            [self.rxFreqDecodes addObject:m];
        }

        // Check alerts
        BOOL isMatch = NO;
        if (alertActive && alertTarget) {
            if ([alertTarget isEqualToString:@"__ANY_NEW_DXCC__"]) {
                isMatch = m.isNewDXCC && (m.callerCall.length > 0);
            } else if ([alertTarget isEqualToString:@"__ANY_NEW_GRID__"]) {
                isMatch = m.isNewGrid && (m.grid.length >= 4);
            } else if ([alertTarget isKindOfClass:[NSString class]]) {
                NSString *targetStr = (NSString *)alertTarget;
                NSString *cleanTarget = [targetStr.uppercaseString stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if (cleanTarget.length > 0) {
                    if (m.countryName.length > 0 && [m.countryName.uppercaseString containsString:cleanTarget]) {
                        isMatch = YES;
                    } else if (m.callerCall.length > 0 && [m.callerCall.uppercaseString hasPrefix:cleanTarget]) {
                        isMatch = YES;
                    } else if (m.callerCall.length > 0 && [m.callerCall.uppercaseString isEqualToString:cleanTarget]) {
                        isMatch = YES;
                    } else if (m.grid.length > 0 && [m.grid.uppercaseString hasPrefix:cleanTarget]) {
                        isMatch = YES;
                    } else if (m.rawText.length > 0 && [m.rawText.uppercaseString containsString:cleanTarget]) {
                        isMatch = YES;
                    }
                }
            }
        }

        m.isAlertMatch = isMatch;
    }
    [self.bandActivityTableView reloadData];
    [self.rxFreqTableView reloadData];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    if (tableView == self.sessionLogTableView) return self.successfulLogRecords.count;
    if (tableView == self.rxFreqTableView) {
        return self.rxFreqDecodes.count;
    }
    return self.filteredDecodes.count;
}

- (NSTableRowView *)tableView:(NSTableView *)tableView rowViewForRow:(NSInteger)row {
    if (tableView == self.sessionLogTableView) return nil;
    static NSString *const kRowIdent = @"FT8TableRowView";
    FT8TableRowView *rowView = [tableView makeViewWithIdentifier:kRowIdent owner:self];
    if (!rowView) {
        rowView = [[FT8TableRowView alloc] initWithFrame:NSZeroRect];
        rowView.identifier = kRowIdent;
    }
    NSArray<TX500FT8Message *> *list = (tableView == self.rxFreqTableView) ? self.rxFreqDecodes : self.filteredDecodes;
    if (row >= 0 && row < (NSInteger)list.count) {
        TX500FT8Message *m = list[row];
        rowView.slotParity = m.slotParity;
        rowView.isDirectedToMe = m.isDirectedToMe;
        rowView.isMyTransmission = m.isMyTransmission;
        rowView.isAlertMatch = m.isAlertMatch;
        rowView.isCycleSeparator = m.isCycleSeparator;
    }
    return rowView;

}

- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
    if (tableView == self.sessionLogTableView) {
        if (row < 0 || row >= (NSInteger)self.successfulLogRecords.count) return nil;
        TX500LogRecord *qso = self.successfulLogRecords[(NSUInteger)row];
        NSString *ident = tableColumn.identifier;
        NSView *reused = [tableView makeViewWithIdentifier:ident owner:self];
        NSTableCellView *cell = [reused isKindOfClass:NSTableCellView.class] ? (NSTableCellView *)reused : nil;
        if (!cell) {
            cell = [[NSTableCellView alloc] initWithFrame:NSZeroRect];
            cell.identifier = ident;
            NSTextField *field = [NSTextField labelWithString:@""];
            field.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
            field.lineBreakMode = NSLineBreakByTruncatingTail;
            field.translatesAutoresizingMaskIntoConstraints = NO;
            cell.textField = field;
            [cell addSubview:field];
            [NSLayoutConstraint activateConstraints:@[
                [field.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:5],
                [field.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-5],
                [field.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor]
            ]];
        }
        if (![cell.textField isKindOfClass:NSTextField.class]) return nil;
        NSString *value = @"";
        if ([ident isEqualToString:@"qsoDate"]) value = qso.formattedDate ?: @"";
        else if ([ident isEqualToString:@"qsoTime"]) value = qso.formattedTime ?: @"";
        else if ([ident isEqualToString:@"qsoCall"]) value = qso.callsign ?: @"";
        else if ([ident isEqualToString:@"qsoGrid"]) value = qso.grid ?: @"—";
        else if ([ident isEqualToString:@"qsoBand"]) value = qso.band ?: @"";
        else if ([ident isEqualToString:@"qsoMode"]) value = qso.mode ?: @"FT8";
        else if ([ident isEqualToString:@"qsoSent"]) value = qso.rstSent ?: @"";
        else if ([ident isEqualToString:@"qsoRcvd"]) value = qso.rstRcvd ?: @"";
        else if ([ident isEqualToString:@"qsoCountry"]) value = qso.country ?: @"";
        else if ([ident isEqualToString:@"qsoFreq"]) value = qso.frequencyHz > 0 ? [NSString stringWithFormat:@"%.6f", qso.frequencyMHz] : @"—";
        else if ([ident isEqualToString:@"qsoName"]) value = qso.name ?: @"";
        else if ([ident isEqualToString:@"qsoPower"]) value = qso.powerWatts > 0 ? [NSString stringWithFormat:@"%ld W", (long)qso.powerWatts] : @"—";
        else if ([ident isEqualToString:@"qsoNotes"]) value = qso.notes ?: @"";
        cell.textField.stringValue = value;
        return cell;
    }
    NSArray<TX500FT8Message *> *list = (tableView == self.rxFreqTableView) ? self.rxFreqDecodes : self.filteredDecodes;
    if (row < 0 || row >= (NSInteger)list.count) return nil;
    TX500FT8Message *m = list[row];
    NSString *ident = tableColumn.identifier;

    FT8TableCellView *cellView = [tableView makeViewWithIdentifier:ident owner:self];
    if (!cellView) {
        cellView = [[FT8TableCellView alloc] initWithFrame:NSMakeRect(0, 0, tableColumn.width, 22.0)];
        cellView.identifier = ident;

        NSTextField *tf = [NSTextField labelWithString:@""];
        tf.font = [NSFont monospacedSystemFontOfSize:11.0 weight:NSFontWeightMedium];
        tf.translatesAutoresizingMaskIntoConstraints = NO;
        tf.lineBreakMode = NSLineBreakByTruncatingTail;
        cellView.textField = tf;
        [cellView addSubview:tf];

        [NSLayoutConstraint activateConstraints:@[
            [tf.centerYAnchor constraintEqualToAnchor:cellView.centerYAnchor],
            [tf.leadingAnchor constraintEqualToAnchor:cellView.leadingAnchor constant:4],
            [tf.trailingAnchor constraintEqualToAnchor:cellView.trailingAnchor constant:-4]
        ]];
    }

    NSTextField *tf = cellView.textField;

    // ── Cycle separator sentinel row ──────────────────────────────────────
    if (m.isCycleSeparator) {
        tf.stringValue = @"";
        if ([ident isEqualToString:kColMsg] || [ident isEqualToString:kColTime]) {
            // Render the full cycle label only in the Message column (wide)
            if ([ident isEqualToString:kColMsg]) {
                tf.stringValue = m.rawText ?: @"";
                tf.font = [NSFont monospacedSystemFontOfSize:10.5 weight:NSFontWeightBold];
                tf.textColor = [NSColor colorWithCalibratedRed:0.08 green:0.38 blue:0.72 alpha:0.85];
            }
        }
        return cellView;
    }

    // ── Normal decoded row ────────────────────────────────────────────────
    if (m.isMyTransmission) {
        tf.font = [NSFont monospacedSystemFontOfSize:11.0 weight:NSFontWeightBold];
    } else {
        tf.font = [NSFont monospacedSystemFontOfSize:11.0 weight:NSFontWeightMedium];
    }

    // Intelligent JTDX / WSJT-X Semantic Color Coding
    NSColor *fgColor = [NSColor labelColor];
    if ([tableView isRowSelected:row]) {
        fgColor = [NSColor alternateSelectedControlTextColor];
    } else if (m.isAlertMatch) {
        fgColor = [NSColor colorWithCalibratedRed:0.85 green:0.0 blue:0.40 alpha:1.0]; // Bright Alert Crimson/Magenta
    } else if (m.isDirectedToMe) {
        fgColor = [NSColor colorWithCalibratedRed:0.90 green:0.25 blue:0.0 alpha:1.0]; // Bright Orange/Red (To Me)
    } else if (m.isMyTransmission) {
        fgColor = [NSColor colorWithCalibratedRed:0.85 green:0.15 blue:0.15 alpha:1.0]; // Deep Red (My TX)
    } else if (m.isCQ) {
        if (m.isNewDXCC) {
            fgColor = [NSColor colorWithCalibratedRed:0.55 green:0.10 blue:0.75 alpha:1.0]; // Royal Purple (New DXCC)
        } else if (m.isNewGrid) {
            fgColor = [NSColor colorWithCalibratedRed:0.78 green:0.45 blue:0.0 alpha:1.0]; // Golden Amber (New Grid)
        } else if (m.isWorkedBefore) {
            fgColor = [NSColor secondaryLabelColor]; // Subtle Gray (Worked Before)
        } else {
            fgColor = [NSColor colorWithCalibratedRed:0.0 green:0.55 blue:0.25 alpha:1.0]; // Tactical Emerald Green (Standard CQ)
        }
    }
    tf.textColor = fgColor;

    // Time formatters: LOCAL for table display, UTC for ADIF logs (unchanged)
    static NSDateFormatter *s_localFormatter = nil;
    static dispatch_once_t s_onceToken;
    dispatch_once(&s_onceToken, ^{
        s_localFormatter = [[NSDateFormatter alloc] init];
        // Local timezone — operator sees their wall-clock time in the band-activity table
        s_localFormatter.timeZone = [NSTimeZone localTimeZone];
        s_localFormatter.dateFormat = @"HH:mm:ss";
    });

    if ([ident isEqualToString:kColTime]) {
        tf.stringValue = [s_localFormatter stringFromDate:m.timestamp];
    } else if ([ident isEqualToString:kColSNR]) {
        if (m.isMyTransmission) {
            tf.stringValue = @"● TX";
        } else {
            tf.stringValue = [NSString stringWithFormat:@"%+d", (int)roundf(m.snrDb)];
        }
    } else if ([ident isEqualToString:kColDT]) {
        if (m.isMyTransmission) {
            tf.stringValue = @"—";
        } else {
            tf.stringValue = [NSString stringWithFormat:@"%+.1f", m.timeSec];
        }
    } else if ([ident isEqualToString:kColFreq]) {
        tf.stringValue = [NSString stringWithFormat:@"%.0f", m.freqHz];
    } else if ([ident isEqualToString:kColMsg]) {
        if (m.isMyTransmission) {
            tf.stringValue = [NSString stringWithFormat:@"▶ TX: %@", m.rawText];
        } else {
            tf.stringValue = m.rawText;
        }
    } else if ([ident isEqualToString:kColCountry]) {
        tf.stringValue = [NSString stringWithFormat:@"%@ %@", m.countryFlag ?: @"", m.countryName ?: @""];
    } else if ([ident isEqualToString:kColGrid]) {
        tf.stringValue = m.grid ?: @"-";
    } else if ([ident isEqualToString:kColDistance]) {
        tf.stringValue = (m.distanceKm >= 0) ? [NSString stringWithFormat:@"%.0f km", m.distanceKm] : @"-";
    }
    return cellView;
}


- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    if (notification.object == self.sessionLogTableView) {
        [self populateSuccessfulContactEditor];
        return;
    }
    [self.bandActivityTableView reloadData];
    [self.rxFreqTableView reloadData];
}

- (void)refreshAutoCQStatusLabel {
    if (!self.autoCQStatusLabel) return;
    NSString *status = @"Auto-CQ: Idle";
    if (self.autoEngine.isQSOActive && self.autoEngine.activeDXCall.length > 0) {
        status = [NSString stringWithFormat:@"🔒 QSO with %@ · in progress",
                  self.autoEngine.activeDXCall];
    } else if (self.autoEngine.isAutoCQActive) {
        NSString *limit = self.autoEngine.autoCQTargetCount > 0 ?
            [NSString stringWithFormat:@"%ld", (long)self.autoEngine.autoCQTargetCount] : @"∞";
        if (self.audioEngine.isTransmitting && !self.audioEngine.isReceiveRecoveryPending) {
            status = [NSString stringWithFormat:@"📡 Sending CQ %ld / %@",
                      (long)self.autoEngine.autoCQCurrentCount, limit];
        } else if (self.audioEngine.isTransmitArmed) {
            status = [NSString stringWithFormat:@"📡 Listening · %ld / %@ CQs sent",
                      (long)self.autoEngine.autoCQCurrentCount, limit];
        } else {
            status = @"Auto-CQ: Waiting for RX confirmation";
        }
    }
    if (![self.autoCQStatusLabel.stringValue isEqualToString:status]) {
        self.autoCQStatusLabel.stringValue = status;
    }
}

- (void)updateLiveCycleStatusBannerWithSlotSec:(double)slotSec parity:(NSInteger)parity {
    if (!self.cycleBannerBox) return;

    if (!self.audioEngine.isMonitoring && !self.audioEngine.isReceiveRecoveryPending) {
        self.cycleBadge.stringValue = @"○ IDLE";
        self.cycleBadge.textColor = NSColor.secondaryLabelColor;
        self.cycleDetailLabel.stringValue = @"Digital monitoring stopped";
        self.cycleDetailLabel.textColor = NSColor.secondaryLabelColor;
        self.cycleClockLabel.stringValue = @"—";
        return;
    }

    NSString *slotName;
    if (self.protocol == TX500_FT8_PROTOCOL_FT4) {
        slotName = (parity == 0) ? @"Even [:00/:15]" : @"Odd [:07/:22]";
    } else {
        slotName = (parity == 0) ? @"Even [:00/:30]" : @"Odd [:15/:45]";
    }

    double period = self.audioEngine.currentSlotPeriod;
    self.cycleClockLabel.stringValue = [NSString stringWithFormat:@"%4.1fs / %.0fs", slotSec, period];

    if (self.audioEngine.isReceiveRecoveryStalled) {
        self.cycleBadge.stringValue = @"⚠ RX UNCONFIRMED";
        self.cycleBadge.textColor = NSColor.systemRedColor;
        self.cycleDetailLabel.stringValue = @"Automatic TX paused · check radio PTT and CAT USB · then click Retry RX";
        self.cycleDetailLabel.textColor = NSColor.systemRedColor;
        self.cycleClockLabel.stringValue = @"—";
    } else if (self.audioEngine.isReceiveRecoveryPending) {
        self.cycleBadge.stringValue = @"◌ WAIT RX";
        self.cycleBadge.textColor = NSColor.systemOrangeColor;
        self.cycleDetailLabel.stringValue = @"TX audio muted · waiting for radio RX confirmation";
        self.cycleDetailLabel.textColor = NSColor.systemOrangeColor;
    } else if (self.audioEngine.isTuning) {
        self.cycleBadge.stringValue = self.audioEngine.isSimulationMode ? @"⚠️ SIM TUNE" : @"◆ TUNE";
        self.cycleBadge.textColor = NSColor.systemOrangeColor;
        self.cycleDetailLabel.stringValue = self.audioEngine.isSimulationMode ?
            @"Simulated carrier · no RF" : @"Continuous tune audio is being sent";
        self.cycleDetailLabel.textColor = NSColor.systemOrangeColor;
    } else if (self.audioEngine.isTransmitting) {
        NSString *txText = self.audioEngine.queuedTxMessage;
        if (self.audioEngine.isSimulationMode) {
            self.cycleBadge.stringValue = [NSString stringWithFormat:@"⚠️ SIM TX %@", slotName];
            self.cycleBadge.textColor = [NSColor systemOrangeColor];
            self.cycleDetailLabel.stringValue = [NSString stringWithFormat:@"SIMULATED TX (No RF - Simulation Mode Active): %@",
                                                 txText.length > 0 ? txText : @"..."];
            self.cycleDetailLabel.textColor = [NSColor systemOrangeColor];
        } else {
            self.cycleBadge.stringValue = [NSString stringWithFormat:@"▲ TX %@", slotName];
            self.cycleBadge.textColor = [NSColor colorWithCalibratedRed:0.90 green:0.15 blue:0.15 alpha:1.0];
            if (txText.length > 0) {
                self.cycleDetailLabel.stringValue = [NSString stringWithFormat:@"TRANSMITTING (PTT Active): %@", txText];
            } else {
                self.cycleDetailLabel.stringValue = @"TRANSMITTING (PTT Active)...";
            }
            self.cycleDetailLabel.textColor = [NSColor colorWithCalibratedRed:0.85 green:0.10 blue:0.10 alpha:1.0];
        }
    } else {
        self.cycleBadge.stringValue = [NSString stringWithFormat:@"● RX %@", slotName];
        self.cycleBadge.textColor = [NSColor systemBlueColor];
        if (self.audioEngine.isTransmitArmed) {
            NSString *queued = self.audioEngine.queuedTxMessage;
            if (queued.length > 0) {
                self.cycleDetailLabel.stringValue = [NSString stringWithFormat:@"Listening · TX armed for next cycle: %@", queued];
            } else {
                self.cycleDetailLabel.stringValue = @"Listening · TX armed for next cycle";
            }
            self.cycleDetailLabel.textColor = [NSColor colorWithCalibratedRed:0.80 green:0.45 blue:0.0 alpha:1.0];
        } else if (self.autoEngine.isQSOActive && self.autoEngine.activeDXCall.length > 0) {
            self.cycleDetailLabel.stringValue = [NSString stringWithFormat:
                @"Listening · TX enabled; QSO locked to %@ and waiting for its reply",
                self.autoEngine.activeDXCall.length > 0 ? self.autoEngine.activeDXCall : @"current station"];
            self.cycleDetailLabel.textColor = [NSColor colorWithCalibratedRed:0.80 green:0.45 blue:0.0 alpha:1.0];
        } else {
            if (self.lastDecodesCount > 0 &&
                [[TX500DisciplinedClock sharedClock] utcTimeInterval] < self.lastDecodeSummaryUntilUTC) {
                self.cycleDetailLabel.stringValue = [NSString stringWithFormat:@"Decoded %lu signals in this slot", (unsigned long)self.lastDecodesCount];
            } else {
                self.cycleDetailLabel.stringValue = @"Listening for digital signals...";
            }
            self.cycleDetailLabel.textColor = [NSColor secondaryLabelColor];
        }
    }
}

- (void)tableRowClicked:(id)sender {
    TX500FT8Message *target = nil;
    if (sender == self.rxFreqTableView) {
        NSInteger row = self.rxFreqTableView.selectedRow;
        if (row >= 0 && row < (NSInteger)self.rxFreqDecodes.count) {
            target = self.rxFreqDecodes[row];
        }
    } else {
        NSInteger row = self.bandActivityTableView.selectedRow;
        if (row >= 0 && row < (NSInteger)self.filteredDecodes.count) {
            target = self.filteredDecodes[row];
        }
    }
    if (!target || target.isMyTransmission) return;

    NSString *callToEngage = target.callerCall;
    if (callToEngage.length == 0) {
        callToEngage = target.targetCall;
    }
    if (callToEngage.length == 0) return;

    self.dxCallField.stringValue = callToEngage;
    self.dxGridField.stringValue = target.grid ?: @"";
    [self dxCallEdited:nil];

    // Align RX frequency to target frequency
    if (target.freqHz > 100.0f) {
        self.rxFreqField.stringValue = [NSString stringWithFormat:@"%.0f", target.freqHz];
        self.audioEngine.rxAudioFrequencyHz = target.freqHz;
        if (self.lockFreqsButton.state == NSControlStateValueOn) {
            self.txFreqField.stringValue = [NSString stringWithFormat:@"%.0f", target.freqHz];
            self.audioEngine.txAudioFrequencyHz = target.freqHz;
        }
    }

    // Set TX Parity to target's listening slot (alternate slot parity)
    // If target transmitted on Even (0), target listens on Odd (1) -> we must TX on Odd.
    // If target transmitted on Odd (1), target listens on Even (0) -> we must TX on Even.
    TX500FT8SlotParity listeningParity = (target.slotParity == 0) ? TX500FT8SlotParityOdd : TX500FT8SlotParityEven;
    self.audioEngine.txSlotParity = listeningParity;
    self.txParitySegment.selectedSegment = (listeningParity == TX500FT8SlotParityEven) ? 0 : 2;

    // Arm TX Message 1 as default response text
    if (self.txMessageLabels.count > 0) {
        NSString *msg1 = self.txMessageLabels[0].stringValue;
        if (msg1.length > 0 && ![msg1 isEqualToString:@"-"]) {
            self.audioEngine.queuedTxMessage = msg1;
        }
    }

    NSString *pName = (listeningParity == TX500FT8SlotParityEven) ? @"Even [:00/:30]" : @"Odd [:15/:45]";
    [self appendToQSOConsole:[NSString stringWithFormat:@"[QSO Ready] Target: %@ (%@) on %.0f Hz. Transmit scheduled on listening slot: %@",
                              callToEngage, target.grid ?: @"-", target.freqHz, pName]];
    [self updateLiveCycleStatusBannerWithSlotSec:self.audioEngine.currentSlotSecond parity:self.audioEngine.currentSlotParity];
}

- (void)tableRowDoubleClicked:(id)sender {
    TX500FT8Message *target = nil;
    if (sender == self.rxFreqTableView) {
        NSInteger row = self.rxFreqTableView.clickedRow >= 0 ?
            self.rxFreqTableView.clickedRow : self.rxFreqTableView.selectedRow;
        if (row >= 0 && row < (NSInteger)self.rxFreqDecodes.count) {
            target = self.rxFreqDecodes[row];
        }
    } else {
        NSInteger row = self.bandActivityTableView.clickedRow >= 0 ?
            self.bandActivityTableView.clickedRow : self.bandActivityTableView.selectedRow;
        if (row >= 0 && row < (NSInteger)self.filteredDecodes.count) {
            target = self.filteredDecodes[row];
        }
    }
    if (!target || target.isMyTransmission) return;

    // Single-click setup first (frequencies, callsign, alternate parity)
    [self tableRowClicked:sender];

    // Immediate manual engagement; autonomous CQ/Hunter yields to the
    // operator, while an unfinished QSO remains protected by its lock.
    [self manuallyEngageMessage:target];
}

#pragma mark - QSO Console & ADIF Export

- (void)appendToQSOConsole:(NSString *)text {
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.timeZone = [NSTimeZone timeZoneWithAbbreviation:@"UTC"];
    df.dateFormat = @"HH:mm:ss";
    NSString *timeStr = [NSString stringWithFormat:@"%@ ", [df stringFromDate:[NSDate date]]];
    NSString *msgStr = [NSString stringWithFormat:@"%@\n", text];

    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableAttributedString *attr = [[NSMutableAttributedString alloc] init];
        [attr appendAttributedString:[[NSAttributedString alloc] initWithString:timeStr attributes:@{
            NSFontAttributeName: [NSFont monospacedSystemFontOfSize:9.5 weight:NSFontWeightMedium],
            NSForegroundColorAttributeName: [NSColor secondaryLabelColor]
        }]];
        [attr appendAttributedString:[[NSAttributedString alloc] initWithString:msgStr attributes:@{
            NSFontAttributeName: [NSFont monospacedSystemFontOfSize:9.5 weight:NSFontWeightRegular],
            NSForegroundColorAttributeName: [NSColor labelColor]
        }]];
        [self.qsoConsoleTextView.textStorage appendAttributedString:attr];
        [self.qsoConsoleTextView scrollRangeToVisible:NSMakeRange(self.qsoConsoleTextView.string.length, 0)];
    });
}

- (void)exportADIFClicked:(id)sender {
    (void)sender;
    NSString *adif = [self.autoEngine generateADIFExport];
    NSSavePanel *savePanel = [NSSavePanel savePanel];
    savePanel.title = @"Export FT8 ADIF Log";
    savePanel.allowedContentTypes = @[[UTType typeWithFilenameExtension:@"adi"]];
    savePanel.nameFieldStringValue = @"TX500_FT8_Log.adi";

    [savePanel beginWithCompletionHandler:^(NSModalResponse result) {
        if (result == NSModalResponseOK && savePanel.URL) {
            NSError *err = nil;
            [adif writeToURL:savePanel.URL atomically:YES encoding:NSUTF8StringEncoding error:&err];
            if (err && self.logHandler) {
                self.logHandler([NSString stringWithFormat:@"[ADIF Error] Failed to export: %@", err.localizedDescription]);
            } else if (self.logHandler) {
                self.logHandler([NSString stringWithFormat:@"[ADIF Export] Successfully saved log to %@", savePanel.URL.path]);
            }
        }
    }];
}

- (void)clearLogClicked:(id)sender {
    (void)sender;
    [self.autoEngine clearSessionLog];
    [self reloadSuccessfulContacts];
}

@end
