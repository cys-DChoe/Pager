// Pager — 슬랙에 안 읽은 알림이 있으면 메뉴 막대 아이콘에 빨간 점을 띄움
// Dock 의 슬랙 배지("3", "•" 등)를 1초마다 읽음. 메시지 내용은 안 읽음
// 누르면 슬랙을 엶. 다른 데스크탑에 있으면 먼저 그리로 넘어감 (Mission Slider 가 없을 때만 Ctrl+숫자를 보내고, 거기에 손쉬운 사용 권한을 씀)
#import <Cocoa/Cocoa.h>
#import <ServiceManagement/ServiceManagement.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#import "jump.h"
#import "update.h"

static NSString *const kSlack = @"com.tinyspeck.slackmacgap";
static BOOL autoUpdateOn(void) { return [NSUserDefaults.standardUserDefaults boolForKey:@"autoUpdate"]; }   // 기본 켜짐
static void PLog(NSString *f, ...) {
    va_list a; va_start(a, f); NSString *s = [[NSString alloc] initWithFormat:f arguments:a]; va_end(a);
    static NSDateFormatter *df; if (!df) { df = [NSDateFormatter new]; df.dateFormat = @"MM-dd HH:mm:ss.SSS"; }
    fprintf(stderr, "%s %s\n", [df stringFromDate:NSDate.date].UTF8String, s.UTF8String);
}

// 앱의 Dock 배지 글자. 없으면 @"". macOS 가 이 기능을 없앴으면 nil
static NSString *dock_badge(pid_t pid) {
    static CFTypeRef (*asnOf)(CFAllocatorRef, pid_t); static CFTypeRef (*item)(int, CFTypeRef, CFStringRef); static dispatch_once_t once;
    dispatch_once(&once, ^{
        asnOf = dlsym(RTLD_DEFAULT, "_LSASNCreateWithPid"); item = dlsym(RTLD_DEFAULT, "_LSCopyApplicationInformationItem");
    });
    if (!asnOf || !item) return nil;
    CFTypeRef asn = asnOf(NULL, pid); if (!asn) return @"";
    id v = CFBridgingRelease(item(-2, asn, CFSTR("StatusLabel"))); CFRelease(asn);
    id s = [v isKindOfClass:NSDictionary.class] ? v[@"label"] : nil;
    return [s isKindOfClass:NSString.class] ? s : @"";   // 배지를 단 적이 없으면 NSNull 등이 옴
}

// 슬랙 앱 안에 있는 메뉴 막대용 그림을 씀. 없으면 # 기호
static NSImage *slack_icon(void) {
    NSURL *u = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:kSlack];
    NSString *dir = [u.path stringByAppendingPathComponent:@"Contents/Resources/app.asar.unpacked/dist/resources"];
    NSImage *img = [NSImage new];
    for (NSString *f in @[ @"macos-menubar-icon-Template.png", @"macos-menubar-icon-Template@2x.png", @"macos-menubar-icon-Template@3x.png" ]) {
        NSImageRep *r = dir ? [NSImageRep imageRepWithContentsOfFile:[dir stringByAppendingPathComponent:f]] : nil;
        if (r) [img addRepresentation:r];
    }
    if (!img.representations.count)
        img = [[NSImage imageWithSystemSymbolName:@"number" accessibilityDescription:nil]
            imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:15 weight:NSFontWeightSemibold]];
    else img.size = NSMakeSize(18, 18);
    [img setTemplate:YES];
    return img;
}

// 아이콘 오른쪽 위 빨간 점. 아이콘은 흑백 템플릿 그대로 두고 점만 위에 얹음 (밝은·어두운 메뉴 막대 색은 macOS 가 맞춤)
@interface PDot : NSView @end
@implementation PDot
- (NSView *)hitTest:(NSPoint)p { return nil; }   // 점을 눌러도 아이콘이 눌리게
- (BOOL)allowsVibrancy { return NO; }
- (void)drawRect:(NSRect)r { [NSColor.systemRedColor setFill]; [[NSBezierPath bezierPathWithOvalInRect:self.bounds] fill]; }
@end

