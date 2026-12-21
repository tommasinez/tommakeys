// tommakeys: headless agent that sends the Mac's volume, mute and brightness
// keys to the external monitor over DDC/CI (Apple Silicon).
//
// Volume/mute keys are taken over only while the sound output is the monitor;
// brightness keys only while the pointer is on an external display. In every other
// case the key goes through to macOS untouched.
// Like macOS, a press moves by 1/16 of the range, or 1/64 with Shift+Option.
// Needs the Accessibility permission.
//
// Usage:
//   tommakeys             run the agent
//   tommakeys --selftest  feed fake key presses to the handler, then restore values
//   tommakeys --version
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <CoreAudio/CoreAudio.h>
#import <IOKit/IOKitLib.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <stdatomic.h>

#define VERSION "1.3.0"

typedef CFTypeRef IOAVServiceRef;
extern IOAVServiceRef IOAVServiceCreateWithService(CFAllocatorRef, io_service_t);
extern IOReturn IOAVServiceReadI2C(IOAVServiceRef, uint32_t, uint32_t, void *, uint32_t);
extern IOReturn IOAVServiceWriteI2C(IOAVServiceRef, uint32_t, uint32_t, void *, uint32_t);

enum { VCP_BRIGHTNESS = 0x10, VCP_VOLUME = 0x62, VCP_MUTE = 0x8D, MUTED = 1, UNMUTED = 2 };
enum { KEY_VOL_UP = 0, KEY_VOL_DOWN = 1, KEY_BRI_UP = 2, KEY_BRI_DOWN = 3, KEY_MUTE = 7 };
// Levels are counted in quarters of a segment: 16 segments, 64 quarters.
enum { SEGMENTS = 16, QUARTERS = 64, STEP = 4, FINE_STEP = 1 };

// ---- DDC/CI (only ever used on the worker queue) ----

static IOAVServiceRef copy_monitor(void) {
  io_iterator_t it;
  io_service_t s;
  IOAVServiceRef av = NULL;
  if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &it)) return NULL;
  while ((s = IOIteratorNext(it))) {
    CFTypeRef loc = IORegistryEntryCreateCFProperty(s, CFSTR("Location"), NULL, 0);
    if (!av && loc && CFEqual(loc, CFSTR("External"))) av = IOAVServiceCreateWithService(kCFAllocatorDefault, s);
    if (loc) CFRelease(loc);
    IOObjectRelease(s);
  }
  IOObjectRelease(it);
  return av;
}

static BOOL vcp_get(IOAVServiceRef av, uint8_t vcp, int *cur, int *max) {
  uint8_t w[4] = {0x82, 0x01, vcp, 0x6E ^ 0x51 ^ 0x82 ^ 0x01 ^ vcp};
  for (int t = 0; t < 5; t++) {
    uint8_t r[11] = {0}, sum = 0x50;
    if (IOAVServiceWriteI2C(av, 0x37, 0x51, w, sizeof w) == 0) {
      usleep(50000);
      if (IOAVServiceReadI2C(av, 0x37, 0x51, r, sizeof r) == 0) {
        for (int i = 0; i < 10; i++) sum ^= r[i];
        if (sum == r[10] && r[2] == 0x02 && r[3] == 0 && r[4] == vcp) {
          *max = r[6] << 8 | r[7];
          *cur = r[8] << 8 | r[9];
          return YES;
        }
      }
    }
    usleep(50000);
  }
  return NO;
}

static BOOL vcp_write(IOAVServiceRef av, uint8_t vcp, int value) {
  uint8_t hi = value >> 8, lo = value & 0xFF;
  uint8_t w[6] = {0x84, 0x03, vcp, hi, lo, 0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ vcp ^ hi ^ lo};
  BOOL ok = IOAVServiceWriteI2C(av, 0x37, 0x51, w, sizeof w) == 0;
  usleep(50000);  // the monitor needs a pause between commands
  return ok;
}

