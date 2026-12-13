#import <Cocoa/Cocoa.h>
NS_ASSUME_NONNULL_BEGIN

// An offline world map for the FT8 station: land outlines from a bundled Natural Earth file
// (public domain, 1:50 million), stations plotted at the centre of their Maidenhead grid square,
// great-circle paths from the operator's own grid and the day/night line. Nothing here uses the
// network, the radio or the audio path.

typedef NS_ENUM(NSInteger, TX500MapSpotKind) {
    TX500MapSpotHeard = 0,   // decoded this session
    TX500MapSpotCQ,          // calling CQ
    TX500MapSpotWorked,      // heard now, and already in the log
    TX500MapSpotCallingMe,   // a message addressed to the operator
    TX500MapSpotLogged       // from the logbook, not heard this session
};

@interface TX500MapSpot : NSObject
@property (nonatomic, copy) NSString *callsign;
@property (nonatomic, copy) NSString *grid;
@property (nonatomic, assign) double latitude, longitude;   // degrees; grid-square centre
@property (nonatomic, assign) TX500MapSpotKind kind;
@property (nonatomic, strong, nullable) NSNumber *snr;      // dB as received
@property (nonatomic, strong) NSDate *date;                 // last heard, or the contact's date
@property (nonatomic, copy, nullable) NSString *note;       // e.g. the band of a logged contact
@end

@interface TX500WorldMapGeometry : NSObject
// Centre of a 4- or 6-character Maidenhead locator. NO for anything else, "RR73" included
// (it is shaped like a locator but in FT8 it is a sign-off).
+ (BOOL)coordinatesForGrid:(NSString *)grid latitude:(nullable double *)latitude longitude:(nullable double *)longitude;
+ (double)distanceKmFromLatitude:(double)lat1 longitude:(double)lon1 toLatitude:(double)lat2 longitude:(double)lon2;
// The shortest path as points (x longitude, y latitude), in pieces that never jump across the
// 180° meridian, so each piece can be drawn as one line on a flat map.
+ (NSArray<NSArray<NSValue *> *> *)greatCircleFromLatitude:(double)lat1 longitude:(double)lon1
                                                toLatitude:(double)lat2 longitude:(double)lon2;
// Where the sun is overhead (within about a degree; ample for a day/night line).
+ (void)subsolarLatitude:(double *)latitude longitude:(double *)longitude forDate:(NSDate *)date;
+ (BOOL)isNightAtLatitude:(double)latitude longitude:(double)longitude date:(NSDate *)date;
@end

@interface TX500WorldLand : NSObject
+ (instancetype)sharedLand;                 // loads the bundled file on first use
+ (nullable NSString *)defaultPath;         // in the app bundle, or ../Resources beside a test binary
- (BOOL)loadFromPath:(NSString *)path error:(NSError **)error;
@property (nonatomic, readonly) NSUInteger ringCount, pointCount;
@property (nonatomic, readonly, nullable) CGPathRef path;   // x longitude, y latitude, in degrees
- (BOOL)containsLatitude:(double)latitude longitude:(double)longitude;
@end

@interface TX500WorldMapView : NSView
@property (nonatomic, copy, nullable) NSString *homeGrid;
@property (nonatomic, assign) BOOL showsGreyline, showsLogged;
@property (nonatomic, readonly) NSUInteger sessionSpotCount, loggedSpotCount;
@property (nonatomic, copy, nullable) void (^countsChanged)(void);
// Adds or refreshes a station heard this session. NO when the grid is not a locator.
- (BOOL)addSpotWithCallsign:(NSString *)callsign grid:(NSString *)grid kind:(TX500MapSpotKind)kind
                        snr:(nullable NSNumber *)snr date:(NSDate *)date;
- (void)setLoggedSpots:(NSArray<TX500MapSpot *> *)spots;   // replaces the logbook layer
- (void)clearSessionSpots;
- (nullable TX500MapSpot *)sessionSpotForCallsign:(NSString *)callsign;
- (void)resetView;
// Map position of a place, and the place under a point, in this view's coordinates.
- (NSPoint)pointForLatitude:(double)latitude longitude:(double)longitude;
- (void)latitude:(double *)latitude longitude:(double *)longitude atPoint:(NSPoint)point;
@end

@interface TX500WorldMapWindowController : NSWindowController
@property (nonatomic, readonly) TX500WorldMapView *mapView;
- (void)showMap;
@end
NS_ASSUME_NONNULL_END
