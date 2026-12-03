#import <Cocoa/Cocoa.h>

int main(int argc, const char * argv[]) {
    @autoreleasepool {
        NSString *urlString = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"BenchTargetURL"];
        if (![urlString isKindOfClass:[NSString class]] || urlString.length == 0) {
            urlString = @"bench-preview://launchpad";
        }
        NSURL *url = [NSURL URLWithString:urlString];
        if (url) {
            [[NSWorkspace sharedWorkspace] openURL:url];
        }
    }
    return 0;
}