// The monitor sometimes drops a write, so read the value back and retry.
static BOOL vcp_set(IOAVServiceRef av, uint8_t vcp, int value) {
  for (int t = 0; t < 4; t++) {
    int cur, max;
    if (vcp_write(av, vcp, value) && vcp_get(av, vcp, &cur, &max) && cur == value) return YES;
  }
  return NO;
}

// ---- macOS on-screen indicator, drawn by the system ----
//
// The macOS 27 popup (Banner.swift) if available, otherwise the classic one (OSD.framework).

extern bool banner_show(int kind, double level, uint32_t display);
extern void banner_on_slide(void (*callback)(int kind, double level));

enum { IMAGE_BRIGHTNESS = 1, IMAGE_VOLUME = 3, IMAGE_MUTED = 4 };

@protocol OSDManaging
+ (id)sharedManager;
- (void)showImage:(long long)image onDisplayID:(CGDirectDisplayID)display priority:(unsigned)priority
    msecUntilFade:(unsigned)msec filledChiclets:(unsigned)filled totalChiclets:(unsigned)total locked:(BOOL)locked;
@end

static CGDirectDisplayID external_display(void) {
  CGDirectDisplayID d[16];
  uint32_t n = 0;
  CGGetActiveDisplayList(16, d, &n);
  for (uint32_t i = 0; i < n; i++) if (!CGDisplayIsBuiltin(d[i])) return d[i];
  return CGMainDisplayID();
}

static void show_classic(int image, int value, int max) {
  static id<OSDManaging> manager;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    dlopen("/System/Library/PrivateFrameworks/OSD.framework/OSD", RTLD_LAZY);
    Class<OSDManaging> c = NSClassFromString(@"OSDManager");
    SEL show = @selector(showImage:onDisplayID:priority:msecUntilFade:filledChiclets:totalChiclets:locked:);
    if ([(Class)c instancesRespondToSelector:show]) manager = [c sharedManager];
    if (!manager) NSLog(@"the macOS indicator is not available");
  });
  unsigned filled = max > 0 ? (value * SEGMENTS + max / 2) / max : 0;
  if (value > 0 && !filled) filled = 1;
  if (image == IMAGE_MUTED) filled = 0;
  [manager showImage:image onDisplayID:external_display() priority:0x1F4 msecUntilFade:1200
      filledChiclets:filled totalChiclets:SEGMENTS locked:NO];
}

static void show_indicator(int image, int value, int max) {
  dispatch_async(dispatch_get_main_queue(), ^{
    double level = image == IMAGE_MUTED || max <= 0 ? 0 : (double)value / max;
    if (!banner_show(image, level, external_display())) show_classic(image, value, max);
  });
}

// ---- Worker: one job per key press, in order, so holding a key passes every step ----
//
// Reading back after each write is slower than the key repeat. While keys keep coming
// the levels are therefore cached and only written; settle() checks them at the end.

enum { SETTLE_MS = 700 };
typedef struct { uint8_t vcp; BOOL known, dirty; int value, max; } Level;

static dispatch_queue_t worker;
static IOAVServiceRef monitor;
static Level brightness = {.vcp = VCP_BRIGHTNESS}, volume = {.vcp = VCP_VOLUME}, mute = {.vcp = VCP_MUTE};
static unsigned long presses;

// Moves a value by delta quarters. Whole steps land on segment boundaries, so a value
// set elsewhere (e.g. 50 -> 56 -> 62) lines up with the 16 segments.
static int moved(int cur, int max, int delta) {
  if (max <= 0) return cur;
  int q = (cur * QUARTERS + max / 2) / max;
  if (delta % STEP == 0 && delta > 0) q = q / STEP * STEP;
  if (delta % STEP == 0 && delta < 0) q = (q + STEP - 1) / STEP * STEP;
  if (delta) q = MAX(0, MIN(QUARTERS, q + delta));
  return delta ? (q * max + QUARTERS / 2) / QUARTERS : cur;
}

static BOOL load_level(Level *l) {
  if (!monitor) monitor = copy_monitor();
  if (!monitor) { NSLog(@"no external monitor"); return NO; }
  if (!l->known) l->known = vcp_get(monitor, l->vcp, &l->value, &l->max);
  if (!l->known) NSLog(@"no DDC/CI answer for 0x%02X", l->vcp);
  return l->known;
}

