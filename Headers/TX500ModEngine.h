#import <Foundation/Foundation.h>
#import "Lab599SerialPort.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const TX500ModErrorDomain;

typedef NS_ENUM(NSInteger, TX500ModPreset) {
    TX500ModPresetWideTXRegion0 = 0,   // SetTX Region 0: 0.500 - 55.990 MHz open (Band[11]) + expanded 60m/40m/10-11m
    TX500ModPresetSafeHFMatched = 1,   // Expanded 60m/40m/10-11m using LPF-matched slots, Band[11] disabled
    TX500ModPresetRegion1ITU    = 2,   // SetTX Region 1 standard amateur bands (Band[11] disabled)
    TX500ModPresetRegion2ITU    = 3,   // SetTX Region 2 standard amateur bands (Band[11] disabled, 60m disabled)
    TX500ModPresetRegion3ITU    = 4    // SetTX Region 3 standard amateur bands (Band[11] disabled, narrow 60m)
};

@interface TX500ModBandSlot : NSObject <NSCopying>

@property(nonatomic) NSUInteger slotIndex;                 // 0..15
@property(nonatomic, copy) NSString *slotName;             // e.g. @"40m", @"General Coverage"
@property(nonatomic) NSInteger lpfBank;                    // 0..7, or -1 for unused aux slots
@property(nonatomic, copy) NSString *lpfDescription;       // e.g. @"LPF 2 (5-7 MHz)"
@property(nonatomic) uint32_t lowHz;
@property(nonatomic) uint32_t highHz;
@property(nonatomic) BOOL modifiedFromBaseline;
@property(nonatomic, readonly) BOOL isEnabled;
@property(nonatomic, readonly) BOOL usesWideHarmonicBypass; // YES if Band[11] allows TX < 50 MHz (routes LPF 7)

@end

@interface TX500ModNVMState : NSObject <NSCopying>

@property(nonatomic, copy) NSData *rawNVMData;             // Exact 1024-byte 0x20019da0 calibration + TX table
@property(nonatomic, copy) NSString *sha256;
@property(nonatomic) BOOL headerMagicValid;                // Byte 0 == 0x00 & non-0x55AA (unlocked 0x20019da0 NVM active)
@property(nonatomic) uint16_t corrVoltRaw;                 // +2..+3
@property(nonatomic) uint16_t pwrScaleRaw;                 // +1016..+1017 (nominal 1000 -> 0.5 W/dot)
@property(nonatomic) uint16_t micScaleRaw;                 // +1018..+1019 (nominal 1000 -> 20 dots = 100%)
@property(nonatomic) uint8_t setTXByte;                    // +48
@property(nonatomic) uint8_t setTXRegion;                  // (+48 & 0x03) -> 0..3
@property(nonatomic) uint8_t setTXPinMode;                 // ((+48 >> 4) & 0x03) -> 0..3 (hardware PD0/PD2 state, preserved)
@property(nonatomic) NSUInteger bandBaseOffset;            // 60 (TX_lo/TX_hi for Discovery/PRO/MP; 0 unsupported)
@property(nonatomic) BOOL bandTableVerified;               // YES if Band[0]/Band[1] sanity matches 160m/80m
@property(nonatomic, copy) NSArray<TX500ModBandSlot *> *bandSlots; // 16 slots (+bandBase..+bandBase+255)
@property(nonatomic, readonly) BOOL wideTXEnabled;
@property(nonatomic, readonly, copy) NSString *regionSummary;

@end

/// Service-mode unlock, 1024-byte calibration/TX-band NVM inspection, safe
/// diff-based modification, automatic backup, verified read-back, and Flash commit.
@interface TX500ModEngine : NSObject

/// Validates a 10-character uppercase `'A'..'P'` challenge string (`<10chars>;`)
/// returned by `SET;` over LAB599 CAT.
+ (BOOL)isValidSetChallengeReply:(nullable NSString *)reply;

/// Computes the exact `SET00<8chars>;` response from the STM32 UID challenge
/// returned by `SET;`. Returns `nil` if `reply` is malformed.
+ (nullable NSString *)unlockCommandForChallengeReply:(nullable NSString *)reply;

/// Determines verified Band[0..15] TX base offset for a model ID (`60` Discovery/PRO/MP,
/// `0` unsupported e.g. ALTAI) and verifies 160m/80m TX table sanity if NVM data is provided.
+ (NSUInteger)bandBaseOffsetForModelID:(nullable NSString *)modelIDReply
                               nvmData:(nullable NSData *)data;

