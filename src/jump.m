// 데스크탑 이동. 그냥 슬랙을 켜면 macOS 가 느리게 넘기고, Mission Slider 도 방금 넘긴 직후(0.3초)에 켜진 앱은 무시함
// → 슬랙을 켜기 전에 Mission Slider 에 먼저 넘겨 달라고 함. 없으면 슬랙이 있는 데스크탑을 찾아 Ctrl+숫자(macOS 단축키)를 보냄
#import <Cocoa/Cocoa.h>
#include <dlfcn.h>
#import "jump.h"

static int (*sCid)(void); static uint64_t (*sActive)(int); static CFArrayRef (*sDisplays)(int);
static CFArrayRef (*sSpaces)(int, int, CFArrayRef); static int (*sOrdered)(int, uint32_t, uint8_t *);
static BOOL load(void) {   // 비공개 함수라 없어질 수 있음 → 없으면 그냥 안 넘김
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sCid = dlsym(RTLD_DEFAULT, "CGSMainConnectionID"); sActive = dlsym(RTLD_DEFAULT, "CGSGetActiveSpace");
        sDisplays = dlsym(RTLD_DEFAULT, "CGSCopyManagedDisplaySpaces"); sSpaces = dlsym(RTLD_DEFAULT, "CGSCopySpacesForWindows");
        sOrdered = dlsym(RTLD_DEFAULT, "SLSWindowIsOrderedIn");
    });
    return sCid && sActive && sDisplays && sSpaces;
}
// 앞에 있는 것부터 일반 창 번호. shown = YES 면 실제로 떠 있는 창만 (앱이 숨겨 둔 도우미 창 빼기)
static NSArray<NSNumber *> *windows_of(pid_t pid, BOOL shown) {
    NSMutableArray *out = [NSMutableArray new];
    NSArray *list = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionAll | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    for (NSDictionary *w in list) {
        if ([w[(id)kCGWindowOwnerPID] intValue] != pid || [w[(id)kCGWindowLayer] intValue] != 0 || [w[(id)kCGWindowAlpha] doubleValue] <= 0) continue;
        CGRect r; NSDictionary *b = w[(id)kCGWindowBounds];
        if (!b || !CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)b, &r) || r.size.width < 60 || r.size.height < 40) continue;
        uint8_t in = 1;
        if (shown && sOrdered && sOrdered(sCid(), [w[(id)kCGWindowNumber] unsignedIntValue], &in) == 0 && !in) continue;
        [out addObject:w[(id)kCGWindowNumber]];
    }
    return out;
}
int jump_desktop_of(pid_t pid, uint64_t *space) {
    if (!load()) return 0;
    int cid = sCid(); uint64_t cur = sActive(cid);
    NSArray *wins = windows_of(pid, YES);
    if (!wins.count) wins = windows_of(pid, NO);              // Cmd+H 로 가려 둔 경우
    NSArray *displays = CFBridgingRelease(sDisplays(cid));
    if (!wins.count || !displays || !cur) return 0;
    NSMutableSet *visible = [NSMutableSet new];               // 모니터마다 지금 보이는 데스크탑
    for (NSDictionary *d in displays) if (d[@"Current Space"][@"ManagedSpaceID"]) [visible addObject:d[@"Current Space"][@"ManagedSpaceID"]];
    uint64_t target = 0;
    for (NSNumber *w in wins) {
        NSArray *sp = CFBridgingRelease(sSpaces(cid, 7, (__bridge CFArrayRef)@[ w ]));
        for (NSNumber *s in sp) if ([visible containsObject:s]) return 0;   // 이미 보임
        if (!target && sp.count == 1) target = [sp[0] unsignedLongLongValue];
    }
    if (!target) return 0;
    for (NSDictionary *d in displays) {
        int k = 0, found = 0; BOOL here = NO;
        for (NSDictionary *s in d[@"Spaces"]) {
            uint64_t sid = [s[@"ManagedSpaceID"] unsignedLongLongValue];
            if (sid == cur) here = YES;
            if ([s[@"type"] intValue] == 0) { k++; if (sid == target) found = k; }
        }
        if (here) { if (space) *space = target; return found <= 10 ? found : 0; }
    }
    return 0;
}
double jump_go(int desktop, uint64_t space) {
    static const CGKeyCode key[10] = { 18, 19, 20, 21, 23, 22, 26, 28, 25, 29 };   // 1 ~ 9, 0
    if (!load() || desktop < 1 || desktop > 10) return -1;
    CGEventSourceRef src = CGEventSourceCreate(kCGEventSourceStatePrivate);         // 지금 누르고 있는 다른 키가 섞이지 않게
    for (int down = 1; down >= 0; down--) {
        CGEventRef e = CGEventCreateKeyboardEvent(src, key[desktop - 1], down);
        if (!e) continue;
        CGEventSetFlags(e, kCGEventFlagMaskControl);
        CGEventPost(kCGHIDEventTap, e); CFRelease(e);
    }
    if (src) CFRelease(src);
    return jump_wait(space);
}
double jump_wait(uint64_t space) {
    if (!load()) return -1;
    double t = CACurrentMediaTime();
    while (CACurrentMediaTime() - t < 1.0) {
        if (sActive(sCid()) == space) return (CACurrentMediaTime() - t) * 1000;
        usleep(5000);
    }
    return -1;
}
BOOL jump_ask_slider(pid_t pid, uint64_t *space) {
    CFMessagePortRef port = CFMessagePortCreateRemote(NULL, CFSTR("com.missionslider.app.jump"));
    if (!port) return NO;
    int32_t p = pid; uint64_t to = 0; BOOL ok = NO; CFDataRef reply = NULL;
    NSData *d = [NSData dataWithBytes:&p length:sizeof p];
    if (CFMessagePortSendRequest(port, 1, (__bridge CFDataRef)d, 0.3, 0.3, kCFRunLoopDefaultMode, &reply) == kCFMessagePortSuccess
        && reply && CFDataGetLength(reply) == sizeof to) { CFDataGetBytes(reply, CFRangeMake(0, sizeof to), (UInt8 *)&to); ok = YES; }
    if (reply) CFRelease(reply);
    CFRelease(port);
    if (ok) *space = to;
    return ok;
}
