// Render the six StemPlay mixer colors at each macOS icon size.
#import <AppKit/AppKit.h>

static NSColor *rgb(unsigned hex) {
    return [NSColor colorWithSRGBRed:(hex >> 16) / 255.0 green:((hex >> 8) & 255) / 255.0
                                blue:(hex & 255) / 255.0 alpha:1];
}

static void draw(void) {
    NSBezierPath *tile = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(100, 100, 824, 824)
                                                         xRadius:188 yRadius:188];
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow = [NSShadow new];
    shadow.shadowColor = [NSColor colorWithWhite:0 alpha:0.32];
    shadow.shadowBlurRadius = 18;
    shadow.shadowOffset = NSMakeSize(0, -10);
    [shadow set];
    [rgb(0x15171f) setFill];
    [tile fill];
    [NSGraphicsContext restoreGraphicsState];
    [[[NSGradient alloc] initWithStartingColor:rgb(0x383c4b) endingColor:rgb(0x121421)]
        drawInBezierPath:tile angle:-90];
    [[NSColor colorWithWhite:1 alpha:0.14] setStroke];
    tile.lineWidth = 4;
    [tile stroke];
    unsigned colors[] = {0x689bf4, 0x70ce9e, 0xb88aef, 0x33d5e2, 0xff6688, 0xffbf60};
    CGFloat heights[] = {194, 414, 592, 462, 326, 172};
    NSBezierPath *bars = [NSBezierPath bezierPath];
    for (int i = 0; i < 6; i++) {
        CGFloat h = heights[i];
        NSRect rect = NSMakeRect(211 + i*106, 512 - h/2, 72, h);
        NSBezierPath *bar = [NSBezierPath bezierPathWithRoundedRect:rect xRadius:36 yRadius:36];
        NSColor *base = rgb(colors[i]);
        [[[NSGradient alloc] initWithStartingColor:[base blendedColorWithFraction:0.26 ofColor:NSColor.whiteColor]
                                       endingColor:base] drawInBezierPath:bar angle:-90];
        [bars appendBezierPath:bar];
    }
    [bars addClip];
    NSBezierPath *play = [NSBezierPath bezierPath];
    [play moveToPoint:NSMakePoint(412, 667)];
    [play lineToPoint:NSMakePoint(670, 512)];
    [play lineToPoint:NSMakePoint(412, 357)];
    [play closePath];
    [rgb(0x212432) setFill];
    [play fill];
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 2) return 1;
        NSString *folder = [NSString stringWithUTF8String:argv[1]];
        for (int size = 16; size <= 512; size *= 2) {
            if (size == 64) continue;
            for (int scale = 1; scale <= 2; scale++) {
                int n = size * scale;
                NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                    pixelsWide:n pixelsHigh:n bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES
                    isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
                [NSGraphicsContext saveGraphicsState];
                NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
                NSAffineTransform *transform = [NSAffineTransform transform];
                [transform scaleBy:n/1024.0];
                [transform concat];
                draw();
                [NSGraphicsContext restoreGraphicsState];
                NSString *name = [NSString stringWithFormat:@"icon_%dx%d%@.png",size,size,scale==1?@"":@"@2x"];
                NSData *png = [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
                if (![png writeToFile:[folder stringByAppendingPathComponent:name] atomically:YES]) return 1;
            }
        }
    }
}
