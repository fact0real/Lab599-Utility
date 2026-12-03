#import "TX500ModEngine.h"
#import "TX500CATTest.h"
#import <CommonCrypto/CommonDigest.h>

NSString *const TX500ModErrorDomain = @"TX500ModEngine";

static const NSUInteger kTX500NVMSize = 1024;
static const NSUInteger kTX500BandCount = 16;
static const NSUInteger kTX500SetTXOffset = 48;
static const NSUInteger kTX500BandBaseOffset = 60;
static const NSUInteger kTX500BandStride = 16;

static uint16_t ReadLEU16(const uint8_t *p) {
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}

static uint32_t ReadLEU32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static void WriteLEU32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xFF);
    p[1] = (uint8_t)((v >> 8) & 0xFF);
    p[2] = (uint8_t)((v >> 16) & 0xFF);
    p[3] = (uint8_t)((v >> 24) & 0xFF);
}

static NSString *SHA256HexForData(NSData *data) {
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

static void BandMetadataForSlot(NSUInteger idx, NSString **nameOut, NSInteger *lpfOut, NSString **lpfDescOut) {
    struct { const char *name; NSInteger lpf; const char *lpfDesc; } meta[16] = {
        {"160m",                    0, "LPF 0 (1.8 MHz)"},
        {"80m",                     1, "LPF 1 (3.5 MHz)"},
        {"60m",                     2, "LPF 2 (5–7 MHz)"},
        {"40m",                     2, "LPF 2 (5–7 MHz)"},
        {"30m",                     3, "LPF 3 (10 MHz)"},
        {"20m",                     4, "LPF 4 (14–18 MHz)"},
        {"17m",                     4, "LPF 4 (14–18 MHz)"},
        {"15m",                     5, "LPF 5 (21–24 MHz)"},
        {"12m",                     5, "LPF 5 (21–24 MHz)"},
        {"10m / 11m",               6, "LPF 6 (26–29.7 MHz)"},
        {"6m",                      7, "LPF 7 (50–54 MHz)"},
        {"Wide-TX / Gen. Coverage", 7, "LPF 7 (6m filter — bypasses HF LPF <50 MHz!)"},
        {"Aux Slot 12",            -1, "Unused / Aux"},
        {"Aux Slot 13",            -1, "Unused / Aux"},
        {"Aux Slot 14",            -1, "Unused / Aux"},
        {"Aux Slot 15",            -1, "Unused / Aux"},
    };
    if (idx < 16) {
        if (nameOut) *nameOut = @(meta[idx].name);
        if (lpfOut) *lpfOut = meta[idx].lpf;
        if (lpfDescOut) *lpfDescOut = @(meta[idx].lpfDesc);
    }
}

static NSString *SendModCATCommand(Lab599SerialPort *port,
                                   NSString *command,
                                   NSTimeInterval timeout,
                                   Lab599Cancellation *token,
                                   NSError **error) {
    [port discardInput:nil];
    NSData *payload = [command dataUsingEncoding:NSASCIIStringEncoding];
    if (![port writeData:payload timeout:timeout cancellation:token error:error]) {
        return nil;
    }
    NSMutableData *buffer = [NSMutableData data];
    double start = Lab599MonotonicTime();
    while (Lab599MonotonicTime() - start < timeout) {
        if (token.cancelled) {
            if (error) {
                *error = [NSError errorWithDomain:TX500ModErrorDomain
                                             code:Lab599SerialCancelled
                                         userInfo:@{NSLocalizedDescriptionKey: @"Operation cancelled."}];
            }
            return nil;
        }
        double left = timeout - (Lab599MonotonicTime() - start);
        NSError *readErr = nil;
        NSData *chunk = [port readMaximum:256 timeout:MIN(0.12, MAX(0.02, left)) cancellation:token error:&readErr];
        if (!chunk) {
            if (readErr.code == Lab599SerialTimeout) {
                continue;
            }
            if (error) *error = readErr;
            return nil;
        }
        if (chunk.length > 0) {
            [buffer appendData:chunk];
            NSString *raw = [[NSString alloc] initWithData:buffer encoding:NSASCIIStringEncoding];
            if (raw) {
                NSRange semi = [raw rangeOfString:@";"];
                if (semi.location != NSNotFound) {
                    NSString *frame = [raw substringToIndex:semi.location + 1];
                    frame = [frame stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\r\n "]];
                    return frame;
                }
            }
        }
    }
    if (error) {
        *error = [NSError errorWithDomain:TX500ModErrorDomain
                                     code:Lab599SerialTimeout
                                 userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Timed out waiting for reply to %@", command]}];
    }
    return nil;
}

static BOOL ParseXLByteReply(NSString *reply, uint8_t *valueOut) {
    // Expected: XLddd; where ddd is 000..255
    if (!reply || ![reply hasPrefix:@"XL"] || ![reply hasSuffix:@";"] || reply.length != 6) {
        return NO;
    }
    for (NSUInteger i = 2; i < 5; i++) {
        unichar c = [reply characterAtIndex:i];
        if (c < '0' || c > '9') return NO;
    }
    NSInteger val = [[reply substringWithRange:NSMakeRange(2, 3)] integerValue];
    if (val < 0 || val > 255) return NO;
    if (valueOut) *valueOut = (uint8_t)val;
    return YES;
}

@implementation TX500ModBandSlot

- (id)copyWithZone:(NSZone *)zone {
    TX500ModBandSlot *copy = [[[self class] allocWithZone:zone] init];
    copy.slotIndex = self.slotIndex;
    copy.slotName = self.slotName;
    copy.lpfBank = self.lpfBank;
    copy.lpfDescription = self.lpfDescription;
    copy.lowHz = self.lowHz;
    copy.highHz = self.highHz;
    copy.modifiedFromBaseline = self.modifiedFromBaseline;
    return copy;
}

- (BOOL)isEnabled {
    return self.highHz > 0 && self.lowHz > 0 && self.highHz >= self.lowHz;
}

- (BOOL)usesWideHarmonicBypass {
    return self.slotIndex == 11 && self.isEnabled && self.lowHz < 50000000U;
}

@end

@implementation TX500ModNVMState

- (id)copyWithZone:(NSZone *)zone {
    TX500ModNVMState *copy = [[[self class] allocWithZone:zone] init];
    copy.rawNVMData = self.rawNVMData;
    copy.sha256 = self.sha256;
    copy.headerMagicValid = self.headerMagicValid;
    copy.corrVoltRaw = self.corrVoltRaw;
    copy.pwrScaleRaw = self.pwrScaleRaw;
    copy.micScaleRaw = self.micScaleRaw;
    copy.setTXByte = self.setTXByte;
    copy.setTXRegion = self.setTXRegion;
    copy.setTXPinMode = self.setTXPinMode;
    copy.bandBaseOffset = self.bandBaseOffset;
    copy.bandTableVerified = self.bandTableVerified;
    copy.bandSlots = [[NSArray alloc] initWithArray:self.bandSlots copyItems:YES];
    return copy;
}

- (BOOL)wideTXEnabled {
    if (self.bandSlots.count <= 11) return NO;
    return self.bandSlots[11].isEnabled;
}

- (NSString *)regionSummary {
    if (self.wideTXEnabled) {
        return [NSString stringWithFormat:@"Region %u · Wide-TX Active (%.3f–%.2f MHz)",
                self.setTXRegion,
                self.bandSlots[11].lowHz / 1e6,
                self.bandSlots[11].highHz / 1e6];
    }
    return [NSString stringWithFormat:@"Region %u · Standard Band-Limited", self.setTXRegion];
}

@end

@implementation TX500ModEngine

+ (BOOL)isValidSetChallengeReply:(nullable NSString *)reply {
    if (!reply) return NO;
    NSString *trimmed = [reply stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length != 11 || ![trimmed hasSuffix:@";"]) return NO;
    for (NSUInteger i = 0; i < 10; i++) {
        unichar c = [trimmed characterAtIndex:i];
        if (c < 'A' || c > 'P') return NO;
    }
    return YES;
}

+ (nullable NSString *)unlockCommandForChallengeReply:(nullable NSString *)reply {
    if (![self isValidSetChallengeReply:reply]) return nil;
    NSString *trimmed = [reply stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    uint8_t n[10];
    for (NSUInteger i = 0; i < 10; i++) {
        n[i] = (uint8_t)([trimmed characterAtIndex:i] - 'A');
    }
    uint32_t lowByte = ((uint32_t)n[0] << 4) | (uint32_t)n[1];
    uint32_t challengeWord = 0;
    for (NSUInteger i = 2; i < 10; i++) {
        challengeWord = (challengeWord << 4) | (uint32_t)n[i];
    }
    uint32_t mask = lowByte * 0x01010101U;
    uint32_t response = challengeWord ^ mask;

    char out[9];
    for (int i = 7; i >= 0; i--) {
        out[i] = (char)('A' + (response & 0x0FU));
        response >>= 4;
    }
    out[8] = '\0';
    return [NSString stringWithFormat:@"SET00%s;", out];
}

static BOOL BandTableLooksValidAtOffset(const uint8_t *b, NSUInteger base) {
    if (!b || (base != 52 && base != 60)) return NO;
    // Band[0] = 160m (~1.8-2.0 MHz), Band[1] = 80m (~3.5-4.0 MHz)
    uint32_t lo0 = ReadLEU32(b + base);
    uint32_t hi0 = ReadLEU32(b + base + 4);
    uint32_t lo1 = ReadLEU32(b + base + kTX500BandStride);
    uint32_t hi1 = ReadLEU32(b + base + kTX500BandStride + 4);
    BOOL ok0 = (lo0 >= 1500000U && lo0 <= 2000000U && hi0 >= lo0 && hi0 <= 2500000U);
    BOOL ok1 = (lo1 >= 3000000U && lo1 <= 3800000U && hi1 >= lo1 && hi1 <= 4500000U);
    return ok0 && ok1;
}

+ (NSUInteger)bandBaseOffsetForModelID:(nullable NSString *)modelIDReply
                               nvmData:(nullable NSData *)data {
    NSUInteger candidate = 0;
    if ([modelIDReply isEqualToString:@"ID500;"] ||
        [modelIDReply isEqualToString:@"ID501;"] ||
        [modelIDReply isEqualToString:@"ID505;"]) {
        candidate = 60;
    } else if ([modelIDReply isEqualToString:@"ID502;"]) {
        return 0; // TX-500PRO ALTAI uses channelized OS without HF Band[0..15] SetTX
    }
    if (data && data.length == kTX500NVMSize) {
        const uint8_t *b = data.bytes;
        if (b[0] == 0x55 && b[1] == 0xAA) return 0; // Reject locked 696-byte User_settings
        if (candidate != 0) {
            return BandTableLooksValidAtOffset(b, candidate) ? candidate : 0;
        }
        // Fallback auto-detection when ID; is unknown (e.g. ID019; TS-2000 mode or file-only inspection):
        // Check +60 (TX_lo/TX_hi) BEFORE +52 (RX_lo/RX_hi).
        if (BandTableLooksValidAtOffset(b, 60)) return 60;
        if (BandTableLooksValidAtOffset(b, 52)) return 52;
        return 0;
    }
    return candidate;
}

+ (nullable TX500ModNVMState *)parseUnlockedNVMData:(nullable NSData *)data error:(NSError **)error {
    NSUInteger autoBase = [self bandBaseOffsetForModelID:nil nvmData:data];
    return [self parseUnlockedNVMData:data bandBaseOffset:(autoBase > 0 ? autoBase : kTX500BandBaseOffset) error:error];
}

+ (nullable TX500ModNVMState *)parseUnlockedNVMData:(nullable NSData *)data
                                     bandBaseOffset:(NSUInteger)bandBaseOffset
                                              error:(NSError **)error {
    if (!data || data.length != kTX500NVMSize) {
        if (error) {
            *error = [NSError errorWithDomain:TX500ModErrorDomain
                                         code:101
                                     userInfo:@{NSLocalizedDescriptionKey: @"NVM buffer must be exactly 1024 bytes."}];
        }
        return nil;
    }
    if (bandBaseOffset != 52 && bandBaseOffset != 60) {
        if (error) {
            *error = [NSError errorWithDomain:TX500ModErrorDomain
                                         code:117
                                     userInfo:@{NSLocalizedDescriptionKey: @"Unsupported or unverified TX-band table layout for this radio model."}];
        }
        return nil;
    }
    const uint8_t *b = data.bytes;
    BOOL headerOK = (b[0] == 0x00);
    if (!headerOK) {
        if (error) {
            NSString *detail = (b[0] == 0x55 && b[1] == 0xAA)
                ? @"Locked User Settings block detected (0x55 0xAA). SET service mode is still locked or this is a .set file rather than unlocked 0x20019da0 NVM."
                : [NSString stringWithFormat:@"Unexpected unlocked NVM header byte 0 (got 0x%02X instead of 0x00).", b[0]];
            *error = [NSError errorWithDomain:TX500ModErrorDomain
                                         code:102
                                     userInfo:@{NSLocalizedDescriptionKey: detail}];
        }
        return nil;
    }

    TX500ModNVMState *state = [TX500ModNVMState new];
    state.rawNVMData = [data copy];
    state.sha256 = SHA256HexForData(data);
    state.headerMagicValid = YES;
    state.corrVoltRaw = ReadLEU16(b + 2);
    state.pwrScaleRaw = ReadLEU16(b + 1016);
    state.micScaleRaw = ReadLEU16(b + 1018);
    state.setTXByte = b[kTX500SetTXOffset];
    state.setTXRegion = b[kTX500SetTXOffset] & 0x03U;
    state.setTXPinMode = (b[kTX500SetTXOffset] >> 4) & 0x03U;
    state.bandBaseOffset = bandBaseOffset;
    state.bandTableVerified = BandTableLooksValidAtOffset(b, bandBaseOffset);

    NSMutableArray<TX500ModBandSlot *> *slots = [NSMutableArray arrayWithCapacity:kTX500BandCount];
    for (NSUInteger i = 0; i < kTX500BandCount; i++) {
        TX500ModBandSlot *slot = [TX500ModBandSlot new];
        slot.slotIndex = i;
        NSString *name = nil, *lpfDesc = nil;
        NSInteger lpf = -1;
        BandMetadataForSlot(i, &name, &lpf, &lpfDesc);
        slot.slotName = name;
        slot.lpfBank = lpf;
        slot.lpfDescription = lpfDesc;
        NSUInteger off = bandBaseOffset + kTX500BandStride * i;
        slot.lowHz = ReadLEU32(b + off);
        slot.highHz = ReadLEU32(b + off + 4);
        [slots addObject:slot];
    }
    state.bandSlots = slots;
    return state;
}

+ (NSArray<TX500ModBandSlot *> *)bandSlotsForPreset:(TX500ModPreset)preset setTXRegionOut:(uint8_t *)regionOut {
    struct { uint32_t lo; uint32_t hi; } limits[16] = {
        {  1800000U,  2000000U }, // 0: 160m
        {  3500000U,  4000000U }, // 1: 80m
        {  5258500U,  5406500U }, // 2: 60m (Region 1 default)
        {  7000000U,  7300000U }, // 3: 40m
        { 10100000U, 10150000U }, // 4: 30m
        { 14000000U, 14350000U }, // 5: 20m
        { 18068000U, 18168000U }, // 6: 17m
        { 21000000U, 21450000U }, // 7: 15m
        { 24890000U, 24990000U }, // 8: 12m
        { 26065000U, 29700000U }, // 9: 10m / 11m
        { 50000000U, 54000000U }, // 10: 6m
        {        0U,        0U }, // 11: Wide-TX general coverage
        { 0U, 0U }, { 0U, 0U }, { 0U, 0U }, { 0U, 0U }
    };

    uint8_t region = 1;
    switch (preset) {
        case TX500ModPresetWideTXRegion0:
            region = 0;
            limits[2].lo = 5250000U;  limits[2].hi = 5450000U;
            limits[3].lo = 7000000U;  limits[3].hi = 7800000U;
            limits[9].lo = 26065000U; limits[9].hi = 29700000U;
            limits[11].lo = 500000U;  limits[11].hi = 55990000U;
            break;
        case TX500ModPresetSafeHFMatched:
            region = 1;
            limits[2].lo = 5250000U;  limits[2].hi = 5450000U;
            limits[3].lo = 7000000U;  limits[3].hi = 7800000U;
            limits[9].lo = 26065000U; limits[9].hi = 29700000U;
            limits[11].lo = 0U;       limits[11].hi = 0U;
            break;
        case TX500ModPresetRegion1ITU:
            region = 1;
            break;
        case TX500ModPresetRegion2ITU:
            region = 2;
            limits[2].lo = 0U; limits[2].hi = 0U;
            break;
        case TX500ModPresetRegion3ITU:
            region = 3;
            limits[2].lo = 5351500U; limits[2].hi = 5366500U;
            break;
    }
    if (regionOut) *regionOut = region;

    NSMutableArray<TX500ModBandSlot *> *result = [NSMutableArray arrayWithCapacity:kTX500BandCount];
    for (NSUInteger i = 0; i < kTX500BandCount; i++) {
        TX500ModBandSlot *slot = [TX500ModBandSlot new];
        slot.slotIndex = i;
        NSString *name = nil, *lpfDesc = nil;
        NSInteger lpf = -1;
        BandMetadataForSlot(i, &name, &lpf, &lpfDesc);
        slot.slotName = name;
        slot.lpfBank = lpf;
        slot.lpfDescription = lpfDesc;
        slot.lowHz = limits[i].lo;
        slot.highHz = limits[i].hi;
        [result addObject:slot];
    }
    return result;
}

+ (nullable NSData *)dataApplyingBandSlots:(NSArray<TX500ModBandSlot *> *)slots
                               setTXRegion:(uint8_t)region
                            bandBaseOffset:(NSUInteger)bandBaseOffset
                             toBaseNVMData:(NSData *)baseData
                                     error:(NSError **)error {
    TX500ModNVMState *parsed = [self parseUnlockedNVMData:baseData bandBaseOffset:bandBaseOffset error:error];
    if (!parsed) return nil;
    if (slots.count != kTX500BandCount) {
        if (error) {
            *error = [NSError errorWithDomain:TX500ModErrorDomain
                                         code:103
                                     userInfo:@{NSLocalizedDescriptionKey: @"Expected 16 band slots."}];
        }
        return nil;
    }

    NSMutableData *out = [baseData mutableCopy];
    uint8_t *b = out.mutableBytes;

    // Update +48 low 2 bits (SetTX region), strictly preserving bits 4..5 (hardware SetTX pin PD0/PD2)
    // so boot-time hardware pin comparison cannot trigger a factory NVM reset.
    uint8_t cur48 = b[kTX500SetTXOffset];
    cur48 = (uint8_t)((cur48 & ~0x03U) | (region & 0x03U));
    b[kTX500SetTXOffset] = cur48;

    for (NSUInteger i = 0; i < kTX500BandCount; i++) {
        TX500ModBandSlot *slot = slots[i];
        if ((slot.lowHz == 0) != (slot.highHz == 0) || slot.lowHz > slot.highHz || slot.highHz > 60000000U) {
            if (error) {
                *error = [NSError errorWithDomain:TX500ModErrorDomain
                                             code:104
                                         userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:
                                             @"Invalid frequency range in Band[%lu] (%@): %u .. %u Hz.",
                                             (unsigned long)i, slot.slotName ?: @"", slot.lowHz, slot.highHz]}];
            }
            return nil;
        }
        NSUInteger off = bandBaseOffset + kTX500BandStride * i;
        WriteLEU32(b + off, slot.lowHz);
        WriteLEU32(b + off + 4, slot.highHz);
    }
    return out;
}

+ (nullable NSData *)dataApplyingBandSlots:(NSArray<TX500ModBandSlot *> *)slots
                               setTXRegion:(uint8_t)region
                              setTXPinMode:(uint8_t)pinMode
                             toBaseNVMData:(NSData *)baseData
                                     error:(NSError **)error {
    (void)pinMode; // Hardware SetTX pin bits (4..5) must stay equal to PCB PD0/PD2 state.
    NSUInteger autoBase = [self bandBaseOffsetForModelID:nil nvmData:baseData];
    return [self dataApplyingBandSlots:slots
                           setTXRegion:region
                        bandBaseOffset:(autoBase > 0 ? autoBase : kTX500BandBaseOffset)
                         toBaseNVMData:baseData
                                 error:error];
}

+ (NSArray<NSNumber *> *)changedByteOffsetsFromData:(NSData *)original toData:(NSData *)updated {
    if (!original || !updated || original.length != kTX500NVMSize || updated.length != kTX500NVMSize) return @[];
    const uint8_t *a = original.bytes;
    const uint8_t *b = updated.bytes;
    NSMutableArray<NSNumber *> *offsets = [NSMutableArray array];
    for (NSUInteger i = 0; i < kTX500NVMSize; i++) {
        if (a[i] != b[i]) [offsets addObject:@(i)];
    }
    return offsets;
}

+ (NSString *)backupDirectoryPath {
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES);
    NSString *base = paths.firstObject ?: NSTemporaryDirectory();
    return [[base stringByAppendingPathComponent:@"Lab599 Utility"] stringByAppendingPathComponent:@"ModBackups"];
}

+ (nullable NSString *)saveAutomaticBackupData:(NSData *)nvmData
                                    modelLabel:(nullable NSString *)modelLabel
                                         error:(NSError **)error {
    TX500ModNVMState *parsed = [self parseUnlockedNVMData:nvmData error:error];
    if (!parsed) return nil;

    NSString *dir = [self backupDirectoryPath];
    if (![[NSFileManager defaultManager] createDirectoryAtPath:dir
                                   withIntermediateDirectories:YES
                                                    attributes:nil
                                                         error:error]) {
        return nil;
    }

    NSDateFormatter *df = [NSDateFormatter new];
    df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    df.dateFormat = @"yyyyMMdd-HHmmss";
    NSString *safeModel = [(modelLabel.length ? modelLabel : @"TX500")
                           stringByReplacingOccurrencesOfString:@" " withString:@"-"];
    safeModel = [safeModel stringByReplacingOccurrencesOfString:@";" withString:@""];
    NSString *shortHash = [parsed.sha256 substringToIndex:MIN((NSUInteger)8, parsed.sha256.length)];
    NSString *filename = [NSString stringWithFormat:@"%@-%@-%@.nvm1024",
                          safeModel, [df stringFromDate:[NSDate date]], shortHash];
    NSString *fullPath = [dir stringByAppendingPathComponent:filename];
    if (![nvmData writeToFile:fullPath options:NSDataWritingAtomic error:error]) {
        return nil;
    }
    return fullPath;
}

+ (double)estimatedWattsPerDotForPWRScale:(uint16_t)pwrScaleRaw {
    uint16_t scale = pwrScaleRaw > 0 ? pwrScaleRaw : 1000;
    // RE: SM0/RM0 dots = clamp(PWR_scale * 0.02 * P_norm, 0, 30),
    // giving 20 dots at 10 W with nominal PWR_scale = 1000 -> 0.5 W/dot.
    return 10.0 / (0.02 * (double)scale);
}

static BOOL VerifyUnlockedNVMActiveOnPort(Lab599SerialPort *port,
                                          Lab599Cancellation *token,
                                          NSError **error,
                                          NSString * _Nullable *r1000Out,
                                          uint32_t *calTailOut,
                                          uint32_t *band0LoOut) {
    NSString *r0 = SendModCATCommand(port, @"XL1000;", 0.8, token, error);
    if (r1000Out) *r1000Out = r0 ?: @"nil";
    uint8_t b0 = 0;
    if (!ParseXLByteReply(r0, &b0) || b0 != 0x00) {
        return NO;
    }

    uint32_t calWord = 0;
    for (NSUInteger i = 0; i < 4; i++) {
        NSString *rc = SendModCATCommand(port, [NSString stringWithFormat:@"XL%04lu;", (unsigned long)(2016 + i)], 0.8, token, error);
        uint8_t bc = 0;
        if (!ParseXLByteReply(rc, &bc)) return NO;
        calWord |= ((uint32_t)bc << (8 * i));
    }
    if (calTailOut) *calTailOut = calWord;
    if (calWord != 0) return YES;

    uint32_t txLo0 = 0;
    for (NSUInteger i = 0; i < 4; i++) {
        NSString *rb = SendModCATCommand(port, [NSString stringWithFormat:@"XL%04lu;", (unsigned long)(1060 + i)], 0.8, token, error);
        uint8_t bb = 0;
        if (!ParseXLByteReply(rb, &bb)) return NO;
        txLo0 |= ((uint32_t)bb << (8 * i));
    }
    if (band0LoOut) *band0LoOut = txLo0;
    return (txLo0 >= 1500000U && txLo0 <= 2000000U);
}

+ (BOOL)unlockServiceModeOnPort:(Lab599SerialPort *)port
                     modelIDOut:(NSString * _Nullable * _Nullable)modelIDOut
                   challengeOut:(NSString * _Nullable * _Nullable)challengeOut
                   cancellation:(nullable Lab599Cancellation *)token
                          error:(NSError **)error {
    NSError *idErr = nil;
    NSString *idReply = SendModCATCommand(port, @"ID;", 1.0, token, &idErr);
    if (!idReply || !TXModelNameForIDReply(idReply)) {
        // Retry once after clearing any stale bytes in UART buffer on freshly opened port
        if (!token.cancelled && Lab599Pause(0.08, token)) {
            [port discardInput:nil];
            idErr = nil;
            idReply = SendModCATCommand(port, @"ID;", 1.2, token, &idErr);
        }
    }
    if (!idReply) {
        if (error) *error = idErr;
        return NO;
    }
    if (!TXModelNameForIDReply(idReply)) {
        if (error) {
            *error = [NSError errorWithDomain:TX500ModErrorDomain
                                         code:110
                                     userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:
                                         @"Unexpected radio ID reply: %@. Set CAT Protocol to LAB599 at 9600 baud.", idReply]}];
        }
        return NO;
    }
    if (modelIDOut) *modelIDOut = idReply;

    NSString *ptReply = SendModCATCommand(port, @"PT;", 0.8, token, nil);
    if ([ptReply isEqualToString:@"PT1;"]) {
        if (error) {
            *error = [NSError errorWithDomain:TX500ModErrorDomain
                                         code:111
                                     userInfo:@{NSLocalizedDescriptionKey: @"Radio is currently transmitting (PT1;). Return to RX before modifying NVM."}];
        }
        return NO;
    }

    NSString *challenge = SendModCATCommand(port, @"SET;", 1.2, token, error);
    if (!challenge) return NO;
    if (challengeOut) *challengeOut = challenge;

    NSString *unlockCmd = [self unlockCommandForChallengeReply:challenge];
    if (!unlockCmd) {
        if (error) {
            *error = [NSError errorWithDomain:TX500ModErrorDomain
                                         code:112
                                     userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:
                                         @"Invalid SET challenge reply: %@. Ensure radio firmware supports CAT service unlock.", challenge]}];
        }
        return NO;
    }

    [port discardInput:nil];
    NSData *unlockData = [unlockCmd dataUsingEncoding:NSASCIIStringEncoding];
    if (![port writeData:unlockData timeout:0.8 cancellation:token error:error]) {
        return NO;
    }
    if (!Lab599Pause(0.20, token)) return NO;
    [port discardInput:nil];

    NSString *r0 = @"nil";
    uint32_t calTail = 0;
    uint32_t band0Lo = 0;
    BOOL unlocked = VerifyUnlockedNVMActiveOnPort(port, token, error, &r0, &calTail, &band0Lo);
    if (!unlocked) {
        // Retry once echoing challenge prefix C[0..1] in bytes 3..4 (SET<C0C1><8chars>;)
        NSString *altUnlock = [NSString stringWithFormat:@"SET%@%@;",
                               [challenge substringWithRange:NSMakeRange(0, 2)],
                               [unlockCmd substringFromIndex:5]];
        [port discardInput:nil];
        if ([port writeData:[altUnlock dataUsingEncoding:NSASCIIStringEncoding] timeout:0.8 cancellation:token error:nil] &&
            Lab599Pause(0.20, token)) {
            [port discardInput:nil];
            calTail = 0;
            band0Lo = 0;
            unlocked = VerifyUnlockedNVMActiveOnPort(port, token, error, &r0, &calTail, &band0Lo);
        }
    }
    if (!unlocked) {
        if (error) {
            *error = [NSError errorWithDomain:TX500ModErrorDomain
                                         code:113
                                     userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:
                                         @"SET unlock verification failed (ID=%@, SET?=%@, TX=%@, XL1000=%@, calTail=0x%08X, band0Lo=%u; expected unlocked 0x20019da0).",
                                         idReply, challenge, unlockCmd, r0 ?: @"nil", calTail, band0Lo]}];
        }
        return NO;
    }
    return YES;
}

