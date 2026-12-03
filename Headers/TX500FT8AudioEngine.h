//
//  TX500FT8AudioEngine.h
//  Lab599 Utility
//
//  Real-Time CoreAudio Slot-Synchronized DSP Engine for FT8
//  Supports AD-508 USB-C Audio / DATA Soundcard In & Out,
//  UTC 15-second slot synchronization, background LDPC decoding,
//  continuous GFSK tone modulation synthesis, live waterfall FFT streaming,
//  and synthetic FT8 RF simulation.
//

#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/CoreAudio.h>
#import "TX500FT8Message.h"
#import "tx500_ft8_shim.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, TX500FT8SlotParity) {
    TX500FT8SlotParityEven = 0, // :00 and :30 seconds
    TX500FT8SlotParityOdd  = 1, // :15 and :45 seconds
    TX500FT8SlotParityAuto = 2  // Alternates automatically
};

@interface TX500FT8AudioEngine : NSObject

// Station Identification
@property (nonatomic, copy) NSString *myCallsign; // Empty until the operator enters a callsign.
@property (nonatomic, copy) NSString *myGrid;
@property (nonatomic, readonly) BOOL hasOperatorCallsign; // NO blocks real RF transmission.

// Audio Hardware Devices
@property (nonatomic) BOOL preserveDeviceSelection; // Explicit station routes never fall back on disconnect.
@property (nonatomic, copy, nullable) NSString *selectedInputDeviceUID;
@property (nonatomic, copy, nullable) NSString *selectedOutputDeviceUID;
@property (nonatomic, strong, readonly) NSArray<NSDictionary<NSString *, NSString *> *> *inputDevices;
@property (nonatomic, strong, readonly) NSArray<NSDictionary<NSString *, NSString *> *> *outputDevices;
@property (nonatomic, assign, readonly) BOOL isPreferredUSBAudioInputConnected;
@property (nonatomic, assign, readonly) BOOL isPreferredUSBAudioOutputConnected;

// Pair separate CoreAudio input/output UIDs from one USB interface. Returns nil
// if the UID does not establish a unique match; callers may keep the selected
// output or use the existing automatic-selection fallback.
+ (nullable NSString *)matchingOutputUIDForInputUID:(NSString *)inputUID
                                        inputDevices:(NSArray<NSDictionary<NSString *, NSString *> *> *)inputs
                                       outputDevices:(NSArray<NSDictionary<NSString *, NSString *> *> *)outputs;

// Radio & Frequencies
@property (nonatomic, assign) uint64_t dialFrequencyHz; // e.g. 14074000
@property (nonatomic, assign) BOOL requiresVerifiedCATDial;
@property (nonatomic, assign) BOOL catDialAndModeVerified;
@property (nonatomic, assign) float rxAudioFrequencyHz; // e.g. 1200 Hz
@property (nonatomic, assign) float txAudioFrequencyHz; // e.g. 1500 Hz
@property (nonatomic, assign) BOOL lockTxRxFrequencies;

// Operational State & Protocol
@property (nonatomic, assign) tx500_ft8_protocol_t protocol; // TX500_FT8_PROTOCOL_FT8 (0) or TX500_FT8_PROTOCOL_FT4 (1)
@property (nonatomic, assign, readonly) double currentSlotPeriod; // 15.0s (FT8) or 7.5s (FT4)
@property (nonatomic, copy, readonly) NSString *modeName; // @"FT8" or @"FT4"
@property (nonatomic, assign, readonly) BOOL isMonitoring;
@property (nonatomic, assign, readonly) BOOL isTransmitting;
@property (nonatomic, assign, readonly) BOOL isTuning;
@property (nonatomic, assign) NSTimeInterval maximumTuneSeconds; // maximum 15 s; invalid/zero values retain the safety limit
@property (nonatomic, assign) BOOL isTransmitArmed;
@property (nonatomic, assign) BOOL repeatArmedTransmission;
@property (nonatomic, assign, readonly) BOOL isReceiveRecoveryPending;
@property (nonatomic, assign, readonly) BOOL isReceiveRecoveryStalled;
- (BOOL)retryReceiveRecovery;
@property (nonatomic, assign) TX500FT8SlotParity txSlotParity;
@property (nonatomic, assign) BOOL isSimulationMode;

// Timing & UTC Slot Status
@property (nonatomic, assign, readonly) double currentSlotSecond; // 0.00 to 14.99s
@property (nonatomic, assign, readonly) NSInteger currentSlotParity; // 0 (Even) or 1 (Odd)
@property (nonatomic, assign, readonly) double slotProgressFraction; // 0.0 to 1.0

// Active Transmit Payload
@property (nonatomic, copy) NSString *queuedTxMessage;

// CAT Integration Callbacks
@property (nonatomic, copy, nullable) BOOL (^serialCommandSender)(NSString *catCommand);
@property (nonatomic, copy, nullable) BOOL (^pttControlHandler)(BOOL pttActive);
@property (nonatomic, copy, nullable) NSString * _Nullable (^catQueryHandler)(NSString *catCommand, NSTimeInterval timeout);
@property (nonatomic, copy, nullable) void (^logHandler)(NSString *line);

