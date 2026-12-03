#import "Lab599TelemetryController.h"
#import "TX500PowerCalibrationController.h"

@interface Lab599TelemetryController ()

@property (nonatomic, strong) NSView *view;
@property (nonatomic, strong) TX500TelemetryEngine *engine;

// Gauges
@property (nonatomic, strong) TXGaugeView *powerGauge;
@property (nonatomic, strong) TX500PowerCalibrationController *powerCalibration;
@property (nonatomic, strong) TXGaugeView *swrGauge;
@property (nonatomic, strong) TXGaugeView *voltGauge;
@property (nonatomic, strong) TXGaugeView *currentGauge;
@property (nonatomic, strong) TXGaugeView *tempGauge;

// Header displays
@property (nonatomic, strong) NSTextField *freqDisplay;
@property (nonatomic, strong) NSTextField *modeBadge;
@property (nonatomic, strong) NSTextField *txrxBadge;
@property (nonatomic, strong) NSLevelIndicator *sMeterBar;
@property (nonatomic, strong) NSTextField *sMeterLabel;
@property (nonatomic, strong) NSTextField *connStatusLabel;

// Controls
@property (nonatomic, strong) NSButton *toggleButton;
@property (nonatomic, strong) NSButton *demoCheckbox;
@property (nonatomic, strong) NSPopUpButton *ratePopup;

// Guard status pills & Digital Drive / ALC strip
@property (nonatomic, strong) NSTextField *voltGuard;
@property (nonatomic, strong) NSTextField *swrGuard;
@property (nonatomic, strong) NSTextField *tempGuard;
@property (nonatomic, strong) NSTextField *filterBadge;
@property (nonatomic, strong) NSLevelIndicator *micDriveBar;
@property (nonatomic, strong) NSTextField *micDriveLabel;
@property (nonatomic, strong) NSLevelIndicator *alcBar;
@property (nonatomic, strong) NSTextField *alcLabel;
@property (nonatomic, strong) NSSegmentedControl *avgSegment;

@end

@implementation Lab599TelemetryController

- (instancetype)init {
    if ((self = [super init])) {
        _engine = [TX500TelemetryEngine new];
        [self buildUI];
    }
    return self;
}

