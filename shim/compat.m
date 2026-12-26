/*
 * iOS compatibility shim for the upstream macOS arm64 Grok Build binary.
 *
 * Re-exports iOS libSystem, Security, and CoreGraphics so standard calls stay
 * native, while providing safe iOS fallbacks for macOS-only C APIs and AppKit
 * Objective-C classes referenced by optional desktop subsystems (FSEvents,
 * IOKit power management, CoreAudio / AudioUnit voice capture, CoreGraphics
 * display/HID queries, macOS trust settings / audit session APIs, and
 * NSWorkspace / NSPasteboard).
 */

#import <CoreFoundation/CoreFoundation.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#include <pthread.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

/* ---- AppKit Objective-C class stubs (NSWorkspace, NSPasteboard, etc.) ---- */

@interface OGAppKitShimBase : NSObject
@end

@implementation OGAppKitShimBase
- (NSMethodSignature *)methodSignatureForSelector:(SEL)aSelector {
    NSMethodSignature *sig = [super methodSignatureForSelector:aSelector];
    if (sig) return sig;
    return [NSMethodSignature signatureWithObjCTypes:"@@:"];
}
- (void)forwardInvocation:(NSInvocation *)anInvocation {
    id nilResult = nil;
    if (anInvocation.methodSignature.methodReturnLength >= sizeof(id)) {
        [anInvocation setReturnValue:&nilResult];
    }
}
@end

@interface NSWorkspaceOpenConfiguration : OGAppKitShimBase
+ (instancetype)configuration;
@end

@implementation NSWorkspaceOpenConfiguration
+ (instancetype)configuration {
    return [[[self alloc] init] autorelease];
}
@end

@interface NSRunningApplication : OGAppKitShimBase
+ (instancetype)currentApplication;
+ (NSArray *)runningApplicationsWithBundleIdentifier:(NSString *)bundleIdentifier;
@end

@implementation NSRunningApplication
+ (instancetype)currentApplication {
    static NSRunningApplication *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [[NSRunningApplication alloc] init]; });
    return shared;
}
+ (NSArray *)runningApplicationsWithBundleIdentifier:(NSString *)bundleIdentifier {
    (void)bundleIdentifier;
    return @[];
}
@end

@interface NSWorkspace : OGAppKitShimBase
+ (instancetype)sharedWorkspace;
- (NSURL *)URLForApplicationToOpenURL:(NSURL *)url;
- (BOOL)openURL:(NSURL *)url;
- (void)openURLs:(NSArray *)urls
    withApplicationAtURL:(NSURL *)applicationURL
           configuration:(id)configuration
       completionHandler:(void (^)(id app, NSError *error))completionHandler;
- (id)openURLs:(NSArray *)urls
    withApplicationAtURL:(NSURL *)applicationURL
                 options:(NSUInteger)options
           configuration:(NSDictionary *)configuration
                   error:(NSError **)error;
@end

@implementation NSWorkspace
+ (instancetype)sharedWorkspace {
    static NSWorkspace *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [[NSWorkspace alloc] init]; });
    return shared;
}

- (NSURL *)URLForApplicationToOpenURL:(NSURL *)url {
    (void)url;
    return nil;
}

- (BOOL)openURL:(NSURL *)url {
    (void)url;
    return NO;
}

- (void)openURLs:(NSArray *)urls
    withApplicationAtURL:(NSURL *)applicationURL
           configuration:(id)configuration
       completionHandler:(void (^)(id app, NSError *error))completionHandler {
    (void)urls;
    (void)applicationURL;
    (void)configuration;
    if (completionHandler) {
        NSError *err = [NSError errorWithDomain:@"wiki.qaq.grok.ios"
                                           code:1
                                       userInfo:@{NSLocalizedDescriptionKey: @"NSWorkspace unavailable on iOS"}];
        completionHandler(nil, err);
    }
}

- (id)openURLs:(NSArray *)urls
    withApplicationAtURL:(NSURL *)applicationURL
                 options:(NSUInteger)options
           configuration:(NSDictionary *)configuration
                   error:(NSError **)error {
    (void)urls;
    (void)applicationURL;
    (void)options;
    (void)configuration;
    if (error) {
        *error = [NSError errorWithDomain:@"wiki.qaq.grok.ios"
                                     code:1
                                 userInfo:@{NSLocalizedDescriptionKey: @"NSWorkspace unavailable on iOS"}];
    }
    return nil;
}
@end

