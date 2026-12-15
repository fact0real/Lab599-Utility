#import "TX500WorldMapView.h"

static const double kEarthRadiusKm = 6371.0;
static const double kMinZoom = 1.0, kMaxZoom = 64.0;
static NSString *const kMapShowLoggedKey = @"TX500_FT8MapShowLogbook";
static NSString *const kMapShowGreylineKey = @"TX500_FT8MapShowGreyline";

static inline double Radians(double degrees) { return degrees * M_PI / 180.0; }
static inline double Degrees(double radians) { return radians * 180.0 / M_PI; }
static inline double Clamp(double value, double low, double high) { return value < low ? low : (value > high ? high : value); }

@implementation TX500MapSpot
- (instancetype)init {
    if ((self = [super init])) { _callsign = @""; _grid = @""; _date = [NSDate date]; }
    return self;
}
@end

#pragma mark - Geometry

@implementation TX500WorldMapGeometry

+ (BOOL)coordinatesForGrid:(NSString *)grid latitude:(double *)latitude longitude:(double *)longitude {
    NSString *g = grid.uppercaseString;
    if ((g.length != 4 && g.length != 6) || [g isEqualToString:@"RR73"]) return NO;
    unichar c[6] = {0};
    [g getCharacters:c range:NSMakeRange(0, g.length)];
    if (c[0] < 'A' || c[0] > 'R' || c[1] < 'A' || c[1] > 'R') return NO;
    if (c[2] < '0' || c[2] > '9' || c[3] < '0' || c[3] > '9') return NO;
    double lon = (c[0] - 'A') * 20.0 - 180.0 + (c[2] - '0') * 2.0;
    double lat = (c[1] - 'A') * 10.0 - 90.0 + (c[3] - '0') * 1.0;
    if (g.length == 6) {
        if (c[4] < 'A' || c[4] > 'X' || c[5] < 'A' || c[5] > 'X') return NO;
        lon += (c[4] - 'A') * (5.0 / 60.0) + 2.5 / 60.0;
        lat += (c[5] - 'A') * (2.5 / 60.0) + 1.25 / 60.0;
    } else {
        lon += 1.0;
        lat += 0.5;
    }
    if (latitude) *latitude = lat;
    if (longitude) *longitude = lon;
    return YES;
}

+ (double)distanceKmFromLatitude:(double)lat1 longitude:(double)lon1 toLatitude:(double)lat2 longitude:(double)lon2 {
    double dLat = Radians(lat2 - lat1), dLon = Radians(lon2 - lon1);
    double a = sin(dLat / 2) * sin(dLat / 2) + cos(Radians(lat1)) * cos(Radians(lat2)) * sin(dLon / 2) * sin(dLon / 2);
    return 2.0 * kEarthRadiusKm * atan2(sqrt(a), sqrt(MAX(0.0, 1.0 - a)));
}

+ (NSArray<NSArray<NSValue *> *> *)greatCircleFromLatitude:(double)lat1 longitude:(double)lon1
                                                toLatitude:(double)lat2 longitude:(double)lon2 {
    double p1 = Radians(lat1), l1 = Radians(lon1), p2 = Radians(lat2), l2 = Radians(lon2);
    double x1 = cos(p1) * cos(l1), y1 = cos(p1) * sin(l1), z1 = sin(p1);
    double x2 = cos(p2) * cos(l2), y2 = cos(p2) * sin(l2), z2 = sin(p2);
    double angle = acos(Clamp(x1 * x2 + y1 * y2 + z1 * z2, -1.0, 1.0));
    NSMutableArray<NSArray<NSValue *> *> *pieces = [NSMutableArray array];
    NSMutableArray<NSValue *> *piece = [NSMutableArray array];
    // Same place, or exactly opposite (where every direction is the shortest): a plain line.
    if (angle < 1e-9 || sin(angle) < 1e-9) {
        [piece addObject:[NSValue valueWithPoint:NSMakePoint(lon1, lat1)]];
        [piece addObject:[NSValue valueWithPoint:NSMakePoint(lon2, lat2)]];
        return @[piece];
    }
    const NSInteger steps = 96;
    double previousLon = lon1, previousLat = lat1;
    for (NSInteger i = 0; i <= steps; i++) {
        double f = (double)i / (double)steps;
        double a = sin((1.0 - f) * angle) / sin(angle), b = sin(f * angle) / sin(angle);
        double x = a * x1 + b * x2, y = a * y1 + b * y2, z = a * z1 + b * z2;
        double lat = Degrees(atan2(z, hypot(x, y))), lon = Degrees(atan2(y, x));
        if (i > 0 && fabs(lon - previousLon) > 180.0) {
            // The path crosses the 180° meridian: end this piece on one edge, start the next on the other.
            double edge = previousLon > 0 ? 180.0 : -180.0;
            double unwrapped = lon + (previousLon > 0 ? 360.0 : -360.0);
            double span = unwrapped - previousLon;
            double t = fabs(span) > 1e-12 ? (edge - previousLon) / span : 0.0;
            double crossingLat = previousLat + t * (lat - previousLat);
            [piece addObject:[NSValue valueWithPoint:NSMakePoint(edge, crossingLat)]];
            [pieces addObject:piece];
            piece = [NSMutableArray array];
            [piece addObject:[NSValue valueWithPoint:NSMakePoint(-edge, crossingLat)]];
        }
        [piece addObject:[NSValue valueWithPoint:NSMakePoint(lon, lat)]];
        previousLon = lon; previousLat = lat;
    }
    [pieces addObject:piece];
    return pieces;
}

