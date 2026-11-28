// Objective-C methods new in iOS 16.x that Spotify calls without an
// availability check (its deployment target is 16.1).
//
// Every method is added only if the class (or a superclass) does not already
// respond to it, so on a newer iOS nothing is replaced.
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/log.h>

static void add_instance(Class cls, SEL sel, IMP imp, const char *types) {
    if (!cls || class_getInstanceMethod(cls, sel)) return;
    class_addMethod(cls, sel, imp, types);
}

static void add_class(Class cls, SEL sel, IMP imp, const char *types) {
    if (!cls) return;
    add_instance(object_getClass(cls), sel, imp, types);
}

#define C(name) objc_getClass(#name)

// Associated-object storage for properties we only need to remember.
static char kSelfSizing, kBackAction, kInsetsRef, kDetectsCustomRoutes, kSourceIdentifier;

static id assoc_get(id self, const void *key) { return objc_getAssociatedObject(self, key); }
static void assoc_set(id self, const void *key, id value) {
    objc_setAssociatedObject(self, key, value, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

#pragma mark - UIViewController

static void vc_setNeedsUpdateOfSupportedInterfaceOrientations(id self, SEL _cmd) {
    [UIViewController attemptRotationToDeviceOrientation];
}

static id vc_activePresentationController(UIViewController *self, SEL _cmd) {
    // Non-nil only while this controller is being presented.
    return self.presentingViewController ? self.presentationController : nil;
}

#pragma mark - NSCollectionLayoutGroup

static id group_horizontalRepeating(id cls, SEL _cmd, id size, id item, NSInteger count) {
    return ((id (*)(id, SEL, id, id, NSInteger))objc_msgSend)(
        cls, @selector(horizontalGroupWithLayoutSize:subitem:count:), size, item, count);
}

static id group_verticalRepeating(id cls, SEL _cmd, id size, id item, NSInteger count) {
    return ((id (*)(id, SEL, id, id, NSInteger))objc_msgSend)(
        cls, @selector(verticalGroupWithLayoutSize:subitem:count:), size, item, count);
}

#pragma mark - Stored-only properties

// UICollectionView / UITableView selfSizingInvalidation (default .enabled = 1).
static NSInteger selfSizing_get(id self, SEL _cmd) {
    NSNumber *v = assoc_get(self, &kSelfSizing);
    return v ? v.integerValue : 1;
}
static void selfSizing_set(id self, SEL _cmd, NSInteger v) { assoc_set(self, &kSelfSizing, @(v)); }

// UINavigationItem backAction. Stored only: a custom back action will not fire on iOS 15.
static id backAction_get(id self, SEL _cmd) { return assoc_get(self, &kBackAction); }
static void backAction_set(id self, SEL _cmd, id v) { assoc_set(self, &kBackAction, v); }

// NSCollectionLayoutSection supplementaryContentInsetsReference (default .automatic = 0).
static NSInteger insetsRef_get(id self, SEL _cmd) { return [assoc_get(self, &kInsetsRef) integerValue]; }
static void insetsRef_set(id self, SEL _cmd, NSInteger v) { assoc_set(self, &kInsetsRef, @(v)); }

// AVRouteDetector detectsCustomRoutes.
static BOOL detectsCustom_get(id self, SEL _cmd) { return [assoc_get(self, &kDetectsCustomRoutes) boolValue]; }
static void detectsCustom_set(id self, SEL _cmd, BOOL v) { assoc_set(self, &kDetectsCustomRoutes, @(v)); }

// SKAdImpression sourceIdentifier.
static id sourceIdentifier_get(id self, SEL _cmd) { return assoc_get(self, &kSourceIdentifier); }
static void sourceIdentifier_set(id self, SEL _cmd, id v) { assoc_set(self, &kSourceIdentifier, v); }

#pragma mark - No-ops

static void noop(id self, SEL _cmd) {}
static void noop_obj(id self, SEL _cmd, id v) {}
static void noop_u64(id self, SEL _cmd, unsigned long long v) {}
static id return_nil(id self, SEL _cmd) { return nil; }

#pragma mark - UNUserNotificationCenter

static void center_setBadgeCount(id self, SEL _cmd, NSInteger count, void (^completion)(NSError *)) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIApplication.sharedApplication.applicationIconBadgeNumber = count;
        if (completion) completion(nil);
    });
}