@interface NSPasteboardItem : OGAppKitShimBase
@end

@implementation NSPasteboardItem
@end

@interface NSPasteboard : OGAppKitShimBase
+ (instancetype)generalPasteboard;
- (NSArray *)types;
- (NSInteger)clearContents;
- (BOOL)setString:(NSString *)string forType:(NSString *)dataType;
- (NSString *)stringForType:(NSString *)dataType;
- (BOOL)setData:(NSData *)data forType:(NSString *)dataType;
- (NSData *)dataForType:(NSString *)dataType;
- (BOOL)writeObjects:(NSArray *)objects;
- (NSArray *)readObjectsForClasses:(NSArray *)classArray options:(NSDictionary *)options;
@end

@implementation NSPasteboard
+ (instancetype)generalPasteboard {
    static NSPasteboard *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [[NSPasteboard alloc] init]; });
    return shared;
}
- (NSArray *)types { return @[]; }
- (NSInteger)clearContents { return 0; }
- (BOOL)setString:(NSString *)string forType:(NSString *)dataType {
    (void)string; (void)dataType;
    return NO;
}
- (NSString *)stringForType:(NSString *)dataType {
    (void)dataType;
    return nil;
}
- (BOOL)setData:(NSData *)data forType:(NSString *)dataType {
    (void)data; (void)dataType;
    return NO;
}
- (NSData *)dataForType:(NSString *)dataType {
    (void)dataType;
    return nil;
}
- (BOOL)writeObjects:(NSArray *)objects {
    (void)objects;
    return NO;
}
- (NSArray *)readObjectsForClasses:(NSArray *)classArray options:(NSDictionary *)options {
    (void)classArray; (void)options;
    return @[];
}
@end

/* ---- libSystem interposes ---- */

static void *(*real_dlopen)(const char *, int);
static pthread_once_t dlopen_once = PTHREAD_ONCE_INIT;

static void resolve_dlopen(void) {
    real_dlopen = dlsym(RTLD_NEXT, "dlopen");
}

static bool is_shimmed_macos_framework(const char *path) {
    return strstr(path, "/CoreServices.framework/") != NULL ||
           strstr(path, "/AppKit.framework/") != NULL ||
           strstr(path, "/IOKit.framework/") != NULL ||
           strstr(path, "/CoreAudio.framework/") != NULL ||
           strstr(path, "/AudioUnit.framework/") != NULL;
}

void *dlopen(const char *path, int mode) {
    pthread_once(&dlopen_once, resolve_dlopen);
    if (!real_dlopen) return NULL;
    if (!path) return real_dlopen(NULL, mode);

    if (is_shimmed_macos_framework(path)) {
        return real_dlopen(NULL, mode);
    }

    /* Strip macOS /Versions/<X>/ segment for frameworks that exist unversioned on iOS. */
    const char *versions = strstr(path, ".framework/Versions/");
    if (versions) {
        const char *after_versions = versions + strlen(".framework/Versions/");
        const char *slash = strchr(after_versions, '/');
        if (slash) {
            char rewritten[512];
            size_t prefix_len = (size_t)(versions - path) + strlen(".framework");
            size_t suffix_len = strlen(slash);
            if (prefix_len + suffix_len < sizeof(rewritten)) {
                memcpy(rewritten, path, prefix_len);
                memcpy(rewritten + prefix_len, slash, suffix_len + 1);
                void *handle = real_dlopen(rewritten, mode);
                if (handle) return handle;
            }
        }
    }

    return real_dlopen(path, mode);
}

/* ---- Security (macOS-only symbols; standard Security APIs are re-exported) ---- */

enum {
    kErrSecNoTrustSettings = -25263,
};

int32_t SecTrustSettingsCopyCertificates(uint32_t trustSettingsDomain, CFArrayRef *certArray) {
    (void)trustSettingsDomain;
    if (certArray) *certArray = NULL;
    return kErrSecNoTrustSettings;
}

int32_t SecTrustSettingsCopyTrustSettings(const void *certRef, uint32_t trustSettingsDomain,
                                          CFArrayRef *trustSettings) {
    (void)certRef;
    (void)trustSettingsDomain;
    if (trustSettings) *trustSettings = NULL;
    return kErrSecNoTrustSettings;
}

