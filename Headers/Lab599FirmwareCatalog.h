#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface Lab599FirmwareItem : NSObject

@property(nonatomic, copy) NSString *title;
@property(nonatomic, copy) NSString *model;
@property(nonatomic, copy) NSString *version;
@property(nonatomic, copy) NSString *fileSizeString;
@property(nonatomic, strong) NSURL *downloadURL;
@property(nonatomic, copy, nullable) NSString *expectedSHA256;
@property(nonatomic, copy) NSString *changelog;
@property(nonatomic) BOOL isLatest;

- (NSString *)displayTitle;

@end

@interface TXFirmwareInspection : NSObject

@property(nonatomic) BOOL bl20ContainerValid;
@property(nonatomic) BOOL lengthMaskValid;
@property(nonatomic) uint32_t bl20HardwareID;
@property(nonatomic, copy, nullable) NSString *hardwareFamily;
@property(nonatomic, copy, nullable) NSString *reviewedModel;
@property(nonatomic, copy, nullable) NSString *reviewedVersion;
@property(nonatomic, copy, nullable) NSString *expectedCATID;
@property(nonatomic, copy, nullable) NSString *sha256;
@property(nonatomic) NSUInteger byteCount;
@property(nonatomic, copy) NSString *summary;

@end

@interface Lab599FirmwareCatalog : NSObject

+ (instancetype)sharedCatalog;

// Fetches the firmware listings from the two official Lab599 pages.
- (void)fetchAvailableFirmwaresWithCompletion:(void (^)(NSArray<Lab599FirmwareItem *> *items, NSError * _Nullable error))completion;

// Downloads a specific firmware item to the application cache/temporary directory
- (nullable NSURLSessionDownloadTask *)downloadFirmware:(Lab599FirmwareItem *)item
                                     progress:(nullable void (^)(double progress, int64_t bytesWritten, int64_t totalExpected))progressHandler
                                   completion:(void (^)(NSURL * _Nullable localFileURL, NSString * _Nullable sha256, NSError * _Nullable error))completionHandler;

// Static list of verified known firmwares as reliable fallback
+ (NSArray<Lab599FirmwareItem *> *)fallbackFirmwareCatalog;

// Inspects BL20 header ID, XOR length mask, SHA-256 digest, and reviewed
// catalog match to automatically detect the target hardware and CAT ID.
+ (TXFirmwareInspection *)inspectFirmwareData:(nullable NSData *)data;

// Returns a model only when the complete file matches a reviewed official
// release and its BL20 model ID and XOR payload length mask match.
+ (nullable NSString *)reviewedModelForFirmwareData:(NSData *)data;

// A declared model is required because the connected radio cannot be queried
// in bootloader mode. Returns a blocking error for unknown or mismatched files.
+ (nullable NSString *)preflightErrorForFirmwareData:(NSData *)data
                                   declaredRadioModel:(nullable NSString *)declaredRadioModel;

// ID; is read while the radio is running normally:
// Discovery -> ID500;, TX-500PRO -> ID501;, TX-500PRO ALTAI -> ID502;, TX-500MP -> ID505;.
+ (nullable NSString *)CATIdentityErrorForFirmwareModel:(NSString *)firmwareModel
                                                   reply:(nullable NSString *)reply;

@end

NS_ASSUME_NONNULL_END