// Engine Event Callbacks
@property (nonatomic, copy, nullable) void (^onSlotTick)(double slotSec, NSInteger parity, double progress);
@property (nonatomic, copy, nullable) void (^onSlotTransition)(NSInteger parity, NSDate *utcStart);
@property (nonatomic, copy, nullable) void (^onDecodedMessages)(NSArray<TX500FT8Message *> *messages, NSInteger parity);
@property (nonatomic, copy, nullable) void (^onTransmitStateChanged)(BOOL transmitting, NSString *txText);
@property (nonatomic, copy, nullable) void (^onReceiveRecoveryStalled)(NSUInteger attempts);
@property (nonatomic, copy, nullable) void (^onSpectrumUpdated)(const float *magnitudes, NSInteger count);
@property (nonatomic, copy, nullable) void (^onAudioDevicesChanged)(void);

// Live Audio Input VU Meter (dB) & TX Auto-Level Gain
@property (nonatomic, assign, readonly) float audioInputLevelDb; // -60.0 to 0.0 dB
@property (nonatomic, assign) float audioInputGain; // Multiplier, default 1.0 (0.1 to 5.0)
@property (nonatomic, assign) float txOutputGain; // Multiplier, default 1.0 (0.10 to 1.85), regulated by Auto ALC
@property (nonatomic, assign) BOOL autoAudioLevelEnabled; // Closed-loop RM2/RM3 leveler targeting 16-20 dots
@property (nonatomic, copy, nullable) void (^onAudioLevelUpdated)(float levelDb);
@property (nonatomic, copy, nullable) void (^onTxOutputGainAdjusted)(float newGain, NSInteger micDriveDots, NSInteger alcDots, NSString *statusText);

// Split / Fake It Passband Optimization
@property (nonatomic, assign) BOOL splitFakeItEnabled;
@property (nonatomic, assign, readonly) int64_t fakeItVfoShiftHz;

// Live SWR Monitoring (polled from radio via CAT during TX)
@property (nonatomic, copy, nullable) void (^onSWRUpdated)(double swrValue); // called when SWR read from radio
@property (nonatomic, copy, nullable) void (^onSWRMeterUpdated)(NSInteger rawDots, BOOL valid); // documented RM1 meter, 0...30 dots
@property (nonatomic, copy, nullable) void (^onMicDriveMeterUpdated)(NSInteger rawDots, BOOL valid); // RM2 MIC/DIG drive, 20 dots = 100%
@property (nonatomic, copy, nullable) void (^onALCMeterUpdated)(NSInteger rawDots, BOOL valid); // documented RM3 meter, 0...30 dots
@property (nonatomic, copy, nullable) void (^onPowerMeterUpdated)(NSInteger rawDots, BOOL valid); // documented SM0 TX power meter, 0...30 dots
@property (nonatomic, assign) double maxSWRThreshold; // 0 = disabled, >0 = abort TX if exceeded
@property (nonatomic, assign, readonly) double lastSWRReading;
@property (nonatomic, assign, readonly) NSInteger lastSWRMeterDots;
@property (nonatomic, assign, readonly) BOOL swrMeterValid;
@property (nonatomic, strong, readonly, nullable) NSDate *lastSWRMeterSampleDate;
@property (nonatomic, assign, readonly) NSInteger lastMicDriveMeterDots;
@property (nonatomic, assign, readonly) BOOL micDriveMeterValid;
@property (nonatomic, assign, readonly) NSInteger lastALCMeterDots;
@property (nonatomic, assign, readonly) BOOL alcMeterValid;
@property (nonatomic, assign, readonly) NSUInteger alcMeterSampleCount;
@property (nonatomic, strong, readonly, nullable) NSDate *lastALCMeterSampleDate;
@property (nonatomic, assign, readonly) NSInteger lastPowerMeterDots;
@property (nonatomic, assign, readonly) BOOL powerMeterValid;

// Strict parser for the documented TX-500 RM1dddd; CAT frame.
+ (BOOL)parseSWRMeterReply:(nullable NSString *)reply rawDots:(NSInteger *)rawDots;
+ (BOOL)parseMeterReply:(nullable NSString *)reply meter:(NSInteger)meter rawDots:(NSInteger *)rawDots;
+ (BOOL)parsePowerMeterReply:(nullable NSString *)reply rawDots:(NSInteger *)rawDots;
+ (double)swrRatioFromMeterDots:(NSInteger)dots;
+ (float)adjustedTxGainFromCurrentGain:(float)currentGain
                          micDriveDots:(NSInteger)micDots
                               alcDots:(NSInteger)alcDots;

// Control Methods
- (void)refreshAudioDevices;
- (void)restartAudioHardware;
- (BOOL)startMonitoring:(NSError **)error;
- (void)stopMonitoring;

// Transmit Control
- (void)armTransmitWithText:(NSString *)text parity:(TX500FT8SlotParity)parity;
- (void)disarmTransmit;
- (void)resetSWRReading;
- (void)beginTransmission;
- (void)endTransmission;
- (void)startTuneCarrier;
- (void)stopTuneCarrier;

// Continuous ADIF Logging
+ (NSString *)allDecodesADIFPath;
- (void)logDecodedMessagesToADIF:(NSArray<TX500FT8Message *> *)messages;

// Synthetic Signal Generator (Simulation)
- (void)injectSimulatedBandActivity;
- (void)injectSimulatedCallerResponse:(NSString *)dxCall report:(NSString *)report isRR73:(BOOL)isRR73;

@end

NS_ASSUME_NONNULL_END