static void write_level(Level *l, int value) {
  if (value == l->value) return;
  l->value = value;
  l->dirty = YES;
  vcp_write(monitor, l->vcp, value);
}

// Once the keys are released, make sure the monitor kept the last values.
static void settle(void) {
  Level *all[] = {&brightness, &volume, &mute};
  for (int i = 0; i < 3; i++) {
    Level *l = all[i];
    int cur, max;
    if (l->dirty && !(vcp_get(monitor, l->vcp, &cur, &max) && cur == l->value) && !vcp_set(monitor, l->vcp, l->value))
      NSLog(@"DDC/CI write failed for 0x%02X", l->vcp);
    l->known = l->dirty = NO;
  }
  if (monitor) CFRelease(monitor);
  monitor = NULL;
}

static void press_key(int key, int step) {
  if (key == KEY_BRI_UP || key == KEY_BRI_DOWN) {
    if (!load_level(&brightness)) return;
    int v = moved(brightness.value, brightness.max, key == KEY_BRI_UP ? step : -step);
    show_indicator(IMAGE_BRIGHTNESS, v, brightness.max);
    write_level(&brightness, v);
    return;
  }
  if (!load_level(&volume) || !load_level(&mute)) return;
  int v = volume.value, m = mute.value;
  if (key == KEY_MUTE) m = m == MUTED ? UNMUTED : MUTED;
  else v = moved(v, volume.max, key == KEY_VOL_UP ? step : -step);
  if (key == KEY_VOL_UP) m = UNMUTED;
  show_indicator(m == MUTED ? IMAGE_MUTED : IMAGE_VOLUME, v, volume.max);
  write_level(&volume, v);
  write_level(&mute, m);
}

static void settle_later(void) {
  unsigned long mine = ++presses;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, SETTLE_MS * NSEC_PER_MSEC), worker, ^{
    @autoreleasepool { if (mine == presses) settle(); }
  });
}

static void enqueue(int key, int step) {
  dispatch_async(worker, ^{ @autoreleasepool { press_key(key, step); settle_later(); } });
}

// The popup's bar was dragged. Moves come faster than the monitor accepts them, so each
// kind keeps only the latest level (main thread writes it, the worker takes it).
static _Atomic double slid_brightness = -1, slid_volume = -1;

static void on_slide(int kind, double level) {
  BOOL bri = kind == IMAGE_BRIGHTNESS;
  _Atomic double *latest = bri ? &slid_brightness : &slid_volume;
  if (atomic_exchange(latest, level) >= 0) return;  // a job is already waiting to take it
  dispatch_async(worker, ^{ @autoreleasepool {
    double want = atomic_exchange(latest, -1);
    Level *l = bri ? &brightness : &volume;
    if (want < 0 || !load_level(l)) return;
    write_level(l, (int)lround(want * l->max));
    if (!bri && want > 0 && load_level(&mute)) write_level(&mute, UNMUTED);
    settle_later();
  } });
}

// ---- Routing ----

static UInt32 transport(AudioObjectID dev) {
  AudioObjectPropertyAddress a = {kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
  UInt32 t = 0, n = sizeof t;
  AudioObjectGetPropertyData(dev, &a, 0, NULL, &n, &t);
  return t;
}

static BOOL is_monitor_audio(UInt32 t) {
  return t == kAudioDeviceTransportTypeDisplayPort || t == kAudioDeviceTransportTypeHDMI;
}

static BOOL sound_goes_to_monitor(void) {
  AudioObjectPropertyAddress a = {kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
  AudioObjectID dev = 0;
  UInt32 n = sizeof dev;
  if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &n, &dev) || !dev) return NO;
  UInt32 t = transport(dev);
  if (t != kAudioDeviceTransportTypeAggregate) return is_monitor_audio(t);
  // A multi-output device counts if the monitor is one of its members.
  AudioObjectID sub[16];
  n = sizeof sub;
  a.mSelector = kAudioAggregateDevicePropertyActiveSubDeviceList;
  if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &n, sub)) return NO;
  for (UInt32 i = 0; i < n / sizeof *sub; i++) if (is_monitor_audio(transport(sub[i]))) return YES;
  return NO;
}