- (void)buildUI {
    self.view = [NSView new];
    self.view.translatesAutoresizingMaskIntoConstraints = NO;

    // 1. Radio Status Card (Top)
    NSView *statusCard = [NSView new];
    statusCard.translatesAutoresizingMaskIntoConstraints = NO;
    statusCard.wantsLayer = YES;
    statusCard.layer.cornerRadius = 8.0;
    statusCard.layer.borderWidth = 1.0;
    statusCard.layer.borderColor = [NSColor colorWithCalibratedWhite:0.5 alpha:0.25].CGColor;
    statusCard.layer.backgroundColor = [NSColor colorWithCalibratedWhite:0.5 alpha:0.08].CGColor;

    self.freqDisplay = [NSTextField labelWithString:@"— MHz"];
    self.freqDisplay.font = [NSFont monospacedDigitSystemFontOfSize:20 weight:NSFontWeightHeavy];
    self.freqDisplay.textColor = [NSColor labelColor];

    self.modeBadge = [NSTextField labelWithString:@"[ MODE — ]"];
    self.modeBadge.font = [NSFont systemFontOfSize:11 weight:NSFontWeightBold];
    self.modeBadge.textColor = [NSColor systemBlueColor];

    self.txrxBadge = [NSTextField labelWithString:@"● STATE UNKNOWN"];
    self.txrxBadge.font = [NSFont systemFontOfSize:12 weight:NSFontWeightHeavy];
    self.txrxBadge.textColor = [NSColor secondaryLabelColor];

    // S-Meter
    self.sMeterLabel = [NSTextField labelWithString:@"S-Meter: —"];
    self.sMeterLabel.font = [NSFont systemFontOfSize:10 weight:NSFontWeightMedium];
    self.sMeterLabel.textColor = [NSColor secondaryLabelColor];

    self.sMeterBar = [[NSLevelIndicator alloc] initWithFrame:NSZeroRect];
    self.sMeterBar.translatesAutoresizingMaskIntoConstraints = NO;
    self.sMeterBar.levelIndicatorStyle = NSLevelIndicatorStyleContinuousCapacity;
    self.sMeterBar.minValue = 0;
    self.sMeterBar.maxValue = 30;
    self.sMeterBar.doubleValue = 0;
    self.sMeterBar.warningValue = 20;
    self.sMeterBar.criticalValue = 27;

    // Controls Row in Status Card
    self.toggleButton = [NSButton buttonWithTitle:@"Start Monitoring" target:self action:@selector(toggleMonitoring:)];
    self.toggleButton.bezelStyle = NSBezelStyleRounded;

    self.demoCheckbox = [NSButton checkboxWithTitle:@"Demo / Sim Mode" target:self action:@selector(demoToggled:)];
    self.demoCheckbox.state = NSControlStateValueOff;

    self.ratePopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self.ratePopup addItemsWithTitles:@[@"100 ms (Fast)", @"250 ms (Normal)", @"500 ms (Eco)"]];
    [self.ratePopup selectItemAtIndex:1];
    self.ratePopup.target = self;
    self.ratePopup.action = @selector(rateChanged:);

    NSStackView *freqStack = [NSStackView stackViewWithViews:@[self.freqDisplay, self.modeBadge, self.txrxBadge]];
    freqStack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    freqStack.spacing = 10;
    freqStack.alignment = NSLayoutAttributeCenterY;

    NSStackView *smeterStack = [NSStackView stackViewWithViews:@[self.sMeterLabel, self.sMeterBar]];
    smeterStack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    smeterStack.spacing = 6;
    smeterStack.alignment = NSLayoutAttributeCenterY;
    [self.sMeterBar.widthAnchor constraintEqualToConstant:140].active = YES;

    NSStackView *controlsStack = [NSStackView stackViewWithViews:@[smeterStack, self.ratePopup, self.demoCheckbox, self.toggleButton]];
    controlsStack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    controlsStack.spacing = 12;
    controlsStack.alignment = NSLayoutAttributeCenterY;

    NSStackView *headerInner = [NSStackView stackViewWithViews:@[freqStack, controlsStack]];
    headerInner.translatesAutoresizingMaskIntoConstraints = NO;
    headerInner.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    headerInner.distribution = NSStackViewDistributionFill;
    headerInner.alignment = NSLayoutAttributeCenterY;
    [statusCard addSubview:headerInner];

    [NSLayoutConstraint activateConstraints:@[
        [headerInner.leadingAnchor constraintEqualToAnchor:statusCard.leadingAnchor constant:12],
        [headerInner.trailingAnchor constraintEqualToAnchor:statusCard.trailingAnchor constant:-12],
        [headerInner.topAnchor constraintEqualToAnchor:statusCard.topAnchor constant:8],
        [headerInner.bottomAnchor constraintEqualToAnchor:statusCard.bottomAnchor constant:-8],
    ]];

    // 2. Gauges Setup
    // Raw PC setpoint: neither CAT rev.3 nor an external measurement defines
    // a universal conversion of this setting into watts.
    self.powerGauge = [[TXGaugeView alloc] initWithTitle:@"CONFIGURED POWER" unit:@"PC" min:10 max:100 format:@"%.0f"];
    self.powerGauge.greenStart = 10;
    self.powerGauge.greenEnd = 100;
    self.powerGauge.yellowStart = self.powerGauge.yellowEnd = 100;
    self.powerGauge.redStart = self.powerGauge.redEnd = 100;
    self.powerGauge.subBadge = @"Raw PC; value • not watts";

    self.swrGauge = [[TXGaugeView alloc] initWithTitle:@"ANTENNA SWR" unit:@":1" min:1.0 max:5.0 format:@"%.1f:1"];
    self.swrGauge.greenStart = 1.0;
    self.swrGauge.greenEnd = 1.5;
    self.swrGauge.yellowStart = 1.5;
    self.swrGauge.yellowEnd = 2.5;
    self.swrGauge.redStart = 2.5;
    self.swrGauge.redEnd = 5.0;
    self.swrGauge.subBadge = @"RM1 calibrated";

    NSStackView *topGauges = [NSStackView stackViewWithViews:@[self.powerGauge, self.swrGauge]];
    topGauges.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    topGauges.distribution = NSStackViewDistributionFillEqually;
    topGauges.spacing = 14;
    [self.powerGauge.heightAnchor constraintEqualToConstant:172].active = YES;
    [self.swrGauge.heightAnchor constraintEqualToConstant:172].active = YES;

    // Bottom Row: 3 System Gauges (Voltage, Current, Temp)
    self.voltGauge = [[TXGaugeView alloc] initWithTitle:@"SUPPLY / BATTERY" unit:@"V" min:8.0 max:16.0 format:@"%.1f"];
    self.voltGauge.redStart = 15.0;
    self.voltGauge.redEnd = 16.0;
    self.voltGauge.yellowStart = 9.5;
    self.voltGauge.yellowEnd = 10.5;
    self.voltGauge.greenStart = 10.5;
    self.voltGauge.greenEnd = 14.8;
    [self.voltGauge setUnavailable:@"N/A"];

    self.currentGauge = [[TXGaugeView alloc] initWithTitle:@"CURRENT DRAIN" unit:@"A" min:0.0 max:4.0 format:@"%.2f"];
    self.currentGauge.greenStart = 0.0;
    self.currentGauge.greenEnd = 2.5;
    self.currentGauge.yellowStart = 2.5;
    self.currentGauge.yellowEnd = 3.2;
    self.currentGauge.redStart = 3.2;
    self.currentGauge.redEnd = 4.0;
    self.currentGauge.subBadge = @"Unavailable via CAT • demo only";
    [self.currentGauge setUnavailable:@"N/A"];

    self.tempGauge = [[TXGaugeView alloc] initWithTitle:@"PA TEMPERATURE" unit:@"°C" min:10.0 max:80.0 format:@"%.1f"];
    self.tempGauge.greenStart = 10.0;
    self.tempGauge.greenEnd = 45.0;
    self.tempGauge.yellowStart = 45.0;
    self.tempGauge.yellowEnd = 58.0;
    self.tempGauge.redStart = 60.0;
    self.tempGauge.redEnd = 80.0;
    self.tempGauge.subBadge = @"Unavailable via CAT • demo only";
    [self.tempGauge setUnavailable:@"N/A"];

    NSStackView *bottomGauges = [NSStackView stackViewWithViews:@[self.voltGauge, self.currentGauge, self.tempGauge]];
    bottomGauges.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    bottomGauges.distribution = NSStackViewDistributionFillEqually;
    bottomGauges.spacing = 14;
    [self.voltGauge.heightAnchor constraintEqualToConstant:172].active = YES;
    [self.currentGauge.heightAnchor constraintEqualToConstant:172].active = YES;
    [self.tempGauge.heightAnchor constraintEqualToConstant:172].active = YES;

    // Digital Drive (RM2), ALC (RM3), & Filter (FL) Strip
    self.micDriveLabel = [NSTextField labelWithString:@"MIC/DIG (RM2): —"];
    self.micDriveLabel.font = [NSFont monospacedDigitSystemFontOfSize:10.5 weight:NSFontWeightSemibold];
    self.micDriveLabel.textColor = [NSColor secondaryLabelColor];
    self.micDriveBar = [[NSLevelIndicator alloc] initWithFrame:NSZeroRect];
    self.micDriveBar.levelIndicatorStyle = NSLevelIndicatorStyleContinuousCapacity;
    self.micDriveBar.minValue = 0; self.micDriveBar.maxValue = 30;
    self.micDriveBar.warningValue = 21; self.micDriveBar.criticalValue = 26;
    [self.micDriveBar.widthAnchor constraintEqualToConstant:110].active = YES;

    self.alcLabel = [NSTextField labelWithString:@"ALC (RM3): —"];
    self.alcLabel.font = [NSFont monospacedDigitSystemFontOfSize:10.5 weight:NSFontWeightSemibold];
    self.alcLabel.textColor = [NSColor secondaryLabelColor];
    self.alcBar = [[NSLevelIndicator alloc] initWithFrame:NSZeroRect];
    self.alcBar.levelIndicatorStyle = NSLevelIndicatorStyleContinuousCapacity;
    self.alcBar.minValue = 0; self.alcBar.maxValue = 30;
    self.alcBar.warningValue = 5; self.alcBar.criticalValue = 12;
    [self.alcBar.widthAnchor constraintEqualToConstant:90].active = YES;

    self.filterBadge = [NSTextField labelWithString:@"Filter: —"];
    self.filterBadge.font = [NSFont monospacedDigitSystemFontOfSize:10.5 weight:NSFontWeightBold];
    self.filterBadge.textColor = [NSColor systemTealColor];

    NSStackView *digitalStrip = [NSStackView stackViewWithViews:@[
        self.micDriveLabel, self.micDriveBar, self.alcLabel, self.alcBar, self.filterBadge
    ]];
    digitalStrip.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    digitalStrip.spacing = 10;
    digitalStrip.alignment = NSLayoutAttributeCenterY;

    // 3. Safety Guard Banner & Multi-Interval Controls (Bottom)
    self.voltGuard = [NSTextField labelWithString:@"⚡ Voltage: waiting for VL reply"];
    self.voltGuard.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    self.voltGuard.textColor = [NSColor secondaryLabelColor];

    self.swrGuard = [NSTextField labelWithString:@"📶 SWR: calibrated ratio active during TX"];
    self.swrGuard.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    self.swrGuard.textColor = [NSColor secondaryLabelColor];

    self.tempGuard = [NSTextField labelWithString:@"ⓘ PA temperature & DC current unavailable via CAT"];
    self.tempGuard.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    self.tempGuard.textColor = [NSColor secondaryLabelColor];

    NSTextField *avgLabel = [NSTextField labelWithString:@"Averages:"];
    avgLabel.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    avgLabel.textColor = [NSColor secondaryLabelColor];

    self.avgSegment = [NSSegmentedControl segmentedControlWithLabels:@[@"All", @"5m", @"15m", @"30m", @"60m"]
                                                        trackingMode:NSSegmentSwitchTrackingSelectOne
                                                              target:self
                                                              action:@selector(avgIntervalChanged:)];
    self.avgSegment.selectedSegment = 0;
    self.avgSegment.controlSize = NSControlSizeSmall;

    NSButton *resetPeakBtn = [NSButton buttonWithTitle:@"Reset Peaks" target:self action:@selector(resetPeaks:)];
    resetPeakBtn.bezelStyle = NSBezelStyleInline;

    [self.voltGuard setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    [self.swrGuard setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    [self.tempGuard setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

    NSStackView *guardsRow1 = [NSStackView stackViewWithViews:@[self.voltGuard, self.swrGuard]];
    guardsRow1.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    guardsRow1.spacing = 12;
    guardsRow1.alignment = NSLayoutAttributeCenterY;

    NSStackView *guardsRow2 = [NSStackView stackViewWithViews:@[self.tempGuard, avgLabel, self.avgSegment, resetPeakBtn]];
    NSButton *calibrationButton = [NSButton buttonWithTitle:@"Power Calibration…" target:self action:@selector(openPowerCalibration:)];
    guardsRow2.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    guardsRow2.spacing = 12;
    guardsRow2.alignment = NSLayoutAttributeCenterY;

    NSStackView *guardsStack = [NSStackView stackViewWithViews:@[guardsRow1, guardsRow2]];
    guardsStack.orientation = NSUserInterfaceLayoutOrientationVertical;
    guardsStack.spacing = 6;
    guardsStack.alignment = NSLayoutAttributeLeading;

    self.connStatusLabel = [NSTextField labelWithString:@"Ready. Click 'Start Monitoring' or enable 'Demo / Sim Mode'."];
    self.connStatusLabel.font = [NSFont systemFontOfSize:11 weight:NSFontWeightRegular];
    self.connStatusLabel.textColor = [NSColor secondaryLabelColor];

    // Master Vertical Stack
    NSStackView *master = [NSStackView stackViewWithViews:@[statusCard, topGauges, bottomGauges, digitalStrip, guardsStack, calibrationButton, self.connStatusLabel]];
    master.translatesAutoresizingMaskIntoConstraints = NO;
    master.orientation = NSUserInterfaceLayoutOrientationVertical;
    master.spacing = 10;
    master.alignment = NSLayoutAttributeLeading;
    [self.view addSubview:master];

    [NSLayoutConstraint activateConstraints:@[
        [master.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [master.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [master.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:4],
        [master.bottomAnchor constraintLessThanOrEqualToAnchor:self.view.bottomAnchor],
        [statusCard.widthAnchor constraintEqualToAnchor:master.widthAnchor],
        [topGauges.widthAnchor constraintEqualToAnchor:master.widthAnchor],
        [bottomGauges.widthAnchor constraintEqualToAnchor:master.widthAnchor]
    ]];
}

#pragma mark - Actions

- (void)openPowerCalibration:(id)sender {
    if (!self.powerCalibration) self.powerCalibration = [TX500PowerCalibrationController new];
    [self.powerCalibration showWindow:self];
    [self.powerCalibration.window makeKeyAndOrderFront:self];
}

- (void)toggleMonitoring:(id)sender {
    if (self.engine.isRunning) {
        [self stopMonitoring];
    } else {
        [self startMonitoring];
    }
}

- (void)startDemoMonitoring {
    self.demoCheckbox.state = NSControlStateValueOn;
    self.engine.demoMode = YES;
    [self startMonitoring];
}

- (void)startMonitoring {
    NSString *port = self.selectedPortProvider ? self.selectedPortProvider() : nil;
    if (!self.demoCheckbox.state && !port) {
        self.connStatusLabel.stringValue = @"No serial port selected. Select a CAT port above or enable Demo Mode.";
        return;
    }

    NSTimeInterval interval = 0.25;
    if (self.ratePopup.indexOfSelectedItem == 0) interval = 0.10;
    else if (self.ratePopup.indexOfSelectedItem == 2) interval = 0.50;

    self.engine.demoMode = (self.demoCheckbox.state == NSControlStateValueOn);
    self.engine.catQueryHandler = self.catQueryHandler;
    self.toggleButton.title = @"Stop Monitoring";

    __weak typeof(self) weakSelf = self;
    [self.engine startWithPort:port interval:interval update:^(TXTelemetryData * _Nonnull data) {
        [weakSelf applyTelemetryData:data];
    } status:^(NSString * _Nonnull status, BOOL isConnected) {
        weakSelf.connStatusLabel.stringValue = status;
        weakSelf.connStatusLabel.textColor = isConnected ? [NSColor labelColor] : [NSColor systemRedColor];
    }];

    if (self.logHandler) {
        self.logHandler([NSString stringWithFormat:@"Live telemetry monitoring started (%@, %.0f ms interval).",
                         self.engine.demoMode ? @"Demo Mode" : (port ?: @"Direct"), interval * 1000.0]);
    }
}

- (void)stopMonitoring {
    [self.engine stop];
    self.toggleButton.title = @"Start Monitoring";
    self.connStatusLabel.stringValue = @"Telemetry monitoring stopped.";
    if (self.logHandler) {
        self.logHandler(@"Live telemetry monitoring stopped.");
    }
}

- (void)demoToggled:(id)sender {
    if (self.engine.isRunning) {
        // Restart with new demo mode setting
        [self startMonitoring];
    }
}

- (void)rateChanged:(id)sender {
    if (self.engine.isRunning) {
        [self startMonitoring];
    }
}

- (void)resetPeaks:(id)sender {
    [self.powerGauge resetPeak];
    [self.swrGauge resetPeak];
    [self.voltGauge resetPeak];
    [self.currentGauge resetPeak];
    [self.tempGauge resetPeak];
}

- (void)avgIntervalChanged:(NSSegmentedControl *)sender {
    NSInteger sel = sender.selectedSegment;
    // 0 = All (-1), 1 = 5m (0), 2 = 15m (1), 3 = 30m (2), 4 = 60m (3)
    NSInteger windowIndex = sel - 1;
    self.powerGauge.selectedAvgWindow = windowIndex;
    self.swrGauge.selectedAvgWindow = windowIndex;
    self.voltGauge.selectedAvgWindow = windowIndex;
    self.currentGauge.selectedAvgWindow = windowIndex;
    self.tempGauge.selectedAvgWindow = windowIndex;
    [self.powerGauge setNeedsDisplay:YES];
    [self.swrGauge setNeedsDisplay:YES];
    [self.voltGauge setNeedsDisplay:YES];
    [self.currentGauge setNeedsDisplay:YES];
    [self.tempGauge setNeedsDisplay:YES];
}

#pragma mark - Live Update Dispatch

- (void)applyTelemetryData:(TXTelemetryData *)d {
    // Frequency
    if (d.frequencyValid) {
        double mhz = (double)d.frequencyHz / 1000000.0;
        self.freqDisplay.stringValue = [NSString stringWithFormat:@"%.6f MHz", mhz];
    } else {
        self.freqDisplay.stringValue = @"— MHz";
    }

    // Mode
    if (d.modeValid && d.operatingMode.length > 0) {
        self.modeBadge.stringValue = [NSString stringWithFormat:@"[ %@ ]", d.operatingMode];
    } else {
        self.modeBadge.stringValue = @"[ MODE — ]";
    }

    // TX / RX State
    if (!d.txStateValid) {
        self.txrxBadge.stringValue = @"● STATE UNKNOWN";
        self.txrxBadge.textColor = [NSColor secondaryLabelColor];
    } else if (d.isTransmitting) {
        self.txrxBadge.stringValue = @"● TRANSMITTING";
        self.txrxBadge.textColor = [NSColor systemRedColor];
    } else {
        self.txrxBadge.stringValue = @"● RECEIVING";
        self.txrxBadge.textColor = [NSColor systemGreenColor];
    }

    // S-Meter
    if (d.sMeterValid) {
        self.sMeterBar.doubleValue = d.sMeterDots;
        self.sMeterLabel.stringValue = [NSString stringWithFormat:@"%@: %ld/30 raw",
            (d.txStateValid && d.isTransmitting) ? @"TX meter" : @"S-Meter", (long)d.sMeterDots];
    } else {
        self.sMeterBar.doubleValue = 0;
        self.sMeterLabel.stringValue = @"S-Meter: —";
    }

    // Update Gauges
    if (d.configuredPowerValid) [self.powerGauge setValue:d.configuredPowerPC animated:YES];
    else [self.powerGauge setUnavailable:@"N/A"];
    if (d.isTransmitting && d.txPowerDotsValid) {
        self.powerGauge.subBadge = [NSString stringWithFormat:@"PC%ld%% • %ld/30 dots (≈%.1fW @ scale 1000)",
                                    (long)d.configuredPowerPC, (long)d.txPowerDots, d.estimatedTxWatts];
    } else {
        self.powerGauge.subBadge = @"Raw PC; value (10–100%) • TX dots shown on air";
    }

    if (d.micDriveValid) {
        self.micDriveBar.doubleValue = d.micDriveDots;
        NSString *zone = (d.micDriveDots >= 16 && d.micDriveDots <= 20) ? @"Optimal"
                        : (d.micDriveDots > 24 ? @"Overdrive" : (d.micDriveDots > 20 ? @"Hot" : @"Low"));
        self.micDriveLabel.stringValue = [NSString stringWithFormat:@"MIC/DIG: %ld/30 (%.0f%% %@)",
                                          (long)d.micDriveDots, d.micDrivePercent, zone];
        self.micDriveLabel.textColor = (d.micDriveDots > 24) ? [NSColor systemRedColor]
                                     : ((d.micDriveDots >= 16 && d.micDriveDots <= 20) ? [NSColor systemGreenColor] : [NSColor systemOrangeColor]);
    } else {
        self.micDriveBar.doubleValue = 0;
        self.micDriveLabel.stringValue = @"MIC/DIG (RM2): RX";
        self.micDriveLabel.textColor = [NSColor secondaryLabelColor];
    }

    if (d.alcValid) {
        self.alcBar.doubleValue = d.alcDots;
        BOOL foldback = d.swrValid && d.swr > 3.0;
        if (foldback) {
            double foldPct = (1.0 - [TX500TelemetryEngine swrFoldbackFactorForSWR:d.swr]) * 100.0;
            self.alcLabel.stringValue = [NSString stringWithFormat:@"ALC: %ld/30 (SWR fold −%.0f%%)", (long)d.alcDots, foldPct];
            self.alcLabel.textColor = [NSColor systemOrangeColor];
        } else {
            self.alcLabel.stringValue = [NSString stringWithFormat:@"ALC (RM3): %ld/30", (long)d.alcDots];
            self.alcLabel.textColor = (d.alcDots > 5) ? [NSColor systemOrangeColor] : [NSColor systemGreenColor];
        }
    } else {
        self.alcBar.doubleValue = 0;
        self.alcLabel.stringValue = @"ALC (RM3): RX";
        self.alcLabel.textColor = [NSColor secondaryLabelColor];
    }

    if (d.activeFilterValid && d.activeFilterLabel.length) {
        self.filterBadge.stringValue = d.activeFilterBandwidthHz > 0
            ? [NSString stringWithFormat:@"Filter: %@ (%ld Hz)", d.activeFilterLabel, (long)d.activeFilterBandwidthHz]
            : [NSString stringWithFormat:@"Filter: %@", d.activeFilterLabel];
    } else {
        self.filterBadge.stringValue = @"Filter: —";
    }

    if (d.swrValid && d.swr >= 1.0) {
        [self.swrGauge setValue:d.swr animated:YES];
    } else {
        [self.swrGauge setUnavailable:(d.txStateValid && !d.isTransmitting) ? @"RX" : @"N/A"];
    }

    if (d.voltageValid) {
        [self.voltGauge setValue:d.voltage animated:YES];
    } else [self.voltGauge setUnavailable:@"N/A"];

    if (d.currentValid) [self.currentGauge setValue:d.currentAmps animated:YES];
    else [self.currentGauge setUnavailable:@"N/A"];

    if (d.temperatureValid) [self.tempGauge setValue:d.temperatureCelsius animated:YES];
    else [self.tempGauge setUnavailable:@"N/A"];

    // Update Multi-Interval Rolling Averages (5m, 15m, 30m, 60m)
    self.powerGauge.hasAverages = NO; // Raw PC settings are not RF watt averages.
    if (d.swrAverages && d.swrAverages.hasData) {
        [self.swrGauge setAverages5m:d.swrAverages.avg5m
                                 m15:d.swrAverages.avg15m
                                 m30:d.swrAverages.avg30m
                                 m60:d.swrAverages.avg60m];
    }
    self.swrGauge.hasAverages = YES;
    if (d.voltageAverages && d.voltageAverages.hasData) {
        [self.voltGauge setAverages5m:d.voltageAverages.avg5m
                                  m15:d.voltageAverages.avg15m
                                  m30:d.voltageAverages.avg30m
                                  m60:d.voltageAverages.avg60m];
    }
    if (d.currentAverages && d.currentAverages.hasData) {
        [self.currentGauge setAverages5m:d.currentAverages.avg5m
                                     m15:d.currentAverages.avg15m
                                     m30:d.currentAverages.avg30m
                                     m60:d.currentAverages.avg60m];
    }
    if (d.temperatureAverages && d.temperatureAverages.hasData) {
        [self.tempGauge setAverages5m:d.temperatureAverages.avg5m
                                  m15:d.temperatureAverages.avg15m
                                  m30:d.temperatureAverages.avg30m
                                  m60:d.temperatureAverages.avg60m];
    }

    // Alerts on Gauges
    self.voltGauge.isAlertActive = d.voltageValid && (d.overvoltageAlert || d.lowVoltageAlert);
    self.voltGauge.alertText = d.overvoltageAlert ? @"OVERVOLTAGE >15V" : (d.lowVoltageAlert ? @"LOW BATTERY" : nil);

    self.swrGauge.isAlertActive = d.swrValid && d.highSWRAlert;
    self.swrGauge.alertText = d.highSWRAlert ? @"HIGH SWR ≥ 3.0" : nil;

    self.tempGauge.isAlertActive = d.temperatureValid && d.overtempAlert;
    self.tempGauge.alertText = d.overtempAlert ? @"PA OVERHEAT >60°C" : nil;

    if (self.onTelemetryData) {
        self.onTelemetryData(d);
    }

    // Bottom Safety Pills
    if (!d.voltageValid) {
        self.voltGuard.stringValue = @"⚡ Voltage: Waiting for VL reply";
        self.voltGuard.textColor = [NSColor secondaryLabelColor];
    } else if (d.overvoltageAlert) {
        self.voltGuard.stringValue = @"⚠️ OVERVOLTAGE ALERT (>15.0V)!";
        self.voltGuard.textColor = [NSColor systemRedColor];
    } else if (d.isBatteryPackPowered) {
        self.voltGuard.stringValue = [NSString stringWithFormat:@"🔋 BP-500/550 Pack: %.1fV (%ld%%) • Hold PWR during update", d.voltage, (long)d.batteryPercent];
        self.voltGuard.textColor = [NSColor systemOrangeColor];
    } else if (d.isExternalDCPowered) {
        self.voltGuard.stringValue = [NSString stringWithFormat:@"⚡ External PSU: %.1fV • Safe for update", d.voltage];
        self.voltGuard.textColor = [NSColor systemGreenColor];
    } else {
        self.voltGuard.stringValue = [NSString stringWithFormat:@"⚡ Voltage Guard: OK (%.1fV • %ld%%)", d.voltage, (long)d.batteryPercent];
        self.voltGuard.textColor = [NSColor systemGreenColor];
    }

    if (d.swrValid && d.highSWRAlert) {
        self.swrGuard.stringValue = [NSString stringWithFormat:@"⚠️ HIGH SWR ALERT: %.1f:1 (Reflected power elevated)", d.swr];
        self.swrGuard.textColor = [NSColor systemRedColor];
    } else if (d.swrValid) {
        self.swrGuard.stringValue = [NSString stringWithFormat:@"📶 Antenna SWR: %.1f:1 (calibrated from %ld/30 dots)",
                                     d.swr, (long)d.swrMeterDots];
        self.swrGuard.textColor = [NSColor labelColor];
    } else {
        self.swrGuard.stringValue = (d.txStateValid && !d.isTransmitting)
            ? @"📶 SWR meter: active during TX"
            : @"📶 SWR meter: waiting for a valid CAT reply";
        self.swrGuard.textColor = [NSColor secondaryLabelColor];
    }

    if (d.temperatureValid && d.overtempAlert) {
        self.tempGuard.stringValue = [NSString stringWithFormat:@"⚠️ THERMAL INHIBIT: PA HOT (%.1f°C > 60°C)", d.temperatureCelsius];
        self.tempGuard.textColor = [NSColor systemRedColor];
    } else if (d.temperatureValid && d.currentValid) {
        self.tempGuard.stringValue = [NSString stringWithFormat:@"🌡️ PA Temp: %.1f°C · DC Current: %.2f A", d.temperatureCelsius, d.currentAmps];
        self.tempGuard.textColor = [NSColor systemGreenColor];
    } else if (d.temperatureValid) {
        self.tempGuard.stringValue = [NSString stringWithFormat:@"🌡️ Thermal Guard: OK (%.1f°C)", d.temperatureCelsius];
        self.tempGuard.textColor = [NSColor systemGreenColor];
    } else {
        self.tempGuard.stringValue = @"ⓘ PA temperature & DC current unavailable via CAT";
        self.tempGuard.textColor = [NSColor secondaryLabelColor];
    }
}

@end
