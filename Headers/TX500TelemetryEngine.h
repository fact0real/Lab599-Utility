#import <Foundation/Foundation.h>
#import "Lab599SerialPort.h"

NS_ASSUME_NONNULL_BEGIN

@interface TXRollingAverages : NSObject <NSCopying>
@property (nonatomic, assign) double avg5m;
@property (nonatomic, assign) double avg15m;
@property (nonatomic, assign) double avg30m;
@property (nonatomic, assign) double avg60m;
@property (nonatomic, assign) BOOL hasData;
@end

@interface TXTelemetryData : NSObject <NSCopying>

@property (nonatomic, assign) double voltage;            // Volts (9.0 - 15.0V)
@property (nonatomic, assign) BOOL voltageValid;          // YES only after a real VL; reply (or demo sample)
@property (nonatomic, assign) double currentAmps;         // Reserved until CAT exposes a real current measurement
@property (nonatomic, assign) BOOL currentValid;
@property (nonatomic, assign) NSInteger configuredPowerPC; // Raw documented PC range 10–100; CAT does not specify watts
@property (nonatomic, assign) BOOL configuredPowerValid;
@property (nonatomic, assign) double rfPowerWatts;        // Synthetic watts in Demo only; unavailable in live CAT
@property (nonatomic, assign) BOOL rfPowerValid;
@property (nonatomic, assign) double swr;                 // Engineering SWR ratio, currently unavailable in live CAT
@property (nonatomic, assign) BOOL swrValid;
@property (nonatomic, assign) NSInteger swrMeterDots;     // Raw documented RM1 meter value (0 - 30 dots)
@property (nonatomic, assign) BOOL swrMeterValid;
@property (nonatomic, assign) double temperatureCelsius;  // Reserved until CAT exposes a real PA temperature
@property (nonatomic, assign) BOOL temperatureValid;
@property (nonatomic, assign) uint64_t frequencyHz;       // Frequency in Hz
@property (nonatomic, assign) BOOL frequencyValid;
@property (nonatomic, copy) NSString *operatingMode;      // "USB", "DIG", "CW", "LSB", "AM", "FM"
@property (nonatomic, assign) BOOL modeValid;
@property (nonatomic, assign) BOOL isTransmitting;        // YES if radio is in TX mode
@property (nonatomic, assign) BOOL txStateValid;
@property (nonatomic, assign) NSInteger sMeterDots;       // 0 to 30 dots
@property (nonatomic, assign) BOOL sMeterValid;            // SM0 is S-meter in RX, power meter in TX
@property (nonatomic, assign) NSInteger txPowerDots;       // 0 to 30 dots (RM0 / TX SM0)
@property (nonatomic, assign) BOOL txPowerDotsValid;
@property (nonatomic, assign) double estimatedTxWatts;     // Nominal 0.5 W/dot at factory PWR scale=1000
@property (nonatomic, assign) NSInteger micDriveDots;      // 0 to 30 dots (RM2 MIC/DIG drive; 20 dots = 100%)
@property (nonatomic, assign) BOOL micDriveValid;
@property (nonatomic, assign) double micDrivePercent;      // 0..150% relative to 20-dot 100% full drive
@property (nonatomic, assign) NSInteger alcDots;           // 0 to 30 dots (RM3 ALC)
@property (nonatomic, assign) BOOL alcValid;
@property (nonatomic, assign) NSInteger activeFilterIndex; // 0..3 -> FIL-1..FIL-4
@property (nonatomic, assign) BOOL activeFilterValid;
@property (nonatomic, copy) NSString *activeFilterLabel;   // e.g. @"FIL-4"
@property (nonatomic, assign) NSInteger activeFilterBandwidthHz; // Known bandwidth (e.g. DIG 500/1000/1700/3100 Hz)
@property (nonatomic, assign) NSInteger batteryPercent;   // Estimated 0 - 100% for 3S Li-ion
@property (nonatomic, assign, readonly) BOOL isBatteryPackPowered; // YES if voltage <= 12.8V and > 7.0V (BP-500 / BP-550)
@property (nonatomic, assign, readonly) BOOL isExternalDCPowered;  // YES if voltage > 13.0V (13.8V External DC)
@property (nonatomic, assign) BOOL overvoltageAlert;      // Voltage > 15.0V
@property (nonatomic, assign) BOOL lowVoltageAlert;       // Voltage < 9.5V
@property (nonatomic, assign) BOOL highSWRAlert;          // SWR >= 3.0
@property (nonatomic, assign) BOOL overtempAlert;         // Temp > 60.0°C

// Rolling averages across 5m, 15m, 30m, and 60m
@property (nonatomic, strong) TXRollingAverages *voltageAverages;
@property (nonatomic, strong) TXRollingAverages *currentAverages;
@property (nonatomic, strong) TXRollingAverages *rfPowerAverages;
@property (nonatomic, strong) TXRollingAverages *swrAverages;
@property (nonatomic, strong) TXRollingAverages *temperatureAverages;

- (void)evaluateAlarms;
- (NSString *)powerSourceDescription;

@end

typedef void (^TXTelemetryUpdateHandler)(TXTelemetryData *data);
typedef void (^TXTelemetryStatusHandler)(NSString *status, BOOL isConnected);

@interface TX500TelemetryEngine : NSObject

@property (nonatomic, assign, readonly) BOOL isRunning;
@property (nonatomic, assign) BOOL demoMode;
@property (nonatomic, assign) NSTimeInterval pollInterval; // Default: 0.25s (250ms)
@property (nonatomic, copy, nullable) NSString *serialPortPath;
@property (nonatomic, copy, nullable) NSString * _Nullable (^catQueryHandler)(NSString *catCommand, NSTimeInterval timeout);

- (void)startWithPort:(nullable NSString *)portPath
             interval:(NSTimeInterval)interval
               update:(TXTelemetryUpdateHandler)updateBlock
               status:(nullable TXTelemetryStatusHandler)statusBlock;

- (void)stop;

// Simulation step
- (void)stepDemo:(TXTelemetryData *)data;

// Protocol frame parsers (public for unit testing)
+ (BOOL)parseIFReply:(NSString *)reply intoData:(TXTelemetryData *)data;
+ (BOOL)parseFAReply:(NSString *)reply intoData:(TXTelemetryData *)data;
+ (BOOL)parseMDReply:(NSString *)reply intoData:(TXTelemetryData *)data;
+ (BOOL)parsePTReply:(NSString *)reply intoData:(TXTelemetryData *)data;
+ (BOOL)parsePCReply:(NSString *)reply intoData:(TXTelemetryData *)data;
+ (BOOL)parseRMReply:(NSString *)reply intoData:(TXTelemetryData *)data;
+ (BOOL)parseSMReply:(NSString *)reply intoData:(TXTelemetryData *)data;
+ (BOOL)parseFLReply:(NSString *)reply intoData:(TXTelemetryData *)data;
+ (BOOL)parseVLReply:(NSString *)reply intoData:(TXTelemetryData *)data;
+ (double)swrRatioFromMeterDots:(NSInteger)dots;
+ (double)micDrivePercentFromMeterDots:(NSInteger)dots;
+ (double)estimatedWattsFromPowerDots:(NSInteger)dots pwrScale:(NSInteger)pwrScale;
+ (double)swrFoldbackFactorForSWR:(double)swr;

@end

NS_ASSUME_NONNULL_END