+ (nullable NSData *)unlockAndReadNVMOnPort:(NSString *)portPath
                                 modelIDOut:(NSString * _Nullable * _Nullable)modelIDOut
                               challengeOut:(NSString * _Nullable * _Nullable)challengeOut
                               cancellation:(nullable Lab599Cancellation *)token
                                   progress:(nullable void (^)(NSString *stage, NSUInteger done, NSUInteger total))progress
                                      error:(NSError **)error {
    if (!portPath.length) {
        if (error) {
            *error = [NSError errorWithDomain:TX500ModErrorDomain
                                         code:109
                                     userInfo:@{NSLocalizedDescriptionKey: @"No serial port selected."}];
        }
        return nil;
    }
    Lab599SerialPort *port = [Lab599SerialPort openPath:portPath speed:B9600 error:error];
    if (!port) return nil;
    if (!Lab599Pause(0.10, token)) {
        [port close];
        return nil;
    }
    [port discardInput:nil];

    if (progress) progress(@"Unlocking CAT Service Mode (SET)…", 0, kTX500NVMSize);
    NSString *liveID = nil;
    if (![self unlockServiceModeOnPort:port modelIDOut:&liveID challengeOut:challengeOut cancellation:token error:error]) {
        [port close];
        return nil;
    }
    if (modelIDOut) *modelIDOut = liveID;

    NSMutableData *nvm = [NSMutableData dataWithLength:kTX500NVMSize];
    uint8_t *bytes = nvm.mutableBytes;

    for (NSUInteger i = 0; i < kTX500NVMSize; i++) {
        if (token.cancelled) {
            [port close];
            if (error) {
                *error = [NSError errorWithDomain:TX500ModErrorDomain
                                             code:Lab599SerialCancelled
                                         userInfo:@{NSLocalizedDescriptionKey: @"NVM read cancelled."}];
            }
            return nil;
        }
        NSString *cmd = [NSString stringWithFormat:@"XL%04lu;", (unsigned long)(1000 + i)];
        NSString *reply = SendModCATCommand(port, cmd, 0.8, token, error);
        uint8_t val = 0;
        if (!reply || !ParseXLByteReply(reply, &val)) {
            [port close];
            if (error && !*error) {
                *error = [NSError errorWithDomain:TX500ModErrorDomain
                                             code:114
                                         userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:
                                             @"Malformed XL reply at offset %lu: %@", (unsigned long)i, reply ?: @"nil"]}];
            }
            return nil;
        }
        bytes[i] = val;
        if (progress && (((i + 1) % 16 == 0) || i + 1 == kTX500NVMSize)) {
            progress(@"Reading 1024-byte Calibration & Band NVM…", i + 1, kTX500NVMSize);
        }
    }

    [port close];
    NSError *parseErr = nil;
    if (![self parseUnlockedNVMData:nvm error:&parseErr]) {
        if (error) *error = parseErr;
        return nil;
    }
    return nvm;
}