+ (void)subsolarLatitude:(double *)latitude longitude:(double *)longitude forDate:(NSDate *)date {
    NSCalendar *utc = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    utc.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    NSUInteger dayOfYear = [utc ordinalityOfUnit:NSCalendarUnitDay inUnit:NSCalendarUnitYear forDate:date];
    NSDateComponents *time = [utc components:NSCalendarUnitHour | NSCalendarUnitMinute | NSCalendarUnitSecond fromDate:date];
    double hours = time.hour + time.minute / 60.0 + time.second / 3600.0;
    double day = (double)dayOfYear - 1.0 + hours / 24.0;
    double declination = -23.44 * cos(2.0 * M_PI / 365.0 * (day + 10.0));
    double b = 2.0 * M_PI * (day - 81.0) / 364.0;
    double equationOfTimeMinutes = 9.87 * sin(2.0 * b) - 7.53 * cos(b) - 1.5 * sin(b);
    double lon = -15.0 * (hours - 12.0 + equationOfTimeMinutes / 60.0);
    while (lon > 180.0) lon -= 360.0;
    while (lon < -180.0) lon += 360.0;
    if (latitude) *latitude = declination;
    if (longitude) *longitude = lon;
}

+ (BOOL)isNightAtLatitude:(double)latitude longitude:(double)longitude date:(NSDate *)date {
    double sunLat = 0, sunLon = 0;
    [self subsolarLatitude:&sunLat longitude:&sunLon forDate:date];
    double cosZenith = sin(Radians(latitude)) * sin(Radians(sunLat)) +
        cos(Radians(latitude)) * cos(Radians(sunLat)) * cos(Radians(longitude - sunLon));
    return cosZenith < 0.0;
}
@end

#pragma mark - Land

@implementation TX500WorldLand {
    CGMutablePathRef _path;
    NSUInteger _ringCount, _pointCount;
}
+ (instancetype)sharedLand {
    static TX500WorldLand *shared; static dispatch_once_t once;
    dispatch_once(&once, ^{
        shared = [TX500WorldLand new];
        NSString *path = [self defaultPath];
        if (path) [shared loadFromPath:path error:nil];
    });
    return shared;
}
+ (NSString *)defaultPath {
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *bundled = [NSBundle.mainBundle pathForResource:@"WorldLand-50m" ofType:@"json"];
    if (bundled) return bundled;
    NSString *beside = [[NSBundle.mainBundle.executablePath stringByDeletingLastPathComponent]
                        stringByAppendingPathComponent:@"../Resources/WorldLand-50m.json"];
    if (beside && [files fileExistsAtPath:beside]) return beside;
    NSString *local = @"Resources/WorldLand-50m.json";
    return [files fileExistsAtPath:local] ? local : nil;
}
- (void)dealloc { if (_path) CGPathRelease(_path); }
- (NSUInteger)ringCount { return _ringCount; }
- (NSUInteger)pointCount { return _pointCount; }
- (CGPathRef)path { return _path; }
- (BOOL)loadFromPath:(NSString *)path error:(NSError **)error {
    NSData *data = [NSData dataWithContentsOfFile:path options:0 error:error];
    if (!data) return NO;
    NSDictionary *document = [NSJSONSerialization JSONObjectWithData:data options:0 error:error];
    NSArray *rings = [document isKindOfClass:NSDictionary.class] ? document[@"rings"] : nil;
    if (![rings isKindOfClass:NSArray.class]) {
        if (error && !*error) *error = [NSError errorWithDomain:@"TX500WorldLand" code:1 userInfo:@{NSLocalizedDescriptionKey: @"The map outline file has no rings."}];
        return NO;
    }
    CGMutablePathRef built = CGPathCreateMutable();
    NSUInteger ringCount = 0, pointCount = 0;
    for (NSArray *ring in rings) {
        if (![ring isKindOfClass:NSArray.class] || ring.count < 6) continue;
        for (NSUInteger i = 0; i + 1 < ring.count; i += 2) {
            CGFloat lon = (CGFloat)([ring[i] doubleValue] / 100.0), lat = (CGFloat)([ring[i + 1] doubleValue] / 100.0);
            if (i == 0) CGPathMoveToPoint(built, NULL, lon, lat);
            else CGPathAddLineToPoint(built, NULL, lon, lat);
            pointCount++;
        }
        CGPathCloseSubpath(built);
        ringCount++;
    }
    if (_path) CGPathRelease(_path);
    _path = built; _ringCount = ringCount; _pointCount = pointCount;
    return ringCount > 0;
}
- (BOOL)containsLatitude:(double)latitude longitude:(double)longitude {
    return _path && CGPathContainsPoint(_path, NULL, CGPointMake((CGFloat)longitude, (CGFloat)latitude), true);
}
@end