int32_t SessionGetInfo(uint32_t session, uint32_t *sessionId, uint32_t *attributes) {
    (void)session;
    if (sessionId) *sessionId = 0;
    if (attributes) *attributes = 0;
    return 0;
}

/* ---- CoreGraphics (macOS display & HID state queries) ---- */

uint32_t CGMainDisplayID(void) {
    return 0;
}

void *CGDisplayCopyDisplayMode(uint32_t display) {
    (void)display;
    return NULL;
}

double CGDisplayModeGetRefreshRate(void *mode) {
    (void)mode;
    return 60.0;
}

void CGDisplayModeRelease(void *mode) {
    (void)mode;
}

uint64_t CGEventSourceFlagsState(int32_t stateID) {
    (void)stateID;
    return 0;
}

/* ---- CoreServices / FSEvents ---- */

static char dummy_fsevent_stream;

void *FSEventStreamCreate(void *allocator, void *callback, void *context, void *paths,
                          uint64_t sinceWhen, double latency, uint32_t flags) {
    (void)allocator;
    (void)callback;
    (void)context;
    (void)paths;
    (void)sinceWhen;
    (void)latency;
    (void)flags;
    return &dummy_fsevent_stream;
}

void *FSEventStreamCreateRelativeToDevice(void *allocator, void *callback, void *context,
                                          int32_t deviceToWatch, void *paths, uint64_t sinceWhen,
                                          double latency, uint32_t flags) {
    (void)allocator;
    (void)callback;
    (void)context;
    (void)deviceToWatch;
    (void)paths;
    (void)sinceWhen;
    (void)latency;
    (void)flags;
    return &dummy_fsevent_stream;
}

int32_t FSEventStreamGetDeviceBeingWatched(void *stream) {
    (void)stream;
    return 0;
}

uint64_t FSEventStreamGetLatestEventId(void *stream) {
    (void)stream;
    return 1;
}

void FSEventStreamRetain(void *stream) { (void)stream; }
void FSEventStreamRelease(void *stream) { (void)stream; }
void FSEventStreamInvalidate(void *stream) { (void)stream; }
void FSEventStreamStop(void *stream) { (void)stream; }
void FSEventStreamFlushSync(void *stream) { (void)stream; }

uint64_t FSEventStreamFlushAsync(void *stream) {
    (void)stream;
    return 1;
}

void FSEventStreamScheduleWithRunLoop(void *stream, void *runLoop, void *runLoopMode) {
    (void)stream;
    (void)runLoop;
    (void)runLoopMode;
}

void FSEventStreamSetDispatchQueue(void *stream, void *queue) {
    (void)stream;
    (void)queue;
}

uint8_t FSEventStreamStart(void *stream) {
    (void)stream;
    return 1;
}

uint64_t FSEventsGetCurrentEventId(void) {
    return 1;
}

uint8_t FSEventsPurgeEventsForDeviceUpToEventId(int32_t dev, uint64_t eventId) {
    (void)dev;
    (void)eventId;
    return 1;
}

/* ---- IOKit Power Management ---- */

int32_t IOPMAssertionCreateWithName(CFStringRef assertionType, uint32_t assertionLevel,
                                    CFStringRef assertionName, uint32_t *assertionID) {
    (void)assertionType;
    (void)assertionLevel;
    (void)assertionName;
    if (assertionID) *assertionID = 1;
    return 0;
}

int32_t IOPMAssertionRelease(uint32_t assertionID) {
    (void)assertionID;
    return 0;
}

uint32_t IOPMConnectionGetSystemCapabilities(void) {
    return 0;
}

uint32_t IORegisterForSystemPower(void *refcon, void **thePortRef, void *callback,
                                  uint32_t *notifier) {
    (void)refcon;
    (void)callback;
    if (thePortRef) *thePortRef = NULL;
    if (notifier) *notifier = 0;
    return 0;
}

int32_t IOAllowPowerChange(uint32_t kernelPort, intptr_t notificationID) {
    (void)kernelPort;
    (void)notificationID;
    return 0;
}

int32_t IODeregisterForSystemPower(uint32_t *notifier) {
    if (notifier) *notifier = 0;
    return 0;
}

void IONotificationPortDestroy(void *notify) {
    (void)notify;
}

void *IONotificationPortGetRunLoopSource(void *notify) {
    (void)notify;
    return NULL;
}

int32_t IOServiceClose(uint32_t connect) {
    (void)connect;
    return 0;
}