+ (BOOL)writeAndVerifyModifiedNVMOnPort:(NSString *)portPath
                           baselineData:(NSData *)baselineData
                             targetData:(NSData *)targetData
               allowFullNonMagicRestore:(BOOL)allowFullNonMagicRestore
                          commitToFlash:(BOOL)commitFlash
                      rebootAfterCommit:(BOOL)rebootAfter
                           cancellation:(nullable Lab599Cancellation *)token
                               progress:(nullable void (^)(NSString *stage, NSUInteger done, NSUInteger total))progress
                                  error:(NSError **)error {
    NSUInteger autoBase = [self bandBaseOffsetForModelID:nil nvmData:baselineData];
    return [self writeAndVerifyModifiedNVMOnPort:portPath
                                     baselineData:baselineData
                                       targetData:targetData
                                   bandBaseOffset:autoBase
                         allowFullNonMagicRestore:allowFullNonMagicRestore
                                    commitToFlash:commitFlash
                                rebootAfterCommit:rebootAfter
                                     cancellation:token
                                         progress:progress
                                            error:error];
}

+ (BOOL)writeAndVerifyModifiedNVMOnPort:(NSString *)portPath
                           baselineData:(NSData *)baselineData
                             targetData:(NSData *)targetData
                         bandBaseOffset:(NSUInteger)bandBaseOffset
               allowFullNonMagicRestore:(BOOL)allowFullNonMagicRestore
                          commitToFlash:(BOOL)commitFlash
                      rebootAfterCommit:(BOOL)rebootAfter
                           cancellation:(nullable Lab599Cancellation *)token
                               progress:(nullable void (^)(NSString *stage, NSUInteger done, NSUInteger total))progress
                                  error:(NSError **)error {
    TX500ModNVMState *parsedBase = [self parseUnlockedNVMData:baselineData bandBaseOffset:bandBaseOffset error:error];
    TX500ModNVMState *parsedTarget = parsedBase ? [self parseUnlockedNVMData:targetData bandBaseOffset:bandBaseOffset error:error] : nil;
    if (!parsedBase || !parsedTarget) {
        return NO;
    }
    if (!parsedBase.bandTableVerified) {
        if (error) {
            *error = [NSError errorWithDomain:TX500ModErrorDomain
                                         code:117
                                     userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:
                                         @"Safety block: Baseline NVM does not show valid 160m/80m band limits at offset +%lu. Refusing write to avoid NVM corruption.",
                                         (unsigned long)bandBaseOffset]}];
        }
        return NO;
    }

    NSUInteger bandEnd = bandBaseOffset + kTX500BandCount * kTX500BandStride;
    NSArray<NSNumber *> *offsets = [self changedByteOffsetsFromData:baselineData toData:targetData];
    for (NSNumber *num in offsets) {
        NSUInteger off = num.unsignedIntegerValue;
        BOOL inSafeBandRegion = (off == kTX500SetTXOffset) || (off >= bandBaseOffset && off < bandEnd);
        BOOL inRestorableNonMagic = (off >= 2 && off < kTX500NVMSize);
        if (!inSafeBandRegion && !(allowFullNonMagicRestore && inRestorableNonMagic)) {
            if (error) {
                *error = [NSError errorWithDomain:TX500ModErrorDomain
                                             code:115
                                         userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:
                                             @"Safety block: Refused unexpected write to calibration/protected offset +%lu outside SetTX/+48 and Band[0..15] (+%lu..+%lu).",
                                             (unsigned long)off, (unsigned long)bandBaseOffset, (unsigned long)(bandEnd - 1)]}];
            }
            return NO;
        }
    }

    Lab599SerialPort *port = [Lab599SerialPort openPath:portPath speed:B9600 error:error];
    if (!port) return NO;
    if (!Lab599Pause(0.10, token)) {
        [port close];
        return NO;
    }
    [port discardInput:nil];

    if (progress) progress(@"Verifying Radio Model & SET Service Unlock…", 0, MAX(1, offsets.count));
    NSString *liveModelID = nil;
    if (![self unlockServiceModeOnPort:port modelIDOut:&liveModelID challengeOut:nil cancellation:token error:error]) {
        [port close];
        return NO;
    }

    // Fail closed if connected hardware ID does not match staged bandBaseOffset (or is ALTAI)
    NSUInteger expectedForLive = [self bandBaseOffsetForModelID:liveModelID nvmData:baselineData];
    BOOL modelVerified = ([liveModelID isEqualToString:@"ID019;"] && parsedBase.bandTableVerified) ||
                         (expectedForLive != 0 && expectedForLive == bandBaseOffset);
    if (!modelVerified) {
        [port close];
        if (error) {
            *error = [NSError errorWithDomain:TX500ModErrorDomain
                                         code:118
                                     userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:
                                         @"Safety block: Connected radio (%@) does not support TX-band NVM layout +%lu (e.g. ALTAI ID502 or Discovery/MP mismatch).",
                                         liveModelID ?: @"unknown", (unsigned long)bandBaseOffset]}];
        }
        return NO;
    }

    const uint8_t *targetBytes = targetData.bytes;
    for (NSUInteger idx = 0; idx < offsets.count; idx++) {
        if (token.cancelled) {
            [port close];
            if (error) {
                *error = [NSError errorWithDomain:TX500ModErrorDomain
                                             code:Lab599SerialCancelled
                                         userInfo:@{NSLocalizedDescriptionKey: @"Write cancelled."}];
            }
            return NO;
        }
        NSUInteger off = offsets[idx].unsignedIntegerValue;
        uint8_t desired = targetBytes[off];
        NSString *xsCmd = [NSString stringWithFormat:@"XS%04lu %u;", (unsigned long)(1000 + off), desired];
        NSString *xsAck = SendModCATCommand(port, xsCmd, 0.8, token, error);
        if (![xsAck isEqualToString:@"XS0;"]) {
            [port close];
            if (error && !*error) {
                *error = [NSError errorWithDomain:TX500ModErrorDomain
                                             code:119
                                         userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:
                                             @"Unexpected XS acknowledgement at +%lu (got %@ instead of XS0;).",
                                             (unsigned long)off, xsAck ?: @"nil"]}];
            }
            return NO;
        }

        NSString *xlCmd = [NSString stringWithFormat:@"XL%04lu;", (unsigned long)(1000 + off)];
        NSString *reply = SendModCATCommand(port, xlCmd, 0.8, token, error);
        uint8_t actual = 0;
        if (!reply || !ParseXLByteReply(reply, &actual) || actual != desired) {
            [port close];
            if (error && !*error) {
                *error = [NSError errorWithDomain:TX500ModErrorDomain
                                             code:116
                                         userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:
                                             @"Readback mismatch at +%lu: wrote %u, read back %@.",
                                             (unsigned long)off, desired, reply ?: @"nil"]}];
            }
            return NO;
        }
        if (progress) {
            progress(@"Writing & Verifying Changed Bytes…", idx + 1, offsets.count);
        }
    }

    if (commitFlash) {
        if (progress) progress(@"Saving NVM to Flash Sector 1 (ZS)…", offsets.count, MAX(1, offsets.count));
        if (![port writeData:[@"ZS000000000001;" dataUsingEncoding:NSASCIIStringEncoding]
                     timeout:2.0
                cancellation:token
                       error:error]) {
            [port close];
            return NO;
        }
        // Flash Sector 1 erase + 1024B program time on STM32F4 is ~0.35-0.9s
        Lab599Pause(1.1, token);
    }

    if (rebootAfter) {
        if (progress) progress(@"Rebooting Transceiver MCU…", offsets.count, MAX(1, offsets.count));
        [port writeData:[@"ZS000000000000;" dataUsingEncoding:NSASCIIStringEncoding]
                timeout:0.8
           cancellation:nil
                  error:nil];
        Lab599Pause(0.3, nil);
    }

    [port close];
    return YES;
}

@end