#pragma mark - Map view

@implementation TX500WorldMapView {
    NSMutableDictionary<NSString *, TX500MapSpot *> *_session;
    NSArray<TX500MapSpot *> *_logged;
    double _zoom, _centerLon, _centerLat;
    NSTrackingArea *_tracking;
    TX500MapSpot *_hover, *_selected;
    NSPoint _dragLast;
    BOOL _dragged;
    NSTimer *_refreshTimer;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _session = [NSMutableDictionary dictionary];
        _logged = @[];
        _zoom = 1.0;
        _showsGreyline = YES; _showsLogged = YES;
    }
    return self;
}
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)isOpaque { return YES; }
- (NSUInteger)sessionSpotCount { return _session.count; }
- (NSUInteger)loggedSpotCount { return _logged.count; }
- (void)setHomeGrid:(NSString *)homeGrid {
    if (_homeGrid == homeGrid || [_homeGrid isEqual:homeGrid]) return;
    _homeGrid = [homeGrid copy];
    self.needsDisplay = YES;
    if (self.countsChanged) self.countsChanged(); // the window's status line names the home grid
}
- (void)setShowsGreyline:(BOOL)shows { _showsGreyline = shows; self.needsDisplay = YES; }
- (void)setShowsLogged:(BOOL)shows { _showsLogged = shows; self.needsDisplay = YES; }

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [_refreshTimer invalidate]; _refreshTimer = nil;
    if (!self.window) return;
    // Dots fade with age and the day/night line moves: redraw now and then while on screen.
    __weak typeof(self) weakSelf = self;
    _refreshTimer = [NSTimer scheduledTimerWithTimeInterval:30.0 repeats:YES block:^(NSTimer *timer) {
        (void)timer; weakSelf.needsDisplay = YES;
    }];
}
- (void)dealloc { [_refreshTimer invalidate]; }

#pragma mark Stations

- (BOOL)addSpotWithCallsign:(NSString *)callsign grid:(NSString *)grid kind:(TX500MapSpotKind)kind
                        snr:(NSNumber *)snr date:(NSDate *)date {
    double lat = 0, lon = 0;
    NSString *key = callsign.uppercaseString;
    if (!key.length || ![TX500WorldMapGeometry coordinatesForGrid:grid latitude:&lat longitude:&lon]) return NO;
    TX500MapSpot *spot = _session[key];
    if (!spot) { spot = [TX500MapSpot new]; spot.callsign = key; _session[key] = spot; }
    // A station that just called the operator keeps that colour while its other messages go by.
    BOOL keepCalling = spot.kind == TX500MapSpotCallingMe && kind != TX500MapSpotCallingMe &&
        [date timeIntervalSinceDate:spot.date] < 90.0;
    if (!keepCalling) spot.kind = kind;
    spot.grid = grid.uppercaseString; spot.latitude = lat; spot.longitude = lon;
    spot.snr = snr; spot.date = date;
    self.needsDisplay = YES;
    if (self.countsChanged) self.countsChanged();
    return YES;
}
- (void)setLoggedSpots:(NSArray<TX500MapSpot *> *)spots {
    _logged = [spots copy] ?: @[];
    if (_selected && _selected.kind == TX500MapSpotLogged) _selected = nil;
    _hover = nil;
    self.needsDisplay = YES;
    if (self.countsChanged) self.countsChanged();
}
- (void)clearSessionSpots {
    [_session removeAllObjects];
    _hover = nil; _selected = nil;
    self.needsDisplay = YES;
    if (self.countsChanged) self.countsChanged();
}
- (TX500MapSpot *)sessionSpotForCallsign:(NSString *)callsign { return _session[callsign.uppercaseString]; }

#pragma mark Projection

