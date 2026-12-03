#import <Cocoa/Cocoa.h>
#import <util.h>
#import <unistd.h>
#import "../Headers/Lab599FirmwareCatalog.h"
#import "../Headers/TX500ModEngine.h"
#import "../Headers/TX500ModController.h"
#import "../Headers/TX500CATTest.h"
#import "../Headers/TX500SettingsModel.h"

@interface Lab599FirmwareCatalog (FWPrefixTest)
- (NSArray<Lab599FirmwareItem *> *)parseFirmwareItemsFromHTML:(NSString *)html;
@end

static void Check(BOOL ok, NSString *msg) {
    if (!ok) {
        fprintf(stderr, "FAIL: %s\n", msg.UTF8String);
        exit(1);
    }
}

int main(int argc, const char *argv[]) {
    (void)argc; (void)argv;
    @autoreleasepool {
        [NSApplication sharedApplication];

        // 1. BL20 Firmware Inspection & Auto-Detection across v1.31.02 / MP / PRO / ALTAI
        struct { const char *relPath; const char *model; const char *catID; uint32_t bl20ID; } fixtures[] = {
            { "../firmware/mtrx1.31.02.fw",     "TX-500 Discovery", "ID500;", 0xc61ab4aaU },
            { "../firmware/mtrxMP1.31.02.fw",   "TX-500MP",         "ID505;", 0xf4cd3b96U },
            { "../firmware/mtrx_pro1.29.05.fw", "TX-500PRO",        "ID501;", 0xc61ab4aaU },
            { "../firmware/mtrx_alt1.29.05.fw", "TX-500PRO ALTAI",  "ID502;", 0xc61ab4aaU },
        };
        for (size_t i = 0; i < sizeof(fixtures) / sizeof(fixtures[0]); i++) {
            NSData *fw = [NSData dataWithContentsOfFile:@(fixtures[i].relPath)];
            if (fw) {
                TXFirmwareInspection *insp = [Lab599FirmwareCatalog inspectFirmwareData:fw];
                Check(insp.bl20ContainerValid && insp.lengthMaskValid, @"BL20 header & XOR length mask verified");
                Check(insp.bl20HardwareID == fixtures[i].bl20ID, @"Expected BL20 hardware ID");
                Check([insp.reviewedModel isEqualToString:@(fixtures[i].model)], @"Reviewed model auto-detected");
                Check([insp.expectedCATID isEqualToString:@(fixtures[i].catID)], @"Expected CAT ID resolved");
                Check([Lab599FirmwareCatalog CATIdentityErrorForFirmwareModel:insp.reviewedModel reply:@(fixtures[i].catID)] == nil,
                      @"Matching CAT ID passes precheck");
            }
        }

        // 2. SET Challenge-Response Unlock Solver Verification
        Check([TX500ModEngine isValidSetChallengeReply:@"ABCDEFGHIP;"], @"Valid 10-char A..P challenge accepted");
        Check(![TX500ModEngine isValidSetChallengeReply:@"ABC;"], @"Short challenge rejected");
        Check(![TX500ModEngine isValidSetChallengeReply:@"ABCDEFGHIZ;"], @"Non A..P challenge char rejected");
        // Verify bit-level XOR mask: C="AB"+"CDEFGHIJ;" -> lowByte=0x01 -> mask=0x01010101
        // word=0x23456789 -> word^mask=0x22446688 -> nibbles C E E G G I I -> "CCEEGGII"
        NSString *unlock = [TX500ModEngine unlockCommandForChallengeReply:@"ABCDEFGHIJ;"];
        Check([unlock isEqualToString:@"SET00CCEEGGII;"], [NSString stringWithFormat:@"SET unlock algorithm exact (got %@)", unlock]);
        Check([TX500ModEngine unlockCommandForChallengeReply:@"invalid;"] == nil, @"Malformed SET challenge returns nil");

        // 3. 1024-byte Unlocked NVM Parsing, Presets, Diff Safety & Settings Filter Names
        NSMutableData *lockedSettings = [NSMutableData dataWithLength:1024];
        uint8_t *lb = lockedSettings.mutableBytes;
        lb[0] = 0x55; lb[1] = 0xAA;
        NSError *lockErr = nil;
        Check([TX500ModEngine parseUnlockedNVMData:lockedSettings error:&lockErr] == nil && lockErr != nil,
              @"Locked 0x20019ad8 User Settings with 0x55 0xAA header is rejected");

        NSMutableData *nvm = [NSMutableData dataWithLength:1024];
        uint8_t *nb = nvm.mutableBytes;
        nb[0] = 0x00; nb[1] = 0x01;
        nb[2] = 0xD2; nb[3] = 0x04;   // corrVolt = 1234
        nb[1016] = 0xE8; nb[1017] = 0x03; // pwrScale = 1000
        nb[1018] = 0xE8; nb[1019] = 0x03; // micScale = 1000

        uint8_t r1 = 0;
        NSArray<TX500ModBandSlot *> *r1Slots = [TX500ModEngine bandSlotsForPreset:TX500ModPresetRegion1ITU setTXRegionOut:&r1];
        NSData *r1NVM = [TX500ModEngine dataApplyingBandSlots:r1Slots setTXRegion:r1 setTXPinMode:0 toBaseNVMData:nvm error:nil];
        Check(r1NVM != nil && r1 == 1, @"Region 1 baseline built");
        TX500ModNVMState *parsedR1 = [TX500ModEngine parseUnlockedNVMData:r1NVM error:nil];
        Check(parsedR1.headerMagicValid && parsedR1.pwrScaleRaw == 1000 && parsedR1.micScaleRaw == 1000 && !parsedR1.wideTXEnabled,
              @"Region 1 baseline parsed cleanly");

        uint8_t r0 = 1;
        NSArray<TX500ModBandSlot *> *wideSlots = [TX500ModEngine bandSlotsForPreset:TX500ModPresetWideTXRegion0 setTXRegionOut:&r0];
        NSData *wideNVM = [TX500ModEngine dataApplyingBandSlots:wideSlots setTXRegion:r0 setTXPinMode:0 toBaseNVMData:r1NVM error:nil];
        Check(wideNVM != nil && r0 == 0, @"Wide-TX Region 0 applied cleanly");
        TX500ModNVMState *parsedWide = [TX500ModEngine parseUnlockedNVMData:wideNVM error:nil];
        Check(parsedWide.wideTXEnabled && parsedWide.setTXRegion == 0 && parsedWide.bandSlots[11].usesWideHarmonicBypass,
              @"Wide-TX state & LPF-7 harmonic bypass flag active");
        Check(parsedWide.corrVoltRaw == 1234 && parsedWide.pwrScaleRaw == 1000 && parsedWide.micScaleRaw == 1000,
              @"Factory calibration words preserved verbatim");

        NSArray<NSNumber *> *diffs = [TX500ModEngine changedByteOffsetsFromData:r1NVM toData:wideNVM];
        Check(diffs.count > 0, @"Wide-TX produces non-empty byte diff");
        for (NSNumber *offNum in diffs) {
            NSUInteger off = offNum.unsignedIntegerValue;
            Check(off == 48 || (off >= 60 && off < 316), @"All staged diffs strictly inside SetTX (+48) or Band[0..15]");
        }

        // Verify calibration tamper block refuses to write outside SetTX/Band offsets
        NSMutableData *calTamper = [wideNVM mutableCopy];
        ((uint8_t *)calTamper.mutableBytes)[1016] ^= 0x01;
        NSError *guardErr = nil;
        Check(![TX500ModEngine writeAndVerifyModifiedNVMOnPort:@"/dev/null"
                                                 baselineData:r1NVM
                                                   targetData:calTamper
                                     allowFullNonMagicRestore:NO
                                                commitToFlash:NO
                                            rebootAfterCommit:NO
                                                 cancellation:nil
                                                     progress:nil
                                                        error:&guardErr] && guardErr != nil,
              @"Refuses write touching factory PWR scale calibration offset");

        // 4. PTY Serial Transaction Test: SET Unlock -> Partial XS Writes -> XL Readback -> ZS Flash Save
        int ptyM, ptyS;
        char ptyPath[256];
        Check(openpty(&ptyM, &ptyS, ptyPath, NULL, NULL) == 0, @"Open PTY for Radio Mod hardware sim");
        NSMutableData *simRadioNVM = [r1NVM mutableCopy];
        __block BOOL sawUnlock = NO;
        __block BOOL sawFlashSave = NO;
        __block NSUInteger xsCount = 0;

        dispatch_semaphore_t simDone = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            uint8_t *mem = simRadioNVM.mutableBytes;
            NSString *expectedUnlock = [TX500ModEngine unlockCommandForChallengeReply:@"ABCDEFGHIJ;"];
            NSMutableData *rx = [NSMutableData data];
            uint8_t buf[256];
            while (1) {
                ssize_t n = read(ptyM, buf, sizeof(buf));
                if (n <= 0) break;
                [rx appendBytes:buf length:(NSUInteger)n];
                NSString *s = [[NSString alloc] initWithData:rx encoding:NSASCIIStringEncoding];
                NSRange semi;
                while ((semi = [s rangeOfString:@";"]).location != NSNotFound) {
                    NSString *cmd = [s substringToIndex:semi.location + 1];
                    NSRange rem = NSMakeRange(semi.location + 1, s.length - (semi.location + 1));
                    NSString *rest = [s substringWithRange:rem];
                    [rx setData:[rest dataUsingEncoding:NSASCIIStringEncoding] ?: [NSData data]];
                    s = rest;

                    NSString *reply = nil;
                    if ([cmd isEqualToString:@"ID;"]) { usleep(180000); reply = @"ID500;"; }
                    else if ([cmd isEqualToString:@"PT;"]) reply = @"PT0;";
                    else if ([cmd isEqualToString:@"SET;"]) reply = @"ABCDEFGHIJ;";
                    else if ([cmd isEqualToString:expectedUnlock]) { sawUnlock = YES; }
                    else if ([cmd hasPrefix:@"XL"] && cmd.length == 7) {
                        NSInteger idx = [[cmd substringWithRange:NSMakeRange(2, 4)] integerValue] - 1000;
                        uint8_t val = (idx >= 0 && idx < 1024 && sawUnlock) ? mem[idx] : 0;
                        reply = [NSString stringWithFormat:@"XL%03u;", val];
                    } else if ([cmd hasPrefix:@"XS"]) {
                        NSArray *parts = [[cmd substringWithRange:NSMakeRange(2, cmd.length - 3)] componentsSeparatedByString:@" "];
                        if (parts.count == 2 && sawUnlock) {
                            NSInteger idx = [parts[0] integerValue] - 1000;
                            NSInteger val = [parts[1] integerValue];
                            if (idx >= 0 && idx < 1024 && val >= 0 && val <= 255) {
                                mem[idx] = (uint8_t)val;
                                xsCount++;
                                reply = @"XS0;";
                            }
                        }
                    } else if ([cmd isEqualToString:@"ZS000000000001;"]) {
                        sawFlashSave = YES;
                    }
                    if (reply) (void)write(ptyM, reply.UTF8String, reply.length);
                }
            }
            dispatch_semaphore_signal(simDone);
        });

        NSError *txErr = nil;
        BOOL writeOK = [TX500ModEngine writeAndVerifyModifiedNVMOnPort:@(ptyPath)
                                                          baselineData:r1NVM
                                                            targetData:wideNVM
                                              allowFullNonMagicRestore:NO
                                                         commitToFlash:YES
                                                     rebootAfterCommit:NO
                                                          cancellation:nil
                                                              progress:nil
                                                                 error:&txErr];
        close(ptyS); close(ptyM);
        dispatch_semaphore_wait(simDone, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
        Check(writeOK && !txErr && sawUnlock && sawFlashSave && xsCount == diffs.count,
              @"PTY SET unlock + XS0; ack + XL readback verify + ZS Flash commit passed");
        Check([simRadioNVM isEqualToData:wideNVM], @"Simulated radio NVM matches Wide-TX target byte-for-byte");

        // 4b. Hardware SetTX pin preservation + TX-500MP (+60 TX, preserving +52 RX) vs ALTAI (ID502 blocked)
        NSMutableData *pinBase = [r1NVM mutableCopy];
        ((uint8_t *)pinBase.mutableBytes)[48] = 0x11; // SetTX=1, HW Pin bits=1
        NSData *pinMod = [TX500ModEngine dataApplyingBandSlots:wideSlots setTXRegion:0 bandBaseOffset:60 toBaseNVMData:pinBase error:nil];
        Check(((const uint8_t *)pinMod.bytes)[48] == 0x10, @"Hardware SetTX pin bits 4..5 preserved (0x11 -> 0x10)");

        NSMutableData *mpBase = [nvm mutableCopy];
        NSData *mpR1 = [TX500ModEngine dataApplyingBandSlots:r1Slots setTXRegion:1 bandBaseOffset:60 toBaseNVMData:mpBase error:nil];
        Check([TX500ModEngine bandBaseOffsetForModelID:@"ID505;" nvmData:mpR1] == 60, @"MP ID505 auto-resolves verified +60 TX offset");
        Check([TX500ModEngine bandBaseOffsetForModelID:@"ID502;" nvmData:r1NVM] == 0, @"ALTAI ID502 fails closed for TX-band Mod");
        NSData *mpWide = [TX500ModEngine dataApplyingBandSlots:wideSlots setTXRegion:0 bandBaseOffset:60 toBaseNVMData:mpR1 error:nil];
        TX500ModNVMState *parsedMP = [TX500ModEngine parseUnlockedNVMData:mpWide bandBaseOffset:60 error:nil];
        Check(parsedMP.bandTableVerified && parsedMP.wideTXEnabled && parsedMP.bandSlots[11].lowHz == 500000U,
              @"TX-500MP Wide-TX Band[11] mapped accurately at +236..+243");

        // 5. UI Controller Offline Sanity & DSP Settings Filter Labels Verification
        TX500ModController *modUI = [TX500ModController new];
        Check(modUI.view != nil, @"TX500ModController view initialized cleanly");
        NSArray<TXSettingsItem *> *items = [TX500SettingsModel decodeSettings:lockedSettings];
        NSPredicate *pred552 = [NSPredicate predicateWithFormat:@"address == 1552"];
        TXSettingsItem *item552 = [[items filteredArrayUsingPredicate:pred552] firstObject];
        Check([item552.name containsString:@"SSB RX LF FIL-1"], @"Offset 552 reflects RE-verified SSB RX LF FIL-1 Cut");

        // 6. Live /fw/ URL prefix catalog parsing & fallback catalog check (v1.31.02)
        NSString *fwHTML = @"<a href='https://downloads.lab599.com/fw/TX500/mtrx1.31.02.fw'>Discovery 1.31.02</a>"
                           @"<a href='https://downloads.lab599.com/TX500/mtrx1.30.00.fw'>Discovery 1.30.00</a>"
                           @"<a href='https://downloads.lab599.com/fw/TX500MP/mtrxMP1.31.02.fw'>MP 1.31.02</a>"
                           @"<a href='https://downloads.lab599.com/TX500MP/mtrxMP1.30.00.fw'>MP 1.30.00</a>";
        NSArray<Lab599FirmwareItem *> *fwItems = [[Lab599FirmwareCatalog sharedCatalog] parseFirmwareItemsFromHTML:fwHTML];
        Check(fwItems.count == 4, @"Parsed all 4 releases including /fw/ prefixed v1.31.02");
        Check([fwItems[0].model isEqualToString:@"TX-500 Discovery"] && [fwItems[0].version isEqualToString:@"1.31.02"] && fwItems[0].isLatest && fwItems[0].expectedSHA256.length == 64,
              @"TX-500 v1.31.02 /fw/ link parsed as Latest Discovery");
        Check(!fwItems[1].isLatest, @"TX-500 v1.30.00 demoted from Latest when v1.31.02 present");
        Check([fwItems[2].model isEqualToString:@"TX-500MP"] && [fwItems[2].version isEqualToString:@"1.31.02"] && fwItems[2].isLatest && fwItems[2].expectedSHA256.length == 64,
              @"TX-500MP v1.31.02 /fw/ link parsed as Latest MP");

        NSArray<Lab599FirmwareItem *> *fallback = [Lab599FirmwareCatalog fallbackFirmwareCatalog];
        NSPredicate *latest131Pred = [NSPredicate predicateWithFormat:@"version == '1.31.02' AND isLatest == YES"];
        NSArray<Lab599FirmwareItem *> *fallback131 = [fallback filteredArrayUsingPredicate:latest131Pred];
        Check(fallback131.count == 2 &&
              [fallback131[0].downloadURL.path hasPrefix:@"/fw/"] &&
              [fallback131[1].downloadURL.path hasPrefix:@"/fw/"],
              @"Fallback catalog v1.31.02 entries match live /fw/ URLs");

        printf("PASS: Firmware BL20 auto-detection, /fw/ catalog parsing, SET unlock, Wide-TX NVM mod & verification, and DSP filter labels passed.\n");
    }
    return 0;
}