static const CGFloat kDot = 7;
static PDot *add_dot(NSButton *b) {
    PDot *d = [PDot new]; d.translatesAutoresizingMaskIntoConstraints = NO; d.hidden = YES; [b addSubview:d];
    [NSLayoutConstraint activateConstraints:@[
        [d.widthAnchor constraintEqualToConstant:kDot], [d.heightAnchor constraintEqualToConstant:kDot],
        [d.centerXAnchor constraintEqualToAnchor:b.centerXAnchor constant:8], [d.centerYAnchor constraintEqualToAnchor:b.centerYAnchor constant:-7] ]];
    return d;
}

@interface App : NSObject <NSApplicationDelegate>
@property (strong) NSStatusItem *item;
@property (strong) PDot *dot;
@property (strong) NSTimer *timer;
@property (copy) NSString *last;
@property BOOL jumping;
@end

@implementation App
- (void)applicationDidFinishLaunching:(NSNotification *)n {
    [NSUserDefaults.standardUserDefaults registerDefaults:@{ @"autoUpdate": @YES }];
    self.item = [NSStatusBar.systemStatusBar statusItemWithLength:28];
    self.item.autosaveName = @"pager";   // ⌘ 끌기로 옮긴 자리를 기억함
    NSStatusBarButton *b = self.item.button;
    b.image = slack_icon(); b.target = self; b.action = @selector(clicked:);
    [b sendActionOn:NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp];
    self.dot = add_dot(b);
    PLog(@"Pager %@ 시작", updater_version());
    [self check];
    self.timer = [NSTimer timerWithTimeInterval:1 repeats:YES block:^(NSTimer *t) { [self check]; }];
    self.timer.tolerance = 0.3;
    [NSRunLoop.mainRunLoop addTimer:self.timer forMode:NSRunLoopCommonModes];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        PLog(@"메뉴 막대 자리 %@", NSStringFromRect(self.item.button.window.frame));
    });
    updater_start(autoUpdateOn);
}
- (void)check {
    NSRunningApplication *s = [NSRunningApplication runningApplicationsWithBundleIdentifier:kSlack].firstObject;
    NSString *badge = s ? dock_badge(s.processIdentifier) : @"";
    NSString *now = !s ? @"꺼짐" : !badge ? @"못 읽음" : badge.length ? @"있음" : @"없음";
    if ([now isEqualToString:self.last]) return;
    PLog(@"슬랙 알림: %@ → %@", self.last ?: @"-", now);
    self.last = now;
    self.dot.hidden = !badge.length;
    self.item.button.appearsDisabled = !s || !badge;
    NSString *tip = !s ? @"슬랙이 꺼져 있음" : !badge ? @"슬랙 알림을 읽을 수 없음" : badge.length ? @"슬랙에 안 읽은 알림이 있음" : @"슬랙에 새 알림 없음";
    self.item.button.toolTip = tip; self.item.button.accessibilityLabel = tip;
}
- (void)clicked:(id)sender {
    NSEvent *e = NSApp.currentEvent;
    if (e.type == NSEventTypeRightMouseUp || (e.modifierFlags & NSEventModifierFlagControl)) { [self showMenu]; return; }
    [self openSlack:nil];
}
- (void)openSlack:(id)sender {
    NSRunningApplication *s = [NSRunningApplication runningApplicationsWithBundleIdentifier:kSlack].firstObject;
    if (!s) { [self activateSlack]; return; }
    if (self.jumping) return;   // 넘어가는 중에 또 누름
    self.jumping = YES;
    pid_t pid = s.processIdentifier;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
        double t = CACurrentMediaTime(), ms = -1; uint64_t space = 0; int desktop = 0; BOOL needAX = NO;
        BOOL slider = jump_ask_slider(pid, &space);
        double asked = (CACurrentMediaTime() - t) * 1000;
        if (slider) { if (space) ms = jump_wait(space); }
        else if ((desktop = jump_desktop_of(pid, &space))) { if (AXIsProcessTrusted()) ms = jump_go(desktop, space); else needAX = YES; }
        double all = (CACurrentMediaTime() - t) * 1000;
        dispatch_async(dispatch_get_main_queue(), ^{
            self.jumping = NO;
            if (needAX) PLog(@"슬랙은 %d번 데스크탑: Mission Slider 가 없고 손쉬운 사용 권한도 없어서 그냥 엶", desktop);
            else if (space) PLog(@"%@: %@", slider ? [NSString stringWithFormat:@"Mission Slider 에 부탁 (답 %.0fms)", asked] : [NSString stringWithFormat:@"Ctrl+%d", desktop],
                                 ms < 0 ? @"1초 안에 안 넘어감 → 그냥 엶" : [NSString stringWithFormat:@"누르고 %.0fms 만에 넘어감", all]);
            [self activateSlack];
            static BOOL prompted; if (needAX && !prompted) { prompted = YES; [self askPermission:nil]; }
        });
    });
}
- (void)askPermission:(id)sender { AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{ (__bridge id)kAXTrustedCheckOptionPrompt: @YES }); }
- (void)activateSlack {
    NSURL *u = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:kSlack];
    if (!u) { PLog(@"슬랙 앱이 없음"); NSBeep(); return; }
    [NSWorkspace.sharedWorkspace openApplicationAtURL:u configuration:NSWorkspaceOpenConfiguration.configuration completionHandler:^(NSRunningApplication *a, NSError *err) {
        if (err) PLog(@"슬랙 열기 실패: %@", err.localizedDescription);
    }];
}
- (void)showMenu {
    NSMenu *m = [NSMenu new];
    NSMenuItem *(^add)(NSString *, SEL) = ^(NSString *t, SEL a) {
        NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:t action:a keyEquivalent:@""]; it.target = self; [m addItem:it]; return it;
    };
    add(@"슬랙 열기", @selector(openSlack:));
    BOOL slider = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.missionslider.app"].count > 0;
    if (!slider && !AXIsProcessTrusted()) add(@"⚠️ 데스크탑 이동 권한 켜기…", @selector(askPermission:));
    [m addItem:NSMenuItem.separatorItem];
    add(@"로그인 시 자동 실행", @selector(toggleLogin:)).state = SMAppService.mainAppService.status == SMAppServiceStatusEnabled;
    add(@"업데이트 자동 확인", @selector(toggleAutoUpdate:)).state = autoUpdateOn();
    add([NSString stringWithFormat:@"업데이트 확인… (지금 %@)", updater_version()], @selector(checkUpdate:));
    add(@"기록 열기", @selector(openLog:));
    [m addItem:NSMenuItem.separatorItem];
    add(@"종료", @selector(quit:));
    self.item.menu = m; [self.item.button performClick:nil]; self.item.menu = nil;   // 왼쪽 클릭은 메뉴 대신 슬랙을 열게, 띄울 때만 붙임
}
- (void)toggleLogin:(NSMenuItem *)it {
    SMAppService *svc = SMAppService.mainAppService; NSError *err = nil;
    if (svc.status == SMAppServiceStatusEnabled) [svc unregisterAndReturnError:&err]; else [svc registerAndReturnError:&err];
    if (err) PLog(@"로그인 항목 바꾸기 실패: %@", err.localizedDescription);
    if (svc.status == SMAppServiceStatusRequiresApproval) [SMAppService openSystemSettingsLoginItems];
}
- (void)toggleAutoUpdate:(NSMenuItem *)it { [NSUserDefaults.standardUserDefaults setBool:!autoUpdateOn() forKey:@"autoUpdate"]; }
- (void)checkUpdate:(NSMenuItem *)it { updater_check_now(); }
- (void)openLog:(NSMenuItem *)it { [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/Pager.log"]]]; }
- (void)quit:(NSMenuItem *)it { [NSApp terminate:nil]; }
@end

#ifndef PAGER_TEST
int main(void) {
    @autoreleasepool {
        NSString *log = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/Pager.log"];
        freopen(log.fileSystemRepresentation, "a", stderr); setvbuf(stderr, NULL, _IOLBF, 0);
        NSApplication *app = NSApplication.sharedApplication;
        updater_after_update();   // 업데이트로 켜졌으면 예전 앱이 꺼지길 기다림. NSApplication 을 만든 뒤에 불러야 바로 꺼짐
        app.activationPolicy = NSApplicationActivationPolicyAccessory;
        static App *delegate; delegate = [App new]; app.delegate = delegate;
        [app run];
    }
    return 0;
}
#endif