- (double)scale {
    NSSize size = self.bounds.size;
    return MAX(0.01, _zoom * MIN(size.width / 360.0, size.height / 180.0));
}
- (void)clampCenter {
    NSSize size = self.bounds.size; double scale = [self scale];
    double halfLon = size.width / 2.0 / scale, halfLat = size.height / 2.0 / scale;
    _centerLon = halfLon >= 180.0 ? 0.0 : Clamp(_centerLon, -180.0 + halfLon, 180.0 - halfLon);
    _centerLat = halfLat >= 90.0 ? 0.0 : Clamp(_centerLat, -90.0 + halfLat, 90.0 - halfLat);
}
- (NSPoint)pointForLatitude:(double)latitude longitude:(double)longitude {
    NSSize size = self.bounds.size; double scale = [self scale];
    return NSMakePoint(size.width / 2.0 + (longitude - _centerLon) * scale, size.height / 2.0 + (latitude - _centerLat) * scale);
}
- (void)latitude:(double *)latitude longitude:(double *)longitude atPoint:(NSPoint)point {
    NSSize size = self.bounds.size; double scale = [self scale];
    if (longitude) *longitude = _centerLon + (point.x - size.width / 2.0) / scale;
    if (latitude) *latitude = _centerLat + (point.y - size.height / 2.0) / scale;
}
- (void)zoomBy:(double)factor atPoint:(NSPoint)point {
    double lat = 0, lon = 0;
    [self latitude:&lat longitude:&lon atPoint:point];
    _zoom = Clamp(_zoom * factor, kMinZoom, kMaxZoom);
    NSSize size = self.bounds.size; double scale = [self scale];
    _centerLon = lon - (point.x - size.width / 2.0) / scale;
    _centerLat = lat - (point.y - size.height / 2.0) / scale;
    [self clampCenter];
    self.needsDisplay = YES;
}
- (void)resetView { _zoom = 1.0; _centerLon = 0; _centerLat = 0; self.needsDisplay = YES; }
- (void)setFrameSize:(NSSize)newSize { [super setFrameSize:newSize]; [self clampCenter]; self.needsDisplay = YES; }

#pragma mark Drawing

// The map follows the system appearance: a light chart in light mode, a dim one in dark mode.
- (BOOL)isDark {
    NSAppearanceName match = [self.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
    return [match isEqualToString:NSAppearanceNameDarkAqua];
}
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; self.needsDisplay = YES; }
- (NSColor *)inkWithAlpha:(CGFloat)alpha {
    return [self isDark] ? [NSColor colorWithSRGBRed:1 green:1 blue:1 alpha:alpha] : [NSColor colorWithSRGBRed:0.05 green:0.08 blue:0.15 alpha:alpha];
}

