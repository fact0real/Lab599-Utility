#import <Cocoa/Cocoa.h>
#import "TX500WorldMapView.h"
static NSUInteger checks;
static void Check(BOOL ok, NSString *why) { checks++; if (!ok) { fprintf(stderr, "FAIL: %s\n", why.UTF8String); exit(1); } }
static BOOL Near(double a, double b, double tolerance) { return fabs(a - b) <= tolerance; }
static NSDate *UTC(NSInteger year, NSInteger month, NSInteger day, NSInteger hour) {
    NSCalendar *calendar = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    calendar.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    NSDateComponents *c = [NSDateComponents new];
    c.year = year; c.month = month; c.day = day; c.hour = hour;
    return [calendar dateFromComponents:c];
}

int main(void) {
    @autoreleasepool {
        // Maidenhead locators.
        double lat = 0, lon = 0;
        Check([TX500WorldMapGeometry coordinatesForGrid:@"FN31" latitude:&lat longitude:&lon] && Near(lat, 41.5, 1e-9) && Near(lon, -73.0, 1e-9), @"FN31 is centred on 41.5 N, 73 W");
        Check([TX500WorldMapGeometry coordinatesForGrid:@"cm87" latitude:&lat longitude:&lon] && Near(lat, 37.5, 1e-9) && Near(lon, -123.0, 1e-9), @"Lower case is accepted: CM87 is 37.5 N, 123 W");
        Check([TX500WorldMapGeometry coordinatesForGrid:@"JO62qm" latitude:&lat longitude:&lon] && Near(lat, 52.52, 0.03) && Near(lon, 13.375, 0.05), @"A six-character locator lands inside its subsquare (Berlin)");
        Check([TX500WorldMapGeometry coordinatesForGrid:@"AA00" latitude:&lat longitude:&lon] && Near(lat, -89.5, 1e-9) && Near(lon, -179.0, 1e-9), @"The first square sits at the south-west corner");
        for (NSString *bad in @[@"", @"RR73", @"73", @"FN3", @"SN31", @"FN3A", @"FN31zz", @"FN31pr7", @"-12"])
            Check(![TX500WorldMapGeometry coordinatesForGrid:bad latitude:&lat longitude:&lon], [NSString stringWithFormat:@"\"%@\" is not a locator", bad]);

        // Distances and great circles.
        Check(Near([TX500WorldMapGeometry distanceKmFromLatitude:0 longitude:0 toLatitude:0 longitude:90], 10007.5, 1.0), @"A quarter of the equator is about 10,008 km");
        Check(Near([TX500WorldMapGeometry distanceKmFromLatitude:37.5 longitude:-123 toLatitude:52.5 longitude:13.4], 9150, 120), @"San Francisco to Berlin is about 9,150 km");
        NSArray<NSArray<NSValue *> *> *equator = [TX500WorldMapGeometry greatCircleFromLatitude:0 longitude:0 toLatitude:0 longitude:90];
        NSPoint middle = equator[0][equator[0].count / 2].pointValue;
        Check(equator.count == 1 && Near(middle.x, 45, 0.01) && Near(middle.y, 0, 1e-6), @"Along the equator the path stays on the equator");
        NSArray<NSArray<NSValue *> *> *polar = [TX500WorldMapGeometry greatCircleFromLatitude:37.5 longitude:-123 toLatitude:52.5 longitude:13.4];
        double highest = -90;
        for (NSValue *v in polar[0]) highest = MAX(highest, v.pointValue.y);
        Check(polar.count == 1 && highest > 65.0, @"California to Germany goes far north of both ends");
        NSArray<NSArray<NSValue *> *> *pacific = [TX500WorldMapGeometry greatCircleFromLatitude:37.5 longitude:-123 toLatitude:35.5 longitude:139];
        Check(pacific.count == 2, @"California to Japan is drawn in two pieces, split at the 180° meridian");
        NSPoint leaving = pacific[0].lastObject.pointValue, arriving = pacific[1].firstObject.pointValue;
        Check(Near(leaving.x, -180, 1e-9) && Near(arriving.x, 180, 1e-9) && Near(leaving.y, arriving.y, 1e-9), @"The two pieces meet at the same latitude on opposite edges");
        BOOL jump = NO;
        for (NSArray<NSValue *> *piece in pacific)
            for (NSUInteger i = 1; i < piece.count; i++) if (fabs(piece[i].pointValue.x - piece[i - 1].pointValue.x) > 30) jump = YES;
        Check(!jump, @"No piece jumps across the map");
        Check([TX500WorldMapGeometry greatCircleFromLatitude:10 longitude:20 toLatitude:10 longitude:20].count == 1, @"A path to the same place is harmless");

        // Sun position and night.
        [TX500WorldMapGeometry subsolarLatitude:&lat longitude:&lon forDate:UTC(2026, 3, 20, 12)];
        Check(Near(lat, 0, 2.0) && Near(lon, 0, 4.0), @"At noon UTC on the March equinox the sun is over the equator near Greenwich");
        [TX500WorldMapGeometry subsolarLatitude:&lat longitude:&lon forDate:UTC(2026, 6, 21, 0)];
        Check(Near(lat, 23.44, 0.5) && Near(fabs(lon), 180, 4.0), @"At midnight UTC on the June solstice the sun is over the tropic near the date line");
        [TX500WorldMapGeometry subsolarLatitude:&lat longitude:&lon forDate:UTC(2026, 12, 21, 18)];
        Check(Near(lat, -23.44, 0.5) && Near(lon, -90, 4.0), @"At 18 UTC on the December solstice the sun is over the southern tropic near 90 W");
        NSDate *noon = UTC(2026, 3, 20, 12);
        Check(![TX500WorldMapGeometry isNightAtLatitude:0 longitude:0 date:noon] && [TX500WorldMapGeometry isNightAtLatitude:0 longitude:180 date:noon], @"Day under the sun, night on the far side");
        Check([TX500WorldMapGeometry isNightAtLatitude:80 longitude:0 date:UTC(2026, 12, 21, 12)] && ![TX500WorldMapGeometry isNightAtLatitude:-80 longitude:0 date:UTC(2026, 12, 21, 12)], @"In December the Arctic is dark at noon and the Antarctic is lit");

        // The bundled outline.
        TX500WorldLand *land = [TX500WorldLand new];
        NSError *error = nil;
        Check([land loadFromPath:@"Resources/WorldLand-50m.json" error:&error], [NSString stringWithFormat:@"The outline file loads (%@)", error.localizedDescription ?: @"ok"]);
        Check(land.ringCount > 1000 && land.pointCount > 40000 && land.path != NULL, @"It holds the 1:50 million land outlines");
        Check([land containsLatitude:39 longitude:-98] && [land containsLatitude:52.5 longitude:13.4] && [land containsLatitude:-25 longitude:135] && [land containsLatitude:-80 longitude:60], @"Kansas, Berlin, central Australia and Antarctica are land");
        Check(![land containsLatitude:0 longitude:-30] && ![land containsLatitude:30 longitude:-150] && ![land containsLatitude:42 longitude:51], @"The mid-Atlantic, the Pacific and the Caspian Sea are water");
        Check(![land loadFromPath:@"Resources/no-such-file.json" error:&error] && error != nil, @"A missing outline file is reported, not crashed on");

        // The view's bookkeeping and projection (no window needed).
        TX500WorldMapView *map = [[TX500WorldMapView alloc] initWithFrame:NSMakeRect(0, 0, 720, 360)];
        NSPoint centre = [map pointForLatitude:0 longitude:0];
        Check(Near(centre.x, 360, 1e-6) && Near(centre.y, 180, 1e-6), @"The whole world fits, with 0/0 in the middle");
        NSPoint corner = [map pointForLatitude:90 longitude:-180];
        Check(Near(corner.x, 0, 1e-6) && Near(corner.y, 360, 1e-6), @"North is up and west is left");
        [map latitude:&lat longitude:&lon atPoint:[map pointForLatitude:37.5 longitude:-123]];
        Check(Near(lat, 37.5, 1e-6) && Near(lon, -123, 1e-6), @"A point converts back to the same place");
        __block NSUInteger notifications = 0;
        map.countsChanged = ^{ notifications++; };
        NSDate *now = [NSDate date];
        Check([map addSpotWithCallsign:@"k1abc" grid:@"FN42" kind:TX500MapSpotCQ snr:@(-12) date:now], @"A station with a grid is added");
        Check(![map addSpotWithCallsign:@"W9XYZ" grid:@"RR73" kind:TX500MapSpotHeard snr:nil date:now] && ![map addSpotWithCallsign:@"" grid:@"FN42" kind:TX500MapSpotHeard snr:nil date:now], @"RR73 and an empty callsign are not plotted");
        Check([map addSpotWithCallsign:@"K1ABC" grid:@"FN42" kind:TX500MapSpotHeard snr:@(-9) date:now] && map.sessionSpotCount == 1, @"The same station heard again is one dot");
        TX500MapSpot *spot = [map sessionSpotForCallsign:@"K1ABC"];
        Check(spot.kind == TX500MapSpotHeard && spot.snr.integerValue == -9 && Near(spot.latitude, 42.5, 1e-9), @"Its latest message decides colour and report");
        [map addSpotWithCallsign:@"K1ABC" grid:@"FN42" kind:TX500MapSpotCallingMe snr:@(-9) date:now];
        [map addSpotWithCallsign:@"K1ABC" grid:@"FN42" kind:TX500MapSpotHeard snr:@(-9) date:[now dateByAddingTimeInterval:30]];
        Check([map sessionSpotForCallsign:@"K1ABC"].kind == TX500MapSpotCallingMe, @"A station that called the operator stays marked for a while");
        [map addSpotWithCallsign:@"K1ABC" grid:@"FN42" kind:TX500MapSpotHeard snr:@(-9) date:[now dateByAddingTimeInterval:200]];
        Check([map sessionSpotForCallsign:@"K1ABC"].kind == TX500MapSpotHeard, @"and then goes back to an ordinary dot");
        TX500MapSpot *logged = [TX500MapSpot new];
        logged.callsign = @"DL1XYZ"; logged.grid = @"JO62"; logged.kind = TX500MapSpotLogged; logged.latitude = 52.5; logged.longitude = 13.0;
        [map setLoggedSpots:@[logged]];
        Check(map.loggedSpotCount == 1 && map.sessionSpotCount == 1, @"Logbook contacts are a separate layer");
        [map clearSessionSpots];
        Check(map.sessionSpotCount == 0 && map.loggedSpotCount == 1 && notifications >= 5, @"Clearing heard stations leaves the logbook layer and tells the window");

        // Drawing off screen must not throw with every layer on.
        map.homeGrid = @"CM87";
        [map addSpotWithCallsign:@"JA1ABC" grid:@"PM95" kind:TX500MapSpotCallingMe snr:@(-15) date:now];
        NSBitmapImageRep *bitmap = [map bitmapImageRepForCachingDisplayInRect:map.bounds];
        [map cacheDisplayInRect:map.bounds toBitmapImageRep:bitmap];
        Check(bitmap.pixelsWide > 0, @"The map draws off screen");

        printf("PASS: world map (%lu checks)\n", (unsigned long)checks);
    }
    return 0;
}