static BOOL pointer_on_external_display(void) {
  CGEventRef e = CGEventCreate(NULL);
  if (!e) return NO;
  CGPoint p = CGEventGetLocation(e);
  CFRelease(e);
  CGDirectDisplayID d;
  uint32_t n = 0;
  return CGGetDisplaysWithPoint(p, 1, &d, &n) == kCGErrorSuccess && n && !CGDisplayIsBuiltin(d);
}

// Returns YES if the key was meant for the monitor and must not reach macOS.
static BOOL handle_key(int key, BOOL down, BOOL repeat, BOOL fine) {
  int step = fine ? FINE_STEP : STEP;
  switch (key) {
    case KEY_VOL_UP: case KEY_VOL_DOWN: case KEY_MUTE:
      if (!sound_goes_to_monitor()) return NO;
      if (down && !(key == KEY_MUTE && repeat)) enqueue(key, step);
      return YES;
    case KEY_BRI_UP: case KEY_BRI_DOWN:
      if (!pointer_on_external_display()) return NO;
      if (down) enqueue(key, step);
      return YES;
  }
  return NO;
}

static CFMachPortRef tap;

static CGEventRef on_event(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *ctx) {
  (void)proxy; (void)ctx;
  if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
    if (tap) CGEventTapEnable(tap, true);
    return event;
  }
  @autoreleasepool {
    CGEventFlags fl = CGEventGetFlags(event);
    BOOL fine = (fl & kCGEventFlagMaskShift) && (fl & kCGEventFlagMaskAlternate);
    if (type == kCGEventKeyDown || type == kCGEventKeyUp) {
      // Some keyboards deliver brightness as plain key codes 144 (up) and 145 (down).
      int64_t code = CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
      if (code != 144 && code != 145) return event;
      return handle_key(code == 144 ? KEY_BRI_UP : KEY_BRI_DOWN, type == kCGEventKeyDown, NO, fine) ? NULL : event;
    }
    NSEvent *e = [NSEvent eventWithCGEvent:event];
    if (e.type != NSEventTypeSystemDefined || e.subtype != 8) return event;
    int key = (e.data1 >> 16) & 0xFFFF, state = (e.data1 >> 8) & 0xFF;
    return handle_key(key, state == 0x0A, e.data1 & 1, fine) ? NULL : event;
  }
}

// ---- Self test ----

static BOOL press(int key) {
  BOOL taken = NO;
  for (int state = 0x0A; state <= 0x0B; state++) {
    NSEvent *e = [NSEvent otherEventWithType:NSEventTypeSystemDefined location:NSZeroPoint modifierFlags:0 timestamp:0
                                windowNumber:0 context:nil subtype:8 data1:(key << 16) | (state << 8) data2:-1];
    taken = on_event(NULL, (CGEventType)NSEventTypeSystemDefined, e.CGEvent, NULL) == NULL;
  }
  return taken;
}