- (NSColor *)colorForKind:(TX500MapSpotKind)kind {
    switch (kind) {
        case TX500MapSpotCQ: return [self isDark] ? [NSColor colorWithSRGBRed:0.30 green:0.90 blue:0.45 alpha:1.0] : [NSColor colorWithSRGBRed:0.10 green:0.65 blue:0.25 alpha:1.0];
        case TX500MapSpotCallingMe: return [NSColor colorWithSRGBRed:1.00 green:0.35 blue:0.30 alpha:1.0];
        case TX500MapSpotWorked: return [self isDark] ? [NSColor colorWithSRGBRed:0.40 green:0.70 blue:1.00 alpha:1.0] : [NSColor colorWithSRGBRed:0.10 green:0.45 blue:0.90 alpha:1.0];
        case TX500MapSpotLogged: return [self isDark] ? [NSColor colorWithSRGBRed:0.62 green:0.70 blue:0.95 alpha:1.0] : [NSColor colorWithSRGBRed:0.25 green:0.33 blue:0.70 alpha:1.0];
        case TX500MapSpotHeard: break;
    }
    return [self isDark] ? [NSColor colorWithSRGBRed:1.00 green:0.80 blue:0.25 alpha:1.0] : [NSColor colorWithSRGBRed:0.95 green:0.60 blue:0.05 alpha:1.0];
}
- (NSString *)nameForKind:(TX500MapSpotKind)kind {
    switch (kind) {
        case TX500MapSpotCQ: return @"Calling CQ";
        case TX500MapSpotCallingMe: return @"Calling you";
        case TX500MapSpotWorked: return @"Worked before";
        case TX500MapSpotLogged: return @"In the logbook";
        case TX500MapSpotHeard: break;
    }
    return @"Heard";
}
- (BOOL)homeLatitude:(double *)latitude longitude:(double *)longitude {
    return self.homeGrid.length && [TX500WorldMapGeometry coordinatesForGrid:self.homeGrid latitude:latitude longitude:longitude];
}
- (void)strokePathToSpot:(TX500MapSpot *)spot color:(NSColor *)color {
    double homeLat = 0, homeLon = 0;
    if (![self homeLatitude:&homeLat longitude:&homeLon]) return;
    [color setStroke];
    for (NSArray<NSValue *> *piece in [TX500WorldMapGeometry greatCircleFromLatitude:homeLat longitude:homeLon toLatitude:spot.latitude longitude:spot.longitude]) {
        NSBezierPath *line = [NSBezierPath bezierPath];
        line.lineWidth = 1.3;
        BOOL first = YES;
        for (NSValue *value in piece) {
            NSPoint place = value.pointValue;
            NSPoint p = [self pointForLatitude:place.y longitude:place.x];
            if (first) { [line moveToPoint:p]; first = NO; } else [line lineToPoint:p];
        }
        [line stroke];
    }
}
- (void)drawGreylineAt:(NSDate *)now {
    double sunLat = 0, sunLon = 0;
    [TX500WorldMapGeometry subsolarLatitude:&sunLat longitude:&sunLon forDate:now];
    // At an equinox the line runs pole to pole; nudge the sun off the equator so tan() stays finite.
    if (fabs(sunLat) < 0.05) sunLat = sunLat < 0 ? -0.05 : 0.05;
    double scale = [self scale];
    double step = Clamp(3.0 / scale, 0.25, 2.0);
    NSBezierPath *night = [NSBezierPath bezierPath];
    BOOL first = YES;
    for (double lon = -180.0; lon <= 180.0 + 1e-6; lon += step) {
        double lat = Degrees(atan(-cos(Radians(lon - sunLon)) / tan(Radians(sunLat))));
        NSPoint p = [self pointForLatitude:lat longitude:lon];
        if (first) { [night moveToPoint:p]; first = NO; } else [night lineToPoint:p];
    }
    // Close the shape over whichever pole is dark.
    double darkPole = sunLat > 0 ? -90.0 : 90.0;
    [night lineToPoint:[self pointForLatitude:darkPole longitude:180.0]];
    [night lineToPoint:[self pointForLatitude:darkPole longitude:-180.0]];
    [night closePath];
    [[NSColor colorWithSRGBRed:0 green:0.02 blue:0.10 alpha:[self isDark] ? 0.30 : 0.20] setFill];
    [night fill];
}
- (NSString *)ageText:(NSDate *)date now:(NSDate *)now {
    NSTimeInterval age = [now timeIntervalSinceDate:date];
    if (age < 45) return @"just now";
    if (age < 3600) return [NSString stringWithFormat:@"%ld min ago", (long)lround(age / 60.0)];
    if (age < 86400) return [NSString stringWithFormat:@"%ld h ago", (long)lround(age / 3600.0)];
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.dateFormat = @"yyyy-MM-dd";
    formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    return [formatter stringFromDate:date];
}
- (NSString *)labelForSpot:(TX500MapSpot *)spot now:(NSDate *)now {
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithObjects:spot.callsign, spot.grid, nil];
    double homeLat = 0, homeLon = 0;
    if ([self homeLatitude:&homeLat longitude:&homeLon]) {
        double km = [TX500WorldMapGeometry distanceKmFromLatitude:homeLat longitude:homeLon toLatitude:spot.latitude longitude:spot.longitude];
        NSNumberFormatter *number = [NSNumberFormatter new];
        number.numberStyle = NSNumberFormatterDecimalStyle; number.maximumFractionDigits = 0;
        [parts addObject:[NSString stringWithFormat:@"%@ km", [number stringFromNumber:@(km)] ?: @"?"]];
    }
    if (spot.snr) [parts addObject:[NSString stringWithFormat:@"%+ld dB", (long)spot.snr.integerValue]];
    [parts addObject:[self nameForKind:spot.kind]];
    if (spot.note.length) [parts addObject:spot.note];
    [parts addObject:[self ageText:spot.date now:now]];
    return [parts componentsJoinedByString:@"  ·  "];
}
- (void)drawLabel:(NSString *)text near:(NSPoint)point {
    NSDictionary *attributes = @{NSFontAttributeName: [NSFont systemFontOfSize:11 weight:NSFontWeightMedium],
                                 NSForegroundColorAttributeName: NSColor.whiteColor};
    NSSize size = [text sizeWithAttributes:attributes];
    NSRect box = NSMakeRect(point.x + 10, point.y + 8, size.width + 12, size.height + 6);
    NSRect bounds = self.bounds;
    if (NSMaxX(box) > NSMaxX(bounds) - 4) box.origin.x = point.x - 10 - box.size.width;
    if (NSMinX(box) < 4) box.origin.x = 4;
    if (NSMaxY(box) > NSMaxY(bounds) - 4) box.origin.y = point.y - 8 - box.size.height;
    [[NSColor colorWithSRGBRed:0 green:0 blue:0 alpha:0.78] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:box xRadius:4 yRadius:4] fill];
    [text drawAtPoint:NSMakePoint(box.origin.x + 6, box.origin.y + 3) withAttributes:attributes];
}
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect bounds = self.bounds;
    double scale = [self scale];
    NSDate *now = [NSDate date];
    BOOL dark = [self isDark];
    [(dark ? [NSColor colorWithSRGBRed:0.07 green:0.10 blue:0.16 alpha:1.0] : [NSColor colorWithSRGBRed:0.80 green:0.83 blue:0.87 alpha:1.0]) setFill];
    NSRectFill(bounds);
    NSPoint southWest = [self pointForLatitude:-90 longitude:-180], northEast = [self pointForLatitude:90 longitude:180];
    NSRect world = NSMakeRect(southWest.x, southWest.y, northEast.x - southWest.x, northEast.y - southWest.y);
    [(dark ? [NSColor colorWithSRGBRed:0.14 green:0.26 blue:0.42 alpha:1.0] : [NSColor colorWithSRGBRed:0.70 green:0.84 blue:0.95 alpha:1.0]) setFill];
    NSRectFill(NSIntersectionRect(world, bounds));

    CGContextRef context = NSGraphicsContext.currentContext.CGContext;
    CGContextSaveGState(context);
    CGContextClipToRect(context, NSRectToCGRect(NSIntersectionRect(world, bounds)));

    CGPathRef land = TX500WorldLand.sharedLand.path;
    if (land) {
        CGContextSaveGState(context);
        CGContextTranslateCTM(context, (CGFloat)(bounds.size.width / 2.0 - _centerLon * scale), (CGFloat)(bounds.size.height / 2.0 - _centerLat * scale));
        CGContextScaleCTM(context, (CGFloat)scale, (CGFloat)scale);
        CGContextAddPath(context, land);
        NSColor *landColor = dark ? [NSColor colorWithSRGBRed:0.38 green:0.50 blue:0.40 alpha:1.0] : [NSColor colorWithSRGBRed:0.95 green:0.93 blue:0.86 alpha:1.0];
        CGContextSetFillColorWithColor(context, landColor.CGColor);
        CGContextEOFillPath(context);
        CGContextRestoreGState(context);
    }

    // Maidenhead fields: 20° by 10°.
    [[self inkWithAlpha:dark ? 0.10 : 0.13] setStroke];
    NSBezierPath *grid = [NSBezierPath bezierPath];
    grid.lineWidth = 0.5;
    for (NSInteger lon = -180; lon <= 180; lon += 20) {
        [grid moveToPoint:[self pointForLatitude:-90 longitude:lon]];
        [grid lineToPoint:[self pointForLatitude:90 longitude:lon]];
    }
    for (NSInteger lat = -90; lat <= 90; lat += 10) {
        [grid moveToPoint:[self pointForLatitude:lat longitude:-180]];
        [grid lineToPoint:[self pointForLatitude:lat longitude:180]];
    }
    [grid stroke];
    if (scale * 20.0 >= 70.0) {
        NSDictionary *fieldAttributes = @{NSFontAttributeName: [NSFont monospacedSystemFontOfSize:10 weight:NSFontWeightRegular],
                                          NSForegroundColorAttributeName: [self inkWithAlpha:0.32]};
        for (NSInteger i = 0; i < 18; i++) for (NSInteger j = 0; j < 18; j++) {
            NSPoint corner = [self pointForLatitude:-90 + j * 10 longitude:-180 + i * 20];
            if (corner.x > NSMaxX(bounds) || corner.y > NSMaxY(bounds) || corner.x + scale * 20 < 0 || corner.y + scale * 10 < 0) continue;
            NSString *field = [NSString stringWithFormat:@"%c%c", (char)('A' + i), (char)('A' + j)];
            [field drawAtPoint:NSMakePoint(corner.x + 3, corner.y + 2) withAttributes:fieldAttributes];
        }
    }

    if (self.showsGreyline) [self drawGreylineAt:now];

    // Paths first, so the dots sit on top of them.
    for (TX500MapSpot *spot in _session.allValues)
        if (spot.kind == TX500MapSpotCallingMe && spot != _selected)
            [self strokePathToSpot:spot color:[[self colorForKind:spot.kind] colorWithAlphaComponent:0.75]];
    if (_selected) [self strokePathToSpot:_selected color:[self inkWithAlpha:0.85]];

    if (self.showsLogged) {
        NSColor *loggedColor = [[self colorForKind:TX500MapSpotLogged] colorWithAlphaComponent:0.75];
        [loggedColor setFill];
        for (TX500MapSpot *spot in _logged) {
            if (_session[spot.callsign]) continue; // heard now: the live dot says more
            NSPoint p = [self pointForLatitude:spot.latitude longitude:spot.longitude];
            if (!NSPointInRect(p, NSInsetRect(bounds, -4, -4))) continue;
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(p.x - 2.5, p.y - 2.5, 5, 5)] fill];
        }
    }
    NSArray<TX500MapSpot *> *ordered = [_session.allValues sortedArrayUsingComparator:^NSComparisonResult(TX500MapSpot *a, TX500MapSpot *b) {
        if (a.kind != b.kind) return a.kind < b.kind ? NSOrderedAscending : NSOrderedDescending;
        return [a.date compare:b.date];
    }];
    for (TX500MapSpot *spot in ordered) {
        NSPoint p = [self pointForLatitude:spot.latitude longitude:spot.longitude];
        if (!NSPointInRect(p, NSInsetRect(bounds, -6, -6))) continue;
        NSTimeInterval age = [now timeIntervalSinceDate:spot.date];
        double alpha = age < 120 ? 1.0 : MAX(0.35, 1.0 - (age - 120.0) / 1800.0 * 0.65);
        NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(p.x - 4, p.y - 4, 8, 8)];
        [[[self colorForKind:spot.kind] colorWithAlphaComponent:alpha] setFill];
        [dot fill];
        [[NSColor colorWithSRGBRed:0 green:0 blue:0 alpha:(dark ? 0.6 : 0.8) * alpha] setStroke];
        dot.lineWidth = 1.0;
        [dot stroke];
    }
    double homeLat = 0, homeLon = 0;
    if ([self homeLatitude:&homeLat longitude:&homeLon]) {
        NSPoint p = [self pointForLatitude:homeLat longitude:homeLon];
        NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(p.x - 6, p.y - 6, 12, 12)];
        // A two-tone ring reads on land, water, day and night alike.
        ring.lineWidth = 4.0;
        [[NSColor colorWithSRGBRed:0 green:0 blue:0 alpha:0.55] setStroke];
        [ring stroke];
        ring.lineWidth = 2.0;
        [NSColor.whiteColor setStroke];
        [ring stroke];
        [NSColor.whiteColor setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(p.x - 2, p.y - 2, 4, 4)] fill];
    }
    CGContextRestoreGState(context);

    TX500MapSpot *labelled = _hover ?: _selected;
    if (labelled) [self drawLabel:[self labelForSpot:labelled now:now] near:[self pointForLatitude:labelled.latitude longitude:labelled.longitude]];

    // Legend, bottom left.
    NSDictionary *legendAttributes = @{NSFontAttributeName: [NSFont systemFontOfSize:10],
                                       NSForegroundColorAttributeName: [self inkWithAlpha:0.85]};
    NSArray<NSNumber *> *kinds = @[@(TX500MapSpotCQ), @(TX500MapSpotHeard), @(TX500MapSpotCallingMe), @(TX500MapSpotWorked), @(TX500MapSpotLogged)];
    CGFloat x = 10, y = 8;
    for (NSNumber *kind in kinds) {
        TX500MapSpotKind value = (TX500MapSpotKind)kind.integerValue;
        if (value == TX500MapSpotLogged && !self.showsLogged) continue;
        [[self colorForKind:value] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x, y + 2, 7, 7)] fill];
        NSString *name = [self nameForKind:value];
        [name drawAtPoint:NSMakePoint(x + 11, y - 1) withAttributes:legendAttributes];
        x += 11 + [name sizeWithAttributes:legendAttributes].width + 14;
    }
}

