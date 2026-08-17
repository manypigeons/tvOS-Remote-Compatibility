#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

#include <dlfcn.h>
#include <mach/mach_time.h>


#pragma mark - Logging

#define TVRCLog(fmt, ...) \
    NSLog(@"[tvOS-Remote-Compatibility] " fmt, ##__VA_ARGS__)


#pragma mark - Private IOHID declarations

/*
 * We dynamically load these symbols rather than importing
 * private IOHID headers directly.
 *
 * That makes the project much easier to compile against a
 * stock AppleTVOS SDK on GitHub Actions.
 */

typedef void *IOHIDEventSystemClientRef;
typedef CFTypeRef IOHIDEventRef;

typedef IOHIDEventSystemClientRef
(*IOHIDEventSystemClientCreate_t)(
    CFAllocatorRef allocator
);

typedef IOHIDEventRef
(*IOHIDEventCreateKeyboardEvent_t)(
    CFAllocatorRef allocator,
    uint64_t timestamp,
    uint32_t usagePage,
    uint32_t usage,
    Boolean down,
    uint32_t options
);

typedef void
(*IOHIDEventSystemClientDispatchEvent_t)(
    IOHIDEventSystemClientRef client,
    IOHIDEventRef event
);


static void *gIOKitHandle = NULL;

static IOHIDEventSystemClientCreate_t
    pIOHIDEventSystemClientCreate = NULL;

static IOHIDEventCreateKeyboardEvent_t
    pIOHIDEventCreateKeyboardEvent = NULL;

static IOHIDEventSystemClientDispatchEvent_t
    pIOHIDEventSystemClientDispatchEvent = NULL;

static IOHIDEventSystemClientRef
    gEventSystemClient = NULL;


#pragma mark - Load IOHID

static BOOL TVRCLoadIOHID(void)
{
    static dispatch_once_t onceToken;
    static BOOL success = NO;

    dispatch_once(&onceToken, ^{

        const char *path =
            "/System/Library/Frameworks/IOKit.framework/IOKit";

        gIOKitHandle = dlopen(path, RTLD_NOW);

        if (!gIOKitHandle) {
            TVRCLog(@"Failed to open IOKit: %s", dlerror());
            return;
        }

        pIOHIDEventSystemClientCreate =
            (IOHIDEventSystemClientCreate_t)
            dlsym(
                gIOKitHandle,
                "IOHIDEventSystemClientCreate"
            );

        pIOHIDEventCreateKeyboardEvent =
            (IOHIDEventCreateKeyboardEvent_t)
            dlsym(
                gIOKitHandle,
                "IOHIDEventCreateKeyboardEvent"
            );

        pIOHIDEventSystemClientDispatchEvent =
            (IOHIDEventSystemClientDispatchEvent_t)
            dlsym(
                gIOKitHandle,
                "IOHIDEventSystemClientDispatchEvent"
            );

        if (!pIOHIDEventSystemClientCreate ||
            !pIOHIDEventCreateKeyboardEvent ||
            !pIOHIDEventSystemClientDispatchEvent) {

            TVRCLog(@"One or more IOHID symbols could not be resolved");
            return;
        }

        gEventSystemClient =
            pIOHIDEventSystemClientCreate(
                kCFAllocatorDefault
            );

        if (!gEventSystemClient) {
            TVRCLog(@"Could not create IOHID event system client");
            return;
        }

        success = YES;

        TVRCLog(@"IOHID initialized successfully");
    });

    return success;
}


#pragma mark - Synthetic HID events

/*
 * HID Consumer page.
 */
static const uint32_t TVRCConsumerPage = 0x0C;

/*
 * HID Consumer "Menu".
 *
 * IMPORTANT:
 *
 * Apple's open-source IOHIDUsageTables.h defines
 * Consumer/Menu as usage 0x40.
 *
 * Whether tvOS interprets this exact event as the physical
 * TV/Home button on YOUR tvOS build is what this first
 * version is intended to determine.
 */
static const uint32_t TVRCSystemButtonUsage = 0x40;


static void TVRCSendConsumerEvent(
    uint32_t usage,
    BOOL pressed
)
{
    if (!TVRCLoadIOHID()) {
        TVRCLog(@"Cannot send HID event: IOHID unavailable");
        return;
    }

    IOHIDEventRef event =
        pIOHIDEventCreateKeyboardEvent(
            kCFAllocatorDefault,
            mach_absolute_time(),
            TVRCConsumerPage,
            usage,
            pressed,
            0
        );

    if (!event) {
        TVRCLog(@"Failed to create HID event");
        return;
    }

    TVRCLog(
        @"Synthetic HID page=0x%X usage=0x%X pressed=%d",
        TVRCConsumerPage,
        usage,
        pressed
    );

    pIOHIDEventSystemClientDispatchEvent(
        gEventSystemClient,
        event
    );

    CFRelease(event);
}


#pragma mark - Control Center trigger

static void TVRCTriggerControlCenter(void)
{
    TVRCLog(@"Attempting Control Center trigger");

    /*
     * Simulate holding the system button.
     *
     * tvOS normally uses a long system/TV button press to
     * invoke Control Center.
     */

    TVRCSendConsumerEvent(
        TVRCSystemButtonUsage,
        YES
    );

    dispatch_after(
        dispatch_time(
            DISPATCH_TIME_NOW,
            (int64_t)(1.0 * NSEC_PER_SEC)
        ),
        dispatch_get_main_queue(),
        ^{

            TVRCSendConsumerEvent(
                TVRCSystemButtonUsage,
                NO
            );

            TVRCLog(@"Synthetic system-button hold complete");
        }
    );
}


#pragma mark - Play/Pause long press

static BOOL gPlayPauseHeld = NO;
static BOOL gLongPressTriggered = NO;

static uint64_t gPressGeneration = 0;


static void TVRCPlayPauseBegan(void)
{
    gPlayPauseHeld = YES;
    gLongPressTriggered = NO;

    gPressGeneration++;

    uint64_t generation = gPressGeneration;

    TVRCLog(@"Play/Pause DOWN");

    /*
     * 0.75 second long-press threshold.
     */

    dispatch_after(
        dispatch_time(
            DISPATCH_TIME_NOW,
            (int64_t)(0.75 * NSEC_PER_SEC)
        ),
        dispatch_get_main_queue(),
        ^{

            if (!gPlayPauseHeld)
                return;

            if (generation != gPressGeneration)
                return;

            if (gLongPressTriggered)
                return;

            gLongPressTriggered = YES;

            TVRCLog(@"Play/Pause LONG PRESS detected");

            TVRCTriggerControlCenter();
        }
    );
}


static void TVRCPlayPauseEnded(void)
{
    TVRCLog(
        @"Play/Pause UP (longPress=%d)",
        gLongPressTriggered
    );

    gPlayPauseHeld = NO;

    /*
     * Invalidates any pending dispatch_after block.
     */
    gPressGeneration++;
}


#pragma mark - UIApplication event hook

%hook UIApplication

- (void)sendEvent:(UIEvent *)event
{
    if ([event isKindOfClass:[UIPressesEvent class]]) {

        UIPressesEvent *pressEvent =
            (UIPressesEvent *)event;

        for (UIPress *press in pressEvent.allPresses) {

            TVRCLog(
                @"UIPress type=%ld phase=%ld force=%.2f",
                (long)press.type,
                (long)press.phase,
                press.force
            );

            if (press.type == UIPressTypePlayPause) {

                switch (press.phase) {

                    case UIPressPhaseBegan:

                        if (!gPlayPauseHeld) {
                            TVRCPlayPauseBegan();
                        }

                        break;


                    case UIPressPhaseEnded:

                        if (gPlayPauseHeld) {
                            TVRCPlayPauseEnded();
                        }

                        break;


                    case UIPressPhaseCancelled:

                        if (gPlayPauseHeld) {
                            TVRCPlayPauseEnded();
                        }

                        break;


                    default:
                        break;
                }
            }
        }
    }

    %orig;
}

%end


#pragma mark - Constructor

%ctor
{
    @autoreleasepool {

        NSString *process =
            [NSProcessInfo processInfo].processName;

        NSString *bundle =
            [NSBundle mainBundle].bundleIdentifier;

        TVRCLog(
            @"Loaded into process=%@ bundle=%@",
            process,
            bundle
        );

        /*
         * Preload the functions so a failure is obvious
         * immediately in the log.
         */
        TVRCLoadIOHID();
    }
}