/* ---- AudioUnit & CoreAudio HAL (voice capture unsupported on iOS CLI) ---- */

enum {
    kAudioUnitUnsupported = -10863,
    kAudioHardwareUnknownProperty = 0x77686174, /* 'what' */
};

void *AudioComponentFindNext(void *inComponent, const void *inDesc) {
    (void)inComponent;
    (void)inDesc;
    return NULL;
}

int32_t AudioComponentInstanceNew(void *inComponent, void **outInstance) {
    (void)inComponent;
    if (outInstance) *outInstance = NULL;
    return kAudioUnitUnsupported;
}

int32_t AudioComponentInstanceDispose(void *inInstance) {
    (void)inInstance;
    return 0;
}

int32_t AudioOutputUnitStart(void *ci) {
    (void)ci;
    return kAudioUnitUnsupported;
}

int32_t AudioOutputUnitStop(void *ci) {
    (void)ci;
    return 0;
}

int32_t AudioUnitInitialize(void *inUnit) {
    (void)inUnit;
    return kAudioUnitUnsupported;
}

int32_t AudioUnitUninitialize(void *inUnit) {
    (void)inUnit;
    return 0;
}

int32_t AudioUnitGetProperty(void *inUnit, uint32_t inID, uint32_t inScope, uint32_t inElement,
                             void *outData, uint32_t *ioDataSize) {
    (void)inUnit;
    (void)inID;
    (void)inScope;
    (void)inElement;
    (void)outData;
    if (ioDataSize) *ioDataSize = 0;
    return kAudioUnitUnsupported;
}

int32_t AudioUnitSetProperty(void *inUnit, uint32_t inID, uint32_t inScope, uint32_t inElement,
                             const void *inData, uint32_t inDataSize) {
    (void)inUnit;
    (void)inID;
    (void)inScope;
    (void)inElement;
    (void)inData;
    (void)inDataSize;
    return kAudioUnitUnsupported;
}

int32_t AudioUnitRender(void *inUnit, uint32_t *ioActionFlags, const void *inTimeStamp,
                        uint32_t inOutputBusNumber, uint32_t inNumberFrames, void *ioData) {
    (void)inUnit;
    (void)ioActionFlags;
    (void)inTimeStamp;
    (void)inOutputBusNumber;
    (void)inNumberFrames;
    (void)ioData;
    return kAudioUnitUnsupported;
}

int32_t AudioObjectAddPropertyListener(uint32_t inObjectID, const void *inAddress,
                                       void *inListener, void *inClientData) {
    (void)inObjectID;
    (void)inAddress;
    (void)inListener;
    (void)inClientData;
    return kAudioHardwareUnknownProperty;
}

int32_t AudioObjectRemovePropertyListener(uint32_t inObjectID, const void *inAddress,
                                          void *inListener, void *inClientData) {
    (void)inObjectID;
    (void)inAddress;
    (void)inListener;
    (void)inClientData;
    return kAudioHardwareUnknownProperty;
}

int32_t AudioObjectGetPropertyData(uint32_t inObjectID, const void *inAddress,
                                   uint32_t inQualifierDataSize, const void *inQualifierData,
                                   uint32_t *ioDataSize, void *outData) {
    (void)inObjectID;
    (void)inAddress;
    (void)inQualifierDataSize;
    (void)inQualifierData;
    (void)outData;
    if (ioDataSize) *ioDataSize = 0;
    return kAudioHardwareUnknownProperty;
}

int32_t AudioObjectGetPropertyDataSize(uint32_t inObjectID, const void *inAddress,
                                       uint32_t inQualifierDataSize, const void *inQualifierData,
                                       uint32_t *outDataSize) {
    (void)inObjectID;
    (void)inAddress;
    (void)inQualifierDataSize;
    (void)inQualifierData;
    if (outDataSize) *outDataSize = 0;
    return kAudioHardwareUnknownProperty;
}

int32_t AudioObjectSetPropertyData(uint32_t inObjectID, const void *inAddress,
                                   uint32_t inQualifierDataSize, const void *inQualifierData,
                                   uint32_t inDataSize, const void *inData) {
    (void)inObjectID;
    (void)inAddress;
    (void)inQualifierDataSize;
    (void)inQualifierData;
    (void)inDataSize;
    (void)inData;
    return kAudioHardwareUnknownProperty;
}