#pragma mark Mouse

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
        owner:self userInfo:nil];
    [self addTrackingArea:_tracking];
}
- (TX500MapSpot *)spotNearPoint:(NSPoint)point {
    TX500MapSpot *best = nil; double bestDistance = 9.0;
    NSMutableArray<TX500MapSpot *> *candidates = [_session.allValues mutableCopy];
    if (self.showsLogged) for (TX500MapSpot *spot in _logged) if (!_session[spot.callsign]) [candidates addObject:spot];
    for (TX500MapSpot *spot in candidates) {
        NSPoint p = [self pointForLatitude:spot.latitude longitude:spot.longitude];
        double distance = hypot(p.x - point.x, p.y - point.y);
        // Several stations share a grid square: prefer a live one over a logbook entry.
        if (distance < bestDistance || (best && distance == bestDistance && best.kind == TX500MapSpotLogged)) { best = spot; bestDistance = distance; }
    }
    return best;
}
- (void)mouseMoved:(NSEvent *)event {
    TX500MapSpot *spot = [self spotNearPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    if (spot != _hover) { _hover = spot; self.needsDisplay = YES; }
}
- (void)mouseExited:(NSEvent *)event { (void)event; if (_hover) { _hover = nil; self.needsDisplay = YES; } }
- (void)mouseDown:(NSEvent *)event {
    _dragLast = [self convertPoint:event.locationInWindow fromView:nil];
    _dragged = NO;
}
- (void)mouseDragged:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    double scale = [self scale];
    if (hypot(p.x - _dragLast.x, p.y - _dragLast.y) < 2.0 && !_dragged) return;
    _centerLon -= (p.x - _dragLast.x) / scale;
    _centerLat -= (p.y - _dragLast.y) / scale;
    _dragLast = p; _dragged = YES;
    [self clampCenter];
    self.needsDisplay = YES;
}
- (void)mouseUp:(NSEvent *)event {
    if (_dragged) return;
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (event.clickCount >= 2) { [self zoomBy:2.0 atPoint:p]; return; }
    _selected = [self spotNearPoint:p];
    self.needsDisplay = YES;
}
- (void)scrollWheel:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (event.hasPreciseScrollingDeltas) {
        // Trackpad: two fingers move the map, a pinch zooms it.
        double scale = [self scale];
        _centerLon -= event.scrollingDeltaX / scale;
        _centerLat += event.scrollingDeltaY / scale;
        [self clampCenter];
        self.needsDisplay = YES;
    } else {
        [self zoomBy:event.scrollingDeltaY > 0 ? 1.25 : 0.8 atPoint:p];
    }
}
- (void)magnifyWithEvent:(NSEvent *)event {
    [self zoomBy:1.0 + event.magnification atPoint:[self convertPoint:event.locationInWindow fromView:nil]];
}
@end