#pragma mark - SKAdNetwork

static void skan_update(id cls, NSInteger value, void (^completion)(NSError *)) {
    SEL fine = @selector(updatePostbackConversionValue:completionHandler:);  // iOS 15.4
    if ([cls respondsToSelector:fine]) {
        ((void (*)(id, SEL, NSInteger, id))objc_msgSend)(cls, fine, value, completion);
        return;
    }
    SEL legacy = @selector(updateConversionValue:);  // iOS 14.0
    if ([cls respondsToSelector:legacy]) ((void (*)(id, SEL, NSInteger))objc_msgSend)(cls, legacy, value);
    if (completion) completion(nil);
}

static void skan_coarse(id cls, SEL _cmd, NSInteger value, id coarse, void (^completion)(NSError *)) {
    skan_update(cls, value, completion);
}

static void skan_coarse_lock(id cls, SEL _cmd, NSInteger value, id coarse, BOOL lock,
                             void (^completion)(NSError *)) {
    skan_update(cls, value, completion);
}

#pragma mark -

__attribute__((constructor)) static void spotifill_install_methods(void) {
    Class vc = C(UIViewController);
    add_instance(vc, @selector(setNeedsUpdateOfSupportedInterfaceOrientations),
                 (IMP)vc_setNeedsUpdateOfSupportedInterfaceOrientations, "v@:");
    add_instance(vc, @selector(activePresentationController), (IMP)vc_activePresentationController, "@@:");

    Class group = C(NSCollectionLayoutGroup);
    add_class(group, @selector(horizontalGroupWithLayoutSize:repeatingSubitem:count:),
              (IMP)group_horizontalRepeating, "@@:@@q");
    add_class(group, @selector(verticalGroupWithLayoutSize:repeatingSubitem:count:),
              (IMP)group_verticalRepeating, "@@:@@q");

    for (Class c in @[ C(UICollectionView), C(UITableView) ]) {
        add_instance(c, @selector(selfSizingInvalidation), (IMP)selfSizing_get, "q@:");
        add_instance(c, @selector(setSelfSizingInvalidation:), (IMP)selfSizing_set, "v@:q");
    }

    Class navItem = C(UINavigationItem);
    add_instance(navItem, @selector(backAction), (IMP)backAction_get, "@@:");
    add_instance(navItem, @selector(setBackAction:), (IMP)backAction_set, "v@:@");

    Class section = C(NSCollectionLayoutSection);
    add_instance(section, @selector(supplementaryContentInsetsReference), (IMP)insetsRef_get, "q@:");
    add_instance(section, @selector(setSupplementaryContentInsetsReference:), (IMP)insetsRef_set, "v@:q");

    add_instance(C(UISheetPresentationController), @selector(invalidateDetents), (IMP)noop, "v@:");

    add_instance(C(UNUserNotificationCenter), @selector(setBadgeCount:withCompletionHandler:),
                 (IMP)center_setBadgeCount, "v@:q@?");

    Class detector = C(AVRouteDetector);
    add_instance(detector, @selector(detectsCustomRoutes), (IMP)detectsCustom_get, "B@:");
    add_instance(detector, @selector(setDetectsCustomRoutes:), (IMP)detectsCustom_set, "v@:B");

    Class picker = C(AVRoutePickerView);
    add_instance(picker, @selector(customRoutingController), (IMP)return_nil, "@@:");
    add_instance(picker, @selector(setCustomRoutingController:), (IMP)noop_obj, "v@:@");

    add_instance(C(AVPlayerInterstitialEvent), @selector(setRestrictions:), (IMP)noop_u64, "v@:Q");

    Class skan = C(SKAdNetwork);
    add_class(skan, @selector(updatePostbackConversionValue:coarseValue:completionHandler:),
              (IMP)skan_coarse, "v@:q@@?");
    add_class(skan, @selector(updatePostbackConversionValue:coarseValue:lockWindow:completionHandler:),
              (IMP)skan_coarse_lock, "v@:q@B@?");

    Class impression = C(SKAdImpression);
    add_instance(impression, @selector(sourceIdentifier), (IMP)sourceIdentifier_get, "@@:");
    add_instance(impression, @selector(setSourceIdentifier:), (IMP)sourceIdentifier_set, "v@:@");

    os_log(OS_LOG_DEFAULT, "spotifill: loaded");
}