/// Parses a 1024-byte unlocked NVM buffer (`XL1000..XL2023`).
/// Fails if length != 1024 or byte 0 != 0x00 (e.g. locked `0x55 0xAA` User_settings).
+ (nullable TX500ModNVMState *)parseUnlockedNVMData:(nullable NSData *)data
                                     bandBaseOffset:(NSUInteger)bandBaseOffset
                                              error:(NSError * _Nullable * _Nullable)error;
+ (nullable TX500ModNVMState *)parseUnlockedNVMData:(nullable NSData *)data
                                              error:(NSError * _Nullable * _Nullable)error;

/// Returns a 16-slot template matching firmware-extracted Region 0..3 tables.
+ (NSArray<TX500ModBandSlot *> *)bandSlotsForPreset:(TX500ModPreset)preset
                                     setTXRegionOut:(uint8_t * _Nullable)regionOut;

/// Returns a new 1024-byte NVM image with `+48` low 2 bits (`SetTX`) and `Band[0..15]` updated,
/// preserving `SetTX pin` bits 4..5 and all calibration bytes outside `{48} U [bandBase..bandBase+255]`.
+ (nullable NSData *)dataApplyingBandSlots:(NSArray<TX500ModBandSlot *> *)slots
                               setTXRegion:(uint8_t)region
                            bandBaseOffset:(NSUInteger)bandBaseOffset
                             toBaseNVMData:(NSData *)baseData
                                     error:(NSError * _Nullable * _Nullable)error;
+ (nullable NSData *)dataApplyingBandSlots:(NSArray<TX500ModBandSlot *> *)slots
                               setTXRegion:(uint8_t)region
                              setTXPinMode:(uint8_t)pinMode
                             toBaseNVMData:(NSData *)baseData
                                     error:(NSError * _Nullable * _Nullable)error;

/// Returns sorted byte offsets (`0..1023`) that differ between two 1024-byte images.
+ (NSArray<NSNumber *> *)changedByteOffsetsFromData:(NSData *)original toData:(NSData *)updated;

/// Automatic timestamped backup storage in Application Support (`Lab599 Utility/ModBackups`).
+ (NSString *)backupDirectoryPath;
+ (nullable NSString *)saveAutomaticBackupData:(NSData *)nvmData
                                    modelLabel:(nullable NSString *)modelLabel
                                         error:(NSError * _Nullable * _Nullable)error;

/// Nominal estimated watts per `RM0`/`SM0` dot based on NVM `PWR scale` (`0.5 W/dot` at `1000`).
+ (double)estimatedWattsPerDotForPWRScale:(uint16_t)pwrScaleRaw;

/// Unlocks service mode (`SET;` -> `SET00...;`), verifies unlocked `0x20019da0` NVM via `XL1000`/`XL1060..1063`/`XL2016..2019`,
/// reads all 1024 calibration + band bytes via `XL1000..XL2023`, and checks `ID;`/`PT;`.
+ (nullable NSData *)unlockAndReadNVMOnPort:(NSString *)portPath
                                 modelIDOut:(NSString * _Nullable * _Nullable)modelIDOut
                               challengeOut:(NSString * _Nullable * _Nullable)challengeOut
                               cancellation:(nullable Lab599Cancellation *)token
                                   progress:(nullable void (^)(NSString *stage, NSUInteger done, NSUInteger total))progress
                                      error:(NSError * _Nullable * _Nullable)error;

/// Unlocks service mode, writes ONLY validated changed TX/region offsets via `XS`
/// (never modifying calibration words unless `allowFullNonMagicRestore` is YES),
/// verifies every byte with `XL`, and optionally executes `ZS000000000001;` (Flash save)
/// and `ZS000000000000;` (MCU reboot).
+ (BOOL)writeAndVerifyModifiedNVMOnPort:(NSString *)portPath
                           baselineData:(NSData *)baselineData
                             targetData:(NSData *)targetData
                         bandBaseOffset:(NSUInteger)bandBaseOffset
               allowFullNonMagicRestore:(BOOL)allowFullNonMagicRestore
                          commitToFlash:(BOOL)commitFlash
                      rebootAfterCommit:(BOOL)rebootAfter
                           cancellation:(nullable Lab599Cancellation *)token
                               progress:(nullable void (^)(NSString *stage, NSUInteger done, NSUInteger total))progress
                                  error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)writeAndVerifyModifiedNVMOnPort:(NSString *)portPath
                           baselineData:(NSData *)baselineData
                             targetData:(NSData *)targetData
               allowFullNonMagicRestore:(BOOL)allowFullNonMagicRestore
                          commitToFlash:(BOOL)commitFlash
                      rebootAfterCommit:(BOOL)rebootAfter
                           cancellation:(nullable Lab599Cancellation *)token
                               progress:(nullable void (^)(NSString *stage, NSUInteger done, NSUInteger total))progress
                                  error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