#pragma mark - Window

@implementation TX500WorldMapWindowController {
    TX500WorldMapView *_mapView;
    NSTextField *_infoLabel;
    NSButton *_loggedCheckbox, *_greylineCheckbox;
}
- (instancetype)init {
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 960, 540)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
        backing:NSBackingStoreBuffered defer:YES];
    if ((self = [self initWithWindow:window])) {
        window.title = @"FT8 Map";
        window.releasedWhenClosed = NO;
        window.minSize = NSMakeSize(520, 320);
        [window center];
        [window setFrameAutosaveName:@"TX500.FT8.MapWindow"];

        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        _mapView = [[TX500WorldMapView alloc] initWithFrame:NSMakeRect(0, 0, 960, 508)];
        _mapView.translatesAutoresizingMaskIntoConstraints = NO;
        _mapView.showsLogged = [defaults objectForKey:kMapShowLoggedKey] ? [defaults boolForKey:kMapShowLoggedKey] : YES;
        _mapView.showsGreyline = [defaults objectForKey:kMapShowGreylineKey] ? [defaults boolForKey:kMapShowGreylineKey] : YES;
        __weak typeof(self) weakSelf = self;
        _mapView.countsChanged = ^{ [weakSelf refreshInfo]; };

        _infoLabel = [NSTextField labelWithString:@""];
        _infoLabel.font = [NSFont systemFontOfSize:11];
        _infoLabel.textColor = NSColor.secondaryLabelColor;
        _infoLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_infoLabel setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        _loggedCheckbox = [NSButton checkboxWithTitle:@"Logbook contacts" target:self action:@selector(optionChanged:)];
        _loggedCheckbox.state = _mapView.showsLogged ? NSControlStateValueOn : NSControlStateValueOff;
        _greylineCheckbox = [NSButton checkboxWithTitle:@"Day and night" target:self action:@selector(optionChanged:)];
        _greylineCheckbox.state = _mapView.showsGreyline ? NSControlStateValueOn : NSControlStateValueOff;
        NSButton *reset = [NSButton buttonWithTitle:@"Whole World" target:self action:@selector(resetView:)];
        NSButton *clear = [NSButton buttonWithTitle:@"Clear Heard" target:self action:@selector(clearHeard:)];
        for (NSButton *button in @[_loggedCheckbox, _greylineCheckbox, reset, clear]) button.controlSize = NSControlSizeSmall;
        for (NSButton *button in @[reset, clear]) button.bezelStyle = NSBezelStyleRounded;
        NSView *spacer = [NSView new];
        [spacer setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
        NSStackView *bar = [NSStackView stackViewWithViews:@[_infoLabel, spacer, _loggedCheckbox, _greylineCheckbox, reset, clear]];
        bar.orientation = NSUserInterfaceLayoutOrientationHorizontal;
        bar.spacing = 12;
        bar.translatesAutoresizingMaskIntoConstraints = NO;

        NSView *content = [NSView new];
        [content addSubview:_mapView];
        [content addSubview:bar];
        [NSLayoutConstraint activateConstraints:@[
            [_mapView.topAnchor constraintEqualToAnchor:content.topAnchor],
            [_mapView.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
            [_mapView.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
            [bar.topAnchor constraintEqualToAnchor:_mapView.bottomAnchor constant:6],
            [bar.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:10],
            [bar.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-10],
            [bar.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-6]]];
        window.contentView = content;
        [self refreshInfo];
    }
    return self;
}
- (TX500WorldMapView *)mapView { return _mapView; }
- (void)refreshInfo {
    NSUInteger heard = _mapView.sessionSpotCount, logged = _mapView.loggedSpotCount;
    NSString *outline = TX500WorldLand.sharedLand.ringCount ? @"" : @"  ·  map outline file missing";
    NSString *grid = _mapView.homeGrid ?: @"";
    NSString *home = !grid.length ? @"Your grid is not set" :
        [TX500WorldMapGeometry coordinatesForGrid:grid latitude:NULL longitude:NULL] ? [@"You: " stringByAppendingString:grid.uppercaseString] :
        [NSString stringWithFormat:@"\"%@\" is not a grid locator", grid];
    _infoLabel.stringValue = [NSString stringWithFormat:@"%@  ·  %lu station%@ heard  ·  %lu logbook contact%@%@",
                              home, (unsigned long)heard, heard == 1 ? @"" : @"s", (unsigned long)logged, logged == 1 ? @"" : @"s", outline];
}
- (void)optionChanged:(id)sender {
    (void)sender;
    _mapView.showsLogged = _loggedCheckbox.state == NSControlStateValueOn;
    _mapView.showsGreyline = _greylineCheckbox.state == NSControlStateValueOn;
    [NSUserDefaults.standardUserDefaults setBool:_mapView.showsLogged forKey:kMapShowLoggedKey];
    [NSUserDefaults.standardUserDefaults setBool:_mapView.showsGreyline forKey:kMapShowGreylineKey];
}
- (void)resetView:(id)sender { (void)sender; [_mapView resetView]; }
- (void)clearHeard:(id)sender { (void)sender; [_mapView clearSessionSpots]; }
- (void)showMap {
    [self refreshInfo];
    [self.window makeKeyAndOrderFront:nil];
}
@end
