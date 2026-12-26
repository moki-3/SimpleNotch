// Since macOS 15.4 the private MediaRemote framework only answers processes signed
// by Apple. This library is therefore loaded into /usr/bin/perl (see NowPlayingService.swift),
// where it writes the now playing state to stdout as one JSON object per line and
// executes the commands "toggle", "next" and "previous" it reads from stdin.

#import <Foundation/Foundation.h>
#import <dlfcn.h>

typedef void (*RegisterFunction)(dispatch_queue_t);
typedef void (*GetInfoFunction)(dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*GetIsPlayingFunction)(dispatch_queue_t, void (^)(Boolean));
typedef void (*GetPIDFunction)(dispatch_queue_t, void (^)(int));
typedef void (*GetClientFunction)(dispatch_queue_t, void (^)(id));
typedef CFStringRef (*GetClientStringFunction)(id);
typedef Boolean (*SendCommandFunction)(int, CFDictionaryRef);

static GetInfoFunction getInfo;
static GetIsPlayingFunction getIsPlaying;
static GetPIDFunction getPID;
static SendCommandFunction sendCommand;
// Optional: without these only the process identifier is known.
static GetClientFunction getClient;
static GetClientStringFunction getBundleIdentifier;
static GetClientStringFunction getParentBundleIdentifier;

static NSData *lastLine;

/// The app the user knows. Browsers play sound in helper processes, whose parent is the browser.
static NSString *sourceApp(id client) {
    if (client == nil) return nil;
    NSString *parent = getParentBundleIdentifier ? (__bridge NSString *)getParentBundleIdentifier(client) : nil;
    if (parent.length > 0) return parent;
    return getBundleIdentifier ? (__bridge NSString *)getBundleIdentifier(client) : nil;
}

static void emit(NSDictionary *info, BOOL playing, int pid, NSString *app) {
    NSMutableDictionary *payload = [@{ @"playing": @(playing), @"pid": @(pid) } mutableCopy];
    NSString *title = info[@"kMRMediaRemoteNowPlayingInfoTitle"];
    NSString *artist = info[@"kMRMediaRemoteNowPlayingInfoArtist"];
    NSData *artwork = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
    if (app.length > 0) payload[@"app"] = app;
    if ([title isKindOfClass:NSString.class]) payload[@"title"] = title;
    if ([artist isKindOfClass:NSString.class]) payload[@"artist"] = artist;
    if ([artwork isKindOfClass:NSData.class] && artwork.length > 0) {
        payload[@"artwork"] = [artwork base64EncodedStringWithOptions:0];
    }

    NSMutableData *line = [[NSJSONSerialization dataWithJSONObject:payload
                                                           options:NSJSONWritingSortedKeys
                                                             error:nil] mutableCopy];
    if (line == nil || [line isEqualToData:lastLine]) return;
    lastLine = [line copy];
    [line appendBytes:"\n" length:1];
    fwrite(line.bytes, 1, line.length, stdout);
    fflush(stdout);
}

static void fetch(void) {
    dispatch_queue_t queue = dispatch_get_main_queue();
    getInfo(queue, ^(CFDictionaryRef rawInfo) {
        NSDictionary *info = [(__bridge NSDictionary *)rawInfo copy];
        getIsPlaying(queue, ^(Boolean playing) {
            getPID(queue, ^(int pid) {
                if (getClient == NULL) {
                    emit(info, playing, pid, nil);
                    return;
                }
                getClient(queue, ^(id client) {
                    emit(info, playing, pid, sourceApp(client));
                });
            });
        });
    });
}

static void fetchAfter(int64_t milliseconds) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, milliseconds * (int64_t)NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{ fetch(); });
}

static void handleCommand(NSString *command) {
    NSDictionary<NSString *, NSNumber *> *codes = @{ @"toggle": @2, @"next": @4, @"previous": @5 };
    NSNumber *code = codes[command];
    if (code != nil) sendCommand(code.intValue, NULL);
}

static void listenForCommands(void) {
    [NSThread detachNewThreadWithBlock:^{
        char buffer[64];
        while (fgets(buffer, sizeof buffer, stdin) != NULL) {
            NSString *command = [@(buffer) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            dispatch_async(dispatch_get_main_queue(), ^{ handleCommand(command); });
        }
        // The app is gone, so this helper must not linger.
        _exit(0);
    }];
}

__attribute__((visibility("default"))) void simplenotch_run(void) {
    @autoreleasepool {
        void *mediaRemote = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        if (mediaRemote == NULL) _exit(2);

        RegisterFunction registerForNotifications = (RegisterFunction)dlsym(mediaRemote, "MRMediaRemoteRegisterForNowPlayingNotifications");
        getInfo = (GetInfoFunction)dlsym(mediaRemote, "MRMediaRemoteGetNowPlayingInfo");
        getIsPlaying = (GetIsPlayingFunction)dlsym(mediaRemote, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
        getPID = (GetPIDFunction)dlsym(mediaRemote, "MRMediaRemoteGetNowPlayingApplicationPID");
        sendCommand = (SendCommandFunction)dlsym(mediaRemote, "MRMediaRemoteSendCommand");
        getClient = (GetClientFunction)dlsym(mediaRemote, "MRMediaRemoteGetNowPlayingClient");
        getBundleIdentifier = (GetClientStringFunction)dlsym(mediaRemote, "MRNowPlayingClientGetBundleIdentifier");
        getParentBundleIdentifier = (GetClientStringFunction)dlsym(mediaRemote, "MRNowPlayingClientGetParentAppBundleIdentifier");
        if (!registerForNotifications || !getInfo || !getIsPlaying || !getPID || !sendCommand) _exit(3);

        for (NSString *name in @[
            @"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
            @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
            @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
        ]) {
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
                // Players update title, artwork and play state one after another,
                // so look again shortly after. Unchanged states are not written.
                fetchAfter(50);
                fetchAfter(600);
            }];
        }
        registerForNotifications(dispatch_get_main_queue());
        listenForCommands();
        fetchAfter(0);
    }
    CFRunLoopRun();
}
