// Task 3.1 readback tool, independent of the harness process. Never reads markers or the manifest.
//
//   pbread [--name PBNAME] OUT.png     read the pasteboard's image (public.png, else TIFF) and save it as OUT.png;
//                                      prints one line: changeCount, types, image size. Exit 3 if it holds no image.
//                                      Without --name: the general pasteboard of the login it runs in.
//   pbread --count [--name PBNAME]     print the change count only
//   pbread --file IN.png               reopen a saved file from disk with ImageIO and print its size and SHA-256
//   pbread --crop X Y W H IN OUT.png   crop a screenshot (pixels, origin top-left) to the picture, no scaling
#import <AppKit/AppKit.h>
#import <CommonCrypto/CommonDigest.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSString *sha256(NSData *d) {
    unsigned char h[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(d.bytes, (CC_LONG)d.length, h);
    NSMutableString *s = [NSMutableString string];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [s appendFormat:@"%02x", h[i]];
    return s;
}

static CGImageRef decode(NSData *d) {
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)d, NULL);
    if (!src) return NULL;
    CGImageRef img = CGImageSourceGetCount(src) ? CGImageSourceCreateImageAtIndex(src, 0, NULL) : NULL;
    CFRelease(src);
    return img;
}

static BOOL writePNG(CGImageRef img, NSString *path) {
    CGImageDestinationRef dst = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path],
                                                                (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
    if (!dst) return NO;
    CGImageDestinationAddImage(dst, img, NULL);
    BOOL ok = CGImageDestinationFinalize(dst);
    CFRelease(dst);
    return ok;
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        NSMutableArray<NSString *> *a = [NSMutableArray array];
        for (int i = 1; i < argc; i++) [a addObject:[NSString stringWithUTF8String:argv[i]]];
        if (a.count == 7 && [a[0] isEqualToString:@"--crop"]) {
            NSData *d = [NSData dataWithContentsOfFile:a[5]];
            CGImageRef img = d ? decode(d) : NULL;
            if (!img) { fprintf(stderr, "cannot decode %s\n", a[5].UTF8String); return 2; }
            CGRect r = CGRectMake(a[1].doubleValue, a[2].doubleValue, a[3].doubleValue, a[4].doubleValue);
            CGImageRef c = CGImageCreateWithImageInRect(img, r);
            if (!c || CGImageGetWidth(c) != (size_t)r.size.width || CGImageGetHeight(c) != (size_t)r.size.height) {
                fprintf(stderr, "crop outside the image (%zux%zu)\n", CGImageGetWidth(img), CGImageGetHeight(img));
                return 2;
            }
            BOOL ok = writePNG(c, a[6]);
            printf("crop %s %zux%zu from %zux%zu\n", ok ? "ok" : "FAILED", CGImageGetWidth(c), CGImageGetHeight(c),
                   CGImageGetWidth(img), CGImageGetHeight(img));
            CGImageRelease(c); CGImageRelease(img);
            return ok ? 0 : 2;
        }
        if (a.count == 2 && [a[0] isEqualToString:@"--file"]) {
            NSData *d = [NSData dataWithContentsOfFile:a[1]];
            CGImageRef img = d ? decode(d) : NULL;
            if (!img) { printf("file %s: NO IMAGE\n", a[1].UTF8String); return 3; }
            printf("file\t%s\t%zux%zu\tbytes=%lu\tsha256=%s\n", a[1].UTF8String, CGImageGetWidth(img), CGImageGetHeight(img),
                   (unsigned long)d.length, sha256(d).UTF8String);
            CGImageRelease(img);
            return 0;
        }
        NSString *name = nil, *out = nil;
        BOOL countOnly = NO;
        for (NSUInteger i = 0; i < a.count; i++) {
            if ([a[i] isEqualToString:@"--name"] && i + 1 < a.count) name = a[++i];
            else if ([a[i] isEqualToString:@"--count"]) countOnly = YES;
            else out = a[i];
        }
        NSPasteboard *pb = name ? [NSPasteboard pasteboardWithName:name] : [NSPasteboard generalPasteboard];
        if (countOnly) { printf("changeCount=%ld\n", (long)pb.changeCount); return 0; }
        if (!out) { fprintf(stderr, "usage: pbread [--name N] OUT.png | --count | --file IN | --crop X Y W H IN OUT\n"); return 2; }
        NSString *types = [[pb.types ?: @[] valueForKey:@"description"] componentsJoinedByString:@","];
        NSData *d = [pb dataForType:NSPasteboardTypePNG];
        NSString *src = @"public.png";
        if (!d) { d = [pb dataForType:NSPasteboardTypeTIFF]; src = @"public.tiff"; }
        CGImageRef img = d ? decode(d) : NULL;
        if (!img) {
            printf("pasteboard\t%s\tchangeCount=%ld\ttypes=%s\tNO IMAGE\n", name ? name.UTF8String : "general", (long)pb.changeCount, types.UTF8String);
            return 3;
        }
        BOOL ok = writePNG(img, out);
        printf("pasteboard\t%s\tchangeCount=%ld\ttypes=%s\tsource=%s\t%zux%zu\tbytes=%lu\tsha256=%s\tsaved=%s\n",
               name ? name.UTF8String : "general", (long)pb.changeCount, types.UTF8String, src.UTF8String,
               CGImageGetWidth(img), CGImageGetHeight(img), (unsigned long)d.length, sha256(d).UTF8String, ok ? "yes" : "NO");
        CGImageRelease(img);
        return ok ? 0 : 2;
    }
}