static int selftest(void) {
  __block int v0 = -1, b0 = -1, m0 = -1, max;
  __block BOOL restored = NO;
  dispatch_sync(worker, ^{
    IOAVServiceRef av = copy_monitor();
    if (!av) return;
    vcp_get(av, VCP_VOLUME, &v0, &max); vcp_get(av, VCP_BRIGHTNESS, &b0, &max); vcp_get(av, VCP_MUTE, &m0, &max);
    CFRelease(av);
  });
  if (v0 < 0 || b0 < 0 || m0 < 0) { printf("monitor not readable over DDC/CI\n"); return 1; }
  printf("start: volume=%d mute=%d brightness=%d\n", v0, m0, b0);
  printf("sound output is the monitor: %s, pointer on external display: %s\n",
         sound_goes_to_monitor() ? "yes" : "no", pointer_on_external_display() ? "yes" : "no");
  const struct { const char *name; int key; } keys[] = {
    {"volume up", KEY_VOL_UP}, {"volume down", KEY_VOL_DOWN}, {"mute", KEY_MUTE},
    {"brightness down", KEY_BRI_DOWN}, {"brightness up", KEY_BRI_UP}};
  for (size_t i = 0; i < sizeof keys / sizeof *keys; i++) {
    const char *name = keys[i].name;
    BOOL taken = press(keys[i].key);
    dispatch_sync(worker, ^{
      settle();
      IOAVServiceRef av = copy_monitor();
      int v = -1, m = -1, b = -1, mx;
      if (av) { vcp_get(av, VCP_VOLUME, &v, &mx); vcp_get(av, VCP_MUTE, &m, &mx); vcp_get(av, VCP_BRIGHTNESS, &b, &mx); CFRelease(av); }
      printf("%-16s %-12s volume=%d mute=%d brightness=%d\n", name, taken ? "to monitor" : "to macOS", v, m, b);
    });
  }
  dispatch_sync(worker, ^{
    IOAVServiceRef av = copy_monitor();
    if (!av) return;
    vcp_set(av, VCP_VOLUME, v0); vcp_set(av, VCP_BRIGHTNESS, b0); vcp_set(av, VCP_MUTE, m0);
    int v = -1, m = -1, b = -1, mx;
    vcp_get(av, VCP_VOLUME, &v, &mx); vcp_get(av, VCP_MUTE, &m, &mx); vcp_get(av, VCP_BRIGHTNESS, &b, &mx);
    restored = v == v0 && m == m0 && b == b0;
    printf("restored: volume=%d mute=%d brightness=%d\n", v, m, b);
    CFRelease(av);
  });
  if (!restored) printf("the original values were NOT restored\n");
  return !restored;
}

// A running process keeps seeing the old answer after the user grants the permission,
// so start over in place (same pid) until macOS says yes. Only the first run asks.
static void wait_for_permission(char **argv) {
  BOOL first = !getenv("TOMMAKEYS_WAITING");
  NSDictionary *ask = @{(__bridge id)kAXTrustedCheckOptionPrompt: @(first)};
  if (AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)ask)) return;
  if (first) NSLog(@"waiting for the Accessibility permission");
  setenv("TOMMAKEYS_WAITING", "1", 1);
  sleep(3);
  char path[4096];
  uint32_t size = sizeof path;
  if (_NSGetExecutablePath(path, &size) == 0) execv(path, argv);
  NSLog(@"cannot restart: %s", strerror(errno));
  exit(1);
}

static void run_tap(void) {
  CGEventMask mask = CGEventMaskBit(NSEventTypeSystemDefined) | CGEventMaskBit(kCGEventKeyDown) | CGEventMaskBit(kCGEventKeyUp);
  tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault, mask, on_event, NULL);
  if (!tap) { NSLog(@"cannot create the event tap"); exit(1); }
  CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(NULL, tap, 0), kCFRunLoopCommonModes);
  NSLog(@"tommakeys running");
  CFRunLoopRun();
}

int main(int argc, char **argv) {
  @autoreleasepool {
    worker = dispatch_queue_create("tommakeys.ddc", DISPATCH_QUEUE_SERIAL);
    BOOL test = argc == 2 && !strcmp(argv[1], "--selftest");
    if (argc == 2 && !strcmp(argv[1], "--version")) { printf("tommakeys %s\n", VERSION); return 0; }
    if (argc > 1 && !test) { fprintf(stderr, "usage: tommakeys [--selftest | --version]\n"); return 2; }

    if (!test) wait_for_permission(argv);
    [[NSApplication sharedApplication] setActivationPolicy:NSApplicationActivationPolicyAccessory];
    banner_on_slide(on_slide);
    if (test) {
      dispatch_async(dispatch_get_global_queue(0, 0), ^{ exit(selftest()); });
      [NSApp run];
    }
    // The popup lives on the main thread; the tap gets its own so typing never waits for drawing.
    [NSThread detachNewThreadWithBlock:^{ run_tap(); }];
    [NSApp run];
  }
  return 0;
}
