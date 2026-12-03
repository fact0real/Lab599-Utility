#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

/// Interactive Radio Mod Studio controller: unlocks Lab599 service mode (`SET`),
/// snapshots & backs up the 1024-byte calibration/band NVM, previews TX spectrum
/// & LPF impact, edits SetTX region & Band[0..15] edges, verifies read-back, and commits to Flash.
@interface TX500ModController : NSObject <NSTableViewDataSource, NSTableViewDelegate>

@property(nonatomic, strong, readonly) NSView *view;
@property(nonatomic, copy, nullable) NSString * _Nullable (^selectedPortProvider)(void);
@property(nonatomic, copy, nullable) void (^logHandler)(NSString *line);
@property(nonatomic, copy, nullable) void (^busyStateChangedHandler)(BOOL busy);
@property(nonatomic, readonly) BOOL busy;

- (void)setPortsAvailable:(BOOL)hasPorts;

@end

NS_ASSUME_NONNULL_END
